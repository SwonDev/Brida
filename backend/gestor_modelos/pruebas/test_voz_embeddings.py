"""Pruebas: voz (TTS/STT) y embeddings en `planificar` (``descargas.preparar``).

Metadatos de Hugging Face simulados, sin red. Cubren el defecto (`planificar` no admite voz ni
embeddings): un modelo TTS, STT o de embeddings produce en ``descargas.preparar`` un plan con motor
(``mlx-audio``, ``egemma``) y veredicto de encaje, o un motivo explícito distinto de «no es chat ni
imagen».
"""
from __future__ import annotations

import contextlib
import os
import sys
import unittest
from pathlib import Path
from unittest import mock

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)

from gestor_modelos import app_api, credenciales, descargas as d, hardware, hf, motores, planes  # noqa: E402
from gestor_modelos.pruebas import _parches_motores as parches_motores

PERFIL = {"ram_gib": 128, "techo_wired_gib": 128, "wired_reposo_gib": 20, "gpu_mib": 0}
SHA = "b" * 40
PROHIBIDA = "no es chat ni imagen"


def _archivos(*items):
    return [{"ruta": r, "tam": t, "sha256": None} for r, t in items]


def _info(repo, tags, pt, biblioteca, config, archivos=None):
    return {"repo": repo, "sha": SHA, "licencia": "apache-2.0", "gated": False,
            "tags": tags, "pipeline_tag": pt, "library_name": biblioteca,
            "archivos": archivos or _archivos(("model.safetensors", 250 * 1024**2), ("config.json", 2048),
                                              ("tokenizer.model", 1024)),
            "config": config}


def _tts():
    return _info("mlx-community/Qwen3-TTS-12Hz-1.7B-CustomVoice",
                 ["mlx", "mlx-audio", "text-to-speech", "kokoro"], "text-to-speech", "mlx-audio",
                 {"model_type": "kokoro", "architectures": ["KokoroTTS"]})


def _stt():
    return _info("mlx-community/mlx-whisper-large-v3",
                 ["mlx", "mlx-audio", "automatic-speech-recognition", "whisper"], "automatic-speech-recognition",
                 "mlx-audio", {"model_type": "whisper", "architectures": ["WhisperForConditionalGeneration"]})


def _musica():
    return _info("minimax/Music-3",
                 ["mlx", "mlx-audio", "text-to-audio", "music"], "text-to-audio", "mlx-audio",
                 {"model_type": "minimax_music3", "architectures": ["MinimaxMusic3Config"]})


def _embed_ok():
    return _info("google/embeddinggemma-2",
                 ["sentence-transformers", "text-embeddings-inference", "feature-extraction"],
                 "feature-extraction", "sentence-transformers",
                 {"model_type": "embeddinggemma2", "architectures": ["EmbeddingGemma2Model"]})


def _pesos_ok():
    return _info("mlx-community/embeddinggemma-2-bf16",
                 ["sentence-transformers", "text-embeddings-inference", "feature-extraction"],
                 "feature-extraction", "sentence-transformers",
                 {"model_type": "embeddinggemma2", "architectures": ["EmbeddingGemma2Model"]})


def _embed_rechazado():
    return _info("BAAI/bge-small-en-v1.5",
                 ["sentence-transformers", "text-embeddings-inference"],
                 "sentence-similarity", "sentence-transformers",
                 {"model_type": "bert", "architectures": ["BertModel"]})


def _reranker():
    return _info("BAAI/bge-reranker-base",
                 ["sentence-transformers", "text-embeddings-inference", "text-classification", "xlm-roberta"],
                 "text-classification", "sentence-transformers",
                 {"model_type": "xlm-roberta", "architectures": ["XLMRobertaForSequenceClassification"]})


def _whisper_transformers():
    return _info("openai/whisper-tiny",
                 ["transformers", "whisper", "automatic-speech-recognition", "safetensors"],
                 "automatic-speech-recognition", "transformers",
                 {"model_type": "whisper", "architectures": ["WhisperForConditionalGeneration"]})


@contextlib.contextmanager
def _aislado(info, instalado=True, instalable=None):
    """Metadatos de HF simulados; sin red, sin estado real. El perfil es fijo; ``instalado`` fija el veredicto.
    ``instalable`` (si se fija) controla la comprobación de instalación del veredicto; por defecto usa el real.
    Los motivos viajan traducidos; el módulo entero fijado en ES exige el orden es."""
    with mock.patch.dict(os.environ, {"BRIDA_IDIOMA_ORDEN": "es"}, clear=False), \
         mock.patch.object(hf, "info_modelo", lambda *args, **kw: info), \
         mock.patch.object(hf, "completar_config", lambda i, _t=None: i), \
         mock.patch.object(credenciales, "leer", lambda _p: None), \
         mock.patch.object(hardware, "perfil", lambda: PERFIL), \
         mock.patch.object(d, "_ya_dado_de_alta", lambda _r, _s: None), \
         parches_motores.parchear(motores, "instalado", lambda _ident: instalado), \
         mock.patch.object(planes, "guardar",
                           lambda *a, **k: {"plan_id": "plan-test", "expira_en": None, "huella": None}):
        if instalable is not None:
            with parches_motores.parchear(motores, "instalable", lambda _ident: instalable):
                yield
        else:
            yield


