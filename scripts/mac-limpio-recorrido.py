"""Del primer inicio a la primera respuesta, en un Mac recién estrenado y sin salir a la red.

Lo ejecuta `mac-limpio.sh` con el Python de la app: `mac-limpio-recorrido.py <backend>`, con la app en la carpeta
Aplicaciones de una persona nueva y, en su `~/.local/bin`, un `launchctl` que no toca la sesión de quien prueba.

Hace lo mismo que la app: registra las tareas, guarda la biblioteca elegida, descarga un modelo, lo prueba con su motor
y lo publica. Después le pregunta desde MiniMax Code, con la configuración que Brida le deja, y desde el Asistente.
Solo se simulan el servidor de Hugging Face y el programa del motor, que contesta con una clave nueva en cada prueba:
así ninguna respuesta puede venir de otro modelo encendido en este Mac.
"""
import contextlib
import hashlib
import http.server
import json
import os
import re
import secrets
import struct
import subprocess
import sys
import threading
import time
import urllib.request

import mac_limpio_copia

BACKEND = sys.argv[1]
HOME = os.environ["HOME"]
os.environ["PATH"] = os.path.join(HOME, ".local/bin") + ":" + os.environ["PATH"]   # la primera carpeta que mira Brida
CLAVE = secrets.token_hex(8)
# El modelo con el que habla el Asistente de serie.
REPO, IDENT, ARCHIVO = "prueba/Inkling-2-Mini-GGUF", "inkling-2-mini", "Inkling-2-Mini-Q4_K_M.gguf"
COMMIT = "a" * 40
TAREA = f"gui/{os.getuid()}/ai.gestor-modelos-app."


mac_limpio_copia.puertos_propios(BACKEND)
mac_limpio_copia.sin_auxiliar(BACKEND)
mac_limpio_copia.memoria_de_un_mac_en_reposo(os.path.join(HOME, ".local", "bin"))
# Los módulos de Brida fijan sus carpetas al cargarse: aquí no se usa ninguno hasta que hay biblioteca, y lo de antes se
# pide con sus órdenes, como hace la app.
sys.path[:0] = [BACKEND, os.path.join(BACKEND, "bin")]


def pedir(*orden: str, entrada: dict | None = None) -> dict:
    """La misma orden que envía la app, con su respuesta."""
    hecho = subprocess.run([os.path.join(BACKEND, "bin", "modelos-control"), *orden], capture_output=True, text=True,
                           input=None if entrada is None else json.dumps(entrada), check=False)
    try:
        return json.loads(hecho.stdout)
    except ValueError:
        raise SystemExit(f"{' '.join(orden)}: {hecho.stdout[-300:]} {hecho.stderr[-900:]}") from None


def exigir(condicion, que: str, visto=None) -> None:
    if not condicion:
        raise SystemExit(f"{que}: {visto!r}")
    print(que, flush=True)


def esperar(condicion, plazo: float = 60):
    limite = time.monotonic() + plazo
    while not (valor := condicion()) and time.monotonic() < limite:
        time.sleep(0.2)
    return valor


def launchctl(*orden: str) -> str:
    return subprocess.run(["launchctl", *orden], capture_output=True, text=True, check=False).stdout


# --- Lo simulado ------------------------------------------------------------------------------------------------------

def gguf() -> bytes:
    """La cabecera de un modelo de chat pequeño: lo que Brida lee para saber qué es y cuánto ocupa."""
    def cadena(texto: str) -> bytes:
        return struct.pack("<Q", len(texto.encode())) + texto.encode()

    texto = {"general.architecture": "llama", "general.name": "Modelo de prueba",
             "tokenizer.ggml.model": "gpt2",
             "tokenizer.chat_template": "{% for m in messages %}{{ m.content }}{% endfor %}"}
    entero = {"block_count": 2, "context_length": 8192, "embedding_length": 64, "feed_forward_length": 128,
              "attention.head_count": 4, "attention.head_count_kv": 4}
    pares = [cadena(c) + struct.pack("<I", 8) + cadena(v) for c, v in texto.items()]
    pares += [cadena(f"llama.{c}") + struct.pack("<II", 4, v) for c, v in entero.items()]
    return b"GGUF" + struct.pack("<IQQ", 3, 0, len(pares)) + b"".join(pares) + os.urandom(3 * 1024 * 1024)


