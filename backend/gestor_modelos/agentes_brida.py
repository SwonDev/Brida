"""Tareas en segundo plano de Brida: el gestor de motores, el vigilante, la detección de modelos y su reposo.

launchd las ejecuta aunque la ventana esté cerrada. Brida las registra al arrancar, apuntando al código de la app que
las registra, y las retira cuando la persona lo pide. También pone al día los servicios que ya estaban instalados y
apuntan a otra copia: los de las herramientas conectadas, los de imagen y el de la API local.

Reglas:
- Solo las registra una Brida que esté en Aplicaciones. macOS abre desde una ruta temporal la app que sigue en
  Descargas o en una imagen de disco, y un archivo de LaunchAgents no puede apuntar ahí.
- Lo que ya es correcto no se reescribe: macOS avisa a la persona cada vez que cambia una de estas tareas.
- Un servicio que está respondiendo no se toca: queda anotado y el vigilante lo pone al día en cuanto descansa. Una
  herramienta abierta que no está pidiendo nada no lo retrasa: su petición siguiente llega al nuevo, en el mismo puerto.
- Poner al día no enciende: la API local que la persona paró sigue parada.
- Cada cambio se anota antes de empezar y se borra al terminar: si algo lo corta, la pasada siguiente lo repite.
- Quien abre el gestor por la ruta de una Brida anterior pasa al de esta (`gestor_antiguo`).
- Lo que la persona retira se guarda antes tal como estaba, y al volver a activarlo vuelve todo; mientras falte algo, no se
  dice que está bien.
- La tarea con la etiqueta de versiones anteriores solo se retira cuando la nueva está cargada. Si no llega a
  cargarse, vuelve la anterior.
"""
from __future__ import annotations

import base64
import contextlib
import os
import plistlib
import subprocess
import time

from . import acceso_almacenamiento, almacenamiento_config, cuarentena, gestor_antiguo, idioma, ordenes_antiguas, rutas, servidor_motor_control, util

VERSION_CONTRATO = 1
FIJAS = ("mcode-servidor", "modelos-vigilante", "modelos-autodetectar", "modelos-reposo")
# Solo existen si la persona conectó esa herramienta o las instaló una versión anterior: se ponen al día, no se crean.
INSTANCIAS = {tarea: instancia for instancia, tarea in servidor_motor_control.SERVICIOS.items() if instancia != "mcode"}
OTRAS = ("brida-red",)
# Tareas de versiones anteriores que Brida ya no usa, con el argumento que las distingue: se retiran al poner al día.
SOBRANTES = {"modelos-vigilante-llavero": "--vigilar-llavero"}
PLAZO_LAUNCHCTL_S = 20
ESPERA_SALIDA_S = 12.0
PASO_ESPERA_S = 0.1


class ErrorAgentes(RuntimeError):
    """launchd no aceptó un cambio."""


# --- launchd -------------------------------------------------------------------------------------------------------

def _launchctl(*orden: str) -> subprocess.CompletedProcess:
    try:
        return subprocess.run(["launchctl", *orden], capture_output=True, text=True, timeout=PLAZO_LAUNCHCTL_S,
                              check=False)
    except (OSError, subprocess.SubprocessError) as exc:
        return subprocess.CompletedProcess(["launchctl", *orden], 124, "", type(exc).__name__)


def _dominio() -> str:
    return f"gui/{os.getuid()}"


def _cargada(etiqueta: str) -> bool:
    return _launchctl("print", f"{_dominio()}/{etiqueta}").returncode == 0


def _bajar(etiqueta: str) -> None:
    """Descarga la tarea y espera a que launchd la suelte: cargar otra antes duplicaría el proceso."""
    baja = _launchctl("bootout", f"{_dominio()}/{etiqueta}")
    limite = time.monotonic() + ESPERA_SALIDA_S
    while _cargada(etiqueta):
        if time.monotonic() >= limite:
            raise ErrorAgentes(f"{etiqueta}: bootout {baja.returncode}")
        time.sleep(PASO_ESPERA_S)


def _subir(etiqueta: str) -> None:
    alta = acceso_almacenamiento._bootstrap_con_reintentos(
        lambda orden: _launchctl(*orden), os.getuid(), ruta_plist(etiqueta), time.sleep)
    if not _cargada(etiqueta):
        detalle = (alta.stderr or alta.stdout or "").strip() if alta else ""
        raise ErrorAgentes(f"{etiqueta}: bootstrap {alta.returncode if alta else '?'} {detalle}".strip())


# --- Archivos ------------------------------------------------------------------------------------------------------

def ruta_plist(etiqueta: str) -> str:
    return os.path.join(rutas.AGENTES, f"{etiqueta}.plist")


def _bytes(ruta: str) -> bytes | None:
    try:
        with open(ruta, "rb") as archivo:
            return archivo.read()
    except OSError:
        return None


def _leer(etiqueta: str) -> dict | None:
    crudo = _bytes(ruta_plist(etiqueta))
    try:
        datos = plistlib.loads(crudo) if crudo else None
    except (ValueError, plistlib.InvalidFileException):
        return None
    return datos if isinstance(datos, dict) else None


def _al_dia(etiqueta: str, deseado: dict) -> bool:
    """Dice lo que debe y launchd lo cargará la próxima vez que se inicie sesión."""
    return _leer(etiqueta) == deseado and not cuarentena.tiene(ruta_plist(etiqueta))


