"""Arranca un servidor de Python que no sabe pedir una clave, o solo la pide en parte, y la exige delante de todo lo que sirve.

    <python del motor> [-P] guardia_motor.py <módulo o guion.py> [opciones del servidor]

Limitar los orígenes no cierra un motor a una web: eso solo le impide leer la respuesta. La petición se atiende igual, un
WebSocket ni siquiera se mira, y una web puede apuntar su propio nombre a este Mac. La clave (`claves_motor`) corta los tres
casos, porque una web no la conoce. Se comprueba en `http.server` y en uvicorn, por debajo del motor: así vale para todas sus
rutas, también las que añada. Corre con el Python del motor y no importa nada de Brida.
"""
from __future__ import annotations

import contextlib
import hmac
import os
import runpy
import sys
from http.server import BaseHTTPRequestHandler

VARIABLE = "BRIDA_CLAVE_MOTOR"


def _vale(autorizacion: bytes, clave: str) -> bool:
    return hmac.compare_digest(autorizacion, f"Bearer {clave}".encode())


def guardar_http_server(clave: str) -> None:
    original = BaseHTTPRequestHandler.parse_request

    def parse_request(self) -> bool:
        if not original(self):
            return False
        cabeceras = getattr(self, "headers", None) or {}   # HTTP/0.9 no las trae
        if _vale((cabeceras.get("Authorization") or "").encode("utf-8", "replace"), clave):
            return True
        self.close_connection = True
        self.send_error(401)
        return False

    BaseHTTPRequestHandler.parse_request = parse_request


class Guardia:
    """Aplicación ASGI que rechaza lo que llega sin la clave: 401, o el cierre del WebSocket antes de aceptarlo."""

    def __init__(self, app, clave: str):
        self.app, self.clave = app, clave

    async def __call__(self, scope, receive, send):
        autorizaciones = [v for k, v in scope.get("headers") or [] if k.lower() == b"authorization"]
        if scope["type"] == "lifespan" or len(autorizaciones) == 1 and _vale(autorizaciones[0], self.clave):
            return await self.app(scope, receive, send)
        if scope["type"] == "websocket":
            return await send({"type": "websocket.close", "code": 1008})
        await send({"type": "http.response.start", "status": 401, "headers": [(b"content-length", b"0")]})
        await send({"type": "http.response.body", "body": b""})


def guardar_uvicorn(clave: str) -> None:
    import uvicorn
    crear, cargar = uvicorn.Config.__init__, uvicorn.Config.load

    def __init__(self, *args, **kwargs) -> None:
        crear(self, *args, **kwargs)
        self.workers, self.reload = 1, False   # los procesos que abriría para servir no llevarían la guardia

    def load(self) -> None:
        cargar(self)
        self.loaded_app = Guardia(self.loaded_app, clave)

    uvicorn.Config.__init__, uvicorn.Config.load = __init__, load


def main() -> None:
    clave = os.environ.pop(VARIABLE)   # sin ella no arranca
    if not getattr(sys.flags, "safe_path", False):
        del sys.path[0]   # la carpeta de este archivo, que no es la del motor
    guardar_http_server(clave)
    with contextlib.suppress(ModuleNotFoundError):   # el motor que no lo trae no lo usa
        guardar_uvicorn(clave)
    del sys.argv[0]
    servidor = sys.argv[0]
    if servidor.endswith(".py"):
        sys.path.insert(0, os.path.dirname(os.path.realpath(servidor)))
        runpy.run_path(servidor, run_name="__main__")
    else:
        runpy.run_module(servidor, run_name="__main__", alter_sys=True)


if __name__ == "__main__":
    main()
