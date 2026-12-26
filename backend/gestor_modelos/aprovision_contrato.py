"""Contrato declarativo del autoaprovisionamiento: manifiesto deseado, snapshot observado y rutas.

Toda entrada inválida acaba en `ErrorContrato` con `codigo`. Versión 1 con migración desde v0; JSON puro y acotado;
secretos (detector de `privacidad`) rechazados en todo texto persistido y redactados en los mensajes; escritura
atómica `0600` en carpetas propias `0700`.
"""

from __future__ import annotations

import contextlib
import datetime as _dt
import fcntl
import hashlib
import json
import math
import os
import re
import tempfile
import unicodedata

from . import privacidad, rutas

VERSION_ESQUEMA, PROFUNDIDAD_MAX, LIMITE_MANIFIESTO, LIMITE_TEXTO = 1, 16, 256 * 1024, 4000
ESTADOS = tuple("""desconocido ausente planificada requiere_confirmacion esperando_red esperando_volumen
    esperando_espacio esperando_usuario descargando checksum_fallido preparada instalando configurando smoke promoviendo
    lista fallo_reparable incompatible licencia_bloqueada ocupada retirada_por_el_usuario""".split())
# La migración escribe «desconocida» y «requiere_confirmación»; los identificadores van en ASCII y la UI los
# traduce.
ALIAS_ESTADOS = {"desconocida": "desconocido", "requiere_confirmación": "requiere_confirmacion"}
ESTADOS_TERMINALES = ("lista", "retirada_por_el_usuario")
ESTADOS_ESPERA = ("requiere_confirmacion", "esperando_red", "esperando_volumen", "esperando_espacio",
                  "esperando_usuario", "ocupada")
ESTADOS_FALLO = ("checksum_fallido", "fallo_reparable", "incompatible", "licencia_bloqueada")
# Reglas que el journal impone además de `de` = vigente; el orden de las fases es del planificador. `lista` solo
# llega al promover, al reverificar lo planificado, al acabar una ocupación o al detectarla: nunca tras fallar humo o
# checksum ni desde una etapa a medias. Lo retirado por el usuario solo vuelve si se elige otra vez.
ENTRADAS_LIMITADAS = {"lista": frozenset({None, "desconocido", "planificada", "promoviendo", "ocupada"})}
SALIDAS_LIMITADAS = {"retirada_por_el_usuario": frozenset({"planificada", "ausente", "desconocido"})}
TIPOS_ELEMENTO = ("motor", "runtime", "modelo", "servicio", "nodo", "plantilla", "harness", "indice", "config")
CONFIANZAS, POLITICAS = ("local", "remoto", "colgado", "desconocido"), ("auto", "preguntar", "nunca")
CLAVES_LIBRES = ("perfil", "modalidades", "pines", "salidas", "limites")
CLAVES_MANIFIESTO = ("version_esquema", "generado", "biblioteca", "motores", "licencias", "politica", *CLAVES_LIBRES)
CLAVES_ELEMENTO = ("id", "tipo", "estado", "version", "revision", "digest", "detalle", "confianza", "datos")
# Una licencia del manifiesto: la revisión y el texto exactos, y cuándo los aceptó la persona.
CLAVES_LICENCIA = ("id", "revision", "sha256", "bytes", "aceptada_en")
_HEX64 = re.compile(r"[0-9a-f]{64}")
_BIDI = frozenset([0x200E, 0x200F, *range(0x202A, 0x202F), *range(0x2066, 0x206A)])

class ErrorContrato(ValueError):
    def __init__(self, codigo: str, detalle: str, campo: str | None = None):
        super().__init__(f"{codigo}: {detalle}")
        self.codigo, self.detalle, self.campo = codigo, detalle, campo

def fallo(codigo: str, detalle: str, campo: str | None = None):
    raise ErrorContrato(codigo, detalle, campo)

def fallo_io(error: OSError, donde: str):
    fallo("io", f"{type(error).__name__}: {error.strerror or error}", donde)

def _cita(valor) -> str:
    return repr(valor[:80] if isinstance(valor, str) else valor)[:100]

def contiene_secreto(texto: str) -> bool:
    """Detector central (`privacidad`), sin lista propia: redactar secretos cambia el texto más allá de lo
    personal (que aquí no cuenta: estado local). Cada tramo entre `/` va también suelto: la ruta tapaba
    `/Volumes/<disco>/ghp_…` entera."""
    piezas = {texto, *texto.split("/")}
    return any(privacidad.redactar_datos_privados(p) != privacidad.redactar_personal(p) for p in piezas)