def _dejar(ruta: str, contenido: bytes | None) -> None:
    """Deja el archivo con ese contenido, o sin archivo si es None."""
    if contenido is not None:
        acceso_almacenamiento._escribir_atomico_bytes(ruta, contenido)
        os.chmod(ruta, 0o644)
    elif os.path.lexists(ruta):
        os.unlink(ruta)


# --- Cambios sin terminar --------------------------------------------------------------------------------------------

# `ESPERA`: en uso, cortado a medias o pedido por otra parte de Brida; lo repite el vigilante. `FALLO`: launchd no lo
# aceptó; repetirlo cada minuto reiniciaría el servicio sin parar, así que espera a que se abra Brida. `RELEVO`: se está
# descargando para volver a cargarlo; si algo lo corta ahí, no está parado porque lo quisiera la persona.
ESPERA, FALLO, RELEVO = "espera", "fallo", "relevo"


def _ruta_pendientes() -> str:
    return os.path.join(os.path.dirname(rutas.PARADAS_DELIBERADAS), "agentes-pendientes.json")


def pendientes() -> dict[str, str]:
    datos = util.leer_json(_ruta_pendientes(), {})
    return datos if isinstance(datos, dict) else {}


def _anotar(estado: str | None, *etiquetas: str) -> None:
    """Deja esas etiquetas con ese estado, o sin nada pendiente si es None. Volver a esperar no borra que un relevo quedó sin
    terminar: es lo que distingue un servicio cortado de uno que paró la persona."""
    ruta = _ruta_pendientes()
    with util.cerrojo(ruta + ".lock"):
        antes = pendientes()
        ahora = {e: v for e, v in antes.items() if e not in etiquetas}
        if estado is not None:
            ahora |= {e: RELEVO if estado == ESPERA and antes.get(e) in (RELEVO, FALLO) else estado for e in etiquetas}
        if ahora == antes:
            return
        if ahora:
            util.guardar_json(ruta, ahora)
        else:
            os.unlink(ruta)


def heredada(etiqueta: str) -> str | None:
    """La etiqueta que usaban las versiones anteriores para esa misma tarea."""
    if not etiqueta.startswith(rutas.ETIQUETA + "."):
        return None
    return rutas.etiqueta_heredada(etiqueta[len(rutas.ETIQUETA) + 1:])


# --- Qué debe haber ------------------------------------------------------------------------------------------------

def _lanzador() -> list[str]:
    """«Acceso almacenamiento», que lleva el permiso de macOS para los discos externos, si está instalado."""
    ruta = rutas.acceso_instalado()
    return [ruta] if os.path.isfile(ruta) else []


def _tarea(nombre: str, *orden: str, **claves) -> dict:
    registro = os.path.join(rutas.LOGS_SERVICIOS, f"{nombre}.log")
    return {"Label": f"{rutas.ETIQUETA}.{nombre}",
            "ProgramArguments": [*_lanzador(), rutas.orden_propia(orden[0]), *orden[1:]],
            "EnvironmentVariables": {"HOME": rutas.H, "PATH": rutas.PATH_COMPLETO},
            "ProcessType": "Background", "RunAtLoad": True,
            "StandardOutPath": registro, "StandardErrorPath": registro, **claves}


def _vigiladas(nombre: str) -> list[str]:
    """Lo que dispara la detección. Con el almacenamiento sin conectar se conserva lo instalado: esas rutas volverán."""
    raiz = rutas.NVME   # leerla resuelve el almacenamiento: `RAICES_ERROR` solo vale después
    if rutas.RAICES_ERROR or rutas.es_marcador_no_montado(raiz):
        for etiqueta in filter(None, (f"{rutas.ETIQUETA}.{nombre}", rutas.etiqueta_heredada(nombre))):
            previas = (_leer(etiqueta) or {}).get("WatchPaths")
            if isinstance(previas, list) and previas:
                return previas
        modelos = []
    else:
        modelos = [os.path.join(raiz, "models"), rutas.HF_HUB]
    return list(dict.fromkeys([*modelos, os.path.join(rutas.H, ".config/modelos-locales/rutas.env"), rutas.OVERRIDES]))


def _gestor(nombre: str, *argumentos: str) -> dict:
    return _tarea(nombre, "mcode-servidor", *argumentos, KeepAlive={"SuccessfulExit": False}, ThrottleInterval=10)


def deseada(nombre: str) -> dict:
    if nombre == "mcode-servidor":
        return _gestor(nombre)
    if nombre in INSTANCIAS:
        return _gestor(nombre, "--instancia", INSTANCIAS[nombre])
    if nombre == "modelos-vigilante":
        return _tarea(nombre, nombre, StartInterval=60, LowPriorityIO=True)
    if nombre == "modelos-autodetectar":
        return _tarea(nombre, "modelos-sincronizar", StartInterval=1800, ThrottleInterval=60,
                      WatchPaths=_vigiladas(nombre))
    if nombre == "modelos-reposo":
        return _tarea(nombre, "modelos-control", "reposo", "30", StartInterval=300)
    if nombre == "brida-red":
        return _tarea(nombre, nombre, StartInterval=15)
    raise KeyError(nombre)


def _puerto(nombre: str) -> int | None:
    """El puerto donde preguntar si la tarea está atendiendo a alguien; None si se puede relanzar siempre."""
    instancia = "mcode" if nombre == "mcode-servidor" else INSTANCIAS.get(nombre)
    if instancia is None:
        return None
    from .estado import instancias
    return (instancias().get(instancia) or (None,))[0]


def _en_uso(puerto: int | None) -> bool:
    return puerto is not None and acceso_almacenamiento.puerto_en_uso(puerto)


