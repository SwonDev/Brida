"""Contratos de la API local unificada.

Simula el gateway de mcode-servidor (admisión + relay) como servidor HTTP en proceso,
y verifica el contrato de la API unificada contra él: seguridad web (DNS rebinding,
CSRF, Slowloris, 413/chunked, auth), OpenAI (chat/completions, completions, responses,
embeddings, models), Anthropic Messages y Ollama (/api/*), streaming, tool calls,
métricas, estructura de paquete y clientes reales (SDKs openai y anthropic si existen).
No toca red ni puertos vivos.
"""
from __future__ import annotations

import http.client
import io
import json
import os
import plistlib
import socket
import sys
import threading
import time
import types
import unittest
import urllib.error
import urllib.request
from email.message import Message
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from unittest import mock

DRAFT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
if DRAFT not in sys.path:
    sys.path.insert(0, DRAFT)

try:
    from gestor_modelos import unificada
    from gestor_modelos.unificada import sse as unificada_sse
    from gestor_modelos.unificada import traduccion as unificada_traduccion
    PAQUETE_TROCEADO = True
except ImportError:
    import unificada  # type: ignore[no-redef]
    unificada_sse = unificada  # type: ignore[assignment]
    unificada_traduccion = unificada  # type: ignore[assignment]
    PAQUETE_TROCEADO = False

MODELO_TEXTO = "modelo-texto"
MODELO_TOOL = "modelo-herramienta"
MODELO_TEXTO_Y_TOOL = "modelo-texto-y-herramienta"
MODELO_ERROR_STREAM = "modelo-error-stream"
MODELO_CAIDA_STREAM = "modelo-caida-stream"
MODELO_DESCONOCIDO = "modelo-inexistente"
MODELO_ESPACIO = "modelo-herramienta-de-espacio"
MODELO_CALLADO = "modelo-que-carga-y-razona"
MODELO_CON_BARRA = "org/modelo"
MODELO_TOOL_SIN_ARGS = "modelo-herramienta-sin-argumentos"
MODELO_ETIQUETA_SUELTA = "modelo-etiqueta-de-herramienta-suelta"
MODELO_TOOL_LARGO = "modelo-herramienta-larga"
ETIQUETA_SUELTA = '<tool_call>{"name": "buscar", "arguments": {"q": "hola"}}</tool_call>'


def _ssr_sse(eventos: list[dict]) -> bytes:
    """Manifiesta una secuencia de eventos SSE OpenAI como cuerpos de `data:`."""
    datos = []
    for e in eventos:
        datos.append(f"data: {json.dumps(e, ensure_ascii=False)}\n\n".encode())
    datos.append(b"data: [DONE]\n\n")
    return b"".join(datos)


def _cuerpo_chat_texto(ident: str, texto: str, prompt_tokens: int, completion_tokens: int) -> dict:
    return {
        "id": "chatcmpl-simulado",
        "object": "chat.completion",
        "created": int(time.time()),
        "model": ident,
        "choices": [{"index": 0,
                     "message": {"role": "assistant", "content": texto},
                     "finish_reason": "stop"}],
        "usage": {"prompt_tokens": prompt_tokens, "completion_tokens": completion_tokens,
                  "total_tokens": prompt_tokens + completion_tokens},
    }


def _chunk_chat(ident: str, contenido: str | None = None, tool_calls: list | None = None,
                razonamiento: str | None = None) -> dict:
    delta: dict = {}
    if contenido:
        delta["content"] = contenido
    if razonamiento:
        delta["reasoning_content"] = razonamiento
    if tool_calls:
        delta["tool_calls"] = tool_calls
    return {
        "id": "chatcmpl-simulado",
        "object": "chat.completion.chunk",
        "created": int(time.time()),
        "model": ident,
        "choices": [{"index": 0, "delta": delta, "finish_reason": None}],
    }


def _cuerpo_chat_tool(ident: str, nombre: str, argumentos: str,
                      prompt_tokens: int, completion_tokens: int) -> dict:
    return {
        "id": "chatcmpl-simulado",
        "object": "chat.completion",
        "created": int(time.time()),
        "model": ident,
        "choices": [{
            "index": 0,
            "message": {
                "role": "assistant",
                "content": None,
                "tool_calls": [{"id": "call_simulado_1", "type": "function",
                                "function": {"name": nombre, "arguments": argumentos}}],
            },
            "finish_reason": "tool_calls",
        }],
        "usage": {"prompt_tokens": prompt_tokens, "completion_tokens": completion_tokens,
                  "total_tokens": prompt_tokens + completion_tokens},
    }


def _stream_texto(ident: str) -> bytes:
    return _ssr_sse([
        _chunk_chat(ident, "hola "),
        _chunk_chat(ident, "mundo"),
        {"id": "chatcmpl-simulado", "object": "chat.completion.chunk",
         "created": int(time.time()), "model": ident,
         "choices": [{"index": 0, "delta": {}, "finish_reason": "stop"}],
         "usage": {"prompt_tokens": 7, "completion_tokens": 2, "total_tokens": 9}},
    ])


def _stream_texto_de(ident: str, texto: str) -> bytes:
    mitad = len(texto) // 2
    return _ssr_sse([
        _chunk_chat(ident, texto[:mitad]),
        _chunk_chat(ident, texto[mitad:]),
        {"id": "chatcmpl-simulado", "object": "chat.completion.chunk",
         "created": int(time.time()), "model": ident,
         "choices": [{"index": 0, "delta": {}, "finish_reason": "stop"}],
         "usage": {"prompt_tokens": 7, "completion_tokens": 8, "total_tokens": 15}},
    ])


def _stream_tool(ident: str, nombre: str, argumentos: str) -> bytes:
    return _ssr_sse([
        _chunk_chat(ident, tool_calls=[{"index": 0, "id": "call_simulado_1", "type": "function",
                                        "function": {"name": nombre, "arguments": ""}}]),
        _chunk_chat(ident, tool_calls=[{"index": 0, "id": None, "type": None,
                                        "function": {"arguments": argumentos}}]),
        {"id": "chatcmpl-simulado", "object": "chat.completion.chunk",
         "created": int(time.time()), "model": ident,
         "choices": [{"index": 0, "delta": {}, "finish_reason": "tool_calls"}],
         "usage": {"prompt_tokens": 7, "completion_tokens": 4, "total_tokens": 11}},
    ])


def _stream_texto_y_tool(ident: str, nombre: str, argumentos: str) -> bytes:
    return _ssr_sse([
        _chunk_chat(ident, "voy a buscar"),
        _chunk_chat(ident, tool_calls=[{"index": 0, "id": "call_simulado_2", "type": "function",
                                        "function": {"name": nombre, "arguments": ""}}]),
        _chunk_chat(ident, tool_calls=[{"index": 0, "id": None, "type": None,
                                        "function": {"arguments": argumentos}}]),
        {"id": "chatcmpl-simulado", "object": "chat.completion.chunk",
         "created": int(time.time()), "model": ident,
         "choices": [{"index": 0, "delta": {}, "finish_reason": "tool_calls"}],
         "usage": {"prompt_tokens": 9, "completion_tokens": 6, "total_tokens": 15}},
    ])


def _stream_callado(ident: str) -> bytes:
    """El gestor avisa de que carga el modelo y este razona antes de contestar."""
    return b": cargando\n\n" + _ssr_sse([_chunk_chat(ident, razonamiento="pienso")]).replace(
        b"data: [DONE]\n\n", b"") + _stream_texto(ident)


def _stream_error_mitad(ident: str) -> bytes:
    return _ssr_sse([
        _chunk_chat(ident, "parcial "),
        {"error": {"message": "fallo del backend a mitad", "type": "server_error"}},
    ])


