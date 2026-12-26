"""Necesidad de memoria de generación por familia, calibrada con lo medido.

Comprueba que cada familia medida reproduce su subida real (24,8 MiniMax H3 imagen, 15,7 Krea dev, 16,1 Flux
3, 55,5 Wan 5B, 98,4 Wan A14B, 84 MiniMax H3 vídeo), que el criterio escala con píxeles y fotogramas, que
las familias sin medida no bajan del peor caso medido, que los motores MLX conservan su fórmula y que
capacidad usa el criterio por familia. Sin archivos reales: recetas con los tamaños del manifiesto.
"""

from __future__ import annotations

import os
import sys
import unittest

from pathlib import Path

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos import generar, memoria  # noqa: E402

G = 1024 ** 3
D = "diffusion_models/huggingface/"
T = "text_encoders/huggingface/"
V = "vae/huggingface/"


def receta(modelo, componentes, tipo, parametros=None, motor="comfyui", familia=None, loras=()):
    """Una receta mínima como la de `validar` (solo lo que mira `necesidad_bytes`), con bytes en GiB."""
    def pieza(ident, gib):
        return {"id": ident, "bytes": int(gib * G), **({"familia": familia} if familia else {})}
    return {"tipo": tipo, "motor_id": motor, "parametros": parametros or {},
            "modelo": pieza(modelo, componentes.pop("_modelo")),
            "componentes": {rol: pieza(*v) for rol, v in componentes.items()},
            "loras": [{"id": i, "bytes": int(b * G)} for i, b in loras]}


def gib(receta_):
    return generar.necesidad_bytes(receta_) / G


class TestFamiliasMedidas(unittest.TestCase):
    def test_h3_imagen_reproduce_la_subida_medida(self):
        r = receta(D + "minimax_h3_fl2va_pruned_int8_convrot.safetensors",
                   {"_modelo": 19.53,
                    "codificador": (T + "qwen3vl_32b_minimax_h3_int8_convrot.safetensors", 25.28),
                    "vae_video": (V + "minimax_h3_video_vae_fp16.safetensors", 4.85)},
                   "imagen", {"ancho": 1024, "alto": 1024})
        self.assertEqual(generar._familia_memoria(r)["clave"], "h3-imagen")
        self.assertAlmostEqual(gib(r), 24.8, delta=0.3)      # la regla anterior pedía 83,5

    def test_krea_dev_fp8_reproduce_la_subida_medida(self):
        r = receta(D + "flux1-krea-dev_fp8_scaled.safetensors",
                   {"_modelo": 11.09, "t5": (T + "t5xxl_fp16.safetensors", 9.12),
                    "clip_l": (T + "clip_l.safetensors", 0.23), "vae": (V + "ae.safetensors", 0.31)},
                   "imagen", {"ancho": 1024, "alto": 1024})
        self.assertEqual(generar._familia_memoria(r)["clave"], "flux1-fp8")
        self.assertAlmostEqual(gib(r), 15.7, delta=0.3)      # antes 54,9

    def test_flux3_int8_reproduce_la_subida_medida(self):
        r = receta(D + "flux3-image-klein-base-int8-convrot.safetensors",
                   {"_modelo": 5.41, "codificador": (T + "qwen3vl_4b_int8_convrot.safetensors", 4.52),
                    "vae": (V + "flux2-vae.safetensors", 0.31)},
                   "imagen", {"ancho": 1024, "alto": 1024})
        self.assertAlmostEqual(gib(r), 16.1, delta=0.3)      # antes 20,4

    def test_wan_5b_reproduce_la_subida_medida(self):
        r = receta(D + "wan2.2_ti2v_5B_fp16.safetensors",
                   {"_modelo": 9.31, "codificador": (T + "umt5_xxl_fp8_e4m3fn_scaled.safetensors", 6.27),
                    "vae": (V + "wan2.2_vae.safetensors", 1.31)},
                   "video", {"ancho": 1280, "alto": 704, "fotogramas": 49})
        self.assertEqual(generar._familia_memoria(r)["clave"], "wan-5b")
        self.assertAlmostEqual(gib(r), 55.5, delta=0.3)      # antes 40,1: faltaba un 38 %

    def test_wan_a14b_reproduce_el_pico_medido(self):
        r = receta(D + "wan2.2_t2v_high_noise_14B_fp8_scaled.safetensors",
                   {"_modelo": 13.31,
                    "modelo_bajo": (D + "wan2.2_t2v_low_noise_14B_fp8_scaled.safetensors", 13.31),
                    "codificador": (T + "umt5_xxl_fp8_e4m3fn_scaled.safetensors", 6.27),
                    "vae": (V + "wan_2.1_vae.safetensors", 0.24)},
                   "video", {"ancho": 640, "alto": 640, "fotogramas": 81})
        self.assertAlmostEqual(gib(r), 98.4, delta=0.3)      # antes 104,9


    def test_wan_a14b_q5_y_q4_reducen_memoria_con_pareja_exacta(self):
        def variante(gib_peso, cuantizacion):
            return receta(D + f"GingerLabs_Wan2.2_T2V_A14B_High_{cuantizacion}.gguf",
                          {"_modelo": gib_peso,
                           "modelo_bajo": (D + f"GingerLabs_Wan2.2_T2V_A14B_Low_{cuantizacion}.gguf", gib_peso),
                           "codificador": (T + "umt5_xxl_fp8_e4m3fn_scaled.safetensors", 6.27),
                           "vae": (V + "wan_2.1_vae.safetensors", 0.24)},
                          "video", {"ancho": 640, "alto": 640, "fotogramas": 81})

        q5 = variante(10.05, "Q5_K_M")
        q4 = variante(8.99, "Q4_K_M")
        self.assertEqual(generar._familia_memoria(q5)["clave"], "wan-14b")
        self.assertAlmostEqual(gib(q5), 60.3, delta=0.2)
        self.assertAlmostEqual(gib(q4), 57.8, delta=0.2)
        self.assertGreater(gib(q5), gib(q4))
        self.assertEqual(generar._cuantizacion_recurso({"archivo": "GingerLabs_Wan2.2_T2V_A14B_High_Q5_K_M.gguf"}),
                         "q5_k_m")

    def test_h3_video_conserva_su_medida(self):
        r = receta(D + "minimax_h3_fl2va_pruned_int8_convrot.safetensors",
                   {"_modelo": 19.53,
                    "codificador": (T + "qwen3vl_32b_minimax_h3_int8_convrot.safetensors", 25.28),
                    "vae_video": (V + "minimax_h3_video_vae_fp16.safetensors", 4.85),
                    "vae_audio": (V + "minimax_h3_audio_vae_fp32.safetensors", 0.56)},
                   "video", {"ancho": 832, "alto": 480, "fotogramas": 124})
        self.assertEqual(generar._familia_memoria(r)["clave"], "h3-video")
        self.assertAlmostEqual(gib(r), 84.0, delta=0.4)      # 79-84 medidos; se toma el extremo alto

    def test_h3_int4_estimado_por_peso_mantiene_el_trabajo_de_video(self):
        r = receta(D + "minimax_h3_fl2va_pruned_int4_convrot.safetensors",
                   {"_modelo": 10.52,
                    "codificador": (T + "qwen3vl_32b_minimax_h3_int4_convrot.safetensors", 13.97),
                    "vae_video": (V + "minimax_h3_video_vae_fp16.safetensors", 4.85),
                    "vae_audio": (V + "minimax_h3_audio_vae_fp32.safetensors", 0.56)},
                   "video", {"ancho": 832, "alto": 480, "fotogramas": 124})
        self.assertEqual(generar._familia_memoria(r)["clave"], "h3-video")
        self.assertAlmostEqual(gib(r), 60.6, delta=0.5)      # extrapolación de pesos; no medida en MPS
        self.assertAlmostEqual(gib(r) + 16, 76.6, delta=0.5)


