"""Comparación ciega por perfil. Sin red y sin pesos: el catálogo y el corpus son fixtures
fijos; la medición se prueba con dobles (`pedir`, `memoria_fn` y `registrar_fn` inyectados) y la selección con
medidas dadas o con las ya registradas. Ninguna prueba descarga, carga modelos ni toca el llavero real.
"""

from __future__ import annotations

import contextlib
import copy
import io
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos.pruebas import entorno as _entorno  # noqa: E402
from gestor_modelos import catalogo_magnitude, licencias_modelos, medidas, modelo_omision, recomendaciones, rutas  # noqa: E402

VISION = "inventado-vl"   # el modelo instalado que mira imágenes por omisión


def setUpModule():
    parche = mock.patch.object(modelo_omision, "instalado", lambda *, vision=False: VISION if vision else None)
    parche.start()
    unittest.addModuleCleanup(parche.stop)


class TestCatalogoCiega(unittest.TestCase):
    def test_catalogo_real_es_valido(self):
        cat = medidas.leer_catalogo_ciega()
        self.assertEqual(cat["version"], 1)
        roles = {m["rol"] for m in cat["modelos"]}
        self.assertIn("control", roles)
        self.assertIn("candidato", roles)
        for m in cat["modelos"]:
            self.assertRegex(m["revision"], r"^[0-9a-f]{40}$", m["id"])
            self.assertTrue(m["cuantizacion"].strip(), m["id"])
            self.assertTrue(m["licencia"].strip(), m["id"])
            self.assertTrue(m["perfiles"], m["id"])

    def test_revision_faltante_rechazada(self):
        cat = copy.deepcopy(medidas.leer_catalogo_ciega())
        cat["modelos"][0]["revision"] = "corto"
        with self.assertRaises(ValueError):
            medidas.validar_catalogo_ciega(cat)

    def test_cuantizacion_faltante_rechazada(self):
        cat = copy.deepcopy(medidas.leer_catalogo_ciega())
        cat["modelos"][0]["cuantizacion"] = ""
        with self.assertRaises(ValueError):
            medidas.validar_catalogo_ciega(cat)

    def test_licencia_vacia_rechazada(self):
        cat = copy.deepcopy(medidas.leer_catalogo_ciega())
        cat["modelos"][0]["licencia"] = "NOASSERTION"
        with self.assertRaises(ValueError):
            medidas.validar_catalogo_ciega(cat)

    def test_sin_candidato_rechazado(self):
        cat = copy.deepcopy(medidas.leer_catalogo_ciega())
        cat["modelos"] = [m for m in cat["modelos"] if m["rol"] == "control"]
        with self.assertRaises(ValueError):
            medidas.validar_catalogo_ciega(cat)

    def test_kat_coder_comunitario_sin_pesos_no_catalogable(self):
        cat = medidas.leer_catalogo_ciega()
        no_cat = {v["repositorio"] for v in cat.get("variantes_no_catalogables", [])}
        self.assertIn("mlx-community/KAT-Coder-V2.5-Dev-MLX-mxfp4", no_cat)
        repos = {m["repositorio"] for m in cat["modelos"]}
        self.assertIn("majentik/KAT-Coder-V2.5-Dev-MLX-MXFP4", repos)
        self.assertNotIn("mlx-community/KAT-Coder-V2.5-Dev-MLX-mxfp4", repos)


class TestCorpusCiega(unittest.TestCase):
    def test_corpus_real_cubre_los_tres_perfiles(self):
        items = medidas.leer_corpus_ciega()
        self.assertTrue(items)
        self.assertEqual({it["perfil"] for it in items}, {"texto", "codigo", "vision"})
        self.assertTrue(any(it["tipo"] == "imagen" for it in items))

    def test_imagen_faltante_rechazada(self):
        datos = {"version": 1, "items": [{"id": "x", "prompt": "p", "esperado": ["a"], "perfil": "vision",
                                          "tipo": "imagen", "imagen": "no-existe.png"}]}
        with self.assertRaises(ValueError):
            medidas.validar_corpus_ciega(datos)

    def test_prompt_vacio_rechazado(self):
        datos = {"version": 1, "items": [{"id": "x", "prompt": "  ", "esperado": ["a"], "perfil": "texto",
                                          "tipo": "texto"}]}
        with self.assertRaises(ValueError):
            medidas.validar_corpus_ciega(datos)

    def test_esperado_vacio_rechazado(self):
        datos = {"version": 1, "items": [{"id": "x", "prompt": "p", "esperado": [], "perfil": "texto",
                                          "tipo": "texto"}]}
        with self.assertRaises(ValueError):
            medidas.validar_corpus_ciega(datos)


