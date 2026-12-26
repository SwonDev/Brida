"""Catálogo de proveedores para la app, solo lectura.

Reutiliza hf.py y civitai.py: ni URL, host, método HTTP ni ruta arbitraria; solo operaciones de una
enumeración y un cursor opaco. `buscar` no pide detalle por resultado; la ficha completa la evaluación
con ajuste.evaluar. Las funciones de proveedor son inyectables (`api`) para probar sin red ni Llavero.
"""

from __future__ import annotations

# fmt: off
import base64
import contextlib
import datetime as _dt
import email.utils
import hashlib
import hmac
import json
import logging
import os
import plistlib
import re
import secrets
import threading
import time
import urllib.parse
import urllib.request
import urllib.error
import html.parser
import http.client
import unicodedata
from . import encaje, hf_tareas, modelo_metadatos
from .generar_familias import bases_vigentes

_registro = logging.getLogger(__name__)
VERSION = 1
PLAZO_TOTAL_S = 25.0
TIEMPO_POR_LLAMADA_S = 10.0
REINTENTOS = 2
MAX_SALTOS = 5
CODIGOS_REINTENTO = (429, 500, 502, 503, 504)
TROZO_LECTURA = 64 * 1024
MAX_RESPUESTA = 4 * 1024 * 1024
MAX_LISTA = 50
MAX_CONSULTAS_BASES_BUSQUEDA = hf_tareas.MAX_CONSULTAS_BASE_HF  # además de la búsqueda, todas comparten el mismo _Plazo
MAX_CADENA_LISTA = 100
MAX_CURSOR_RAW = 700      # cursor opaco del proveedor (HF devuelve ~260 caracteres)
MAX_CURSOR = 1024         # tope del token emitido: base64(700) + firma + prefijo cabe holgado
PROVEEDORES = ("hf", "civitai")
OPERACIONES = ("buscar", "ficha", "archivos", "enums", "por_hash", "encaje")
MAX_ENCAJES, HILOS_ENCAJE = 20, 8   # la app pregunta de ocho en ocho: ninguna fila espera a que acabe otra
MAX_ARCHIVO_HF = 2_000_000
MAX_VERSIONES_HF, VERSIONES_A_PROBAR = 8, 3   # versiones reducidas que se piden de un modelo y cuántas se comprueban
RESERVA_VERSIONES_S = 6.0   # con menos plazo no se empieza a buscar otra versión: la lista contesta igual
ORDENES_HF = {"trendingScore", "downloads", "likes", "lastModified", "createdAt"}
SORTS_CV = {"Highest Rated", "Most Downloaded", "Most Liked", "Most Discussed", "Most Collected",
            "Most Images", "Newest", "Oldest"}
PERIODOS_CV = {"AllTime", "Year", "Month", "Week", "Day"}
FORMATOS_HF = {"gguf", "safetensors", "mlx"}
FORMATOS_CV = {"SafeTensor", "GGUF"}
CHECKPOINT_CV = {"Trained", "Merge"}
EXPAND_HF = ("downloads", "likes", "trendingScore", "safetensors", "library_name", "tags", "gated",
             "lastModified", "pipeline_tag", "author", "createdAt")   # nunca `usedStorage`: da 400
# Etiquetas de apps HF: se acepta texto de catálogo con sintaxis de token segura, sin cerrar la lista de motores.
RE_APP_HF = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]{0,39}", re.ASCII)
HOST_AVATAR_HF = "cdn-avatars.huggingface.co"
CADUCIDAD_AVATAR_S = 7 * 86400
MAX_ARBOL, MAX_DERIVADOS = 2000, 50
def _bases_hf(datos: dict) -> list[str]:
    """Modelos base que declara la ficha HF: `cardData.base_model`, que puede ser texto o lista, y las etiquetas
    `base_model:[relación:]org/repo`. Solo repos con forma válida, sin duplicados y sin el propio modelo."""
    return hf_tareas.modelos_base(datos)
CAMPOS_REF = {"repo", "revision", "ruta", "modelo_id", "version_id", "file_id", "sha256", "repos", "sin_versiones"}
CAMPOS_HF = {"filter", "pipeline_tag", "author", "gated", "num_parameters", "sort", "direction",
             "formatos", "cuantizacion", "bytes_minimos", "bytes_maximos", "licencia", "cabe_ahora",
             "libreria", "apps", "contenido_adultos", "idiomas"}
# Idiomas de HF como etiquetas del Hub (códigos ISO 639 de 2 o 3 letras, o «multilingual»).
RE_IDIOMA_HF = re.compile(r"^(?:[a-z]{2,3}|multilingual)$", re.ASCII)
MAX_IDIOMAS_HF = 5
# La descripción de Civitai es HTML hostil; sale como texto plano y enlaces https aparte.
MAX_DESCRIPCION, MAX_ENLACES_DESCRIPCION = 20000, 50
MAX_GALERIA_VERSION, MAX_RECURSOS_META, MAX_CUANTS_CABE = 12, 20, 30
CAMPOS_CV = {"types", "base_models", "checkpoint_type", "tag", "username", "sort", "period",
             "supports_generation", "formatos", "bytes_minimos", "bytes_maximos", "allow_no_credit",
             "allow_commercial_use", "allow_derivatives", "allow_different_license", "cabe_ahora", "nsfw",
             "contenido_adultos",
             # Modalidades de la taxonomía común pedidas en la propia consulta.
             "modalidades",
             # Solo modelos de hoy que Brida sabe usar: lo que enseña la sección al abrirse.
             "vigentes"}
# Taxonomía común `explorar`; es la misma que publica cada ítem en `modalidad`.
MODALIDADES_CV = frozenset({"texto", "codigo", "imagen", "video", "audio_voz", "audio", "musica", "vector",
                            "embeddings", "multimodal", "3d", "otro"})
RE_REVISION = re.compile(r"^[A-Za-z0-9][\w./-]{0,127}$", re.ASCII)
# Repo id de Hugging Face: se resuelve por identidad, no por parecido.
RE_REPO_ID = re.compile(r"[A-Za-z0-9][\w.-]{0,95}/[\w.-]{1,95}", re.ASCII)
RE_SHA = re.compile(r"^[0-9a-fA-F]{64}$")
# E2E: Q4_0_4_4, Q4_0_4_8 y Q4_0_8_8 (reempaquetados para ARM) son cuantizaciones propias, no «Q4_0».
RE_CUANT = re.compile(r"(?:UD-)?(?:IQ[1-4]_[A-Z0-9]+|Q[2-8]_(?:K(?:_[A-Z]+)?|[01](?:_[48]_[48])?)|[2-8]bit)", re.I)


class EntradaInvalida(ValueError): pass
class TimeoutTotal(RuntimeError): pass


_CORTADA = "la respuesta llegó cortada: la conexión se interrumpió antes de tiempo"
_NO_JSON = "la respuesta no es JSON: ¿la red pide iniciar sesión o llegó cortada?"


class RespuestaCortada(RuntimeError):
    """El cuerpo no llegó entero. `intentos` son las peticiones que costó abrir esa respuesta."""
    def __init__(self, intentos=1):
        super().__init__(_CORTADA)
        self.intentos = intentos


class RespuestaProveedor(RuntimeError):
    """El proveedor contestó con un error HTTP: `codigo` dice cuál y `retry_after_s`, cuánto pide esperar."""
    def __init__(self, mensaje, codigo, retry_after_s=None):
        super().__init__(mensaje)
        self.codigo, self.retry_after_s = codigo, retry_after_s


class _Plazo:
    """Plazo monotónico compartido; `reloj` se inyecta para probar sin dormir."""
    def __init__(self, segundos=PLAZO_TOTAL_S, reloj=None):
        self.reloj = reloj or time.monotonic
        self.fin = self.reloj() + segundos
    def resto(self):
        r = self.fin - self.reloj()
        if r <= 0: raise TimeoutTotal("plazo total de la consulta agotado")
        return r
    def por_llamada(self):
        """Ninguna petición puede pedir más que el tiempo que queda ni más que el tope por llamada."""
        return min(self.resto(), TIEMPO_POR_LLAMADA_S)


HF_HOST = "https://huggingface.co"


def hf_endpoint() -> str:
    """Host del Hub (oficial o espejo configurable) para búsqueda y fichas."""
    from . import hf
    return hf.endpoint()
CV_BASE = "https://civitai.com/api/v1"
CABECERAS_SENSIBLES = ("authorization", "proxy-authorization", "cookie")


def _timeout_respuesta(resp, segundos):
    """Ajusta el socket de la respuesta antes de cada lectura bloqueante."""
    if resp is None: return
    for candidato in (getattr(resp, "fp", None), resp):
        if candidato is None: continue
        sock = getattr(candidato, "_sock", None) or getattr(getattr(candidato, "raw", None), "_sock", None)
        if sock is not None and hasattr(sock, "settimeout"):
            try: sock.settimeout(segundos)
            except (OSError, ValueError): pass
            return


class _SinCuerpo:
    """Fachada para que el handler estándar cierre la respuesta sin consumir su cuerpo."""
    def __init__(self, respuesta): self.respuesta = respuesta
    def read(self, *a): return b""
    def close(self): self.respuesta.close()
    def __getattr__(self, nombre): return getattr(self.respuesta, nombre)


class _RedireccionSegura(urllib.request.HTTPRedirectHandler):
    """Plazo y tope de saltos; retira la clave si cambia el origen y rechaza destinos privados."""
    def __init__(self, plazo):
        self.plazo, self.saltos = plazo, 0

    def _sin_cuerpo(self, req, fp, code, msg, headers):
        return super().http_error_302(req, _SinCuerpo(fp), code, msg, headers)

    http_error_301 = http_error_302 = http_error_303 = http_error_307 = http_error_308 = _sin_cuerpo

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        self.saltos += 1
        if self.saltos > MAX_SALTOS:
            raise urllib.error.HTTPError(req.full_url, code, "demasiadas redirecciones", headers, fp)
        restante = self.plazo.resto()
        req.timeout = min(restante, TIEMPO_POR_LLAMADA_S)   # lo usa urllib al abrir el siguiente salto
        _timeout_respuesta(fp, restante)
        from . import rutas
        if (urllib.parse.urlsplit(newurl).scheme.lower() not in ("http", "https")
                or not rutas.destino_publico(newurl)):
            raise urllib.error.HTTPError(req.full_url, code, "redirección no permitida", headers, fp)
        nueva = super().redirect_request(req, fp, code, msg, headers, newurl)
        if nueva is not None:
            def clave(url):
                u = urllib.parse.urlsplit(url)
                return (u.scheme.lower(), (u.hostname or "").lower(), u.port)
            if clave(newurl) != clave(req.full_url):
                for d in (nueva.headers, nueva.unredirected_hdrs):
                    for n in [x for x in d if x.lower() in CABECERAS_SENSIBLES]:
                        del d[n]
            nueva.timeout = req.timeout
        return nueva


def _url_corta(url):
    u = urllib.parse.urlsplit(url)
    texto = urllib.parse.urlunsplit((u.scheme, u.netloc, u.path, "", ""))
    from . import hf
    return hf.ocultar_credenciales(texto)


def _espera(cabeceras):
    valor = (cabeceras or {}).get("Retry-After")
    if not valor: return 0.0
    try: return min(60.0, max(0.0, float(valor)))
    except (TypeError, ValueError): pass
    try:
        fecha = email.utils.parsedate_to_datetime(valor)
        return min(60.0, max(0.0, fecha.timestamp() - time.time()))
    except (TypeError, ValueError, OverflowError): return 0.0


def _abrir_plazo(url, token, plazo, servicio, dormir=None, opener=None):
    """Cliente propio: todos los intentos consumen el mismo plazo; sin reintentos internos ocultos."""
    u = urllib.parse.urlsplit(url)
    if u.scheme.lower() not in ("http", "https"): raise ValueError("solo se admiten URL http o https")
    dormir = dormir or time.sleep
    # El proxy de Ajustes y la comprobación de la dirección del par rigen la búsqueda como `hf.abrir`.
    from . import hf
    op = opener or urllib.request.build_opener(_RedireccionSegura(plazo), *hf.manejadores_conexion())
    for intento in range(REINTENTOS + 1):
        restante = plazo.resto()
        if restante < 0.2: raise TimeoutTotal("plazo total de la consulta agotado")
        peticion = urllib.request.Request(url, method="GET")
        peticion.add_header("User-Agent", "gestor-modelos/2")
        peticion.add_header("Accept", "application/json, */*;q=0.5")
        if token: peticion.add_header("Authorization", f"Bearer {token}")
        try:
            respuesta = op.open(peticion, timeout=min(restante, TIEMPO_POR_LLAMADA_S))
        except urllib.error.HTTPError as e:
            codigo, espera = e.code, _espera(e.headers) if e.code == 429 else 0.0
            e.close()
            # Solo se reintenta lo transitorio; un 400/401/403/404 no cambia al repetirlo.
            if codigo not in CODIGOS_REINTENTO or intento >= REINTENTOS:
                raise RespuestaProveedor(f"{servicio} respondió {codigo}", codigo, espera or None) from None
            if espera > 0:
                if plazo.resto() <= espera: raise TimeoutTotal("plazo total de la consulta agotado")
                dormir(espera)
            continue
        except (urllib.error.URLError, TimeoutError, ConnectionError, OSError):
            if intento >= REINTENTOS:
                raise RuntimeError(f"no se pudo conectar con {servicio} ({_url_corta(url)})") from None
            continue
        codigo = getattr(respuesta, "code", None)
        if codigo not in CODIGOS_REINTENTO:
            respuesta.intentos = intento + 1
            return respuesta
        espera = _espera(getattr(respuesta, "headers", None)) if codigo == 429 else 0.0
        respuesta.close()
        if intento >= REINTENTOS:
            raise RespuestaProveedor(f"{servicio} respondió {codigo} tras reintentos", codigo, espera or None)
        if espera > 0:
            if plazo.resto() <= espera: raise TimeoutTotal("plazo total de la consulta agotado")
            dormir(espera)
        continue


