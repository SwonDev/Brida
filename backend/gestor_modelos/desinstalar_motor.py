"""Desinstalar un motor: qué se borra, qué pasa con sus modelos y cómo vuelve.

- `motor-desinstalar <motor> --json`: lo que se libera, los modelos que lo usan y con qué seguirán, y lo que deja de
  poderse hacer. No escribe nada.
- `motor-desinstalar --json-stdin`: con la confirmación firmada, lo desinstala. Si algo lo está usando, queda esperando
  y se termina solo cuando quede libre.
- `motor-desinstalar cancelar <motor> --json`: deja de esperar y todo queda como estaba.

Se borran sus versiones, sus entornos, sus cachés y las conversaciones que guardó. No se tocan los modelos, los ajustes,
las medidas, los vetos ni lo que haya en su carpeta que no pusiera Brida.

La entrada de `motores_desinstalados` se escribe antes de borrar y hace de diario: lo que un corte deje a medias, también
al volver a instalarlo, se retoma desde ella (`terminar_pendientes`), y mientras exista nada automático reinstala el motor.
Cada cambio de estado exige el anterior, así que dos procesos a la vez no deshacen uno lo del otro."""

from __future__ import annotations

import contextlib
import errno
import hashlib
import json
import os
import re
import subprocess
import sys
import time

from . import borrado_temporales, idioma, motores, motores_desinstalados as decision, procedencia, rutas, tamano_real, util

VERSION_CONTRATO = 1
ACCION = "motor.desinstalar"
APARTADO = ".desinstalado-"
SONDEO_S, ESPERA_MAX_S = 10, 12 * 3600
EN_CURSO = (decision.ESPERANDO, decision.BORRANDO)
QUITADOS = (*EN_CURSO, decision.HECHO)
# Lo que deja una instalación y no es una versión: etapas, cachés y descargas del propio motor.
RE_RESTO = re.compile(r"\.(?!.*\.json$).+|.+\.incoming|descargas|versiones")


class NoDesinstalable(ValueError):
    def __init__(self, codigo: str, mensaje: str):
        super().__init__(mensaje)
        self.codigo = codigo


# ── Qué se puede desinstalar ──────────────────────────────────────────────────────────────────────────────────
def motivo_no_desinstalable(ident: str, m: dict) -> str | None:
    """Por qué no se ofrece. Solo se quita lo que Brida sabe volver a poner."""
    from . import instalar_motor

    if m.get("requerido") or m.get("necesario"):
        return idioma.texto("motor_no_quitar_necesario")
    if ident in instalar_motor.MANTENEDORES:
        return None
    if m.get("gestion") == "servicio":
        comparte = _dueno_del_programa(ident, m)
        return (idioma.texto("motor_no_quitar_comparte", motor=comparte) if comparte
                else idioma.texto("motor_no_quitar_externo"))
    if m.get("retirado"):
        return idioma.texto("motor_no_quitar_retirado")
    if m.get("gestion") != "registro" or (m.get("origen") or {}).get("tipo") not in motores.TIPOS_ORIGEN:
        return idioma.texto("motor_no_quitar_propio")
    return None


def _comparten(ident: str) -> dict[str, dict]:
    """Los servicios que usan el programa de este motor: dejan de funcionar con él."""
    raiz = motores.carpeta(ident) + os.sep
    return {otro: suyo for otro, suyo in motores.registro().items()
            if otro != ident and suyo.get("gestion") == "servicio"
            and motores.ruta_registro(suyo.get("binario")).startswith(raiz)}


def _dueno_del_programa(ident: str, m: dict) -> str | None:
    """El motor en cuya carpeta vive el programa de este, si no es la suya."""
    binario = motores.ruta_registro(m.get("binario"))
    for otro, suyo in motores.registro().items():
        if otro != ident and suyo.get("gestion") == "registro" and binario.startswith(motores.carpeta(otro) + os.sep):
            return str(suyo.get("nombre") or otro)
    return None