def servir_hugging_face(pesos: bytes) -> str:
    """El Hub con un solo modelo: su ficha y el archivo de pesos, por rangos."""
    suma = hashlib.sha256(pesos).hexdigest()
    info = {"id": REPO, "sha": COMMIT, "tags": ["gguf", "license:apache-2.0"], "pipeline_tag": "text-generation",
            "gated": False, "private": False, "cardData": {"license": "apache-2.0"},
            "gguf": {"total": len(pesos), "architecture": "llama", "context_length": 8192},
            "siblings": [{"rfilename": ARCHIVO, "size": len(pesos), "blobId": "b" * 40,
                          "lfs": {"sha256": suma, "size": len(pesos), "pointerSize": 135}}]}
    arbol = [{"type": "file", "path": ARCHIVO, "size": len(pesos), "oid": "b" * 40,
              "lfs": {"oid": suma, "size": len(pesos), "pointerSize": 135}}]

    class Hub(http.server.BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def do_GET(self):
            ruta = self.path.split("?")[0]
            cuerpo, codigo, cabeceras = b"{}", 404, {"X-Repo-Commit": COMMIT}
            if ruta in (f"/api/models/{REPO}", f"/api/models/{REPO}/revision/{COMMIT}"):
                cuerpo, codigo = json.dumps(info).encode(), 200
            elif ruta == f"/api/models/{REPO}/tree/{COMMIT}":
                cuerpo, codigo = json.dumps(arbol).encode(), 200
            elif ruta == f"/{REPO}/resolve/{COMMIT}/{ARCHIVO}":
                cuerpo, codigo = pesos, 200
                cabeceras.update({"ETag": f'"{suma}"', "X-Linked-ETag": f'"{suma}"', "Accept-Ranges": "bytes",
                                  "X-Linked-Size": str(len(pesos))})
                if tramo := re.fullmatch(r"bytes=(\d+)-(\d*)", self.headers.get("Range") or ""):
                    inicio, fin = int(tramo[1]), int(tramo[2] or len(pesos) - 1)
                    cuerpo, codigo = pesos[inicio:fin + 1], 206
                    cabeceras["Content-Range"] = f"bytes {inicio}-{fin}/{len(pesos)}"
            self.send_response(codigo)
            for clave, valor in {**cabeceras, "Content-Length": str(len(cuerpo))}.items():
                self.send_header(clave, valor)
            self.end_headers()
            if self.command == "GET":
                with contextlib.suppress(OSError):
                    self.wfile.write(cuerpo)

        do_HEAD = do_GET

        def log_message(self, *_):
            pass

    servidor = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Hub)
    threading.Thread(target=servidor.serve_forever, daemon=True).start()
    return f"http://127.0.0.1:{servidor.server_port}"


MOTOR = '''import http.server, json, os, sys

argumentos = sys.argv[1:]
if "--version" in argumentos:
    sys.exit(print("version: 9999 (prueba)"))
if "--port" not in argumentos:
    sys.exit(print("usage: llama-server"))
pesos = argumentos[argumentos.index("-m" if "-m" in argumentos else "--model") + 1]
assert open(pesos, "rb").read(4) == b"GGUF", pesos
alias = argumentos[argumentos.index("--alias") + 1] if "--alias" in argumentos else os.path.basename(pesos)


class Motor(http.server.BaseHTTPRequestHandler):
    def responder(self, cuerpo, tipo="application/json"):
        self.send_response(200)
        self.send_header("Content-Type", tipo)
        self.send_header("Content-Length", str(len(cuerpo)))
        self.end_headers()
        self.wfile.write(cuerpo)

    def do_GET(self):
        rutas = {"/v1/models": {"object": "list", "data": [{"id": alias, "object": "model"}]}, "/slots": [],
                 "/health": {"status": "ok"}}
        self.responder(json.dumps(rutas.get(self.path.split("?")[0], {})).encode())

    def do_POST(self):
        pedido = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        texto = json.dumps({"resumen": "CLAVE"})
        fin = {"usage": {"prompt_tokens": 5, "completion_tokens": 20, "total_tokens": 25}, "model": alias}
        if not pedido.get("stream"):
            return self.responder(json.dumps({**fin, "object": "chat.completion", "choices": [
                {"index": 0, "finish_reason": "stop", "message": {"role": "assistant", "content": texto}}]}).encode())
        trozos = [{"choices": [{"index": 0, "delta": {"role": "assistant", "content": texto}}]},
                  {**fin, "choices": [{"index": 0, "delta": {}, "finish_reason": "stop"}]}]
        self.responder("".join(f"data: {json.dumps(t)}\\n\\n" for t in trozos).encode() + b"data: [DONE]\\n\\n",
                       "text/event-stream")

    def log_message(self, *_):
        pass


puerto = int(argumentos[argumentos.index("--port") + 1])
http.server.ThreadingHTTPServer(("127.0.0.1", puerto), Motor).serve_forever()
'''


def instalar_motor() -> None:
    """llama.cpp donde lo deja su actualizador, con el programa de prueba."""
    from gestor_modelos import motores
    ruta = motores.ruta_registro(motores.registro()["llamacpp"]["binario"])
    version = os.path.join(os.path.dirname(os.path.dirname(ruta)), "b9999")
    os.makedirs(version)
    os.symlink("b9999", os.path.dirname(ruta))
    with open(os.path.join(version, "motor.py"), "w", encoding="utf-8") as f:
        f.write(MOTOR.replace("CLAVE", CLAVE))
    with open(ruta, "w", encoding="utf-8") as f:
        f.write(f'#!/bin/sh\nexec "{sys.executable}" -B "{version}/motor.py" "$@"\n')
    os.chmod(ruta, 0o755)
    exigir(motores.binario("llamacpp") == ruta, "el motor está instalado", motores.binario("llamacpp"))


