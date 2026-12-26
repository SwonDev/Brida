"""Atomic Engine se instala desde sus versiones estables, arranca con su propio servidor y respeta la compilación
anterior de quien ya la usa. Todo en el sandbox de la suite: el programa, su servidor y GitHub son de mentira."""
from __future__ import annotations

import copy
import hashlib
import importlib.machinery
import importlib.util
import io
import json
import os
import shutil
import signal
import socket
import subprocess
import sys
import tarfile
import time
import unittest
import urllib.request
from pathlib import Path
from unittest import mock

from gestor_modelos import comparativa_motores, estado_sistema, humo_motores, lanzador_atomic, motores, rutas, util
from gestor_modelos.pruebas import _parches_motores as parches_motores

LIB = Path(motores.__file__).resolve().parents[1]
REAL = json.loads(Path(motores.__file__).with_name("motores.json").read_text(encoding="utf-8"))["atomic"]
COMMIT = "f264bca2db8f8815c7d4b79930e26cc713561256"
ASSET = "atomic-engine-0.1.66-macos-arm64-metal.tar.gz"   # el mismo nombre en todas sus revisiones
PROGRAMA = """#!/bin/sh
case "$*" in
  *--help*) echo "usage: strata-poly --model FILE --serve" ;;
  *) echo "missing key inkling2_loop.block_count" >&2; exit 1 ;;
esac
"""
TOKENIZADOR = """import os, pathlib, sys
assert "HF_TOKEN" not in os.environ
destino = pathlib.Path(sys.argv[sys.argv.index("--out") + 1]) / "tokenizer"
destino.mkdir(parents=True)
"""
SERVIDOR = """import argparse, http.server, json, os
p = argparse.ArgumentParser()
for o in ("--engine", "--config", "--host"):
    p.add_argument(o)
p.add_argument("--port", type=int)
for o in ("--offline", "--no-api-key"):
    p.add_argument(o, action="store_true")
a = p.parse_args()
class Salud(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200)
        self.end_headers()
        self.wfile.write(json.dumps({"config": json.load(open(a.config)), "entorno": dict(os.environ)}).encode())
    def log_message(self, *_):
        pass
http.server.HTTPServer((a.host, a.port), Salud).serve_forever()
"""


def paquete(build_id: str | None = f"{COMMIT}+metal", marca: str = "") -> bytes:
    archivos = {"strata-poly": PROGRAMA + marca, "BUILD.json": '{"vision": "off"}'}
    if build_id is not None:
        archivos["engine-component.json"] = json.dumps({"build_id": build_id})
    salida = io.BytesIO()
    with tarfile.open(fileobj=salida, mode="w:gz") as t:
        for nombre, texto in archivos.items():
            ficha = tarfile.TarInfo(nombre)
            ficha.size, ficha.mode = len(texto.encode()), 0o755
            t.addfile(ficha, io.BytesIO(texto.encode()))
    return salida.getvalue()


