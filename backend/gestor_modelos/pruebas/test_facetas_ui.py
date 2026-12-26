"""Contrato de «facetas_filtros» y «recuentos» en la búsqueda semántica (borrador).

Importa el paquete del propio borrador (no la lib viva) y exige GESTOR_PRUEBA para
aislar el estado: sin él, la batería se niega a correr.
"""
from __future__ import annotations

import os
import sys
import unittest

_RAIZ_BORRADOR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
if not os.environ.get("GESTOR_PRUEBA"):
    raise SystemExit("GESTOR_PRUEBA vacío: se niega a correr sin aislamiento")
sys.path.insert(0, _RAIZ_BORRADOR)

from gestor_modelos import busqueda_semantica, rutas, util  # noqa: E402

CATALOGO_PRUEBA = {
    "modelo-mlx": {"motor": "omlx", "contexto": 262144, "vision": True, "origen": "override",
                   "pesos_gib": 87.0, "descripcion": "Modelo de prueba MLX con visión"},
    "modelo-gguf": {"motor": "llamacpp", "contexto": 131072, "vision": False, "origen": "override",
                    "pesos_gib": 12.5, "descripcion": "Modelo de prueba GGUF"},
    "qwen-moe-mlx": {"motor": "omlx", "contexto": 131072, "vision": False, "origen": "override",
                     "pesos_gib": 20.0, "descripcion": "Modelo de prueba MoE de Qwen en MLX"},
}

CONSULTA_MOE = "MoE de Qwen en MLX que quepa"


class TestFacetasFiltrosYRecuentos(unittest.TestCase):
    def setUp(self):
        util.guardar_json(rutas.CATALOGO, CATALOGO_PRUEBA)

    def test_salida_trae_facetas_filtros_y_recuentos(self):
        salida = busqueda_semantica.buscar({"consulta": "modelo", "ambitos": ["catalogo"], "limite": 3})
        self.assertIn("facetas_filtros", salida)
        self.assertIn("recuentos", salida)
        self.assertIsInstance(salida["facetas_filtros"], dict)
        self.assertIsInstance(salida["recuentos"], dict)

    def test_facetas_filtros_de_la_consulta_interpretada(self):
        salida = busqueda_semantica.buscar({"consulta": CONSULTA_MOE, "ambitos": ["catalogo"], "limite": 5})
        self.assertEqual(salida["facetas_filtros"],
                         {"moe": True, "cabe": True, "fabricante": "qwen", "formato": "mlx"})

    def test_recuentos_cubren_todo_el_conjunto_filtrado_no_solo_los_devueltos(self):
        pocos = busqueda_semantica.buscar({"consulta": "modelo", "ambitos": ["catalogo"], "limite": 1})
        todos = busqueda_semantica.buscar({"consulta": "modelo", "ambitos": ["catalogo"], "limite": 50})
        total_pocos = sum(pocos["recuentos"].get("formato", {}).values())
        total_todos = sum(todos["recuentos"].get("formato", {}).values())
        self.assertEqual(total_pocos, total_todos)
        self.assertGreater(total_todos, len(pocos["resultados"]))

    def test_filtros_acepta_el_mismo_dict_que_facetas_filtros(self):
        interpretada = busqueda_semantica.buscar({"consulta": CONSULTA_MOE, "ambitos": ["catalogo"], "limite": 5})
        salida = busqueda_semantica.buscar({
            "consulta": "modelo", "ambitos": ["catalogo"], "limite": 5,
            "filtros": interpretada["facetas_filtros"],
        })
        self.assertIsNone(salida["error"])
        for resultado in salida["resultados"]:
            self.assertIs(resultado["facetas"].get("moe"), True)
            self.assertEqual(resultado["facetas"].get("formato"), "mlx")


if __name__ == "__main__":
    unittest.main()


class TestTextoLibre(unittest.TestCase):
    def setUp(self):
        util.guardar_json(rutas.CATALOGO, CATALOGO_PRUEBA)

    def test_salida_expone_el_texto_libre_sin_las_frases_de_faceta(self):
        salida = busqueda_semantica.buscar({"consulta": CONSULTA_MOE, "ambitos": ["catalogo"], "limite": 5})
        self.assertEqual(salida["texto_libre"], "")
        salida = busqueda_semantica.buscar({"consulta": "modelo con visión MoE", "ambitos": ["catalogo"], "limite": 5})
        self.assertNotIn("MoE", salida["texto_libre"])
        self.assertEqual(salida["texto_libre"], "modelo")


class TestFormatoNoEsMotor(unittest.TestCase):
    """El formato son archivos (mlx, gguf…); un nombre de motor nunca es un formato."""

    def test_la_lista_cerrada_de_formatos_no_contiene_motores(self):
        from gestor_modelos import consultas_facetas
        motores = {"mtplx", "qwegn", "omlx", "llamacpp", "mlx-serve", "strata"}
        self.assertFalse(set(consultas_facetas.FORMATOS) & motores)
        self.assertEqual(set(consultas_facetas.FORMATOS), {"mlx", "gguf", "safetensors", "coreml", "onnx"})

    def test_un_motor_declarado_como_formato_no_se_convierte_en_faceta(self):
        from gestor_modelos import modelo_metadatos
        for formato, motor, esperado in (("qwegn", "qwegn", "otro"), ("mlx", "omlx", "mlx")):
            self.assertEqual(modelo_metadatos._formato_de({"formato": formato, "motor": motor}), esperado)
        self.assertNotIn(modelo_metadatos._formato_de({"formato": "mtplx", "motor": "mtplx"}), {"mtplx"})


class TestUnModeloUnaFila(unittest.TestCase):
    """Un modelo aparece una vez, con sus ámbitos fusionados y la mejor puntuación."""

    def test_unicos_por_modelo_fusiona_ambitos_y_conserva_la_mejor_puntuacion(self):
        docs = [
            {"id": "m1", "ambito": "catalogo", "_score": 0.9, "facetas": {}},
            {"id": "m1", "ambito": "inventario", "_score": 0.8, "facetas": {}},
            {"id": "m2", "ambito": "catalogo", "_score": 0.7, "facetas": {}},
        ]
        unicos = busqueda_semantica._unicos_por_modelo(docs)
        self.assertEqual([d["id"] for d in unicos], ["m1", "m2"])
        self.assertEqual(unicos[0]["ambito"], "catalogo")
        self.assertEqual(unicos[0]["ambitos"], ["catalogo", "inventario"])
        self.assertEqual(unicos[1]["ambitos"], ["catalogo"])

    def test_recuentos_cuentan_cada_modelo_una_vez(self):
        docs = [
            {"id": "m1", "ambito": "catalogo", "facetas": {"formato": "mlx"}},
            {"id": "m1", "ambito": "inventario", "facetas": {"formato": "mlx"}},
            {"id": "m2", "ambito": "catalogo", "facetas": {"formato": "gguf"}},
        ]
        self.assertEqual(busqueda_semantica._recuentos(docs)["formato"], {"mlx": 1, "gguf": 1})
