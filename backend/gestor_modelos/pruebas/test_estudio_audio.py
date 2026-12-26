"""Contrato de la modalidad audio y sus plantillas (general/ambiente y transformación)."""
from __future__ import annotations

import os
import sys
import tempfile
import unittest
from pathlib import Path

LIB = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(LIB))

from gestor_modelos import generar, rutas  # noqa: E402


class TestEstudioAudio(unittest.TestCase):
    def test_modalidad_y_plantillas_versionadas(self):
        self.assertEqual(generar.TIPOS_ETAPA.get("audio"), ("txt2audio", "audio2audio"))
        plantillas = generar.plantillas()
        base = plantillas.get(("stable-audio-3-small-audio", 1))
        transform = plantillas.get(("stable-audio-3-small-audio-transform", 1))
        self.assertIsNotNone(base)
        self.assertIsNotNone(transform)
        self.assertEqual((base["tipo"], base["modo"], base["motor"]), ("audio", "txt2audio", "comfyui"))
        self.assertEqual((transform["tipo"], transform["modo"], transform["motor"]), ("audio", "audio2audio", "comfyui"))
        for plantilla in (base, transform):
            self.assertEqual(plantilla["familias"], ["stable_audio_3_sfx"])
            self.assertEqual(plantilla["componentes"]["codificador"]["familia"], "t5gemma")
            self.assertEqual(plantilla["componentes"]["codificador"]["carpeta"], "text_encoders")
        self.assertEqual(base["entradas_requeridas"], [])
        self.assertEqual(transform["entradas_requeridas"], ["audio"])
        self.assertEqual(transform["parametros"]["denoise"], {"tipo": "real", "min": 0.05, "max": 1.0, "defecto": 0.6})

    def test_catalogo_indica_licencia_y_tres_descripciones(self):
        for ident in ("stable-audio-3-small-audio", "stable-audio-3-small-audio-transform"):
            with self.subTest(ident=ident):
                plantilla = generar.plantillas()[(ident, 1)]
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

    def test_grafo_txt2audio_conecta_modelo_codificador_prompt_y_audio(self):
        plantilla = generar.plantillas()[("stable-audio-3-small-audio", 1)]
        receta = {
            "prompt": "ambiente de bosque al amanecer",
            "negativo": "",
            "modelo": {"id": "checkpoints/stable_audio_3_small_sfx.safetensors"},
            "componentes": {"codificador": {"id": "text_encoders/t5gemma_b_b_ul2.safetensors"}},
            "parametros": {"duracion": 12.0, "pasos": 8, "seed": 41},
            "loras": [],
        }
        grafo = generar.grafo_comfyui(plantilla, receta, "audio/prueba")
        self.assertEqual(grafo["1"]["inputs"]["ckpt_name"], "stable_audio_3_small_sfx.safetensors")
        self.assertEqual(grafo["2"]["inputs"]["clip_name"], "t5gemma_b_b_ul2.safetensors")
        self.assertEqual(grafo["2"]["inputs"]["type"], "stable_audio")
        self.assertEqual(grafo["3"]["inputs"]["text"], receta["prompt"])
        self.assertEqual(grafo["4"]["inputs"]["text"], "")
        self.assertEqual(grafo["5"]["inputs"]["seconds"], 12.0)
        self.assertEqual(grafo["9"]["class_type"], "ConditioningStableAudio")
        self.assertEqual(grafo["9"]["inputs"]["seconds_start"], 0.0)
        self.assertEqual(grafo["9"]["inputs"]["seconds_total"], 12.0)
        self.assertEqual(grafo["9"]["inputs"]["positive"], ["3", 0])
        self.assertEqual(grafo["9"]["inputs"]["negative"], ["4", 0])
        self.assertEqual(grafo["6"]["inputs"]["positive"], ["9", 0])
        self.assertEqual(grafo["6"]["inputs"]["negative"], ["9", 1])
        self.assertEqual(grafo["6"]["inputs"]["latent_image"], ["5", 0])
        self.assertEqual(grafo["6"]["inputs"]["seed"], 41)
        self.assertEqual(grafo["6"]["inputs"]["denoise"], 1.0)
        self.assertEqual(grafo["8"]["inputs"]["filename_prefix"], "audio/prueba")
        self.assertEqual(grafo["8"]["inputs"]["format"], "flac")

    def test_grafo_audio2audio_codifica_la_entrada_y_aplica_denoise(self):
        plantilla = generar.plantillas()[("stable-audio-3-small-audio-transform", 1)]
        receta = {
            "prompt": "más cálido y sin ruido",
            "negativo": "",
            "modelo": {"id": "checkpoints/stable_audio_3_small_sfx.safetensors"},
            "componentes": {"codificador": {"id": "text_encoders/t5gemma_b_b_ul2.safetensors"}},
            "parametros": {"duracion": 6.0, "pasos": 10, "denoise": 0.55, "seed": 7},
            "loras": [],
        }
        grafo = generar.grafo_comfyui(plantilla, receta, "audio/transform", {"audio": "job/audio.flac"})
        self.assertEqual(grafo["10"]["class_type"], "LoadAudio")
        self.assertEqual(grafo["10"]["inputs"]["audio"], "job/audio.flac")
        self.assertEqual(grafo["11"]["class_type"], "VAEEncodeAudio")
        self.assertEqual(grafo["11"]["inputs"]["audio"], ["10", 0])
        self.assertEqual(grafo["11"]["inputs"]["vae"], ["1", 2])
        self.assertEqual(grafo["6"]["inputs"]["latent_image"], ["11", 0])
        self.assertEqual(grafo["6"]["inputs"]["denoise"], 0.55)
        self.assertEqual(grafo["6"]["inputs"]["steps"], 10)
        self.assertEqual(grafo["9"]["inputs"]["seconds_total"], 6.0)
        self.assertEqual(grafo["8"]["inputs"]["filename_prefix"], "audio/transform")

    def test_entradas_de_audio_valida_flac_bajo_generaciones(self):
        plantilla = generar.plantillas()[("stable-audio-3-small-audio-transform", 1)]
        anterior = rutas.GENERACIONES
        with tempfile.TemporaryDirectory() as tmp:
            rutas.GENERACIONES = tmp
            try:
                raiz = os.path.realpath(tmp)
                ruta = os.path.join(raiz, "entrada.flac")
                with open(ruta, "wb") as f:
                    f.write(b"fLaC" + b"\x00" * 64)
                entradas = generar._entradas({"entradas": [{"rol": "audio", "ruta": ruta}]}, plantilla)
                self.assertEqual(len(entradas), 1)
                self.assertEqual((entradas[0]["rol"], entradas[0]["mime"], entradas[0]["extension"]),
                                 ("audio", "audio/flac", ".flac"))
                mala = os.path.join(raiz, "no-es-audio.bin")
                with open(mala, "wb") as f:
                    f.write(b"basura" * 16)
                with self.assertRaises(generar.ErrorEntrada):
                    generar._entradas({"entradas": [{"rol": "audio", "ruta": mala}]}, plantilla)
            finally:
                rutas.GENERACIONES = anterior

    def test_necesidad_bytes_de_audio_en_comfyui(self):
        gib = 1024 ** 3
        receta = {"tipo": "audio", "motor_id": "comfyui", "modelo": {"bytes": 4 * gib},
                  "componentes": {"codificador": {"bytes": 2 * gib}}}
        self.assertEqual(generar.necesidad_bytes(receta), int(6 * gib * 1.5 + 4 * gib))

    def test_reconoce_familia_compartida_con_sfx(self):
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
