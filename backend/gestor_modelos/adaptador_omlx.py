"""Adaptador del motor oMLX para el gestor (servidor MLX con caché KV en SSD).

oMLX no habla el contrato del gestor: sirve `/v1/*`, su id de modelo es el nombre de la carpeta de pesos (no el
id del catálogo) y no tiene `/health`. Además, por defecto deja su estado en `~/.omlx` (disco interno) y la caché
de prefijos en RAM. Este adaptador:
- arranca `omlx serve` en un puerto INTERNO (puerto + 20000), solo en 127.0.0.1, con base, modelos servidos, caché
  de prefijos en SSD y temporales bajo la raíz `rutas.OMLX_ROOT`, que va CON el runtime (en el disco del Mac
  cuando hay troncal de red; en pruebas, el aislamiento), y HOME dentro de esa raíz;
- publica la caché KV paginada en SSD con `--paged-ssd-cache-dir`, que es el motivo de la unidad: un prefijo ya
  visto se relee del SSD en vez de recalcularse;
- escucha en el puerto del gestor: `/health` responde según `/v1/models`, `/v1/models` devuelve NUESTRO id y el
  resto se reenvía tal cual (streaming incluido);
- con SIGTERM apaga oMLX en el acto (el gestor manda SIGTERM, otro SIGTERM y SIGKILL a los ~8 s): nunca queda un
  `omlx serve` huérfano con el modelo en memoria. Al arrancar retira un huérfano del mismo binario que conservara
  el puerto interno.
Uso: python3 adaptador_omlx.py --puerto P --binario B --id ID --modelo RUTA_PESOS [--contexto N]
     [--cache-max 50GB] [--hot-cache 8GB] [--guardia-gb N] [--sandbox DIR]
"""
from __future__ import annotations

import http.client
import json
import os
import re
import shlex
import signal
import subprocess
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

_LIB = os.path.dirname(os.path.dirname(os.path.realpath(__file__)))
if _LIB not in sys.path:
    sys.path.insert(0, _LIB)
from gestor_modelos import atado, bibliotecas, rutas  # noqa: E402
from gestor_modelos.acceso_local import SoloEsteMac  # noqa: E402
from gestor_modelos.tabla_procesos import ruta_lsof, salida_ps, salida_ps_pid  # noqa: E402

HOST_LOCAL = "127.0.0.1"
DESPLAZAMIENTO = 20000
MAXIMO_GIB = 1024
TAMANO = re.compile(r"\d{1,5}(?:GB|MB|GiB|MiB)\Z")      # unidad-literal: --paged-ssd-cache-max-size
IDENT = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]{0,127}\Z")


def _args(argv: list[str]) -> dict:
    # El tope de la caché KV paginada es 20 GB por defecto y configurable (`rutas.OMLX_CACHE_MAX`): es estado
    # del runtime en el disco interno y no debe crecer sin control.
    a = {"contexto": "8192", "cache_max": rutas.OMLX_CACHE_MAX, "hot_cache": "8GB"}
    for i in range(0, len(argv) - 1, 2):
        if argv[i].startswith("--"):
            a[argv[i][2:].replace("-", "_")] = argv[i + 1]
    for clave in ("puerto", "binario", "id", "modelo"):
        if not a.get(clave):
            raise SystemExit(f"falta --{clave.replace('_', '-')}")
    return a


def _dentro_de(ruta: str, raiz: str) -> bool:
    try:
        return os.path.commonpath((os.path.realpath(ruta), os.path.realpath(raiz))) == os.path.realpath(raiz)
    except ValueError:
        return False


def _exigir_destino(destino: str, que: str) -> None:
    """Falla si el destino real del runtime no está disponible; nunca cae a `~`.

    El estado de oMLX va con su runtime: si el runtime está en el disco del Mac, no hace falta el volumen de
    datos. Solo si vive dentro de él se exige montado. La decisión es la única del producto
    (`motores.destino_instalable`).
    """
    from gestor_modelos import motores

    if motores.destino_instalable(destino):
        return
    raise SystemExit(f"el destino de {que} no está disponible ({destino}): ni el volumen de datos ni su disco "
                     f"están listos; no se arranca con su estado bajo ~")


def _sandbox_seguro(sandbox: str) -> str:
    """Limita sandboxes temporales a la raíz de datos o al aislamiento de esta prueba."""
    base = os.path.realpath(os.path.abspath(os.path.expanduser(sandbox)))
    permitidas = [rutas.NVME, rutas.NVME_PRUEBAS]
    if rutas.PRUEBA:
        permitidas.append(rutas.PRUEBA)
    if not any(_dentro_de(base, raiz) for raiz in permitidas):
        raise ValueError("el sandbox de oMLX debe estar bajo la raíz de datos o el aislamiento de esta prueba")
    return base


