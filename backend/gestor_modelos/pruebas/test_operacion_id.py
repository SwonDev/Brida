"""Correlación en la frontera app_api → trabajos."""
import io
import json
import unittest
from unittest.mock import patch

from gestor_modelos import app_api, app_api_frontera, trabajos


class TestOperacionIDR509(unittest.TestCase):
    def test_crea_id_devuelve_y_propaga_a_trabajo(self):
        def despachar(argv, stdin):
            entrada = json.loads(stdin.read())
            self.assertNotIn("operacion_id", entrada)
            trabajo = trabajos.registrar("generar", {"modelo": "fixture"})
            self.assertEqual(trabajo["meta"]["operacion_id"], id_esperado)
            return {"estado": "ok"}

        id_esperado = "0123456789abcdef"
        with patch.object(app_api_frontera, "_despachar_sin_operacion", side_effect=despachar):
            salida = app_api.despachar(
                ["generar", "--json-stdin"],
                io.StringIO(json.dumps({"operacion_id": id_esperado, "modelo": "fixture"})),
            )
        self.assertEqual(salida["operacion_id"], id_esperado)

    def test_orden_json_sin_stdin_no_se_bloquea_y_devuelve_id(self):
        def despachar(argv, stdin):
            self.assertIsNone(stdin)
            return {"estado": "ok"}

        with patch.object(app_api_frontera, "_despachar_sin_operacion", side_effect=despachar):
            salida = app_api.despachar(
                ["modelo", "cargar", "fixture", "--json"], io.StringIO("")
            )
        self.assertRegex(salida["operacion_id"], r"^[0-9a-f]{16}$")
        self.assertIn("version_contrato", salida)
        self.assertIsNone(salida["error"])

    def test_planificar_posicional_devuelve_id_para_ejecutar_la_misma_cadena(self):
        id_esperado = "abcdef0123456789"

        def despachar(argv, stdin):
            entrada = json.loads(argv[1])
            self.assertNotIn("operacion_id", entrada)
            return {"estado": "listo", "plan_id": "p-demo"}

        with patch.object(app_api_frontera, "_despachar_sin_operacion", side_effect=despachar):
            salida = app_api.despachar(
                ["planificar", json.dumps({"origen": "hf", "repo": "demo/modelo",
                                           "operacion_id": id_esperado}), "--json"]
            )
        self.assertEqual(salida["operacion_id"], id_esperado)
        self.assertIsNone(salida["error"])
        self.assertEqual(salida["version_contrato"], 1)

    def test_id_invalido_se_rechaza_antes_de_lanzar_orden(self):
        with patch.object(app_api_frontera, "_despachar_sin_operacion") as ejecutar:
            salida = app_api.despachar(
                ["generar", "--json-stdin"], io.StringIO('{"operacion_id":"invalido"}')
            )
        ejecutar.assert_not_called()
        self.assertEqual(salida["estado"], "error")
        self.assertEqual(salida["error"]["codigo"], "entrada")


if __name__ == "__main__":
    unittest.main()
