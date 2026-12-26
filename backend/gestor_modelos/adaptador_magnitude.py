"""Adaptador del motor Magnitude para el gestor. Va en segundo plano, como Strata u oMLX, sin abrir su interfaz.

Magnitude es un servicio con su propio puerto (127.0.0.1:10100), sus rutas (`/inference/v1/...`) y su orden de carga
(`magnitude models load <id>`). El gestor espera de cualquier motor `GET /health` y `/v1/*` en SU puerto. Este
adaptador:
- arranca `magnitude-aislado serve` (HOME, cachés y datos en la biblioteca; sin autoactualización; solo loopback) en su
  propio grupo de procesos, espera a que esté «Ready» y carga el modelo del catálogo (`--modelo-magnitude`). Los pesos
  los descargó el gestor por `plan ejecutar` a la caché de HF de la biblioteca: Magnitude los descubre ahí
  (`HF_HUB_CACHE`) y solo lee sus cabeceras; nunca usa su propio descargador;
- escucha en el puerto del gestor: `/health` → 200 solo con el modelo cargado; `/v1/models` → nuestro id; `/v1/*` se
  reenvía a `/inference/v1/*` (streaming incluido), cambiando solo el campo `model` por el id de Magnitude;
- con SIGTERM apaga Magnitude entero (su grupo de procesos: serve, service y el motor): nunca queda un Magnitude
  huérfano con el modelo en memoria. Al arrancar, retira uno que siga escuchando en :10100.
Uso: python3 adaptador_magnitude.py --puerto P --modelo-magnitude ID_MAGNITUDE --id ID [--binario B]
"""
from __future__ import annotations

import http.client
import json
import os
import signal
import subprocess
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

_LIB = os.path.dirname(os.path.dirname(os.path.realpath(__file__)))
if _LIB not in sys.path:
    sys.path.insert(0, _LIB)
from gestor_modelos import atado, rutas  # noqa: E402
from gestor_modelos.acceso_local import SoloEsteMac  # noqa: E402
from gestor_modelos.tabla_procesos import ruta_lsof, salida_ps, salida_ps_pid  # noqa: E402

PUERTO_MAGNITUDE = 10100
BINARIO = rutas.orden_propia("magnitude-aislado")
ESPERA_LISTO_S = 300
ESPERA_CARGA_S = 1800


def _args(argv: list[str]) -> dict:
    a = {"binario": BINARIO}
    for i in range(0, len(argv) - 1, 2):
        if argv[i].startswith("--"):
            a[argv[i][2:].replace("-", "_")] = argv[i + 1]
    for clave in ("puerto", "modelo_magnitude", "id"):
        if not a.get(clave):
            raise SystemExit(f"falta --{clave.replace('_', '-')}")
    return a


def _get(ruta: str, timeout: float = 3) -> tuple[int, dict]:
    c = http.client.HTTPConnection("127.0.0.1", PUERTO_MAGNITUDE, timeout=timeout)
    try:
        c.request("GET", ruta)
        r = c.getresponse()
        cuerpo = r.read()
        try:
            return r.status, json.loads(cuerpo or b"{}")
        except ValueError:
            return r.status, {}
    finally:
        c.close()


def _retirar_huerfano() -> None:
    """Un Magnitude que siga en :10100 (de un adaptador muerto por SIGKILL) se cierra, con todo su grupo."""
    for pid in salida_ps([ruta_lsof(), "-nP", f"-iTCP:{PUERTO_MAGNITUDE}", "-sTCP:LISTEN", "-t"]).split():
        cmd = salida_ps_pid(pid, exacta=True)
        if "runtimes/magnitude" in cmd:
            try:
                os.killpg(os.getpgid(int(pid)), signal.SIGTERM)
            except OSError:
                os.kill(int(pid), signal.SIGTERM)
            time.sleep(3)


def _listo() -> bool:
    try:
        codigo, d = _get("/health")
    except OSError:
        return False
    return codigo == 200 and ((d.get("state") or {}).get("_tag") == "Ready")


def _servido(modelo: str) -> str | None:
    """El id con que Magnitude sirve el modelo pedido, o None si aún no lo sirve.

    Es el pedido o, si Magnitude lo resolvió a otro, el único que sirve: un `hf:` de los archivos de un modelo de su
    catálogo se atribuye a ese modelo (`<modelo>:<variante>`, p. ej. `qwen3.8-flash-next:gguf:q2`) y el `hf:` queda
    como alias. Este Magnitude es del adaptador y solo carga un modelo."""
    try:
        codigo, d = _get("/inference/v1/models")
    except OSError:
        return None
    if codigo != 200:
        return None
    ids = [m["id"] for m in d.get("data") or [] if isinstance(m, dict) and isinstance(m.get("id"), str)]
    if modelo in ids:
        return modelo
    return ids[0] if len(ids) == 1 else None


