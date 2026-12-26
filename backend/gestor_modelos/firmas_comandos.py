"""Órdenes de gestión de claves: alta, rotación, revocación, alcance, recuperación, reparación y registro de la ranura."""
from __future__ import annotations

import contextlib
import hashlib
import json
import os
import secrets
import time

from . import rutas, util

from . import firmas_nucleo as nucleo
from . import firmas_almacen as almacen
from . import firmas_ranuras as ranuras
from . import firmas_verificacion as verificacion_mod
from . import firmas_autorizacion as autorizacion_mod
from .firmas_nucleo import (
    ACCIONES,
    ACCIONES_RANURA,
    ALGORITMO,
    AMBITO_REAL,
    AMBITO_SIN_ASIGNAR,
    CLAVE_BARRERA,
    ESTADO,
    ETIQUETA_BRIDA_PRUEBAS,
    MAX_CLAVES_BRIDA,
    NONCES,
    PREFIJO_OPERADOR,
    RE_HUELLA,
    RE_NONCE,
    TRANSACCION_PENDIENTE,
    VERSION_CONTRATO,
    VERSION_REGISTRO_RANURA,
    _anotar_operador,
    _crear_registro,
    _cuarentena,
    _entrada_clave,
    _fecha_caducidad_valida,
    _fecha_valida,
    _guardar_json_firmas,
    _igual,
    _leer_estado_json,
    _momento,
    _normalizar_etiqueta,
    _sha256_bytes,
    _validar_ambito,
    huella_solicitud_clave,
    mensaje,
    mensaje_dominio,
)
from .firmas_almacen import (
    ErrorAuditoriaFinal,
    MENSAJE_VOLUMEN_NO_RESPONDE,
    VolumenNoResponde,
    _bloquear_registro,
    _cerrojo_firmas,
    reconciliar_transaccion_pendiente,
)
from .firmas_ranuras import (
    REGISTRO_RANURA,
    _Pin,
    _ambito_actual,
)
from .firmas_registro import (
    ACCION_ALTA,
    ErrorAncla,
    _ancla,
    _anclar_registro,
    _barrera_anclada,
    _canon_ledger,
    _consumir,
    _guardar_registro,
    _iniciar_nonces,
    _ledger_en_disco,
    _leer_nonces,
    _proveedor_ancla,
    _prueba,
    _registro,
    _registro_preparado,
    _verificar_sello,
    sello_requerido,
)
from .firmas_verificacion import (
    _error_local,
    _partes_brida,
    estado,
)


def _guardar_registro_con_auditoria(
    registro: dict,
    *,
    accion: str,
    huella: str,
    etiqueta: str,
    evento: str,
    huella_operador: str | None = None,
    huella_principal: str | None = None,
    sello: dict | None = None,
) -> None:
    """Publica el registro y solo entonces asienta el evento; si el asiento falla, compensa.

    El evento de éxito nunca puede quedar escrito si el registro no llegó a publicarse: se audita
    después del rename atómico. Si la auditoría falla de forma definitiva, se restaura el registro previo
    (o se retira el nuevo si no había ninguno) antes de devolver el error accionable.

    Una caída entre la publicación y el asiento no pasa por esas compensaciones: antes de publicar se deja una
    marca de transacción (con el hash del registro nuevo) y `reconciliar_transaccion_pendiente` la cierra al
    siguiente intento, sin duplicar el asiento.
    """
    preparado = _registro_preparado(registro, sello)   # ValueError antes de tocar nada si falta el sello
    try:
        _anclar_registro(preparado)   # La generación anclada avanza ANTES de publicar (o ya es la anclada)
    except ErrorAncla as exc:
        raise OSError(f"el ancla de Brida no aceptó el registro: {exc}") from exc
    reconciliar_transaccion_pendiente()
    destino = rutas.estado_firmas(ESTADO)
    temporal = f"{destino}.transaccion-{os.getpid()}-{secrets.token_hex(8)}.tmp"
    texto_nuevo = json.dumps(preparado, ensure_ascii=False, indent=2) + "\n"
    _guardar_json_firmas(temporal, preparado, 0o600)
    try:
        anterior = rutas.leer_sensible(destino)
    except FileNotFoundError:
        anterior = None
    except OSError as exc:
        try:
            rutas.eliminar_temporal_sensible(temporal)
        except OSError:
            pass
        raise OSError(
            f"no se pudo leer el registro anterior antes de publicar: {exc}"
        ) from exc
    identificador = secrets.token_hex(8)
    marcador = rutas.estado_firmas(TRANSACCION_PENDIENTE)
    try:
        rutas.escribir_sensible(
            marcador,
            json.dumps({
                "id": identificador, "evento": evento, "accion": accion, "huella": huella,
                "etiqueta": etiqueta, "huella_operador": huella_operador,
                "huella_principal": huella_principal,
                "sha_nuevo": _sha256_bytes(texto_nuevo.encode("utf-8")),
                "sha_anterior": _sha256_bytes(anterior),
            }),
            0o600,
        )
        rutas.reemplazar_sensible(temporal, destino)
    except Exception:
        for sobrante in (temporal, marcador):
            try:
                rutas.eliminar_temporal_sensible(sobrante)
            except OSError:
                pass
        raise
    try:
        anotada = almacen._anotar_auditoria(
            evento,
            accion=accion,
            huella=huella,
            etiqueta=etiqueta,
            huella_operador=huella_operador,
            huella_principal=huella_principal,
            transaccion=identificador,
        )
        if not anotada:
            raise OSError("la función de auditoría rechazó el asiento final")
    except Exception as exc:
        try:
            if anterior is None:
                rutas.eliminar_temporal_sensible(destino)
            else:
                rutas.escribir_sensible(destino, anterior, 0o600)
            rutas.eliminar_temporal_sensible(marcador)
        except OSError as limpieza:
            raise ErrorAuditoriaFinal(
                f"falló la auditoría final y no se pudo restaurar el registro anterior: {limpieza}. "
                "El registro puede haber quedado publicado: la marca de transacción sigue pendiente y la "
                "próxima reconciliación asentará lo que el registro contenga"
            ) from exc
        raise ErrorAuditoriaFinal(
            f"falló la auditoría final; el registro anterior quedó intacto: {exc}"
        ) from exc
    try:
        rutas.eliminar_temporal_sensible(marcador)
    except OSError:
        # El cambio ya está publicado y asentado: si la marca queda, la reconciliación la cierra sin duplicar.
        pass


