"""Verificación de confirmaciones firmadas, ranuras de pruebas fijadas y estado público del registro."""
from __future__ import annotations

import contextlib

from . import rutas

from . import firmas_nucleo as nucleo
from . import firmas_ranuras as ranuras
from . import firmas_registro as registro_mod
from .firmas_nucleo import (
    ACCIONES,
    ACCIONES_OPERADOR,
    ALGORITMO,
    AMBITO_REAL,
    CLAVE_BARRERA,
    ETIQUETA_BRIDA_PRUEBAS,
    FIRMANTES,
    MAX_DESFASE_S,
    NONCES,
    PREFIJO_CONFIRMACION,
    PREFIJO_CONFIRMACION_DOMINIO,
    PREFIJO_OPERADOR,
    RE_DOMINIO,
    RE_NONCE,
    VERSION_CONTRATO,
    _anotar_operador,
    _fecha_valida,
    _guardar_json_firmas,
    _igual,
    _momento,
    estado_operador,
    mensaje,
)
from .firmas_almacen import (
    MENSAJE_VOLUMEN_NO_RESPONDE,
    VolumenNoResponde,
    _cerrojo_firmas,
    transaccion_pendiente,
)
from .firmas_ranuras import (
    _Pin,
    _ambito_actual,
)
from .firmas_registro import (
    ErrorAncla,
    _ancla,
    _aval_valido,
    _barrera_anclada,
    _canon_ledger,
    _consumir,
    _es_autorrevocacion_sin_aval,
    _huella_ledger,
    _ledger_en_disco,
    _motivo_permiso,
    _nonces,
    _proveedor_ancla,
    _prueba,
    _registro,
    _reiniciar_ledger,
)


def estado() -> dict:
    try:
        r = _registro()
    except (OSError, ValueError, TypeError, rutas.SinNvme):
        operador = estado_operador()
        pista = ("el registro de operador también está dañado: recupéralo primero (firma operador registrar con la "
                 "firma de Brida sobre operador.registrar); si después sigue dañado, firma brida recuperar --json-stdin "
                 "con la firma del operador") if operador.get("error") else \
            "firma brida recuperar --json-stdin con la firma del operador"
        return {
            "version_contrato": VERSION_CONTRATO,
            "registrada": False,
            "huella_clave": None,
            "registrada_el": None,
            "modo": "obligatoria",
            "algoritmo": ALGORITMO,
            "max_desfase_s": MAX_DESFASE_S,
            "acciones": ACCIONES,
            "operador": operador,
            "transaccion_pendiente": transaccion_pendiente(),
            "claves": [],
            "mensaje": "brida-confirmacion:v1\\n<accion>\\n<huella>\\n<fecha UTC AAAA-MM-DDThh:mm:ssZ>\\n<nonce>",
            "error": {
                "codigo": "registro",
                "mensaje": f"el registro local de claves no es válido o está dañado; se rechazan firmas. Recuperación: {pista}",
            },
        }
    activas = [x for x in r["claves"] if x["estado"] == "activa"]
    principal = next((x for x in activas if _igual(x["huella_clave"], r.get("huella_principal"))), None)
    if principal is None and activas:
        principal = next((x for x in activas if x["etiqueta"] == "Brida instalada"), activas[0])
    return {"version_contrato": VERSION_CONTRATO, "registrada": bool(activas),
            "huella_clave": principal["huella_clave"] if principal else None,
            "registrada_el": principal["registrada_el"] if principal else None, "modo": "obligatoria",
            "algoritmo": ALGORITMO, "max_desfase_s": MAX_DESFASE_S,
            "acciones": ACCIONES, "operador": estado_operador(),
            "transaccion_pendiente": transaccion_pendiente(),
            "ancla_pendiente": bool(activas) and _ancla_pendiente(),
            "claves": [{"etiqueta": x["etiqueta"], "clase": _clase(x, principal), "huella_clave": x["huella_clave"],
                        "estado": x["estado"],
                        "registrada_el": x["registrada_el"], "revocada_el": x["revocada_el"],
                        "ambito": None if x["ambito"]["tipo"] == "sin_asignar" else x["ambito"],
                        "acciones": list(x["acciones"]), "caduca_el": x["caduca_el"],
                        "requiere_asignacion": x["ambito"]["tipo"] == "sin_asignar"} for x in r["claves"]],
            "mensaje": "brida-confirmacion:v1\\n<accion>\\n<huella>\\n<fecha UTC AAAA-MM-DDThh:mm:ssZ>\\n<nonce>",
            "error": None}


