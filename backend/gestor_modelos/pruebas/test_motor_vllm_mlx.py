"""vllm-mlx se instala y se actualiza en su propio entorno, arranca hasta su sonda de salud solo en este equipo y
entra entre los motores de un modelo nuevo. PyPI, uv y el propio servidor son de mentira y viven en el sandbox."""
from __future__ import annotations

import copy
import errno
import hashlib
import importlib.machinery
import importlib.util
import io
import json
import os
import shutil
import socket
import subprocess
import sys
import time
import unittest
import urllib.request
from pathlib import Path
from unittest import mock

from gestor_modelos import alta, claves_motor, humo_motores, lanzador_vllm_mlx, motores, prueba_oficio, rutas
from gestor_modelos.pruebas import _parches_motores as parches_motores

LIB = Path(motores.__file__).resolve().parents[1]
REAL = json.loads(Path(motores.__file__).with_name("motores.json").read_text(encoding="utf-8"))["vllm-mlx"]
# El intérprete del entorno: dice la versión instalada y, para servir, carga el `vllm_mlx` de mentira de al lado.
PYTHON = """#!/bin/sh
raiz="$(cd "$(dirname "$0")/.." && pwd -P)"
[ "$1" = -I ] && {{ cat "$raiz/version"; exit 0; }}
PYTHONPATH="$raiz" exec {python} "$@"
"""
SERVIDOR = """import argparse, http.server, json, logging, os, sys
def main():
    p = argparse.ArgumentParser()
    p.add_argument("serve")
    p.add_argument("pesos")
    for o in ("--host", "--served-model-name", "--api-key"):
        p.add_argument(o)
    for o in ("--port", "--timeout", "--max-request-tokens"):
        p.add_argument(o, type=int)
    p.add_argument("--offline", action="store_true")
    a = p.parse_args()
    assert os.path.getsize(a.pesos + "/model.safetensors") and "HF_TOKEN" not in os.environ
    class API(http.server.BaseHTTPRequestHandler):
        def responder(self, datos):
            self.send_response(200 if self.headers["Authorization"] == f"Bearer {a.api_key}" or not a.api_key else 401)
            self.end_headers()
            self.wfile.write(json.dumps(datos).encode())
        def do_GET(self):
            self.responder({"status": SALUD, "model_loaded": True, "escucha": self.server.server_address[0],
                            "entorno": dict(os.environ), "data": [{"id": a.served_model_name}]})
        def do_POST(self):
            cuerpo = self.rfile.read(int(self.headers["Content-Length"])).decode()
            logging.log(NIVEL, cuerpo)
            self.responder({"model": a.served_model_name, "choices": [{"message": {"content": "p9 p4"}}]})
        def log_message(self, *_):
            pass
    http.server.HTTPServer((a.host, a.port), API).serve_forever()
"""


def rueda(version: str) -> bytes:
    return f"rueda {version}".encode()


def huella(version: str) -> str:
    return hashlib.sha256(rueda(version)).hexdigest()


