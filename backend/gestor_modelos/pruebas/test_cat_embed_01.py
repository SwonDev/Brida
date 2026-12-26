"""Recall@10 y nDCG@10 sobre el corpus fijo local de las cuatro modalidades (texto/código,
imagen, audio y vídeo) y recomendación multimodal de embeddings por datos medidos.

Sin red real: el servicio de embeddings es un doble loopback que habla el contrato /embed y /health y
genera vectores desde el contenido (texto por vocabulario de palabras clave sin colisiones; medios por
los bytes reales del archivo generado) — contenido distinto, vector distinto; el doble nunca responde
«ok» sin mirar el estado. Los medios del corpus se generan de forma determinista (PNG sólido, WAV
senoidal, secuencias de fotogramas). Cubre además: validación del corpus, las métricas con valores
conocidos, el contrato `modelo-probar` con las pruebas nuevas, la licencia verificada del adaptador
Mistral y el cableado de la recomendación en `ejecutar`.
"""
from __future__ import annotations

import hashlib
import json
import math
import os
import sys
import tempfile
import threading
import time
import unittest
import wave
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from unittest import mock

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
if LIB not in sys.path:
    sys.path.insert(0, LIB)

from gestor_modelos import adaptador_mistral_embed as mistral_emb  # noqa: E402
from gestor_modelos import medidas, motores, probar_modelo, recomendaciones  # noqa: E402
from gestor_modelos.pruebas import _parches_motores as parches_motores

SHA256_LICENSE_ESPERADA = "56c6305bcec42b766e93e39d38cdce24f61588719afee085d86c0fa741c20a61"

_PARAR = frozenset("""el la de del en un una unos unas y o a que se por para con su sus al los las es está como
the to at of in on and or is are was were it this that from by for with not no""".split())


def _vec_desde_texto(clave: str, vocab: dict, dim: int) -> list[float]:
    """Vector determinista por palabras clave con vocabulario compartido (sin colisiones por hash):
    el mismo texto produce siempre el mismo vector y textos compartidos comparten posición."""
    v = [0.0] * dim
    tokens = [t.strip(".,:;!?()[]{}\"'").lower()
              for t in str(clave).replace("/", " ").replace("_", " ").replace("-", " ").split()]
    for tok in tokens:
        if len(tok) < 2 or tok in _PARAR:
            continue
        pos = vocab.get(tok)
        if pos is None:
            pos = len(vocab)
            vocab[tok] = pos
        if pos < dim:
            v[pos] += 1.0
    if not any(v):
        pos = vocab.get("vacio")
        if pos is None:
            pos = len(vocab)
            vocab["vacio"] = pos
        if pos < dim:
            v[pos] = 1.0
    norma = math.sqrt(sum(x * x for x in v)) or 1.0
    return [x / norma for x in v]


def _vec_desde_bytes(datos: bytes, dim: int) -> list[float]:
    """Vector determinista del contenido de un medio: el doble lee los bytes reales del archivo."""
    digest = hashlib.sha256(datos).digest()
    v = [(digest[i % len(digest)] / 255.0) - 0.5 for i in range(dim)]
    norma = math.sqrt(sum(x * x for x in v)) or 1.0
    return [x / norma for x in v]


def _leer(ruta: str) -> bytes:
    with open(ruta, "rb") as f:
        return f.read()