# --- Publicar una tarea --------------------------------------------------------------------------------------------

def publicar(deseado: dict, *, puerto: int | None = None, encender: bool = True) -> dict:
    """Deja instalada y cargada la tarea `deseado`, sin reescribir lo que ya es correcto. Con `encender=False`, la que no
    está cargada se actualiza y se queda sin cargar.

    Devuelve `{etiqueta, resultado, detalle}`; `resultado` es `al_dia`, `cargada` (estaba instalada y launchd la había
    soltado), `actualizada`, `aplazada` (está en uso), `parada` (la persona la detuvo: se actualiza sin arrancarla) o
    `error`, y entonces queda como estaba.
    """
    etiqueta = deseado["Label"]
    antigua = heredada(etiqueta)

    def fila(resultado: str, detalle: str | None = None) -> dict:
        return {"etiqueta": etiqueta, "resultado": resultado, "detalle": detalle}

    ruta = ruta_plist(etiqueta)
    ruta_antigua = ruta_plist(antigua) if antigua else None
    try:
        with rutas.cerrojo_servicio(etiqueta):
            # Con un cambio sin terminar, launchd puede seguir con el archivo anterior aunque el de ahora sea correcto.
            pendiente = etiqueta in pendientes()
            correcta = _leer(etiqueta) == deseado
            if correcta:   # solo a la que dice lo que debe; la que no, se escribe de nuevo entera
                cuarentena.quitar(ruta)
            hay_antigua = bool(ruta_antigua) and os.path.lexists(ruta_antigua)
            parada = rutas.hay_parada_deliberada(etiqueta) or not (encender or _cargada(etiqueta))
            if correcta and not hay_antigua and not pendiente:
                if parada or _cargada(etiqueta):
                    return fila("al_dia")
                _subir(etiqueta)
                return fila("cargada")
            _anotar(ESPERA, etiqueta)
            if acceso_almacenamiento.respondiendo(puerto):
                return fila("aplazada")
            # Una con cuarentena que no es la esperada no vuelve: launchd no la cargaba y no se sabe de quién es.
            previos = {r: None if cuarentena.tiene(r) else _bytes(r) for r in (ruta, ruta_antigua) if r}
            sobran = [e for e in (antigua if hay_antigua else None, etiqueta if pendiente or not correcta else None)
                      if e and _cargada(e)]
            parada = parada or bool(antigua and rutas.hay_parada_deliberada(antigua))
            try:
                if not correcta:
                    _dejar(ruta, plistlib.dumps(deseado))
                if not parada:
                    _anotar(RELEVO, etiqueta)
                for cargada in sobran:
                    _bajar(cargada)
                if not parada and not _cargada(etiqueta):
                    _subir(etiqueta)
            except (ErrorAgentes, OSError) as exc:
                _restaurar(previos, sobran)
                _anotar(FALLO, etiqueta)
                return fila("error", str(exc))
            if hay_antigua:
                _dejar(ruta_antigua, None)
                if rutas.hay_parada_deliberada(antigua):
                    rutas.marcar_parada_deliberada(etiqueta)
                    rutas.olvidar_parada_deliberada(antigua)
            _anotar(None, etiqueta)
            return fila("parada" if parada else "actualizada")
    except rutas.ServicioEnCurso:
        _anotar(ESPERA, etiqueta)
        return fila("aplazada")
    except (ErrorAgentes, OSError, rutas.MarcasIlegibles) as exc:
        return fila("error", str(exc))


def _restaurar(previos: dict[str, bytes | None], cargadas: list[str]) -> None:
    for ruta, contenido in previos.items():
        try:
            _dejar(ruta, contenido)
        except OSError:
            continue
    for etiqueta in cargadas:
        if not _cargada(etiqueta):
            _launchctl("bootstrap", _dominio(), ruta_plist(etiqueta))


def _servicios_instalados() -> list[tuple[dict, int | None]]:
    """Los servicios que crearon otras partes de Brida y siguen instalados, como deberían estar ahora."""
    from . import imagen, unificada_control
    pares = []
    for ident, modelo in sorted(imagen.catalogo().items()):
        etiqueta, puerto = imagen.PREFIJO + ident, modelo.get("puerto")
        if puerto and any(os.path.isfile(ruta_plist(e)) for e in (etiqueta, heredada(etiqueta))):
            pares.append((plistlib.loads(imagen._plist(ident, int(puerto))), int(puerto)))
    unificada = unificada_control.plist_al_dia() if unificada_control._ejecutable_disponible() else None
    if unificada:
        # La API local no genera nada por sí misma: está ocupada cuando lo está el gestor al que reenvía.
        pares.append((plistlib.loads(unificada), _puerto("mcode-servidor")))
    return pares


# --- Órdenes -------------------------------------------------------------------------------------------------------

def _encender(etiqueta: str) -> bool:
    """La API local se para descargándola de launchd: si no está cargada, la persona la quiere parada hasta que inicie
    sesión, salvo que la dejara así un relevo sin terminar."""
    from . import unificada_control
    return etiqueta != unificada_control.ETIQUETA or pendientes().get(etiqueta) in (RELEVO, FALLO)


def _motivo_ubicacion() -> str | None:
    app = rutas.app_contenedora()
    if app is None:
        return "codigo"
    return None if os.path.dirname(app) in rutas.CARPETAS_APLICACIONES else "ubicacion"


