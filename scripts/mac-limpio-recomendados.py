"""Recomendados en un Mac recién estrenado: la primera vuelta del vigilante con red llena la lista, a las 12 horas la
renueva y, sin red, la conserva con su fecha.

Lo ejecuta `mac-limpio.sh` con el Python de la app: `mac-limpio-recomendados.py <backend>`. Un proxy local hace de Hugging
Face con un certificado creado aquí y dos modelos de mentira; cualquier otro sitio queda sin contestar. Lo que se lanza es
`modelos-vigilante`, la misma orden que corre cada minuto en el Mac de cualquiera.
"""
import http.server
import json
import os
import ssl
import subprocess
import sys
import threading
import time
import urllib.parse

BACKEND = os.path.realpath(sys.argv[1])
CASA = os.environ["HOME"]
ESPERA_S = 40
EN_VENTA = ["org/Primero-4bit"]   # lo publicado ahora mismo
PESOS = 3 * 1024**3


def ficha(repo: str) -> dict:
    config = {"model_type": "qwen3", "architectures": ["Qwen3ForCausalLM"], "max_position_embeddings": 32768,
              "num_hidden_layers": 28, "num_attention_heads": 16, "num_key_value_heads": 8, "hidden_size": 2048,
              "quantization": {"bits": 4, "group_size": 64}}
    return {"id": repo, "modelId": repo, "sha": "a" * 40, "gated": False, "private": False, "disabled": False,
            "pipeline_tag": "text-generation", "library_name": "mlx", "tags": ["mlx", "safetensors"], "config": config,
            "downloads": 1000, "likes": 10, "trendingScore": 5, "cardData": {"license": "apache-2.0"},
            "safetensors": {"total": 4_000_000_000}, "siblings": [
                {"rfilename": "config.json", "size": 10, "blobId": "b" * 40},
                {"rfilename": "model.safetensors", "size": PESOS, "blobId": "c" * 40,
                 "lfs": {"sha256": "d" * 64, "size": PESOS, "pointerSize": 130}}]}


def servir() -> tuple[http.server.HTTPServer, str]:
    subprocess.run(["/usr/bin/openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "2", "-keyout",
                    "hub.key", "-out", "hub.crt", "-subj", "/CN=huggingface.co", "-addext",
                    "subjectAltName=DNS:huggingface.co", "-addext", "basicConstraints=critical,CA:TRUE"],
                   cwd=CASA, check=True, capture_output=True)
    contexto = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    contexto.load_cert_chain(f"{CASA}/hub.crt", f"{CASA}/hub.key")

    class Hub(http.server.BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def do_CONNECT(self):
            if self.path != "huggingface.co:443":
                return self.send_error(403)
            self.send_response(200)
            self.end_headers()
            self.connection = contexto.wrap_socket(self.connection, server_side=True)
            self.rfile, self.wfile = self.connection.makefile("rb"), self.connection.makefile("wb", 0)
            self.close_connection = False

        def do_GET(self):
            self.rfile.read(int(self.headers.get("Content-Length") or 0))
            partes = urllib.parse.unquote(urllib.parse.urlsplit(self.path).path).strip("/").split("/")
            repo = "/".join(partes[2:4])
            if partes == ["api", "models"]:
                cuerpo = [ficha(r) for r in EN_VENTA]
            elif partes[4:5] in (["tree"], ["paths-info"]):
                cuerpo = [{"type": "file", "path": s["rfilename"], "size": s["size"], "oid": s["blobId"],
                           **({"lfs": {"oid": s["lfs"]["sha256"], "size": s["size"], "pointerSize": 130}} if "lfs" in s else {})}
                          for s in ficha(repo)["siblings"]]
            elif partes[-1] == "config.json":
                cuerpo = ficha("/".join(partes[:2]))["config"]
            else:
                cuerpo = ficha(repo)
            datos = json.dumps(cuerpo).encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(datos)))
            self.end_headers()
            self.wfile.write(datos)

        do_POST = do_HEAD = do_GET

        def log_message(self, *_):
            pass

    servidor = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Hub)
    threading.Thread(target=servidor.serve_forever, daemon=True).start()
    return servidor, f"http://127.0.0.1:{servidor.server_port}"