def _leer_plazo(resp, plazo, max_bytes):
    """Lee por bloques, comprobando plazo y tope en cada uno; cierra siempre la respuesta."""
    partes, total = [], 0
    try:
        try:
            while True:
                restante = plazo.resto()
                _timeout_respuesta(resp, restante)
                # read1 hace como máximo una lectura cruda: el bucle recalcula plazo y timeout en cada una.
                leer = getattr(resp, "read1", None) or resp.read
                trozo = leer(min(TROZO_LECTURA, max_bytes - total + 1))
                if not trozo: break
                partes.append(trozo)
                total += len(trozo)
                if total > max_bytes: raise RuntimeError("la respuesta supera el máximo permitido de bytes")
            # `length` es lo que falta de Content-Length: el servidor o la red cerraron antes de enviarlo todo.
            if getattr(resp, "length", 0):
                raise RespuestaCortada(getattr(resp, "intentos", 1))
        except RespuestaCortada:
            raise
        except TimeoutError:
            raise TimeoutTotal("plazo total de la consulta agotado") from None
        except (http.client.IncompleteRead, ConnectionError, OSError):
            raise RespuestaCortada(getattr(resp, "intentos", 1)) from None
    finally:
        resp.close()
    return b"".join(partes)


def _leer_json(resp, plazo, max_bytes=MAX_RESPUESTA):
    crudo = _leer_plazo(resp, plazo, max_bytes)
    try:
        return json.loads(crudo)
    except ValueError:
        raise RuntimeError(_NO_JSON) from None


def _reintentar_si_cortada(leer, plazo):
    """Reintenta el cuerpo que llegó cortado. Los intentos de abrir la conexión cuentan en el mismo tope, y no se
    espera más allá del plazo: una red que falla no multiplica las peticiones ni retiene la pantalla."""
    gastados = 0
    while True:
        try:
            return leer()
        except RespuestaCortada as e:
            gastados += e.intentos
            espera = 0.5 * gastados
            if gastados > REINTENTOS or plazo.resto() <= espera:
                raise
            (getattr(plazo, "dormir", None) or time.sleep)(espera)


def _json_url(abrir, url, token, plazo, servicio, max_bytes=MAX_RESPUESTA):
    return _reintentar_si_cortada(lambda: _leer_json(abrir(url, token, servicio), plazo, max_bytes), plazo)


def _info_hf(abrir, repo, revision, token, plazo):
    """Detalle HF con el cliente acotado; mapea los campos que consume `_hf_info`."""
    ruta = f"/api/models/{repo}" + (f"/revision/{urllib.parse.quote(str(revision), safe='')}" if revision else "")
    datos = _json_url(abrir, f"{hf_endpoint()}{ruta}?blobs=true", token, plazo, "Hugging Face")
    if not isinstance(datos, dict) or not re.fullmatch(r"[0-9a-f]{40}", str(datos.get("sha", ""))):
        raise RuntimeError("Hugging Face no devolvió la versión del modelo; no se puede fijar la revisión")
    archivos = []
    for s in datos.get("siblings") or []:
        lfs = s.get("lfs") or {}
        tam = s.get("size")
        archivos.append({"ruta": s["rfilename"], "tam": int(tam if tam is not None else lfs.get("size") or 0),
                         "sha256": lfs.get("sha256") or None})
    tarjeta = datos.get("cardData") or {}
    lic = tarjeta.get("license")
    if isinstance(lic, list): lic = ", ".join(str(x) for x in lic)
    nombre = tarjeta.get("license_name")
    if (not lic or str(lic).strip().lower() == "other") and isinstance(nombre, str) and nombre.strip():
        lic = nombre.strip()
    if not lic:
        for t in datos.get("tags") or []:
            if t.startswith("license:"):
                lic = t.split(":", 1)[1]
                break
    gguf = datos.get("gguf")
    return {"repo": datos.get("id") or repo, "sha": datos["sha"], "archivos": archivos,
            "tags": list(datos.get("tags") or []), "pipeline_tag": datos.get("pipeline_tag"),
            "library_name": datos.get("library_name"), "gated": datos.get("gated", False),
            "licencia": str(lic) if lic else None, "config": dict(datos.get("config") or {}),
            "safetensors_total": (datos.get("safetensors") or {}).get("total"),
            "gguf": gguf if isinstance(gguf, dict) else None, "descargas": datos.get("downloads"),
            "likes": datos.get("likes"), "modificado": datos.get("lastModified"),
            "autor": datos.get("author"), "creado": datos.get("createdAt"), "base_models": _bases_hf(datos)}


def _arbol_hf(abrir, repo, sha, token, plazo):
    """Árbol completo del commit fijado: [{ruta, tipo, bytes, lastCommit}] y si cabe entero en una página. Primero
    con `expand=true` (último commit de cada archivo; el Hub da 50 por página). Si el repo tiene más, una segunda
    petición sin `expand` trae el árbol entero (1000 por página) y los commits quedan solo en las 50 primeras
    entradas (`commits_completos: false`)."""
    base = f"{hf_endpoint()}/api/models/{repo}/tree/{urllib.parse.quote(str(sha), safe='')}?recursive=true"

    def pagina(url):
        def leer():
            r = abrir(url, token, "Hugging Face")
            siguiente = 'rel="next"' in (getattr(r, "headers", None) or {}).get("Link", "")
            return _leer_json(r, plazo, MAX_RESPUESTA), siguiente
        datos, siguiente = _reintentar_si_cortada(leer, plazo)
        return (datos if isinstance(datos, list) else []), not siguiente

    con_commits, completo = pagina(base + "&expand=true")
    if completo:
        return {"entradas": con_commits, "completo": True, "commits_completos": True}
    commits = {e.get("path"): e.get("lastCommit") for e in con_commits if isinstance(e, dict)}
    entradas, completo = pagina(base)
    for e in entradas:
        if isinstance(e, dict) and commits.get(e.get("path")):
            e["lastCommit"] = commits[e.get("path")]
    return {"entradas": entradas, "completo": completo, "commits_completos": False}


def _commit_hf(c) -> dict | None:
    """`lastCommit` del Hub validado: id de 40 hex, título y fecha acotados."""
    if not isinstance(c, dict) or not re.fullmatch(r"[0-9a-f]{40}", str(c.get("id") or "")):
        return None
    titulo = _texto_meta(c.get("title"))
    fecha = c.get("date") if isinstance(c.get("date"), str) and len(c["date"]) <= 40 else None
    return {"id": c["id"], "titulo": titulo[:200] if titulo else None, "fecha": fecha}


def _url_avatar_hf(url) -> str | None:
    if not isinstance(url, str) or len(url) > 1024 or any(c.isspace() or ord(c) < 32 for c in url):
        return None
    try:
        partes = urllib.parse.urlsplit(url)
        puerto = partes.port
    except ValueError:
        return None
    if partes.scheme != "https" or partes.netloc != HOST_AVATAR_HF or puerto is not None or not partes.path.startswith("/"):
        return None
    return urllib.parse.urlunsplit(("https", HOST_AVATAR_HF, partes.path, "", ""))


def _avatar_remoto_hf(abrir, autor, plazo) -> str | None:
    """Organización y, si no lo es, usuario: una o dos peticiones. Sin token (el avatar es público)."""
    for tipo in ("organizations", "users"):
        try:
            d = _json_url(abrir, f"{hf_endpoint()}/api/{tipo}/{urllib.parse.quote(autor, safe='')}/avatar", None, plazo,
                          "Hugging Face", 64 * 1024)
        except TimeoutTotal:
            raise
        except Exception:
            continue
        url = _url_avatar_hf((d or {}).get("avatarUrl") if isinstance(d, dict) else None)
        if url:
            return url
    return None


def _autor_valido(autor) -> str | None:
    return autor if isinstance(autor, str) and re.fullmatch(r"[A-Za-z0-9][\w.-]{0,95}", autor, re.ASCII) else None


def _avatares_hf() -> dict:
    """Caché local de avatares (solo la llena la ficha). {autor: url} vigentes."""
    from . import rutas, util
    try:
        datos = util.leer_json(rutas.estado("avatares-hf.json"), {}) or {}
    except Exception:   # noqa: BLE001 — una caché rota nunca rompe la búsqueda
        return {}
    ahora, vigentes = time.time(), {}
    for autor, v in (datos.items() if isinstance(datos, dict) else []):
        try:
            fresca = util.reciente((v or {}).get("fecha"), CADUCIDAD_AVATAR_S, ahora)
        except (TypeError, ValueError, AttributeError):
            continue
        if fresca and _autor_valido(autor) and _url_avatar_hf(v.get("url")):
            vigentes[autor] = _url_avatar_hf(v["url"])
    return vigentes


def _guardar_avatar_hf(autor, url) -> None:
    from . import rutas, util
    try:
        ruta = rutas.estado("avatares-hf.json")
        datos = util.leer_json(ruta, {}) or {}
        datos = datos if isinstance(datos, dict) else {}
        datos[autor] = {"url": url, "fecha": time.time()}
        if len(datos) > 2000:   # acotada: se quedan los más recientes
            datos = dict(sorted(datos.items(), key=lambda kv: -float((kv[1] or {}).get("fecha") or 0))[:2000])
        util.guardar_json(ruta, datos)
    except (OSError, ValueError, RuntimeError):
        pass


# Los formatos pasivos se muestran en la ficha, pero todavía no se ejecutan localmente.
FORMATOS_HF |= {"onnx", "tflite", "mlxfn"}
_ETIQUETAS_EVIDENCIA = {"gguf", "safetensors", "mlx", "onnx", "sentence-transformers", "transformers", "feature-extraction",
                        "sentence-similarity", "text-ranking", "text-classification", "zero-shot-classification",
                        "reranker", "cross-encoder", "router", "embeddings", "multimodal", "mteb", "jepa"}


def evidencia_hf(pipeline_tag, libreria, tags, formatos=None, arquitecturas=None, base_models=None) -> dict:
    """Los indicios que llevaron a la modalidad, tal cual los publica el proveedor (no prueban que funcione):
    `sin_verificar` lista lo que falta o se contradice."""
    etiquetas = sorted({str(t).lower() for t in tags or []} & _ETIQUETAS_EVIDENCIA)
    ev = {"pipeline_tag": pipeline_tag or None, "library_name": libreria or None, "tags": etiquetas,
          "architectures": [str(a)[:80] for a in arquitecturas or []][:5] or None,
          "formatos": sorted({str(f) for f in formatos or []}),
          "base_models": list(base_models or [])[:5] or None}
    ev["sin_verificar"] = [k for k in ("pipeline_tag", "library_name", "architectures") if not ev[k]]
    return ev
def _detalle_cv(abrir, ruta, ident, token, plazo):
    try:
        identificador = int(ident)
    except (TypeError, ValueError):
        raise ValueError("identificador de Civitai no válido") from None
    if identificador <= 0: raise ValueError("identificador de Civitai no válido")
    datos = _json_url(abrir, f"{CV_BASE}/{ruta}/{identificador}", token, plazo, "Civitai")
    if not isinstance(datos, dict) or "id" not in datos:
        raise RuntimeError("Civitai devolvió un detalle con formato inesperado")
    return datos


def _iso() -> str: return _dt.datetime.now(_dt.timezone.utc).isoformat(timespec="seconds")


def _texto(v, nombre, tope=200):
    if v is None: return None
    _exige(isinstance(v, str) and len(v) <= tope and not any(ord(c) < 32 for c in v), f"{nombre} no es texto válido")
    return v


def _booleano(v, nombre):
    _exige(v is None or isinstance(v, bool), f"{nombre} debe ser booleano o null")
    return v


def _entero(v, nombre):
    _exige(v is None or (not isinstance(v, bool) and isinstance(v, int) and v >= 0),
           f"{nombre} debe ser un entero no negativo o null")
    return v


def _id_civitai(v, nombre):
    """El contrato declara los ids de Civitai como `string|null` (la app los envía así); también se aceptan enteros.
    Solo dígitos: se normalizan a entero antes de construir ninguna URL."""
    if isinstance(v, str) and re.fullmatch(r"[0-9]{1,12}", v, re.ASCII):
        return int(v)
    return _entero(v, nombre)


def _lista(v, nombre, permitidos=None):
    if v is None: return []
    _exige(isinstance(v, list) and len(v) <= MAX_LISTA and all(isinstance(x, str) and len(x) <= MAX_CADENA_LISTA
           for x in v), f"{nombre} excede el límite de elementos o longitud")
    _exige(permitidos is None or not (set(v) - permitidos), f"valor desconocido en {nombre}")
    return list(v)


def _exige(ok, mensaje):
    if not ok:
        raise EntradaInvalida(mensaje)


def _clave_filtros(p):
    canon = {k: p.get(k) for k in ("proveedor", "operacion", "consulta", "limite", "ref", "fh", "fc")}
    return hashlib.sha256(json.dumps(canon, sort_keys=True, ensure_ascii=False).encode()).hexdigest()[:16]


def _clave_cursor():
    """Obtiene la clave del cursor dentro del cerrojo común de firmas."""
    from . import rutas, firmas
    ruta = rutas.estado_firmas("cursor.key")
    with firmas._cerrojo_firmas("cursor.key.lock"):
        try:
            clave = rutas.leer_sensible(ruta)
            if len(clave) >= 32:
                return clave
        except FileNotFoundError:
            pass
        clave = secrets.token_bytes(32)
        rutas.escribir_sensible(ruta, clave, 0o600)
        return clave


def _mac_cursor(proveedor, clave_filtros, raw):
    mensaje = f"{proveedor}|{clave_filtros}|{raw}".encode()
    return hmac.new(_clave_cursor(), mensaje, hashlib.sha256).hexdigest()[:16]


def _firma_cursor(raw, p, *, bootstrap=False):
    """Token corto: base64 del cursor + HMAC-SHA256 de proveedor, filtros y cursor."""
    if not raw and not bootstrap: return None
    _exige(len(raw) <= MAX_CURSOR_RAW, "cursor del proveedor demasiado largo")
    firma = _mac_cursor(p["proveedor"], _clave_filtros(p), raw)
    codificado = base64.urlsafe_b64encode(raw.encode()).decode().rstrip("=")
    return f"mc1:{codificado}.{firma}"