def validar_texto(valor, campo: str, *, obligatorio=False, tope: int = 500, vacio=False, secretos=True):
    if valor is None and not obligatorio:
        return None
    if not isinstance(valor, str):
        fallo("tipo", "se esperaba texto", campo)
    if len(valor) > tope:
        fallo("valor", f"texto demasiado largo: {len(valor)} caracteres, tope {tope}", campo)
    if not vacio and not valor.strip():
        fallo("valor", "texto vacío", campo)
    if not valor.isascii() and any(0xD800 <= ord(c) <= 0xDFFF for c in valor):
        fallo("valor", "texto no codificable en UTF-8 (surrogate suelto)", campo)
    if secretos and contiene_secreto(valor):
        fallo("secreto", "el texto parece una credencial y no se guarda", campo)
    return valor

def validar_entero(valor, campo: str, minimo: int = 0, maximo: int = 2**53):
    if isinstance(valor, bool) or not isinstance(valor, int):
        fallo("tipo", "se esperaba un entero", campo)
    if not minimo <= valor <= maximo:  # sin pasar por float: un entero de 400 dígitos no desborda
        fallo("valor", f"entero fuera de rango [{minimo}, {maximo}]", campo)
    return valor

def normalizar_estado(valor, campo: str = "estado") -> str:
    estado = ALIAS_ESTADOS.get(valor, valor) if isinstance(valor, str) else None
    if estado not in ESTADOS:
        fallo("estado" if isinstance(valor, str) else "tipo", f"estado no reconocido: {_cita(valor)}", campo)
    return estado

def transicion_permitida(de: str | None, a: str) -> bool:
    return de in ENTRADAS_LIMITADAS.get(a, (de,)) and a in SALIDAS_LIMITADAS.get(de, (a,))

def validar_fecha(valor, campo: str, *, obligatorio: bool = False) -> str | None:
    texto = validar_texto(valor, campo, obligatorio=obligatorio, tope=40)
    if texto is not None:
        try:
            _dt.datetime.fromisoformat(texto.replace("Z", "+00:00"))
        except ValueError:
            fallo("valor", f"fecha no ISO-8601: {_cita(texto)}", campo)
    return texto

def validar_sha256(valor, campo: str) -> str | None:
    texto = validar_texto(valor, campo, tope=64)
    if texto is not None and not _HEX64.fullmatch(texto):
        fallo("valor", "se esperaba un sha256 de 64 hexadecimales en minúscula", campo)
    return texto

def validar_id(valor, campo: str = "id", *, nulo: bool = False) -> str | None:
    if valor is None and nulo:
        return None
    texto = unicodedata.normalize("NFC", validar_texto(valor, campo, obligatorio=True, tope=200))
    if any(ord(c) < 0x20 or 0x7F <= ord(c) <= 0x9F or ord(c) in _BIDI for c in texto):
        fallo("valor", "el identificador tiene caracteres de control o bidi", campo)
    return texto

def _objeto(valor, donde: str, claves: tuple | None = None) -> dict:
    if not isinstance(valor, dict) or any(not isinstance(clave, str) for clave in valor):
        fallo("tipo", "se esperaba un objeto con claves de texto", donde)
    sobran = sorted(set(valor) - set(claves)) if claves is not None else []
    if sobran:
        fallo("clave_desconocida", "claves no reconocidas: " + ", ".join(map(_cita, sobran[:8])), donde)
    return valor

def validar_json_libre(valor, donde: str, *, secretos: bool = True, profundidad: int = 0):
    """JSON puro y acotado; con `secretos`, una clave sensible o un valor con forma de credencial es `secreto`."""
    if profundidad > PROFUNDIDAD_MAX:
        fallo("profundidad", f"más de {PROFUNDIDAD_MAX} niveles", donde)
    if isinstance(valor, int) and not isinstance(valor, bool):
        validar_entero(valor, donde, -(2**63), 2**63 - 1)
    elif isinstance(valor, float) and not math.isfinite(valor):
        fallo("valor", "NaN e Infinity no son JSON válido", donde)
    elif isinstance(valor, str):
        validar_texto(valor, donde, tope=LIMITE_TEXTO, vacio=True, secretos=secretos)
    elif isinstance(valor, (list, dict)):
        if len(valor) > 1000:
            fallo("valor", f"más de 1000 entradas ({len(valor)})", donde)
        for clave, item in _objeto(valor, donde).items() if isinstance(valor, dict) else enumerate(valor):
            if isinstance(clave, str) and secretos:
                # El detector distingue banderas por el tipo real: solo admite booleanos, null y enteros no negativos
                # menores que mil millones. Cada entero admitido usa un marcador numérico fijo para no serializarlo.
                if isinstance(item, bool):
                    muestra = "true" if item else "false"
                elif isinstance(item, int) and item >= 0:
                    muestra = "1" if item < 10**9 else '"x"'
                elif item is None:
                    muestra = "null"
                else:
                    muestra = '"x"'
                if contiene_secreto(f"{clave}: {muestra}"):  # `hf_token: "x"` sigue siendo asignación sensible
                    fallo("secreto", f"clave sensible no permitida: {_cita(clave)}", donde)
            validar_texto(str(clave), donde, tope=200, secretos=secretos)
            validar_json_libre(item, f"{donde}.{str(clave)[:40]}", secretos=secretos, profundidad=profundidad + 1)
    elif valor is not None and not isinstance(valor, (bool, float)):
        fallo("tipo", f"tipo no admitido en JSON: {type(valor).__name__}", donde)
    return valor

