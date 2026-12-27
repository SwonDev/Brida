"""Buscar en Internet y leer páginas desde este Mac, para el chat y el Asistente, sin clave ni cuenta.

Contrato JSON (versión 1), en una línea por la entrada estándar de `busqueda-web --json-stdin`:

    {"version_contrato": 1, "operacion": "estado", "consulta": "…"}
    {"version_contrato": 1, "operacion": "ajustar", "activa": true, "avisado": true}
    {"version_contrato": 1, "operacion": "buscar", "consulta": "…"}
    {"version_contrato": 1, "operacion": "comprobar", "direccion": "https://…"}
    {"version_contrato": 1, "operacion": "leer", "direccion": "https://…", "busca": "…", "con_permiso": "servidor"}

Viene apagada. Este módulo es la única puerta: con Internet apagado, nada de aquí abre una conexión, lo pida quien lo
pida. Encenderlo la primera vez exige `avisado`, que dice que la persona ha leído qué se envía y a quién. Quien lo encendió
cuando solo estaba Exa no aceptó a los demás: `avisado` vuelve a ser falso y se sigue solo con Exa y sin abrir páginas. Si
Exa falla, la app enseña el aviso de ahora y, aceptado, repite la búsqueda.

**Buscar.** Se abre la página de resultados de DuckDuckGo en un WebKit de este Mac (`navegador/brida-navegador.swift`). A la
vez se pregunta a las fuentes con API pública de lo que trate la consulta (`FUENTES`) y se mezcla todo. Si DuckDuckGo no
contesta, van por orden los de refuerzo (`BUSCADORES`), que tienen cupo. El que falla pasa al final durante un rato.
`proveedor` dice quién contestó. Si la consulta trae enlaces, se leen esas páginas y no se pregunta a ningún buscador.

**Leer.** La página se pide directamente a su servidor: no hay intermediario ni cupo. Solo direcciones públicas, sin
cookies. `leer` sin `con_permiso` da únicamente lo que ya se leyó con él hace poco: así se sigue leyendo sin salir otra vez.

A cada sitio va solo lo suyo, sin cabeceras que digan quién pregunta. Todo lo que vuelve es texto ajeno: sale de aquí sin
las marcas con las que un modelo separa los turnos.
"""
from __future__ import annotations

import html
import html.parser
import http.client
import ipaddress
import json
import os
import re
import socket
import ssl
import subprocess
import textwrap
import threading
import time
import unicodedata
import urllib.error
import urllib.parse
import urllib.request
import xml.etree.ElementTree as ET
import zlib
from collections.abc import Callable, Iterable
from functools import partial
from itertools import zip_longest
from typing import Any, NamedTuple

from . import idioma, rutas, texto_ajeno, util

VERSION = 1
URL = "https://mcp.exa.ai/mcp"
URL_PARALLEL = "https://mcp.parallel.ai/mcp"
URL_DUCKDUCKGO = "https://html.duckduckgo.com/html/"
AJUSTES = rutas._p(f"{rutas.H}/.config/modelos-locales/busqueda-web.json", "busqueda-web.json")

# Qué aviso aceptó la persona. El 1 nombraba solo a Exa; si cambia a quién se envía, sube.
AVISO = 2

MAX_ENTRADA = 8 * 1024
MAX_CONSULTA = 400
MAX_RESULTADOS = 5
MAX_FRAGMENTO = 1_200
MAX_BYTES = 2 * 1024 * 1024
# Todo junto cabe en los 30 s que espera el Asistente y los 40 de la app.
PLAZO_TOTAL_S = 22
PLAZO_PAGINAS_S = 5
DESCANSO_LIMITE_S = 15 * 60
DESCANSO_FALLO_S = 2 * 60
OPERACIONES = ("estado", "ajustar", "buscar", "comprobar", "leer")
AGENTE = "web-search-client/1.0"

MAX_PAGINAS = 3
FRAGMENTO_CORTO = 400
MAX_TEXTO_PAGINA = 2_000
MAX_BYTES_PAGINA = 512 * 1024
MAX_ENLACES_PEGADOS = 3
MAX_TEXTO_PEGADOS = 12_000
PLAZO_LEER_S = 15
MAX_BYTES_LEER = 3 * 1024 * 1024
# Hasta donde llega `desde` en el Asistente.
MAX_TEXTO_LEER = 100_000
MAX_TEXTO_BUSCADO = 6_000
MAX_ENLACES = 40
LEIDA_S = 15 * 60
MAX_LEIDAS = 4
_TIPOS_BUSCAR = ("text/html", "text/plain")
_TIPOS_LEER = (*_TIPOS_BUSCAR, "application/xhtml+xml", "text/markdown", "text/csv", "application/json", "text/xml",
               "application/xml")
MAX_SALTOS = 3
# El servicio pide un objetivo además de la consulta. Es fijo: no lleva nada de la persona.
OBJETIVO = "Reliable and recent pages that answer the query"

_BLOQUES = re.compile(r"\n+---\n+(?=Title:)")
_LINEAS = re.compile(r"\r\n|\r|\n")
_CONTROL = re.compile(r"[\x00-\x1f\x7f\u200b-\u200f\u202a-\u202e\u2066-\u2069]+")
# 127.1, 0x7f.0.0.1 o 0177.0.0.1 también son este Mac para un navegador, y `ipaddress` no las reconoce.
_NUMERICO = re.compile(r"0x[0-9a-f]*|[0-9]+", re.IGNORECASE)
# Lo que puede llevar el nombre de un servidor: con `%` o corchetes colaría texto donde se enseña el sitio.
_SERVIDOR = re.compile(r"[a-z0-9._-]+")
_NAT64 = ipaddress.ip_network("64:ff9b::/96")
_RECHAZOS = (402, 403, 429)
_LIMITE = re.compile(r"rate.?limit|too many requests|quota|\b429\b", re.IGNORECASE)


class FalloBusqueda(Exception):
    def __init__(self, codigo: str, destino: str | None = None):
        super().__init__(codigo)
        self.codigo = codigo
        self.destino = destino or ""


class _SinRedirecciones(urllib.request.HTTPRedirectHandler):
    """La consulta va al buscador que toca y a nadie más: una redirección se trata como un fallo."""

    def redirect_request(self, req, fp, code, msg, headers, newurl):  # noqa: D102
        return None


def _abrir(peticion: urllib.request.Request, timeout: float):
    return urllib.request.build_opener(_SinRedirecciones).open(peticion, timeout=timeout)


def _guardado() -> dict[str, Any]:
    guardado = util.leer_json(AJUSTES)
    return guardado if isinstance(guardado, dict) else {}


