"""Reinstalación automática de motores de registro ausentes.

Convierte la señal «ausente» del reconciliador en una propuesta del instalador `motor instalar`, ligada a su
manifiesto y a la confirmación firmada de `motor.instalar`. No reimplementa nada: la ejecución es
`instalar_motor.iniciar` (descarga verificada, humo y promoción de una sola versión), con sus negativos.

Un solo motor por pasada, nada en un almacenamiento que no responde, ningún runtime en un volumen de red y
contrato aditivo (`version_contrato: 1`): `estado`, `error`, `consultado`, `origen_filas`, `elegido`,
`propuestas`, `omitidos` y `resumen`. El `estado` de la respuesta es `ok` (todas las filas bien), `parcial`
(aviso: alguna fila acabó en error, con su causa en `omitidos` y el conteo en `resumen.con_error`) o `error`
(la pasada no se puede ejecutar): quien mira `estado` trata `parcial` como aviso, no como fallo. La respuesta
del reconciliador se valida entera contra su contrato antes de iterar (versión de contrato, forma superior,
enumeración de `estado`, forma de `error`, tipos de cada fila y el `resumen`) y cualquier violación responde
`estado: "error"` con cero propuestas. Una preparación marcada `vetada` no se propone ni se aplica: una versión
vetada no provoca reinstalación.
"""
from __future__ import annotations

import json
import subprocess
import threading
import time

from . import idioma, instalar_motor, motores, motores_reconciliar
from .motores_reconciliar import ESTADOS_FILA, ESTADOS_RESPUESTA
from .almacenamiento_config import estado_ruta

VERSION_CONTRATO = 1
ACCIONABLES = ("ausente", "incompleto")
# Plazo del reconciliador (H-a): se ejecuta en un hilo con este límite; al vencer, código `timeout`.
PLAZO_RECONCILIADOR = 120.0
MOTIVO_DESTINO = "destino no disponible: los runtimes no se instalan en un volumen de red ni en uno sin montar"
# Una preparación marcada como vetada por `motor instalar` (versión en el registro de vetos) no se
# reinstala.
MOTIVO_VETADA = "vetada: la versión del motor está en el registro de vetos; no se reinstala"
# Un motor cuyo canal fija la versión (congelado o fijado) no se reinstala desde el plan.
MOTIVO_CONGELADA = "canal congelado: la versión del motor está fijada; no se reinstala"
MOTIVO_FIJADA = "canal fijado: la versión del motor está fijada; no se reinstala"


