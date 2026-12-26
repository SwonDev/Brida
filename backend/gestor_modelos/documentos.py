"""Documentos: chat con documentos locales (RAG local).

Ingesta de PDF (texto, best-effort vía pypdfium2 con fallback lineal), Markdown, TXT y
código (DOCX por stdlib, best-effort), troceado por párrafos de 800–1200 caracteres con
solapamiento, embeddings con la API local compatible con OpenAI (`GESTOR_EMBEDDINGS_URL`,
por defecto `http://127.0.0.1:8737`, modelo `embeddinggemma-2`, tarea `document`/`query`,
`dimensions=256`) y un índice privado por colección dentro del estado del gestor
(`rutas.estado("documentos")`).

Seguridad: solo loopback (el servicio se valida antes de llamarlo). El contenido de los
documentos solo vive en el índice privado por colección (carpeta 0700, `indice.json` 0600,
JSON compacto sin indent); los trabajos y los registros nunca llevan contenido — solo
rutas, conteos y errores por archivo. Los trabajos siguen el patrón de `trabajos.py`
(registrar → iniciar → actualizar → leer): producción lanza un hijo controlado
`python -m gestor_modelos.documentos`; las pruebas inyectan un `ejecutar` en proceso.

Limitaciones:
- pypdfium2 es opcional (import guardado). Si no está disponible o el PDF no carga por
  cualquier motivo, el extractor por fallback extrae el texto de streams sin descifrar
  fuentes: texto parcial, sin páginas rastreadas, sin garantías para PDFs escaneados o
  cifrados. No se promete paridad con el PDF original.
- Los tamaños de archivo se acotan (`MAX_ARCHIVO`) y el descomprimido tiene un tope
  (`MAX_DESCOMPRIMIDO`) para no explotar ante zip-bombs; los archivos que lo superan se
  registran como error por archivo sin procesar.

Ingesta de URL: una colección puede crearse desde direcciones http/https además de rutas locales. La descarga es manual (sin redirecciones automáticas del cliente), solo http/https, con tope de bytes (`MAX_URL_BYTES`), de texto extraído (`MAX_TEXTO_URL`) y un tope de tiempo total para la descarga completa (`MAX_URL_SEGUNDOS_TOTAL`), además del de cada operación de red (`TIMEOUT_URL_S`). La resolución DNS tiene su plazo (`TIMEOUT_DNS_S`) dentro de ese tope total. Cada salto de
redirección se resuelve una sola vez, se valida contra redes privadas, loopback, enlace-local y reservadas, y se conecta a la IP ya validada fijando `Host` y SNI al nombre real: una segunda respuesta del resolvedor (rebinding DNS) no puede desviar la conexión. El destino inicial también se valida, salvo en el almacén aislado de pruebas. HTML se convierte a texto limpio con `html.parser` (se descartan script, style, nav, aside, form y pie). El origen de cada fuente (URL, título y
momento de descarga) queda en el índice, y cada fragmento lleva `url` para que las citas abran la página.

Carpetas observadas: una colección puede declarar `vigilancia` (`{activa, intervalo_s}`) al crearse. `pasada_vigilancia` barre sus raíces sin bloquearse en montajes caídos (sonda `almacenamiento_config.estado_ruta`), diferencia altas, cambios y bajas contra el índice y reutiliza el trabajo `indexar_documentos` para reindexar solo lo cambiado, conservando el índice de las raíces que faltan o no responden. Una colección sin `vigilancia` se comporta exactamente igual que antes.
"""
from __future__ import annotations

import hashlib
import html.parser
import http.client
import ipaddress
import json
import os
import re
import shutil
import socket
import ssl
import stat
import subprocess
import sys
import threading
import time
import urllib.parse
import uuid
import xml.etree.ElementTree as ET
import zipfile
import zlib

from . import almacenamiento_config as _almac
from . import busqueda_semantica as _busq
from . import cantidades
from . import idioma, trabajos, rutas, util
from .artefactos_busqueda import es_secreto

try:  # pypdfium2 opcional: si falta, el fallback extrae texto
    import pypdfium2 as _pdfium
except Exception:  # noqa: BLE001
    _pdfium = None

VERSION_CONTRATO = 1
TIPO_TRABAJO = "indexar_documentos"
MAX_STDIN = 32 * 1024
MAX_RUTAS = 50
MAX_URLS = 10
MAX_URL_LARGO = 2048
MAX_URL_BYTES = 5 * 1024 * 1024
MAX_TEXTO_URL = 256 * 1024
MAX_URL_REDIRECCIONES = 5
TIMEOUT_URL_S = 10.0
MAX_URL_SEGUNDOS_TOTAL = 20.0
TIMEOUT_DNS_S = 5.0
AGENTE_URL = "Brida/1 Documentos"
_ESQUEMAS_URL = {"http", "https"}
_REDIRECCIONES_URL = {301, 302, 303, 307, 308}
_TIPOS_URL = {
    "text/html": "html",
    "application/xhtml+xml": "html",
    "text/plain": "texto",
    "text/markdown": "texto",
    "application/x-markdown": "texto",
}
_DOMINIOS_LOCALES = (".local", ".localhost", ".internal", ".lan", ".home.arpa")
MAX_ARCHIVO = 8 * 1024 * 1024
MAX_TOTAL_BYTES = 64 * 1024 * 1024
MAX_ARCHIVOS = 200
MAX_DESCOMPRIMIDO = 32 * 1024 * 1024
MAX_STREAM_BYTES = 8 * 1024 * 1024
TROZO_ZLIB = 16 * 1024
_ABRE_STREAM = re.compile(rb"stream\r?\n")
_ES_IMAGEN = re.compile(rb"/Subtype\s*/Image\b")
MAX_DICCIONARIO = 4096   # lo que se mira delante de un stream para saber qué es
MAX_PROFUNDIDAD = 64
MAX_NOMBRE = 100
MAX_CONSULTA = 500
MAX_K = 20
MAX_ROOT = 1024
VIGILANCIA_INTERVALO_DEFECTO = 300
VIGILANCIA_INTERVALO_MINIMO = 60
TIMEOUT_S = 5.0
TROZO_MAX = 1200
SOLAPE = 150
MIN_TROZO = 800
UMBRAL_MINIMO = 0.25
DIMENSIONES = 256
URL_DEFAULT = "http://127.0.0.1:8737"
URL_MISTRAL_DEFAULT = "http://127.0.0.1:8829"
MODELO_DEFECTO = "embeddinggemma-2"
MODELO_MISTRAL = "mistral-multimodal-embed-1b"
DIMENSIONES_POR_MODELO = {
    MODELO_DEFECTO: 256,
    MODELO_MISTRAL: 1024,
}
MODELO_DOCUMENTO = "embeddinggemma-2:document"
MODELO_CONSULTA = "embeddinggemma-2:query"

_EXTENSIONES_MARCADO = {".md", ".markdown"}
_EXTENSIONES_TEXTO = {".txt", ".text", ".log", ".rst"}
_EXTENSIONES_CODIGO = {
    ".py", ".pyw", ".js", ".mjs", ".cjs", ".ts", ".tsx", ".jsx", ".vue", ".svelte",
    ".swift", ".m", ".mm", ".java", ".kt", ".kts", ".go", ".rs", ".c", ".cc", ".cpp",
    ".cxx", ".h", ".hpp", ".hxx", ".cs", ".rb", ".pl", ".sh", ".zsh", ".bash", ".ps1",
    ".yaml", ".yml", ".json", ".toml", ".ini", ".cfg", ".conf", ".xml", ".html",
    ".htm", ".css", ".scss", ".sql", ".csv", ".gitignore", ".editorconfig",
    ".lua", ".scala", ".clj", ".hs", ".erl", ".ex", ".exs",
}
# Donde se guardan claves; en un escrito, «secreto» en el nombre no dice nada.
_EXTENSIONES_CONFIGURACION = {".json", ".yaml", ".yml", ".toml", ".ini", ".cfg", ".conf", ".xml", ".csv"}
_EXTENSIONES_SOPORTADO = _EXTENSIONES_MARCADO | _EXTENSIONES_TEXTO | _EXTENSIONES_CODIGO | {".pdf", ".docx"}


class _ExtraccionError(Exception):
    def __init__(self, codigo: str, mensaje: str):
        super().__init__(mensaje)
        self.codigo = codigo
        self.mensaje = mensaje


# ─────────────────────────── Utilidades ───────────────────────────

def _nuevo_id() -> str:
    return uuid.uuid4().hex[:8]


def _dir_colecciones() -> str:
    return rutas.estado("documentos")


def _dir_coleccion(coleccion_id: str) -> str:
    if not re.fullmatch(r"[A-Za-z0-9_-]{1,64}", str(coleccion_id or "")):
        raise ValueError("identificador de colección inválido")
    return os.path.join(_dir_colecciones(), coleccion_id)


def _ruta_indice(coleccion_id: str) -> str:
    return os.path.join(_dir_coleccion(coleccion_id), "indice.json")


def _normalizar_modelo_embed(modelo_embed: str | None) -> str:
    if not modelo_embed or not str(modelo_embed).strip():
        return MODELO_DEFECTO
    clave = str(modelo_embed).strip().lower()
    if clave in ("mistral", "mistral-embed", "mistral-multimodal-embed", MODELO_MISTRAL):
        return MODELO_MISTRAL
    if clave in ("egemma", "embeddinggemma", MODELO_DEFECTO):
        return MODELO_DEFECTO
    return clave


def _disponible(modelo: str) -> bool:
    """¿Este Mac tiene `modelo`, o ya hay quien lo sirva en la dirección declarada o en la de siempre?"""
    from . import embeddings_servicio, pesos_presentes, procesos
    if modelo == MODELO_MISTRAL:
        return bool(os.environ.get("GESTOR_MISTRAL_EMBED_URL")) or embeddings_servicio.instalado()
    return (modelo != MODELO_DEFECTO or bool(os.environ.get("GESTOR_EMBEDDINGS_URL")) or pesos_presentes.servicio_listo("egemma")
            or bool(procesos.oyentes(urllib.parse.urlsplit(URL_DEFAULT).port)))


def _modelo_por_omision() -> str:
    """Una colección nueva usa EmbeddingGemma si este Mac lo tiene y, si no, el modelo que instala la puesta en marcha."""
    return MODELO_MISTRAL if not _disponible(MODELO_DEFECTO) and _disponible(MODELO_MISTRAL) else MODELO_DEFECTO


def _modelo_de(idx: dict) -> str:
    """El modelo con el que se busca en la colección. Si aún no tiene nada indexado y el suyo no está en este Mac, pasa al
    que sí está: si no, no se podría indexar nunca."""
    modelo = _normalizar_modelo_embed(idx.get("modelo_embed"))
    otro = modelo if idx.get("fragmentos") or _disponible(modelo) else _modelo_por_omision()
    return otro if _disponible(otro) else modelo


def _quedo_sin_servicio(registro: dict) -> bool:
    """Lo que no se indexó porque el servicio no respondía no está al día, aunque el archivo no haya cambiado."""
    return (registro.get("error") or {}).get("codigo") == "servicio"


def _dimension_de(modelo_embed: str | None) -> int:
    return DIMENSIONES_POR_MODELO.get(_normalizar_modelo_embed(modelo_embed), DIMENSIONES)


def _url_servicio(modelo_embed: str | None = None) -> str:
    if _normalizar_modelo_embed(modelo_embed) == MODELO_MISTRAL:
        # Explícito para Mistral: nunca hace fallback silencioso a GESTOR_EMBEDDINGS_URL (EmbeddingGemma).
        return (os.environ.get("GESTOR_MISTRAL_EMBED_URL") or URL_MISTRAL_DEFAULT).rstrip("/")
    return (os.environ.get("GESTOR_EMBEDDINGS_URL") or URL_DEFAULT).rstrip("/")


def _error(codigo, mensaje, campo=None, errores=None):
    error = {"codigo": codigo, "mensaje": mensaje}
    if campo is not None:
        error["campo"] = campo
    r = {"version_contrato": VERSION_CONTRATO, "estado": "error", "error": error}
    if errores:
        r["errores"] = list(errores)
    return r


def _cerrojo_coleccion(coleccion_id: str):
    """Serializa crear/estado/consultar/borrar y la escritura del índice por colección.

    `util.cerrojo` entre procesos e hilos, reentrante solo para quien ya sostiene la misma colección.
    """
    carpeta = _dir_colecciones()
    os.makedirs(carpeta, mode=0o700, exist_ok=True)
    lock_path = os.path.join(carpeta, f".cerrojo-{coleccion_id}")
    return util.cerrojo(lock_path, reentrante=True)


def _normalizar(v: list[float]) -> list[float]:
    norma = sum(x * x for x in v) ** 0.5
    if norma <= 0:
        return list(v)
    return [x / norma for x in v]


def _cosine(a: list[float], b: list[float]) -> float:
    return sum(x * y for x, y in zip(a, b))


def _hash_fichero(ruta: str) -> str:
    h = hashlib.sha256()
    with open(ruta, "rb") as f:
        for trozo in iter(lambda: f.read(65536), b""):
            h.update(trozo)
    return h.hexdigest()


def _leer_fichero(ruta: str, limite: int) -> bytes:
    with open(ruta, "rb") as f:
        datos = f.read(limite + 1)
    if len(datos) > limite:
        raise _ExtraccionError("tamaño", f"archivo demasiado grande (máx {cantidades.disco(limite)})")
    return datos


