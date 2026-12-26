"""Todos los motores que instala la puesta en marcha, de mentira: cada uno contesta lo que contestaría el de verdad.

`mac-limpio-capacidades.py` lo pone donde Brida deja cada motor y Brida lo llama igual que al suyo: el nombre del programa y
sus argumentos dicen a cuál imita. Del modelo solo mira, al hablar, si se puede leer; escribe un archivo pequeño y válido del tipo pedido.
"""
import http.server
import json
import os
import struct
import sys
import wave
import zlib

PROGRAMA, ARGS = sys.argv[1], sys.argv[2:]
RESPUESTA = "Soy tu asistente y vivo en este Mac."
DICHO = "Hola, ya puedo hablar contigo."
# El primer dibujo con el que Brida comprueba que un modelo ve: tres círculos rojos.
VISTO = {"color": "Rojo", "figura aparece": "Círculo", "Cuántas": "3"}


def opcion(nombre: str, omision: str = "") -> str:
    return ARGS[ARGS.index(nombre) + 1] if nombre in ARGS else omision


def lo_que_ve(partes: list) -> str:
    pregunta = next((p["text"] for p in partes if p.get("type") == "text"), "")
    hay_imagen = any(p.get("type") == "image_url" for p in partes)
    return next((v for k, v in VISTO.items() if hay_imagen and k in pregunta), RESPUESTA)


def png() -> bytes:
    def trozo(tipo: bytes, datos: bytes) -> bytes:
        return struct.pack(">I", len(datos)) + tipo + datos + struct.pack(">I", zlib.crc32(tipo + datos))
    filas = b"".join(b"\0" + b"".join(bytes((x * 2, y * 2, 120)) for x in range(96)) for y in range(96))
    return (b"\x89PNG\r\n\x1a\n" + trozo(b"IHDR", struct.pack(">IIBBBBB", 96, 96, 8, 2, 0, 0, 0))
            + trozo(b"IDAT", zlib.compress(filas)) + trozo(b"IEND", b""))


def flac() -> bytes:
    """Cabecera con 30 s a 48 kHz, estéreo y 16 bits."""
    formato = (48000 << 44) | (1 << 41) | (15 << 36) | 48000 * 30
    return b"fLaC\x80\x00\x00\x22" + struct.pack(">HH", 4096, 4096) + bytes(6) + formato.to_bytes(8, "big") + bytes(16)


def mp4() -> bytes:
    return struct.pack(">I", 24) + b"ftypisom" + bytes(4) + b"isommp42" + struct.pack(">I", 8) + b"mdat"


def ply() -> bytes:
    cabecera = "ply\nformat ascii 1.0\nelement vertex 1\n" + "".join(f"property float {e}\n" for e in "xyz") + "end_header\n"
    return (cabecera + "0 0 0\n").encode()


def wav(ruta: str) -> None:
    with wave.open(ruta, "wb") as archivo:
        archivo.setparams((1, 2, 24000, 0, "NONE", ""))
        archivo.writeframes(b"".join(struct.pack("<h", (i % 200) * 80 - 8000) for i in range(24000 * 4)))


def emitir(**evento) -> None:
    print(json.dumps(evento, ensure_ascii=False), flush=True)


def servir(puerto: int, responder) -> None:
    """`responder(metodo, ruta, cuerpo)` da un objeto JSON, unos bytes o `None` para «no existe»."""
    class Peticion(http.server.BaseHTTPRequestHandler):
        def atender(self):
            crudo = self.rfile.read(int(self.headers.get("Content-Length") or 0))
            salida = responder(self.command, self.path.split("?")[0], json.loads(crudo) if crudo else {})
            datos = salida if isinstance(salida, bytes) else json.dumps(salida).encode()
            self.send_response(404 if salida is None else 200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(datos)))
            self.end_headers()
            self.wfile.write(datos)

        do_GET = do_POST = atender

        def log_message(self, *_):
            pass

    http.server.ThreadingHTTPServer(("127.0.0.1", puerto), Peticion).serve_forever()


# ── Cada motor ──────────────────────────────────────────────────────────────────────────────────────────────────
def voz() -> None:
    """mlx-audio: `voz_ejecutor.py`."""
    receta = json.load(sys.stdin)
    emitir(evento="listo")
    with open(os.path.join(receta["modelo_ruta"], "model.safetensors"), "rb") as archivo:
        largo = int.from_bytes(archivo.read(8), "little")
        if not largo or not archivo.read(largo).startswith(b"{"):
            sys.exit("safetensors_rust.SafetensorError: Error while deserializing header: invalid header")
    emitir(evento="cargado", segundos=0.1)
    if receta["modo"] == "stt":
        assert os.path.getsize(receta["audio"]) > 1000, "sin audio que transcribir"
        ruta, mime = os.path.join(receta["salida"], "transcripcion.txt"), "text/plain"
        with open(ruta, "w", encoding="utf-8") as archivo:
            archivo.write(DICHO + "\n")
    else:
        assert receta["modo"] != "clonacion" or os.path.isfile(receta["referencia"]), "sin voz que clonar"
        ruta, mime = os.path.join(receta["salida"], "voz.wav"), "audio/wav"
        wav(ruta)
    emitir(evento="hecho", archivos=[{"ruta": ruta, "mime": mime}], metricas={})


