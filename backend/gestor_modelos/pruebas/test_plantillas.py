"""Pruebas de plantillas.py con plantillas y `generation_config.json` reales grabados en `fixtures/`:
Qwen3.5-0.8B (`enable_thinking`), Inkling-2-Mini (`reasoning_effort` con ocho literales) y Hy4-flash
(`reasoning_effort` con `no_think`/`high`), más casos sintéticos de los demás estilos.

    cd ~/.local/lib && python3.12 -m unittest discover -s gestor_modelos/pruebas -t.
"""
from __future__ import annotations

import json
import os
import sys
import time
import unittest

from pathlib import Path

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)

from gestor_modelos import plantillas  # noqa: E402

FIXTURES = os.path.join(os.path.dirname(os.path.abspath(__file__)), "fixtures")
OVERRIDES_REALES = os.path.expanduser("~/.gestor-modelos-app/modelos-locales.overrides.json")   # solo lectura


def leer(nombre: str) -> str:
    with open(os.path.join(FIXTURES, nombre), encoding="utf-8") as f:
        return f.read()


class TestSentencias(unittest.TestCase):
    def test_solo_cuenta_lo_que_hay_dentro_de_las_marcas(self):
        plantilla = "a {%- if x -%} b {{ y }} {# {{ no }} #} {{- z -}} {% abierta"
        self.assertEqual(plantillas._codigo(plantilla), " if x \n y \n z ")

    def test_miles_de_marcas_sin_cerrar_no_paran_la_lectura(self):
        for marca in ("{", "{{", "{%", "{#", "{%{{{#"):
            with self.subTest(marca=marca):
                inicio = time.perf_counter()
                plantillas.controles_desconocidos(marca * (256 * 1024 // len(marca)))
                self.assertLess(time.perf_counter() - inicio, 3)


    def test_miles_de_comillas_y_nombres_no_paran_la_lectura(self):
        for relleno in ('"\\"' * 20_000, "'\\'" * 20_000, "a" * 40_000, " ".join(f"think{i}" for i in range(20_000))):
            with self.subTest(relleno=relleno[:12]):
                inicio = time.perf_counter()
                plantillas.controles_desconocidos("{{ " + relleno + " }}")
                plantillas.razonamiento_plantilla("{{ reasoning_effort " + relleno + " }}")
                self.assertLess(time.perf_counter() - inicio, 3)

    def test_los_textos_entrecomillados_se_separan_del_codigo(self):
        for codigo, esperado in ((r"""x == 'a' or y == "b\"c" """, ('x == "" or y == "" ', ["a", r'b\"c'])),
                                 ("""no 'se cierra "esto" sí""", ("""no 'se cierra "" sí""", ["esto"])),
                                 ("sin comillas", ("sin comillas", []))):
            with self.subTest(codigo=codigo):
                self.assertEqual(plantillas._separar_literales(codigo), esperado)


class TestRazonamiento(unittest.TestCase):
    def test_qwen35_enable_thinking(self):
        r = plantillas.razonamiento_plantilla(leer("plantilla_qwen35.jinja"))
        self.assertEqual(r["clave"], "enable_thinking")
        self.assertEqual(r["mapa"], {"off": False, "none": False, "minimal": False, "low": True, "medium": True,
                                     "high": True, "xhigh": True, "max": True})
        self.assertEqual(plantillas.controles_desconocidos(leer("plantilla_qwen35.jinja")), [])

    def test_inkling_usa_los_literales_de_la_plantilla(self):
        t = leer("plantilla_inkling2.jinja")
        r = plantillas.razonamiento_plantilla(t)
        self.assertEqual(r["clave"], "reasoning_effort")
        self.assertEqual(r["mapa"], {"off": "none", "none": "none", "minimal": "minimal", "low": "low",
                                     "medium": "medium", "high": "high", "xhigh": "xhigh", "max": "max"})
        self.assertEqual(plantillas.controles_desconocidos(t), [])

    def test_hy4_solo_no_think_y_high_asigna_el_nivel_mas_cercano(self):
        t = leer("plantilla_hy4_flash.jinja")
        r = plantillas.razonamiento_plantilla(t)
        self.assertEqual(r["clave"], "reasoning_effort")
        self.assertEqual(r["mapa"], {"off": "no_think", "none": "no_think", "minimal": "no_think", "low": "high",
                                     "medium": "high", "high": "high", "xhigh": "high", "max": "high"})
        self.assertEqual(plantillas.controles_desconocidos(t), ["preserved_thinking"])

    def test_gpt_oss_reenvia_el_valor_y_usa_la_escala_estandar(self):
        """Plantilla real de openai/gpt-oss-20b: su único literal es el «medium» por defecto, no un conjunto cerrado."""
        t = leer("plantilla_gptoss20b.jinja")
        self.assertEqual(plantillas.razonamiento_plantilla(t),
                         {"clave": "reasoning_effort", "mapa": {"off": "low", "none": "low", "minimal": "low", "low": "low",
                                                                "medium": "medium", "high": "high", "xhigh": "high", "max": "high"}})
        self.assertEqual(plantillas.controles_desconocidos(t), [])

    def test_un_literal_ajeno_no_contamina_el_mapa(self):
        t = ("{% if tool_choice == 'none' %}x{% endif %}"
             "{% if reasoning_effort == 'low' %}a{% elif reasoning_effort == 'high' %}b{% endif %}")
        self.assertEqual(plantillas.razonamiento_plantilla(t)["mapa"]["off"], "low")
        self.assertNotIn("none", set(plantillas.razonamiento_plantilla(t)["mapa"].values()))

    @unittest.skipUnless(os.path.exists(OVERRIDES_REALES), "no hay overrides reales que comparar")
    def test_coincide_con_los_mapas_reales_en_uso(self):
        with open(OVERRIDES_REALES, encoding="utf-8") as f:
            reales = json.load(f)
        propios = {
            "sensenova-loop-9b": plantillas.razonamiento_plantilla(leer("plantilla_qwen35.jinja")),
            "qwen3.8-flash-next": plantillas.razonamiento_plantilla(leer("plantilla_qwen35.jinja")),
            "inkling-2-mini": plantillas.razonamiento_plantilla(leer("plantilla_inkling2.jinja")),
            "hy4-flash": plantillas.razonamiento_plantilla(leer("plantilla_hy4_flash.jinja")),
        }
        # Diferencias conocidas y justificadas: la plantilla de Inkling acepta «max» literal (el override lo manda a
        # «xhigh», que equivale a 0,99); la de Hy4 en safetensors solo admite no_think/high, mientras el override
        # (para el GGUF) manda «low» a «low».
        excepciones = {"inkling-2-mini": {"max"}, "hy4-flash": {"low"}}
        comparados = 0
        for nombre, mio in propios.items():
            real = (reales.get(nombre) or {}).get("razonamiento_plantilla")
            if real is None:
                continue
            comparados += 1
            self.assertEqual(mio["clave"], real["clave"], nombre)
            for nivel, valor in real["mapa"].items():
                if nivel not in excepciones.get(nombre, set()):
                    self.assertEqual(mio["mapa"][nivel], valor, f"{nombre}:{nivel}")
        self.assertGreaterEqual(comparados, 2)

    def test_otros_booleanos(self):
        for clave in ("thinking", "enable_reasoning", "enable_thinking"):
            with self.subTest(clave=clave):
                t = "{%- if " + clave + " is defined and " + clave + " %}<think>{%- endif %}"
                r = plantillas.razonamiento_plantilla(t)
                self.assertEqual(r["clave"], clave)
                self.assertIs(r["mapa"]["off"], False)
                self.assertIs(r["mapa"]["high"], True)

    def test_reasoning_effort_parcial_y_sin_literales(self):
        t = "{% if reasoning_effort == 'low' %}a{% elif reasoning_effort == 'high' %}b{% endif %}"
        m = plantillas.razonamiento_plantilla(t)["mapa"]
        self.assertEqual(m, {"off": "low", "none": "low", "minimal": "low", "low": "low", "medium": "high",
                             "high": "high", "xhigh": "high", "max": "high"})
        sin_literales = "<|start|>system<|message|>Reasoning: {{ reasoning_effort | default('x') }}"
        r = plantillas.razonamiento_plantilla(sin_literales)
        self.assertEqual(r["clave"], "reasoning_effort")
        self.assertEqual(set(r["mapa"].values()), {"low", "medium", "high"})

    def test_reasoning_effort_prevalece_sobre_el_booleano(self):
        t = "{% if enable_thinking %}x{% endif %}{% if reasoning_effort == 'medium' %}y{% endif %}"
        self.assertEqual(plantillas.razonamiento_plantilla(t)["clave"], "reasoning_effort")

    def test_no_reconoce_lo_que_no_es_una_variable(self):
        for t in ["Texto fijo con enable_thinking y reasoning_effort sin Jinja",
                  "{# enable_thinking #}{{ messages }}",
                  "{{ 'enable_thinking' }}{{ \"reasoning_effort\" }}",
                  "{% for m in messages %}{{ m.thinking }}{% endfor %}",
                  "{% set preserved_thinking = true %}{{ preserved_thinking }}", "", None]:
            with self.subTest(t=t):
                self.assertIsNone(plantillas.razonamiento_plantilla(t))

    def test_controles_desconocidos(self):
        t = ("{% set reasoning_content = m.reasoning_content %}{% for think in xs %}{{ think }}{% endfor %}"
             "{{ m.thinking }}{% if thinking_budget is defined %}{{ thinking_budget }}{% endif %}"
             "{{ effort_hint }}{{ 'reasoning_x' }}{% if enable_thinking %}{% endif %}")
        self.assertEqual(plantillas.controles_desconocidos(t), ["thinking_budget", "effort_hint"])
        self.assertEqual(plantillas.controles_desconocidos(""), [])


class TestMuestreo(unittest.TestCase):
    def test_generation_config_reales(self):
        qwen3 = json.loads(leer("gen_qwen3_0_6b.json"))
        self.assertEqual(plantillas.muestreo(qwen3), {"temperature": 0.6, "top_p": 0.95, "top_k": 20})
        hy4 = json.loads(leer("gen_hy4_flash.json"))
        self.assertEqual(plantillas.muestreo(hy4), {"temperature": 0.9, "top_p": 1})        # top_k -1 = desactivado
        self.assertEqual(plantillas.muestreo(json.loads(leer("gen_inkling2.json"))), {"temperature": 1.0})

    def test_metadatos_gguf(self):
        meta = {"general.sampling.temp": 0.7, "general.sampling.top_p": 0.8, "general.sampling.top_k": 40.0,
                "general.sampling.min_p": 0.05, "general.sampling.penalty_repeat": 1.1,
                "general.sampling.sequence": "temperature;top_k", "general.architecture": "qwen3"}
        self.assertEqual(plantillas.muestreo_gguf(meta),
                         {"temperature": 0.7, "top_p": 0.8, "top_k": 40, "min_p": 0.05, "repetition_penalty": 1.1})
        self.assertEqual(plantillas.muestreo_gguf({"general.sampling.temp": 0.5, "general.sampling.top_k": -1}),
                         {"temperature": 0.5})
        self.assertEqual(plantillas.muestreo_gguf({}), {})
        self.assertEqual(plantillas.muestreo_gguf(None), {})

    def test_valores_raros(self):
        self.assertEqual(plantillas.muestreo({"temperature": 0.7, "min_p": 0.05, "repetition_penalty": 1.1,
                                              "top_k": 40.0, "do_sample": True, "eos_token_id": 1}),
                         {"temperature": 0.7, "min_p": 0.05, "repetition_penalty": 1.1, "top_k": 40})
        self.assertEqual(plantillas.muestreo({"temperature": True, "top_p": "0.9", "top_k": 0, "min_p": 2,
                                              "repetition_penalty": float("nan")}), {})
        self.assertEqual(plantillas.muestreo({}), {})
        self.assertEqual(plantillas.muestreo(None), {})


if __name__ == "__main__":
    unittest.main()