def cursor_de(raw, datos):
    """Cursor opaco emitido por el backend. Con raw vacío da el arranque válido de la primera página."""
    return _firma_cursor(raw or "", validar(datos, boot=True), bootstrap=True)


def _cursor_entrada(cursor, p):
    _exige(cursor.startswith("mc1:") and len(cursor) <= MAX_CURSOR, "cursor no emitido por el servicio local")
    try:
        codificado, firma = cursor[4:].rsplit(".", 1)
        raw = base64.urlsafe_b64decode(codificado + "=" * (-len(codificado) % 4)).decode()
    except Exception:
        raise EntradaInvalida("cursor no válido") from None
    _exige(len(firma) == 16 and len(raw) <= MAX_CURSOR_RAW, "cursor no válido")
    esperada = _mac_cursor(p["proveedor"], _clave_filtros(p), raw)
    _exige(hmac.compare_digest(firma, esperada), "cursor de otro proveedor o consulta")
    return raw


def _repos_encaje(valor, operacion) -> list[dict]:
    """[{repo, actualizado}] de la operación `encaje`; la fecha que publica el listado dice si lo guardado aún vale."""
    if operacion != "encaje":
        _exige(valor is None, "repos solo va en encaje")
        return []
    _exige(isinstance(valor, list) and 1 <= len(valor) <= MAX_ENCAJES, f"encaje: de 1 a {MAX_ENCAJES} repos")
    salida = []
    for x in valor:
        _exige(isinstance(x, dict) and set(x) <= {"repo", "actualizado"}, "encaje: cada repo es {repo, actualizado}")
        repo = _texto(x.get("repo"), "repo", 200)
        _exige(repo and RE_REPO_ID.fullmatch(repo), "repo no válido")
        salida.append({"repo": repo, "actualizado": _texto(x.get("actualizado"), "actualizado", 40)})
    return salida


def _adultos(proveedor: str, operacion: str, pedido: bool | None) -> bool:
    """Si la respuesta lleva contenido adulto. Al buscar en Civitai manda lo pedido y, sin pedirlo (el Asistente, el radar de
    LoRAs), lo que la persona tenga en Ajustes. Una ficha o un hash ya se han elegido: solo un false explícito los veta. HF y
    X no se filtran, y el antiguo `nsfw` de los filtros no decide nada."""
    if pedido is None and proveedor == "civitai" and operacion == "buscar":
        return _adultos_en_ajustes()
    return pedido is not False


def _adultos_en_ajustes() -> bool:
    """«Contenido para adultos» de Ajustes: la app lo guarda en sus preferencias y viene apagado."""
    from . import identidad
    for dominio in reversed(identidad.identificadores(identidad.app_contenedora())):
        try:
            with open(os.path.expanduser(f"~/Library/Preferences/{dominio}.plist"), "rb") as archivo:
                valor = plistlib.load(archivo).get("civitai.contenidoAdultos")
        except (OSError, ValueError, AttributeError, plistlib.InvalidFileException):
            continue
        if isinstance(valor, bool):
            return valor
    return False


def validar(datos, *, boot=False):
    """Fuente de verdad de la entrada; parámetros normalizados o EntradaInvalida."""
    _exige(isinstance(datos, dict) and datos.get("version_contrato") == VERSION, "versión no admitida")
    proveedor, operacion = datos.get("proveedor"), datos.get("operacion")
    _exige(proveedor in PROVEEDORES and operacion in OPERACIONES, "proveedor u operación no admitidos")
    _exige(operacion not in ("enums", "por_hash") or proveedor == "civitai", "enums/por_hash solo en Civitai")
    _exige(operacion != "encaje" or proveedor == "hf", "encaje solo en Hugging Face: en Civitai va en la lista")
    limite = datos.get("limite", 30)
    _exige(not isinstance(limite, bool) and isinstance(limite, int) and 1 <= limite <= 100, "límite 1..100")
    consulta = _texto(datos.get("consulta"), "consulta")
    cursor = _texto(datos.get("cursor"), "cursor", MAX_CURSOR)
    ref, fh, fc = datos.get("referencia") or {}, datos.get("filtros_hf") or {}, datos.get("filtros_civitai") or {}
    _exige(all(isinstance(x, dict) for x in (ref, fh, fc)), "referencia y filtros deben ser objetos")
    _exige(not (set(ref) - CAMPOS_REF or set(fh) - CAMPOS_HF or set(fc) - CAMPOS_CV), "campo desconocido")
    _exige(not (proveedor == "hf" and (fc or any(ref.get(k) is not None for k in
           ("modelo_id", "version_id", "file_id", "sha256")))), "campos de Civitai con proveedor hf")
    _exige(not (proveedor == "civitai" and (fh or any(ref.get(k) is not None for k in
           ("repo", "revision", "ruta", "repos")))), "campos de HF con proveedor civitai")
    repo, revision = _texto(ref.get("repo"), "repo", 200), _texto(ref.get("revision"), "revision", 128)
    _exige(not revision or RE_REVISION.fullmatch(revision), "revisión no válida")
    _exige(not repo or RE_REPO_ID.fullmatch(repo), "repo no válido")
    sin_versiones = _booleano(ref.get("sin_versiones"), "sin_versiones") or False
    _exige(operacion == "encaje" or not sin_versiones, "sin_versiones solo va en encaje")
    ref = {**ref, "repos": _repos_encaje(ref.get("repos"), operacion), "sin_versiones": sin_versiones}
    for clave in ("modelo_id", "version_id", "file_id"):
        ref[clave] = _id_civitai(ref.get(clave), clave)
    sha = ref.get("sha256")
    _exige(sha is None or (isinstance(sha, str) and RE_SHA.fullmatch(sha)), "sha256 no válido")
    _exige(operacion != "por_hash" or sha, "por_hash necesita sha256")
    _exige(operacion not in ("ficha", "archivos") or proveedor != "hf" or repo, "ficha HF necesita repo")
    _exige(operacion not in ("ficha", "archivos") or proveedor != "civitai" or ref.get("version_id"),
           "ficha de Civitai necesita version_id (y modelo_id, opcional)")   # E2E: antes, «identificador no válido»
    # La primera página de una búsqueda Civitai con texto va sin cursor (equivale al arranque firmado `cursor_de("",
    # …)`, que sigue valiendo). Exigirlo dejaba a la app sin primera página: no hay orden que lo emita. Los cursores
    # no vacíos siguen exigiendo la firma del backend (`_cursor_entrada`).
    if fh:
        _exige(fh.get("sort", "trendingScore") in ORDENES_HF and fh.get("direction", -1) == -1,
               "ordenación HF no admitida (solo direction=-1)")
        _lista(fh.get("filter"), "filter")
        _lista(fh.get("formatos"), "formatos", FORMATOS_HF)
        for c in ("pipeline_tag", "author", "num_parameters", "cuantizacion", "licencia", "libreria"):
            _texto(fh.get(c), c, 40)
        _exige(fh.get("libreria") is None or re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._-]{0,39}", fh["libreria"], re.ASCII),
               "librería no válida")
        apps = _lista(fh.get("apps"), "apps")
        _exige(all(RE_APP_HF.fullmatch(app) for app in apps), "apps: etiquetas no válidas")
        idiomas = _lista(fh.get("idiomas"), "idiomas")
        _exige(len(idiomas) <= MAX_IDIOMAS_HF and all(RE_IDIOMA_HF.fullmatch(i) for i in idiomas),
               f"idiomas: hasta {MAX_IDIOMAS_HF} códigos ISO 639 en minúsculas (es, en, cat…) o multilingual")
        for c in ("gated", "cabe_ahora", "contenido_adultos"):
            _booleano(fh.get(c), c)
        for c in ("bytes_minimos", "bytes_maximos"):
            _entero(fh.get(c), c)
    if fc:
        _exige(fc.get("sort", "Most Downloaded") in SORTS_CV and fc.get("period", "AllTime") in PERIODOS_CV,
               "ordenación o periodo de Civitai no admitidos")
        _exige(fc.get("checkpoint_type") in CHECKPOINT_CV | {None}, "checkpointType solo Trained o Merge")
        _exige(fc.get("formatos") is None or not (set(_lista(fc["formatos"], "formatos")) - FORMATOS_CV),
               "formato de Civitai no admitido")
        _exige(not isinstance(fc.get("allow_commercial_use"), str), "allow_commercial_use debe ser un array")
        for c in ("allow_commercial_use", "types", "base_models"):
            _lista(fc.get(c), c)
        # La modalidad se filtra en la consulta; solo la taxonomía común.
        _lista(fc.get("modalidades"), "modalidades", MODALIDADES_CV)
        for c in ("supports_generation", "allow_no_credit", "allow_derivatives", "allow_different_license",
                  "cabe_ahora", "nsfw", "contenido_adultos", "vigentes"):
            _booleano(fc.get(c), c)
        for c in ("bytes_minimos", "bytes_maximos"):
            _entero(fc.get(c), c)
    p = {"proveedor": proveedor, "operacion": operacion, "limite": limite, "consulta": consulta,
         "cursor": cursor, "ref": ref, "fh": fh, "fc": fc,
         "adultos": _adultos(proveedor, operacion, fc.get("contenido_adultos"))}
    if cursor: p["cursor_crudo"] = _cursor_entrada(cursor, p)
    return p


def _archivo() -> dict:
    # `rol` = principal|draft|mmproj|auxiliar (artefactos.clasificar_archivo). `instalado`: Civitai, por hash.
    return dict.fromkeys(("id", "ruta", "formato", "bytes", "sha256", "pickle_scan", "virus_scan",
                          "principal", "rol", "instalado"), None) | {"nombre": ""}


def _item() -> dict:
    claves = ("nombre revision tipo tarea library_name gguf_architecture gguf_context_length "
              "gguf_total_file_size bytes_total cabe_ahora compatibilidad_motivo compatibilidad_fuente "
              "licencia_hf permisos_civitai availability nsfw descargas likes actualizado "
              "model_card_markdown imagen_previa parametros estadisticas creador modalidad modalidad_fuente "
              "autor autor_avatar libreria creado arbol_completo local destino_hf instalado otra_version_de subtipo evidencia "
              # Aditivos: descripción saneada de Civitai, insignias y commits y «cabe» por cuantización de HF.
              "descripcion idiomas actualizacion_disponible acceso_anticipado arbol_commits_completos encaje").split()
    return dict.fromkeys(claves) | {"id": "", "formatos": [], "cuantizaciones": [], "parametros_por_tipo": [],
            "metadatos_completos": False, "tags": [], "base_models": [], "gated": False, "archivos": [],
            "galeria": [], "versiones": [], "arbol": [], "derivados": [], "rol": "modelo",
            "descripcion_enlaces": [], "cabe_por_cuantizacion": []}


def _por_defecto(plazo) -> dict:
    from . import ajuste, credenciales, memoria

    def abrir(url, token, servicio):
        return _abrir_plazo(url, token, plazo, servicio, getattr(plazo, "dormir", time.sleep),
                            getattr(plazo, "opener", None))

    def json_plazo(url, token, servicio):
        datos = _json_url(abrir, url, token, plazo, servicio)
        plazo.resto()
        return datos

    def leer_modelo(repo, sha, ruta, token):
        ruta_segura = urllib.parse.quote(str(ruta), safe="/")
        url = f"{hf_endpoint()}/{repo}/resolve/{urllib.parse.quote(str(sha), safe='')}/{ruta_segura}"
        return _reintentar_si_cortada(
            lambda: _leer_plazo(abrir(url, token, "Hugging Face"), plazo, MAX_ARCHIVO_HF), plazo)

    def exacto_hf(repo, token):
        """Una fila del repo concreto, o None si el Hub no lo tiene (404).

        La búsqueda por texto es difusa y ordena por tendencia: un repo id se
        resuelve contra su propia ficha para que la lista no traiga parecidos.
        """
        pares = [("expand[]", e) for e in EXPAND_HF]
        try:
            datos = json_plazo(f"{hf_endpoint()}/api/models/{repo}?{urllib.parse.urlencode(pares)}", token, "Hugging Face")
        except RespuestaProveedor as e:
            if e.codigo == 404: return None
            raise
        if not isinstance(datos, dict) or not (datos.get("id") or datos.get("repo")): return None
        return [_hf_fila(datos)]

    def listar_hf(p, token):
        pares = [(k, p[k]) for k in ("filter", "pipeline_tag", "author", "search", "num_parameters",
                                     "sort", "direction", "limit", "cursor") if p.get(k)]
        if p.get("libreria"):
            pares.append(("filter", p["libreria"]))   # `library=` no filtra (comprobado): la librería es una etiqueta
        pares += [("apps", a) for a in sorted(p.get("apps") or [])]
        pares += [("filter", i) for i in p.get("idiomas") or []]   # Cada idioma es una etiqueta (Y)
        pares += [("expand[]", e) for e in EXPAND_HF]
        enlace = ""
        def leer():
            nonlocal enlace
            r = abrir(f"{hf_endpoint()}/api/models?{urllib.parse.urlencode(pares)}", token, "Hugging Face")
            enlace = r.headers.get("Link") or ""
            return _leer_json(r, plazo, MAX_RESPUESTA)
        datos = _reintentar_si_cortada(leer, plazo)
        plazo.resto()
        m = re.search(r'<([^>]+)>\s*;\s*rel="next"', enlace)
        cursores = urllib.parse.parse_qs(urllib.parse.urlsplit(m.group(1)).query) if m else {}
        filas = [_hf_fila(x) for x in datos if isinstance(x, dict) and (x.get("id") or x.get("repo"))]
        return filas, (cursores.get("cursor") or [None])[0]

    def listar_cv(p, token):
        pares = [("limit", p["limite"]), ("nsfw", "true" if p.get("nsfw") == "true" else "false")]
        pares += [(k, p[k]) for k in ("query", "cursor", "tag", "username", "sort", "period", "checkpointType")
                  if p.get(k)]
        pares += [(k, v) for k in ("types", "baseModels") for v in (p.get(k) or [])]
        if p.get("supportsGeneration") is not None:
            pares.append(("supportsGeneration", str(p["supportsGeneration"]).lower()))
        datos = json_plazo(f"{CV_BASE}/models?{urllib.parse.urlencode(pares)}", token, "Civitai")
        return datos.get("items") or [], (datos.get("metadata") or {}).get("nextCursor")

    def enums_cv():
        d = json_plazo(f"{CV_BASE}/enums", None, "Civitai") or {}
        return {"tipos": list(d.get("tipos") or d.get("ModelType") or []),
                "base_models": list(d.get("base_models") or d.get("BaseModel") or [])}

    return {"token": lambda proveedor: (plazo.resto(), credenciales.leer(proveedor))[1],
            "listar_hf": listar_hf, "exacto_hf": exacto_hf, "listar_cv": listar_cv, "enums_cv": enums_cv,
            "info_hf": lambda repo, rev, t: _info_hf(abrir, repo, rev, t, plazo),
            "arbol_hf": lambda repo, sha, t: _arbol_hf(abrir, repo, sha, t, plazo),
            "derivados_hf": lambda repo, t: _json_url(
                abrir, f"{hf_endpoint()}/api/models?" + urllib.parse.urlencode(
                    [("filter", f"base_model:{repo}"), ("expand[]", "baseModels"), ("limit", MAX_DERIVADOS)]),
                t, plazo, "Hugging Face"),
            "versiones_hf": lambda repo, t: _json_url(
                abrir, f"{hf_endpoint()}/api/models?" + urllib.parse.urlencode(
                    [("filter", f"base_model:quantized:{repo}"), ("sort", "downloads"), ("direction", -1),
                     ("expand[]", "lastModified"), ("limit", MAX_VERSIONES_HF)]), t, plazo, "Hugging Face"),
            "avatar_hf": lambda autor: _avatar_remoto_hf(abrir, autor, plazo),
            "leer_hf": leer_modelo,
            "modelo_cv": lambda ident, t: _detalle_cv(abrir, "models", ident, t, plazo),
            "version_cv": lambda ident, t: _detalle_cv(abrir, "model-versions", ident, t, plazo),
            "perfil": memoria.perfil_para_modelos, "calibra": ajuste.calibracion,
            "evaluar": ajuste.evaluar,
            "por_hash_cv": lambda sha, t: json_plazo(f"{CV_BASE}/model-versions/by-hash/{sha}", t, "Civitai")}