class TestPuntuacion(unittest.TestCase):
    def test_puntuar_item_es_la_fraccion_de_claves(self):
        item = {"esperado": ["luz", "oxígeno", "fotosíntesis"]}
        self.assertEqual(medidas.puntuar_item("La fotosíntesis usa luz.", item), round(2 / 3, 4))
        self.assertEqual(medidas.puntuar_item("no hay nada que puntuar", item), 0.0)

    def test_puntuar_item_ignora_mayusculas_y_acentos(self):
        self.assertEqual(medidas.puntuar_item("LA CAPITAL ES PARÍS.", {"esperado": ["parís"]}), 1.0)
        self.assertEqual(medidas.puntuar_item("paris", {"esperado": ["París"]}), 1.0)

    def test_puntuar_corpus_es_porcentaje_medio(self):
        self.assertEqual(medidas.puntuar_corpus([1.0, 0.5, 0.0]), 50.0)
        self.assertEqual(medidas.puntuar_corpus([]), 0.0)


class TestCompararCiega(unittest.TestCase):
    def test_caida_de_calidad_de_mas_de_2pp_se_descarta(self):
        cat = medidas.leer_catalogo_ciega()
        medidas_dict = {
            "qwen3.8-flash-next": {"calidad_pp": 80.0, "tok_s": 50.0, "pico_ram_gib": 60.0},
            "hy4-flash": {"calidad_pp": 78.0, "tok_s": 40.0, "pico_ram_gib": 70.0},
            "kev-9b-8bit": {"calidad_pp": 77.0, "tok_s": 90.0, "pico_ram_gib": 10.0},
            "nanbeige4.3-3b-oq8e": {"calidad_pp": 78.5, "tok_s": 100.0, "pico_ram_gib": 5.0},
        }
        sel = medidas.comparar_ciega(medidas_dict, cat)["perfiles"]["codigo"]
        self.assertEqual(sel["elegido"], "nanbeige4.3-3b-oq8e")
        self.assertTrue(any(d["id"] == "kev-9b-8bit" for d in sel["descartes"]))

    def test_calidad_dentro_de_2pp_se_acepta(self):
        cat = medidas.leer_catalogo_ciega()
        medidas_dict = {
            "qwen3.8-flash-next": {"calidad_pp": 80.0, "tok_s": 50.0, "pico_ram_gib": 60.0},
            "kev-9b-8bit": {"calidad_pp": 78.0, "tok_s": 90.0, "pico_ram_gib": 10.0},
        }
        sel = medidas.comparar_ciega(medidas_dict, cat)["perfiles"]["codigo"]
        self.assertEqual(sel["elegido"], "kev-9b-8bit")
        self.assertEqual(sel["descartes"], [])

    def test_seleccion_por_perfil_usa_solo_candidatos_del_perfil(self):
        cat = medidas.leer_catalogo_ciega()
        medidas_dict = {
            # Controles medidos: qwen3.8 cubre texto, código y visión; hy4, texto y código.
            "qwen3.8-flash-next": {"calidad_pp": 85.0, "calidad_vision_pp": 85.0, "tok_s": 50.0, "pico_ram_gib": 60.0},
            "hy4-flash": {"calidad_pp": 83.0, "tok_s": 40.0, "pico_ram_gib": 70.0},
            # Candidatos medidos: kev (texto+código) e inkling (visión+texto).
            "kev-9b-8bit": {"calidad_pp": 84.0, "tok_s": 90.0, "pico_ram_gib": 10.0},
            "inkling-2-mini-oq3.5e": {"calidad_pp": 84.0, "calidad_vision_pp": 84.0, "tok_s": 30.0, "pico_ram_gib": 14.0},
        }
        res = medidas.comparar_ciega(medidas_dict, cat)["perfiles"]
        # Texto: kev (84 pp, 90 tok/s) frente a inkling (84 pp, 30 tok/s); gana kev por tok/s.
        self.assertEqual(res["texto"]["elegido"], "kev-9b-8bit")
        # Código: kev es el único candidato medido de código; inkling no cubre código.
        self.assertEqual(res["codigo"]["elegido"], "kev-9b-8bit")
        # Visión: inkling es el único candidato de visión; qwen3.8 es su control medido.
        self.assertEqual(res["vision"]["elegido"], "inkling-2-mini-oq3.5e")

    def test_predeterminado_perfil_vision_es_el_modelo_instalado(self):
        # El predeterminado que conserva un perfil sin línea base es el del producto, no uno nuevo.
        self.assertEqual(medidas.predeterminado_perfil("vision"), VISION)
        self.assertIsNone(medidas.predeterminado_perfil("texto"))
        self.assertIsNone(medidas.predeterminado_perfil("codigo"))

    def test_perfil_sin_linea_base_conserva_el_predeterminado(self):
        # Un perfil sin control medido no elige candidato; conserva el predeterminado y marca «sin línea base».
        cat = copy.deepcopy(medidas.leer_catalogo_ciega())
        for m in cat["modelos"]:
            if m["rol"] == "control":
                m["perfiles"] = [p for p in m["perfiles"] if p != "vision"]
        medidas_dict = {"inkling-2-mini-oq3.5e": {"calidad_pp": 84.0, "tok_s": 30.0, "pico_ram_gib": 14.0}}
        vision = medidas.comparar_ciega(medidas_dict, cat)["perfiles"]["vision"]
        self.assertEqual(vision["elegido"], VISION)
        self.assertNotEqual(vision["elegido"], "inkling-2-mini-oq3.5e")
        self.assertFalse(vision["linea_base"])
        self.assertIsNone(vision["linea_control_pp"])
        self.assertIn("sin línea base", vision["motivo"])

    def test_mtp_solo_probado_si_medido(self):
        self.assertEqual(medidas._mtp_probado({"estado": "declarado", "medido": False}),
                         {"estado": "declarado", "medido": False, "probado": False})
        self.assertEqual(medidas._mtp_probado({"estado": "activo", "medido": True}),
                         {"estado": "activo", "medido": True, "probado": True})
        self.assertEqual(medidas._mtp_probado({"estado": "activo", "medido": False}),
                         {"estado": "activo", "medido": False, "probado": False})

    def test_sin_medida_queda_sin_dato(self):
        res = medidas.comparar_ciega({}, medidas.leer_catalogo_ciega())
        for perfil, sel in res["perfiles"].items():
            if perfil == "vision":
                # Sin línea base, visión conserva el predeterminado del producto (no elige candidato).
                self.assertEqual(sel["elegido"], VISION)
                self.assertFalse(sel["linea_base"])
            else:
                self.assertIsNone(sel["elegido"])
                self.assertTrue(sel.get("sin_dato"))

    def test_candidato_sin_calidad_del_perfil_no_se_recomienda_con_velocidad(self):
        # Un candidato medido solo en velocidad (tok/s) no tiene calidad para el
        # perfil: no sale «Recomendado» aunque sea rápido; queda «sin dato».
        cat = medidas.leer_catalogo_ciega()
        medidas_dict = {
            "qwen3.8-flash-next": {"calidad_pp": 90.0, "tok_s": 50.0, "pico_ram_gib": 60.0},
            "kev-9b-8bit": {"tok_s": 90.0, "pico_ram_gib": 10.0},
        }
        res = medidas.comparar_ciega(medidas_dict, cat)["perfiles"]["texto"]
        self.assertIsNone(res["elegido"])
        self.assertTrue(res["linea_base"])
        self.assertIn("kev-9b-8bit", res["sin_dato"])


