"""Sellos HMAC de decisiones duraderas y alta, revocación y comprobación local de la clave de operador."""
from __future__ import annotations

import contextlib
import hashlib
import hmac
import json
import os
import secrets
import time

from . import rutas

from . import firmas_nucleo as nucleo
from . import firmas_verificacion as verificacion_mod
from .firmas_nucleo import (
    ACCIONES_OPERADOR,
    ESTADO_OPERADOR,
    ETIQUETA_BRIDA_PRUEBAS,
    PREFIJO_OPERADOR,
    PREFIJO_OPERADOR_REVOCAR,
    SELLO,
    VERSION_CONTRATO,
    _anotar_operador,
    _cuarentena,
    _guardar_json_firmas,
    _igual,
    estado_operador,
)
from .firmas_almacen import (
    _cerrojo_firmas,
)
from .firmas_registro import (
    _iniciar_nonces,
    _registro,
)
from .firmas_verificacion import (
    _partes_brida,
    verificacion,
)

# ── Autorización duradera de la política automática ───────────────────────────────────────────────── Modelo de
# amenaza: el sello NO es una frontera de seguridad frente a procesos del mismo usuario. Esos procesos pueden leer la
# clave del sello (`firma-sello.json`, 0600) y modificar el backend y su estado. El sello protege contra acciones
# accidentales y contra la reutilización de firmas. Las acciones manuales siguen exigiendo la firma (Secure Enclave)
# en todos los casos.
#
# La confirmación de `actualizaciones.politica` es de un solo uso (consume nonce) y caduca a los 10 minutos: no puede
# ser la credencial de cada pasada. El alta firmada (`alta_autorizacion`) la verifica UNA vez y sella la autorización
# con el elemento, el canal y la huella de la política. Cada pasada solo comprueba ese sello. Si cambian el elemento
# o el canal, el sello deja de valer. Al revocar o rotar claves de firma se borran la clave del sello y las
# autorizaciones guardadas (`_invalidar_autorizaciones`): la pasada automática no vuelve a estar autorizada hasta un
# alta firmada nueva.
VERSION_AUTORIZACION = 2
CAMPOS_AUTORIZACION = {"version", "accion", "elemento", "canal", "automatico", "huella", "fecha_alta", "modo", "sello"}
CANALES_AUTORIZABLES = ("estable", "beta", "fijado")


def _clave_sello(*, crear: bool = True) -> bytes | None:
    """La clave local del sello, creada con 0600 la primera vez."""
    ruta = rutas.estado_firmas(SELLO)
    with _cerrojo_firmas(SELLO + ".lock"):
        try:
            clave = rutas.leer_sensible(ruta)[:33]
        except FileNotFoundError:
            clave = b""
        if len(clave) == 32:
            return clave
        if not crear:
            return None
        clave = secrets.token_bytes(32)
        rutas.escribir_sensible(ruta, clave, 0o600)
        return clave


def _base_autorizacion(elemento: str, canal: str, huella: str, fecha_alta: str) -> dict:
    return {"version": VERSION_AUTORIZACION, "accion": "actualizaciones.politica", "elemento": elemento,
            "canal": canal, "automatico": True, "huella": huella, "fecha_alta": fecha_alta, "modo": "firma"}


def _canon_autorizacion(datos: dict) -> bytes:
    """El mensaje del sello: exactamente los campos de la autorización menos el sello."""
    return json.dumps(datos, sort_keys=True, ensure_ascii=False, separators=(",", ":")).encode("utf-8")


def sellar(datos: dict) -> str:
    """El sello local de una decisión ya verificada. No verifica nada: sellar sin haber comprobado la confirmación daría
    por buena una decisión que nadie tomó."""
    clave = _clave_sello()
    if clave is None:   # `crear=True` no devuelve None salvo un fallo de permisos del estado
        raise OSError("no se pudo crear la clave local del sello")
    return _sello(clave, datos)