def grafo_comfyui() -> None:
    """ComfyUI: `comfyui_cliente.py`, que manda el grafo y cuenta lo que guarda."""
    grafo = json.load(sys.stdin)["grafo"]
    emitir(evento="aceptado", prompt_id="1")
    clases = " ".join(nodo["class_type"] for nodo in grafo.values())
    prefijo = next(nodo["inputs"]["filename_prefix"] for nodo in grafo.values() if "filename_prefix" in nodo["inputs"])
    extension, datos = next((e, d) for clave, e, d in (
        ("SaveVideo", "mp4", mp4()), ("SaveAudio", "flac", flac()), ("Splat", "ply", ply()), ("", "png", png())) if clave in clases)
    subcarpeta, nombre = os.path.split(f"{prefijo}_00001_.{extension}")
    # El cliente corre en la carpeta del trabajo, que es donde ComfyUI deja lo que guarda.
    with open(nombre, "wb") as archivo:
        archivo.write(datos)
    emitir(evento="progreso", hechos=1, total=1)
    emitir(evento="hecho", imagenes=[{"filename": nombre, "subfolder": subcarpeta, "type": "output"}])


def acemusic() -> None:
    cancion = "0" * 32

    def responder(metodo, ruta, _):
        if ruta == "/api/shutdown":
            os._exit(0)
        return {"/api/info": {"readiness": "ready"}, "/api/sessions": {"id": cancion},
                f"/api/sessions/{cancion}/events": {"status": "complete", "events": []},
                f"/api/sessions/{cancion}/flac": flac()}.get(ruta)
    servir(int(opcion("--port")), responder)


def chat() -> None:
    """Rapid-MLX: la API de OpenAI."""
    modelo = opcion("--served-model-name") or opcion("--model-name") or opcion("--model") or "modelo"

    def responder(metodo, ruta, cuerpo):
        if ruta in ("/v1/models", "/health", "/healthz"):
            return {"status": "healthy", "object": "list", "data": [{"id": modelo, "object": "model"}]}
        if ruta != "/v1/chat/completions":
            return None
        contenido = cuerpo["messages"][-1]["content"]
        respuesta = lo_que_ve(contenido) if isinstance(contenido, list) else RESPUESTA
        uso = {"prompt_tokens": 9, "completion_tokens": 9, "total_tokens": 18}
        if cuerpo.get("stream"):
            partes = [{"choices": [{"index": 0, "delta": {"content": respuesta}, "finish_reason": None}]},
                      {"choices": [{"index": 0, "delta": {}, "finish_reason": "stop"}], "usage": uso}]
            return "".join(f"data: {json.dumps(p)}\n\n" for p in partes).encode() + b"data: [DONE]\n\n"
        return {"id": "1", "object": "chat.completion", "model": cuerpo.get("model"), "usage": uso, "choices": [
            {"index": 0, "finish_reason": "stop", "message": {"role": "assistant", "content": respuesta}}]}
    servir(int(opcion("--port")), responder)


def embeddings() -> None:
    """mlx-vlm con Mistral Multimodal Embed: `adaptador_mistral_embed.py --modo-ejecutor`."""
    def responder(metodo, ruta, cuerpo):
        if ruta == "/health":
            return {"status": "ok", "model": opcion("--id"), "dimension": 1024}
        entradas = cuerpo.get("inputs") or cuerpo.get("input") or []
        vectores = [[1.0] + [0.0] * 1023 for _ in ([entradas] if isinstance(entradas, str) else entradas)]
        return {"embeddings": vectores, "dimension": 1024,
                "data": [{"index": i, "embedding": v} for i, v in enumerate(vectores)]}
    servir(int(opcion("--puerto")), responder)


def main() -> None:
    guion = next((os.path.basename(a) for a in ARGS if a.endswith(".py")), "")
    if PROGRAMA.startswith("mflux-generate"):
        with open(opcion("--output"), "wb") as archivo:
            archivo.write(png())
    elif PROGRAMA == "acemusic":
        acemusic()
    elif guion == "voz_ejecutor.py":
        voz()
    elif guion == "comfyui_cliente.py":
        grafo_comfyui()
    elif guion == "main.py":
        servir(int(opcion("--port")), lambda *_: {})
    elif "--modo-ejecutor" in ARGS:
        embeddings()
    elif "serve" in ARGS:
        chat()


main()