def _raiz(ident: str, m: dict) -> str:
    from . import actualizador_verificable, magnitude_runtime

    if ident == "magnitude":
        return magnitude_runtime.raiz()
    if m.get("gestion") == "actualizador":
        return actualizador_verificable.raiz_de(ident) or motores.carpeta(ident)
    return motores.carpeta(ident)


def _raiz_legada(m: dict) -> str | None:
    """El árbol que dejó un actualizador anterior de Brida. El que esté fuera de su carpeta de motores lo puso la persona."""
    legado = str(m.get("binario_legado") or "")
    if "/actual/" not in legado:
        return None
    raiz = motores.ruta_registro(legado.split("/actual/")[0])
    propias = (os.path.expanduser("~/AI/runtimes"), rutas.RUNTIMES, rutas.RUNTIMES_DEDICADOS)
    return raiz if os.path.dirname(raiz) in propias else None


def _es_version(ruta: str, propias: set[str]) -> bool:
    """¿Es una versión que puso Brida? Lo dicen su registro y el `ORIGEN.txt` que dejan los actualizadores. Que lleve
    dentro el programa no basta: puede ser una compilación de la persona."""
    return os.path.basename(ruta) in propias or procedencia.puesta_por_brida(ruta)


def piezas(ident: str, m: dict) -> tuple[list[str], list[str]]:
    """`(lo que se borra, lo que hay en su carpeta y no es de Brida)`, con rutas exactas y sin seguir enlaces."""
    borra: list[str] = []
    ajeno: list[str] = []
    propias = set(motores._versiones_propias(ident))
    raices = [r for r in (_raiz(ident, m), _raiz_legada(m)) if r]
    for raiz in dict.fromkeys(raices):
        if rutas.inaccesible(raiz) or not os.path.isdir(raiz) or os.path.islink(raiz):
            continue
        if ident == "magnitude":
            borra += [os.path.join(raiz, n) for n in ("cli", ".e") if os.path.lexists(os.path.join(raiz, n))]
            continue
        for nombre in sorted(os.listdir(raiz)):
            ruta = os.path.join(raiz, nombre)
            if nombre in ("actual", "anterior") and os.path.islink(ruta):
                borra.append(ruta)
            elif os.path.isdir(ruta) and not os.path.islink(ruta) and (
                    RE_RESTO.fullmatch(nombre) or _es_version(ruta, propias)):
                borra.append(ruta)
            elif os.path.isdir(ruta) and nombre != "home":
                ajeno.append(ruta)
    from . import conversaciones_disco
    borra += [ruta for c in conversaciones_disco.de_motor(ident) for ruta in conversaciones_disco.borrables(c)]
    return borra, ajeno


# ── Uso ───────────────────────────────────────────────────────────────────────────────────────────────────────
def en_uso(ident: str, m: dict) -> bool:
    """¿Algo lo está usando, o las conversaciones que se borran con él? Sin poder mirarlo se da por usado."""
    from . import conversaciones_disco, generar, trabajos

    if ident in generar.MOTORES and generar.motor_ocupado(ident):
        return True
    for t in trabajos.listar():
        if t.get("tipo") == "instalar_motor" and (t.get("meta") or {}).get("motor") == ident \
                and t.get("estado") not in trabajos.ESTADOS_TERMINALES and trabajos.vivo(t):
            return True
    try:
        procesos = motores._listar_procesos()
    except (OSError, subprocess.SubprocessError):
        return True
    raices = {r for raiz in (_raiz(ident, m), _raiz_legada(m)) if raiz for r in (raiz, os.path.realpath(raiz))}
    # La carpeta de conversaciones puede ser de todas las compilaciones de ese motor, también de una ajena a Brida.
    return any(raiz + os.sep in procesos for raiz in raices) or any(
        conversaciones_disco.en_marcha(c, procesos) for c in conversaciones_disco.de_motor(ident))