def ajustes() -> dict[str, bool]:
    """`avisado` se refiere al aviso de ahora: puede estar encendida, solo con Exa, y faltar ese aviso."""
    guardado = _guardado()
    avisado = guardado.get("avisado") is True
    return {"activa": avisado and guardado.get("activa") is True,
            "avisado": avisado and guardado.get("aviso") == AVISO}


def _ajustar(datos: dict[str, Any]) -> dict[str, bool]:
    if not isinstance(datos.get("activa"), bool):
        raise FalloBusqueda("entrada")
    avisado = ajustes()["avisado"] or datos.get("avisado") is True
    if datos["activa"] and not avisado:
        raise FalloBusqueda("sin_aviso")
    util.guardar_json(AJUSTES, {"activa": datos["activa"], "avisado": avisado, "aviso": AVISO if avisado else 0},
                      modo=0o600)
    if not datos["activa"]:
        _borrar_leidas()
    return ajustes()


def _limpio(texto: str, maximo: int) -> str:
    texto = re.sub(r"\s+", " ", _CONTROL.sub(" ", texto)).strip()
    return texto if len(texto) <= maximo else texto[:maximo - 1].rstrip() + "…"


def _enlace(valor: str) -> str | None:
    """La dirección, si es una página pública: nada de este Mac ni de la red de casa."""
    try:
        partes = urllib.parse.urlsplit(valor.strip())
        host = (partes.hostname or "").rstrip(".").encode("idna").decode("ascii").lower()
        partes.port  # noqa: B018 — un puerto imposible lanza ValueError
    except ValueError:
        return None
    if partes.scheme not in ("http", "https") or partes.username is not None or "." not in host \
            or not _SERVIDOR.fullmatch(host):
        return None
    if host.endswith((".local", ".localhost", ".internal", ".lan", ".home.arpa")) or _CONTROL.search(valor.strip()):
        return None
    try:
        return partes.geturl() if ipaddress.ip_address(host).is_global else None
    except ValueError:
        return None if _NUMERICO.fullmatch(host.rsplit(".", 1)[-1]) else partes.geturl()


def _texto_respuesta(cuerpo: bytes) -> str:
    """El texto del primer mensaje con resultado: JSON suelto o líneas `data:` de un flujo de eventos."""
    crudo = cuerpo.decode("utf-8", errors="replace")
    candidatos = [linea[5:] for linea in _LINEAS.split(crudo) if linea.startswith("data:")] or [crudo]
    for candidato in candidatos:
        try:
            mensaje = json.loads(candidato)
        except ValueError:
            continue
        if not isinstance(mensaje, dict):
            continue
        resultado = mensaje.get("result")
        if isinstance(mensaje.get("error"), dict):
            raise FalloBusqueda("limite" if _LIMITE.search(str(mensaje["error"].get("message"))) else "respuesta")
        if not isinstance(resultado, dict):
            continue
        contenido = resultado.get("content")
        texto = "\n".join(str(c.get("text") or "") for c in contenido if isinstance(c, dict)) \
            if isinstance(contenido, list) else ""
        if resultado.get("isError"):
            raise FalloBusqueda("limite" if _LIMITE.search(texto) else "respuesta")
        return texto
    raise FalloBusqueda("respuesta")


def _resultados(texto: str) -> list[dict[str, str | None]]:
    """Las páginas de la respuesta, que es un solo texto con un separador entre ellas.

    Una página puede llevar ese separador dentro e inventarse otras con el dominio que quiera. Si salen más de las
    que se pidieron, no se sabe cuáles son de verdad y no vale ninguna."""
    bloques = _BLOQUES.split(texto.replace("\r\n", "\n").strip())
    if len(bloques) > MAX_RESULTADOS:
        raise FalloBusqueda("respuesta")
    crudos = []
    for bloque in bloques:
        cabecera, _, fragmento = bloque.partition("\nHighlights:")
        leidos = re.findall(r"^(Title|URL|Published|Author):[ \t]*(.*)$", cabecera, re.MULTILINE)
        campos = dict(leidos)
        # Un salto de línea en el título o en el autor escribe otra dirección: con algo repetido, no se sabe cuál vale.
        if len(campos) < len(leidos) or "\nHighlights:" in fragmento:
            continue
        crudos.append((campos.get("Title"), campos.get("URL"), campos.get("Published"), fragmento))
    return _montar(crudos)


def _misma(enlace: str) -> str:
    """La página sin lo que cambia de un buscador a otro: el protocolo, `www`, la barra final y las marcas de campaña."""
    partes = urllib.parse.urlsplit(enlace)
    datos = [(k, v) for k, v in urllib.parse.parse_qsl(partes.query, keep_blank_values=True) if not k.startswith("utm_")]
    return f"{(partes.hostname or '').removeprefix('www.')}{partes.path.rstrip('/')}?{urllib.parse.urlencode(datos)}"


def _montar(crudos: Iterable[tuple[object, object, object, object]]) -> list[dict[str, str | None]]:
    """Título, dirección, fecha y texto de cada página, ya limpios. Fuera las repetidas y las que no son públicas."""
    salida: list[dict[str, str | None]] = []
    vistos: set[str] = set()
    for crudo in crudos:
        titulo, url, fecha, fragmento = (dato if isinstance(dato, str) else "" for dato in crudo)
        enlace = _enlace(url)
        if enlace is None or _misma(enlace) in vistos:
            continue
        vistos.add(_misma(enlace))
        sitio = (urllib.parse.urlsplit(enlace).hostname or "").rstrip(".").removeprefix("www.")
        dia = re.match(r"\d{4}-\d{2}-\d{2}", fecha)
        titulo = texto_ajeno.sin_etiquetas(_limpio(titulo, 200))
        salida.append({"titulo": sitio if titulo in ("", "N/A") else titulo, "url": enlace, "sitio": sitio,
                       "fecha": dia.group() if dia else None,
                       "fragmento": texto_ajeno.sin_etiquetas(_limpio(fragmento, MAX_FRAGMENTO))})
        if len(salida) == MAX_RESULTADOS:
            break
    return salida


# ─────────────────────────── Los buscadores ───────────────────────────

def _peticion_mcp(url: str, herramienta: str, argumentos: dict[str, Any]) -> urllib.request.Request:
    cuerpo = {"jsonrpc": "2.0", "id": 1, "method": "tools/call",
              "params": {"name": herramienta, "arguments": argumentos}}
    return urllib.request.Request(url, data=json.dumps(cuerpo, ensure_ascii=False).encode("utf-8"), headers={
        "Content-Type": "application/json", "Accept": "application/json, text/event-stream", "User-Agent": AGENTE})


def _pedir_exa(texto: str) -> urllib.request.Request:
    return _peticion_mcp(URL, "web_search_exa", {"query": texto, "objective": OBJETIVO, "numResults": MAX_RESULTADOS})