class TestMedirCiega(unittest.TestCase):
    def _pedir_doble(self, corpus):
        respuestas = {
            "codigo-multiplo": ("97406784", 120.0),
            "codigo-primo": ("391", 110.0),
            "codigo-explica-arbol": ("La función recorre el árbol y suma los valores de sus nodos.", 100.0),
            "texto-capital-francia": ("La capital de Francia es París.", 90.0),
            "texto-fotosintesis": ("La fotosíntesis usa luz y produce oxígeno.", 95.0),
            "texto-planeta-grande": ("El planeta más grande es Júpiter.", 85.0),
            "vision-color": ("rojo", 30.0),
            "vision-describe": ("Una imagen de color rojo.", 30.0),
        }

        def pedir(prompt, imagen=None):
            for it in corpus:
                if it["prompt"] == prompt:
                    texto, tok = respuestas[it["id"]]
                    return {"texto": texto, "tok_s": tok}
            return {"texto": "", "tok_s": None}

        return pedir

    def test_medir_ciega_con_dobles_registra_calidad_tok_y_ram(self):
        corpus = medidas.leer_corpus_ciega()
        registradas = []
        entrada = medidas.medir_ciega("kev-9b-8bit", "mlx", repeticiones=3, pedir=self._pedir_doble(corpus),
                                      memoria_fn=lambda: 12.34,
                                      registrar_fn=lambda e: (registradas.append(e), e)[1])
        self.assertEqual(entrada["tipo"], "ciega")
        self.assertEqual(entrada["modelo"], "kev-9b-8bit")
        self.assertEqual(entrada["revision"], "9839a6437be08edb552f3afbc6016e1ff6164077")
        self.assertEqual(entrada["cuantizacion"], "8bit")
        self.assertEqual(entrada["pico_ram_gib"], 12.34)
        self.assertEqual(entrada["repeticiones"], 3)
        self.assertGreater(entrada["calidad_pp"], 90.0)
        self.assertGreater(entrada["calidad_vision_pp"], 90.0)
        self.assertGreater(entrada["tok_s_mediana"], 0.0)
        self.assertEqual(entrada["items_texto"], 6)
        self.assertEqual(entrada["items_imagen"], 2)
        self.assertEqual(len(registradas), 1)

    def test_medir_ciega_modelo_fuera_de_catalogo(self):
        with self.assertRaises(ValueError):
            medidas.medir_ciega("no-existe", "mlx", pedir=lambda p, i=None: {"texto": "", "tok_s": None},
                                registrar_fn=lambda e: e)

    def test_la_orden_ciega_imprime_calidad_de_texto_y_de_vision(self):
        # La impresión de --ciega lleva la calidad de visión: sin ella no se
        # puede anotar por qué la visión queda «sin línea base».
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            medidas.imprimir_ciega({"tipo": "ciega", "calidad_pp": 100.0, "calidad_vision_pp": 80.0,
                                    "tok_s_mediana": 90.0, "pico_ram_gib": 12.0})
        self.assertEqual(buf.getvalue().strip(), "ciega 100.0 80.0 90.0 12.0")

    def test_medidas_ciega_desde_representativas(self):
        fake = {"kev-9b-8bit": {"mlx": {"ciega": {"calidad_pp": 81.0, "calidad_vision_pp": 77.0,
                                                 "tok_s_mediana": 95.0, "pico_ram_gib": 11.0}}}}
        res = medidas.medidas_ciega(leer=lambda: fake)
        self.assertEqual(res["kev-9b-8bit"]["calidad_pp"], 81.0)
        self.assertEqual(res["kev-9b-8bit"]["calidad_vision_pp"], 77.0)
        self.assertEqual(res["kev-9b-8bit"]["tok_s"], 95.0)
        self.assertIsNone(res["nanbeige4.3-3b-oq8e"]["calidad_pp"])