def _descubrir_archivos(ruta_raiz: str, errores: list, visto: set):
    """Archivos soportados bajo `ruta_raiz` (ruta ya validada y normalizada). Nunca sigue enlaces."""
    encontrados = []
    try:
        st = os.stat(ruta_raiz)
    except OSError:
        errores.append(_error_archivo(ruta_raiz, "ruta", "la ruta seleccionada desapareció"))
        return encontrados
    if os.path.isfile(ruta_raiz):
        if ruta_raiz not in visto:
            visto.add(ruta_raiz)
            encontrados.append(ruta_raiz)
        return encontrados
    for raiz, dirs, nombres in os.walk(ruta_raiz):
        dirs[:] = sorted(d for d in dirs if not _escondida(os.path.join(raiz, d))
                         and not os.path.islink(os.path.join(raiz, d)))
        for nombre in sorted(nombres):
            ruta = os.path.join(raiz, nombre)
            if nombre.startswith("."):
                continue
            if os.path.islink(ruta):
                errores.append(_error_archivo(ruta, "enlace", "enlace simbólico; no se sigue"))
                continue
            try:
                st = os.stat(ruta)
            except OSError:
                continue
            if not os.path.isfile(ruta):
                continue
            ext = os.path.splitext(ruta)[1].lower()
            if ext not in _EXTENSIONES_SOPORTADO:
                continue
            if _guarda_claves(ruta):
                errores.append(_error_archivo(ruta, "secreto", "los archivos de claves no se leen"))
                continue
            if ruta not in visto:
                visto.add(ruta)
                encontrados.append(ruta)
    return encontrados


def _descubrir_con_topes(rutas_ok):
    """Descubrimiento con topes de cantidad y bytes. Devuelve (candidatos, errores).

    Devuelve (None, errores) si se supera algún tope — la colección no se crea.
    """
    errores = []
    visto: set = set()
    candidatos: list = []
    for raiz in rutas_ok:
        candidatos.extend(_descubrir_archivos(raiz, errores, visto))
    candidatos = list(dict.fromkeys(candidatos))
    if len(candidatos) > MAX_ARCHIVOS:
        return None, [_error_archivo(candidatos[MAX_ARCHIVOS], "limite",
                                     f"la colección supera el máximo de {MAX_ARCHIVOS} archivos")]
    total_bytes = 0
    for ruta in candidatos:
        try:
            total_bytes += os.stat(ruta).st_size
        except OSError:
            continue
    if total_bytes > MAX_TOTAL_BYTES:
        return None, [_error_archivo(candidatos[0], "limite",
                                     f"la colección supera el máximo de {cantidades.disco(MAX_TOTAL_BYTES)} de archivos")]
    return candidatos, errores


def _escondida(ruta: str) -> bool:
    """Si macOS no la enseña: por su nombre o, como la carpeta Library, por su marca."""
    try:
        return os.path.basename(ruta).startswith(".") or bool(os.lstat(ruta).st_flags & stat.UF_HIDDEN)
    except OSError:
        return False


def _oculta(ruta: str) -> bool:
    """Si cuelga de algo que macOS no enseña: ahí guardan los programas sus ajustes y sus claves."""
    casa = os.path.realpath(os.path.expanduser("~"))
    actual = os.path.realpath(ruta)
    en_casa = actual.startswith(casa + os.sep)
    while actual not in (casa, os.sep):
        # Fuera de la carpeta personal, macOS también esconde las del sistema, como Volumes.
        if _escondida(actual) if en_casa else os.path.basename(actual).startswith("."):
            return True
        actual = os.path.dirname(actual)
    return False


def _guarda_claves(ruta: str) -> bool:
    return os.path.splitext(ruta)[1].lower() in _EXTENSIONES_CONFIGURACION and es_secreto(ruta)


def _error_archivo(ruta, codigo, mensaje) -> dict:
    return {"ruta": ruta, "codigo": codigo, "mensaje": mensaje}


def _normalizar_ruta(ruta):
    """Ruta absoluta normalizada (realpath). None si no se puede resolver."""
    try:
        return os.path.realpath(ruta)
    except OSError:
        return None


def _validar_rutas_raiz(rutas_lista):
    """Valida las raíces seleccionadas. Devuelve (rutas_ok, errores).

    Errores de entrada (ruta relativa, demasiado larga): se devuelven como errores de
    tipo "entrada" para no crear la colección jamás.
    """
    errores = []
    rutas_ok = []
    visto: set = set()
    for ruta in rutas_lista:
        if not isinstance(ruta, str):
            return None, [{"ruta": str(ruta), "codigo": "entrada",
                           "mensaje": "cada ruta debe ser un texto no vacío"}]
        ruta = os.path.expanduser(ruta.strip())
        if not ruta:
            return None, [{"ruta": "", "codigo": "entrada",
                           "mensaje": "cada ruta debe ser un texto no vacío"}]
        if len(ruta) > MAX_ROOT:
            return None, [{"ruta": ruta, "codigo": "entrada",
                           "mensaje": "ruta demasiado larga"}]
        if not os.path.isabs(ruta):
            return None, [{"ruta": ruta, "codigo": "entrada",
                           "mensaje": "la ruta debe ser absoluta"}]
        if ruta in visto:
            continue
        visto.add(ruta)
        # Normalizar los componentes ".." antes de cualquier acceso al sistema.
        real_norm = os.path.normpath(ruta)
        try:
            st = os.lstat(real_norm)
        except OSError:
            errores.append(_error_archivo(ruta, "ruta", "la ruta no existe o no es legible"))
            continue
        if os.path.islink(real_norm):
            errores.append(_error_archivo(ruta, "enlace", "la ruta es un enlace simbólico; no se siguen enlaces"))
            continue
        real = os.path.realpath(real_norm)
        try:
            st = os.stat(real)
        except OSError:
            errores.append(_error_archivo(ruta, "ruta", "la ruta no existe o no es legible"))
            continue
        if os.path.isfile(real):
            if _guarda_claves(real):
                errores.append(_error_archivo(ruta, "secreto", "los archivos de claves no se leen"))
                continue
            ext = os.path.splitext(real)[1].lower()
            if ext not in _EXTENSIONES_SOPORTADO:
                errores.append(_error_archivo(ruta, "tipo", f"tipo de archivo no soportado: {ext or '(sin extensión)'}"))
                continue
            if st.st_size > MAX_ARCHIVO:
                errores.append(_error_archivo(ruta, "tamaño", f"archivo demasiado grande (máx {cantidades.disco(MAX_ARCHIVO)})"))
                continue
            rutas_ok.append(real)
        elif os.path.isdir(real):
            rutas_ok.append(real)
        else:
            errores.append(_error_archivo(ruta, "ruta", "no es un archivo regular ni una carpeta"))
    if errores:
        return None, errores
    return rutas_ok, None


# ─────────────────────────── URL ───────────────────────────

class _TextoHTML(html.parser.HTMLParser):
    """Convierte HTML en párrafos de texto: descarta script, estilo, navegación y pie."""

    _OMITIR = {
        "script", "style", "noscript", "template", "svg", "iframe", "object", "embed",
        "nav", "aside", "footer", "form", "button",
    }
    _BLOQUE = {
        "p", "div", "br", "li", "ul", "ol", "tr", "table", "thead", "tbody", "section",
        "article", "header", "main", "h1", "h2", "h3", "h4", "h5", "h6", "pre",
        "blockquote", "hr", "td", "th", "dd", "dt", "figure", "figcaption",
    }

    def __init__(self):
        super().__init__(convert_charrefs=True)
        self.partes: list[str] = []
        self.omitidos: list[str] = []
        self.titulo: str | None = None
        self._en_titulo = 0

    def handle_starttag(self, tag, attrs):
        tag = tag.lower()
        if tag == "title":
            self._en_titulo += 1
            return
        if tag in self._OMITIR:
            self.omitidos.append(tag)
            return
        if tag in self._BLOQUE:
            self.partes.append("\n")

    def handle_startendtag(self, tag, attrs):
        tag = tag.lower()
        if tag in self._BLOQUE:
            self.partes.append("\n")

    def handle_endtag(self, tag):
        tag = tag.lower()
        if tag == "title":
            self._en_titulo = max(0, self._en_titulo - 1)
            return
        if tag in self._OMITIR:
            if tag in self.omitidos:
                for i in range(len(self.omitidos) - 1, -1, -1):
                    if self.omitidos[i] == tag:
                        del self.omitidos[i]
                        break
            return
        if tag in self._BLOQUE:
            self.partes.append("\n")

    def handle_data(self, data):
        if self.omitidos:
            return
        texto = re.sub(r"\s+", " ", data)
        if not texto.strip():
            return
        if self._en_titulo:
            self.titulo = ((self.titulo or "") + " " + texto).strip()
            return
        self.partes.append(texto)


def _normalizar_url(texto):
    """Normaliza una URL de ingesta. Devuelve (url, error) con esquema y sin credenciales."""
    valor = str(texto or "").strip()
    if not valor:
        return None, ("url", "la dirección web está vacía")
    if len(valor) > MAX_URL_LARGO:
        return None, ("url", f"la dirección web supera {MAX_URL_LARGO} caracteres")
    if any(c.isspace() for c in valor):
        return None, ("url", "la dirección web no puede contener espacios")
    try:
        partes = urllib.parse.urlsplit(valor)
    except ValueError:
        return None, ("url", "la dirección web no es válida")
    esquema = (partes.scheme or "").lower()
    if esquema not in _ESQUEMAS_URL:
        return None, ("url", "solo se admiten direcciones http o https")
    if partes.username is not None or partes.password is not None:
        return None, ("url", "la dirección web no puede llevar usuario ni contraseña")
    host = (partes.hostname or "").strip().lower()
    if not host:
        return None, ("url", "la dirección web no indica servidor")
    try:
        host = host.encode("idna").decode("ascii")
    except UnicodeError:
        return None, ("url", "el servidor de la dirección web no es válido")
    try:
        puerto = partes.port
    except ValueError:
        return None, ("url", "el puerto de la dirección web no es válido")
    netloc = f"[{host}]" if ":" in host else host
    if puerto is not None:
        netloc += f":{puerto}"
    return urllib.parse.urlunsplit((esquema, netloc, partes.path or "/", partes.query, "")), None


def _validar_urls(urls_lista):
    """Valida y normaliza las URLs de una colección. Cualquier error impide crearla."""
    ok: list[str] = []
    visto: set[str] = set()
    for raw in urls_lista:
        if not isinstance(raw, str) or not raw.strip():
            return None, [{"ruta": str(raw), "codigo": "url", "mensaje": "cada dirección web debe ser un texto no vacío"}]
        normal, err = _normalizar_url(raw)
        if err:
            return None, [{"ruta": raw.strip()[:MAX_URL_LARGO], "codigo": err[0], "mensaje": err[1]}]
        if normal in visto:
            continue
        visto.add(normal)
        ok.append(normal)
    return ok, None


def _es_ip_local(ip: str) -> bool:
    try:
        direccion = ipaddress.ip_address(str(ip).split("%")[0])
    except ValueError:
        return True
    return not direccion.is_global


def _resolver_destino(host: str) -> list[str]:
    try:
        infos = socket.getaddrinfo(host, None, type=socket.SOCK_STREAM)
    except (OSError, UnicodeError):
        raise _ExtraccionError("red", "no se pudo resolver el servidor de la dirección web")
    direcciones: list[str] = []
    for info in infos:
        ip = str(info[4][0]).split("%")[0]
        if ip not in direcciones:
            direcciones.append(ip)
    if not direcciones:
        raise _ExtraccionError("red", "no se pudo resolver el servidor de la dirección web")
    return direcciones


def _resolver_con_plazo(resolver, host: str, plazo: float) -> list[str]:
    """Resuelve `host` con un plazo propio, dentro del tope total de la descarga.

    `getaddrinfo` no se puede cancelar: se ejecuta en un hilo demonio que, si vence el
    plazo, se abandona (su resultado se descarta). Un hilo demonio no retrasa la salida
    del proceso, a diferencia de un `ThreadPoolExecutor`, que espera al terminar.
    """
    resultado: dict = {}
    listo = threading.Event()

    def trabajar():
        try:
            resultado["valor"] = resolver(host)
        except BaseException as exc:  # noqa: BLE001 — se relanza en el hilo llamante
            resultado["error"] = exc
        finally:
            listo.set()

    threading.Thread(target=trabajar, name="resolver-url", daemon=True).start()
    if not listo.wait(max(0.0, plazo)):
        raise _ExtraccionError("red", "la descarga tardó demasiado")
    if "error" in resultado:
        raise resultado["error"]
    return resultado["valor"]


def _literal_ip(host: str):
    """Devuelve la IP de un host literal, incluidas las formas heredadas (decimal y hex)."""
    valor = str(host or "").strip().strip("[]").split("%")[0]
    try:
        return str(ipaddress.ip_address(valor))
    except ValueError:
        pass
    if re.fullmatch(r"0[xX][0-9a-fA-F]+|[0-9]+", valor):
        try:
            numero = int(valor, 16) if valor[:2].lower() == "0x" else int(valor, 10)
        except ValueError:
            return None
        if 0 <= numero <= 0xFFFFFFFF:
            return str(ipaddress.IPv4Address(numero))
    return None


def _validar_destino(host, *, permitir_local: bool, resolver=None) -> list[str]:
    """Rechaza destinos en la red local, loopback, enlace-local o reservados y devuelve
    las direcciones ya validadas: son las únicas a las que puede conectarse la descarga."""
    limpio = str(host or "").strip().strip("[]").lower()
    if not limpio:
        raise _ExtraccionError("red", "la URL no indica servidor")
    if not permitir_local and (limpio in ("localhost", "localhost.localdomain")
                               or limpio.endswith(_DOMINIOS_LOCALES)):
        raise _ExtraccionError("red", "la dirección apunta a la red local; no se descarga")
    literal = _literal_ip(limpio)
    if literal is not None:
        if not permitir_local and _es_ip_local(literal):
            raise _ExtraccionError("red", "la dirección apunta a la red local; no se descarga")
        return [literal]
    direcciones = [str(ip) for ip in (resolver or _resolver_destino)(limpio)]
    if not direcciones:
        raise _ExtraccionError("red", "no se pudo resolver el servidor de la dirección web")
    if not permitir_local and any(_es_ip_local(ip) for ip in direcciones):
        raise _ExtraccionError("red", "la dirección apunta a la red local; no se descarga")
    return direcciones


