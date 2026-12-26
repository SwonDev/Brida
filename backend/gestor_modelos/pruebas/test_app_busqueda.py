"""Búsqueda semántica local con el servicio EmbeddingGemma (solo loopback).

Seams bajo prueba (contrato JSON): `busqueda_semantica.buscar/buscar_desde_stdin`,
`app_api.despachar` (verbo `buscar-semantico --json-stdin`) y `main()` de `modelos-control`
analizado con dobles. GESTOR_PRUEBA aísla el estado; la API se simula en loopback
(puerto efímero, servidor en proceso) y nunca hay red real.
"""

from __future__ import annotations

import contextlib
import hashlib
import http.server
import io
import json
import os
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import unittest
import uuid
from unittest import mock

INTERNO = os.environ.get("GESTOR_TEST_INTERNO") == "1"
# La batería prueba SU paquete, no la biblioteca instalada.
LIB = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
sys.path.insert(0, LIB)
from gestor_modelos.pruebas import entorno   # noqa: E402

CONTROL = entorno.binario_repositorio("modelos-control")

CLAVES_SALIDA = {"version_contrato", "error", "modo", "aviso", "resultados", "facetas", "avisos",
                 "facetas_filtros", "recuentos", "texto_libre"}  # Contrato ampliado
CLAVES_RESULTADO = {"id", "ambito", "ambitos", "titulo", "puntuacion", "procedencia", "fragmento", "facetas"}
AMBITOS_CERRADOS = {"catalogo", "recomendaciones", "detectados", "descargas", "fichas", "actividad", "inventario", "conversaciones"}



def _n_motores() -> int:
    """Motores del registro real (motores.json) que entran al índice de inventario: todos, incluido ollama.
    Se cuentan aquí en vez de fijarlo, para que dar de alta un motor no rompa la prueba."""
    ruta = os.path.join(os.path.dirname(os.path.dirname(__file__)), "motores.json")
    if not os.path.isfile(ruta) and os.environ.get("GESTOR_MODELOS_BASE"):
        ruta = os.path.join(os.environ["GESTOR_MODELOS_BASE"], "motores.json")
    with open(ruta, encoding="utf-8") as f:
        return sum(1 for k, v in json.load(f).items() if isinstance(v, dict) and not k.startswith("_"))

def _exigir_aislado():
    """Fail-closed: sin GESTOR_PRUEBA no se escribe el estado real."""
    from gestor_modelos import rutas

    if not rutas.aislado():
        raise AssertionError("prueba sin GESTOR_PRUEBA: no se escribe el estado real")


class TestEnSubproceso(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_en_subproceso(self):
        # El subproceso necesita un GESTOR_PRUEBA dentro del espacio reservado de pruebas
        # (rutas.py lo valida); tempfile.mkdtemp() directo al HOME del sistema lo rompería.
        from gestor_modelos import rutas

        sandbox = tempfile.mkdtemp(prefix="gestor-b11-", dir=rutas.NVME_PRUEBAS)
        r = subprocess.run(
            [sys.executable, "-m", "unittest", "gestor_modelos.pruebas.test_app_busqueda", "-v"],
            cwd=LIB,
            capture_output=True,
            text=True,
            env=entorno.entorno_aislado(sandbox=sandbox, GESTOR_TEST_INTERNO="1", PYTHONDONTWRITEBYTECODE="1"),
        )
        self.assertEqual(r.returncode, 0, r.stdout[-3000:] + r.stderr[-3000:])


# ── API simulada en loopback ────────────────────────────────────────────────
class _Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def do_POST(self):
        if self.path != "/v1/embeddings":
            self.send_error(404)
            return
        try:
            cuerpo = json.loads(self.rfile.read(int(self.headers.get("Content-Length") or 0)))
            entradas = cuerpo["input"]
            if not isinstance(entradas, list) or not entradas:
                self.send_error(400)
                return
            datos = []
            for i, texto in enumerate(entradas):
                datos.append({"embedding": _vector(texto), "index": i})
            respuesta = {"data": datos, "model": cuerpo.get("model"), "object": "list"}
            payload = json.dumps(respuesta).encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(payload)))
            self.end_headers()
            _ServidorFake.llamadas.append(len(entradas))
            self.wfile.write(payload)
        except Exception:
            self.send_error(400)


def _vector(texto, dims=16):
    """Vector determinista por palabras (palabras parecidas → vectores parecidos)."""
    vectores = [0.0] * dims
    n = 0
    for palabra in str(texto).lower().split():
        h = hashlib.sha256(palabra.encode("utf-8")).digest()
        for i in range(dims):
            vectores[i] += h[i] / 255.0
        n += 1
    if n == 0:
        return [1.0] + [0.0] * (dims - 1)
    norma = sum(v * v for v in vectores) ** 0.5 or 1.0
    return [round(v / norma, 6) for v in vectores]


class _ServidorFake(http.server.ThreadingHTTPServer):
    llamadas = []


def _servidor():
    servidor = _ServidorFake(("127.0.0.1", 0), _Handler)
    _ServidorFake.llamadas = []
    t = threading.Thread(target=servidor.serve_forever, daemon=True)
    t.start()
    return servidor, f"http://127.0.0.1:{servidor.server_address[1]}"