def _marca_retiradas() -> str:
    """Recuerda que la persona retiró las tareas. Junto a las paradas a propósito, que están siempre en el Mac."""
    return os.path.join(os.path.dirname(rutas.PARADAS_DELIBERADAS), "agentes-retirados.json")


def _retiradas() -> bool:
    """Lo retirado con el interruptor se queda así. Lo retirado para desinstalar solo vale para la Brida que se iba a
    borrar: quien la instala de nuevo quiere sus tareas."""
    ruta = _marca_retiradas()
    if not os.path.lexists(ruta):
        return False
    marca = util.leer_json(ruta)
    return not (isinstance(marca, dict) and marca.get("desinstalada") and marca["desinstalada"] != rutas.instalacion_de_la_app())


# --- Lo retirado, para poder volver atrás ------------------------------------------------------------------------------

def _ruta_por_reponer() -> str:
    return os.path.join(os.path.dirname(rutas.PARADAS_DELIBERADAS), "agentes-por-reponer.json")


def _por_reponer() -> dict:
    datos = util.leer_json(_ruta_por_reponer(), {})
    return datos if isinstance(datos, dict) else {}


def _guardar_por_reponer(datos: dict) -> None:
    if datos.get("servicios") or datos.get("enlaces"):
        util.guardar_json(_ruta_por_reponer(), datos, 0o600)
    else:
        with contextlib.suppress(FileNotFoundError):
            os.unlink(_ruta_por_reponer())


def _turno_por_reponer():
    return util.cerrojo(_ruta_por_reponer() + ".lock")


def _vigente(etiqueta: str) -> str:
    """La etiqueta que usa esta Brida para una tarea que puede llevar la de versiones anteriores."""
    antigua = rutas.ETIQUETA_HEREDADA
    return rutas.ETIQUETA + etiqueta.removeprefix(antigua) if antigua and etiqueta.startswith(antigua + ".") else etiqueta


def _recordar(etiquetas: list[str], todo: bool) -> None:
    """Guarda cómo está lo que se va a retirar. Retirar dos veces seguidas suma: lo que ya no está sigue guardado.

    Las tareas fijas no hacen falta: Brida las crea siempre."""
    solas = {f"{rutas.ETIQUETA}.{nombre}" for nombre in (*FIJAS, *SOBRANTES)}
    with _turno_por_reponer():
        datos = _por_reponer()
        servicios = datos.setdefault("servicios", {})
        for etiqueta in etiquetas:
            contenido = _bytes(ruta_plist(etiqueta))
            if contenido is not None and etiqueta not in servicios and _vigente(etiqueta) not in solas:
                servicios[etiqueta] = {"plist": base64.b64encode(contenido).decode("ascii"),
                                       "cargada": _cargada(etiqueta) or pendientes().get(etiqueta) == RELEVO}
        if todo and not datos.get("enlaces"):
            puestos = {"gestor": gestor_antiguo.puesto(), "ordenes": ordenes_antiguas.puestos()}
            if any(any(p.values()) for p in puestos.values()):
                datos["enlaces"] = {**puestos, "instalacion": rutas.instalacion_de_la_app()}
        _guardar_por_reponer(datos)


def _reponer_retiradas() -> tuple[set[str], list[dict]]:
    """Devuelve a su sitio lo que guardó `_recordar`. Lo que no se pueda sigue guardado y se repite en la pasada siguiente.

    Da las etiquetas que quedan por publicar, que son las que `asegurar` pone al día y carga, y una fila por cada fallo."""
    if not os.path.lexists(_ruta_por_reponer()):
        return set(), []
    from . import imagen, unificada_control
    por_publicar, fallos = set(), []
    con_publicar = {unificada_control.ETIQUETA, *(f"{rutas.ETIQUETA}.{nombre}" for nombre in (*INSTANCIAS, *OTRAS))}
    with _turno_por_reponer():
        datos = _por_reponer()
        servicios = datos.get("servicios") or {}
        for etiqueta, previo in list(servicios.items()):
            vigente, ruta = _vigente(etiqueta), ruta_plist(etiqueta)
            de_imagen = vigente.startswith(imagen.PREFIJO)
            try:
                if de_imagen and vigente.removeprefix(imagen.PREFIJO) not in imagen.catalogo():
                    pass   # la persona ha borrado el modelo entretanto
                elif de_imagen or vigente in con_publicar:
                    if not os.path.lexists(ruta):   # si está, lo ha vuelto a poner ella
                        if previo["cargada"]:
                            _anotar(RELEVO, vigente)
                        _dejar(ruta, base64.b64decode(previo["plist"]))
                        por_publicar.add(vigente)
                else:
                    if not os.path.lexists(ruta):
                        _dejar(ruta, base64.b64decode(previo["plist"]))
                    if previo["cargada"] and not _cargada(etiqueta) and not rutas.hay_parada_deliberada(etiqueta):
                        _subir(etiqueta)
            except (ErrorAgentes, OSError) as exc:
                fallos.append({"etiqueta": etiqueta, "resultado": "error", "detalle": str(exc)})
                continue
            del servicios[etiqueta]
        if enlaces := datos.get("enlaces"):
            # Las copias que dejó una Brida anterior son nuevas para la que se instala después, pero no para la misma.
            misma = enlaces["instalacion"] == rutas.instalacion_de_la_app()
            with contextlib.suppress(OSError):
                gestor_antiguo.reponer(enlaces["gestor"], con_relevadas=misma)
                ordenes_antiguas.reponer(enlaces["ordenes"], con_relevadas=misma)
                del datos["enlaces"]
        _guardar_por_reponer(datos)
    return por_publicar, fallos


