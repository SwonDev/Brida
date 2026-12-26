"""Integración del indexado y la búsqueda (una prueba por defecto).

Con el catálogo y los embeddings simulados en loopback (GESTOR_PRUEBA aísla el estado; nunca
hay red ni disco real). Reutiliza los dobles de test_app_busqueda (servidor falso y _vector)
para no duplicar.
"""

from __future__ import annotations

import http.server
import json
import os
import shutil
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

from gestor_modelos.pruebas import entorno  # noqa: E402,F401

CATALOGO_PRUEBA = {
    "a-mlx": {"motor": "omlx", "contexto": 131072, "vision": False, "origen": "override", "pesos_gib": 1.0},
    "b-mlx": {"motor": "omlx", "contexto": 262144, "vision": False, "origen": "override", "pesos_gib": 2.0},
    "c-gguf": {"motor": "llamacpp", "contexto": 131072, "vision": False, "origen": "override", "pesos_gib": 12.5},
}

_ESTADO_PARCIAL = {"hits": 0}


def _exigir_aislado():
    from gestor_modelos import rutas
    if not rutas.aislado():
        raise AssertionError("prueba sin GESTOR_PRUEBA: no se escribe el estado real")


def _setUp_base(self):
    _exigir_aislado()
    from gestor_modelos import rutas, util
    util.guardar_json(rutas.CATALOGO, dict(CATALOGO_PRUEBA))


def _tearDown_base():
    from gestor_modelos import rutas
    shutil.rmtree(rutas.estado("busqueda/"), ignore_errors=True)


def _escritorio_pruebas():
    from gestor_modelos import rutas
    return rutas.NVME_PRUEBAS


# ── Servidores falsos con fallas personalizadas ─────────────────────────────

def _handler_parcial():
    from gestor_modelos.pruebas.test_app_busqueda import _vector

    class _H(http.server.BaseHTTPRequestHandler):
        def log_message(self, *a):
            pass

        def do_POST(self):
            try:
                _ESTADO_PARCIAL["hits"] += 1
                cuerpo = json.loads(self.rfile.read(int(self.headers.get("Content-Length") or 0)))
                entradas = cuerpo["input"]
                if _ESTADO_PARCIAL["hits"] <= 3:  # query + 2 lotes de documentos
                    datos = [{"embedding": _vector(t), "index": i} for i, t in enumerate(entradas)]
                    payload = json.dumps({"data": datos}).encode()
                    self.send_response(200)
                    self.send_header("Content-Length", str(len(payload)))
                    self.end_headers()
                    self.wfile.write(payload)
                else:  # lotes posteriores → 500 (presupuesto agotado)
                    self.send_response(500)
                    self.send_header("Content-Length", "2")
                    self.end_headers()
                    self.wfile.write(b"{}")
            except Exception:
                self.send_error(400)

    return _H


def _crear_fallo_parcial():
    _ESTADO_PARCIAL["hits"] = 0
    servidor = http.server.ThreadingHTTPServer(("127.0.0.1", 0), _handler_parcial())
    t = threading.Thread(target=servidor.serve_forever, daemon=True)
    t.start()
    return servidor, f"http://127.0.0.1:{servidor.server_address[1]}"


def _handler_malformado():
    from gestor_modelos.pruebas.test_app_busqueda import _vector

    class _H(http.server.BaseHTTPRequestHandler):
        def log_message(self, *a):
            pass

        def do_POST(self):
            try:
                cuerpo = json.loads(self.rfile.read(int(self.headers.get("Content-Length") or 0)))
                if cuerpo.get("task") == "query":
                    # Consulta con embedding inválido: no es una lista numérica.
                    payload = json.dumps({"data": [{"embedding": "no-soy-un-vector", "index": 0}]}).encode()
                else:
                    # Lote con vectores de 17 dimensión contra consulta de 16.
                    entradas = cuerpo["input"]
                    datos = [{"embedding": _vector(t, dims=17), "index": i} for i, t in enumerate(entradas)]
                    payload = json.dumps({"data": datos}).encode()
                self.send_response(200)
                self.send_header("Content-Length", str(len(payload)))
                self.end_headers()
                self.wfile.write(payload)
            except Exception:
                self.send_error(400)

    return _H


