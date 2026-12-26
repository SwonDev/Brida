# portabilidad: fixture sintético — tamaños y huellas de la API de Hugging Face guardados para la prueba
"""Los tamaños del catálogo curado salen del repositorio: bytes exactos y archivos que publica la API de Hugging Face."""
from __future__ import annotations

import json
import os
import unittest

from gestor_modelos import catalogo_magnitude

FIXTURES = os.path.join(os.path.dirname(os.path.abspath(__file__)), "fixtures")


def muestra():
    with open(os.path.join(FIXTURES, "catalogo_magnitude_hf.json"), encoding="utf-8") as f:
        return json.load(f)["repos"]


class TestTamanosDelCatalogo(unittest.TestCase):
    def test_cada_cuantizacion_es_lo_que_publica_hugging_face(self):
        repos = muestra()
        for m in catalogo_magnitude.listar():
            api = repos[m["repositorio"]]
            self.assertEqual(api["sha"], m["commit"], m["id"])
            self.assertIs(api["gated"], False, m["id"])
            por_ruta = {s["rfilename"]: s for s in api["siblings"]}
            for q in m["cuantizaciones"]:
                self.assertNotIn("tamano_estimado_gb", q, m["id"])
                self.assertNotIn("tamano_estimado_gib", q, m["id"])
                self.assertTrue(q["archivos"], f"{m['id']} {q['formato']}")
                for ruta in q["archivos"]:
                    self.assertIn(ruta, por_ruta, f"{m['id']} {q['formato']} {ruta}")
                self.assertEqual(q["bytes"], sum(por_ruta[r]["size"] for r in q["archivos"]), f"{m['id']} {q['formato']}")

    def test_hy4_flash_son_los_safetensors_reales_y_no_una_estimacion(self):
        hy4 = catalogo_magnitude.modelo("hy4-flash")["cuantizaciones"][0]
        self.assertEqual(hy4["bytes"], 132438260849)
        self.assertEqual(len(hy4["archivos"]), 20)
        self.assertTrue(all(a.endswith(".safetensors") for a in hy4["archivos"]))
        qwen = {q["formato"]: q for q in catalogo_magnitude.modelo("qwen3.8-flash-next")["cuantizaciones"]}
        self.assertEqual(qwen["IQ3_S"]["bytes"], 83617662656)
        self.assertEqual(qwen["Q2_0"]["bytes"], 66423878624)


if __name__ == "__main__":
    unittest.main()
