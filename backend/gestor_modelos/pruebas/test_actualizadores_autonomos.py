"""Los actualizadores de motores arrancan en un Mac limpio.

Cada actualizador importa y muestra `--help` con PYTHONPATH limitado al backend del repo y un HOME
aislado sin `~/.local`: los módulos hermanos de la instalación (`harness_mantenimiento` y el
`motores_prueba` de nivel superior) no hacen falta. El candado es `util.cerrojo` a través del alias
fino `util.candado`, y el probador vive en `gestor_modelos.motores_prueba`.
"""
from __future__ import annotations

import json
import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from gestor_modelos import util

BACKEND = Path(__file__).resolve().parents[2]
ACTUALIZADORES = ("megakernel-actualizar", "qwegn-actualizar",
                  "strata-actualizar", "splash-actualizar")


class TestMacLimpio(unittest.TestCase):
    """Sin `~/.local` ni PYTHONPATH ajeno, cada actualizador importa y muestra su ayuda."""

    def setUp(self):
        if not os.environ.get("GESTOR_PRUEBA"):
            self.fail("esta batería solo se prueba con GESTOR_PRUEBA")
        self.dir = tempfile.mkdtemp(prefix="actualizadores-autonomos-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(shutil.rmtree, self.dir, True)
        self.home = os.path.join(self.dir, "home")   # HOME aislado, sin ~/.local
        os.makedirs(self.home)

    def test_cada_actualizador_importa_y_muestra_ayuda(self):
        env = {"PATH": os.environ.get("PATH", ""), "HOME": self.home,
               "PYTHONPATH": str(BACKEND), "LANG": "C"}
        for nombre in ACTUALIZADORES:
            with self.subTest(actualizador=nombre):
                r = subprocess.run([str(BACKEND / "bin" / nombre), "--help"], env=env,
                                   capture_output=True, text=True, timeout=120)
                self.assertEqual(r.returncode, 0, f"{nombre} --help falló: {r.stderr[-2000:]}")
                self.assertIn(f"Uso: {nombre}", r.stdout)
                self.assertEqual(r.stderr, "", f"{nombre} escribió en stderr: {r.stderr[-500:]}")

    def test_el_candado_de_los_actualizadores_es_un_cerrojo_del_estado_local(self):
        with mock.patch.dict(os.environ, {"HOME": self.home}):
            with util.candado("prueba") as tomada:
                self.assertIsInstance(tomada, util.cerrojo)
                self.assertTrue(os.path.isfile(os.path.join(
                    self.home, ".local", "state", "modelos-motores", "candados", "prueba.lock")))


class TestEstadoCompartido(unittest.TestCase):
    def test_varios_a_la_vez_no_se_pisan_el_estado(self):
        from concurrent.futures import ThreadPoolExecutor
        from gestor_modelos import motores_prueba
        nombres = [f"simultaneo-{n}" for n in range(24)]
        with ThreadPoolExecutor(8) as hilos:
            list(hilos.map(lambda n: motores_prueba.anotar_estado(n, instalada="1"), nombres))
        with open(motores_prueba.ESTADO, encoding="utf-8") as archivo:
            self.assertLessEqual(set(nombres), set(json.load(archivo)))


if __name__ == "__main__":
    unittest.main()