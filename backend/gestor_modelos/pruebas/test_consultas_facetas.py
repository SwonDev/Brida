"""Parser de consultas en lenguaje natural hacia facetas: pruebas unitarias.

Sin red ni estado: el parser es una función pura (decisión de diseño de consultas_facetas).
"""
from __future__ import annotations

import time
import unittest

from gestor_modelos import consultas_facetas


class TestAnalizar(unittest.TestCase):
    def test_moe_de_qwen_en_mlx_que_quepa(self):
        a = consultas_facetas.analizar("MoE de Qwen en MLX que quepa")
        self.assertEqual(a["facetas"], {"moe": True, "cabe": True, "fabricante": "qwen", "formato": "mlx"})
        self.assertEqual(a["texto_libre"], "")
        self.assertEqual(a["avisos"], [])

    def test_llama_en_gguf_que_quepa(self):
        a = consultas_facetas.analizar("Llama en GGUF que quepa")
        self.assertEqual(a["facetas"].get("formato"), "gguf")
        self.assertEqual(a["facetas"].get("fabricante"), "meta")
        self.assertEqual(a["facetas"].get("cabe"), True)

    def test_vision_en_mlx_8bit(self):
        a = consultas_facetas.analizar("vision en MLX 8bit")
        self.assertEqual(a["facetas"].get("formato"), "mlx")
        self.assertEqual(a["facetas"].get("modalidad"), "vision")
        self.assertEqual(a["facetas"].get("cuantizacion"), "8bit")

    def test_video_es_modalidad_video(self):
        for consulta in ("modelos de vídeo", "modelos de video", "vídeos de Wan"):
            a = consultas_facetas.analizar(consulta)
            self.assertEqual(a["facetas"].get("modalidad"), "video", consulta)
            self.assertNotIn("vídeo", a["texto_libre"].lower())

    def test_termino_dominio_no_reconocido_avisa(self):
        a = consultas_facetas.analizar("modelos de hf")
        self.assertIn("no reconocido: hf", a["avisos"])
        a = consultas_facetas.analizar("modelos de hugging face")
        self.assertIn("no reconocido: hugging face", a["avisos"])

    def test_cabe_30b_moe_4bit(self):
        a = consultas_facetas.analizar("cabe 30B MoE 4bit")
        self.assertEqual(a["facetas"].get("moe"), True)
        self.assertEqual(a["facetas"].get("cabe"), True)
        self.assertEqual(a["facetas"].get("cuantizacion"), "4bit")
        self.assertEqual(a["facetas"].get("parametros_totales"), {"min": 30e9})

    def test_denso_y_params(self):
        a = consultas_facetas.analizar("denso de 7B")
        self.assertEqual(a["facetas"].get("moe"), False)
        self.assertEqual(a["facetas"].get("parametros_totales"), {"min": 7e9})

    def test_no_denso_es_moe_negacion(self):
        # «No denso» niega al denso → MoE, no denso (antes da moe=false, invertido).
        self.assertEqual(consultas_facetas.analizar("modelo no denso")["facetas"].get("moe"), True)
        self.assertEqual(consultas_facetas.analizar("modelo sin denso")["facetas"].get("moe"), True)

    def test_densos_plural_es_denso(self):
        # El plural «densos/densas» es denso (no MoE).
        self.assertEqual(consultas_facetas.analizar("densos")["facetas"].get("moe"), False)
        self.assertEqual(consultas_facetas.analizar("modelos densas")["facetas"].get("moe"), False)

    def test_tamano_simbolos_respetan_direccion(self):
        # Los símbolos >, ≥, <, ≤ casan (nunca con \b previo) — «≥»/«≤»/«<»/«>»
        self.assertEqual(consultas_facetas.analizar("modelos ≥ 20 GB")["facetas"]["tamano_gib"]["min"], 18.626)
        self.assertEqual(consultas_facetas.analizar("modelos > 20 GB")["facetas"]["tamano_gib"]["min"], 18.626)
        self.assertEqual(consultas_facetas.analizar("modelos ≤ 20 GB")["facetas"]["tamano_gib"]["max"], 18.626)
        self.assertEqual(consultas_facetas.analizar("modelos < 20 GB")["facetas"]["tamano_gib"]["max"], 18.626)

    def test_varios_motores_no_se_mezclan(self):
        a = consultas_facetas.analizar("qwen con llamacpp")
        self.assertEqual(a["facetas"].get("motor"), "llamacpp")
        self.assertEqual(a["facetas"].get("fabricante"), "qwen")

    def test_consulta_sin_familias_no_inventa_facetas(self):
        a = consultas_facetas.analizar("un monólogo sin datos")
        self.assertEqual(a["facetas"], {})
        self.assertEqual(a["avisos"], [])

    def test_licencia_desconocida_deja_aviso(self):
        a = consultas_facetas.analizar("licencia llms en mlx")
        self.assertNotIn("licencia", a["facetas"])
        self.assertTrue(a["avisos"])

    def test_vacio_no_rompe_y_no_inventa(self):
        self.assertEqual(consultas_facetas.analizar("")["facetas"], {})
        self.assertEqual(consultas_facetas.analizar("  ")["facetas"], {})

    def test_texto_libre_se_conserva(self):
        a = consultas_facetas.analizar("modelo de álgebra")
        self.assertEqual(a["facetas"], {})
        self.assertEqual(a["texto_libre"], "modelo álgebra")


