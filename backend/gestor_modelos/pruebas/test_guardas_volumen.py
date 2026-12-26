"""Sin la raíz configurada montada, limpieza y Megakernel rechazan con un mensaje accionable.

Las pruebas usan subprocesos con HOME apuntando a una carpeta temporal (así nada bajo ~ se toca)
y con `/Volumes` vacío simulado (`os.listdir` simulado): la raíz se resuelve a un placeholder
inexistente y las escrituras deben detenerse antes de escanear, arrancar o crear nada.
"""

from __future__ import annotations

import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

INTERNO = os.environ.get("GESTOR_TEST_INTERNO") == "1"
LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])


class TestSinVolumen(unittest.TestCase):
    def _entorno(self, d):
        env = {
            k: v
            for k, v in os.environ.items()
            if k
            not in (
                "GESTOR_TEST_INTERNO",
                "GESTOR_PRUEBA",
                "GESTOR_PRUEBA_RAIZ",
                "GESTOR_TMP_PRUEBAS",
                "BRIDA_TMP",
                "BRIDA_DATA_ROOT",
                "BRIDA_PROJECT_ROOT",
            )
        }
        env["HOME"] = d
        env["BRIDA_CONFIG_DIR"] = os.path.join(d, "config-vacia")
        env["PYTHONPATH"] = LIB
        env["PYTHONDONTWRITEBYTECODE"] = "1"
        env["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"
        return env

    def test_megakernel_rechaza_y_no_crea_nada(self):
        with tempfile.TemporaryDirectory(prefix="volumen-megakernel-") as d:
            os.makedirs(os.path.join(d, "config-vacia"), exist_ok=True)
            codigo = f"""
import os, sys
_real_listdir = os.listdir
def fake_listdir(path):
    if path == "/Volumes":
        return []
    return _real_listdir(path)
os.listdir = fake_listdir
sys.path.insert(0, {LIB!r})
import gestor_modelos.lanzador_megakernel as lz
codigo = lz.main(["--python", "/usr/bin/python3", "--raiz", "/tmp", "--puerto", "1",
                  "--modelo-dir", "/tmp/modelo", "--id", "prueba"])
print("CODIGO:", codigo)
print("RAIZ_DATOS:", lz.RAIZ_DATOS)
"""
            r = subprocess.run(
                [sys.executable, "-c", codigo],
                capture_output=True, text=True, env=self._entorno(d), cwd=LIB, timeout=120,
            )
            salida = r.stdout + r.stderr
            self.assertIn("CODIGO: 75", salida, salida[-2500:])
            self.assertIn("sin volumen", salida.lower())
            self.assertIn("monta el volumen", salida.lower())
            # Sin volumen, ni la raíz detectada ni home/tmp/trabajo se crean bajo ~.
            lineas = r.stdout.splitlines()
            raiz = next(l for l in lineas if l.startswith("RAIZ_DATOS: "))[len("RAIZ_DATOS: "):]
            self.assertFalse(raiz.startswith(os.path.expanduser("~")), f"la raíz no debe caer bajo ~: {raiz}")
            self.assertFalse(os.path.exists(os.path.join(d, "AI")), "no debe crear ~/AI")

    def test_limpieza_rechaza_sin_escanear_ni_borrar(self):
        with tempfile.TemporaryDirectory(prefix="volumen-limpieza-") as d:
            os.makedirs(os.path.join(d, "config-vacia"), exist_ok=True)
            codigo = f"""
import json, os, sys
_real_listdir = os.listdir
def fake_listdir(path):
    if path == "/Volumes":
        return []
    return _real_listdir(path)
os.listdir = fake_listdir
sys.path.insert(0, {LIB!r})
from gestor_modelos import limpieza
sal = limpieza.preparar({{"version_contrato": 1}})
print("PREPARAR:", json.dumps(sal, ensure_ascii=False))
sal2 = limpieza.ejecutar({{"version_contrato": 1}})
print("EJECUTAR:", json.dumps(sal2, ensure_ascii=False))
"""
            r = subprocess.run(
                [sys.executable, "-c", codigo],
                capture_output=True, text=True, env=self._entorno(d), cwd=LIB, timeout=120,
            )
            salida = r.stdout + r.stderr
            self.assertIn("PREPARAR:", salida, salida[-2500:])
            lineas = r.stdout.splitlines()
            preparacion = json.loads(next(l for l in lineas if l.startswith("PREPARAR: "))[len("PREPARAR: "):])
            ejecucion = json.loads(next(l for l in lineas if l.startswith("EJECUTAR: "))[len("EJECUTAR: "):])
            for sal in (preparacion, ejecucion):
                self.assertEqual(sal["estado"], "error")
                self.assertEqual(sal["error"]["codigo"], "sin_elegir")
                self.assertIn("elígelo", sal["error"]["mensaje"].lower())
            # Sin volumen: nada se escaneó ni se borró; el HOME del hijo solo conserva su config vacía.
            self.assertEqual(preparacion["elementos"], [])
            self.assertEqual(ejecucion["elementos"], [])
            self.assertEqual(set(os.listdir(d)), {"config-vacia"})
            self.assertFalse(os.path.exists(os.path.join(d, "AI")), "no debe crear ~/AI")


if __name__ == "__main__":
    unittest.main()