class _SimuladorHandler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    server_version = "simulador-gestor"

    def log_message(self, *a):
        pass

    def _leer_cuerpo(self) -> bytes:
        n = int(self.headers.get("Content-Length") or 0)
        return self.rfile.read(n) if n else b""

    def _json(self, datos: dict, codigo: int = 200) -> None:
        cuerpo = json.dumps(datos).encode()
        self.send_response(codigo)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(cuerpo)))
        self.end_headers()
        self.wfile.write(cuerpo)

    def _texto(self, datos: bytes, codigo: int, tipo: str) -> None:
        self.send_response(codigo)
        self.send_header("Content-Type", tipo)
        self.send_header("Transfer-Encoding", "chunked")
        self.end_headers()
        for trozo in [datos[i:i + 4096] for i in range(0, len(datos), 4096)]:
            self.wfile.write(f"{len(trozo):X}\r\n".encode() + trozo + b"\r\n")
        self.wfile.write(b"0\r\n\r\n")
        self.wfile.flush()

    def _enviar_sse(self, evento: dict) -> bool:
        bloque = f"data: {json.dumps(evento, ensure_ascii=False)}\n\n".encode()
        try:
            self.wfile.write(f"{len(bloque):X}\r\n".encode() + bloque + b"\r\n")
            self.wfile.flush()
            return True
        except (BrokenPipeError, ConnectionResetError, OSError):
            return False

    def _stream_tool_largo(self, ident: str) -> None:
        registros = self.server.eventos  # type: ignore[attr-defined]
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Transfer-Encoding", "chunked")
        self.end_headers()
        try:
            primero = _chunk_chat(ident, tool_calls=[{"index": 0, "id": "call_largo", "type": "function",
                                                      "function": {"name": "buscar", "arguments": '{"q":"'}}])
            if not self._enviar_sse(primero):
                registros.append(("cortado", 0))
                return
            for i in range(1, 600):
                if not self._enviar_sse(_chunk_chat(ident, tool_calls=[{"index": 0, "id": None, "type": None,
                                                                        "function": {"arguments": "x"}}])):
                    registros.append(("cortado", i))
                    return
                time.sleep(0.01)
            if not self._enviar_sse(_chunk_chat(ident, tool_calls=[{"index": 0, "id": None, "type": None,
                                                                    "function": {"arguments": '"}'}}])):
                registros.append(("cortado", 600))
                return
            self._enviar_sse({
                "id": "chatcmpl-simulado", "object": "chat.completion.chunk",
                "created": int(time.time()), "model": ident,
                "choices": [{"index": 0, "delta": {}, "finish_reason": "tool_calls"}],
                "usage": {"prompt_tokens": 7, "completion_tokens": 600, "total_tokens": 607},
            })
            self.wfile.write(b"0\r\n\r\n")
            self.wfile.flush()
            registros.append(("completo", 600))
        except (BrokenPipeError, ConnectionResetError, OSError):
            registros.append(("cortado", -1))

    def _proxy(self, metodo: str) -> None:
        ruta = self.path.split("?")[0].rstrip("/")
        cuerpo = self._leer_cuerpo() if metodo == "POST" else b""
        self.server.captura.append((metodo, ruta, cuerpo))  # type: ignore[attr-defined]
        if metodo != "POST":
            return self._json({"error": {"message": "método no soportado"}}, 405)
        try:
            peticion = json.loads(cuerpo or b"{}")
        except ValueError:
            return self._json({"error": {"message": "cuerpo JSON inválido"}}, 400)
        modelo = peticion.get("model") or ""
        if modelo == MODELO_DESCONOCIDO:
            return self._json({"error": {"message": f"falta «model» o no está en el catálogo: {modelo}"}}, 400)
        if ruta == "/v1/chat/completions":
            if peticion.get("stream") is True:
                if modelo == MODELO_CAIDA_STREAM:
                    self.send_response(200)
                    self.send_header("Content-Type", "text/event-stream")
                    self.send_header("Transfer-Encoding", "chunked")
                    self.end_headers()
                    parcial = f"data: {json.dumps(_chunk_chat(modelo, 'parcial '))}\n\n".encode()
                    self.wfile.write(f"{len(parcial):X}\r\n".encode() + parcial + b"\r\n")
                    self.wfile.flush()
                    self.close_connection = True
                    return
                if modelo == MODELO_ERROR_STREAM:
                    return self._texto(_stream_error_mitad(modelo), 200, "text/event-stream")
                if modelo == MODELO_TEXTO_Y_TOOL:
                    return self._texto(_stream_texto_y_tool(modelo, "buscar", '{"q":"hola"}'), 200, "text/event-stream")
                if modelo == MODELO_ESPACIO:
                    return self._texto(_stream_tool(modelo, "metas__leer", "{}"), 200, "text/event-stream")
                if modelo == MODELO_CALLADO:
                    return self._texto(_stream_callado(modelo), 200, "text/event-stream")
                if modelo == MODELO_TOOL_SIN_ARGS:
                    return self._texto(_stream_tool(modelo, "ping", ""), 200, "text/event-stream")
                if modelo == MODELO_ETIQUETA_SUELTA:
                    return self._texto(_stream_texto_de(modelo, ETIQUETA_SUELTA), 200, "text/event-stream")
                if modelo == MODELO_TOOL_LARGO:
                    return self._stream_tool_largo(modelo)
                if modelo == MODELO_TOOL:
                    return self._texto(_stream_tool(modelo, "buscar", '{"q":"hola"}'), 200, "text/event-stream")
                return self._texto(_stream_texto(modelo), 200, "text/event-stream")
            if modelo == MODELO_TOOL_SIN_ARGS:
                return self._json(_cuerpo_chat_tool(modelo, "ping", "", 7, 4))
            if modelo == MODELO_ETIQUETA_SUELTA:
                return self._json(_cuerpo_chat_texto(modelo, ETIQUETA_SUELTA, 7, 8))
            if modelo == MODELO_TOOL:
                return self._json(_cuerpo_chat_tool(modelo, "buscar", '{"q":"hola"}', 7, 4))
            return self._json(_cuerpo_chat_texto(modelo, "hola mundo", 7, 2))
        if ruta == "/v1/completions":
            return self._json({
                "id": "cmpl-simulado", "object": "text_completion", "created": int(time.time()),
                "model": modelo,
                "choices": [{"index": 0, "text": "hola mundo", "finish_reason": "stop", "logprobs": None}],
                "usage": {"prompt_tokens": 5, "completion_tokens": 2, "total_tokens": 7},
            })
        if ruta == "/v1/embeddings":
            entrada = peticion.get("input") or []
            n = len(entrada) if isinstance(entrada, list) else 1
            return self._json({
                "object": "list",
                "data": [{"object": "embedding", "index": i, "embedding": [0.1 * (i + 1), 0.2, 0.3]} for i in range(max(1, n))],
                "model": modelo,
                "usage": {"prompt_tokens": 3, "total_tokens": 3},
            })
        if ruta == "/v1/responses":
            return self._json({"error": {"message": "la ruta /v1/responses del gateway es inaccesible"}}, 404)
        self._json({"error": {"message": f"ruta desconocida: {ruta}"}}, 404)

    def do_GET(self) -> None:
        ruta = self.path.split("?")[0].rstrip("/")
        if ruta == "/health":
            return self._json({"status": "ok", "instancia": "simulado"})
        if ruta in ("/v1/models", "/models"):
            if getattr(self.server, "modo", None) == "503":
                return self._json({"error": {"message": "el backend aún no está listo"}}, 503)
            if getattr(self.server, "modo", None) == "503-html":
                self.send_response(503)
                self.send_header("Content-Length", "13")
                self.end_headers()
                self.wfile.write(b"<html></html>")
                return
            if getattr(self.server, "modo", None) == "html":
                cuerpo = b"<html><body>Hotel: identificate</body></html>"
                self.send_response(200)
                self.send_header("Content-Type", "text/html")
                self.send_header("Content-Length", str(len(cuerpo)))
                self.end_headers()
                self.wfile.write(cuerpo)
                return
            return self._json({"object": "list", "data": [
                {"id": MODELO_TEXTO, "object": "model", "owned_by": "simulado"},
                {"id": MODELO_TOOL, "object": "model", "owned_by": "simulado"},
                {"id": MODELO_TEXTO_Y_TOOL, "object": "model", "owned_by": "simulado"},
                {"id": MODELO_CON_BARRA, "object": "model", "owned_by": "simulado"},
            ]})
        return self._json({"error": {"message": f"ruta desconocida: {ruta}"}}, 404)

    def do_POST(self) -> None:
        self._proxy("POST")


class SimuladorGestor:
    """Servidor HTTP que actúa de gateway de mcode-servidor (sin admisión ni carga)."""

    def __init__(self, modo: str | None = None):
        self.captura: list[tuple[str, str, bytes]] = []
        self.eventos: list[tuple[str, int]] = []
        self.srv = ThreadingHTTPServer(("127.0.0.1", 0), _SimuladorHandler)
        self.srv.captura = self.captura  # type: ignore[attr-defined]
        self.srv.eventos = self.eventos  # type: ignore[attr-defined]
        self.srv.modo = modo  # type: ignore[attr-defined]
        self.puerto = self.srv.server_address[1]
        self.hilo = threading.Thread(target=self.srv.serve_forever, daemon=True)

    def __enter__(self):
        self.hilo.start()
        return self

    def __exit__(self, *a):
        self.srv.shutdown()
        self.srv.server_close()

    def url(self) -> str:
        return f"http://127.0.0.1:{self.puerto}"


class ServidorUnificada(unittest.TestCase):
    """Base: servidor unificado en proceso + simulador de gateway."""

    token: str | None = None
    max_cuerpo: int | None = None
    timeout_srv: float | None = None
    max_conexiones: int | None = None
    max_memoria_cuerpos: int | None = None
    modo_gateway: str | None = None

    def setUp(self):
        self.sim = SimuladorGestor(modo=self.modo_gateway)
        self.sim.__enter__()
        kwargs: dict = {}
        if self.token is not None:
            kwargs["token"] = self.token
        if self.max_cuerpo is not None:
            kwargs["max_cuerpo"] = self.max_cuerpo
        if self.timeout_srv is not None:
            kwargs["timeout"] = self.timeout_srv
        if self.max_conexiones is not None:
            kwargs["max_conexiones"] = self.max_conexiones
        if self.max_memoria_cuerpos is not None:
            kwargs["max_memoria_cuerpos"] = self.max_memoria_cuerpos
        self.srv = unificada.crear_servidor(puerto=0, gestor_url=self.sim.url(), **kwargs)
        self.puerto = self.srv.server_address[1]
        self.hilo_srv = threading.Thread(target=self.srv.serve_forever, daemon=True)
        self.hilo_srv.start()

    def tearDown(self):
        self.srv.shutdown()
        self.srv.server_close()
        self.sim.__exit__()

    def ahora_token(self):
        return {"Authorization": f"Bearer {self.token}"} if self.token else {}

    def request(self, metodo: str, ruta: str, cuerpo: dict | None = None,
                headers: dict | None = None, timeout: float = 15,
                raw_body: bytes | None = None):
        if raw_body is not None:
            datos = raw_body
        else:
            datos = json.dumps(cuerpo).encode() if cuerpo is not None else None
        cabeceras = dict(self.ahora_token())
        if datos is not None:
            cabeceras["Content-Type"] = "application/json"
            cabeceras["Content-Length"] = str(len(datos))
        elif metodo == "POST":
            cabeceras["Content-Type"] = "application/json"
        if headers:
            cabeceras.update(headers)
        req = urllib.request.Request(f"http://127.0.0.1:{self.puerto}{ruta}", data=datos,
                                     method=metodo, headers=cabeceras)
        try:
            with urllib.request.urlopen(req, timeout=timeout) as resp:
                return resp.status, resp.read(), resp.headers
        except urllib.error.HTTPError as e:
            return e.code, e.read(), e.headers

    def json_request(self, metodo: str, ruta: str, cuerpo: dict | None = None,
                     headers: dict | None = None):
        codigo, cuerpo_raw, cabeceras = self.request(metodo, ruta, cuerpo, headers)
        return codigo, json.loads(cuerpo_raw), cabeceras

    def eventos_sse_con_tipo(self, cuerpo: str) -> list[tuple[str | None, dict]]:
        """Descompone SSE en pares (event_name, json_data)."""
        eventos = []
        for bloque in cuerpo.split("\n\n"):
            ev_name = None
            data_lines = []
            for linea in bloque.splitlines():
                linea = linea.strip()
                if linea.startswith("event:"):
                    ev_name = linea[len("event:"):].strip()
                elif linea.startswith("data:"):
                    data_lines.append(linea[len("data:"):].strip())
            if not data_lines:
                continue
            raw = "\n".join(data_lines)
            if raw == "[DONE]":
                continue
            try:
                eventos.append((ev_name, json.loads(raw)))
            except ValueError:
                pass
        return eventos

    def eventos_sse(self, cuerpo: str) -> list[dict]:
        return [d for _, d in self.eventos_sse_con_tipo(cuerpo)]

    def lines_ndjson(self, cuerpo: str) -> list[dict]:
        return [json.loads(linea) for linea in cuerpo.splitlines() if linea.strip()]

    def cortar_stream(self, ruta: str, cuerpo: dict, marca: bytes, tiempo: float = 5.0) -> bytes:
        """Abre un stream y cierra la conexión del cliente en cuanto aparece la marca."""
        datos = json.dumps(cuerpo).encode()
        peticion = (
            f"POST {ruta} HTTP/1.1\r\nHost: 127.0.0.1:{self.puerto}\r\n"
            "Content-Type: application/json\r\n"
            f"Content-Length: {len(datos)}\r\nConnection: close\r\n\r\n"
        ).encode() + datos
        sock = socket.create_connection(("127.0.0.1", self.puerto), timeout=tiempo)
        recibido = b""
        try:
            sock.sendall(peticion)
            sock.settimeout(tiempo)
            while marca not in recibido and len(recibido) < 65536:
                trozo = sock.recv(4096)
                if not trozo:
                    break
                recibido += trozo
        finally:
            sock.close()
        return recibido

    def esperar_corte(self, tiempo: float = 5.0) -> None:
        limite = time.time() + tiempo
        while time.time() < limite and not any(e[0] == "cortado" for e in self.sim.eventos):
            time.sleep(0.02)
        self.assertTrue(any(e[0] == "cortado" for e in self.sim.eventos),
                        f"el gateway siguió generando tras cortar el cliente: {self.sim.eventos[-3:]}")
        self.assertFalse(any(e[0] == "completo" for e in self.sim.eventos),
                         "el servicio terminó la herramienta aunque el cliente cortó")


# ---------------------------------------------------------------------------
# DNS rebinding y CSRF
# ---------------------------------------------------------------------------