class TestCalidadVision(unittest.TestCase):
    """La calidad de visión sale solo de los ítems de imagen. En la vía de medida
    sin VLM los ítems de imagen no se puntúan, así que la visión queda sin línea
    base y conserva el predeterminado del producto."""

    def test_la_ruta_de_medida_no_puntua_imagen_sin_vlm(self):
        # Vía de producción con servidor simulado: los ítems de texto se puntúan
        # por la vía de chat y los de imagen quedan «requiere la vía de visión»;
        # la calidad de visión no sale del texto.
        corpus = medidas.leer_corpus_ciega()
        respuestas = {it["prompt"]: " ".join(it["esperado"]) for it in corpus if it["tipo"] == "texto"}

        class ServidorDoble:
            puerto, modelo = 1, "doble"

            def __init__(self, ident, motor, binario=None, concurrente=False):
                pass

            def __enter__(self):
                return self

            def __exit__(self, *exc):
                return False

            def comprobar(self):
                pass

        from contextlib import ExitStack
        from gestor_modelos import procesos
        registradas = []
        with ExitStack() as pila:
            pila.enter_context(mock.patch.object(medidas, "_Servidor", ServidorDoble))
            pila.enter_context(mock.patch.object(medidas, "peticion", return_value={"tok_s": 1.0}))
            pila.enter_context(mock.patch.object(
                medidas, "_pedir",
                side_effect=lambda srv, prompt, *a, **k: {"texto": respuestas[prompt], "tok_s": 50.0}))
            pila.enter_context(mock.patch.object(procesos, "wired_gib", return_value=12.0))
            entrada = medidas.medir_ciega("kev-9b-8bit", "mlx", repeticiones=2,
                                          registrar_fn=lambda e: (registradas.append(e), e)[1])
        self.assertEqual(entrada["calidad_pp"], 100.0)
        self.assertIsNone(entrada["calidad_vision_pp"])
        self.assertEqual(entrada["items_texto"], 6)
        self.assertEqual(entrada["items_imagen"], 2)
        imagen = [d for d in entrada["detalle"] if d["item"].startswith("vision-")]
        self.assertEqual(len(imagen), 2)
        self.assertTrue(all(d["puntuacion"] is None and d.get("motivo") == "requiere la vía de visión"
                            for d in imagen))
        self.assertEqual(len(registradas), 1)

    def test_perfil_vision_sin_calidad_de_imagen_conserva_el_predeterminado(self):
        # Con el control de visión medido solo en texto, la visión no tiene línea
        # base: no elige candidato y conserva el predeterminado del producto.
        cat = medidas.leer_catalogo_ciega()
        medidas_dict = {
            "qwen3.8-flash-next": {"calidad_pp": 100.0, "calidad_vision_pp": None, "tok_s": 50.0, "pico_ram_gib": 60.0},
            "inkling-2-mini-oq3.5e": {"calidad_pp": 100.0, "calidad_vision_pp": None, "tok_s": 30.0, "pico_ram_gib": 14.0},
        }
        vision = medidas.comparar_ciega(medidas_dict, cat)["perfiles"]["vision"]
        self.assertFalse(vision["linea_base"])
        self.assertEqual(vision["elegido"], VISION)
        self.assertNotEqual(vision["elegido"], "inkling-2-mini-oq3.5e")
        self.assertIn("sin línea base", vision["motivo"])

    def test_vision_sin_calidad_de_imagen_no_recomienda_candidato_rapido(self):
        # Con el control de visión medido y un candidato sin calidad de imagen
        # (solo texto y velocidad), la visión no lo recomienda: queda «sin dato»
        # y el perfil tiene línea base pero ningún candidato aceptable.
        cat = medidas.leer_catalogo_ciega()
        medidas_dict = {
            "qwen3.8-flash-next": {"calidad_pp": 90.0, "calidad_vision_pp": 80.0,
                                   "tok_s": 50.0, "pico_ram_gib": 60.0},
            "inkling-2-mini-oq3.5e": {"calidad_pp": 90.0, "calidad_vision_pp": None,
                                      "tok_s": 30.0, "pico_ram_gib": 14.0},
        }
        vision = medidas.comparar_ciega(medidas_dict, cat)["perfiles"]["vision"]
        self.assertIsNone(vision["elegido"])
        self.assertTrue(vision["linea_base"])
        self.assertIn("inkling-2-mini-oq3.5e", vision["sin_dato"])

    def test_perfil_vision_compara_con_su_calidad_de_imagen(self):
        # Con calidad de imagen medida, la visión compara con ella: un candidato
        # que cae más del margen se descarta aunque su texto esté dentro.
        cat = medidas.leer_catalogo_ciega()
        medidas_dict = {
            "qwen3.8-flash-next": {"calidad_pp": 90.0, "calidad_vision_pp": 80.0, "tok_s": 50.0, "pico_ram_gib": 60.0},
            "inkling-2-mini-oq3.5e": {"calidad_pp": 90.0, "calidad_vision_pp": 70.0, "tok_s": 30.0, "pico_ram_gib": 14.0},
        }
        vision = medidas.comparar_ciega(medidas_dict, cat)["perfiles"]["vision"]
        self.assertTrue(vision["linea_base"])
        self.assertEqual(vision["linea_control_pp"], 80.0)
        self.assertIsNone(vision["elegido"])
        self.assertTrue(any(d["id"] == "inkling-2-mini-oq3.5e" for d in vision["descartes"]))