class Base(unittest.TestCase):
    def setUp(self):
        if not rutas.aislado():
            raise AssertionError("prueba sin GESTOR_PRUEBA")
        self.registro = {"vllm-mlx": copy.deepcopy(REAL)}
        self.registro["vllm-mlx"]["origen"]["sha256_rueda"] = huella("0.7.0")
        self.publicadas = ["0.6.0", "0.7.0"]
        self.salud, self.nivel, self.ordenes, self.otra_version = '"healthy"', "logging.INFO", [], None
        for objeto, nombre, valor in (
                (motores, "registro", lambda: self.registro), (motores, "_versiones_en_uso", lambda base: set()),
                (motores, "_uv", lambda: "/uv"), (motores, "_uvx", lambda: "/usr/bin/true"),
                (motores, "_correr", self.correr), (motores, "_get_json", self.pypi),
                (motores.avisos_seguridad, "comprobar_lock", lambda *a, **k: (True, None, [])),
                (motores.avisos_seguridad, "sustituir", lambda *a: (None, [], [])),
                (urllib.request, "urlopen", lambda p, timeout=0: io.BytesIO(rueda(p.full_url.split("/")[-2])))):
            self.parchear(objeto, nombre, valor)
        for archivo in (motores.INSTALADOS, motores.MALOS, motores.MARCADOR_VETOS):
            if os.path.exists(archivo):
                os.unlink(archivo)
        entorno = mock.patch.dict(os.environ, {"HF_TOKEN": "secreto"})
        entorno.start()
        self.addCleanup(entorno.stop)
        self.base = motores.carpeta("vllm-mlx")
        shutil.rmtree(self.base, ignore_errors=True)
        self.addCleanup(shutil.rmtree, self.base, True)
        # Su Python es un doble: lee la muestra quien la tiene (`test_prueba_oficio`).
        oficio = mock.patch.object(prueba_oficio, "_ejecutar", lambda *_a: "lee un tokenizador")
        oficio.start()
        self.addCleanup(oficio.stop)

    def parchear(self, objeto, nombre, valor):
        p = parches_motores.parchear(objeto, nombre, valor)
        p.start()
        self.addCleanup(p.stop)

    def pypi(self, _url):
        def fichas(v):
            nombre = f"vllm_mlx-{v}-py3-none-any.whl"
            return [{"filename": nombre, "packagetype": "bdist_wheel", "yanked": False, "size": len(rueda(v)),
                     "digests": {"sha256": huella(v)}, "upload_time_iso_8601": "2026-12-01T00:00:00Z",
                     "url": f"https://files.pythonhosted.org/packages/{v}/{nombre}"}]
        ultima = self.publicadas[-1]
        return {"info": {"version": ultima}, "urls": fichas(ultima), "releases": {v: fichas(v) for v in self.publicadas}}

    def correr(self, orden, cwd=None, timeout=0):
        """Lo que escribiría uv."""
        self.ordenes.append(orden)
        if "venv" in orden:
            venv = Path(orden[-1])
            (venv / "bin").mkdir(parents=True)
            (venv / "bin" / "python").write_text(PYTHON.format(python=sys.executable), encoding="utf-8")
            (venv / "bin" / "python").chmod(0o755)
            (venv / "vllm_mlx").mkdir()
            (venv / "vllm_mlx" / "cli.py").write_text(
                SERVIDOR.replace("SALUD", self.salud).replace("NIVEL", self.nivel), encoding="utf-8")
        elif "compile" in orden:
            version = Path(orden[-1]).read_text(encoding="utf-8").split("==")[1].strip()
            Path(orden[orden.index("-o") + 1]).write_text(
                f"vllm-mlx=={version} \\\n    --hash=sha256:{huella(version)}\n", encoding="utf-8")
        elif "install" in orden:
            lock = Path(orden[-1]).read_text(encoding="utf-8")
            venv = Path(orden[orden.index("--python") + 1]).parents[1]
            version = self.otra_version or lock.split("==")[1].split()[0]
            (venv / "version").write_text(version + "\n", encoding="utf-8")
        return ""

    def instalar(self, **opciones):
        return motores.instalar("vllm-mlx", lambda b: humo_motores.probar("vllm-mlx", b), **opciones)

    def activa(self) -> str | None:
        enlace = os.path.join(self.base, "actual")
        return os.readlink(enlace) if os.path.islink(enlace) else None


