"""Catálogo de proveedores. Pruebas productor/consumidor con dobles, sin red ni Llavero.

`Api` sustituye TODAS las funciones de hf.py/civitai.py/credenciales. GESTOR_PRUEBA aisla escrituras.
"""

from __future__ import annotations

# fmt: off
import json
import os
import subprocess
import sys
import tempfile
import threading
import time
import unittest

INTERNO = os.environ.get("GESTOR_TEST_INTERNO") == "1"
import re
from pathlib import Path

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos import rutas  # noqa: E402
from gestor_modelos.pruebas import entorno  # noqa: E402
CLAVES_ITEM = {"id", "nombre", "revision", "tipo", "tarea", "formatos", "cuantizaciones", "library_name",
    "parametros_por_tipo", "gguf_architecture", "gguf_context_length", "gguf_total_file_size", "bytes_total",
    "cabe_ahora", "compatibilidad_motivo", "compatibilidad_fuente", "metadatos_completos", "tags",
    "base_models", "licencia_hf", "permisos_civitai", "gated", "availability", "nsfw", "descargas",
    "likes", "actualizado", "archivos", "model_card_markdown",
    "imagen_previa",   # aditivo: URL https de la vista previa SFW de Civitai; null en HF
    "parametros",      # aditivo: número de parámetros de HF (antes se daba como bytes_total)
    # `explorar` (aditivos; vacíos o null en HF hasta `explorar`)
    "galeria", "versiones", "estadisticas", "creador", "modalidad", "modalidad_fuente",
    # Descripción saneada e insignias de Civitai; commits y «cabe» por cuantización de HF.
    "descripcion", "descripcion_enlaces", "actualizacion_disponible", "acceso_anticipado",
    "arbol_commits_completos", "cabe_por_cuantizacion",
    "idiomas",         # los que declara el autor, donde se habla; null en lo demás
    "otra_version_de",   # el modelo de este Mac del que es otra versión; null si no hay ninguno y en Civitai
    "subtipo", "evidencia",   # Aditivos: subtipo y evidencia de la clasificación; null en Civitai
    # `explorar` (aditivos; vacíos o null en Civitai)
    "autor", "autor_avatar", "libreria", "creado", "arbol", "arbol_completo", "derivados",
    # Aditivo: raíz donde `planificar` deja la descarga; null fuera de la ficha HF.
    "destino_hf",
    "encaje",   # aditivo: {cabe, bytes, memoria_gib, tope_gib, razon} de la versión que descargaría Brida; null en la lista de HF
    "rol", "local",    # Rol del ítem (modelo|draft) y lo que hay en disco, por archivo
    "instalado"}       # insignia INSTALADO: Civitai por version_id o hash; HF por la caché local
CLAVES_ARCHIVO = {"id", "nombre", "ruta", "formato", "bytes", "sha256", "pickle_scan", "virus_scan", "principal",
                  "rol", "instalado"}
CLAVES_SALIDA = {"version_contrato", "proveedor", "operacion", "capturado", "red", "lee_llavero", "estado",
    "items", "enums", "siguiente_cursor", "retry_after_s", "error"}