def plan(filas=None, *, reconciliador=None, catalogo=None, propuesta=None, sonda=None, ahora=None,
         plazo=PLAZO_RECONCILIADOR) -> dict:
    """Qué motor deseable se propone reinstalar ahora; solo lectura (ni red, ni escritura, ni procesos).

    `filas` es el contrato; sin ellas se leen del reconciliador `motores_reconciliar` y `origen_filas` lo
    declara. Una respuesta del reconciliador en error o sin la forma esperada, un fallo al importarlo o al
    consultarle, una preparación que lance o devuelva algo que no es un objeto, o una propuesta sin versión
    responden `estado: "error"` con su código y mensaje: nunca un «ok» vacío que oculte un estado inválido ni
    una excepción sin causa. Las filas cuyo destino no está disponible (volumen de red o sin montar) se omiten
    y quedan bloqueadas: de ellas no se produce propuesta. Una preparación marcada `vetada` se descarta con
    causa visible: una versión vetada no se reinstala. El reconciliador corre en un hilo con un plazo
    configurable (H-a): al vencer responde `timeout` y cualquier otra excepción `error_reconciliador` con su
    causa. Si alguna fila acaba en error el estado global es `parcial` (aviso para la app que mira `estado`),
    no `ok`.
    """
    base = {"version_contrato": VERSION_CONTRATO,
            "consultado": time.strftime("%F %T", time.localtime(ahora if ahora is not None else time.time()))}
    origen = "reconciliador"
    reg = catalogo
    if reg is None:
        try:
            reg = motores.registro()
        except Exception as exc:   # noqa: BLE001
            return _error(base, "registro", f"el registro de motores no se puede leer: {exc}", origen)
    if filas is None:
        filas, origen, error = _filas(reconciliador, sonda or estado_ruta, plazo)
        if error:
            return _error(base, error[0], error[1], origen)
    if not isinstance(filas, (list, tuple)):
        return _error(base, "respuesta_invalida", "las filas del reconciliador no son una lista", origen)
    for fila in filas:
        motivo = _fila_invalida(fila)
        if motivo:
            return _error(base, "respuesta_invalida", motivo, origen)
    proponer = propuesta or instalar_motor.propuesta
    propuestas, omitidos = [], []
    for fila in filas:
        ident = fila["id"]
        # Una entrada del registro que no es un objeto no puede fugar un AttributeError de `_no_elegible`.
        try:
            motivo = _no_elegible(fila, reg)
        except Exception as exc:   # noqa: BLE001
            return _error(base, "registro", f"el motor {ident} del registro no se puede interpretar: {exc}", origen)
        if motivo:
            omitidos.append({"id": ident, "motivo": motivo})
            continue
        # El sondeo del motor no puede fugar una excepción sin causa (registro, almacenamiento o montaje). La
        # disponibilidad del destino se pregunta con las primitivas comunes (`destino_runtime_disponible` →
        # `destino_instalable`); si cambia la semántica o se retira el envoltorio por motor, tocar aquí y en
        # `aplicar`.
        try:
            colgado = motores.sin_respuesta(ident)
            disponible = motores.destino_runtime_disponible(ident)
        except Exception as exc:   # noqa: BLE001
            return _error(base, "registro", f"el estado del motor {ident} no se puede sondear: {exc}", origen)
        if colgado:
            omitidos.append({"id": ident, "motivo": "colgado: el almacenamiento no responde"})
        elif not disponible:
            omitidos.append({"id": ident, "motivo": MOTIVO_DESTINO})
        elif propuestas:
            omitidos.append({"id": ident, "motivo": "ya hay una instalación en esta pasada"})
        else:
            try:
                prep = proponer(ident, catalogo=reg)
            except Exception as exc:   # noqa: BLE001
                return _error(base, "propuesta", f"la preparación del motor falló: {exc}", origen)
            if not isinstance(prep, dict):
                return _error(base, "propuesta",
                              f"la preparación devolvió una respuesta que no es un objeto: {prep!r}", origen)
            estado = prep.get("estado")
            if estado == "preparado":
                # La forma completa de una propuesta «preparado»: si falta un campo obligatorio se responde con
                # causa nombrando el campo, en vez de propagar una propuesta malformada o fugar un KeyError.
                causa = _prep_invalida(prep, ident)
                if causa:
                    return _error(base, "propuesta", causa, origen)
                # El destino que llevaría la propuesta pasa la guarda única de destino (la misma que usa
                # `aplicar`): una ruta de red o sin montar no se propone aunque el destino del motor sea local;
                # si la guarda lanza, error cerrado con su causa.
                try:
                    instalable = motores.destino_instalable(prep["destino"]["ruta"])
                except Exception as exc:   # noqa: BLE001
                    return _error(base, "registro",
                                  f"el destino de la propuesta del motor {ident} no se puede verificar: {exc}", origen)
                if not instalable:
                    omitidos.append({"id": ident, "motivo": MOTIVO_DESTINO})
                    continue
                # Una versión vetada no provoca reinstalación: la preparación se descarta con causa visible.
                if prep.get("vetada"):
                    omitidos.append({"id": ident, "motivo": MOTIVO_VETADA})
                    continue
                propuestas.append(prep)
            elif estado == "error":
                # Un estado «error» solo vale si trae la causa: un error nulo o mal formado es respuesta
                # inválida con causa, no un éxito que oculte el estado.
                error = prep.get("error")
                if not (isinstance(error, dict)
                        and _texto(error.get("codigo")) and _texto(error.get("mensaje"))):
                    return _error(base, "propuesta",
                                  f"la preparación reporta «error» sin una causa válida: {error!r}", origen)
                omitidos.append({"id": ident, "error": error,
                                 "motivo": f"sin propuesta: {error['codigo']}: {error['mensaje']}"})
            else:
                return _error(base, "propuesta",
                              f"la preparación trae un estado fuera de la enumeración: {estado!r}", origen)
    con_error = sum(1 for o in omitidos if o.get("error") is not None)
    return {**base, "estado": "parcial" if con_error else "ok", "error": None, "origen_filas": origen,
            "elegido": propuestas[0]["motor"] if propuestas else None,
            "propuestas": propuestas, "omitidos": omitidos,
            "resumen": {"deseados": sum(1 for f in filas if (f or {}).get("deseado")),
                        "propuestos": len(propuestas),
                        "omitidos": sum(1 for o in omitidos if o.get("error") is None),
                        "con_error": con_error}}