class _ServidorRecalle:
    """Servidor loopback falso con el contrato /embed y /health del benchmark de embeddings.

    Con `motor_estricto` reproduce el rechazo del adaptador real de Mistral (`embeber`): 400 para el
    audio y para las listas de vídeo, porque ese adaptador solo admite texto, image, video de ruta
    única y frame. `retardo_primera_ms` retrasa solo la primera petición (la fría); `pico_tras_primera`
    solo expone el pico de memoria después de la primera petición; `salud_cruda` fija la respuesta de
    /health tal cual (para el motivo de reposo).
    """

    def __init__(self, dim: int = 1024, pico_bytes: int = 900_000_000, con_salud: bool = True,
                 mala_respuesta: bool = False, motor_estricto: str | None = None,
                 retardo_primera_ms: int = 0, pico_tras_primera: bool = False,
                 salud_cruda: dict | None = None):
        self.dim = dim
        self.pico_bytes = pico_bytes
        self.con_salud = con_salud
        self.mala_respuesta = mala_respuesta
        self.motor_estricto = motor_estricto
        self.retardo_primera_ms = retardo_primera_ms
        self.pico_tras_primera = pico_tras_primera
        self.salud_cruda = salud_cruda
        self.vocab: dict = {}
        self.peticiones: list = []
        self._embed_hecho = False
        self._primera_pendiente = retardo_primera_ms > 0
        self._srv = None
        self._hilo = None
        self.url = ""

    def __enter__(self):
        padre = self

        class H(BaseHTTPRequestHandler):
            def log_message(self, fmt, *a):
                return

            def _enviar(self, cuerpo: dict) -> None:
                datos = json.dumps(cuerpo, ensure_ascii=False).encode()
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(datos)))
                self.end_headers()
                self.wfile.write(datos)

            def _enviar_error(self, codigo: int, mensaje: str) -> None:
                datos = json.dumps({"error": mensaje}, ensure_ascii=False).encode()
                self.send_response(codigo)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(datos)))
                self.end_headers()
                self.wfile.write(datos)

            def do_GET(self):
                if self.path == "/health":
                    if padre.salud_cruda is not None:
                        self._enviar(padre.salud_cruda)
                    elif padre.con_salud:
                        if padre.pico_tras_primera and not padre._embed_hecho:
                            self._enviar({"engine": {"loaded": False, "worker": None}})
                        else:
                            self._enviar({"engine": {"worker": {"motor": {"mlx_pico_bytes": padre.pico_bytes}}}})
                    else:
                        self._enviar({"status": "ok"})
                else:
                    self.send_response(404)
                    self.end_headers()

            def do_POST(self):
                n = int(self.headers.get("Content-Length") or 0)
                try:
                    datos = json.loads(self.rfile.read(n) or b"{}")
                except ValueError:
                    datos = {}
                padre.peticiones.append(datos)
                if padre.retardo_primera_ms and padre._primera_pendiente:
                    padre._primera_pendiente = False
                    time.sleep(padre.retardo_primera_ms / 1000)
                padre._embed_hecho = True
                if padre.motor_estricto == "mlx-vlm-embed":
                    # El adaptador real rechaza el audio y las listas de vídeo (embeber).
                    for e in datos.get("inputs") or []:
                        if isinstance(e, dict) and "audio" in e:
                            self._enviar_error(400, "entrada no admitida (use texto, image, video o frame)")
                            return
                        if isinstance(e, dict) and isinstance(e.get("video"), list):
                            self._enviar_error(400, "la ruta del archivo debe ser absoluta")
                            return
                if padre.mala_respuesta:
                    self._enviar({"embeddings": None})
                    return
                vecs = []
                for e in datos.get("inputs") or []:
                    if isinstance(e, str):
                        vecs.append(_vec_desde_texto(e, padre.vocab, padre.dim))
                    elif isinstance(e, dict) and isinstance(e.get("image"), str):
                        vecs.append(_vec_desde_bytes(_leer(e["image"]), padre.dim))
                    elif isinstance(e, dict) and isinstance(e.get("audio"), str):
                        vecs.append(_vec_desde_bytes(_leer(e["audio"]), padre.dim))
                    elif isinstance(e, dict) and isinstance(e.get("video"), str):
                        vecs.append(_vec_desde_bytes(_leer(e["video"]), padre.dim))
                    elif isinstance(e, dict) and isinstance(e.get("video"), list):
                        blob = b"".join(_leer(p) for p in e["video"] if isinstance(p, str))
                        vecs.append(_vec_desde_bytes(blob, padre.dim))
                    else:
                        vecs.append(_vec_desde_texto("vacio", padre.vocab, padre.dim))
                self._enviar({"embeddings": vecs, "model": datos.get("model")})

        self._srv = ThreadingHTTPServer(("127.0.0.1", 0), H)
        self.url = f"http://127.0.0.1:{self._srv.server_address[1]}"
        self._hilo = threading.Thread(target=self._srv.serve_forever, daemon=True)
        self._hilo.start()
        return self

    def __exit__(self, *a):
        self._srv.shutdown()
        self._srv.server_close()
        self._hilo.join(timeout=5)


def _spec_egemma_falsa(url: str) -> dict:
    return {"egemma": {"servicio": {"url": url},
                       "modelo": {"id": "embeddinggemma-2",
                                  "revision": "f9972ac22e696a105c482202646979e33e4b5a1e",
                                  "cuantizacion": "bf16"},
                       "licencia": "Apache-2.0"}}


def _spec_mistral_falsa(url: str) -> dict:
    return {"mlx-vlm-embed": {"servicio": {"url": url},
                              "modelo": {"id": "mistral-multimodal-embed-1b",
                                         "revision": "625384b8f5ea38fa937235ec1c544a48dfec9566",
                                         "cuantizacion": "bf16"},
                              "licencia": "Apache-2.0"}}


def _fila_recall(modelo: str, motor: str, recall: float, ndcg: float, fixture_version: str = "1",
                 fecha: str = "2026-12-13 10:00:00") -> dict:
    return {"modalidad_benchmark": "recall-ndcg", "modelo": modelo, "motor": motor,
            "fixture_version": fixture_version, "fecha": fecha, "estado": "ok",
            "revision": f"rev-{modelo}", "cuantizacion": "bf16", "memoria_pico_gib": 1.0,
            "colecciones": {m: {"recall10": recall, "ndcg10": ndcg} for m in medidas.BASELINE_EMBEDDINGS}}


class TestMetricasRecall(unittest.TestCase):
    def test_recall_at_k_con_valores_conocidos(self):
        rel = {"a": 2, "b": 1, "c": 0}
        self.assertEqual(probar_modelo.recall_at_k(["c", "a", "d", "b"], rel), 1.0)
        self.assertEqual(probar_modelo.recall_at_k(["a", "d", "e", "f"], rel), 0.5)
        self.assertEqual(probar_modelo.recall_at_k(["d", "e", "f"], rel), 0.0)
        self.assertEqual(probar_modelo.recall_at_k([], rel), 0.0)
        self.assertEqual(probar_modelo.recall_at_k(["a", "b", "c"], {"a": 0, "b": 0}), 0.0)

    def test_recall_at_k_corta_en_k(self):
        # El relevante cae en la posición 11: fuera del top-10.
        ids = [f"i{j}" for j in range(12)]
        ranking = ids[:]
        rel = {"i11": 1}
        self.assertEqual(probar_modelo.recall_at_k(ranking, rel, k=10), 0.0)
        self.assertEqual(probar_modelo.recall_at_k(ranking, rel, k=12), 1.0)

    def test_ndcg_at_k_con_valores_conocidos(self):
        rel = {"a": 3, "b": 2}
        self.assertEqual(probar_modelo.ndcg_at_k(["a", "b"], rel), 1.0)
        # Invertido: 2/log2(2) + 3/log2(3) sobre 3/log2(2) + 2/log2(3) = 0.9134.
        self.assertEqual(probar_modelo.ndcg_at_k(["b", "a"], rel), 0.9134)
        self.assertEqual(probar_modelo.ndcg_at_k(["c", "d"], rel), 0.0)
        self.assertEqual(probar_modelo.ndcg_at_k(["a", "b"], {"a": 0, "b": 0}), 0.0)

    def test_ndcg_penaliza_relevante_fuera_de_k(self):
        ids = [f"i{j}" for j in range(12)]
        rel = {"i11": 3}
        self.assertEqual(probar_modelo.ndcg_at_k(ids, rel, k=10), 0.0)
        # El relevante en la primera posición del top-12 vale 1.0; en la última, no.
        self.assertEqual(probar_modelo.ndcg_at_k(["i11"] + ids[:11], rel, k=12), 1.0)
        self.assertLess(probar_modelo.ndcg_at_k(ids, rel, k=12), 1.0)