class _Llamadas:
    def __init__(self, api, plazo): self.dado, self.defecto, self.plazo = dict(api or {}), None, plazo

    def __call__(self, nombre):
        if nombre not in self.dado:
            if self.defecto is None: self.defecto = _por_defecto(self.plazo)
            self.dado[nombre] = self.defecto[nombre]
        return self.dado[nombre]


def _llamar(get, nombre, plazo, *args, **kw):
    plazo.resto()
    r = get(nombre)(*args, **kw)
    plazo.resto()
    return r


def _seguro(texto, token=None):
    texto = str(texto)
    if token: texto = texto.replace(token, "[clave]")
    return re.sub(r"https?://\S+", "[URL]", texto)[:300]


def _error(e, token):
    codigo = getattr(e, "codigo", None)
    if codigo in (401, 403): return "requiere_cuenta", {"codigo": "credencial", "mensaje": _seguro(e, token)}
    if codigo == 429: return "rate_limit", {"codigo": "limite", "mensaje": _seguro(e, token)}
    if codigo == 404: return "sin_resultados", {"codigo": "no_encontrado", "mensaje": _seguro(e, token)}
    if isinstance(e, EntradaInvalida): return "error", {"codigo": "entrada", "mensaje": _seguro(e, token)}
    if isinstance(e, TimeoutTotal): return "error", {"codigo": "plazo", "mensaje": _seguro(e, token)}
    return "error", {"codigo": "proveedor", "mensaje": _seguro(e, token)}


def _cuants(nombres: list[str]) -> list[str]: return sorted({m.group(0).upper() for n in nombres for m in RE_CUANT.finditer(n)})


def _fmt(s):
    v = str(s or "").strip().lower()
    return "safetensors" if v == "safetensor" else v


def _formatos(nombres: list[str], tags: list[str]) -> list[str]:
    vistos = {_fmt(n.rsplit(".", 1)[-1]) for n in nombres if "." in n}
    vistos |= {_fmt(t) for t in tags}
    return sorted(vistos & (FORMATOS_HF | {"json", "bin"}))


def _saneo_card(card: bytes) -> str:
    """Model card = entrada hostil: sin HTML, Markdown activo, autolinks ni esquemas de enlace.

    Ningún patrón pasa por encima de otra marca como la que busca: con miles sin cerrar, el tiempo crecería con el cuadrado."""
    from .privacidad import sin_entidades
    texto = sin_entidades(card.decode("utf-8", "replace"))
    texto = re.sub(r"<!--(?:(?!<!--|-->).)*+-->", " ", texto, flags=re.S)   # entero, aunque lleve etiquetas dentro
    texto = re.sub(r"<[^<>]*>", " ", texto)
    texto = texto.replace("<", " ").replace(">", " ")
    for _ in range(2):   # una insignia es una imagen dentro de un enlace
        texto = re.sub(r"!?\[[^\[\]]*\]\([^)\[]*\)", " ", texto)   # enlaces e imágenes inline
        texto = re.sub(r"!?\[[^\[\]]*\]\s*\[[^\[\]]*\]", " ", texto)   # enlaces de referencia
    texto = re.sub(r"^\s{0,3}\[[^\[\]]+\]:\s*\S+.*$", " ", texto, flags=re.M)
    texto = re.sub(r"(?i)\b(?:https?|ftp|file|mailto|data|javascript|vbscript):\S+", "[enlace bloqueado]", texto)
    texto = re.sub(r"([\\`*_{}\[\]()#+!|~])", r"\\\1", texto)  # el Markdown residual queda inerte
    return re.sub(r"[\x00-\x08\x0b\x0c\x0e-\x1f]", "", texto)[:2 * 1024 * 1024]


def _evaluador(get):
    return encaje.evaluador(get("perfil")(), get("calibra")(), get("evaluar"))


def _encajar(it: dict, resultado: dict, cuenta: dict | None = None) -> None:
    """Pone en el ítem el encaje y las claves que ya lo decían (`cabe_ahora`, `bytes_total` y su motivo)."""
    it["encaje"], it["cabe_ahora"] = resultado, resultado["cabe"]
    it["bytes_total"] = resultado["bytes"]
    it["compatibilidad_motivo"] = (cuenta or {}).get("motivo")
    if resultado["cabe"] is None:
        it["compatibilidad_fuente"] = None
        return
    con_cota = str((cuenta or {}).get("kv_fuente") or "").startswith("cota")
    it["compatibilidad_fuente"] = "encaje" if not cuenta else "ajuste.evaluar (cota GGUF)" if con_cota else "ajuste.evaluar"
    it["metadatos_completos"] = True


def _encaje_hf(it: dict, info: dict, get) -> None:
    plan, resultado, cuenta = encaje.de_hf(info, get("perfil")(), _evaluador(get))
    con_cota = str(cuenta.get("kv_fuente") or "").startswith("cota")
    sin_leer = info.get("base_sin_leer") or (
        (con_cota or resultado["razon"] == "sin_medida") and info.get("config_sin_leer"))
    if sin_leer:   # falta el dato por la red, no por su autor
        resultado = encaje.sin_respuesta(sin_leer)
    _encajar(it, resultado, cuenta)
    if plan and plan["gguf"]:
        pesos = {a["ruta"]: a.get("tam") or 0 for a in info["archivos"] if a["ruta"].lower().endswith(".gguf")}
        it["gguf_total_file_size"] = sum(pesos.get(r, 0) for r in plan["archivos"] if r != plan["mmproj"]) or None


def _con_encaje_cv(it: dict, version: dict, get) -> dict:
    _encajar(it, *encaje.de_civitai(version, it["tipo"], it["modalidad"], get("perfil")(), _evaluador(get)))
    return it


def _con_version_pedida(m: dict, versiones: list, bases: list[str]) -> dict:
    """El modelo con la versión de una de las bases pedidas por delante: la primera puede ser de otra."""
    pedida = next((v for v in versiones if isinstance(v, dict) and v.get("baseModel") in bases), None)
    if pedida is None or pedida is versiones[0]:
        return m
    return {**m, "modelVersions": [pedida, *(v for v in versiones if v is not pedida)]}


def _fila_cv(m, adultos: bool, get, bases: list[str] | None = None) -> dict | None:
    """Una fila de la lista de Civitai. Nada si está vetada o si sus datos no tienen la forma que publica Civitai: una
    fila rara no deja la página entera sin respuesta."""
    if not isinstance(m, dict) or _vetado(m, adultos=adultos):
        return None
    versiones = m.get("modelVersions")
    if bases and isinstance(versiones, list):
        m = _con_version_pedida(m, versiones, bases)
        versiones = m["modelVersions"]
    version = next((v for v in versiones if isinstance(v, dict)), {}) if isinstance(versiones, list) else {}
    try:
        return _con_encaje_cv(_cv_lista(m, adultos), version, get)
    except (TypeError, ValueError, AttributeError, KeyError):
        _registro.warning("Se omite una fila de Civitai con datos que no se entienden: %s", str(m.get("id"))[:20])
        return None


def _razon_red(e: Exception) -> str:
    return {429: "limite", 401: "cuenta", 403: "cuenta"}.get(getattr(e, "codigo", None), "sin_respuesta")


class _Bases:
    """Modelos base ya consultados: muchos derivados comparten el suyo y se pregunta una vez, desde cualquier hilo."""
    def __init__(self, pedir):
        self.pedir, self.leidas, self.cerrojo, self.turnos = pedir, {}, threading.Lock(), {}

    def anotar(self, repo: str, info: dict) -> None:
        """Lo que ya se leyó por ser una fila de la lista no se pide otra vez como base de otra."""
        self.leidas.setdefault(repo, info)

    def __call__(self, repo: str) -> dict:
        with self.cerrojo:
            turno = self.turnos.setdefault(repo, threading.Lock())
        with turno:   # uno por modelo base: esperar a uno no detiene a quien pregunta por otro
            if repo not in self.leidas:
                try:
                    self.leidas[repo] = self.pedir(repo)
                except Exception as e:   # noqa: BLE001 — el fallo también se comparte: repetirlo no lo arregla
                    self.leidas[repo] = e
        if isinstance(self.leidas[repo], Exception):
            raise self.leidas[repo]
        return self.leidas[repo]


def _heredar_tarea(info: dict, consultar) -> None:
    """La tarea del modelo base, si el repositorio no publica la suya. Un fallo de la red queda en `base_sin_leer`: sin
    ese dato, el veredicto no sería el suyo. Que la base ya no exista o sea privada sí es una respuesta."""
    fallos = []

    def pedir(repo):
        try:
            return consultar(repo)
        except Exception as e:
            if getattr(e, "codigo", None) not in (401, 403, 404):
                fallos.append(_razon_red(e))
            raise

    info["base_pipeline_tag"] = hf_tareas.tarea_base_hf(info, pedir)
    if fallos and not info["base_pipeline_tag"]:
        info["base_sin_leer"] = fallos[0]


def _encajes_hf(peticiones: list[dict], get, plazo, token, *, sin_versiones: bool = False) -> list[dict]:
    """Un ítem por repositorio con lo que decide si cabe: los mismos datos y la misma cuenta que su ficha. Lo ya
    comprobado no se vuelve a pedir, y lo que no se pudo leer sale sin veredicto en vez de tumbar a los demás.
    `sin_versiones`: contesta en cuanto sabe si cabe cada original, y marca con `busca_version` aquellos de los que falta
    mirar si otra versión sirve. Esa búsqueda pide varios repositorios por fila y es lo que más tarda."""
    from concurrent.futures import ThreadPoolExecutor
    perfil, calibra = get("perfil")(), get("calibra")()
    fijos = {"perfil": lambda: perfil, "calibra": lambda: calibra}
    una_vez = lambda nombre: fijos.get(nombre) or get(nombre)  # noqa: E731
    for nombre in ("evaluar", "info_hf", "leer_hf", "versiones_hf"):
        get(nombre)   # se resuelven aquí: los hilos no comparten la primera carga
    hechos, nuevos, limite = encaje.guardados(peticiones, perfil), {}, []
    if not sin_versiones:   # de estos solo se sabe la mitad
        hechos = {repo: e for repo, e in hechos.items() if not e.get("busca_version")}
    bases = _Bases(lambda repo: _llamar(una_vez, "info_hf", plazo, repo, None, token))

    def leer(repo: str, it: dict) -> dict:
        info = _llamar(una_vez, "info_hf", plazo, repo, None, token)
        bases.anotar(repo, info)
        _completar_config(info, una_vez, plazo, token)
        _heredar_tarea(info, bases)
        _encaje_hf(it, info, una_vez)
        return info

    def comprobar(p: dict) -> dict:
        it = {**_item(), "id": p["repo"], "actualizado": p["actualizado"]}
        if p["repo"] in hechos:
            _encajar(it, hechos[p["repo"]])
            return it
        if limite:   # el proveedor ya pidió parar: insistir alarga la espera
            it["encaje"] = encaje.sin_respuesta("limite")
            return it
        info: dict = {}
        try:
            info = leer(p["repo"], it)
        except Exception as e:   # noqa: BLE001 — un repositorio ilegible no deja a los demás sin respuesta
            it["encaje"] = encaje.sin_respuesta(_razon_red(e))
        if it["encaje"]["razon"] == "limite":
            limite.append(True)
        it["revision"] = info.get("sha")
        if it["encaje"]["razon"] in encaje.PASAJERAS:
            return it
        busca = _pide_otra_version(it["encaje"], info)
        if p["actualizado"]:   # que el original no cabe ya se sabe, se encuentre o no otra versión
            nuevos[p["repo"]] = (p["actualizado"], {**it["encaje"], "busca_version": True} if busca else it["encaje"])
        if busca and sin_versiones:
            it["encaje"] = {**it["encaje"], "busca_version": True}
        elif busca:
            pendientes.append((p, it, info))
        return it

    def completar(pendiente: tuple[dict, dict, dict]) -> None:
        """La versión que sí cabe. Si no hay tiempo o falla la red, el veredicto sale igual y se buscará la próxima vez."""
        p, it, info = pendiente
        if limite:
            return
        try:
            if version := _version_que_cabe(info, leer, una_vez, plazo, token, perfil):
                it["encaje"] = {**it["encaje"], "version": version}
        except Exception:  # noqa: BLE001
            return
        if p["actualizado"]:
            nuevos[p["repo"]] = (p["actualizado"], it["encaje"])

    pendientes: list[tuple[dict, dict, dict]] = []
    with ThreadPoolExecutor(max_workers=HILOS_ENCAJE) as hilos:
        items = list(hilos.map(comprobar, peticiones))
        list(hilos.map(completar, pendientes))
    encaje.guardar(nuevos, perfil)
    return items