def aplicar(datos, *, ocupado=None, iniciar=None, **kw):
    """Ejecuta una propuesta de `plan` con su confirmación; aplaza si el motor está ocupado.

    La validación de propuesta, huella, firma, origen y destino final es la de `motor instalar`; aquí se añaden
    las puertas previas: motor ocupado, almacenamiento que no responde, destino del motor no disponible y la
    ruta de la propuesta que no vale (volumen de red, sin montar o fuera de la guarda de destino). El veto y el
    canal se re-derivan del registro vigente justo antes de `iniciar` (no se fía del `vetada` guardado en la
    propuesta): una propuesta sin versión falla cerrado y un veto de versión, un CVE o un canal congelado que
    apareció entre `plan()` y `aplicar()` se rechaza. Ninguna escribe ni descarga, y un sondeo que lanza
    responde error con su causa (`codigo:"registro"`) en vez de fugarlo.

    `aplicar` no firma: esta vía atiende a quien llama con su propia confirmación (`motor-instalar aplicar
    --json-stdin`) y `motor instalar` exige una confirmación firmada válida; sellar aquí la huella del llamador
    sería sellar lo que el propio llamador elige. Las vías automáticas que firman en nombre del operador son
    `_instalador_gestionado` (el ciclo de `reparar-rutas`), el Autopiloto y el vigilante.
    """
    if not isinstance(datos, dict):
        return _salida(None, "error", ("entrada", "falta la propuesta a aplicar"))
    motor = str(datos.get("motor") or "")
    if datos.get("version_contrato") != instalar_motor.VERSION_CONTRATO or datos.get("estado") != "preparado":
        return _salida(motor or None, "error", ("entrada", "propuesta no válida"))
    if (ocupado if ocupado is not None else _ocupado)(motor):
        return _salida(motor, "aplazada", ("aplazada", "el motor está ocupado; se reintenta en la próxima pasada"))
    # Los sondeos de `aplicar` no pueden fugar una excepción sin causa (la protección que `plan` ya da).
    try:
        colgado = motores.sin_respuesta(motor)
        disponible = motores.destino_runtime_disponible(motor)
    except Exception as exc:   # noqa: BLE001
        return _salida(motor, "error", ("registro", f"el estado del motor {motor} no se puede sondear: {exc}"))
    if colgado:
        return _salida(motor, "error", ("destino", "el almacenamiento del destino no responde"))
    if not disponible:
        return _salida(motor, "error", ("destino", MOTIVO_DESTINO))
    # La ruta que se escribirá al instalar es la de la propia propuesta (la que ata su huella): pasa por la
    # misma guarda única de destino. `destino` debe ser un objeto con «ruta» de texto, porque `motor
    # instalar` la lee como `(datos["destino"] or {}).get("ruta")` (`instalar_motor.py:595` y `:654`): un
    # destino que no lo sea se rechaza con causa y no llega a `iniciar`, porque `motor instalar` no sabría
    # leerlo.
    destino = datos.get("destino")
    if not isinstance(destino, dict) or not _texto(destino.get("ruta")):
        return _salida(motor, "error", ("entrada", "la propuesta no trae un destino con una ruta de texto"))
    # La ruta que se escribirá pasa por la guarda única de destino (`destino_instalable`); si cambia la
    # semántica, hay que tocar aquí y en el sondeo de `plan`.
    try:
        instalable = motores.destino_instalable(destino["ruta"])
    except Exception as exc:   # noqa: BLE001
        return _salida(motor, "error", ("registro", f"el destino del motor {motor} no se puede verificar: {exc}"))
    if not instalable:
        return _salida(motor, "error", ("destino", MOTIVO_DESTINO))
    # El veto y el canal se re-derivan del registro vigente justo antes de iniciar (no se fía del `vetada`
    # guardado en la propuesta): un veto de versión, un CVE o un canal congelado que apareció entre `plan()` y
    # `aplicar()` se rechaza. Se lee el registro vigente, sin red.
    # La versión es obligatoria: sin una versión de texto no se puede revalidar el veto ni el canal, así que
    # se falla cerrado con causa en vez de omitir la re-derivación en silencio.
    version = datos.get("version")
    if not _texto(version):
        return _salida(motor, "error", ("entrada", "la propuesta no trae una «version» de texto; "
                                                 "sin versión no se puede revalidar el veto ni el canal"))
    try:
        if (motores._vetada(version, motores.versiones_malas(motor), motor)
                or motores._veto_cve(motor, version)):
            return _salida(motor, "error", ("vetada", MOTIVO_VETADA))
        origen = (motores.registro().get(motor) or {}).get("origen") or {}
        canal_m = motores.canal(origen)
        if canal_m == motores.CANAL_CONGELADA:
            return _salida(motor, "error", ("congelada", MOTIVO_CONGELADA))
        if canal_m == motores.CANAL_FIJADA:
            return _salida(motor, "error", ("fijada", MOTIVO_FIJADA))
    except Exception as exc:   # noqa: BLE001
        return _salida(motor, "error", ("registro", f"el veto del motor {motor} no se puede revalidar: {exc}"))
    return (iniciar or instalar_motor.iniciar)(datos, **kw)


