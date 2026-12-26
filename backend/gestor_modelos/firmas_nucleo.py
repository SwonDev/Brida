"""Fundamentos compartidos de las firmas de Brida: constantes, tiempo, claves públicas P-256, mensajes firmados y el registro de la clave de operador.

Lo usan los demás módulos de firmas; este no importa ninguno de ellos.
"""
from __future__ import annotations

import base64
import datetime
import hashlib
import hmac
import json
import os
import re
import secrets
import shutil
import subprocess
import tempfile
import time
import unicodedata

from . import rutas


VERSION_CONTRATO = 1
ALGORITMO = "ecdsa-p256-sha256"
MAX_DESFASE_S = 600
VIDA_NONCE_S = 2 * 86400
ESTADO = "firma-brida.json"
AUDITORIA = "firma-brida-auditoria.jsonl"
# Marca de la transacción de publicación en curso. Vive en el HOME (nombre `firma-*`, secreto por clasificación)
# y permite cerrar la auditoría de un alta o revocación publicada si el proceso cae antes de asentarla.
TRANSACCION_PENDIENTE = rutas.TRANSACCION_FIRMAS_PENDIENTE
VERSION_REGISTRO = 3
VERSION_REGISTRO_RANURA = 2
MAX_CLAVES_BRIDA = 16
AMBITO_REAL = {"tipo": "real"}
AMBITO_SIN_ASIGNAR = {"tipo": "sin_asignar"}
ACCIONES_RANURA = ("benchmark.ejecutar",)
NONCES = "firma-nonces.json"
SELLO = "firma-sello.json"
OPENSSL = "/usr/bin/openssl"
PREFIJO_SPKI_P256 = bytes.fromhex("3059301306072a8648ce3d020106082a8648ce3d03010703420004")
RE_NONCE = re.compile(r"[A-Za-z0-9_-]{16,64}")
RE_FECHA = re.compile(r"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ")
RE_HUELLA = re.compile(r"sha256:[0-9a-f]{32}")
# El formato v2 firma también el dominio de uso. v1 (sin dominio) solo vale por la vía real; una ranura exige v2 con
# «ranura:<n>» de ESA ranura, y la vía real acepta v2 solo con «real».
PREFIJO_CONFIRMACION = "brida-confirmacion:v1"
PREFIJO_CONFIRMACION_DOMINIO = "brida-confirmacion:v2"
RE_DOMINIO = re.compile(r"real|ranura:(?:[1-9]|1[0-2])")
# Sello del operador sobre el registro completo (huella canónica y generación).
PREFIJO_SELLO_REGISTRO = "gestor-operador-registro:v1"
CAMPOS_SELLO = frozenset({"firmante", "huella_operador", "algoritmo", "fecha", "nonce", "valor"})
CAMPOS_AVAL = frozenset({"huella_principal", "algoritmo", "fecha", "nonce", "valor"})
# Marca de barrera dentro del ledger de nonces. No es un nonce válido (RE_NONCE no admite «#»).
CLAVE_BARRERA = "#barrera"
ACCIONES = {
    "autopiloto.ejecutar": "autopiloto ejecutar (también la migración)",
    "autopiloto.revertir": "autopiloto revertir (vuelta atrás de la migración)",
    "autopiloto.ensayar": "autopiloto ensayar (prueba en seco de la migración)",
    "identificar.importar.enlazar": "identificar importar con accion enlazar",
    "identificar.importar.mover": "identificar importar con accion mover",
    "identificar.importar.copiar": "identificar importar con accion copiar",
    "plan.ejecutar": "plan ejecutar <plan_id> (descarga)",
    "motor.instalar": "motor-instalar confirmar",
    "motor.desinstalar": "motor-desinstalar (borra sus programas y cachés; los modelos y los ajustes se quedan)",
    "aprovision.confirmar": "autoaprovision confirmar (instala los modelos y motores elegidos y acepta sus licencias)",
    "ajuste.contexto": "ajuste contexto", "ajuste.razonamiento": "ajuste razonamiento", "ajuste.motor": "ajuste motor",
    "ajuste.imponer": "ajuste imponer", "ajuste.activar": "ajuste activar",
    "ajuste.flash": "ajuste flash (Flash Attention por defecto de un modelo de llama.cpp)",
    "ajuste.capas": "ajuste capas (capas en la GPU por defecto de un modelo de llama.cpp)",
    "limpieza.ejecutar": "limpieza ejecutar",
    "limpieza.restaurar": "limpieza restaurar (desde la papelera del almacenamiento)",
    "generar.guardar": "generar guardar (la salida efímera pasa a su carpeta)",
    "generar.descartar": "generar descartar (borra la salida efímera)",
    "conversion.ejecutar": "convertir y cuantizar un modelo (crea una salida junto al original)",
    "conversion.revertir": "revertir una conversión (borra solo el resultado generado)",
    "generaciones.borrar": "generaciones borrar (a la papelera del almacenamiento)",
    "generaciones.restaurar": "generaciones restaurar (desde la papelera del almacenamiento)",
    "modelo.cargar": "cargar UN modelo (enciende su servicio compartido y comprueba que responde)",
    "modelo.liberar": "liberar UN modelo (apaga su servicio y comprueba que baja la memoria)",
    "modelo.reiniciar": "reiniciar UN modelo (liberar y volver a cargar el mismo modelo)",
    "asistente.reparacion": "asistente aplicar-reparacion (plan de diagnóstico confirmado)",
    "memoria.calibrar": "memoria calibrar (carga temporal de un modelo para medir su memoria)",
    "generar.componentes": "generar componentes (descarga los componentes que le faltan a un modelo)",
    "motor.revertir": "motor-revertir (vuelta a la versión anterior)",
    "actualizar_modelo.revertir": "actualizar-modelo revertir (vuelta a la revisión anterior)",
    "actualizar_modelo.ejecutar": "actualizar-modelo",
    "actualizar_modelo.borrar_anterior": "actualizar-modelo borrar-anterior",
    "mejora_modelo.cambiar": "mejora-modelo (activa o quita la visión o el borrador especulativo de un modelo)",
    "actualizaciones.runtime": "actualizaciones elemento runtime (MLX o binario de runtimes-locales)",
    "actualizaciones.nodo": "actualizaciones elemento nodo (actualizar, encender o apagar)",
    "actualizaciones.revertir": "actualizaciones revertir elemento (snapshot de runtime o nodo)",
    "actualizaciones.politica": "actualizaciones política automática (opt-in firmado por elemento)",
    "benchmark.ejecutar": "benchmark",
    "benchmark_multimedia.ejecutar": "benchmark-multimedia ejecutar (medida estándar por modalidad)",
    "mflux_qlip.activar": "mflux-qlip activar (opt-in de la aceleración qlip-mlx en MFLUX)",
    "pendientes.probar": "probar los modelos pendientes",
    "modelo.autorizar_codigo": "modelo-ejecucion autorizar (deja ejecutar el código que trae un modelo, en esa revisión)",
    # Clave de operador: solo Brida registra (tras el primero) o revoca la clave de operador.
    "operador.registrar": "registrar la clave de operador (con la firma de Brida, salvo el primer registro)",
    "operador.revocar": "revocar la clave de operador",
    "firma.brida.registrar": "registrar una clave local de Brida Pruebas",
    "firma.brida.revocar": "revocar una clave local de Brida Pruebas",
    "firma.brida.pruebas.registrar": "autorizar desde Brida instalada el alta local de Brida Pruebas",
    "firma.brida.alcance": "asignar acciones y ámbito a una clave secundaria (operador)",
    "firma.registro.recuperar": "recuperar un registro de claves dañado (operador, ligado a sus bytes)",
    "firma.nonces.reparar": "reparar un registro de nonces dañado (operador, ligado a sus bytes)",
}