def _sello(clave: bytes, datos: dict) -> str:
    return "sha256:" + hmac.new(clave, _canon_autorizacion(datos), hashlib.sha256).hexdigest()


def sello_valido(datos: dict, sello) -> bool:
    """¿Selló este backend exactamente `datos`? Falso si se rotó o revocó una clave de firma desde entonces."""
    try:
        clave = _clave_sello(crear=False)
        return clave is not None and hmac.compare_digest(_sello(clave, datos), str(sello or ""))
    except (OSError, ValueError):
        return False


def _sellar_autorizacion(elemento: str, canal: str, huella: str, fecha_alta: str) -> dict:
    """Solo la llama `alta_autorizacion`, tras verificar la confirmación. No es un alta: sin verificación, no sella."""
    datos = _base_autorizacion(elemento, canal, huella, fecha_alta)
    return {**datos, "sello": sellar(datos)}


def alta_autorizacion(confirmacion, *, elemento: str, canal: str, huella: str,
                      fecha_alta: str) -> tuple[dict | None, str | None]:
    """Alta firmada de la política automática de UN elemento: verifica la confirmación de
    `actualizaciones.politica` (consume su nonce, una vez) y devuelve (autorización sellada, None) o (None, motivo).

    Es la única vía que sella. Las selladas sin firma por versiones anteriores ya no autorizan."""
    if canal not in CANALES_AUTORIZABLES or not isinstance(confirmacion, dict):
        return None, "canal o confirmación no válidos para la autorización"
    with verificacion(confirmacion, accion="actualizaciones.politica", huella=huella) as v:
        if v.error:
            return None, v.error["mensaje"]
        if error := v.revalidar():   # justo antes de sellar (escritura); la ranura sigue fijada en este bloque
            return None, error["mensaje"]
        try:
            return _sellar_autorizacion(elemento, canal, huella, fecha_alta), None
        except (OSError, ValueError) as error:
            return None, f"no se pudo guardar la autorización duradera: {error}"


def autorizacion_valida(elemento: str, autorizacion) -> bool:
    """¿La política persistida conserva el sello de este backend para ESE elemento? Ni firmas ni nonces."""
    if not isinstance(autorizacion, dict) or set(autorizacion) != CAMPOS_AUTORIZACION:
        return False
    if autorizacion.get("version") != VERSION_AUTORIZACION \
            or autorizacion.get("accion") != "actualizaciones.politica" \
            or autorizacion.get("elemento") != elemento or autorizacion.get("automatico") is not True \
            or autorizacion.get("canal") not in CANALES_AUTORIZABLES \
            or autorizacion.get("modo") not in ("firma", "compatibilidad") \
            or not isinstance(autorizacion.get("huella"), str) \
            or not isinstance(autorizacion.get("fecha_alta"), str):
        return False
    return sello_valido({k: v for k, v in autorizacion.items() if k != "sello"}, autorizacion.get("sello"))


def alta_permiso(confirmacion, *, accion: str, huella: str) -> tuple[dict | None, dict | None]:
    """Un permiso duradero para exactamente `huella`: verifica la confirmación de la persona (consume su nonce) y devuelve
    (permiso sellado, None) o (None, error). Rotar o revocar la clave de firma borra la del sello y lo invalida."""
    if not isinstance(confirmacion, dict) or confirmacion.get("confirmado") is not True or confirmacion.get("huella") != huella:
        return None, {"codigo": "confirmacion", "mensaje": "Hace falta la confirmación con la huella preparada"}
    with verificacion(confirmacion, accion=accion, huella=huella) as v:
        if error := v.error or v.revalidar():
            return None, error
        datos = {"accion": accion, "huella": huella, "fecha": nucleo._ahora().isoformat(timespec="seconds"),
                 "modo": "firma"}
        clave = _clave_sello()
        if clave is None:
            return None, {"codigo": "firma", "mensaje": "no se pudo crear la clave local del sello"}
        return {**datos, "sello": hmac.new(clave, _canon_autorizacion(datos), hashlib.sha256).hexdigest()}, None