def _no_elegible(fila: dict, reg: dict) -> str:
    """Motivo por el que la fila no se reinstala, o cadena vacía si sí. Falla cerrado con todo lo ajeno."""
    ident = str(fila.get("id") or "")
    estado = str(fila.get("estado") or "")
    if not fila.get("deseado"):
        return "no es un motor deseado"
    if estado == "presente":
        return "ya está instalado y verificado"
    if estado in ("externo", "bloqueado", "colgado"):
        return f"estado {estado}: no se instala desde el registro"
    if estado not in ACCIONABLES:
        return f"estado {estado} no reconocido"
    if (reg.get(ident) or {}).get("gestion") != "registro":
        return "no es un motor de gestión «registro»"
    canal_m = motores.canal((reg.get(ident) or {}).get("origen") or {})
    if canal_m == motores.CANAL_CONGELADA:
        return MOTIVO_CONGELADA
    if canal_m == motores.CANAL_FIJADA:
        return MOTIVO_FIJADA
    if not motores.instalable(ident, reg):
        return idioma.texto("motivo_no_instalable_prefijo",
                            motivo=motores.motivo_no_instalable(ident, reg) or idioma.texto("sin_origen_verificable"))
    return ""


# Hilos del reconciliador que siguen vivos (H-b): una pasada con plazo que vence deja su hilo corriendo; la
# pasada siguiente con el mismo reconciliador no lanza otro mientras ese siga vivo, así que los timeouts no
# acumulan hilos.
_LLAMADAS_VIVAS: dict = {}


def _llamada_con_plazo(fn, plazo, clave=None):
    """Ejecuta `fn` en un hilo con plazo (H-a). Devuelve («ok», valor), («timeout», None), («en_curso», None) o
    («error», excepción).

    Un hilo daemon con `join(plazo)`: si el hilo sigue vivo al vencer el plazo, el reconciliador no respondió
    (`timeout`); si lanzó, la excepción se conserva como `error_reconciliador` con su causa. El hilo daemon no
    impide que el proceso termine aunque el reconciliador cuelgue. Con `clave` (el reconciliador), si su hilo de
    la pasada anterior sigue vivo se devuelve «en_curso» sin lanzar otro: los timeouts no acumulan hilos (H-b).
    """
    if clave is not None:
        vivo = _LLAMADAS_VIVAS.get(clave)
        if vivo is not None and vivo.is_alive():
            return "en_curso", None
    caja = {}

    def _run():
        try:
            caja["valor"] = fn()
        except BaseException as exc:   # noqa: BLE001
            caja["exc"] = exc

    hilo = threading.Thread(target=_run, daemon=True)
    if clave is not None:
        _LLAMADAS_VIVAS[clave] = hilo
    hilo.start()
    hilo.join(plazo)
    if clave is not None and not hilo.is_alive():
        _LLAMADAS_VIVAS.pop(clave, None)
    if hilo.is_alive():
        return "timeout", None
    if "exc" in caja:
        return "error", caja["exc"]
    return "ok", caja["valor"]