# ── Clave de operador ───────────────────────────────────────────────── Para las tareas automáticas del backend por
# CLI. Da TRAZABILIDAD y una LISTA CERRADA, no aislamiento: cualquier proceso del mismo usuario puede invocar la
# herramienta que firma; la frontera real es esta lista, que comprueba el backend (la herramienta la repite solo como
# defensa adicional). Nada de borrar, limpiar, importar ni revertir: eso sigue siendo solo de Brida.
# `generar.guardar|descartar`, solo de trabajos lanzados con `origen: "operador"` (lo comprueba `generar`).
ACCIONES_OPERADOR = ("plan.ejecutar", "generar.componentes", "benchmark.ejecutar", "benchmark_multimedia.ejecutar",
                     "memoria.calibrar", "motor.instalar", "generar.guardar", "generar.descartar",
                     "firma.brida.registrar", "firma.brida.revocar", "firma.brida.alcance",
                     "firma.registro.recuperar", "firma.nonces.reparar")
ESTADO_OPERADOR = "firma-operador.json"
PREFIJO_OPERADOR = "gestor-operador:v1"
PREFIJO_OPERADOR_REVOCAR = "gestor-operador-revocar:v1"
FIRMANTES = ("brida", "operador")
ETIQUETA_BRIDA_PRUEBAS = "Brida Pruebas"