def ultimo_uso(ident: str, catalogo: dict | None = None) -> int | None:
    """La última petición a un modelo que lo tiene elegido o la última generación hecha con él, contando los servicios
    que usan su programa; `None` sin registro."""
    from . import generaciones, retencion

    suyos = {ident, *_comparten(ident)}
    marcas = [retencion.ultimo_uso(mid) for mid, spec in (catalogo or _catalogo()).items() if _motor_de(spec) in suyos]
    marcas += [generaciones.ultima_con_motor(motor) for motor in suyos]
    return max((x for x in marcas if x), default=None)


def instalado_desde(ident: str, raiz: str) -> int:
    """Desde cuándo lo tiene la persona. Actualizarlo no cuenta: Brida lo hace sola, aunque nadie lo use."""
    try:
        creada = int(os.stat(raiz).st_birthtime)
    except OSError:
        creada = 0
    return max(creada, decision.vuelto(ident) or 0)


# ── Modelos ───────────────────────────────────────────────────────────────────────────────────────────────────
def _catalogo() -> dict:
    datos = util.leer_json(rutas.CATALOGO, {}) or {}
    datos = datos.get("modelos", datos) if isinstance(datos, dict) else {}
    return {k: v for k, v in datos.items() if isinstance(v, dict)}


def _motor_de(spec: dict) -> str:
    return str(spec.get("motor_elegido") or spec.get("motor") or "")


def sustituto(ident: str, spec: dict, sin: set[str]) -> str | None:
    """El mejor de los motores instalados que sirve este modelo sin los de `sin` ni los que esperan a desinstalarse:
    primero uno ya probado con él y, entre ellos, el más rápido. No mira la memoria libre: la elección tiene que valer
    también mañana."""
    from . import comparativa_motores, evidencia_motores, fallback_hardware, prueba_vision

    sin, opciones = {*sin, *decision.todos()}, []
    for motor in comparativa_motores.motores_candidatos(spec, existe=lambda _ruta: True):
        sub = (spec.get("motores") or {}).get(motor) or {}
        if motor in sin or not comparativa_motores.motor_corresponde(spec, motor) \
                or fallback_hardware._motivo_bloqueo_o_veto(motor) or fallback_hardware._disponible(motor, sub) \
                or not prueba_vision.elegible(ident, spec, motor) or evidencia_motores.motivo_descarte(ident, spec, motor):
            continue
        probado = (evidencia_motores.estado(ident, spec, motor, evidencia_motores.TEXTO)["estado"]
                   == evidencia_motores.PROBADA)
        opciones.append((not probado, -float(sub.get("tok_s_medido") or 0), motor))
    if opciones:
        return min(opciones)[2]
    respaldo = spec.get("respaldo")
    if isinstance(respaldo, dict):
        otro = str(respaldo.get("motor") or "llamacpp")
        if otro not in sin and not fallback_hardware._disponible(otro, respaldo):
            return otro
    return None


def _nombre(ident: str) -> str:
    return str((motores.registro().get(ident) or {}).get("nombre") or ident)


def _modelos(ident: str, m: dict, juntos: frozenset[str] = frozenset()) -> list[dict]:
    """Los modelos que usan hoy este motor y con cuál seguirían; `motor_despues` es `None` si se quedan sin ninguno.
    `juntos` son los demás motores que se quitan a la vez."""
    from . import estado_sistema

    catalogo = _catalogo()
    filas = []
    for fila in estado_sistema.modelos_instalados_de(ident, m, catalogo):
        spec = catalogo.get(fila["id"])
        if spec is not None and _motor_de(spec) != ident:
            continue   # lo admite, pero usa otro: no le pasa nada
        despues = sustituto(fila["id"], spec, {ident, *juntos}) if spec is not None else None
        filas.append({"id": fila["id"], "nombre": fila["nombre"], "motor_despues": despues,
                      "nombre_motor_despues": _nombre(despues) if despues else None})
    for otro, suyo in _comparten(ident).items():
        filas += [{"id": f["id"], "nombre": f["nombre"], "motor_despues": None, "nombre_motor_despues": None}
                  for f in estado_sistema.modelos_instalados_de(otro, suyo, catalogo)]
    return filas