def _filas(reconciliador, sondear, plazo=PLAZO_RECONCILIADOR) -> tuple[list | None, str, tuple | None]:
    """Filas del reconciliador, validadas enteras contra su contrato antes de iterar (ver `_contrato_invalido`):
    `version_contrato`, `consultado`, `estado`, la forma de `error`, la lista de `motores` con la forma y los
    tipos completos de cada fila y el `resumen`. Con `estado: "error"` válido se propaga la causa original;
    cualquier violación es `respuesta_invalida` y `plan()` produce cero propuestas. Un fallo al importarlo o al
    inicializarlo es el error `import_reconciliador`. El reconciliador se ejecuta en un hilo con plazo (H-a): al
    vencer el plazo responde `timeout`; cualquier otra excepción es `error_reconciliador` con su causa, ambas
    distintas de una respuesta malformada.
    """
    if reconciliador is None:
        reconciliador, fallo = _cargar_reconciliador()
        if fallo:
            return None, "reconciliador", ("import_reconciliador", fallo)
    resultado, dato = _llamada_con_plazo(lambda: reconciliador.estado(sonda=sondear), plazo, clave=reconciliador)
    if resultado == "en_curso":
        # H-b: el reconciliador de la pasada anterior sigue vivo; no se lanza otro y no se propone nada con una
        # respuesta pendiente. Se reporta como respuesta pendiente, no como un error del reconciliador.
        return None, "reconciliador", ("en_curso", "el reconciliador de la pasada anterior sigue en curso")
    if resultado == "timeout":
        return None, "reconciliador", ("timeout", f"el reconciliador no respondió en {plazo:g} s")
    if resultado == "error":
        return None, "reconciliador", ("error_reconciliador", f"el reconciliador falló: {dato}")
    respuesta = dato
    motivo = _contrato_invalido(respuesta, reconciliador)
    if motivo:
        return None, "reconciliador", ("respuesta_invalida", motivo)
    if respuesta["estado"] == "error":
        # La respuesta cumple el contrato y reporta un error: se propaga su causa original.
        error = respuesta["error"]
        return None, "reconciliador", (error["codigo"], error["mensaje"])
    return respuesta["motores"], "reconciliador", None


def _texto(valor) -> bool:
    """Texto no vacío: un código o un mensaje de error llevan una causa que propagar."""
    return isinstance(valor, str) and bool(valor.strip())


def _fila_invalida(fila) -> str | None:
    """Por qué la fila del reconciliador no tiene la forma que usa `plan()`, o None si la tiene."""
    if not isinstance(fila, dict):
        return f"hay una fila del reconciliador que no es un objeto: {fila!r}"[:400]
    ident = fila.get("id")
    if not _texto(ident):
        return f"hay una fila del reconciliador con un «id» que no es texto: {ident!r}"[:400]
    estado = fila.get("estado")
    if not isinstance(estado, str) or estado not in ESTADOS_FILA:
        return f"hay una fila del reconciliador con un «estado» fuera de la enumeración: {estado!r}"[:400]
    if not isinstance(fila.get("deseado"), bool):
        return f"hay una fila del reconciliador con un «deseado» que no es booleano: {fila.get('deseado')!r}"[:400]
    return None


