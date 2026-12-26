"""`modelos-harness-extra` y OpenCode: el conector de la app es quien lo conecta y quien lo deshace."""
from __future__ import annotations

import json
import subprocess
import tempfile
import unittest
from pathlib import Path

from gestor_modelos.pruebas import entorno

AJENO = {"provider": {"otro": {"name": "intacto"}}}
PROPIO = {"provider": {"local-herdr": {"models": {"viejo": {}}}, "otro": {"name": "intacto"}}}


class OpenCodeConUnSoloDueno(unittest.TestCase):
    def setUp(self):
        temporal = tempfile.TemporaryDirectory()
        self.addCleanup(temporal.cleanup)
        self.casa = Path(temporal.name)
        self.registros = self.casa / "Library/Application Support/Brida/Harnesses"
        self.opencode = self.casa / ".config/opencode/opencode.json"
        self.escribir(self.casa / ".minimax/modelos-locales.json",
                      {"modelos": {"modelo-a": {"ventana_harness": 40000}}})

    def escribir(self, ruta: Path, valor) -> None:
        ruta.parent.mkdir(parents=True, exist_ok=True)
        ruta.write_text(valor if isinstance(valor, str) else json.dumps(valor), encoding="utf-8")

    def pasada(self) -> str:
        r = subprocess.run([entorno.binario_repositorio("modelos-harness-extra")], text=True, capture_output=True,
                           env={"HOME": str(self.casa), "PATH": "/opt/homebrew/bin:/usr/bin:/bin"}, timeout=60)
        self.assertEqual(r.returncode, 0, r.stderr)
        return r.stdout

    def test_no_crea_el_proveedor(self):
        self.escribir(self.opencode, AJENO)
        self.assertIn("lo conecta Brida", self.pasada())
        self.assertEqual(json.loads(self.opencode.read_text()), AJENO)

    def test_sin_opencode_no_falla(self):
        self.pasada()
        self.assertFalse(self.opencode.exists())

    def test_mantiene_el_que_ya_estaba(self):
        self.escribir(self.opencode, PROPIO)
        self.pasada()
        proveedores = json.loads(self.opencode.read_text())["provider"]
        self.assertEqual(list(proveedores["local-herdr"]["models"]), ["modelo-a"])
        self.assertEqual(proveedores["otro"], {"name": "intacto"})

    def test_conectado_omitido_o_ilegible_no_se_toca(self):
        casos = {
            "conectado": ("decisiones.json", {"conexiones": {"opencode": {}}, "omitidos": []}),
            "omitido": ("decisiones.json", {"conexiones": {}, "omitidos": ["opencode"]}),
            "conectado sin decisiones": ("configuraciones.json", {"registros": {"opencode": {}}}),
            "ilegible": ("decisiones.json", "{roto"),
        }
        for caso, (archivo, contenido) in casos.items():
            with self.subTest(caso):
                self.escribir(self.opencode, PROPIO)
                self.escribir(self.registros / archivo, contenido)
                self.assertIn("lo conecta Brida", self.pasada())
                self.assertEqual(json.loads(self.opencode.read_text()), PROPIO)
                (self.registros / archivo).unlink()

    def test_las_decisiones_sobre_otros_harnesses_no_cuentan(self):
        self.escribir(self.opencode, PROPIO)
        self.escribir(self.registros / "decisiones.json", {"conexiones": {"codex": {}}, "omitidos": ["zed"]})
        self.pasada()
        self.assertNotEqual(json.loads(self.opencode.read_text()), PROPIO)


if __name__ == "__main__":
    unittest.main()