def _deja_de_poderse(ident: str, juntos: frozenset[str] = frozenset()) -> list[str]:
    """Las modalidades que no cubre ningún otro motor instalado de los que se quedan."""
    fuera = {x for motor in (ident, *juntos) for x in (motor, *_comparten(motor))}
    otros = {modalidad for otro, suyo in motores.registro().items()
             if otro not in fuera and not suyo.get("desinstalado") and motores.instalado(otro)
             for modalidad in motores.modalidades(otro)}
    ofrece = dict.fromkeys(modalidad for motor in (ident, *_comparten(ident)) for modalidad in motores.modalidades(motor))
    return [idioma.nombre_modalidad(x) for x in ofrece if x not in otros]


# ── Previa ────────────────────────────────────────────────────────────────────────────────────────────────────
def _salida(ident: str, estado: str, **campos) -> dict:
    return {"version_contrato": VERSION_CONTRATO, "motor": ident, "estado": estado, "error": None, **campos}


def _error(ident: str, codigo: str, mensaje: str) -> dict:
    return _salida(ident, "error", error={"codigo": codigo, "mensaje": mensaje})


def _huella(ident: str, borra: list[str], modelos: list[dict]) -> str:
    canon = {"accion": ACCION, "motor": ident, "borra": borra,
             "modelos": [[x["id"], x["motor_despues"]] for x in modelos]}
    return "sha256:" + hashlib.sha256(json.dumps(canon, sort_keys=True, ensure_ascii=False).encode()).hexdigest()


def _exigir(ident: str) -> tuple[str, dict]:
    ident = motores.resolver(str(ident or ""))
    m = motores.registro().get(ident)
    if not m:
        raise NoDesinstalable("entrada", idioma.texto("motivo_no_esta_en_registro"))
    if motivo := motivo_no_desinstalable(ident, m):
        raise NoDesinstalable("no_desinstalable", motivo)
    if rutas.volumen_caido(_raiz(ident, m)) is not None:
        raise NoDesinstalable("almacenamiento", idioma.texto("averia_sin_disco"))
    return ident, m


def preparar(ident: str) -> dict:
    """Lo que pasará al desinstalarlo. Solo lectura."""
    try:
        ident, m = _exigir(ident)
    except NoDesinstalable as e:
        return _error(str(ident), e.codigo, str(e))
    borra, ajeno = piezas(ident, m)
    if not any(os.path.basename(p) not in ("actual", "anterior") for p in borra):
        return _error(ident, "no_instalado", idioma.texto("motivo_embeddings_no_instalado", motor=_nombre(ident)))
    modelos = _modelos(ident, m)
    fila = decision.de(ident) or {}
    return _salida(
        ident, fila.get("estado") if fila.get("estado") == decision.ESPERANDO else "preparado",
        nombre=_nombre(ident), version=motores.version_instalada(ident), bytes=tamano_real.liberable(*borra),
        modelos=modelos, deja_de_poderse=_deja_de_poderse(ident), en_uso=en_uso(ident, m), ultimo_uso=ultimo_uso(ident),
        se_queda=[os.path.basename(p) for p in ajeno],
        confirmacion={"requerida": True, "huella": _huella(ident, borra, modelos), "confirmado": False})


# ── Desinstalar ───────────────────────────────────────────────────────────────────────────────────────────────
def confirmar(datos) -> dict:
    """La orden de la persona, atada a lo que vio en la previa."""
    from . import firmas

    if not isinstance(datos, dict) or datos.get("version_contrato") != VERSION_CONTRATO \
            or set(datos) - {"version_contrato", "motor", "confirmacion"}:
        return _error(str((datos or {}).get("motor") if isinstance(datos, dict) else ""), "entrada",
                      "campos: version_contrato, motor, confirmacion")
    previa = preparar(datos.get("motor"))
    if previa["estado"] == "error":
        return previa
    conf, huella = datos.get("confirmacion"), previa["confirmacion"]["huella"]
    if not isinstance(conf, dict) or conf.get("confirmado") is not True or conf.get("huella") != huella:
        return {**previa, "estado": "error",
                "error": {"codigo": "confirmacion", "mensaje": idioma.texto("motor_desinstalar_cambio")}}
    if error := firmas.verificar(conf, accion=ACCION, huella=huella):
        return {**previa, "estado": "error", "error": error}
    return desinstalar(previa["motor"])