class TestSeguridadWeb(ServidorUnificada):
    def _raw_http(self, req_bytes: bytes) -> tuple[int, dict[str, str], bytes]:
        with socket.create_connection(("127.0.0.1", self.puerto), timeout=5) as s:
            s.sendall(req_bytes)
            s.shutdown(socket.SHUT_WR)
            chunks = []
            while True:
                b = s.recv(4096)
                if not b:
                    break
                chunks.append(b)
        raw = b"".join(chunks)
        head, _, body = raw.partition(b"\r\n\r\n")
        lines = head.decode("iso-8859-1", "replace").split("\r\n")
        status = int(lines[0].split()[1])
        hdrs = {}
        for l in lines[1:]:
            if ":" in l:
                k, v = l.split(":", 1)
                hdrs[k.strip().lower()] = v.strip()
        return status, hdrs, body

    def test_rechaza_host_ajeno_403(self):
        req = "GET /health HTTP/1.1\r\nHost: evil.example\r\nConnection: close\r\n\r\n".encode()
        status, _, _ = self._raw_http(req)
        self.assertEqual(status, 403)

    def test_admite_el_puerto_de_un_tunel(self):
        req = "GET /health HTTP/1.1\r\nHost: 127.0.0.1:9999\r\nConnection: close\r\n\r\n".encode()
        status, _, _ = self._raw_http(req)
        self.assertEqual(status, 200)

    def test_rechaza_origin_ajeno_403(self):
        codigo, _, _ = self.request("GET", "/health", headers={"Origin": "http://evil.example"})
        self.assertEqual(codigo, 403)

    def test_acepta_origin_loopback_mismo_puerto(self):
        codigo, _, _ = self.request("GET", "/health", headers={"Origin": f"http://127.0.0.1:{self.puerto}"})
        self.assertEqual(codigo, 200)

    def test_post_sin_content_type_json_415(self):
        cuerpo = json.dumps({"model": MODELO_TEXTO, "messages": [{"role": "user", "content": "hola"}]}).encode()
        codigo, _, _ = self.request("POST", "/v1/chat/completions", raw_body=cuerpo,
                                    headers={"Content-Type": "text/plain"})
        self.assertEqual(codigo, 415)

    def test_post_content_type_json_con_charset_200(self):
        cuerpo = json.dumps({"model": MODELO_TEXTO, "messages": [{"role": "user", "content": "hola"}]}).encode()
        codigo, _, _ = self.request("POST", "/v1/chat/completions", raw_body=cuerpo,
                                    headers={"Content-Type": "application/json; charset=utf-8"})
        self.assertEqual(codigo, 200)

    def test_options_explicito_sin_cors_abierto(self):
        req = (
            f"OPTIONS /v1/chat/completions HTTP/1.1\r\n"
            f"Host: 127.0.0.1:{self.puerto}\r\n"
            f"Connection: close\r\n\r\n"
        ).encode()
        status, hdrs, _ = self._raw_http(req)
        self.assertEqual(status, 204)
        self.assertIn("allow", hdrs)
        self.assertNotEqual(hdrs.get("access-control-allow-origin"), "*")

    def test_options_origin_ajeno_403(self):
        req = (
            f"OPTIONS /v1/chat/completions HTTP/1.1\r\n"
            f"Host: 127.0.0.1:{self.puerto}\r\n"
            f"Origin: http://evil.example\r\n"
            f"Connection: close\r\n\r\n"
        ).encode()
        status, hdrs, _ = self._raw_http(req)
        self.assertEqual(status, 403)
        self.assertNotIn("access-control-allow-origin", hdrs)


# ---------------------------------------------------------------------------
# Slowloris (timeouts, límite de conexiones, límite de memoria)
# ---------------------------------------------------------------------------

class TestSlowloris(ServidorUnificada):
    timeout_srv = 0.4
    max_conexiones = 2
    max_memoria_cuerpos = 256

    def test_timeout_lectura_cuerpo_lento(self):
        t0 = time.monotonic()
        with socket.create_connection(("127.0.0.1", self.puerto), timeout=3) as s:
            s.sendall(
                f"POST /v1/chat/completions HTTP/1.1\r\n"
                f"Host: 127.0.0.1:{self.puerto}\r\n"
                f"Content-Type: application/json\r\n"
                f"Content-Length: 100\r\n\r\n"
                f"{{}} ".encode()
            )
            data = s.recv(4096)
        dt = time.monotonic() - t0
        self.assertLess(dt, 2.5)
        if data:
            self.assertIn(b"408", data.split(b"\r\n", 1)[0])

    def test_cuerpo_ya_preleido_se_lee_entero(self):
        # Claude Code manda más de 64 KiB por turno y todo puede caer en el búfer de rfile.
        cuerpo = b"x" * 78_756
        servidor, cliente = socket.socketpair()
        self.addCleanup(servidor.close)
        self.addCleanup(cliente.close)
        manejador = self.srv.RequestHandlerClass
        peticion = manejador.__new__(manejador)
        peticion.headers = Message()
        peticion.headers["Content-Length"] = str(len(cuerpo))
        peticion.connection = servidor
        peticion.rfile = io.BufferedReader(io.BytesIO(cuerpo), 131_072)
        peticion.rfile.peek(1)
        with mock.patch.object(manejador, "_max_cuerpo", len(cuerpo)), \
                mock.patch.object(manejador, "_presupuesto_memoria", mock.Mock()):
            self.assertEqual(peticion._leer_cuerpo(), cuerpo)

    def test_limite_conexiones_concurrentes_503(self):
        retenidas = []
        try:
            for _ in range(2):
                s = socket.create_connection(("127.0.0.1", self.puerto), timeout=2)
                s.sendall(f"POST /v1/chat/completions HTTP/1.1\r\nHost: 127.0.0.1:{self.puerto}\r\n".encode())
                retenidas.append(s)
            time.sleep(0.05)
            with socket.create_connection(("127.0.0.1", self.puerto), timeout=2) as s3:
                s3.sendall(f"GET /health HTTP/1.1\r\nHost: 127.0.0.1:{self.puerto}\r\nConnection: close\r\n\r\n".encode())
                resp = s3.recv(4096)
            self.assertIn(b"503", resp.split(b"\r\n", 1)[0])
        finally:
            for s in retenidas:
                try:
                    s.close()
                except Exception:
                    pass

    def test_limite_memoria_cuerpos_503(self):
        # max_memoria_cuerpos=256 (por debajo de max_cuerpo=16 MiB): un cuerpo de 400 bytes devuelve 503.
        cuerpo = {"model": MODELO_TEXTO, "messages": [{"role": "user", "content": "a" * 400}]}
        codigo, _, _ = self.request("POST", "/v1/chat/completions", cuerpo)
        self.assertEqual(codigo, 503)

    def test_goteo_lento_corta_al_vencer_plazo_total(self):
        t0 = time.monotonic()
        with socket.create_connection(("127.0.0.1", self.puerto), timeout=5) as s:
            s.sendall(
                f"POST /v1/chat/completions HTTP/1.1\r\n"
                f"Host: 127.0.0.1:{self.puerto}\r\n"
                f"Content-Type: application/json\r\n"
                f"Content-Length: 40\r\n\r\n".encode()
            )
            s.settimeout(0.3)
            cortado = False
            for _ in range(30):
                try:
                    s.sendall(b" ")
                except (BrokenPipeError, ConnectionResetError, OSError):
                    cortado = True
                    break
                time.sleep(0.15)
                if time.monotonic() - t0 > 2.0:
                    break
            try:
                data = s.recv(4096)
            except Exception:
                data = b""
        dt = time.monotonic() - t0
        self.assertLess(dt, 1.8, f"El goteo lento no se cortó al vencer el plazo total (tardó {dt:.2f}s)")
        self.assertTrue(cortado or b"408" in data, f"Se esperaba corte o 408; data={data!r}")


class TestSlowlorisGoteoPresupuesto(ServidorUnificada):
    timeout_srv = 0.5
    max_conexiones = 8
    max_cuerpo = 1024
    max_memoria_cuerpos = 4096

    def test_cuatro_conexiones_goteo_no_bloquean_peticion_legitima(self):
        parar = threading.Event()
        errores_goteo: list[str] = []

        def goteo():
            try:
                with socket.create_connection(("127.0.0.1", self.puerto), timeout=3) as s:
                    s.sendall(
                        f"POST /v1/chat/completions HTTP/1.1\r\n"
                        f"Host: 127.0.0.1:{self.puerto}\r\n"
                        f"Content-Type: application/json\r\n"
                        f"Content-Length: 1024\r\n\r\n".encode()
                    )
                    while not parar.is_set():
                        try:
                            s.sendall(b"x")
                        except OSError:
                            break
                        time.sleep(0.15)
            except OSError as e:
                errores_goteo.append(str(e))

        hilos = [threading.Thread(target=goteo, daemon=True) for _ in range(4)]
        for h in hilos:
            h.start()
        try:
            # Esperar a que venza el plazo total (0.5 s) + pequeño margen.
            time.sleep(0.85)
            codigo, datos, _ = self.json_request(
                "POST",
                "/v1/chat/completions",
                {"model": MODELO_TEXTO, "messages": [{"role": "user", "content": "legitima"}]},
            )
            self.assertEqual(codigo, 200, f"La petición legítima quedó bloqueada: {codigo} {datos}")
            self.assertEqual(datos["choices"][0]["message"]["content"], "hola mundo")
        finally:
            parar.set()
            for h in hilos:
                h.join(timeout=2)


# ---------------------------------------------------------------------------
# 413 y Transfer-Encoding: chunked
# ---------------------------------------------------------------------------

class TestCuerpoExcesivoYChunked(ServidorUnificada):
    max_cuerpo = 256

    def test_cuerpo_mayor_que_el_limite_413(self):
        cuerpo = {"model": MODELO_TEXTO,
                  "messages": [{"role": "user", "content": "x" * 512}]}
        codigo, _, _ = self.request("POST", "/v1/chat/completions", cuerpo)
        self.assertEqual(codigo, 413)

    def test_413_cierra_conexion_sin_desincronizar(self):
        payload = json.dumps({"model": MODELO_TEXTO, "messages": [{"role": "user", "content": "x" * 512}]}).encode()
        with socket.create_connection(("127.0.0.1", self.puerto), timeout=5) as s:
            req = (
                f"POST /v1/chat/completions HTTP/1.1\r\n"
                f"Host: 127.0.0.1:{self.puerto}\r\n"
                f"Content-Type: application/json\r\n"
                f"Content-Length: {len(payload)}\r\n"
                f"Connection: keep-alive\r\n\r\n"
            ).encode() + payload
            s.sendall(req)
            s.settimeout(1.0)
            chunks = []
            try:
                while True:
                    b = s.recv(4096)
                    if not b:
                        break
                    chunks.append(b)
            except socket.timeout:
                pass
        raw = b"".join(chunks)
        # Debe haber exactamente una respuesta HTTP (413) con Connection: close, no un segundo 400.
        self.assertEqual(raw.count(b"HTTP/1.1 "), 1, f"Respuestas múltiples por desincronización: {raw!r}")
        self.assertIn(b"413", raw.split(b"\r\n", 1)[0])
        self.assertIn(b"connection: close", raw.lower())

    def test_chunked_en_peticion_rechazado(self):
        with socket.create_connection(("127.0.0.1", self.puerto), timeout=5) as s:
            req = (
                f"POST /v1/chat/completions HTTP/1.1\r\n"
                f"Host: 127.0.0.1:{self.puerto}\r\n"
                f"Content-Type: application/json\r\n"
                f"Transfer-Encoding: chunked\r\n"
                f"Connection: close\r\n\r\n"
                f"2\r\n{{}}\r\n0\r\n\r\n"
            ).encode()
            s.sendall(req)
            resp = s.recv(4096)
        primera = resp.split(b"\r\n", 1)[0]
        self.assertTrue(b"501" in primera or b"411" in primera, f"Estado inesperado para chunked: {primera!r}")

    def test_una_cabecera_repetida_no_deja_el_cuerpo_en_la_conexion(self):
        for cabeceras, estado in (("Content-Length: 0\r\nContent-Length: 2", b"400"),
                                  ("Transfer-Encoding:\r\nTransfer-Encoding: chunked", b"501")):
            with self.subTest(cabeceras=cabeceras), socket.create_connection(("127.0.0.1", self.puerto), timeout=5) as s:
                s.sendall(f"POST /v1/chat/completions HTTP/1.1\r\nHost: 127.0.0.1:{self.puerto}\r\n"
                          f"Content-Type: application/json\r\n{cabeceras}\r\n\r\n{{}}".encode())
                raw = b""
                while trozo := s.recv(4096):
                    raw += trozo
                self.assertEqual([r[:3] for r in raw.split(b"HTTP/1.1 ")[1:]], [estado])


# ---------------------------------------------------------------------------
# Autenticación (solo env/Keychain, nunca argv, no vacío)
# ---------------------------------------------------------------------------