class TestRecomendacionPorPerfil(unittest.TestCase):
    def test_descripcion_en_es_en_y_zh(self):
        rec = recomendaciones.recomendacion_por_perfil(medidas={}, catalogo=medidas.leer_catalogo_ciega())
        self.assertEqual(set(rec["perfiles"]), {"texto", "codigo", "vision"})
        for datos in rec["perfiles"].values():
            for idioma in ("es", "en", "zh"):
                self.assertIn(idioma, datos["descripcion"])
                self.assertTrue(datos["descripcion"][idioma].strip())

    def test_estado_sin_dato_cuando_no_hay_medidas(self):
        rec = recomendaciones.recomendacion_por_perfil(medidas={}, catalogo=medidas.leer_catalogo_ciega())
        for perfil, datos in rec["perfiles"].items():
            if perfil == "vision":
                # Sin línea base, visión conserva el predeterminado del producto.
                self.assertEqual(datos["estado"], "sin-línea-base")
                self.assertEqual(datos["modelo"], VISION)
                self.assertFalse(datos["linea_base"])
            else:
                self.assertEqual(datos["estado"], "sin-dato")
                self.assertIsNone(datos["modelo"])

    def test_estado_sin_linea_base_conserva_el_predeterminado(self):
        # En la recomendación: sin control medido el perfil visión no propone al candidato.
        cat = copy.deepcopy(medidas.leer_catalogo_ciega())
        for m in cat["modelos"]:
            if m["rol"] == "control":
                m["perfiles"] = [p for p in m["perfiles"] if p != "vision"]
        medidas_dict = {"inkling-2-mini-oq3.5e": {"calidad_pp": 84.0, "tok_s": 30.0, "pico_ram_gib": 14.0}}
        vision = recomendaciones.recomendacion_por_perfil(medidas=medidas_dict, catalogo=cat)["perfiles"]["vision"]
        self.assertEqual(vision["estado"], "sin-línea-base")
        self.assertEqual(vision["modelo"], VISION)
        self.assertNotEqual(vision["modelo"], "inkling-2-mini-oq3.5e")
        self.assertFalse(vision["linea_base"])
        self.assertIn("sin línea base", vision["motivo"])

    def test_estado_recomendado_con_medidas(self):
        medidas_dict = {
            "qwen3.8-flash-next": {"calidad_pp": 80.0, "tok_s": 50.0, "pico_ram_gib": 60.0},
            "kev-9b-8bit": {"calidad_pp": 79.0, "tok_s": 90.0, "pico_ram_gib": 10.0},
        }
        rec = recomendaciones.recomendacion_por_perfil(medidas=medidas_dict, catalogo=medidas.leer_catalogo_ciega())
        self.assertEqual(rec["perfiles"]["codigo"]["estado"], "recomendado")
        self.assertEqual(rec["perfiles"]["codigo"]["modelo"], "kev-9b-8bit")
        self.assertIn("KEV 9B", rec["perfiles"]["codigo"]["motivo"])
        self.assertIn("Apache-2.0", rec["perfiles"]["codigo"]["motivo"])

    def test_avisa_de_region_incierta_en_la_licencia_del_perfil(self):
        cat = copy.deepcopy(medidas.leer_catalogo_ciega())
        for m in cat["modelos"]:
            if m["id"] == "kev-9b-8bit":
                m["licencia"] = "minimax-h3-community-license-agreement"
        medidas_dict = {
            "qwen3.8-flash-next": {"calidad_pp": 80.0, "tok_s": 50.0, "pico_ram_gib": 60.0},
            "kev-9b-8bit": {"calidad_pp": 79.0, "tok_s": 90.0, "pico_ram_gib": 10.0},
        }
        with mock.patch.dict(os.environ, {"BRIDA_IDIOMA_ORDEN": "es"}):
            with mock.patch.object(licencias_modelos, "_region_de_preferencias", return_value=None):
                incierto = recomendaciones.recomendacion_por_perfil(medidas=medidas_dict, catalogo=cat)
            with mock.patch.object(licencias_modelos, "_region_de_preferencias", return_value="MX"):
                permitido = recomendaciones.recomendacion_por_perfil(medidas=medidas_dict, catalogo=cat)
            with mock.patch.object(licencias_modelos, "_region_de_preferencias", return_value="ES"):
                excluido = recomendaciones.recomendacion_por_perfil(medidas=medidas_dict, catalogo=cat)
        codigo = incierto["perfiles"]["codigo"]
        self.assertEqual((codigo["estado"], codigo["modelo"]), ("recomendado", "kev-9b-8bit"))
        self.assertIn("MiniMax H3 Community License Agreement", codigo["aviso_licencia"])
        self.assertIn("leer la región de este Mac", codigo["aviso_licencia"])
        self.assertNotIn("aviso_licencia", incierto["perfiles"]["vision"])
        self.assertEqual(permitido["perfiles"]["codigo"]["estado"], "recomendado")
        for perfil in permitido["perfiles"].values():
            self.assertNotIn("aviso_licencia", perfil)
        self.assertEqual(excluido["perfiles"]["codigo"]["estado"], "no-permitido-en-region")
        self.assertIsNone(excluido["perfiles"]["codigo"]["modelo"])
        self.assertNotIn("aviso_licencia", excluido["perfiles"]["codigo"])