# --- El recorrido -----------------------------------------------------------------------------------------------------

def preparar_mac() -> None:
    """Primer inicio: las tareas se registran antes de que la persona haya elegido dónde guardar sus modelos."""
    config = os.path.join(HOME, ".minimax", "config.yaml")   # ya usaba MiniMax Code
    os.makedirs(os.path.dirname(config))
    with open(config, "w", encoding="utf-8") as f:
        f.write("providers:\n  minimax:\n    name: MiniMax\n    enabled: true\n")
    tareas = pedir("agentes", "asegurar", "--json")
    exigir(tareas["estado"] == "ok" and {t["resultado"] for t in tareas["tareas"]} == {"actualizada"},
           "las tareas en segundo plano quedan registradas", tareas)


def pid_gestor() -> str | None:
    visto = re.search(r"pid = (\d+)", launchctl("print", TAREA + "mcode-servidor"))
    return visto[1] if visto else None


def elegir_biblioteca() -> None:
    antes = esperar(pid_gestor)
    biblioteca = os.path.join(HOME, "Brida", "AI")
    raices = pedir("primera-ejecucion", "detectar", "--json-stdin", entrada={"biblioteca": biblioteca})["raices"]
    hecho = pedir("primera-ejecucion", "guardar", "--json-stdin", entrada={
        "confirmado": True, "raices": {raiz["clave"]: raiz["ruta"] for raiz in raices["propuesta"]}})
    exigir(hecho["estado"] == "ok", "la biblioteca queda guardada", hecho)
    pedir("agentes", "asegurar", "--json")
    exigir(esperar(lambda: pid_gestor() not in (None, antes)), "el gestor vuelve a arrancar con la biblioteca", antes)


def descargar() -> None:
    import motores_prueba
    from gestor_modelos import descargas, hf
    hf.HOST = servir_hugging_face(gguf())
    # Los modelos que tenga encendidos quien prueba no son de esta persona.
    motores_prueba.nadie_trabajando = lambda: (True, "")
    descargas.encolar(hf.parsear_entrada(REPO))
    descargas.trabajar()
    trabajo = descargas.cola()[-1]
    exigir(trabajo["estado"] == "hecho", "el modelo se descarga y pasa la prueba de su motor", trabajo)


def publicar() -> dict:
    """La pasada de detección que launchd lanza al cambiar la biblioteca o los ajustes de los modelos."""
    from gestor_modelos import rutas, util
    servicio = TAREA + "modelos-autodetectar"
    launchctl("kickstart", "-k", servicio)
    esperar(lambda: "not running" in launchctl("print", servicio), 120)
    catalogo = util.leer_json(rutas.CATALOGO, {}) or {}
    modelo = catalogo.get("modelos", catalogo).get(IDENT) or {}
    exigir(modelo, "el modelo está en el catálogo", {"catálogo": list(catalogo), "ajustes": rutas.OVERRIDES})
    compartido = modelo.get("compartido") or {}
    exigir(os.path.isfile(os.path.join(rutas.AGENTES, f"{compartido.get('servicio')}.plist")),
           "el modelo tiene su servicio", modelo)
    visibles = json.dumps(pedir("estado-app", "--json")["modelos"])
    exigir(f'"{IDENT}"' in visibles, "la app lo enseña y el Asistente lo ofrece", visibles[:300])
    return modelo


def preguntar_desde_minimax_code() -> None:
    """Con la dirección y el modelo que Brida escribió en su configuración, como haría MiniMax Code."""
    with open(os.path.join(HOME, ".minimax", "config.yaml"), encoding="utf-8") as f:
        config = f.read()
    direccion = re.search(r"baseURL: (\S+)", config)
    exigir(direccion and f"      {IDENT}:" in config, "MiniMax Code tiene el modelo en su configuración", config)
    pedido = urllib.request.Request(direccion[1] + "/chat/completions", headers={"Content-Type": "application/json"},
                                    data=json.dumps({"model": IDENT, "messages": [
                                        {"role": "user", "content": "Hola"}]}).encode())
    with urllib.request.urlopen(pedido, timeout=180) as respuesta:
        dicho = respuesta.read().decode()
    exigir(CLAVE in dicho, "MiniMax Code recibe la respuesta del modelo", dicho)


def preguntar_desde_el_asistente() -> None:
    from gestor_modelos import app_api
    respuesta = pedir("asistir", "--json-stdin", entrada={
        "version_contrato": app_api.VERSION, "tarea": "mapa_razonamiento", "entrada": "Hola", "modelo_id": IDENT})
    exigir(CLAVE in json.dumps(respuesta), "el Asistente recibe la respuesta del modelo", respuesta)


preparar_mac()
elegir_biblioteca()
instalar_motor()
descargar()
publicar()
preguntar_desde_minimax_code()
preguntar_desde_el_asistente()
print("recorrido completo")
