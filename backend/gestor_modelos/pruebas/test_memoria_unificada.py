"""Memoria unificada en el backend.

`bytes_mps` es la misma cifra que usa `necesidad_bytes` (fp8 en ComfyUI se carga doble en MPS), `factor_pesos` y
`familia_memoria` se publican para que la app aplique la fórmula calibrada, y `cabe_ahora` se calcula también para
imagen (antes solo para vídeo). Sin disco ni red: el inventario es un diccionario y la memoria se simula.
"""
from __future__ import annotations

import unittest
from unittest import mock

G = 1024 ** 3


class TestR403MemoriaUnificada(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import generar
        self.g = generar

    def test_bytes_en_mps_dobla_fp8_solo_en_comfyui(self):
        fp8 = {"id": "checkpoints/modelo_fp8_scaled.safetensors", "bytes": G}
        self.assertEqual(self.g._bytes_en_mps(fp8, "comfyui"), 2 * G)
        self.assertEqual(self.g._bytes_en_mps(fp8, "mflux"), G)
        self.assertEqual(self.g._bytes_en_mps({"id": "checkpoints/modelo_fp16.safetensors", "bytes": G}, "comfyui"), G)
        self.assertEqual(self.g._bytes_en_mps(None), 0)

    def test_necesidad_usa_el_mismo_calculo_de_bytes_en_mps(self):
        # Invariante: en ComfyUI un fp8 de B bytes ocupa en MPS lo mismo que un fp16 de 2B; en MLX (mflux) no se dobla.
        def receta(motor, modelo_id, bytes_modelo):
            return {"tipo": "video", "motor_id": motor,
                    "modelo": {"id": modelo_id, "bytes": bytes_modelo},
                    "componentes": {"vae": {"id": "vae.safetensors", "bytes": G}}, "loras": [], "parametros": {}}
        self.assertEqual(self.g.necesidad_bytes(receta("comfyui", "modelo_fp8.safetensors", 10 * G)),
                         self.g.necesidad_bytes(receta("comfyui", "modelo_fp16.safetensors", 20 * G)))
        self.assertEqual(self.g.necesidad_bytes(receta("mflux", "modelo_fp8.safetensors", 10 * G)),
                         self.g.necesidad_bytes(receta("mflux", "modelo_fp16.safetensors", 10 * G)))
        self.assertGreater(self.g.necesidad_bytes(receta("comfyui", "modelo_fp8.safetensors", 10 * G)),
                           self.g.necesidad_bytes(receta("mflux", "modelo_fp8.safetensors", 10 * G)))

    def test_inventario_publica_bytes_mps_factor_familia_y_cabe_en_imagen(self):
        plantilla = {"id": "prueba-imagen", "version": 1, "tipo": "imagen", "motor": "comfyui",
                     "componentes": {}, "plantillas": []}
        inventario = [
            {"id": "checkpoints/prueba_fp8_scaled.safetensors", "carpeta": "checkpoints", "motor": "comfyui",
             "nombre": "prueba_fp8_scaled.safetensors", "archivo": "prueba_fp8_scaled.safetensors",
             "bytes": 6 * G, "plantillas": ["prueba-imagen@v1"], "origen": "huggingface", "base": None,
             "familia": None},
        ]
        from gestor_modelos import generar_recursos
        with mock.patch.object(generar_recursos, "memoria_suficiente", return_value=(False, "prueba")) as mem:
            self.g._enriquecer(inventario, [plantilla])
        self.assertEqual(inventario[0]["bytes_mps"], 12 * G)
        requisitos = inventario[0]["requisitos"]
        self.assertTrue(mem.called, "cabe_ahora debe calcularse también para imagen")
        self.assertFalse(requisitos["cabe_ahora"])
        self.assertEqual(requisitos["motivo_cabe"], "prueba")
        self.assertIn("factor_pesos", requisitos)
        self.assertIn("familia_memoria", requisitos)

    def test_cabe_ahora_se_calcula_una_vez_por_cifra(self):
        plantilla = {"id": "prueba-imagen", "version": 1, "tipo": "imagen", "motor": "comfyui",
                     "componentes": {}, "plantillas": []}
        base = {"carpeta": "checkpoints", "motor": "comfyui", "bytes": 6 * G, "plantillas": ["prueba-imagen@v1"],
                "origen": "huggingface", "base": None, "familia": None}
        inventario = [
            {**base, "id": f"checkpoints/prueba_{n}.safetensors", "nombre": f"prueba_{n}.safetensors",
             "archivo": f"prueba_{n}.safetensors"} for n in ("a", "b", "c")
        ]
        from gestor_modelos import generar_recursos
        with mock.patch.object(generar_recursos, "memoria_suficiente", return_value=(True, "ok")) as mem:
            self.g._enriquecer(inventario, [plantilla])
        self.assertEqual(mem.call_count, 1, "las tres recetas iguales comparten una sola lectura de memoria")
        self.assertTrue(all(r["requisitos"]["cabe_ahora"] for r in inventario))

    def test_requisitos_por_plantilla_no_mezclan_plantillas_del_mismo_recurso(self):
        # Un recurso con dos plantillas (imagen y otra) publica el veredicto de cada una; la app lee el suyo.
        ok = {"id": "prueba-a", "version": 1, "tipo": "imagen", "motor": "comfyui", "componentes": {}, "plantillas": []}
        falta = {"id": "prueba-b", "version": 1, "tipo": "imagen", "motor": "comfyui",
                 "componentes": {"codificador": {"carpeta": "text_encoders", "familia": "no-instalada"}},
                 "plantillas": []}
        inventario = [
            {"id": "checkpoints/prueba_doble.safetensors", "carpeta": "checkpoints", "motor": "comfyui",
             "nombre": "prueba_doble.safetensors", "archivo": "prueba_doble.safetensors", "bytes": 6 * G,
             "plantillas": ["prueba-a@v1", "prueba-b@v1"], "origen": "huggingface", "base": None, "familia": None},
        ]
        from gestor_modelos import generar_recursos
        with mock.patch.object(generar_recursos, "memoria_suficiente", return_value=(True, "ok")):
            self.g._enriquecer(inventario, [ok, falta])
        publicados = inventario[0]["requisitos_por_plantilla"]
        self.assertEqual(set(publicados), {"prueba-a", "prueba-b"})
        self.assertTrue(publicados["prueba-a"]["cabe_ahora"])
        self.assertFalse(publicados["prueba-b"]["cabe_ahora"])
        self.assertEqual(publicados["prueba-b"]["motivo_cabe"], "faltan componentes: codificador")
        # `requisitos` sigue siendo la primera plantilla, como antes (compatibilidad con la app antigua).
        self.assertEqual(inventario[0]["requisitos"], publicados["prueba-a"])


if __name__ == "__main__":
    unittest.main()
