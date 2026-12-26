"""Cómo se llama el modelo de cada plantilla y cuánto tardó: lo que el Estudio enseña sin adivinar nada."""
from __future__ import annotations

import json
import os
import unittest
from unittest import mock

from gestor_modelos import autoaprovision_catalogo, generar, generar_recursos, hardware, lotes

# Escala con una fórmula (lanczos, bicúbico): no hay modelo que nombrar.
SIN_MODELO = {"upscale-simple", "sculta-piezas"}   # el segundo usa el modelo de texto que se elija


def candidatos() -> list[dict]:
    ruta = os.path.join(os.path.dirname(autoaprovision_catalogo.__file__), "autoaprovision_catalogo.json")
    with open(ruta, encoding="utf-8") as f:
        return json.load(f)["candidatos"]


class TestNombreOficial(unittest.TestCase):
    def test_todas_las_plantillas_dicen_como_se_llama_su_modelo(self):
        sin_nombre = {p["id"] for p in generar.plantillas().values()
                      if not str((p.get("modelo_oficial") or {}).get("nombre") or "").strip()}
        self.assertEqual(sin_nombre, SIN_MODELO)

    def test_se_llama_igual_que_al_instalarlo(self):
        plantillas = {p["id"]: p for p in generar.plantillas().values()}
        comparados = 0
        for c in candidatos():
            plantilla = plantillas.get((c.get("prueba") or {}).get("plantilla"))
            if plantilla is None:
                continue
            comparados += 1
            oficial = plantilla["modelo_oficial"]
            self.assertEqual(oficial["nombre"], c["nombre"], c["id"])
            suyos = {os.path.basename(a["ruta"]) for a in c["archivos"]} | {c["fuente"]["repo"].rsplit("/", 1)[1]}
            self.assertIn(oficial.get("archivo"), suyos, c["id"])
        self.assertGreaterEqual(comparados, 9)

    def test_dar_el_nombre_no_ofrece_descargarlo(self):
        self.assertNotIn("repo", generar.plantillas()[("krea2-txt2img", 1)]["modelo_oficial"])
        with self.assertRaises(ValueError):
            lotes.describir("plantilla:krea2-txt2img@v1")


class TestMedida(unittest.TestCase):
    def test_cada_medida_dice_donde_y_con_que_se_hizo(self):
        medidas = {p["id"]: p["medida"] for p in generar.plantillas().values() if p.get("medida")}
        self.assertIn("krea2-txt2img", medidas)
        for ident, m in medidas.items():
            self.assertRegex(m["chip"], r"^Apple M\d", ident)
            for clave in ("nucleos_gpu", "generacion_s"):
                self.assertGreater(m[clave], 0, ident)
            self.assertGreaterEqual(m["carga_s"], 0, ident)
            # Sin el tamaño de lo que se hizo no se puede saber cuánto tardará otra cosa.
            self.assertTrue({"ancho", "alto"} <= set(m) or "duracion_s" in m or "gaussianos" in m, ident)
            # Con guía distinta de 1 cada paso cuesta el doble: si se puede elegir, hay que decir con cuál se midió.
            reglas = generar.plantillas()[(ident, 1)]["parametros"]
            self.assertEqual("guia" in m, "guia" in reglas or "cfg" in reglas, ident)

    def test_los_recursos_la_publican(self):
        with mock.patch.object(generar_recursos, "recursos", return_value=[]):
            publicadas = {p["id"]: p for p in generar_recursos.recursos_contrato()["plantillas"]}
        self.assertEqual(publicadas["krea2-txt2img"]["medida"]["generacion_s"], 39.29)
        self.assertIsNone(publicadas["sdxl-txt2img"]["medida"])

    def test_una_creacion_anota_el_mac_que_la_hizo(self):
        with mock.patch.object(hardware, "perfil", return_value={"chip": "Apple M4 Pro", "gpu_nucleos": 20, "ram_gib": 48.0}):
            self.assertEqual(generar._equipo(), {"chip": "Apple M4 Pro", "nucleos_gpu": 20})
        with mock.patch.object(hardware, "perfil", side_effect=OSError):
            self.assertEqual(generar._equipo(), {})


if __name__ == "__main__":
    unittest.main()
