"""Correcciones: filtros, desconocido, límites, plazo, cursor y saneamiento. Sin red.

Usa los dobles de test_app_explorar: ninguna prueba abre sockets ni lee el Llavero.
"""

from __future__ import annotations

# fmt: off
import base64
import hashlib
import io
import json
import os
import plistlib
import stat
import subprocess
import sys
import tempfile
import unittest
import urllib.error
import urllib.parse
import urllib.request
from types import SimpleNamespace
from unittest import mock

INTERNO = os.environ.get("GESTOR_TEST_INTERNO") == "1"
import re
from pathlib import Path

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos import borrado_temporales, rutas  # noqa: E402
from gestor_modelos import app_api, explorar  # noqa: E402
from gestor_modelos.pruebas import entorno  # noqa: E402
from gestor_modelos.pruebas.test_app_explorar import Api, entrada  # noqa: E402


def exigir_aislado():
    """Fail-closed: sin GESTOR_PRUEBA ninguna prueba de app toca el estado real."""
    from gestor_modelos import rutas

    if not rutas.aislado():
        raise AssertionError("prueba sin GESTOR_PRUEBA: no se escribe el estado real")


class Reloj:
    """Reloj inyectado: devuelve marcas prefijadas, sin dormir ni tocar señales."""
    def __init__(self, marcas): self.marcas = iter(marcas)
    def __call__(self): return next(self.marcas)


class RelojIncremental:
    def __init__(self, paso=0.001): self.actual, self.paso = 0.0, paso
    def __call__(self): self.actual += self.paso; return self.actual


class Respuesta:
    def __init__(self, trozos=(), codigo=200, headers=None):
        self.trozos, self.code, self.headers, self.cerrada = list(trozos), codigo, headers or {}, False
    def read(self, n): return self.trozos.pop(0) if self.trozos else b""
    def read1(self, n): return self.read(n)
    def close(self): self.cerrada = True


class OpenerFalso:
    """Sustituye al opener de urllib: registra cada intento y puede lanzar TimeoutError."""
    def __init__(self, respuestas): self.respuestas, self.llamadas = list(respuestas), []
    def open(self, peticion, timeout=None):
        self.llamadas.append({"url": peticion.full_url, "timeout": timeout,
                              "authorization": peticion.get_header("Authorization")})
        respuesta = self.respuestas.pop(0)
        if isinstance(respuesta, Exception): raise respuesta
        return respuesta


