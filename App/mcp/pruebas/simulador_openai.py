"""Modelo simulado compatible con chat/completions de OpenAI, para probar el harness sin modelos reales.

No carga pesos ni toca los modelos locales: responde con el guion que le dé la prueba.
El guion recibe el historial de mensajes y devuelve texto, una llamada a herramienta o
un retardo (para probar la cancelación a mitad de respuesta).
"""

import json
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from typing import Callable


# Como los motores de verdad, dice que ya tenía leída parte de la petición: omp trata distinto a quien guarda lo leído.
USO = {"prompt_tokens": 4000, "completion_tokens": 20, "total_tokens": 4020, "prompt_tokens_details": {"cached_tokens": 3000}}


class Texto:
    def __init__(self, contenido: str):
        self.contenido = contenido


class Herramienta:
    def __init__(self, nombre: str, argumentos: dict):
        self.nombre = nombre
        self.argumentos = argumentos


class Espera:
    """Retrasa la respuesta; la sesión puede cancelarla antes de que termine."""

    def __init__(self, segundos: float):
        self.segundos = segundos


def _mensaje(accion, id_llamada: str) -> dict:
    if isinstance(accion, Herramienta):
        return {"role": "assistant", "content": None, "tool_calls": [{
            "id": id_llamada, "type": "function",
            "function": {"name": accion.nombre, "arguments": json.dumps(accion.argumentos)}}]}
    return {"role": "assistant", "content": accion.contenido}


def _trozos_sse(modelo: str, accion, id_llamada: str) -> list[str]:
    base = {"id": "sim", "object": "chat.completion.chunk", "created": 0, "model": modelo}
    delta = _mensaje(accion, id_llamada)
    if "tool_calls" in delta:
        del delta["content"]
        delta["tool_calls"][0] = {"index": 0, **delta["tool_calls"][0]}
        fin = "tool_calls"
    else:
        fin = "stop"
    trozos = [{**base, "choices": [{"index": 0, "delta": delta, "finish_reason": None}]},
              {**base, "choices": [{"index": 0, "delta": {}, "finish_reason": fin}], "usage": USO}]
    return [f"data: {json.dumps(t, ensure_ascii=False)}\n\n" for t in trozos] + ["data: [DONE]\n\n"]


class SimuladorOpenAI:
    def __init__(self, guion: Callable[[list[dict]], object], modelo: str = "brida-sim"):
        self._guion = guion
        self._modelo = modelo
        self.peticiones: list[list[dict]] = []
        self.cuerpos: list[dict] = []   # las mismas, con sus ajustes
        self._contador = 0
        self._servidor = ThreadingHTTPServer(("127.0.0.1", 0), self._manejador())
        self._hilo = threading.Thread(target=self._servidor.serve_forever, daemon=True)

    @property
    def url_base(self) -> str:
        return f"http://127.0.0.1:{self._servidor.server_address[1]}/v1"

    def __enter__(self):
        self._hilo.start()
        return self

    def __exit__(self, *_):
        self._servidor.shutdown()
        self._servidor.server_close()

    def _manejador(self):
        simulador = self

        class Manejador(BaseHTTPRequestHandler):
            def log_message(self, *_args):
                return

            def do_GET(self):  # noqa: N802 - nombre fijado por http.server
                if self.path != "/v1/models":
                    self.send_error(404)
                    return
                cuerpo = json.dumps({
                    "object": "list",
                    "data": [{"id": simulador._modelo, "object": "model", "created": 0,
                              "owned_by": "brida-sim"}],
                }).encode("utf-8")
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Cache-Control", "no-store")
                self.send_header("Content-Length", str(len(cuerpo)))
                self.end_headers()
                self.wfile.write(cuerpo)

            def do_POST(self):  # noqa: N802 - nombre fijado por http.server
                cuerpo = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))))
                mensajes = cuerpo.get("messages", [])
                simulador.peticiones.append(mensajes)
                simulador.cuerpos.append(cuerpo)
                accion = simulador._guion(mensajes)
                if isinstance(accion, Espera):
                    time.sleep(accion.segundos)
                    accion = Texto("respuesta tardía")
                simulador._contador += 1
                id_llamada = f"call_sim_{simulador._contador}"
                self.send_response(200)
                if cuerpo.get("stream"):
                    self.send_header("Content-Type", "text/event-stream")
                    self.end_headers()
                    for trozo in _trozos_sse(simulador._modelo, accion, id_llamada):
                        self.wfile.write(trozo.encode("utf-8"))
                        self.wfile.flush()
                    return
                self.send_header("Content-Type", "application/json")
                self.end_headers()
                # Sin flujo y sin herramientas solo se piden títulos y resúmenes: da igual lo que respondan.
                mensaje = _mensaje(accion, id_llamada) if cuerpo.get("tools") else {
                    "role": "assistant", "content": "ok"}
                respuesta = {"id": "sim", "object": "chat.completion", "created": 0,
                             "model": simulador._modelo,
                             "choices": [{"index": 0, "message": mensaje, "finish_reason":
                                          "tool_calls" if "tool_calls" in mensaje else "stop"}]}
                self.wfile.write(json.dumps(respuesta).encode("utf-8"))

        return Manejador