class TestSoloLoopbackYAuthConfig(unittest.TestCase):
    def test_rechaza_0_0_0_0(self):
        with self.assertRaises(unificada.ErrorConfig):
            unificada.analizar_host("0.0.0.0")

    def test_acepta_loopback(self):
        for host in ("127.0.0.1", "localhost", "::1"):
            self.assertEqual(unificada.analizar_host(host), host)

    def test_rechaza_gestor_no_loopback(self):
        with self.assertRaises(unificada.ErrorConfig):
            unificada.crear_servidor(puerto=0, gestor_url="http://192.168.1.1:8792")

    def test_rechaza_gestor_sin_esquema(self):
        with self.assertRaises(unificada.ErrorConfig):
            unificada.crear_servidor(puerto=0, gestor_url="192.168.1.1:8792")

    def test_rechaza_token_vacio_en_servidor(self):
        with self.assertRaises(unificada.ErrorConfig):
            unificada.crear_servidor(puerto=0, gestor_url="http://127.0.0.1:1", token="")
        with self.assertRaises(unificada.ErrorConfig):
            unificada.crear_servidor(puerto=0, gestor_url="http://127.0.0.1:1", token="   ")

    def test_cli_no_acepta_token_por_argv(self):
        with self.assertRaises(SystemExit) as ctx:
            unificada.main(["--gestor", "http://127.0.0.1:1", "--token", "secreto-en-ps"])
        self.assertEqual(ctx.exception.code, 2)

    def test_cli_rechaza_env_token_vacio(self):
        with mock.patch.dict(os.environ, {"UNIFICADA_TOKEN": ""}, clear=False):
            rc = unificada.main(["--puerto", "0", "--gestor", "http://127.0.0.1:1"])
            self.assertEqual(rc, 2)

    def test_leer_token_keychain(self):
        fake = mock.Mock(returncode=0, stdout="secreto-keychain\n")
        with mock.patch("gestor_modelos.unificada.servidor.subprocess.run", return_value=fake):
            self.assertEqual(unificada.leer_token_keychain("org.ejemplo.unificada"), "secreto-keychain")

    def test_cli_exige_gestor_obligatorio(self):
        with self.assertRaises(SystemExit) as ctx:
            unificada.main(["--puerto", "0"])
        self.assertEqual(ctx.exception.code, 2)

    def test_servidor_exige_gestor_url(self):
        factory = getattr(unificada, "crear_servidor", unificada.servidor)
        with self.assertRaises((TypeError, unificada.ErrorConfig)):
            factory(puerto=0)  # type: ignore[call-arg]


class TestSalud(ServidorUnificada):
    def test_health_200(self):
        self.assertEqual(self.request("GET", "/health")[0], 200)

    def test_ruta_desconocida_404(self):
        codigo, _, _ = self.request("GET", "/no-existe")
        self.assertEqual(codigo, 404)


class TestOpenAI(ServidorUnificada):
    def test_chat_no_stream_relay(self):
        cuerpo = {"model": MODELO_TEXTO, "messages": [{"role": "user", "content": "hola"}]}
        codigo, datos, _ = self.json_request("POST", "/v1/chat/completions", cuerpo)
        self.assertEqual(codigo, 200)
        self.assertEqual(datos["model"], MODELO_TEXTO)
        self.assertEqual(datos["choices"][0]["message"]["content"], "hola mundo")
        self.assertEqual(datos["usage"]["prompt_tokens"], 7)

    def test_chat_stream_relay(self):
        cuerpo = {"model": MODELO_TEXTO, "messages": [{"role": "user", "content": "hola"}],
                  "stream": True}
        codigo, cuerpo_raw, _ = self.request("POST", "/v1/chat/completions", cuerpo)
        self.assertEqual(codigo, 200)
        events = self.eventos_sse(cuerpo_raw.decode("utf-8", "replace"))
        self.assertGreaterEqual(len(events), 2)
        texto = "".join(e.get("choices", [{}])[0].get("delta", {}).get("content", "")
                        for e in events)
        self.assertEqual(texto, "hola mundo")

    def test_completions_passthrough(self):
        cuerpo = {"model": MODELO_TEXTO, "prompt": "hola"}
        codigo, datos, _ = self.json_request("POST", "/v1/completions", cuerpo)
        self.assertEqual(codigo, 200)
        self.assertEqual(datos["choices"][0]["text"], "hola mundo")

    def test_embeddings_passthrough(self):
        cuerpo = {"model": MODELO_TEXTO, "input": ["hola"]}
        codigo, datos, _ = self.json_request("POST", "/v1/embeddings", cuerpo)
        self.assertEqual(codigo, 200)
        self.assertEqual(datos["data"][0]["embedding"], [0.1, 0.2, 0.3])

    def test_models_list(self):
        codigo, datos, _ = self.json_request("GET", "/v1/models")
        self.assertEqual(codigo, 200)
        ids = [m["id"] for m in datos["data"]]
        self.assertIn(MODELO_TEXTO, ids)

    def test_modelo_uno_con_barra_codificada_se_encuentra(self):
        codigo, datos, _ = self.json_request("GET", "/v1/models/org%2Fmodelo")
        self.assertEqual(codigo, 200)
        self.assertEqual(datos["id"], MODELO_CON_BARRA)

    def test_chat_etiqueta_de_herramienta_sin_pedir_tools_sigue_siendo_texto(self):
        cuerpo = {"model": MODELO_ETIQUETA_SUELTA, "stream": False,
                  "messages": [{"role": "user", "content": "hola"}]}
        codigo, datos, _ = self.json_request("POST", "/v1/chat/completions", cuerpo)
        self.assertEqual(codigo, 200)
        mensaje = datos["choices"][0]["message"]
        self.assertEqual(mensaje.get("content"), ETIQUETA_SUELTA)
        self.assertNotIn("tool_calls", mensaje)
        self.assertNotIn("tools", json.loads(self.sim.captura[-1][2]))

    def test_chat_parar_mitad_de_herramienta_cierra_el_turno(self):
        cuerpo = {"model": MODELO_TOOL_LARGO, "stream": True,
                  "messages": [{"role": "user", "content": "busca"}],
                  "tools": [{"type": "function", "function": {
                      "name": "buscar", "description": "Busca", "parameters": {"type": "object"}}}]}
        recibido = self.cortar_stream("/v1/chat/completions", cuerpo, b'"tool_calls"')
        self.assertIn(b'"tool_calls"', recibido)
        self.esperar_corte()

    def test_modelo_desconocido_pasa_el_error(self):
        cuerpo = {"model": MODELO_DESCONOCIDO, "messages": [{"role": "user", "content": "x"}]}
        codigo, _, _ = self.json_request("POST", "/v1/chat/completions", cuerpo)
        self.assertEqual(codigo, 400)


# ---------------------------------------------------------------------------
# Responses API (eventos exactos, include_usage, errores, input_image, previous_response_id)
# ---------------------------------------------------------------------------

