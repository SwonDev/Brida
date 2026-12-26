"""Contrato de las métricas por respuesta del servicio VLM.

Sin mlx ni modelos: el ejecutor se importa solo para su función pura `metricas_de`.
Los valores esperados son los del motor escritos a mano, no la misma lógica.
"""

import unittest

from gestor_modelos import vlm_servicio_ejecutor as ejecutor


class _Salida:
    """Objeto con la forma que devuelve mlx-vlm por cada generación."""

    def __init__(self, **campos):
        self.__dict__.update(campos)


class MetricasDelMotor(unittest.TestCase):
    def test_publica_decodificacion_prefill_entrada_salida_y_memorias(self):
        salida = _Salida(
            generation_tokens=312,
            generation_tps=38.24,
            prompt_tokens=1200,
            prompt_tps=412.66,
        )
        metricas = ejecutor.metricas_de(
            salida, generacion_s=8.4, memoria_modelo_gib=5.11, pico_gib=1.6
        )
        self.assertEqual(
            metricas,
            {
                "tokens": 312,
                "tok_s": 38.2,
                "prefill_tok_s": 412.7,
                "prompt_tokens": 1200,
                "generacion_s": 8.4,
                "memoria_modelo_gib": 5.11,
                "pico_gib": 1.6,
            },
        )

    def test_una_cifra_que_el_motor_no_da_queda_sin_valor(self):
        salida = _Salida(generation_tokens=3, generation_tps=12.0)
        metricas = ejecutor.metricas_de(
            salida, generacion_s=0.5, memoria_modelo_gib=None, pico_gib=None
        )
        self.assertIsNone(metricas["prefill_tok_s"])
        self.assertIsNone(metricas["prompt_tokens"])
        self.assertIsNone(metricas["memoria_modelo_gib"])
        self.assertIsNone(metricas["pico_gib"])
        self.assertEqual(metricas["tok_s"], 12.0)

    def test_velocidad_cero_no_se_publica_como_medida(self):
        salida = _Salida(generation_tokens=0, generation_tps=0.0, prompt_tokens=8, prompt_tps=0.0)
        metricas = ejecutor.metricas_de(
            salida, generacion_s=0.1, memoria_modelo_gib=1.0, pico_gib=1.0
        )
        self.assertIsNone(metricas["tok_s"])
        self.assertIsNone(metricas["prefill_tok_s"])


if __name__ == "__main__":
    unittest.main()