class Base(unittest.TestCase):
    def setUp(self):
        if not rutas.aislado():
            raise AssertionError("prueba sin GESTOR_PRUEBA")
        self.registro = {"atomic": copy.deepcopy(REAL)}
        self.publicado: dict[str, bytes] = {}
        self.anunciado: dict[str, str] = {}
        self.clonado = COMMIT
        self.excluidos: list[str] = []
        for objeto, nombre, valor in (
                (motores, "registro", lambda: self.registro), (motores, "_versiones_en_uso", lambda base: set()),
                (motores, "_exigir_firma", lambda *a: None), (motores, "_uv", lambda: "/uv"),
                (motores, "_correr", self.correr), (motores, "_get_json", self.github),
                (motores.avisos_seguridad, "comprobar_lock", lambda *a, **k: (True, None, [])),
                (motores.avisos_seguridad, "sustituir", lambda *a: (None, [], [])),
                (urllib.request, "urlopen", self.descargar)):
            self.parchear(objeto, nombre, valor)
        for archivo in (motores.INSTALADOS, motores.MALOS, motores.MARCADOR_VETOS):
            if os.path.exists(archivo):
                os.unlink(archivo)
        entorno = mock.patch.dict(os.environ, {"HF_TOKEN": "secreto"})
        entorno.start()
        self.addCleanup(entorno.stop)
        self.base = motores.carpeta("atomic")
        self.legado = os.path.expanduser("~/AI/runtimes/atomic")
        for ruta in (self.base, self.legado):
            shutil.rmtree(ruta, ignore_errors=True)
            self.addCleanup(shutil.rmtree, ruta, True)

    def parchear(self, objeto, nombre, valor):
        p = parches_motores.parchear(objeto, nombre, valor)
        p.start()
        self.addCleanup(p.stop)

    def publicar(self, revision: str, datos: bytes | None = None, digest: str | None = None):
        self.publicado[revision] = datos if datos is not None else paquete(marca=f"# {revision}\n")
        self.anunciado[revision] = digest or hashlib.sha256(self.publicado[revision]).hexdigest()

    def github(self, _url):
        return [{"tag_name": f"atomic-v0.1.66-{r}", "assets": [
            {"name": ASSET, "size": len(datos), "digest": f"sha256:{self.anunciado[r]}",
             "browser_download_url": f"https://github.com/x/releases/download/atomic-v0.1.66-{r}/{ASSET}"}]}
            for r, datos in self.publicado.items()]

    def descargar(self, peticion, timeout=0):
        return io.BytesIO(self.publicado[peticion.full_url.split("/")[-2].rsplit("-", 1)[1]])

    def correr(self, orden, cwd=None, timeout=0):
        """Lo que escribirían git y uv."""
        if "clone" in orden:
            self.etiqueta, codigo = orden[orden.index("--branch") + 1], Path(orden[-1])
            for nombre, texto in (("terminal/serve/server.py", SERVIDOR), ("terminal/requirements.txt", "pillow\n"),
                                  ("terminal/tools/strata_tokenizer.py", TOKENIZADOR), ("LICENSE", "MIT"),
                                  ("engine/motor.cc", "x")):
                (codigo / nombre).parent.mkdir(parents=True, exist_ok=True)
                (codigo / nombre).write_text(texto, encoding="utf-8")
        elif orden[-2:] == ["rev-parse", "HEAD"]:
            return self.clonado + "\n"
        elif "compile" in orden:
            self.excluidos = Path(orden[orden.index("--excludes") + 1]).read_text(encoding="utf-8").split()
            Path(orden[orden.index("-o") + 1]).write_text(
                "jinja2==3.1.6 \\\n    --hash=sha256:" + "7" * 64 + "\n", encoding="utf-8")
        elif "venv" in orden:
            python = Path(orden[-1]) / "bin" / "python"
            python.parent.mkdir(parents=True)
            python.symlink_to(sys.executable)
        return ""

    def instalar(self, **opciones):
        return motores.instalar("atomic", lambda b: humo_motores._atomic(b, os.path.dirname(b)), **opciones)

    def activa(self) -> str | None:
        enlace = os.path.join(self.base, "actual")
        return os.readlink(enlace) if os.path.islink(enlace) else None

    def compilacion_anterior(self) -> str:
        carpeta = Path(self.legado) / "rama-e110381"
        carpeta.mkdir(parents=True)
        (carpeta / "llama-server").write_text("#!/bin/sh\n", encoding="utf-8")
        (carpeta / "llama-server").chmod(0o755)
        (Path(self.legado) / "actual").symlink_to("rama-e110381")
        return f"{self.legado}/actual/llama-server"


