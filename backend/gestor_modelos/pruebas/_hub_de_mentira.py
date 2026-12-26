"""Un repositorio de Hugging Face de mentira: su API y sus archivos por tramos en 127.0.0.1, y su copia en una caché
local. Se le puede pedir que corte, que niegue el acceso o que sirva otra cosa."""
from __future__ import annotations

import hashlib
import http.server
import json
import os
import re
import threading
import urllib.parse
from unittest import mock

from ._cache_de_mentira import COMMIT, CacheDeMentira

TROZO = 64 * 1024


class HubDeMentira:
    def __init__(self, caso, raiz: str, repo: str, archivos: dict[str, bytes], comun: bool = False):
        from gestor_modelos import credenciales, hf, rangos
        self.repo, self.archivos = repo, dict(archivos)
        self.publicados = {r: hashlib.sha256(d).hexdigest() for r, d in archivos.items()}
        self.servidos: list[tuple[str, int]] = []   # (archivo, primer byte) de cada tramo entregado entero
        self.gated, self.con_licencia, self.tramos_antes_de_cortar = False, True, None
        self.al_servir = lambda archivo: None
        cache = CacheDeMentira(raiz)
        self.carpeta = cache.carpeta(repo)
        self.instantanea = cache.repo(repo, archivos if comun else {}, {} if comun else archivos)
        self._servir()
        caso.addCleanup(self._cerrar)
        abrir, base = hf.abrir, f"http://127.0.0.1:{self.http.server_address[1]}"

        def abrir_local(url, **opciones):
            opciones.pop("solo_hosts_pesos", None)
            return abrir(url.replace("https://huggingface.co", base), **{**opciones, "max_reintentos": 0})

        for parche in (mock.patch.object(hf, "abrir", abrir_local), mock.patch.object(rangos, "TROZO", TROZO),
                       mock.patch.object(hf, "_comprobar_par", lambda *a, **k: None),
                       mock.patch.object(credenciales, "leer", lambda cual: None)):
            parche.start()
            caso.addCleanup(parche.stop)

    def blob(self, ruta: str) -> str:
        return os.path.join(self.carpeta, "blobs", self.publicados[ruta])

    def leer(self, ruta: str) -> bytes:
        with open(self.blob(ruta), "rb") as f:
            return f.read()

    def danar(self, ruta: str, posicion: int = 100) -> bytes:
        """Cambia un byte sin cambiar el tamaño, como haría un disco que lo guardó mal. Devuelve el contenido dañado."""
        os.chmod(self.blob(ruta), 0o644)
        with open(self.blob(ruta), "r+b") as f:
            f.seek(posicion)
            byte = f.read(1)
            f.seek(posicion)
            f.write(bytes([byte[0] ^ 0xFF]))
        return self.leer(ruta)

    def _servir(self) -> None:
        hub = self

        class Manejador(http.server.BaseHTTPRequestHandler):
            def log_message(self, *a):
                pass

            def _responder(self, codigo: int, cuerpo: bytes, **cabeceras) -> None:
                self.send_response(codigo)
                for nombre, valor in cabeceras.items():
                    self.send_header(nombre.replace("_", "-"), valor)
                self.send_header("Content-Length", str(len(cuerpo)))
                self.end_headers()
                self.wfile.write(cuerpo)

            def do_GET(self):
                ruta = urllib.parse.unquote(self.path.split("?", 1)[0])
                if ruta.startswith("/api/models/"):
                    filas = [{"rfilename": r, "size": len(d), "blobId": "b" * 40,
                              "lfs": {"sha256": hub.publicados[r], "size": len(d)}} for r, d in hub.archivos.items()]
                    return self._responder(200, json.dumps(
                        {"id": hub.repo, "sha": COMMIT, "gated": hub.gated, "siblings": filas}).encode())
                if not hub.con_licencia:
                    return self._responder(403, b"{}", X_Error_Code="GatedRepo")
                archivo = ruta.split(f"/resolve/{COMMIT}/", 1)[1]
                datos = hub.archivos[archivo]
                inicio, fin = map(int, re.fullmatch(r"bytes=(\d+)-(\d+)", self.headers["Range"]).groups())
                fin = min(fin, len(datos) - 1)
                if fin > 0 or len(datos) == 1:   # el tanteo de la licencia pide un solo byte
                    if hub.tramos_antes_de_cortar == 0:
                        self.close_connection = True
                        return None
                    if hub.tramos_antes_de_cortar:
                        hub.tramos_antes_de_cortar -= 1
                    hub.servidos.append((archivo, inicio))
                    hub.al_servir(archivo)
                return self._responder(206, datos[inicio:fin + 1],
                                       Content_Range=f"bytes {inicio}-{fin}/{len(datos)}")

        self.http = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Manejador)
        threading.Thread(target=self.http.serve_forever, kwargs={"poll_interval": 0.02}, daemon=True).start()

    def _cerrar(self) -> None:
        self.http.shutdown()
        self.http.server_close()