class _FijacionTiempo:
    """Aplica a cada lectura del cuerpo el tiempo que queda del tope total de la descarga."""

    def fijar_tiempo(self, segundos: float) -> None:
        # Al llegar al final del cuerpo la respuesta cierra el socket: ya no hay nada que limitar.
        if self._socket_datos.fileno() != -1:
            self._socket_datos.settimeout(segundos)


class _ConexionFijada(_FijacionTiempo, http.client.HTTPConnection):
    """Abre el socket contra la IP ya validada y conserva el nombre real en `Host`."""

    def __init__(self, host: str, puerto: int, direccion: str, timeout: float):
        super().__init__(host, puerto, timeout=timeout)
        self._direccion = direccion

    def connect(self):
        self.sock = self._socket_datos = socket.create_connection((self._direccion, self.port), self.timeout)


class _ConexionFijadaTLS(_FijacionTiempo, http.client.HTTPSConnection):
    """Igual, con TLS: SNI y certificado se validan contra el nombre, nunca contra la IP."""

    def __init__(self, host: str, puerto: int, direccion: str, timeout: float, contexto):
        super().__init__(host, puerto, timeout=timeout, context=contexto)
        self._direccion = direccion

    def connect(self):
        bruto = socket.create_connection((self._direccion, self.port), self.timeout)
        try:
            self.sock = self._socket_datos = self._context.wrap_socket(bruto, server_hostname=self.host)
        except BaseException:
            bruto.close()
            raise


def _abrir_peticion(url: str, direccion: str, timeout: float):
    """Pide `url` conectando a `direccion` (la IP validada), con Host y SNI del nombre real."""
    partes = urllib.parse.urlsplit(url)
    host = partes.hostname or ""
    puerto = partes.port or (443 if partes.scheme == "https" else 80)
    ruta = partes.path or "/"
    if partes.query:
        ruta = f"{ruta}?{partes.query}"
    if partes.scheme == "https":
        conexion = _ConexionFijadaTLS(host, puerto, direccion, timeout, ssl.create_default_context())
    else:
        conexion = _ConexionFijada(host, puerto, direccion, timeout)
    try:
        conexion.request("GET", ruta, headers={
            "User-Agent": AGENTE_URL,
            "Accept": "text/html,application/xhtml+xml,text/plain;q=0.9,text/markdown;q=0.8",
            "Accept-Encoding": "identity",
            "Connection": "close",
        })
        return conexion, conexion.getresponse()
    except BaseException:
        conexion.close()
        raise


def _abrir_fijado(abrir, url, direcciones, limite: float, reloj):
    """Prueba las direcciones ya validadas en orden; nunca vuelve a resolver el nombre.

    Cada intento recibe solo lo que queda del tope total: sin esto, varias direcciones
    fallando una tras otra podrían sumar más que el tope.
    """
    for direccion in direcciones:
        restante = limite - reloj()
        if restante <= 0:
            raise _ExtraccionError("red", "la descarga tardó demasiado")
        try:
            return abrir(url, direccion, min(restante, TIMEOUT_URL_S))
        except _ExtraccionError:
            raise
        except (OSError, http.client.HTTPException):
            continue
    raise _ExtraccionError("red", "no se pudo conectar con el servidor de la dirección web")


def _leer_respuesta(respuesta, conexion, limite: float, reloj) -> bytes:
    declarado = respuesta.headers.get("Content-Length")
    if declarado:
        try:
            if int(declarado) > MAX_URL_BYTES:
                raise _ExtraccionError("tamaño", f"la página supera el máximo de {cantidades.disco(MAX_URL_BYTES)}")
        except (TypeError, ValueError):
            pass
    lector = getattr(respuesta, "read1", None) or respuesta.read
    trozos: list[bytes] = []
    total = 0
    while True:
        restante = limite - reloj()
        if restante <= 0:
            raise _ExtraccionError("red", "la descarga tardó demasiado")
        conexion.fijar_tiempo(restante)
        try:
            trozo = lector(65536)
        except TimeoutError:
            raise _ExtraccionError("red", "la descarga tardó demasiado")
        except (OSError, http.client.HTTPException):
            raise _ExtraccionError("red", "no se pudo descargar la página")
        if not trozo:
            break
        total += len(trozo)
        if total > MAX_URL_BYTES:
            raise _ExtraccionError("tamaño", f"la página supera el máximo de {cantidades.disco(MAX_URL_BYTES)}")
        trozos.append(trozo)
    if total == 0:
        raise _ExtraccionError("vacio", "la página no devolvió contenido")
    return b"".join(trozos)


def _descargar_url(url: str, *, abrir=None, resolver=None, reloj=None) -> dict:
    """Descarga una URL siguiendo redirecciones de forma manual y validada.

    Solo http/https. En cada salto el nombre se resuelve una vez, se valida y la conexión
    va a esa IP con `Host` y SNI del nombre: si el resolvedor cambia de respuesta después,
    la descarga no se desvía. Hay un tope total de tiempo para la descarga completa. Los
    destinos locales directos se permiten únicamente en el almacén aislado de pruebas
    (GESTOR_PRUEBA), nunca en la app normal ni en una redirección.
    """
    reloj = reloj or time.monotonic
    limite = reloj() + MAX_URL_SEGUNDOS_TOTAL
    abrir = abrir or _abrir_peticion
    resolver_base = resolver or _resolver_destino

    def resolver_acotado(nombre: str) -> list[str]:
        # La resolución DNS también gasta el tope total: tiene plazo propio, sin salirse de él.
        return _resolver_con_plazo(resolver_base, nombre, min(TIMEOUT_DNS_S, limite - reloj()))

    actual = url
    for salto in range(MAX_URL_REDIRECCIONES + 1):
        restante = limite - reloj()
        if restante <= 0:
            raise _ExtraccionError("red", "la descarga tardó demasiado")
        partes = urllib.parse.urlsplit(actual)
        permitir_local = bool(rutas.aislado()) and salto == 0
        direcciones = _validar_destino(partes.hostname, permitir_local=permitir_local, resolver=resolver_acotado)
        try:
            conexion, respuesta = _abrir_fijado(abrir, actual, direcciones, limite, reloj)
        except _ExtraccionError:
            raise
        except OSError:
            raise _ExtraccionError("red", "no se pudo descargar la página")
        try:
            estado = int(respuesta.status)
            if estado in _REDIRECCIONES_URL:
                destino = respuesta.headers.get("Location")
                if not destino:
                    raise _ExtraccionError("red", "la página redirige a un destino vacío")
                if salto >= MAX_URL_REDIRECCIONES:
                    raise _ExtraccionError("red", "la página redirige demasiadas veces")
                siguiente, err = _normalizar_url(urllib.parse.urljoin(actual, destino))
                if err:
                    raise _ExtraccionError("red", "la página redirige a una dirección que no es http o https")
                actual = siguiente
                continue
            if estado >= 400:
                raise _ExtraccionError("red", f"la página respondió con un error ({estado})")
            tipo = (respuesta.headers.get_content_type() or "").lower()
            if tipo not in _TIPOS_URL:
                raise _ExtraccionError("tipo", "el enlace no devuelve una página ni texto que se pueda indexar")
            contenido = _leer_respuesta(respuesta, conexion, limite, reloj)
            return {
                "url": actual,
                "tipo": tipo,
                "charset": respuesta.headers.get_content_charset(),
                "contenido": contenido,
                "obtenida": time.time(),
            }
        finally:
            for cerrable in (respuesta, conexion):
                if cerrable is None:
                    continue
                try:
                    cerrable.close()
                except Exception:  # noqa: BLE001
                    pass
    raise _ExtraccionError("red", "la página redirige demasiadas veces")


def _decodificar(contenido: bytes, charset=None) -> str:
    for candidato in (charset, "utf-8"):
        if not candidato:
            continue
        try:
            return contenido.decode(candidato)
        except (LookupError, UnicodeDecodeError):
            continue
    return contenido.decode("utf-8", errors="replace")


def _limpiar_texto_html(partes) -> str:
    lineas = []
    for trozo in "".join(partes).split("\n"):
        limpio = re.sub(r"[ \t\r\f\v]+", " ", trozo).strip()
        if limpio:
            lineas.append(limpio)
    return ("\n\n".join(lineas))[:MAX_TEXTO_URL].strip()


def _limpiar_texto_plano(texto: str) -> str:
    texto = texto.replace("\r\n", "\n").replace("\r", "\n").lstrip("\ufeff")
    lineas = [re.sub(r"[ \t]+", " ", linea).rstrip() for linea in texto.split("\n")]
    limpio = "\n".join(lineas)
    limpio = re.sub(r"\n{3,}", "\n\n", limpio)
    return limpio.strip()[:MAX_TEXTO_URL]


def _extraer_url(descarga: dict):
    """Devuelve (tipo, texto, titulo) con el texto limpio de una descarga ya validada."""
    clase = _TIPOS_URL.get(descarga.get("tipo"))
    if clase is None:
        raise _ExtraccionError("tipo", "el enlace no devuelve una página ni texto que se pueda indexar")
    texto_crudo = _decodificar(descarga.get("contenido") or b"", descarga.get("charset"))
    titulo = None
    if clase == "html":
        analizador = _TextoHTML()
        try:
            analizador.feed(texto_crudo)
            analizador.close()
        except Exception:  # noqa: BLE001
            raise _ExtraccionError("extraccion", "no se pudo leer el HTML de la página")
        texto = _limpiar_texto_html(analizador.partes)
        titulo = re.sub(r"\s+", " ", analizador.titulo or "").strip()[:200] or None
    else:
        texto = _limpiar_texto_plano(texto_crudo)
    if not texto:
        raise _ExtraccionError("vacio", "la página no contiene texto extraíble")
    return clase, texto, titulo


def _title_de_url(url: str, titulo: str | None, texto: str) -> str:
    if titulo:
        return titulo
    primera = next((linea.strip() for linea in (texto or "").splitlines() if linea.strip()), "")
    if primera:
        return primera[:120]
    partes = urllib.parse.urlsplit(url)
    host = partes.hostname or "documento"
    ruta = partes.path.strip("/")
    return (f"{host}/{ruta}" if ruta else host)[:200]


def _nombre_de_urls(urls_lista: list[str]) -> str:
    hosts = []
    for url in urls_lista:
        host = urllib.parse.urlsplit(url).hostname or "documento"
        if host not in hosts:
            hosts.append(host)
    if not hosts:
        return "Documentos web"
    return hosts[0] if len(hosts) == 1 else f"{hosts[0]} y {len(hosts) - 1} más"


# ─────────────────────────── Extracción ───────────────────────────

def _extraer_texto_simple(ruta: str):
    """Texto plano o de código: devuelve (tipo, texto, lineas). lineas[i] es la línea
    inicial (1-based) del párrafo i. Devuelve también el título no (lo resuelve el caller)."""
    datos = _leer_fichero(ruta, MAX_ARCHIVO)
    if b"\x00" in datos[:8192]:
        raise _ExtraccionError("extraccion", "parece un archivo binario, no es texto")
    texto = datos.decode("utf-8", errors="replace")
    ext = os.path.splitext(ruta)[1].lower()
    tipo = ("markdown" if ext in _EXTENSIONES_MARCADO
            else ("texto" if ext in _EXTENSIONES_TEXTO else "codigo"))
    parrafos = []
    actual = []
    inicio = None
    n = 1
    for linea in texto.splitlines():
        if not linea.strip():
            if actual:
                parrafos.append({"texto": "\n".join(actual), "linea": inicio})
            actual = []
            inicio = None
            n += 1
            continue
        if inicio is None:
            inicio = n
        actual.append(linea.rstrip())
        n += 1
    if actual:
        parrafos.append({"texto": "\n".join(actual), "linea": inicio})
    return tipo, "\n\n".join(p["texto"] for p in parrafos), [p["linea"] for p in parrafos]


def _title_de(ruta, tipo, texto):
    if tipo == "markdown":
        for linea in (texto or "").splitlines():
            if linea.startswith("# "):
                titulo = linea[2:].strip()
                if titulo:
                    return titulo
    base = os.path.basename(ruta)
    return os.path.splitext(base)[0] or "documento"


def _descodificar_pdf(contenido: bytes) -> str:
    texto = bytearray()
    i = 0
    while i < len(contenido):
        c = contenido[i]
        if c == 0x5c and i + 1 < len(contenido):
            d = contenido[i + 1]
            if d == 0x6e:
                texto.append(0x0a)
                i += 2
                continue
            if d == 0x72:
                texto.append(0x0d)
                i += 2
                continue
            if d == 0x74:
                texto.append(0x09)
                i += 2
                continue
            if d == 0x62:
                texto.append(0x08)
                i += 2
                continue
            if d == 0x66:
                texto.append(0x0c)
                i += 2
                continue
            if 0x28 <= d <= 0x29 or d == 0x5c:
                texto.append(d)
                i += 2
                continue
            if 0x30 <= d <= 0x37:
                j = i + 1
                octal = b""
                while j < len(contenido) and len(octal) < 3 and 0x30 <= contenido[j] <= 0x37:
                    octal += bytes([contenido[j]])
                    j += 1
                try:
                    texto.append(int(octal.decode("ascii"), 8))
                except ValueError:
                    texto.extend(octal)
                i = j
                continue
            texto.extend(b"\\" + bytes([d]))
            i += 2
            continue
        texto.append(c)
        i += 1
    try:
        return texto.decode("utf-8")
    except UnicodeDecodeError:
        pass
    try:
        return texto.decode("cp1252")
    except UnicodeDecodeError:
        pass
    return texto.decode("latin-1")