def olvidar(etiqueta: str) -> None:
    """La persona acaba de decidir sobre ese servicio: ni se termina lo que tenía a medias ni vuelve lo que se retiró."""
    _anotar(None, etiqueta)
    if os.path.lexists(_ruta_por_reponer()):
        with _turno_por_reponer():
            datos = _por_reponer()
            if (datos.get("servicios") or {}).pop(etiqueta, None):
                _guardar_por_reponer(datos)


def _sobre(estado: str, *, error: dict | None = None, detalle: str | None = None, **campos) -> dict:
    return {"version_contrato": VERSION_CONTRATO, "estado": estado, "activas": not _retiradas(), "error": error,
            "detalle": detalle, **campos}


def _retirar_sobrantes() -> list[dict]:
    """Descarga y borra las tareas de `SOBRANTES`: su orden ya no existe y launchd la relanzaría sin parar."""
    tareas = []
    for nombre, argumento in SOBRANTES.items():
        for etiqueta in filter(None, (f"{rutas.ETIQUETA}.{nombre}", rutas.etiqueta_heredada(nombre))):
            orden = (_leer(etiqueta) or {}).get("ProgramArguments")
            if not isinstance(orden, list) or argumento not in orden:
                continue
            resultado, detalle = "retirada", None
            try:
                if _cargada(etiqueta):
                    _bajar(etiqueta)
                _dejar(ruta_plist(etiqueta), None)
            except (ErrorAgentes, OSError) as exc:
                resultado, detalle = "error", str(exc)
            tareas.append({"etiqueta": etiqueta, "resultado": resultado, "detalle": detalle})
    return tareas


def _nombres() -> list[str]:
    opcionales = [n for n in (*INSTANCIAS, *OTRAS) if os.path.isfile(ruta_plist(rutas.etiqueta_servicio(n)))]
    return [*FIJAS, *opcionales]


def estado() -> dict:
    """Solo lee: qué tareas hay y si launchd las tiene cargadas con el código de esta Brida."""
    tareas = []
    for nombre in _nombres():
        etiqueta = rutas.etiqueta_servicio(nombre)
        instalada = _leer(etiqueta)
        tareas.append({"id": nombre, "etiqueta": etiqueta, "instalada": instalada is not None,
                       "al_dia": _al_dia(etiqueta, deseada(nombre)), "cargada": instalada is not None and _cargada(etiqueta),
                       "parada": rutas.hay_parada_deliberada(etiqueta)})
    motivo = _motivo_ubicacion()
    if motivo == "ubicacion":
        return _sobre("ubicacion", tareas=tareas, detalle=idioma.texto("agentes_ubicacion"))
    if motivo is None and not _retiradas() and (
            pendientes() or os.path.lexists(_ruta_por_reponer())
            or not all(t["al_dia"] and (t["cargada"] or t["parada"]) for t in tareas)):
        return _sobre("pendiente", tareas=tareas)
    return _sobre("ok", tareas=tareas)


def _anotar_cambio_de_almacen() -> None:
    """Si la persona ha elegido otras carpetas, los gestores de motores y la detección siguen con las que leyeron al
    arrancar: los deja en espera de relanzarse cuando nadie los use.

    Compara lo elegido, no lo que está montado: desconectar un disco no relanza nada."""
    config = almacenamiento_config.cargar()
    elegido = {"raices": util.leer_json(rutas.RAICES_CONFIG, {}),
               "troncal": config.get("troncal"), "adicionales": config.get("adicionales")}
    ruta = os.path.join(os.path.dirname(rutas.PARADAS_DELIBERADAS), "agentes-almacen.json")
    anterior = util.leer_json(ruta)
    if anterior == elegido:
        return
    if anterior is not None:
        etiquetas = [f"{rutas.ETIQUETA}.{nombre}" for nombre in ("mcode-servidor", *INSTANCIAS, "modelos-autodetectar")]
        _anotar(ESPERA, *(e for e in etiquetas if os.path.isfile(ruta_plist(e))))
    util.guardar_json(ruta, elegido)


def _anotar_cambio_de_version() -> None:
    """Tras actualizar Brida, los gestores de motores y la API local siguen con el programa anterior en memoria: los deja en
    espera de relanzarse cuando no respondan a nadie. Los servicios de modelo y de imagen no: ya son el motor."""
    from . import unificada_control
    instalada = rutas.instalacion_de_la_app()
    ruta = os.path.join(os.path.dirname(rutas.PARADAS_DELIBERADAS), "agentes-version.json")
    if instalada is None or util.leer_json(ruta) == {"instalacion": instalada}:
        return
    etiquetas = [f"{rutas.ETIQUETA}.{nombre}" for nombre in ("mcode-servidor", *INSTANCIAS)]
    etiquetas.append(unificada_control.ETIQUETA)
    _anotar(ESPERA, *(e for e in etiquetas if os.path.isfile(ruta_plist(e))))
    util.guardar_json(ruta, {"instalacion": instalada})


def _perdidas() -> set[str]:
    """Las tareas fijas que alguien ha borrado o que macOS ha soltado sin que la persona las parase. La que macOS rechaza se
    deja para la próxima vez que se abra Brida."""
    rechazadas = {e for e, estado in pendientes().items() if estado == FALLO}
    etiquetas = [e for nombre in FIJAS if (e := f"{rutas.ETIQUETA}.{nombre}") not in rechazadas]
    return {e for e in etiquetas if not os.path.isfile(ruta_plist(e))
            or not (rutas.hay_parada_deliberada(e) or _cargada(e))}