def redactar(valor, profundidad: int = 0):
    """Copia con las credenciales redactadas por `privacidad` (mensajes libres: `motivo`, `datos`, `detalle`)."""
    for _ in range(3 if isinstance(valor, str) else 0):  # punto fijo: `Bearer ***` vuelve a casar
        valor = privacidad.redactar_secretos(valor)
    if isinstance(valor, str):
        return valor
    if profundidad > PROFUNDIDAD_MAX or not isinstance(valor, (list, dict)):
        return valor  # lo demasiado profundo lo rechaza la validación posterior
    if isinstance(valor, list):
        return [redactar(v, profundidad + 1) for v in valor]
    return {k: privacidad.MARCA if isinstance(k, str) and contiene_secreto(f"{k}: x") else redactar(v, profundidad + 1)
            for k, v in valor.items()}

def dumps_json(valor) -> str:
    """JSON canónico compacto; NaN/Infinity, ciclos o tipos raros acaban en `ErrorContrato("json")`."""
    try:
        return json.dumps(valor, ensure_ascii=False, sort_keys=True, allow_nan=False, separators=(",", ":"))
    except (TypeError, ValueError, RecursionError, UnicodeEncodeError) as error:
        fallo("json", f"no se pudo serializar: {type(error).__name__}")

def parsear_json(texto, donde: str):
    """`json.loads` estricto: sin NaN/Infinity ni claves duplicadas; profundidad y codificación tipadas."""
    try:
        return json.loads(texto, parse_constant=lambda valor: fallo("valor", f"{valor} no es JSON válido", "json"),
                          object_pairs_hook=lambda pares: dict(pares) if len(dict(pares)) == len(pares) else fallo(
                              "clave_duplicada", "clave repetida en un objeto JSON", "json"))
    except ErrorContrato:
        raise
    except RecursionError:
        fallo("profundidad", "JSON demasiado anidado", donde)
    except (ValueError, UnicodeError) as error:
        fallo("json", f"JSON ilegible: {str(error)[:120]}", donde)

def leer_bytes(ruta: str, limite: int, inicio: int = 0) -> bytes | None:
    try:
        with open(ruta, "rb") as entrada:
            entrada.seek(inicio)
            crudo = entrada.read(limite + 1)
    except FileNotFoundError:
        return None
    except OSError as error:
        fallo_io(error, ruta)
    return crudo if len(crudo) <= limite else fallo("tamano", f"el archivo supera {limite} bytes", ruta)

def sincronizar(fd: int) -> None:
    """F_FULLFSYNC vacía también la caché del disco en macOS; donde no exista o no se admita, fsync."""
    try:
        fcntl.fcntl(fd, fcntl.F_FULLFSYNC)
    except (AttributeError, OSError):
        os.fsync(fd)

def sincronizar_carpeta(carpeta: str) -> None:
    """Mejor esfuerzo en los dos módulos: el dato ya es durable y un fallo aquí no deshace un replace hecho."""
    with contextlib.suppress(OSError):
        fd = os.open(carpeta, os.O_RDONLY)
        try:
            sincronizar(fd)
        finally:
            os.close(fd)

def crear_carpeta(carpeta: str) -> None:
    """Crea a `0700` las carpetas que faltan; no toca los permisos de las que ya existen."""
    if os.path.isdir(carpeta) or os.path.dirname(carpeta) == carpeta:
        return
    crear_carpeta(os.path.dirname(carpeta))
    try:
        os.mkdir(carpeta, 0o700)
        os.chmod(carpeta, 0o700)
    except OSError as error:
        if not os.path.isdir(carpeta):  # otro proceso pudo crearla a la vez
            fallo_io(error, carpeta)