class TestInstalacion(Base):
    def test_se_instala_aislado_y_solo_si_arranca_sano_y_responde(self):
        self.assertEqual(self.instalar()["version"], "0.7.0")
        self.assertEqual(self.activa(), "0.7.0")
        entorno = next(o for o in self.ordenes if "venv" in o)
        self.assertEqual(entorno[-3:-1], ["--python", "3.12"])
        self.assertTrue(entorno[-1].startswith(self.base))
        for orden in self.ordenes:
            if "install" in orden:
                self.assertIn("--require-hashes", orden)
                self.assertIn(":all:", orden)

    def test_no_se_activa_si_no_esta_sano_o_copia_las_peticiones(self):
        for salud, nivel, motivo in (('"loading"', "logging.INFO", "no respondió"),
                                     ('"healthy"', "logging.WARNING", "copia las peticiones")):
            with self.subTest(motivo=motivo), mock.patch.object(humo_motores, "ESPERA_ARRANQUE_MLX_S", 2):
                self.salud, self.nivel = salud, nivel
                with self.assertRaisesRegex(motores.SinMotor, motivo):
                    self.instalar()
                self.assertIsNone(self.activa())

    def test_no_se_activa_si_el_entorno_trae_otra_version(self):
        self.otra_version = "0.6.0"
        with self.assertRaisesRegex(motores.SinMotor, "no es la 0.7.0"):
            self.instalar()
        self.assertIsNone(self.activa())

    def test_la_rueda_ha_de_tener_su_huella_y_su_atestacion(self):
        self.registro["vllm-mlx"]["origen"]["sha256_rueda"] = "0" * 64
        with self.assertRaisesRegex(motores.SinMotor, "no coincide"):
            self.instalar()
        self.registro["vllm-mlx"]["origen"]["sha256_rueda"] = huella("0.7.0")
        with parches_motores.parchear(motores, "_uvx", lambda: "/usr/bin/false"), \
                self.assertRaisesRegex(motores.SinMotor, "atestación PEP 740 no se verificó"):
            self.instalar()
        self.assertIsNone(self.activa())
        self.assertRegex(REAL["origen"]["sha256_rueda"], r"\A[0-9a-f]{64}\Z")
        self.assertEqual(REAL["origen"]["attestacion_pep740"]["repositorio"], "https://github.com/waybarrios/vllm-mlx")

    def test_se_actualiza_a_la_ultima_estable_y_puede_volver(self):
        self.instalar()
        self.publicadas += ["0.8.0"]
        nueva = motores.ultima_version("vllm-mlx")
        self.assertEqual(nueva["version"], "0.8.0")
        with mock.patch.object(humo_motores, "ESPERA_ARRANQUE_MLX_S", 2):
            self.salud = '"loading"'
            with self.assertRaises(motores.SinMotor):
                self.instalar(version=nueva)
            self.assertEqual(self.activa(), "0.7.0")
        self.salud = '"healthy"'
        self.instalar(version=nueva)
        self.assertEqual(self.activa(), "0.8.0")
        self.assertTrue(os.path.isdir(os.path.join(self.base, "0.7.0")))


class TestArranque(Base):
    def setUp(self):
        super().setUp()
        self.instalar()
        self.pesos = os.path.join(os.environ["GESTOR_PRUEBA"], "modelo-mlx")
        os.makedirs(self.pesos, exist_ok=True)
        humo_motores._mlx_minimo(self.pesos)
        self.addCleanup(shutil.rmtree, self.pesos, True)
        cargador = importlib.machinery.SourceFileLoader("mcode_servidor_vllm", str(LIB / "bin" / "mcode-servidor"))
        self.servidor = importlib.util.module_from_spec(importlib.util.spec_from_loader(cargador.name, cargador))
        cargador.exec_module(self.servidor)
        fabrica = next(c for c in vars(self.servidor).values()
                       if isinstance(c, type) and hasattr(c, "comando_backend"))
        self.gestor = object.__new__(fabrica)
        self.gestor.catalogo = {}

    def orden(self, **spec):
        return self.gestor.comando_backend("modelo", {"motor": "vllm-mlx", "ruta": self.pesos, **spec}, 12345)

    def test_la_produccion_lo_arranca_sano_solo_en_este_equipo_y_sin_claves(self):
        with socket.socket() as s:
            s.bind(("127.0.0.1", 0))
            puerto = s.getsockname()[1]
        spec = {"motor": "vllm-mlx", "ruta": self.pesos, "entorno": {"HF_TOKEN": "otro"}}
        proceso = subprocess.Popen(self.gestor.comando_backend("modelo", spec, puerto),
                                   env=self.servidor.entorno_backend(spec, "modelo"), stdout=subprocess.DEVNULL)
        self.addCleanup(proceso.wait)
        self.addCleanup(proceso.kill)
        salud = None
        for _ in range(100):
            salud = humo_motores._json(f"http://127.0.0.1:{puerto}/health", timeout=1)
            if salud or proceso.poll() is not None:
                break
            time.sleep(0.1)
        self.assertEqual((salud["status"], salud["escucha"], salud["data"]), ("healthy", "127.0.0.1", [{"id": "modelo"}]))
        self.assertNotIn("HF_TOKEN", salud["entorno"])
        self.assertEqual(salud["entorno"]["HF_HUB_OFFLINE"], "1")
        self.assertTrue(salud["entorno"]["HOME"].startswith(self.base))

    def test_la_orden_no_usa_homebrew_ni_el_script_y_quita_los_topes_de_fabrica(self):
        orden = self.orden(extra_args=["--max-num-seqs", "4"])
        self.assertEqual(orden[0], os.path.join(self.base, "actual", ".venv", "bin", "python"))
        self.assertEqual(orden[1:3], ["-P", "-c"])
        self.assertIn("level=logging.WARNING", orden[3])
        self.assertEqual(orden[4:], ["serve", self.pesos, "--host", "127.0.0.1", "--port", "12345",
                                     "--served-model-name", "modelo", "--offline", "--timeout", "3600",
                                     "--max-request-tokens", "1048576", "--max-num-seqs", "4"])

    def test_el_catalogo_no_cambia_lo_que_fija_brida(self):
        for argumento in ("--host=0.0.0.0", "--hos", "--port", "--served-model-name=x", "--trust-remote-code",
                          "--trust", "--models-config=/x"):
            with self.subTest(argumento=argumento), self.assertRaisesRegex(RuntimeError, "lo fija Brida|ejecutar código"):
                self.orden(extra_args=[argumento])

    def test_sin_pesos_o_con_un_interprete_ajeno_no_arranca(self):
        with self.assertRaisesRegex(RuntimeError, "faltan los pesos"):
            self.orden(ruta="/no/existe")
        with self.assertRaisesRegex(RuntimeError, "vllm-mlx no está en su almacenamiento"):
            self.orden(binario_forzado="/usr/bin/python3")

    def test_un_modelo_nuevo_lo_recibe_entre_sus_motores(self):
        spec = alta.specs_por_motor("modelo", "mlx", self.pesos, {})
        self.assertEqual(spec, {"vllm-mlx": {"motor": "vllm-mlx", "ruta": self.pesos,
                                             "binario": motores.binario("vllm-mlx")}})
        self.assertEqual(lanzador_vllm_mlx.MOTOR, "vllm-mlx")