class TestCatalogoMagnitudeSigueValido(unittest.TestCase):
    def test_la_licencia_no_rompe_el_catalogo_magnitude(self):
        ruta = os.path.join(os.path.dirname(catalogo_magnitude.__file__), "catalogo_magnitude.json")
        with open(ruta, encoding="utf-8") as f:
            datos = json.load(f)
        valido = catalogo_magnitude.validar(copy.deepcopy(datos))
        self.assertRegex(str(valido.get("actualizado") or ""), r"^\d{4}-\d{2}-\d{2}$")
        self.assertTrue(all(m.get("licencia") for m in valido["modelos"]))


class TestOrdenRecomendaciones(unittest.TestCase):
    """La orden `recomendaciones` de la CLI (que usa la App) debe seguir funcionando.
    Si `leer_con_senales` se renombra, la orden falla y estas pruebas caen."""

    def test_leer_con_senales_disponible(self):
        self.assertTrue(callable(getattr(recomendaciones, "leer_con_senales", None)))
        self.assertIsInstance(recomendaciones.leer_con_senales(), dict)

    def test_orden_recomendaciones_cli_en_sandbox(self):
        # Ejecuta la orden real `modelos-control recomendaciones --json` en un sandbox aislado
        # (HOME, BRIDA_TMP y estado temporales; sin tokens de GitHub) y comprueba el JSON.
        sandbox = tempfile.mkdtemp(prefix="orden-recomendaciones-", dir=rutas.NVME_PRUEBAS or None)
        self.addCleanup(shutil.rmtree, sandbox, True)
        home = os.path.join(sandbox, "home")
        pruebas = os.path.join(sandbox, "pruebas-gestor")
        tmpdir = os.path.join(sandbox, "tmp")
        nvme = _entorno.volumen_de_sandbox(pruebas)
        for ruta in (home, tmpdir):
            os.makedirs(ruta, exist_ok=True)
        entorno = os.environ.copy()
        entorno.update({"HOME": home, "BRIDA_TMP": sandbox, "GESTOR_PRUEBA": pruebas,
                        "GESTOR_PRUEBA_RAIZ": nvme, "TMPDIR": tmpdir,
                        "PYTHONPATH": LIB, "PYTHONDONTWRITEBYTECODE": "1",
                        "PATH": os.environ.get("PATH", "")})
        cli = os.path.join(LIB, "bin", "modelos-control")
        resultado = subprocess.run([sys.executable, cli, "recomendaciones", "--json"],
                                   capture_output=True, text=True, env=entorno, timeout=120)
        self.assertEqual(resultado.returncode, 0, f"la orden falló: {resultado.stderr[-400:]}")
        datos = json.loads(resultado.stdout)   # el JSON debe ser válido
        self.assertIsInstance(datos, dict)