def escribir_atomico(ruta: str, contenido: str | bytes) -> None:
    """Temporal único `0600` + sincronizar + replace + fsync de la carpeta, con E/S tipada."""
    carpeta = os.path.dirname(os.path.abspath(ruta))
    crear_carpeta(carpeta)
    temporal = None
    try:
        fd, temporal = tempfile.mkstemp(prefix=os.path.basename(ruta) + ".", suffix=".tmp", dir=carpeta)
        with os.fdopen(fd, "wb") as salida:
            salida.write(contenido.encode("utf-8") if isinstance(contenido, str) else contenido)
            salida.flush()
            sincronizar(salida.fileno())
        os.replace(temporal, ruta)
    except OSError as error:
        if temporal is not None:
            with contextlib.suppress(OSError):
                os.unlink(temporal)
        fallo_io(error, ruta)
    sincronizar_carpeta(carpeta)

def migrar(datos):
    datos = _objeto(datos, "documento")
    version = validar_entero(datos.get("version_esquema", 0), "version_esquema", 0, 2**31)
    if version > VERSION_ESQUEMA:
        fallo("version_futura", f"version_esquema {version} > {VERSION_ESQUEMA}: actualiza Brida", "version_esquema")
    if version == 0 and isinstance(datos.get("elementos"), dict):
        elementos = _objeto(datos["elementos"], "elementos").items()
        datos = {**datos, "elementos": [{"id": k, **_objeto(v, f"elementos.{k[:40]}")} for k, v in elementos]}
    return {**datos, "version_esquema": VERSION_ESQUEMA}

def _raiz_biblioteca(valor) -> str | None:
    texto = validar_texto(valor, "biblioteca.raiz", tope=1000)
    ruta = None if texto is None else os.path.normpath(texto)
    if ruta and (any(ord(c) < 0x20 for c in texto) or ".." in texto.split("/") or ruta == "/" or ruta[0] != "/"):
        fallo("valor", "la raíz debe ser absoluta, distinta de /, sin controles ni «..»", "biblioteca.raiz")
    return ruta

def _minimo_gib(valor):
    if isinstance(valor, float) and not (math.isfinite(valor) and 0 <= valor <= 1e6):
        fallo("valor", "minimo_gib debe ser finito y estar en [0, 1e6]", "biblioteca.minimo_gib")
    return 50 if valor is None else valor if isinstance(valor, float) else validar_entero(valor, "minimo_gib", 0, 10**6)

def _licencia(item, i: int) -> dict:
    donde = f"licencias[{i}]"
    item = _objeto({"id": item} if isinstance(item, str) else item, donde, CLAVES_LICENCIA)
    return {"id": validar_id(item.get("id"), f"{donde}.id"),
            "revision": validar_texto(item.get("revision"), f"{donde}.revision", tope=200),
            "sha256": validar_sha256(item.get("sha256"), f"{donde}.sha256"),
            "bytes": None if item.get("bytes") is None else validar_entero(item["bytes"], f"{donde}.bytes"),
            "aceptada_en": validar_fecha(item.get("aceptada_en"), f"{donde}.aceptada_en")}

def _mapa(valor, donde: str) -> dict:
    return {} if valor is None else validar_json_libre(_objeto(valor, donde), donde)

def _lista(valor, campo: str, tope: int) -> list:
    if not isinstance(valor, list) or len(valor) > tope:
        fallo("tipo", f"se esperaba una lista de como mucho {tope} entradas", campo)
    return valor