class TestCorpusFijo(unittest.TestCase):
    def test_corpus_real_valida_con_sus_recuentos(self):
        resumen = probar_modelo.validar_corpus(probar_modelo.fixture("embeddings-recall-v1"))
        self.assertEqual(resumen, {"texto_codigo": {"items": 20, "consultas": 6},
                                   "imagen": {"items": 14, "consultas": 6},
                                   "audio": {"items": 12, "consultas": 5},
                                   "video": {"items": 12, "consultas": 5}})

    def _corpus_roto(self, mod):
        fx = json.loads(json.dumps(probar_modelo.fixture("embeddings-recall-v1")))
        return fx, fx["colecciones"][mod]

    def test_rechaza_coleccion_faltante(self):
        fx, _ = self._corpus_roto("texto_codigo")
        del fx["colecciones"]["audio"]
        with self.assertRaises(ValueError):
            probar_modelo.validar_corpus(fx)

    def test_rechaza_coleccion_con_pocos_items(self):
        fx, col = self._corpus_roto("imagen")
        col["items"] = col["items"][:5]
        with self.assertRaises(ValueError):
            probar_modelo.validar_corpus(fx)

    def test_rechaza_juicio_apuntando_a_item_inexistente(self):
        fx, col = self._corpus_roto("texto_codigo")
        col["consultas"][0]["relevantes"][0]["id"] = "no-existe"
        with self.assertRaises(ValueError):
            probar_modelo.validar_corpus(fx)

    def test_rechaza_relevancia_fuera_de_rango(self):
        fx, col = self._corpus_roto("texto_codigo")
        col["consultas"][0]["relevantes"][0]["rel"] = 0
        with self.assertRaises(ValueError):
            probar_modelo.validar_corpus(fx)
        col["consultas"][0]["relevantes"][0]["rel"] = 4
        with self.assertRaises(ValueError):
            probar_modelo.validar_corpus(fx)

    def test_rechaza_medios_invalidos(self):
        fx, col = self._corpus_roto("imagen")
        col["items"][0]["rgb"] = [300, 0, 0]
        with self.assertRaises(ValueError):
            probar_modelo.validar_corpus(fx)
        fx, col = self._corpus_roto("video")
        col["items"][0]["fotogramas_rgb"] = [[10, 10, 10]]
        with self.assertRaises(ValueError):
            probar_modelo.validar_corpus(fx)
        fx, col = self._corpus_roto("audio")
        col["items"][0]["frecuencia_hz"] = 5
        with self.assertRaises(ValueError):
            probar_modelo.validar_corpus(fx)

    def test_rechaza_version_distinta(self):
        fx, _ = self._corpus_roto("texto_codigo")
        fx["version"] = 2
        with self.assertRaises(ValueError):
            probar_modelo.validar_corpus(fx)

    def test_medios_generados_son_deterministas_y_validos(self):
        fx = probar_modelo.fixture("embeddings-recall-v1")
        with tempfile.TemporaryDirectory() as td1, tempfile.TemporaryDirectory() as td2:
            m1 = probar_modelo._materializar_corpus(fx, td1)
            m2 = probar_modelo._materializar_corpus(fx, td2)
            self.assertEqual(m1["texto_codigo"][0], m2["texto_codigo"][0])
            png1 = os.path.join(td1, "im-01.png")
            png2 = os.path.join(td2, "im-01.png")
            self.assertEqual(_leer(png1), _leer(png2))
            wav1 = os.path.join(td1, "au-03.wav")
            wav2 = os.path.join(td2, "au-03.wav")
            self.assertEqual(_leer(wav1), _leer(wav2))
            with wave.open(wav1, "rb") as f:
                self.assertEqual(f.getnframes(), 16000)
                self.assertEqual(f.getnchannels(), 1)
            # El vídeo trae sus fotogramas generados.
            self.assertEqual(len(m1["video"][0][0]["video"]), 4)
            for p in m1["video"][0][0]["video"]:
                self.assertTrue(os.path.isfile(p))


