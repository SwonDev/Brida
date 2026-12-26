"""Guardia del gestor para ComfyUI: un nodo propio, sin nodos, que solo añade un middleware.

ComfyUI escucha en 127.0.0.1 y ya rechaza las peticiones `cross-site` y las de Origin distinto del Host, pero una
página con DNS rebinding (Host y Origin de su propio dominio resuelto a 127.0.0.1) pasaría esas comprobaciones y
podría encolar trabajos o leer `/history` (con el prompt) y `/view` (con las salidas). Este middleware exige:
- un Host de loopback (127.0.0.1, localhost o [::1]);
- la cabecera `X-Gestor-Token` con el secreto de ESTA ejecución (`GESTOR_COMFYUI_TOKEN`, en el entorno del proceso,
  nunca en argv ni en disco). Sin secreto, ComfyUI no atiende nada.
Se carga con `--disable-all-custom-nodes --whitelist-custom-nodes gestor_guardia`, antes de que el servidor se
congele (main.py crea el PromptServer, carga los nodos y luego añade las rutas y arranca).
"""
import hmac
import os

from aiohttp import web

import server

_TOKEN = os.environ.get("GESTOR_COMFYUI_TOKEN", "")
_HOSTS = ("127.0.0.1", "localhost", "[::1]")


def _nombre_host(host: str) -> str:
    host = (host or "").strip().lower()
    if host.startswith("["):
        return host.split("]", 1)[0] + "]"
    return host.rsplit(":", 1)[0] if host.count(":") == 1 else host


@web.middleware
async def guardia_gestor(request, handler):
    if not _TOKEN:
        return web.Response(status=503, text="sin secreto del gestor")
    if _nombre_host(request.headers.get("Host", "")) not in _HOSTS:
        return web.Response(status=403)
    if not hmac.compare_digest(request.headers.get("X-Gestor-Token", ""), _TOKEN):
        return web.Response(status=403)
    return await handler(request)


server.PromptServer.instance.app.middlewares.insert(0, guardia_gestor)

NODE_CLASS_MAPPINGS = {}
NODE_DISPLAY_NAME_MAPPINGS = {}
