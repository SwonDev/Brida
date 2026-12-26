"""Pruebas del agente sin cargar ningún modelo: extracción de la respuesta y validación (regresiones: con
una plantilla Jinja citada, la primera llave era de la plantilla y no de la respuesta)."""
from __future__ import annotations

import os
import sys
import unittest
from unittest import mock

from pathlib import Path

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)

from gestor_modelos import agente  # noqa: E402


class TestAgente(unittest.TestCase):
    def test_extrae_el_ultimo_objeto_exterior(self):
        texto = '{%- if x %}razono… {"a": 1} y al final {"clave": "x", "mapa": {"off": "a"}}'
        self.assertEqual(agente._extraer_json(texto), {"clave": "x", "mapa": {"off": "a"}})
        self.assertIsNone(agente._extraer_json("sin json"))
        self.assertEqual(agente._extraer_json("<think>{\"no\": 1}</think>{\"si\": 2}"), {"si": 2})

    def test_citar_neutraliza_etiquetas(self):
        self.assertEqual(agente._citar("<think></think><|im_start|>"), "‹think›‹/think›‹|im_start|›")

    def _con_respuesta(self, datos):
        return mock.patch.object(agente, "consultar", side_effect=lambda tarea, pregunta, validar, **k: validar(datos))

    def test_mapa_solo_con_literales_de_la_plantilla(self):
        plantilla = "{% if modo == 'profundo' %}<think>{% elif modo == 'rapido' %}{% endif %}"
        with self._con_respuesta({"clave": "modo", "mapa": {"off": "rapido", "high": "profundo"}}):
            r = agente.mapa_razonamiento(plantilla, ["modo"])
        self.assertEqual(r["mapa"]["off"], "rapido")
        self.assertEqual(r["mapa"]["xhigh"], "profundo")
        with self._con_respuesta({"clave": "modo", "mapa": {"off": "inventado", "high": "profundo"}}):
            self.assertIsNone(agente.mapa_razonamiento(plantilla, ["modo"]))
        with self._con_respuesta({"clave": "otra", "mapa": {"off": "rapido"}}):
            self.assertIsNone(agente.mapa_razonamiento(plantilla, ["modo"]))

    def test_muestreo_con_rangos(self):
        with self._con_respuesta({"temperature": 0.6, "top_p": 0.95, "top_k": 20}):
            self.assertEqual(agente.muestreo_de_ficha("…"), {"temperature": 0.6, "top_p": 0.95, "top_k": 20})
        with self._con_respuesta({"temperature": 7, "top_p": 0.95}):
            self.assertIsNone(agente.muestreo_de_ficha("…"))

    def test_diagnostico_solo_opciones_cerradas(self):
        with self._con_respuesta({"causa": "memoria", "accion": "menos_contexto"}):
            self.assertEqual(agente.diagnosticar("omlx", "mlx", "…")["accion"], "menos_contexto")
        with self._con_respuesta({"causa": "memoria", "accion": "borrar_todo"}):
            self.assertIsNone(agente.diagnosticar("omlx", "mlx", "…"))


if __name__ == "__main__":
    unittest.main()