class TestBenchmarkRecall(unittest.TestCase):
    def test_mide_las_cuatro_colecciones_con_el_contrato_completo(self):
        with _ServidorRecalle() as srv:
            with parches_motores.parchear(motores, "registro", lambda: _spec_egemma_falsa(srv.url)):
                res = probar_modelo.medir_recall_ndcg(
                    {"motor_id": "egemma", "prueba_id": "embeddings-recall-v1", "repeticiones": 3})
        self.assertEqual(res["tipo"], "embeddings")
        self.assertEqual(res["modalidad_benchmark"], "recall-ndcg")
        self.assertEqual(res["modelo"], "embeddinggemma-2")
        self.assertEqual(res["motor"], "egemma")
        self.assertEqual(res["revision"], "f9972ac22e696a105c482202646979e33e4b5a1e")
        self.assertEqual(res["cuantizacion"], "bf16")
        self.assertEqual(res["licencia"], "Apache-2.0")
        self.assertEqual(res["repeticiones"], 3)
        self.assertEqual(res["casos"], 22)
        self.assertEqual(res["elementos"], 240)
        self.assertEqual(res["memoria_pico_gib"], round(900_000_000 / 1024 ** 3, 3))
        self.assertIsNone(res["motivo_sin_memoria"])
        self.assertEqual(set(res["colecciones"]), set(probar_modelo.COLECCIONES_RECALLE))
        for mod, col in res["colecciones"].items():
            self.assertIsInstance(col["recall10"], float)
            self.assertTrue(0.0 <= col["recall10"] <= 1.0, mod)
            self.assertTrue(0.0 <= col["ndcg10"] <= 1.0, mod)
            self.assertIsInstance(col["latencia_p50_ms"], (int, float))
        self.assertIsInstance(res["latencia_p50_ms"], (int, float))
        self.assertIsInstance(res["latencia_p95_ms"], (int, float))
        self.assertIsInstance(res["latencia_primera_ms"], (int, float))
        self.assertIsInstance(res["textos_s"], (int, float))
        # 16 peticiones por réplica (lotes por modalidad) × 3 répeticiones.
        self.assertEqual(len(srv.peticiones), 48)

    def test_recall_de_texto_codigo_con_el_doble_es_el_esperado(self):
        # Con los vectores por palabras clave del doble: q-tc-01/02/04/05/06 recuperan todo lo relevante
        # (recall 1.0) y q-tc-03 solo 2 de sus 3 relevantes (tc-05 empata a cero y entra por índice).
        esperado = round(sum([1.0, 1.0, round(2 / 3, 4), 1.0, 1.0, 1.0]) / 6, 4)
        with _ServidorRecalle() as srv:
            with parches_motores.parchear(motores, "registro", lambda: _spec_egemma_falsa(srv.url)):
                res = probar_modelo.medir_recall_ndcg(
                    {"motor_id": "egemma", "prueba_id": "embeddings-recall-v1", "repeticiones": 1})
        self.assertEqual(res["colecciones"]["texto_codigo"]["recall10"], esperado)
        self.assertGreater(res["colecciones"]["texto_codigo"]["ndcg10"], 0.5)

    def test_es_determinista_entre_ejecuciones(self):
        with _ServidorRecalle() as srv:
            with parches_motores.parchear(motores, "registro", lambda: _spec_egemma_falsa(srv.url)):
                prueba = {"motor_id": "egemma", "prueba_id": "embeddings-recall-v1", "repeticiones": 2}
                r1 = probar_modelo.medir_recall_ndcg(prueba)
                r2 = probar_modelo.medir_recall_ndcg(prueba)
        calidad = lambda r: {m: (c["recall10"], c["ndcg10"]) for m, c in r["colecciones"].items()}
        self.assertEqual(calidad(r1), calidad(r2))
        self.assertEqual(r1["recall10_media"], r2["recall10_media"])
        self.assertEqual(r1["ndcg10_media"], r2["ndcg10_media"])

    def test_respuesta_malformada_es_error_visible(self):
        with _ServidorRecalle(mala_respuesta=True) as srv:
            with parches_motores.parchear(motores, "registro", lambda: _spec_egemma_falsa(srv.url)):
                with self.assertRaises(ValueError) as ctx:
                    probar_modelo.medir_recall_ndcg(
                        {"motor_id": "egemma", "prueba_id": "embeddings-recall-v1", "repeticiones": 1})
        self.assertIn("no válida", str(ctx.exception))

    def test_sin_memoria_publicada_se_declara(self):
        with _ServidorRecalle(con_salud=False) as srv:
            with parches_motores.parchear(motores, "registro", lambda: _spec_egemma_falsa(srv.url)):
                res = probar_modelo.medir_recall_ndcg(
                    {"motor_id": "egemma", "prueba_id": "embeddings-recall-v1", "repeticiones": 1})
        self.assertIsNone(res["memoria_pico_gib"])
        self.assertIn("no publica", res["motivo_sin_memoria"])

    def test_corpus_roto_se_rechaza_antes_de_enviar_nada(self):
        # La medición valida el corpus antes de cualquier petición; un corpus roto (sin la
        # colección vídeo) rechaza con ValueError y el doble no recibe ninguna petición.
        fx = json.loads(json.dumps(probar_modelo.fixture("embeddings-recall-v1")))
        del fx["colecciones"]["video"]
        with _ServidorRecalle() as srv:
            with parches_motores.parchear(motores, "registro", lambda: _spec_egemma_falsa(srv.url)), \
                    mock.patch.object(probar_modelo, "fixture", lambda pid: fx):
                with self.assertRaises(ValueError):
                    probar_modelo.medir_recall_ndcg(
                        {"motor_id": "egemma", "prueba_id": "embeddings-recall-v1", "repeticiones": 1})
            self.assertEqual(srv.peticiones, [])

    def test_la_latencia_por_coleccion_excluye_la_petición_fría(self):
        # El doble retrasa solo la primera petición (300 ms); la latencia por colección de la que
        # la contiene tampoco la incluye, como la global.
        with _ServidorRecalle(retardo_primera_ms=300) as srv:
            with parches_motores.parchear(motores, "registro", lambda: _spec_egemma_falsa(srv.url)):
                res = probar_modelo.medir_recall_ndcg(
                    {"motor_id": "egemma", "prueba_id": "embeddings-recall-v1", "repeticiones": 2})
        self.assertGreaterEqual(res["latencia_primera_ms"], 300)
        self.assertLess(res["colecciones"]["texto_codigo"]["latencia_p95_ms"], 300)
        self.assertLess(res["latencia_p95_ms"], 300)

    def test_el_pico_se_lea_tras_la_ultima_repeticion(self):
        # A4: con repeticiones: 1 el worker solo tiene pico después de la primera petición; la
        # lectura tras la última repetición lo recoge y no queda «sin dato».
        with _ServidorRecalle(pico_tras_primera=True) as srv:
            with parches_motores.parchear(motores, "registro", lambda: _spec_egemma_falsa(srv.url)):
                res = probar_modelo.medir_recall_ndcg(
                    {"motor_id": "egemma", "prueba_id": "embeddings-recall-v1", "repeticiones": 1})
        self.assertEqual(res["repeticiones"], 1)
        self.assertEqual(res["memoria_pico_gib"], round(900_000_000 / 1024 ** 3, 3))
        self.assertIsNone(res["motivo_sin_memoria"])

    def test_worker_nulo_se_declara_descargado_tras_reposo(self):
        # A4: el motivo distingue «el servicio no publica» de «modelo descargado tras reposo».
        with _ServidorRecalle(salud_cruda={"engine": {"loaded": False, "worker": None}}) as srv:
            pico, motivo = probar_modelo._salud_memoria(srv.url)
            self.assertIsNone(pico)
            self.assertEqual(motivo, "modelo descargado tras reposo")
        with _ServidorRecalle() as srv:
            pico, motivo = probar_modelo._salud_memoria(srv.url)
            self.assertEqual(pico, round(900_000_000 / 1024 ** 3, 3))
            self.assertIsNone(motivo)
        with _ServidorRecalle(con_salud=False) as srv:
            pico, motivo = probar_modelo._salud_memoria(srv.url)
            self.assertIsNone(pico)
            self.assertIn("no publica", motivo)