def _leer_exa(cuerpo: bytes) -> list[dict[str, str | None]]:
    return _resultados(_texto_respuesta(cuerpo))


def _pedir_parallel(texto: str) -> urllib.request.Request:
    return _peticion_mcp(URL_PARALLEL, "web_search", {"objective": f"{OBJETIVO}: {texto}", "search_queries": [texto]})


def _leer_parallel(cuerpo: bytes) -> list[dict[str, str | None]]:
    paginas = _json(_texto_respuesta(cuerpo)).get("results")
    if not isinstance(paginas, list):
        raise FalloBusqueda("respuesta")
    return _montar((p.get("title"), p.get("url"), p.get("publish_date"),
                    "\n".join(e for e in p.get("excerpts") or () if isinstance(e, str)))
                   for p in paginas if isinstance(p, dict))


def _pedir_duckduckgo(texto: str) -> urllib.request.Request:
    return urllib.request.Request(f"{URL_DUCKDUCKGO}?{urllib.parse.urlencode({'q': texto})}",
                                  headers={"Accept": "text/html", "User-Agent": AGENTE})


def _navegador() -> str | None:
    """El ayudante que va dentro de la app. Fuera de ella, `BRIDA_NAVEGADOR` dice cuál; sin él se pide la página a pelo."""
    ruta = os.environ.get("BRIDA_NAVEGADOR")
    if ruta is None:
        contenido = os.path.normpath(os.path.join(os.path.dirname(os.path.realpath(__file__)), "..", "..", ".."))
        ruta = os.path.join(contenido, "Helpers", "brida-navegador") if os.path.basename(contenido) == "Contents" else ""
    return ruta if ruta and os.access(ruta, os.X_OK) else None


def _preguntar_duckduckgo(texto: str, abrir, plazo: float) -> list[dict[str, str | None]]:
    ayudante = _navegador()
    # Un proxy de las variables de entorno no lo ve WebKit, que solo atiende al del sistema.
    if ayudante is None or urllib.request.getproxies_environment():
        return _preguntar_http(BUSCADORES[0], texto, abrir, plazo)
    try:
        hecho = subprocess.run([ayudante], input=json.dumps({"consulta": texto, "plazo_s": max(1.0, plazo)}).encode(),
                               stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=plazo + 1, check=True)
    except (OSError, subprocess.SubprocessError) as fallo:
        raise FalloBusqueda("red") from fallo
    pagina = _json(hecho.stdout[:MAX_BYTES].decode("utf-8", errors="replace"))
    if pagina.get("estado") in _RECHAZOS:
        raise FalloBusqueda("limite")
    return _leer_duckduckgo(str(pagina.get("html") or "").encode("utf-8"))


class _PaginaDuckDuckGo(html.parser.HTMLParser):
    """Los enlaces `result__a` y su extracto `result__snippet`."""

    def __init__(self) -> None:
        super().__init__(convert_charrefs=True)
        self.crudos: list[dict[str, str]] = []
        self._campo: str | None = None
        self._etiqueta = ""

    def handle_starttag(self, tag, attrs):
        atributos = dict(attrs)
        clases = (atributos.get("class") or "").split()
        if "result__a" in clases:
            self.crudos.append({"url": atributos.get("href") or "", "titulo": "", "fragmento": ""})
            self._campo, self._etiqueta = "titulo", tag
        elif "result__snippet" in clases and self.crudos:
            self._campo, self._etiqueta = "fragmento", tag

    def handle_endtag(self, tag):
        if tag == self._etiqueta:
            self._campo = None

    def handle_data(self, data):
        if self._campo:
            self.crudos[-1][self._campo] += data


def _destino_duckduckgo(href: str) -> str:
    """La página de verdad: a veces va dentro de un enlace suyo. Los demás enlaces suyos son anuncios."""
    try:
        partes = urllib.parse.urlsplit(urllib.parse.urljoin(URL_DUCKDUCKGO, href))
    except ValueError:
        return ""
    if not f".{partes.hostname or ''}".endswith(".duckduckgo.com"):
        return partes.geturl()
    return urllib.parse.parse_qs(partes.query).get("uddg", [""])[0] if partes.path == "/l/" else ""


def _leer_duckduckgo(cuerpo: bytes) -> list[dict[str, str | None]]:
    texto = cuerpo.decode("utf-8", errors="replace")
    pagina = _PaginaDuckDuckGo()
    pagina.feed(texto)
    if not pagina.crudos and "no-results" not in texto:
        # Pide demostrar que pregunta una persona. No se intenta pasar: contesta el siguiente.
        raise FalloBusqueda("limite" if re.search(r"anomaly|captcha|challenge", texto, re.IGNORECASE) else "respuesta")
    return _montar((c["titulo"], _destino_duckduckgo(c["url"]), None, c["fragmento"]) for c in pagina.crudos)


def _pedir_wikipedia(texto: str) -> urllib.request.Request:
    codigo = idioma.de_la_persona().split("-")[0]
    datos = {"action": "query", "format": "json", "formatversion": 2, "generator": "search", "gsrsearch": _claves(texto),
             "gsrlimit": MAX_RESULTADOS, "prop": "extracts|info", "inprop": "url", "exintro": 1, "explaintext": 1,
             "exlimit": MAX_RESULTADOS}
    return urllib.request.Request(f"https://{codigo}.wikipedia.org/w/api.php?{urllib.parse.urlencode(datos)}",
                                  headers={"Accept": "application/json", "User-Agent": AGENTE})


def _leer_wikipedia(cuerpo: bytes) -> list[dict[str, str | None]]:
    datos = _json(cuerpo.decode("utf-8", errors="replace"))
    if "error" in datos:
        raise FalloBusqueda("respuesta")
    paginas = [p for p in (datos.get("query") or {}).get("pages") or () if isinstance(p, dict)]
    paginas.sort(key=lambda p: p.get("index", 0))
    return _montar((p.get("title"), p.get("fullurl"), None, p.get("extract")) for p in paginas)


def _json(texto: str) -> dict[str, Any]:
    try:
        datos = json.loads(texto)
    except ValueError as fallo:
        raise FalloBusqueda("respuesta") from fallo
    if not isinstance(datos, dict):
        raise FalloBusqueda("respuesta")
    return datos


class Buscador(NamedTuple):
    id: str
    nombre: str
    web: str
    plazo_s: float
    pedir: Callable[[str], urllib.request.Request]
    leer: Callable[[bytes], list[dict[str, str | None]]]
    # Que Wikipedia no tenga nada no quiere decir que no lo haya en Internet.
    toda_la_red: bool = True
    # Solo se pregunta a la fuente cuando la consulta va de lo suyo.
    tema: re.Pattern[str] | None = None

    @property
    def publico(self) -> dict[str, str]:
        return {"id": self.id, "nombre": self.nombre, "web": self.web}