class TestEnSubproceso(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_en_subproceso(self):
        r = subprocess.run([sys.executable, "-m", "unittest", "gestor_modelos.pruebas.test_app_explorar", "-v"],
            cwd=LIB, capture_output=True, text=True, env={**os.environ,
            **entorno.entorno_aislado("gestor-b7-"), "GESTOR_TEST_INTERNO": "1",
            "PYTHONDONTWRITEBYTECODE": "1"})
        self.assertEqual(r.returncode, 0, r.stderr[-3000:])

        # Cuenta los tests internos del subproceso; 0 ejecutados es fallo.
        m_ran = re.search(r"^Ran (\d+) tests?", r.stderr, re.MULTILINE)
        m_omit = re.search(r"skipped=(\d+)", r.stderr)
        ran = int(m_ran.group(1)) if m_ran else 0
        omitidos = int(m_omit.group(1)) if m_omit else 0
        self.assertGreater(ran - omitidos, 0, f"el subproceso no ejecutó ningún test: {r.stderr[-2000:]}")
        print(f"INTERNO: Ran {ran} tests (omitidos={omitidos})")


class Api:
    """Dobles: registran llamadas, devuelven datos fijos del contrato."""

    def __init__(self, **cambios):
        self.llamadas, self.parametros = [], {}
        self.token = lambda proveedor: self._reg("token", proveedor)
        self.listar_hf = lambda p, t: self._reg("listar_hf", p, t)
        # Un repo id se resuelve contra su ficha, no con la búsqueda difusa.
        self.exacto_hf = lambda r, t: (self._reg("exacto_hf", r, t), self.resultado_exacto)[1]
        self.info_hf = lambda r, rev, t: self._reg("info_hf", r, rev, t)
        self.leer_hf = lambda r, sha, ruta, t: self._reg("leer_hf", r, ruta, t)
        self.enums_cv = lambda: self._reg("enums_cv")
        self.listar_cv = lambda p, t: self._reg("listar_cv", p, t)
        self.modelo_cv = lambda i, t: self._reg("modelo_cv", i, t)
        self.version_cv = lambda i, t: self._reg("version_cv", i, t)
        self.por_hash_cv = lambda sha, t: self._reg("por_hash_cv", sha, t)
        # Opcionales de la ficha HF; sin estos dobles la ficha usaría la red real.
        self.arbol_hf = lambda r, sha, t: (self._reg("arbol_hf", r, sha, t), {"entradas": [], "completo": True})[1]
        self.derivados_hf = lambda r, t: (self._reg("derivados_hf", r, t), [])[1]
        self.avatar_hf = lambda autor: (self._reg("avatar_hf", autor), None)[1]
        self.perfil = lambda: {"techo_wired_gib": 104.0, "wired_reposo_gib": 4.0}
        self.calibra = lambda: {}
        self.evaluar = lambda *a, **k: {"cabe": True, "motivo": "cabe con 131072 tokens",
            "memoria_gib": 60.0, "contexto": 131072, "tok_s": 40.0, "kv_kib": 128.0, "kv_fuente": "config"}
        self.resultado_hf, self.resultado_cv = ([], None), ([], None)
        self.resultado_exacto = None
        self.__dict__.update(cambios)

    def _reg(self, nombre, *args):
        self.llamadas.append(nombre)
        if args and isinstance(args[0], dict): self.parametros = args[0]
        if nombre == "listar_hf": return self.resultado_hf
        if nombre == "listar_cv": return self.resultado_cv
        if nombre == "enums_cv": return {"tipos": ["Checkpoint", "LORA"], "base_models": ["SDXL 1.0"]}
        if nombre == "leer_hf": return b"# Modelo\n" + b"x" * 10
        if nombre == "info_hf": return {"repo": args[0], "sha": "a" * 40, "archivos": [], "tags": [],
            "config": {}, "gguf": None, "gated": False, "licencia": None, "safetensors_total": None,
            "descargas": 0, "likes": 0, "modificado": None, "pipeline_tag": None, "library_name": None}
        return {}


class ErrorFalso(RuntimeError):
    def __init__(self, mensaje, codigo=None, retry_after_s=None):
        super().__init__(mensaje)
        self.codigo, self.retry_after_s = codigo, retry_after_s


def entrada(**cambios):
    datos = {"version_contrato": 1, "proveedor": "hf", "operacion": "buscar", "consulta": None,
             "cursor": None, "limite": 30, "referencia": {}, "filtros_hf": {}, "filtros_civitai": {}}
    datos.update(cambios)
    return datos


def modulo():
    from gestor_modelos import explorar
    return explorar


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestValidacion(unittest.TestCase):
    def setUp(self): self.mod = modulo()

    def test_parametros_invalidos_no_hacen_red(self):
        casos = [entrada(version_contrato=2), entrada(proveedor="otro"), entrada(operacion="images"),
            entrada(limite=0), entrada(limite=101), entrada(limite="30"), entrada(limite=True),
            entrada(filtros_hf={"sort": "mal"}), entrada(filtros_hf={"direction": 1}),
            entrada(filtros_hf={"campo_inventado": 1}),
            entrada(proveedor="civitai", operacion="enums", filtros_hf={"sort": "likes"}),
            entrada(proveedor="civitai", filtros_civitai={"checkpointType": "Standard"}),
            entrada(proveedor="civitai", filtros_civitai={"sort": "newest"}),
            entrada(proveedor="civitai", filtros_civitai={"period": "Siempre"}),
            entrada(proveedor="civitai", filtros_civitai={"formatos": ["PickleTensor"]}),
            entrada(proveedor="civitai", filtros_civitai={"allow_commercial_use": "Image"}),
            entrada(proveedor="civitai", filtros_civitai={"allowCommercialUse": "Image"}),
            # La modalidad solo admite la taxonomía común.
            entrada(proveedor="civitai", filtros_civitai={"modalidades": ["holograma"]}),
            entrada(proveedor="civitai", filtros_civitai={"modalidades": "video"}),
            # Civitai con texto y sin cursor ya no se rechaza: es la primera página
            # (test_app_despacho.test_primera_pagina_civitai_con_texto_sin_cursor). Un cursor sin firma, sí.
            entrada(proveedor="civitai", consulta="x", cursor="mc1:eA.0000000000000000")]
        for datos in casos:
            api = Api()
            r = self.mod.explorar(datos, api=api.__dict__)
            self.assertEqual((r["estado"], r["error"]["codigo"]), ("error", "entrada"), datos)
            self.assertEqual(api.llamadas, [], datos)

    def test_operaciones_de_un_solo_proveedor(self):
        for datos in (entrada(operacion="enums"), entrada(operacion="por_hash",
                      referencia={"sha256": "a" * 64}),
                      entrada(proveedor="civitai", operacion="por_hash", referencia={"sha256": "xyz"})):
            self.assertEqual(self.mod.explorar(datos, api=Api().__dict__)["error"]["codigo"], "entrada", datos)

    def test_referencia_hf_y_campos_cruzados(self):
        for datos in (entrada(referencia={"repo": "a b"}), entrada(referencia={"revision": "a" * 200}),
                      entrada(referencia={"modelo_id": 5}),
                      entrada(proveedor="civitai", referencia={"repo": "org/modelo"})):
            self.assertEqual(self.mod.explorar(datos, api=Api().__dict__)["error"]["codigo"], "entrada", datos)


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestBuscarHf(unittest.TestCase):
    def setUp(self):
        self.mod = modulo()
        self.items = [{"repo": "org/uno", "descargas": 100, "likes": 5, "tendencia": 1.0,
            "safetensors_total": 8 * 1024**3, "library_name": "mlx", "tags": ["gguf", "4-bit"],
            "gated": "manual", "modificado": "2026-11-20", "pipeline_tag": "text-generation"},
            {"repo": "org/dos", "descargas": 2, "likes": 0, "tendencia": 0.1, "safetensors_total": None,
            "library_name": None, "tags": [], "gated": False, "modificado": None, "pipeline_tag": None}]

    def test_busca_sin_peticion_por_resultado_y_metadatos_insuficientes(self):
        api = Api()
        api.resultado_hf = (self.items, "cursor-opaco")
        r = self.mod.explorar(entrada(consulta="modelo"), api=api.__dict__)
        self.assertEqual(api.llamadas.count("listar_hf"), 1)
        self.assertEqual(r["estado"], "ok")
        self.assertEqual(set(r), CLAVES_SALIDA)
        for item in r["items"]:
            self.assertEqual(set(item), CLAVES_ITEM)
            self.assertIsNone(item["cabe_ahora"])
            self.assertIsNone(item["compatibilidad_fuente"])
            self.assertFalse(item["metadatos_completos"])
            self.assertIsNone(item["permisos_civitai"])
        self.assertEqual(r["items"][0]["gated"], "manual")
        self.assertIs(r["items"][1]["gated"], False)
        self.assertTrue(r["siguiente_cursor"].startswith("mc1:"))
        self.assertEqual((r["red"]["proveedores"], r["lee_llavero"]), (["hf"], True))
        self.assertTrue(r["red"]["usa"])

    def test_repo_id_se_resuelve_por_identidad(self):
        # Un repo id no pasa por la búsqueda difusa: sale su propia ficha o nada.
        api = Api()
        api.resultado_exacto = [self.items[0]]
        r = self.mod.explorar(entrada(consulta="org/uno"), api=api.__dict__)
        self.assertEqual(api.llamadas.count("exacto_hf"), 1)
        self.assertEqual(api.llamadas.count("listar_hf"), 0)
        self.assertEqual([i["id"] for i in r["items"]], ["org/uno"])
        self.assertIsNone(r["siguiente_cursor"])
        self.assertEqual(r["estado"], "ok")

    def test_repo_id_inexistente_no_devuelve_parecidos(self):
        api = Api()
        api.resultado_exacto = None
        # Aunque la búsqueda difusa tendría resultados, no se consulta.
        api.resultado_hf = ([self.items[1], self.items[0]], "cursor-opaco")
        r = self.mod.explorar(entrada(consulta="org/no-existe"), api=api.__dict__)
        self.assertEqual(api.llamadas.count("listar_hf"), 0)
        self.assertEqual((r["estado"], r["items"]), ("sin_resultados", []))

    def test_texto_libre_sigue_usando_la_busqueda_del_hub(self):
        api = Api()
        api.resultado_hf = ([{"repo": "org/qwen", "tags": ["qwen"]}], None)
        r = self.mod.explorar(entrada(consulta="qwen"), api=api.__dict__)
        self.assertEqual(api.llamadas.count("listar_hf"), 1)
        self.assertEqual(api.llamadas.count("exacto_hf"), 0)
        self.assertEqual(r["items"][0]["id"], "org/qwen")

    def test_parametros_hf_seguros(self):
        api = Api()
        api.resultado_hf = ([{"repo": "org/uno"}], None)
        datos = entrada(consulta="q", limite=7, filtros_hf={"sort": "likes", "direction": -1, "author": "org"})
        datos["cursor"] = self.mod.cursor_de("c", datos)
        r = self.mod.explorar(datos, api=api.__dict__)
        p = api.parametros
        self.assertEqual((p["direction"], p["limit"], p["search"], p["cursor"]), (-1, 7, "q", "c"))
        self.assertNotIn("page", p)
        self.assertNotIn("usedStorage", json.dumps(p))
        self.assertEqual(r["estado"], "ok")

    def test_apps_hf_admite_etiquetas_libres_y_rechaza_sintaxis_insegura(self):
        api = Api()
        api.resultado_hf = ([{"repo": "org/uno"}], None)
        datos = entrada(consulta="q", filtros_hf={"apps": ["mlx-community", "ollama"]})
        r = self.mod.explorar(datos, api=api.__dict__)
        self.assertEqual(r["estado"], "ok")
        self.assertEqual(api.parametros["apps"], ["mlx-community", "ollama"])
        for app in ("bad app", "../x", "x&author=evil", "a" * 41):
            invalida = Api()
            resultado = self.mod.explorar(
                entrada(consulta="q", filtros_hf={"apps": ["ollama", app]}), api=invalida.__dict__
            )
            self.assertEqual(resultado["estado"], "error", app)
            self.assertEqual(invalida.llamadas, [], app)

    def test_pagina_siguiente_con_cursor_real_emitido(self):
        # Cursor opaco largo, como el de `Link: rel="next"` de HF (~260 caracteres).
        raw = "eyJwIjoxfQ" + "a" * 250
        api = Api()
        api.resultado_hf = ([self.items[0]], raw)
        datos = entrada(consulta="modelo")
        primera = self.mod.explorar(datos, api=api.__dict__)
        token = primera["siguiente_cursor"]
        self.assertTrue(token.startswith("mc1:"))
        self.assertLessEqual(len(token), 400)   # El validador acepta lo que emitimos
        api.resultado_hf = ([self.items[1]], None)
        segunda = self.mod.explorar({**datos, "cursor": token}, api=api.__dict__)
        self.assertEqual(segunda["estado"], "ok")
        self.assertIsNone(segunda["error"])
        self.assertEqual(api.parametros["cursor"], raw)   # llega íntegro al proveedor

    def test_sin_resultados_y_cursor_nulo(self):
        r = self.mod.explorar(entrada(), api=Api().__dict__)
        self.assertEqual((r["estado"], r["siguiente_cursor"], r["error"]), ("sin_resultados", None, None))


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestFichaHf(unittest.TestCase):
    def setUp(self): self.mod = modulo()

    def _api(self):
        api = Api()
        api.info_hf = lambda r, rev, t: {"repo": r, "sha": "b" * 40, "tags": ["gguf", "Q4_K_M"],
            "pipeline_tag": "text-generation", "library_name": "llama.cpp", "gated": "auto", "licencia": "mit",
            "descargas": 10, "likes": 2, "modificado": "2026-11-21", "safetensors_total": 12 * 1024**3,
            "gguf": None, "config": {"model_type": "llama", "max_position_embeddings": 131072,
                                     "hidden_size": 4096, "num_hidden_layers": 32},
            "archivos": [{"ruta": "pesos-Q4_K_M.gguf", "tam": 12 * 1024**3, "sha256": "c" * 64},
                         {"ruta": "config.json", "tam": 500, "sha256": None}]}
        api.leer_hf = lambda r, sha, ruta, t: b"<script>malo</script>\x00# Ficha\n" + b"x" * 10
        return api

    def test_un_readme_que_llega_cortado_no_deja_sin_ficha(self):
        api = self._api()

        def cortado(*a):
            raise self.mod.RespuestaCortada()

        api.leer_hf = cortado
        r = self.mod.explorar(entrada(operacion="ficha", referencia={"repo": "org/modelo", "revision": "main"}),
                              api=api.__dict__)
        self.assertEqual((r["estado"], len(r["items"])), ("ok", 1))
        self.assertIsNone(r["items"][0]["model_card_markdown"])
        self.assertTrue(r["items"][0]["archivos"])

    def test_ficha_completa_y_model_card_saneado(self):
        api = self._api()
        r = self.mod.explorar(entrada(operacion="ficha", referencia={"repo": "org/modelo", "revision": "main"}),
                              api=api.__dict__)
        item = r["items"][0]
        self.assertEqual(set(item), CLAVES_ITEM)
        self.assertEqual((item["revision"], item["licencia_hf"], item["gated"]), ("b" * 40, "mit", "auto"))
        # La ficha publica la raíz configurada para enseñarla antes de planificar.
        self.assertEqual(item["destino_hf"], rutas.HF_HUB)
        self.assertEqual((item["cabe_ahora"], item["compatibilidad_fuente"], item["metadatos_completos"]),
                         (True, "ajuste.evaluar", True))
        self.assertEqual(len(item["archivos"]), 2)
        self.assertEqual(set(item["archivos"][0]), CLAVES_ARCHIVO)
        self.assertEqual(item["archivos"][0]["sha256"], "c" * 64)
        self.assertTrue(item["cuantizaciones"])
        self.assertNotIn("<script>", item["model_card_markdown"])
        self.assertNotIn("\x00", item["model_card_markdown"])

    def test_miles_de_marcas_sin_cerrar_no_paran_la_ficha(self):
        for marca in ("<", "[", "![", "[a](", "![](", "\n[", "[a] ", "&lt;"):
            with self.subTest(marca=marca):
                inicio = time.perf_counter()
                self.mod._saneo_card((marca * (128 * 1024 // len(marca))).encode())
                self.assertLess(time.perf_counter() - inicio, 3)

    def test_un_numero_enorme_no_deja_la_ficha_sin_abrir(self):
        for cifras, visto in (("1" * 5000, "\ufffd"), ("0" * 5000 + "65", "A")):
            with self.subTest(cifras=len(cifras)):
                self.assertEqual(self.mod._saneo_card(f"Hola &#{cifras}; ya".encode()).split(), ["Hola", visto, "ya"])

    def test_un_enlace_y_una_insignia_no_dejan_su_direccion(self):
        for card in ("Mira [la guía](https://a.example/b) ya", "Mira [![CI](https://a.example/i.svg)](https://a.example/b) ya",
                     "Mira [la guía][1] ya\n\n[1]: https://a.example/b", "Mira [![CI][i]][1] ya\n\n[1]: https://a.example/b",
                     "Mira <!-- <b>nota</b>\ninterna --> ya"):
            with self.subTest(card=card):
                self.assertEqual(self.mod._saneo_card(card.encode()).split(), ["Mira", "ya"])

    def _ficha_desde_respuesta_hf(self, **declarado):
        """Respuesta cruda de /api/models/<repo> -> `_info_hf` -> ficha, sin red."""
        from unittest import mock
        cruda = {"id": "org/modelo-GGUF", "sha": "d" * 40, "tags": ["gguf"], "siblings": [],
                 "pipeline_tag": "text-generation", "library_name": "gguf", **declarado}
        with mock.patch.object(self.mod, "_json_url", return_value=cruda):
            info = self.mod._info_hf(None, "org/modelo-GGUF", None, None, None)
        api = self._api()
        api.info_hf = lambda r, rev, t: info
        r = self.mod.explorar(entrada(operacion="ficha", referencia={"repo": "org/modelo-GGUF"}), api=api.__dict__)
        return r["items"][0]

    def test_inv_desc_01_la_ficha_publica_el_modelo_base_de_la_tarjeta_como_texto(self):
        item = self._ficha_desde_respuesta_hf(cardData={"base_model": "Qwen/Qwen2.5-0.5B-Instruct"})
        self.assertEqual(item["base_models"], ["Qwen/Qwen2.5-0.5B-Instruct"])

    def test_inv_desc_01_la_ficha_publica_los_modelos_base_en_lista_y_etiquetas_sin_duplicar(self):
        item = self._ficha_desde_respuesta_hf(
            cardData={"base_model": ["org/base-a", "org/base-b"]},
            tags=["gguf", "base_model:org/base-a", "base_model:quantized:org/base-c", "license:mit"])
        self.assertEqual(item["base_models"], ["org/base-a", "org/base-b", "org/base-c"])

    def test_inv_desc_01_una_ficha_sin_base_declarada_deja_la_lista_vacia(self):
        item = self._ficha_desde_respuesta_hf(cardData={"license": "mit", "base_model": {"no": "valido"}})
        self.assertEqual(item["base_models"], [])

    def test_archivos_no_lee_model_card(self):
        api = self._api()
        r = self.mod.explorar(entrada(operacion="archivos", referencia={"repo": "org/modelo"}), api=api.__dict__)
        self.assertEqual(len(r["items"][0]["archivos"]), 2)
        self.assertNotIn("leer_hf", api.llamadas)
        self.assertIsNone(r["items"][0]["model_card_markdown"])


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestCivitai(unittest.TestCase):
    def setUp(self): self.mod = modulo()

    def _modelo(self):
        return {"id": 42, "name": "Modelo CV", "type": "Checkpoint", "nsfw": False, "availability": "Public",
            "supportsGeneration": True, "allowNoCredit": False, "allowCommercialUse": ["Image", "RentCivit"],
            "allowDerivatives": True, "allowDifferentLicense": False, "stats": {"downloadCount": 99},
            "tags": ["fantasy"], "modelVersions": [{"id": 7, "baseModel": "SDXL 1.0", "name": "v1"}]}

    def test_buscar_civitai_nsfw_false_y_permisos_en_array(self):
        api = Api()
        api.resultado_cv = ([self._modelo()], "sig")
        datos = entrada(proveedor="civitai", consulta="q",
            filtros_civitai={"types": ["Checkpoint"], "checkpoint_type": "Trained",
                             "allow_commercial_use": ["Image"]})
        datos["cursor"] = self.mod.cursor_de("cursor-q", datos)
        r = self.mod.explorar(datos, api=api.__dict__)
        self.assertEqual(api.parametros["nsfw"], "false")                # sin pedirlo, lo de Ajustes, que viene apagado
        self.assertNotIn("page", api.parametros)
        self.assertEqual(api.parametros["cursor"], "cursor-q")
        item = r["items"][0]
        self.assertEqual(set(item), CLAVES_ITEM)
        self.assertEqual(item["permisos_civitai"]["allow_commercial_use"], ["Image", "RentCivit"])
        self.assertIs(item["nsfw"], False)
        self.assertEqual((item["base_models"], r["red"]["proveedores"]), (["SDXL 1.0"], ["civitai"]))
        self.assertTrue(r["siguiente_cursor"].startswith("mc1:"))

    def test_modalidad_en_la_consulta_filtra_y_firma_el_cursor(self):
        # La modalidad de `explorar` viaja en `filtros_civitai` y el backend
        # filtra con su misma tabla `type`+`baseModel`. El cursor queda ligado a
        # esa consulta: sin la modalidad no vale.
        video = {"id": 1, "name": "Vídeo", "type": "MotionModule", "nsfw": False,
            "modelVersions": [{"id": 11, "baseModel": "AnimateDiff", "name": "v1"}]}
        imagen = {"id": 2, "name": "Imagen", "type": "Checkpoint", "nsfw": False,
            "modelVersions": [{"id": 22, "baseModel": "SDXL 1.0", "name": "v1"}]}
        api = Api()
        api.resultado_cv = ([video, imagen], "sig")
        datos = entrada(proveedor="civitai", filtros_civitai={"modalidades": ["video"]})
        r = self.mod.explorar(datos, api=api.__dict__)
        self.assertEqual([i["id"] for i in r["items"]], ["1"])
        self.assertEqual(r["items"][0]["modalidad"], "video")
        self.assertEqual(api.parametros["types"], [])    # la modalidad no se traduce en `types`
        self.assertTrue(r["siguiente_cursor"].startswith("mc1:"))
        # Sin la modalidad, el cursor emitido es de otra consulta.
        rechazo = self.mod.explorar(entrada(proveedor="civitai", cursor=r["siguiente_cursor"]),
                                   api=Api().__dict__)
        self.assertEqual((rechazo["estado"], rechazo["error"]["codigo"]), ("error", "entrada"))
        # Con «todas» (sin lista) entran las dos y el cursor sigue siendo válido.
        todas = Api()
        todas.resultado_cv = ([video, imagen], None)
        r = self.mod.explorar(entrada(proveedor="civitai"), api=todas.__dict__)
        self.assertEqual([i["id"] for i in r["items"]], ["1", "2"])

    def test_al_abrir_civitai_solo_se_piden_modelos_de_hoy_que_brida_sabe_usar(self):
        bases = ["SD 1.5", "SD 1.5 Hyper", "SDXL 1.0", "Pony", "Illustrious", "Flux.1 D", "Base que nadie conoce", "Krea 2",
                 "Qwen 2.1", "ZImageTurbo", "Flux.3 Klein", "MiniMax H3", "Wan Video 2.2 T2V-A14B"]
        api = Api(enums_cv=lambda: {"tipos": ["Checkpoint", "LORA", "Workflows", "UNet"], "base_models": bases})
        api.resultado_cv = ([{"id": 1, "name": "Mezcla", "type": "Checkpoint", "modelVersions": [
            {"id": 11, "baseModel": "Illustrious", "files": []}, {"id": 12, "baseModel": "Krea 2", "files": []}]}], None)
        civitai = {"proveedor": "civitai", "filtros_civitai": {"vigentes": True, "period": "Month"}}
        r = self.mod.explorar(entrada(**civitai), api=api.__dict__)
        self.assertEqual(r["estado"], "ok", r["error"])
        self.assertEqual(api.parametros["baseModels"], bases[7:])
        self.assertEqual((api.parametros["types"], api.parametros["period"]), (["Checkpoint", "UNet"], "Month"))
        # La tarjeta enseña y descarga la versión de hoy, aunque la primera del modelo sea de otra base.
        self.assertEqual((r["items"][0]["revision"], r["items"][0]["base_models"][0]), ("12", "Krea 2"))
        # Lo antiguo sigue ahí para quien lo pide.
        for pedido in ({}, {"base_models": ["SDXL 1.0"]}):
            api = Api()
            self.mod.explorar(entrada(proveedor="civitai", filtros_civitai=pedido), api=api.__dict__)
            self.assertEqual((api.parametros["baseModels"], api.parametros["types"]), (pedido.get("base_models", []), []))

    def test_minimax_h3_es_video_y_su_version_de_imagen_no(self):
        self.assertEqual([self.mod._modalidad_cv("Checkpoint", [b])[0] for b in ("MiniMax H3", "MiniMax H3 Image")],
                         ["video", "imagen"])

    def test_enums_y_por_hash(self):
        api = Api()
        r = self.mod.explorar(entrada(proveedor="civitai", operacion="enums"), api=api.__dict__)
        self.assertEqual((r["items"], r["enums"], r["lee_llavero"]), ([],
            {"tipos": ["Checkpoint", "LORA"], "base_models": ["SDXL 1.0"]}, False))
        api.por_hash_cv = lambda sha, t: {"id": 7, "modelId": 42, "air": "urn:air:x", "baseModel": "SDXL 1.0",
            "files": [], "model": {"id": 42, "name": "Modelo CV", "type": "Checkpoint"}}
        r = self.mod.explorar(entrada(proveedor="civitai", operacion="por_hash",
            referencia={"sha256": "a" * 64}), api=api.__dict__)
        item = r["items"][0]
        self.assertEqual((item["revision"], item["nombre"], item["tipo"], item["base_models"]),
                         ("7", "Modelo CV", "Checkpoint", ["SDXL 1.0"]))
        self.assertIsNone(r["error"])


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestErrores(unittest.TestCase):
    def setUp(self): self.mod = modulo()

    def test_401_y_429_tipados_sin_secreto(self):
        api = Api()
        api.token = lambda proveedor: "hf_secreto_no_debe_aparecer"
        api.listar_hf = lambda p, t: (_ for _ in ()).throw(ErrorFalso(
            "401 con hf_secreto_no_debe_aparecer en la URL https://x/?token=abc", 401))
        r = self.mod.explorar(entrada(), api=api.__dict__)
        self.assertEqual(r["estado"], "requiere_cuenta")
        self.assertNotIn("hf_secreto", json.dumps(r, ensure_ascii=False))
        self.assertNotIn("https://", json.dumps(r, ensure_ascii=False))
        api.listar_hf = lambda p, t: (_ for _ in ()).throw(ErrorFalso("429", 429, 90))
        r = self.mod.explorar(entrada(), api=api.__dict__)
        self.assertEqual((r["estado"], r["retry_after_s"]), ("rate_limit", 90))

    def test_error_generico_y_404(self):
        for exc, estado in ((ErrorFalso("boom"), "error"), (ErrorFalso("no", 404), "sin_resultados")):
            api = Api()
            api.listar_hf = lambda p, t, e=exc: (_ for _ in ()).throw(e)
            r = self.mod.explorar(entrada(), api=api.__dict__)
            self.assertEqual(r["estado"], estado)
            self.assertIsNotNone(r["error"]["codigo"])


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestRedHostil(unittest.TestCase):
    """Portal de hotel (200 con HTML) y cuerpo cortado a mitad: mensaje claro y reintento del corte."""

    def setUp(self):
        from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
        from unittest import mock

        self.mod = modulo()
        self.dormidos = []

        class Manejador(BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"

            def log_message(self, *a):
                pass

            def do_GET(self):
                servidor = self.server
                servidor.peticiones += 1
                if servidor.modo == "ocupado_y_truncado" and servidor.peticiones % 3:
                    self.send_response(503)
                    self.send_header("Content-Length", "0")
                    self.end_headers()
                elif servidor.modo == "portal":
                    cuerpo = b"<html><body>Hotel: identificate</body></html>"
                    self.send_response(200)
                    self.send_header("Content-Type", "text/html")
                    self.send_header("Content-Length", str(len(cuerpo)))
                    self.end_headers()
                    self.wfile.write(cuerpo)
                elif servidor.modo in ("truncado", "ocupado_y_truncado") or (servidor.modo == "corta_una_vez" and servidor.peticiones == 1):
                    self.send_response(200)
                    self.send_header("Content-Type", "application/json")
                    self.send_header("Content-Length", "5000")
                    self.end_headers()
                    self.wfile.write(b'[{"id": "org/repo", "downloads": 1')
                    self.wfile.flush()
                    self.close_connection = True
                else:
                    cuerpo = b'[{"id": "org/repo", "downloads": 1}]'
                    self.send_response(200)
                    self.send_header("Content-Type", "application/json")
                    self.send_header("Content-Length", str(len(cuerpo)))
                    self.end_headers()
                    self.wfile.write(cuerpo)

        self.http = ThreadingHTTPServer(("127.0.0.1", 0), Manejador)
        self.http.modo = "portal"
        self.http.peticiones = 0
        threading.Thread(target=self.http.serve_forever, daemon=True).start()
        self.addCleanup(self.http.server_close)
        self.addCleanup(self.http.shutdown)
        from gestor_modelos import hf
        parche = mock.patch.object(hf, "HOST", f"http://127.0.0.1:{self.http.server_address[1]}")
        parche.start()
        self.addCleanup(parche.stop)

    def _buscar(self, modo):
        self.http.modo = modo
        self.http.peticiones = 0
        return self.mod.explorar(entrada(consulta="qwen"), api={"token": lambda p: None},
                                 dormir=self.dormidos.append)

    def test_portal_de_hotel_da_mensaje_en_espanol_no_un_error_de_python(self):
        r = self._buscar("portal")
        self.assertEqual((r["estado"], r["error"]["codigo"]), ("error", "proveedor"))
        self.assertIn("no es JSON", r["error"]["mensaje"])
        self.assertNotIn("Expecting", r["error"]["mensaje"])
        self.assertNotIn("JSONDecodeError", r["error"]["mensaje"])

    def test_cuerpo_cortado_reintenta_y_lo_explica_en_espanol(self):
        r = self._buscar("truncado")
        self.assertEqual((r["estado"], r["error"]["codigo"]), ("error", "proveedor"))
        self.assertIn("cortada", r["error"]["mensaje"])
        self.assertNotIn("Expecting", r["error"]["mensaje"])
        self.assertEqual(self.http.peticiones, 3)       # intento inicial y dos reintentos
        self.assertEqual(len(self.dormidos), 2)

    def test_los_reintentos_del_corte_y_los_de_la_conexion_no_se_multiplican(self):
        r = self._buscar("ocupado_y_truncado")
        self.assertEqual(r["estado"], "error")
        self.assertEqual(self.http.peticiones, 3)
        self.assertEqual(self.dormidos, [])

    def test_no_se_espera_mas_alla_del_plazo(self):
        reloj = iter([0.0, 0.0, 24.8])
        plazo = self.mod._Plazo(reloj=lambda: next(reloj, 24.8))
        plazo.dormir = self.dormidos.append

        def leer():
            plazo.resto()
            raise self.mod.RespuestaCortada()

        with self.assertRaises(self.mod.RespuestaCortada):
            self.mod._reintentar_si_cortada(leer, plazo)
        self.assertEqual(self.dormidos, [])

    def test_la_ficha_el_arbol_y_los_archivos_tambien_se_recuperan_de_un_corte(self):
        for nombre, args in (("info_hf", ("org/repo", None, None)), ("arbol_hf", ("org/repo", "a" * 40, None)),
                             ("leer_hf", ("org/repo", "a" * 40, "README.md", None))):
            with self.subTest(nombre=nombre):
                self.http.modo, self.http.peticiones = "corta_una_vez", 0
                plazo = self.mod._Plazo()
                plazo.dormir = self.dormidos.append
                leer = self.mod._por_defecto(plazo)[nombre]
                if nombre == "info_hf":   # el doble no publica el commit: se llega a leer la respuesta entera
                    with self.assertRaisesRegex(RuntimeError, "no devolvió la versión del modelo"):
                        leer(*args)
                else:
                    leer(*args)
                self.assertEqual(self.http.peticiones, 2)

    def test_corte_pasajero_se_recupera_con_el_reintento(self):
        r = self._buscar("corta_una_vez")
        self.assertEqual(r["estado"], "ok")
        self.assertEqual([i["id"] for i in r["items"]], ["org/repo"])
        self.assertEqual(self.http.peticiones, 2)


if __name__ == "__main__": unittest.main()
# fmt: on