def _anotar(ident: str, sobra: list[str], **campos) -> dict | None:
    """Escribe la entrada; con el disco lleno hace sitio antes con las cachés del motor, que se rehacen solas."""
    try:
        return decision.anotar(ident, **campos)
    except OSError as error:
        if error.errno not in (errno.ENOSPC, errno.EDQUOT):
            raise
        for ruta in (p for p in sobra if os.path.basename(p) == ".cache"):
            borrado_temporales.borrar_arbol(ruta)
        return decision.anotar(ident, **campos)


def _libre(raiz: str) -> int | None:
    try:
        info = os.statvfs(raiz)
        return info.f_bavail * info.f_frsize
    except OSError:
        return None


def _con_legado(m: dict, fila: dict) -> dict:
    """El árbol legado deja de verse en el registro en cuanto hay entrada: se guarda en ella para poder terminar."""
    return {**m, "binario_legado": fila["legado"]} if fila.get("legado") and not m.get("binario_legado") else m


def desinstalar(ident: str, *, juntos: frozenset[str] = frozenset(), sincronizar=None, lanzar=None,
                registrar: bool = True) -> dict:
    """Desinstala un motor ya confirmado. `juntos` son los demás que se confirmaron con él."""
    try:
        ident, m = _exigir(ident)
    except NoDesinstalable as e:
        return _error(str(ident), e.codigo, str(e))
    if (decision.de(ident) or {}).get("estado") == decision.VOLVIENDO:
        al_instalar(ident, sincronizar=sincronizar)
        m = motores.registro()[ident]
    if (decision.de(ident) or {}).get("estado") not in EN_CURSO:
        borra, _ = piezas(ident, m)
        _anotar(ident, borra, estado=decision.ESPERANDO, version=motores.version_instalada(ident),
                bytes=tamano_real.liberable(*borra), legado=m.get("binario_legado"))
    return _seguir(ident, m, juntos=juntos, sincronizar=sincronizar, lanzar=lanzar, registrar=registrar)


def _seguir(ident: str, m: dict, *, juntos: frozenset[str] = frozenset(), sincronizar=None, lanzar=None,
            registrar: bool = True) -> dict:
    """Lo que falte de una desinstalación apuntada. Se puede repetir: cada paso mira cómo está todo antes de hacer nada."""
    fila = decision.de(ident) or {}
    m = _con_legado(m, fila)
    if fila.get("estado") in EN_CURSO:
        _reasignar(ident, m, juntos, sincronizar)
    # De uno en uno: el vigilante y la espera pasan por aquí mientras otro proceso borra.
    with util.cerrojo(decision.ARCHIVO + ".turno", no_bloqueante=True, plazo_s=0.05) as turno:
        if turno.adquirido and not en_uso(ident, m):
            return _borrar(ident, m, registrar)
    (lanzar or _lanzar_espera)()
    return _salida(ident, decision.ESPERANDO, nombre=_nombre(ident), bytes=fila.get("bytes"))