def _ahora() -> datetime.datetime:
    return datetime.datetime.now(datetime.timezone.utc)


def _igual(a, b) -> bool:
    """Comparación en tiempo constante de huellas y valores de firma (texto). Cualquier otro tipo: distinto."""
    if not isinstance(a, str) or not isinstance(b, str):
        return False
    return hmac.compare_digest(a.encode("utf-8"), b.encode("utf-8"))


def _leer_estado_json(ruta: str):
    """JSON de un registro de firmas. None SOLO si el archivo no existe.

    Bytes ilegibles, UTF-8 o JSON inválido lanzan ValueError: la corrupción nunca equivale a «no hay registro». Los
    errores de E/S (permisos, enlaces, volumen) se propagan como OSError y también fallan cerrado.
    """
    try:
        crudo = rutas.leer_sensible(ruta)
    except FileNotFoundError:
        return None
    try:
        return json.loads(crudo.decode("utf-8"))
    except (UnicodeDecodeError, ValueError) as exc:
        raise ValueError(f"{os.path.basename(ruta)} está dañado") from exc


def _cuarentena(ruta: str) -> str:
    """Aparta un registro dañado junto a él (mismo directorio, sin borrarlo) y devuelve la ruta nueva."""
    destino = f"{ruta}.danado-{time.strftime('%Y%m%d%H%M%S')}-{secrets.token_hex(4)}"
    rutas.reemplazar_sensible(ruta, destino)
    return destino


def _normalizar_etiqueta(etiqueta) -> str:
    if not isinstance(etiqueta, str):
        raise ValueError("etiqueta no válida")
    resultado = unicodedata.normalize("NFC", etiqueta).strip()
    if not 1 <= len(resultado) <= 64 or any(unicodedata.category(c).startswith("C") for c in resultado):
        raise ValueError("etiqueta no válida")
    return resultado


def _entrada_clave(etiqueta: str, publica: str, huella: str, registrada: str,
                   estado_clave: str = "activa", revocada: str | None = None,
                   *, ambito: dict | None = None, acciones: list[str] | None = None,
                   caduca_el: str | None = None) -> dict:
    etiqueta = _normalizar_etiqueta(etiqueta)
    if ambito is None:
        # Sin ámbito explícito, ninguno: los permisos nunca se deducen de la etiqueta.
        ambito, acciones = dict(AMBITO_SIN_ASIGNAR), []
    return {"etiqueta": etiqueta, "clave_publica": publica, "huella_clave": huella,
            "estado": estado_clave, "registrada_el": registrada, "revocada_el": revocada,
            "ambito": dict(ambito), "acciones": list(acciones or []), "caduca_el": caduca_el}