def registrar_ranura(datos) -> dict:
    """`firma ranura registrar --json-stdin {version_contrato, clave_publica}`: alta de la clave pública en el registro
    del almacén de la ranura que opera este backend. Con la config real se rechaza siempre."""
    try:
        pin = ranuras._fijar_ranura()
    except VolumenNoResponde:
        return _error_local("ranura", MENSAJE_VOLUMEN_NO_RESPONDE)
    except ValueError:
        return _error_local("ranura", "la raíz de datos de la ranura de pruebas no es válida")
    if pin is None:
        return _error_local("ranura", "esta orden solo existe para una ranura de pruebas")
    try:
        return _alta_ranura(pin, datos)
    finally:
        pin.cerrar()


def _alta_ranura(pin: _Pin, datos) -> dict:
    if not isinstance(datos, dict) or datos.get("version_contrato") != VERSION_CONTRATO \
            or set(datos) != {"version_contrato", "clave_publica"}:
        return _error_local("entrada", "campos: version_contrato, clave_publica")
    der = nucleo._der_clave(datos.get("clave_publica"))
    if not der:
        return _error_local("clave", "clave_publica debe ser SPKI DER base64 de una clave P-256")
    huella = nucleo._huella_clave(der)
    ruta = os.path.join(pin.almacen, REGISTRO_RANURA)
    abridor = lambda: os.open(
        REGISTRO_RANURA + ".lock", os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW | os.O_CLOEXEC,
        0o600, dir_fd=pin.fd,
    )
    try:
        pila = contextlib.ExitStack()
        cerrojo = pila.enter_context(util.cerrojo(ruta, no_seguir=True, abridor=abridor))
    except util.ErrorAperturaCerrojo:
        return _error_local("registro", "no se puede abrir el cerrojo del registro de la ranura")
    with pila:
        try:
            actual = ranuras._cargar_registro_ranura(pin)
        except ValueError:
            return _error_local("registro", "el registro de la ranura no es válido")
        if not actual:
            _iniciar_nonces()   # primera alta de la ranura: su ledger (en el sandbox de la ranura) empieza vacío
        if not any(_igual(x.get("huella_clave"), huella) and x.get("estado") == "activa" for x in actual):
            if len(actual) >= MAX_CLAVES_BRIDA:
                return _error_local("limite", "se alcanzó el máximo de claves de la ranura")
            entrada = _entrada_clave(ETIQUETA_BRIDA_PRUEBAS, datos["clave_publica"], huella,
                                     time.strftime("%F %T"), ambito=_ambito_actual(pin),
                                     acciones=list(ACCIONES_RANURA))
            try:
                pin.revalidar()
            except VolumenNoResponde:
                return _error_local("ranura", MENSAJE_VOLUMEN_NO_RESPONDE)
            except ValueError:
                return _error_local("ranura", "la ranura de pruebas cambió durante el alta; no se registra la clave")
            util.guardar_json(ruta, {"version_registro": VERSION_REGISTRO_RANURA, "claves": [*actual, entrada]}, 0o600)
    return {"version_contrato": VERSION_CONTRATO, "error": None, "alta_ranura": {"huella_clave": huella}}