def _encajes_ya_sabidos(items: list[dict], get) -> None:
    """La lista sale ya con lo que se comprobó antes, sin una sola petición; lo demás sigue sin encaje y se pregunta aparte."""
    if not items:
        return
    hechos = encaje.guardados([{"repo": i["id"], "actualizado": i["actualizado"]} for i in items], get("perfil")())
    for it in items:
        if it["id"] in hechos:
            _encajar(it, hechos[it["id"]])


def _pide_otra_version(resultado: dict, info: dict) -> bool:
    """El original no cabe o Brida no puede usarlo tal cual, y no es ya una versión reducida de otro."""
    if resultado["cabe"] is not False and resultado["razon"] not in encaje.SIN_USO_DIRECTO:
        return False
    return not any(str(t) == "gguf" or str(t).startswith("base_model:quantized:") for t in info.get("tags") or [])


def _version_que_cabe(info: dict, leer, get, plazo: _Plazo, token, perfil: dict) -> dict | None:
    """{repo, bytes, memoria_gib} de la versión reducida más descargada del modelo que cabe en este Mac, o None si se han
    mirado y no cabe ninguna. Lanza lo que falle por la red o por el plazo: eso no es una respuesta."""
    if plazo.resto() < RESERVA_VERSIONES_S:
        raise TimeoutTotal("plazo total de la consulta agotado")
    # Reducido a la dieciseisava parte ya es un bit por cada parámetro de 16: con menos, es una pieza y no el modelo.
    minimo = sum(a.get("tam") or 0 for a in info.get("archivos") or [] if a["ruta"].lower().endswith(encaje.EXT_PESOS)) / 16
    filas = [f for f in _llamar(get, "versiones_hf", plazo, info["repo"], token) or []
             if isinstance(f, dict) and RE_REPO_ID.fullmatch(str(f.get("id") or ""))][:VERSIONES_A_PROBAR]
    hechos = encaje.guardados([{"repo": f["id"], "actualizado": f.get("lastModified")} for f in filas], perfil)
    for fila in filas:
        resultado = hechos.get(fila["id"])
        if resultado is None:
            it = _item()
            leer(fila["id"], it)
            resultado = it["encaje"]
            if resultado["razon"] in encaje.PASAJERAS:
                raise RespuestaCortada
        if resultado["cabe"] and (resultado["bytes"] or 0) >= minimo:
            return {"repo": fila["id"], "bytes": resultado["bytes"], "memoria_gib": resultado["memoria_gib"]}
    return None


def _cabe_por_cuantizacion(info: dict, get) -> list[dict]:
    """En un repo GGUF con varias cuantizaciones, si cabe cada una con todo lo que se descarga con ella, con el mismo
    juicio que elige la que baja Brida. Vacío si el repo solo trae una."""
    from . import descargas, hf
    clase = hf.clasificar(info)
    filas: dict[str, dict] = {}
    for plan, juicio, cuenta in encaje.por_version(info, clase, descargas._modalidad_preparada(info, clase),
                                                   get("perfil")(), _evaluador(get)):
        if plan["cuantizacion"]:
            filas.setdefault(plan["cuantizacion"], {
                "cuantizacion": plan["cuantizacion"], "bytes": juicio["bytes"],
                "archivos": [r for r in plan["archivos"] if r.lower().endswith(".gguf") and r != plan["mmproj"]][:20],
                "cabe": juicio["cabe"], "motivo": cuenta.get("motivo")})
    return sorted(filas.values(), key=lambda f: f["bytes"] or 0)[:MAX_CUANTS_CABE] if len(filas) > 1 else []


def _hf_fila(m: dict) -> dict:
    """Normaliza una fila cruda de `/api/models` (claves `id`/`downloads`/`lastModified`)."""
    return {"repo": m.get("repo") or m.get("id"), "descargas": m.get("descargas", m.get("downloads")),
            "likes": m.get("likes"), "tendencia": m.get("tendencia", m.get("trendingScore")),
            "safetensors_total": m.get("safetensors_total") or (m.get("safetensors") or {}).get("total"),
            "library_name": m.get("library_name"), "tags": list(m.get("tags") or []),
            "gated": m.get("gated", False), "modificado": m.get("modificado") or m.get("lastModified"),
            "pipeline_tag": m.get("pipeline_tag"), "autor": m.get("autor") or m.get("author"),
            "creado": m.get("creado") or m.get("createdAt"),
            "base_models": hf_tareas.modelos_base(m), "base_pipeline_tag": m.get("base_pipeline_tag"),
            "config": m.get("config"), "architectures": m.get("architectures"),
            "model_card_markdown": m.get("model_card_markdown")}


def _parametros(valor) -> int | None:
    return valor if isinstance(valor, int) and not isinstance(valor, bool) and valor > 0 else None


def _hf_lista(m: dict, avatares: dict | None = None) -> dict:
    m = _hf_fila(m)
    it = _item()
    tags = list(m.get("tags") or [])
    licencias = [t.split(":", 1)[1] for t in tags if t.startswith("license:")]
    clasificacion = hf_tareas.clasificar(m)
    tarea = clasificacion["tarea"]
    it.update({"id": m.get("repo"), "nombre": (m.get("repo") or "").split("/")[-1] or None,
               "tipo": tarea, "tarea": tarea,
               "formatos": _formatos([], tags), "cuantizaciones": _cuants(tags),
               "library_name": m.get("library_name"), "licencia_hf": licencias[0] if licencias else None,
               # El listado no trae tamaños de archivo: bytes desconocidos (antes se daban los parámetros como bytes).
               "bytes_total": None, "parametros": _parametros(m.get("safetensors_total")), "tags": tags,
               "gated": m.get("gated", False), "descargas": m.get("descargas"), "likes": m.get("likes"),
               "actualizado": m.get("modificado")})
    _campos_hf(it, m.get("repo"), m.get("autor"), m.get("library_name"), m.get("creado"), m.get("pipeline_tag"),
               tags, avatares or {}, arquitecturas=m.get("architectures"), model_card=m.get("model_card_markdown"),
               base_models=m.get("base_models"), model_type=(m.get("config") or {}).get("model_type"),
               base_pipeline_tag=m.get("base_pipeline_tag"))
    return it


def _hf_listado_con_bases(filas: list[dict], get, plazo: _Plazo, token: str | None) -> tuple[list[dict], int]:
    """Completa tareas heredadas con hasta siete fichas, compartidas entre derivados y bajo el plazo de buscar."""
    cache: dict[str, str | None] = {}
    consultas = 0
    items = []
    avatares = _avatares_hf()

    def consultar_base(repo: str) -> dict | None:
        nonlocal consultas
        if repo in cache:
            tarea = cache[repo]
            return {"pipeline_tag": tarea} if tarea else None
        if consultas >= MAX_CONSULTAS_BASES_BUSQUEDA:
            return None
        consultas += 1
        try:
            base = _llamar(get, "info_hf", plazo, repo, None, token)
        except Exception:
            cache[repo] = None
            raise
        tarea = base.get("pipeline_tag") if isinstance(base, dict) else None
        cache[repo] = tarea if tarea in hf_tareas.TAREAS_HF else None
        return base

    for cruda in filas:
        fila = _hf_fila(cruda)
        if fila.get("pipeline_tag") not in hf_tareas.TAREAS_HF and hf_tareas.modelos_base(fila):
            tarea_base = hf_tareas.tarea_base_hf(fila, consultar_base, limite=MAX_CONSULTAS_BASES_BUSQUEDA)
            if tarea_base:
                fila["base_pipeline_tag"] = tarea_base
        items.append(_hf_lista(fila, avatares))
    return items, consultas


def _instalado_hf(repo) -> bool:
    """Insignia INSTALADO en HF: hay pesos de ese repo en la caché local (cualquier instantánea)."""
    if not isinstance(repo, str) or "/" not in repo:
        return False
    from . import indice_instalados   # Índice persistente; la consulta nunca lista la caché de HF
    return repo.lower() in indice_instalados.repos_hf()


def _otra_version_de(repo, tags) -> str | None:
    """El nombre del modelo de este Mac del que `repo` es otra versión; `None` si es él mismo o no hay ninguno."""
    from . import estado, nombres_modelo, origen_modelo
    if not isinstance(repo, str) or "/" not in repo or _instalado_hf(repo):
        return None
    if _INDICE["tengo"] is None:
        _INDICE["tengo"] = origen_modelo.lo_que_tengo()
    suyo = origen_modelo.ya_esta(repo, origen_modelo.de_etiquetas(repo, tags), _INDICE["tengo"])
    return (estado.nombre_visible(suyo) or nombres_modelo.visible(suyo)) if suyo else None


def _campos_hf(it, repo, autor, libreria, creado, pipeline_tag, tags, avatares, arquitecturas=None,
               model_card=None, base_models=None, model_type=None, base_pipeline_tag=None) -> None:
    autor = _autor_valido(autor or str(repo or "").split("/")[0])
    clasificacion = hf_tareas.clasificar({"repo": repo, "pipeline_tag": pipeline_tag, "tags": tags,
        "architectures": arquitecturas, "model_card_markdown": model_card, "base_models": base_models,
        "base_pipeline_tag": base_pipeline_tag,
        "model_type": model_type})
    modalidad, pista = clasificacion["modalidad"], (
        f"pipeline_tag:{clasificacion['tarea']}" if clasificacion["tarea"] else None)
    it.update({"autor": autor, "autor_avatar": avatares.get(autor) if autor else None, "libreria": libreria,
               "creado": creado, "modalidad": modalidad, "modalidad_fuente": pista, "instalado": _instalado_hf(repo),
               "otra_version_de": _otra_version_de(repo, tags),
               # Aditivo: subtipo y evidencia de la clasificación.
               "subtipo": clasificacion["subtipo"],
               "idiomas": (hf_tareas.idiomas_declarados(tags) if modalidad in hf_tareas.MODALIDADES_CON_IDIOMA else None),
               "evidencia": evidencia_hf(pipeline_tag, libreria, tags, it.get("formatos"), arquitecturas,
                                          base_models)})
    if clasificacion["descripcion"]:
        it["descripcion"] = clasificacion["descripcion"]


def _local_hf(it, repo) -> None:
    """Lo que hay de este repo en la caché local, clasificado por archivo (cabecera GGUF o config.json)."""
    from . import artefactos
    try:
        archivos = artefactos.locales_hf(repo)
    except Exception:   # noqa: BLE001
        archivos = []
    resumen = artefactos.resumen_local(archivos, it.get("modalidad"))
    it["local"] = {**resumen, "archivos": archivos} if resumen else None


def _opcionales_ficha_hf(it, info, get, plazo, token) -> None:
    """Árbol, derivados y avatar del autor. Cada uno por su cuenta: un fallo o el plazo agotado lo dejan vacío
    sin romper la ficha. Y lo que hay en disco, clasificado por archivo."""
    _local_hf(it, info.get("repo"))
    try:
        a = _llamar(get, "arbol_hf", plazo, info["repo"], info["sha"], token) or {}
        entradas = [e for e in a.get("entradas") or [] if isinstance(e, dict) and isinstance(e.get("path"), str)]
        it["arbol"] = [{"ruta": e["path"][:500], "tipo": "directory" if e.get("type") == "directory" else "file",
                        "bytes": e["size"] if e.get("type") != "directory" and isinstance(e.get("size"), int)
                        and not isinstance(e.get("size"), bool) else None,
                        "ultimo_commit": _commit_hf(e.get("lastCommit"))} for e in entradas[:MAX_ARBOL]]
        it["arbol_completo"] = bool(a.get("completo")) and len(entradas) <= MAX_ARBOL
        it["arbol_commits_completos"] = bool(a.get("commits_completos")) and bool(it["arbol"]) and all(
            x["ultimo_commit"] for x in it["arbol"])
    except Exception:
        it["arbol"], it["arbol_completo"], it["arbol_commits_completos"] = [], None, None
    try:
        filas = _llamar(get, "derivados_hf", plazo, info["repo"], token)
        derivados = []
        for f in filas if isinstance(filas, list) else []:
            if not isinstance(f, dict) or not isinstance(f.get("id"), str) or f["id"] == info["repo"]:
                continue
            rel = (f.get("baseModels") or {}).get("relation") if isinstance(f.get("baseModels"), dict) else None
            derivados.append({"repo": f["id"][:200],
                              "relacion": rel if rel in ("quantized", "finetune", "adapter", "merge") else None})
        it["derivados"] = derivados[:MAX_DERIVADOS]
    except Exception:
        it["derivados"] = []
    autor = it.get("autor")
    if autor and not it.get("autor_avatar"):
        try:
            url = _url_avatar_hf(_llamar(get, "avatar_hf", plazo, autor))
        except Exception:
            url = None
        if url:
            it["autor_avatar"] = url
            _guardar_avatar_hf(autor, url)


def _completar_config(info: dict, get, plazo, token) -> None:
    """La API da solo un resumen del config (sin `num_hidden_layers`): sin el `config.json` real, `_evaluar` no puede
    calcular el KV y `cabe_ahora` sale null. Como `planificar` (`hf.completar_config`), se lee si el repo lo
    tiene; un fallo deja el resumen."""
    config = info.get("config") or {}
    if config.get("num_hidden_layers") or (config.get("text_config") or {}).get("num_hidden_layers"):
        return
    archivo = next((a for a in info.get("archivos") or [] if (a or {}).get("ruta") == "config.json"), None)
    if archivo is None or (archivo.get("tam") or 0) > MAX_ARCHIVO_HF:   # uno enorme no se leerá nunca: no es un fallo pasajero
        return
    try:
        crudo = _llamar(get, "leer_hf", plazo, info["repo"], info["sha"], "config.json", token)
        real = json.loads(crudo.decode("utf-8") if isinstance(crudo, (bytes, bytearray)) else crudo)
    except Exception as e:   # noqa: BLE001 — sin él se sigue con el resumen, sabiendo por qué falta
        info["config_sin_leer"] = _razon_red(e)
        return
    if isinstance(real, dict):
        info["config"] = {**config, **real}