def _clase(clave: dict, principal: dict | None) -> str:
    """Qué clave es, para el programa: la app decide con esto y nunca con la etiqueta, que es un nombre."""
    if clave is principal:
        return "principal"
    return "pruebas" if clave["etiqueta"] == ETIQUETA_BRIDA_PRUEBAS else "otra"


def _ancla_pendiente() -> bool:
    """Hay principal registrada pero el ancla aún no tiene alta (migración): la app debe completar el alta.

    Sin ancla (sandbox) o sin respuesta del ancla, False: esas vías ya fallan cerradas por su cuenta.
    """
    try:
        ancla = _ancla("atestar", {})
    except ErrorAncla:
        return False
    return ancla is not None and ancla["estado"] != "alta"


def _motivo_operador_sin_aval(der: bytes) -> str | None:
    """Con el ancla activa, una firma de operador solo vale si ese operador tiene el aval de la principal anclada.

    Sin esto, borrar `firma-operador.json` (o escribir uno nuevo) y registrar una clave propia daría al atacante las
    acciones de operador: el registro de operador también es un archivo reescribible.
    """
    try:
        operador = nucleo._registro_operador()
        registro = _registro()
    except (OSError, ValueError, TypeError, rutas.SinNvme):
        return "con el ancla activa, la firma de operador necesita registros de operador y de claves válidos"
    principal = next((x for x in registro["claves"] if _igual(x["huella_clave"], registro.get("huella_principal"))
                      and x["estado"] == "activa"), None)
    if principal is None or not _igual(operador.get("huella_clave"), nucleo._huella_clave(der)) \
            or not _aval_valido(operador, principal):
        return ("la clave de operador no tiene el aval de la principal de Brida; con el ancla activa hace falta "
                "(firma operador registrar con la firma de Brida sobre operador.registrar)")
    return None


def _principal_registrada() -> str | None:
    """Huella principal del registro legible, o None si no hay registro válido (esas vías ya fallan por su cuenta)."""
    try:
        return _registro().get("huella_principal")
    except (OSError, ValueError, TypeError, rutas.SinNvme):
        return None


def _consumir_nonce_anclado(firma: dict, prueba: dict) -> str | None:
    """El nonce se consume solo si el ledger es exactamente el anclado y el ancla avanza antes de escribirlo.

    El auxiliar solo avanza con la prueba firmada que se consume: comprueba él mismo que el nonce no está en el ledger
    anclado (que recibe en bytes), que el ledger nuevo deriva de él y que la generación es la anclada + 1.
    """
    ruta = rutas.estado_firmas(NONCES)
    principal = _principal_registrada()
    with _cerrojo_firmas(NONCES + ".lock"):
        try:
            ancla = _ancla("atestar", {})
        except ErrorAncla as exc:
            return f"no se pudo comprobar el ancla de Brida ({exc}); no se acepta ninguna firma"
        if ancla["estado"] != "alta":
            # El alta solo se da con la prueba `firma.brida.alta` que firma la app, nunca con la firma de una acción.
            # Una instalación anterior al ancla (migración) la completa la app al abrirse: ve `ancla_pendiente` en
            # `firma estado` y vuelve a registrar su clave con esa prueba.
            return ("Brida aún no ha anclado su clave en el llavero; abre Brida para completar el alta. No se acepta "
                    "ninguna firma hasta entonces")
        if principal is not None and not _igual(principal, ancla["huella_principal"]):
            return ("la clave principal del registro no es la que Brida tiene anclada (registro sustituido); "
                    "se rechaza la firma")
        datos = _ledger_en_disco()
        if datos is None or not _igual(_huella_ledger(datos), ancla["huella_ledger"]):
            if _es_autorrevocacion_sin_aval(prueba):
                # El auxiliar solo admite esta prueba para `avanzar`, nunca para reiniciar.
                return ("el registro de nonces no coincide con el ancla de Brida y la autorrevocación sin aval no puede "
                        "reiniciarlo: revoca la clave de operador con la firma de Brida (operador.revocar)")
            # Restaurado, editado, borrado o dañado: nada de lo consumido puede volver a valer. Barrera anclada.
            _reiniciar_ledger(ancla, prueba, _barrera_anclada(ancla, firma["fecha"]))
            return ("el registro de nonces no coincide con el ancla de Brida (se restauró, modificó o borró); "
                    "se rechaza la firma y se reinicia con una barrera: pide una firma nueva")
        nuevo, motivo = _consumir(datos, firma)
        if motivo:
            return motivo
        try:
            _ancla("avanzar", {"prueba": prueba, "generacion_ledger": ancla["generacion_ledger"] + 1,
                               "ledger_anterior": _canon_ledger(datos), "ledger_nuevo": _canon_ledger(nuevo)})
        except ErrorAncla as exc:
            return f"el ancla de Brida no pudo avanzar ({exc}); se rechaza la firma"
        _guardar_json_firmas(ruta, nuevo, 0o600)
        registro_mod._ULTIMA_PRUEBA = prueba
    return None


