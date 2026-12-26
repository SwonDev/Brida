"""El nombre con el que el servicio habla de un modelo es el mismo que enseña la app."""

from __future__ import annotations

import json
import os
import sys
import unittest
from pathlib import Path
from unittest import mock

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos import estado, idioma, motivos_encendido, nombres_modelo  # noqa: E402

CASOS = json.loads((Path(nombres_modelo.__file__).parent / "fixtures_prueba" / "nombres-modelo.json").read_text(encoding="utf-8"))
CATALOGO = {"mistral-5-nano-95b": "Mistral 5 Nano 95B (local, visión, MLX lossless, 512K)",
            "muse-glimmer-1.5-30b": "Explora 2 30B sin censura (local, visión, ISTA GSQ-RCO, 512K)",
            "qwen4-35b-a3b": "ISTA-DASLab/Qwen4-35B-A3B GSQ-RCO Q4_K_S"}


class NombresDeModelos(unittest.TestCase):
    def test_los_casos_que_comparten_la_app_python_y_rust(self):
        for bruto, dicho in CASOS:
            with self.subTest(bruto):
                self.assertEqual(nombres_modelo.visible(bruto), dicho)

    def test_un_modelo_ocupado_se_dice_con_su_nombre_y_sin_coletilla(self):
        with (mock.patch.object(estado, "_nombre_de_catalogo", CATALOGO.get),
              mock.patch.object(estado, "catalogo", return_value=dict.fromkeys(CATALOGO, {})),
              mock.patch.object(idioma, "de_la_persona", return_value="es")):
            for ident, nombre in (("muse-glimmer-1.5-30b", "Explora 2 30B sin censura"), ("qwen4-35b-a3b", "Qwen4 35B-A3B")):
                motivo = idioma.texto("modelo_ocupado", modelo=ident, otro="mistral-5-nano-95b")
                dicho = motivos_encendido.para_la_persona(motivo, ident, estado.nombre_visible)
                self.assertTrue(dicho.startswith(f"«{nombre}» no puede entrar ahora: «Mistral 5 Nano 95B» está respondiendo"), dicho)
            self.assertEqual(estado.nombre_bonito("mistral-5-nano-95b"), CATALOGO["mistral-5-nano-95b"],
                             "la app saca del nombre entero la precisión y el contexto")


if __name__ == "__main__":
    unittest.main()