class TestEscalado(unittest.TestCase):
    def test_video_escala_con_los_fotogramas(self):
        def need(fotogramas):
            return receta(D + "wan2.2_ti2v_5B_fp16.safetensors",
                          {"_modelo": 9.31, "codificador": (T + "umt5_xxl_fp8_e4m3fn_scaled.safetensors", 6.27),
                           "vae": (V + "wan2.2_vae.safetensors", 1.31)},
                          "video", {"ancho": 1280, "alto": 704, "fotogramas": fotogramas})
        self.assertAlmostEqual(gib(need(121)), 97.9, delta=0.4)     # el defecto oficial: ya no cabe con chats
        self.assertGreater(gib(need(121)), gib(need(49)) + 30)

    def test_imagen_escala_con_los_pixeles(self):
        def need(lado):
            return receta(D + "minimax_h3_fl2va_pruned_int8_convrot.safetensors",
                          {"_modelo": 19.53,
                           "codificador": (T + "qwen3vl_32b_minimax_h3_int8_convrot.safetensors", 25.28),
                           "vae_video": (V + "minimax_h3_video_vae_fp16.safetensors", 4.85)},
                          "imagen", {"ancho": lado, "alto": lado})
        self.assertAlmostEqual(gib(need(2048)), 43.7, delta=1.0)
        self.assertGreater(gib(need(2048)), gib(need(1024)) + 15)

    def test_sin_geometria_se_usa_el_ancla_medida(self):
        r = receta(D + "wan2.2_ti2v_5B_fp16.safetensors",
                   {"_modelo": 9.31, "codificador": (T + "umt5_xxl_fp8_e4m3fn_scaled.safetensors", 6.27),
                    "vae": (V + "wan2.2_vae.safetensors", 1.31)}, "video")
        self.assertAlmostEqual(gib(r), 55.5, delta=0.3)

    def test_las_lora_suman_su_tamano(self):
        base = receta(D + "minimax_h3_fl2va_pruned_int8_convrot.safetensors",
                      {"_modelo": 19.53,
                       "codificador": (T + "qwen3vl_32b_minimax_h3_int8_convrot.safetensors", 25.28),
                       "vae_video": (V + "minimax_h3_video_vae_fp16.safetensors", 4.85)},
                      "imagen", {"ancho": 1024, "alto": 1024},
                      loras=(("loras/huggingface/turbo.safetensors", 1.82),))
        self.assertAlmostEqual(gib(base), 24.8 + 1.82, delta=0.3)


