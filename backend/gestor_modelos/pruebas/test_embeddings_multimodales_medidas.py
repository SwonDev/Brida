"""Hardware en el historial, trabajos de todas las modalidades, parámetros de la medida multimedia y la firma
`benchmark.ejecutar` como acción de primera clase.

Todo se ejecuta en un subproceso con `GESTOR_PRUEBA`: no se mide ningún benchmark ni se toca el Llavero real.
"""
from __future__ import annotations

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
from gestor_modelos.pruebas import _parches_motores as parches_motores
BASE_TMP = rutas.NVME_PRUEBAS


class TestEnSubproceso(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_en_subproceso(self):
        os.makedirs(BASE_TMP, exist_ok=True)
        sandbox = tempfile.mkdtemp(prefix="gestor-bench01-", dir=BASE_TMP)
        self.addCleanup(shutil.rmtree, sandbox, True)
        r = subprocess.run(
            [sys.executable, "-m", "unittest", "gestor_modelos.pruebas.test_embeddings_multimodales_medidas", "-v"],
            cwd=LIB, capture_output=True, text=True,
            env=entorno.entorno_aislado(sandbox=sandbox, GESTOR_TEST_INTERNO="1", PYTHONDONTWRITEBYTECODE="1"))
        self.assertEqual(r.returncode, 0, r.stdout[-4000:] + r.stderr[-4000:])
        m_ran = re.search(r"^Ran (\d+) tests?", r.stderr, re.MULTILINE)
        m_omit = re.search(r"skipped=(\d+)", r.stderr)
        ran = int(m_ran.group(1)) if m_ran else 0
        omitidos = int(m_omit.group(1)) if m_omit else 0
        self.assertGreater(ran - omitidos, 0, f"el subproceso no ejecutó ningún test: {r.stderr[-2000:]}")
        print(f"INTERNO: Ran {ran} tests (omitidos={omitidos})")


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestHardwareEnHistorial(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import mantenimiento_app, rutas
        if not rutas.aislado():
            raise AssertionError("prueba sin GESTOR_PRUEBA")
        self.ma = mantenimiento_app

    def test_historial_publica_chip_ram_macos_y_concurrencia(self):
        fila = {"tipo": "ejecucion", "job_id": "b1", "estado": "completado", "modelo": "qwen-05b",
                "motor": "mlx-serve", "chip": "Apple M4 Max", "ram_gib": 128.0, "macos": "15.6",
                "concurrente_pedido": True, "medidas_pedidas": ["ttft"], "medidas_registradas": ["benchmark"],
                "resultado": {"ttft_s": 0.4}, "fecha": "2026-11-30 12:00:00"}
        h = self.ma.historial_benchmark(leer=lambda: [fila], trabajos_mod=_TrabajosVacios())
        e = h["ejecuciones"][0]
        self.assertEqual((e["chip"], e["ram_gib"], e["macos"], e["concurrente"]),
                         ("Apple M4 Max", 128.0, "15.6", True))

    def test_ejecucion_nueva_guarda_el_hardware_de_la_maquina(self):
        from gestor_modelos.pruebas.test_app_mantenimiento import TestB16Benchmark
        caso = TestB16Benchmark("test_completo_traduce_las_medidas")
        caso.setUp()
        hardware = {"chip": "Apple M4 Max", "ram_gib": 128.0, "macos": "15.6"}
        with mock.patch.object(self.ma, "hardware_benchmark", return_value=hardware):
            sal = caso.correr(caso._orden(), caso.deps())
        self.assertEqual(sal["estado"], "completado")
        h = self.ma.historial_benchmark(leer=lambda: [], trabajos_mod=_TrabajosVacios())
        # La fila se escribió en medidas.jsonl; el historial la publica con hardware.
        h = self.ma.historial_benchmark(trabajos_mod=_TrabajosVacios())
        ejecucion = h["ejecuciones"][0]
        self.assertEqual((ejecucion["chip"], ejecucion["ram_gib"], ejecucion["macos"]),
                         ("Apple M4 Max", 128.0, "15.6"))


class _TrabajosVacios:
    def listar(self):
        return []


class _Trabajos:
    def __init__(self, filas):
        self.filas = filas

    def listar(self):
        return self.filas


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestHistorialDeTrabajos(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import mantenimiento_app, rutas
        if not rutas.aislado():
            raise AssertionError("prueba sin GESTOR_PRUEBA")
        self.ma = mantenimiento_app

    def test_todas_las_modalidades_y_estados_salen_en_el_historial(self):
        filas = [
            {"id": "b-texto", "tipo": "benchmark", "estado": "completado",
             "meta": {"benchmark": {"modelo": "qwen", "motor": "mlx-serve"}}, "actualizado": 10},
            {"id": "b-img", "tipo": "benchmark_multimedia", "estado": "fallido",
             "meta": {"peticion": {"tipo": "imagen", "modelo": {"id": "sdxl"}, "motor_id": "comfyui"},
                      "error": {"codigo": "ejecucion", "mensaje": "sin memoria"}}, "actualizado": 9},
            {"id": "g-voz", "tipo": "generar", "estado": "cancelado",
             "meta": {"receta": {"tipo": "audio_voz", "modelo": {"id": "kokoro"}, "motor_id": "mlx-audio"}},
             "actualizado": 8},
            {"id": "p-emb", "tipo": "probar_modelo", "estado": "completado",
             "meta": {"prueba": {"tipo": "embeddings", "modelo": "embeddinggemma-2", "motor_id": "egemma"}},
             "actualizado": 7},
        ]
        h = self.ma.historial_benchmark(leer=lambda: [], trabajos_mod=_Trabajos(filas))
        self.assertEqual(h["total_trabajos"], 4)
        por_id = {t["job_id"]: t for t in h["trabajos"]}
        self.assertEqual(por_id["b-texto"]["modalidad"], "texto")
        self.assertEqual(por_id["b-img"]["modalidad"], "imagen")
        self.assertEqual(por_id["g-voz"]["modalidad"], "audio_voz")
        self.assertEqual(por_id["p-emb"]["modalidad"], "embeddings")
        self.assertEqual(por_id["b-img"]["estado"], "fallido")
        self.assertEqual(por_id["b-img"]["error"]["codigo"], "ejecucion")
        self.assertEqual(por_id["g-voz"]["estado"], "cancelado")

    def test_las_generaciones_internas_cuelgan_de_su_medida(self):
        receta = {"tipo": "imagen", "modelo": {"id": "sdxl"}, "motor_id": "comfyui"}
        filas = [
            {"id": "b-img", "tipo": "benchmark_multimedia", "estado": "completado",
             "meta": {"peticion": {"tipo": "imagen", "modelo": {"id": "sdxl"}, "motor_id": "comfyui"},
                      "hijos": ["g1", "g2"]}, "actualizado": 10},
            {"id": "g1", "tipo": "generar", "estado": "completado",
             "meta": {"benchmark_multimedia": True, "receta": receta}, "actualizado": 9},
            {"id": "g2", "tipo": "generar", "estado": "fallido",
             "meta": {"benchmark_multimedia": True, "receta": receta}, "actualizado": 8},
            {"id": "g-normal", "tipo": "generar", "estado": "completado",
             "meta": {"receta": receta}, "actualizado": 7},
        ]
        h = self.ma.historial_benchmark(leer=lambda: [], trabajos_mod=_Trabajos(filas))
        # Las dos hijas de la medida no se publican como trabajos aparte: la
        # medida padre las representa y publica cuántas lanzó.
        self.assertEqual([t["job_id"] for t in h["trabajos"]], ["b-img", "g-normal"])
        self.assertEqual(h["total_trabajos"], 2)
        self.assertEqual(next(t for t in h["trabajos"] if t["job_id"] == "b-img")["hijos"], 2)
        self.assertEqual(next(t for t in h["trabajos"] if t["job_id"] == "g-normal")["hijos"], 0)


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestMedidaMultimediaConParametros(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import benchmark_multimedia, rutas
        if not rutas.aislado():
            raise AssertionError("prueba sin GESTOR_PRUEBA")
        self.b = benchmark_multimedia
        self.recurso = {"id": "sdxl/x.safetensors", "sha256": "b" * 64, "familia": "sdxl",
                        "plantillas": ["sdxl-txt2img@v1"]}
        self.plantilla = {"id": "sdxl-txt2img", "version": 1, "motor": "comfyui", "tipo": "imagen",
                          "modo": "txt2img",
                          "parametros": {"seed": {"tipo": "semilla"},
                                         "pasos": {"tipo": "entero", "min": 1, "max": 50, "defecto": 20},
                                         "ancho": {"tipo": "entero", "min": 512, "max": 2048, "multiplo": 64,
                                                   "defecto": 1024},
                                         "alto": {"tipo": "entero", "min": 512, "max": 2048, "multiplo": 64,
                                                  "defecto": 1024}}}

    def _parche(self, plantilla=None):
        from gestor_modelos import generar, motores
        return (
            mock.patch.object(generar, "recursos", lambda: [self.recurso]),
            mock.patch.object(generar, "plantillas", lambda: {("sdxl-txt2img", 1): plantilla or self.plantilla}),
            mock.patch.object(generar, "validar", lambda datos: None),
            parches_motores.parchear(motores, "version_instalada", lambda motor: "v0.46.0"),
        )

    def test_motor_version_pasos_resolucion_y_concurrencia(self):
        p1, p2, p3, p4 = self._parche()
        with p1, p2, p3, p4:
            prep = self.b.preparar({"version_contrato": 1, "modalidad": "imagen",
                                    "modelo": "sdxl/x.safetensors", "repeticiones": 2,
                                    "motor": "comfyui", "motor_version": "v0.46.0",
                                    "pasos": 12, "resolucion": "768x1024", "concurrencia": 2})
        self.assertEqual(prep["estado"], "preparado", prep.get("error"))
        self.assertEqual(prep["peticion"]["parametros"]["pasos"], 12)
        self.assertEqual((prep["peticion"]["parametros"]["ancho"], prep["peticion"]["parametros"]["alto"]),
                         (768, 1024))
        self.assertEqual(prep["opciones"]["concurrencia"], 2)
        self.assertIn("v0.46.0", " ".join(prep["efectos"]))
        p1, p2, p3, p4 = self._parche()
        with p1, p2, p3, p4:
            otra = self.b.preparar({"version_contrato": 1, "modalidad": "imagen",
                                    "modelo": "sdxl/x.safetensors", "motor": "comfyui"})
        self.assertNotEqual(prep["confirmacion"]["huella"], otra["confirmacion"]["huella"])

    def test_motor_desconocido_o_version_distinta_se_rechazan(self):
        p1, p2, p3, p4 = self._parche()
        with p1, p2, p3, p4:
            motor = self.b.preparar({"version_contrato": 1, "modalidad": "imagen",
                                     "modelo": "sdxl/x.safetensors", "motor": "otro"})
            version = self.b.preparar({"version_contrato": 1, "modalidad": "imagen",
                                       "modelo": "sdxl/x.safetensors", "motor": "comfyui",
                                       "motor_version": "v0.0.0"})
            concurrencia = self.b.preparar({"version_contrato": 1, "modalidad": "imagen",
                                            "modelo": "sdxl/x.safetensors", "concurrencia": 9})
        self.assertEqual(motor["error"]["codigo"], "modelo")
        self.assertEqual(version["error"]["codigo"], "motor_version")
        self.assertEqual(concurrencia["error"]["codigo"], "entrada")

    def test_efectos_describen_lo_que_la_peticion_aplica(self):
        p1, p2, p3, p4 = self._parche()
        with p1, p2, p3, p4:
            prep = self.b.preparar({"version_contrato": 1, "modalidad": "imagen",
                                    "modelo": "sdxl/x.safetensors", "pasos": 12, "resolucion": "768x1024"})
            por_omision = self.b.preparar({"version_contrato": 1, "modalidad": "imagen",
                                           "modelo": "sdxl/x.safetensors"})
        self.assertEqual(prep["estado"], "preparado", prep.get("error"))
        efecto = prep["efectos"][0]
        for frase in ("semilla 7", "12 pasos", "resolución 768x1024"):
            self.assertIn(frase, efecto)
        # Sin resolución pedida, se anuncia la de la familia que se aplica de verdad.
        self.assertIn("resolución 1024x1024", por_omision["efectos"][0])
        self.assertNotIn("pasos", por_omision["efectos"][0])

    def test_parametros_que_la_plantilla_no_admite_se_rechazan(self):
        plantilla = {**self.plantilla, "parametros": {
            k: v for k, v in self.plantilla["parametros"].items() if k not in ("pasos", "ancho", "alto")}}
        p1, p2, p3, p4 = self._parche(plantilla)
        with p1, p2, p3, p4:
            pasos = self.b.preparar({"version_contrato": 1, "modalidad": "imagen",
                                     "modelo": "sdxl/x.safetensors", "pasos": 12})
            resolucion = self.b.preparar({"version_contrato": 1, "modalidad": "imagen",
                                          "modelo": "sdxl/x.safetensors", "resolucion": "768x1024"})
        self.assertEqual(pasos["error"]["codigo"], "pasos")
        self.assertEqual(resolucion["error"]["codigo"], "resolucion")
        self.assertEqual(pasos["efectos"], [])
        self.assertEqual(resolucion["efectos"], [])


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestFirmaBenchmark(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import firmas, firmas_ranuras, rutas
        if not rutas.aislado():
            raise AssertionError("prueba sin GESTOR_PRUEBA")
        self.firmas = firmas
        # estas pruebas ejecutan firmas con PRUEBA y sin ranura (config real). La raíz de ranuras
        # se resuelve al usarla y fallaría cerrado con `GESTOR_PRUEBA_RAIZ` activo; se conserva el uso sustituyendo
        # `RAIZ_RANURAS` por una raíz bajo el sandbox que no cuelga de ningún dato (nada en /Volumes).
        anterior = firmas_ranuras.RAIZ_RANURAS
        firmas_ranuras.RAIZ_RANURAS = os.path.join(os.environ["GESTOR_PRUEBA"], "ranuras-sin-datos",
                                                   "DATOS_ANTIGUOS", "Brida", "builds", "ranuras")
        self.addCleanup(setattr, firmas_ranuras, "RAIZ_RANURAS", anterior)
        self.tmp = tempfile.mkdtemp(prefix="claves-bench01-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(shutil.rmtree, self.tmp, True)
        # Este caso registra una clave: se retira al terminar para no volver
        # obligatoria la firma en las pruebas de benchmark que corren después.
        for nombre in (firmas.ESTADO, firmas.NONCES, firmas.AUDITORIA):
            ruta = rutas.estado(nombre)
            self.addCleanup(lambda p=ruta: os.path.exists(p) and os.unlink(p))
        self.clave = _firma_clave.Clave(self.tmp)

    def test_benchmark_ejecutar_es_firmable_y_verifica(self):
        acciones = self.firmas.estado()["acciones"]
        self.assertIn("benchmark.ejecutar", acciones)
        self.assertIn("benchmark_multimedia.ejecutar", acciones)
        self.assertIsNone(self.firmas.registrar({"version_contrato": 1,
                                                 "clave_publica": self.clave.publica})["error"])
        conf = _firma_clave.confirmacion(self.firmas, self.clave, "benchmark.ejecutar", "sha256:huella")
        self.assertIsNone(self.firmas.verificar(conf,
                                                accion="benchmark.ejecutar", huella="sha256:huella"))
        self.assertIsNotNone(self.firmas.verificar(conf,
                                                   accion="benchmark.ejecutar", huella="sha256:huella"))