def registrar_clave_local(datos) -> dict:
    """Alta local explícita, autorizada por operador y ausente de las rutas de `app_api`."""
    if not isinstance(datos, dict) or datos.get("version_contrato") != VERSION_CONTRATO \
            or set(datos) != {"version_contrato", "etiqueta", "clave_publica", "confirmacion"}:
        return _error_local("entrada", "campos: version_contrato, etiqueta, clave_publica, confirmacion")
    try:
        etiqueta = _normalizar_etiqueta(datos.get("etiqueta"))
    except ValueError:
        return _error_local("entrada", "etiqueta no válida (1–64 caracteres, sin controles)")
    if etiqueta != ETIQUETA_BRIDA_PRUEBAS:
        return _error_local("etiqueta", "el operador solo puede registrar claves Brida Pruebas")
    der = nucleo._der_clave(datos.get("clave_publica"))
    if not der:
        return _error_local("clave", "clave_publica debe ser SPKI DER base64 de una clave P-256")
    publica = datos["clave_publica"]
    huella = nucleo._huella_clave(der)
    try:
        solicitud = huella_solicitud_clave(etiqueta, publica)
    except ValueError:
        return _error_local("clave", "clave pública no válida")
    if not almacen._solo_usuario_local():
        return _error_local("local", "el alta solo se admite desde la sesión local del propietario del estado")

    try:
        with _bloquear_registro():
            registro = _registro()
            existente = next((x for x in registro["claves"] if _igual(x["huella_clave"], huella)), None)
            if existente:
                if existente["estado"] == "revocada":
                    return _error_local("revocada", "esta clave ya fue revocada y no puede reactivarse")
                if existente["etiqueta"] == etiqueta:
                    return {**estado(), "error": None, "alta_local": {"estado": "ya_activa", "etiqueta": etiqueta}}
                return _error_local("duplicada", "la clave ya está registrada con otra etiqueta")
            if len(registro["claves"]) >= MAX_CLAVES_BRIDA:
                return _error_local("limite", "se alcanzó el máximo de claves registradas")
            operador_actual = nucleo._registro_operador()
            if nucleo._der_clave(operador_actual.get("clave_publica")) == der:
                return _error_local("clave", "la clave de Brida no puede ser la clave de operador")
            if any(x["etiqueta"] == etiqueta and x["estado"] == "activa" for x in registro["claves"]):
                return _error_local("etiqueta", "ya hay una clave activa con esa etiqueta")
            error, operador = autorizacion_mod._comprobar_operador_local(
                datos.get("confirmacion"), "firma.brida.registrar", solicitud, etiqueta)
            if error:
                return _error_local("firma", error)
            operador_fp = str(operador.get("huella_clave"))
            try:
                autorizacion_anotada = almacen._anotar_auditoria(
                    "clave_brida_alta_autorizada",
                    accion="firma.brida.registrar",
                    huella=huella,
                    etiqueta=etiqueta,
                    huella_operador=operador_fp,
                )
            except OSError as exc:
                return _error_local(
                    "auditoria",
                    f"falló la auditoría de autorización; no se registró la clave: {exc}",
                )
            if not autorizacion_anotada:
                return _error_local(
                    "auditoria",
                    "no se pudo escribir la auditoría de autorización; no se registró la clave",
                )
            entrada = _entrada_clave(etiqueta, publica, huella, time.strftime("%F %T"))
            claves = [*registro["claves"], entrada]
            principal = registro.get("huella_principal")
            if principal is None and not any(x["estado"] == "activa" for x in registro["claves"]) \
                    and etiqueta == "Brida instalada":
                principal = huella
            nuevo = _crear_registro(claves, principal, alguna_vez=True, generacion=registro["generacion"] + 1)
            try:
                _guardar_registro_con_auditoria(
                    nuevo,
                    accion="firma.brida.registrar",
                    huella=huella,
                    etiqueta=etiqueta,
                    evento="clave_brida_registrada",
                    huella_operador=operador_fp,
                )
            except ErrorAuditoriaFinal as exc:
                return _error_local("auditoria", str(exc))
            except (OSError, ValueError, TypeError, rutas.SinNvme):
                return _error_local(
                    "estado",
                    "no se pudo publicar el registro de claves; el estado anterior se conserva",
                )
            _anotar_operador("clave_brida_registrada", accion="firma.brida.registrar", huella_clave=huella,
                             etiqueta=etiqueta, actor_uid=os.getuid(), origen="usuario_local")
            return {**estado(), "error": None, "alta_local": {"estado": "registrada", "etiqueta": etiqueta}}
    except (OSError, ValueError, TypeError, rutas.SinNvme):
        return _error_local("registro", "no se pudo validar o bloquear el registro local de claves")


def registrar_pruebas_desde_brida(datos) -> dict:
    """Da de alta «Brida Pruebas» con firma de la clave principal y auditoría local."""
    accion = "firma.brida.pruebas.registrar"
    if not isinstance(datos, dict) or datos.get("version_contrato") != VERSION_CONTRATO \
            or set(datos) != {"version_contrato", "etiqueta", "clave_publica", "confirmacion"}:
        return _error_local("entrada", "campos: version_contrato, etiqueta, clave_publica, confirmacion")
    if datos.get("etiqueta") != ETIQUETA_BRIDA_PRUEBAS:
        return _error_local("etiqueta", "esta acción solo registra la etiqueta Brida Pruebas")
    publica = datos.get("clave_publica")
    der = nucleo._der_clave(publica)
    if not der:
        return _error_local("clave", "clave_publica debe ser SPKI DER base64 de una clave P-256")
    huella = nucleo._huella_clave(der)
    if not almacen._solo_usuario_local():
        return _error_local("local", "el alta solo se admite desde la sesión local del propietario del estado")
    confirmacion = datos.get("confirmacion")
    if not isinstance(confirmacion, dict) or set(confirmacion) != {"firma"}:
        return _error_local("firma", "el alta necesita una firma de Brida ligada a la huella de la clave")
    firma = confirmacion.get("firma")
    if not isinstance(firma, dict) or set(firma) - {"dominio"} != {"algoritmo", "fecha", "nonce", "valor"}:
        return _error_local("firma", "la autorización debe proceder de la clave principal de Brida instalada")

    try:
        with _bloquear_registro():
            registro = _registro()
            principal = next((x for x in registro["claves"]
                             if _igual(x["huella_clave"], registro.get("huella_principal"))
                             and x["estado"] == "activa"), None)
            if principal is None or principal["etiqueta"] != "Brida instalada":
                return _error_local("principal", "no hay una clave principal activa de Brida instalada")
            existente = next((x for x in registro["claves"] if _igual(x["huella_clave"], huella)), None)
            if existente:
                if existente["estado"] == "revocada":
                    return _error_local("revocada", "esta clave ya fue revocada y no puede reactivarse")
                if existente["etiqueta"] == ETIQUETA_BRIDA_PRUEBAS:
                    return {**estado(), "error": None,
                            "alta_local": {"estado": "ya_activa", "etiqueta": ETIQUETA_BRIDA_PRUEBAS}}
                return _error_local("duplicada", "la clave ya está registrada con otra etiqueta")
            if len(registro["claves"]) >= MAX_CLAVES_BRIDA:
                return _error_local("limite", "se alcanzó el máximo de claves registradas")
            der_principal = nucleo._der_clave(principal.get("clave_publica"))
            if not der_principal or der_principal == der:
                return _error_local("clave", "la clave principal no puede registrarse como Brida Pruebas")
            if any(x["etiqueta"] == ETIQUETA_BRIDA_PRUEBAS and x["estado"] == "activa"
                   for x in registro["claves"]):
                return _error_local("etiqueta", "ya hay otra clave activa con la etiqueta Brida Pruebas")
            seleccion = _partes_brida(firma, accion, huella, "real")   # v1 o v2 «real» (con el ancla, v2)
            if isinstance(seleccion, str):
                return _error_local("firma", seleccion)
            error = verificacion_mod._comprobar(firma, seleccion[0], der_principal, seleccion[1])
            if error:
                return _error_local("firma", error)
            huella_principal = str(principal["huella_clave"])
            try:
                autorizacion_anotada = almacen._anotar_auditoria(
                    "clave_brida_alta_autorizada",
                    accion=accion,
                    huella=huella,
                    etiqueta=ETIQUETA_BRIDA_PRUEBAS,
                    huella_principal=huella_principal,
                )
            except OSError as exc:
                return _error_local(
                    "auditoria",
                    f"falló la auditoría de autorización; no se registró la clave: {exc}",
                )
            if not autorizacion_anotada:
                return _error_local(
                    "auditoria",
                    "no se pudo escribir la auditoría de autorización; no se registró la clave",
                )
            entrada = _entrada_clave(ETIQUETA_BRIDA_PRUEBAS, publica, huella, time.strftime("%F %T"))
            nuevo = _crear_registro([*registro["claves"], entrada], huella_principal, alguna_vez=True,
                                    generacion=registro["generacion"] + 1)
            try:
                _guardar_registro_con_auditoria(
                    nuevo,
                    accion=accion,
                    huella=huella,
                    etiqueta=ETIQUETA_BRIDA_PRUEBAS,
                    evento="clave_brida_registrada",
                    huella_principal=huella_principal,
                )
            except ErrorAuditoriaFinal as exc:
                return _error_local("auditoria", str(exc))
            except (OSError, ValueError, TypeError, rutas.SinNvme):
                return _error_local(
                    "estado",
                    "no se pudo publicar el registro local; el estado anterior se conserva",
                )
            return {**estado(), "error": None,
                    "alta_local": {"estado": "registrada", "etiqueta": ETIQUETA_BRIDA_PRUEBAS}}
    except (OSError, ValueError, TypeError, rutas.SinNvme):
        return _error_local("registro", "no se pudo validar o bloquear el registro local de claves")