def _borrar(ident: str, m: dict, registrar: bool) -> dict:
    from . import operaciones

    borra, _ = piezas(ident, m)
    raiz = os.path.dirname(_raiz(ident, m))
    antes = _libre(raiz)
    # Se apunta adónde va cada una antes de moverla: tras un corte, una carpeta de conversaciones ya no diría de quién era.
    destinos = {ruta: _apartado(ruta) for ruta in borra if not os.path.basename(ruta).startswith(APARTADO)}
    previas = (decision.de(ident) or {}).get("apartadas") or []
    fila = _anotar(ident, borra, desde=EN_CURSO, estado=decision.BORRANDO, apartadas=[*previas, *destinos.values()])
    if fila is None:   # la persona decidió dejarlo, o ya lo terminó otro proceso
        ahora = decision.de(ident) or {}
        return _salida(ident, ahora.get("estado") or "cancelado", nombre=_nombre(ident), bytes=ahora.get("bytes"),
                       liberados=ahora.get("liberados"))
    for ruta, destino in destinos.items():
        # Apartarlas es instantáneo: desde aquí el motor ya no existe para nadie, dure lo que dure borrarlas.
        with contextlib.suppress(FileNotFoundError):
            os.rename(ruta, destino)
    _quitar_del_registro(ident)
    for ruta in _apartadas(ident, m, fila):
        borrado_temporales.borrar_arbol(ruta)
    despues = _libre(raiz)
    fila["liberados"] = max(0, despues - antes) if antes is not None and despues is not None else None
    # Si la persona lo ha instalado otra vez mientras se borraba, la marca no vuelve.
    decision.anotar(ident, desde=(decision.BORRANDO,), estado=decision.HECHO, liberados=fila["liberados"], apartadas=None)
    if registrar:
        operaciones.registrar_desinstalacion(ident, fila)
    return _salida(ident, decision.HECHO, nombre=_nombre(ident), bytes=fila.get("bytes"), liberados=fila["liberados"],
                   modelos=[{"id": k, "motor_despues": v.get("a")} for k, v in (fila.get("modelos") or {}).items()])


def _apartado(ruta: str) -> str:
    return os.path.join(os.path.dirname(ruta), f"{APARTADO}{time.time_ns()}-{os.path.basename(ruta)}")


def _apartadas(ident: str, m: dict, fila: dict) -> list[str]:
    """Las que esta desinstalación apartó y las que queden de otra en la carpeta del motor."""
    restos = [os.path.join(c, n) for c in filter(None, (_raiz(ident, m), _raiz_legada(m))) if os.path.isdir(c)
              for n in os.listdir(c) if n.startswith(APARTADO)]
    return [r for r in dict.fromkeys([*map(str, fila.get("apartadas") or []), *restos])
            if os.path.basename(r).startswith(APARTADO) and os.path.lexists(r)]


def _quitar_del_registro(ident: str) -> None:
    instalados = util.leer_json(motores.INSTALADOS, {}) or {}
    if instalados.pop(ident, None) is not None:
        util.guardar_json(motores.INSTALADOS, instalados)


# ── Los modelos cambian de motor y vuelven ────────────────────────────────────────────────────────────────────
def _modificar_ajustes(cambio) -> bool:
    """Cambia los ajustes de los modelos bajo su cerrojo; `False` si no había nada que cambiar."""
    with util.cerrojo(rutas.OVERRIDES + ".lock"):
        datos = util.leer_json(rutas.OVERRIDES, {}) or {}
        antes = json.dumps(datos, sort_keys=True)
        cambio(datos)
        if json.dumps(datos, sort_keys=True) == antes:
            return False
        util.guardar_json(rutas.OVERRIDES, datos)
        return True


def _reasignar(ident: str, m: dict, juntos: frozenset[str] = frozenset(), sincronizar=None) -> None:
    if _pasar_a_sustitutos(ident, m, juntos) or decision.por_sincronizar():
        _poner_al_dia(sincronizar)