def _tarea_que_abre(argumentos: list[str]) -> str | None:
    """La etiqueta de la tarea instalada que ejecuta la copia antigua del gestor con esos argumentos."""
    try:
        archivos = sorted(f for f in os.listdir(rutas.AGENTES) if f.endswith(".plist"))
    except FileNotFoundError:
        return None
    for archivo in archivos:
        etiqueta = archivo.removesuffix(".plist")
        orden = (_leer(etiqueta) or {}).get("ProgramArguments")
        if isinstance(orden, list) and gestor_antiguo.ruta() in orden \
                and orden[orden.index(gestor_antiguo.ruta()) + 1:] == argumentos:
            return etiqueta
    return None


def _relevar_gestor_antiguo() -> dict | None:
    """Pasa al gestor de esta Brida a quien usaba la copia de una anterior.

    Devuelve `{ruta, copia}` cuando la sustituye y `{ruta, fallo}` si no puede; `sin_relanzar` dice por qué no se pudo
    mirar quién la tenía abierta. Nunca lanza por eso: las demás tareas de la pasada no dependen de este relevo."""
    try:
        hecho = gestor_antiguo.sustituir()
    except OSError as error:
        return {"ruta": gestor_antiguo.ruta(), "fallo": f"{type(error).__name__}: {error}"}
    try:
        _relanzar_a_quien_la_tenia_abierta()
    except (OSError, subprocess.SubprocessError) as error:
        return {**(hecho or {}), "sin_relanzar": f"{type(error).__name__}: {error}"}
    return hecho


def _relanzar_a_quien_la_tenia_abierta() -> None:
    """Cada uno, cuando descansa: se repite en cada pasada hasta que no quede ninguno."""
    propias = {rutas.etiqueta_servicio(n): f"{rutas.ETIQUETA}.{n}" for n in ("mcode-servidor", *INSTANCIAS)}
    abiertos = gestor_antiguo.abiertos()
    for pid, argumentos in abiertos:
        etiqueta = _tarea_que_abre(argumentos)
        if etiqueta in propias:   # `publicar` espera a que descanse, la pasa a su orden y la relanza
            if propias[etiqueta] not in pendientes():
                _anotar(ESPERA, propias[etiqueta])
            continue
        puerto = gestor_antiguo.puerto_de(argumentos)
        relanzable = bool(etiqueta) and _cargada(etiqueta)
        # Al que abrió un programa por su cuenta no lo repone nadie mientras ese programa siga abierto.
        if puerto is None or (acceso_almacenamiento.respondiendo(puerto) if relanzable else _en_uso(puerto)):
            continue
        if relanzable:
            _launchctl("kickstart", "-k", f"{_dominio()}/{etiqueta}")
        else:
            gestor_antiguo.cerrar(pid)
    if not abiertos:
        gestor_antiguo.olvidar_sustitucion()


def reintentar() -> dict | None:
    """Lo que quedó en espera y ya se puede terminar y las tareas que faltan; None si no hay nada. Lo llama el vigilante en
    cada pasada.

    `gestor_antiguo` dice qué pasó con la copia de una Brida anterior, si la había (`_relevar_gestor_antiguo`)."""
    if rutas.aislado():
        return None
    relevo = None
    if _motivo_ubicacion() is None and not _retiradas():   # solo la Brida instalada se queda con las órdenes personales
        ordenes_antiguas.relevar()
        relevo = _relevar_gestor_antiguo()
    propia = f"{rutas.ETIQUETA}.modelos-vigilante"   # descargarla cortaría esta misma pasada antes de volver a cargarla
    hecho = _terminar(salvo={propia})
    return {**(hecho or _sobre("ok", tareas=[])), "gestor_antiguo": relevo} if relevo else hecho


def _terminar(salvo: set[str] = frozenset()) -> dict | None:
    if rutas.aislado() or _motivo_ubicacion() is not None or _retiradas():
        return None
    _anotar_cambio_de_almacen()
    _anotar_cambio_de_version()
    faltan = ({e for e, estado in pendientes().items() if estado in (ESPERA, RELEVO)} | _perdidas()) - salvo
    return asegurar(solo=faltan) if faltan or os.path.lexists(_ruta_por_reponer()) else None


def reponer() -> dict:
    """Lo mismo que `reintentar`, con el vigilante incluido: lo pide la barra cada poco, porque nadie más puede reponerlo. No
    insiste con lo que macOS rechazó, que obligaría a cerrar cada vez un gestor que funciona."""
    if rutas.aislado():
        raise ValueError("las tareas en segundo plano no se registran en modo de prueba")
    if _motivo_ubicacion() is None and not _retiradas():
        acceso_almacenamiento.comprobar_apertura()   # decide si las tareas llevan delante el auxiliar
        propias = {nombre: f"{rutas.ETIQUETA}.{nombre}" for nombre in FIJAS}
        _anotar(ESPERA, *(e for nombre, e in propias.items()
                          if pendientes().get(e) != FALLO and _leer(e) is not None and not _al_dia(e, deseada(nombre))))
    return _terminar() or _sobre("ok", tareas=[])


def _esperar_gestor(instancia: str) -> bool:
    """El alta en launchd precede a la escucha. El gestor puede publicar otro puerto al arrancar."""
    from . import puertos_gestores
    limite = time.monotonic() + ESPERA_SALIDA_S
    while True:
        salud = servidor_motor_control._salud(puertos_gestores.puerto(instancia)) or {}
        if salud.get("status") == "ok" and salud.get("instancia") == instancia:
            return True
        if time.monotonic() >= limite:
            return False
        time.sleep(PASO_ESPERA_S)


