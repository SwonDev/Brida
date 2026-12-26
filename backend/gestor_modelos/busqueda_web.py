"""Buscar en Internet para el chat y el Asistente, con Exa y sin clave.

Contrato JSON (versión 1), en una línea por la entrada estándar de `busqueda-web --json-stdin`:

    {"version_contrato": 1, "operacion": "estado"}
    {"version_contrato": 1, "operacion": "ajustar", "activa": true, "avisado": true}
    {"version_contrato": 1, "operacion": "buscar", "consulta": "…"}

Viene apagada. Este módulo es la única puerta: con la búsqueda apagada, `buscar` responde `apagada` sin abrir
ninguna conexión, la pida quien la pida. Encenderla la primera vez exige `avisado`, que dice que la persona ha
leído qué se envía y a quién.

A Exa solo va la consulta, a su dirección pública y sin cabeceras que digan quién pregunta. No se abren las
páginas encontradas: lo que se enseña de ellas lo trae la propia respuesta. Todo lo que vuelve es texto ajeno: sale de
aquí sin las marcas con las que un modelo separa los turnos.
"""
from __future__ import annotations

import http.client
import ipaddress
import json
import re
import urllib.error
import urllib.parse
import urllib.request
from typing import Any

from . import idioma, rutas, texto_ajeno, util

VERSION = 1
PROVEEDOR = {"id": "exa", "nombre": "Exa", "web": "https://exa.ai"}
URL = "https://mcp.exa.ai/mcp"
AJUSTES = rutas._p(f"{rutas.H}/.config/modelos-locales/busqueda-web.json", "busqueda-web.json")

MAX_ENTRADA = 8 * 1024
MAX_CONSULTA = 400
MAX_RESULTADOS = 5
MAX_FRAGMENTO = 1_200
MAX_BYTES = 2 * 1024 * 1024
PLAZO_S = 20
OPERACIONES = ("estado", "ajustar", "buscar")
# El servicio pide un objetivo además de la consulta. Es fijo: no lleva nada de la persona.
OBJETIVO = "Reliable and recent pages that answer the query"

_BLOQUES = re.compile(r"\n+---\n+(?=Title:)")
_LINEAS = re.compile(r"\r\n|\r|\n")
_CONTROL = re.compile(r"[\x00-\x1f\x7f\u200b-\u200f\u202a-\u202e\u2066-\u2069]+")
# 127.1, 0x7f.0.0.1 o 0177.0.0.1 también son este Mac para un navegador, y `ipaddress` no las reconoce.
_NUMERICO = re.compile(r"0x[0-9a-f]*|[0-9]+", re.IGNORECASE)
# Lo que puede llevar el nombre de un servidor: con `%` o corchetes colaría texto donde se enseña el sitio.
_SERVIDOR = re.compile(r"[a-z0-9._-]+")
_LIMITE = re.compile(r"rate.?limit|too many requests|quota|\b429\b", re.IGNORECASE)


class FalloBusqueda(Exception):
    def __init__(self, codigo: str):
        super().__init__(codigo)
        self.codigo = codigo


class _SinRedirecciones(urllib.request.HTTPRedirectHandler):
    """La consulta va a Exa y a nadie más: una redirección se trata como un fallo."""

    def redirect_request(self, req, fp, code, msg, headers, newurl):  # noqa: D102
        return None


def _abrir(peticion: urllib.request.Request, timeout: float):
    return urllib.request.build_opener(_SinRedirecciones).open(peticion, timeout=timeout)


def ajustes() -> dict[str, bool]:
    guardado = util.leer_json(AJUSTES)
    guardado = guardado if isinstance(guardado, dict) else {}
    avisado = guardado.get("avisado") is True
    return {"activa": avisado and guardado.get("activa") is True, "avisado": avisado}