def _sacar_piezas_tj(frag: bytes, textos: list):
    """Un bloque TJ produce UN texto: las piezas se concatenan sin separador (el kerning
    indica saltos/espaciado, no líneas)."""
    i = 0
    n = len(frag)
    partes = []
    while i < n:
        if frag[i] == 0x28:  # '('
            depth = 1
            j = i + 1
            while j < n and depth > 0:
                if frag[j] == 0x5c:
                    j += 2
                    continue
                if frag[j] == 0x28:
                    depth += 1
                elif frag[j] == 0x29:
                    depth -= 1
                j += 1
            if depth == 0:
                partes.append(_descodificar_pdf(frag[i + 1:j - 1]))
            i = j
            continue
        if frag[i] == 0x3c:  # '<'
            j = frag.find(b">", i)
            if j == -1:
                break
            hexstr = re.sub(rb"\s+", b"", frag[i + 1:j])
            try:
                partes.append(_descodificar_pdf(bytes.fromhex(hexstr.decode("ascii"))))
            except ValueError:
                pass
            i = j + 1
            continue
        i += 1
    texto = "".join(partes)
    if texto.strip():
        textos.append(texto)


def _sacar_textos_pdf(datos: bytes):
    """Recorrido lineal de una sola pasada sobre un stream de texto PDF.

    Un índice que avanza, una pila de profundidad y ningún `find` ni `slice` repetido
    dentro del bucle (los cortes por bloque se hacen una vez cuando se cierra cada
    bloque, así el trabajo total es O(n)). Topes de longitud por stream
    (`MAX_STREAM_BYTES`) y de profundidad simultánea (`MAX_PROFUNDIDAD`): un stream
    más largo se descarta y los corchetes/paréntesis más allá del tope se saltan.
    """
    textos = []
    n = len(datos)
    if n > MAX_STREAM_BYTES:
        return textos
    pila = []  # (tipo, inicio) de los corchetes/paréntesis abiertos
    i = 0
    while i < n:
        c = datos[i]
        if c == 0x5c:  # escape: saltar el carácter escapado
            i += 2
            continue
        if c == 0x5b or c == 0x28:  # '[' o '('
            if len(pila) >= MAX_PROFUNDIDAD:
                i += 1  # tope de profundidad: avanzar sin apilar
                continue
            pila.append((c, i))
            i += 1
            continue
        if c == 0x5d or c == 0x29:  # ']' o ')'
            esperado = 0x5b if c == 0x5d else 0x28
            if pila and pila[-1][0] == esperado:
                tipo, inicio = pila.pop()
                if c == 0x5d:
                    pos = i + 1
                    tail = datos[pos:pos + 6].strip() if pos < n else b""
                    if tail.startswith(b"TJ"):
                        _sacar_piezas_tj(datos[inicio + 1:i], textos)
                        pila.clear()   # un texto no va dentro de otro: así cada byte se lee una vez
                else:
                    tail = datos[i + 1:i + 7].strip() if i + 1 < n else b""
                    if tail.startswith(b"Tj"):
                        textos.append(_descodificar_pdf(datos[inicio + 1:i]))
                        pila.clear()
            i += 1
            continue
        if c == 0x3c:  # '<'
            j = i + 1
            while j < n and datos[j] != 0x3e:
                j += 1
            if j >= n:
                break
            hexstr = re.sub(rb"\s+", b"", datos[i + 1:j])
            try:
                textos.append(_descodificar_pdf(bytes.fromhex(hexstr.decode("ascii"))))
            except ValueError:
                pass
            i = j + 1
            continue
        i += 1
    return textos


def _descomprimir_con_tope(contenido: bytes, tope: int) -> tuple[bytes, int]:
    """Descomprime (zlib) un stream sin pasar de `tope` bytes. Devuelve su contenido y los bytes que ha descomprimido.

    Si se expande por encima del tope lanza `_ExtraccionError("extraccion", ...)`. Uno que no es FlateDecode, está
    cortado o tiene un error se devuelve crudo, pero lo que costó descomprimirlo cuenta igual: si no, miles de streams
    rotos se saltarían el tope del PDF.
    """
    obj, partes, hecho = zlib.decompressobj(), [], 0
    try:
        for i in range(0, len(contenido), TROZO_ZLIB):
            pendiente, parte = contenido[i:i + TROZO_ZLIB], b""
            while not obj.eof and (pendiente or len(parte) == TROZO_ZLIB):   # lleno: puede quedarle salida por dar
                parte = obj.decompress(pendiente, TROZO_ZLIB)
                hecho += len(parte)
                if hecho > tope:
                    raise _ExtraccionError("extraccion",
                                           f"el PDF descomprimido supera el máximo ({cantidades.disco(MAX_DESCOMPRIMIDO)})")
                partes.append(parte)
                pendiente = obj.unconsumed_tail
            if obj.eof:
                return b"".join(partes), hecho
    except zlib.error:
        pass
    return contenido, max(hecho, len(contenido))


def _extraer_pdf_fallback(datos: bytes):
    """Fallback: extrae texto de streams sin comprimir o con FlateDecode (zlib).

    No inventa páginas ni líneas; el texto se devuelve sin metadatos. Las imágenes no se
    abren: no llevan texto y solas pasarían del tope en un informe normal. Límites: entre
    todos los demás streams no se descomprime más de MAX_DESCOMPRIMIDO (el exceso descarta el
    PDF con el error extraccion) y el escáner de corchetes tiene un tope de
    profundidad (MAX_PROFUNDIDAD) y de longitud por stream (MAX_STREAM_BYTES).
    """
    textos, pos, total = [], 0, 0
    while abre := _ABRE_STREAM.search(datos, pos):
        fin = datos.find(b"endstream", abre.end())
        if fin < 0:   # ninguno de los que quedan se cierra
            break
        diccionario = datos[max(pos, abre.start() - MAX_DICCIONARIO):abre.start()]
        if not _ES_IMAGEN.search(diccionario, diccionario.rfind(b" obj") + 1):
            des, hecho = _descomprimir_con_tope(datos[abre.end():fin], MAX_DESCOMPRIMIDO - total)
            total += hecho
            textos.extend(_sacar_textos_pdf(des))
        pos = fin + len(b"endstream")
    return textos


def _extraer_pdf_pypdfium2(ruta):
    doc = _pdfium.PdfDocument(ruta)
    try:
        partes = []
        for i in range(len(doc)):
            page = doc[i]
            tp = page.get_textpage()
            texto = tp.get_text_range()
            if texto and texto.strip():
                partes.append(texto)
        if not partes:
            raise RuntimeError("el PDF no contiene texto extraíble")
        texto = "\n\n".join(partes)
        lineas = [i + 1 for i in range(len(partes))]
        return "pdf", texto, lineas
    finally:
        try:
            doc.close()
        except Exception:
            pass


def _extraer_pdf(ruta: str):
    """Best-effort: pypdfium2 (si está disponible) o el fallback lineal.

    El fallback no garantiza fidelidad con el PDF original (fuentes, cifrado, páginas
    rastreadas, etc.); nunca inventa páginas ni líneas.
    """
    if _pdfium is not None:
        try:
            return _extraer_pdf_pypdfium2(ruta)
        except Exception:
            pass  # → fallback
    datos = _leer_fichero(ruta, MAX_ARCHIVO)
    textos = _extraer_pdf_fallback(datos)
    texto = "\n".join(t for t in textos if t.strip())
    if not texto.strip():
        raise _ExtraccionError("extraccion", "no se extrajo texto del PDF (¿escaneo, cifrado o formato exótico?)")
    return "pdf", texto, None


def _extraer_docx(ruta: str):
    """Best-effort: texto de word/document.xml. lineas = índice de párrafo base-1.

    El miembro se lee en bloques con límite total (MAX_DESCOMPRIMIDO). No soporta tablas,
    encabezados/pies ni macros.
    """
    try:
        with zipfile.ZipFile(ruta) as z:
            info = z.getinfo("word/document.xml")
            with z.open(info, "r") as f:
                total = 0
                partes = []
                while True:
                    chunk = f.read(65536)
                    if not chunk:
                        break
                    total += len(chunk)
                    if total > MAX_DESCOMPRIMIDO:
                        raise _ExtraccionError("tamaño", f"el DOCX descomprimido supera el máximo ({cantidades.disco(MAX_DESCOMPRIMIDO)})")
                    partes.append(chunk)
                cuerpo = b"".join(partes)
        arbol = ET.fromstring(cuerpo)
    except _ExtraccionError:
        raise
    except Exception as e:
        raise _ExtraccionError("extraccion", f"no se pudo leer el DOCX ({type(e).__name__})")
    ns = "{http://schemas.openxmlformats.org/wordprocessingml/2006/main}"
    parrafos = []
    lineas = []
    for p in arbol.iter(f"{ns}p"):
        linea = "".join(t.text or "" for t in p.iter(f"{ns}t"))
        linea = linea.strip()
        if linea:
            lineas.append(len(parrafos) + 1)
            parrafos.append(linea)
    texto = "\n\n".join(parrafos)
    if not texto.strip():
        raise _ExtraccionError("extraccion", "el DOCX no contiene texto")
    return "docx", texto, lineas


def _extraer(ruta: str):
    """Devuelve (tipo, texto, lineas); lineas es None o la línea/índice de cada párrafo."""
    ext = os.path.splitext(ruta)[1].lower()
    if ext == ".pdf":
        return _extraer_pdf(ruta)
    if ext == ".docx":
        return _extraer_docx(ruta)
    if ext in _EXTENSIONES_SOPORTADO:
        return _extraer_texto_simple(ruta)
    raise _ExtraccionError("tipo", f"tipo de archivo no soportado: {ext or '(sin extensión)'}")


# ─────────────────────────── Troceado ───────────────────────────

def _tail_inicio(fragmento_texto, maximo: int) -> str:
    """Cola de un fragmento por la que empieza el solapamiento: ≥ 30 chars, iniciales en
    límite de palabra. Devuelve '' si no se puede aprovechar."""
    if not fragmento_texto:
        return ""
    corte = min(SOLAPE, len(fragmento_texto))
    tail = fragmento_texto[-corte:]
    if len(tail) < 30:
        return tail
    espacio = tail.find(" ")
    if espacio < 0:
        return tail[-30:]
    rest = tail[espacio + 1:]
    if len(rest) >= 30:
        return rest
    return tail[-30:]