def permiso_valido(permiso, *, accion: str, huella: str) -> bool:
    """¿Conserva este permiso el sello de este backend para ESA acción y ESA huella?"""
    if not isinstance(permiso, dict) or set(permiso) != {"accion", "huella", "fecha", "modo", "sello"} \
            or permiso["accion"] != accion or permiso["huella"] != huella or permiso["modo"] != "firma":
        return False
    try:
        clave = _clave_sello(crear=False)
        if clave is None:
            return False
        esperado = hmac.new(clave, _canon_autorizacion({k: v for k, v in permiso.items() if k != "sello"}),
                            hashlib.sha256).hexdigest()
    except (OSError, TypeError, ValueError):
        return False
    return hmac.compare_digest(esperado, str(permiso["sello"]))


def _invalidar_autorizaciones() -> dict:
    """Tras revocar o rotar una clave de firma: borra la clave HMAC del sello y retira las autorizaciones guardadas.

    Llamar solo después de verificar la firma de la revocación o rotación. Si la retirada del registro falla, la clave
    ya borrada deja inválidos todos los sellos (fail-closed); el resultado lo declara."""
    ruta = rutas.estado_firmas(SELLO)
    try:
        with _cerrojo_firmas(SELLO + ".lock"):
            with contextlib.suppress(FileNotFoundError):
                os.remove(ruta)
    except OSError as error:
        return {"clave_borrada": False, "politicas_retiradas": 0,
                "error": f"no se pudo borrar la clave del sello: {error}"}
    try:
        from . import actualizaciones_elemento
        retiradas = actualizaciones_elemento.retirar_autorizaciones()
    except (ImportError, OSError, ValueError, TypeError) as error:
        return {"clave_borrada": True, "politicas_retiradas": 0,
                "error": f"clave borrada; no se pudieron retirar las autorizaciones guardadas: {error}"}
    return {"clave_borrada": True, "politicas_retiradas": retiradas, "error": None}


