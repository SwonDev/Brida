"""Usar Brida no escribe `.pyc` dentro de su propio paquete.

Las órdenes y el paquete viajan en `Brida.app/Contents/Resources/backend`: un archivo nuevo ahí invalida la firma de la
app y macOS puede dejar de abrirla. Se comprueba sobre una copia, sin la variable de entorno que lo evitaría desde fuera.
"""
from __future__ import annotations

import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)

from gestor_modelos import rutas  # noqa: E402
from gestor_modelos.pruebas import entorno  # noqa: E402

PAQUETE = Path(rutas.__file__).resolve().parent
ORDENES = Path(entorno.binario_repositorio("modelos-control")).resolve().parent


class TestOrdenesSinPyc(unittest.TestCase):
    def test_cada_orden_de_python_lo_impide_antes_de_importar_el_paquete(self):
        revisadas = 0
        for orden in sorted(ORDENES.iterdir()):
            if not orden.is_file():
                continue
            lineas = orden.read_bytes().decode("utf-8", "replace").splitlines()
            if not lineas or "python" not in lineas[0]:
                continue
            codigo = [n for n, linea in enumerate(lineas) if linea.startswith("sys.dont_write_bytecode = True")]
            importa = [n for n, linea in enumerate(lineas)
                       if linea.strip().startswith(("from gestor_modelos", "import gestor_modelos"))]
            if not importa:
                continue
            revisadas += 1
            with self.subTest(orden=orden.name):
                self.assertTrue("/../python-control" in lineas[0] or (codigo and codigo[0] < importa[0]),
                                "puede escribir __pycache__ dentro de Brida.app")
        self.assertGreater(revisadas, 0)


class TestUsoSinPyc(unittest.TestCase):
    def setUp(self):
        os.makedirs(rutas.NVME_PRUEBAS, exist_ok=True)
        self.raiz = tempfile.mkdtemp(prefix="sin-pyc-", dir=rutas.NVME_PRUEBAS)
        self.addCleanup(shutil.rmtree, self.raiz, True)
        self.backend = Path(self.raiz, "backend")
        ignorar = shutil.ignore_patterns("__pycache__", "*.pyc", "pruebas")
        shutil.copytree(PAQUETE, self.backend / "gestor_modelos", ignore=ignorar)
        (self.backend / "bin").mkdir()
        for nombre in ("modelos-control", "mcode-servidor"):
            shutil.copy2(ORDENES / nombre, self.backend / "bin" / nombre)
        for nombre in ("python-control", "python-desarrollo.sh"):
            shutil.copy2(ORDENES.parent / nombre, self.backend / nombre)
        self.casa = os.path.join(self.raiz, "casa")
        os.makedirs(self.casa)
        self.entorno = {"HOME": self.casa, "PATH": "/opt/homebrew/bin:/usr/bin:/bin", "LANG": "en_US.UTF-8",
                        "GESTOR_PRUEBA": self.raiz, "TMPDIR": self.raiz}
        if os.environ.get("BRIDA_TMP"):
            self.entorno["BRIDA_TMP"] = os.environ["BRIDA_TMP"]

    def _correr(self, *orden: str) -> None:
        r = subprocess.run(orden, cwd=rutas.cwd_seguro(), env=self.entorno, capture_output=True, text=True, timeout=60)
        self.assertNotIn("Traceback", r.stderr)
        self.assertEqual([str(p.relative_to(self.backend)) for p in self.backend.rglob("*.pyc")], [], orden)

    def test_las_ordenes_principales(self):
        for nombre, argumentos in (("modelos-control", ("avisos", "depurar", "--json")), ("mcode-servidor", ("--ayuda",))):
            self._correr(sys.executable, str(self.backend / "bin" / nombre), *argumentos)

    def test_los_procesos_que_lanza_el_paquete(self):
        codigo = ("import sys; sys.dont_write_bytecode = True; sys.path.insert(0, sys.argv[1]); "
                  "from gestor_modelos import rutas; import subprocess; "
                  "print(subprocess.run(rutas.orden_python('gestor_modelos.disco'), capture_output=True, text=True, "
                  "cwd=rutas.cwd_seguro(), env={'PYTHONPATH': sys.argv[1]} | dict(__import__('os').environ)).returncode)")
        self._correr(sys.executable, "-I", "-c", codigo, str(self.backend))


if __name__ == "__main__":
    unittest.main()