def _partes_brida(firma, accion: str, huella: str, dominio: str) -> tuple[tuple, str] | str:
    """Partes y prefijo que debe cubrir la firma de Brida en el dominio de uso, o el motivo del rechazo.

    Vía real: v1 (sin dominio) o v2 con «real». Ranura: solo v2 con «ranura:<n>» de esa ranura.
    """
    declarado = firma.get("dominio") if isinstance(firma, dict) else None
    if declarado is None:
        if dominio != "real":
            return f"una ranura exige la firma v2 de su dominio ({dominio}); la firma sin dominio solo vale por la vía real"
        return (accion, huella), PREFIJO_CONFIRMACION
    if not isinstance(declarado, str) or not RE_DOMINIO.fullmatch(declarado) or not _igual(declarado, dominio):
        return f"la firma es de otro dominio; aquí solo vale «{dominio}»"
    return (dominio, accion, huella), PREFIJO_CONFIRMACION_DOMINIO


def _comprobar(firma, partes: tuple, der: bytes, prefijo: str = PREFIJO_CONFIRMACION, *,
               anclado: bool = True, exigir_aval: bool | None = None) -> str | None:
    """Verifica la firma y consume su nonce. `anclado=False` solo para las ranuras de pruebas (estado de la ranura).

    Con el ancla activa, las firmas de operador exigen el aval de la principal (`exigir_aval`, por defecto según el
    prefijo); solo la recuperación del registro y la autorrevocación del operador lo omiten.
    """
    registro_mod._ULTIMA_PRUEBA = None   # solo la firma que esta comprobación consuma puede avanzar después el registro
    if exigir_aval is None:
        exigir_aval = prefijo == PREFIJO_OPERADOR
    if not isinstance(firma, dict) or set(firma) - {"algoritmo", "fecha", "nonce", "valor", "firmante", "dominio"} \
            or firma.get("algoritmo") != ALGORITMO or firma.get("firmante", "brida") not in FIRMANTES:
        return "firma con forma no válida (algoritmo, fecha, nonce, valor)"
    if not _fecha_valida(firma.get("fecha")):
        return f"la fecha de la firma no es la de ahora (±{MAX_DESFASE_S // 60} min, UTC)"
    if not RE_NONCE.fullmatch(str(firma.get("nonce") or "")):
        return "nonce no válido"
    if not nucleo._verificar_firma(der, mensaje(partes, firma["fecha"], firma["nonce"], prefijo), firma.get("valor")):
        quien = "de operador" if prefijo.startswith("gestor-operador") else "de Brida"
        return f"la firma no corresponde a la clave {quien}, a esta acción o a esta huella"
    try:
        if anclado and _proveedor_ancla() is not None:
            # Primero se consume el nonce (la firma es criptográficamente válida) y después se exige el aval: una firma
            # rechazada por falta de aval no puede reenviarse cuando el operador ya esté avalado.
            firmante = "operador" if prefijo.startswith("gestor-operador") else "brida"
            prueba = _prueba(firma, mensaje(partes, firma["fecha"], firma["nonce"], prefijo), firmante)
            error = _consumir_nonce_anclado(firma, prueba)
            if error or not exigir_aval:
                return error
            return _motivo_operador_sin_aval(der)
        with _nonces() as usados:
            barrera = usados.get(CLAVE_BARRERA)
            if barrera is not None and _momento(firma["fecha"]).timestamp() <= barrera:
                return ("la firma es anterior a la última reparación del registro de nonces; "
                        "pide una firma nueva")
            if firma["nonce"] in usados:
                return "esa firma ya se usó (nonce repetido)"
            usados[firma["nonce"]] = nucleo._ahora().timestamp()
    except (OSError, ValueError, rutas.SinNvme):
        return ("el registro de nonces de firmas está dañado o no se puede leer: no se acepta ninguna firma hasta "
                "repararlo (firma nonces reparar, con la firma del operador)")
    return None