def _contrato_invalido(respuesta, rec) -> str | None:
    """Por qué la respuesta del reconciliador no cumple el contrato, o None si lo cumple.

    Valida todo lo que declara `motores_reconciliar.py:10-15` antes de iterar: `version_contrato` (la que
    exporta el propio reconciliador), `consultado`, `estado` y la forma de `error`, la lista de `motores` con la
    forma y los tipos completos de cada fila, y el `resumen` con sus cuatro enteros. La versión, las acciones y
    las enumeraciones de estado (`ESTADOS_RESPUESTA`, `ESTADOS_FILA`) se derivan del módulo del reconciliador,
    no se duplican a mano.
    """
    if not isinstance(respuesta, dict):
        return f"la respuesta del reconciliador no es un objeto: {respuesta!r}"[:400]
    version = getattr(rec, "VERSION_CONTRATO", VERSION_CONTRATO)
    valor = respuesta.get("version_contrato")
    # `True == 1` en Python: un booleano no puede pasar como la versión entera del contrato.
    if not isinstance(valor, int) or isinstance(valor, bool) or valor != version:
        return (f"la respuesta del reconciliador no trae version_contrato {version}: "
                f"{valor!r}"[:400])
    if not _texto(respuesta.get("consultado")):
        return (f"la respuesta del reconciliador no trae un «consultado» de texto: "
                f"{respuesta.get('consultado')!r}"[:400])
    estado = respuesta.get("estado")
    if not isinstance(estado, str) or estado not in ESTADOS_RESPUESTA:
        return (f"la respuesta del reconciliador no trae un estado válido: {estado!r}"[:400])
    if "error" not in respuesta:
        return "la respuesta del reconciliador no trae «error»"
    error = respuesta.get("error")
    if estado == "error":
        if not (isinstance(error, dict) and _texto(error.get("codigo")) and _texto(error.get("mensaje"))):
            return (f"el reconciliador reporta un error con la forma inválida (se necesita un objeto con código "
                    f"y mensaje de texto): {error!r}"[:400])
    elif error is not None:
        return f"el reconciliador reporta estado «ok» con un error no nulo: {error!r}"[:400]
    motores = respuesta.get("motores")
    if not isinstance(motores, list):
        return "la respuesta del reconciliador no trae «motores» como lista"
    acciones = getattr(rec, "ACCIONES", None)
    for fila in motores:
        motivo = _fila_completa_invalida(fila, acciones)
        if motivo:
            return motivo
    resumen = respuesta.get("resumen")
    if not isinstance(resumen, dict):
        return f"la respuesta del reconciliador no trae un «resumen» que es objeto: {resumen!r}"[:400]
    for campo in ("deseados", "presentes", "ausentes", "colgados"):
        valor = resumen.get(campo)
        if not isinstance(valor, int) or isinstance(valor, bool):
            return (f"el «resumen» de la respuesta del reconciliador no trae un «{campo}» entero: {valor!r}"[:400])
    return None


def _fila_completa_invalida(fila, acciones) -> str | None:
    """Por qué la fila del reconciliador no tiene la forma y los tipos completos del contrato, o None.

    Además de la forma básica de `_fila_invalida` (`id`, `estado`, `deseado`), exige presentes y con tipo los
    campos restantes de la fila: `instalada`, `disponible`, `reparable`, `accion`, `motivo`, `raiz` y `confianza`.
    """
    motivo = _fila_invalida(fila)
    if motivo:
        return motivo
    texto_o_nulo = lambda valor: valor is None or isinstance(valor, str)
    comprobadores = (
        ("instalada", texto_o_nulo),
        ("disponible", lambda valor: valor is None or isinstance(valor, bool)),
        ("reparable", lambda valor: isinstance(valor, bool)),
        ("accion", (lambda valor: isinstance(valor, str) and valor in acciones) if acciones
                   else (lambda valor: isinstance(valor, str))),
        ("motivo", texto_o_nulo),
        ("raiz", texto_o_nulo),
        ("confianza", lambda valor: isinstance(valor, str) and bool(valor.strip())),
    )
    for campo, valido in comprobadores:
        if campo not in fila:
            return f"hay una fila del reconciliador a la que le falta «{campo}»"[:400]
        if not valido(fila[campo]):
            return f"hay una fila del reconciliador con un «{campo}» inválido: {fila[campo]!r}"[:400]
    return None


def _prep_invalida(prep: dict, ident: str) -> str | None:
    """Por qué una preparación «preparado» no tiene la forma completa que usa `plan()`, o None si la tiene.

    Exige el contrato de `motor instalar`: `version_contrato` del instalador, `motor` textual igual a la fila,
    `error` nulo, `destino` objeto con `ruta` de texto (la forma que `motor instalar` lee al instalar),
    `confirmacion` objeto, y al menos un `sha256_esperado` o `commit_esperado` de texto. Nombra el campo que
    falla.
    """
    if prep.get("version_contrato") != instalar_motor.VERSION_CONTRATO:
        return (f"la preparación «preparado» no trae version_contrato {instalar_motor.VERSION_CONTRATO}: "
                f"{prep.get('version_contrato')!r}")
    motor = prep.get("motor")
    if not _texto(motor) or motor != ident:
        return f"la preparación «preparado» no trae un «motor» de texto igual a {ident!r}: {motor!r}"
    if prep.get("error") is not None:
        return f"la preparación «preparado» trae un error no nulo: {prep.get('error')!r}"
    destino = prep.get("destino")
    if not isinstance(destino, dict) or not _texto(destino.get("ruta")):
        return f"la preparación «preparado» no trae un «destino» con «ruta» de texto: {destino!r}"
    if not isinstance(prep.get("confirmacion"), dict):
        return f"la preparación «preparado» no trae una «confirmacion» que es objeto: {prep.get('confirmacion')!r}"
    if not (_texto(prep.get("sha256_esperado")) or _texto(prep.get("commit_esperado"))):
        return "la preparación «preparado» no trae sha256_esperado ni commit_esperado de texto"
    return None