class TestMistralSoloModalidadesAdmitidas(unittest.TestCase):
    """El candidato Mistral solo recibe las modalidades que su adaptador real acepta."""

    def test_mistral_no_envia_audio_ni_listas_de_video(self):
        # Con el doble estricto (rechaza como el adaptador real), la medición Mistral nunca envía
        # audio ni vídeo: el audio queda «sin dato» con motivo y, sin ffmpeg, también el vídeo.
        with _ServidorRecalle(motor_estricto="mlx-vlm-embed") as srv:
            with parches_motores.parchear(motores, "registro", lambda: _spec_mistral_falsa(srv.url)), \
                    mock.patch.object(probar_modelo, "_ruta_ffmpeg", lambda: None):
                res = probar_modelo.medir_recall_ndcg(
                    {"motor_id": "mlx-vlm-embed", "prueba_id": "embeddings-recall-mistral-v1",
                     "repeticiones": 1})
        audio = res["colecciones"]["audio"]
        self.assertIsNone(audio["recall10"])
        self.assertIsNone(audio["ndcg10"])
        self.assertEqual(audio["sin_dato"], "el modelo no admite audio")
        self.assertEqual(res["colecciones"]["video"]["sin_dato"], "el vídeo requiere ffmpeg")
        self.assertIsInstance(res["colecciones"]["texto_codigo"]["recall10"], float)
        self.assertIsInstance(res["colecciones"]["imagen"]["recall10"], float)
        formas = [e for p in srv.peticiones for e in (p.get("inputs") or [])]
        self.assertFalse(any(isinstance(e, dict) and "audio" in e for e in formas))
        self.assertFalse(any(isinstance(e, dict) and "video" in e for e in formas))
        self.assertTrue(any(isinstance(e, dict) and "image" in e for e in formas))
        self.assertTrue(any(isinstance(e, str) for e in formas))
        self.assertEqual(res["casos"], 12)   # solo texto (6) e imagen (6): audio y vídeo sin dato

    @unittest.skipIf(probar_modelo._ruta_ffmpeg() is None, "ffmpeg no disponible en este equipo")
    def test_mistral_envia_el_video_como_ruta_mp4(self):
        # Con ffmpeg, el vídeo de Mistral se envía como ruta única .mp4 (la forma que admite el
        # adaptador), nunca como lista de fotogramas.
        with _ServidorRecalle(motor_estricto="mlx-vlm-embed") as srv:
            with parches_motores.parchear(motores, "registro", lambda: _spec_mistral_falsa(srv.url)):
                res = probar_modelo.medir_recall_ndcg(
                    {"motor_id": "mlx-vlm-embed", "prueba_id": "embeddings-recall-mistral-v1",
                     "repeticiones": 1})
        self.assertEqual(res["colecciones"]["audio"]["sin_dato"], "el modelo no admite audio")
        self.assertIsNone(res["colecciones"]["video"]["sin_dato"])
        self.assertIsInstance(res["colecciones"]["video"]["recall10"], float)
        videos = [e["video"] for p in srv.peticiones for e in (p.get("inputs") or [])
                  if isinstance(e, dict) and "video" in e]
        self.assertTrue(videos)
        for v in videos:
            self.assertIsInstance(v, str)
            self.assertTrue(os.path.isabs(v))
            self.assertTrue(v.endswith(".mp4"))

    @unittest.skipIf(probar_modelo._ruta_ffmpeg() is None, "ffmpeg no disponible en este equipo")
    def test_mp4_del_video_es_determinista(self):
        # El mismo ítem genera siempre los mismos bytes de .mp4 (ffmpeg bitexact).
        it = probar_modelo.fixture("embeddings-recall-v1")["colecciones"]["video"]["items"][0]
        with tempfile.TemporaryDirectory() as t1, tempfile.TemporaryDirectory() as t2:
            p1 = probar_modelo._mp4_de_fotogramas(t1, it, probar_modelo._ruta_ffmpeg())
            p2 = probar_modelo._mp4_de_fotogramas(t2, it, probar_modelo._ruta_ffmpeg())
            self.assertTrue(p1 and p2)
            self.assertEqual(_leer(p1), _leer(p2))