def _modelo_seguro(modelo: str, sandbox: str | None) -> str:
    """Los pesos se LEEN; solo se admiten dentro de la raíz de modelos real o del sandbox de la prueba."""
    real = os.path.realpath(os.path.expanduser(modelo))
    raices = [*bibliotecas.raices(), rutas.NVME_PRUEBAS]
    if sandbox:
        raices.append(_sandbox_seguro(sandbox))
    if rutas.PRUEBA:
        raices.append(rutas.PRUEBA)
    if not any(_dentro_de(real, raiz) for raiz in raices):
        raise ValueError("los pesos de oMLX deben estar bajo la raíz de modelos o el sandbox")
    return real


def entorno_omlx(sandbox: str | None = None) -> dict[str, str]:
    """Entorno sin secretos del servidor; HOME, temporales y cachés de HF quedan dentro de la raíz."""
    base = _sandbox_seguro(sandbox) if sandbox else rutas.OMLX_ROOT
    return {
        "PATH": "/usr/bin:/bin", "HOME": os.path.join(base, "home"),
        "TMPDIR": os.path.join(base, "tmp"), "HF_HOME": os.path.join(base, "hf"),
        "HF_HUB_CACHE": os.path.join(base, "hf", "hub"), "HF_HUB_OFFLINE": "1",
        "PYTHONDONTWRITEBYTECODE": "1", "LANG": "C.UTF-8",
    }


def comando_omlx(binario: str, interno: int, *, base: str, modelos: str, cache: str, cache_max: str,
                 hot_cache: str, guardia_gb: int | None = None, maximo_peticiones: int = 2) -> list[str]:
    """La orden de `omlx serve`: solo loopback, caché KV en SSD y guardia de memoria de oMLX."""
    if not TAMANO.fullmatch(cache_max) or not TAMANO.fullmatch(hot_cache):
        raise ValueError("los topes de caché deben ser tamaños como 50GB u 8GB")
    orden = [binario, "serve", "--base-path", base, "--model-dir", modelos,
             "--host", HOST_LOCAL, "--port", str(interno), "--headless",
             "--paged-ssd-cache-dir", cache, "--paged-ssd-cache-max-size", cache_max,
             "--hot-cache-max-size", hot_cache, "--max-concurrent-requests", str(maximo_peticiones)]
    if guardia_gb:
        orden += ["--memory-guard-gb", str(guardia_gb)]
    return orden


def _retirar_huerfano(puerto: int, binario: str) -> None:
    """Solo retira un servidor del mismo binario que conservó el puerto interno tras morir su adaptador."""
    ejecutable = os.path.realpath(binario)
    for pid in salida_ps([ruta_lsof(), "-nP", f"-iTCP:{puerto}", "-sTCP:LISTEN", "-t"]).split():
        cmd = salida_ps_pid(pid, ejecutable="/bin/ps", exacta=True)
        try:
            argv = shlex.split(cmd)
        except ValueError:
            continue
        if len(argv) >= 2 and os.path.realpath(argv[0]) == ejecutable and argv[1] == "serve":
            os.kill(int(pid), signal.SIGTERM)
            time.sleep(2)


def _publicar_modelo(raiz_modelos: str, ident: str, modelo: str) -> str:
    """oMLX sirve cada subcarpeta de `--model-dir` con su nombre: `<raiz>/<id>/<id>` → pesos."""
    if not IDENT.fullmatch(ident):
        raise ValueError("el id del modelo no es un nombre seguro")
    carpeta = os.path.join(raiz_modelos, ident)
    os.makedirs(carpeta, mode=0o700, exist_ok=True)
    enlace = os.path.join(carpeta, ident)
    if os.path.realpath(enlace) != modelo:
        if os.path.islink(enlace):
            os.unlink(enlace)
        elif os.path.lexists(enlace):
            raise ValueError("hay algo que no es un enlace en el hueco del modelo")
        os.symlink(modelo, enlace)
    return carpeta