# DuckDuckGo no pone cupo a un navegador y su `robots.txt` admite esa página. Exa y Parallel están hechos para que pregunte
# un programa, pero su uso gratuito tiene límite: solo son refuerzo. Wikipedia sabe solo lo suyo. Los demás no están porque
# lo prohíben sus condiciones, su `robots.txt` o la propia respuesta.
BUSCADORES = (
    Buscador("duckduckgo", "DuckDuckGo", "https://duckduckgo.com", 7, _pedir_duckduckgo, _leer_duckduckgo),
    Buscador("exa", "Exa", "https://exa.ai", 5, _pedir_exa, _leer_exa),
    Buscador("parallel", "Parallel", "https://parallel.ai", 5, _pedir_parallel, _leer_parallel),
    Buscador("wikipedia", "Wikipedia", "https://www.wikipedia.org", 4, _pedir_wikipedia, _leer_wikipedia, False),
)


# ─────────────────────────── Las fuentes de un tema ───────────────────────────

# Un catálogo busca por palabras sueltas y las quiere todas: con la pregunta entera no encuentra nada.
_VACIAS = frozenset("""que cual cuales quien quienes como cuando donde cuanto cuantos cuanta cuantas por para con sin sobre entre desde
    hasta los las una unos unas del este esta estos estas ese esa hay ser son fue era mas muy mejor mejores
    busca buscar dime dame puedo puede tiene tienen hace hacer the and for with what which who when where how
    are was were can does best find search about from this that there into latest ultimo ultima ultimos ultimas
    significa modelo modelos model models opina opinan dice dicen programar
""".split())


def _sin_tildes(texto: str) -> str:
    return "".join(c for c in unicodedata.normalize("NFKD", texto.casefold()) if not unicodedata.combining(c))


def _claves(texto: str, tema: re.Pattern[str] | None = None) -> str:
    """Hasta cinco palabras con sentido, sin las que solo dicen dónde buscar («en GitHub»)."""
    sueltas = re.findall(r"[\w.+#-]+", tema.sub(" ", texto) if tema else texto)
    utiles = [p for p in (p.strip(".-") for p in sueltas) if len(p) > 1 and _sin_tildes(p) not in _VACIAS
              and (len(p) > 2 or not p.islower())]
    return " ".join(utiles[:5]) or texto


def _tema(*formas: str) -> re.Pattern[str]:
    return re.compile("|".join(formas), re.IGNORECASE)


def _pedir_api(url: str, campo: str, tema: re.Pattern[str], **fijos: str | int) -> Callable[[str], urllib.request.Request]:
    def pedir(texto: str) -> urllib.request.Request:
        prefijo = "all:" if campo == "search_query" else ""
        datos = {campo: prefijo + _claves(texto, tema), **fijos}
        return urllib.request.Request(f"{url}?{urllib.parse.urlencode(datos)}",
                                      headers={"Accept": "application/json, application/atom+xml", "User-Agent": AGENTE})
    return pedir


def _leer_api(lista: str | None, fila: Callable[[dict[str, Any]], tuple[object, object, object, object]]) \
        -> Callable[[bytes], list[dict[str, str | None]]]:
    def leer(cuerpo: bytes) -> list[dict[str, str | None]]:
        try:
            datos = json.loads(cuerpo)
        except ValueError as fallo:
            raise FalloBusqueda("respuesta") from fallo
        filas = datos.get(lista) if lista and isinstance(datos, dict) else datos
        if not isinstance(filas, list):
            raise FalloBusqueda("respuesta")
        return _montar(fila(f) for f in filas if isinstance(f, dict))
    return leer


def _leer_arxiv(cuerpo: bytes) -> list[dict[str, str | None]]:
    if b"<!DOCTYPE" in cuerpo or b"<!ENTITY" in cuerpo:
        raise FalloBusqueda("respuesta")
    try:
        entradas = ET.fromstring(cuerpo).findall("{*}entry")
    except ET.ParseError as fallo:
        raise FalloBusqueda("respuesta") from fallo
    return _montar((e.findtext("{*}title"), e.findtext("{*}id"), e.findtext("{*}published"), e.findtext("{*}summary"))
                   for e in entradas)


def _detalles(datos: dict[str, Any], *campos: str) -> str:
    return " · ".join(f"{campo}: {datos[campo]}" for campo in campos if datos.get(campo))


_GITHUB = _tema(r"\bgithub\b", r"\brepositorios?\b", r"\brepos?\b", r"\brepositor(?:y|ies)\b", r"open[ -]source",
                r"código abierto", "开源", "仓库")
_HUGGINGFACE = _tema(r"\bhugging ?face\b", r"\bgguf\b", r"\bsafetensors\b")
_HACKERNEWS = _tema(r"\bhacker ?news\b")
_STACKOVERFLOW = _tema(r"\bstack ?overflow\b", r"\btraceback\b")
_EXCEPCION = _tema(_STACKOVERFLOW.pattern, r"\b[A-Z]\w+(?-i:Error|Exception)\b")
_ARXIV = _tema(r"\barxiv\b", r"\bpapers?\b", r"\bpreprints?\b", r"artículos? científicos?", "论文")
_WIKIPEDIA = _tema(r"\bwikipedia\b", r"^\W*qué (?:es|son|significa)\b", r"^\W*quién(?:es)? (?:es|fue|era|son|fueron)\b",
                   r"^\W*what (?:is|are) (?:an? |the )?\w+\W*$", r"^\W*who (?:is|was)\b", "什么是", "是谁", "维基百科")