def main(argv: list[str]) -> int:
    a = _args(argv)
    puerto, ident, modelo = int(a["puerto"]), a["id"], a["modelo_magnitude"]
    _retirar_huerfano()
    hijo = subprocess.Popen([a["binario"], "serve"], stdout=sys.stdout, stderr=sys.stderr, stdin=subprocess.DEVNULL,
                            start_new_session=True)
    atado.atar(hijo)
    estado = {"cargado": False, "error": None, "servido": modelo}

    def salir(*_):
        try:
            os.killpg(hijo.pid, signal.SIGTERM)
            hijo.wait(timeout=10)
        except (OSError, subprocess.TimeoutExpired):
            try:
                os.killpg(hijo.pid, signal.SIGKILL)
            except OSError:
                pass
        os._exit(0)

    signal.signal(signal.SIGTERM, salir)
    signal.signal(signal.SIGINT, salir)

    def vigilar_hijo():
        hijo.wait()
        print(f"magnitude serve salió con {hijo.returncode}", file=sys.stderr, flush=True)
        os._exit(1)

    def cargar():
        fin = time.time() + ESPERA_LISTO_S
        while not _listo():
            if time.time() > fin:
                estado["error"] = "Magnitude no quedó listo"
                return
            time.sleep(1)
        r = subprocess.run([a["binario"], "models", "load", modelo], capture_output=True, text=True,
                           timeout=ESPERA_CARGA_S, start_new_session=True)
        print(f"models load {modelo}: código {r.returncode} {(r.stdout or r.stderr).strip()[-300:]}", file=sys.stderr,
              flush=True)
        if r.returncode != 0:   # p. ej. «No kernels for the qwen2 architecture»: se informa ya, no se espera
            estado["error"] = ("Magnitude no puede cargar el modelo: "
                               + ((r.stdout or r.stderr).strip().splitlines() or ["error desconocido"])[-1][:300])
            return
        fin = time.time() + ESPERA_CARGA_S
        while not (servido := _servido(modelo)):
            if time.time() > fin:
                estado["error"] = "el modelo no quedó cargado"
                return
            time.sleep(2)
        estado["servido"] = servido
        estado["cargado"] = True

    threading.Thread(target=vigilar_hijo, daemon=True).start()
    threading.Thread(target=cargar, daemon=True).start()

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
            if metodo == "GET" and ruta == "/health":
                if estado["cargado"]:
                    return self._json({"status": "ok"})
                return self._json({"status": "error" if estado["error"] else "cargando", "error": estado["error"]}, 503)
            if metodo == "GET" and ruta in ("/v1/models", "/models"):
                return self._json({"object": "list", "data": [{"id": ident, "object": "model", "owned_by": "magnitude"}]})
            if not ruta.startswith("/v1/"):
                return self._json({"error": {"message": f"ruta no permitida: {ruta}"}}, 404)
            n = int(self.headers.get("Content-Length") or 0)
            cuerpo = self.rfile.read(n) if n else b""
            if cuerpo and self.headers.get("Content-Type", "").startswith("application/json"):
                try:
                    d = json.loads(cuerpo)
                    if isinstance(d, dict) and d.get("model") in (ident, None, ""):
                        d["model"] = estado["servido"]
                        cuerpo = json.dumps(d).encode()
                except ValueError:
                    pass
            cabeceras = {k: v for k, v in self.headers.items()
                         if k.lower() not in ("host", "content-length", "connection", "transfer-encoding")}
            cabeceras["Content-Length"] = str(len(cuerpo))
            destino = "/inference" + self.path   # /v1/chat/completions → /inference/v1/chat/completions
            try:
                c = http.client.HTTPConnection("127.0.0.1", PUERTO_MAGNITUDE, timeout=3600)
                c.request(metodo, destino, body=cuerpo, headers=cabeceras)
                r = c.getresponse()
            except OSError as e:
                return self._json({"error": {"message": f"Magnitude no responde: {e}"}}, 502)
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
                pass   # el cliente se fue: al cerrar la conexión, Magnitude cancela la petición
            finally:
                c.close()

        def do_GET(self):
            self._reenviar("GET")

        def do_POST(self):
            self._reenviar("POST")

    ThreadingHTTPServer.daemon_threads = True
    ThreadingHTTPServer.allow_reuse_address = True
    ThreadingHTTPServer(("127.0.0.1", puerto), Manejador).serve_forever()
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
