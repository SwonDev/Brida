"""Benchmarks por modalidad a partir de las generaciones y de las pruebas de `modelos-servicios`, con sus
condiciones y clave de comparación; la medida estándar prepara, confirma y encadena generaciones (dobles)."""
from __future__ import annotations

import json
import os
import shutil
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
from gestor_modelos.pruebas import entorno  # noqa: E402


from gestor_modelos import rutas  # noqa: E402
from gestor_modelos.pruebas import _firma_clave  # noqa: E402
class TestEnSubproceso(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_en_subproceso(self):
        sandbox = tempfile.mkdtemp(prefix="gestor-b26-", dir=rutas.NVME_PRUEBAS)
        self.addCleanup(shutil.rmtree, sandbox, True)
        r = subprocess.run([sys.executable, "-m", "unittest", "gestor_modelos.pruebas.test_benchmark_multimedia", "-v"],
                           cwd=LIB, capture_output=True, text=True,
                           env=entorno.entorno_aislado(sandbox=sandbox, GESTOR_TEST_INTERNO="1", PYTHONDONTWRITEBYTECODE="1"))
        self.assertEqual(r.returncode, 0, r.stdout[-3000:] + r.stderr[-3000:])

        # Cuenta los tests internos del subproceso; 0 ejecutados es fallo.
        m_ran = re.search(r"^Ran (\d+) tests?", r.stderr, re.MULTILINE)
        m_omit = re.search(r"skipped=(\d+)", r.stderr)
        ran = int(m_ran.group(1)) if m_ran else 0
        omitidos = int(m_omit.group(1)) if m_omit else 0
        self.assertGreater(ran - omitidos, 0, f"el subproceso no ejecutó ningún test: {r.stderr[-2000:]}")
        print(f"INTERNO: Ran {ran} tests (omitidos={omitidos})")


class TestPuras(unittest.TestCase):
    def test_cuantizacion_por_nombre(self):
        from gestor_modelos import benchmark_multimedia as b
        casos = {"minimax_h3_fl2va_pruned_int8_convrot.safetensors": "int8_convrot", "Qwen3.6-27B-Q4_K_M.gguf": "q4_k_m",
                 "hf:mlx-community/MiniMax-Music3-mxfp8@x": "mxfp8", "flux2-klein-4b-mflux-q4": "q4",
                 "model-bf16.safetensors": "bf16", "dreamshaper.safetensors": None}
        for nombre, esperada in casos.items():
            self.assertEqual(b.cuantizacion(nombre), esperada, nombre)

    def test_metricas_de_voz_sin_tiempo_de_generacion_no_estiman(self):
        from gestor_modelos import benchmark_multimedia as b
        m = b._metricas_generacion("musica", {"duracion_s": 167.0, "duracion_audio_s": 30.0, "carga_s": None,
                                              "generacion_s": None}, [])
        self.assertIsNone(m["rtf"])                                       # null, nunca estimado con el total
        m = b._metricas_generacion("audio_voz", {"duracion_s": 10, "duracion_audio_s": 5.0, "carga_s": 3.0,
                                                 "generacion_s": 2.5, "arranque_s": 0.5}, [])
        self.assertEqual((m["rtf"], m["veces_tiempo_real"], m["latencia_s"]), (0.5, 2.0, 3.5))


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestLectura(unittest.TestCase):
    def _conf(self, prep):
        """Confirmación firmada para `benchmark_multimedia.ejecutar` (patrón Clave/firma)."""
        from gestor_modelos import firmas
        return _firma_clave.confirmacion(firmas, self.clave, "benchmark_multimedia.ejecutar", prep["confirmacion"]["huella"])

    def setUp(self):
        from gestor_modelos import benchmark_multimedia, rutas, trabajos
        if not rutas.aislado():
            raise AssertionError("prueba sin GESTOR_PRUEBA")
        self.b, self.tm, self.rutas = benchmark_multimedia, trabajos, rutas
        self._tmpfirma = tempfile.mkdtemp(prefix="firma-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(shutil.rmtree, self._tmpfirma, True)
        from gestor_modelos import firmas
        _firma_clave.limpiar_estado(firmas, rutas)
        self.clave = _firma_clave.Clave(self._tmpfirma)
        _firma_clave.registrar(firmas, self.clave)
        self.addCleanup(_firma_clave.limpiar_estado, firmas, rutas)

    def generacion(self, **receta_extra):
        receta = {"tipo": "imagen", "modo": "txt2img", "motor_id": "comfyui", "plantilla": {"id": "sdxl-txt2img"},
                  "modelo": {"id": "checkpoints/x-int8.safetensors", "sha256": "a" * 64, "familia": "sdxl"},
                  "parametros": {"ancho": 1024, "alto": 1024, "pasos": 8, "lote": 1}, "loras": [], "prompt": "secreto",
                  **receta_extra}
        t = self.tm.registrar("generar", {"receta": receta, "salidas": [], "metricas": {
            "tipo": "imagen", "duracion_s": 20.0, "carga_s": 10.0, "generacion_s": 8.0, "segundos_por_imagen": 8.0,
            "imagenes_por_s": 0.125, "segundos_por_paso": 1.0, "resolucion": "1024x1024", "motor_version": "v0.46.0",
            "estado_termico": {"inicio": {"nivel": "nominal"}, "fin": {"nivel": "nominal"}}}})
        self.tm.actualizar(t["id"], estado="completado")
        return t["id"]

    def test_misma_condicion_misma_serie_y_otra_lora_aparte(self):
        a, b_ = self.generacion(), self.generacion()
        c = self.generacion(loras=[{"id": "loras/estilo.safetensors", "peso": 0.8}])
        d = self.b.leer(modalidad="imagen")
        por = {m["job_id"]: m for m in d["medidas"]}
        self.assertEqual(por[a]["clave_comparacion"], por[b_]["clave_comparacion"])
        self.assertNotEqual(por[a]["clave_comparacion"], por[c]["clave_comparacion"])
        serie = next(s for s in d["series"] if s["clave_comparacion"] == por[a]["clave_comparacion"])
        self.assertEqual((serie["n"], serie["metrica"], serie["mediana"], serie["mejor"]), (2, "segundos_por_imagen", 8.0, "menor"))
        self.assertEqual(por[a]["condiciones"]["cuantizacion"], "int8")
        self.assertEqual(por[a]["estado_termico"]["inicio"]["nivel"], "nominal")
        self.assertNotIn("secreto", json.dumps(d))                          # sin prompts

    def test_pruebas_de_embeddings_y_filtros(self):
        with open(self.rutas.estado("medidas.jsonl"), "a") as f:
            f.write(json.dumps({"fecha": "2026-11-25 05:00:00", "tipo": "embeddings", "modelo": "embeddinggemma-2",
                                "motor": "egemma", "textos_s": 98.2, "tokens_s": 1500, "latencia_p50_ms": 12.0,
                                "job_id": "e1", "accion": "benchmark"}) + "\n")
        d = self.b.leer(modalidad="embeddings")
        self.assertEqual([m["metricas"]["elementos_por_s"] for m in d["medidas"]], [98.2])
        self.assertEqual(self.b.desde_argv(["benchmark-multimedia", "--json", "--modalidad", "texto"])["error"]["codigo"], "entrada")

    def test_medida_estandar_prepara_confirma_y_encadena(self):
        recurso = {"id": "checkpoints/x.safetensors", "sha256": "b" * 64, "familia": "sdxl", "motor": "comfyui",
                   "plantillas": ["sdxl-img2img@v1", "sdxl-txt2img@v1"]}
        from gestor_modelos import generar
        with mock.patch.object(generar, "recursos", lambda: [recurso]), mock.patch.object(generar, "validar", lambda d: None):
            prep = self.b.ejecutar({"version_contrato": 1, "modalidad": "imagen", "modelo": recurso["id"]})
            self.assertEqual(prep["estado"], "preparado")
            self.assertEqual((prep["peticion"]["parametros"]["ancho"], prep["peticion"]["plantilla"]["id"]), (1024, "sdxl-txt2img"))
            sal = self.b.ejecutar({"version_contrato": 1, "modalidad": "imagen", "modelo": recurso["id"], "confirmacion": self._conf(prep)}, lanzar=lambda j: None)
        self.assertEqual(sal["estado"], "aceptado")
        iniciadas = []
        falso = type("G", (), {"iniciar": staticmethod(lambda d, benchmark=False: iniciadas.append(benchmark) or {"job_id": f"g{len(iniciadas)}"}),
                               "estado": staticmethod(lambda j: {"estado": "completado"})})
        self.b.ejecutar_trabajo(sal["job_id"], generar_mod=falso, dormir=lambda s: None)
        e = self.b.estado(sal["job_id"])
        self.assertEqual((e["estado"], e["hijos"], iniciadas), ("completado", ["g1", "g2"], [True, True]))
        # Vídeo ya tiene medida estándar; el modelo «x» no existe, así que el
        # rechazo correcto es «modelo». 3D sigue sin medida estándar (necesita imagen).
        self.assertEqual(self.b.preparar({"version_contrato": 1, "modalidad": "video", "modelo": "x"})["error"]["codigo"],
                         "modelo")
        self.assertEqual(self.b.preparar({"version_contrato": 1, "modalidad": "3d", "modelo": "x"})["error"]["codigo"],
                         "modalidad")


if __name__ == "__main__":
    unittest.main()