class TestRecomendacionPorDatos(unittest.TestCase):
    def test_sin_medidas_se_mantiene_todo(self):
        rec = medidas.recomendacion_embeddings(medidas_fn=lambda: [])
        self.assertIsNone(rec["fixture_version"])
        for mod, m in rec["modalidades"].items():
            self.assertFalse(m["cambio"])
            self.assertIn("sin medidas", m["motivo"])
            self.assertEqual(m["recomendado"], {"modelo": "embeddinggemma-2", "motor": "egemma",
                                                "revision": None, "cuantizacion": None})

    def test_candidato_que_gana_al_baseline_se_recomienda(self):
        filas = [_fila_recall("embeddinggemma-2", "egemma", 0.80, 0.70),
                 _fila_recall("mistral-multimodal-embed-1b", "mlx-vlm-embed", 0.90, 0.80)]
        rec = medidas.recomendacion_embeddings(medidas_fn=lambda: filas)
        for mod, m in rec["modalidades"].items():
            self.assertTrue(m["cambio"])
            self.assertEqual(m["recomendado"]["modelo"], "mistral-multimodal-embed-1b")
            self.assertEqual(m["recomendado"]["motor"], "mlx-vlm-embed")
            self.assertEqual(m["recomendado"]["revision"], "rev-mistral-multimodal-embed-1b")
            self.assertIn("gana al baseline", m["motivo"])
            # El motivo visible lleva el título de la modalidad, no el identificador interno.
            self.assertIn(medidas.TITULOS_MODALIDADES[mod], m["motivo"])
            self.assertNotIn("texto_codigo", m["motivo"])
            self.assertNotIn("video", m["motivo"])

    def test_candidato_peor_se_mantiene_el_existente(self):
        # El mejor medido es el propio baseline: se mantiene y sus métricas lo confirman.
        filas = [_fila_recall("embeddinggemma-2", "egemma", 0.83, 0.75),
                 _fila_recall("mistral-multimodal-embed-1b", "mlx-vlm-embed", 0.80, 0.90)]
        rec = medidas.recomendacion_embeddings(medidas_fn=lambda: filas)
        for mod, m in rec["modalidades"].items():
            self.assertFalse(m["cambio"])
            self.assertEqual(m["recomendado"]["modelo"], "embeddinggemma-2")
            self.assertIn("confirman", m["motivo"])

    def test_empate_perfecto_no_se_recomienda_cambio(self):
        filas = [_fila_recall("mistral-multimodal-embed-1b", "mlx-vlm-embed", 0.80, 0.75),
                 _fila_recall("embeddinggemma-2", "egemma", 0.80, 0.75)]
        rec = medidas.recomendacion_embeddings(medidas_fn=lambda: filas)
        for mod, m in rec["modalidades"].items():
            self.assertFalse(m["cambio"])
            self.assertIn("ningún candidato supera", m["motivo"])

    def test_empate_en_recall_se_decide_por_ndcg(self):
        filas = [_fila_recall("embeddinggemma-2", "egemma", 0.80, 0.70),
                 _fila_recall("mistral-multimodal-embed-1b", "mlx-vlm-embed", 0.80, 0.75)]
        rec = medidas.recomendacion_embeddings(medidas_fn=lambda: filas)
        self.assertTrue(rec["modalidades"]["texto_codigo"]["cambio"])
        filas[1]["colecciones"]["texto_codigo"]["ndcg10"] = 0.70
        rec = medidas.recomendacion_embeddings(medidas_fn=lambda: filas)
        self.assertFalse(rec["modalidades"]["texto_codigo"]["cambio"])

    def test_el_mismo_modelo_medido_se_confirma(self):
        filas = [_fila_recall("embeddinggemma-2", "egemma", 0.80, 0.70)]
        rec = medidas.recomendacion_embeddings(medidas_fn=lambda: filas)
        for mod, m in rec["modalidades"].items():
            self.assertFalse(m["cambio"])
            self.assertIn("confirman", m["motivo"])
            self.assertEqual(m["metricas"]["recall10"], 0.80)

    def test_baseline_sin_medida_no_se_cambia_sin_comparacion(self):
        filas = [_fila_recall("mistral-multimodal-embed-1b", "mlx-vlm-embed", 0.95, 0.90)]
        rec = medidas.recomendacion_embeddings(medidas_fn=lambda: filas)
        for mod, m in rec["modalidades"].items():
            self.assertFalse(m["cambio"])
            self.assertEqual(m["recomendado"]["modelo"], "embeddinggemma-2")
            self.assertIn("no tiene medida", m["motivo"])

    def test_solo_compara_la_version_de_corpus_mas_reciente(self):
        filas = [_fila_recall("embeddinggemma-2", "egemma", 0.80, 0.70, fixture_version="1"),
                 _fila_recall("mistral-multimodal-embed-1b", "mlx-vlm-embed", 0.99, 0.99, fixture_version="0")]
        rec = medidas.recomendacion_embeddings(medidas_fn=lambda: filas)
        self.assertEqual(rec["fixture_version"], "1")
        self.assertFalse(rec["modalidades"]["texto_codigo"]["cambio"])

    def test_filas_que_no_traen_la_modalidad_se_ignoran(self):
        fila = _fila_recall("embeddinggemma-2", "egemma", 0.80, 0.70)
        del fila["colecciones"]["audio"]
        rec = medidas.recomendacion_embeddings(medidas_fn=lambda: [fila])
        self.assertFalse(rec["modalidades"]["audio"]["cambio"])
        self.assertIn("no tiene medida", rec["modalidades"]["audio"]["motivo"])

    def test_las_modalidades_sin_dato_de_un_candidato_no_comiten(self):
        # Una fila Mistral con audio y vídeo «sin dato» no compite en esas modalidades; el
        # recomendador mantiene el baseline medido y solo compara donde hay métrica.
        fila_base = _fila_recall("embeddinggemma-2", "egemma", 0.80, 0.70)
        fila = _fila_recall("mistral-multimodal-embed-1b", "mlx-vlm-embed", 0.90, 0.80)
        fila["colecciones"]["audio"] = {"recall10": None, "ndcg10": None, "sin_dato": "el modelo no admite audio"}
        fila["colecciones"]["video"] = {"recall10": None, "ndcg10": None, "sin_dato": "el vídeo requiere ffmpeg"}
        rec = medidas.recomendacion_embeddings(medidas_fn=lambda: [fila_base, fila])
        self.assertTrue(rec["modalidades"]["texto_codigo"]["cambio"])
        self.assertEqual(rec["modalidades"]["texto_codigo"]["recomendado"]["modelo"],
                         "mistral-multimodal-embed-1b")
        for mod in ("audio", "video"):
            self.assertFalse(rec["modalidades"][mod]["cambio"])
            self.assertEqual(rec["modalidades"][mod]["recomendado"]["modelo"], "embeddinggemma-2")
            self.assertIn("confirman", rec["modalidades"][mod]["motivo"])

    def test_el_baseline_refleja_la_via_de_produccion(self):
        from gestor_modelos import artefactos_busqueda, busqueda_semantica
        reg = motores.registro()
        for mod in ("imagen", "audio", "video"):
            self.assertEqual(medidas.BASELINE_EMBEDDINGS[mod], (artefactos_busqueda.MODELO_DEFECTO, "egemma"))
        self.assertEqual(medidas.BASELINE_EMBEDDINGS["texto_codigo"], ("embeddinggemma-2", "egemma"))
        self.assertEqual(busqueda_semantica.URL_DEFAULT, reg["egemma"]["servicio"]["url"])