def _hf_info(info: dict, *, card: bytes | None, get) -> dict:
    it = _item()
    archivos = info.get("archivos") or []
    nombres = [a.get("ruta") or "" for a in archivos]
    gguf = info.get("gguf") or {}
    formatos = _formatos(nombres, info.get("tags") or [])
    it.update({"id": info.get("repo"), "nombre": (info.get("repo") or "").split("/")[-1] or None,
               "revision": info.get("sha"), "tipo": info.get("pipeline_tag"), "tarea": info.get("pipeline_tag"),
               "formatos": formatos, "cuantizaciones": _cuants(nombres),
               "library_name": info.get("library_name"), "gguf_architecture": gguf.get("architecture"),
               "gguf_context_length": gguf.get("context_length"),
               "parametros": _parametros(modelo_metadatos.parametros_del_config(info, info.get("config"))
                                         or info.get("safetensors_total") or gguf.get("total")),
               "tags": list(info.get("tags") or []), "licencia_hf": info.get("licencia"),
               "base_models": list(info.get("base_models") or []),
               "gated": info.get("gated", False), "descargas": info.get("descargas"), "likes": info.get("likes"),
               "actualizado": info.get("modificado")})
    from . import artefactos, rutas
    # La raíz configurada donde `planificar` deja la descarga. La ficha la enseña
    # en cada fila antes de planificar; no es una ruta inventada por la app.
    it["destino_hf"] = rutas.HF_HUB
    config = info.get("config") or {}
    for a in archivos:
        f, ruta = _archivo(), a.get("ruta") or ""
        fmts = _formatos([ruta], [])
        f.update({"nombre": ruta, "ruta": ruta, "bytes": a.get("tam"), "sha256": a.get("sha256"),
                  "formato": fmts[0] if fmts else None,
                  "rol": artefactos.clasificar_archivo(nombre=ruta, config=config or None)["rol"]})
        it["archivos"].append(f)
    # Un repo que es un draft (por su config o porque todos sus pesos lo son) no es un modelo utilizable.
    rc = artefactos.rol_config(config)
    pesos_rol = [f["rol"] for f in it["archivos"] if str(f["nombre"]).lower().endswith(artefactos.PESOS)]
    if rc or (pesos_rol and set(pesos_rol) <= {"draft"}):
        it["rol"] = "draft"
        it["_modalidad_draft"] = rc[1] if rc else "archivos: todos los pesos son drafts"
    tarjeta = _saneo_card(card) if card is not None else None
    if tarjeta is not None:
        it["model_card_markdown"] = tarjeta
    clasificacion = hf_tareas.clasificar({**info, "model_card_markdown": tarjeta})
    it["tarea"] = clasificacion["tarea"] or info.get("pipeline_tag")
    it["tipo"] = it["tipo"] or it["tarea"]
    _campos_hf(it, info.get("repo"), info.get("autor"), info.get("library_name"), info.get("creado"),
               info.get("pipeline_tag"), info.get("tags") or [], _avatares_hf(),
               arquitecturas=(info.get("config") or {}).get("architectures"), model_card=tarjeta,
               base_models=info.get("base_models"), model_type=(info.get("config") or {}).get("model_type"),
               base_pipeline_tag=info.get("base_pipeline_tag"))
    if "_modalidad_draft" in it:   # un draft es texto, aunque la card del repo diga otra cosa
        it["modalidad"], it["modalidad_fuente"] = "texto", it.pop("_modalidad_draft")
    _encaje_hf(it, info, get)
    if "gguf" in it["formatos"]:
        try:
            it["cabe_por_cuantizacion"] = _cabe_por_cuantizacion(info, get)
        except Exception:   # noqa: BLE001 — un dato opcional nunca rompe la ficha
            it["cabe_por_cuantizacion"] = []
    return it


def _permisos(d: dict) -> dict:
    def b(c):
        return d.get(c) if isinstance(d.get(c), bool) else None
    cv = d.get("allowCommercialUse")
    usos = list(cv) if isinstance(cv, list) else ([cv] if isinstance(cv, str) else [])
    conocido = isinstance(cv, (list, str))
    return {"allow_no_credit": b("allowNoCredit"),
            "allow_commercial_use": usos,
            "allow_derivatives": b("allowDerivatives"), "allow_different_license": b("allowDifferentLicense"),
            # Aditivo: la matriz comercial ya resuelta (null si Civitai no lo dice). `alguno` es la fila «Any»:
            # admite algún uso comercial.
            "matriz": {"vender_imagenes": ("Image" in usos) if conocido else None,
                       "servicios_de_pago": ("Rent" in usos) if conocido else None,
                       "en_civitai": ("RentCivit" in usos) if conocido else None,
                       "vender_modelo": ("Sell" in usos) if conocido else None,
                       "alguno": bool(set(usos) - {"None"}) if conocido else None,
                       "sin_credito": b("allowNoCredit"), "derivados": b("allowDerivatives"),
                       "licencia_distinta": b("allowDifferentLicense")}}


class _TextoHTML(html.parser.HTMLParser):
    """Texto plano de un HTML hostil: sin etiquetas, scripts ni estilos; los enlaces https van aparte."""
    BLOQUES = {"p", "div", "br", "li", "ul", "ol", "h1", "h2", "h3", "h4", "h5", "h6", "tr", "blockquote", "pre",
               "hr", "table"}
    IGNORAR = {"script", "style", "iframe", "object", "embed", "svg", "math", "template", "noscript"}

    def __init__(self):
        super().__init__(convert_charrefs=True)
        self.partes, self.enlaces, self._ignorar, self._enlace = [], [], 0, None

    def handle_starttag(self, tag, attrs):
        if tag in self.IGNORAR:
            self._ignorar += 1
        elif tag in self.BLOQUES:
            self.partes.append("\n• " if tag == "li" else "\n")
        elif tag == "a":
            href = dict(attrs).get("href") or ""
            self._enlace = {"url": href, "texto": []} if _url_https(href) else None

    def handle_endtag(self, tag):
        if tag in self.IGNORAR:
            self._ignorar = max(0, self._ignorar - 1)
        elif tag in self.BLOQUES and tag != "li":
            self.partes.append("\n")
        elif tag == "a" and self._enlace is not None:
            if len(self.enlaces) < MAX_ENLACES_DESCRIPCION:
                texto = re.sub(r"\s+", " ", "".join(self._enlace["texto"])).strip()
                self.enlaces.append({"texto": texto[:200] or None, "url": self._enlace["url"]})
            self._enlace = None

    def handle_data(self, data):
        if not self._ignorar:
            self.partes.append(data)
            if self._enlace is not None:
                self._enlace["texto"].append(data)


def _url_https(url) -> bool:
    try:
        p = urllib.parse.urlsplit(str(url))
    except ValueError:
        return False
    return p.scheme == "https" and bool(p.hostname) and not p.username and len(str(url)) <= MAX_URL_IMAGEN


def _texto_html(valor) -> tuple[str | None, list[dict]]:
    """Descripción de Civitai como texto plano (párrafos y viñetas) y sus enlaces https."""
    if not isinstance(valor, str) or not valor.strip():
        return None, []
    lector = _TextoHTML()
    try:
        lector.feed(valor[:4 * MAX_DESCRIPCION])
        lector.close()
    except Exception:   # noqa: BLE001
        return None, []
    texto = "".join(lector.partes).replace("<", " ").replace(">", " ")
    texto = "".join(c for c in texto if c in "\n\t" or unicodedata.category(c) not in ("Cc", "Cf"))
    texto = re.sub(r"[ \t]+", " ", texto)
    texto = re.sub(r" *\n *", "\n", texto)
    texto = re.sub(r"\n{3,}", "\n\n", texto).strip()
    return (texto[:MAX_DESCRIPCION] or None), lector.enlaces


# Vista previa de Civitai (aditivo): solo la URL, nunca se descarga la imagen en el backend.
HOSTS_IMAGEN_CV = frozenset({"image.civitai.com", "imagecache.civitai.com"})
MAX_URL_IMAGEN = 1024


def _url_imagen_cv(url, ancho: int | str = 450) -> str | None:
    """https y host de Civitai exactos (sin usuario, sin puerto, sin consulta ni fragmento) o None. El original
    (`/original=true/`) se pide al ancho dado: el propio CDN lo sirve así (450 px ≈ 130 KB, 1280 px ≈ 1 MB, frente a
    ~3 MB del original)."""
    if not isinstance(url, str) or len(url) > MAX_URL_IMAGEN or any(c.isspace() or ord(c) < 32 for c in url):
        return None
    try:
        partes = urllib.parse.urlsplit(url)
        puerto = partes.port
    except ValueError:
        return None
    if (partes.scheme != "https" or partes.hostname not in HOSTS_IMAGEN_CV or puerto is not None
            or partes.netloc != partes.hostname or "@" in partes.netloc or not partes.path.startswith("/")):
        return None
    transformacion = f"width={int(ancho)}" if isinstance(ancho, int) else str(ancho)
    if not re.fullmatch(r"[a-z]+=[a-z0-9]+(?:,[a-z]+=[a-z0-9]+)*", transformacion):
        return None
    ruta = partes.path.replace("/original=true/", f"/{transformacion}/", 1)
    return urllib.parse.urlunsplit(("https", partes.hostname, ruta, "", ""))


MAX_GALERIA_BUSCAR, MAX_GALERIA_FICHA, MAX_VERSIONES, MAX_ARCHIVOS_VERSION = 4, 20, 20, 20
MAX_TEXTO_META = 2000
MARCAS_VETADAS = ("nsfw", "minor", "poi")   # solo sin contenido adulto: adulto, menores, persona real
# nsfwLevel de Civitai: PG 1, PG13 2, R 4, X 8, XXX 16, Blocked 32. Desde R es contenido sexual o de desnudo: con una
# persona real (poi) es la segunda exclusión fija. «Blocked» NO es una regla propia: una muestra Blocked pasa con su
# nsfw_level 32 salvo que sea de menores o de una persona real. Limitación de la fuente: Civitai puede no devolver ni
# servir parte de ese contenido; el backend no lo descarta por su cuenta.
NIVEL_NSFW = 4


def _sha_valido(v) -> str | None:
    """Solo 64 hexadecimales; cualquier otra cosa del productor es null."""
    v = str(v or "").strip().lower()
    return v if RE_SHA.fullmatch(v) else None


def _marcado(v) -> bool:
    """Una marca de veto cuenta con cualquier valor verdadero que pueda mandar el productor."""
    if isinstance(v, str):
        return v.strip().lower() in ("true", "1", "yes", "si", "sí")
    return bool(v) if isinstance(v, (bool, int, float)) else False


def _vetado(*objetos, adultos: bool = True) -> bool:
    """Las dos únicas exclusiones fijas, en cualquier modo, son lo marcado `minor` (menores) y lo que sea a la vez
    poi y nsfw (contenido sexual de una persona real). El contenido adulto se admite por omisión; solo con
    `contenido_adultos=false` explícito queda fuera también lo marcado nsfw o poi."""
    dicts = [o for o in objetos if isinstance(o, dict)]
    if any(_marcado(o.get("minor")) for o in dicts):
        return True
    if not adultos:
        return any(_marcado(o.get(m)) for o in dicts for m in MARCAS_VETADAS)
    poi = any(_marcado(o.get("poi")) for o in dicts)
    nsfw = any(_marcado(o.get("nsfw")) for o in dicts)
    return poi and nsfw


def _texto_meta(v) -> str | None:
    """Texto público de quien subió la imagen: dato no fiable. Sin caracteres de control (salvo salto de línea y
    tabulador) y recortado; nunca se interpreta."""
    if not isinstance(v, str):
        return None
    from .novedades import sin_controles   # También los controles y formatos Unicode (bidi, ancho cero)
    limpio = sin_controles(v).strip()
    return limpio[:MAX_TEXTO_META] or None


def _entero_meta(v) -> int | None:
    if isinstance(v, bool):
        return None
    if isinstance(v, int):
        return v
    if isinstance(v, str) and re.fullmatch(r"-?[0-9]{1,20}", v.strip()):
        return int(v.strip())
    return None


def _numero_meta(v) -> float | None:
    if isinstance(v, bool):
        return None
    if isinstance(v, (int, float)):
        return float(v)
    try:
        return float(v) if isinstance(v, str) and len(v) <= 20 else None
    except ValueError:
        return None


def _meta_cv(meta) -> dict | None:
    """Solo las seis claves públicas de generación; null si la imagen no las trae."""
    if not isinstance(meta, dict):
        return None
    sal = {"prompt": _texto_meta(meta.get("prompt")), "negativo": _texto_meta(meta.get("negativePrompt")),
           "seed": _entero_meta(meta.get("seed")), "sampler": _texto_meta(meta.get("sampler")),
           "pasos": _entero_meta(meta.get("steps")), "cfg": _numero_meta(meta.get("cfgScale"))}
    if sal["sampler"]:
        sal["sampler"] = sal["sampler"][:80]
    if not any(v is not None for v in sal.values()):
        return None
    # Aditivos: planificador, tamaño, modelo, clip skip y recursos usados, tal como los declara Civitai.
    sched = _texto_meta(meta.get("Schedule type") or meta.get("scheduler"))
    tam = re.fullmatch(r"\s*(\d{2,5})\s*[x×]\s*(\d{2,5})\s*", str(meta.get("Size") or ""))
    modelo = _texto_meta(meta.get("Model"))
    recursos = []
    for r in (meta.get("resources") if isinstance(meta.get("resources"), list) else [])[:MAX_RECURSOS_META]:
        if isinstance(r, dict) and _texto_meta(r.get("name")):
            recursos.append({"nombre": _texto_meta(r["name"])[:200],
                             "tipo": (_texto_meta(r.get("type")) or "")[:40] or None,
                             "peso": _numero_meta(r.get("weight")),
                             "hash": r["hash"] if re.fullmatch(r"[0-9a-fA-F]{8,64}", str(r.get("hash") or "")) else None,
                             "version_id": None})
    for r in (meta.get("civitaiResources") if isinstance(meta.get("civitaiResources"), list) else []):
        if len(recursos) >= MAX_RECURSOS_META:
            break
        if isinstance(r, dict) and _entero_meta(r.get("modelVersionId")):
            recursos.append({"nombre": None, "tipo": (_texto_meta(r.get("type")) or "")[:40] or None,
                             "peso": _numero_meta(r.get("weight")), "hash": None,
                             "version_id": str(_entero_meta(r["modelVersionId"]))})
    sal.update({"scheduler": sched[:80] if sched else None,
                "tamano": {"ancho": int(tam.group(1)), "alto": int(tam.group(2))} if tam else None,
                "modelo": modelo[:200] if modelo else None,
                "clip_skip": _entero_meta(meta.get("clipSkip", meta.get("Clip skip"))),
                "recursos": recursos})
    return sal