def _publicar_por_turnos(pares: list[tuple[dict, int | None]], solo: set[str] | None) -> list[dict]:
    gestores = {f"{rutas.ETIQUETA}.{nombre}": instancia
                for instancia, nombre in servidor_motor_control.SERVICIOS.items()}
    # Un fallo de la pasada anterior no autoriza a parar los demás en la del vigilante.
    fallidos = {e for e, estado in pendientes().items() if e in gestores and estado == FALLO}
    bloqueado = bool(fallidos and solo is not None)
    tareas = []
    for deseado, puerto in sorted(pares, key=lambda par: par[0]["Label"] not in fallidos):
        etiqueta = deseado["Label"]
        if solo is not None and etiqueta not in solo:
            continue
        instancia = gestores.get(etiqueta)
        if instancia and bloqueado:
            tareas.append({"etiqueta": etiqueta, "resultado": "aplazada", "detalle": None})
            continue
        tarea = publicar(deseado, puerto=puerto, encender=_encender(etiqueta))
        tareas.append(tarea)
        if not instancia:
            continue
        if tarea["resultado"] in ("actualizada", "cargada") and not _esperar_gestor(instancia):
            _anotar(FALLO, etiqueta)
            tarea.update(resultado="error", detalle=idioma.texto("agentes_sin_respuesta"))
        if tarea["resultado"] == "error":
            bloqueado = True
    return tareas


def asegurar(solo: set[str] | None = None) -> dict:
    """Registra las tareas que falten y pone al día las instaladas, o solo las de `solo`. Se puede repetir sin efecto."""
    if rutas.aislado():
        raise ValueError("las tareas en segundo plano no se registran en modo de prueba")
    if _retiradas():
        return _sobre("retiradas", tareas=[])
    motivo = _motivo_ubicacion()
    if motivo is not None:
        return _sobre(motivo, tareas=[], detalle=idioma.texto("agentes_ubicacion") if motivo == "ubicacion" else None)
    os.makedirs(rutas.LOGS_SERVICIOS, exist_ok=True)
    os.makedirs(os.path.dirname(rutas.OVERRIDES), exist_ok=True)   # launchd no vigila un archivo sin su carpeta
    with util.cerrojo(os.path.join(rutas.LOGS_SERVICIOS, "agentes.lock"), no_bloqueante=True) as turno:
        if not turno.adquirido:   # la app y la barra lo piden a la vez al abrirse: basta con una pasada
            return _sobre("en_curso", tareas=[])
        with contextlib.suppress(FileNotFoundError):   # si aún está, es de una Brida que se desinstaló
            os.unlink(_marca_retiradas())
        _anotar_cambio_de_almacen()
        _anotar_cambio_de_version()
        aviso = None
        if not _lanzador() or acceso_almacenamiento.por_renovar() == "desfasado":
            try:
                acceso_almacenamiento.asegurar_auxiliar()
            except (acceso_almacenamiento.ErrorAuxiliar, OSError, subprocess.SubprocessError) as exc:
                aviso = str(exc)
        if not acceso_almacenamiento.comprobar_apertura():   # antes de componer las tareas, que lo llevan delante
            aviso = acceso_almacenamiento.aviso_app_alterada()
        repuestas, sin_reponer = _reponer_retiradas()
        pares = [(deseada(nombre), _puerto(nombre)) for nombre in _nombres()] + _servicios_instalados()
        vigentes = {deseado["Label"] for deseado, _ in pares}
        _anotar(None, *(pendientes().keys() - vigentes))   # de servicios que ya no existen
        tareas = _publicar_por_turnos(pares, None if solo is None else solo | repuestas)
        tareas += sin_reponer
        if solo is None:
            tareas += _retirar_sobrantes()
    fallidas = [t for t in tareas if t["resultado"] == "error"]
    error = {"codigo": "launchd", "mensaje": idioma.texto(
        "agentes_fallo", tareas=", ".join(t["etiqueta"] for t in fallidas))} if fallidas else None
    incompleta = os.path.lexists(_ruta_por_reponer())
    return _sobre("error" if fallidas else "pendiente" if incompleta else "ok", error=error, tareas=tareas, detalle=aviso)


def anadir(nombre: str) -> dict | None:
    """Registra la tarea de una herramienta que la persona empieza a usar; desde entonces se mantiene con las demás. None si
    aquí no se registran tareas."""
    if rutas.aislado() or rutas.home_ajeno() or _retiradas() or _motivo_ubicacion() is not None:
        return None
    os.makedirs(rutas.LOGS_SERVICIOS, exist_ok=True)
    return publicar(deseada(nombre), puerto=_puerto(nombre))


def activar() -> dict:
    """La persona vuelve a querer las tareas que había retirado: vuelven todas, como estaban."""
    with contextlib.suppress(FileNotFoundError):
        os.unlink(_marca_retiradas())
    return asegurar()


def _de_brida(archivo: str) -> bool:
    """Si es una tarea que instaló Brida: por su etiqueta y porque ejecuta una orden suya."""
    from . import unificada_control
    etiqueta = archivo.removesuffix(".plist")
    if etiqueta == unificada_control.ETIQUETA or etiqueta.startswith(rutas.ETIQUETA + "."):
        return True
    if not rutas.ETIQUETA_HEREDADA or not etiqueta.startswith(rutas.ETIQUETA_HEREDADA + "."):
        return False
    orden = (_leer(etiqueta) or {}).get("ProgramArguments")
    return isinstance(orden, list) and any(
        isinstance(x, str) and os.path.isfile(rutas.orden_propia(os.path.basename(x)))
        and os.path.isabs(x) and os.path.basename(os.path.dirname(x)) == "bin" for x in orden[:3])


