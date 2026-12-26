"""Buscar y documentos: lo que lee el modelo de las respuestas que fijan el contrato con la app."""

from __future__ import annotations

import json
import unittest
from pathlib import Path

from brida_mcp import contrato

from .ayudas import catalogo_backend

RAIZ = Path(__file__).resolve().parents[3]
RESPUESTAS = RAIZ / "App/Tests/GestorModelosTests/Fixtures"


class LoQueLeeElModelo(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.operaciones = {operacion["id"]: operacion for operacion in catalogo_backend()["operaciones"]}

    def leer(self, id_operacion: str, respuesta: Path | dict, **argumentos) -> dict:
        operacion = self.operaciones[id_operacion]
        crudo = respuesta if isinstance(respuesta, dict) else json.loads(respuesta.read_text(encoding="utf-8"))
        valores = contrato.con_predeterminados(operacion["inputSchema"], argumentos)
        return contrato.aplicar_vista(contrato.elegir(operacion["execution"]["view"], valores), crudo, valores)

    def test_lo_que_rodea_a_un_modelo_empieza_por_lo_que_se_puede_hacer(self):
        from gestor_modelos import grafo   # la respuesta sale del backend: el orden es suyo

        def nodo(tipo, id_, **datos):
            return {"id": id_, "tipo": tipo, "etiqueta": id_, **datos}
        nodos = [nodo("modelo", "modelo:m"),
                 *(nodo("archivo", f"archivo:org/m@a/model-{n:05}-of-00024.safetensors") for n in range(24)),
                 *(nodo("generacion", f"generacion:{n}") for n in range(200)),
                 *(nodo("motor", f"motor:{m}") for m in ("llamacpp", "omlx", "splash")),
                 nodo("mejora", "mejora:vision:m", datos={"clase": "vision"}), nodo("desconocido", "desconocido:harness")]
        tipos = {"motor": "motor_compatible", "desconocido": "harness"}
        fuentes = {"nodos": nodos, "relaciones": [
            {"desde": "modelo:m", "tipo": tipos.get(n["tipo"], n["tipo"]), "hacia": n["id"], "evidencia": None,
             "estado": "desconocido" if n["tipo"] == "desconocido" else "verificado",
             **({"datos": {"elegido": n["id"] == "motor:omlx", "tok_s": 42.5}} if n["tipo"] == "motor" else {})}
            for n in nodos[1:]]}
        respuesta = grafo.consultar({"version_contrato": 1, "id": "modelo:m", "solo_conocidas": True}, fuentes=fuentes)
        pagina = self.leer("relaciones_ver", respuesta, de="modelo:m")
        self.assertEqual([fila["relacion"] for fila in pagina["elementos"][:4]], ["motor_compatible"] * 3 + ["mejora"])
        self.assertEqual([fila["motor_elegido"] for fila in pagina["elementos"][:3]], [False, True, False])
        self.assertEqual((pagina["sin_dato"], pagina["elementos"][3]["clase"]), ("harness", "vision"))
        self.assertIn("aviso", pagina)
        self.assertGreater(pagina["siguiente"], 3)

    def test_cada_resultado_dice_que_es_y_de_donde_sale(self):
        casos = (
            ("brida_buscar", RESPUESTAS / "buscar_semantico_exito.json", {}, {"nombre", "id", "de"}, False),
            ("modelos_buscar", RESPUESTAS / "hf_buscar.json", {}, {"recurso", "tarea", "descargas"}, True),
            ("modelos_buscar", RESPUESTAS / "civitai_buscar.json", {"origen": "civitai"},
             {"recurso", "nombre", "tipo", "base"}, True),
            ("imagenes_parecidas", RESPUESTAS / "imagenes_similares_generaciones_ok.json", {},
             {"id", "tipo", "parecido"}, False),
            ("x_novedades", RESPUESTAS / "novedades_x.json", {}, {"autor", "fecha", "texto", "enlace"}, True),
        )
        for id_operacion, respuesta, argumentos, campos, ajeno in casos:
            with self.subTest(operacion=id_operacion, respuesta=respuesta.name):
                pagina = self.leer(id_operacion, respuesta, **argumentos)
                self.assertTrue(pagina["elementos"])
                self.assertLessEqual(campos, set(pagina["elementos"][0]))
                self.assertEqual(pagina.get("aviso"), contrato.AVISO_AJENO if ajeno else None)

    def test_un_modelo_de_civitai_se_puede_pedir_por_lo_que_devuelve_la_busqueda(self):
        pagina = self.leer("modelos_buscar", RESPUESTAS / "civitai_buscar.json", origen="civitai")
        recurso = self.operaciones["modelo_descargar"]["inputSchema"]["properties"]["recurso"]
        for fila in pagina["elementos"]:
            self.assertRegex(fila["recurso"], recurso["pattern"])

    def test_la_ficha_de_un_modelo_se_lee_entera_y_avisada(self):
        for origen, respuesta, campo in (("hf", "hf_ficha_qwen.json", "model_card_markdown"),
                                         ("civitai", "civitai_ficha.json", "descripcion")):
            with self.subTest(origen=origen):
                crudo = json.loads((RESPUESTAS / respuesta).read_text(encoding="utf-8"))
                crudo["items"][0][campo] = "Cómo se usa este modelo. " * 100
                ficha = self.leer("modelo_ficha", crudo, origen=origen)
                self.assertEqual(ficha["aviso"], contrato.AVISO_AJENO)
                self.assertTrue(ficha["texto"].startswith("Cómo se usa") and ficha["siguiente"], "sigue por partes")

    def test_lo_que_sale_de_un_documento_cita_archivo_y_pagina(self):
        pagina = self.leer("coleccion_buscar", {
            "coleccion": {"nombre": "Contratos"},
            "resultados": [{"archivo": "alquiler.pdf", "pagina": 3, "fragmento": "garantía " * 60, "puntuacion": 0.8123,
                            "ruta": "/datos/contratos/alquiler.pdf"}]})
        self.assertEqual(pagina["aviso"], contrato.AVISO_AJENO)
        self.assertEqual(pagina["elementos"], [{"archivo": "alquiler.pdf", "pagina": 3, "parecido": 0.81,
                                                "texto": ("garantía " * 60).strip()}])

    def test_la_busqueda_en_la_galeria_dice_de_cuando_es_el_indice(self):
        crudo = {"actualizado": 1_766_460_000.0, "cubierto": {"indexados": 1}, "resultados": [
            {"job_id": "ab12cd34", "modalidad": "imagen", "fecha": "2025-12-23", "ruta": "/datos/a.png", "score": 0.7,
             "ruta_logica": "a.png", "prompt": "un faro", "modelo": {"id": "krea2"}}]}
        self.assertEqual(self.leer("galeria_buscar", crudo), {
            "indice_del": "2025-12-23T03:20:00Z", "buscables": 1, "total": 1, "elementos": [
                {"id": "ab12cd34", "tipo": "imagen", "fecha": "2025-12-23", "modelo": "krea2", "descripcion": "un faro",
                 "archivo": "a.png", "parecido": 0.7}]})


if __name__ == "__main__":
    unittest.main()