@contextlib.contextmanager
def _url_servidor(url):
    anterior = os.environ.get("GESTOR_EMBEDDINGS_URL")
    os.environ["GESTOR_EMBEDDINGS_URL"] = url
    try:
        yield
    finally:
        if anterior is None:
            os.environ.pop("GESTOR_EMBEDDINGS_URL", None)
        else:
            os.environ["GESTOR_EMBEDDINGS_URL"] = anterior


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class Aislado(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import rutas

        _exigir_aislado()
        self.dir = rutas.estado("busqueda/")
        self.tmp_estado, self.ruta_catalogo = None, None
        self._fichas_base = rutas.ESTADO
        from gestor_modelos import pesos_estado, util

        self.ruta_catalogo = rutas.CATALOGO
        self.ruta_catalogo_real = self.ruta_catalogo
        catalogo = {
            "modelo-mlx": {
                "motor": "omlx",
                "contexto": 262144,
                "vision": True,
                "origen": "override",
                "pesos_gib": 87.0,
                "descripcion": "Modelo de prueba MLX con visión",
            },
            "modelo-gguf": {
                "motor": "llamacpp",
                "contexto": 131072,
                "vision": False,
                "origen": "override",
                "pesos_gib": 12.5,
                "descripcion": "Modelo de prueba GGUF",
            },
        }
        util.guardar_json(self.ruta_catalogo, catalogo)
        util.guardar_json(rutas.estado("recomendaciones.json"), {
            "fecha": "2026-11-24",
            "candidatos": [
                {
                    "repo": "org/modelo-recomendado",
                    "formato": "mlx",
                    "vision": False,
                    "motor": "mlx-serve",
                    "cuantizacion": None,
                    "contexto": 131072,
                    "memoria_gib": 9.3,
                    "tok_s": 222.0,
                    "licencia": "apache-2.0",
                    "motivo": "cabe con el techo de memoria",
                    "puntuacion": 0.7665,
                }
            ],
        })
        util.guardar_json(rutas.estado("detectados.json"), [
            {"repo": "org/detectado", "regla": pesos_estado.REGLA, "formato": "hf", "vision": False, "ruta": "/tmp/no-se-indexa"}
        ])
        util.guardar_json(rutas.estado("descargas.json"), [
            {
                "id": "desc-prueba",
                "entrada": {"origen": "hf", "repo": "org/descargado"},
                "resumen": {"que": "org/descargado", "bytes": 1024, "destino": "/tmp/no-se-indexa"},
                "estado": "hecho",
                "mensaje": "descargado y verificado",
                "ident": "descargado",
            }
        ])
        util.guardar_json(rutas.estado("estado.json"), {
            "qwegn": {"instalada": "0.36.0", "resultado": "al día", "prueba": "cargó y generó 48 tokens"}
        })
        util.guardar_json(rutas.estado("vigilante.json"), {"sueltos": [], "ultima": 1.0})
        util.guardar_json(rutas.estado("cuentas.json"), {
            "hf": {"vinculada": True, "usuario": "prueba", "fecha": "2026-11-24"},
            "clave": "secreto-clave-falso-1234567890abcdef",
        })
        self.ruta_catalogo_prueba = self.ruta_catalogo
        self.tmp_estado = self.ruta_catalogo_real
        self.ruta_index = self.dir + "index.json"

    def tearDown(self):
        from gestor_modelos import rutas

        shutil.rmtree(rutas.estado("busqueda/"), ignore_errors=True)

    def test_los_pesos_se_leen_en_gb_de_disco_y_la_memoria_en_gb_de_memoria(self):
        from gestor_modelos import busqueda_semantica as bs
        catalogo = {d["id"]: d["texto"] for d in bs._doc_catalogo()}
        self.assertIn("pesos 93,4 GB", catalogo["modelo-mlx"])
        self.assertIn("pesos 13,4 GB", catalogo["modelo-gguf"])
        self.assertIn("memoria 9,3 GB", bs._doc_recomendaciones()[0]["texto"])
        self.assertIn("pesos 93,4 GB", next(d["texto"] for d in bs._doc_inventario() if d["titulo"].startswith("modelo-mlx")))

    # ── Entrada ────────────────────────────────────────────────────────────
    def test_salida_contrato_exacto(self):
        servidor, url = _servidor()
        try:
            with _url_servidor(url):
                from gestor_modelos import busqueda_semantica

                salida = busqueda_semantica.buscar(
                    {"consulta": "modelo mlx visión", "ambitos": ["catalogo"], "limite": 5}
                )
        finally:
            servidor.shutdown()
            servidor.server_close()

        self.assertEqual(set(salida), CLAVES_SALIDA)
        self.assertEqual(salida["version_contrato"], 1)
        self.assertIsNone(salida["error"])
        self.assertEqual(salida["modo"], "semantico")
        self.assertIsNone(salida["aviso"])
        self.assertTrue(salida["resultados"])
        self.assertTrue(all(set(r) == CLAVES_RESULTADO for r in salida["resultados"]))
        self.assertEqual(salida["resultados"][0]["ambito"], "catalogo")

    def test_entrada_invalida(self):
        from gestor_modelos import busqueda_semantica

        casos = [
            {"ambitos": ["catalogo"], "limite": 5},                       # sin consulta
            {"consulta": "", "ambitos": ["catalogo"], "limite": 5},      # consulta vacía
            {"consulta": "x" * 501, "ambitos": ["catalogo"], "limite": 5},  # consulta larga
            {"consulta": "modelo", "ambitos": [], "limite": 5},            # ambitos vacíos
            {"consulta": "modelo", "ambitos": ["catalogo", "catalogo"], "limite": 5},  # duplicados
            {"consulta": "modelo", "ambitos": ["inventado"], "limite": 5},  # ámbito desconocido
            {"consulta": "modelo", "ambitos": ["catalogo"]},               # sin límite
            {"consulta": "modelo", "ambitos": ["catalogo"], "limite": 0},   # límite bajo
            {"consulta": "modelo", "ambitos": ["catalogo"], "limite": 51},  # límite alto
        ]
        for datos in casos:
            salida = busqueda_semantica.buscar(datos)
            with self.subTest(entrada=str(datos)[:120]):
                self.assertEqual(set(salida), CLAVES_SALIDA)
                self.assertIsNotNone(salida["error"])
                self.assertEqual(salida["error"]["codigo"], "formato")
                self.assertEqual(salida["resultados"], [])

    def test_entrada_demasiado_grande_por_stdin(self):
        from gestor_modelos import app_api

        salida = app_api.despachar(
            ["buscar-semantico", "--json-stdin"],
            stdin=io.StringIO("x" * 20000),
        )
        self.assertIsNotNone(salida["error"])
        self.assertEqual(salida["error"]["codigo"], "formato")

    # ── Comportamiento ─────────────────────────────────────────────────────
    def test_semantico_con_api_simulada_y_indice_0600(self):
        servidor, url = _servidor()
        try:
            with _url_servidor(url):
                from gestor_modelos import busqueda_semantica

                salida = busqueda_semantica.buscar(
                    {"consulta": "modelo mlx", "ambitos": ["catalogo", "recomendaciones", "detectados",
                                                     "descargas", "actividad"], "limite": 10}
                )
        finally:
            servidor.shutdown()
            servidor.server_close()

        self.assertEqual(salida["modo"], "semantico")
        scores = [r["puntuacion"] for r in salida["resultados"]]
        self.assertEqual(scores, sorted(scores, reverse=True))
        self.assertTrue(all(set(r) == CLAVES_RESULTADO for r in salida["resultados"]))
        self.assertGreater(len(salida["resultados"]), 0)
        self.assertTrue(all(len(r["fragmento"]) <= 400 for r in salida["resultados"]))

        from gestor_modelos import rutas
        ruta_indice = rutas.estado("busqueda/index.json")
        self.assertTrue(os.path.exists(ruta_indice))
        self.assertEqual(os.stat(ruta_indice).st_mode & 0o777, 0o600)
        self.assertEqual(os.stat(rutas.estado("busqueda")).st_mode & 0o777, 0o700)
        with open(ruta_indice, encoding="utf-8") as f_idx:
            indices = json.load(f_idx)
        self.assertEqual(indices["version"], 1)
        self.assertTrue(indices["documentos"])
        self.assertTrue(all(len(v["texto"]) <= 2000 for v in indices["documentos"].values()))

    def test_indice_incremental_no_re_embeda_documentos_viejos(self):
        servidor, url = _servidor()
        try:
            with _url_servidor(url):
                from gestor_modelos import busqueda_semantica

                salida = busqueda_semantica.buscar(
                    {"consulta": "modelo mlx", "ambitos": ["catalogo"], "limite": 5}
                )
                self.assertEqual(salida["modo"], "semantico")
                n_primero = len(_ServidorFake.llamadas)
                salida = busqueda_semantica.buscar(
                    {"consulta": "modelo gguf", "ambitos": ["catalogo"], "limite": 5}
                )
                self.assertEqual(salida["modo"], "semantico")
                n_segundo = len(_ServidorFake.llamadas) - n_primero
        finally:
            servidor.shutdown()
            servidor.server_close()

        # El segundo buscar solo pide la consulta nueva (documentos cacheados)
        self.assertEqual(n_segundo, 1)

    def test_fallback_texto_sin_servidor(self):
        with _url_servidor("http://127.0.0.1:9/v1/embeddings"):
            from gestor_modelos import busqueda_semantica

            salida = busqueda_semantica.buscar(
                {"consulta": "mlx visión", "ambitos": ["catalogo"], "limite": 5}
            )

        self.assertEqual(salida["modo"], "texto")
        self.assertIsNotNone(salida["aviso"])
        self.assertTrue(salida["resultados"])
        self.assertTrue(all(r["ambito"] == "catalogo" for r in salida["resultados"]))
        from gestor_modelos import rutas

        self.assertFalse(os.path.exists(rutas.estado("busqueda/index.json")))

    def test_no_indexa_cuentas_ni_credenciales(self):
        servidor, url = _servidor()
        try:
            with _url_servidor(url):
                from gestor_modelos import busqueda_semantica

                salida = busqueda_semantica.buscar(
                    {"consulta": "secreto", "ambitos": ["actividad", "recomendaciones"], "limite": 5}
                )
        finally:
            servidor.shutdown()
            servidor.server_close()

        self.assertEqual(salida["modo"], "semantico")
        with open(os.path.join(self.dir, "index.json"), encoding="utf-8") as f_blob:
            blob = json.dumps(salida, ensure_ascii=False) + json.dumps(json.load(f_blob), ensure_ascii=False)
        self.assertNotIn("secreto-clave-falso", blob)

    def test_no_indexa_rutas_locales_en_fragmentos(self):
        # La ruta de un archivo raíz del sistema nunca sale en resultados ni fragmentos.
        servidor, url = _servidor()
        try:
            with _url_servidor(url):
                from gestor_modelos import busqueda_semantica

                salida = busqueda_semantica.buscar(
                    {"consulta": "prueba", "ambitos": ["descargas", "detectados"], "limite": 5}
                )
        finally:
            servidor.shutdown()
            servidor.server_close()

        for r in salida["resultados"]:
            self.assertNotIn("/tmp/no-se-indexa", r["fragmento"])
            self.assertNotIn("/tmp/no-se-indexa", r["titulo"])

    def test_limite_respeta_max_resultados(self):
        servidor, url = _servidor()
        try:
            with _url_servidor(url):
                from gestor_modelos import busqueda_semantica

                salida = busqueda_semantica.buscar(
                    {"consulta": "modelo", "ambitos": ["catalogo", "recomendaciones", "detectados",
                                                     "descargas", "actividad"], "limite": 2}
                )
        finally:
            servidor.shutdown()
            servidor.server_close()

        self.assertLessEqual(len(salida["resultados"]), 2)

    def test_despacho_despachar_acota_16_kib(self):
        from gestor_modelos import app_api

        salida = app_api.despachar(
            ["buscar-semantico", "--json-stdin"],
            stdin=io.StringIO(json.dumps({"consulta": "modelo", "ambitos": ["catalogo"], "limite": 5})),
        )
        # Sin servidor: la búsqueda cae a texto, pero pasa la comprobación de entrada
        self.assertIsNone(salida["error"])
        self.assertIn(salida["modo"], ("semantico", "texto"))



@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestFacetas(unittest.TestCase):
    """Facetas: parser de consulta natural → filtro estricto → facetas en la salida."""

    def setUp(self):
        _exigir_aislado()
        from gestor_modelos import rutas, util

        self.ruta_catalogo = rutas.CATALOGO
        # El fixture llama3.2-3b lleva un .gguf real: la extensión manda y el filtro por
        # formato GGUF no se apoya en el mapa motor→formato.
        import tempfile
        from pathlib import Path
        self.tmp_pesos = tempfile.mkdtemp(prefix="llama3-fixture-", dir=tempfile.gettempdir())
        pesos = Path(self.tmp_pesos, "llama3.2-3b-q4_k_m.gguf")
        pesos.write_bytes(b"GGUF")
        util.guardar_json(rutas.CATALOGO, {
            "qwen3.5-0.8b": {
                "motor": "omlx",
                "contexto": 262144,
                "vision": True,
                "origen": "override",
                "pesos_gib": 87.0,
            },
            "llama3.2-3b": {
                "motor": "llamacpp",
                "contexto": 131072,
                "vision": False,
                "origen": "override",
                "pesos_gib": 12.5,
                "pesos": str(pesos),
            },
        })
        # Recomendado con datos MoE reales: el documento debe portar moe y activos.
        util.guardar_json(rutas.estado("recomendaciones.json"), {
            "fecha": "2026-11-28 00:00",
            "candidatos": [
                {"repo": "mistralai/Mistral-MoE-7B", "formato": "mlx", "vision": False,
                 "motor": "mlx-serve", "bytes": 9.0 * 2**30, "cuantizacion": "4bit",
                 "contexto": 32768, "memoria_gib": 9.3, "licencia": "apache-2.0",
                 "cabe": True, "moe": True, "parametros_totales": 7e9,
                 "parametros_activos": 2e9, "motivo": "cabe",
                 "evaluaciones": None, "tendencia_hf": {}},
            ],
        })

    def tearDown(self):
        from gestor_modelos import rutas

        shutil.rmtree(self.tmp_pesos, ignore_errors=True)
        shutil.rmtree(rutas.estado("busqueda/"), ignore_errors=True)
        try:
            os.unlink(rutas.estado("recomendaciones.json"))
        except OSError:
            pass

    def _buscar(self, datos):
        from gestor_modelos import busqueda_semantica

        servidor, url = _servidor()
        try:
            with _url_servidor(url):
                salida = busqueda_semantica.buscar(datos)
        finally:
            servidor.shutdown()
            servidor.server_close()
        return salida

    def test_parser_filtra_catalogo_por_formato_y_fabricante(self):
        salida = self._buscar({"consulta": "modelo Qwen en MLX", "ambitos": ["catalogo"], "limite": 5})
        self.assertEqual(salida["modo"], "semantico")
        self.assertEqual(salida["error"], None)
        self.assertEqual(salida["resultados"] and [r["id"] for r in salida["resultados"]],
                         ["qwen3.5-0.8b"])
        self.assertTrue(any("Qwen" in e or "qwen" in e.lower() for e in salida["facetas"]))
        self.assertTrue(any("MLX" in e for e in salida["facetas"]))
        for r in salida["resultados"]:
            self.assertEqual(r["facetas"].get("formato"), "mlx")
            self.assertEqual(r["facetas"].get("fabricante"), "qwen")

    def test_consulta_de_solo_fabricante_en_modo_texto_no_descarta_doc_valido(self):
        # Una consulta de solo facetas en modo texto no puede descartar al dueño del fabricante.
        from gestor_modelos import busqueda_semantica
        with _url_servidor("http://127.0.0.1:9/v1/embeddings"):
            salida = busqueda_semantica.buscar(
                {"consulta": "Qwen", "ambitos": ["catalogo"], "limite": 5}
            )
        self.assertEqual(salida["modo"], "texto")
        ids = [r["id"] for r in salida["resultados"]]
        self.assertIn("qwen3.5-0.8b", ids)

    def test_filtro_estricto_sin_dato_excluye_por_completo(self):
        salida = self._buscar({"consulta": "Qwen en GGUF", "ambitos": ["catalogo"], "limite": 5})
        # Qwen exige fabricante qwen; ningún doc gguf es Qwen → cero resultados
        self.assertEqual(salida["resultados"], [])
        self.assertIn("Ningún documento cumple las facetas", salida["aviso"])
        self.assertTrue(salida["facetas"])

    def test_filtros_explicitos_sobreponen_al_parser(self):
        salida = self._buscar({
            "consulta": "modelo",
            "ambitos": ["catalogo"],
            "limite": 5,
            "filtros": {"formato": "gguf"},
        })
        self.assertEqual([r["id"] for r in salida["resultados"]], ["llama3.2-3b"])
        self.assertEqual(salida["facetas"], ["formato GGUF"])

    def test_consulta_que_filtra_todo_persiste_index(self):
        # Una consulta que filtra todo no puede perder los vectores recién embebidos (la
        # persistencia ocurre antes del return temprano). Con texto libre («modelo») los
        # documentos se embeben y el índice debe quedar persistido.
        from gestor_modelos import busqueda_semantica, rutas
        servidor, url = _servidor()
        try:
            with _url_servidor(url):
                salida = busqueda_semantica.buscar(
                    {"consulta": "modelo denso", "ambitos": ["catalogo"], "limite": 5}
                )
        finally:
            servidor.shutdown()
            servidor.server_close()
        self.assertEqual(salida["resultados"], [])
        self.assertTrue(os.path.exists(rutas.estado("busqueda/index.json")))

    def test_moe_facetas_excluyen_doc_sin_moe(self):
        # El catálogo de pruebas no tiene datos MoE — cero resultados. El recomendado real (con
        # moe/parámetros) SÍ lo pasa — ver test_moe_recomendado_pasa_filtro_moe.
        salida = self._buscar({"consulta": "MoE", "ambitos": ["catalogo"], "limite": 5})
        self.assertEqual(salida["resultados"], [])
        self.assertIn("Ningún documento cumple las facetas", salida["aviso"])
        salida_rec = self._buscar({"consulta": "MoE", "ambitos": ["recomendaciones"], "limite": 5})
        self.assertEqual([r["id"] for r in salida_rec["resultados"]], ["mistralai/Mistral-MoE-7B"])

    def test_moe_recomendado_pasa_filtro_moe(self):
        # El recomendado lleva moe/parámetros activos — el filtro MoE lo conserva.
        salida = self._buscar({"consulta": "MoE", "ambitos": ["recomendaciones"], "limite": 5})
        ids = [r["id"] for r in salida["resultados"]]
        self.assertEqual(ids, ["mistralai/Mistral-MoE-7B"])
        facetas = salida["resultados"][0]["facetas"]
        self.assertTrue(facetas.get("moe"))
        self.assertEqual(facetas.get("parametros_totales"), 7e9)
        self.assertEqual(facetas.get("parametros_activos"), 2e9)
        self.assertEqual(facetas.get("cabe"), True)
        self.assertEqual(facetas.get("cabe_fuente"), "medido")

    def test_filtro_fuera_de_dominio_es_error_explicito(self):
        # motor/modalidad/formato fuera del dominio → error explícito, nunca silencio.
        for filtros in ({"motor": "hf"}, {"modalidad": "xyz"}, {"formato": "xyz"},
                        {"fabricante": "no-existe"}, {"cuantizacion": "nope"}):
            salida = self._buscar({"consulta": "modelo", "ambitos": ["catalogo"],
                                   "limite": 5, "filtros": filtros})
            self.assertIsNotNone(salida.get("error"), filtros)

    def test_filtros_fuera_de_dominio_para_inventario(self):
        # El mismo error explícito vale para el resto de ámbitos.
        salida = self._buscar({"consulta": "modelo", "ambitos": ["inventario"],
                               "limite": 5, "filtros": {"formato": "xyz"}})
        self.assertIsNotNone(salida.get("error"))

    def test_fabricante_llama_filtra_al_otro_fabricante(self):
        salida = self._buscar({"consulta": "llama", "ambitos": ["catalogo"], "limite": 5})
        self.assertEqual([r["id"] for r in salida["resultados"]], ["llama3.2-3b"])
        self.assertTrue(any("Meta" in e or "meta" in e.lower() for e in salida["facetas"]))
        self.assertEqual(salida["resultados"][0]["facetas"].get("fabricante"), "meta")

    def test_video_es_modalidad_y_avisa_dominios_no_reconocidos(self):
        # «Vídeo» se reconoce como modalidad.
        salida = self._buscar({"consulta": "modelos de vídeo", "ambitos": ["catalogo"], "limite": 5})
        self.assertTrue(any("modalidad video" in e for e in salida["facetas"]))
        self.assertTrue(salida["resultados"] == [] or all(
            r["facetas"].get("modalidad") == "video" for r in salida["resultados"]))

        # Término de dominio no reconocido avisa explícitamente, no se ignora.
        salida = self._buscar({"consulta": "modelos de hf", "ambitos": ["catalogo"], "limite": 5})
        self.assertIn("no reconocido: hf", salida["avisos"])
        # La consulta sin faceta aditiva sigue devolviendo resultados.
        self.assertTrue(salida["resultados"])


class _RedirHandler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def do_POST(self):
        self.rfile.read(int(self.headers.get("Content-Length") or 0))
        self.server.hits += 1
        self.send_response(302)
        self.send_header("Location", f"http://127.0.0.1:{self.server.server_address[1]}/v1/embeddings")
        self.send_header("Content-Length", "0")
        self.end_headers()

    def do_GET(self):
        # Si el cliente sigue la redirección veríamos un GET: el test lo prohíbe.
        self.server.gets += 1
        self.send_response(200)
        self.send_header("Content-Length", "2")
        self.end_headers()
        self.wfile.write(b"{}")


class _RedirServidor(http.server.ThreadingHTTPServer):
    def __init__(self, addr):
        super().__init__(addr, _RedirHandler)
        self.hits = 0
        self.gets = 0


def _redir_servidor():
    servidor = _RedirServidor(("127.0.0.1", 0))
    t = threading.Thread(target=servidor.serve_forever, daemon=True)
    t.start()
    return servidor, f"http://127.0.0.1:{servidor.server_address[1]}"


def _medidas_prueba():
    return [
        {"fecha": "2026-11-24 08:00:00", "modelo": "modelo-mlx", "motor": "omlx",
         "estado": "ok", "tipo": "benchmark", "tok_s_mediana": 95.0,
         "calidad": "3/3 listas correctas"},
        {"fecha": "2026-11-24 08:00:01", "modelo": "modelo-mlx", "motor": "omlx",
         "estado": "ok", "tipo": "prefill",
         "resumen": {"131072": {"prefill_frio_tok_s": 1200.0},
                       "262144": {"prefill_frio_tok_s": 900.0}}},
        {"fecha": "2026-11-24 08:00:02", "modelo": "modelo-gguf", "motor": "llamacpp",
         "estado": "ok", "tipo": "benchmark", "tok_s_mediana": 42.5,
         "calidad": "1/1 listas correctas"},
    ]


def _catalogo_prueba():
    return {
        "modelo-mlx": {
            "motor": "omlx",
            "motor_elegido": "omlx",
            "motores": {"omlx": {}, "llamacpp": {}},
            "contexto": 262144,
            "vision": True,
            "origen": "override",
            "pesos_gib": 87.0,
            "formato": "mlx",
            "notas": "Notas de prueba con token aaaa1111bbbb2222cccc3333dddd88",
            "entorno": "entorno-secreto-valor",
            "tok_s_medido": 90.0,
        },
        "modelo-gguf": {
            "motor": "llamacpp",
            "motor_elegido": "llamacpp",
            "motores": {"llamacpp": {}},
            "contexto": 131072,
            "vision": False,
            "origen": "override",
            "pesos_gib": 12.5,
            "formato": "gguf",
            "notas": "Modelo GGUF de prueba",
        },
    }


def _escribir_catalogo_minimo():
    from gestor_modelos import rutas, util

    util.guardar_json(rutas.CATALOGO, {
        "modelo-prueba": {
            "motor": "omlx",
            "motor_elegido": "omlx",
            "motores": {"omlx": {}},
            "contexto": 131072,
            "vision": False,
            "origen": "override",
            "pesos_gib": 1.0,
            "formato": "mlx",
        },
    })


def _escribir_estado_prueba(self):
    from gestor_modelos import rutas, util

    util.guardar_json(rutas.CATALOGO, _catalogo_prueba())
    util.guardar_json(rutas.estado("versiones.json"), {
        "omlx": "0.8.3", "llamacpp": "b12670", "splash": "1.7.2",
    })
    os.makedirs(rutas.estado("."), exist_ok=True)
    with open(rutas.estado("medidas.jsonl"), "w", encoding="utf-8") as f:
        for entrada in _medidas_prueba():
            f.write(json.dumps(entrada, ensure_ascii=False) + "\n")


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestInventario(unittest.TestCase):
    def setUp(self):
        _exigir_aislado()

    def tearDown(self):
        from gestor_modelos import rutas

        shutil.rmtree(rutas.estado("busqueda/"), ignore_errors=True)
        for nombre in ("medidas.jsonl", "versiones.json"):
            try:
                os.unlink(rutas.estado(nombre))
            except OSError:
                pass

    def test_inventario_documentos_por_modelo_y_motor(self):
        from gestor_modelos import rutas

        _escribir_estado_prueba(self)

        from gestor_modelos import busqueda_semantica

        docs = busqueda_semantica._documentos(["inventario"])
        self.assertTrue(docs)
        por_id = {d["id"]: d for d in docs}

        modelo_mlx = por_id.get("modelo-mlx")
        modelo_gguf = por_id.get("modelo-gguf")
        motor_omlx = por_id.get("motor-omlx") or por_id.get("omlx")
        motor_splash = por_id.get("motor-splash") or por_id.get("splash")
        motor_atomic = por_id.get("motor-atomic") or por_id.get("atomic")
        self.assertIsNotNone(modelo_mlx, sorted(por_id))
        self.assertIsNotNone(modelo_gguf, sorted(por_id))
        self.assertIsNotNone(motor_omlx, sorted(por_id))
        self.assertIsNotNone(motor_splash, sorted(por_id))
        self.assertIsNotNone(motor_atomic, sorted(por_id))

        self.assertEqual(modelo_mlx["ambito"], "inventario")
        self.assertIn("omlx", modelo_mlx["texto"])
        self.assertIn("262144", modelo_mlx["texto"])
        self.assertIn("motores", modelo_mlx["texto"])
        self.assertIn("llamacpp", modelo_mlx["texto"])
        self.assertIn("visión sí", modelo_mlx["texto"])
        self.assertIn("pesos 93,4 GB", modelo_mlx["texto"])
        self.assertIn("mlx", modelo_mlx["texto"])
        self.assertIn("95.0", modelo_mlx["texto"])
        self.assertIn("prefill", modelo_mlx["texto"])
        self.assertIn("nota", modelo_mlx["texto"].lower())
        self.assertNotIn("entorno-secreto-valor", modelo_mlx["texto"])
        self.assertNotIn("aaaa1111bbbb2222cccc3333dddd88", modelo_mlx["texto"])
        self.assertNotIn("entorno", modelo_mlx["texto"])
        self.assertNotIn("/tmp/no-se-indexa", modelo_mlx["texto"])
        self.assertNotIn("secreto-clave-falso", modelo_mlx["texto"])

        self.assertIn("pesos 13,4 GB", modelo_gguf["texto"])
        self.assertIn("gguf", modelo_gguf["texto"])
        self.assertIn("42.5", modelo_gguf["texto"])

        self.assertEqual(motor_omlx["ambito"], "inventario")
        self.assertIn("0.8.3", motor_omlx["texto"])
        self.assertIn("actualizador", motor_omlx["texto"])
        self.assertIn("no", motor_omlx["texto"])
        self.assertIn("experimental", motor_atomic["texto"])
        self.assertIn("sí", motor_atomic["texto"])
        self.assertIn("bloqueo: no", motor_splash["texto"])
        self.assertIn("1.7.2", motor_splash["texto"])

        self.assertEqual(modelo_mlx["procedencia"], rutas.CATALOGO)
        self.assertTrue(motor_omlx["procedencia"].endswith("motores.json"))

        servidor, url = _servidor()
        try:
            with _url_servidor(url):
                salida = busqueda_semantica.buscar(
                    {"consulta": "inventario", "ambitos": ["inventario"], "limite": 50}
                )
        finally:
            servidor.shutdown()
            servidor.server_close()

        self.assertEqual(salida["modo"], "semantico")
        self.assertEqual(salida["error"], None)
        self.assertTrue(salida["resultados"])
        self.assertTrue(all(r["ambito"] == "inventario" for r in salida["resultados"]))
        self.assertEqual(len(salida["resultados"]), 2 + _n_motores())
        scores = [r["puntuacion"] for r in salida["resultados"]]
        self.assertEqual(scores, sorted(scores, reverse=True))
        self.assertTrue(all(len(r["fragmento"]) <= 400 for r in salida["resultados"]))
        por_id_resultados = {r["id"]: r for r in salida["resultados"]}
        self.assertIn("modelo-mlx", por_id_resultados)

    def test_inventario_motor_bloqueado(self):
        from gestor_modelos import rutas, util

        util.guardar_json(rutas.CATALOGO, {
            "modelo-bloqueado": {
                "motor": "splash",
                "motor_elegido": "splash",
                "motores": {"omlx": {}, "splash": {}},
                "contexto": 262144,
                "vision": True,
                "origen": "override",
                "pesos_gib": 4.0,
                "formato": "gguf",
                "notas": "Modelo con motor bloqueado",
            },
        })
        util.guardar_json(rutas.estado("versiones.json"), {"splash": "1.7.2"})

        from gestor_modelos import busqueda_semantica

        docs = busqueda_semantica._documentos(["inventario"])
        por_id = {d["id"]: d for d in docs}
        modelo = por_id.get("modelo-bloqueado")
        self.assertIsNotNone(modelo, sorted(por_id))
        self.assertIn("splash", modelo["texto"])
        self.assertIn("bloqueado", modelo["texto"])
        motor = por_id.get("motor-splash") or por_id.get("splash")
        self.assertIsNotNone(motor, sorted(por_id))
        self.assertIn("bloqueo", motor["texto"].lower())
        self.assertNotIn("entorno", modelo["texto"].lower())

    def test_maximo_por_ambito_inventario(self):
        from gestor_modelos import rutas, util

        cat = {}
        for i in range(105):
            cat[f"modelo-{i:03d}"] = {
                "motor": "omlx",
                "motor_elegido": "omlx",
                "motores": {"omlx": {}},
                "contexto": 131072,
                "vision": False,
                "origen": "override",
                "pesos_gib": 1.0,
            }
        util.guardar_json(rutas.CATALOGO, cat)

        from gestor_modelos import busqueda_semantica

        docs_catalogo = busqueda_semantica._documentos(["catalogo"])
        self.assertEqual(len(docs_catalogo), 100)
        docs_inventario = busqueda_semantica._documentos(["inventario"])
        self.assertEqual(len(docs_inventario), 105 + _n_motores())
        docs_catalogo_e_inventario = busqueda_semantica._documentos(["catalogo", "inventario"])
        self.assertEqual(len(docs_catalogo_e_inventario), 100 + 105 + _n_motores())

    def test_no_sigue_redirecciones(self):
        from gestor_modelos import busqueda_semantica

        _escribir_catalogo_minimo()
        servidor, url = _redir_servidor()
        try:
            with _url_servidor(url):
                salida = busqueda_semantica.buscar(
                    {"consulta": "modelo mlx", "ambitos": ["catalogo"], "limite": 5}
                )
        finally:
            servidor.shutdown()
            servidor.server_close()
        self.assertEqual(salida["modo"], "texto")
        self.assertEqual(servidor.hits, 1)
        self.assertEqual(servidor.gets, 0)

    def test_ignora_proxy_de_entorno(self):
        from gestor_modelos import busqueda_semantica

        _escribir_catalogo_minimo()
        servidor, url = _servidor()
        anteriores = {k: os.environ.get(k) for k in ("http_proxy", "HTTP_PROXY", "https_proxy", "HTTPS_PROXY")}
        try:
            os.environ["http_proxy"] = "http://127.0.0.1:9/dead"
            os.environ["HTTP_PROXY"] = "http://127.0.0.1:9/dead"
            os.environ["https_proxy"] = "http://127.0.0.1:9/dead"
            os.environ["HTTPS_PROXY"] = "http://127.0.0.1:9/dead"
            with _url_servidor(url):
                salida = busqueda_semantica.buscar(
                    {"consulta": "modelo mlx", "ambitos": ["catalogo"], "limite": 5}
                )
        finally:
            for k, v in anteriores.items():
                if v is None:
                    os.environ.pop(k, None)
                else:
                    os.environ[k] = v
            servidor.shutdown()
            servidor.server_close()
        self.assertEqual(salida["modo"], "semantico")
        self.assertEqual(salida["error"], None)
        self.assertGreater(len(_ServidorFake.llamadas), 0)

@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestCableadoCli(unittest.TestCase):
    def setUp(self):
        _exigir_aislado()

    def test_verbo_en_tupla_del_bloque_unico(self):
        import ast

        with open(CONTROL, encoding="utf-8") as f:
            arbol = ast.parse(f.read())
        main = next(n for n in arbol.body if isinstance(n, ast.FunctionDef) and n.name == "main")
        with open(CONTROL, encoding="utf-8") as f_ctrl:
            texto_main = ast.get_source_segment(f_ctrl.read(), main)
        self.assertIn("buscar-semantico", texto_main)

    def test_buscar_semantico_llega_a_app_api(self):
        import importlib.machinery
        import importlib.util

        cargador = importlib.machinery.SourceFileLoader("modelos_control_prueba", CONTROL)
        spec = importlib.util.spec_from_loader(cargador.name, cargador)
        cli = importlib.util.module_from_spec(spec)
        cargador.exec_module(cli)
        from gestor_modelos import app_api

        marcador = {"version_contrato": 1, "modo": "texto", "aviso": "x", "resultados": [], "error": None}
        with contextlib.ExitStack() as pila:
            desp = pila.enter_context(
                mock.patch.object(app_api, "despachar", return_value=marcador)
            )
            pila.enter_context(mock.patch.object(sys, "argv", [CONTROL, "buscar-semantico", "--json-stdin"]))
            pila.enter_context(mock.patch.object(sys, "stdin", io.StringIO("{}")))
            salida = io.StringIO()
            pila.enter_context(mock.patch.object(sys, "stdout", salida))
            codigo = cli.main()
        self.assertEqual(codigo, 0, salida.getvalue())
        self.assertEqual(json.loads(salida.getvalue()), marcador)
        desp.assert_called_once()


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestConversacionesG3(unittest.TestCase):
    """`busqueda_semantica` lee el historial local y guarda vectores junto a cada
    conversación."""

    def setUp(self):
        _exigir_aislado()
        from gestor_modelos import rutas

        self.store = tempfile.mkdtemp(prefix="g3-conversaciones-", dir=rutas.NVME_PRUEBAS)
        os.chmod(self.store, 0o700)

    def tearDown(self):
        shutil.rmtree(self.store, ignore_errors=True)

    def escribir(self, ident, texto="Quiero reparar una bicicleta vieja", *, interno=None):
        mensajes = [{"id": "m-1", "rol": "usuario", "texto": texto, "interno": False,
                     "imagenes": [{"ruta": "/home/privado/imagen.png", "bookmark": "secreto"}]}]
        if interno:
            mensajes.append({"id": "m-interno", "rol": "modelo", "texto": interno, "interno": True})
        datos = {"version": 1, "conversacion": {"id": ident, "titulo": "Taller de bicicleta",
                  "actualizada": time.time(), "modelo": "org/modelo-local", "mensajes": mensajes}}
        with open(os.path.join(self.store, ident + ".json"), "w", encoding="utf-8") as f:
            json.dump(datos, f)

    def buscar(self, consulta="bicicleta"):
        from gestor_modelos import busqueda_semantica

        return busqueda_semantica.buscar({"consulta": consulta, "ambitos": ["conversaciones"],
                                          "limite": 5, "directorio_conversaciones": self.store})

    def test_busca_contenido_con_api_simulada_y_crea_indice_privado(self):
        from gestor_modelos import busqueda_semantica

        ident = str(uuid.uuid4())
        self.escribir(ident, interno="clave interna confidencial")
        servidor, url = _servidor()
        try:
            with _url_servidor(url):
                resultado = self.buscar()
            self.assertEqual(resultado["modo"], "semantico")
            self.assertEqual(resultado["resultados"][0]["id"], ident)
            self.assertEqual(resultado["resultados"][0]["procedencia"], "Historial local")
            self.assertEqual(_ServidorFake.llamadas, [1, 1])
            indice = os.path.join(self.store, busqueda_semantica._archivo_indice_conversacion(ident))
            self.assertTrue(os.path.isfile(indice))
            self.assertEqual(os.stat(indice).st_mode & 0o777, 0o600)
            self.assertEqual(os.stat(self.store).st_mode & 0o777, 0o700)
            with open(indice, encoding="utf-8") as archivo:
                contenido = archivo.read()
            self.assertNotIn("clave interna confidencial", contenido)
            self.assertNotIn("/home/privado", contenido)
            self.assertNotIn("bookmark", contenido)
        finally:
            servidor.shutdown()
            servidor.server_close()

    def test_consulta_que_parece_faceta_se_busca_semanticamente_en_conversaciones(self):
        ident = str(uuid.uuid4())
        self.escribir(ident, "Hablemos de cuidar plantas de interior")
        servidor, url = _servidor()
        try:
            with _url_servidor(url):
                resultado = self.buscar("Qwen")
            self.assertEqual(resultado["modo"], "semantico")
            self.assertEqual(resultado["resultados"][0]["id"], ident)
            self.assertEqual(resultado["facetas_filtros"], {})
            self.assertEqual(_ServidorFake.llamadas, [1, 1])
        finally:
            servidor.shutdown()
            servidor.server_close()

    def test_reutiliza_hash_y_solo_incrusta_mensaje_modificado(self):
        ident = str(uuid.uuid4())
        self.escribir(ident)
        servidor, url = _servidor()
        try:
            with _url_servidor(url):
                self.assertEqual(self.buscar()["modo"], "semantico")
                _ServidorFake.llamadas = []
                self.assertEqual(self.buscar()["modo"], "semantico")
                self.assertEqual(_ServidorFake.llamadas, [1], "la segunda consulta solo embebe la pregunta")
                self.escribir(ident, "Quiero reparar un velero de madera")
                _ServidorFake.llamadas = []
                self.assertEqual(self.buscar("velero")["modo"], "semantico")
                self.assertEqual(_ServidorFake.llamadas, [1, 1], "el mensaje nuevo se embebe una sola vez")
            from gestor_modelos import busqueda_semantica
            indice = os.path.join(self.store, busqueda_semantica._archivo_indice_conversacion(ident))
            with open(indice, encoding="utf-8") as archivo:
                contenido = archivo.read()
            self.assertIn("velero de madera", contenido)
            self.assertNotIn("bicicleta vieja", contenido)
        finally:
            servidor.shutdown()
            servidor.server_close()

    def test_borrar_durante_busqueda_no_deja_un_indice_huerfano(self):
        from gestor_modelos import busqueda_semantica

        ident = str(uuid.uuid4())
        self.escribir(ident)
        origen = os.path.join(self.store, ident + ".json")
        indice = os.path.join(self.store, busqueda_semantica._archivo_indice_conversacion(ident))
        servidor, url = _servidor()
        embebiendo = threading.Event()
        reanudar = threading.Event()
        resultado = []
        error = []
        embebidos_original = busqueda_semantica._embeddings

        def embebidos_pausados(*args, **kwargs):
            embebiendo.set()
            if not reanudar.wait(timeout=5):
                raise TimeoutError("la prueba no reanudó la incrustación")
            return embebidos_original(*args, **kwargs)

        def buscar_en_hilo():
            try:
                resultado.append(self.buscar())
            except Exception as exc:  # la excepción se devuelve al hilo de la prueba
                error.append(exc)

        hilo = threading.Thread(target=buscar_en_hilo)
        try:
            with _url_servidor(url), mock.patch.object(busqueda_semantica, "_embeddings", embebidos_pausados):
                hilo.start()
                self.assertTrue(embebiendo.wait(timeout=5), "la búsqueda debe alcanzar la incrustación del historial")
                with busqueda_semantica._bloquear_indice_conversacion(indice):
                    os.unlink(origen)
                    if os.path.exists(indice):
                        os.unlink(indice)
                reanudar.set()
                hilo.join(timeout=10)
            self.assertFalse(hilo.is_alive(), "la búsqueda debe terminar")
            self.assertEqual(error, [])
            self.assertEqual(resultado[0]["resultados"], [], "la conversación borrada no puede resucitar en resultados")
            self.assertFalse(os.path.exists(indice), "no se recrea el índice después de borrar su conversación")
        finally:
            reanudar.set()
            hilo.join(timeout=10)
            servidor.shutdown()
            servidor.server_close()

    def test_carrera_real_borrar_durante_busqueda_semantica_no_resucita_ni_deja_indice(self):
        from gestor_modelos import busqueda_semantica

        borrada = str(uuid.uuid4())
        vigente = str(uuid.uuid4())
        self.escribir(borrada, "Ajuste de frenos de una bicicleta de carretera")
        self.escribir(vigente, "Mantenimiento de cadena de bicicleta urbana")
        origen_borrada = os.path.join(self.store, borrada + ".json")
        indice_borrada = os.path.join(self.store, busqueda_semantica._archivo_indice_conversacion(borrada))
        indice_vigente = os.path.join(self.store, busqueda_semantica._archivo_indice_conversacion(vigente))

        en_servidor = threading.Event()
        continuar_servidor = threading.Event()

        class _HandlerPausado(_Handler):
            def do_POST(self_h):
                if self_h.path != "/v1/embeddings":
                    self_h.send_error(404)
                    return
                cuerpo = json.loads(self_h.rfile.read(int(self_h.headers.get("Content-Length") or 0)))
                if cuerpo.get("task") == "document" and not en_servidor.is_set():
                    en_servidor.set()
                    continuar_servidor.wait(timeout=5)
                entradas = cuerpo["input"]
                datos = [{"embedding": _vector(t), "index": i} for i, t in enumerate(entradas)]
                cuerpo_resp = json.dumps({"data": datos}).encode()
                self_h.send_response(200)
                self_h.send_header("Content-Type", "application/json")
                self_h.send_header("Content-Length", str(len(cuerpo_resp)))
                self_h.end_headers()
                self_h.wfile.write(cuerpo_resp)

        servidor = http.server.ThreadingHTTPServer(("127.0.0.1", 0), _HandlerPausado)
        hilo_srv = threading.Thread(target=servidor.serve_forever, daemon=True)
        hilo_srv.start()
        url = f"http://127.0.0.1:{servidor.server_address[1]}"

        resultado = []
        error = []

        def buscar_en_hilo():
            try:
                resultado.append(self.buscar("bicicleta"))
            except Exception as exc:
                error.append(exc)

        hilo = threading.Thread(target=buscar_en_hilo)
        try:
            with _url_servidor(url):
                hilo.start()
                self.assertTrue(en_servidor.wait(timeout=5), "la búsqueda debe llegar al servidor falso")
                with busqueda_semantica._bloquear_indice_conversacion(indice_borrada):
                    os.unlink(origen_borrada)
                    if os.path.exists(indice_borrada):
                        os.unlink(indice_borrada)
                continuar_servidor.set()
                hilo.join(timeout=10)
            self.assertFalse(hilo.is_alive())
            self.assertEqual(error, [])
            self.assertEqual(resultado[0]["modo"], "semantico")
            ids = [r["id"] for r in resultado[0]["resultados"]]
            self.assertNotIn(borrada, ids, "la conversación borrada no puede aparecer en los resultados")
            self.assertIn(vigente, ids, "la conversación vigente debe seguir apareciendo")
            self.assertFalse(os.path.exists(indice_borrada), "no debe quedar índice huérfano de la borrada")
            self.assertTrue(os.path.exists(indice_vigente), "la vigente sí conserva su índice")
        finally:
            continuar_servidor.set()
            hilo.join(timeout=10)
            servidor.shutdown()
            servidor.server_close()

    def test_carrera_borrar_conversacion_indexada_y_en_modo_texto_no_resucita(self):
        from gestor_modelos import busqueda_semantica

        borrada = str(uuid.uuid4())
        vigente = str(uuid.uuid4())
        self.escribir(borrada, "Reparar ruedas de bicicleta antigua")
        self.escribir(vigente, "Ajustar cambio de bicicleta moderna")
        origen_borrada = os.path.join(self.store, borrada + ".json")
        indice_borrada = os.path.join(self.store, busqueda_semantica._archivo_indice_conversacion(borrada))

        # Primero indexamos ambas conversaciones con servidor normal.
        servidor_inicial, url_inicial = _servidor()
        try:
            with _url_servidor(url_inicial):
                inicial = self.buscar("bicicleta")
                self.assertEqual(inicial["modo"], "semantico")
                self.assertTrue(os.path.exists(indice_borrada))
        finally:
            servidor_inicial.shutdown()
            servidor_inicial.server_close()

        # Ahora el servidor falso pausa en la consulta y devuelve 500 (degradación a texto)
        # mientras otro hilo borra la conversación ya indexada.
        en_consulta = threading.Event()
        continuar_consulta = threading.Event()

        class _HandlerFallaTexto(_Handler):
            def do_POST(self_h):
                _ = self_h.rfile.read(int(self_h.headers.get("Content-Length") or 0))
                if not en_consulta.is_set():
                    en_consulta.set()
                    continuar_consulta.wait(timeout=5)
                self_h.send_error(500)

        servidor = http.server.ThreadingHTTPServer(("127.0.0.1", 0), _HandlerFallaTexto)
        threading.Thread(target=servidor.serve_forever, daemon=True).start()
        url = f"http://127.0.0.1:{servidor.server_address[1]}"

        resultado = []
        error = []

        def buscar_en_hilo():
            try:
                resultado.append(self.buscar("bicicleta"))
            except Exception as exc:
                error.append(exc)

        hilo = threading.Thread(target=buscar_en_hilo)
        try:
            with _url_servidor(url):
                hilo.start()
                self.assertTrue(en_consulta.wait(timeout=5))
                with busqueda_semantica._bloquear_indice_conversacion(indice_borrada):
                    os.unlink(origen_borrada)
                    if os.path.exists(indice_borrada):
                        os.unlink(indice_borrada)
                continuar_consulta.set()
                hilo.join(timeout=10)
            self.assertFalse(hilo.is_alive())
            self.assertEqual(error, [])
            self.assertEqual(resultado[0]["modo"], "texto")
            ids = [r["id"] for r in resultado[0]["resultados"]]
            self.assertNotIn(borrada, ids, "en modo texto la conversación borrada tampoco puede resucitar")
            self.assertIn(vigente, ids)
            self.assertFalse(os.path.exists(indice_borrada))
        finally:
            continuar_consulta.set()
            hilo.join(timeout=10)
            servidor.shutdown()
            servidor.server_close()

    def test_bloqueo_indice_conversacion_serializa_hilos_del_mismo_proceso(self):
        from gestor_modelos import busqueda_semantica

        ident = str(uuid.uuid4())
        indice = os.path.join(self.store, busqueda_semantica._archivo_indice_conversacion(ident))
        dentro = 0
        max_dentro = 0
        estado_lock = threading.Lock()
        primero_dentro = threading.Event()
        errores = []

        def trabajador(esperar_primero):
            nonlocal dentro, max_dentro
            try:
                if esperar_primero:
                    primero_dentro.wait(timeout=5)
                with busqueda_semantica._bloquear_indice_conversacion(indice):
                    with estado_lock:
                        dentro += 1
                        max_dentro = max(max_dentro, dentro)
                    if not esperar_primero:
                        primero_dentro.set()
                    time.sleep(0.15)
                    with estado_lock:
                        dentro -= 1
            except Exception as exc:
                errores.append(exc)

        h1 = threading.Thread(target=trabajador, args=(False,))
        h2 = threading.Thread(target=trabajador, args=(True,))
        h1.start()
        h2.start()
        h1.join(timeout=10)
        h2.join(timeout=10)
        self.assertEqual(errores, [])
        self.assertEqual(max_dentro, 1, "dos hilos del mismo proceso no pueden entrar a la vez en el bloqueo")

    def test_fallo_de_api_y_host_distinto_de_127_0_0_1_degradan_a_texto(self):
        ident = str(uuid.uuid4())
        self.escribir(ident)
        servidor, url = _servidor()
        servidor.shutdown()
        servidor.server_close()
        with _url_servidor(url):
            resultado = self.buscar()
        self.assertEqual(resultado["modo"], "texto")
        self.assertEqual(resultado["resultados"][0]["id"], ident)
        self.assertIsNotNone(resultado["aviso"])

        servidor, url = _servidor()
        try:
            with _url_servidor(url.replace("127.0.0.1", "localhost")):
                resultado = self.buscar()
            self.assertEqual(resultado["modo"], "texto")
            self.assertEqual(_ServidorFake.llamadas, [])
        finally:
            servidor.shutdown()
            servidor.server_close()

    def test_directorio_ausente_o_enlazado_no_expone_conversaciones(self):
        from gestor_modelos import busqueda_semantica

        resultado = busqueda_semantica.buscar({"consulta": "bicicleta", "ambitos": ["conversaciones"],
                                               "limite": 5})
        self.assertEqual(resultado["resultados"], [])
        link = self.store + "-enlace"
        os.symlink(self.store, link)
        try:
            resultado = busqueda_semantica.buscar({"consulta": "bicicleta", "ambitos": ["conversaciones"],
                                                   "limite": 5, "directorio_conversaciones": link})
            self.assertEqual(resultado["resultados"], [])
        finally:
            os.unlink(link)


if __name__ == "__main__":
    unittest.main()