def sin_claves() -> None:
    """El aislamiento no deja consultar el llavero de la cuenta: queda como el de un Mac sin ninguna clave guardada."""
    with open(os.path.join(BACKEND, "gestor_modelos", "credenciales.py"), "a", encoding="utf-8") as archivo:
        archivo.write('\n\ndef _security(args, *, entrada=None):\n    return subprocess.CompletedProcess(args, 44, "", "")\n')


def poner_motor() -> None:
    """Un motor de MLX instalado: sin ninguno que lo mueva no se recomienda nada."""
    from gestor_modelos import motores
    carpeta = motores.carpeta("omlx")
    binario = os.path.join(carpeta, "1.0.0", motores.registro()["omlx"]["binario"])
    os.makedirs(os.path.dirname(binario))
    with open(binario, "w", encoding="utf-8") as archivo:
        archivo.write("#!/bin/sh\n")
    os.chmod(binario, 0o755)
    os.symlink("1.0.0", os.path.join(carpeta, "actual"))


def vuelta() -> None:
    r = subprocess.run([os.path.join(BACKEND, "bin", "modelos-vigilante")], capture_output=True, text=True, timeout=ESPERA_S)
    assert r.returncode == 0, r.stderr[-800:]


def recomendados() -> list[str]:
    from gestor_modelos import recomendaciones
    return [c["repo"] for c in recomendaciones.leer().get("candidatos") or []]


def esperar(repos: list[str]) -> None:
    limite = time.monotonic() + ESPERA_S
    while recomendados() != repos:
        if time.monotonic() > limite:
            from gestor_modelos import recomendaciones
            r = subprocess.run([os.path.join(BACKEND, "bin", "modelos-recomendar")], capture_output=True, text=True)
            raise AssertionError((recomendados(), repos, recomendaciones.leer().get("descartes"), r.stdout[-300:], r.stderr[-900:]))
        time.sleep(0.5)


def envejecer(horas: float) -> None:
    """Pasan las horas: para la lista y para el último intento."""
    from gestor_modelos import recomendaciones, util
    antes = time.time() - horas * 3600
    os.utime(recomendaciones.SALIDA, (antes, antes))
    util.guardar_json(recomendaciones.INTENTO, {"ts": antes})


def main() -> None:
    sin_claves()
    servidor, proxy = servir()
    os.environ.update(HTTPS_PROXY=proxy, https_proxy=proxy, SSL_CERT_FILE=f"{CASA}/hub.crt",
                      NO_PROXY="127.0.0.1,localhost", no_proxy="127.0.0.1,localhost")
    poner_motor()
    assert recomendados() == []
    vuelta()
    esperar(["org/Primero-4bit"])
    print("  en la primera vuelta con red")

    EN_VENTA[:] = ["org/Segundo-4bit"]
    envejecer(11)
    vuelta()
    time.sleep(3)
    assert recomendados() == ["org/Primero-4bit"], "se ha renovado antes de tiempo"
    envejecer(13)
    vuelta()
    esperar(["org/Segundo-4bit"])
    print("  otra vez a las 12 horas")

    servidor.shutdown()
    servidor.server_close()
    envejecer(13)
    from gestor_modelos import recomendaciones
    antes = recomendaciones.leer()
    vuelta()
    time.sleep(8)
    assert recomendaciones.leer() == antes and antes["fecha"], "sin red se ha perdido la lista"
    print("  sin red se queda la de antes, con su fecha")
    print("recomendados al día")


sys.path[:0] = [BACKEND, os.path.join(BACKEND, "bin")]
main()
