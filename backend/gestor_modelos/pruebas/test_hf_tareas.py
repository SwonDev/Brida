"""Taxonomía HF: fixture oficial fechado, modalidades y regresiones sin red."""

from __future__ import annotations

import json
import unittest
from pathlib import Path
from unittest import mock

from gestor_modelos import credenciales, descargas, explorar, hardware, hf, hf_tareas

RUTA_FIXTURE = Path(__file__).parent / "fixtures" / "tareas_hub_oficiales_2026-12-10.json"
RUTA_FICHA_LEGACY = Path(__file__).parent / "fixtures" / "registro_modalidad_legacy.json"


class TestTareasHF(unittest.TestCase):
    def test_tabla_unica_cubre_tareas_publicadas(self):
        fixture = json.loads(RUTA_FIXTURE.read_text(encoding="utf-8"))
        self.assertEqual(fixture["fecha"], "2026-12-10")
        self.assertFalse(set(fixture["tareas"]) - hf_tareas.TAREAS_HF.keys())
        alias_aceptados = {"text2text-generation", "text-to-audio", "text-embeddings-inference",
                           "voice-activity-detection"}
        self.assertFalse(alias_aceptados - hf_tareas.TAREAS_HF.keys())
        self.assertIs(explorar.hf_tareas, hf.hf_tareas)
        self.assertFalse(hasattr(explorar, "_MODALIDAD_HF"))
        self.assertFalse(hasattr(hf, "_PIPELINES_AUDIO"))

    def test_idiomas_que_declara_el_autor(self):
        casos = {("gguf", "en", "zh", "moe", "mlx", "license:mit"): ["en", "zh"], ("es-ES", "zh-Hans", "en-us", "llm"): ["es", "zh"],
                 ("spa", "eng", "es"): ["es", "en"], ("multilingual",): ["multilingual"], ("gguf", "chat"): [], (): []}
        for tags, esperado in casos.items():
            with self.subTest(tags=tags):
                self.assertEqual(hf_tareas.idiomas_declarados(list(tags)), esperado)
        self.assertEqual(hf_tareas.idiomas_declarados(None), [])

    def test_los_idiomas_solo_se_miran_donde_se_habla(self):
        def idiomas(tarea, tags):
            return explorar._hf_lista({"id": "org/m", "pipeline_tag": tarea, "tags": tags})["idiomas"]
        self.assertEqual(idiomas("text-generation", ["en"]), ["en"])
        self.assertEqual(idiomas("text-to-speech", []), [], "no lo dice")
        self.assertIsNone(idiomas("text-to-image", ["en"]), "no viene al caso")

    def test_aliases_compatibles_conservan_su_clasificacion(self):
        casos = {
            "text2text-generation": ("texto", "other", None),
            "text-to-audio": ("audio", "audio", "text-to-audio"),
            "text-embeddings-inference": ("embeddings", "embeddings", "embedding"),
            "voice-activity-detection": ("audio", "audio", "audio"),
        }
        for tarea, esperado in casos.items():
            with self.subTest(tarea=tarea):
                resultado = hf_tareas.clasificar({"pipeline_tag": tarea})
                self.assertEqual((resultado["modalidad"], resultado["familia"], resultado["subtipo"]), esperado)

    def test_audio_diferencia_tareas_y_senales_y_no_infiere_por_nombre(self):
        casos = [
            ({"pipeline_tag": "text-to-speech"}, "audio_voz", "voz"),
            ({"pipeline_tag": "automatic-speech-recognition"}, "audio", "transcripcion"),
            ({"pipeline_tag": "text-to-audio", "tags": ["text-to-music"]}, "musica", "musica"),
            ({"pipeline_tag": "audio-to-audio", "tags": ["source-separation"]}, "audio", "separation"),
            ({"pipeline_tag": "audio-to-audio", "model_card_markdown": "Speech enhancement and denoising"},
             "audio", "enhancement"),
            ({"pipeline_tag": "audio-to-audio", "tags": ["sound-effects"]}, "audio", "effects"),
            ({"pipeline_tag": "audio-to-audio", "repo": "org/voice-music-separation"}, "audio", "audio-to-audio"),
        ]
        for info, modalidad, subtipo in casos:
            with self.subTest(info=info):
                resultado = hf_tareas.clasificar(info)
                self.assertEqual((resultado["modalidad"], resultado["subtipo"]), (modalidad, subtipo))

    def test_reordenador_con_tarea_de_audio_mantiene_subtipo_reranker(self):
        info = {"pipeline_tag": "automatic-speech-recognition", "repo": "org/bge-reranker-v2", "tags": []}
        resultado = hf_tareas.clasificar(info)
        self.assertEqual((resultado["modalidad"], resultado["familia"], resultado["subtipo"]),
                         ("embeddings", "embeddings", "reranker"))

    def test_desconocida_y_sin_tarea_se_conservan_como_otro_y_son_descargables(self):
        for tarea in ("task-no-documentada", None):
            info = {"pipeline_tag": tarea, "archivos": [{"ruta": "pesos.safetensors", "tam": 1,
                                                              "sha256": "0" * 64}], "tags": []}
            ficha = hf_tareas.clasificar(info)
            self.assertEqual(ficha["modalidad"], "otro")
            self.assertEqual(ficha["tarea"], tarea)
            clasificacion = hf.clasificar(info)
            self.assertEqual(clasificacion["tipo"], "otro")
            if tarea:
                self.assertIn("no catalogada", clasificacion["motivo"])
            self.assertEqual(hf.elegir_archivos(info, "hf-safetensors")["archivos"], ["pesos.safetensors"])
        ambigua = hf_tareas.clasificar({"pipeline_tag": "task-no-documentada", "tags": ["image-to-svg"],
                                        "architectures": ["DeepseekOCR"], "model_card_markdown": "Image to SVG"})
        self.assertEqual(ambigua["modalidad"], "otro")
        muestra = json.loads(RUTA_FIXTURE.read_text(encoding="utf-8"))["modelos"]["desconocido"]
        parametros = {}
        api = {"token": lambda _: None,
               "listar_hf": lambda p, _: (parametros.update(p) or ([muestra], None))}
        resultado = explorar.explorar({"version_contrato": 1, "proveedor": "hf", "operacion": "buscar",
                                       "consulta": "sin tarea"}, api=api)
        self.assertEqual((parametros["search"], resultado["items"][0]["modalidad"], resultado["items"][0]["tarea"]),
                         ("sin tarea", "otro", "task-no-documentada"))
        self.assertEqual(resultado["items"][0]["modalidad_fuente"], "pipeline_tag:task-no-documentada")

    def test_sin_pipeline_reconoce_senales_de_formato_y_arquitectura_d1(self):
        casos = [
            ({"config": {"architectures": ["QwenForCausalLM"]},
              "archivos": [{"ruta": "model.safetensors", "tam": 1}]}, "chat"),
            ({"config": {"architectures": ["T5ForConditionalGeneration"]},
              "archivos": [{"ruta": "model.safetensors", "tam": 1}]}, "chat"),
            ({"archivos": [{"ruta": "model_index.json", "tam": 1}]}, "imagen"),
            ({"library_name": "mlx-audio", "tags": ["mlx-audio"],
              "archivos": [{"ruta": "model.safetensors", "tam": 1}]}, "audio"),
            ({"library_name": "sentence-transformers", "tags": ["sentence-transformers"],
              "archivos": [{"ruta": "model.safetensors", "tam": 1}]}, "embeddings"),
            ({"library_name": "uzu", "repo": "trymirai/Qwen4-35B-A3B-M", "tags": [],
              "config": {}, "archivos": [{"ruta": "model.safetensors", "tam": 1}]}, "chat"),
        ]
        familias = {"chat": "chat", "imagen": "image", "audio": "audio", "embeddings": "embeddings"}
        for info, esperado in casos:
            with self.subTest(info=info):
                self.assertIsNone(info.get("pipeline_tag"))
                self.assertEqual(hf.clasificar(info)["tipo"], esperado)
                self.assertEqual(hf_tareas.clasificar(info)["familia"], familias[esperado])

    def test_sin_pipeline_reconoce_chat_por_formato_gguf(self):
        info = {"tags": ["gguf"], "archivos": [{"ruta": "modelo-Q4_K_M.gguf", "tam": 1}]}
        self.assertEqual((hf.clasificar(info)["formato"], hf.clasificar(info)["tipo"]), ("gguf", "chat"))

    def test_mlx_audio_con_pipeline_no_audio_sigue_siendo_audio(self):
        info = {"repo": "pruebas/tts-mlx", "pipeline_tag": "text-generation", "library_name": "mlx-audio",
                "tags": ["mlx-audio"], "config": {},
                "archivos": [{"ruta": "model.safetensors", "tam": 1}]}
        resultado = hf.clasificar(info)
        self.assertEqual((resultado["formato"], resultado["tipo"]), ("audio-mlx", "audio"))

    def test_embeddings_mlx_con_pipeline_chat_sigue_siendo_embeddings(self):
        info = {"repo": "pruebas/embeddings-mlx", "pipeline_tag": "text-generation",
                "library_name": "sentence-transformers", "tags": ["sentence-transformers"], "config": {},
                "archivos": [{"ruta": "model.safetensors", "tam": 1}]}
        resultado = hf.clasificar(info)
        self.assertEqual((resultado["formato"], resultado["tipo"]), ("embeddings-mlx", "embeddings"))
        reranker = {"pipeline_tag": None, "library_name": "sentence-transformers", "tags": ["reranker"]}
        self.assertEqual(hf._tipo(reranker, "embeddings-mlx"), "otro")

    def test_imagen_forzada_con_pipeline_chat_sigue_siendo_imagen(self):
        info = {"repo": "pruebas/diffusers", "pipeline_tag": "text-generation", "tags": [], "config": {},
                "archivos": [{"ruta": "model_index.json", "tam": 1}]}
        resultado = hf.clasificar(info)
        self.assertEqual((resultado["formato"], resultado["tipo"]), ("imagen-diffusers", "imagen"))
        for formato in ("imagen-diffusers", "imagen-archivo", "imagen-mflux"):
            with self.subTest(formato=formato):
                self.assertEqual(hf._tipo(info, formato), "imagen")

    def test_sin_pipeline_reconoce_3d_por_etiquetas(self):
        clasificacion = hf_tareas.clasificar({"pipeline_tag": None, "tags": ["mesh", "gaussian-splatting"]})
        self.assertEqual((clasificacion["modalidad"], clasificacion["familia"]), ("3d", "other"))
        conserva = hf_tareas.clasificar({"pipeline_tag": "text-generation", "tags": ["3d"]})
        self.assertEqual(conserva["modalidad"], "texto")

    def test_tarea_desconocida_genera_plan_de_descarga_gestionable(self):
        info = json.loads(RUTA_FIXTURE.read_text(encoding="utf-8"))["modelos"]["desconocido"]
        info["archivos"].append({"ruta": "pytorch_model.bin", "tam": 99,
                                 "sha256": "d" * 64})
        perfil = {"ram_gib": 128, "techo_wired_gib": 128, "wired_reposo_gib": 20, "gpu_mib": 0}
        with mock.patch.object(hf, "info_modelo", return_value=info), \
             mock.patch.object(hf, "completar_config", side_effect=lambda actual, _token=None: actual), \
             mock.patch.object(credenciales, "leer", return_value=None), \
             mock.patch.object(hardware, "perfil", return_value=perfil), \
             mock.patch.object(descargas, "_ya_dado_de_alta", return_value=None):
            preparado = descargas.preparar({"origen": "hf", "repo": info["repo"]})
        self.assertEqual((preparado["modalidad"], preparado["clasificacion"]["tipo"]), ("otro", "otro"))
        self.assertIn("model.safetensors", preparado["plan"]["archivos"])
        seleccion = [preparado["plan"].get("gguf"), preparado["plan"].get("mmproj"),
                     *preparado["plan"]["archivos"]]
        self.assertFalse(any(isinstance(ruta, str) and ruta.lower().endswith(".bin") for ruta in seleccion))
        from gestor_modelos import rutas
        self.assertEqual(preparado["destino"], rutas.HF_HUB)

    def test_buscar_hereda_base_mlx_y_gguf_con_tope(self):
        modelos = json.loads(RUTA_FIXTURE.read_text(encoding="utf-8"))["modelos"]
        derivados = [{**modelos[formato], "base_models": ["pruebas/sin-tarea", "baidu/Unlimited-SVG"]}
                     for formato in ("mlx", "gguf")]
        base = modelos["original"]
        consultas = []
        api = {"token": lambda _: None,
               "listar_hf": lambda _params, _token: (derivados, None),
               "info_hf": lambda repo, revision, _token: consultas.append((repo, revision)) or
               ({"repo": repo, "pipeline_tag": "tarea-no-catalogada"}
                if repo == "pruebas/sin-tarea" else base)}
        resultado = explorar.explorar({"version_contrato": 1, "proveedor": "hf", "operacion": "buscar",
                                       "consulta": "conversiones", "cursor": None, "limite": 30,
                                       "referencia": {}, "filtros_hf": {}, "filtros_civitai": {}}, api=api)
        self.assertEqual(resultado["estado"], "ok")
        self.assertEqual([i["tipo"] for i in resultado["items"]],
                         ["image-text-to-text", "image-text-to-text"])
        self.assertEqual([(i["modalidad"], i["tarea"]) for i in resultado["items"]],
                         [("vector", "image-text-to-text"), ("vector", "image-text-to-text")])
        self.assertEqual(consultas, [("pruebas/sin-tarea", None), ("baidu/Unlimited-SVG", None)])
        self.assertEqual(resultado["red"]["peticiones_estimadas"], 3)

    def test_buscar_limita_consultas_de_base_a_siete(self):
        derivados = [{"repo": f"pruebas/derivado-{n}", "pipeline_tag": None,
                      "base_models": [f"pruebas/base-{n}"], "tags": []} for n in range(10)]
        consultas = []
        api = {"token": lambda _: None,
               "listar_hf": lambda _params, _token: (derivados, None),
               "info_hf": lambda repo, revision, _token: consultas.append((repo, revision)) or
               {"repo": repo, "pipeline_tag": "text-generation"}}
        resultado = explorar.explorar({"version_contrato": 1, "proveedor": "hf", "operacion": "buscar",
                                       "consulta": "derivados", "cursor": None, "limite": 30,
                                       "referencia": {}, "filtros_hf": {}, "filtros_civitai": {}}, api=api)
        self.assertEqual(len(consultas), 7)
        self.assertEqual(resultado["red"]["peticiones_estimadas"], 8)

    def test_buscar_registra_motivo_si_falla_consulta_de_base(self):
        derivado = json.loads(RUTA_FIXTURE.read_text(encoding="utf-8"))["modelos"]["mlx"]
        api = {"token": lambda _: None, "listar_hf": lambda _params, _token: ([derivado], None),
               "info_hf": mock.Mock(side_effect=RuntimeError("fallo de conexión de prueba"))}
        with self.assertLogs("gestor_modelos.hf_tareas", level="WARNING") as salida:
            resultado = explorar.explorar({"version_contrato": 1, "proveedor": "hf", "operacion": "buscar",
                                           "consulta": "conversion", "cursor": None, "limite": 30,
                                           "referencia": {}, "filtros_hf": {}, "filtros_civitai": {}}, api=api)
        self.assertEqual(resultado["estado"], "ok")
        self.assertTrue(any("fallo de conexión de prueba" in linea for linea in salida.output))

    def test_preparar_hereda_base_mlx_y_gguf(self):
        modelos = json.loads(RUTA_FIXTURE.read_text(encoding="utf-8"))["modelos"]
        base = modelos["original"]
        perfil = {"ram_gib": 128, "techo_wired_gib": 128, "wired_reposo_gib": 20, "gpu_mib": 0}
        for formato in ("mlx", "gguf"):
            with self.subTest(formato=formato):
                derivado = {**modelos[formato], "sha": "b" * 40, "archivos": [
                    {"ruta": "model.gguf" if formato == "gguf" else "model.safetensors",
                     "tam": 1024, "sha256": "c" * 64}], "gated": False, "licencia": None,
                    "base_models": ["pruebas/sin-tarea", "baidu/Unlimited-SVG"],
                    "safetensors_total": None, "gguf": None, "descargas": 0, "likes": 0,
                    "modificado": None}
                with mock.patch.object(hf, "info_modelo", side_effect=[
                         derivado, {"repo": "pruebas/sin-tarea", "pipeline_tag": "tarea-no-catalogada"}, base
                     ]) as consulta_base, \
                     mock.patch.object(hf, "completar_config", side_effect=lambda actual, _token=None: actual), \
                     mock.patch.object(credenciales, "leer", return_value=None), \
                     mock.patch.object(hardware, "perfil", return_value=perfil), \
                     mock.patch.object(descargas, "_ya_dado_de_alta", return_value=None):
                    preparado = descargas.preparar({"origen": "hf", "repo": derivado["repo"]})
                self.assertEqual(preparado["modalidad"], "vector")
                self.assertEqual(preparado["clasificacion"]["tipo"], "otro")
                self.assertIn("model.gguf" if formato == "gguf" else "model.safetensors",
                              preparado["plan"]["archivos"])
                self.assertEqual([llamada.args[0] for llamada in consulta_base.call_args_list],
                                 [derivado["repo"], "pruebas/sin-tarea", "baidu/Unlimited-SVG"])

    def test_tarea_base_registra_motivo_de_fallo(self):
        info = {"repo": "pruebas/derivado", "base_models": ["pruebas/base"]}
        with self.assertLogs("gestor_modelos.hf_tareas", level="WARNING") as salida:
            tarea = hf_tareas.tarea_base_hf(info, lambda _repo: (_ for _ in ()).throw(
                RuntimeError("fallo de consulta")))
        self.assertIsNone(tarea)
        self.assertIn("fallo de consulta", " ".join(salida.output))

    def test_tarea_base_consulta_mas_de_un_repo_y_respeta_el_tope(self):
        info = {"repo": "pruebas/derivado", "base_models": [f"pruebas/base-{n}" for n in range(9)]}
        consultados = []

        def consultar(repo):
            consultados.append(repo)
            if repo == "pruebas/base-6":
                return {"pipeline_tag": "text-generation"}
            return {"pipeline_tag": "tarea-no-catalogada"}

        self.assertEqual(hf_tareas.tarea_base_hf(info, consultar), "text-generation")
        self.assertEqual(consultados, [f"pruebas/base-{n}" for n in range(7)])

    def test_formatos_pasivos_se_reconocen_sin_marcar_incompleto(self):
        for extension in ("onnx", "tflite", "mlxfn"):
            with self.subTest(extension=extension):
                info = {"pipeline_tag": "task-no-documentada", "archivos": [{"ruta": f"modelo.{extension}", "tam": 1,
                                                                                  "sha256": "0" * 64}], "tags": []}
                self.assertIn(extension, explorar._formatos([f"modelo.{extension}"], []))
                resultado = hf.clasificar(info)
                self.assertEqual(resultado["formato"], extension)
                self.assertEqual(resultado["tipo"], "otro")
                self.assertIn("reconocido", resultado["motivo"].lower())

    def test_modelo_svg_y_conversiones_heredan_tarea_del_base(self):
        modelos = json.loads(RUTA_FIXTURE.read_text(encoding="utf-8"))["modelos"]
        base, mlx, gguf = modelos["original"], modelos["mlx"], modelos["gguf"]
        for info in (base, mlx, gguf):
            with self.subTest(repo=info["repo"]):
                if info is not base:
                    info = {**info, "base_pipeline_tag": "image-text-to-text"}
                resultado = hf_tareas.clasificar(info)
                self.assertEqual((resultado["modalidad"], resultado["tarea"], resultado["descripcion"]),
                                 ("vector", "image-text-to-text", "Convierte imágenes en dibujos vectoriales (SVG) editables"))
                self.assertEqual(hf.clasificar({**info, "archivos": []})["tipo"], "otro")
                tarjeta = info.get("model_card_markdown")
                ficha = explorar._hf_info({**info, "archivos": [], "autor": "org"},
                                           card=tarjeta.encode("utf-8") if tarjeta else None, get=lambda _: dict)
                self.assertEqual((ficha["modalidad"], ficha["tarea"], ficha["descripcion"]),
                                 ("vector", "image-text-to-text", resultado["descripcion"]))
        ocr = hf_tareas.clasificar({"pipeline_tag": "image-text-to-text", "tags": ["ocr"]})
        self.assertEqual((ocr["modalidad"], ocr["subtipo"]), ("imagen", "ocr"))
        chat = hf_tareas.clasificar({"pipeline_tag": "image-text-to-text", "tags": ["vision-language"],
                                     "model_card_markdown": "A general visual assistant that answers questions."})
        self.assertEqual(chat["modalidad"], "multimodal")

    def test_ficha_hereda_task_del_id_base_sin_red(self):
        modelos = json.loads(RUTA_FIXTURE.read_text(encoding="utf-8"))["modelos"]
        derivado, base = modelos["mlx"], modelos["original"]
        consultas = []
        api = {"token": lambda _: None,
               "info_hf": lambda repo, revision, _: consultas.append((repo, revision)) or
               (base if repo == "baidu/Unlimited-SVG" else {
                   **derivado, "sha": "b" * 40, "archivos": [], "autor": "pruebas", "library_name": "mlx",
                   "gated": False, "licencia": None, "safetensors_total": None, "gguf": None, "descargas": 0,
                   "likes": 0, "modificado": None}),
               "leer_hf": lambda *_: b"", "arbol_hf": lambda *_: {"entradas": [], "completo": True},
               "derivados_hf": lambda *_: [], "avatar_hf": lambda _: None}
        request = {"version_contrato": 1, "proveedor": "hf", "operacion": "ficha", "consulta": None,
                   "cursor": None, "limite": 30, "referencia": {"repo": derivado["repo"]},
                   "filtros_hf": {}, "filtros_civitai": {}}
        resultado = explorar.explorar(request, api=api)
        item = resultado["items"][0]
        self.assertEqual(hf_tareas.clasificar({"pipeline_tag": "image-text-to-text"})["modalidad"], "multimodal")
        self.assertEqual(consultas, [(derivado["repo"], None), ("baidu/Unlimited-SVG", None)])
        self.assertEqual(resultado["red"]["peticiones_estimadas"], 9)
        self.assertEqual((resultado["estado"], item["modalidad"], item["tarea"], item["descripcion"]),
                         ("ok", "vector", "image-text-to-text", "Convierte imágenes en dibujos vectoriales (SVG) editables"))

    def test_ficha_recalcula_modalidad_guardada_al_leer_sin_perder_campos(self):
        registro_guardado = json.loads(RUTA_FICHA_LEGACY.read_text(encoding="utf-8"))["registro"]
        llamadas = []
        api = {"token": lambda _: None,
               "info_hf": lambda repo, revision, _token: llamadas.append((repo, revision)) or dict(registro_guardado),
               "leer_hf": lambda *_: b"",
               "arbol_hf": lambda *_: {"entradas": [], "completo": True},
               "derivados_hf": lambda *_: [], "avatar_hf": lambda _: None}
        solicitud = {"version_contrato": 1, "proveedor": "hf", "operacion": "ficha", "consulta": None,
                     "cursor": None, "limite": 30, "referencia": {"repo": registro_guardado["repo"]},
                     "filtros_hf": {}, "filtros_civitai": {}}
        with mock.patch.object(explorar, "_instalado_hf", return_value=False), \
                mock.patch.object(explorar, "_local_hf"):
            resultado = explorar.explorar(solicitud, api=api)
        item = resultado["items"][0]
        self.assertEqual(registro_guardado["modalidad"], "audio_voz")
        self.assertEqual((resultado["estado"], item["modalidad"]), ("ok", "audio"))
        self.assertEqual((item["id"], item["revision"], item["tarea"], item["descargas"], item["likes"]),
                         ("pruebas/audio-mlx-legacy", "a" * 40, "automatic-speech-recognition", 418, 12))
        self.assertEqual(llamadas, [("pruebas/audio-mlx-legacy", None)])


if __name__ == "__main__":
    unittest.main()