class TestContratoModeloProbar(unittest.TestCase):
    def datos(self, **campos):
        base = {"version_contrato": 1, "tipo": "embeddings", "accion": "benchmark",
                "prueba_id": "embeddings-recall-v1", "motor_id": "egemma"}
        base.update(campos)
        return base

    def test_valida_las_pruebas_nuevas_con_su_motor(self):
        with parches_motores.parchear(motores, "instalado", lambda i: True):
            v = probar_modelo.validar(self.datos(opciones={"repeticiones": 3}))
        self.assertEqual(v["prueba_id"], "embeddings-recall-v1")
        self.assertEqual(v["motor_id"], "egemma")
        self.assertEqual(v["repeticiones"], 3)
        self.assertEqual(v["fixture_version"], 1)
        with parches_motores.parchear(motores, "instalado", lambda i: True):
            v = probar_modelo.validar(self.datos(prueba_id="embeddings-recall-mistral-v1",
                                                 motor_id="mlx-vlm-embed"))
        self.assertEqual(v["prueba_id"], "embeddings-recall-mistral-v1")
        self.assertEqual(v["fixture_version"], 1)

    def test_rechaza_motor_y_modelo_que_no_corresponden(self):
        with parches_motores.parchear(motores, "instalado", lambda i: True):
            with self.assertRaises(probar_modelo.ErrorEntrada) as ctx:
                probar_modelo.validar(self.datos(motor_id="mlx-vlm-embed"))
        self.assertEqual(ctx.exception.codigo, "motor")
        with parches_motores.parchear(motores, "instalado", lambda i: True):
            with self.assertRaises(probar_modelo.ErrorEntrada) as ctx:
                probar_modelo.validar(self.datos(modelo={"id": "mistral-multimodal-embed-1b"}))
        self.assertEqual(ctx.exception.codigo, "recurso")

    def test_comportamiento_anterior_intacto(self):
        with parches_motores.parchear(motores, "instalado", lambda i: True):
            v = probar_modelo.validar({"version_contrato": 1, "tipo": "embeddings",
                                      "prueba_id": "embedding-pares-v1", "motor_id": "egemma"})
        self.assertEqual(v["prueba_id"], "embedding-pares-v1")
        self.assertEqual(v["repeticiones"], 1)
        self.assertEqual(probar_modelo.fixture("embedding-pares-v1")["version"], 1)

    def test_el_corpus_compartido_es_el_mismo(self):
        self.assertEqual(probar_modelo.fixture("embeddings-recall-mistral-v1"),
                         probar_modelo.fixture("embeddings-recall-v1"))