class TestResponses(ServidorUnificada):
    def test_responses_no_stream_texto(self):
        cuerpo = {"model": MODELO_TEXTO, "input": "hola qué hay"}
        codigo, datos, _ = self.json_request("POST", "/v1/responses", cuerpo)
        self.assertEqual(codigo, 200)
        self.assertEqual(datos["object"], "response")
        self.assertEqual(datos["status"], "completed")
        self.assertEqual(datos["output_text"], "hola mundo")
        self.assertTrue(datos["output"])
        self.assertEqual(datos["output"][0]["type"], "message")
        self.assertEqual(datos["output"][0]["status"], "completed")
        peticion = json.loads(self.sim.captura[-1][2])
        self.assertEqual(peticion["messages"], [{"role": "user", "content": "hola qué hay"}])

    def test_responses_no_stream_instrucciones(self):
        cuerpo = {"model": MODELO_TEXTO, "input": "hola", "instructions": "eres breve"}
        codigo, _, _ = self.json_request("POST", "/v1/responses", cuerpo)
        self.assertEqual(codigo, 200)
        peticion = json.loads(self.sim.captura[-1][2])
        self.assertEqual(peticion["messages"][0], {"role": "system", "content": "eres breve"})

    def test_responses_stream_texto_eventos_oficiales(self):
        cuerpo = {"model": MODELO_TEXTO, "input": "hola", "stream": True}
        codigo, cuerpo_raw, _ = self.request("POST", "/v1/responses", cuerpo)
        self.assertEqual(codigo, 200)
        peticion = json.loads(self.sim.captura[-1][2])
        self.assertEqual(peticion.get("stream_options"), {"include_usage": True})

        pares = self.eventos_sse_con_tipo(cuerpo_raw.decode("utf-8", "replace"))
        eventos = [d for _, d in pares]
        tipos = [e["type"] for e in eventos]
        # Secuencia estricta de eventos oficiales
        for requerido in (
            "response.created",
            "response.in_progress",
            "response.output_item.added",
            "response.content_part.added",
            "response.output_text.delta",
            "response.output_text.done",
            "response.content_part.done",
            "response.output_item.done",
            "response.completed",
        ):
            self.assertIn(requerido, tipos, f"Falta evento {requerido} en {tipos}")

        # sequence_number presente y estrictamente creciente
        seqs = [e["sequence_number"] for e in eventos]
        self.assertEqual(seqs, list(range(seqs[0], seqs[0] + len(seqs))))

        # output_item.added y output_item.done tienen item y output_index
        added = next(e for e in eventos if e["type"] == "response.output_item.added")
        self.assertEqual(added["output_index"], 0)
        self.assertEqual(added["item"]["type"], "message")
        item_id = added["item"]["id"]
        self.assertTrue(item_id)

        part_added = next(e for e in eventos if e["type"] == "response.content_part.added")
        self.assertEqual(part_added["item_id"], item_id)
        self.assertEqual(part_added["output_index"], 0)
        self.assertEqual(part_added["content_index"], 0)

        deltas = [e for e in eventos if e["type"] == "response.output_text.delta"]
        self.assertTrue(all(d["item_id"] == item_id and d["output_index"] == 0 for d in deltas))
        self.assertEqual("".join(d["delta"] for d in deltas), "hola mundo")

        done_item = next(e for e in eventos if e["type"] == "response.output_item.done")
        self.assertIn("item", done_item)
        self.assertNotIn("output_item", done_item)
        self.assertEqual(done_item["output_index"], 0)
        self.assertEqual(done_item["item"]["content"][0]["text"], "hola mundo")

        completed = next(e for e in eventos if e["type"] == "response.completed")
        self.assertIn("output", completed["response"])
        self.assertEqual(len(completed["response"]["output"]), 1)
        self.assertEqual(completed["response"]["output"][0]["type"], "message")

    def test_responses_stream_tool_calls_eventos_oficiales(self):
        cuerpo = {"model": MODELO_TOOL, "input": "busca", "stream": True,
                  "tools": [{"type": "function", "name": "buscar",
                             "description": "Busca", "parameters": {"type": "object"}}]}
        codigo, cuerpo_raw, _ = self.request("POST", "/v1/responses", cuerpo)
        self.assertEqual(codigo, 200)
        eventos = self.eventos_sse(cuerpo_raw.decode("utf-8", "replace"))
        tipos = [e["type"] for e in eventos]
        self.assertNotIn("response.function_call.arguments.delta", tipos)
        self.assertIn("response.output_item.added", tipos)
        self.assertIn("response.function_call_arguments.delta", tipos)
        self.assertIn("response.function_call_arguments.done", tipos)
        self.assertIn("response.output_item.done", tipos)
        self.assertIn("response.completed", tipos)

        added = next(e for e in eventos if e["type"] == "response.output_item.added")
        self.assertEqual(added["output_index"], 0)
        self.assertEqual(added["item"]["type"], "function_call")
        item_id = added["item"]["id"]

        arg_deltas = [e for e in eventos if e["type"] == "response.function_call_arguments.delta"]
        self.assertTrue(all(d["item_id"] == item_id and d["output_index"] == 0 for d in arg_deltas))
        self.assertEqual(json.loads("".join(d["delta"] for d in arg_deltas)), {"q": "hola"})

        done_item = next(e for e in eventos if e["type"] == "response.output_item.done")
        self.assertIn("item", done_item)
        self.assertEqual(done_item["output_index"], 0)
        self.assertEqual(done_item["item"]["name"], "buscar")

        completed = next(e for e in eventos if e["type"] == "response.completed")
        self.assertEqual(len(completed["response"]["output"]), 1)
        self.assertEqual(completed["response"]["output"][0]["type"], "function_call")

    def test_responses_error_mitad_stream_emite_event_error(self):
        cuerpo = {"model": MODELO_ERROR_STREAM, "input": "hola", "stream": True}
        codigo, cuerpo_raw, _ = self.request("POST", "/v1/responses", cuerpo)
        self.assertEqual(codigo, 200)
        pares = self.eventos_sse_con_tipo(cuerpo_raw.decode("utf-8", "replace"))
        nombres = [n for n, _ in pares]
        tipos = [d.get("type") for _, d in pares]
        self.assertIn("error", nombres)
        self.assertNotIn("response.completed", tipos)

    def test_responses_previous_response_id_avisa(self):
        cuerpo = {"model": MODELO_TEXTO, "input": "hola", "previous_response_id": "resp_anterior"}
        codigo, _, cabeceras = self.json_request("POST", "/v1/responses", cuerpo)
        self.assertEqual(codigo, 200)
        aviso = cabeceras.get("X-Unificada-Warning") or ""
        self.assertIn("previous_response_id", aviso)

    def test_responses_input_image_soportado(self):
        cuerpo = {
            "model": MODELO_TEXTO,
            "input": [{
                "type": "message",
                "role": "user",
                "content": [
                    {"type": "input_text", "text": "describe"},
                    {"type": "input_image", "image_url": "data:image/png;base64,AAAA"},
                ],
            }],
        }
        codigo, _, _ = self.json_request("POST", "/v1/responses", cuerpo)
        self.assertEqual(codigo, 200)
        peticion = json.loads(self.sim.captura[-1][2])
        contenido = peticion["messages"][0]["content"]
        self.assertIsInstance(contenido, list)
        self.assertTrue(any(p.get("type") == "image_url" and p["image_url"]["url"] == "data:image/png;base64,AAAA"
                            for p in contenido))

    def test_responses_no_stream_herramienta_sin_argumentos_da_json_valido(self):
        cuerpo = {"model": MODELO_TOOL_SIN_ARGS, "input": "ahora",
                  "tools": [{"type": "function", "name": "ping",
                             "description": "Ping", "parameters": {"type": "object"}}]}
        codigo, datos, _ = self.json_request("POST", "/v1/responses", cuerpo)
        self.assertEqual(codigo, 200)
        llamadas = [o for o in datos["output"] if o["type"] == "function_call"]
        self.assertEqual(len(llamadas), 1)
        self.assertEqual(llamadas[0]["arguments"], "{}")
        self.assertEqual(json.loads(llamadas[0]["arguments"]), {})

    def test_responses_stream_herramienta_sin_argumentos_cierra_json_valido(self):
        cuerpo = {"model": MODELO_TOOL_SIN_ARGS, "input": "ahora", "stream": True,
                  "tools": [{"type": "function", "name": "ping",
                             "description": "Ping", "parameters": {"type": "object"}}]}
        codigo, cuerpo_raw, _ = self.request("POST", "/v1/responses", cuerpo)
        self.assertEqual(codigo, 200)
        eventos = self.eventos_sse(cuerpo_raw.decode("utf-8", "replace"))
        done = next(e for e in eventos if e["type"] == "response.function_call_arguments.done")
        self.assertEqual(done["arguments"], "{}")
        item = next(e for e in eventos if e["type"] == "response.output_item.done")["item"]
        self.assertEqual(item["arguments"], "{}")
        self.assertEqual(json.loads(item["arguments"]), {})
        completed = next(e for e in eventos if e["type"] == "response.completed")
        self.assertEqual(completed["response"]["output"][0]["arguments"], "{}")

    def test_responses_etiqueta_de_herramienta_sin_pedir_tools_no_se_vuelve_llamada(self):
        cuerpo = {"model": MODELO_ETIQUETA_SUELTA, "input": "hola"}
        codigo, datos, _ = self.json_request("POST", "/v1/responses", cuerpo)
        self.assertEqual(codigo, 200)
        self.assertEqual(datos["output_text"], ETIQUETA_SUELTA)
        self.assertFalse(any(o["type"] == "function_call" for o in datos["output"]))
        self.assertNotIn("tools", json.loads(self.sim.captura[-1][2]))

        cuerpo_stream = {"model": MODELO_ETIQUETA_SUELTA, "input": "hola", "stream": True}
        codigo2, cuerpo_raw, _ = self.request("POST", "/v1/responses", cuerpo_stream)
        self.assertEqual(codigo2, 200)
        eventos = self.eventos_sse(cuerpo_raw.decode("utf-8", "replace"))
        self.assertFalse(any(e["type"].startswith("response.function_call") for e in eventos))
        texto = "".join(e["delta"] for e in eventos if e["type"] == "response.output_text.delta")
        self.assertEqual(texto, ETIQUETA_SUELTA)

    def test_responses_parar_mitad_de_herramienta_cierra_el_turno(self):
        cuerpo = {"model": MODELO_TOOL_LARGO, "input": "busca", "stream": True,
                  "tools": [{"type": "function", "name": "buscar",
                             "description": "Busca", "parameters": {"type": "object"}}]}
        recibido = self.cortar_stream("/v1/responses", cuerpo, b"function_call_arguments.delta")
        self.assertIn(b"function_call_arguments.delta", recibido)
        self.esperar_corte()

    def test_responses_tool_choice_function_traducido(self):
        cuerpo = {
            "model": MODELO_TEXTO,
            "input": "busca",
            "tool_choice": {"type": "function", "name": "buscar"},
        }
        codigo, _, _ = self.json_request("POST", "/v1/responses", cuerpo)
        self.assertEqual(codigo, 200)
        peticion = json.loads(self.sim.captura[-1][2])
        self.assertEqual(peticion["tool_choice"], {"type": "function", "function": {"name": "buscar"}})


# ---------------------------------------------------------------------------
# Anthropic Messages (índices, tool_choice, base64, orden tool_result, errores)
# ---------------------------------------------------------------------------

class TestAnthropic(ServidorUnificada):
    def test_messages_no_stream_texto(self):
        cuerpo = {"model": MODELO_TEXTO, "max_tokens": 64,
                  "messages": [{"role": "user", "content": "hola"}]}
        codigo, datos, _ = self.json_request("POST", "/v1/messages", cuerpo)
        self.assertEqual(codigo, 200)
        self.assertEqual(datos["type"], "message")
        self.assertEqual(datos["role"], "assistant")
        self.assertEqual(datos["content"][0]["type"], "text")
        self.assertEqual(datos["content"][0]["text"], "hola mundo")
        self.assertEqual(datos["stop_reason"], "end_turn")
        self.assertEqual(datos["usage"]["input_tokens"], 7)
        self.assertEqual(datos["usage"]["output_tokens"], 2)

    def test_messages_sin_max_tokens_400(self):
        cuerpo = {"model": MODELO_TEXTO, "messages": [{"role": "user", "content": "hola"}]}
        codigo, _, _ = self.json_request("POST", "/v1/messages", cuerpo)
        self.assertEqual(codigo, 400)

    def test_messages_stream_solo_tool_use_empieza_en_indice_0(self):
        cuerpo = {"model": MODELO_TOOL, "max_tokens": 64, "stream": True,
                  "messages": [{"role": "user", "content": "busca"}],
                  "tools": [{"name": "buscar", "description": "Busca",
                             "input_schema": {"type": "object"}}]}
        codigo, cuerpo_raw, _ = self.request("POST", "/v1/messages", cuerpo)
        self.assertEqual(codigo, 200)
        peticion = json.loads(self.sim.captura[-1][2])
        self.assertEqual(peticion.get("stream_options"), {"include_usage": True})

        eventos = self.eventos_sse(cuerpo_raw.decode("utf-8", "replace"))
        starts = [e for e in eventos if e["type"] == "content_block_start"]
        stops = [e for e in eventos if e["type"] == "content_block_stop"]
        self.assertEqual([e["index"] for e in starts], [0])
        self.assertEqual([e["index"] for e in stops], [0])
        md = next(e for e in eventos if e["type"] == "message_delta")
        self.assertEqual(md["delta"]["stop_reason"], "tool_use")

    def test_messages_stream_texto_y_tool_use_indices_secuenciales_y_cierre(self):
        cuerpo = {"model": MODELO_TEXTO_Y_TOOL, "max_tokens": 64, "stream": True,
                  "messages": [{"role": "user", "content": "busca"}],
                  "tools": [{"name": "buscar", "description": "Busca",
                             "input_schema": {"type": "object"}}]}
        codigo, cuerpo_raw, _ = self.request("POST", "/v1/messages", cuerpo)
        self.assertEqual(codigo, 200)
        eventos = self.eventos_sse(cuerpo_raw.decode("utf-8", "replace"))
        ciclo = [(e["type"], e.get("index")) for e in eventos
                 if e["type"] in ("content_block_start", "content_block_stop")]
        self.assertEqual(ciclo, [
            ("content_block_start", 0),
            ("content_block_stop", 0),
            ("content_block_start", 1),
            ("content_block_stop", 1),
        ])

    def test_messages_no_stream_herramienta_sin_argumentos_input_vacio(self):
        cuerpo = {"model": MODELO_TOOL_SIN_ARGS, "max_tokens": 64,
                  "messages": [{"role": "user", "content": "ahora"}],
                  "tools": [{"name": "ping", "description": "Ping",
                             "input_schema": {"type": "object"}}]}
        codigo, datos, _ = self.json_request("POST", "/v1/messages", cuerpo)
        self.assertEqual(codigo, 200)
        usos = [b for b in datos["content"] if b["type"] == "tool_use"]
        self.assertEqual(len(usos), 1)
        self.assertEqual(usos[0]["input"], {})

    def test_messages_stream_herramienta_sin_argumentos_sin_delta_vacio(self):
        cuerpo = {"model": MODELO_TOOL_SIN_ARGS, "max_tokens": 64, "stream": True,
                  "messages": [{"role": "user", "content": "ahora"}],
                  "tools": [{"name": "ping", "description": "Ping",
                             "input_schema": {"type": "object"}}]}
        codigo, cuerpo_raw, _ = self.request("POST", "/v1/messages", cuerpo)
        self.assertEqual(codigo, 200)
        eventos = self.eventos_sse(cuerpo_raw.decode("utf-8", "replace"))
        inicio = next(e for e in eventos if e["type"] == "content_block_start")
        self.assertEqual(inicio["content_block"]["type"], "tool_use")
        self.assertEqual(inicio["content_block"]["input"], {})
        self.assertFalse(any(e["type"] == "content_block_delta" for e in eventos))
        md = next(e for e in eventos if e["type"] == "message_delta")
        self.assertEqual(md["delta"]["stop_reason"], "tool_use")

    def test_messages_etiqueta_de_herramienta_sin_pedir_tools_no_se_vuelve_tool_use(self):
        cuerpo = {"model": MODELO_ETIQUETA_SUELTA, "max_tokens": 64,
                  "messages": [{"role": "user", "content": "hola"}]}
        codigo, datos, _ = self.json_request("POST", "/v1/messages", cuerpo)
        self.assertEqual(codigo, 200)
        self.assertEqual(datos["content"], [{"type": "text", "text": ETIQUETA_SUELTA}])
        self.assertNotIn("tools", json.loads(self.sim.captura[-1][2]))

    def test_messages_parar_mitad_de_herramienta_cierra_el_turno(self):
        cuerpo = {"model": MODELO_TOOL_LARGO, "max_tokens": 64, "stream": True,
                  "messages": [{"role": "user", "content": "busca"}],
                  "tools": [{"name": "buscar", "description": "Busca",
                             "input_schema": {"type": "object"}}]}
        recibido = self.cortar_stream("/v1/messages", cuerpo, b"input_json_delta")
        self.assertIn(b"input_json_delta", recibido)
        self.esperar_corte()

    def test_messages_tool_choice_traducido(self):
        for tc_in, tc_esperado in [
            ({"type": "auto"}, "auto"),
            ({"type": "any"}, "required"),
            ({"type": "none"}, "none"),
            ({"type": "tool", "name": "buscar"}, {"type": "function", "function": {"name": "buscar"}}),
        ]:
            cuerpo = {"model": MODELO_TEXTO, "max_tokens": 64,
                      "messages": [{"role": "user", "content": "hola"}],
                      "tool_choice": tc_in}
            codigo, _, _ = self.json_request("POST", "/v1/messages", cuerpo)
            self.assertEqual(codigo, 200)
            peticion = json.loads(self.sim.captura[-1][2])
            self.assertEqual(peticion["tool_choice"], tc_esperado)

    def test_messages_imagen_base64_como_data_url(self):
        cuerpo = {
            "model": MODELO_TEXTO, "max_tokens": 64,
            "messages": [{
                "role": "user",
                "content": [
                    {"type": "image", "source": {"type": "base64", "media_type": "image/jpeg", "data": "/9j/AAAA"}},
                    {"type": "text", "text": "¿qué es?"},
                ],
            }],
        }
        codigo, _, _ = self.json_request("POST", "/v1/messages", cuerpo)
        self.assertEqual(codigo, 200)
        peticion = json.loads(self.sim.captura[-1][2])
        partes = peticion["messages"][0]["content"]
        img = next(p for p in partes if p.get("type") == "image_url")
        self.assertEqual(img["image_url"]["url"], "data:image/jpeg;base64,/9j/AAAA")

    def test_messages_orden_tool_result_antes_que_texto_usuario(self):
        cuerpo = {
            "model": MODELO_TEXTO, "max_tokens": 64,
            "messages": [
                {"role": "user", "content": "busca"},
                {"role": "assistant", "content": [
                    {"type": "tool_use", "id": "call_1", "name": "buscar", "input": {"q": "hola"}}]},
                {"role": "user", "content": [
                    {"type": "text", "text": "y resume"},
                    {"type": "tool_result", "tool_use_id": "call_1", "content": "resultado"}]},
            ],
        }
        codigo, _, _ = self.json_request("POST", "/v1/messages", cuerpo)
        self.assertEqual(codigo, 200)
        mensajes = json.loads(self.sim.captura[-1][2])["messages"]
        self.assertEqual([m["role"] for m in mensajes], ["user", "assistant", "tool", "user"])
        self.assertEqual(mensajes[2]["tool_call_id"], "call_1")
        self.assertEqual(mensajes[3]["content"], "y resume")

    def test_messages_top_p_y_stop_sequences(self):
        cuerpo = {"model": MODELO_TEXTO, "max_tokens": 64, "top_p": 0.85,
                  "stop_sequences": ["FIN"], "messages": [{"role": "user", "content": "hola"}]}
        codigo, _, _ = self.json_request("POST", "/v1/messages", cuerpo)
        self.assertEqual(codigo, 200)
        peticion = json.loads(self.sim.captura[-1][2])
        self.assertEqual(peticion.get("top_p"), 0.85)
        self.assertEqual(peticion.get("stop"), ["FIN"])

    def test_messages_error_mitad_stream_emite_event_error(self):
        cuerpo = {"model": MODELO_ERROR_STREAM, "max_tokens": 64, "stream": True,
                  "messages": [{"role": "user", "content": "hola"}]}
        codigo, cuerpo_raw, _ = self.request("POST", "/v1/messages", cuerpo)
        self.assertEqual(codigo, 200)
        pares = self.eventos_sse_con_tipo(cuerpo_raw.decode("utf-8", "replace"))
        nombres = [n for n, _ in pares]
        self.assertIn("error", nombres)
        self.assertNotIn("message_stop", nombres)