def _preparar(info, **kw):
    with _aislado(info, **kw):
        return d.preparar({"origen": "hf", "repo": info["repo"]})


class TestClasificar(unittest.TestCase):
    def test_tts_es_audio_mlx(self):
        r = hf.clasificar(_tts())
        self.assertEqual((r["formato"], r["tipo"]), ("audio-mlx", "audio"))
        self.assertFalse(r["vision"])

    def test_stt_es_audio_mlx(self):
        r = hf.clasificar(_stt())
        self.assertEqual((r["formato"], r["tipo"]), ("audio-mlx", "audio"))

    def test_musica_es_audio_mlx(self):
        r = hf.clasificar(_musica())
        self.assertEqual((r["formato"], r["tipo"]), ("audio-mlx", "audio"))

    def test_embeddings_son_embeddings_mlx(self):
        r = hf.clasificar(_embed_ok())
        self.assertEqual((r["formato"], r["tipo"]), ("embeddings-mlx", "embeddings"))
        self.assertFalse(r["vision"])

    def test_reranker_no_es_embeddings(self):
        r = hf.clasificar(_reranker())
        self.assertEqual((r["formato"], r["tipo"]), ("hf-safetensors", "otro"))
        self.assertIn("reordenador", r["motivo"])

    def test_whisper_transformers_no_es_audio_mlx(self):
        r = hf.clasificar(_whisper_transformers())
        self.assertEqual((r["formato"], r["tipo"]), ("hf-safetensors", "otro"))
        self.assertIn("transformers", r["motivo"])
        self.assertIn("mlx-audio", r["motivo"])

    def test_motivos_explicitos_sin_frase_generica(self):
        for r in (_reranker(), _whisper_transformers(), _embed_rechazado()):
            motivo = hf.clasificar(r)["motivo"]
            self.assertNotIn(PROHIBIDA, motivo)
            self.assertTrue(motivo)