FUENTES = (
    Buscador("github", "GitHub", "https://github.com", 5,
             _pedir_api("https://api.github.com/search/repositories", "q", _GITHUB, per_page=5),
             _leer_api("items", lambda f: (f.get("full_name"), f.get("html_url"), f.get("pushed_at"), " · ".join(
                 filter(None, (f.get("description"), _detalles(f, "language", "stargazers_count")))))), False, _GITHUB),
    Buscador("huggingface", "Hugging Face", "https://huggingface.co", 5,
             _pedir_api("https://huggingface.co/api/models", "search", _tema(r"\bhugging ?face\b"), limit=5, sort="downloads"),
             _leer_api(None, lambda f: (f.get("id"), f"https://huggingface.co/{f.get('id')}", f.get("createdAt"),
                                        _detalles(f, "pipeline_tag", "library_name", "downloads", "likes"))),
             False, _HUGGINGFACE),
    Buscador("hackernews", "Hacker News", "https://news.ycombinator.com", 5,
             _pedir_api("https://hn.algolia.com/api/v1/search", "query", _HACKERNEWS, tags="story", hitsPerPage=5),
             _leer_api("hits", lambda f: (f.get("title"), f"https://news.ycombinator.com/item?id={f.get('objectID')}",
                                          f.get("created_at"), " · ".join(filter(None, (
                                              f.get("url"), _detalles(f, "points", "num_comments")))))), False, _HACKERNEWS),
    Buscador("stackoverflow", "Stack Overflow", "https://stackoverflow.com", 5,
             _pedir_api("https://api.stackexchange.com/2.3/search/advanced", "q", _STACKOVERFLOW, site="stackoverflow",
                        order="desc", sort="relevance", pagesize=5),
             _leer_api("items", lambda f: (html.unescape(str(f.get("title") or "")), f.get("link"), None,
                                           _detalles(f, "answer_count", "score"))), False, _EXCEPCION),
    Buscador("arxiv", "arXiv", "https://arxiv.org", 6,
             _pedir_api("https://export.arxiv.org/api/query", "search_query", _ARXIV, max_results=5, sortBy="relevance"),
             _leer_arxiv, False, _ARXIV),
    BUSCADORES[3]._replace(tema=_WIKIPEDIA),
)


def _aceptados() -> tuple[Buscador, ...]:
    return BUSCADORES if ajustes()["avisado"] else tuple(b for b in BUSCADORES if b.id == "exa")


def _del_tema(texto: str) -> list[Buscador]:
    return [f for f in FUENTES if f.tema and f.tema.search(texto)] if ajustes()["avisado"] else []


def _destinos(consulta: object) -> str:
    """A quién puede llegar esa consulta, para decirlo antes de enviarla."""
    texto = _limpio(consulta, MAX_CONSULTA) if isinstance(consulta, str) else ""
    if ajustes()["avisado"] and (pegados := _pegados(texto)):
        return ", ".join(dict.fromkeys(_servidor(url) for url in pegados))
    return ", ".join(dict.fromkeys(b.nombre for b in (*_aceptados(), *_del_tema(texto))))


# ─────────────────────────── La cadena ───────────────────────────

def _a_la_vez(trabajos: list[Callable[[], Any]], plazo: float) -> list[Any]:
    """Lo que devuelve cada trabajo, su excepción o `None` si no ha acabado a tiempo.

    Ni la resolución de un nombre ni un servidor que contesta a gotas se pueden cortar desde fuera: van en hilos que se
    abandonan y que no retrasan la salida del programa."""
    salidas: list[Any] = [None] * len(trabajos)

    def hacer(indice: int) -> None:
        try:
            salidas[indice] = trabajos[indice]()
        except Exception as fallo:  # noqa: BLE001 — lo trata quien espera el resultado
            salidas[indice] = fallo

    hilos = [threading.Thread(target=hacer, args=(indice,), daemon=True) for indice in range(len(trabajos))]
    limite = time.monotonic() + plazo
    for hilo in hilos:
        hilo.start()
    for hilo in hilos:
        hilo.join(max(0.0, limite - time.monotonic()))
    return list(salidas)


def _descansos() -> dict[str, float]:
    """Hasta cuándo va al final cada buscador que ha fallado. Solo guarda eso: ni consultas ni resultados."""
    guardado = util.leer_json(_ruta_descansos())
    ahora = time.time()
    return {b.id: hasta for b in BUSCADORES if isinstance(guardado, dict)
            and isinstance(hasta := guardado.get(b.id), (int, float)) and ahora < hasta <= ahora + DESCANSO_LIMITE_S}


def _ruta_descansos() -> str:
    return os.path.join(os.path.dirname(AJUSTES), "busqueda-web-descansos.json")


def _descansar(buscador: Buscador, codigo: str) -> None:
    hasta = time.time() + (DESCANSO_LIMITE_S if codigo == "limite" else DESCANSO_FALLO_S)
    try:
        util.guardar_json(_ruta_descansos(), {**_descansos(), buscador.id: hasta}, modo=0o600)
    except OSError:
        pass   # sin poder apuntarlo solo se pierde tiempo la próxima vez


def _preguntar(buscador: Buscador, texto: str, abrir, plazo: float) -> list[dict[str, str | None]]:
    preguntar = _preguntar_duckduckgo if buscador.id == "duckduckgo" else partial(_preguntar_http, buscador)
    return preguntar(texto, abrir, plazo)


def _preguntar_http(buscador: Buscador, texto: str, abrir, plazo: float) -> list[dict[str, str | None]]:
    try:
        with abrir(buscador.pedir(texto), timeout=plazo) as respuesta:
            bruto = respuesta.read(MAX_BYTES + 1)
    except urllib.error.HTTPError as fallo:
        fallo.close()
        raise FalloBusqueda("limite" if fallo.code in _RECHAZOS else "red") from fallo
    except (OSError, http.client.HTTPException) as fallo:   # lo segundo, una respuesta que se corta a medias
        raise FalloBusqueda("red") from fallo
    if len(bruto) > MAX_BYTES:
        raise FalloBusqueda("respuesta")
    if bruto[:2] == b"\x1f\x8b":   # Stack Exchange comprime aunque no se le pida
        try:
            bruto = zlib.decompressobj(31).decompress(bruto, MAX_BYTES)
        except zlib.error as fallo:
            raise FalloBusqueda("respuesta") from fallo
    return buscador.leer(bruto)


def _con_plazo(buscador: Buscador, texto: str, abrir, plazo: float) -> Any:
    [salida] = _a_la_vez([partial(_preguntar, buscador, texto, abrir, plazo)], plazo)
    return salida


def _encadenar(texto: str, buscadores: tuple[Buscador, ...], abrir,
               limite: float) -> tuple[Buscador, list[dict[str, str | None]]]:
    descansos = _descansos()
    fallos: set[str] = set()
    sin_nada: Buscador | None = None
    for buscador in sorted(buscadores, key=lambda b: descansos.get(b.id, 0)):
        queda = limite - time.monotonic()
        if queda <= 0:
            break
        salida = _con_plazo(buscador, texto, abrir, min(buscador.plazo_s, queda))
        if isinstance(salida, list):
            if salida:
                return buscador, salida
            if buscador.toda_la_red:
                sin_nada = sin_nada or buscador
            continue
        codigo = "red" if salida is None else salida.codigo if isinstance(salida, FalloBusqueda) else "respuesta"
        fallos.add(codigo)
        _descansar(buscador, codigo)
    if sin_nada:
        return sin_nada, []
    raise FalloBusqueda(next((codigo for codigo in ("limite", "respuesta") if codigo in fallos), "red"))


