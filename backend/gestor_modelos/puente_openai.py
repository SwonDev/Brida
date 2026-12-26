"""Puente HTTP entre el gestor y un motor con API de OpenAI que corre en un puerto interno.

El gestor, el vigilante, la app y las pruebas esperan lo mismo de cualquier backend: `GET /health` y `/v1/models` con
el id del catálogo. El puente lo da, reenvía el resto tal cual (streaming incluido) cambiando solo el campo `model`
por el nombre que entiende el motor, y apaga al hijo cuando le piden salir. Lo usan los adaptadores de Ollama y el
genérico. Solo escucha en 127.0.0.1.

Con token (adaptador genérico), todas las rutas —incluida `GET /health`— exigen `Authorization: Bearer <token>`.
El token público es la clave de ese puerto (`claves_motor`), nueva en cada arranque; el motor recibe su propio token interno
solo cuando su descriptor declara `--api-key`.
"""
from __future__ import annotations

import hmac
import http.client
import json
import os
import signal
import subprocess
import sys
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

from . import cuerpo_http
from .acceso_local import SoloEsteMac

HOST_LOCAL = "127.0.0.1"


# ── Proceso y servidor ────────────────────────────────────────────────────────────────────────────
def vigilar(hijo: subprocess.Popen, nombre: str, al_salir=lambda: None) -> None:
    """Con SIGTERM apaga al hijo en el acto; si el hijo muere solo, el adaptador sale con 1. `al_salir` limpia antes
    de irse en los dos casos."""
    saliendo = threading.Event()

    def salir(*_):
        saliendo.set()
        if hijo.poll() is None:
            hijo.terminate()
            try:
                hijo.wait(timeout=5)
            except subprocess.TimeoutExpired:
                hijo.kill()
        al_salir()
        os._exit(0)

    signal.signal(signal.SIGTERM, salir)
    signal.signal(signal.SIGINT, salir)

    def esperar():
        hijo.wait()
        # Si el gestor para el grupo entero, el motor puede morir antes de que corra `salir`: se le da un momento.
        if saliendo.wait(timeout=0.5):
            return   # lo apaga `salir`, que termina con 0
        print(f"{nombre} salió con {hijo.returncode}", file=sys.stderr, flush=True)
        al_salir()
        os._exit(1)

    threading.Thread(target=esperar, daemon=True).start()


def responde(puerto: int, ruta: str, token: str | None = None, *, timeout: float = 3) -> bytes | None:
    """El cuerpo de `GET ruta` en el motor si contesta 200; None si todavía no."""
    try:
        c = http.client.HTTPConnection(HOST_LOCAL, puerto, timeout=timeout)
        cabeceras = {"Authorization": f"Bearer {token}"} if token else {}
        c.request("GET", ruta, headers=cabeceras)
        r = c.getresponse()
        return r.read(1 << 20) if r.status == 200 else None
    except (OSError, http.client.HTTPException):
        return None
    finally:
        c.close()


def servidor(puerto: int, interno: int, ident: str, modelo_interno, ruta_salud: str,
             propietario: str, token: str | None = None, token_interno: str | None = None) -> ThreadingHTTPServer:
    """`modelo_interno()` devuelve el nombre interno; las rutas públicas y las peticiones al motor exigen token."""
    esperado = f"Bearer {token}".encode()

    class Manejador(SoloEsteMac, BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def log_message(self, *x):
            pass

        def _json(self, datos: dict, codigo: int = 200) -> None:
            cuerpo = json.dumps(datos).encode()
            self.send_response(codigo)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(cuerpo)))
            self.end_headers()
            self.wfile.write(cuerpo)

        def _reenviar(self, metodo: str) -> None:
            ruta = self.path.split("?")[0].rstrip("/")
            if token and not hmac.compare_digest(self.headers.get("Authorization", "").encode("utf-8", "replace"),
                                                 esperado):
                return self.rechazar(401, "falta la autorización del gestor")
            cuerpo = cuerpo_http.leer(self)   # antes de cualquier ruta: sin leer se tomaría por la petición siguiente
            if cuerpo is None:
                return
            if metodo == "GET" and ruta == "/health":
                ok = responde(interno, ruta_salud, token_interno) is not None
                return self._json({"status": "ok" if ok else "cargando"}, 200 if ok else 503)
            if metodo == "GET" and ruta in ("/v1/models", "/models"):
                if responde(interno, ruta_salud, token_interno) is None:
                    return self._json({"error": {"message": "el motor aún está cargando"}}, 503)
                return self._json({"object": "list",
                                   "data": [{"id": ident, "object": "model", "owned_by": propietario}]})
            if cuerpo and ruta.startswith("/v1/") and self.headers.get("Content-Type", "").startswith("application/json"):
                try:
                    d = json.loads(cuerpo)
                    if isinstance(d, dict) and d.get("model") in (ident, None, ""):
                        d["model"] = modelo_interno()
                        cuerpo = json.dumps(d).encode()
                except ValueError:
                    pass
            fuera = {"host", "content-length", "connection", "transfer-encoding"} | ({"authorization"} if token else set())
            cabeceras = {k: v for k, v in self.headers.items() if k.lower() not in fuera}
            if token_interno:
                cabeceras["Authorization"] = f"Bearer {token_interno}"
            cabeceras["Content-Length"] = str(len(cuerpo))
            try:
                c = http.client.HTTPConnection(HOST_LOCAL, interno, timeout=3600)
                c.request(metodo, self.path, body=cuerpo, headers=cabeceras)
                r = c.getresponse()
            except (OSError, http.client.HTTPException) as e:
                return self._json({"error": {"message": f"{propietario} no responde: {e}"}}, 502)
            self.send_response(r.status)
            for k, v in r.getheaders():
                if k.lower() not in ("transfer-encoding", "content-length", "connection"):
                    self.send_header(k, v)
            self.send_header("Transfer-Encoding", "chunked")
            self.end_headers()
            try:
                while True:
                    trozo = r.read1(65536)
                    if not trozo:
                        break
                    self.wfile.write(f"{len(trozo):X}\r\n".encode() + trozo + b"\r\n")
                    self.wfile.flush()
                self.wfile.write(b"0\r\n\r\n")
            except OSError:
                pass   # el cliente se fue: al cerrar la conexión con el motor, cancela la petición
            finally:
                c.close()

        def do_GET(self):
            self._reenviar("GET")

        def do_POST(self):
            self._reenviar("POST")

        def do_HEAD(self):
            self._reenviar("HEAD")

        def do_DELETE(self):
            self._reenviar("DELETE")

    ThreadingHTTPServer.daemon_threads = True
    ThreadingHTTPServer.allow_reuse_address = True
    return ThreadingHTTPServer((HOST_LOCAL, puerto), Manejador)