class TestPreparar(unittest.TestCase):
    def test_tts_produce_plan_con_motor_mlx_audio_y_veredicto(self):
        preparado = _preparar(_tts())
        clas = preparado["clasificacion"]
        self.assertEqual(preparado["modalidad"], "audio_voz")
        self.assertEqual(clas["formato"], "audio-mlx")
        self.assertEqual(clas["motor"], "mlx-audio")
        self.assertEqual(clas["subtipo"], "tts")
        encaje = clas["encaje"]
        self.assertEqual(encaje["motor"], "mlx-audio")
        self.assertEqual(encaje["subtipo"], "tts")
        self.assertTrue(encaje["instalado"])
        self.assertIsNone(encaje["motivo"])
        self.assertTrue(preparado["archivos_info"])
        self.assertGreater(preparado["bytes"], 0)

    def test_stt_produce_plan_con_subtipo_stt(self):
        preparado = _preparar(_stt())
        clas = preparado["clasificacion"]
        self.assertEqual(preparado["modalidad"], "audio")
        self.assertEqual(clas["subtipo"], "stt")
        self.assertEqual(clas["encaje"]["subtipo"], "stt")
        self.assertEqual(clas["motor"], "mlx-audio")

    def test_musica_produce_plan_con_mlx_audio(self):
        preparado = _preparar(_musica())
        clas = preparado["clasificacion"]
        self.assertEqual(preparado["modalidad"], "musica")
        self.assertEqual(clas["motor"], "mlx-audio")
        self.assertIsNone(clas["subtipo"])

    def test_embeddings_produce_plan_con_motor_egemma_y_veredicto(self):
        preparado = _preparar(_embed_ok())
        clas = preparado["clasificacion"]
        self.assertEqual(preparado["modalidad"], "embeddings")
        self.assertEqual(clas["motor"], "egemma")
        encaje = clas["encaje"]
        self.assertEqual(encaje["motor"], "egemma")
        self.assertTrue(encaje["instalado"])
        self.assertIsNone(encaje["motivo"])
        self.assertTrue(preparado["archivos_info"])

    def test_pesos_de_mlx_community_tambien_valen_para_egemma(self):
        preparado = _preparar(_pesos_ok())
        self.assertEqual(preparado["clasificacion"]["motor"], "egemma")
        self.assertEqual(preparado["modalidad"], "embeddings")

    def test_embeddings_no_embeddinggemma_rechaza_con_motivo_explicito(self):
        with _aislado(_embed_rechazado()), self.assertRaises(d.SinMotorModalidad) as ctx:
            d.preparar({"origen": "hf", "repo": "BAAI/bge-small-en-v1.5"})
        mensaje = str(ctx.exception)
        self.assertIn("egemma", mensaje)
        self.assertIn("EmbeddingGemma 2", mensaje)
        self.assertIn("BAAI/bge-small-en-v1.5", mensaje)
        self.assertNotIn(PROHIBIDA, mensaje)

    def test_reranker_rechaza_con_motivo_explicito_de_reranker(self):
        with _aislado(_reranker()), self.assertRaises(d.SinMotorModalidad) as ctx:
            d.preparar({"origen": "hf", "repo": "BAAI/bge-reranker-base"})
        mensaje = str(ctx.exception)
        self.assertIn("reordenador", mensaje)
        self.assertNotIn(PROHIBIDA, mensaje)

    def test_whisper_transformers_rechaza_con_motivo_explicito(self):
        with _aislado(_whisper_transformers()), self.assertRaises(d.SinMotorModalidad) as ctx:
            d.preparar({"origen": "hf", "repo": "openai/whisper-tiny"})
        mensaje = str(ctx.exception)
        self.assertIn("transformers", mensaje)
        self.assertIn("mlx-audio", mensaje)
        self.assertNotIn(PROHIBIDA, mensaje)

    def test_motor_no_instalado_veredicto_explicito(self):
        with _aislado(_tts(), instalado=False):
            preparado = d.preparar({"origen": "hf", "repo": _tts()["repo"]})
        encaje = preparado["clasificacion"]["encaje"]
        self.assertEqual(encaje["motor"], "mlx-audio")
        self.assertFalse(encaje["instalado"])
        self.assertIn("mlx-audio", encaje["motivo"])

    def test_embeddings_sin_motor_no_instalable_rechaza_con_motivo_veraz(self):
        # Con egemma no instalado y no instalable, el motivo dice la verdad (no «el plan lo instala») y
        # preparar no deja el plan listo.
        with _aislado(_embed_ok(), instalado=False, instalable=False), \
             self.assertRaises(d.SinMotorModalidad) as ctx:
            d.preparar({"origen": "hf", "repo": _embed_ok()["repo"]})
        mensaje = str(ctx.exception)
        self.assertIn("egemma no está instalado", mensaje)
        self.assertIn("servicio", mensaje)
        self.assertIn("google/embeddinggemma-2", mensaje)
        self.assertNotIn("el plan lo instala", mensaje)

    def test_embeddings_sin_motor_no_instalable_plan_no_disponible(self):
        # El plan no queda «listo» prometiendo una instalación imposible de egemma.
        with _aislado(_embed_ok(), instalado=False, instalable=False):
            sal = app_api.planificar({"origen": "hf", "repo": _embed_ok()["repo"]})
        self.assertEqual(sal["estado"], "no_disponible")
        self.assertEqual(sal["error"]["codigo"], "sin_motor")
        self.assertIn("egemma", sal["error"]["mensaje"])
        self.assertNotIn("el plan lo instala", sal["error"]["mensaje"])
        self.assertEqual(sal["motor"]["id"], "egemma")
        self.assertFalse(sal["motor"]["instalado"])
        self.assertFalse(sal["motor"]["instalable"])

    def test_plan_aplica_subtipo_y_encaje_para_la_app(self):
        # La app consume `clasificacion` verbatim: el veredicto debe viajar en el plan.
        with _aislado(_tts()):
            sal = app_api.planificar({"origen": "hf", "repo": _tts()["repo"]})
        self.assertEqual(sal["estado"], "listo")
        self.assertEqual(sal["motor"]["id"], "mlx-audio")
        self.assertEqual(sal["clasificacion"]["motor"], "mlx-audio")
        self.assertEqual(sal["clasificacion"]["encaje"]["motor"], "mlx-audio")
        with _aislado(_embed_ok()):
            sal = app_api.planificar({"origen": "hf", "repo": _embed_ok()["repo"]})
        self.assertEqual(sal["estado"], "listo")
        self.assertEqual(sal["motor"]["id"], "egemma")
        self.assertEqual(sal["clasificacion"]["encaje"]["motor"], "egemma")
        with _aislado(_embed_rechazado()):
            sal = app_api.planificar({"origen": "hf", "repo": _embed_rechazado()["repo"]})
        self.assertEqual(sal["estado"], "no_disponible")
        self.assertEqual(sal["error"]["codigo"], "sin_motor")
        self.assertIn("egemma", sal["error"]["mensaje"])
        self.assertNotIn(PROHIBIDA, sal["error"]["mensaje"])


if __name__ == "__main__":
    unittest.main()