# ---------------------------------------------------------------------------
# Lo que envían de verdad Claude Code y Codex
# ---------------------------------------------------------------------------

class TestAgentesDeConsola(ServidorUnificada):
    ESPACIO = {"type": "namespace", "name": "metas", "description": "Metas", "tools": [
        {"type": "function", "name": "leer", "description": "Lee la meta",
         "parameters": {"type": "object", "properties": {}}},
    ]}

    def _mensajes(self, ruta: str, cuerpo: dict) -> list:
        codigo, _, _ = self.request("POST", ruta, cuerpo)
        self.assertEqual(codigo, 200)
        return json.loads(self.sim.captura[-1][2])["messages"]

    def test_instrucciones_repartidas_quedan_en_una_al_principio(self):
        mensajes = self._mensajes("/v1/responses", {"model": MODELO_TEXTO, "input": [
            {"type": "message", "role": "developer", "content": [{"type": "input_text", "text": "uno"}]},
            {"type": "message", "role": "developer", "content": [{"type": "input_text", "text": "dos"}]},
            {"type": "message", "role": "user", "content": [{"type": "input_text", "text": "contexto"}]},
            {"type": "message", "role": "user", "content": [{"type": "input_text", "text": "hola"}]},
        ]})
        self.assertEqual(mensajes, [
            {"role": "system", "content": "uno\n\ndos"},
            {"role": "user", "content": "contexto\n\nhola"},
        ])

    def test_instruccion_a_media_conversacion_no_rompe_el_orden(self):
        mensajes = self._mensajes("/v1/messages", {"model": MODELO_TEXTO, "max_tokens": 64, "system": "base", "messages": [
            {"role": "user", "content": "hola"},
            {"role": "system", "content": "# Entorno"},
        ]})
        self.assertEqual([m["role"] for m in mensajes], ["system", "user"])
        self.assertEqual(mensajes[0]["content"], "base")
        self.assertEqual(mensajes[1]["content"], "hola\n\n<system>\n\n# Entorno\n\n</system>")

    def test_llamadas_en_paralelo_van_en_un_solo_turno(self):
        mensajes = self._mensajes("/v1/responses", {"model": MODELO_TEXTO, "input": [
            {"type": "message", "role": "user", "content": "mira"},
            {"type": "reasoning", "summary": [], "encrypted_content": "cifrado"},
            {"type": "message", "role": "assistant", "content": [{"type": "output_text", "text": "voy"}]},
            {"type": "function_call", "call_id": "a", "name": "ver", "arguments": "{}"},
            {"type": "function_call", "call_id": "b", "name": "leer", "namespace": "metas", "arguments": "{}"},
            {"type": "function_call_output", "call_id": "a", "output": [
                {"type": "input_text", "text": "captura"},
                {"type": "input_image", "image_url": "data:image/png;base64,AAAA"}]},
            {"type": "function_call_output", "call_id": "b", "output": "ninguna"},
        ]})
        self.assertEqual([m["role"] for m in mensajes], ["user", "assistant", "tool", "tool", "user"])
        self.assertEqual(mensajes[1]["content"], "voy")
        self.assertEqual([t["function"]["name"] for t in mensajes[1]["tool_calls"]], ["ver", "metas__leer"])
        self.assertEqual(mensajes[2]["content"], "captura")
        self.assertEqual(mensajes[4]["content"], [
            {"type": "image_url", "image_url": {"url": "data:image/png;base64,AAAA"}}])
        self.assertNotIn("cifrado", json.dumps(mensajes))

    def test_imagen_leida_por_una_herramienta_de_claude_llega_al_modelo(self):
        mensajes = self._mensajes("/v1/messages", {"model": MODELO_TEXTO, "max_tokens": 64, "messages": [
            {"role": "user", "content": "mira"},
            {"role": "assistant", "content": [{"type": "tool_use", "id": "a", "name": "Read", "input": {}}]},
            {"role": "user", "content": [{"type": "tool_result", "tool_use_id": "a", "content": [
                {"type": "image", "source": {"type": "base64", "media_type": "image/png", "data": "AAAA"}}]}]},
        ]})
        self.assertEqual([m["role"] for m in mensajes], ["user", "assistant", "tool", "user"])
        self.assertEqual(mensajes[3]["content"], [
            {"type": "image_url", "image_url": {"url": "data:image/png;base64,AAAA"}}])

    def test_una_herramienta_no_puede_hacer_que_el_motor_abra_una_direccion(self):
        for url in ("http://127.0.0.1:9/privado.png", "file:///etc/hosts", "data:text/html;base64,AAAA"):
            respuestas = self._mensajes("/v1/responses", {"model": MODELO_TEXTO, "input": [
                {"type": "message", "role": "user", "content": "mira"},
                {"type": "function_call", "call_id": "a", "name": "ver", "arguments": "{}"},
                {"type": "function_call_output", "call_id": "a", "output": [{"type": "input_image", "image_url": url}]},
            ]})
            mensajes = self._mensajes("/v1/messages", {"model": MODELO_TEXTO, "max_tokens": 64, "messages": [
                {"role": "user", "content": "mira"},
                {"role": "assistant", "content": [{"type": "tool_use", "id": "a", "name": "Read", "input": {}}]},
                {"role": "user", "content": [{"type": "tool_result", "tool_use_id": "a", "content": [
                    {"type": "image", "source": {"type": "url", "url": url}}]}]},
            ]})
            self.assertNotIn(url, json.dumps(respuestas) + json.dumps(mensajes))

    def test_herramienta_de_un_espacio_va_y_vuelve_con_su_nombre(self):
        codigo, crudo, _ = self.request("POST", "/v1/responses", {
            "model": MODELO_ESPACIO, "input": "metas", "stream": True, "tools": [self.ESPACIO]})
        self.assertEqual(codigo, 200)
        enviadas = json.loads(self.sim.captura[-1][2])["tools"]
        self.assertEqual([h["function"]["name"] for h in enviadas], ["metas__leer"])
        for tipo in ("response.output_item.added", "response.output_item.done"):
            item = next(e for e in self.eventos_sse(crudo.decode()) if e["type"] == tipo)["item"]
            self.assertEqual((item["namespace"], item["name"]), ("metas", "leer"))

    def test_carga_y_razonamiento_mantienen_viva_la_respuesta(self):
        with mock.patch.object(unificada_sse, "SEGUNDOS_LATIDO", 0.0):
            _, crudo, _ = self.request("POST", "/v1/messages", {
                "model": MODELO_CALLADO, "max_tokens": 64, "stream": True,
                "messages": [{"role": "user", "content": "hola"}]})
            self.assertIn("ping", [e["type"] for e in self.eventos_sse(crudo.decode())])
            _, crudo, _ = self.request("POST", "/v1/responses", {
                "model": MODELO_CALLADO, "input": "hola", "stream": True})
            tipos = [e["type"] for e in self.eventos_sse(crudo.decode())]
            self.assertGreater(tipos.count("response.in_progress"), 1)
            self.assertEqual(tipos[-1], "response.completed")

    def test_claude_recibe_los_tokens_de_entrada_para_compactar_a_tiempo(self):
        _, crudo, _ = self.request("POST", "/v1/messages", {
            "model": MODELO_TEXTO, "max_tokens": 64, "stream": True,
            "messages": [{"role": "user", "content": "hola"}]})
        final = next(e for e in self.eventos_sse(crudo.decode()) if e["type"] == "message_delta")
        self.assertEqual(final["usage"], {"input_tokens": 7, "output_tokens": 2})


# ---------------------------------------------------------------------------
# Además: Ollama
# ---------------------------------------------------------------------------