class TestCarreraDePuerto(Base):
    def _ocupar(self, puerto: int) -> socket.socket:
        """Otro proceso (aquí, la propia prueba) se queda escuchando en el puerto."""
        ocupado = socket.socket()
        try:
            ocupado.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            ocupado.bind(("127.0.0.1", puerto))
            ocupado.listen(8)
        except OSError:
            ocupado.close()
            raise
        self.addCleanup(ocupado.close)
        return ocupado

    def test_si_otro_proceso_toma_el_puerto_al_arrancar_reintenta_y_no_marca_mala_la_version(self):
        original = humo_motores._puerto
        robados = []

        def puerto_robado(excluir=()):
            puerto = original(excluir)
            if puerto is not None and not robados:
                robados.append(puerto)
                self._ocupar(puerto)
            return puerto

        with mock.patch.object(humo_motores, "_puerto", side_effect=puerto_robado), \
                mock.patch.object(humo_motores, "ESPERA_ARRANQUE_MLX_S", 10):
            resultado = self.instalar(marcar_mala=True)
        self.assertEqual(resultado["version"], "0.7.0")
        self.assertEqual(self.activa(), "0.7.0")
        self.assertEqual(len(robados), 1)
        self.assertNotIn("0.7.0", motores.malas("vllm-mlx"))

    def test_la_clave_del_motor_puede_empezar_por_guion(self):
        with mock.patch.object(claves_motor.secrets, "token_urlsafe", return_value="-empieza-por-guion"):
            self.assertEqual(self.instalar()["version"], "0.7.0")
        self.assertEqual(self.activa(), "0.7.0")

    def test_sin_puerto_aplaza_y_no_marca_mala_la_version(self):
        with mock.patch.object(humo_motores, "_puerto", return_value=None):
            with self.assertRaises(motores.Aplazada):
                self.instalar(marcar_mala=True)
        self.assertIsNone(self.activa())
        self.assertNotIn("0.7.0", motores.malas("vllm-mlx"))

    def test_sin_espacio_o_sin_memoria_aplaza_y_no_marca_mala_la_version(self):
        errores = (
            OSError(errno.ENOSPC, "No space left on device"),
            OSError(errno.ENOMEM, "Cannot allocate memory"),
            MemoryError(),
        )
        for error in errores:
            with self.subTest(error=type(error).__name__), \
                    mock.patch.object(humo_motores, "_mlx_minimo", side_effect=error):
                with self.assertRaises(motores.Aplazada):
                    self.instalar(marcar_mala=True)
                self.assertIsNone(self.activa())
                self.assertNotIn("0.7.0", motores.malas("vllm-mlx"))


if __name__ == "__main__":
    unittest.main()