def registrar_operador(datos) -> dict:
    """`firma operador registrar --json-stdin {version_contrato, clave_publica, confirmacion?}`. El PRIMER registro de la
    historia no pide firma (como el primero de Brida); cualquier otro (sustituir, volver a registrar tras revocar o
    RECUPERAR un registro de operador dañado) exige la firma de Brida sobre `operador.registrar` y la huella de la clave
    nueva. Una firma de Brida presente se verifica siempre y se guarda como AVAL de la principal: solo un operador
    avalado puede sellar el registro de claves. Un registro dañado nunca cuenta como primer registro: se aparta en
    cuarentena tras la firma de Brida."""
    sal = {"version_contrato": VERSION_CONTRATO, "operador": estado_operador(), "error": None}
    if not isinstance(datos, dict) or datos.get("version_contrato") != VERSION_CONTRATO \
            or set(datos) - {"version_contrato", "clave_publica", "confirmacion"}:
        return {**sal, "error": {"codigo": "entrada", "mensaje": "campos: version_contrato, clave_publica, confirmacion?"}}
    nueva = nucleo._der_clave(datos.get("clave_publica"))
    if not nueva:
        return {**sal, "error": {"codigo": "clave", "mensaje": "clave_publica: base64 del SPKI DER de una clave P-256"}}
    huella_nueva = nucleo._huella_clave(nueva)
    try:
        r = nucleo._registro_operador()
        danado = False
    except ValueError:
        r, danado = {}, True
    except (OSError, rutas.SinNvme) as exc:
        return {**sal, "error": {"codigo": "registro_operador", "mensaje": f"no se puede leer el registro de operador: {exc}"}}
    try:
        # Con el operador dañado, el sello del registro no se puede comprobar: solo se localiza la principal, cuya firma
        # (el aval) exige esta recuperación. El sello se vuelve a verificar en cada lectura posterior.
        registro = _registro(verificar_sello=not danado)
    except (OSError, ValueError, TypeError, rutas.SinNvme):
        return {**sal, "error": {"codigo": "registro", "mensaje": "el registro de claves de Brida no es válido; "
                                                                  "no se registra un operador"}}
    principal = next((x for x in registro["claves"] if _igual(x["huella_clave"], registro.get("huella_principal"))
                      and x["estado"] == "activa"), None)
    brida = nucleo._der_clave(principal["clave_publica"]) if principal else None
    if brida and nueva == brida:
        return {**sal, "error": {"codigo": "clave", "mensaje": "la clave de operador no puede ser la de Brida"}}
    firma = ((datos.get("confirmacion") or {}).get("firma") if isinstance(datos.get("confirmacion"), dict) else None)
    exige_brida = danado or bool(r.get("registrada_alguna_vez"))
    if exige_brida and (not isinstance(firma, dict) or firma.get("firmante", "brida") != "brida" or not brida):
        motivo = ("el registro de operador está dañado: recuperarlo" if danado else "ya hubo una clave de operador: registrar otra")
        return {**sal, "error": {"codigo": "firma", "mensaje": f"{motivo} exige la firma de Brida (operador.registrar)"}}
    aval = None
    if firma is not None:
        if not isinstance(firma, dict) or firma.get("firmante", "brida") != "brida" or not brida:
            return {**sal, "error": {"codigo": "firma", "mensaje": "el aval del operador es la firma de la clave principal de Brida"}}
        seleccion = _partes_brida(firma, "operador.registrar", huella_nueva, "real")   # v1 o v2 «real»
        error = seleccion if isinstance(seleccion, str) else verificacion_mod._comprobar(firma, seleccion[0], brida, seleccion[1])
        if error:
            return {**sal, "error": {"codigo": "firma", "mensaje": error}}
        aval = {"huella_principal": principal["huella_clave"], "algoritmo": firma["algoritmo"], "fecha": firma["fecha"],
                "nonce": firma["nonce"], "valor": firma["valor"], **({"dominio": "real"} if "dominio" in firma else {})}
    misma = bool(r.get("clave_publica")) and _igual(r.get("huella_clave"), huella_nueva)
    rutas.asegurar_firmas()
    if danado:
        _cuarentena(rutas.estado_firmas(ESTADO_OPERADOR))
    if not exige_brida and not registro["claves"]:
        _iniciar_nonces()   # primer operador de una instalación sin claves de Brida: el ledger empieza vacío
    _guardar_json_firmas(
        rutas.estado_firmas(ESTADO_OPERADOR),
        {
            "clave_publica": datos["clave_publica"],
            "huella_clave": huella_nueva,
            "registrada_el": r.get("registrada_el") if misma else time.strftime("%F %T"),
            "registrada_alguna_vez": True,
            **({"aval_principal": aval} if aval else {}),
        },
        0o600,
    )
    _anotar_operador("registrada", huella_clave=huella_nueva, con_firma_de_brida=aval is not None,
                     recuperado=danado)
    sellos = _invalidar_autorizaciones() if exige_brida and not misma else None   # sustitución = rotación
    return {**sal, "operador": estado_operador(), **({"sellos": sellos} if sellos else {})}