def _galeria_cv(version: dict, modelo: dict | None = None, limite: int = MAX_GALERIA_FICHA,
                adultos: bool = True) -> list[dict]:
    """Muestras de la versión con URL de Civitai validada (https, hosts de Civitai); el backend nunca las descarga.
    - Siempre fuera: `minor` y, si el modelo o la imagen son de una persona real (poi), lo sexual: nivel R o más, la
      marca nsfw o un nivel sin declarar (no se sabe: falla cerrado). PG y PG13 de una persona real pasan.
    - Por omisión, cualquier otro nivel, también «Blocked»; cada muestra lleva su `nsfw_level` real (null si no lo
      declara).
    - Solo con `contenido_adultos=false` explícito: solo `nsfwLevel` 1 (PG) y nada de poi.
    Vídeos (tipo video): `miniatura`/`grande` son un fotograma (`anim=false`) y `video` es la vista previa en vídeo."""
    if not isinstance(version, dict) or _vetado(modelo, version, adultos=adultos):
        return []
    poi_modelo = any(isinstance(o, dict) and _marcado(o.get("poi")) for o in (modelo, version))
    sal = []
    for im in version.get("images") or []:
        if len(sal) >= limite:
            break
        if not isinstance(im, dict) or im.get("type", "image") not in ("image", "video"):
            continue
        if _marcado(im.get("minor")):
            continue
        nivel = im.get("nsfwLevel")
        nivel = nivel if isinstance(nivel, int) and not isinstance(nivel, bool) else None
        poi = poi_modelo or _marcado(im.get("poi"))
        if poi and (not adultos or nivel is None or nivel >= NIVEL_NSFW or _marcado(im.get("nsfw"))):
            continue
        if not adultos and nivel != 1:
            continue
        es_video = im.get("type") == "video"
        url = im.get("url")
        if es_video:
            miniatura = _url_imagen_cv(url, "anim=false,width=450")
            grande = _url_imagen_cv(url, "anim=false,width=1280")
            video = _url_imagen_cv(url, "transcode=true,width=450")
        else:
            miniatura, grande, video = _url_imagen_cv(url, 450), _url_imagen_cv(url, 1280), None
        # 768 para el visor en pantallas pequeñas (`grande` sigue siendo 1280).
        media = _url_imagen_cv(url, "anim=false,width=768" if es_video else 768)
        if not miniatura:
            continue
        ancho, alto = im.get("width"), im.get("height")
        sal.append({"miniatura": miniatura, "grande": grande, "video": video,
                    "ancho": ancho if isinstance(ancho, int) and not isinstance(ancho, bool) else None,
                    "alto": alto if isinstance(alto, int) and not isinstance(alto, bool) else None,
                    "nsfw_level": nivel, "tipo": "video" if es_video else "imagen", "meta": _meta_cv(im.get("meta")),
                    "media": media,
                    # `meta` solo llega en la ficha de la versión; en la del modelo, `tiene_meta` dice si la hay.
                    "tiene_meta": bool(im.get("meta")) or (im.get("hasMeta") is True)})
    return sal


def _imagen_previa_cv(version: dict, modelo: dict | None = None, adultos: bool = True) -> str | None:
    """Alias de `galeria[0].miniatura`."""
    g = _galeria_cv(version, modelo, 1, adultos)
    return g[0]["miniatura"] if g else None


def _indice_civitai() -> dict:
    """Lo instalado de Civitai según los sidecars de la descarga: {"versiones": {id}, "sha256": {hash}}."""
    try:
        from . import indice_instalados   # Caché persistente; nunca recorre la biblioteca en la consulta
        sc = indice_instalados.leer()
    except Exception:   # noqa: BLE001
        sc = []
    return {"versiones": {int(s["version_id"]) for s in sc if isinstance(s.get("version_id"), int)},
            "sha256": {str(s.get("sha256") or "").lower() for s in sc if s.get("sha256")}}


_INDICE = {"datos": None, "tengo": None}


def _instalado_cv(version_id=None, sha=None) -> bool:
    """Insignia INSTALADO: por version_id o por el SHA-256 del archivo (índice de esta consulta)."""
    if _INDICE["datos"] is None:
        _INDICE["datos"] = _indice_civitai()
    i = _INDICE["datos"]
    try:
        por_version = version_id is not None and int(version_id) in i["versiones"]
    except (TypeError, ValueError):
        por_version = False
    return bool(por_version or (sha and str(sha).lower() in i["sha256"]))


def _archivo_version_cv(f: dict) -> dict:
    md = f.get("metadata") if isinstance(f.get("metadata"), dict) else {}
    sha = str((f.get("hashes") or {}).get("SHA256") or "").lower()
    from . import artefactos
    return {"id": str(f["id"]) if f.get("id") is not None else None, "nombre": f.get("name") or "",
            "rol": artefactos.clasificar_archivo(nombre=f.get("name") or "")["rol"],
            "instalado": _instalado_cv(sha=sha if RE_SHA.fullmatch(sha) else None),
            "formato": _fmt(md.get("format")) or None,
            "fp": md.get("fp") if isinstance(md.get("fp"), str) else None,
            "tamano": md.get("size") if isinstance(md.get("size"), str) else None,
            "bytes": round((f.get("sizeKB") or 0) * 1024) or None,
            "sha256": sha if RE_SHA.fullmatch(sha) else None,
            "pickle_scan": f.get("pickleScanResult"), "virus_scan": f.get("virusScanResult"),
            "principal": bool(f.get("primary"))}


def _acceso_anticipado(v: dict) -> tuple[bool | None, str | None]:
    """Si la versión está en acceso anticipado y hasta cuándo (null si Civitai no lo dice)."""
    disp = v.get("availability")
    hasta = next((v[k] for k in ("earlyAccessEndsAt", "earlyAccessDeadline")
                  if isinstance(v.get(k), str) and len(v[k]) <= 40), None)
    if disp is None and hasta is None:
        return None, None
    return (disp == "EarlyAccess" or hasta is not None), hasta


def _versiones_cv(versiones, adultos: bool = True, *, modelo: dict | None = None, galerias: bool = False) -> list[dict]:
    """Versiones del modelo. En la ficha (`galerias`), cada una con sus muestras, para que cambiar de versión
    cambie la galería sin otra petición (su receta, en la ficha de esa versión)."""
    sal = []
    for v in (versiones or [])[:MAX_VERSIONES]:
        if not isinstance(v, dict) or _vetado(v, adultos=adultos):
            continue
        palabras = [w for w in (v.get("trainedWords") or []) if isinstance(w, str)]
        archivos = [_archivo_version_cv(f) for f in (v.get("files") or [])[:MAX_ARCHIVOS_VERSION] if isinstance(f, dict)]
        anticipado, hasta = _acceso_anticipado(v)
        descripcion, enlaces = _texto_html(v.get("description")) if galerias else (None, [])
        sal.append({"id": str(v["id"]) if v.get("id") is not None else None, "nombre": v.get("name"),
                    "instalado": _instalado_cv(version_id=v.get("id")) or any(a["instalado"] for a in archivos),
                    "base_model": v.get("baseModel"), "publicada": v.get("publishedAt") or v.get("createdAt"),
                    "palabras_entrenadas": [_texto_meta(w)[:200] for w in palabras[:50] if _texto_meta(w)],
                    "archivos": archivos,
                    "availability": v.get("availability") if isinstance(v.get("availability"), str) else None,
                    "acceso_anticipado": anticipado, "acceso_anticipado_hasta": hasta,
                    "galeria": _galeria_cv(v, modelo, MAX_GALERIA_VERSION, adultos) if galerias else [],
                    "descripcion": descripcion, "descripcion_enlaces": enlaces})
    return sal


def _insignias_cv(it: dict) -> None:
    """«Actualización» = hay una versión instalada, pero no la más reciente (Civitai las da de la más nueva a la
    más antigua); «Acceso anticipado» = alguna versión lo está."""
    vs = it.get("versiones") or []
    it["actualizacion_disponible"] = bool(vs) and not vs[0]["instalado"] and any(x["instalado"] for x in vs[1:])
    marcas = [x["acceso_anticipado"] for x in vs if x["acceso_anticipado"] is not None]
    it["acceso_anticipado"] = any(marcas) if marcas else (True if it.get("availability") == "EarlyAccess" else None)


def _estadisticas_cv(stats) -> dict | None:
    """Lo que da la API. `favoritos` y `valoracion` ya no vienen en ella: null, sin inventar cifras."""
    if not isinstance(stats, dict):
        return None
    n = lambda k: stats.get(k) if isinstance(stats.get(k), int) and not isinstance(stats.get(k), bool) else None
    return {"descargas": n("downloadCount"), "me_gusta": n("thumbsUpCount"), "no_me_gusta": n("thumbsDownCount"),
            "comentarios": n("commentCount"), "propinas": n("tippedAmountCount"), "favoritos": None,
            "valoracion": None}


def _creador_cv(c) -> dict | None:
    if not isinstance(c, dict):
        return None
    nombre = c.get("username") if isinstance(c.get("username"), str) else None
    return {"nombre": _texto_meta(nombre)[:100] if _texto_meta(nombre) else None,
            "avatar": _url_imagen_cv(c.get("image"), 96)}


# Taxonomía común: texto, codigo, imagen, video, audio_voz, musica, embeddings, multimodal, otro.
_BASES_VIDEO = ("ltxv", "mochi", "svd", "sora", "veo", "kling", "cogvideox")


def _modalidad_cv(tipo, bases) -> tuple[str, str]:
    """Tabla fija por tipo y modelo base de Civitai; devuelve (modalidad, pista usada)."""
    tipo = str(tipo or "")
    bases = [str(b) for b in (bases or []) if b]
    pista = f"civitai:type={tipo or '?'}" + (f",baseModel={bases[0]}" if bases else "")
    if tipo == "LLM":
        return "texto", pista
    if tipo == "VisionLanguage":
        return "multimodal", pista
    for b in (x.lower() for x in bases):
        if "music" in b or b.startswith("ace audio"):
            return "musica", pista
        if "audio" in b:
            return "audio_voz", pista
        if "3d" in b:
            return "3d", pista
        if ("video" in b and "image" not in b) or b.startswith(_BASES_VIDEO) or b == "minimax h3":
            return "video", pista
    if tipo == "MotionModule":
        return "video", pista
    if tipo in ("Workflows", "ComfyWorkflows", "Wildcards", "Other", ""):
        return "otro", pista
    return "imagen", pista


def _cv_lista(m: dict, adultos: bool = True) -> dict:
    it = _item()
    versiones = [v for v in (m.get("modelVersions") or []) if isinstance(v, dict)]
    primera = versiones[0] if versiones else {}
    archivos = [f for f in (primera.get("files") or []) if isinstance(f, dict)]
    nombres = [(f.get("metadata") or {}).get("format", "") for f in archivos]
    it.update({"id": str(m.get("id")), "nombre": m.get("name"),
               "revision": str(primera["id"]) if primera.get("id") else None, "tipo": m.get("type"),
               # E2E: una vez cada base, en el orden de sus versiones (antes, «SDXL 1.0» repetido por versión).
               "formatos": _formatos([], nombres), "base_models": list(dict.fromkeys(v["baseModel"] for v in versiones
                                                                                    if v.get("baseModel"))),
               "nsfw": bool(m.get("nsfw")), "availability": m.get("availability"),
               "descargas": (m.get("stats") or {}).get("downloadCount"), "tags": list(m.get("tags") or []),
               "actualizado": m.get("lastVersionAt") or m.get("updatedAt"),
               "permisos_civitai": _permisos(m), "gated": False})
    bases = [v["baseModel"] for v in versiones if v.get("baseModel")]
    modalidad, pista = _modalidad_cv(m.get("type"), bases)
    it.update({"galeria": _galeria_cv(primera, m, MAX_GALERIA_BUSCAR, adultos),
               "versiones": _versiones_cv(versiones, adultos),
               "estadisticas": _estadisticas_cv(m.get("stats")), "creador": _creador_cv(m.get("creator")),
               "modalidad": modalidad, "modalidad_fuente": pista})
    it["imagen_previa"] = it["galeria"][0]["miniatura"] if it["galeria"] else None
    it["instalado"] = any(x["instalado"] for x in it["versiones"])
    _insignias_cv(it)
    return it


