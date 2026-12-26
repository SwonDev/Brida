#!/usr/bin/env python3
"""La guarda de unidades ve las dos cosas que se cuelan: otra unidad en un texto y la cuenta hecha a mano."""

import importlib.util
import unittest
from pathlib import Path

_ESPEC = importlib.util.spec_from_file_location("guarda", Path(__file__).resolve().parent.parent / "guarda-unidades.py")
guarda = importlib.util.module_from_spec(_ESPEC)
_ESPEC.loader.exec_module(guarda)


class TestGuarda(unittest.TestCase):
    def test_la_cuenta_a_mano(self):
        for ruta, linea in (("App/Sources/V.swift", r'Text("\(FormatoNumeros.decimal(Double(b) / 1e9)) GB libres")'),
                            ("App/Sources/V.swift", 'String(format: "%.1f GB", mem)'),
                            ("backend/gestor_modelos/x.py", 'f"hacen falta {n / 1024 ** 3:.1f} GB"'),
                            ("backend/gestor_modelos/x.py", 'f"máx {TOPE // (1024 * 1024)} MB"'),
                            ("backend/bin/orden", 'f"{b / GIB:.0f} GB"')):
            with self.subTest(linea=linea):
                self.assertEqual(guarda.a_mano(ruta, linea), [1])
                self.assertEqual(guarda.a_mano(ruta, f"{linea}  # unidad-literal"), [])

    def test_lo_que_ya_pasa_por_el_formateador(self):
        for ruta, linea in (("App/Sources/V.swift", r'Text("\(FormatoNumeros.bytes(b)) libres")'),
                            ("backend/gestor_modelos/x.py", 'f"hacen falta {cantidades.disco(n)} de {total / 2}"'),
                            ("backend/gestor_modelos/x.py", 'orden[i] = f"{gib}GB"'),
                            ("backend/gestor_modelos/cantidades.py", 'f"{n / 1000:.1f} GB"')):
            with self.subTest(linea=linea):
                self.assertEqual(guarda.a_mano(ruta, linea), [])

    def test_otra_unidad_en_un_texto(self):
        self.assertEqual(len(guarda.posiciones("App/Sources/V.swift", 'Text("8 GiB")  // en GiB')), 1)
        self.assertEqual(guarda.posiciones("backend/gestor_modelos/x.py", 'limite_gib = 8  # GiB\n'), [])


if __name__ == "__main__":
    unittest.main()