def _dividir_largo(texto, linea, maximo, solape):
    """Divide un párrafo mayor que `maximo` en fragmentos con solapamiento en bordes de palabra.
    Cada fragmento (excepto el último) cubre ≥ 30 chars del anterior."""
    fragmentos = []
    restante = texto
    while len(restante) > maximo:
        fin = min(maximo, len(restante))
        espacio = restante.rfind(" ", maximo // 2, fin)
        if espacio > 0:
            fin = espacio
        fragmentos.append({"texto": restante[:fin].strip(), "linea": linea, "pagina": None})
        if fin >= len(restante):
            return fragmentos
        tail = _tail_inicio(restante[:fin], maximo)
        inicio = fin - len(tail) if fin > len(tail) else 0
        restante = restante[inicio:]
    if restante.strip():
        fragmentos.append({"texto": restante.strip(), "linea": linea, "pagina": None})
    return fragmentos


def trocear(texto, lineas=None, maximo=TROZO_MAX, solape=SOLAPE):
    """Troceado por párrafos de 800–1200 caracteres con solapamiento en bordes de palabra.

    El búfer acumula párrafos hasta que un candidato superaría `maximo`; al cerrarse el
    fragmento, su cola (≥ 30 chars, empezando en un borde de palabra) inicia el siguiente
    fragmento. Un párrafo mayor que `maximo` se divide forzosamente. Los fragmentos
    intermedios cumplen MIN_TROZO (último puede ser < 800; documentado). Cada fragmento
    devuelve {texto, linea, pagina}: pagina es None (no se rastrean páginas); linea es la
    línea inicial (1-based) del párrafo para texto plano/código, el índice de párrafo
    (1-based) para DOCX, o la página (1-based) para PDF vía pypdfium2.
    """
    parrafos = []
    lineas_lista = lineas if isinstance(lineas, list) else None
    i = 0
    for trozo_texto in texto.split("\n\n"):
        t = trozo_texto.strip()
        if not t:
            continue
        linea = lineas_lista[i] if (lineas_lista and i < len(lineas_lista)) else None
        i += 1
        parrafos.append({"texto": t, "linea": linea})

    fragments = []
    buffer = ""
    buffer_linea = None

    def emit(buf, linea):
        if buf.strip():
            fragments.append({"texto": buf.strip(), "linea": linea, "pagina": None})

    for p in parrafos:
        if len(p["texto"]) > maximo:
            if buffer:
                emit(buffer, buffer_linea)
                buffer = ""
                buffer_linea = None
            partes = _dividir_largo(p["texto"], p["linea"], maximo, solape)
            fragments.extend(partes)
            continue
        candidata = buffer + "\n\n" + p["texto"] if buffer else p["texto"]
        if len(candidata) <= maximo:
            if not buffer:
                buffer_linea = p["linea"]
            buffer = candidata
            continue
        # No cabe: emitimos el búfer acumulado y seguimos.
        tail = _tail_inicio(buffer, maximo)
        emit(buffer, buffer_linea)
        buffer = ""
        buffer_linea = None
        candidata = (tail + "\n\n" + p["texto"]) if tail.strip() else p["texto"]
        if len(candidata) <= maximo:
            buffer = candidata
            buffer_linea = p["linea"]
            continue
        # El solapamiento no cabe con el párrafo: el fragmento siguiente es el propio párrafo.
        buffer = p["texto"]
        buffer_linea = p["linea"]
    if buffer.strip():
        emit(buffer, buffer_linea)
    return fragments


# ─────────────────────────── Embeddings ───────────────────────────

def _embeddings_documentos_batch(url, pares, deadline, *, modelo_embed: str = MODELO_DEFECTO):
    """Embeddings de fragmentos con la tarea `document`. pares = [(título, texto)].

    Entrada: "title: <título> | text: <chunk>" — el servicio valida model/task/dimensions.
    Devuelve la lista de vectores normalizados (misma longitud que pares) o None si el
    servicio falla.
    """
    if not pares:
        return []
    modelo = _normalizar_modelo_embed(modelo_embed)
    textos = [f"title: {t} | text: {x}" for t, x in pares]
    restante = deadline - time.time()
    if restante <= 0.05:
        return None
    if modelo == MODELO_MISTRAL:
        cuerpo = {"model": MODELO_MISTRAL, "input": textos}
    else:
        cuerpo = {
            "model": MODELO_DOCUMENTO,
            "task": "document",
            "dimensions": DIMENSIONES,
            "input": textos,
        }
    datos = _busq._post_embeddings(url, cuerpo, restante)
    if not isinstance(datos, dict):
        return None
    vectores = _busq._extraer_vectores(datos, len(textos))
    if vectores is None or len(vectores) != len(textos):
        return None
    return [_normalizar(v) for v in vectores]


def _embeddings_consulta(url, texto, deadline, *, modelo_embed: str = MODELO_DEFECTO):
    restante = deadline - time.time()
    if restante <= 0.05:
        return None
    modelo = _normalizar_modelo_embed(modelo_embed)
    if modelo == MODELO_MISTRAL:
        cuerpo = {"model": MODELO_MISTRAL, "input": [texto]}
    else:
        cuerpo = {"model": MODELO_CONSULTA, "task": "query", "dimensions": DIMENSIONES,
                  "input": [texto]}
    datos = _busq._post_embeddings(url, cuerpo, restante)
    if not isinstance(datos, dict):
        return None
    vectores = _busq._extraer_vectores(datos, 1)
    if vectores is None:
        return None
    return _normalizar(vectores[0])


# ─────────────────────────── Indexado ───────────────────────────

def _guardar_indice(coleccion_id: str, datos: dict) -> None:
    """Escribe el índice de forma compacta (sin indent) y atómica."""
    carpeta = _dir_coleccion(coleccion_id)
    os.makedirs(carpeta, mode=0o700, exist_ok=True)
    os.chmod(carpeta, 0o700)
    ruta = _ruta_indice(coleccion_id)
    json_texto = json.dumps(datos, ensure_ascii=False, separators=(",", ":"))
    tmp = ruta + ".tmp." + uuid.uuid4().hex[:8]
    with open(tmp, "w", encoding="utf-8") as f:
        f.write(json_texto)
        f.flush()
        os.fsync(f.fileno())
    os.chmod(tmp, 0o600)
    os.replace(tmp, ruta)


def _leer_indice(coleccion_id: str) -> dict | None:
    if not re.fullmatch(r"[A-Za-z0-9_-]{1,64}", str(coleccion_id or "")):
        return None
    try:
        with open(_ruta_indice(coleccion_id), "r", encoding="utf-8") as f:
            datos = json.load(f)
    except Exception:
        return None
    return datos if isinstance(datos, dict) else None


def _ids_colecciones() -> list[str]:
    """Identificadores de colección con nombre válido, en orden estable."""
    carpeta = _dir_colecciones()
    if not os.path.isdir(carpeta):
        return []
    return [nombre for nombre in sorted(os.listdir(carpeta))
            if re.fullmatch(r"[A-Za-z0-9_-]{1,64}", nombre)]


def _vigilancia_publica(idx: dict, *, en_curso: bool = False) -> dict | None:
    """Vista aditiva de `idx["vigilancia"]` (None si la colección no la declaró).

    «indexando» solo se publica mientras hay un trabajo vivo: un barrido que lanzó el hijo y
    terminó deja la marca puesta, y la lectura siguiente (sin trabajo vivo) ya informa «ok».
    """
    vigilancia = idx.get("vigilancia") if isinstance(idx, dict) else None
    if not isinstance(vigilancia, dict):
        return None
    cambios = vigilancia.get("cambios") if isinstance(vigilancia.get("cambios"), dict) else {}
    vista = {
        "activa": bool(vigilancia.get("activa")),
        "intervalo_s": int(vigilancia.get("intervalo_s") or VIGILANCIA_INTERVALO_DEFECTO),
        "ultima": vigilancia.get("ultima"),
        "estado": vigilancia.get("estado") or "pendiente",
        "cambios": {
            "altas": int(cambios.get("altas", 0) or 0),
            "cambios": int(cambios.get("cambios", 0) or 0),
            "bajas": int(cambios.get("bajas", 0) or 0),
        },
        "sin_respuesta": list(vigilancia.get("sin_respuesta") or []),
        "faltan": list(vigilancia.get("faltan") or []),
    }
    if vista["estado"] == "indexando" and not en_curso:
        vista["estado"] = "error" if idx.get("estado") == "fallido" else "ok"
    return vista


def _raiz_de(ruta: str, raices: list[str]) -> str | None:
    """Raíz de `raices` que contiene `ruta` (la más específica), o None."""
    mejor = None
    for raiz in raices:
        if ruta == raiz or ruta.startswith(raiz.rstrip("/") + "/"):
            if mejor is None or len(raiz) > len(mejor):
                mejor = raiz
    return mejor


def _diff_archivos(idx: dict, candidatos: list[str], raices_vistas: list[str]):
    """(altas, cambios, bajas) del disco frente a `idx["archivos"]`.

    Un «cambio» exige contenido distinto — mismo criterio que el reindexado: primero mtime y
    tamaño; después el hash. Tocar un archivo sin cambiar su contenido no dispara trabajo. Las
    bajas solo se cuentan bajo raíces vistas: una raíz ausente o que no responde conserva sus
    datos en el índice.
    """
    archivos = idx.get("archivos") or {}
    urls = set(idx.get("urls") or [])
    altas: list[str] = []
    cambios: list[str] = []
    for ruta in candidatos:
        registro = archivos.get(ruta)
        if not isinstance(registro, dict):
            altas.append(ruta)
            continue
        # Un registro con error solo se reintenta si el archivo cambió: un error persistente
        # (p. ej. demasiado grande) no debe lanzar un trabajo en cada pasada.
        try:
            st = os.stat(ruta)
        except OSError:
            continue
        if registro.get("mtime") == st.st_mtime_ns and registro.get("size") == st.st_size:
            continue
        try:
            hash_fichero = _hash_fichero(ruta)
        except OSError:
            continue
        if registro.get("hash") == hash_fichero:
            continue
        cambios.append(ruta)
    vistas = set(candidatos)
    bajas = [ruta for ruta in archivos
             if ruta not in vistas and ruta not in urls
             and _raiz_de(ruta, raices_vistas) is not None]
    return altas, cambios, bajas


def _job_de(coleccion_id: str) -> dict | None:
    mejor = None
    for t in trabajos.listar():
        if t.get("tipo") != TIPO_TRABAJO:
            continue
        if (t.get("meta") or {}).get("coleccion") != coleccion_id:
            continue
        if mejor is None or float(t.get("creado") or 0) > float(mejor.get("creado") or 0):
            mejor = t
    return mejor


def _reconciliar_trabajo(coleccion_id: str) -> None:
    """Marca como fallido un trabajo en curso cuyo proceso ya no vive (zombies).

    Se llama dentro de estado/consultar/borrar (bajo el cerrojo). No hace nada si el
    trabajo es válido o terminal.
    """
    trabajo = _job_de(coleccion_id)
    if trabajo is None:
        return
    if trabajo.get("estado") not in ("preparado", "en_curso", "cancelando"):
        return
    if trabajos.vivo(trabajo):
        return
    meta = dict(trabajo.get("meta") or {})
    meta["fase"] = "fallido"
    meta["paso"] = "proceso muerto"
    meta["error"] = {"codigo": "trabajador", "mensaje": "proceso muerto"}
    try:
        trabajos.actualizar(trabajo["id"], estado="fallido", meta=meta, mensaje="proceso muerto")
    except Exception:
        pass
    # La colección puede estar en 'indexando': reconciliar el índice también.
    idx = _leer_indice(coleccion_id)
    if isinstance(idx, dict) and idx.get("estado") == "indexando":
        idx["estado"] = "fallido"
        idx["actualizado"] = time.time()
        try:
            _guardar_indice(coleccion_id, idx)
        except Exception:
            pass


def _reindexar_documentos(coleccion_id: str, *, progreso=None, servicio=None, descargar=None,
                          conservar_ausentes: bool = False) -> dict:
    try:
        return _reindexar_documentos_inner(coleccion_id, progreso=progreso, servicio=servicio,
                                           descargar=descargar,
                                           conservar_ausentes=conservar_ausentes)
    except Exception as e:  # noqa: BLE001
        return {"estado": "fallido",
                "error": {"codigo": "ejecucion", "mensaje": f"el trabajo falló ({type(e).__name__})"},
                "hechos": 0, "total": 0,
                "archivos": {"total": 0, "indexados": 0, "con_error": 0, "fragmentos": 0},
                "errores": []}


def _reindexar_documentos_inner(coleccion_id: str, *, progreso=None, servicio=None, descargar=None,
                                conservar_ausentes: bool = False) -> dict:
    """Reindexado completo de la colección.

    Con `conservar_ausentes` (lo activa el trabajo que lanza `pasada_vigilancia`) cada raíz se
    sondea con `almacenamiento_config.estado_ruta` **antes** de tocarla: `FALTA` o `INACCESIBLE`
    se omiten sin `os.stat`/`os.walk` y su parte del índice (registros y fragmentos) se arrastra
    tal cual. `consultar` sigue con el comportamiento de siempre (`conservar_ausentes=False`).
    """
    idx = _leer_indice(coleccion_id)
    if not isinstance(idx, dict):
        return {"estado": "fallido", "error": {"codigo": "coleccion", "mensaje": "la colección no existe"},
                "hechos": 0, "total": 0,
                "archivos": {"total": 0, "indexados": 0, "con_error": 0, "fragmentos": 0},
                "errores": []}

    modelo_col = _modelo_de(idx)
    dim_col = _dimension_de(modelo_col)
    # Si cambió el modelo o la dimensión de la colección, reindexar sin mezclar vectores.
    frags_existentes = idx.get("fragmentos") or []
    espacio_inconsistente = (
        idx.get("dimension") is not None and idx.get("dimension") != dim_col
    ) or any(
        isinstance(f, dict) and isinstance(f.get("embedding"), list) and len(f["embedding"]) != dim_col
        for f in frags_existentes
    )
    if espacio_inconsistente:
        idx["archivos"] = {}
        idx["fragmentos"] = []

    rutas_sel = list(idx.get("rutas") or [])
    errores = []
    visto: set = set()
    candidatos: list = []
    ausentes: list[str] = []
    for raiz in rutas_sel:
        if conservar_ausentes:
            # Sonda previa obligatoria: nunca se entra en una raíz que falta o no responde
            # (un montaje colgado bloquearía el trabajador). Su parte del índice se conserva.
            estado_raiz, _real = _almac.estado_ruta(raiz)
            if estado_raiz != _almac.EXISTE:
                ausentes.append(raiz)
                if estado_raiz == _almac.INACCESIBLE:
                    errores.append(_error_archivo(raiz, "ruta",
                                                  "la ruta no responde; se conserva su parte del índice"))
                else:
                    errores.append(_error_archivo(raiz, "ruta",
                                                  "la ruta ya no existe; se conserva su parte del índice"))
                continue
        candidatos.extend(_descubrir_archivos(raiz, errores, visto))
    candidatos = list(dict.fromkeys(candidatos))

    urls_sel = list(idx.get("urls") or [])
    archivos_previos = (idx.get("archivos") or {})
    pendientes_url: list[str] = []
    total = len(candidatos) + len(urls_sel)
    hechos = 0
    archivos_nuevos: dict[str, dict] = {}
    fragmentos_nuevos: list[dict] = []
    pendientes: list[tuple] = []
    servicios_caidos = False
    indexados = 0

    def _avanzar():
        nonlocal hechos
        hechos += 1
        if progreso:
            progreso(hechos, total)

    for ruta in candidatos:
        try:
            st = os.stat(ruta)
        except OSError:
            errores.append(_error_archivo(ruta, "ruta", "no se pudo leer el archivo"))
            archivos_nuevos[ruta] = {"hash": None, "tipo": None, "bytes": None,
                                     "mtime": None, "size": None,
                                     "error": {"codigo": "ruta", "mensaje": "no se pudo leer el archivo"}}
            _avanzar()
            continue
        if st.st_size > MAX_ARCHIVO:
            errores.append(_error_archivo(ruta, "tamaño", f"archivo demasiado grande (máx {cantidades.disco(MAX_ARCHIVO)})"))
            archivos_nuevos[ruta] = {"hash": None, "tipo": None, "bytes": st.st_size,
                                     "mtime": st.st_mtime_ns, "size": st.st_size,
                                     "error": {"codigo": "tamaño", "mensaje": "archivo demasiado grande"}}
            _avanzar()
            continue
        mtime = st.st_mtime_ns
        size = st.st_size
        antiguo = (idx.get("archivos") or {}).get(ruta)
        if antiguo and _quedo_sin_servicio(antiguo):
            antiguo = None
        # Archivo sin cambios: arrastrar registro y fragmentos sin rehash ni re-extraer.
        if antiguo and antiguo.get("mtime") == mtime and antiguo.get("size") == size:
            archivos_nuevos[ruta] = antiguo
            for f in idx.get("fragmentos") or []:
                if f.get("ruta") == ruta:
                    fragmentos_nuevos.append(f)
            _avanzar()
            continue
        try:
            hash_fichero = _hash_fichero(ruta)
        except OSError:
            errores.append(_error_archivo(ruta, "ruta", "no se pudo leer el archivo"))
            archivos_nuevos[ruta] = {"hash": None, "tipo": None, "bytes": None,
                                     "mtime": mtime, "size": size,
                                     "error": {"codigo": "ruta", "mensaje": "no se pudo leer el archivo"}}
            _avanzar()
            continue
        # El contenido no cambió pese al mtime: arrastrar tal cual (los datos siguen siendo válidos).
        if antiguo and antiguo.get("hash") == hash_fichero:
            archivos_nuevos[ruta] = antiguo
            for f in idx.get("fragmentos") or []:
                if f.get("ruta") == ruta:
                    fragmentos_nuevos.append(f)
            _avanzar()
            continue
        pendientes.append((ruta, hash_fichero, st.st_size, mtime, size))

    for fuente in urls_sel:
        antiguo = archivos_previos.get(fuente)
        if antiguo is not None and not _quedo_sin_servicio(antiguo):
            # Una URL ya ingerida no se descarga otra vez al consultar: la frescura y la
            # recarga de páginas van aparte. Se arrastra el registro y sus fragmentos.
            archivos_nuevos[fuente] = antiguo
            for f in idx.get("fragmentos") or []:
                if f.get("ruta") == fuente:
                    fragmentos_nuevos.append(f)
            _avanzar()
        else:
            pendientes_url.append(fuente)

    from . import embeddings_servicio
    try:
        url = servicio or embeddings_servicio.en_marcha(modelo_col, _url_servicio)
        impedimento = None if _busq._loopback(url) else "la búsqueda por significado solo puede usar un servicio en este Mac"
    except embeddings_servicio.NoDisponible as e:
        impedimento = str(e)
    if impedimento:
        # El servicio es ilegítimo: no re-indexar pendientes; conservar el índice anterior.
        # Solo escribiriz el índice para un índice nuevo (sin archivos previos).
        if not archivos_previos:
            idx["archivos"] = archivos_nuevos
            idx["fragmentos"] = []
            idx["errores"] = list(errores)
            idx["actualizado"] = time.time()
            idx["estado"] = "fallido"
            _guardar_indice(coleccion_id, idx)
        return {"estado": "fallido",
                "error": {"codigo": "servicio", "mensaje": impedimento},
                "hechos": hechos, "total": total,
                "archivos": {"total": total, "indexados": 0, "con_error": len(errores), "fragmentos": len(fragmentos_nuevos)},
                "errores": list(errores)}

    for ruta, hash_fichero, tamaño, mtime, size in pendientes:
        try:
            tipo, texto, lineas = _extraer(ruta)
        except _ExtraccionError as e:
            errores.append(_error_archivo(ruta, e.codigo, e.mensaje))
            archivos_nuevos[ruta] = {"hash": hash_fichero, "tipo": None, "bytes": tamaño,
                                     "mtime": mtime, "size": size,
                                     "error": {"codigo": e.codigo, "mensaje": e.mensaje}}
            _avanzar()
            continue
        except Exception as e:  # noqa: BLE001
            errores.append(_error_archivo(ruta, "extraccion", f"no se pudo extraer el texto ({type(e).__name__})"))
            archivos_nuevos[ruta] = {"hash": hash_fichero, "tipo": None, "bytes": tamaño,
                                     "mtime": mtime, "size": size,
                                     "error": {"codigo": "extraccion", "mensaje": f"no se pudo extraer el texto ({type(e).__name__})"}}
            _avanzar()
            continue
        trozos = trocear(texto, lineas)
        if not trozos:
            errores.append(_error_archivo(ruta, "vacio", "el archivo no contiene texto extraíble"))
            archivos_nuevos[ruta] = {"hash": hash_fichero, "tipo": tipo, "bytes": tamaño,
                                     "mtime": mtime, "size": size,
                                     "error": {"codigo": "vacio", "mensaje": "el archivo no contiene texto extraíble"}}
            _avanzar()
            continue
        title = _title_de(ruta, tipo, texto)
        textos_chuncks = [t["texto"] for t in trozos]
        pares = [(title, t) for t in textos_chuncks]
        deadline = time.time() + TIMEOUT_S
        vectores = _embeddings_documentos_batch(url, pares, deadline, modelo_embed=modelo_col)
        if vectores is None or len(vectores) != len(textos_chuncks):
            errores.append(_error_archivo(ruta, "servicio", "la búsqueda por significado no respondió; inténtalo de nuevo más tarde"))
            archivos_nuevos[ruta] = {"hash": hash_fichero, "tipo": tipo, "bytes": tamaño,
                                     "mtime": mtime, "size": size,
                                     "title": title, "fragmentos": 0,
                                     "error": {"codigo": "servicio", "mensaje": "la búsqueda por significado no respondió"}}
            servicios_caidos = True
            # Conserva los fragmentos ANTERIORES — los datos previos siguen siendo válidos.
            for f in idx.get("fragmentos") or []:
                if f.get("ruta") == ruta:
                    fragmentos_nuevos.append(f)
            _avanzar()
            continue
        fragmentos = []
        for i, (t, emb) in enumerate(zip(trozos, vectores)):
            fragmentos.append({
                "ruta": ruta,
                "tipo": tipo,
                "linea": t["linea"],
                "pagina": t["pagina"],
                "indice": i,
                "texto": t["texto"],
                "embedding": emb,
                "hash_archivo": hash_fichero,
                "title": title,
            })
        fragmentos_nuevos.extend(fragmentos)
        archivos_nuevos[ruta] = {"hash": hash_fichero, "tipo": tipo, "bytes": tamaño,
                                 "mtime": mtime, "size": size,
                                 "title": title, "fragmentos": len(fragmentos), "error": None}
        indexados += 1
        _avanzar()

    for fuente in pendientes_url:
        try:
            descarga = (descargar or _descargar_url)(fuente)
        except _ExtraccionError as e:
            errores.append(_error_archivo(fuente, e.codigo, e.mensaje))
            archivos_nuevos[fuente] = {"hash": None, "tipo": None, "bytes": None,
                                       "mtime": None, "size": None, "url": fuente,
                                       "title": None, "obtenida": None,
                                       "error": {"codigo": e.codigo, "mensaje": e.mensaje}}
            _avanzar()
            continue
        except Exception as e:  # noqa: BLE001
            mensaje = f"no se pudo descargar la URL ({type(e).__name__})"
            errores.append(_error_archivo(fuente, "red", mensaje))
            archivos_nuevos[fuente] = {"hash": None, "tipo": None, "bytes": None,
                                       "mtime": None, "size": None, "url": fuente,
                                       "title": None, "obtenida": None,
                                       "error": {"codigo": "red", "mensaje": mensaje}}
            _avanzar()
            continue
        try:
            tipo, texto, titulo_pagina = _extraer_url(descarga)
        except _ExtraccionError as e:
            errores.append(_error_archivo(fuente, e.codigo, e.mensaje))
            archivos_nuevos[fuente] = {"hash": None, "tipo": None, "bytes": None,
                                       "mtime": None, "size": None, "url": fuente,
                                       "title": None, "obtenida": descarga.get("obtenida"),
                                       "error": {"codigo": e.codigo, "mensaje": e.mensaje}}
            _avanzar()
            continue
        except Exception as e:  # noqa: BLE001
            mensaje = f"no se pudo extraer el texto de la página ({type(e).__name__})"
            errores.append(_error_archivo(fuente, "extraccion", mensaje))
            archivos_nuevos[fuente] = {"hash": None, "tipo": None, "bytes": None,
                                       "mtime": None, "size": None, "url": fuente,
                                       "title": None, "obtenida": descarga.get("obtenida"),
                                       "error": {"codigo": "extraccion", "mensaje": mensaje}}
            _avanzar()
            continue
        trozos = trocear(texto)
        if not trozos:
            errores.append(_error_archivo(fuente, "vacio", "la página no contiene texto extraíble"))
            archivos_nuevos[fuente] = {"hash": None, "tipo": tipo, "bytes": None,
                                       "mtime": None, "size": None, "url": fuente,
                                       "title": None, "obtenida": descarga.get("obtenida"),
                                       "error": {"codigo": "vacio", "mensaje": "la página no contiene texto extraíble"}}
            _avanzar()
            continue
        title = _title_de_url(fuente, titulo_pagina, texto)
        pares = [(title, t["texto"]) for t in trozos]
        deadline = time.time() + TIMEOUT_S
        vectores = _embeddings_documentos_batch(url, pares, deadline, modelo_embed=modelo_col)
        if vectores is None or len(vectores) != len(trozos):
            errores.append(_error_archivo(fuente, "servicio", "la búsqueda por significado no respondió; inténtalo de nuevo más tarde"))
            archivos_nuevos[fuente] = {"hash": None, "tipo": tipo, "bytes": None,
                                       "mtime": None, "size": None, "url": fuente,
                                       "title": title, "obtenida": descarga.get("obtenida"),
                                       "fragmentos": 0,
                                       "error": {"codigo": "servicio", "mensaje": "la búsqueda por significado no respondió"}}
            servicios_caidos = True
            _avanzar()
            continue
        hash_fuente = hashlib.sha256(descarga.get("contenido") or b"").hexdigest()
        fragmentos = []
        for i, (t, emb) in enumerate(zip(trozos, vectores)):
            fragmentos.append({
                "ruta": fuente,
                "url": fuente,
                "origen": "url",
                "tipo": tipo,
                "linea": t["linea"],
                "pagina": t["pagina"],
                "indice": i,
                "texto": t["texto"],
                "embedding": emb,
                "hash_archivo": hash_fuente,
                "title": title,
            })
        fragmentos_nuevos.extend(fragmentos)
        archivos_nuevos[fuente] = {
            "hash": hash_fuente, "tipo": tipo,
            "bytes": len(descarga.get("contenido") or b""),
            "mtime": None, "size": len(texto), "title": title, "url": fuente,
            "obtenida": descarga.get("obtenida") or time.time(),
            "fragmentos": len(fragmentos), "error": None,
        }
        indexados += 1
        _avanzar()

    # Raíces que faltan o no responden: se arrastra su parte del índice tal cual (registros y
    # fragmentos), sin tocarlas. Hasta que la raíz vuelva o el usuario la quite, nada se pierde.
    if ausentes:
        for ruta, registro in archivos_previos.items():
            if ruta in archivos_nuevos or _raiz_de(ruta, ausentes) is None:
                continue
            archivos_nuevos[ruta] = registro
            for f in idx.get("fragmentos") or []:
                if f.get("ruta") == ruta:
                    fragmentos_nuevos.append(f)

    # Descartar fragmentos de archivos que ya no existen (subida parcial, borrado).
    actuales = set(archivos_nuevos)
    fragmentos_nuevos = [f for f in fragmentos_nuevos if f.get("ruta") in actuales]

    con_error = sum(1 for a in archivos_nuevos.values() if a.get("error"))
    total_indexados = sum(1 for a in archivos_nuevos.values() if not a.get("error"))

    # Nada que reindexar Y nada borrado: el índice anterior queda intacto.
    previos = (idx.get("archivos") or {})
    archivos_sincronizados = (set(previos) == set(archivos_nuevos) and not pendientes and not pendientes_url)
    if archivos_sincronizados and not pendientes and not pendientes_url:
        return {"estado": "completado", "error": None,
                "hechos": hechos, "total": total,
                "archivos": {"total": total, "indexados": total_indexados,
                             "con_error": con_error, "fragmentos": len(fragmentos_nuevos)},
                "errores": list(errores)}

    if servicios_caidos and indexados == 0:
        # Servicio caído y nada indexado: conservar el índice anterior intacto,
        # salvo que sea un índice nuevo (sin archivos previos).
        if not archivos_previos:
            idx["archivos"] = archivos_nuevos
            idx["fragmentos"] = []
            idx["errores"] = list(errores)
            idx["actualizado"] = time.time()
            idx["estado"] = "fallido"
            _guardar_indice(coleccion_id, idx)
        return {"estado": "fallido",
                "error": {"codigo": "servicio", "mensaje": "la búsqueda por significado no respondió; inténtalo de nuevo más tarde"},
                "hechos": hechos, "total": total,
                "archivos": {"total": total, "indexados": 0, "con_error": con_error, "fragmentos": len(fragmentos_nuevos)},
                "errores": list(errores)}

    # El conjunto de archivos cambió (o algún archivo está pendiente de reindexar): escribir.
    idx["archivos"] = archivos_nuevos
    idx["fragmentos"] = fragmentos_nuevos
    idx["modelo_embed"] = modelo_col
    idx["dimension"] = dim_col
    idx["errores"] = list(errores)
    idx["actualizado"] = time.time()
    idx["estado"] = "listo"
    _guardar_indice(coleccion_id, idx)

    return {"estado": "completado", "error": None,
            "hechos": hechos, "total": total,
            "archivos": {"total": total, "indexados": total_indexados,
                         "con_error": con_error, "fragmentos": len(fragmentos_nuevos)},
            "errores": list(errores)}


# ─────────────────────────── Trabajo ───────────────────────────

def _progreso_trabajo(job_id: str, hechos: int, total: int):
    try:
        t = trabajos.leer(job_id)
    except ValueError:
        return
    if not isinstance(t, dict):
        return
    meta = dict(t.get("meta") or {})
    meta["progreso"] = {"hechos": hechos, "total": total}
    try:
        trabajos.actualizar(job_id, meta=meta)
    except ValueError:
        pass


def _lanzar_trabajador(job_id: str, coleccion_id: str):
    entorno = {
        **os.environ,
        "PATH": rutas.PATH_COMPLETO,
        "PYTHONPATH": os.pathsep.join(
            p for p in (os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
                        os.environ.get("PYTHONPATH")) if p),
    }
    entorno.pop("GESTOR_TEST_INTERNO", None)
    return subprocess.Popen(
        [*rutas.orden_python("gestor_modelos.documentos", coleccion_id, job_id)],
        stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
        cwd=rutas.cwd_seguro(), env=entorno, start_new_session=True)


def _cerrar_trabajo(job_id: str, meta: dict, resultado: dict):
    meta = dict(meta or {})
    error = resultado.get("error")
    exitoso = resultado.get("estado") == "completado"
    meta["fase"] = "completado" if exitoso else "fallido"
    meta["paso"] = (error or {}).get("mensaje") or resultado.get("estado") or "?"
    meta["progreso"] = {"hechos": resultado.get("hechos", 0), "total": resultado.get("total", 0)}
    meta["errores"] = list(resultado.get("errores") or [])
    meta["error"] = error
    try:
        trabajos.actualizar(job_id, estado="completado" if exitoso else "fallido",
                            meta=meta, mensaje=meta["paso"] or "")
    except ValueError:
        pass


def crear(entrada, *, ejecutar=None, lanzar=None) -> dict:
    """Valida la entrada y registra (y, en producción, lanza) el trabajo de indexado.

    `ejecutar` (opcional, inyectable): callable(coleccion_id, progreso_cb) -> resultado.
    Sin `ejecutar`, producción lanza el hijo controlado `python -m gestor_modelos.documentos`.
    """
    if not isinstance(entrada, dict):
        return _error("entrada", "la entrada debe ser un objeto JSON")
    rutas_raw = entrada.get("rutas")
    urls_raw = entrada.get("urls")
    if rutas_raw is None:
        rutas_raw = []
    if urls_raw is None:
        urls_raw = []
    if not isinstance(rutas_raw, list):
        return _error("entrada", "rutas debe ser una lista", "rutas")
    if not isinstance(urls_raw, list):
        return _error("entrada", "urls debe ser una lista", "urls")
    if not rutas_raw and not urls_raw:
        return _error("entrada", "la entrada debe traer al menos una ruta o una URL", "rutas")
    if len(rutas_raw) > MAX_RUTAS:
        return _error("entrada", f"rutas admite máximo {MAX_RUTAS} entradas", "rutas")
    if len(urls_raw) > MAX_URLS:
        return _error("entrada", f"urls admite máximo {MAX_URLS} entradas", "urls")
    rutas_lista = []
    for r in rutas_raw:
        if not isinstance(r, str) or not r.strip():
            return _error("entrada", "cada ruta debe ser un texto no vacío", "rutas")
        p = r.strip()
        if len(p) > MAX_ROOT:
            return _error("entrada", "ruta demasiado larga", "rutas")
        rutas_lista.append(p)
    nombre = entrada.get("nombre")
    if nombre is not None:
        if not isinstance(nombre, str) or len(nombre.strip()) > MAX_NOMBRE:
            return _error("entrada", "nombre no válido", "nombre")
        nombre = nombre.strip() or None
    vigilancia = None
    vigilancia_raw = entrada.get("vigilancia")
    if vigilancia_raw is not None:
        if not isinstance(vigilancia_raw, dict):
            return _error("entrada", "vigilancia debe ser un objeto JSON", "vigilancia")
        activa = vigilancia_raw.get("activa", True)
        if not isinstance(activa, bool):
            return _error("entrada", "vigilancia.activa debe ser booleano", "vigilancia")
        intervalo = vigilancia_raw.get("intervalo_s", VIGILANCIA_INTERVALO_DEFECTO)
        if isinstance(intervalo, bool) or not isinstance(intervalo, int):
            return _error("entrada", "vigilancia.intervalo_s debe ser un entero", "vigilancia")
        if intervalo < VIGILANCIA_INTERVALO_MINIMO:
            return _error("entrada",
                          f"vigilancia.intervalo_s admite un mínimo de {VIGILANCIA_INTERVALO_MINIMO} segundos",
                          "vigilancia")
        vigilancia = {
            "activa": activa,
            "intervalo_s": intervalo,
            "ultima": None,
            "estado": "pendiente",
            "cambios": {"altas": 0, "cambios": 0, "bajas": 0},
            "sin_respuesta": [],
            "faltan": [],
        }
    modelo_raw = entrada.get("modelo_embed")
    if modelo_raw is not None:
        if not isinstance(modelo_raw, str) or _normalizar_modelo_embed(modelo_raw) not in DIMENSIONES_POR_MODELO:
            return _error("entrada", "modelo_embed no válido", "modelo_embed")
        modelo_col = _normalizar_modelo_embed(modelo_raw)
    else:
        modelo_col = _modelo_por_omision()
        if not _disponible(modelo_col):
            return _error("sin_modelo", idioma.texto("embeddings_sin_instalar"))

    urls_ok, err_urls = _validar_urls(urls_raw) if urls_raw else ([], None)
    if err_urls:
        return {
            "version_contrato": VERSION_CONTRATO, "estado": "error",
            "error": {"codigo": err_urls[0]["codigo"], "mensaje": err_urls[0]["mensaje"], "campo": "urls"},
            "errores": err_urls,
        }

    rutas_ok, err = _validar_rutas_raiz(rutas_lista)
    if err:
        return {
            "version_contrato": VERSION_CONTRATO, "estado": "error",
            "error": {"codigo": err[0]["codigo"], "mensaje": err[0]["mensaje"], "campo": "rutas"},
            "errores": err,
        }

    if entrada.get("solo_visibles") is True and any(map(_oculta, rutas_ok)):
        return _error("oculta", "esa carpeta está oculta: elígela en Brida si quieres usarla", "rutas")

    if nombre is None and urls_ok:
        nombre = _nombre_de_urls(urls_ok)

    candidatos, err = _descubrir_con_topes(rutas_ok)
    if candidatos is None:
        return {"version_contrato": VERSION_CONTRATO, "estado": "error",
                "error": {"codigo": err[0]["codigo"], "mensaje": err[0]["mensaje"], "campo": "rutas"},
                "errores": err}
    # Errores de descubrimiento no-tope (enlace interior de la raíz) no bloquean: se
    # registran en el índice y en el trabajo, como cualquier error por archivo.

    coleccion_id = _nuevo_id()
    idx = {
        "version": 1,
        "id": coleccion_id,
        "nombre": nombre,
        "modelo_embed": modelo_col,
        "dimension": _dimension_de(modelo_col),
        "creado": time.time(),
        "actualizado": time.time(),
        "estado": "indexando",
        "rutas": list(rutas_ok),
        "urls": list(urls_ok),
        "archivos": {},
        "fragmentos": [],
        "errores": [],
    }
    # La vigilancia solo tiene efecto con raíces locales: una colección de solo URL no se barre.
    if vigilancia is not None and rutas_ok:
        idx["vigilancia"] = vigilancia
    with _cerrojo_coleccion(coleccion_id):
        _guardar_indice(coleccion_id, idx)

        meta = {"coleccion": coleccion_id, "rutas": list(rutas_ok), "urls": list(urls_ok),
                "fase": "aceptado", "paso": "en cola", "progreso": {"hechos": 0, "total": 0}}
        t = trabajos.registrar(TIPO_TRABAJO, meta)
        job_id = t["id"]

        if ejecutar is not None:
            trabajos.iniciar(job_id, pid=os.getpid())
            try:
                resultado = ejecutar(coleccion_id, lambda hechos, total: _progreso_trabajo(job_id, hechos, total))
            except Exception as e:  # noqa: BLE001
                resultado = {"estado": "fallido", "error": {"codigo": "ejecucion", "mensaje": f"el trabajo falló ({type(e).__name__})"},
                            "hechos": 0, "total": 0,
                            "archivos": {"total": 0, "indexados": 0, "con_error": 0, "fragmentos": 0}, "errores": []}
            meta_cierre = dict(trabajos.leer(job_id).get("meta") or {})
            _cerrar_trabajo(job_id, meta_cierre, resultado)
            idx_final = _leer_indice(coleccion_id)
            if resultado.get("estado") != "completado":
                return {"version_contrato": VERSION_CONTRATO, "estado": "error",
                        "error": resultado.get("error") or {"codigo": "trabajador", "mensaje": "el trabajo falló"},
                        "job_id": job_id,
                        "coleccion": {"id": coleccion_id, "nombre": nombre,
                                      "rutas": list(rutas_ok), "urls": list(urls_ok),
                                      "estado": idx_final.get("estado") if idx_final else "indexando"},
                        "errores": list(resultado.get("errores") or [])}
            return {
                "version_contrato": VERSION_CONTRATO, "estado": "ok",
                "error": None,
                "job_id": job_id,
                "coleccion": {"id": coleccion_id, "nombre": nombre,
                              "rutas": list(rutas_ok), "urls": list(urls_ok),
                              "estado": idx_final.get("estado") if idx_final else "indexando"},
                "progreso": {"hechos": resultado.get("hechos", 0), "total": resultado.get("total", 0)},
                "errores": list(resultado.get("errores") or []),
            }

        try:
            proc = (lanzar or _lanzar_trabajador)(job_id, coleccion_id)
            trabajos.iniciar(job_id, pid=proc.pid)
        except Exception as e:  # noqa: BLE001
            meta_error = {"coleccion": coleccion_id, "fase": "fallido", "paso": "fallo",
                          "error": {"codigo": "trabajador", "mensaje": f"no se pudo lanzar el trabajo ({type(e).__name__})"}}
            try:
                trabajos.actualizar(job_id, estado="fallido", meta=meta_error, mensaje=meta_error["error"]["mensaje"])
            except ValueError:
                pass
            return {"version_contrato": VERSION_CONTRATO, "estado": "error",
                    "error": {"codigo": "trabajador", "mensaje": f"no se pudo lanzar el trabajo ({type(e).__name__})"},
                    "job_id": job_id,
                    "coleccion": {"id": coleccion_id, "nombre": nombre,
                                  "rutas": list(rutas_ok), "urls": list(urls_ok),
                                  "estado": "fallido"}}
        return {"version_contrato": VERSION_CONTRATO, "estado": "ok", "error": None,
                "job_id": job_id,
                "coleccion": {"id": coleccion_id, "nombre": nombre,
                              "rutas": list(rutas_ok), "urls": list(urls_ok),
                              "estado": "indexando"},
                "progreso": {"hechos": 0, "total": 0}}


def listar() -> dict:
    """Lista colecciones del gestor (para el verbo `listar`)."""
    carpeta = _dir_colecciones()
    colecciones = []
    if os.path.isdir(carpeta):
        for nombre in sorted(os.listdir(carpeta)):
            if not re.fullmatch(r"[A-Za-z0-9_-]{1,64}", nombre):
                continue
            idx = _leer_indice(nombre)
            if not isinstance(idx, dict):
                continue
            archivos = idx.get("archivos") or {}
            indexados = sum(1 for a in archivos.values() if not a.get("error"))
            con_error = sum(1 for a in archivos.values() if a.get("error"))
            registro = {
                "id": idx.get("id"),
                "nombre": idx.get("nombre"),
                "estado": idx.get("estado"),
                "modelo_embed": _normalizar_modelo_embed(idx.get("modelo_embed")),
                "dimension": idx.get("dimension") or _dimension_de(idx.get("modelo_embed")),
                "creado": idx.get("creado"),
                "actualizado": idx.get("actualizado"),
                "rutas": list(idx.get("rutas") or []),
                "urls": list(idx.get("urls") or []),
                "archivos": {"total": len(archivos), "indexados": indexados, "con_error": con_error,
                             "fragmentos": len(idx.get("fragmentos") or [])},
            }
            trabajo = _job_de(nombre)
            en_curso = bool(trabajo is not None
                            and trabajo.get("estado") in ("preparado", "en_curso", "cancelando")
                            and trabajos.vivo(trabajo))
            vigilancia = _vigilancia_publica(idx, en_curso=en_curso)
            if vigilancia is not None:
                registro["vigilancia"] = vigilancia
            colecciones.append(registro)
    return {"version_contrato": VERSION_CONTRATO, "estado": "ok", "error": None,
            "colecciones": colecciones}


def estado(coleccion_id: str) -> dict:
    if not re.fullmatch(r"[A-Za-z0-9_-]{1,64}", str(coleccion_id or "")):
        return _error("coleccion", "identificador de colección inválido")
    with _cerrojo_coleccion(coleccion_id):
        _reconciliar_trabajo(coleccion_id)
        idx = _leer_indice(coleccion_id)
        if not isinstance(idx, dict):
            return _error("coleccion", "la colección no existe")

        trabajo = _job_de(coleccion_id)
        meta = dict((trabajo or {}).get("meta") or {})
        trabajo_vivo = (trabajo is not None and trabajo.get("estado") in ("preparado", "en_curso", "cancelando")
                        and trabajos.vivo(trabajo))
        progreso = dict(meta.get("progreso") or {})
        errores = list(meta.get("errores") or idx.get("errores") or [])
        archivos = idx.get("archivos") or {}
        indexados = sum(1 for a in archivos.values() if not a.get("error"))
        con_error = sum(1 for a in archivos.values() if a.get("error"))
        estado_col = "indexando" if trabajo_vivo else idx.get("estado", "listo")
        coleccion = {
            "id": idx.get("id"),
            "nombre": idx.get("nombre"),
            "estado": estado_col,
            "modelo_embed": _normalizar_modelo_embed(idx.get("modelo_embed")),
            "dimension": idx.get("dimension") or _dimension_de(idx.get("modelo_embed")),
            "creado": idx.get("creado"),
            "actualizado": idx.get("actualizado"),
            "rutas": list(idx.get("rutas") or []),
            "urls": list(idx.get("urls") or []),
        }
        vigilancia = _vigilancia_publica(idx, en_curso=trabajo_vivo)
        if vigilancia is not None:
            coleccion["vigilancia"] = vigilancia
        return {
            "version_contrato": VERSION_CONTRATO, "estado": "ok", "error": None,
            "coleccion": coleccion,
            "trabajo": {"id": trabajo.get("id"), "estado": trabajo.get("estado"),
                        "paso": meta.get("paso") or ""} if trabajo else None,
            "progreso": {"hechos": int(progreso.get("hechos", 0) or 0), "total": int(progreso.get("total", 0) or 0)},
            "archivos": {"total": len(archivos), "indexados": indexados, "con_error": con_error,
                         "fragmentos": len(idx.get("fragmentos") or [])},
            "errores": errores,
        }


def consultar(coleccion_id: str, consulta: str, k=5, *, servicio=None) -> dict:
    if not re.fullmatch(r"[A-Za-z0-9_-]{1,64}", str(coleccion_id or "")):
        return _error("coleccion", "identificador de colección inválido")
    if not isinstance(consulta, str) or not consulta.strip():
        return _error("entrada", "consulta ausente o vacía", "consulta")
    consulta = consulta.strip()
    if len(consulta) > MAX_CONSULTA:
        return _error("entrada", f"consulta demasiado larga (máx {MAX_CONSULTA} caracteres)", "consulta")
    if isinstance(k, bool) or not isinstance(k, int):
        return _error("entrada", "k debe ser un entero", "k")
    if not 1 <= k <= MAX_K:
        k = min(MAX_K, max(1, k))
    with _cerrojo_coleccion(coleccion_id):
        _reconciliar_trabajo(coleccion_id)
        idx = _leer_indice(coleccion_id)
        if not isinstance(idx, dict):
            return _error("coleccion", "la colección no existe")

        trabajo = _job_de(coleccion_id)
        if trabajo is not None and trabajo.get("estado") in ("preparado", "en_curso", "cancelando"):
            if trabajos.vivo(trabajo):
                return _error("indexando", "la colección aún está indexándose; consulte de nuevo cuando termine")
            # trabajo muerto: _reconciliar_trabajo lo marcó fallido — se procede

        modelo_col = _modelo_de(idx)
        from . import embeddings_servicio
        try:
            url = servicio or embeddings_servicio.en_marcha(modelo_col, _url_servicio)
        except embeddings_servicio.NoDisponible as e:
            return _error("servicio", str(e))
        if not _busq._loopback(url):
            return _error("servicio", "la búsqueda por significado solo puede usar un servicio en este Mac")

        # `consultar` conserva el reindexado de siempre: las raíces muertas siguen descartándose
        # aquí (la vigilancia no cambia esta vía; la conservación es del trabajo que lanza la
        # vigilancia).
        resultado = _reindexar_documentos(coleccion_id, servicio=url, conservar_ausentes=False)
        idx = _leer_indice(coleccion_id) or idx
        if resultado.get("error") and resultado["error"].get("codigo") == "servicio":
            return _error("servicio", "la búsqueda por significado no respondió; inténtalo de nuevo más tarde")

        deadline = time.time() + TIMEOUT_S
        consulta_vec = _embeddings_consulta(url, consulta, deadline, modelo_embed=modelo_col)
        if consulta_vec is None:
            return _error("servicio", "la búsqueda por significado no respondió; inténtalo de nuevo más tarde")

        puntados = []
        for f in idx.get("fragmentos") or []:
            emb = f.get("embedding")
            if not isinstance(emb, list) or not emb:
                continue
            puntados.append((_cosine(consulta_vec, emb), f))
        puntados = [(p, f) for p, f in puntados if p >= UMBRAL_MINIMO]
        puntados.sort(key=lambda x: -x[0])
        resultados = []
        for puntuacion, f in puntados[:k]:
            ruta = f.get("ruta") or ""
            origen_url = f.get("url")
            if origen_url:
                archivo = f.get("title") or urllib.parse.urlsplit(origen_url).hostname or origen_url
            else:
                archivo = os.path.basename(ruta)
            resultados.append({
                "archivo": archivo,
                "ruta": ruta,
                **({"url": origen_url} if origen_url else {}),
                "tipo": f.get("tipo"),
                "pagina": f.get("pagina"),
                "linea": f.get("linea"),
                "indice": f.get("indice"),
                "fragmento": f.get("texto"),
                "puntuacion": round(float(puntuacion), 4),
                "title": f.get("title"),
            })
        return {
            "version_contrato": VERSION_CONTRATO, "estado": "ok", "error": None,
            "coleccion": {"id": idx.get("id"), "nombre": idx.get("nombre")},
            "resultados": resultados,
            "total": len(resultados),
            "errores": list(resultado.get("errores") or []),
        }


def pasada_vigilancia(coleccion_id: str | None = None, *, ahora: float | None = None,
                      ejecutar=None, lanzar=None) -> dict:
    """Barre las carpetas observadas y reindexa solo lo que cambió.

    Sin `coleccion_id` recorre todas las colecciones con `vigilancia.activa`. Cada una respeta su
    intervalo, se salta si ya hay un trabajo vivo y sondea cada raíz con
    `almacenamiento_config.estado_ruta` **antes** de tocarla: nunca entra en un montaje colgado.
    Una raíz que falta o no responde conserva su índice y se reintenta en la pasada siguiente.
    Si hay altas, cambios o bajas registra el trabajo `indexar_documentos` de siempre — el
    trabajador ya arrastra los archivos intactos y descarta los borrados — y le pide conservar el
    índice de las raíces que faltan o no responden, que vuelve a sondar antes de tocarlas.

    `ejecutar` (opcional, pruebas) ejecuta el trabajo en proceso, con la misma costura que
    `crear`; sin él, producción lanza el hijo controlado. Idempotente por colección: el cerrojo
    `_cerrojo_coleccion` serializa la pasada con crear/estado/consultar/borrar.
    """
    if coleccion_id is not None:
        if not re.fullmatch(r"[A-Za-z0-9_-]{1,64}", str(coleccion_id or "")):
            return _error("coleccion", "identificador de colección inválido")
        ids = [str(coleccion_id)]
    else:
        ids = _ids_colecciones()
    instante = time.time() if ahora is None else float(ahora)
    filas = []
    for cid in ids:
        try:
            fila = _pasada_vigilancia_una(cid, instante, ejecutar=ejecutar, lanzar=lanzar)
        except Exception as e:  # noqa: BLE001
            fila = {"id": cid, "revisada": False, "altas": 0, "cambios": 0, "bajas": 0,
                    "trabajo_id": None, "estado": "error", "sin_respuesta": [], "faltan": [],
                    "error": {"codigo": "ejecucion", "mensaje": f"la pasada falló ({type(e).__name__})"}}
        if fila is not None:
            filas.append(fila)
    return {"version_contrato": VERSION_CONTRATO, "estado": "ok", "error": None,
            "colecciones": filas}


def _pasada_vigilancia_una(cid: str, instante: float, *, ejecutar=None, lanzar=None) -> dict | None:
    with _cerrojo_coleccion(cid):
        _reconciliar_trabajo(cid)
        idx = _leer_indice(cid)
        if not isinstance(idx, dict):
            return None
        vigilancia = idx.get("vigilancia")
        if not isinstance(vigilancia, dict) or not vigilancia.get("activa"):
            return None
        base = {"id": idx.get("id") or cid, "revisada": False,
                "altas": 0, "cambios": 0, "bajas": 0, "trabajo_id": None,
                "estado": "sin_cambios", "sin_respuesta": [], "faltan": []}
        intervalo = int(vigilancia.get("intervalo_s") or VIGILANCIA_INTERVALO_DEFECTO)
        ultima = vigilancia.get("ultima")
        if isinstance(ultima, (int, float)) and not isinstance(ultima, bool) \
                and instante - float(ultima) < intervalo:
            base["estado"] = "esperando"
            return base
        trabajo = _job_de(cid)
        if (trabajo is not None and trabajo.get("estado") in ("preparado", "en_curso", "cancelando")
                and trabajos.vivo(trabajo)):
            base["estado"] = "indexando"
            return base

        vistas: list[str] = []
        sin_respuesta: list[str] = []
        faltan: list[str] = []
        for raiz in list(idx.get("rutas") or []):
            estado_ruta, real = _almac.estado_ruta(raiz)
            if estado_ruta == _almac.INACCESIBLE:
                sin_respuesta.append(raiz)
            elif estado_ruta == _almac.FALTA:
                faltan.append(raiz)
            else:
                vistas.append(real or raiz)
        vigilancia["ultima"] = instante
        vigilancia["sin_respuesta"] = sin_respuesta
        vigilancia["faltan"] = faltan
        base["sin_respuesta"] = sin_respuesta
        base["faltan"] = faltan
        base["revisada"] = True

        if not vistas:
            vigilancia["estado"] = "no_responde" if sin_respuesta else "falta"
            base["estado"] = vigilancia["estado"]
            _guardar_indice(cid, idx)
            return base

        candidatos, errores = _descubrir_con_topes(vistas)
        if candidatos is None:
            vigilancia["estado"] = "error"
            base["estado"] = "error"
            base["error"] = errores[0] if errores else {
                "codigo": "limite", "mensaje": "la colección supera los topes de descubrimiento"}
            _guardar_indice(cid, idx)
            return base

        altas, cambios, bajas = _diff_archivos(idx, candidatos, vistas)
        conteos = {"altas": len(altas), "cambios": len(cambios), "bajas": len(bajas)}
        vigilancia["cambios"] = dict(conteos)
        base.update(conteos)
        if not any(conteos.values()):
            vigilancia["estado"] = "sin_cambios"
            base["estado"] = "sin_cambios"
            _guardar_indice(cid, idx)
            return base

        # Hay diferencias: el trabajador existente reindexa solo lo cambiado. Se le pide conservar
        # el índice de las raíces que faltan o no responden (las sondea otra vez antes de tocarlas).
        vigilancia["estado"] = "indexando"
        _guardar_indice(cid, idx)
        meta = {"coleccion": cid, "rutas": list(idx.get("rutas") or []),
                "urls": list(idx.get("urls") or []), "fase": "aceptado",
                "paso": "vigilancia", "progreso": {"hechos": 0, "total": 0},
                "conservar_ausentes": True,
                "raices_ausentes": sin_respuesta + faltan}
        job_id = trabajos.registrar(TIPO_TRABAJO, meta)["id"]
        base["trabajo_id"] = job_id
        if ejecutar is not None:
            trabajos.iniciar(job_id, pid=os.getpid())
            try:
                resultado = ejecutar(cid, lambda hechos, total: _progreso_trabajo(job_id, hechos, total))
            except Exception as e:  # noqa: BLE001
                resultado = {"estado": "fallido",
                             "error": {"codigo": "ejecucion",
                                       "mensaje": f"el trabajo falló ({type(e).__name__})"},
                             "hechos": 0, "total": 0, "errores": []}
            meta_cierre = dict((trabajos.leer(job_id) or {}).get("meta") or {})
            _cerrar_trabajo(job_id, meta_cierre, resultado)
            actual = _leer_indice(cid) or idx
            vig_actual = actual.get("vigilancia") if isinstance(actual.get("vigilancia"), dict) else vigilancia
            vig_actual["estado"] = "ok" if resultado.get("estado") == "completado" else "error"
            actual["vigilancia"] = vig_actual
            try:
                _guardar_indice(cid, actual)
            except Exception:
                pass
            base["estado"] = vig_actual["estado"]
        else:
            try:
                proc = (lanzar or _lanzar_trabajador)(job_id, cid)
                trabajos.iniciar(job_id, pid=proc.pid)
            except Exception as e:  # noqa: BLE001
                meta_error = dict(meta)
                meta_error.update({"fase": "fallido", "paso": "fallo",
                                   "error": {"codigo": "trabajador",
                                             "mensaje": f"no se pudo lanzar el trabajo ({type(e).__name__})"}})
                try:
                    trabajos.actualizar(job_id, estado="fallido", meta=meta_error,
                                        mensaje=meta_error["error"]["mensaje"])
                except ValueError:
                    pass
                vigilancia["estado"] = "error"
                _guardar_indice(cid, idx)
                base["estado"] = "error"
            else:
                base["estado"] = "indexando"
        return base


def borrar(coleccion_id: str) -> dict:
    if not re.fullmatch(r"[A-Za-z0-9_-]{1,64}", str(coleccion_id or "")):
        return _error("coleccion", "identificador de colección inválido")
    with _cerrojo_coleccion(coleccion_id):
        _reconciliar_trabajo(coleccion_id)
        idx = _leer_indice(coleccion_id)
        if not isinstance(idx, dict):
            return _error("coleccion", "la colección no existe")
        trabajo = _job_de(coleccion_id)
        if trabajo is not None and trabajo.get("estado") in ("preparado", "en_curso", "cancelando"):
            if trabajos.vivo(trabajo):
                return _error("indexando", "no se puede borrar una colección que aún se está indexando")
            # zombi reconciled: se procede
        try:
            carpeta = _dir_coleccion(coleccion_id)
        except ValueError:
            return _error("coleccion", "identificador de colección inválido")
        shutil.rmtree(carpeta, ignore_errors=True)
        return {
            "version_contrato": VERSION_CONTRATO, "estado": "ok", "error": None,
            "coleccion": {"id": idx.get("id"), "nombre": idx.get("nombre")},
            "eliminado": True,
        }


# ─────────────────────────── Worker hijo ───────────────────────────

def _main():
    if len(sys.argv) != 3:
        return 2
    coleccion_id, job_id = sys.argv[1], sys.argv[2]

    def progreso(hechos, total):
        _progreso_trabajo(job_id, hechos, total)

    with _cerrojo_coleccion(coleccion_id):
        try:
            t = trabajos.leer(job_id) or {}
        except ValueError:
            t = {}
        meta = dict(t.get("meta") or {})
        # La vigilancia pide conservar el índice de las raíces que faltan o no responden; el
        # resto de trabajos (`crear`) mantienen el reindexado de siempre.
        resultado = _reindexar_documentos(coleccion_id, progreso=progreso,
                                          conservar_ausentes=bool(meta.get("conservar_ausentes")))
        try:
            _cerrar_trabajo(job_id, meta, resultado)
        except ValueError:
            # trabajo borrado a propósito: no rompemos el estado de la colección
            pass
    return 0 if resultado.get("estado") == "completado" else 1


if __name__ == "__main__":
    raise SystemExit(_main())