def _crear_malformado():
    servidor = http.server.ThreadingHTTPServer(("127.0.0.1", 0), _handler_malformado())
    t = threading.Thread(target=servidor.serve_forever, daemon=True)
    t.start()
    return servidor, f"http://127.0.0.1:{servidor.server_address[1]}"


class TestEnSubproceso(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_en_subproceso(self):
        from gestor_modelos import rutas
        sandbox = tempfile.mkdtemp(prefix="gestor-o5a-", dir=rutas.NVME_PRUEBAS)
        try:
            r = subprocess.run([sys.executable, "-m", "unittest",
                                "gestor_modelos.pruebas.test_facetas_integracion.TestO5aIntegration",
                                "gestor_modelos.pruebas.test_facetas_integracion.TestFabricanteFichaCache",
                                "gestor_modelos.pruebas.test_facetas_integracion.TestCabeEstimado",
                                "gestor_modelos.pruebas.test_facetas_integracion.TestMoeYParametros", "-v"],
                               cwd=LIB, capture_output=True, text=True,
                               env=entorno.entorno_aislado(sandbox=sandbox, GESTOR_TEST_INTERNO="1", PYTHONDONTWRITEBYTECODE="1"))
            self.assertEqual(r.returncode, 0, r.stdout[-3000:] + r.stderr[-3000:])
            # El guard de «todo omitido» solo cuenta el proceso externo: el recuento interno se
            # comprueba aquí, calculado desde las cuatro clases internas (nunca un número fijo).
            clases = (TestO5aIntegration, TestFabricanteFichaCache, TestCabeEstimado, TestMoeYParametros)
            esperado = sum(unittest.TestLoader().loadTestsFromTestCase(c).countTestCases() for c in clases)
            self.assertGreater(esperado, 0)
            self.assertIn(f"Ran {esperado} tests", r.stderr, r.stdout[-3000:] + r.stderr[-3000:])
            self.assertNotIn("skipped=", r.stderr)
            # Cuenta los tests internos del subproceso; 0 ejecutados es fallo.
            m_ran = re.search(r"^Ran (\d+) tests?", r.stderr, re.MULTILINE)
            m_omit = re.search(r"skipped=(\d+)", r.stderr)
            ran = int(m_ran.group(1)) if m_ran else 0
            omitidos = int(m_omit.group(1)) if m_omit else 0
            self.assertGreater(ran - omitidos, 0, f"el subproceso no ejecutó ningún test: {r.stderr[-2000:]}")
            print(f"INTERNO: Ran {ran} tests (omitidos={omitidos})")
        finally:
            shutil.rmtree(sandbox, ignore_errors=True)

@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestO5aIntegration(unittest.TestCase):
    """Un test de integración por defecto crítico."""

    def setUp(self):
        _setUp_base(self)

    def tearDown(self):
        _tearDown_base()

    # ── Índice avanza aunque el presupuesto falle ──────────────────────
    def test_indice_avanza_con_presupuesto_agotado(self):
        from gestor_modelos import rutas, util
        from gestor_modelos.pruebas.test_app_busqueda import _url_servidor
        from gestor_modelos import busqueda_semantica

        catalogo = {}
        for i in range(40):
            catalogo[f"modelo-{i:02d}"] = {
                "motor": "omlx", "contexto": 131072, "vision": False, "origen": "override",
                "pesos_gib": 1.0,
            }
        util.guardar_json(rutas.CATALOGO, catalogo)

        servidor, url = _crear_fallo_parcial()
        try:
            with _url_servidor(url):
                inicio = time.time()
                salida = busqueda_semantica.buscar(
                    {"consulta": "modelo", "ambitos": ["catalogo"], "limite": 5})
                elapsed = time.time() - inicio
        finally:
            servidor.shutdown()
            servidor.server_close()

        # Presupuesto agotado tras 2 lotes: el modo es texto (no semántico) pero el
        # índice persiste los 32 documentos vectorizados.
        self.assertEqual(salida["modo"], "texto")
        self.assertIsNone(salida["error"])
        self.assertEqual(_ESTADO_PARCIAL["hits"], 4)  # query + 3 lotes
        with open(rutas.estado("busqueda/index.json"), encoding="utf-8") as f_idx:
            despues = json.load(f_idx)["documentos"]
        self.assertGreaterEqual(len(despues), 32)
        print(f"\n[latencia] buscar() tardó {elapsed:.2f} s")

    # ── Sin texto libre no se embebe ───────────────────────────────────
    def test_sin_texto_libre_no_embebe(self):
        from gestor_modelos.pruebas.test_app_busqueda import _servidor, _url_servidor, _ServidorFake
        from gestor_modelos import busqueda_semantica

        servidor, url = _servidor()
        try:
            with _url_servidor(url):
                salida = busqueda_semantica.buscar(
                    {"consulta": "MoE de Qwen en MLX", "ambitos": ["catalogo"], "limite": 5})
        finally:
            servidor.shutdown()
            servidor.server_close()

        self.assertEqual(salida["modo"], "texto")
        self.assertEqual(len(_ServidorFake.llamadas), 0,
                         "sin texto libre no se debe llamar al servicio")
        self.assertEqual(salida["resultados"], [])

    # ── Las facetas filtran, no reordenan ─────────────────────────────
    def test_facetas_filtran_no_reordenan(self):
        from gestor_modelos.pruebas.test_app_busqueda import _servidor, _url_servidor
        from gestor_modelos import busqueda_semantica

        ordenes = {}
        for consulta in ("modelos", "modelos mlx"):
            servidor, url = _servidor()
            try:
                with _url_servidor(url):
                    salida = busqueda_semantica.buscar(
                        {"consulta": consulta, "ambitos": ["catalogo"], "limite": 5})
            finally:
                servidor.shutdown()
                servidor.server_close()
            self.assertEqual(salida["modo"], "semantico")
            ordenes[consulta] = [r["id"] for r in salida["resultados"]]

        sin_facetas = ordenes["modelos"]
        con_facetas = ordenes["modelos mlx"]
        # c-gguf queda fuera; el orden relativo de los supervivientes se conserva.
        self.assertEqual(set(con_facetas), {"a-mlx", "b-mlx"})
        relativo = [i for i in sin_facetas if i in set(con_facetas)]
        self.assertEqual(con_facetas, relativo, "las facetas filtran, no reordenan")

    # ── El índice no se poda por ámbito ────────────────────────────────
    def test_indice_no_poda_por_ambito(self):
        from gestor_modelos import rutas
        from gestor_modelos.pruebas.test_app_busqueda import _servidor, _url_servidor
        from gestor_modelos import busqueda_semantica

        servidor, url = _servidor()
        try:
            with _url_servidor(url):
                salida_cat = busqueda_semantica.buscar(
                    {"consulta": "modelo", "ambitos": ["catalogo"], "limite": 5})
                self.assertEqual(salida_cat["modo"], "semantico")
                salida_inv = busqueda_semantica.buscar(
                    {"consulta": "modelo", "ambitos": ["inventario"], "limite": 5})
        finally:
            servidor.shutdown()
            servidor.server_close()

        self.assertIn(salida_inv["modo"], ("semantico", "texto"))
        with open(rutas.estado("busqueda/index.json"), encoding="utf-8") as f_idx:
            despues = set(json.load(f_idx)["documentos"])

        # Las entradas del ámbito catálogo (hash de sus textos) persisten.
        from gestor_modelos import busqueda_semantica as bs
        docs_cat = bs._doc_catalogo()
        hashes_catalogo = {bs._hash(d["texto"]) for d in docs_cat}
        self.assertEqual(hashes_catalogo - despues, set(),
                         "las entradas del ámbito catálogo no se pierden al indexar inventario")

    # ── Mflux sin archivos no decide formato ────
    def test_mflux_sin_archivos_es_otro(self):
        # El motor mflux no decide el formato (solo MLX cuenta): el formato sale de los
        # archivos (.safetensors) o de la clasificación del hf; sin señales, «otro». La
        # clasificación de imágenes (imagen-mflux) vive en la clasificación de contenido
        # de hf.py, no en el catálogo local.
        import gestor_modelos.modelo_metadatos as modelo_metadatos
        extra = modelo_metadatos.extraer_inventario({"motor_elegido": "mflux"})
        self.assertEqual(extra["formato"], "otro")
        self.assertEqual(extra["modalidad"], "otro")

    # ── Respuesta malformada → modo texto ───────────────────────────────
    def test_respuesta_malformada_corte_modo_semantico(self):
        from gestor_modelos.pruebas.test_app_busqueda import _url_servidor
        from gestor_modelos import busqueda_semantica

        servidor, url = _crear_malformado()
        try:
            with _url_servidor(url):
                salida = busqueda_semantica.buscar(
                    {"consulta": "modelo", "ambitos": ["catalogo"], "limite": 5})
        finally:
            servidor.shutdown()
            servidor.server_close()
        self.assertEqual(salida["modo"], "texto")
        self.assertIsNone(salida["error"])

    # ── Latencia de buscar() con embeddings simulados ───────────────────────
    def test_buscar_latencia_bajo_presupuesto(self):
        from gestor_modelos.pruebas.test_app_busqueda import _servidor, _url_servidor
        from gestor_modelos import busqueda_semantica

        servidor, url = _servidor()
        try:
            with _url_servidor(url):
                inicio = time.time()
                salida = busqueda_semantica.buscar(
                    {"consulta": "modelo mlx", "ambitos": ["catalogo"], "limite": 5})
                elapsed = time.time() - inicio
        finally:
            servidor.shutdown()
            servidor.server_close()
        self.assertEqual(salida["modo"], "semantico")
        self.assertLess(elapsed, 4.0, f"buscar() tardó {elapsed:.2f} s (presupuesto 5 s)")
        print(f"\n[latencia] buscar() tardó {elapsed:.2f} s")


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestFabricanteFichaCache(unittest.TestCase):
    """Fabricante desde la caché HF junto al índice, sin red."""

    def setUp(self):
        _exigir_aislado()

    def tearDown(self):
        _tearDown_base()

    def _escribir_cache_ficha(self, fichas):
        from gestor_modelos import rutas, util
        util.guardar_json(rutas.estado("busqueda/fichas-hf.json"), fichas)

    def test_ficha_fresca_se_usa_por_tokens(self):
        import time as _time
        from gestor_modelos.busqueda_semantica import _fabricante_de_spec
        self._escribir_cache_ficha({
            "mystery-org/mystery-model-v2": {"autor": "mystery",
                                             "base_model": "meta-llama/Llama-3-8B",
                                             "fecha": _time.time()},
        })
        spec = {"origen_descarga": {"fuente": "huggingface",
                                   "repo": "mystery-org/mystery-model-v2"}}
        self.assertEqual(_fabricante_de_spec(spec, "mystery-model-v2"), "meta")

    def test_ficha_expirada_no_se_usa(self):
        import time as _time
        from gestor_modelos.busqueda_semantica import _fabricante_de_spec
        self._escribir_cache_ficha({
            "mystery-org/mystery-model-v2": {"autor": "mystery",
                                             "base_model": "meta-llama/Llama-3-8B",
                                             "fecha": _time.time() - 30 * 24 * 3600},
        })
        spec = {"origen_descarga": {"fuente": "huggingface",
                                   "repo": "mystery-org/mystery-model-v2"}}
        self.assertIsNone(_fabricante_de_spec(spec, "mystery-model-v2"))

    def test_ficha_invalida_no_se_usa(self):
        from gestor_modelos.busqueda_semantica import _fichas_hf_cache
        self._escribir_cache_ficha({"x": "invalido", "y": {"fecha": "no-es-fecha"}})
        self.assertEqual(_fichas_hf_cache(), {})

    def test_repo_conocido_gana_a_la_cache(self):
        """El repo del origen_descarga se resuelve directo; la caché no prevalece."""
        from gestor_modelos.busqueda_semantica import _fabricante_de_spec
        self._escribir_cache_ficha({
            "Qwen/Qwen3.5-0.8B": {"autor": "Qwen", "base_model": "meta-llama/Llama-3-8B",
                                 "fecha": 2.0e9},
        })
        spec = {"origen_descarga": {"fuente": "cache-hf-local", "repo": "Qwen/Qwen3.5-0.8B"}}
        self.assertEqual(_fabricante_de_spec(spec, "qwen3.5-0.8b"), "qwen")

    def test_packer_repo_usa_base_model_de_la_cache(self):
        """Packer con tokens sin acierto: la caché base_model resuelve."""
        import time as _time
        from gestor_modelos.busqueda_semantica import _fabricante_de_spec
        self._escribir_cache_ficha({
            "unsloth/unknown-model-geometrica": {"autor": "unsloth",
                                                 "base_model": "mistralai/Mistral-7B",
                                                 "fecha": _time.time()},
        })
        spec = {"origen_descarga": {"fuente": "huggingface",
                                   "repo": "unsloth/unknown-model-geometrica"}}
        self.assertEqual(_fabricante_de_spec(spec, "unknown-model-geometrica"), "mistral")

    def test_packer_repo_con_tokens_al_revés_usa_base_model_de_la_cache(self):
        """Los empaquetadores no se resuelven por tokens: «Qwen» en el nombre no manda a qwen."""
        import time as _time
        from gestor_modelos.busqueda_semantica import _fabricante_de_spec
        self._escribir_cache_ficha({
            "unsloth/DeepSeek-R1-Distill-Qwen-7B-Chat": {
                "autor": "unsloth",
                "base_model": "deepseek-ai/DeepSeek-R1-Distill-Qwen-7B",
                "fecha": _time.time()},
        })
        spec = {"origen_descarga": {"fuente": "huggingface",
                                   "repo": "unsloth/DeepSeek-R1-Distill-Qwen-7B-Chat"}}
        self.assertEqual(_fabricante_de_spec(spec, "DeepSeek-R1-Distill-Qwen-7B-Chat"), "deepseek")


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestCabeEstimado(unittest.TestCase):
    """«Cabe en este Mac» estimado vs medido, sin fingir."""

    def setUp(self):
        _exigir_aislado()

    def tearDown(self):
        _tearDown_base()

    def test_sin_perfil_no_se_finge(self):
        import gestor_modelos.modelo_metadatos as modelo_metadatos
        extra = modelo_metadatos.extraer_inventario(
            {"motor_elegido": "omlx", "contexto": 131072, "vision": False, "pesos_gib": 1.0})
        self.assertIsNone(extra["cabe"])
        self.assertIsNone(extra.get("cabe_fuente"))

    def test_estimacion_sin_kv_es_estimado(self):
        from gestor_modelos import hardware
        import gestor_modelos.modelo_metadatos as modelo_metadatos

        perfil = hardware.perfil()
        extra = modelo_metadatos.extraer_inventario(
            {"motor_elegido": "omlx", "contexto": 131072, "vision": False, "pesos_gib": 1.0},
            perfil,
        )
        self.assertIsNotNone(extra["cabe"])
        self.assertEqual(extra["cabe_fuente"], "estimado")

    def test_medida_con_kv_y_perfil_es_medido(self):
        from gestor_modelos import hardware
        import gestor_modelos.modelo_metadatos as modelo_metadatos

        perfil = hardware.perfil()
        extra = modelo_metadatos.extraer_inventario(
            {"motor_elegido": "omlx", "contexto": 131072, "vision": False,
             "pesos_gib": 1.0, "kv_kib_por_token": 128.0},
            perfil,
        )
        self.assertIsNotNone(extra["cabe"])
        self.assertEqual(extra["cabe_fuente"], "medido")


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestMoeYParametros(unittest.TestCase):
    """MoE y parámetros conectados al indexado (catálogo con config)."""

    def setUp(self):
        _exigir_aislado()
        self._tmp = None

    def tearDown(self):
        _tearDown_base()
        if self._tmp and os.path.isdir(self._tmp):
            shutil.rmtree(self._tmp, ignore_errors=True)

    def _escribir_config(self, nombre, config):
        import tempfile
        if self._tmp is None:
            self._tmp = tempfile.mkdtemp(prefix="gestor-moe-", dir=_escritorio_pruebas())
        ruta = os.path.join(self._tmp, nombre)
        os.mkdir(ruta)
        with open(os.path.join(ruta, "config.json"), "w", encoding="utf-8") as f:
            json.dump(config, f)
        return ruta

    def test_denso_y_moe_desde_config_local(self):
        import gestor_modelos.modelo_metadatos as modelo_metadatos

        ruta_denso = self._escribir_config("denso", {
            "architectures": ["Qwen3ForCausalLM"],
            "hidden_size": 256, "num_hidden_layers": 4, "intermediate_size": 1024,
            "num_attention_heads": 4, "num_key_value_heads": 2,
            "max_position_embeddings": 131072,
        })
        extra_denso = modelo_metadatos.extraer_inventario(
            {"motor_elegido": "omlx", "contexto": 131072, "vision": False,
             "pesos": ruta_denso, "pesos_gib": 1.0})
        self.assertEqual(extra_denso["moe"], False)
        self.assertIsNotNone(extra_denso["parametros_totales"])
        # Denso: todos los parámetros están activos (el helper documenta eso).
        self.assertEqual(extra_denso["parametros_activos"], extra_denso["parametros_totales"])

        ruta_moe = self._escribir_config("moe", {
            "architectures": ["Qwen3MoeForCausalLM"],
            "hidden_size": 256, "num_hidden_layers": 4, "intermediate_size": 512,
            "num_attention_heads": 4, "num_key_value_heads": 2,
            "num_experts": 8, "num_experts_per_tok": 2, "max_position_embeddings": 131072,
        })
        extra_moe = modelo_metadatos.extraer_inventario(
            {"motor_elegido": "omlx", "contexto": 131072, "vision": False,
             "pesos": ruta_moe, "pesos_gib": 1.0})
        self.assertEqual(extra_moe["moe"], True)
        self.assertIsNotNone(extra_moe["parametros_activos"])
        self.assertLess(extra_moe["parametros_activos"], extra_moe["parametros_totales"])

    def test_catalogo_moe_filtra_con_config_local(self):
        """Consulta MoE contra el catálogo con config real: sólo el modelo MoE pasa."""
        from gestor_modelos import rutas, util
        from gestor_modelos import busqueda_semantica

        ruta_denso = self._escribir_config("denso2", {
            "architectures": ["Qwen3ForCausalLM"], "hidden_size": 256, "num_hidden_layers": 4,
            "intermediate_size": 1024, "num_attention_heads": 4, "num_key_value_heads": 2,
        })
        ruta_moe = self._escribir_config("moe2", {
            "architectures": ["Qwen3MoeForCausalLM"], "hidden_size": 256, "num_hidden_layers": 4,
            "intermediate_size": 512, "num_attention_heads": 4, "num_key_value_heads": 2,
            "num_experts": 8, "num_experts_per_tok": 2,
        })
        util.guardar_json(rutas.CATALOGO, {
            "denso-model": {"motor": "omlx", "contexto": 131072, "vision": False,
                            "origen": "override", "pesos_gib": 1.0, "pesos": ruta_denso},
            "moe-model": {"motor": "omlx", "contexto": 131072, "vision": False,
                          "origen": "override", "pesos_gib": 1.0, "pesos": ruta_moe},
        })

        salida = busqueda_semantica.buscar(
            {"consulta": "MoE", "ambitos": ["catalogo"], "limite": 5})

        self.assertEqual(salida["modo"], "texto")
        self.assertEqual([r["id"] for r in salida["resultados"]], ["moe-model"])


if __name__ == "__main__":
    unittest.main()