def revocar_operador(datos) -> dict:
    """`firma operador revocar --json-stdin {version_contrato, confirmacion: {firma}}`: con la firma de Brida
    (`operador.revocar` sobre la huella de la clave de operador) o con la de la propia clave de operador
    (`gestor-operador-revocar:v1\\n<huella_clave>\\n<fecha>\\n<nonce>`). Volver a registrar exige después a Brida."""
    sal = {"version_contrato": VERSION_CONTRATO, "operador": estado_operador(), "error": None}
    try:
        r = nucleo._registro_operador()
    except (OSError, ValueError, rutas.SinNvme):
        return {**sal, "error": {"codigo": "registro_operador",
                                 "mensaje": "el registro de operador está dañado; no se puede revocar desde él"}}
    der = nucleo._der_clave(r.get("clave_publica"))
    if not der:
        return {**sal, "error": {"codigo": "estado", "mensaje": "no hay una clave de operador registrada"}}
    firma = ((datos or {}).get("confirmacion") or {}).get("firma") if isinstance(datos, dict) \
        and isinstance(datos.get("confirmacion"), dict) else None
    if not isinstance(firma, dict) or (firma.get("firmante") == "operador" and "dominio" in firma):
        return {**sal, "error": {"codigo": "firma", "mensaje": "revocar exige la firma de Brida o la del operador"}}
    if firma.get("firmante") == "operador":
        error = verificacion_mod._comprobar(firma, (r["huella_clave"],), der, prefijo=PREFIJO_OPERADOR_REVOCAR)
    else:
        try:
            brida = nucleo._der_clave(_registro().get("clave_publica"))
        except (OSError, ValueError, TypeError, rutas.SinNvme):
            brida = None
        seleccion = _partes_brida(firma, "operador.revocar", r["huella_clave"], "real")   # v1 o v2 «real»
        error = ("no hay clave de Brida" if not brida else seleccion if isinstance(seleccion, str)
                 else verificacion_mod._comprobar(firma, seleccion[0], brida, seleccion[1]))
    if error:
        return {**sal, "error": {"codigo": "firma", "mensaje": error}}
    rutas.asegurar_firmas()
    _guardar_json_firmas(
        rutas.estado_firmas(ESTADO_OPERADOR),
        {
            **{k: v for k, v in r.items() if k != "aval_principal"},
            "clave_publica": None,
            "revocada_el": time.strftime("%F %T"),
            "registrada_alguna_vez": True,
        },
        0o600,
    )
    _anotar_operador("revocada", huella_clave=r["huella_clave"], por=firma.get("firmante", "brida"))
    return {**sal, "operador": estado_operador(), "sellos": _invalidar_autorizaciones()}


def _comprobar_operador_local(confirmacion, accion: str, huella: str,
                              etiqueta: str | None = None) -> tuple[str | None, dict | None]:
    if accion not in ACCIONES_OPERADOR:
        return "acción no autorizada para el operador", None
    acciones_pruebas = {"firma.brida.registrar", "firma.brida.revocar", "firma.brida.alcance"}
    if accion in acciones_pruebas:
        if etiqueta != ETIQUETA_BRIDA_PRUEBAS:
            return "estas acciones solo se autorizan para la etiqueta Brida Pruebas", None
        partes = (accion, etiqueta, huella)
    else:
        if etiqueta is not None:
            return "la etiqueta solo se admite para acciones de Brida Pruebas", None
        partes = (accion, huella)
    if not isinstance(confirmacion, dict) or set(confirmacion) != {"confirmado", "huella", "firma"} \
            or confirmacion.get("confirmado") is not True or confirmacion.get("huella") != huella:
        return "la operación local necesita una confirmación de operador ligada a esta clave", None
    firma = confirmacion.get("firma")
    if not isinstance(firma, dict) or firma.get("firmante") != "operador" or "dominio" in firma:
        return "la operación local requiere la firma del operador registrado", None
    try:
        operador = nucleo._registro_operador()
    except (OSError, ValueError, rutas.SinNvme):
        return "el registro de la clave de operador está dañado; no se acepta su firma", None
    der = nucleo._der_clave(operador.get("clave_publica"))
    if not der:
        return "no hay una clave de operador activa", None
    error = verificacion_mod._comprobar(firma, partes, der, prefijo=PREFIJO_OPERADOR)
    return error, operador if error is None else None