def _verificar_ranura(confirmacion, *, accion: str, huella: str, pin: _Pin) -> dict | None:
    """Verifica la confirmación solo contra las claves activas de `firma-ranura.json` de ESTE almacén fijado."""
    firma = (confirmacion or {}).get("firma") if isinstance(confirmacion, dict) else None
    if firma is None:
        return {"codigo": "firma", "mensaje": "hace falta la confirmación firmada de la ranura de pruebas (confirmacion.firma)"}
    try:
        claves = [x for x in ranuras._cargar_registro_ranura(pin) if x.get("estado") == "activa"]
        ambito = _ambito_actual(pin)
    except ValueError:
        return {"codigo": "firma", "mensaje": "el registro de la ranura no es válido; se rechaza la firma"}
    if not claves:
        return {"codigo": "firma", "mensaje": "no hay una clave registrada para esta ranura de pruebas"}
    seleccion = _partes_brida(firma, accion, str(huella or ""), f"ranura:{ambito['numero']}")
    if isinstance(seleccion, str):
        return {"codigo": "firma", "mensaje": seleccion}
    partes, prefijo = seleccion
    error = None
    for clave in claves:
        der = nucleo._der_clave(clave.get("clave_publica"))
        if not der:
            return {"codigo": "firma", "mensaje": "el registro de la ranura no es válido; se rechaza la firma"}
        error = _comprobar(firma, partes, der, prefijo, anclado=False)
        if error is None:
            motivo = _motivo_permiso(clave, accion, ambito)
            return {"codigo": "firma", "mensaje": motivo} if motivo else None
        if not error.startswith("la firma no corresponde"):
            return {"codigo": "firma", "mensaje": error}
    return {"codigo": "firma", "mensaje": error or "la firma no corresponde a una clave de la ranura de pruebas"}


class Verificacion:
    """Resultado de `verificacion()`. `error` es None si la confirmación se acepta. Si se acepta con una ranura de pruebas, la
    ranura queda fijada (abierta) hasta salir del bloque: `revalidar()` debe llamarse justo antes de la primera escritura
    del efecto, y el efecto debe ir dentro del bloque."""

    def __init__(self, error: dict | None, pin: "_Pin | None"):
        self.error = error
        self._pin = pin

    def revalidar(self) -> dict | None:
        """Vuelve a recorrer la ranura fijada. Error si cambió desde que se fijó; None si sigue igual o no hay ranura."""
        if self._pin is None:
            return None
        try:
            self._pin.revalidar()
        except VolumenNoResponde:
            return {"codigo": "firma", "mensaje": MENSAJE_VOLUMEN_NO_RESPONDE}
        except ValueError:
            return {"codigo": "firma", "mensaje": "la ranura de pruebas cambió antes de ejecutar; no se ha tocado nada"}
        return None


@contextlib.contextmanager
def verificacion(confirmacion, *, accion: str, huella: str):
    """Como `verificar()`, pero mantiene la ranura de pruebas fijada mientras dure el bloque cuando la firma se acepta.
    Dentro del bloque, `v.revalidar()` justo antes de escribir; el efecto no puede salir de la ranura sin que la
    revalidación lo detecte (ver el riesgo residual: la E/S por nombre no se hace por descriptores)."""
    if accion not in ACCIONES:
        yield Verificacion({"codigo": "firma", "mensaje": f"acción sin firma definida: {accion}"}, None)
        return
    try:
        pin = ranuras._fijar_ranura()
    except VolumenNoResponde:
        yield Verificacion({"codigo": "firma", "mensaje": MENSAJE_VOLUMEN_NO_RESPONDE}, None)
        return
    except ValueError:
        yield Verificacion({"codigo": "firma", "mensaje": "la raíz de datos de la ranura de pruebas no es válida; se rechaza la firma"}, None)
        return
    if pin is None:
        yield Verificacion(_verificar_sin_ranura(confirmacion, accion=accion, huella=huella), None)
        return
    try:
        error = _verificar_ranura(confirmacion, accion=accion, huella=huella, pin=pin)
        if error is None:
            # Tras la firma, la ranura se vuelve a recorrer: si una identidad cambió entre fijar y aceptar, se rechaza.
            pin.revalidar()
    except VolumenNoResponde:
        error = {"codigo": "firma", "mensaje": MENSAJE_VOLUMEN_NO_RESPONDE}
    except ValueError as cambio:
        # El detalle (qué componente cambió) va al mensaje técnico; la UI muestra solo el código.
        error = {"codigo": "firma", "mensaje": f"la ranura de pruebas cambió durante la verificación; se rechaza la firma ({cambio})"}
    try:
        yield Verificacion(error, pin if error is None else None)
    finally:
        pin.cerrar()