class TestReglaNegacionYTamano(unittest.TestCase):
    """Negaciones y direcciones de tamaño."""

    def test_moe_negacion(self):
        self.assertEqual(consultas_facetas.analizar("modelos no MoE en GGUF")["facetas"].get("moe"), False)
        self.assertEqual(consultas_facetas.analizar("modelos sin mezcla de expertos")["facetas"].get("moe"), False)

    def test_cabe_negacion(self):
        self.assertEqual(consultas_facetas.analizar("modelos que no quepan en GGUF")["facetas"].get("cabe"), False)
        self.assertEqual(consultas_facetas.analizar("Qwen en MLX que no quepa")["facetas"].get("cabe"), False)

    def test_tamano_hacia_min(self):
        self.assertEqual(consultas_facetas.analizar("modelos de más de 20 GB")["facetas"]["tamano_gib"], {"min": 18.626, "max": None})
        self.assertEqual(consultas_facetas.analizar("sobre 20 GB")["facetas"]["tamano_gib"], {"min": 18.626, "max": None})

    def test_tamano_hacia_max(self):
        self.assertEqual(consultas_facetas.analizar("hasta 20 GB")["facetas"]["tamano_gib"], {"min": None, "max": 18.626})
        self.assertEqual(consultas_facetas.analizar("menos de 20 GB")["facetas"]["tamano_gib"], {"min": None, "max": 18.626})

    def test_tamaño_sin_dirección_no_inventa(self):
        a = consultas_facetas.analizar("modelos de 20 GB")
        self.assertNotIn("tamano_gib", a["facetas"])
        self.assertEqual(a["texto_libre"], "modelos 20 gb")


class TestMotorAntesQueFabricante(unittest.TestCase):
    """Motor primero, luego formato/fabricante."""

    def test_llama_cpp_consume_llama_y_no_finge_meta(self):
        a = consultas_facetas.analizar("llama.cpp en GGUF")
        self.assertEqual(a["facetas"].get("motor"), "llamacpp")
        self.assertEqual(a["facetas"].get("formato"), "gguf")
        self.assertNotIn("fabricante", a["facetas"])

    def test_mlx_audio_es_motor_no_formato(self):
        a = consultas_facetas.analizar("MLX Audio")
        self.assertEqual(a["facetas"].get("motor"), "mlx-audio")
        self.assertNotIn("formato", a["facetas"])

    def test_omlx_es_motor_distinto_de_mlx(self):
        a = consultas_facetas.analizar("modelo en omlx")
        self.assertEqual(a["facetas"].get("motor"), "omlx")
        self.assertNotIn("formato", a["facetas"])


class TestAliasesPorToken(unittest.TestCase):
    """Alias por tokens (Qwen3, Llama3.2) y sin falsos positivos."""

    def test_qwen3_y_qwen2_5(self):
        self.assertEqual(consultas_facetas.analizar("Qwen3 en GGUF")["facetas"].get("fabricante"), "qwen")
        self.assertEqual(consultas_facetas.analizar("Qwen2.5-7B en GGUF")["facetas"].get("fabricante"), "qwen")

    def test_llama_3_2(self):
        self.assertEqual(consultas_facetas.analizar("llama3.2 en GGUF")["facetas"].get("fabricante"), "meta")

    def test_no_falsos_positivos(self):
        # «Hyperion» no es «hy»/tencent; «swanlake» no es «wan»/alibaba
        self.assertNotIn("fabricante", consultas_facetas.analizar("Hyperion en GGUF")["facetas"])
        self.assertNotIn("fabricante", consultas_facetas.analizar("swanlake-13b en GGUF")["facetas"])


class TestEtiquetasDe(unittest.TestCase):
    def test_etiquetas_de_una_consulta_completa(self):
        a = consultas_facetas.analizar("MoE de Qwen en MLX que quepa")
        etiquetas = consultas_facetas.etiquetas_de(a["facetas"])
        self.assertEqual(len(etiquetas), 4)
        self.assertTrue(any("Qwen" in e or "qwen" in e.lower() for e in etiquetas))
        self.assertTrue(any("MLX" in e for e in etiquetas))
        self.assertTrue(any("MoE" in e for e in etiquetas))
        self.assertTrue(any("cabe" in e for e in etiquetas))

    def test_etiquetas_de_facetas_vacias_es_vacia(self):
        self.assertEqual(consultas_facetas.etiquetas_de({}), [])