class TestGatewayQueFalla(ServidorUnificada):
    modo_gateway = "503"

    def test_modelo_uno_propaga_el_error_del_gateway(self):
        codigo, datos, _ = self.json_request("GET", f"/v1/models/{MODELO_TEXTO}")
        self.assertEqual(codigo, 502)
        self.assertIn("el backend aún no está listo", json.dumps(datos, ensure_ascii=False))

    def test_tags_no_devuelve_lista_vacia(self):
        codigo, datos, _ = self.json_request("GET", "/api/tags")
        self.assertEqual(codigo, 502)
        self.assertIn("error", datos)

    def test_show_no_dice_que_el_modelo_no_existe(self):
        codigo, datos, _ = self.json_request("POST", "/api/show", {"model": MODELO_TEXTO})
        self.assertEqual(codigo, 502)
        self.assertNotIn("no encontrado", json.dumps(datos, ensure_ascii=False))


class TestGatewayQueFallaSinExplicarse(ServidorUnificada):
    modo_gateway = "503-html"

    def test_el_error_dice_algo(self):
        codigo, datos, _ = self.json_request("GET", "/api/tags")
        self.assertEqual((codigo, datos["error"]), (502, "el servicio local devolvió un error"))


class TestGatewayQueNoDevuelveJson(ServidorUnificada):
    modo_gateway = "html"

    def test_las_rutas_derivadas_dicen_que_el_gateway_no_devolvio_json(self):
        for metodo, ruta, cuerpo in (("GET", f"/v1/models/{MODELO_TEXTO}", None),
                                     ("GET", "/api/tags", None),
                                     ("POST", "/api/show", {"model": MODELO_TEXTO})):
            with self.subTest(ruta=ruta):
                codigo, datos, _ = self.json_request(metodo, ruta, cuerpo)
                self.assertEqual(codigo, 502)
                self.assertIn("el servicio local devolvió una respuesta que Brida no entiende", json.dumps(datos, ensure_ascii=False))


class TestOllama(ServidorUnificada):
    def test_version(self):
        codigo, datos, _ = self.json_request("GET", "/api/version")
        self.assertEqual(codigo, 200)
        self.assertIn("version", datos)

    def test_tags(self):
        codigo, datos, _ = self.json_request("GET", "/api/tags")
        self.assertEqual(codigo, 200)
        nombres = [m["name"] for m in datos["models"]]
        self.assertIn(MODELO_TEXTO, nombres)

    def test_show_existente_200_e_inexistente_404(self):
        codigo, datos, _ = self.json_request("POST", "/api/show", {"model": MODELO_TEXTO})
        self.assertEqual(codigo, 200)
        self.assertIn("modelfile", datos)
        codigo2, _, _ = self.json_request("POST", "/api/show", {"model": MODELO_DESCONOCIDO})
        self.assertEqual(codigo2, 404)

    def test_chat_stream_true_por_defecto_y_campos_completos(self):
        cuerpo = {"model": MODELO_TEXTO, "messages": [{"role": "user", "content": "hola"}]}
        codigo, cuerpo_raw, cabeceras = self.request("POST", "/api/chat", cuerpo)
        self.assertEqual(codigo, 200)
        self.assertIn("ndjson", (cabeceras.get("Content-Type") or "").lower())
        lineas = self.lines_ndjson(cuerpo_raw.decode("utf-8", "replace"))
        self.assertGreaterEqual(len(lineas), 2)
        for l in lineas:
            self.assertEqual(l.get("model"), MODELO_TEXTO)
            self.assertTrue(l.get("created_at"))
        self.assertEqual(lineas[-1]["done"], True)
        self.assertEqual(lineas[-1].get("eval_count"), 2)
        self.assertEqual("".join(l.get("message", {}).get("content", "") for l in lineas), "hola mundo")

    def test_chat_no_stream_con_options(self):
        cuerpo = {
            "model": MODELO_TEXTO, "stream": False,
            "messages": [{"role": "user", "content": "hola"}],
            "options": {"num_predict": 32, "temperature": 0.3, "top_p": 0.9, "stop": ["END"]},
        }
        codigo, datos, _ = self.json_request("POST", "/api/chat", cuerpo)
        self.assertEqual(codigo, 200)
        self.assertEqual(datos["done"], True)
        self.assertEqual(datos["eval_count"], 2)
        self.assertEqual(datos["done_reason"], "stop")
        peticion = json.loads(self.sim.captura[-1][2])
        self.assertEqual(peticion["max_tokens"], 32)
        self.assertEqual(peticion["temperature"], 0.3)
        self.assertEqual(peticion["top_p"], 0.9)
        self.assertEqual(peticion["stop"], ["END"])

    def test_chat_tool_calls_formato_ollama_y_done_reason_stop(self):
        cuerpo = {
            "model": MODELO_TOOL, "stream": False,
            "messages": [{"role": "user", "content": "busca"}],
            "tools": [{"type": "function", "function": {
                "name": "buscar", "description": "Busca", "parameters": {"type": "object"}
            }}],
        }
        codigo, datos, _ = self.json_request("POST", "/api/chat", cuerpo)
        self.assertEqual(codigo, 200)
        self.assertEqual(datos["done_reason"], "stop")
        tool_calls = datos["message"].get("tool_calls") or []
        self.assertEqual(tool_calls[0]["function"]["name"], "buscar")
        self.assertEqual(tool_calls[0]["function"]["arguments"], {"q": "hola"})

    def test_chat_herramienta_sin_argumentos_no_stream_y_stream(self):
        herramientas = [{"type": "function", "function": {
            "name": "ping", "description": "Ping", "parameters": {"type": "object"}}}]
        cuerpo = {"model": MODELO_TOOL_SIN_ARGS, "stream": False,
                  "messages": [{"role": "user", "content": "ahora"}], "tools": herramientas}
        codigo, datos, _ = self.json_request("POST", "/api/chat", cuerpo)
        self.assertEqual(codigo, 200)
        tool_calls = datos["message"].get("tool_calls") or []
        self.assertEqual(len(tool_calls), 1)
        self.assertEqual(tool_calls[0]["function"]["arguments"], {})

        cuerpo_stream = {**cuerpo, "stream": True}
        codigo2, cuerpo_raw, _ = self.request("POST", "/api/chat", cuerpo_stream)
        self.assertEqual(codigo2, 200)
        lineas = self.lines_ndjson(cuerpo_raw.decode("utf-8", "replace"))
        con_tool = [l for l in lineas if (l.get("message") or {}).get("tool_calls")]
        self.assertEqual(len(con_tool), 1)
        self.assertEqual(con_tool[0]["message"]["tool_calls"][0]["function"]["arguments"], {})
        self.assertTrue(lineas[-1]["done"])

    def test_generate_stream_true_por_defecto_y_no_stream(self):
        cuerpo = {"model": MODELO_TEXTO, "prompt": "hola"}
        codigo, cuerpo_raw, _ = self.request("POST", "/api/generate", cuerpo)
        self.assertEqual(codigo, 200)
        lineas = self.lines_ndjson(cuerpo_raw.decode("utf-8", "replace"))
        self.assertTrue(all(l.get("model") == MODELO_TEXTO and l.get("created_at") for l in lineas))
        self.assertEqual(lineas[-1]["done"], True)
        self.assertEqual(lineas[-1].get("eval_count"), 2)

        codigo2, datos2, _ = self.json_request("POST", "/api/generate",
                                               {"model": MODELO_TEXTO, "prompt": "hola", "stream": False})
        self.assertEqual(codigo2, 200)
        self.assertEqual(datos2["response"], "hola mundo")
        self.assertEqual(datos2["eval_count"], 2)

    def test_embeddings_y_embed(self):
        codigo, datos, _ = self.json_request("POST", "/api/embeddings",
                                             {"model": MODELO_TEXTO, "prompt": "hola"})
        self.assertEqual(codigo, 200)
        self.assertIn("embedding", datos)

        codigo2, datos2, _ = self.json_request("POST", "/api/embed",
                                               {"model": MODELO_TEXTO, "input": ["hola", "adiós"]})
        self.assertEqual(codigo2, 200)
        self.assertEqual(datos2["model"], MODELO_TEXTO)
        self.assertEqual(len(datos2["embeddings"]), 2)
        self.assertIn("prompt_eval_count", datos2)

    def test_chat_images_y_tool_call_id(self):
        cuerpo = {
            "model": MODELO_TEXTO,
            "stream": False,
            "messages": [
                {"role": "user", "content": "describe", "images": ["iVBORw0KGgo="]},
                {"role": "tool", "tool_call_id": "call_abc", "content": "resultado"},
            ],
        }
        codigo, _, _ = self.json_request("POST", "/api/chat", cuerpo)
        self.assertEqual(codigo, 200)
        mensajes = json.loads(self.sim.captura[-1][2])["messages"]
        self.assertIsInstance(mensajes[0]["content"], list)
        self.assertTrue(
            any(
                p.get("type") == "image_url"
                and p["image_url"]["url"].startswith("data:image/")
                and "iVBORw0KGgo=" in p["image_url"]["url"]
                for p in mensajes[0]["content"]
            ),
            f"Imagen no traducida: {mensajes[0]}",
        )
        self.assertEqual(mensajes[1]["role"], "tool")
        self.assertEqual(mensajes[1].get("tool_call_id"), "call_abc")

    def test_generate_images(self):
        cuerpo = {
            "model": MODELO_TEXTO,
            "prompt": "qué ves",
            "stream": False,
            "images": ["/9j/AAAA"],
        }
        codigo, _, _ = self.json_request("POST", "/api/generate", cuerpo)
        self.assertEqual(codigo, 200)
        mensajes = json.loads(self.sim.captura[-1][2])["messages"]
        self.assertIsInstance(mensajes[-1]["content"], list)
        self.assertTrue(
            any(
                p.get("type") == "image_url" and "/9j/AAAA" in p["image_url"]["url"]
                for p in mensajes[-1]["content"]
            ),
            f"Imagen no traducida en generate: {mensajes[-1]}",
        )


# ---------------------------------------------------------------------------
# Métricas (incluidos 4xx), NameError, estructura paquete y SDKs reales
# ---------------------------------------------------------------------------

class TestMetricas(ServidorUnificada):
    def test_metrics_exponen_ttft_tok_s_y_4xx(self):
        self.request("POST", "/v1/chat/completions",
                     {"model": MODELO_TEXTO, "stream": True,
                      "messages": [{"role": "user", "content": "hola"}]})
        self.request("GET", "/no-existe")  # 404
        self.request("POST", "/v1/messages", {"model": MODELO_TEXTO, "messages": []})  # 400
        codigo, datos, cabeceras = self.request("GET", "/metrics")
        self.assertEqual(codigo, 200)
        self.assertIn("text/plain", cabeceras.get("Content-Type", ""))
        texto = datos.decode("utf-8", "replace")
        self.assertIn("unificada_requests_total", texto)
        self.assertIn("unificada_ttft_seconds", texto)
        self.assertIn("unificada_tok_per_s", texto)
        self.assertIn('codigo="404"', texto)
        self.assertIn('codigo="400"', texto)


class TestAuth(ServidorUnificada):
    token = "secreto-largo-de-prueba"

    def test_sin_token_401_y_contado_en_metricas(self):
        codigo, _, _ = self.request("POST", "/v1/chat/completions",
                                    {"model": MODELO_TEXTO,
                                     "messages": [{"role": "user", "content": "hola"}]},
                                    headers={"Authorization": ""})
        self.assertEqual(codigo, 401)
        codigo_m, raw_m, _ = self.request("GET", "/metrics")
        self.assertEqual(codigo_m, 200)
        self.assertIn('codigo="401"', raw_m.decode("utf-8", "replace"))

    def test_token_incorrecto_401(self):
        codigo, _, _ = self.request("POST", "/v1/chat/completions",
                                    {"model": MODELO_TEXTO,
                                     "messages": [{"role": "user", "content": "hola"}]},
                                    headers={"Authorization": "Bearer otro"})
        self.assertEqual(codigo, 401)

    def test_token_correcto_200(self):
        codigo, _, _ = self.json_request("POST", "/v1/chat/completions",
                                         {"model": MODELO_TEXTO,
                                          "messages": [{"role": "user", "content": "hola"}]})
        self.assertEqual(codigo, 200)


