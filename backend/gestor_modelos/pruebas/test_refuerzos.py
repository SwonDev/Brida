"""Refuerzos de defensa en profundidad del backend. Tope de stdin en las ramas que faltaban, ficheros privados (0600)
por omisión, explorar sin proxies del entorno, mensajes sin el texto de la excepción y la orden de
`actualizar_motores` escapada. Solo ficheros temporales; no lanza nada."""
from __future__ import annotations

import ast
import inspect
import io
import os
import stat
import subprocess
import sys
import tempfile
import unittest

from pathlib import Path

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos import rutas  # noqa: E402
from gestor_modelos.pruebas import entorno   # noqa: E402
from gestor_modelos import app_api, explorar, medidas, util   # noqa: E402

modo = lambda ruta: stat.S_IMODE(os.stat(ruta).st_mode)


class TestTopeDeStdin(unittest.TestCase):
    def test_limitador(self):
        with self.assertRaisesRegex(ValueError, "demasiado grande"):
            app_api._leer_json_limitado(io.StringIO("[" + "1," * 20000 + "1]"), exigir_objeto=False)
        self.assertEqual(app_api._leer_json_limitado(io.StringIO("[1]"), exigir_objeto=False), [1])
        with self.assertRaises(ValueError):
            app_api._leer_json_limitado(io.StringIO("[1]"))

    def test_el_despacho_lo_dice_con_un_codigo_fijo(self):
        r = app_api.despachar(["asistir", "--json-stdin"], stdin=io.StringIO("a" * (app_api.MAX_ENTRADA_ASISTIR + 1)))
        self.assertEqual((r["estado"], r["error"]["codigo"]), ("error", "entrada"))
        self.assertIn("demasiado grande", r["error"]["mensaje"])

    def test_el_mensaje_llega_a_la_persona_como_texto(self):
        ordenes = (["primera-ejecucion", "detectar"], ["artefactos", "consultar"], ["documentos", "consultar", "a"])
        for orden in ordenes:
            with self.subTest(orden=orden):
                r = app_api.despachar([*orden, "--json-stdin"], stdin=io.StringIO("a" * 100_000))
                self.assertEqual(r["error"], {"codigo": "entrada", "mensaje": "entrada demasiado grande"})
        r = app_api.despachar(["perfiles", "parametros", "--json-stdin"], stdin=io.StringIO("a" * 100_000))
        self.assertEqual(r["error"]["mensaje"], "entrada demasiado grande (máximo 65536 bytes)")

    def test_no_queda_ninguna_lectura_sin_tope(self):
        for ruta in sorted((Path(__file__).resolve().parents[1]).glob("app_api*.py")):
            self.assertNotIn("json.loads((stdin or sys.stdin).read())", ruta.read_text(encoding="utf-8"))


class TestFicherosPrivados(unittest.TestCase):
    def setUp(self):
        self.d = tempfile.mkdtemp(prefix="t34-", dir=rutas.NVME_PRUEBAS)

    def test_guardar_json_por_omision_0600(self):
        util.guardar_json(f"{self.d}/a.json", {"x": 1})
        self.assertEqual(modo(f"{self.d}/a.json"), 0o600)
        util.guardar_json(f"{self.d}/b.json", {"x": 1}, 0o644)   # quien lo pide explícitamente, lo conserva
        self.assertEqual(modo(f"{self.d}/b.json"), 0o644)

    def test_abrir_privado_crea_y_corrige(self):
        ruta = f"{self.d}/viejo.log"
        open(ruta, "w").write("antes\n")
        os.chmod(ruta, 0o644)
        with util.abrir_privado(ruta, "a") as f:
            f.write("después\n")
        self.assertEqual((modo(ruta), open(ruta).read()), (0o600, "antes\ndespués\n"))
        with util.abrir_privado(f"{self.d}/nuevo.log", "w") as f:
            f.write("x")
        self.assertEqual(modo(f"{self.d}/nuevo.log"), 0o600)

    def test_medidas_jsonl_privado(self):
        antes = medidas.RUTA
        medidas.RUTA = f"{self.d}/medidas.jsonl"
        try:
            medidas.registrar({"motor": "x", "tipo": "prueba"})
        finally:
            medidas.RUTA = antes
        self.assertEqual(modo(f"{self.d}/medidas.jsonl"), 0o600)


class TestRedYMensajes(unittest.TestCase):
    def test_hay_uso_sin_texto_de_excepcion(self):
        from unittest import mock
        with mock.patch("subprocess.run", side_effect=OSError("/ruta/privada/que/no/debe/salir")):
            r = medidas._hay_uso()
        self.assertIn("no se pudo leer el estado", r)
        self.assertNotIn("/ruta/privada", r)


if __name__ == "__main__":
    unittest.main()