def _cargar_reconciliador() -> tuple[object | None, str | None]:
    """El reconciliador: `(módulo, None)`, o `(None, causa)` si no se puede importar.

    El reconciliador forma parte del producto (integrado): cualquier fallo de importación —no existe, falta una
    dependencia o revienta al cargar— se devuelve como error `import_reconciliador`; nunca se continúa sin él ni
    se confunde con «aún no promovido».
    """
    try:
        from . import motores_reconciliar
    except Exception as exc:   # noqa: BLE001
        return None, f"el reconciliador no se puede importar: {exc}"
    return motores_reconciliar, None


def _ocupado(ident: str) -> bool:
    """¿Tiene el motor un trabajo en curso? La misma señal que usa el actualizador del registro."""
    from . import generar
    return bool(generar.motor_ocupado(ident))


def _salida(motor, estado, error=None) -> dict:
    return {"version_contrato": instalar_motor.VERSION_CONTRATO, "motor": motor, "estado": estado,
            "error": {"codigo": error[0], "mensaje": error[1]} if error else None}


def _error(base: dict, codigo: str, mensaje: str, origen_filas=None) -> dict:
    return {**base, "estado": "error", "error": {"codigo": codigo, "mensaje": str(mensaje)[:400]},
            "origen_filas": origen_filas, "elegido": None, "propuestas": [], "omitidos": [],
            "resumen": {"deseados": 0, "propuestos": 0, "omitidos": 0, "con_error": 0}}


def lanzar(motor: str, *, rehacer: bool = False, automatico: bool = True) -> None:
    """Instala `motor` en un proceso aparte por la vía de siempre: el plan de `motor-instalar` y su confirmación.

    En automático, una versión fijada o congelada no se reinstala: el motivo sale como error y se reintenta en otra
    pasada. `rehacer` vuelve a instalar entera la versión que ya está. Si la persona decidió usar una versión pese a
    su veto, se repone esa misma: aquí nadie cambia ni toma decisiones por ella. Se firma la huella que Brida recalcula
    de la propuesta, no la que trae el plan: si divergieran, se sella lo que de verdad se va a instalar."""
    from . import firmas_auto, rutas
    motores.exigir_no_desinstalado(motor)
    if automatico and not motores.instalado(motor):
        permitido, motivo = motores_reconciliar.puede_anadirse(motor)
        if not permitido:
            raise RuntimeError(motivo)
    control = rutas.orden_propia("modelos-control")
    decidida = motores.version_decidida(motor)
    pedido = [motor, decidida] if decidida else [motor]
    plan = subprocess.run([control, "motor-instalar", *pedido, "--json"], capture_output=True, text=True, timeout=120)
    datos = json.loads(plan.stdout or "{}")
    if datos.get("estado") != "preparado":
        raise RuntimeError(str((datos.get("error") or {}).get("mensaje") or "no hay propuesta de instalación"))
    if datos.get("veto"):
        if not decidida:
            raise RuntimeError(MOTIVO_VETADA)
        datos["repone_decision"] = True
    if automatico:
        canal = motores.canal((motores.registro().get(motor) or {}).get("origen") or {})
        if canal == motores.CANAL_CONGELADA:
            raise RuntimeError(MOTIVO_CONGELADA)
        if canal == motores.CANAL_FIJADA:
            raise RuntimeError(MOTIVO_FIJADA)
    if rehacer:
        datos["rehacer"] = True
    datos["automatico"] = True
    huella = instalar_motor.huella(datos)
    datos["confirmacion"] = {**(datos.get("confirmacion") or {}), "confirmado": True, "huella": huella,
                             "firma": firmas_auto.firmar("motor.instalar", huella)}
    proc = subprocess.Popen([control, "motor-instalar", "confirmar", "--json-stdin"],
                            stdin=subprocess.PIPE, stdout=subprocess.DEVNULL,
                            stderr=subprocess.DEVNULL, start_new_session=True, text=True)
    proc.stdin.write(json.dumps(datos, ensure_ascii=False))
    proc.stdin.close()