class TestFamiliasSinMedir(unittest.TestCase):
    def test_comfyui_sin_medida_supone_todos_los_pesos_residentes(self):
        r = receta(D + "krea2_turbo_int8_convrot.safetensors",
                   {"_modelo": 12.57, "codificador": (T + "qwen3vl_4b_fp8_scaled.safetensors", 4.88),
                    "vae": (V + "qwen_image_vae.safetensors", 0.24)},
                   "imagen", {"ancho": 1024, "alto": 1024})
        self.assertEqual(generar._familia_memoria(r)["clave"], "sin-medir-imagen")
        self.assertAlmostEqual(gib(r), 28.9, delta=0.4)      # antes 40,1; sigue por encima de los medidos

    def test_se_reconoce_por_la_familia_del_modelo_sin_nombre(self):
        r = {"tipo": "video", "motor_id": "comfyui", "parametros": {},
             "modelo": {"id": "diffusion_models/huggingface/mezcla_propia.safetensors", "familia": "wan22_5b",
                        "bytes": int(9.31 * G)}, "componentes": {}, "loras": []}
        self.assertEqual(generar._familia_memoria(r)["clave"], "wan-5b")

    def test_otro_motor_conserva_su_formula(self):
        r = {"tipo": "imagen", "motor_id": "mflux", "parametros": {},
             "modelo": {"id": "hf:x/flux2-klein", "bytes": 4 * G}, "componentes": {}, "loras": []}
        self.assertIsNone(generar._familia_memoria(r))
        self.assertEqual(generar.necesidad_bytes(r), int(4 * G * 1.6 + 4 * G))   # la de antes, sin cambios

    def test_los_tipos_no_mediados_no_cambian(self):
        r = {"tipo": "audio_voz", "motor_id": "mlx-audio", "parametros": {},
             "modelo": {"id": "hf:x/qwen3tts", "bytes": 4 * G}, "componentes": {}, "loras": []}
        self.assertIsNone(generar._familia_memoria(r))
        self.assertEqual(generar.necesidad_bytes(r), int(4 * G * 1.5 + 2 * G))


class TestCapacidadUsaElCriterio(unittest.TestCase):
    """`capacidad` saca la reserva de generación de `necesidad_bytes`, con los parámetros por defecto."""

    CONTRATO = {
        "plantillas": [
            {"id": "h3-txt2img", "version": 1, "tipo": "imagen", "motor": "comfyui", "requiere_modelo": True,
             "componentes": {"codificador": {}, "vae_video": {}},
             "parametros": {"ancho": {"defecto": 1024}, "alto": {"defecto": 1024}}},
            {"id": "wan22-5b-t2v", "version": 1, "tipo": "video", "motor": "comfyui", "requiere_modelo": True,
             "componentes": {"codificador": {}, "vae": {}},
             "parametros": {"ancho": {"defecto": 1280}, "alto": {"defecto": 704},
                            "fotogramas": {"defecto": 121}}},
        ],
        "recursos": [
            {"id": D + "minimax_h3_fl2va_pruned_int8_convrot.safetensors", "familia": "h3",
             "carpeta": "diffusion_models", "bytes": int(19.53 * G), "plantillas": ["h3-txt2img@v1"]},
            {"id": T + "qwen3vl_32b_minimax_h3_int8_convrot.safetensors", "familia": "h3",
             "carpeta": "text_encoders", "bytes": int(25.28 * G),
             "componente_de": [{"plantilla": "h3-txt2img@v1", "componente": "codificador"}]},
            {"id": V + "minimax_h3_video_vae_fp16.safetensors", "familia": "h3", "carpeta": "vae",
             "bytes": int(4.85 * G), "componente_de": [{"plantilla": "h3-txt2img@v1", "componente": "vae_video"}]},
            {"id": D + "wan2.2_ti2v_5B_fp16.safetensors", "familia": "wan22_5b",
             "carpeta": "diffusion_models", "bytes": int(9.31 * G), "plantillas": ["wan22-5b-t2v@v1"]},
            {"id": T + "umt5_xxl_fp8_e4m3fn_scaled.safetensors", "familia": None,
             "carpeta": "text_encoders", "bytes": int(6.27 * G),
             "componente_de": [{"plantilla": "wan22-5b-t2v@v1", "componente": "codificador"}]},
            {"id": V + "wan2.2_vae.safetensors", "familia": None, "carpeta": "vae",
             "bytes": int(1.31 * G), "componente_de": [{"plantilla": "wan22-5b-t2v@v1", "componente": "vae"}]},
        ],
    }

    def test_reserva_por_familia_con_los_defectos_de_la_plantilla(self):
        reservas = memoria.reservas_generacion(self.CONTRATO)
        self.assertAlmostEqual(reservas["imagen"], 24.8, delta=0.3)   # antes 83,5
        self.assertAlmostEqual(reservas["video"], 97.9, delta=0.4)    # antes 78,6; el defecto son 121 fotogramas


if __name__ == "__main__":
    unittest.main()