def verificar(confirmacion, *, accion: str, huella: str) -> dict | None:
    """El error (`{codigo: "firma", mensaje}`) que impide aceptar esta confirmación, o None. Se llama DESPUÉS de
    comprobar `confirmado` y la huella. Para el efecto que sigue, usar `verificacion()`."""
    with verificacion(confirmacion, accion=accion, huella=huella) as v:
        return v.error


def _verificar_sin_ranura(confirmacion, *, accion: str, huella: str) -> dict | None:
    """La verificación fuera de ranura: la firma de Brida o la del operador."""
    firma = (confirmacion or {}).get("firma") if isinstance(confirmacion, dict) else None
    if firma is None:
        return {"codigo": "firma", "mensaje": "hace falta la confirmación firmada por Brida (confirmacion.firma)"}
    if isinstance(firma, dict) and firma.get("firmante") == "operador":
        if accion not in ACCIONES_OPERADOR:
            return {"codigo": "firma", "mensaje": f"la clave de operador no puede firmar «{accion}»: solo Brida"}
        if "dominio" in firma:
            return {"codigo": "firma", "mensaje": "la firma de operador no lleva dominio: solo vale por la vía real"}
        try:
            der = nucleo._der_clave(nucleo._registro_operador().get("clave_publica"))
        except (OSError, ValueError, rutas.SinNvme):
            return {"codigo": "firma", "mensaje": "el registro de la clave de operador está dañado; se rechaza la firma"}
        if not der:
            return {"codigo": "firma", "mensaje": "no hay una clave de operador registrada (o está revocada)"}
        error = _comprobar(firma, (accion, str(huella or "")), der, prefijo=PREFIJO_OPERADOR)
        if error:
            return {"codigo": "firma", "mensaje": error}
        _anotar_operador("firma_aceptada", accion=accion, huella=str(huella or "")[:80])
        return None
    try:
        registro = _registro()
    except (OSError, ValueError, TypeError, rutas.SinNvme):
        return {"codigo": "firma", "mensaje": "el registro local de claves no es válido; se rechaza la firma"}
    claves = [x for x in registro["claves"] if x["estado"] == "activa"]
    if not claves:
        return {"codigo": "firma", "mensaje": "no hay una clave activa de Brida registrada"}
    seleccion = _partes_brida(firma, accion, str(huella or ""), "real")
    if isinstance(seleccion, str):
        return {"codigo": "firma", "mensaje": seleccion}
    partes, prefijo = seleccion
    suelo = _momento(registro["sello"]["fecha"]) if registro.get("sello") else None
    ambito = dict(AMBITO_REAL)
    error = None
    for clave in claves:
        der = nucleo._der_clave(clave["clave_publica"])
        if not der:
            return {"codigo": "firma", "mensaje": "el registro local de claves no es válido; se rechaza la firma"}
        error = _comprobar(firma, partes, der, prefijo)
        if error is None:
            motivo = _motivo_permiso(clave, accion, ambito, suelo)
            return {"codigo": "firma", "mensaje": motivo} if motivo else None
        if not error.startswith("la firma no corresponde a la clave de Brida"):
            return {"codigo": "firma", "mensaje": error}
    return {"codigo": "firma", "mensaje": error or "la firma no corresponde a una clave activa de Brida"}


def firmante(confirmacion) -> str | None:
    """Quién firmó una confirmación ya verificada: «operador», «brida» o None (sin firma)."""
    firma = (confirmacion or {}).get("firma") if isinstance(confirmacion, dict) else None
    if not isinstance(firma, dict):
        return None
    return "operador" if firma.get("firmante") == "operador" else "brida"


def _error_local(codigo: str, mensaje: str) -> dict:
    return {**estado(), "error": {"codigo": codigo, "mensaje": mensaje}}