class TestAplicarFiltro(unittest.TestCase):
    def _doc(self, **kw):
        base = {
            "formato": "mlx", "moe": True, "cabe": True, "fabricante": "qwen",
            "modalidad": "vision", "motor": "omlx", "tamano_gib": 12.5,
            "cuantizacion": "q4_k_m", "licencia": "apache-2.0", "contexto": 131072,
            "parametros_totales": 30e9, "parametros_activos": 3.5e9,
        }
        base.update(kw)
        return base

    def test_sin_facetas_todo_cabe(self):
        self.assertTrue(consultas_facetas.aplicar_filtro({}, None))
        self.assertTrue(consultas_facetas.aplicar_filtro(None, None))

    def test_moe_exacto(self):
        doc = self._doc(moe=True)
        self.assertTrue(consultas_facetas.aplicar_filtro({"moe": True}, doc))
        self.assertFalse(consultas_facetas.aplicar_filtro({"moe": False}, doc))
        self.assertFalse(consultas_facetas.aplicar_filtro({"moe": True}, self._doc(moe=None)))

    def test_cabe_exacto_true(self):
        self.assertTrue(consultas_facetas.aplicar_filtro({"cabe": True}, self._doc(cabe=True)))
        self.assertFalse(consultas_facetas.aplicar_filtro({"cabe": True}, self._doc(cabe=None)))
        self.assertFalse(consultas_facetas.aplicar_filtro({"cabe": True}, self._doc(cabe=False)))

    def test_fabricante_formato_modalidad_motor_licencia_exactos(self):
        doc = self._doc()
        for clave, valor in (("fabricante", "qwen"), ("formato", "mlx"), ("modalidad", "vision"),
                             ("motor", "omlx"), ("licencia", "apache-2.0")):
            self.assertTrue(consultas_facetas.aplicar_filtro({clave: valor}, doc), clave)
        self.assertFalse(consultas_facetas.aplicar_filtro({"fabricante": "meta"}, doc))
        self.assertFalse(consultas_facetas.aplicar_filtro({"formato": "gguf"}, doc))

    def test_tamano_gib_min_max_y_ausente(self):
        doc = self._doc(tamano_gib=12.5)
        self.assertTrue(consultas_facetas.aplicar_filtro({"tamano_gib": {"max": 16.0}}, doc))
        self.assertFalse(consultas_facetas.aplicar_filtro({"tamano_gib": {"min": 16.0}}, doc))
        self.assertFalse(consultas_facetas.aplicar_filtro({"tamano_gib": {"max": 10.0}}, doc))
        self.assertFalse(consultas_facetas.aplicar_filtro({"tamano_gib": {"max": 10.0}}, self._doc(tamano_gib=None)))

    def test_parametros_totales_min(self):
        doc = self._doc(parametros_totales=30e9)
        self.assertTrue(consultas_facetas.aplicar_filtro({"parametros_totales": {"min": 20e9}}, doc))
        self.assertFalse(consultas_facetas.aplicar_filtro({"parametros_totales": {"min": 40e9}}, doc))
        self.assertFalse(consultas_facetas.aplicar_filtro({"parametros_totales": {"min": 1e9}}, self._doc(parametros_totales=None)))

    def test_cuantizacion_exacto_y_ausente(self):
        self.assertTrue(consultas_facetas.aplicar_filtro({"cuantizacion": "q4_k_m"}, self._doc(cuantizacion="q4_k_m")))
        self.assertFalse(consultas_facetas.aplicar_filtro({"cuantizacion": "q4_k_m"}, self._doc(cuantizacion="q8_0")))
        self.assertFalse(consultas_facetas.aplicar_filtro({"cuantizacion": "q4_k_m"}, self._doc(cuantizacion=None)))

    def test_doc_none_es_falso_con_facetas(self):
        self.assertFalse(consultas_facetas.aplicar_filtro({"formato": "mlx"}, None))


class TestLatencia(unittest.TestCase):
    """El parser debe ser barato (se ejecuta en cada buscar())."""

    def test_parser_acotado(self):
        consultas = [
            "MoE de Qwen en MLX que quepa",
            "Llama en GGUF que quepa",
            "vision en MLX 8bit",
            "cabe 30B MoE 4bit",
            "modelo de álgebra",
        ]
        n = 200
        inicio = time.perf_counter()
        for i in range(n):
            consultas_facetas.analizar(consultas[i % len(consultas)])
        por_consulta = (time.perf_counter() - inicio) / n
        self.assertLess(por_consulta, 0.005, f"parser: {por_consulta * 1000:.3f} ms por consulta")


if __name__ == "__main__":
    unittest.main()