def _puertos(todo: bool) -> dict[str, int]:
    """Etiqueta y puerto de lo que se va a retirar y puede estar atendiendo a alguien."""
    puertos = {rutas.etiqueta_servicio(n): _puerto(n) for n in ("mcode-servidor", *INSTANCIAS)
               if os.path.isfile(ruta_plist(rutas.etiqueta_servicio(n)))}
    if todo:
        puertos |= {deseado["Label"]: puerto for deseado, puerto in _servicios_instalados()}
        for servicio in (util.leer_json(rutas.SERVICIOS, {}) or {}).values():
            if isinstance(servicio, dict) and servicio.get("servicio") and servicio.get("puerto"):
                puertos[servicio["servicio"]] = int(servicio["puerto"])
    return {etiqueta: puerto for etiqueta, puerto in puertos.items() if puerto}


def _cerrar_red_local() -> dict | None:
    """El error, si la puerta a la red local sigue abierta o no se ha podido comprobar."""
    from . import red_local
    try:
        return red_local.cerrar()["error"]
    except (OSError, ValueError, subprocess.SubprocessError):
        return {"codigo": "parar", "mensaje": idioma.texto("red_local_no_cierra")}


def retirar(todo: bool = False, *, confirmado: bool = False) -> dict:
    """Descarga y borra las tareas de Brida; con `todo`, también los servicios de modelos (antes de desinstalarla).

    Si algo está respondiendo a alguien no se retira nada hasta que la persona lo confirme: `estado` es `en_uso`. Con `todo` se
    cierra antes la red local, que es un proceso suelto: sin Brida nadie podría cerrarla. Si no se puede, no se retira nada.
    """
    if rutas.aislado():
        raise ValueError("las tareas en segundo plano no se retiran en modo de prueba")
    os.makedirs(rutas.LOGS_SERVICIOS, exist_ok=True)
    with util.cerrojo(os.path.join(rutas.LOGS_SERVICIOS, "agentes.lock"), plazo_s=30) as turno:
        if not turno.adquirido:
            return _sobre("en_curso", tareas=[])
        ocupadas = [] if confirmado else [e for e, puerto in _puertos(todo).items() if _en_uso(puerto)]
        if ocupadas:
            return _sobre("en_uso", tareas=[{"etiqueta": e, "resultado": "en_uso", "detalle": None} for e in ocupadas])
        if todo and (fallo := _cerrar_red_local()):
            return _sobre("error", error=fallo, tareas=[])
        propias = {f"{prefijo}.{nombre}.plist" for nombre in (*FIJAS, *INSTANCIAS, *OTRAS, *SOBRANTES)
                   for prefijo in (rutas.ETIQUETA, rutas.ETIQUETA_HEREDADA) if prefijo}
        try:
            archivos = sorted(f for f in os.listdir(rutas.AGENTES) if f.endswith(".plist"))
        except FileNotFoundError:
            archivos = []
        etiquetas = [f.removesuffix(".plist") for f in archivos if f in propias or (todo and _de_brida(f))]
        _recordar(etiquetas, todo)
        # La marca va antes: si algo falla a medias, el siguiente arranque no las vuelve a registrar.
        util.guardar_json(_marca_retiradas(), {"retiradas_el": time.strftime("%F %T"),
                                               "desinstalada": rutas.instalacion_de_la_app() if todo else None})
        if todo:
            ordenes_antiguas.retirar_enlaces()
            gestor_antiguo.retirar_enlace()
        tareas = []
        for etiqueta in etiquetas:
            try:
                if _cargada(etiqueta):
                    _bajar(etiqueta)
                _dejar(ruta_plist(etiqueta), None)
                _anotar(None, etiqueta)
                tareas.append({"etiqueta": etiqueta, "resultado": "retirada", "detalle": None})
            except (ErrorAgentes, OSError) as exc:
                tareas.append({"etiqueta": etiqueta, "resultado": "error", "detalle": str(exc)})
    fallidas = [t["etiqueta"] for t in tareas if t["resultado"] == "error"]
    error = {"codigo": "launchd", "mensaje": idioma.texto("agentes_retirada_fallo", tareas=", ".join(fallidas))} \
        if fallidas else None
    return _sobre("error" if fallidas else "ok", error=error, tareas=tareas)


def despachar(argv: list[str]) -> dict:
    """`agentes estado|asegurar|reponer|activar|retirar|desinstalar --json`; las dos últimas admiten `--confirmado`."""
    match argv[1:]:
        case ["estado", "--json"]:
            return estado()
        case ["asegurar", "--json"]:
            return asegurar()
        case ["reponer", "--json"]:
            return reponer()
        case ["activar", "--json"]:
            return activar()
        case ["retirar", "--json"]:
            return retirar()
        case ["desinstalar", "--json"]:
            return retirar(todo=True)
        case ["retirar", "--confirmado", "--json"]:
            return retirar(confirmado=True)
        case ["desinstalar", "--confirmado", "--json"]:
            return retirar(todo=True, confirmado=True)
    raise ValueError("agentes admite estado|asegurar|activar|retirar|desinstalar [--confirmado] --json")