def _ajustar(datos: dict[str, Any]) -> dict[str, bool]:
    if not isinstance(datos.get("activa"), bool):
        raise FalloBusqueda("entrada")
    avisado = ajustes()["avisado"] or datos.get("avisado") is True
    if datos["activa"] and not avisado:
        raise FalloBusqueda("sin_aviso")
    util.guardar_json(AJUSTES, {"activa": datos["activa"], "avisado": avisado}, modo=0o600)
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
    salida: list[dict[str, str | None]] = []
    vistos: set[str] = set()
    for bloque in bloques:
        cabecera, _, fragmento = bloque.partition("\nHighlights:")
        leidos = re.findall(r"^(Title|URL|Published|Author):[ \t]*(.*)$", cabecera, re.MULTILINE)
        campos = dict(leidos)
        # Un salto de línea en el título o en el autor escribe otra dirección: con algo repetido, no se sabe cuál vale.
        if len(campos) < len(leidos) or "\nHighlights:" in fragmento:
            continue
        enlace = _enlace(campos.get("URL", ""))
        if enlace is None or enlace in vistos:
            continue
        vistos.add(enlace)
        sitio = (urllib.parse.urlsplit(enlace).hostname or "").rstrip(".").removeprefix("www.")
        fecha = re.match(r"\d{4}-\d{2}-\d{2}", campos.get("Published", ""))
        titulo = texto_ajeno.sin_etiquetas(_limpio(campos.get("Title", ""), 200))
        salida.append({"titulo": sitio if titulo in ("", "N/A") else titulo, "url": enlace, "sitio": sitio,
                       "fecha": fecha.group() if fecha else None, "fragmento": texto_ajeno.sin_etiquetas(_limpio(fragmento, MAX_FRAGMENTO))})
    return salida


def _buscar(consulta: object, abrir) -> tuple[str, list[dict[str, str | None]]]:
    texto = _limpio(consulta, MAX_CONSULTA) if isinstance(consulta, str) else ""
    if not texto:
        raise FalloBusqueda("entrada")
    actual = ajustes()
    if not actual["activa"]:
        raise FalloBusqueda("apagada")
    cuerpo = {"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {
        "name": "web_search_exa",
        "arguments": {"query": texto, "objective": OBJETIVO, "numResults": MAX_RESULTADOS}}}
    peticion = urllib.request.Request(URL, data=json.dumps(cuerpo, ensure_ascii=False).encode("utf-8"), headers={
        "Content-Type": "application/json", "Accept": "application/json, text/event-stream",
        "User-Agent": "web-search-client/1.0"})
    try:
        with abrir(peticion, timeout=PLAZO_S) as respuesta:
            bruto = respuesta.read(MAX_BYTES + 1)
    except urllib.error.HTTPError as fallo:
        fallo.close()
        raise FalloBusqueda("limite" if fallo.code == 429 else "red") from fallo
    except (OSError, http.client.HTTPException) as fallo:   # lo segundo, una respuesta que se corta a medias
        raise FalloBusqueda("red") from fallo
    if len(bruto) > MAX_BYTES:
        raise FalloBusqueda("respuesta")
    return texto, _resultados(_texto_respuesta(bruto))


def operar(datos: object, *, abrir=_abrir) -> dict[str, Any]:
    salida: dict[str, Any] = {"version_contrato": VERSION, "estado": "ok", "error": None, "proveedor": PROVEEDOR}
    try:
        if not isinstance(datos, dict) or datos.get("version_contrato") != VERSION:
            raise FalloBusqueda("entrada")
        operacion = datos.get("operacion")
        if operacion == "estado":
            actual = ajustes()
            # Quien va a buscar sabe antes de pedir permiso que está apagada y dónde se enciende.
            return {**salida, **actual, "impedimento": None if actual["activa"] else idioma.texto("web_apagada")}
        if operacion == "ajustar":
            return {**salida, **_ajustar(datos)}
        if operacion == "buscar":
            consulta, resultados = _buscar(datos.get("consulta"), abrir)
            return {**salida, **ajustes(), "consulta": consulta, "resultados": resultados}
        raise FalloBusqueda("entrada")
    except FalloBusqueda as fallo:
        return {**salida, **ajustes(), "estado": "error",
                "error": {"codigo": fallo.codigo, "mensaje": idioma.texto(f"web_{fallo.codigo}")}}