def _mezclar(generales: list[dict[str, str | None]],
             tematicos: list[list[dict[str, str | None]]]) -> list[dict[str, str | None]]:
    """Primero lo mejor del buscador, luego una o dos páginas de las fuentes del tema y al final lo que quede."""
    del_tema = [p for ronda in zip_longest(*tematicos) for p in ronda if p]
    salida: dict[str, dict[str, str | None]] = {}
    for pagina in (*generales[:3], *del_tema[:2], *generales[3:], *del_tema[2:]):
        salida.setdefault(_misma(str(pagina["url"])), pagina)
    return list(salida.values())[:MAX_RESULTADOS]


def _consultar(texto: str, abrir, limite: float) -> tuple[list[Buscador], list[dict[str, str | None]]]:
    """Quién ha contestado, con el buscador general delante, y lo que han traído entre todos."""
    fuentes = _del_tema(texto)
    general, *tematicas = _a_la_vez(
        [partial(_encadenar, texto, _aceptados(), abrir, limite),
         *(partial(_con_plazo, f, texto, abrir, f.plazo_s) for f in fuentes)], max(0.0, limite - time.monotonic()) + 0.5)
    utiles = [(f, t) for f, t in zip(fuentes, tematicas, strict=True) if isinstance(t, list) and t]
    if not isinstance(general, tuple):
        if not utiles:
            raise general if isinstance(general, FalloBusqueda) else FalloBusqueda("red")
        general = (None, [])
    quien = [*([general[0]] if general[0] and (general[1] or not utiles) else []), *(f for f, _ in utiles)]
    return list({b.id: b for b in quien}.values()), _mezclar(general[1], [t for _, t in utiles])


# ─────────────────────────── Leer las páginas ───────────────────────────

def _publica(ip: str) -> bool:
    """Una dirección de Internet. Las que llevan otra dentro no valen: podría ser la de este Mac o la de casa."""
    direccion = ipaddress.ip_address(ip.split("%")[0])
    if isinstance(direccion, ipaddress.IPv6Address) and (
            direccion.ipv4_mapped or direccion.sixtofour or direccion.teredo or direccion.is_site_local or direccion in _NAT64
            or not int(direccion) >> 64):   # `::127.0.0.1` y `::ffff:0:127.0.0.1`, formas antiguas de escribir una IPv4
        return False
    return direccion.is_global and not direccion.is_multicast


def _direcciones(host: str, puerto: int) -> list[str]:
    ips = list(dict.fromkeys(str(info[4][0]) for info in socket.getaddrinfo(host, puerto, type=socket.SOCK_STREAM)))
    if not ips or not all(_publica(ip) for ip in ips):
        raise FalloBusqueda("pagina_privada")
    return sorted(ips, key=lambda ip: ":" in ip)


class Pagina(NamedTuple):
    url: str
    tipo: str
    contenido: bytes
    juego: str | None


def _bajar(url: str, limite: float, tipos: tuple[str, ...] = _TIPOS_BUSCAR, maximo: int = MAX_BYTES_PAGINA,
           *, mismo_servidor: bool = False) -> Pagina:
    """Una página pública, cortada en `maximo` bytes. Cada salto se valida entero otra vez y la conexión va a
    la dirección ya comprobada, aunque el nombre cambie de dueño entre medias. Con `mismo_servidor` no sale del
    primero: a otro se va con su propio permiso."""
    from .documentos import _ConexionFijada, _ConexionFijadaTLS

    for _ in range(MAX_SALTOS + 1):
        enlace = _enlace(url)
        partes = urllib.parse.urlsplit(enlace or "")
        segura = partes.scheme == "https"
        puerto = partes.port or (443 if segura else 80)
        queda = limite - time.monotonic()
        if enlace is None or puerto not in (80, 443):
            raise FalloBusqueda("pagina_privada")
        if queda <= 0:
            raise FalloBusqueda("pagina")
        host = (partes.hostname or "").rstrip(".").encode("idna").decode("ascii")
        ip = _direcciones(host, puerto)[0]
        conexion = _ConexionFijadaTLS(host, puerto, ip, queda, ssl.create_default_context()) if segura \
            else _ConexionFijada(host, puerto, ip, queda)
        try:
            ruta = urllib.parse.quote(partes.path or "/", safe="/%:@!$&'()*+,;=~")
            if partes.query:
                ruta += "?" + urllib.parse.quote(partes.query, safe="/%:@!$&'()*+,;=~?")
            conexion.request("GET", ruta, headers={"User-Agent": AGENTE, "Accept": "text/html,text/plain;q=0.9,*/*;q=0.5",
                                                   "Accept-Encoding": "identity", "Connection": "close"})
            respuesta = conexion.getresponse()
            if respuesta.status in (301, 302, 303, 307, 308):
                url = urllib.parse.urljoin(enlace, respuesta.headers.get("Location") or "")
                if mismo_servidor and (destino := _enlace(url)) and _servidor(destino) != _servidor(enlace):
                    raise FalloBusqueda("pagina_otro_sitio", destino)
                continue
            tipo = respuesta.headers.get_content_type()
            if respuesta.status != 200 or respuesta.headers.get("Content-Encoding", "identity").lower() != "identity":
                raise FalloBusqueda("pagina")
            if tipo not in tipos:
                raise FalloBusqueda("pagina_tipo")
            trozos, leidos = [], 0
            while leidos < maximo and (queda := limite - time.monotonic()) > 0:
                conexion.fijar_tiempo(queda)
                trozo = respuesta.read1(min(65_536, maximo - leidos))
                if not trozo:
                    break
                trozos.append(trozo)
                leidos += len(trozo)
            return Pagina(enlace, tipo, b"".join(trozos), respuesta.headers.get_content_charset())
        finally:
            conexion.close()
    raise FalloBusqueda("pagina")


def _servidor(url: str) -> str:
    return (urllib.parse.urlsplit(url).hostname or "").rstrip(".").removeprefix("www.")


def _palabras(texto: str) -> set[str]:
    return {p for p in re.findall(r"\w+", _sin_tildes(texto)) if len(p) > 3 or p.isdigit() or not p.isascii()}


def _parrafos(bloques: list[str]) -> list[str]:
    """Limpios y partidos si son enormes: un JSON o un texto sin líneas en blanco viene en uno solo."""
    return [trozo for bloque in bloques for trozo in textwrap.wrap(_limpio(bloque, MAX_TEXTO_LEER), 4_000)]


