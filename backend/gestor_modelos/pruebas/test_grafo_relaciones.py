"""Contrato estable, recorrido inverso y ausencia de inferencias."""
from __future__ import annotations

import unittest
import io
import json
from unittest import mock

from gestor_modelos import grafo
from gestor_modelos.pruebas import _parches_motores as parches_motores


class GrafoRelacionesTests(unittest.TestCase):
    def test_compatibilidad_solo_usa_declaracion_explicita(self):
        catalogo = {"org/modelo": {"motor": "llamacpp", "modelo_hf": "org/modelo", "revision": "abc123",
                                    "archivos": ["modelo.safetensors"], "extras": ["lora-x"], "harnesses": ["codex"]},
                    "llamacpp/Qwen": {"nombre": "llamacpp Qwen", "nombre_visible": "Qwen"}}
        proyeccion = grafo.proyectar_catalogo(catalogo, motores={"llamacpp": {"id": "llamacpp"}})
        respuesta = grafo.consultar({"version_contrato": 1, "id": "modelo:org/modelo"}, fuentes=proyeccion)
        motor = next(r for r in respuesta["relaciones"] if r["tipo"] == "motor_compatible")
        self.assertEqual((motor["estado"], motor["nodo"]["id"]), ("verificado", "motor:llamacpp"))
        inversa = grafo.consultar({"version_contrato": 1, "id": "motor:llamacpp"}, fuentes=proyeccion)
        self.assertEqual(inversa["relaciones"][0]["nodo"]["id"], "modelo:org/modelo")
        destinos = {r["tipo"]: r["nodo"]["id"] for r in respuesta["relaciones"] if r["sentido"] == "saliente"}
        self.assertEqual(destinos["revision"], "revision:org/modelo@abc123")
        archivo = grafo.consultar({"version_contrato": 1, "id": destinos["archivo"]}, fuentes=proyeccion)
        self.assertTrue(any(r["nodo"]["id"] == "modelo:org/modelo" for r in archivo["relaciones"]))
        desconocida = grafo.consultar({"version_contrato": 1, "id": "modelo:llamacpp/Qwen"}, fuentes=proyeccion)
        compatibilidad = next(r for r in desconocida["relaciones"] if r["tipo"] == "motor_compatible")
        self.assertEqual(compatibilidad["estado"], "desconocido")
        self.assertFalse(compatibilidad["habilita_descarga"])
        conocidas = grafo.consultar({"version_contrato": 1, "id": "modelo:org/modelo", "solo_conocidas": True},
                                    fuentes=proyeccion)["relaciones"]
        self.assertEqual(conocidas, [r for r in respuesta["relaciones"] if r["estado"] != "desconocido"])
        self.assertLess(len(conocidas), len(respuesta["relaciones"]))

    def test_la_ficha_de_un_modelo_que_trae_su_motor_tambien_tiene_relaciones(self):
        from gestor_modelos import artefactos, estado_sistema, inventario_almacenamientos, motores

        registro = {"buscador": {"nombre": "Buscador", "gestion": "servicio",
                                 "modelo": {"id": "vector-2", "repo": "org/vector", "pesos": "otro/vector-4bit", "nombre": "Vector 2"}},
                    "decide": {"gestion": "servicio", "modelo": {"id": "ruta", "repo": "org/ruta"}},
                    "decide-mas": {"gestion": "servicio", "modelo": {"id": "ruta", "repo": "org/ruta"}},
                    "locutor": {"pesos": [{"repo": "org/voz"}],
                                "modelos_conocidos": [{"id": "voz-4b", "repo": "org/voz"}, {"id": "otra", "repo": "org/otra"}]}}
        with (mock.patch.object(estado_sistema, "_catalogo", return_value={}),
              parches_motores.parchear(motores, "registro", return_value=registro),
              mock.patch.object(artefactos, "locales_hf", return_value=[]),
              mock.patch.object(inventario_almacenamientos, "recoger", return_value={"modelos": {}})):
            for modelo, esperados in (("vector-2", {"buscador"}), ("org/vector", {"buscador"}), ("otro/vector-4bit", {"buscador"}),
                                       ("ruta", {"decide", "decide-mas"}), ("voz-4b", {"locutor"})):
                r = grafo.consultar({"version_contrato": 1, "id": f"modelo:{modelo}"})
                self.assertEqual(r["estado"], "ok", modelo)
                self.assertEqual({x["nodo"]["id"] for x in r["relaciones"] if x["tipo"] == "motor_compatible"},
                                 {f"motor:{m}" for m in esperados})
            self.assertEqual(grafo.consultar({"version_contrato": 1, "id": "modelo:otra"})["error"]["codigo"], "no_encontrado")

    def test_ninguna_ficha_del_registro_real_se_queda_sin_relaciones(self):
        from gestor_modelos import motores

        registro = motores.registro()
        conocidos = grafo.con_los_de_cada_motor({}, registro)
        for ident, spec in registro.items():
            if isinstance(spec, dict) and spec.get("gestion") == "servicio" and spec.get("modelo"):
                self.assertIn(ident, conocidos[spec["modelo"]["id"]]["motores"])

    def test_cada_relacion_estatica_se_puede_navegar_de_vuelta(self):
        modelo = "modelo:org/modelo"
        catalogo = {"org/modelo": {"motor": "mlx", "modelo_hf": "org/modelo", "revision": "sha256-1",
                                    "archivos": ["modelo.gguf"], "contexto": 8192,
                                    "extras": ["org/lora"], "harnesses": ["codex"]}}
        proyeccion = grafo.proyectar_catalogo(catalogo, motores={"mlx": {"nombre": "MLX"}})
        respuesta = grafo.consultar({"version_contrato": 1, "id": modelo}, fuentes=proyeccion)
        tipos = {r["tipo"] for r in respuesta["relaciones"] if r["sentido"] == "saliente"}
        self.assertTrue({"variante", "revision", "archivo", "motor_compatible", "configuracion",
                         "extra", "harness"}.issubset(tipos))
        for relacion in respuesta["relaciones"]:
            objetivo = relacion["nodo"]["id"]
            inversa = grafo.consultar({"version_contrato": 1, "id": objetivo}, fuentes=proyeccion)
            self.assertTrue(any(r["tipo"] == relacion["tipo"] and r["sentido"] == "entrante" and
                                r["nodo"]["id"] == modelo for r in inversa["relaciones"]), objetivo)
            self.assertFalse(relacion["habilita_descarga"])

    def test_fuentes_propietarias_conectan_archivos_almacenamiento_extras_y_generaciones(self):
        from gestor_modelos import (artefactos, componentes, estado_sistema, generaciones,
                                    indice_instalados, inventario_almacenamientos, motores)

        catalogo = {"org/modelo": {"modelo_hf": "org/modelo", "revision": "catalogo-r1"}}
        inventario = {"modelos": {"org/modelo": {"almacenamiento": "ssd", "ruta": "/sandbox/modelo"}}}
        mapa = {"flujos": [{"flujo": "flujo", "principales": [{"repo": "org/modelo"}],
                            "componentes": [{"repo": "org/lora", "ruta": "lora.safetensors", "rama": "main"}]}]}
        trabajo = {"elementos": [{"job_id": "j1", "tipo": "imagen", "modelo": {"id": "org/modelo"},
                                   "motor_id": "llamacpp"}]}
        archivos = [{"revision": rev, "nombre": "modelo.gguf", "rol": "principal"} for rev in ("local-r2", "local-r3")]
        with (mock.patch.object(estado_sistema, "_catalogo", return_value=catalogo),
              parches_motores.parchear(motores, "registro", return_value={"llamacpp": {}}),
              mock.patch.object(indice_instalados, "leer", return_value=[]),
              mock.patch.object(artefactos, "locales_hf", side_effect=[[], archivos[:1], archivos[1:], [], []]),
              mock.patch.object(inventario_almacenamientos, "recoger", return_value=inventario),
              mock.patch.object(generaciones, "listar", return_value=trabajo),
              mock.patch.object(componentes, "mapa", return_value=mapa)):
            una = grafo.fuentes_actuales("modelo:org/modelo")
            fuentes = grafo.fuentes_actuales("modelo:org/modelo")
            relacion = {(e["desde"], e["tipo"], e["hacia"]) for e in fuentes["relaciones"]}
            self.assertNotIn(("modelo:org/modelo", "revision", "revision:org/modelo@local-r2"),
                             {(e["desde"], e["tipo"], e["hacia"]) for e in una["relaciones"]})
            self.assertIn(("modelo:org/modelo", "revision", "revision:org/modelo@catalogo-r1"), relacion)
            self.assertIn(("modelo:org/modelo", "revision", "revision:org/modelo@local-r2"), relacion)
            self.assertIn(("archivo:org/modelo@local-r2/modelo.gguf", "almacenamiento", "almacenamiento:ssd"), relacion)
            self.assertIn(("modelo:org/modelo", "extra", "extra:org/lora/lora.safetensors@main"), relacion)
            self.assertIn(("modelo:org/modelo", "generacion", "generacion:j1"), relacion)
            actualizada = grafo.fuentes_actuales("modelo:org/modelo")
            self.assertIn(("modelo:org/modelo", "revision", "revision:org/modelo@local-r3"),
                          {(e["desde"], e["tipo"], e["hacia"]) for e in actualizada["relaciones"]})
            borrada = grafo.fuentes_actuales("modelo:org/modelo")
            self.assertNotIn(("modelo:org/modelo", "revision", "revision:org/modelo@local-r3"),
                             {(e["desde"], e["tipo"], e["hacia"]) for e in borrada["relaciones"]})
            inversa = grafo.consultar({"version_contrato": 1, "id": "generacion:j1"},
                                      fuentes=fuentes)
            self.assertEqual(inversa["relaciones"][0]["sentido"], "entrante")
            inversa_almacen = grafo.consultar({"version_contrato": 1, "id": "almacenamiento:ssd"},
                                              fuentes=fuentes)
            self.assertTrue(any(r["sentido"] == "entrante" and r["nodo"]["id"] == "modelo:org/modelo"
                                for r in inversa_almacen["relaciones"]))
            extra = grafo.consultar({"version_contrato": 1, "id": "extra:org/lora/lora.safetensors@main"},
                                    fuentes=grafo.fuentes_actuales("extra:org/lora/lora.safetensors@main"))
            self.assertEqual(extra["relaciones"][0]["nodo"]["id"], "modelo:org/modelo")

    def test_cli_de_la_app_cruza_el_despachador_real(self):
        from gestor_modelos import app_api

        grafo_entrada = {"nodos": [{"id": "modelo:org/modelo", "tipo": "modelo"}], "relaciones": []}
        entrada = io.StringIO(json.dumps({"version_contrato": 1, "id": "modelo:org/modelo"}))
        with mock.patch.object(grafo, "fuentes_actuales", return_value=grafo_entrada):
            salida = app_api.despachar(["grafo", "consultar", "--json-stdin"], entrada)
        self.assertEqual((salida["estado"], salida["nodo"]["id"], salida["error"]),
                         ("ok", "modelo:org/modelo", None))
        self.assertEqual(grafo.consultar({"version_contrato": 1, "id": " "}, fuentes=grafo_entrada)["estado"], "error")

    def test_contrato_rechaza_entradas_no_admitidas(self):
        base = {"version_contrato": 1, "id": "modelo:org/modelo"}
        casos = (
            {**base, "campo_extra": True},
            {**base, "version_contrato": 2},
            {**base, "limite": 0},
            {**base, "limite": 501},
            {**base, "cursor": -1},
            {**base, "id": "x" * 1025},
        )
        for datos in casos:
            with self.subTest(datos=datos):
                self.assertEqual(grafo.consultar(datos, fuentes={"nodos": [], "relaciones": []})["estado"], "error")

    def test_ids_son_estables_entre_proyecciones(self):
        catalogo = {"org/modelo": {"motor": "mlx", "contexto": 8192}}
        primero = grafo.proyectar_catalogo(catalogo, motores={"mlx": {}})
        segundo = grafo.proyectar_catalogo(catalogo, motores={"mlx": {}})
        self.assertEqual(primero, segundo)

    def test_despachador_limita_json_a_16_kib(self):
        from gestor_modelos import app_api

        entrada = io.StringIO(json.dumps({"version_contrato": 1, "id": "x" * (16 * 1024)}))
        salida = app_api.despachar(["grafo", "consultar", "--json-stdin"], entrada)
        self.assertEqual(salida["estado"], "error")


if __name__ == "__main__":
    unittest.main()
