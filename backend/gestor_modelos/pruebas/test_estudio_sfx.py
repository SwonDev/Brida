"""Contrato de la modalidad SFX y del grafo oficial de Stable Audio 3 Small-SFX."""
from __future__ import annotations

import sys
import unittest
from pathlib import Path

LIB = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(LIB))

from gestor_modelos import generar  # noqa: E402


class TestEstudioSFX(unittest.TestCase):
    def test_modalidad_y_receta_versionada(self):
        self.assertEqual(generar.TIPOS_ETAPA.get("sfx"), ("txt2sfx",))
        plantilla = generar.plantillas().get(("stable-audio-3-small-sfx", 1))
        self.assertIsNotNone(plantilla)
        self.assertEqual((plantilla["tipo"], plantilla["modo"], plantilla["motor"]),
                         ("sfx", "txt2sfx", "comfyui"))
        self.assertEqual(plantilla["familias"], ["stable_audio_3_sfx"])
        self.assertEqual(plantilla["componentes"]["codificador"]["familia"], "t5gemma")

    def test_catalogo_indica_licencia_y_tres_descripciones(self):
        plantilla = generar.plantillas()[("stable-audio-3-small-sfx", 1)]
        recomendacion = plantilla["modelo_recomendado"]
        self.assertEqual(recomendacion["repositorio"], "Comfy-Org/stable-audio-3")
        self.assertEqual(recomendacion["archivo"], "checkpoints/stable_audio_3_small_sfx.safetensors")
        self.assertFalse(recomendacion["terminos_previos"])
        self.assertTrue(recomendacion["registro_comercial"])
        self.assertEqual(recomendacion["licencia"], "Stability Community License")
        self.assertEqual(recomendacion["licencia_url"], "https://stability.ai/community-license-agreement")
        self.assertEqual(recomendacion["limite_ingresos_anuales_usd"], 1_000_000)
        self.assertIn("registro", plantilla["descripcion"])
        self.assertIn("registration", plantilla["descripcion_en"])
        self.assertIn("注册", plantilla["descripcion_zh"])
        for descripcion in (plantilla["descripcion"], plantilla["descripcion_en"], plantilla["descripcion_zh"]):
            self.assertIn("Gemma Terms of Use", descripcion)

    def test_grafo_conecta_modelo_codificador_prompt_y_audio(self):
        plantilla = generar.plantillas()[("stable-audio-3-small-sfx", 1)]
        receta = {
            "prompt": "lluvia breve sobre una ventana",
            "negativo": "",
            "modelo": {"id": "checkpoints/stable_audio_3_small_sfx.safetensors"},
            "componentes": {"codificador": {"id": "text_encoders/t5gemma_b_b_ul2.safetensors"}},
            "parametros": {"duracion": 4.0, "pasos": 8, "seed": 31},
            "loras": [],
        }
        grafo = generar.grafo_comfyui(plantilla, receta, "sfx/prueba")
        self.assertEqual(grafo["1"]["inputs"]["ckpt_name"], "stable_audio_3_small_sfx.safetensors")
        self.assertEqual(grafo["2"]["inputs"]["clip_name"], "t5gemma_b_b_ul2.safetensors")
        self.assertEqual(grafo["3"]["inputs"]["text"], receta["prompt"])
        self.assertEqual(grafo["5"]["inputs"]["seconds"], 4.0)
        self.assertEqual(grafo["9"]["class_type"], "ConditioningStableAudio")
        self.assertEqual(grafo["9"]["inputs"]["seconds_start"], 0.0)
        self.assertEqual(grafo["9"]["inputs"]["seconds_total"], 4.0)
        self.assertEqual(grafo["9"]["inputs"]["positive"], ["3", 0])
        self.assertEqual(grafo["9"]["inputs"]["negative"], ["4", 0])
        self.assertEqual(grafo["6"]["inputs"]["positive"], ["9", 0])
        self.assertEqual(grafo["6"]["inputs"]["negative"], ["9", 1])
        self.assertEqual(grafo["6"]["inputs"]["seed"], 31)
        self.assertEqual(grafo["8"]["inputs"]["format"], "flac")

    def test_reconoce_familia_del_archivo_recomendado(self):
        for nombre in (
            "stable_audio_3_small_sfx.safetensors",
            "stable-audio-3-small-sfx.safetensors",
            "Stable Audio 3 Small-SFX.safetensors",
        ):
            with self.subTest(nombre=nombre):
                self.assertEqual(generar._familia(None, nombre), "stable_audio_3_sfx")

    def test_ace_step15_conserva_separadores_del_nombre(self):
        for nombre in ("ace_1.5_turbo.safetensors", "ACE_1.5 Base.safetensors"):
            with self.subTest(nombre=nombre):
                self.assertEqual(generar._familia(None, nombre), "ace_step15")


if __name__ == "__main__":
    unittest.main()