def _sacar_texto(pagina: Pagina, limite: float) -> tuple[str | None, list[str], list[tuple[str, str]]]:
    """Título, párrafos y enlaces (texto y dirección) de una página, aún sin las marcas de turno quitadas."""
    from .documentos import _decodificar, _TextoHTML

    texto = _decodificar(pagina.contenido, pagina.juego)
    if "html" not in pagina.tipo:
        return None, _parrafos(re.split(r"\n\s*\n", texto)), []

    class Analizador(_TextoHTML):
        """Además, a dónde lleva cada enlace del texto; los del menú y el pie ya se descartan."""

        def __init__(self) -> None:
            super().__init__()
            self.enlaces: list[list[str]] = []
            self.abierto = False

        def handle_starttag(self, tag, attrs):
            super().handle_starttag(tag, attrs)
            destino = dict(attrs).get("href") if tag == "a" and not self.omitidos else None
            if destino and len(self.enlaces) < 1_000:
                self.enlaces.append([destino, ""])
                self.abierto = True

        def handle_endtag(self, tag):
            super().handle_endtag(tag)
            if tag == "a":
                self.abierto = False

        def handle_data(self, data):
            super().handle_data(data)
            if self.abierto and not self.omitidos and len(self.enlaces[-1][1]) < 200:
                self.enlaces[-1][1] += data

    analizador = Analizador()
    for desde in range(0, len(texto), 16_384):
        if time.monotonic() > limite:
            break
        analizador.feed(texto[desde:desde + 16_384])
    parrafos = _parrafos("".join(analizador.partes).split("\n"))
    enlaces: dict[str, tuple[str, str]] = {}
    for destino, nombre in analizador.enlaces:
        try:
            enlace = _enlace(urllib.parse.urljoin(pagina.url, destino))
        except ValueError:
            continue
        if enlace and (nombre := _limpio(nombre, 120)) and _misma(enlace) != _misma(pagina.url):
            enlaces.setdefault(_misma(enlace), (nombre, enlace))
    return analizador.titulo, parrafos, list(enlaces.values())


def _elegir(parrafos: list[str], consulta: str, maximo: int, *, relleno: bool = False) -> list[str]:
    """Los que más tienen que ver con la consulta, en el orden en que están. Con `relleno`, el sitio que sobre lo ocupan los
    primeros de los demás."""
    buscadas = _palabras(consulta)
    puntos = {n: len(buscadas & _palabras(p)) for n, p in enumerate(parrafos)}
    todos = relleno or not any(puntos.values())
    elegidos, ocupado = [], 0
    for n in sorted(puntos, key=lambda n: (-puntos[n], n)):
        if ocupado + len(parrafos[n]) <= maximo and (puntos[n] or todos):
            elegidos.append(n)
            ocupado += len(parrafos[n])
    return [parrafos[n] for n in sorted(elegidos)]


def _leer_pagina(url: str, consulta: str, limite: float) -> str:
    """Lo que dice una página encontrada sobre la consulta."""
    _, parrafos, _ = _sacar_texto(_bajar(url, limite), limite)
    # Un menú o un pie son líneas cortas: no dicen nada de la pregunta.
    return " … ".join(_elegir([p[:600] for p in parrafos if len(p) >= 60], consulta, MAX_TEXTO_PAGINA))


def _con_proxy() -> bool:
    """Una página se pide a la dirección ya comprobada, sin intermediario: con un proxy se vería la IP que la persona tapa."""
    return any(urllib.request.getproxies().get(via) for via in ("http", "https", "all", "socks"))


# ── Los enlaces que trae el mensaje ──

def _pegados(texto: str) -> list[str]:
    if len(texto) >= MAX_CONSULTA:   # la última palabra puede estar cortada, y sería otra dirección
        texto = texto.rpartition(" ")[0]
    sueltos = (u.rstrip(".,;:!?»”’*_") for u in re.findall(r"https?://[^\s<>\"'«“]+", texto, re.IGNORECASE))
    limpios = (u[:-1] if u.endswith((")", "]")) and u.count("(") < u.count(")") + u.count("]") else u for u in sueltos)
    return list(dict.fromkeys(u for u in limpios if _enlace(u)))[:MAX_ENLACES_PEGADOS]