def _pasar_a_sustitutos(ident: str, m: dict, juntos: frozenset[str] = frozenset()) -> bool:
    """Pasa cada modelo a su sustituto y recuerda qué tenía. El que no tiene ninguno se queda como está."""
    catalogo, entradas = _catalogo(), decision.todos()
    ajustes = util.leer_json(rutas.OVERRIDES, {}) or {}
    suyos = {k: v if isinstance(v, dict) else {} for k, v in ajustes.items()}
    # El que ya tiene otro en sus ajustes solo espera a que se entere el catálogo.
    cambios = {x["id"]: x["motor_despues"] for x in _modelos(ident, m, juntos)
               if x["motor_despues"] in ((catalogo.get(x["id"]) or {}).get("motores") or {})
               and suyos.get(x["id"], {}).get("motor_elegido") in (None, ident)}
    if not cambios:
        return False
    guardados = dict(entradas.pop(ident, {}).get("modelos") or {})
    for modelo, motor in cambios.items():
        suyo = suyos.get(modelo, {})
        # `tras`: los motores que ya se lo habían dejado a este; al volver uno de ellos, esto deja de valer. Si a este
        # lo eligió la persona es al revés: lo que deja de valer es lo de los otros.
        elegido = suyo.get("motor_elegido") and suyo.get("origen_motor") != "auto"
        guardados.setdefault(modelo, {
            "motor": suyo.get("motor_elegido"), "origen": suyo.get("origen_motor"),
            "tras": [] if elegido else [o for o, suya in entradas.items() if modelo in (suya.get("modelos") or {})]})["a"] = motor
    # Primero lo que había y que falta sincronizar: si se corta aquí, se sabe a qué volver y qué queda por hacer.
    decision.anotar(ident, desde=QUITADOS, modelos=guardados)
    decision.marcar_sincronizar(decision.CAMBIO)
    primeros = {modelo for modelo in cambios if not guardados[modelo]["tras"]}
    _olvidar(ident, lambda modelo, _previo: modelo in primeros)

    def cambio(datos: dict) -> None:
        if (decision.de(ident) or {}).get("estado") in QUITADOS:   # si no, la persona acaba de decidir dejarlo
            for modelo, motor in cambios.items():
                datos.setdefault(modelo, {}).update(motor_elegido=motor, origen_motor="auto")

    _modificar_ajustes(cambio)
    return True


def _olvidar(ident: str, sobra) -> None:
    """Quita de las entradas de los demás motores los modelos que `sobra(modelo, lo guardado)` diga."""
    for otro, suya in decision.todos().items():
        modelos = suya.get("modelos") or {}
        quedan = {k: v for k, v in modelos.items() if not sobra(k, v)}
        if otro != ident and quedan != modelos:
            decision.anotar(otro, desde=(suya["estado"],), modelos=quedan)


def _devolver_modelos(ident: str, fila: dict) -> None:
    """Cada modelo vuelve al motor que tenía, salvo que la persona haya elegido otro mientras tanto."""
    suyos = fila.get("modelos") or {}

    def cambio(datos: dict) -> None:
        for modelo, previo in suyos.items():
            suyo = datos.get(modelo)
            if not isinstance(suyo, dict) or suyo.get("origen_motor") != "auto":
                continue
            for campo, valor in (("motor_elegido", previo.get("motor")), ("origen_motor", previo.get("origen"))):
                if valor is None:
                    suyo.pop(campo, None)
                else:
                    suyo[campo] = valor
            if not suyo:
                datos.pop(modelo)

    _modificar_ajustes(cambio)
    _olvidar(ident, lambda modelo, previo: modelo in suyos and ident in (previo.get("tras") or []))


def _sincronizar() -> bool:
    orden = [rutas.orden_propia("modelos-sincronizar")]
    if os.path.isfile(rutas.ACCESO):
        orden.insert(0, rutas.ACCESO)
    return subprocess.run(orden, capture_output=True, timeout=600, stdin=subprocess.DEVNULL).returncode == 0


def _poner_al_dia(sincronizar=None) -> None:
    """Sincroniza lo que falte. Si ha vuelto un motor, sirve también a los modelos de otros que se quedaron sin ninguno."""
    sincronizar = sincronizar or _sincronizar
    sincronizar()
    if decision.por_sincronizar() == decision.VUELTA:
        registro = motores.registro()
        sin_motor = [ident for ident, fila in decision.todos().items() if fila.get("estado") in QUITADOS]
        # Una lista y no un generador: hay que pasar por todos.
        if any([_pasar_a_sustitutos(ident, registro.get(ident) or {}) for ident in sin_motor]):
            sincronizar()
    decision.marcar_sincronizar(None)