class TestCalcularParteCiega(unittest.TestCase):
    """El cableado de la parte ciega en `calcular()` y su fallo: debe estar cableado y
    un fallo de la parte ciega no tumba el resto del cálculo."""

    # Dobles de lo que calcular() consulta fuera de las cachés locales (sin red ni hardware real).
    DOBLES = (
        ("hardware", "perfil", {"return_value": {"techo_wired_gib": 100.0, "chip": "doble"}}),
        ("procesos", "presion_memoria", {"return_value": 5.0}),
        ("memoria", "margen_sistema_gib", {"return_value": 20.0}),
        ("ajuste", "calibracion", {"return_value": {}}),
        ("hf", "listar", {"return_value": []}),
    )

    def _calcular_con_dobles(self, extra_parches=()):
        from contextlib import ExitStack
        from gestor_modelos import ajuste, hardware, hf, memoria, procesos
        mods = {"hardware": hardware, "procesos": procesos, "memoria": memoria, "ajuste": ajuste, "hf": hf}
        with ExitStack() as pila:
            pila.enter_context(mock.patch.object(recomendaciones, "instalados", return_value=set()))
            for m, attr, kwargs in self.DOBLES:
                pila.enter_context(mock.patch.object(mods[m], attr, **kwargs))
            for parche in extra_parches:
                pila.enter_context(parche)
            return recomendaciones.calcular(token="")

    def test_calcular_incluye_recomendacion_por_perfil(self):
        # El cableado de la parte ciega en calcular() debe estar; si se quita, esta prueba cae.
        res = self._calcular_con_dobles()
        self.assertIn("recomendacion_por_perfil", res)
        self.assertEqual(set(res["recomendacion_por_perfil"]["perfiles"]), {"texto", "codigo", "vision"})

    def test_calcular_sigue_calculando_si_falla_la_parte_ciega(self):
        # Con el catálogo ciego corrupto, el resto se calcula y el JSON indica el fallo.
        sandbox = tempfile.mkdtemp(prefix="catalogo-corrupto-", dir=rutas.NVME_PRUEBAS or None)
        self.addCleanup(shutil.rmtree, sandbox, True)
        corrupto = os.path.join(sandbox, "catalogo.json")
        with open(corrupto, "w", encoding="utf-8") as f:
            f.write("{Esto no es un catálogo ciego válido")

        def leer_corrupto(*a, **k):
            with open(corrupto, encoding="utf-8") as f:
                return medidas.validar_catalogo_ciega(json.load(f))

        parche = mock.patch.object(medidas, "leer_catalogo_ciega", side_effect=leer_corrupto)
        res = self._calcular_con_dobles(extra_parches=[parche])
        self.assertIn("candidatos", res)   # el resto de las recomendaciones se calcula igual
        ciega = res["recomendacion_por_perfil"]
        self.assertEqual(ciega["perfiles"], {})
        self.assertIn("error", ciega)
        self.assertIn("comparación ciega", ciega["error"])


class TestArnesCapturas(unittest.TestCase):
    """El arnés de capturas no deja dominio de preferencias en el HOME real."""

    def test_el_arnes_no_deja_dominio_en_preferences_reales(self):
        # El HOME de la prueba es el aislado (env -i), no el del usuario del proceso.
        casa = os.environ.get("HOME")
        plist = os.path.join(casa, "Library", "Preferences", "capturas-perfil-arnes.plist")
        self.assertFalse(os.path.exists(plist),
                         f"El arnés de capturas dejó el dominio en el HOME de la prueba: {plist}")
        arnes = self._fuente_arnes()
        if arnes is not None:
            fuente = arnes.read_text(encoding="utf-8")
            self.assertNotIn("UserDefaults(suiteName:", fuente)
            self.assertNotIn("UserDefaults.standard", fuente)

    def _fuente_arnes(self):
        """El arnés de la evidencia, si está en el árbol (raíz = pruebas → gestor_modelos → backend → raíz)."""
        raiz = Path(__file__).resolve().parents[3]
        ruta = raiz / "evidencia" / "capturas" / "capturas-perfil-tests.swift"
        return ruta if ruta.exists() else None


if __name__ == "__main__":
    unittest.main()