class TestInstalacion(Base):
    def test_instala_la_ultima_revision_con_el_servidor_de_su_mismo_commit(self):
        for revision in ("r9", "r12", "r10"):
            self.publicar(revision)
        self.assertEqual(self.instalar()["version"], "0.1.66-r12")
        carpeta = os.path.join(self.base, "0.1.66-r12")
        self.assertEqual(self.activa(), "0.1.66-r12")
        self.assertEqual(sorted(os.listdir(os.path.join(carpeta, "servidor"))), ["LICENSE", "terminal"])
        self.assertEqual(self.etiqueta, "atomic-v0.1.66-r12")
        self.assertEqual(self.excluidos, ["pillow"])
        self.assertEqual(util.leer_json(motores.INSTALADOS, {})["atomic"]["commit"], COMMIT)
        self.assertEqual(motores.binario_activo("atomic"), os.path.join(self.base, "actual", "strata-poly"))

    def test_una_descarga_con_otra_suma_no_se_instala(self):
        self.publicar("r12", digest="0" * 64)
        with self.assertRaisesRegex(motores.SinMotor, "la huella no es la publicada"):
            self.instalar()
        self.assertIsNone(self.activa())

    def test_sin_el_commit_del_programa_no_se_trae_ningun_servidor(self):
        for build_id in (None, "", "main+metal", COMMIT[:12]):
            with self.subTest(build_id=build_id):
                self.publicar("r12", paquete(build_id))
                with self.assertRaisesRegex(motores.SinMotor, "de qué commit sale"):
                    self.instalar()
        self.publicar("r12")
        self.clonado = "d" * 40
        with self.assertRaisesRegex(motores.SinMotor, "no es el de la etiqueta"):
            self.instalar()
        self.assertIsNone(self.activa())

    def test_actualiza_entre_revisiones_conserva_la_anterior_y_vuelve_a_ella(self):
        self.registro["atomic"]["origen"]["ultima_verificada"] = "0.1.66-r11"
        self.publicar("r11")
        self.instalar()
        self.publicar("r12")
        nueva = motores.ultima_version("atomic")
        self.assertEqual(nueva["version"], "0.1.66-r12")
        with self.assertRaises(motores.SinMotor):   # la nueva no supera su prueba
            motores.instalar("atomic", lambda _b: ("fallo", "no arranca"), nueva)
        self.assertEqual(self.activa(), "0.1.66-r11")
        self.instalar(version=nueva)
        self.assertEqual(self.activa(), "0.1.66-r12")
        self.publicado.clear()   # deshacer no descarga nada
        self.instalar(version={**nueva, "version": "0.1.66-r11"})
        self.assertEqual(self.activa(), "0.1.66-r11")

    def test_un_programa_que_no_conoce_la_arquitectura_no_pasa(self):
        ajeno = PROGRAMA.replace("missing key inkling2_loop.block_count", "unknown architecture")
        with mock.patch.dict(globals(), {"PROGRAMA": ajeno}):
            self.publicar("r12")
        with self.assertRaisesRegex(motores.SinMotor, "no reconoce inkling2_loop"):
            self.instalar()

    def test_el_aviso_de_una_dependencia_del_servidor_frena_la_actualizacion(self):
        self.registro["atomic"]["origen"]["ultima_verificada"] = "0.1.66-r11"
        self.publicar("r11")
        self.instalar()
        self.publicar("r12")
        with mock.patch.object(motores.avisos_seguridad, "comprobar_lock",
                               lambda lock, actualizar=False, instalado="": (not actualizar, "aviso nuevo", [])), \
                self.assertRaisesRegex(motores.SinMotor, "aviso nuevo"):
            self.instalar()
        self.assertEqual(self.activa(), "0.1.66-r11")


class TestCompilacionAnterior(Base):
    def test_quien_la_usa_la_conserva_y_su_ficha_lo_dice(self):
        viejo = self.compilacion_anterior()
        self.assertEqual(motores.binario_activo("atomic"), viejo)
        self.publicar("r12")
        self.instalar()
        self.assertTrue(os.path.isfile(viejo))
        catalogo = {"a": {"nombre": "Inkling 2 Loop", "motor": "atomic", "binario": viejo},
                    "b": {"motor": "omlx", "motores": {"atomic": {"binario": viejo}}},
                    "c": {"motor": "atomic", "binario": f"{self.base}/actual/strata-poly"},
                    "d": {"motor": "llamacpp", "binario": "/otro/llama-server"}}
        self.assertEqual(estado_sistema._modelos_en_version_anterior("atomic", REAL, catalogo), ["Inkling 2 Loop", "b"])
        self.assertEqual(estado_sistema._modelos_en_version_anterior("llamacpp", {}, catalogo), [])

    def test_ningun_automatismo_lo_elige_sin_medidas(self):
        spec = {"motor": "llamacpp", "motores": {m: {"ruta": "/p.gguf"} for m in ("llamacpp", "atomic")}}
        self.registro["llamacpp"] = {}
        self.assertEqual(comparativa_motores.motores_candidatos(spec), ["llamacpp"])
        self.assertNotIn("gguf", REAL["formatos"])