def _leer_pegados(urls: list[str], texto: str, limite: float) -> list[dict[str, str | None]]:
    if _con_proxy():
        raise FalloBusqueda("pagina_proxy")
    pregunta = re.sub(r"https?://\S+", " ", texto)

    def leer(url: str) -> dict[str, str | None]:
        pagina = _bajar(url, limite, _TIPOS_LEER, MAX_BYTES_LEER)
        titulo, parrafos, _ = _sacar_texto(pagina, limite)
        if not parrafos:
            raise FalloBusqueda("pagina")
        dicho = "\n".join(_elegir(parrafos, pregunta, MAX_TEXTO_PEGADOS // len(urls), relleno=True)) or parrafos[0]
        sitio = _servidor(pagina.url)
        return {"titulo": texto_ajeno.sin_etiquetas(_limpio(titulo or "", 200)) or sitio, "url": pagina.url, "sitio": sitio,
                "fecha": None, "fragmento": texto_ajeno.sin_etiquetas(_limpio(dicho, MAX_TEXTO_PEGADOS))}

    leidas = _a_la_vez([partial(leer, url) for url in urls], limite - time.monotonic())
    if not (buenas := [una for una in leidas if isinstance(una, dict)]):
        raise next((f for f in leidas if isinstance(f, FalloBusqueda)), FalloBusqueda("pagina"))
    return buenas


# ── Leer una página para el Asistente ──

def _ruta_leidas() -> str:
    return os.path.join(os.path.dirname(AJUSTES), "busqueda-web-leidas.json")


def _borrar_leidas() -> None:
    try:
        os.unlink(_ruta_leidas())
    except OSError:
        pass


def _leidas() -> dict[str, dict[str, Any]]:
    """Las páginas que se acaban de leer con permiso, para seguir leyéndolas sin pedirlas otra vez."""
    guardado, ahora = util.leer_json(_ruta_leidas()), time.time()
    vivas = {url: p for url, p in guardado.items() if isinstance(p, dict) and isinstance(p.get("hasta"), (int, float))
             and ahora < p["hasta"] <= ahora + LEIDA_S} if isinstance(guardado, dict) else {}
    if guardado and not vivas:
        _borrar_leidas()
    return vivas


def _comprobar(direccion: object) -> dict[str, Any]:
    """Si se puede leer y, cuando hay que salir a por ella, a qué servidor."""
    enlace = _enlace(direccion) if isinstance(direccion, str) else None
    motivo = "apagada" if not ajustes()["activa"] else "pagina_privada" if enlace is None else \
        "pagina_proxy" if _con_proxy() else None
    if motivo or enlace is None:
        return {"impedimento": idioma.texto(f"web_{motivo}"), "sale_a": None}
    return {"impedimento": None, "sale_a": None if enlace in _leidas() else _servidor(enlace)}


def _leer(datos: dict[str, Any]) -> dict[str, Any]:
    if not ajustes()["activa"]:
        raise FalloBusqueda("apagada")
    direccion, busca = datos.get("direccion"), datos.get("busca")
    enlace = _enlace(direccion) if isinstance(direccion, str) else None
    if enlace is None:
        raise FalloBusqueda("pagina_privada")
    leidas = _leidas()
    pagina = leidas.get(enlace)
    if pagina is None:
        if datos.get("con_permiso") != _servidor(enlace):
            raise FalloBusqueda("sin_permiso")
        pagina = _leer_entera(enlace)
        recientes = sorted({**leidas, enlace: pagina}.items(), key=lambda par: par[1]["hasta"])[-MAX_LEIDAS:]
        try:
            util.guardar_json(_ruta_leidas(), dict(recientes), modo=0o600)
        except OSError:
            pass   # solo se pierde poder seguir leyéndola sin volver a pedirla
    parrafos, enlaces = pagina["parrafos"], pagina["enlaces"]
    if isinstance(busca, str) and _palabras(busca):
        parrafos = _elegir(parrafos, busca, MAX_TEXTO_BUSCADO)
        enlaces = [e for e in enlaces if _palabras(busca) & _palabras(e[0])]
    texto = "\n\n".join(parrafos)[:MAX_TEXTO_LEER]
    if enlaces:
        lista = "\n".join(f"- {nombre}: {url}" for nombre, url in enlaces[:MAX_ENLACES])
        texto = f"{texto[:MAX_TEXTO_LEER - len(lista) - 50]}\n\n{idioma.texto('web_enlaces')}\n{lista}"
    return {"titulo": pagina["titulo"], "direccion": pagina["direccion"], "caracteres": len(texto), "texto": texto}


def _leer_entera(enlace: str) -> dict[str, Any]:
    if _con_proxy():
        raise FalloBusqueda("pagina_proxy")
    limite = time.monotonic() + PLAZO_LEER_S

    def leer() -> tuple[Pagina, tuple[str | None, list[str], list[tuple[str, str]]]]:
        pagina = _bajar(enlace, limite, _TIPOS_LEER, MAX_BYTES_LEER, mismo_servidor=True)
        return pagina, _sacar_texto(pagina, limite)

    [salida] = _a_la_vez([leer], PLAZO_LEER_S)
    if not isinstance(salida, tuple):
        raise salida if isinstance(salida, FalloBusqueda) else FalloBusqueda("pagina")
    pagina, (titulo, parrafos, enlaces) = salida
    if not parrafos:
        raise FalloBusqueda("pagina")
    limpio, ocupado = [], 0
    for parrafo in parrafos:
        ocupado += len(parrafo) + 2
        if ocupado > MAX_TEXTO_LEER:
            break
        limpio.append(texto_ajeno.sin_etiquetas(parrafo))
    return {"hasta": time.time() + LEIDA_S, "direccion": pagina.url,
            "titulo": texto_ajeno.sin_etiquetas(_limpio(titulo or "", 200)) or _servidor(pagina.url), "parrafos": limpio,
            "enlaces": [[texto_ajeno.sin_etiquetas(nombre), url] for nombre, url in enlaces[:200]]}


def _completar(resultados: list[dict[str, str | None]], consulta: str, limite: float) -> None:
    """Añade a las primeras páginas su propio texto si el buscador ha contado poco. Si no se puede, vale el extracto."""
    if _con_proxy():
        return
    cortos = [r for r in resultados[:MAX_PAGINAS] if len(r["fragmento"] or "") < FRAGMENTO_CORTO]
    plazo = min(PLAZO_PAGINAS_S, limite - time.monotonic())
    if not cortos or plazo <= 0:
        return
    hasta = time.monotonic() + plazo
    leidas = _a_la_vez([partial(_leer_pagina, str(r["url"]), consulta, hasta) for r in cortos], plazo)
    for resultado, leida in zip(cortos, leidas, strict=True):
        if isinstance(leida, str) and leida:
            junto = " … ".join(parte for parte in (resultado["fragmento"], leida) if parte)
            resultado["fragmento"] = texto_ajeno.sin_etiquetas(_limpio(junto, MAX_TEXTO_PAGINA))


def _buscar(consulta: object, abrir) -> dict[str, Any]:
    texto = _limpio(consulta, MAX_CONSULTA) if isinstance(consulta, str) else ""
    if not texto:
        raise FalloBusqueda("entrada")
    actual = ajustes()
    if not actual["activa"]:
        raise FalloBusqueda("apagada")
    limite = time.monotonic() + PLAZO_TOTAL_S
    if actual["avisado"] and (pegados := _pegados(texto)):
        return {"proveedor": {"id": "directo", "nombre": "Brida", "web": ""}, "proveedores": [], "consulta": texto,
                "resultados": _leer_pegados(pegados, texto, min(limite, time.monotonic() + PLAZO_LEER_S))}
    quien, resultados = _consultar(texto, abrir, limite)
    if actual["avisado"]:
        _completar(resultados, texto, limite)
    return {"proveedor": quien[0].publico, "proveedores": [b.nombre for b in quien], "consulta": texto,
            "resultados": resultados}


def operar(datos: object, *, abrir=_abrir) -> dict[str, Any]:
    salida: dict[str, Any] = {"version_contrato": VERSION, "estado": "ok", "error": None,
                              "proveedor": _aceptados()[0].publico}
    try:
        if not isinstance(datos, dict) or datos.get("version_contrato") != VERSION:
            raise FalloBusqueda("entrada")
        operacion = datos.get("operacion")
        if operacion not in OPERACIONES:
            raise FalloBusqueda("entrada")
        if operacion == "estado":
            actual = ajustes()
            # Quien va a buscar sabe antes de pedir permiso que está apagada y dónde se enciende.
            return {**salida, **actual, "buscadores": _destinos(datos.get("consulta")),
                    "impedimento": None if actual["activa"] else idioma.texto("web_apagada")}
        if operacion == "ajustar":
            return {**salida, **_ajustar(datos)}
        if operacion == "buscar":
            return {**salida, **ajustes(), **_buscar(datos.get("consulta"), abrir)}
        if operacion == "comprobar":
            return {**salida, **ajustes(), "proveedor": None, **_comprobar(datos.get("direccion"))}
        return {**salida, **ajustes(), "proveedor": None, **_leer(datos)}
    except FalloBusqueda as fallo:
        actual = ajustes()
        solo_exa = actual["activa"] and not actual["avisado"] and fallo.codigo in ("limite", "red", "respuesta")
        return {**salida, **actual, "estado": "error", "proveedor": None,
                "error": {"codigo": fallo.codigo,
                          "mensaje": idioma.texto("web_solo_exa" if solo_exa else f"web_{fallo.codigo}", destino=fallo.destino)}}