class TestEjecutarCableaRecomendacion(unittest.TestCase):
    def test_la_recomendacion_viaja_con_la_medida_recall(self):
        from gestor_modelos import probar_modelo as p
        with parches_motores.parchear(motores, "instalado", lambda i: True):
            sal = p.iniciar({"version_contrato": 1, "tipo": "embeddings", "accion": "benchmark",
                             "prueba_id": "embeddings-recall-v1", "motor_id": "egemma"},
                            lanzar=lambda j: None)
        resultado_falso = {"tipo": "embeddings", "modalidad_benchmark": "recall-ndcg",
                           "colecciones": {"texto_codigo": {"recall10": 0.8, "ndcg10": 0.7}}}
        recomendacion_falsa = {"version": 1, "fixture_version": "1", "modalidades": {}}
        with parches_motores.parchear(motores, "instalado", lambda i: True):
            fin = p.ejecutar(sal["job_id"],
                             medir=lambda prueba, **k: dict(resultado_falso),
                             memoria=lambda b: (True, "suficiente"), dormir=lambda s: None,
                             recomendacion_fn=lambda: recomendacion_falsa)
        self.assertEqual(fin["estado"], "completado")
        estado = p.estado(sal["job_id"])
        self.assertEqual(estado["resultado"]["recomendacion"], recomendacion_falsa)

    def test_sin_modalidad_recall_no_se_adjunta_recomendacion(self):
        from gestor_modelos import probar_modelo as p
        with parches_motores.parchear(motores, "instalado", lambda i: True):
            sal = p.iniciar({"version_contrato": 1, "tipo": "embeddings", "accion": "probar",
                             "prueba_id": "embedding-pares-v1", "motor_id": "egemma"},
                            lanzar=lambda j: None)
        with parches_motores.parchear(motores, "instalado", lambda i: True):
            fin = p.ejecutar(sal["job_id"],
                             medir=lambda prueba, **k: {"tipo": "embeddings", "dimension": 768},
                             memoria=lambda b: (True, "suficiente"), dormir=lambda s: None,
                             recomendacion_fn=lambda: {"version": 1})
        self.assertEqual(fin["estado"], "completado")
        self.assertNotIn("recomendacion", p.estado(sal["job_id"])["resultado"])


class TestCableadoRecomendacionEmbeddings(unittest.TestCase):
    """La recomendación de embeddings viaja en la caché `recomendaciones.json` que lee la App."""

    # Dobles de lo que calcular() consulta fuera de las cachés locales (sin red ni hardware real).
    DOBLES = (
        ("hardware", "perfil", {"return_value": {"techo_wired_gib": 100.0, "chip": "doble"}}),
        ("procesos", "presion_memoria", {"return_value": 5.0}),
        ("memoria", "margen_sistema_gib", {"return_value": 20.0}),
        ("ajuste", "calibracion", {"return_value": {}}),
        ("hf", "listar", {"return_value": []}),
    )

    def _calcular_con_dobles(self):
        from contextlib import ExitStack
        from gestor_modelos import ajuste, hardware, hf, memoria, procesos
        mods = {"hardware": hardware, "procesos": procesos, "memoria": memoria, "ajuste": ajuste, "hf": hf}
        with ExitStack() as pila:
            pila.enter_context(mock.patch.object(recomendaciones, "instalados", return_value=set()))
            for m, attr, kwargs in self.DOBLES:
                pila.enter_context(mock.patch.object(mods[m], attr, **kwargs))
            return recomendaciones.calcular(token="")

    def test_calcular_incluye_recomendacion_embeddings(self):
        # El cableado en calcular() debe estar; si se quita, esta prueba cae.
        res = self._calcular_con_dobles()
        self.assertIn("recomendacion_embeddings", res)
        rec = res["recomendacion_embeddings"]
        self.assertEqual(set(rec["modalidades"]), set(medidas.BASELINE_EMBEDDINGS))
        for mod, m in rec["modalidades"].items():
            self.assertIn("recomendado", m)
            self.assertIn("motivo", m)
            self.assertIn("cambio", m)


class TestArnesCapturas(unittest.TestCase):
    """El arnés de capturas no deja dominio de preferencias en el HOME real."""

    def test_el_arnes_no_deja_dominio_en_preferences_reales(self):
        # El HOME de la prueba es el aislado (env -i), no el del usuario del proceso.
        casa = os.environ.get("HOME")
        plist = os.path.join(casa, "Library", "Preferences", "capturas-embeddings-arnes.plist")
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
        ruta = raiz / "capturas" / "embeddings" / "capturas-embeddings-tests.swift"
        return ruta if ruta.exists() else None


class TestLicenciaVerificada(unittest.TestCase):
    def test_el_adaptador_fija_la_licencia_leida_en_el_LICENSE(self):
        meta = mistral_emb.metadatos_fijados()
        ver = meta["licencia_verificada"]
        self.assertEqual(ver["sha256_license"], SHA256_LICENSE_ESPERADA)
        self.assertEqual(ver["revision"], mistral_emb.MODELO_REVISION_OFICIAL)
        self.assertEqual(ver["licencia"], "apache-2.0")
        self.assertIn("LICENSE", ver["fuente"])

    def test_el_registro_coincide_con_el_adaptador(self):
        reg = motores.registro()
        self.assertEqual(reg["mlx-vlm-embed"]["licencia_verificada"],
                         dict(mistral_emb.MODELO_LICENCIA_VERIFICADA))
        self.assertEqual(reg["egemma"]["modelo"]["cuantizacion"], "bf16")


if __name__ == "__main__":
    unittest.main()