def revocar_clave_local(datos) -> dict:
    """Revoca una clave secundaria sin borrarla ni poder retirar la clave de Brida instalada."""
    if not isinstance(datos, dict) or datos.get("version_contrato") != VERSION_CONTRATO \
            or set(datos) != {"version_contrato", "huella_clave", "confirmacion"}:
        return _error_local("entrada", "campos: version_contrato, huella_clave, confirmacion")
    huella = datos.get("huella_clave")
    if not isinstance(huella, str) or not RE_HUELLA.fullmatch(huella):
        return _error_local("entrada", "huella_clave no válida")
    if not almacen._solo_usuario_local():
        return _error_local("local", "la revocación solo se admite desde la sesión local del propietario del estado")
    try:
        with _bloquear_registro():
            registro = _registro()
            indice = next((i for i, x in enumerate(registro["claves"]) if _igual(x["huella_clave"], huella)), None)
            if indice is None:
                return _error_local("estado", "la clave no existe en el registro local")
            clave = registro["claves"][indice]
            # La principal se identifica por su huella, nunca por la etiqueta.
            if _igual(clave["huella_clave"], registro.get("huella_principal")):
                return _error_local("protegida", "la clave principal no se revoca por esta ruta")
            if clave["etiqueta"] != ETIQUETA_BRIDA_PRUEBAS:
                return _error_local("protegida", "esta ruta local solo revoca claves Brida Pruebas")
            if clave["estado"] != "activa":
                return _error_local("estado", "la clave ya está revocada")
            error, operador = autorizacion_mod._comprobar_operador_local(
                datos.get("confirmacion"), "firma.brida.revocar", huella, clave["etiqueta"])
            if error:
                return _error_local("firma", error)
            operador_fp = str(operador.get("huella_clave"))
            try:
                autorizacion_anotada = almacen._anotar_auditoria(
                    "clave_brida_revocacion_autorizada",
                    accion="firma.brida.revocar",
                    huella=huella,
                    etiqueta=clave["etiqueta"],
                    huella_operador=operador_fp,
                )
            except OSError as exc:
                return _error_local(
                    "auditoria",
                    f"falló la auditoría de autorización; no se revocó la clave: {exc}",
                )
            if not autorizacion_anotada:
                return _error_local(
                    "auditoria",
                    "no se pudo escribir la auditoría de autorización; no se revocó la clave",
                )
            claves = list(registro["claves"])
            claves[indice] = {**clave, "estado": "revocada", "revocada_el": time.strftime("%F %T")}
            try:
                _guardar_registro_con_auditoria(
                    _crear_registro(claves, registro.get("huella_principal"), alguna_vez=True,
                                    generacion=registro["generacion"] + 1),
                    accion="firma.brida.revocar",
                    huella=huella,
                    etiqueta=clave["etiqueta"],
                    evento="clave_brida_revocada",
                    huella_operador=operador_fp,
                )
            except ErrorAuditoriaFinal as exc:
                return _error_local("auditoria", str(exc))
            except (OSError, ValueError, TypeError, rutas.SinNvme):
                return _error_local(
                    "estado",
                    "no se pudo publicar la revocación; el estado anterior se conserva",
                )
            _anotar_operador("clave_brida_revocada", accion="firma.brida.revocar", huella_clave=huella,
                             etiqueta=clave["etiqueta"], actor_uid=os.getuid(), origen="usuario_local")
            sellos = autorizacion_mod._invalidar_autorizaciones()
            return {**estado(), "error": None, "revocacion_local": {"estado": "revocada", "etiqueta": clave["etiqueta"]},
                    "sellos": sellos}
    except (OSError, ValueError, TypeError, rutas.SinNvme):
        return _error_local("registro", "no se pudo validar o bloquear el registro local de claves")