class TestEstructuraYErrores(unittest.TestCase):
    def test_argumentos_vacios_son_json_objeto(self):
        for vacio in ("", "   ", None):
            self.assertEqual(unificada_traduccion._argumentos_a_dict(vacio), {})
            self.assertEqual(unificada_traduccion._argumentos_a_string(vacio), "{}")
        self.assertEqual(unificada_traduccion._argumentos_a_dict('{"q": "hola"}'), {"q": "hola"})
        self.assertEqual(unificada_traduccion._argumentos_a_string({"q": "hola"}), '{"q": "hola"}')
        self.assertEqual(unificada_traduccion._argumentos_a_string("manual"), "manual")

    def test_argumentos_a_dict_lista_sin_nameerror(self):
        res = unificada_traduccion._argumentos_a_dict([1, 2, 3])
        self.assertEqual(res, {"_raw": [1, 2, 3]})

    def test_paquete_troceado_y_lanzador(self):
        self.assertTrue(PAQUETE_TROCEADO, "Falta el paquete gestor_modelos/unificada/")
        for sub in ("traduccion", "sse", "metricas", "servidor"):
            mod = __import__(f"gestor_modelos.unificada.{sub}", fromlist=[sub])
            self.assertIsNotNone(mod)
        lanzador_local = os.path.join(DRAFT, "bin", "unificada")
        if os.path.exists(lanzador_local):
            ruta_lanzador = lanzador_local
        else:
            from gestor_modelos.pruebas import entorno
            ruta_lanzador = entorno.binario_repositorio("unificada")
        with open(ruta_lanzador, encoding="utf-8") as f:
            launcher = f.read()
        self.assertIn("from gestor_modelos.unificada import main", launcher)

    def test_init_no_tapa_submodulo_servidor(self):
        self.assertIsInstance(
            unificada.servidor,
            types.ModuleType,
            f"unificada.servidor tapa el submódulo: {type(unificada.servidor)}",
        )

    def test_handle_error_una_sola_linea_sin_traceback(self):
        factory = getattr(unificada, "crear_servidor", unificada.servidor)
        srv = factory(puerto=0, gestor_url="http://127.0.0.1:1")
        try:
            buf = io.StringIO()
            with mock.patch("sys.stderr", buf):
                try:
                    raise BrokenPipeError("tuberia rota")
                except BrokenPipeError:
                    srv.handle_error(None, ("127.0.0.1", 54321))
            salida = buf.getvalue()
            self.assertNotIn("Traceback", salida)
            lineas = [l for l in salida.splitlines() if l.strip()]
            self.assertEqual(len(lineas), 1, f"Se esperaba una sola línea, recibido: {salida!r}")
        finally:
            srv.server_close()

    def test_plist_plantilla_bajo_demanda_y_log_brida(self):
        plist_path = os.path.join(DRAFT, "org.ejemplo.unificada.plist")
        if not os.path.exists(plist_path):
            self.skipTest("plist solo presente en el borrador")
        with open(plist_path, "rb") as f:
            pl = plistlib.load(f)
        self.assertNotIn("KeepAlive", pl)
        self.assertIs(pl.get("RunAtLoad"), False)
        self.assertTrue(pl.get("StandardOutPath", "").endswith("/Library/Logs/Brida/unificada.log"))
        self.assertTrue(pl.get("StandardErrorPath", "").endswith("/Library/Logs/Brida/unificada.log"))


class TestCaidaBackendStream(ServidorUnificada):
    def test_caida_backend_mitad_stream_responses_emite_error_y_metrica(self):
        codigo, cuerpo_raw, _ = self.request(
            "POST", "/v1/responses", {"model": MODELO_CAIDA_STREAM, "input": "hola", "stream": True}
        )
        self.assertEqual(codigo, 200)
        pares = self.eventos_sse_con_tipo(cuerpo_raw.decode("utf-8", "replace"))
        nombres = [n for n, _ in pares]
        self.assertIn("error", nombres)
        self.assertIn("response.failed", nombres)
        _, raw_m, _ = self.request("GET", "/metrics")
        self.assertIn('ruta="openai.responses",codigo="502"', raw_m.decode("utf-8", "replace"))

    def test_caida_backend_mitad_stream_anthropic_emite_error_y_metrica(self):
        codigo, cuerpo_raw, _ = self.request(
            "POST",
            "/v1/messages",
            {"model": MODELO_CAIDA_STREAM, "max_tokens": 64, "stream": True,
             "messages": [{"role": "user", "content": "hola"}]},
        )
        self.assertEqual(codigo, 200)
        pares = self.eventos_sse_con_tipo(cuerpo_raw.decode("utf-8", "replace"))
        nombres = [n for n, _ in pares]
        self.assertIn("error", nombres)
        self.assertNotIn("message_stop", nombres)
        _, raw_m, _ = self.request("GET", "/metrics")
        self.assertIn('ruta="anthropic.messages",codigo="502"', raw_m.decode("utf-8", "replace"))

    def test_caida_backend_mitad_stream_ollama_emite_error_y_metrica(self):
        codigo, cuerpo_raw, _ = self.request(
            "POST",
            "/api/chat",
            {"model": MODELO_CAIDA_STREAM, "stream": True,
             "messages": [{"role": "user", "content": "hola"}]},
        )
        self.assertEqual(codigo, 200)
        lineas = self.lines_ndjson(cuerpo_raw.decode("utf-8", "replace"))
        self.assertTrue(any("error" in l for l in lineas), f"Falta error en NDJSON: {lineas}")
        _, raw_m, _ = self.request("GET", "/metrics")
        self.assertIn('ruta="ollama.chat",codigo="502"', raw_m.decode("utf-8", "replace"))


class TestInactividad(unittest.TestCase):
    def test_cierre_automatico_por_inactividad(self):
        with SimuladorGestor() as sim:
            factory = getattr(unificada, "crear_servidor", unificada.servidor)
            srv = factory(puerto=0, gestor_url=sim.url(), inactividad=0.25 / 60.0)
            hilo = threading.Thread(target=srv.serve_forever, daemon=True)
            hilo.start()
            try:
                hilo.join(timeout=2.0)
                self.assertFalse(hilo.is_alive(), "El servidor no se cerró por inactividad")
            finally:
                srv.shutdown()
                srv.server_close()

    def test_peticion_reinicia_inactividad(self):
        with SimuladorGestor() as sim:
            factory = getattr(unificada, "crear_servidor", unificada.servidor)
            srv = factory(puerto=0, gestor_url=sim.url(), inactividad=0.4 / 60.0)
            puerto = srv.server_address[1]
            hilo = threading.Thread(target=srv.serve_forever, daemon=True)
            hilo.start()
            try:
                time.sleep(0.22)
                req = urllib.request.Request(f"http://127.0.0.1:{puerto}/health")
                with urllib.request.urlopen(req, timeout=2) as resp:
                    self.assertEqual(resp.status, 200)
                time.sleep(0.22)
                self.assertTrue(hilo.is_alive(), "Se cerró antes de vencer la inactividad renovada")
                hilo.join(timeout=2.0)
                self.assertFalse(hilo.is_alive(), "No se cerró tras quedar inactivo")
            finally:
                srv.shutdown()
                srv.server_close()


class TestIPv6Loopback(unittest.TestCase):
    def test_host_ipv6_loopback_funciona(self):
        with SimuladorGestor() as sim:
            factory = getattr(unificada, "crear_servidor", unificada.servidor)
            srv = factory(host="::1", puerto=0, gestor_url=sim.url())
            puerto = srv.server_address[1]
            hilo = threading.Thread(target=srv.serve_forever, daemon=True)
            hilo.start()
            try:
                conn = http.client.HTTPConnection("::1", puerto, timeout=3)
                try:
                    conn.request("GET", "/health", headers={"Host": f"[::1]:{puerto}"})
                    resp = conn.getresponse()
                    self.assertEqual(resp.status, 200)
                finally:
                    conn.close()
            finally:
                srv.shutdown()
                srv.server_close()


class TestSDKsReales(ServidorUnificada):
    """Consume los streams con los SDK oficiales `openai` y `anthropic` si están disponibles."""

    def test_sdk_openai_responses_stream_texto_y_tools(self):
        try:
            import openai
        except ImportError:
            self.skipTest("SDK openai no instalado en este intérprete")
        client = openai.OpenAI(api_key="test-key", base_url=f"http://127.0.0.1:{self.puerto}/v1")
        with client.responses.stream(model=MODELO_TEXTO, input="hola") as stream:
            final = stream.get_final_response()
        self.assertEqual(final.output_text, "hola mundo")
        self.assertEqual(final.output[0].type, "message")

        with client.responses.stream(
            model=MODELO_TOOL,
            input="busca",
            tools=[{"type": "function", "name": "buscar", "description": "Busca", "parameters": {"type": "object"}}],
        ) as stream:
            final_t = stream.get_final_response()
        self.assertEqual(final_t.output[0].type, "function_call")
        self.assertEqual(final_t.output[0].name, "buscar")
        self.assertEqual(json.loads(final_t.output[0].arguments), {"q": "hola"})

    def test_sdk_anthropic_messages_stream_texto_y_tools(self):
        try:
            import anthropic
        except ImportError:
            self.skipTest("SDK anthropic no instalado en este intérprete")
        client = anthropic.Anthropic(api_key="test-key", base_url=f"http://127.0.0.1:{self.puerto}")
        with client.messages.stream(
            model=MODELO_TEXTO, max_tokens=64, messages=[{"role": "user", "content": "hola"}]
        ) as stream:
            msg = stream.get_final_message()
        self.assertEqual(msg.content[0].text, "hola mundo")
        self.assertEqual(msg.stop_reason, "end_turn")

        with client.messages.stream(
            model=MODELO_TOOL, max_tokens=64,
            messages=[{"role": "user", "content": "busca"}],
            tools=[{"name": "buscar", "description": "Busca", "input_schema": {"type": "object"}}],
        ) as stream:
            msg_t = stream.get_final_message()
        self.assertEqual(msg_t.content[0].type, "tool_use")
        self.assertEqual(msg_t.content[0].name, "buscar")
        self.assertEqual(msg_t.content[0].input, {"q": "hola"})
        self.assertEqual(msg_t.stop_reason, "tool_use")


class RelevoGestor(unittest.TestCase):
    def test_espera_sin_duplicar_la_pregunta(self):
        from gestor_modelos.unificada.servidor import _Gateway

        preguntas = []

        class Gestor(BaseHTTPRequestHandler):
            def log_message(self, *args):
                pass

            def do_POST(self):
                preguntas.append(self.rfile.read(int(self.headers["Content-Length"])))
                self.send_response(200)
                self.end_headers()
                self.wfile.write(b"respuesta")

        with socket.socket() as reserva:
            reserva.bind(("127.0.0.1", 0))
            direccion = reserva.getsockname()
        with ThreadingHTTPServer(direccion, Gestor, bind_and_activate=False) as servidor:
            servidor.timeout = 2

            def arrancar():
                time.sleep(0.15)
                servidor.server_bind()
                servidor.server_activate()
                servidor.handle_request()

            hilo = threading.Thread(target=arrancar)
            hilo.start()
            try:
                cliente = _Gateway(f"http://127.0.0.1:{direccion[1]}", timeout=2)
                conexion, respuesta = cliente.abrir("POST", "/v1/chat/completions", b"pregunta")
                with respuesta:
                    self.assertEqual(respuesta.read(), b"respuesta")
                conexion.close()
            finally:
                hilo.join()
        self.assertEqual(preguntas, [b"pregunta"])


if __name__ == "__main__":
    unittest.main()
