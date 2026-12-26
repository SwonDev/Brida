"""Modalidad «decision» junto a «embeddings», servicios existentes (EmbeddingGemma 2, Laya) en el registro y el
inventario, y `modelo-probar` con fixtures fijos. En un subproceso con GESTOR_PRUEBA; sin red real: el servicio de
embeddings y Laya son dobles."""
from __future__ import annotations

import io
import json
import os
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

INTERNO = os.environ.get("GESTOR_TEST_INTERNO") == "1"
import re
from pathlib import Path

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)


from gestor_modelos import rutas  # noqa: E402
from gestor_modelos.pruebas import entorno  # noqa: E402
from gestor_modelos.pruebas import _parches_motores as parches_motores
class TestEnSubproceso(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_en_subproceso(self):
        r = subprocess.run([sys.executable, "-m", "unittest", "gestor_modelos.pruebas.test_decision_embeddings", "-v"],
                           cwd=LIB, capture_output=True, text=True,
                           env={**os.environ, **entorno.entorno_aislado("gestor-b21-"),
                                "GESTOR_TEST_INTERNO": "1", "PYTHONDONTWRITEBYTECODE": "1"})
        self.assertEqual(r.returncode, 0, r.stdout[-2000:] + r.stderr[-3000:])

        # Cuenta los tests internos del subproceso; 0 ejecutados es fallo.
        m_ran = re.search(r"^Ran (\d+) tests?", r.stderr, re.MULTILINE)
        m_omit = re.search(r"skipped=(\d+)", r.stderr)
        ran = int(m_ran.group(1)) if m_ran else 0
        omitidos = int(m_omit.group(1)) if m_omit else 0
        self.assertGreater(ran - omitidos, 0, f"el subproceso no ejecutó ningún test: {r.stderr[-2000:]}")
        print(f"INTERNO: Ran {ran} tests (omitidos={omitidos})")


class TestClasificacion(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import explorar, hf_tareas
        self.e, self.hf_tareas = explorar, hf_tareas

    def clase(self, pt, tags, repo, arqs=None):
        resultado = self.hf_tareas.clasificar({"pipeline_tag": pt, "tags": tags, "repo": repo,
                                               "architectures": arqs})
        fuente = f"pipeline_tag:{resultado['tarea']}" if resultado["tarea"] else None
        return resultado["modalidad"], resultado["subtipo"], fuente

    def test_embedding_reranker_y_clasificador_por_tarea_y_configuracion(self):
        self.assertEqual(self.clase("feature-extraction", ["sentence-transformers"], "google/embeddinggemma-2")[:2],
                         ("embeddings", "embedding"))
        self.assertEqual(self.clase("text-ranking", [], "BAAI/bge-reranker-v2-m3")[:2], ("embeddings", "reranker"))
        self.assertEqual(self.clase("sentence-similarity", ["cross-encoder"], "org/x")[:2], ("embeddings", "reranker"))
        self.assertEqual(self.clase("text-classification", [], "convaiinnovations/laya-multilingual")[:2],
                         ("decision", "clasificador"))
        self.assertEqual(self.clase("zero-shot-classification", [], "org/y")[:2], ("decision", "zero_shot"))
        self.assertEqual(self.clase("text-classification", ["router"], "org/z")[:2], ("decision", "router"))
        self.assertEqual(self.clase("text-classification", [], "org/z")[2], "pipeline_tag:text-classification")

    def test_evidencia_marca_lo_que_falta(self):
        ev = self.e.evidencia_hf("feature-extraction", None, ["mlx", "safetensors", "conversational"], ["mlx"])
        self.assertEqual((ev["tags"], ev["formatos"], ev["sin_verificar"]),
                         (["mlx", "safetensors"], ["mlx"], ["library_name", "architectures"]))

    def test_textual_inversion_de_civitai_no_es_embeddings(self):
        self.assertEqual(self.e._modalidad_cv("TextualInversion", ["SDXL 1.0"])[0], "imagen")


class TestServicios(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import estado_sistema, motores
        self.m, self.es = motores, estado_sistema

    def test_registro_y_preferencia(self):
        reg = self.m.registro()
        for ident, mod in (("egemma", "embeddings"), ("laya-mlx", "decision")):
            self.assertEqual((reg[ident]["gestion"], self.m.modalidades(ident)), ("servicio", [mod]))
        self.assertEqual(self.m.PREFERENCIA["embeddings"], ["egemma"])
        with parches_motores.parchear(self.m, "instalado", lambda i: False):
            e = self.m.para_modalidad("decision")
        self.assertEqual((e["id"], e["instalado"], e["instalable"]), ("laya-mlx", False, False))   # nunca por `motor instalar`
        self.assertIn("no se puede instalar", e["motivo"])

    def test_estado_y_modelos_de_servicio_sin_arrancar_nada(self):
        salud = {"status": "ok", "engine": {"worker": {"weights": "mlx-community/embeddinggemma-2-bf16", "revision": "1a4f" + "0" * 36}}}
        with parches_motores.parchear(self.m, "instalado", lambda i: True):
            v, est = self.es.estado_servicio("egemma", self.m.registro()["egemma"], pedir=lambda u: salud)
            self.assertEqual(est, "activo")
            self.assertFalse(str(v).startswith("mlx-community"))     # Versión del runtime, nunca el repo

            def caido(u):
                raise OSError("parado")
            self.assertEqual(self.es.estado_servicio("egemma", self.m.registro()["egemma"],
                                                     pedir=caido)[1], "instalado, parado")
            filas = {f["id"]: f for f in self.es.modelos_servicio(pedir=lambda u: salud, proceso=lambda srv: None)}
        self.assertEqual((filas["embeddinggemma-2"]["modalidad"], filas["embeddinggemma-2"]["activo"],
                          filas["embeddinggemma-2"]["dimension"]), ("embeddings", True, 768))
        self.assertEqual((filas["laya-multilingual"]["motor"], filas["laya-multilingual"]["motores"]),
                         ("laya-mlx", ["laya-mlx"]))


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestModeloProbar(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import motores, probar_modelo, rutas
        if not rutas.aislado():
            raise AssertionError("prueba sin GESTOR_PRUEBA")
        self.p = probar_modelo
        p = parches_motores.parchear(motores, "instalado", lambda i: True)
        p.start()
        self.addCleanup(p.stop)

    def datos(self, **c):
        d = {"version_contrato": 1, "tipo": "embeddings", "accion": "probar", "motor_id": "egemma",
             "prueba_id": "embedding-pares-v1"}
        d.update(c)
        return d

    def error(self, **c):
        with self.assertRaises(self.p.ErrorEntrada) as e:
            self.p.validar(self.datos(**c))
        return e.exception.codigo

    def test_validacion_cerrada(self):
        self.assertEqual(self.p.validar(self.datos())["repeticiones"], 1)
        self.assertEqual(self.p.validar(self.datos(accion="benchmark"))["repeticiones"], 10)
        self.assertEqual(self.error(prueba_id="/etc/passwd"), "entrada")              # nada de rutas
        self.assertEqual(self.error(comando="rm"), "entrada")
        self.assertEqual(self.error(motor_id="laya-mlx"), "motor")
        self.assertEqual(self.error(tipo="decision"), "entrada")
        self.assertEqual(self.error(modelo={"id": "otro"}), "recurso")
        self.assertEqual(self.error(opciones={"dimensions": 100}), "entrada")
        self.assertEqual(self.error(opciones={"repeticiones": 99}), "entrada")
        self.assertEqual(self.error(opciones={"url": "http://x"}), "entrada")

    def test_medidas_de_embeddings_con_el_fixture(self):
        def pedir(url, cuerpo):
            self.assertEqual((url, cuerpo["model"]), ("http://127.0.0.1:8737/v1/embeddings", "embeddinggemma-2"))
            datos = []
            for i, _ in enumerate(cuerpo["input"]):
                caso, k = divmod(i, 3)
                datos.append({"index": i, "embedding": [1.0, 0.0] if k < 2 else [0.0, 1.0]})   # ancla≈positivo
            return {"data": datos, "usage": {"prompt_tokens": 200}}
        r = self.p.medir_embeddings({**self.p.validar(self.datos(opciones={"repeticiones": 3})), "repeticiones": 3},
                                    pedir=pedir)
        self.assertEqual((r["dimension"], r["acierto"], r["similitud_positiva"], r["similitud_negativa"], r["textos"]),
                         (2, 1.0, 1.0, 0.0, 18))
        self.assertIsNotNone(r["latencia_p50_ms"])

    def test_medidas_de_decision_sin_ejecutar_nada(self):
        respuestas = {"read": {"label": "read", "recommendation": "read", "inference_ms": 20},
                      "build": {"label": "build", "recommendation": "uncertain", "inference_ms": 21},
                      "review": {"label": "build", "recommendation": "uncertain", "inference_ms": 22},
                      "other": {"label": "other", "recommendation": "uncertain", "inference_ms": 19}}
        casos = {c["texto"]: c["esperado"] for c in self.p.fixture("decision-ruta-v1")["casos"]}
        prueba = self.p.validar(self.datos(tipo="decision", motor_id="laya-mlx", prueba_id="decision-ruta-v1"))
        r = self.p.medir_decision(prueba, consultar=lambda texto: respuestas[casos[texto]])
        self.assertEqual((r["casos"], r["acierto"], r["cobertura"], r["ece"], r["brier"]), (9, round(7 / 9, 4), round(3 / 9, 4), None, None))
        self.assertEqual(r["acierto_cubiertos"], 1.0)
        self.assertIn("motivo_sin_calibracion", r)

    def test_trabajo_completo_aplazado_y_cancelado(self):
        sal = self.p.iniciar(self.datos(), lanzar=lambda j: None)
        self.assertEqual((sal["estado"], sal["tipo"], sal["cancelable"]), ("aceptado", "probar_modelo", True))
        fin = self.p.ejecutar(sal["job_id"], medir=lambda prueba, **k: {"tipo": "embeddings", "dimension": 768},
                              memoria=lambda b: (True, ""))
        est = self.p.estado(sal["job_id"])
        self.assertEqual((fin["estado"], est["resultado"]["dimension"], est["resultado"]["prueba_id"]),
                         ("completado", 768, "embedding-pares-v1"))
        sal = self.p.iniciar(self.datos(), lanzar=lambda j: None)
        with mock.patch.object(self.p, "ESPERA_MAX_S", 0):
            self.p.ejecutar(sal["job_id"], memoria=lambda b: (False, "poca"), dormir=lambda s: None)
        est = self.p.estado(sal["job_id"])
        self.assertEqual(est["estado"], "completado")
        self.assertIn("no se desplazó a nadie", est["aplazado"]["motivo"])
        sal = self.p.iniciar(self.datos(), lanzar=lambda j: None)
        self.assertEqual(self.p.cancelar(sal["job_id"])["estado"], "cancelado")
        self.assertIsNone(self.p.estado("no-existe"))

    def test_despacho(self):
        from gestor_modelos import app_api
        d = app_api.despachar(["modelo-probar", "--json-stdin"], stdin=io.StringIO(json.dumps(self.datos(motor_id="x"))))
        self.assertEqual(d["error"]["codigo"], "motor")


if __name__ == "__main__":
    unittest.main()