class TestArranque(Base):
    def setUp(self):
        super().setUp()
        self.publicar("r12")
        self.instalar()
        self.pesos = os.path.join(os.environ["GESTOR_PRUEBA"], "modelo.gguf")
        Path(self.pesos).write_bytes(b"GGUF")
        cargador = importlib.machinery.SourceFileLoader("mcode_servidor_atomic", str(LIB / "bin" / "mcode-servidor"))
        self.servidor = importlib.util.module_from_spec(importlib.util.spec_from_loader(cargador.name, cargador))
        cargador.exec_module(self.servidor)
        fabrica = next(c for c in vars(self.servidor).values()
                       if isinstance(c, type) and hasattr(c, "comando_backend"))
        self.gestor = object.__new__(fabrica)
        self.gestor.catalogo = {}

    def test_el_binario_del_modelo_decide_entre_la_estable_y_su_compilacion(self):
        spec = {"motor": "atomic", "pesos": self.pesos, "contexto": 4096}
        orden = self.gestor.comando_backend("loop", spec, 28300)
        self.assertEqual(orden[0], rutas.PYTHON_CONTROL)
        self.assertIn(os.path.join(os.path.realpath(self.base), "0.1.66-r12", "strata-poly"), orden)
        self.assertNotIn("HF_TOKEN", self.servidor.entorno_backend(spec))
        viejo = self.compilacion_anterior()
        orden = self.gestor.comando_backend("loop", {**spec, "binario": viejo}, 28300)
        self.assertEqual(orden[0], viejo)
        self.assertIn("--host", orden)

    def test_no_arranca_nada_de_fuera_ni_con_datos_raros(self):
        ajeno = os.path.join(os.environ["GESTOR_PRUEBA"], "strata-poly")
        for error, spec, ident, puerto in (
                (RuntimeError, {"ruta": self.pesos, "binario": ajeno}, "loop", 28300),
                (RuntimeError, {"ruta": "/no/existe.gguf"}, "loop", 28300),
                (ValueError, {"ruta": self.pesos}, "--host", 28300), (ValueError, {"ruta": self.pesos}, "loop", 80)):
            with self.subTest(spec=spec, ident=ident, puerto=puerto), self.assertRaises(error):
                lanzador_atomic.comando(spec, ident, puerto)

    def test_arranca_en_loopback_y_no_guarda_las_conversaciones(self):
        with socket.socket() as s:
            s.bind(("127.0.0.1", 0))
            puerto = s.getsockname()[1]
        spec = {"motor": "atomic", "ruta": self.pesos}
        proceso = subprocess.Popen(lanzador_atomic.comando(spec, "loop", puerto), stdin=subprocess.DEVNULL,
                                   env=lanzador_atomic.entorno_servidor(), stdout=subprocess.DEVNULL,
                                   start_new_session=True)
        self.addCleanup(proceso.wait, 10)
        self.addCleanup(os.killpg, proceso.pid, signal.SIGTERM)
        mock.patch.stopall()
        limite, respuesta = time.monotonic() + 30, None
        while respuesta is None and time.monotonic() < limite and proceso.poll() is None:
            try:
                with urllib.request.urlopen(f"http://127.0.0.1:{puerto}/health", timeout=2) as r:
                    respuesta = json.load(r)
            except OSError:
                time.sleep(0.1)
        self.assertIsNotNone(respuesta, "el servidor no llegó a responder")
        self.assertEqual(respuesta["config"]["log"], "")
        self.assertEqual(respuesta["config"]["model_name"], "loop")
        self.assertTrue(respuesta["entorno"]["HOME"].startswith(self.base))


if __name__ == "__main__":
    unittest.main()