def main(argv: list[str]) -> int:
    a = _args(argv)
    puerto = int(a["puerto"])
    interno = puerto + DESPLAZAMIENTO
    if not 1 <= puerto <= 65535 or interno > 65535:
        raise SystemExit("puerto del adaptador fuera de rango")
    contexto = int(a["contexto"])
    if not 1 <= contexto <= 4_194_304:
        raise SystemExit("contexto de oMLX no válido")
    binario = os.path.realpath(a["binario"])
    if not os.path.isfile(binario) or rutas.permiso_ruta(binario, os.X_OK, archivo=True) != rutas.SI:
        raise SystemExit("el binario de oMLX no es ejecutable")
    sandbox = a.get("sandbox")
    if sandbox:
        _sandbox_seguro(sandbox)
    else:
        _exigir_destino(rutas.OMLX_ROOT, "oMLX")
    entorno = entorno_omlx(sandbox)
    raiz = os.path.dirname(entorno["HOME"])
    for d in ("home", "tmp", "hf", "base"):
        os.makedirs(os.path.join(raiz, d), mode=0o700, exist_ok=True)
    os.chmod(entorno["HOME"], 0o700)
    modelo = _modelo_seguro(a["modelo"], sandbox)
    raiz_servir = os.path.join(raiz, "servir")
    raiz_cache = os.path.join(raiz, "ssd-cache")
    os.makedirs(raiz_servir, mode=0o700, exist_ok=True)
    os.makedirs(raiz_cache, mode=0o700, exist_ok=True)
    modelos = _publicar_modelo(raiz_servir, a["id"], modelo)
    cache = os.path.join(raiz_cache, a["id"])
    os.makedirs(cache, mode=0o700, exist_ok=True)
    guardia = int(a["guardia_gb"]) if a.get("guardia_gb") else None
    _retirar_huerfano(interno, binario)
    orden = comando_omlx(binario, interno, base=os.path.join(raiz, "base", a["id"]), modelos=modelos, cache=cache,
                         cache_max=a["cache_max"], hot_cache=a["hot_cache"], guardia_gb=guardia)
    hijo = subprocess.Popen(orden, env=entorno, stdout=sys.stdout, stderr=sys.stderr, stdin=subprocess.DEVNULL,
                            start_new_session=True)
    atado.atar(hijo)
    ident = a["id"]

    def salir(*_):
        if hijo.poll() is None:
            try:
                os.killpg(os.getpgid(hijo.pid), signal.SIGTERM)
            except OSError:
                hijo.terminate()
            try:
                hijo.wait(timeout=5)
            except subprocess.TimeoutExpired:
                try:
                    os.killpg(os.getpgid(hijo.pid), signal.SIGKILL)
                except OSError:
                    hijo.kill()
        os._exit(0)

    signal.signal(signal.SIGTERM, salir)
    signal.signal(signal.SIGINT, salir)

    def vigilar_hijo():
        hijo.wait()
        print(f"omlx serve salió con {hijo.returncode}", file=sys.stderr, flush=True)
        os._exit(1)

    threading.Thread(target=vigilar_hijo, daemon=True).start()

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

        def _modelos_vivos(self) -> bool:
            try:
                c = http.client.HTTPConnection(HOST_LOCAL, interno, timeout=3)
                c.request("GET", "/v1/models")
                r = c.getresponse()
                r.read()
                return r.status == 200
            except OSError:
                return False

        def _reenviar(self, metodo: str) -> None:
            ruta = self.path.split("?")[0].rstrip("/")
            if metodo == "GET" and ruta == "/health":
                ok = self._modelos_vivos()
                return self._json({"status": "ok" if ok else "cargando", "modelo": ident, "motor": "omlx"},
                                  200 if ok else 503)
            if metodo == "GET" and ruta in ("/v1/models", "/models"):
                return self._json({"object": "list", "data": [{"id": ident, "object": "model", "owned_by": "omlx"}]})
            n = int(self.headers.get("Content-Length") or 0)
            cuerpo = self.rfile.read(n) if n else b""
            cabeceras = {k: v for k, v in self.headers.items()
                         if k.lower() not in ("host", "content-length", "connection", "transfer-encoding")}
            cabeceras["Content-Length"] = str(len(cuerpo))
            try:
                c = http.client.HTTPConnection(HOST_LOCAL, interno, timeout=3600)
                c.request(metodo, self.path, body=cuerpo, headers=cabeceras)
                r = c.getresponse()
            except OSError as e:
                return self._json({"error": {"message": f"oMLX no responde: {e}"}}, 502)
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
                pass   # el cliente se fue: al cerrar la conexión con oMLX, cancela la petición
            finally:
                c.close()

        def do_GET(self):
            self._reenviar("GET")

        def do_POST(self):
            self._reenviar("POST")

        def do_HEAD(self):
            self._reenviar("HEAD")

    ThreadingHTTPServer.daemon_threads = True
    ThreadingHTTPServer.allow_reuse_address = True
    ThreadingHTTPServer((HOST_LOCAL, puerto), Manejador).serve_forever()
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