def _cv_version(v: dict, modelo: dict | None = None, *, archivos: bool = True, adultos: bool = True) -> dict:
    it = _item()
    m = v.get("model") or modelo or {}
    nombres = [f.get("name") or "" for f in (v.get("files") or []) if isinstance(f, dict)]
    it.update({"id": str(m.get("id") or v.get("modelId") or v.get("id")),
               "nombre": m.get("name") or v.get("name"),
               "revision": str(v["id"]) if v.get("id") else None, "tipo": m.get("type"),
               "base_models": [v["baseModel"]] if v.get("baseModel") else [],
               "availability": v.get("availability"), "nsfw": bool(m.get("nsfw", v.get("nsfw", False))),
               "actualizado": v.get("publishedAt") or v.get("lastVersionAt"),
               # Los permisos vienen en el modelo completo; `version.model` de la API no los trae y la ficha los
               # daba siempre null.
               "permisos_civitai": _permisos(modelo if isinstance(modelo, dict) and modelo else m), "gated": False,
               "cuantizaciones": _cuants(nombres),
               "formatos": _formatos(nombres, [])})
    modelo = modelo if isinstance(modelo, dict) else {}
    versiones = modelo.get("modelVersions") if isinstance(modelo.get("modelVersions"), list) else [v]
    modalidad, pista = _modalidad_cv(m.get("type"), [v.get("baseModel")] if v.get("baseModel") else [])
    it.update({"galeria": _galeria_cv(v, m, MAX_GALERIA_FICHA, adultos),
               "versiones": _versiones_cv(versiones, adultos, modelo=m, galerias=True),
               "estadisticas": _estadisticas_cv(modelo.get("stats") or v.get("stats")),
               "creador": _creador_cv(modelo.get("creator")), "modalidad": modalidad, "modalidad_fuente": pista})
    it["imagen_previa"] = it["galeria"][0]["miniatura"] if it["galeria"] else None
    if archivos:
        for f in v.get("files") or []:
            if not isinstance(f, dict):
                continue
            a, formato = _archivo(), _fmt((f.get("metadata") or {}).get("format"))
            a.update({"id": str(f["id"]) if f.get("id") is not None else None, "nombre": f.get("name") or "",
                      "ruta": f.get("name"), "formato": formato or None,
                      "bytes": round((f.get("sizeKB") or 0) * 1024) or None,
                      "sha256": _sha_valido((f.get("hashes") or {}).get("SHA256")),
                      "pickle_scan": f.get("pickleScanResult"), "virus_scan": f.get("virusScanResult"),
                      "principal": bool(f.get("primary"))})
            from . import artefactos
            a["rol"] = artefactos.clasificar_archivo(nombre=a["nombre"])["rol"]
            a["instalado"] = _instalado_cv(sha=a["sha256"])
            it["archivos"].append(a)
        it["metadatos_completos"] = bool(it["archivos"])
    it["instalado"] = (_instalado_cv(version_id=v.get("id")) or any(x["instalado"] for x in it["versiones"])
                       or any(a.get("instalado") for a in it["archivos"]))
    _insignias_cv(it)
    it["descripcion"], it["descripcion_enlaces"] = _texto_html(modelo.get("description") or m.get("description"))
    return it


def _filtra_local(it: dict, p: dict) -> bool:
    """Filtra sobre la página; si el metadato exigido falta, conserva el ítem como desconocido."""
    fh, fc = p["fh"], p["fc"]

    def ausente(valor):
        if valor is None or valor == []:
            it["metadatos_completos"] = False
            return True
        return False

    formatos = {_fmt(x) for x in fh.get("formatos") or []} | {_fmt(x) for x in fc.get("formatos") or []}
    if formatos:
        if ausente(it["formatos"]): pass
        elif not formatos & set(it["formatos"]): return False
    if fh.get("filter"):
        if ausente(it["tags"]): pass
        elif not set(fh["filter"]) & set(it["tags"]): return False
    if fh.get("idiomas"):
        if ausente(it["tags"]): pass
        elif not set(fh["idiomas"]) <= set(it["tags"]): return False
    if fh.get("cuantizacion"):
        if ausente(it["cuantizaciones"]): pass
        elif not any(fh["cuantizacion"].lower() in c.lower() for c in it["cuantizaciones"]): return False
    b = it["bytes_total"]
    for clave in ("bytes_minimos", "bytes_maximos"):
        valor = fh.get(clave, fc.get(clave))
        if valor is None: continue
        if ausente(b): continue
        if clave == "bytes_minimos" and b < valor: return False
        if clave == "bytes_maximos" and b > valor: return False
    if fh.get("licencia"):
        if ausente(it.get("licencia_hf")): pass
        elif it["licencia_hf"].lower() != fh["licencia"].lower(): return False
    if fh.get("gated") is not None:
        if ausente(it.get("gated")): pass
        elif bool(it["gated"]) is not fh["gated"]: return False
    if fh.get("cabe_ahora") is not None or fc.get("cabe_ahora") is not None:
        esperado = fh.get("cabe_ahora", fc.get("cabe_ahora"))
        if ausente(it["cabe_ahora"]): pass
        elif it["cabe_ahora"] is not esperado: return False
    if fc.get("types"):
        if ausente(it.get("tipo")): pass
        elif it["tipo"] not in fc["types"]: return False
    if fc.get("modalidades"):
        # Misma tabla `type`+`baseModel` que publica `modalidad`; lo que no se
        # pueda clasificar se conserva como desconocido.
        if ausente(it.get("modalidad")): pass
        elif it["modalidad"] not in fc["modalidades"]: return False
    if fc.get("base_models"):
        if ausente(it["base_models"]): pass
        elif not set(fc["base_models"]) & set(it["base_models"]): return False
    permisos = it.get("permisos_civitai") or {}
    for campo in ("allow_no_credit", "allow_derivatives", "allow_different_license"):
        if fc.get(campo) is None: continue
        if ausente(permisos.get(campo)): continue
        if permisos[campo] is not fc[campo]: return False
    if fc.get("allow_commercial_use"):
        if ausente(permisos.get("allow_commercial_use")): pass
        elif not set(fc["allow_commercial_use"]) & set(permisos["allow_commercial_use"]): return False
    return True


def explorar(datos: dict, *, api: dict | None = None, ahora=None, reloj=None, dormir=None, opener=None) -> dict:
    """Contrato `explorar`. Nunca lanza: errores tipados, sin tokens ni URL prefirmadas en la
    salida."""
    _INDICE.update(datos=None, tengo=None)   # el índice de lo instalado se lee de nuevo en cada consulta
    salida = {"version_contrato": VERSION, "proveedor": None, "operacion": None,
              "capturado": (ahora or _iso)(),
              "red": {"usa": True, "proveedores": [], "peticiones_estimadas": None, "coste_conocido": None},
              "lee_llavero": False, "estado": "error", "items": [], "enums": None,
              "siguiente_cursor": None, "retry_after_s": None, "error": None}
    token = None
    try:
        p = validar(datos)
    except Exception as e:
        salida["error"] = _error(e, None)[1]
        return salida
    plazo = _Plazo(reloj=reloj)
    plazo.dormir = dormir or time.sleep
    plazo.opener = opener
    get = _Llamadas(api, plazo)
    proveedor, operacion, fh, fc = p["proveedor"], p["operacion"], p["fh"], p["fc"]
    salida.update({"proveedor": proveedor, "operacion": operacion,
                   "red": {"usa": True, "proveedores": [proveedor],
                           # ficha HF: info + README + config + árbol + derivados + avatar (hasta 2);
                           # ficha Civitai: versión + modelo.
                           # El árbol con commits pide una página más si el repo pasa de 50 entradas.
                           "peticiones_estimadas": {"buscar": 1, "ficha": 8 if proveedor == "hf" else 2,
                                                    "archivos": 1, "enums": 1, "por_hash": 1,
                                                    "encaje": 3 * len(p["ref"]["repos"])}[operacion],
                           "coste_conocido": None}})
    try:
        salida["lee_llavero"] = operacion in ("buscar", "ficha", "archivos", "encaje")
        if salida["lee_llavero"]:
            token = _llamar(get, "token", plazo, proveedor)
        if operacion == "buscar":
            if proveedor == "hf":
                # Un repo id se resuelve contra su ficha (identidad exacta) y no pasa
                # por la búsqueda difusa. Si no existe, no hay resultados: nunca
                # parecidos ni tendencias disfrazados de respuesta.
                exacto = bool(p["consulta"]) and not p.get("cursor_crudo") \
                    and RE_REPO_ID.fullmatch(p["consulta"]) is not None
                if exacto:
                    filas = _llamar(get, "exacto_hf", plazo, p["consulta"], token) or []
                    cursor = None
                else:
                    params = {"filter": (fh.get("filter") or [""])[0], "filters": fh.get("filter") or [],
                              "pipeline_tag": fh.get("pipeline_tag") or None, "author": fh.get("author"),
                              "search": p["consulta"], "num_parameters": fh.get("num_parameters"),
                              "gated": fh.get("gated"), "sort": fh.get("sort", "trendingScore"), "direction": -1,
                              "limit": p["limite"], "cursor": p.get("cursor_crudo"),
                              "libreria": fh.get("libreria"), "apps": list(fh.get("apps") or []),
                              "idiomas": list(fh.get("idiomas") or [])}
                    filas, cursor = _llamar(get, "listar_hf", plazo, params, token)
                salida["items"], consultas_base = _hf_listado_con_bases(filas, get, plazo, token)
                salida["red"]["peticiones_estimadas"] += consultas_base
            else:
                bases_pedidas, tipos_pedidos = fc.get("base_models") or [], fc.get("types") or []
                if fc.get("vigentes"):
                    enums = _llamar(get, "enums_cv", plazo) or {}
                    salida["red"]["peticiones_estimadas"] += 1
                    bases_pedidas = bases_pedidas or bases_vigentes(enums.get("base_models") or [])
                    tipos_pedidos = tipos_pedidos or [t for t in encaje.TIPOS_CIVITAI if t in (enums.get("tipos") or [])]
                elif fc.get("types") or fc.get("base_models"):
                    enums = _llamar(get, "enums_cv", plazo)
                    tipos = enums.get("tipos") if isinstance(enums, dict) else None
                    bases = enums.get("base_models") if isinstance(enums, dict) else None
                    if isinstance(tipos, list) and any(t not in tipos for t in fc.get("types") or []):
                        raise EntradaInvalida("tipo de Civitai desconocido en /enums")
                    if isinstance(bases, list) and any(b not in bases for b in fc.get("base_models") or []):
                        raise EntradaInvalida("base model de Civitai desconocido en /enums")
                    salida["red"]["peticiones_estimadas"] += 1
                params = {"limite": p["limite"], "nsfw": "true" if p["adultos"] else "false", "query": p["consulta"],
                          "cursor": p.get("cursor_crudo") or "", "types": tipos_pedidos,
                          "baseModels": bases_pedidas, "tag": fc.get("tag"),
                          "username": fc.get("username"), "sort": fc.get("sort", "Most Downloaded"),
                          "period": fc.get("period", "AllTime"), "checkpointType": fc.get("checkpoint_type"),
                          "supportsGeneration": fc.get("supports_generation")}
                filas, cursor = _llamar(get, "listar_cv", plazo, params, token)
                # Un modelo marcado nsfw, minor o poi no sale, ni marcado ni sin galería.
                ad = p["adultos"]
                salida["items"] = [i for i in (_fila_cv(m, ad, get, bases_pedidas) for m in filas) if i]
            plazo.resto()   # comprueba el plazo también entre la página y su filtrado
            salida["siguiente_cursor"] = _firma_cursor(cursor, p)
            salida["items"] = [i for i in salida["items"] if _filtra_local(i, p)]
            if proveedor == "hf":
                _encajes_ya_sabidos(salida["items"], get)
        elif operacion == "encaje":
            salida["items"] = _encajes_hf(p["ref"]["repos"], get, plazo, token,
                                          sin_versiones=p["ref"]["sin_versiones"])
        elif operacion in ("ficha", "archivos") and proveedor == "hf":
            info = _llamar(get, "info_hf", plazo, p["ref"]["repo"], p["ref"].get("revision"), token)
            if operacion == "ficha" and info.get("pipeline_tag") not in hf_tareas.TAREAS_HF \
                    and hf_tareas.modelos_base(info):
                salida["red"]["peticiones_estimadas"] += 1
                _heredar_tarea(info, lambda repo: _llamar(get, "info_hf", plazo, repo, None, token))
            card = None
            if operacion == "ficha":
                with contextlib.suppress(RespuestaCortada):   # sin su texto, la ficha sigue diciendo si cabe y qué baja
                    card = _llamar(get, "leer_hf", plazo, info["repo"], info["sha"], "README.md", token)
            if operacion == "ficha":
                _completar_config(info, get, plazo, token)
            salida["items"] = [_hf_info(info, card=card, get=get)]
            if operacion == "ficha":
                _opcionales_ficha_hf(salida["items"][0], info, get, plazo, token)
        elif operacion == "enums":
            enums = _llamar(get, "enums_cv", plazo) or {}
            salida["enums"] = {"tipos": list(enums.get("tipos") or enums.get("ModelType") or []),
                               "base_models": list(enums.get("base_models") or enums.get("BaseModel") or [])}
        elif operacion == "por_hash":
            v = _llamar(get, "por_hash_cv", plazo, p["ref"]["sha256"], token)
            salida["items"] = [] if _vetado(v, (v or {}).get("model"), adultos=p["adultos"]) else [
                _con_encaje_cv(_cv_version(v, adultos=p["adultos"]), v, get)]
        elif operacion == "ficha" and proveedor == "civitai":
            v = _llamar(get, "version_cv", plazo, p["ref"]["version_id"], token)
            m = _llamar(get, "modelo_cv", plazo, p["ref"]["modelo_id"], token) if p["ref"].get("modelo_id") else None
            salida["items"] = [] if _vetado(v, m, (v or {}).get("model"), adultos=p["adultos"]) else [
                _con_encaje_cv(_cv_version(v, m, adultos=p["adultos"]), v, get)]
        elif operacion == "archivos" and proveedor == "civitai":
            v = _llamar(get, "version_cv", plazo, p["ref"]["version_id"], token)
            salida["items"] = [] if _vetado(v, (v or {}).get("model"), adultos=p["adultos"]) else [
                _con_encaje_cv(_cv_version(v, adultos=p["adultos"]), v, get)]
        salida["estado"] = "sin_resultados" if not salida["items"] and operacion != "enums" else "ok"
    except Exception as e:
        salida["estado"], salida["error"] = _error(e, token)
        salida["retry_after_s"] = getattr(e, "retry_after_s", None)
        salida["items"], salida["enums"], salida["siguiente_cursor"] = [], None, None
    return salida
# fmt: on