def asignar_alcance_clave(datos) -> dict:
    """`firma brida alcance asignar --json-stdin`: el operador asigna acciones y ámbito a una clave secundaria.

    La confirmación del operador firma `firma.brida.alcance`, la etiqueta y la huella canónica de la política
    (huella de clave + ámbito + acciones + caducidad). Solo cambia metadatos: no toca la clave ni su huella.

    Conceder permisos a una secundaria exige además el `sello` del operador sobre el registro COMPLETO resultante. Sin
    `sello`, no se escribe nada ni se consume la confirmación: la respuesta trae `error.codigo: "sello"` y
    `sello_requerido` (huella canónica y generación) para `gestor-operador firmar-registro`.
    """
    campos = {"version_contrato", "huella_clave", "ambito", "acciones", "caduca_el", "confirmacion"}
    if not isinstance(datos, dict) or datos.get("version_contrato") != VERSION_CONTRATO \
            or not campos <= set(datos) or set(datos) - campos - {"sello"}:
        return _error_local("entrada", "campos: version_contrato, huella_clave, ambito, acciones, caduca_el, "
                                       "confirmacion, sello?")
    huella = datos.get("huella_clave")
    if not isinstance(huella, str) or not RE_HUELLA.fullmatch(huella):
        return _error_local("entrada", "huella_clave no válida")
    try:
        ambito = _validar_ambito(datos.get("ambito"))
        acciones = datos.get("acciones")
        caduca = datos.get("caduca_el")
        if ambito["tipo"] == "sin_asignar" or not isinstance(acciones, list) or not acciones \
                or any(not isinstance(a, str) or a not in ACCIONES for a in acciones) \
                or len(acciones) != len(set(acciones)):
            raise ValueError("alcance no válido")
        if caduca is not None and not _fecha_caducidad_valida(caduca):
            raise ValueError("fecha no válida")
    except (ValueError, TypeError):
        return _error_local("alcance", "ámbito, acciones o caducidad no válidos")
    if not almacen._solo_usuario_local():
        return _error_local("local", "la asignación solo se admite desde la sesión local del propietario del estado")
    politica = {"huella_clave": huella, "ambito": ambito, "acciones": sorted(acciones), "caduca_el": caduca}
    huella_politica = "sha256:" + hashlib.sha256(
        json.dumps(politica, sort_keys=True, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
    ).hexdigest()[:32]
    try:
        with _bloquear_registro():
            registro = _registro()
            indice = next((i for i, x in enumerate(registro["claves"]) if _igual(x["huella_clave"], huella)), None)
            if indice is None:
                return _error_local("estado", "la clave no existe en el registro local")
            clave = registro["claves"][indice]
            if clave["estado"] != "activa":
                return _error_local("estado", "la clave ya está revocada")
            if _igual(clave["huella_clave"], registro.get("huella_principal")) or clave["etiqueta"] == "Brida instalada":
                return _error_local("protegida", "la clave principal no se reasigna")
            claves = list(registro["claves"])
            claves[indice] = {**clave, "ambito": ambito, "acciones": list(acciones), "caduca_el": caduca}
            nuevo = _crear_registro(claves, registro.get("huella_principal"), alguna_vez=True,
                                    generacion=registro["generacion"] + 1)
            sello = datos.get("sello")
            if sello is None:
                return {**_error_local("sello", "conceder permisos exige el sello del operador sobre el registro "
                                                "resultante (gestor-operador firmar-registro)"),
                        "sello_requerido": sello_requerido(nuevo)}
            try:
                _verificar_sello(nuevo, sello)
            except (OSError, ValueError, rutas.SinNvme) as exc:
                return _error_local("sello", str(exc))
            error, operador = autorizacion_mod._comprobar_operador_local(
                datos.get("confirmacion"), "firma.brida.alcance", huella_politica, clave["etiqueta"])
            if error:
                return _error_local("firma", error)
            try:
                _guardar_registro_con_auditoria(
                    nuevo, accion="firma.brida.alcance", huella=huella, etiqueta=clave["etiqueta"],
                    evento="clave_brida_alcance", huella_operador=str(operador.get("huella_clave")), sello=sello,
                )
            except ErrorAuditoriaFinal as exc:
                return _error_local("auditoria", str(exc))
            except (OSError, ValueError, TypeError, rutas.SinNvme):
                return _error_local("estado", "no se pudo publicar el alcance; el estado anterior se conserva")
            _anotar_operador("clave_brida_alcance", accion="firma.brida.alcance", huella_clave=huella,
                             etiqueta=clave["etiqueta"], actor_uid=os.getuid(), origen="usuario_local")
            return {**estado(), "error": None,
                    "alcance": {"huella_clave": huella, "ambito": ambito,
                                "acciones": list(acciones), "caduca_el": caduca}}
    except (OSError, ValueError, TypeError, rutas.SinNvme):
        return _error_local("registro", "no se pudo validar o bloquear el registro local de claves")


def _sha256_archivo(ruta: str) -> str | None:
    try:
        return "sha256:" + hashlib.sha256(rutas.leer_sensible(ruta)).hexdigest()
    except FileNotFoundError:
        return None


def recuperar_registro(datos) -> dict:
    """`firma brida recuperar --json-stdin {version_contrato, clave_publica, confirmacion}`.

    Única salida de un registro de claves DAÑADO: el operador registrado firma `firma.registro.recuperar` ligada a la
    huella sha256 de los bytes dañados y a la huella de la clave principal nueva (la de Brida instalada). El archivo
    dañado se aparta en cuarentena (no se borra) y se publica un registro con esa principal y nada más; las secundarias
    se vuelven a dar de alta. Con un registro válido o sin operador, se rechaza. Si el registro de operador también
    está dañado no hay vía firmada: la recuperación es manual.
    """
    if not isinstance(datos, dict) or datos.get("version_contrato") != VERSION_CONTRATO \
            or set(datos) != {"version_contrato", "clave_publica", "confirmacion"}:
        return _error_local("entrada", "campos: version_contrato, clave_publica, confirmacion")
    der = nucleo._der_clave(datos.get("clave_publica"))
    if not der:
        return _error_local("clave", "clave_publica debe ser SPKI DER base64 de una clave P-256")
    huella = nucleo._huella_clave(der)
    if not almacen._solo_usuario_local():
        return _error_local("local", "la recuperación solo se admite desde la sesión local del propietario del estado")
    ruta = rutas.estado_firmas(ESTADO)
    try:
        with _bloquear_registro():
            try:
                _registro()
                return _error_local("estado", "el registro de claves no está dañado; no hay nada que recuperar")
            except ValueError:
                pass
            huella_danado = _sha256_archivo(ruta)
            if huella_danado is None:
                return _error_local("estado", "no hay registro de claves que recuperar")
            confirmacion = datos.get("confirmacion")
            if not isinstance(confirmacion, dict) or set(confirmacion) != {"confirmado", "huella", "firma"} \
                    or confirmacion.get("confirmado") is not True or not _igual(confirmacion.get("huella"), huella_danado):
                return _error_local("firma", "la recuperación necesita una confirmación del operador ligada a los "
                                             "bytes dañados (huella sha256 del archivo)")
            firma = confirmacion.get("firma")
            if not isinstance(firma, dict) or firma.get("firmante") != "operador" or "dominio" in firma:
                return _error_local("firma", "la recuperación requiere la firma del operador registrado")
            try:
                operador = nucleo._registro_operador()
            except ValueError:
                return _error_local("registro_operador", "el registro de operador también está dañado: la "
                                                         "recuperación es manual (con el registro de operador)")
            der_operador = nucleo._der_clave(operador.get("clave_publica"))
            if not der_operador:
                return _error_local("firma", "no hay una clave de operador activa")
            if der_operador == der:
                return _error_local("clave", "la clave principal no puede ser la clave de operador")
            try:
                ancla = _ancla("atestar", {})
            except ErrorAncla as exc:
                return _error_local("ancla", f"no se pudo comprobar el ancla de Brida: {exc}")
            if ancla is not None and not _igual(
                    ancla["huella_principal"] if ancla["estado"] == "alta" else ancla["huella_activa"], huella):
                return _error_local("ancla", "la principal recuperada no es la que Brida tiene anclada en su llavero")
            # El backend no exige aval (el registro, y con él la principal que avaló, está dañado); con el ancla, el
            # auxiliar sí lo exige al consumir la prueba: verifica el aval con su propia clave activa.
            error = verificacion_mod._comprobar(firma, ("firma.registro.recuperar", huella_danado, huella), der_operador,
                               prefijo=PREFIJO_OPERADOR, exigir_aval=False)
            if error:
                return _error_local("firma", error)
            entrada = _entrada_clave("Brida instalada", datos["clave_publica"], huella, time.strftime("%F %T"),
                                     ambito=AMBITO_REAL, acciones=list(ACCIONES))
            # Con el ancla, el registro recuperado lleva la generación anclada + 1 y el ancla avanza ANTES de apartar
            # el dañado y publicar; así un registro restaurado (generación vieja) se recupera sin reabrir nada.
            recuperado = _crear_registro([entrada], huella, alguna_vez=True,
                                         generacion=0 if ancla is None or ancla["estado"] != "alta"
                                         else ancla["generacion_registro"] + 1)
            try:
                _anclar_registro(recuperado)
            except ErrorAncla as exc:
                return _error_local("ancla", f"el ancla de Brida no aceptó el registro recuperado: {exc}")
            apartado = _cuarentena(ruta)
            try:
                _guardar_registro_con_auditoria(
                    recuperado,
                    accion="firma.registro.recuperar", huella=huella, etiqueta="Brida instalada",
                    evento="registro_recuperado", huella_operador=str(operador.get("huella_clave")),
                )
            except ErrorAuditoriaFinal as exc:
                return _error_local("auditoria", str(exc))
            _anotar_operador("registro_recuperado", accion="firma.registro.recuperar", huella_clave=huella,
                             actor_uid=os.getuid(), origen="usuario_local")
            return {**estado(), "error": None,
                    "recuperacion": {"estado": "recuperado", "cuarentena": os.path.basename(apartado),
                                     "huella_danado": huella_danado}}
    except (OSError, TypeError, rutas.SinNvme) as exc:
        return _error_local("registro", f"no se pudo recuperar el registro local de claves: {exc}")


def reparar_nonces(datos) -> dict:
    """`firma nonces reparar --json-stdin {version_contrato, confirmacion}`.

    Con el ledger de nonces dañado no se acepta ninguna firma. El operador firma `firma.nonces.reparar` ligada a la
    huella sha256 de los bytes dañados; esa firma se verifica (clave, fecha ±10 min) SIN pasar por el ledger roto. El
    archivo se aparta en cuarentena y el ledger nuevo lleva una BARRERA: nunca se acepta una firma fechada en el
    instante de la reparación o antes, así que nada consumido puede repetirse.
    """
    if not isinstance(datos, dict) or datos.get("version_contrato") != VERSION_CONTRATO \
            or set(datos) != {"version_contrato", "confirmacion"}:
        return _error_local("entrada", "campos: version_contrato, confirmacion")
    if not almacen._solo_usuario_local():
        return _error_local("local", "la reparación solo se admite desde la sesión local del propietario del estado")
    ruta = rutas.estado_firmas(NONCES)
    try:
        with _cerrojo_firmas(NONCES + ".lock"):
            try:
                _leer_nonces()
                return _error_local("estado", "el registro de nonces no está dañado; no hay nada que reparar")
            except ValueError:
                pass
            huella_danado = _sha256_archivo(ruta)
            confirmacion = datos.get("confirmacion")
            if huella_danado is None or not isinstance(confirmacion, dict) \
                    or set(confirmacion) != {"confirmado", "huella", "firma"} \
                    or confirmacion.get("confirmado") is not True or not _igual(confirmacion.get("huella"), huella_danado):
                return _error_local("firma", "la reparación necesita una confirmación del operador ligada a los "
                                             "bytes dañados (huella sha256 del archivo)")
            firma = confirmacion.get("firma")
            if not isinstance(firma, dict) or set(firma) != {"algoritmo", "fecha", "nonce", "valor", "firmante"} \
                    or firma.get("firmante") != "operador" or firma.get("algoritmo") != ALGORITMO:
                return _error_local("firma", "la reparación requiere la firma del operador registrado")
            try:
                der = nucleo._der_clave(nucleo._registro_operador().get("clave_publica"))
            except ValueError:
                return _error_local("registro_operador", "el registro de operador está dañado: reparación manual")
            if not der:
                return _error_local("firma", "no hay una clave de operador activa")
            if not _fecha_valida(firma.get("fecha")) or not RE_NONCE.fullmatch(str(firma.get("nonce") or "")) \
                    or not nucleo._verificar_firma(der, mensaje(("firma.nonces.reparar", huella_danado), firma["fecha"],
                                                         firma["nonce"], PREFIJO_OPERADOR), firma.get("valor")):
                return _error_local("firma", "la firma del operador no corresponde a esta reparación")
            barrera = max(nucleo._ahora().timestamp(), _momento(firma["fecha"]).timestamp())
            nuevo = {CLAVE_BARRERA: barrera, firma["nonce"]: nucleo._ahora().timestamp()}
            try:
                ancla = _ancla("atestar", {})
                if ancla is not None and ancla["estado"] == "alta":
                    # Con el ancla, el ledger reparado es solo la barrera (≥ la fecha más alta consumida y ≥ la de esta
                    # firma, que así tampoco se puede repetir) y el ancla lo acepta con la firma del operador como
                    # prueba ANTES de publicarlo.
                    nuevo = _barrera_anclada(ancla, firma["fecha"])
                    prueba = _prueba(firma, mensaje(("firma.nonces.reparar", huella_danado), firma["fecha"],
                                                    firma["nonce"], PREFIJO_OPERADOR), "operador")
                    _ancla("reiniciar", {"prueba": prueba, "generacion_ledger": ancla["generacion_ledger"] + 1,
                                         "ledger_nuevo": _canon_ledger(nuevo)})
            except ErrorAncla as exc:
                return _error_local("ancla", f"el ancla de Brida no aceptó el ledger reparado: {exc}")
            apartado = _cuarentena(ruta)
            _guardar_json_firmas(ruta, nuevo, 0o600)
        almacen._anotar_auditoria("nonces_reparados", accion="firma.nonces.reparar", huella=huella_danado, etiqueta=None)
        _anotar_operador("nonces_reparados", accion="firma.nonces.reparar", actor_uid=os.getuid(),
                         origen="usuario_local")
        return {**estado(), "error": None,
                "reparacion": {"estado": "reparado", "cuarentena": os.path.basename(apartado)}}
    except (OSError, TypeError, rutas.SinNvme) as exc:
        return _error_local("registro", f"no se pudo reparar el registro de nonces: {exc}")


def _alta_anclada(huella: str, der: bytes, firma_alta, generacion_registro: int = 0,
                  migracion: bool = False) -> tuple[int, str | None]:
    """El alta inicial solo vale para la clave que Brida tiene activa y consume el ancla una sola vez.

    Devuelve (generación con la que se publica el registro, motivo del rechazo o None). Con el ancla ya dada de alta,
    solo se admite volver a registrar SU principal (registro perdido o borrado: no concede nada nuevo), con la
    generación anclada. Sin alta, hace falta la prueba firmada por la clave nueva (`alta`: firma v2 «real» sobre
    `firma.brida.alta` y su huella); el ledger con su nonce se publica solo DESPUÉS de que el ancla lo acepte.

    Migración (`migracion=True`): la principal ya registrada antes del ancla se ancla con la misma prueba y con la
    generación de su registro. Si el ledger falta, se ancla con barrera (pudo borrarse con firmas consumidas).
    """
    if _proveedor_ancla() is None:
        return 0, None
    with _cerrojo_firmas(NONCES + ".lock"):
        try:
            ancla = _ancla("atestar", {})
        except ErrorAncla as exc:
            return 0, f"no se pudo consultar el ancla de Brida: {exc}"
        if ancla["estado"] == "alta":
            if _igual(ancla["huella_principal"], huella):
                return ancla["generacion_registro"], None
            return 0, ("el alta inicial de Brida ya se consumió para otra clave: el ancla del llavero no admite una "
                       "principal nueva sin la firma de la actual (rotación)")
        if not _igual(ancla["huella_activa"], huella):
            return 0, "la clave no es la que Brida instalada tiene en su Secure Enclave; no se da de alta"
        if not isinstance(firma_alta, dict) or set(firma_alta) != {"algoritmo", "fecha", "nonce", "valor", "dominio"} \
                or firma_alta.get("algoritmo") != ALGORITMO or firma_alta.get("dominio") != "real" \
                or not _fecha_valida(firma_alta.get("fecha")) or not RE_NONCE.fullmatch(str(firma_alta.get("nonce") or "")):
            return 0, "el alta exige la prueba firmada por la clave nueva (alta: firma v2 «real» de firma.brida.alta)"
        bytes_alta = mensaje_dominio("real", ACCION_ALTA, huella, firma_alta["fecha"], firma_alta["nonce"])
        if not nucleo._verificar_firma(der, bytes_alta, firma_alta.get("valor")):
            return 0, "la prueba del alta no es una firma de la clave nueva sobre firma.brida.alta y su huella"
        ruta = rutas.estado_firmas(NONCES)
        try:
            presente = _leer_estado_json(ruta) is not None
        except (OSError, ValueError):
            presente = True
        datos = _ledger_en_disco()
        if datos is None and (presente or migracion):
            # Ledger dañado o (en una migración) ausente: barrera en el instante actual para lo anterior al alta y la
            # prueba del alta, recién verificada, como única marca.
            ahora = nucleo._ahora().timestamp()
            nuevo = {CLAVE_BARRERA: ahora, firma_alta["nonce"]: ahora}
        else:
            nuevo, motivo = _consumir(datos if datos is not None else {}, firma_alta)
            if motivo:
                return 0, motivo
        try:
            _ancla("alta", {"prueba": _prueba(firma_alta, bytes_alta, "brida"),
                            "generacion_registro": generacion_registro, "ledger_nuevo": _canon_ledger(nuevo)})
        except ErrorAncla as exc:
            return 0, f"no se pudo dar de alta en el ancla de Brida: {exc}"
        try:
            _guardar_json_firmas(ruta, nuevo, 0o600)
        except OSError as exc:
            return 0, f"el ancla aceptó el alta pero no se pudo publicar el registro de nonces: {exc}"
        return generacion_registro, None


def registrar(datos) -> dict:
    if not isinstance(datos, dict) or datos.get("version_contrato") != VERSION_CONTRATO \
            or set(datos) - {"version_contrato", "clave_publica", "rotacion", "alta"}:
        return _error_local("entrada", "campos: version_contrato, clave_publica, rotacion?, alta?")
    nueva = nucleo._der_clave(datos.get("clave_publica"))
    if not nueva:
        return _error_local("clave", "clave_publica: base64 del SPKI DER de una clave P-256")
    huella = nucleo._huella_clave(nueva)
    try:
        with _bloquear_registro():
            registro = _registro()
            primaria = next((x for x in registro["claves"]
                             if _igual(x["huella_clave"], registro.get("huella_principal"))
                             and x["estado"] == "activa"), None)
            if primaria and _igual(primaria["huella_clave"], huella):
                if datos.get("alta") is not None:
                    # Migración de una instalación anterior al ancla (o ya anclada: no hace nada).
                    _, error_ancla = _alta_anclada(huella, nueva, datos["alta"], registro["generacion"],
                                                   migracion=True)
                    if error_ancla:
                        return _error_local("ancla", error_ancla)
                return {**estado(), "error": None}
            if primaria is None and registro["registrada_alguna_vez"]:
                return _error_local("estado", "no hay clave activa; la recuperación exige una alta local de operador")
            if primaria is None:
                if registro["claves"]:
                    return _error_local("estado", "el registro conserva claves previas; el alta inicial ya no está permitida")
                generacion, error_ancla = _alta_anclada(huella, nueva, datos.get("alta"))
                if error_ancla:
                    return _error_local("ancla", error_ancla)
                entrada = _entrada_clave("Brida instalada", datos["clave_publica"], huella, time.strftime("%F %T"),
                                         ambito=AMBITO_REAL, acciones=list(ACCIONES))
                _guardar_registro(_crear_registro([entrada], huella, alguna_vez=True, generacion=generacion))
                if _proveedor_ancla() is None:
                    _iniciar_nonces()   # alta inicial sin ancla: el ledger empieza vacío, sin barrera
                return {**estado(), "error": None}
            der_actual = nucleo._der_clave(primaria["clave_publica"])
            error = verificacion_mod._comprobar(datos.get("rotacion"), (datos["clave_publica"],), der_actual,
                               prefijo="brida-rotacion:v1") if datos.get("rotacion") else \
                "ya hay una clave registrada: sustituirla exige la firma de la actual (rotacion)"
            if error:
                return _error_local("firma", error)
            if any(_igual(x["huella_clave"], huella) for x in registro["claves"]):
                return _error_local("clave", "la clave nueva ya figura en el registro")
            ahora = time.strftime("%F %T")
            claves = []
            for x in registro["claves"]:
                if x is primaria:
                    claves.append({**x, "estado": "revocada", "revocada_el": ahora})
                elif x["estado"] == "activa" and x["ambito"]["tipo"] != "sin_asignar":
                    # El sello y el aval del operador eran de la principal anterior: las secundarias pierden sus
                    # permisos y el operador las vuelve a asignar (y a sellar) con la principal nueva.
                    claves.append({**x, "ambito": dict(AMBITO_SIN_ASIGNAR), "acciones": [], "caduca_el": None})
                else:
                    claves.append(x)
            claves.append(_entrada_clave(primaria["etiqueta"], datos["clave_publica"], huella, ahora,
                                         ambito=primaria["ambito"], acciones=list(primaria["acciones"]),
                                         caduca_el=primaria["caduca_el"]))
            nuevo_registro = _crear_registro(claves, huella, alguna_vez=True, generacion=registro["generacion"] + 1)
            try:
                _anclar_registro(nuevo_registro)   # El ancla avanza la generación ANTES de publicar
            except ErrorAncla as exc:
                return _error_local("ancla", f"el ancla de Brida no aceptó la rotación: {exc}")
            _guardar_registro(nuevo_registro)
            return {**estado(), "error": None, "sellos": autorizacion_mod._invalidar_autorizaciones()}
    except (OSError, ValueError, TypeError, rutas.SinNvme):
        return _error_local("registro", "el registro local de claves está dañado o no se pudo actualizar; no se trata "
                                        "como primera alta (recuperación: firma brida recuperar con la firma del operador)")