class TestEnSubproceso(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_en_subproceso(self):
        r = subprocess.run(
            [sys.executable, "-m", "unittest", "gestor_modelos.pruebas.test_app_despacho", "-v"],
            cwd=LIB, capture_output=True, text=True,
            env=entorno.entorno_aislado(sandbox=borrado_temporales.sandbox_fresca(self, "gestor-c9-", rutas.NVME_PRUEBAS), GESTOR_TEST_INTERNO="1", PYTHONDONTWRITEBYTECODE="1"))
        self.assertEqual(r.returncode, 0, r.stdout[-2000:] + r.stderr[-3000:])

        # Cuenta los tests internos del subproceso; 0 ejecutados es fallo.
        m_ran = re.search(r"^Ran (\d+) tests?", r.stderr, re.MULTILINE)
        m_omit = re.search(r"skipped=(\d+)", r.stderr)
        ran = int(m_ran.group(1)) if m_ran else 0
        omitidos = int(m_omit.group(1)) if m_omit else 0
        self.assertGreater(ran - omitidos, 0, f"el subproceso no ejecutó ningún test: {r.stderr[-2000:]}")
        print(f"INTERNO: Ran {ran} tests (omitidos={omitidos})")


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestFiltrosC9(unittest.TestCase):
    def setUp(self):
        exigir_aislado()
        self.mod = explorar
        # El recálculo en segundo plano del índice sobrevive al proceso de la prueba y
        # reescribe el sandbox tras la limpieza (residuo gestor-c9-*): no se lanza.
        from gestor_modelos import indice_instalados
        parche = mock.patch.object(indice_instalados, "asegurar_recalculo", return_value=False)
        parche.start()
        self.addCleanup(parche.stop)

    def test_filtros_hf_se_aplican_y_bytes(self):
        api = Api()
        api.resultado_hf = ([
            {"repo": "org/bueno", "tags": ["gguf"], "gated": "manual", "safetensors_total": 12 * 1024**3,
             "descargas": 1, "likes": 1, "library_name": "mlx", "modificado": None, "pipeline_tag": None},
            {"repo": "org/malo", "tags": [], "gated": False, "safetensors_total": None, "descargas": 1,
             "likes": 1, "library_name": None, "modificado": None, "pipeline_tag": None}], None)
        # El recálculo en segundo plano del índice sobrevive al proceso y reescribe el sandbox
        # tras la limpieza (residuo gestor-c9-*): en la prueba se evita lanzarlo.
        r = self.mod.explorar(entrada(filtros_hf={"filter": ["gguf"], "formatos": ["gguf"],
            "gated": True, "bytes_minimos": 10 * 1024**3}), api=api.__dict__)
        self.assertEqual(r["estado"], "ok")
        self.assertEqual([i["id"] for i in r["items"]], ["org/bueno"])
        self.assertIn("gated", api.parametros)

    def test_filtros_civitai_permisos_formato_y_bytes(self):
        def modelo(id, formato, permisos, kb):
            return {"id": id, "name": "m", "type": "Checkpoint", "nsfw": False, "tags": [],
                    "modelVersions": [{"id": id, "size": kb, "files": [
                        {"metadata": {"format": formato}, "sizeKB": kb * 1000}]}], **permisos}
        api = Api()
        api.resultado_cv = ([modelo(1, "SafeTensor", {"allowNoCredit": False,
            "allowCommercialUse": ["RentCivit"], "allowDerivatives": True}, 100),
            modelo(2, "PickleTensor", {"allowNoCredit": True, "allowCommercialUse": ["Image"],
            "allowDerivatives": False}, 100)], None)
        datos = entrada(proveedor="civitai", filtros_civitai={"formatos": ["SafeTensor"],
            "bytes_minimos": 50_000, "allow_no_credit": False,
            "allow_commercial_use": ["RentCivit"], "allow_derivatives": True})
        r = self.mod.explorar(datos, api=api.__dict__)
        self.assertEqual([i["id"] for i in r["items"]], ["1"])
        self.assertEqual(r["items"][0]["formatos"], ["safetensors"])
        self.assertEqual(r["items"][0]["bytes_total"], 100_000 * 1024)

    def test_kv_sin_datos_no_es_no_cabe(self):
        api = Api()
        # Los pesos salen del tamaño real del archivo (safetensors_total son parámetros, no bytes:).
        api.info_hf = lambda r, rev, t: {"repo": r, "sha": "b" * 40, "tags": [],
            "archivos": [{"ruta": "model.safetensors", "tam": 8 * 1024**3, "sha256": None}],
            "config": {"model_type": "llama"}, "gguf": None, "gated": False, "licencia": None,
            "safetensors_total": 4 * 1024**3, "descargas": 0, "likes": 0, "modificado": None,
            "pipeline_tag": None, "library_name": None}
        api.evaluar = lambda *a, **k: {"cabe": False, "contexto": None, "kv_fuente": "sin datos (config)",
            "motivo": "no se puede calcular el KV: sin datos del config"}
        r = self.mod.explorar(entrada(operacion="ficha", referencia={"repo": "org/x"}), api=api.__dict__)
        item = r["items"][0]
        self.assertIsNone(item["cabe_ahora"])
        self.assertFalse(item["metadatos_completos"])
        self.assertIsNone(item["compatibilidad_fuente"])
        self.assertIn("no se puede calcular", item["compatibilidad_motivo"])

    def test_m2_model_card_saneado_como_texto_inerte(self):
        api = Api()
        info = {"repo": "org/x", "sha": "b" * 40, "archivos": [], "tags": [], "config": {}, "gguf": None,
                "gated": False, "licencia": None, "safetensors_total": None, "descargas": 0, "likes": 0,
                "modificado": None, "pipeline_tag": None, "library_name": None}
        api.info_hf = lambda r, rev, t: info
        api.leer_hf = lambda r, sha, ruta, t: b'<img src=x onerror=alert(1)> <b>hola</b> javascript:alert(2)'
        r = self.mod.explorar(entrada(operacion="ficha", referencia={"repo": "org/x"}), api=api.__dict__)
        card = r["items"][0]["model_card_markdown"]
        self.assertNotIn("<", card)
        self.assertNotIn("onerror", card)
        self.assertNotIn("javascript:", card)
        self.assertIn("hola", card)


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestLimitesC9(unittest.TestCase):
    def setUp(self):
        exigir_aislado()

    def test_listas_acotadas(self):
        with self.assertRaises(explorar.EntradaInvalida):
            explorar.validar(entrada(filtros_hf={"filter": ["x"] * 51}))
        with self.assertRaises(explorar.EntradaInvalida):
            explorar.validar(entrada(filtros_civitai={"types": ["x" * 101]}))

    def test_stdin_acotado_en_despachador(self):
        salida = app_api.despachar(["explorar", "--json-stdin"],
                                   io.StringIO("x" * (app_api.MAX_ENTRADA_B7 + 2)))
        self.assertEqual(salida["estado"], "error")
        self.assertIsNotNone(salida["error"])

    def test_plazo_total_agotado_es_tipado(self):
        api = Api()
        r = explorar.explorar(entrada(), api=api.__dict__, reloj=Reloj([0, 30]))
        self.assertEqual((r["estado"], r["error"]["codigo"]), ("error", "plazo"))
        self.assertEqual(api.llamadas, [])

    def test_m4_cursor_ligado_a_proveedor_y_filtros(self):
        datos = entrada(consulta="q")
        token = explorar.cursor_de("abc", datos)
        api = Api()
        api.resultado_hf = ([], "sig")
        datos["cursor"] = token
        self.assertTrue(explorar.explorar(datos, api=api.__dict__)["siguiente_cursor"].startswith("mc1:"))
        cruzado = entrada(proveedor="civitai", consulta="q", cursor=token)
        cambiado = {**datos, "filtros_hf": {"sort": "likes"}}
        for d in (cruzado, cambiado):
            r = explorar.explorar(d, api=api.__dict__)
            self.assertEqual(r["error"]["codigo"], "entrada")
            self.assertEqual(r["estado"], "error")

    def test_m3_despachador_b7_llama_una_vez_y_sin_t10(self):
        real_import = __import__
        def prohibido(name, *a, **k):
            if "estado_sistema" in name or ".motores" in name:
                raise AssertionError("explorar cargó módulos ajenos: " + name)
            return real_import(name, *a, **k)
        doble = mock.Mock(return_value={"version_contrato": 1, "error": None})
        datos = json.dumps(entrada())
        from gestor_modelos import app_api_frontera
        with mock.patch.object(app_api_frontera, "explorar", doble), mock.patch(
            "builtins.__import__", side_effect=prohibido
        ):
            salida = app_api.despachar(["explorar", "--json-stdin"], io.StringIO(datos))
        doble.assert_called_once()
        self.assertEqual(doble.call_args.args[0], json.loads(datos))
        self.assertIsNone(salida["error"])


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestC9b(unittest.TestCase):
    def setUp(self):
        exigir_aislado()
        self.mod = explorar
        # El recálculo en segundo plano del índice sobrevive al proceso y reescribe el
        # sandbox tras la limpieza (residuo gestor-c9-*): no se lanza.
        from gestor_modelos import indice_instalados
        parche = mock.patch.object(indice_instalados, "asegurar_recalculo", return_value=False)
        parche.start()
        self.addCleanup(parche.stop)

    def test_metadatos_ausentes_son_desconocidos_no_descartados(self):
        def fila(repo, tags):
            return {"repo": repo, "tags": tags, "gated": False, "safetensors_total": 1024**3,
                    "descargas": 1, "likes": 1, "library_name": None, "modificado": None,
                    "pipeline_tag": None}
        api = Api()
        api.resultado_hf = ([fila("org/sin", ["gguf"]), fila("org/mit", ["gguf", "license:mit"]),
                             fila("org/apache", ["gguf", "license:apache-2.0"])], None)
        r = self.mod.explorar(entrada(filtros_hf={"licencia": "mit", "cabe_ahora": True}), api=api.__dict__)
        self.assertEqual([i["id"] for i in r["items"]], ["org/sin", "org/mit"])
        self.assertIsNone(r["items"][0]["licencia_hf"])
        for item in r["items"]:
            self.assertFalse(item["metadatos_completos"])
            self.assertIsNone(item["cabe_ahora"])

    def test_plazo_entre_llamadas_y_timeout_por_llamada(self):
        # init, antes/después de token, antes/después de listar: agota el plazo al volver de la página.
        api = Api()
        api.resultado_hf = ([{"repo": "org/ok"}], None)
        r = self.mod.explorar(entrada(), api=api.__dict__, reloj=Reloj([0, 1, 2, 3, 26]))
        self.assertEqual((r["estado"], r["error"]["codigo"]), ("error", "plazo"))
        self.assertIn("listar_hf", api.llamadas)
        self.assertEqual(self.mod._Plazo(25, reloj=Reloj([0, 1])).por_llamada(),
                         self.mod.TIEMPO_POR_LLAMADA_S)
        self.assertEqual(self.mod._Plazo(25, reloj=Reloj([0, 23])).por_llamada(), 2.0)

    def test_reintento_dentro_del_plazo_y_respuestas_cerradas(self):
        reintentada = Respuesta(codigo=429, headers={"Retry-After": "0"})
        buena = Respuesta(trozos=[b"[]"])
        falso = OpenerFalso([reintentada, buena])
        r = self.mod.explorar(entrada(), api={"token": lambda p: None},
                              reloj=RelojIncremental(), opener=falso)
        self.assertEqual(len(falso.llamadas), 2)
        self.assertLessEqual(falso.llamadas[0]["timeout"], explorar.TIEMPO_POR_LLAMADA_S)
        self.assertTrue(reintentada.cerrada)
        self.assertTrue(buena.cerrada)
        self.assertEqual(r["error"], None)

    def test_reintentos_de_red_agotan_el_plazo(self):
        falso = OpenerFalso([TimeoutError("lento"), TimeoutError("lento"), Respuesta(trozos=[b"[]"])])
        r = self.mod.explorar(entrada(), api={"token": lambda p: None},
                              reloj=Reloj([0, 0.1, 0.2, 0.3, 0.4, 1, 2, 3, 26]), opener=falso)
        self.assertEqual((r["estado"], r["error"]["codigo"]), ("error", "plazo"))
        self.assertEqual(len(falso.llamadas), 3)
        self.assertTrue(all(0 < x["timeout"] <= explorar.TIEMPO_POR_LLAMADA_S for x in falso.llamadas))

    def test_cuerpo_lento_agota_plazo_y_cierra(self):
        respuesta = Respuesta(trozos=[b"a" * 10, b"b" * 10, b"c" * 10])
        falso = OpenerFalso([respuesta])
        r = self.mod.explorar(entrada(), api={"token": lambda p: None},
                              reloj=Reloj([0, 0.1, 0.2, 0.3, 0.4, 1, 10, 26]), opener=falso)
        self.assertEqual((r["estado"], r["error"]["codigo"]), ("error", "plazo"))
        self.assertTrue(respuesta.cerrada)

    def test_detalle_lento_usa_el_mismo_plazo(self):
        respuesta = Respuesta(trozos=[b'{"id":7}', b'{"id":7}', b'{"id":7}'])
        falso = OpenerFalso([respuesta])
        datos = entrada(proveedor="civitai", operacion="ficha",
                        referencia={"modelo_id": 42, "version_id": 7})
        r = self.mod.explorar(datos, api={"token": lambda p: None},
                              reloj=RelojIncremental(paso=5), opener=falso)
        self.assertEqual((r["estado"], r["error"]["codigo"]), ("error", "plazo"))
        self.assertTrue(respuesta.cerrada)
        self.assertIn("model-versions/7", falso.llamadas[0]["url"])

    def test_timeout_del_socket_se_actualiza_por_bloque(self):
        class SocketFalso:
            def __init__(self): self.timeouts = []
            def settimeout(self, segundos): self.timeouts.append(segundos)

        class RespuestaConSocket(Respuesta):
            def __init__(self, *a, **k):
                super().__init__(*a, **k)
                self.fp, self.lecturas = SimpleNamespace(_sock=SocketFalso()), 0
            def read1(self, n):
                self.lecturas += 1
                return super().read1(n)

        respuesta = RespuestaConSocket(trozos=[b"[", b"]"])
        falso = OpenerFalso([respuesta])
        r = self.mod.explorar(entrada(), api={"token": lambda p: None},
                              reloj=RelojIncremental(paso=0.5), opener=falso)
        self.assertEqual(r["estado"], "sin_resultados")
        self.assertGreaterEqual(respuesta.lecturas, 2)
        self.assertEqual(len(respuesta.fp._sock.timeouts), respuesta.lecturas)
        self.assertLess(respuesta.fp._sock.timeouts[-1], respuesta.fp._sock.timeouts[0])

    def test_redireccion_quita_credenciales_y_respeta_plazo(self):
        from gestor_modelos.pruebas import entorno

        entorno.nombres_publicos(self, "cdn.otro", "huggingface.co")
        manejador = explorar._RedireccionSegura(explorar._Plazo(8, reloj=RelojIncremental(paso=0.5)))

        def peticion(origen):
            req = urllib.request.Request(origen)
            req.add_header("Authorization", "Bearer secreto")
            req.add_header("Proxy-Authorization", "Basic otro")
            req.add_header("Cookie", "sid=123")
            return req

        primero = peticion("https://huggingface.co/org/modelo")
        nueva = manejador.redirect_request(primero, None, 302, "Found", {}, "https://cdn.otro/modelo")
        self.assertIsNone(nueva.get_header("Authorization"))
        self.assertIsNone(nueva.get_header("Proxy-Authorization"))
        self.assertIsNone(nueva.get_header("Cookie"))
        self.assertLessEqual(nueva.timeout, explorar.TIEMPO_POR_LLAMADA_S)

        segundo = peticion("https://huggingface.co/org/modelo")
        conserva = manejador.redirect_request(segundo, None, 302, "Found", {}, "https://huggingface.co/otro")
        self.assertEqual(conserva.get_header("Authorization"), "Bearer secreto")
        self.assertLess(conserva.timeout, nueva.timeout)   # timeout decreciente por salto

        for _ in range(explorar.MAX_SALTOS - 2):
            manejador.redirect_request(peticion("https://huggingface.co/a"), None, 302, "Found", {},
                                       "https://huggingface.co/b")
        with self.assertRaises(urllib.error.HTTPError):
            manejador.redirect_request(peticion("https://huggingface.co/a"), None, 302, "Found", {},
                                       "https://huggingface.co/b")

    def test_redireccion_rechaza_destino_no_publico(self):
        manejador = explorar._RedireccionSegura(explorar._Plazo(8, reloj=RelojIncremental(paso=0.5)))
        for destino in ("http://127.0.0.1:8080/x", "http://169.254.169.254/latest/meta-data/",
                        "http://100.64.0.1/v1", "http://10.0.0.1/x"):
            with self.subTest(destino=destino):
                with self.assertRaises(urllib.error.HTTPError):
                    manejador.redirect_request(urllib.request.Request("https://huggingface.co/a"),
                                               None, 302, "Found", {}, destino)

    def test_busqueda_usa_el_proxy_configurado(self):
        from gestor_modelos import hf

        proxy = {"https": "http://usuario:clave@proxy.example:8080"}
        vistos = []

        class Opener:
            def open(self, peticion, timeout=None):
                raise RuntimeError("alto")

        def construir(*manejadores):
            vistos.extend(manejadores)
            return Opener()

        with (
            mock.patch.object(hf, "opciones_proxy", lambda: proxy),
            mock.patch.object(explorar.urllib.request, "build_opener", side_effect=construir),
            self.assertRaises(RuntimeError),
        ):
            explorar._abrir_plazo("https://huggingface.co/api/x", None,
                                  explorar._Plazo(8, reloj=RelojIncremental(paso=0.5)),
                                  "buscar", dormir=lambda _: None)
        self.assertTrue(any(isinstance(m, urllib.request.ProxyHandler) and m.proxies == proxy
                            for m in vistos))

    def test_redireccion_cierra_el_cuerpo_sin_leerlo(self):
        class Cuerpo:
            def __init__(self): self.cerrada = False
            def read(self, *a): raise AssertionError("el handler no debe leer el cuerpo de la redirección")
            def close(self): self.cerrada = True

        manejador = explorar._RedireccionSegura(explorar._Plazo(8, reloj=RelojIncremental(paso=0.5)))
        manejador.parent = SimpleNamespace(open=lambda req, timeout=None: req)
        req = urllib.request.Request("https://huggingface.co/org/modelo")
        cuerpo = Cuerpo()
        nueva = manejador.http_error_302(req, cuerpo, 302, "Found",
                                         {"location": "https://huggingface.co/otro"})
        self.assertEqual(nueva.full_url, "https://huggingface.co/otro")
        self.assertTrue(cuerpo.cerrada)

    def test_m2_markdown_activo_neutralizado(self):
        api = Api()
        api.info_hf = lambda r, rev, t: {"repo": r, "sha": "b" * 40, "archivos": [], "tags": [], "config": {},
            "gguf": None, "gated": False, "licencia": None, "safetensors_total": None, "descargas": 0,
            "likes": 0, "modificado": None, "pipeline_tag": None, "library_name": None}
        api.leer_hf = lambda r, sha, ruta, t: (
            b"[archivo](file:///etc/passwd) ![img](data:image/png;base64,AAA) <https://ejemplo.com> "
            b"[ref][x]\n\n[x]: file:///etc/passwd\n\n# Titulo **negrita**")
        r = self.mod.explorar(entrada(operacion="ficha", referencia={"repo": "org/x"}), api=api.__dict__)
        card = r["items"][0]["model_card_markdown"]
        for activo in ("file:", "data:", "https://", "](", "![", "<", ">", "[x]"):
            self.assertNotIn(activo, card)
        self.assertIn("Titulo", card)
        self.assertIn("negrita", card)

    def test_m4_cursor_autenticado_con_hmac_y_clave_0600(self):
        from gestor_modelos import rutas
        datos = entrada(consulta="q")
        token = self.mod.cursor_de("abc", datos)
        self.assertTrue(token.startswith("mc1:"))
        ruta = rutas.estado("cursor.key")
        self.assertTrue(os.path.isfile(ruta))
        self.assertEqual(stat.S_IMODE(os.stat(ruta).st_mode), 0o600)
        p = self.mod.validar(datos, boot=True)
        falso = hashlib.sha256(f"{p['proveedor']}|{self.mod._clave_filtros(p)}|abc".encode()).hexdigest()[:16]
        datos["cursor"] = "mc1:" + base64.urlsafe_b64encode(b"abc").decode().rstrip("=") + "." + falso
        r = self.mod.explorar(datos, api=Api().__dict__)
        self.assertEqual((r["estado"], r["error"]["codigo"]), ("error", "entrada"))


    def test_id_hf_no_nulo_con_fila_cruda_de_la_api(self):
        cruda = {"id": "org/modelo", "downloads": 12, "likes": 3, "trendingScore": 1.5,
                 "safetensors": {"total": 2048}, "library_name": "mlx", "tags": ["license:mit"],
                 "gated": False, "lastModified": "2026-11-24", "pipeline_tag": "text-generation"}
        api = Api()
        api.resultado_hf = ([cruda], None)
        r = self.mod.explorar(entrada(), api=api.__dict__)
        item = r["items"][0]
        self.assertEqual(item["id"], "org/modelo")
        # `safetensors.total` es el número de parámetros; el listado no trae bytes.
        self.assertEqual((item["descargas"], item["parametros"], item["bytes_total"], item["actualizado"]),
                         (12, 2048, None, "2026-11-24"))
        self.assertEqual(item["licencia_hf"], "mit")

    def test_peticion_valida_con_cursor_de_arranque(self):
        datos = entrada(proveedor="civitai", consulta="flux", limite=2,
            filtros_civitai={"checkpoint_type": "Trained", "allow_commercial_use": ["Image", "RentCivit"]})
        datos["cursor"] = self.mod.cursor_de("", datos)
        api = Api()
        api.resultado_cv = ([{"id": 42, "name": "modelo", "type": "Checkpoint", "nsfw": False,
                              "modelVersions": [{"id": 7, "baseModel": "Flux.1 D"}]}], None)
        r = self.mod.explorar(datos, api=api.__dict__)
        self.assertEqual(r["estado"], "ok")
        self.assertIsNone(r["error"])
        self.assertEqual(api.parametros["cursor"], "")
        self.assertEqual(api.parametros["query"], "flux")

    def test_parametros_no_son_bytes_qwen25_05b(self):
        """`safetensors.total` y `gguf.total` de HF son número de PARÁMETROS. Caso real: Qwen2.5-0.5B tiene
        494.032.768 parámetros y un model.safetensors de 988.097.824 B; su GGUF, 630.167.424 parámetros, y la
        Q4_K_M ocupa 491.400.032 B."""
        GIB = 1024**3
        evaluados = []

        def evaluar(config, pesos, ctx, motor, perfil, calibra, **kw):
            evaluados.append((pesos, kw.get("kv_kib"), bool(config)))
            return {"cabe": True, "motivo": "cabe", "contexto": ctx, "kv_fuente": "config"}

        api = Api(evaluar=evaluar)
        api.resultado_hf = ([{"id": "Qwen/Qwen2.5-0.5B-Instruct", "safetensors": {"total": 494032768}, "tags": []}],
                            None)
        lista = self.mod.explorar(entrada(), api=api.__dict__)["items"][0]
        self.assertEqual((lista["parametros"], lista["bytes_total"]), (494032768, None))

        config = {"num_hidden_layers": 24, "num_key_value_heads": 2, "hidden_size": 896, "num_attention_heads": 14,
                  "max_position_embeddings": 32768}
        info_st = {"repo": "Qwen/Qwen2.5-0.5B-Instruct", "sha": "a" * 40, "tags": [], "config": {}, "gguf": None,
                   "gated": False, "licencia": "apache-2.0", "safetensors_total": 494032768, "descargas": 0,
                   "likes": 0, "modificado": None, "pipeline_tag": "text-generation", "library_name": "transformers",
                   "archivos": [{"ruta": "model.safetensors", "tam": 988097824, "sha256": "f" * 64},
                                {"ruta": "config.json", "tam": 659, "sha256": None}]}
        leidos = []

        def leer(repo, sha, ruta, token):
            leidos.append(ruta)
            return json.dumps(config).encode() if ruta == "config.json" else b"# Qwen"

        api = Api(evaluar=evaluar, info_hf=lambda r, rev, t: json.loads(json.dumps(info_st)), leer_hf=leer)
        ficha = self.mod.explorar(entrada(operacion="ficha", referencia={"repo": info_st["repo"]}),
                                  api=api.__dict__)["items"][0]
        self.assertEqual((ficha["parametros"], ficha["bytes_total"]), (494032768, 988097824 + 659))   # lo que se descarga
        self.assertEqual(ficha["cabe_ahora"], True)
        self.assertAlmostEqual(evaluados[-1][0], 988097824 / GIB)      # bytes reales, no 494 M «bytes»
        self.assertTrue(evaluados[-1][2])                                # con el config.json real
        self.assertEqual(leidos, ["README.md", "config.json"])

        info_gguf = {**info_st, "repo": "Qwen/Qwen2.5-0.5B-Instruct-GGUF", "safetensors_total": None,
                     "gguf": {"total": 630167424, "architecture": "qwen2", "context_length": 32768},
                     "archivos": [{"ruta": "qwen2.5-0.5b-instruct-fp16.gguf", "tam": 1266425696, "sha256": "1" * 64},
                                  {"ruta": "qwen2.5-0.5b-instruct-q4_k_m.gguf", "tam": 491400032, "sha256": "2" * 64},
                                  {"ruta": "qwen2.5-0.5b-instruct-q2_k.gguf", "tam": 415182688, "sha256": "3" * 64}]}
        api = Api(evaluar=evaluar, info_hf=lambda r, rev, t: json.loads(json.dumps(info_gguf)))
        g = self.mod.explorar(entrada(operacion="ficha", referencia={"repo": info_gguf["repo"]}),
                              api=api.__dict__)["items"][0]
        self.assertEqual((g["parametros"], g["gguf_total_file_size"], g["bytes_total"]), (630167424, 491400032, 491400032))
        self.assertEqual((g["cabe_ahora"], g["compatibilidad_fuente"]), (True, "ajuste.evaluar (cota GGUF)"))
        self.assertIn(491400032 / GIB, [e[0] for e in evaluados])       # la Q4_K_M que elegiría `planificar`, no
                                                                        # la suma
        self.assertEqual(evaluados[-1][1], 32)                           # KV_GGUF_CONSERVADOR, como `planificar`

    # ── Civitai enriquecido ────────────────────────────────────────────────────────────────────
    @staticmethod
    def _img(n, **kw):
        return {"url": f"https://image.civitai.com/k/{n}/original=true/{n}.jpeg", "nsfwLevel": 1, "type": "image",
                "width": 512, "height": 768, **kw}

    def _modelo_cv(self, **kw):
        imgs = [self._img(1, nsfwLevel=2), self._img(2, minor=True), self._img(3, poi=True),
                self._img(4, type="video"), {"url": "https://evil.com/5.jpeg", "nsfwLevel": 1, "type": "image"},
                *[self._img(n) for n in range(6, 40)]]
        m = {"id": 42, "name": "modelo", "type": "LORA", "nsfw": False, "minor": False, "poi": False,
             "stats": {"downloadCount": 10, "thumbsUpCount": 3, "thumbsDownCount": 1, "commentCount": 2,
                       "tippedAmountCount": 5},
             "creator": {"username": "autora\x07", "image": "https://image.civitai.com/a/original=true/a.png"},
             "modelVersions": [
                 {"id": 7, "name": "v2", "baseModel": "SDXL 1.0", "publishedAt": "2026-11-01T00:00:00Z",
                  "trainedWords": ["palabra\x00", 5], "images": imgs,
                  "files": [{"id": 9, "name": "m.safetensors", "sizeKB": 2048.0, "primary": True,
                             "metadata": {"format": "SafeTensor", "fp": "fp16", "size": "pruned"},
                             "hashes": {"SHA256": "A" * 64}, "pickleScanResult": "Success",
                             "virusScanResult": "Success"},
                            {"id": 10, "name": "m2.safetensors", "hashes": {"SHA256": "no-es-hash"}}]},
                 {"id": 6, "name": "v1", "baseModel": "SD 1.5", "files": []}]}
        m.update(kw)
        return m

    def test_galeria_segura_limitada_y_con_dos_tamanos(self):
        api = Api()
        api.resultado_cv = ([self._modelo_cv()], None)
        # El modo SFW solo existe con contenido_adultos=false explícito; aquí se prueba ese modo.
        datos = entrada(proveedor="civitai", consulta="x",
                        filtros_civitai={"allow_commercial_use": [], "nsfw": False, "contenido_adultos": False})
        item = self.mod.explorar(datos, api=api.__dict__)["items"][0]
        g = item["galeria"]
        self.assertEqual(len(g), 4)                                   # tope en buscar
        # El vídeo PG (4) entra con su fotograma y su vista previa en vídeo.
        self.assertEqual([x["miniatura"].split("/")[4] for x in g], ["4", "6", "7", "8"])
        self.assertEqual(g[0], {"miniatura": "https://image.civitai.com/k/4/anim=false,width=450/4.jpeg",
                                "grande": "https://image.civitai.com/k/4/anim=false,width=1280/4.jpeg",
                                "video": "https://image.civitai.com/k/4/transcode=true,width=450/4.jpeg",
                                "ancho": 512, "alto": 768, "nsfw_level": 1, "tipo": "video", "meta": None,
                                "media": "https://image.civitai.com/k/4/anim=false,width=768/4.jpeg",
                                "tiene_meta": False})
        self.assertEqual(g[1], {"miniatura": "https://image.civitai.com/k/6/width=450/6.jpeg",
                                "grande": "https://image.civitai.com/k/6/width=1280/6.jpeg", "video": None,
                                "ancho": 512, "alto": 768, "nsfw_level": 1, "tipo": "imagen", "meta": None,
                                "media": "https://image.civitai.com/k/6/width=768/6.jpeg", "tiene_meta": False})
        self.assertEqual(item["imagen_previa"], g[0]["miniatura"])   # alias
        self.assertEqual(len(self.mod._galeria_cv(self._modelo_cv()["modelVersions"][0])), 20)   # tope en ficha

    def test_meta_publica_saneada(self):
        meta = {"prompt": "uno\x00\x1b[31m dos\nlinea", "negativePrompt": "n" * 5000, "seed": "15414500",
                "sampler": "DPM++ 2M Karras", "steps": 30, "cfgScale": "7.5", "Model hash": "abc", "clave": True}
        m = self.mod._meta_cv(meta)
        self.assertEqual(set(m), {"prompt", "negativo", "seed", "sampler", "pasos", "cfg",
                                  # Aditivos
                                  "scheduler", "tamano", "modelo", "clip_skip", "recursos"})
        self.assertEqual(m["prompt"], "uno[31m dos\nlinea")
        self.assertEqual(len(m["negativo"]), 2000)
        self.assertEqual((m["seed"], m["pasos"], m["cfg"], m["sampler"]), (15414500, 30, 7.5, "DPM++ 2M Karras"))
        self.assertIsNone(self.mod._meta_cv({"otra": 1}))
        self.assertIsNone(self.mod._meta_cv(None))
        self.assertIsNone(self.mod._meta_cv({"seed": True, "steps": 1.5}))   # ni booleanos ni decimales como enteros

    def test_versiones_estadisticas_creador_y_modalidad(self):
        item = self.mod._cv_lista(self._modelo_cv())
        v = item["versiones"]
        self.assertEqual([x["id"] for x in v], ["7", "6"])
        self.assertEqual((v[0]["nombre"], v[0]["base_model"], v[0]["publicada"]), ("v2", "SDXL 1.0", "2026-11-01T00:00:00Z"))
        self.assertEqual(v[0]["palabras_entrenadas"], ["palabra"])
        a = v[0]["archivos"][0]
        self.assertEqual((a["formato"], a["fp"], a["tamano"], a["bytes"], a["sha256"], a["principal"]),
                         ("safetensors", "fp16", "pruned", 2048 * 1024, "a" * 64, True))   # E2E: KB de Civitai = 1024 bytes
        self.assertIsNone(v[0]["archivos"][1]["sha256"])            # un hash que no es SHA-256 no se da
        self.assertEqual(item["estadisticas"], {"descargas": 10, "me_gusta": 3, "no_me_gusta": 1, "comentarios": 2,
                                                "propinas": 5, "favoritos": None, "valoracion": None})
        self.assertEqual(item["creador"], {"nombre": "autora", "avatar": "https://image.civitai.com/a/width=96/a.png"})
        self.assertIsNone(self.mod._creador_cv({"username": "x", "image": "https://evil.com/a.png"})["avatar"])
        self.assertEqual((item["modalidad"], item["modalidad_fuente"]), ("imagen", "civitai:type=LORA,baseModel=SDXL 1.0"))
        casos = {("LLM", None): "texto", ("VisionLanguage", None): "multimodal", ("MotionModule", None): "video",
                 ("LORA", "Wan Video 14B t2v"): "video", ("Checkpoint", "LTXV 2.3"): "video",
                 ("Checkpoint", "Wan Image 2.7"): "imagen", ("Checkpoint", "ACE Audio"): "musica",
                 ("Checkpoint", "MiniMax Music 3"): "musica", ("Checkpoint", "Hunyuan3D"): "3d",
                 ("Workflows", "SDXL 1.0"): "otro", ("Checkpoint", "Flux.1 D"): "imagen", (None, None): "otro"}
        for (tipo, base), esperada in casos.items():
            self.assertEqual(self.mod._modalidad_cv(tipo, [base] if base else [])[0], esperada, (tipo, base))

    def test_modelos_vetados_no_salen(self):
        # Con contenido adulto solo se vetan menores y lo sexual de una persona real (poi + nsfw); sin él, también lo nsfw o
        # poi por separado.
        casos = [({"minor": True}, True, True), ({"poi": True, "nsfw": True}, True, True), ({"nsfw": True}, True, False),
                 ({"poi": True}, True, False)] + [({m: True}, False, True) for m in ("nsfw", "minor", "poi")]
        for marcas, adultos, vetado in casos:
            filtros = {"allow_commercial_use": [], "nsfw": False, "contenido_adultos": adultos}
            api = Api()
            api.resultado_cv = ([self._modelo_cv(**marcas), self._modelo_cv(id=43)], None)
            datos = entrada(proveedor="civitai", consulta="x", filtros_civitai=filtros)
            self.assertEqual([i["id"] for i in self.mod.explorar(datos, api=api.__dict__)["items"]],
                             ["43"] if vetado else ["42", "43"], (marcas, adultos))
            version = {**self._modelo_cv()["modelVersions"][0], "model": {"name": "m", "type": "LORA", **marcas}}
            api = Api(version_cv=lambda i, t: version, modelo_cv=lambda i, t: self._modelo_cv())
            r = self.mod.explorar(entrada(proveedor="civitai", operacion="ficha", referencia={"modelo_id": "42", "version_id": "7"},
                                          filtros_civitai={"contenido_adultos": adultos}),
                                  api=api.__dict__)
            self.assertEqual(r["items"] == [], vetado, (marcas, adultos))

    def test_ficha_con_galeria_de_la_version_y_meta(self):
        version = {**self._modelo_cv()["modelVersions"][0], "model": {"name": "m", "type": "LORA"}}
        version["images"] = [self._img(1, meta={"prompt": "p", "seed": 1}), self._img(2)]
        api = Api(version_cv=lambda i, t: version, modelo_cv=lambda i, t: self._modelo_cv())
        item = self.mod.explorar(entrada(proveedor="civitai", operacion="ficha",
                                         referencia={"modelo_id": "42", "version_id": "7"}), api=api.__dict__)["items"][0]
        self.assertEqual([g["meta"] for g in item["galeria"]],
                         [{"prompt": "p", "negativo": None, "seed": 1, "sampler": None, "pasos": None, "cfg": None,
                           # Aditivos
                           "scheduler": None, "tamano": None, "modelo": None, "clip_skip": None, "recursos": []},
                          None])
        self.assertEqual([v["id"] for v in item["versiones"]], ["7", "6"])   # las del modelo
        self.assertEqual(item["estadisticas"]["descargas"], 10)
        self.assertEqual(item["creador"]["nombre"], "autora")

    def test_hf_lleva_las_claves_vacias(self):
        api = Api()
        api.resultado_hf = ([{"id": "org/modelo", "tags": []}], None)
        item = self.mod.explorar(entrada(), api=api.__dict__)["items"][0]
        self.assertEqual((item["galeria"], item["versiones"], item["estadisticas"], item["creador"]), ([], [], None, None))

    # ── HF nativo ──────────────────────────────────────────────────────────────────────────────
    def test_filtros_libreria_y_apps_validados_y_en_la_url(self):
        p = self.mod.validar(entrada(filtros_hf={"libreria": "mlx", "apps": ["llama.cpp", "mlx-lm"]}))
        self.assertEqual((p["fh"]["libreria"], p["fh"]["apps"]), ("mlx", ["llama.cpp", "mlx-lm"]))
        personalizada = self.mod.validar(entrada(filtros_hf={"apps": ["mi-runtime-local"]}))
        self.assertEqual(personalizada["fh"]["apps"], ["mi-runtime-local"])
        for malo in ({"apps": ["etiqueta insegura"]}, {"apps": "llama.cpp"},
                     {"libreria": "mlx&x=1"}, {"libreria": "a b"}):
            with self.assertRaises(self.mod.EntradaInvalida, msg=repr(malo)):
                self.mod.validar(entrada(filtros_hf=malo))
        falso = OpenerFalso([Respuesta(trozos=[b"[]"])])
        r = self.mod.explorar(entrada(consulta="qwen", filtros_hf={"libreria": "gguf", "apps": ["mlx-lm", "llama.cpp"]}),
                              api={"token": lambda p: None}, opener=falso)
        self.assertEqual(r["error"], None)
        consulta = urllib.parse.parse_qs(urllib.parse.urlsplit(falso.llamadas[0]["url"]).query)
        self.assertEqual(consulta["filter"], ["gguf"])
        self.assertEqual(consulta["apps"], ["llama.cpp", "mlx-lm"])
        self.assertTrue({"author", "createdAt"} <= set(consulta["expand[]"]))

    def test_campos_por_resultado_y_avatar_solo_de_cache(self):
        from gestor_modelos import rutas, util
        util.guardar_json(rutas.estado("avatares-hf.json"), {
            "Qwen": {"url": "https://cdn-avatars.huggingface.co/v1/q.png", "fecha": __import__("time").time()},
            "viejo": {"url": "https://cdn-avatars.huggingface.co/v1/v.png", "fecha": 0},
            "malo": {"url": "https://evil.com/x.png", "fecha": __import__("time").time()}})
        api = Api()
        api.resultado_hf = ([{"id": "Qwen/Qwen2.5-Coder-7B", "author": "Qwen", "createdAt": "2024-09-16T11:52:46.000Z",
                              "library_name": "transformers", "pipeline_tag": "text-generation", "tags": [],
                              "safetensors": {"total": 7_615_616_512}},
                             {"id": "viejo/m", "pipeline_tag": "text-to-image", "tags": []},
                             {"id": "malo/m", "pipeline_tag": "feature-extraction", "tags": []}], None)
        items = {i["id"]: i for i in self.mod.explorar(entrada(), api=api.__dict__)["items"]}
        q = items["Qwen/Qwen2.5-Coder-7B"]
        self.assertEqual({k: q[k] for k in ("autor", "autor_avatar", "libreria", "creado", "modalidad", "modalidad_fuente",
                                            "parametros")},
                         {"autor": "Qwen", "autor_avatar": "https://cdn-avatars.huggingface.co/v1/q.png",
                          "libreria": "transformers", "creado": "2024-09-16T11:52:46.000Z", "modalidad": "codigo",
                          "modalidad_fuente": "pipeline_tag:text-generation", "parametros": 7_615_616_512})
        self.assertEqual((items["viejo/m"]["autor"], items["viejo/m"]["autor_avatar"]), ("viejo", None))   # caducado
        self.assertIsNone(items["malo/m"]["autor_avatar"])                                                 # host no admitido
        self.assertEqual((items["viejo/m"]["modalidad"], items["malo/m"]["modalidad"]), ("imagen", "embeddings"))
        self.assertNotIn("avatar_hf", api.llamadas)                       # en buscar nunca se pide el avatar

    def test_modalidad_hf(self):
        from gestor_modelos import hf_tareas
        casos = {("text-generation", (), "org/m"): "texto", ("text-generation", ("code",), "org/m"): "codigo",
                 ("image-text-to-text", (), "x"): "multimodal", ("any-to-any", (), "x"): "multimodal",
                 ("text-to-video", (), "x"): "video", ("text-to-speech", (), "x"): "audio_voz",
                 ("text-to-audio", ("music",), "x"): "musica", ("sentence-similarity", (), "x"): "embeddings",
                 ("object-detection", (), "x"): "imagen", (None, (), "x"): "otro"}
        for (pt, tags, repo), esperada in casos.items():
            self.assertEqual(hf_tareas.clasificar({"pipeline_tag": pt, "tags": tags, "repo": repo})["modalidad"],
                             esperada, (pt, tags))

    def test_ficha_arbol_derivados_y_avatar_a_la_cache(self):
        from gestor_modelos import rutas, util
        arbol = {"entradas": [{"type": "directory", "path": "sub"}, {"type": "file", "path": "sub/a.gguf", "size": 9},
                              {"type": "file", "path": "README.md", "size": True}], "completo": True}
        derivados = [{"id": "u/m-GGUF", "baseModels": {"relation": "quantized"}}, {"id": "org/m"},
                     {"id": "f/m-ft", "baseModels": {"relation": "finetune"}}, {"id": "x/rara", "baseModels": {"relation": "otra"}}]
        api = Api(arbol_hf=lambda r, sha, t: arbol, derivados_hf=lambda r, t: derivados,
                  avatar_hf=lambda a: "https://cdn-avatars.huggingface.co/v1/org.png")
        api.info_hf = lambda r, rev, t: {"repo": "org/m", "sha": "a" * 40, "archivos": [], "tags": [], "config": {},
            "gguf": None, "gated": False, "licencia": None, "safetensors_total": None, "descargas": 0, "likes": 0,
            "modificado": None, "pipeline_tag": "text-generation", "library_name": "mlx", "autor": "org",
            "creado": "2026-01-01T00:00:00.000Z"}
        r = self.mod.explorar(entrada(operacion="ficha", referencia={"repo": "org/m"}), api=api.__dict__)
        item = r["items"][0]
        self.assertEqual(r["red"]["peticiones_estimadas"], 8)        # Una página más con commits
        self.assertEqual(item["arbol"], [{"ruta": "sub", "tipo": "directory", "bytes": None, "ultimo_commit": None},
                                         {"ruta": "sub/a.gguf", "tipo": "file", "bytes": 9, "ultimo_commit": None},
                                         {"ruta": "README.md", "tipo": "file", "bytes": None, "ultimo_commit": None}])
        self.assertIs(item["arbol_completo"], True)
        self.assertEqual(item["derivados"], [{"repo": "u/m-GGUF", "relacion": "quantized"},
                                             {"repo": "f/m-ft", "relacion": "finetune"}, {"repo": "x/rara", "relacion": None}])
        self.assertEqual(item["autor_avatar"], "https://cdn-avatars.huggingface.co/v1/org.png")
        self.assertEqual(util.leer_json(rutas.estado("avatares-hf.json"), {})["org"]["url"], item["autor_avatar"])

    def test_opcionales_que_fallan_no_rompen_la_ficha(self):
        def falla(*a):
            raise RuntimeError("red caída")
        api = Api(arbol_hf=falla, derivados_hf=falla, avatar_hf=lambda a: "https://evil.com/a.png")
        r = self.mod.explorar(entrada(operacion="ficha", referencia={"repo": "sincache/otro"}), api=api.__dict__)
        item = r["items"][0]
        self.assertEqual((r["estado"], r["error"]), ("ok", None))
        self.assertEqual((item["arbol"], item["arbol_completo"], item["derivados"], item["autor_avatar"]), ([], None, [], None))

    # ── Contenido para adultos ─────────────────────────────────
    def _version_niveles(self):
        img = self._img
        return {"id": 7, "images": [img(1), img(2, nsfwLevel=4), img(3, nsfwLevel=16), img(4, nsfwLevel=32),
                                    img(5, minor=True), img(6, nsfwLevel=8, minor=True), img(7, nsfwLevel=8, poi=True),
                                    img(8, poi=True), {"url": "https://image.civitai.com/k/9/original=true/9.jpeg",
                                                       "type": "image"},
                                    img(10, nsfwLevel=8, type="video")]}

    def test_adultos_admite_cualquier_nivel_con_su_nsfw_level(self):
        # Por omisión entra cualquier nivel, también «Blocked» (32), con su nsfw_level; solo quedan fuera menores
        # (5, 6) y lo sexual de una persona real (7).
        for g in (self.mod._galeria_cv(self._version_niveles(), {}, adultos=True),
                  self.mod._galeria_cv(self._version_niveles(), {})):
            ids = [x["miniatura"].split("/")[4] for x in g]
            self.assertEqual(ids, ["1", "2", "3", "4", "8", "9", "10"])
            self.assertEqual([x["nsfw_level"] for x in g], [1, 4, 16, 32, 1, None, 8])
            self.assertEqual(g[-1]["tipo"], "video")
        self.assertEqual([x["miniatura"].split("/")[4] for x in
                          self.mod._galeria_cv(self._version_niveles(), {}, adultos=False)], ["1"])   # false explícito

    def test_minor_nunca_pasa_en_ningun_modo(self):
        for adultos in (False, True):
            g = self.mod._galeria_cv(self._version_niveles(), {}, adultos=adultos)
            self.assertNotIn("5", [x["miniatura"].split("/")[4] for x in g])
            self.assertNotIn("6", [x["miniatura"].split("/")[4] for x in g])
            self.assertTrue(self.mod._vetado({"minor": True}, adultos=adultos))
            self.assertTrue(self.mod._vetado({}, {"minor": True, "nsfw": False}, adultos=adultos))
            self.assertEqual(self.mod._galeria_cv(self._version_niveles(), {"minor": True}, adultos=adultos), [])
            api = Api()
            api.resultado_cv = ([self._modelo_cv(minor=True), self._modelo_cv(id=43)], None)
            datos = entrada(proveedor="civitai", consulta="x",
                            filtros_civitai={"allow_commercial_use": [], "nsfw": False, "contenido_adultos": adultos})
            self.assertEqual([i["id"] for i in self.mod.explorar(datos, api=api.__dict__)["items"]], ["43"], adultos)
            version = {**self._modelo_cv()["modelVersions"][0], "model": {"name": "m", "type": "LORA", "minor": True}}
            api = Api(version_cv=lambda i, t: version, modelo_cv=lambda i, t: self._modelo_cv())
            r = self.mod.explorar(entrada(proveedor="civitai", operacion="ficha",
                                          referencia={"modelo_id": "42", "version_id": "7"},
                                          filtros_civitai={"contenido_adultos": adultos}), api=api.__dict__)
            self.assertEqual(r["items"], [], adultos)

    def test_adultos_excluye_contenido_nsfw_de_personas_reales(self):
        self.assertTrue(self.mod._vetado({"poi": True, "nsfw": True}, adultos=True))
        self.assertFalse(self.mod._vetado({"poi": True, "nsfw": False}, adultos=True))
        self.assertFalse(self.mod._vetado({"nsfw": True}, adultos=True))
        self.assertFalse(self.mod._vetado({"nsfw": True}))                 # Por omisión se admite lo nsfw
        self.assertTrue(self.mod._vetado({"poi": True, "nsfw": True}))     # … salvo de una persona real
        self.assertTrue(self.mod._vetado({"nsfw": True}, adultos=False))   # false explícito
        g = self.mod._galeria_cv(self._version_niveles(), {"poi": True}, adultos=True)
        self.assertEqual([x["nsfw_level"] for x in g], [1, 1])             # de una persona real: ni R+ ni sin nivel
        img = self._img
        pg13 = self.mod._galeria_cv({"images": [img(1, nsfwLevel=2, poi=True), img(2, nsfwLevel=4, poi=True),
                                                img(3, nsfwLevel=1, poi=True, nsfw=True), img(4, nsfwLevel=32, poi=True)]}, {})
        self.assertEqual([x["miniatura"].split("/")[4] for x in pg13], ["1"])   # PG13 sí; R, marca nsfw y Blocked no

    def test_adultos_sin_pedirlo_vale_lo_de_ajustes_y_viene_apagado(self):
        from gestor_modelos import identidad
        with tempfile.TemporaryDirectory() as casa, mock.patch.dict(os.environ, {"HOME": casa}):
            self.assertFalse(self.mod._adultos_en_ajustes())   # nadie ha abierto Brida todavía
            carpeta = os.path.join(casa, "Library", "Preferences")
            os.makedirs(carpeta)
            archivo = os.path.join(carpeta, f"{identidad.identificadores(identidad.app_contenedora())[0]}.plist")
            for guardado, esperado in (({"civitai.contenidoAdultos": True}, True), ({"civitai.contenidoAdultos": False}, False),
                                       ({"civitai.contenidoAdultos": "sí"}, False), ({}, False)):
                with open(archivo, "wb") as f:
                    plistlib.dump(guardado, f)
                self.assertIs(self.mod._adultos_en_ajustes(), esperado, guardado)
                buscar = self.mod.validar(entrada(proveedor="civitai", consulta="x"))
                self.assertIs(buscar["adultos"], esperado, guardado)
            # Una ficha ya se ha elegido, y Hugging Face no se filtra.
            self.assertTrue(self.mod.validar(entrada(proveedor="civitai", operacion="ficha",
                                                     referencia={"modelo_id": "42", "version_id": "7"}))["adultos"])
            self.assertTrue(self.mod.validar(entrada())["adultos"])

    def test_adultos_pide_nsfw_a_civitai_y_marca_el_item(self):
        falso = OpenerFalso([Respuesta(trozos=[json.dumps({"items": [self._modelo_cv(nsfw=True)],
                                                             "metadata": {}}).encode()])])
        r = self.mod.explorar(entrada(proveedor="civitai", consulta="x",
                                      filtros_civitai={"allow_commercial_use": [], "contenido_adultos": True}),
                              api={"token": lambda p: None}, opener=falso)
        consulta = urllib.parse.parse_qs(urllib.parse.urlsplit(falso.llamadas[0]["url"]).query)
        self.assertEqual(consulta["nsfw"], ["true"])
        self.assertIs(r["items"][0]["nsfw"], True)
        # Sin la clave (el Asistente, el radar de LoRAs) vale lo que la persona tenga en Ajustes, y el antiguo nsfw no decide.
        for filtros, ajuste, esperado in (({}, True, "true"), ({}, False, "false"), ({"nsfw": True}, False, "false"),
                                          ({"nsfw": False}, True, "true"), ({"contenido_adultos": False}, True, "false"),
                                          ({"contenido_adultos": True}, False, "true")):
            falso = OpenerFalso([Respuesta(trozos=[b'{"items": [], "metadata": {}}'])])
            with mock.patch.object(self.mod, "_adultos_en_ajustes", return_value=ajuste):
                self.mod.explorar(entrada(proveedor="civitai", consulta="x", filtros_civitai=filtros),
                                  api={"token": lambda p: None}, opener=falso)
            self.assertEqual(urllib.parse.parse_qs(urllib.parse.urlsplit(falso.llamadas[0]["url"]).query)["nsfw"],
                             [esperado], (filtros, ajuste))
        self.assertTrue(self.mod.validar(entrada(filtros_hf={"contenido_adultos": True}))["adultos"])
        with self.assertRaises(self.mod.EntradaInvalida):
            self.mod.validar(entrada(proveedor="civitai", filtros_civitai={"contenido_adultos": "sí"}))

    def test_marcas_de_veto_con_cualquier_valor_verdadero(self):
        for valor in (True, 1, "true", "True", "1", "sí"):
            self.assertTrue(self.mod._vetado({"minor": valor}, adultos=True), valor)
            self.assertTrue(self.mod._vetado({"nsfw": valor}, adultos=False), valor)
        for valor in (False, 0, "false", None, "", [], {}):
            self.assertFalse(self.mod._vetado({"minor": valor, "nsfw": valor, "poi": valor}), valor)
        imagenes = {"images": [self._img(1, minor="true"), self._img(2, poi=1), self._img(3)]}
        self.assertEqual([x["miniatura"].split("/")[4] for x in self.mod._galeria_cv(imagenes, {}, adultos=False)], ["3"])
        self.assertEqual([x["miniatura"].split("/")[4] for x in self.mod._galeria_cv(imagenes, {})], ["2", "3"])

    def test_meta_sin_controles_unicode(self):
        m = self.mod._meta_cv({"prompt": "a\u202eb\u200bc\u2028d\ne", "sampler": "x\u200e"})
        self.assertEqual((m["prompt"], m["sampler"]), ("abcd\ne", "x"))

    def test_sha256_de_la_ficha_civitai_validado(self):
        v = {"id": 7, "files": [{"id": 1, "name": "a.safetensors", "hashes": {"SHA256": "no-es-hash"}},
                                {"id": 2, "name": "b.safetensors", "hashes": {"SHA256": "B" * 64}}],
             "model": {"name": "m", "type": "LORA"}}
        archivos = self.mod._cv_version(v)["archivos"]
        self.assertEqual([a["sha256"] for a in archivos], [None, "b" * 64])

    def test_cache_de_avatares_fecha_futura_y_corrupta(self):
        from gestor_modelos import rutas, util
        import time as _t
        util.guardar_json(rutas.estado("avatares-hf.json"), {
            "futuro": {"url": "https://cdn-avatars.huggingface.co/v1/f.png", "fecha": _t.time() + 10 * 86400},
            "roto": {"url": "https://cdn-avatars.huggingface.co/v1/r.png", "fecha": "ayer"},
            "bueno": {"url": "https://cdn-avatars.huggingface.co/v1/b.png", "fecha": _t.time()}, "raro": 5})
        self.assertEqual(self.mod._avatares_hf(), {"bueno": "https://cdn-avatars.huggingface.co/v1/b.png"})
        api = Api()
        api.resultado_hf = ([{"id": "roto/m", "tags": []}], None)
        r = self.mod.explorar(entrada(), api=api.__dict__)
        self.assertEqual((r["estado"], r["items"][0]["autor_avatar"]), ("ok", None))

    def test_modalidad_3d(self):
        from gestor_modelos import hf_tareas
        self.assertEqual(hf_tareas.clasificar({"pipeline_tag": "image-to-3d"})["modalidad"], "3d")
        self.assertEqual(hf_tareas.clasificar({"pipeline_tag": "text-to-3d"})["modalidad"], "3d")
        self.assertEqual(hf_tareas.clasificar({"pipeline_tag": None, "tags": ["mesh", "gaussian-splatting"]})["modalidad"],
                         "3d")
        self.assertEqual(hf_tareas.clasificar({"pipeline_tag": "text-generation", "tags": ["3d"]})["modalidad"],
                         "texto")

    # ── Rol por archivo y artefactos locales ──────────────────────────────────────────────────
    @staticmethod
    def _gguf(ruta, arquitectura, tipo="model"):
        import struct
        def cadena(t):
            b = t.encode()
            return struct.pack("<Q", len(b)) + b
        kv = [("general.architecture", arquitectura), ("general.type", tipo), ("general.name", "Inkling-2-Mini")]
        datos = b"GGUF" + struct.pack("<IQQ", 3, 0, len(kv) + 1)
        datos += cadena("general.alignment") + struct.pack("<II", 4, 32)   # un entero antes, como en los reales
        for k, v in kv:
            datos += cadena(k) + struct.pack("<I", 8) + cadena(v)
        with open(ruta, "wb") as f:
            f.write(datos + b"\0" * 64)

    def test_draft_local_de_atomicchat_no_es_multimodal_utilizable(self):
        from gestor_modelos import artefactos, rutas
        cache = borrado_temporales.sandbox_fresca(self, "hub-", rutas.NVME_PRUEBAS)
        base = os.path.join(cache, "models--AtomicChat--Inkling-2-Mini-GGUF", "snapshots")
        os.makedirs(os.path.join(base, "a" * 40))
        self._gguf(os.path.join(base, "a" * 40, "dspark-Inkling-2-Mini-Q8_0.gguf"), "dflash")
        locales = artefactos.locales_hf("AtomicChat/Inkling-2-Mini-GGUF", cache)
        self.assertEqual([(x["rol"], x["modalidad"], x["fuente"]) for x in locales],
                         [("draft", "texto", "cabecera GGUF: general.architecture=dflash")])
        self.assertEqual(artefactos.resumen_local(locales, "multimodal")["rol"], "draft")
        self.assertIs(artefactos.resumen_local(locales, "multimodal")["utilizable"], False)
        os.makedirs(os.path.join(base, "b" * 40))
        self._gguf(os.path.join(base, "b" * 40, "Inkling-2-Mini-AD-IQ2_M.gguf"), "inkling2_loop")
        r = artefactos.resumen_local(artefactos.locales_hf("AtomicChat/Inkling-2-Mini-GGUF", cache), "multimodal")
        self.assertEqual((r["rol"], r["modalidad"], r["utilizable"]), ("principal", "texto", True))   # sin mmproj
        self._gguf(os.path.join(base, "b" * 40, "mmproj-Inkling-2-Mini-F16.gguf"), "clip", "mmproj")
        r = artefactos.resumen_local(artefactos.locales_hf("AtomicChat/Inkling-2-Mini-GGUF", cache), "multimodal")
        self.assertEqual((r["rol"], r["modalidad"]), ("principal", None))   # con mmproj manda el repo (multimodal)
        # En la ficha: el ítem sigue el repo (multimodal); `local` dice lo que hay en disco.
        with mock.patch.object(rutas, "HF_HUB", cache):
            api = Api()
            api.info_hf = lambda r, rev, t: {"repo": "AtomicChat/Inkling-2-Mini-GGUF", "sha": "c" * 40, "tags": [],
                "archivos": [{"ruta": "dspark-Inkling-2-Mini-Q8_0.gguf", "tam": 481, "sha256": None},
                             {"ruta": "mmproj-Inkling-2-Mini-F16.gguf", "tam": 9, "sha256": None},
                             {"ruta": "Inkling-2-Mini-UD-Q4_K_M.gguf", "tam": 99, "sha256": None}],
                "config": {}, "gguf": None, "gated": False, "licencia": None, "safetensors_total": None,
                "descargas": 0, "likes": 0, "modificado": None, "pipeline_tag": "image-text-to-text",
                "library_name": "gguf"}
            item = self.mod.explorar(entrada(operacion="ficha", referencia={"repo": "AtomicChat/Inkling-2-Mini-GGUF"}),
                                     api=api.__dict__)["items"][0]
        self.assertEqual((item["rol"], item["modalidad"]), ("modelo", "multimodal"))
        self.assertEqual({a["nombre"]: a["rol"] for a in item["archivos"]},
                         {"dspark-Inkling-2-Mini-Q8_0.gguf": "draft", "mmproj-Inkling-2-Mini-F16.gguf": "mmproj",
                          "Inkling-2-Mini-UD-Q4_K_M.gguf": "principal"})
        self.assertEqual(sorted(a["rol"] for a in item["local"]["archivos"]), ["draft", "mmproj", "principal"])

    def test_repo_draft_por_config_es_texto(self):
        api = Api()
        api.info_hf = lambda r, rev, t: {"repo": "incoai/Inkling-2-Mini-DFlash2", "sha": "d" * 40, "tags": [],
            "archivos": [{"ruta": "model.safetensors", "tam": 10, "sha256": None}],
            "config": {"architectures": ["DFlash2DraftModel"], "dflash_config": {"block_size": 8}}, "gguf": None,
            "gated": False, "licencia": None, "safetensors_total": None, "descargas": 0, "likes": 0,
            "modificado": None, "pipeline_tag": "image-text-to-text", "library_name": None}
        item = self.mod.explorar(entrada(operacion="ficha", referencia={"repo": "incoai/Inkling-2-Mini-DFlash2"}),
                                 api=api.__dict__)["items"][0]
        self.assertEqual((item["rol"], item["modalidad"], item["modalidad_fuente"]),
                         ("draft", "texto", "config: DFlash2DraftModel"))
        self.assertEqual(item["archivos"][0]["rol"], "draft")

    def test_instalado_por_version_y_por_hash(self):
        indice = {"versiones": {6}, "sha256": {"a" * 64}}
        with mock.patch.object(self.mod, "_indice_civitai", lambda: indice):
            self.mod._INDICE["datos"] = None
            item = self.mod._cv_lista(self._modelo_cv())
            v = {x["id"]: x for x in item["versiones"]}
            self.assertEqual((v["7"]["instalado"], v["6"]["instalado"]), (True, True))   # 7 por el hash de su archivo
            self.assertEqual([a["instalado"] for a in v["7"]["archivos"]], [True, False])
            self.assertTrue(item["instalado"])
            self.assertEqual({a["rol"] for a in v["7"]["archivos"]}, {"principal"})       # rol también aquí
            self.mod._INDICE["datos"] = {"versiones": set(), "sha256": set()}
            self.assertFalse(self.mod._cv_lista(self._modelo_cv())["instalado"])
        hub = borrado_temporales.sandbox_fresca(self, "hub-", rutas.NVME_PRUEBAS)
        os.makedirs(os.path.join(hub, "models--org--m", "snapshots", "a" * 40))
        from gestor_modelos.pruebas import casos_deteccion as banco
        carpeta = Path(hub, "models--org--m", "snapshots", "a" * 40)
        (carpeta / "config.json").write_text('{"model_type": "llama"}')
        (carpeta / "model.safetensors").write_bytes(banco.safetensors())
        # La insignia de HF sale del índice persistente de lo instalado (la consulta no lista la caché).
        from gestor_modelos import indice_instalados
        self.assertEqual(indice_instalados.repos_con_pesos(hub), {"org/m": "instalado"})
        with mock.patch.object(indice_instalados, "repos_hf", lambda: {"org/m"}):
            self.assertTrue(self.mod._instalado_hf("Org/M"))
            self.assertFalse(self.mod._instalado_hf("org/otro"))

    def test_civitai_con_archivo_elegido(self):
        from gestor_modelos import civitai, descargas, ejecutar_plan
        version = {"id": 7, "model": {"name": "m", "type": "LORA"}, "baseModel": "SD 1.5", "files": [
            {"id": 1, "name": "a.safetensors", "primary": True, "sizeKB": 1, "metadata": {"format": "SafeTensor"},
             "hashes": {"SHA256": "A" * 64}, "pickleScanResult": "Success", "virusScanResult": "Success"},
            {"id": 2, "name": "b.safetensors", "sizeKB": 2, "metadata": {"format": "SafeTensor"},
             "hashes": {"SHA256": "B" * 64}, "pickleScanResult": "Success", "virusScanResult": "Success"}]}
        with mock.patch.object(civitai, "version", lambda v, t: version), \
                mock.patch.object(descargas.credenciales, "leer", lambda p: None), \
                mock.patch.object(civitai, "destino", lambda v, a, t: f"{rutas.NVME}/imagen/loras/x"):
            self.assertEqual(descargas.preparar({"origen": "civitai", "version": "7"})["file_id"], 1)
            plan = descargas.preparar({"origen": "civitai", "version": "7", "archivo": "2"})
            self.assertEqual((plan["file_id"], plan["archivo"]["name"]), (2, "b.safetensors"))
            with self.assertRaises(ValueError):
                descargas.preparar({"origen": "civitai", "version": "7", "archivo": "../x"})
            with self.assertRaises(ValueError):
                descargas.preparar({"origen": "civitai", "version": "7", "archivo": "9"})
        entrada = ejecutar_plan._entrada_plan({"referencia": {"civitai": {"modelo_id": "42", "version_id": "7",
                                                                           "file_id": "2"}}})
        self.assertEqual(entrada, {"origen": "civitai", "modelo": "42", "version": "7", "archivo": "2"})
        self.assertNotIn("archivo", ejecutar_plan._entrada_plan({"referencia": {"civitai": {"version_id": "7"}}}))

    def test_ids_de_civitai_como_texto_del_contrato(self):
        """El contrato (y la app) dan modelo_id/version_id/file_id como `string|null`; antes solo valían enteros."""
        p = self.mod.validar(entrada(proveedor="civitai", operacion="ficha",
                                     referencia={"modelo_id": "16014", "version_id": "28907", "file_id": None}))
        self.assertEqual((p["ref"]["modelo_id"], p["ref"]["version_id"], p["ref"]["file_id"]), (16014, 28907, None))
        self.assertEqual(self.mod.validar(entrada(proveedor="civitai", operacion="ficha",
                                                  referencia={"version_id": 28907}))["ref"]["version_id"], 28907)
        for malo in ("16014/../x", "-1", "", " 1", "1e3", "1" * 13, True, 1.5):
            with self.assertRaises(self.mod.EntradaInvalida, msg=repr(malo)):
                self.mod.validar(entrada(proveedor="civitai", operacion="ficha", referencia={"version_id": malo}))

    def test_imagen_previa_solo_url_https_de_civitai(self):
        ok = "https://image.civitai.com/xG1/abc/original=true/1.jpeg"
        self.assertEqual(self.mod._url_imagen_cv(ok), "https://image.civitai.com/xG1/abc/width=450/1.jpeg")
        self.assertEqual(self.mod._url_imagen_cv("https://imagecache.civitai.com/a/b.png?token=x#f"),
                         "https://imagecache.civitai.com/a/b.png")   # sin consulta ni fragmento
        for malo in ("http://image.civitai.com/a.jpeg", "https://evil.com/a.jpeg",
                     "https://image.civitai.com.evil.com/a.jpeg", "https://image.civitai.com@evil.com/a.jpeg",
                     "https://x@image.civitai.com/a.jpeg", "https://image.civitai.com:8443/a.jpeg",
                     "https://image.civitai.com:443/a.jpeg", "https://IMAGE.civitai.com/a.jpeg",
                     "https://image.civitai.com/a b.jpeg", "javascript:alert(1)", "https://image.civitai.com",
                     "https://image.civitai.com/" + "a" * 1100, None, 7):
            self.assertIsNone(self.mod._url_imagen_cv(malo), malo)

    def test_imagen_previa_primera_segura_de_la_version(self):
        url = lambda n: f"https://image.civitai.com/k/{n}/original=true/{n}.jpeg"
        version = {"images": [
            {"url": url(1), "nsfwLevel": 4, "type": "image"},
            {"url": url(2), "nsfwLevel": 2, "type": "video"},
            {"url": url(3), "type": "image"},                       # sin nivel: no se arriesga
            {"url": url(4), "nsfwLevel": True, "type": "image"},
            {"url": "https://evil.com/5.jpeg", "nsfwLevel": 1, "type": "image"},
            {"url": url(6), "nsfwLevel": 1, "type": "image"},
            {"url": url(7), "nsfwLevel": 1, "type": "image"}]}
        self.assertEqual(self.mod._imagen_previa_cv(version, adultos=False), "https://image.civitai.com/k/6/width=450/6.jpeg")
        self.assertIsNone(self.mod._imagen_previa_cv(version, {"nsfw": True}, adultos=False))
        # Por omisión, la primera muestra con URL válida, de cualquier nivel.
        self.assertEqual(self.mod._imagen_previa_cv(version), "https://image.civitai.com/k/1/width=450/1.jpeg")
        self.assertEqual(self.mod._imagen_previa_cv(version, {"nsfw": True}), "https://image.civitai.com/k/1/width=450/1.jpeg")
        # Menores y personas reales: fuera la imagen marcada, y el modelo entero si lo está él.
        marcadas = {"images": [{"url": url(1), "nsfwLevel": 1, "minor": True},
                               {"url": url(2), "nsfwLevel": 1, "poi": True},
                               {"url": url(3), "nsfwLevel": 1, "minor": False, "poi": False}]}
        self.assertEqual(self.mod._imagen_previa_cv(marcadas, adultos=False), "https://image.civitai.com/k/3/width=450/3.jpeg")
        for marca in ("minor", "poi"):
            self.assertIsNone(self.mod._imagen_previa_cv(marcadas, {marca: True}, adultos=False), marca)
            self.assertIsNone(self.mod._imagen_previa_cv({**marcadas, marca: True}, adultos=False), marca)
        self.assertIsNone(self.mod._imagen_previa_cv({"images": [{"url": url(1), "nsfwLevel": 2}]}, adultos=False))
        # Menores nunca; una persona real en PG sí.
        self.assertEqual(self.mod._imagen_previa_cv(marcadas), "https://image.civitai.com/k/2/width=450/2.jpeg")
        self.assertIsNone(self.mod._imagen_previa_cv(marcadas, {"minor": True}))
        self.assertEqual(self.mod._imagen_previa_cv(marcadas, {"poi": True}), "https://image.civitai.com/k/2/width=450/2.jpeg")
        self.assertIsNone(self.mod._imagen_previa_cv(marcadas, {"poi": True, "nsfw": True}))
        self.assertIsNone(self.mod._imagen_previa_cv({}))

    def test_imagen_previa_en_la_busqueda_civitai_y_null_en_hf(self):
        datos = entrada(proveedor="civitai", consulta="anime", limite=2,
            filtros_civitai={"allow_commercial_use": [], "nsfw": False})
        api = Api()
        api.resultado_cv = ([{"id": 42, "name": "modelo", "type": "LORA", "nsfw": False, "modelVersions": [
            {"id": 7, "baseModel": "SD 1.5", "images": [
                {"url": "https://image.civitai.com/k/u/original=true/9.jpeg", "nsfwLevel": 1, "type": "image"}]},
            {"id": 6, "images": [{"url": "https://image.civitai.com/k/v/original=true/8.jpeg", "nsfwLevel": 1}]}]}],
            None)
        item = self.mod.explorar(datos, api=api.__dict__)["items"][0]
        self.assertEqual(item["imagen_previa"], "https://image.civitai.com/k/u/width=450/9.jpeg")   # la versión elegida
        self.assertEqual(item["revision"], "7")
        api = Api()
        api.resultado_hf = ([{"id": "org/modelo", "tags": []}], None)
        self.assertIsNone(self.mod.explorar(entrada(), api=api.__dict__)["items"][0]["imagen_previa"])

    def test_primera_pagina_civitai_con_texto_sin_cursor(self):
        """Capturas de Brida: la app no tiene orden que emita el arranque firmado; sin cursor, una búsqueda
        Civitai con texto daba «exige cursor» y código 1. Ahora es la primera página; los cursores no vacíos
        siguen exigiendo la firma."""
        datos = entrada(proveedor="civitai", consulta="anime", limite=2,
            filtros_civitai={"allow_commercial_use": [], "nsfw": False})
        api = Api()
        api.resultado_cv = ([{"id": 42, "name": "modelo", "type": "LORA", "nsfw": False,
                              "modelVersions": [{"id": 7, "baseModel": "SD 1.5"}]}], "siguiente")
        r = self.mod.explorar(datos, api=api.__dict__)
        self.assertEqual((r["estado"], r["error"]), ("ok", None))
        self.assertEqual((api.parametros["cursor"], api.parametros["query"]), ("", "anime"))
        self.assertTrue(r["siguiente_cursor"].startswith("mc1:"))
        falso = dict(datos, cursor="mc1:c2lndWllbnRl.0000000000000000")
        self.assertEqual(self.mod.explorar(falso, api=api.__dict__)["error"]["codigo"], "entrada")



@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestR1Fidelidad(unittest.TestCase):
    """Lo que la app no podía mostrar porque el backend no lo daba."""

    def setUp(self):
        exigir_aislado()
        self.mod = explorar
        self.mod._INDICE["datos"] = {"versiones": set(), "sha256": set()}
        # El recálculo en segundo plano del índice sobrevive al proceso y reescribe el
        # sandbox tras la limpieza (residuo gestor-c9-*): no se lanza.
        from gestor_modelos import indice_instalados
        parche = mock.patch.object(indice_instalados, "asegurar_recalculo", return_value=False)
        parche.start()
        self.addCleanup(parche.stop)

    def test_receta_completa_de_la_imagen(self):
        m = self.mod._meta_cv({"prompt": "p", "sampler": "DPM++ SDE", "Schedule type": "Karras", "Size": "832x1216",
                               "Model": "DreamShaper8_pruned", "clipSkip": 2,
                               "resources": [{"name": "more_details", "type": "lora", "weight": 0.5, "hash": "879db523c3"},
                                             {"name": "", "type": "lora"}, "x",
                                             {"name": "base", "type": "model", "hash": "no hex!"}],
                               "civitaiResources": [{"type": "checkpoint", "modelVersionId": 128713, "weight": 1},
                                                    {"type": "lora", "modelVersionId": "abc"}]})
        self.assertEqual((m["scheduler"], m["tamano"], m["modelo"], m["clip_skip"]),
                         ("Karras", {"ancho": 832, "alto": 1216}, "DreamShaper8_pruned", 2))
        self.assertEqual(m["recursos"], [
            {"nombre": "more_details", "tipo": "lora", "peso": 0.5, "hash": "879db523c3", "version_id": None},
            {"nombre": "base", "tipo": "model", "peso": None, "hash": None, "version_id": None},
            {"nombre": None, "tipo": "checkpoint", "peso": 1.0, "hash": None, "version_id": "128713"}])
        self.assertIsNone(self.mod._meta_cv({"Size": "512x512"}))        # sin ninguna clave pública: sin receta

    def test_descripcion_saneada_sin_html_ni_enlaces_peligrosos(self):
        texto, enlaces = self.mod._texto_html(
            '<h1>Hola &amp; adiós</h1><p>Uno <a href="https://civitai.com/m/1">ver</a> <a href="javascript:x()">mal</a>'
            '<a href="http://inseguro.com">http</a></p><script>alert(1)</script><style>p{}</style>'
            '<ul><li>a\x07</li><li>b</li></ul><img src=x onerror=alert(1)>&lt;b&gt;')
        self.assertEqual(texto, "Hola & adiós\n\nUno ver malhttp\n\n• a\n• b\nb")
        self.assertEqual(enlaces, [{"texto": "ver", "url": "https://civitai.com/m/1"}])
        self.assertNotIn("<", texto)
        self.assertEqual(self.mod._texto_html(None), (None, []))

    def test_versiones_con_su_galeria_e_insignias(self):
        img = lambda n: {"url": f"https://image.civitai.com/k/{n}/original=true/{n}.jpeg", "nsfwLevel": 1,
                         "type": "image", "hasMeta": True}
        modelo = {"id": 42, "name": "m", "type": "LORA", "description": "<p>Descripción <b>larga</b></p>",
                  "allowCommercialUse": ["Image", "RentCivit"], "allowNoCredit": True,
                  "modelVersions": [{"id": 8, "name": "v3", "availability": "EarlyAccess", "images": [img(1), img(2)],
                                     "description": "<p>Novedades</p>", "files": []},
                                    {"id": 7, "name": "v2", "availability": "Public", "images": [img(3)], "files": []}]}
        version = {"id": 8, "modelId": 42, "model": {"name": "m", "type": "LORA"}, "images": [img(1)], "files": []}
        self.mod._INDICE["datos"] = {"versiones": {7}, "sha256": set()}
        it = self.mod._cv_version(version, modelo)
        v = {x["id"]: x for x in it["versiones"]}
        self.assertEqual([g["miniatura"].split("/")[4] for g in v["8"]["galeria"]], ["1", "2"])
        self.assertEqual([g["miniatura"].split("/")[4] for g in v["7"]["galeria"]], ["3"])
        self.assertTrue(v["8"]["galeria"][0]["tiene_meta"])
        self.assertEqual((v["8"]["acceso_anticipado"], v["7"]["acceso_anticipado"]), (True, False))
        self.assertEqual(v["8"]["descripcion"], "Novedades")
        self.assertEqual((it["actualizacion_disponible"], it["acceso_anticipado"]), (True, True))
        self.assertEqual(it["descripcion"], "Descripción larga")
        mz = it["permisos_civitai"]["matriz"]
        self.assertEqual((mz["vender_imagenes"], mz["en_civitai"], mz["servicios_de_pago"], mz["vender_modelo"],
                          mz["alguno"], mz["sin_credito"]), (True, True, False, False, True, True))
        lista = self.mod._cv_lista(modelo)
        self.assertEqual(lista["versiones"][0]["galeria"], [])         # en buscar, sin galería por versión
        self.assertTrue(lista["actualizacion_disponible"])
        self.mod._INDICE["datos"] = {"versiones": {8}, "sha256": set()}
        self.assertFalse(self.mod._cv_lista(modelo)["actualizacion_disponible"])   # tiene la última
        self.assertIsNone(self.mod._permisos({})["matriz"]["alguno"])
        self.assertFalse(self.mod._permisos({"allowCommercialUse": ["None"]})["matriz"]["alguno"])

    def test_idiomas_de_hf_validados_en_la_url_y_en_el_filtro_local(self):
        for malo in ({"idiomas": ["ES"]}, {"idiomas": ["español"]}, {"idiomas": "es"},
                     {"idiomas": ["es", "en", "fr", "de", "it", "pt"]}):
            with self.assertRaises(self.mod.EntradaInvalida, msg=repr(malo)):
                self.mod.validar(entrada(filtros_hf=malo))
        cuerpo = json.dumps([{"id": "org/es-en", "tags": ["es", "en"]}, {"id": "org/en", "tags": ["en"]},
                             {"id": "org/sin"}]).encode()
        falso = OpenerFalso([Respuesta(trozos=[cuerpo])])
        r = self.mod.explorar(entrada(filtros_hf={"idiomas": ["es", "en"]}), api={"token": lambda p: None}, opener=falso)
        consulta = urllib.parse.parse_qs(urllib.parse.urlsplit(falso.llamadas[0]["url"]).query)
        self.assertEqual(consulta["filter"], ["es", "en"])
        self.assertEqual([i["id"] for i in r["items"]], ["org/es-en", "org/sin"])   # sin etiquetas: desconocido

    def test_arbol_con_ultimo_commit_en_una_o_dos_paginas(self):
        c = {"id": "b" * 40, "title": "Sube los pesos", "date": "2026-11-01T10:00:00.000Z"}
        pequeno = [{"type": "file", "path": "a.gguf", "size": 1, "lastCommit": c}]
        llamadas = []

        def abrir(paginas):
            def f(url, token, servicio):
                llamadas.append(url)
                datos, siguiente = paginas.pop(0)
                return Respuesta(trozos=[json.dumps(datos).encode()],
                                 headers={"Link": '<https://x>; rel="next"'} if siguiente else {})
            return f
        plazo = self.mod._Plazo(25)
        a = self.mod._arbol_hf(abrir([(pequeno, False)]), "org/m", "a" * 40, None, plazo)
        self.assertEqual((a["completo"], a["commits_completos"], len(llamadas)), (True, True, 1))
        self.assertIn("expand=true", llamadas[0])
        grande = [{"type": "file", "path": f"f{n}", "size": 1} for n in range(60)]
        a = self.mod._arbol_hf(abrir([([{**grande[0], "lastCommit": c}], True), (grande, False)]), "org/m", "a" * 40,
                               None, plazo)
        self.assertEqual((a["completo"], a["commits_completos"], len(a["entradas"])), (True, False, 60))
        self.assertEqual(a["entradas"][0]["lastCommit"], c)
        self.assertNotIn("expand", llamadas[-1])
        self.assertEqual(self.mod._commit_hf(c), {"id": "b" * 40, "titulo": "Sube los pesos",
                                                  "fecha": "2026-11-01T10:00:00.000Z"})
        self.assertIsNone(self.mod._commit_hf({"id": "corto"}))
        api = Api(arbol_hf=lambda r, sha, t: {"entradas": pequeno, "completo": True, "commits_completos": True})
        item = self.mod.explorar(entrada(operacion="ficha", referencia={"repo": "org/m"}), api=api.__dict__)["items"][0]
        self.assertEqual(item["arbol"][0]["ultimo_commit"]["titulo"], "Sube los pesos")
        self.assertIs(item["arbol_commits_completos"], True)

    def test_cabe_por_cuantizacion_en_un_repo_gguf(self):
        gib = 1024 ** 3
        archivos = [{"ruta": "m-Q4_K_M-00001-of-00002.gguf", "tam": 3 * gib}, {"ruta": "m-Q4_K_M-00002-of-00002.gguf", "tam": 2 * gib},
                    {"ruta": "m-Q8_0.gguf", "tam": 9 * gib}, {"ruta": "mmproj-m-F16.gguf", "tam": gib},
                    {"ruta": "m-BF16.gguf", "tam": 16 * gib}]
        api = Api(evaluar=lambda config, pesos, ctx, motor, perfil, calibra, **k: {
            "cabe": pesos < 7, "motivo": f"{pesos:.0f} GB", "contexto": ctx, "kv_fuente": "config"})
        api.info_hf = lambda r, rev, t: {"repo": "org/m-GGUF", "sha": "a" * 40, "archivos": archivos, "tags": ["gguf"],
            "config": {}, "gguf": {"context_length": 32768, "architecture": "qwen3"}, "gated": False, "licencia": None,
            "safetensors_total": None, "descargas": 0, "likes": 0, "modificado": None, "pipeline_tag": "text-generation",
            "library_name": None, "autor": "org", "creado": None}
        item = self.mod.explorar(entrada(operacion="archivos", referencia={"repo": "org/m-GGUF"}),
                                 api=api.__dict__)["items"][0]
        self.assertEqual([(c["cuantizacion"], c["bytes"], c["cabe"], len(c["archivos"]))
                          for c in item["cabe_por_cuantizacion"]],
                         # Con cada una se baja también su proyector de visión: cuenta en los GB y en la memoria.
                         [("Q4_K_M", 6 * gib, True, 2), ("Q8_0", 10 * gib, False, 1), ("BF16", 17 * gib, False, 1)])

    def test_sidecar_en_el_plan_de_b2(self):
        cv = {"origen": "civitai", "destino": "/v/AI/imagen/loras/SDXL 1.0/x.safetensors", "modelo_id": 42, "version": 8,
              "palabras": ["estilo"], "base": "SDXL 1.0",
              "archivo": {"name": "x.safetensors", "hashes": {"SHA256": "AB" * 32}}}
        s = app_api._sidecar_plan(cv, {})
        self.assertEqual((s["ruta"], s["modelo_id"], s["version_id"], s["sha256"], s["palabras_entrenadas"]),
                         (cv["destino"] + ".civitai.json", "42", "8", "ab" * 32, ["estilo"]))
        hf = {"origen": "hf", "repo": "Comfy-Org/YuE2", "sha": "c" * 40, "civitai": None,
              "plan": {"archivos": ["split_files/yue2.safetensors"]},
              "archivos_info": [{"ruta": "split_files/yue2.safetensors", "sha256": "d" * 64}]}
        s = app_api._sidecar_plan(hf, {"formato": "componente-comfyui", "carpeta_comfyui": "checkpoints"})
        self.assertTrue(s["ruta"].endswith("/checkpoints/huggingface/yue2.safetensors.hf.json"))
        self.assertEqual((s["fuente"], s["repo"], s["revision"], s["sha256"]), ("huggingface", "Comfy-Org/YuE2", "c" * 40, "d" * 64))
        self.assertIsNone(app_api._sidecar_plan({"origen": "hf"}, {"formato": "mlx"}))

if __name__ == "__main__": unittest.main()
# fmt: on
