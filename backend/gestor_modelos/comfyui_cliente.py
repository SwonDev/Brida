"""Cliente de una generación en ComfyUI. Se ejecuta con el Python del entorno de ComfyUI, que trae aiohttp, y habla
con SU servidor de loopback con el secreto de la guardia (`X-Gestor-Token`).

Entrada por stdin (JSON): {"grafo": {...}, "client_id": "<job_id>"}. Entorno: GESTOR_COMFYUI_TOKEN, GESTOR_PUERTO y
GESTOR_PREVIAS (carpeta de las vistas previas). Salida: una línea JSON por evento en stdout:
  {"evento": "aceptado", "prompt_id"}            el servidor aceptó el grafo
  {"evento": "progreso", "hechos", "total"}      pasos del muestreador
  {"evento": "previa", "ruta", "mime", "bytes", "paso"}
  {"evento": "hecho", "imagenes": [{"filename", "subfolder", "type"}]}
  {"evento": "interrumpido"} | {"evento": "error", "codigo", "mensaje"}
Nunca escribe el prompt: los errores de validación se resumen por tipo de nodo, sin los valores de sus entradas.
"""
import asyncio
import json
import os
import struct
import sys

import aiohttp

PREVIEW_IMAGE, PREVIEW_IMAGE_WITH_METADATA = 1, 4


def emitir(**evento):
    sys.stdout.write(json.dumps(evento, ensure_ascii=False) + "\n")
    sys.stdout.flush()


def _resumen_errores(cuerpo: dict) -> str:
    """Solo tipos de error y de nodo: los detalles de ComfyUI pueden incluir el texto de las entradas."""
    partes = []
    err = cuerpo.get("error") or {}
    if isinstance(err, dict) and err.get("type"):
        partes.append(str(err.get("type"))[:80])
    for nodo in (cuerpo.get("node_errors") or {}).values():
        tipo = str((nodo or {}).get("class_type") or "?")[:60]
        motivos = sorted({str(e.get("type") or "?")[:60] for e in (nodo or {}).get("errors") or []})
        partes.append(f"{tipo}: {', '.join(motivos)}")
    return "; ".join(partes)[:400] or "el servidor rechazó el grafo"


def salidas(historia: dict) -> list[dict]:
    """Los archivos que publica un trabajo terminado: imagen y vídeo en `images`, y audio y 3D en su propia clave."""
    return [{k: x.get(k) for k in ("filename", "subfolder", "type")}
            for nodo in (historia.get("outputs") or {}).values()
            for clave in ("images", "audio", "3d") for x in nodo.get(clave) or [] if x.get("type") == "output"]


async def main() -> int:
    datos = json.load(sys.stdin)
    grafo, cid = datos["grafo"], str(datos["client_id"])
    base = f"http://127.0.0.1:{int(os.environ['GESTOR_PUERTO'])}"
    previas = os.environ["GESTOR_PREVIAS"]
    os.makedirs(previas, mode=0o700, exist_ok=True)
    cabeceras = {"X-Gestor-Token": os.environ["GESTOR_COMFYUI_TOKEN"]}
    tiempo = aiohttp.ClientTimeout(total=None, sock_connect=30)
    async with aiohttp.ClientSession(headers=cabeceras, timeout=tiempo) as s:
        async with s.ws_connect(f"{base}/ws?clientId={cid}", max_msg_size=64 * 1024 * 1024, heartbeat=30) as ws:
            async with s.post(f"{base}/prompt", json={"prompt": grafo, "client_id": cid}) as r:
                cuerpo = await r.json(content_type=None)
                if r.status != 200 or not cuerpo.get("prompt_id"):
                    emitir(evento="error", codigo="grafo", mensaje=_resumen_errores(cuerpo or {}))
                    return 2
            pid = cuerpo["prompt_id"]
            emitir(evento="aceptado", prompt_id=pid)
            paso, n_previa, terminado = 0, 0, False
            async for msg in ws:
                if msg.type == aiohttp.WSMsgType.TEXT:
                    d = json.loads(msg.data)
                    tipo, data = d.get("type"), d.get("data") or {}
                    if data.get("prompt_id") not in (None, pid):
                        continue
                    if tipo == "progress":
                        paso = int(data.get("value") or 0)
                        emitir(evento="progreso", hechos=paso, total=int(data.get("max") or 0))
                    elif tipo == "execution_error":
                        emitir(evento="error", codigo="ejecucion",
                               mensaje=f"{str(data.get('node_type') or '?')[:60]}: "
                                       f"{str(data.get('exception_type') or 'error')[:80]}")
                        return 3
                    elif tipo == "execution_interrupted":
                        emitir(evento="interrumpido")
                        return 4
                    elif tipo == "execution_success" or (tipo == "executing" and data.get("node") is None
                                                          and data.get("prompt_id") == pid):
                        terminado = True
                        break
                elif msg.type == aiohttp.WSMsgType.BINARY and len(msg.data) > 8:
                    evento, = struct.unpack(">I", msg.data[:4])
                    if evento == PREVIEW_IMAGE:
                        formato, = struct.unpack(">I", msg.data[4:8])
                        imagen = msg.data[8:]
                    elif evento == PREVIEW_IMAGE_WITH_METADATA:
                        largo, = struct.unpack(">I", msg.data[4:8])
                        meta = json.loads(msg.data[8:8 + largo] or b"{}")
                        if meta.get("prompt_id") not in (None, pid):
                            continue
                        imagen = msg.data[8 + largo:]
                        formato = 2 if "png" in str(meta.get("image_type") or "") else 1
                    else:
                        continue
                    n_previa += 1
                    ext, mime = (".png", "image/png") if formato == 2 else (".jpg", "image/jpeg")
                    ruta = os.path.join(previas, f"previa-{n_previa:04d}{ext}")
                    with open(os.open(ruta, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600), "wb") as f:
                        f.write(imagen)
                    emitir(evento="previa", ruta=ruta, mime=mime, bytes=len(imagen), paso=paso)
                elif msg.type in (aiohttp.WSMsgType.CLOSED, aiohttp.WSMsgType.ERROR):
                    break
            if not terminado:
                emitir(evento="error", codigo="conexion", mensaje="se cerró la conexión con ComfyUI antes de terminar")
                return 5
            async with s.get(f"{base}/history/{pid}") as r:
                historia = (await r.json(content_type=None) or {}).get(pid) or {}
            emitir(evento="hecho", imagenes=salidas(historia))
            return 0


if __name__ == "__main__":
    sys.exit(asyncio.run(main()))