def _validar_ambito(valor) -> dict:
    if not isinstance(valor, dict):
        raise ValueError("registro de claves no válido")
    if valor.get("tipo") == "real" and set(valor) == {"tipo"}:
        return dict(AMBITO_REAL)
    if valor.get("tipo") == "sin_asignar" and set(valor) == {"tipo"}:
        return dict(AMBITO_SIN_ASIGNAR)
    if valor.get("tipo") == "ranura" and set(valor) == {"tipo", "numero"}:
        numero = valor.get("numero")
        if isinstance(numero, int) and not isinstance(numero, bool) and 1 <= numero <= 12:
            return {"tipo": "ranura", "numero": numero}
    raise ValueError("registro de claves no válido")


def _fecha_caducidad_valida(valor) -> bool:
    if not isinstance(valor, str) or not RE_FECHA.fullmatch(valor):
        return False
    try:
        datetime.datetime.strptime(valor, "%Y-%m-%dT%H:%M:%SZ")
    except ValueError:
        return False
    return True


def _momento(texto: str) -> datetime.datetime:
    return datetime.datetime.strptime(texto, "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=datetime.timezone.utc)


def _validar_entrada_clave(valor, *, version: int = VERSION_REGISTRO) -> dict:
    campos = {"etiqueta", "clave_publica", "huella_clave", "estado", "registrada_el", "revocada_el"}
    if not isinstance(valor, dict):
        raise ValueError("registro de claves no válido")
    if version == 2:
        if set(valor) != campos:
            raise ValueError("registro de claves no válido")
    elif set(valor) != campos | {"ambito", "acciones", "caduca_el"}:
        raise ValueError("registro de claves no válido")
    der = _der_clave(valor.get("clave_publica"))
    if not der:
        raise ValueError("registro de claves no válido")
    huella = _huella_clave(der)
    if valor.get("huella_clave") != huella or valor.get("estado") not in ("activa", "revocada"):
        raise ValueError("registro de claves no válido")
    registrada = valor.get("registrada_el")
    revocada = valor.get("revocada_el")
    if not isinstance(registrada, str) or not registrada or len(registrada) > 40:
        raise ValueError("registro de claves no válido")
    if valor["estado"] == "activa" and revocada is not None:
        raise ValueError("registro de claves no válido")
    if valor["estado"] == "revocada" and (not isinstance(revocada, str) or not revocada or len(revocada) > 40):
        raise ValueError("registro de claves no válido")
    try:
        etiqueta = _normalizar_etiqueta(valor.get("etiqueta"))
    except ValueError as e:
        raise ValueError("registro de claves no válido") from e
    base = {"etiqueta": etiqueta, "clave_publica": valor["clave_publica"], "huella_clave": huella,
            "estado": valor["estado"], "registrada_el": registrada, "revocada_el": revocada}
    if version == 2:
        return base
    try:
        ambito = _validar_ambito(valor.get("ambito"))
    except ValueError as e:
        raise ValueError("registro de claves no válido") from e
    acciones = valor.get("acciones")
    caduca = valor.get("caduca_el")
    if (not isinstance(acciones, list)
            or any(not isinstance(a, str) or a not in ACCIONES for a in acciones)
            or len(acciones) != len(set(acciones))):
        raise ValueError("registro de claves no válido")
    if caduca is not None and not _fecha_caducidad_valida(caduca):
        raise ValueError("registro de claves no válido")
    if not acciones and ambito["tipo"] != "sin_asignar" and valor["estado"] != "revocada":
        raise ValueError("registro de claves no válido")
    if ambito["tipo"] == "sin_asignar" and acciones:
        raise ValueError("registro de claves no válido")
    return {**base, "ambito": ambito, "acciones": acciones, "caduca_el": caduca}


def _crear_registro(claves: list[dict], huella_principal: str | None,
                    *, alguna_vez: bool | None = None, generacion: int = 0) -> dict:
    principal = next((x for x in claves if _igual(x["huella_clave"], huella_principal)), None) if huella_principal else None
    return {"version_registro": VERSION_REGISTRO, "generacion": generacion, "huella_principal": huella_principal,
            "clave_publica": principal["clave_publica"] if principal else None,
            "huella_clave": principal["huella_clave"] if principal else None,
            "registrada_el": principal["registrada_el"] if principal else None,
            "registrada_alguna_vez": bool(claves) if alguna_vez is None else alguna_vez,
            "claves": claves}


def _guardar_json_firmas(ruta: str, datos, modo: int = 0o600) -> None:
    """Adapta los registros JSON al punto seguro de publicación, tanto local como compartido."""
    rutas.escribir_sensible(
        ruta, json.dumps(datos, ensure_ascii=False, indent=2) + "\n", modo
    )


def _sha256_bytes(datos: bytes | None) -> str | None:
    return None if datos is None else hashlib.sha256(datos).hexdigest()


def _huella_clave(der: bytes) -> str:
    return "sha256:" + hashlib.sha256(der).hexdigest()[:32]


def huella_solicitud_clave(etiqueta: str, clave_publica: str) -> str:
    der = _der_clave(clave_publica)
    if not der:
        raise ValueError("clave pública no válida")
    payload = f"brida-clave-local:v1\n{_normalizar_etiqueta(etiqueta)}\n{_huella_clave(der)}".encode("utf-8")
    return "sha256:" + hashlib.sha256(payload).hexdigest()[:32]


def _der_clave(texto) -> bytes | None:
    try:
        der = base64.b64decode(str(texto or ""), validate=True)
    except (ValueError, TypeError):
        return None
    return der if len(der) == 91 and der.startswith(PREFIJO_SPKI_P256) else None


def _pem(der: bytes) -> str:
    cuerpo = base64.b64encode(der).decode()
    return "-----BEGIN PUBLIC KEY-----\n" + "\n".join(cuerpo[i:i + 64] for i in range(0, len(cuerpo), 64)) + \
        "\n-----END PUBLIC KEY-----\n"


def _verificar_firma(der_clave: bytes, mensaje: bytes, firma_b64: str) -> bool:
    try:
        firma = base64.b64decode(str(firma_b64 or ""), validate=True)
    except (ValueError, TypeError):
        return False
    if not 8 <= len(firma) <= 80 or not os.path.isfile(OPENSSL):
        return False
    base = rutas.asegurar_firmas()
    tmp = tempfile.mkdtemp(prefix="firma-", dir=base)
    try:
        rutas_t = {n: os.path.join(tmp, n) for n in ("clave.pem", "firma.der", "mensaje")}
        for n, contenido in (("clave.pem", _pem(der_clave).encode()), ("firma.der", firma), ("mensaje", mensaje)):
            rutas.escribir_sensible(rutas_t[n], contenido, 0o600)
        r = subprocess.run([OPENSSL, "dgst", "-sha256", "-verify", rutas_t["clave.pem"], "-signature",
                            rutas_t["firma.der"], rutas_t["mensaje"]], capture_output=True, text=True, timeout=20,
                           env={"PATH": "/usr/bin:/bin"})
        return r.returncode == 0 and "Verified OK" in r.stdout
    except (OSError, subprocess.TimeoutExpired):
        return False
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


def _fecha_valida(fecha: str) -> bool:
    if not RE_FECHA.fullmatch(str(fecha or "")):
        return False
    t = datetime.datetime.strptime(fecha, "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=datetime.timezone.utc)
    # reloj: se acepta el desfase hacia los dos lados y nada más
    return abs((_ahora() - t).total_seconds()) <= MAX_DESFASE_S


def mensaje(partes: tuple, fecha: str, nonce: str, prefijo: str = PREFIJO_CONFIRMACION) -> bytes:
    """`prefijo`, cada parte (acción y huella, o la clave nueva en una rotación), fecha y nonce, una por línea."""
    return "\n".join((prefijo, *partes, fecha, nonce)).encode("utf-8")


def mensaje_dominio(dominio: str, accion: str, huella: str, fecha: str, nonce: str) -> bytes:
    """Formato v2: `brida-confirmacion:v2`, dominio («real» o «ranura:<n>»), acción, huella, fecha, nonce."""
    return mensaje((dominio, accion, huella), fecha, nonce, PREFIJO_CONFIRMACION_DOMINIO)


CAMPOS_OPERADOR = frozenset({"clave_publica", "huella_clave", "registrada_el", "revocada_el",
                             "registrada_alguna_vez", "aval_principal"})


def _validar_aval(aval) -> dict | None:
    if aval is None:
        return None
    if not isinstance(aval, dict) or set(aval) - {"dominio"} != CAMPOS_AVAL or aval.get("algoritmo") != ALGORITMO \
            or aval.get("dominio", "real") != "real" \
            or not isinstance(aval.get("huella_principal"), str) or not RE_HUELLA.fullmatch(aval["huella_principal"]) \
            or not _fecha_caducidad_valida(aval.get("fecha")) or not RE_NONCE.fullmatch(str(aval.get("nonce") or "")) \
            or not isinstance(aval.get("valor"), str):
        raise ValueError("registro de operador no válido")
    return aval


def _registro_operador() -> dict:
    """El registro de la clave de operador validado; {} solo si el archivo NO existe.

    JSON dañado, campos desconocidos, tipos que no cuadran, huella que no es la de la clave o un estado contradictorio
    lanzan ValueError: nunca equivalen a «nunca hubo operador».
    """
    bruto = _leer_estado_json(rutas.estado_firmas(ESTADO_OPERADOR))
    if bruto is None:
        return {}
    if not isinstance(bruto, dict) or not bruto or set(bruto) - CAMPOS_OPERADOR \
            or bruto.get("registrada_alguna_vez") is not True:
        raise ValueError("registro de operador no válido")
    publica, huella = bruto.get("clave_publica"), bruto.get("huella_clave")
    registrada, revocada = bruto.get("registrada_el"), bruto.get("revocada_el")
    if not isinstance(huella, str) or not RE_HUELLA.fullmatch(huella):
        raise ValueError("registro de operador no válido")
    if not isinstance(registrada, str) or not registrada or len(registrada) > 40:
        raise ValueError("registro de operador no válido")
    if revocada is not None and (not isinstance(revocada, str) or not revocada or len(revocada) > 40):
        raise ValueError("registro de operador no válido")
    if publica is not None:
        der = _der_clave(publica)
        if not der or not _igual(_huella_clave(der), huella):
            raise ValueError("registro de operador no válido")
    elif revocada is None:
        raise ValueError("registro de operador no válido")   # sin clave y sin revocación: estado contradictorio
    _validar_aval(bruto.get("aval_principal"))
    return bruto


def _anotar_operador(evento: str, **datos) -> None:
    """Al historial (operaciones.jsonl, fuente «firma_operador»): sin huellas completas ni nada secreto.

    La fecha va en UTC con su marca de zona para que lo anotado no se desplace al cambiar de huso.
    """
    from . import operaciones

    operaciones._anotar({"fecha": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()), "fuente": "firma_operador",
                         "firmante": "operador", "evento": evento, **datos})


def estado_operador() -> dict:
    try:
        r = _registro_operador()
        error = None
    except (OSError, ValueError, rutas.SinNvme) as exc:
        r, error = {}, {"codigo": "registro_operador",
                        "mensaje": f"el registro de la clave de operador está dañado ({exc}); se rechazan sus firmas. "
                                   "Recuperación: firma operador registrar con la firma de Brida (operador.registrar)"}
    return {"registrada": bool(r.get("clave_publica")), "huella_clave": r.get("huella_clave"),
            "registrada_el": r.get("registrada_el"), "revocada_el": r.get("revocada_el"),
            "registrada_alguna_vez": bool(r.get("registrada_alguna_vez")) or error is not None,
            "avalada": isinstance(r.get("aval_principal"), dict), "acciones": list(ACCIONES_OPERADOR),
            "mensaje": f"{PREFIJO_OPERADOR}\\n<accion>\\n<huella>\\n<fecha>\\n<nonce>; firma.firmante = «operador»",
            "error": error}