def al_instalar(ident: str, *, sincronizar=None) -> None:
    """La persona lo ha instalado, otra vez o la primera, o lo deja: sus modelos vuelven a él y se olvida la
    desinstalación. La entrada se va al final, para poder terminar tras un corte."""
    if decision.de(ident) is None:
        if decision.todos():   # puede servir a los modelos de alguno de los quitados
            decision.marcar_sincronizar(decision.VUELTA)
            _poner_al_dia(sincronizar)
        return
    fila = decision.anotar(ident, desde=(*QUITADOS, decision.VOLVIENDO), estado=decision.VOLVIENDO)
    if fila is None:
        return
    _devolver_modelos(ident, fila)
    m = _con_legado(motores.registro().get(ident) or {}, fila)
    for ruta in _apartadas(ident, m, fila):
        with contextlib.suppress(OSError, RuntimeError):   # un resto que no se deja borrar no puede impedir que vuelva
            borrado_temporales.borrar_arbol(ruta)
    # Con la entrada puesta el catálogo lo seguiría dando por desinstalado: se sincroniza después de quitarla.
    decision.retirar(ident)
    _poner_al_dia(sincronizar)


def cancelar(ident: str, *, sincronizar=None) -> dict:
    """Deja de esperar. Con el borrado ya empezado no hay vuelta atrás: se instala otra vez."""
    ident = motores.resolver(str(ident or ""))
    if decision.anotar(ident, desde=(decision.ESPERANDO, decision.VOLVIENDO), estado=decision.VOLVIENDO) is None:
        return _error(ident, "sin_espera", idioma.texto("motor_desinstalar_sin_espera", nombre=_nombre(ident)))
    al_instalar(ident, sincronizar=sincronizar)
    return _salida(ident, "cancelado", nombre=_nombre(ident))


# ── Lo que quedó esperando o a medias ─────────────────────────────────────────────────────────────────────────
def pendientes() -> list[str]:
    return [ident for ident, fila in decision.todos().items() if fila.get("estado") in (*EN_CURSO, decision.VOLVIENDO)]


def terminar_pendientes(*, sincronizar=None) -> list[dict]:
    """Una pasada: termina lo que ya se pueda. La llaman la espera y el vigilante."""
    hechas = []
    for ident in pendientes():
        if (decision.de(ident) or {}).get("estado") == decision.VOLVIENDO:
            al_instalar(ident, sincronizar=sincronizar)
            continue
        try:
            ident, m = _exigir(ident)
        except NoDesinstalable as e:
            hechas.append(_error(ident, e.codigo, str(e)))
            continue
        hechas.append(_seguir(ident, m, sincronizar=sincronizar, lanzar=lambda: None))
    if decision.por_sincronizar():
        _poner_al_dia(sincronizar)
    return hechas


def _lanzar_espera() -> None:
    raiz = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    subprocess.Popen(rutas.orden_python("gestor_modelos.desinstalar_motor", "--esperar"), cwd=rutas.cwd_seguro(),
                     env={**os.environ, "PATH": rutas.PATH_COMPLETO, "PYTHONPATH": raiz}, stdin=subprocess.DEVNULL,
                     stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)


def esperar(*, dormir=time.sleep, reloj=time.monotonic) -> None:
    """Un solo proceso para todos los que esperan; si muere, sigue el vigilante."""
    with util.cerrojo(decision.ARCHIVO + ".espera", no_bloqueante=True, plazo_s=0.05) as unico:
        limite = reloj() + ESPERA_MAX_S
        while unico.adquirido and pendientes() and reloj() < limite:
            terminar_pendientes()
            if pendientes():
                dormir(SONDEO_S)


def despachar(argv: list[str], leer) -> dict | None:
    """La respuesta de una orden `motor-desinstalar`, o `None` si `argv` no es una de ellas."""
    if argv == ["--json-stdin"]:
        return confirmar(leer())
    if len(argv) == 2 and argv[1] == "--json":
        return preparar(argv[0])
    if len(argv) == 3 and argv[0] == "cancelar" and argv[2] == "--json":
        return cancelar(argv[1])
    return None


if __name__ == "__main__":
    if sys.argv[1:] == ["--esperar"]:
        esperar()