def validar_manifiesto(datos) -> dict:
    datos = _objeto(migrar(datos), "manifiesto", CLAVES_MANIFIESTO)
    biblioteca = _objeto(datos.get("biblioteca") or {}, "biblioteca", ("raiz", "minimo_gib"))
    motores = _objeto(datos.get("motores") or {}, "motores", ("permitidos", "requeridos"))
    ids = {clave: [validar_id(v, f"motores.{clave}") for v in _lista(motores.get(clave, []), f"motores.{clave}", 200)]
           for clave in ("permitidos", "requeridos")}
    if any(len(set(v)) != len(v) for v in ids.values()) or not set(ids["requeridos"]) <= set(ids["permitidos"]):
        fallo("valor", "motores sin repetidos y con requeridos dentro de permitidos", "motores")
    politica = _objeto(datos.get("politica") or {}, "politica", ("actualizacion", "offline", "max_reintentos"))
    if politica.get("actualizacion", "preguntar") not in POLITICAS:
        fallo("valor", "actualizacion debe ser auto, preguntar o nunca", "politica.actualizacion")
    if not isinstance(politica.get("offline", False), bool):
        fallo("tipo", "offline debe ser booleano", "politica.offline")
    normal = {
        "version_esquema": VERSION_ESQUEMA,
        "generado": validar_fecha(datos.get("generado"), "generado"),
        "biblioteca": {"raiz": _raiz_biblioteca(biblioteca.get("raiz")),
                       "minimo_gib": _minimo_gib(biblioteca.get("minimo_gib"))},
        "motores": ids,
        "licencias": [_licencia(v, i) for i, v in enumerate(_lista(datos.get("licencias", []), "licencias", 1000))],
        "politica": {"actualizacion": politica.get("actualizacion", "preguntar"),
                     "offline": politica.get("offline", False),
                     "max_reintentos": validar_entero(politica.get("max_reintentos", 3), "max_reintentos", 0, 10)},
        **{clave: _mapa(datos.get(clave), clave) for clave in CLAVES_LIBRES},
    }
    if len(dumps_json(normal).encode("utf-8")) > LIMITE_MANIFIESTO:
        fallo("tamano", f"el manifiesto supera {LIMITE_MANIFIESTO} bytes", "manifiesto")
    return normal

def huella_manifiesto(datos) -> str:
    """Sha256 del JSON canónico del manifiesto normalizado: liga consentimiento y licencias a su versión exacta."""
    return hashlib.sha256(dumps_json(validar_manifiesto(datos)).encode("utf-8")).hexdigest()

def _elemento(datos, donde: str) -> dict:
    datos = _objeto(datos, donde, CLAVES_ELEMENTO)
    if datos.get("tipo") not in TIPOS_ELEMENTO:
        fallo("valor", f"tipo de elemento no reconocido: {_cita(datos.get('tipo'))}", f"{donde}.tipo")
    if datos.get("confianza") not in (None, *CONFIANZAS):
        fallo("valor", f"confianza no reconocida: {_cita(datos.get('confianza'))}", f"{donde}.confianza")
    detalle = validar_texto(redactar(datos.get("detalle")), f"{donde}.detalle", tope=1000)  # mensaje: se redacta
    return {"id": validar_id(datos.get("id"), f"{donde}.id"), "tipo": datos["tipo"],
            "estado": normalizar_estado(datos.get("estado"), f"{donde}.estado"),
            "version": validar_texto(datos.get("version"), f"{donde}.version", tope=200),
            "revision": validar_texto(datos.get("revision"), f"{donde}.revision", tope=200),
            "digest": validar_sha256(datos.get("digest"), f"{donde}.digest"), "detalle": detalle,
            "confianza": datos.get("confianza"), "datos": _mapa(datos.get("datos"), f"{donde}.datos")}

def validar_snapshot(datos) -> dict:
    datos = _objeto(migrar(datos), "snapshot", ("version_esquema", "generado", "elementos"))
    elementos = _lista(datos.get("elementos", []), "elementos", 10**4)
    normal = [_elemento(e, f"elementos[{i}]") for i, e in enumerate(elementos)]
    if len({e["id"] for e in normal}) != len(normal):
        fallo("valor", "hay identificadores de elemento repetidos", "elementos")
    return {"version_esquema": VERSION_ESQUEMA, "generado": validar_fecha(datos.get("generado"), "generado"),
            "elementos": normal}

def _validador(tipo):
    validadores = {"manifiesto": validar_manifiesto, "snapshot": validar_snapshot}
    return validadores.get(tipo) if isinstance(tipo, str) and tipo in validadores else fallo(
        "tipo_documento", f"tipo de documento no reconocido: {_cita(tipo)}")

def cargar(ruta: str, tipo: str = "manifiesto") -> dict:
    validar, crudo = _validador(tipo), leer_bytes(ruta, LIMITE_MANIFIESTO)
    return validar(parsear_json(crudo, ruta)) if crudo is not None else fallo("ausente", "no existe el documento", ruta)

def guardar(ruta: str, datos, tipo: str = "manifiesto") -> dict:
    normal = _validador(tipo)(datos)
    escribir_atomico(ruta, json.dumps(normal, ensure_ascii=False, indent=1, sort_keys=True, allow_nan=False) + "\n")
    return normal

def ruta_manifiesto() -> str:
    return rutas.estado("aprovision/manifiesto.json")

def ruta_snapshot() -> str:
    return rutas.estado("aprovision/snapshot.json")

def ruta_journal() -> str:
    return rutas.estado("aprovision/journal.jsonl")
