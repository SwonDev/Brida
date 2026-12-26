# portabilidad: fixture sintético — descargas, discos y respuestas de red inventadas en el aislamiento de pruebas
"""Pausa automática de descargas cuando falta disco (en caliente y al planificar), reanudación sola al volver el
sitio y reconexión automática de descargas atascadas de Hugging Face.

Todo se prueba con archivos, discos y respuestas inventadas dentro del aislamiento; nunca se toca la cola real.
"""
from __future__ import annotations

import contextlib
import errno
import hashlib
import http.server
import importlib.util
import io
import json
import os
import stat
import sys
import tempfile
import textwrap
import threading
import time
import unittest
from pathlib import Path
from unittest import mock

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)

from gestor_modelos import descargas, espacio, hf, idioma, rangos, rutas  # noqa: E402

GIB = 1024 ** 3


def _esperar(predicado, plazo: float = 3.0) -> None:
    limite = time.monotonic() + plazo
    while time.monotonic() < limite:
        if predicado():
            return
        time.sleep(0.01)
    raise AssertionError("no ha llegado a tiempo lo que se esperaba")


class TestPausaPorEspacio(unittest.TestCase):
    def setUp(self):
        self.d = descargas
        with self.d._escritura():
            self.d._guardar([])
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.log = mock.patch.object(self.d, "_log").start()
        self.addCleanup(mock.patch.stopall)

    def fila(self, tid: str) -> dict:
        return next(x for x in self.d.cola() if x["id"] == tid)

    def encolar(self) -> str:
        return self.d.encolar({"origen": "hf", "repo": "org/modelo"}, {"que": "org/modelo"})["id"]

    def pausada_por_espacio(self, destino: str) -> str:
        tid = self.encolar()
        self.d._actualizar(tid, estado="pausada", motivo_pausa="espacio", bytes_total=100 * GIB, bytes_hechos=10 * GIB,
                           mensaje=idioma.texto("cola_pausada_espacio"),
                           plan={"origen": "hf", "repo": "org/modelo", "destino": destino})
        return tid

    @contextlib.contextmanager
    def a_la_vez(self, accion):
        """La persona hace `accion` justo después de decidir y antes de que el servicio entre a escribir la cola."""
        original, hecho, quien = self.d._escritura, threading.Event(), []

        @contextlib.contextmanager
        def escritura():
            if not hecho.is_set() and (not quien or threading.current_thread() is quien[0]):
                hecho.set()
                accion()
            with original():
                yield
        with mock.patch.object(self.d, "_escritura", escritura):
            yield quien, hecho

    def test_el_espacio_se_mide_con_el_margen_de_siempre(self):
        necesario, sin_mirar = espacio.requerido_bytes(10 * GIB), (True, idioma.texto("cola_espacio_sin_mirar"))
        self.assertEqual(self.d._estado_espacio(self.tmp.name, 10 * GIB, libre=necesario - 1), (True, None))
        self.assertEqual(self.d._estado_espacio(self.tmp.name, 10 * GIB, libre=necesario), (False, None))
        self.assertEqual(self.d._estado_espacio(os.path.join(self.tmp.name, "no-existe"), 10 * GIB), sin_mirar)
        with mock.patch.object(self.d.shutil, "disk_usage", side_effect=OSError(errno.EACCES, "sin permiso")):
            self.assertEqual(self.d._estado_espacio(self.tmp.name, 10 * GIB), sin_mirar)

    def test_la_vigilancia_pausa_en_caliente_y_reanuda_sola_al_volver_el_espacio(self):
        tid = self.encolar()
        self.d._actualizar(tid, estado="descargando", bytes_total=100 * GIB, bytes_hechos=10 * GIB,
                           plan={"origen": "hf", "repo": "org/modelo", "destino": self.tmp.name})
        pausa, parar, salir = threading.Event(), threading.Event(), threading.Event()
        libre = [2 * GIB]
        with mock.patch.object(self.d, "INTERVALO_ESPACIO", 0.01):
            hilo = threading.Thread(target=self.d._vigilar_espacio, daemon=True,
                                    args=(tid, self.tmp.name, 100 * GIB, lambda: 10 * GIB, pausa, parar, salir,
                                          lambda: libre[0]))
            hilo.start()
            try:
                _esperar(lambda: self.fila(tid)["estado"] == "pausada")
                fila = self.fila(tid)
                self.assertEqual(fila.get("motivo_pausa"), "espacio")
                self.assertEqual(fila["mensaje"], idioma.texto("cola_pausada_espacio"))
                self.assertTrue(pausa.is_set())
                # Mientras siga sin sitio no se reanuda sola.
                time.sleep(0.05)
                self.assertEqual(self.fila(tid)["estado"], "pausada")
                libre[0] = 200 * GIB
                _esperar(lambda: self.fila(tid)["estado"] == "descargando")
                fila = self.fila(tid)
                self.assertIsNone(fila.get("motivo_pausa"))
                self.assertEqual(fila["mensaje"], idioma.texto("cola_reanudada_espacio"))
                self.assertFalse(pausa.is_set())
            finally:
                salir.set()
                hilo.join(2)

    def test_la_pausa_manual_no_se_reanuda_sola(self):
        tid = self.encolar()
        self.d._actualizar(tid, estado="descargando", bytes_total=100 * GIB)
        self.assertIn("pausada", self.d.pausar(tid))
        self.assertIsNone(self.fila(tid).get("motivo_pausa"))
        # Una pausa por espacio que la persona convierte en manual tampoco se reanuda sola.
        self.d._actualizar(tid, estado="pausada", motivo_pausa="espacio")
        self.assertIn("pausada", self.d.pausar(tid))
        self.assertIsNone(self.fila(tid).get("motivo_pausa"))
        pausa, parar, salir = threading.Event(), threading.Event(), threading.Event()
        with mock.patch.object(self.d, "INTERVALO_ESPACIO", 0.01):
            hilo = threading.Thread(target=self.d._vigilar_espacio, daemon=True,
                                    args=(tid, self.tmp.name, 100 * GIB, lambda: 0, pausa, parar, salir,
                                          lambda: 500 * GIB))
            hilo.start()
            try:
                time.sleep(0.05)
                self.assertEqual(self.fila(tid)["estado"], "pausada")
                self.assertFalse(pausa.is_set())
            finally:
                salir.set()
                hilo.join(2)

    def test_revisar_reanuda_la_pausada_por_espacio_solo_cuando_hay_sitio(self):
        tid = self.encolar()
        self.d._actualizar(tid, estado="pausada", motivo_pausa="espacio", bytes_total=100 * GIB,
                           bytes_hechos=10 * GIB, mensaje=idioma.texto("cola_pausada_espacio"),
                           plan={"origen": "hf", "repo": "org/modelo", "destino": self.tmp.name})
        with mock.patch.object(self.d, "_almacen_caido", return_value=None), \
                mock.patch.object(self.d, "_estado_espacio", return_value=(True, None)) as estado:
            self.assertFalse(self.d.revisar())
            self.assertTrue(estado.called)
        self.assertEqual(self.fila(tid)["estado"], "pausada")
        with mock.patch.object(self.d, "_almacen_caido", return_value=None), \
                mock.patch.object(self.d, "_estado_espacio", return_value=(False, None)):
            self.assertTrue(self.d.revisar())
        fila = self.fila(tid)
        self.assertEqual(fila["estado"], "en cola")
        self.assertIsNone(fila.get("motivo_pausa"))
        self.assertEqual(fila["mensaje"], idioma.texto("cola_reanudada_espacio"))
        self.assertFalse(fila.get("reintento"))

    def test_trabajar_pausa_si_el_disco_se_llena_en_vez_de_dar_fallo(self):
        tid = self.encolar()
        error = RuntimeError("no hay espacio suficiente en el volumen de destino: hacen falta 30 GB y quedan 2 GB")
        with mock.patch.object(self.d, "_procesar", side_effect=error), \
                mock.patch.object(self.d, "_almacen_caido", return_value=None):
            self.assertEqual(self.d.trabajar(), 0)
        fila = self.fila(tid)
        self.assertEqual(fila["estado"], "pausada")
        self.assertEqual(fila.get("motivo_pausa"), "espacio")
        self.assertEqual(fila["mensaje"], idioma.texto("cola_pausada_espacio"))
        self.assertIsNone(fila.get("pid"))
        self.assertTrue(self.d._error_sin_espacio(OSError(errno.ENOSPC, "No space left on device")))
        self.assertFalse(self.d._error_sin_espacio(RuntimeError("otra cosa")))

    def test_el_aprovisionamiento_espera_espacio_si_la_pausa_es_por_espacio(self):
        from gestor_modelos import aprovision_ejecutor
        fila = {"id": "sintetico", "estado": "pausada", "motivo_pausa": "espacio",
                "mensaje": idioma.texto("cola_pausada_espacio")}
        with mock.patch.object(self.d, "cola", return_value=[fila]):
            with self.assertRaises(aprovision_ejecutor.Detenida) as cm:
                aprovision_ejecutor._esperar_fila("sintetico", "voz", "candidato", lambda s: None)
        self.assertEqual((cm.exception.estado, cm.exception.codigo), ("esperando_espacio", "espacio"))

    def test_revisar_no_reanuda_si_la_carpeta_de_destino_no_esta_y_dice_que_pasa(self):
        destino = os.path.join(self.tmp.name, "quitada")
        tid = self.pausada_por_espacio(destino)
        with mock.patch.object(self.d, "_almacen_caido", return_value=None):
            self.assertFalse(self.d.revisar())
            fila = self.fila(tid)
            self.assertEqual((fila["estado"], fila.get("motivo_pausa")), ("pausada", "espacio"))
            self.assertEqual(fila["mensaje"], idioma.texto("cola_espacio_sin_mirar"))
            # Al volver la carpeta sin sitio, el mensaje deja de decir que no se puede mirar.
            os.makedirs(destino)
            with mock.patch.object(self.d.shutil, "disk_usage", return_value=mock.Mock(free=1)):
                self.assertFalse(self.d.revisar())
            self.assertEqual(self.fila(tid)["mensaje"], idioma.texto("cola_pausada_espacio"))
            with mock.patch.object(self.d.shutil, "disk_usage", return_value=mock.Mock(free=900 * GIB)):
                self.assertTrue(self.d.revisar())
        self.assertEqual(self.fila(tid)["estado"], "en cola")

    def test_revisar_no_reanuda_lo_que_la_persona_pausa_o_cancela_a_la_vez(self):
        for accion, estado in ((self.d.pausar, "pausada"), (self.d.cancelar, "cancelado")):
            with self.subTest(estado=estado):
                tid = self.pausada_por_espacio(self.tmp.name)
                with mock.patch.object(self.d, "_almacen_caido", return_value=None), \
                        mock.patch.object(self.d.shutil, "disk_usage", return_value=mock.Mock(free=900 * GIB)), \
                        self.a_la_vez(lambda: accion(tid)):
                    self.assertFalse(self.d.revisar())
                fila = self.fila(tid)
                self.assertEqual((fila["estado"], fila.get("motivo_pausa")), (estado, None))

    def test_revisar_no_devuelve_a_la_cola_una_cortada_que_se_cancela_a_la_vez(self):
        tid = self.encolar()
        self.d._actualizar(tid, estado="descargando", bytes_total=100, bytes_hechos=10)
        with mock.patch.object(self.d, "_almacen_caido", return_value=None), self.a_la_vez(lambda: self.d.cancelar(tid)):
            self.d.revisar()
        self.assertEqual(self.fila(tid)["estado"], "cancelado")

    def _vigilar_con_choque(self, tid, accion, libre):
        """Una vuelta de la vigilancia con `accion` de la persona colada entre medir el disco y escribir la cola."""
        pausa, parar, salir = threading.Event(), threading.Event(), threading.Event()
        with mock.patch.object(self.d, "INTERVALO_ESPACIO", 0.01), self.a_la_vez(lambda: accion(tid)) as (quien, hecho):
            hilo = threading.Thread(target=self.d._vigilar_espacio, daemon=True,
                                    args=(tid, self.tmp.name, 100 * GIB, lambda: 10 * GIB, pausa, parar, salir,
                                          lambda: libre))
            quien.append(hilo)
            hilo.start()
            try:
                _esperar(hecho.is_set)
                time.sleep(0.08)   # unas cuantas vueltas más, por si la pisa después
            finally:
                salir.set()
                hilo.join(2)
        return pausa, parar

    def test_la_vigilancia_no_pisa_una_pausa_manual_hecha_a_la_vez(self):
        tid = self.encolar()
        self.d._actualizar(tid, estado="descargando", bytes_total=100 * GIB, bytes_hechos=10 * GIB)
        pausa, parar = self._vigilar_con_choque(tid, self.d.pausar, 2 * GIB)
        fila = self.fila(tid)
        self.assertEqual((fila["estado"], fila.get("motivo_pausa")), ("pausada", None))
        self.assertEqual(fila["mensaje"], idioma.texto("cola_pausada"))
        self.assertFalse(pausa.is_set() or parar.is_set())

    def test_la_vigilancia_no_reactiva_una_descarga_pausada_o_cancelada_a_la_vez(self):
        for accion, estado in ((self.d.pausar, "pausada"), (self.d.cancelar, "cancelado")):
            with self.subTest(estado=estado):
                tid = self.pausada_por_espacio(self.tmp.name)
                _, parar = self._vigilar_con_choque(tid, accion, 900 * GIB)
                fila = self.fila(tid)
                self.assertEqual((fila["estado"], fila.get("motivo_pausa")), (estado, None))
                self.assertEqual(parar.is_set(), estado == "cancelado")

    def test_la_vigilancia_no_reanuda_si_no_se_puede_mirar_la_carpeta_de_destino(self):
        destino = os.path.join(self.tmp.name, "desaparece")
        tid = self.pausada_por_espacio(destino)
        pausa, parar, salir = threading.Event(), threading.Event(), threading.Event()
        pausa.set()
        with mock.patch.object(self.d, "INTERVALO_ESPACIO", 0.01):
            hilo = threading.Thread(target=self.d._vigilar_espacio, daemon=True,
                                    args=(tid, destino, 100 * GIB, lambda: 10 * GIB, pausa, parar, salir))
            hilo.start()
            try:
                _esperar(lambda: self.fila(tid)["mensaje"] == idioma.texto("cola_espacio_sin_mirar"))
                time.sleep(0.05)
            finally:
                salir.set()
                hilo.join(2)
        fila = self.fila(tid)
        self.assertEqual((fila["estado"], fila.get("motivo_pausa")), ("pausada", "espacio"))
        self.assertTrue(pausa.is_set())

    def test_el_disco_lleno_no_convierte_en_automatica_una_pausa_de_la_persona(self):
        for accion, estado in ((self.d.pausar, "pausada"), (self.d.cancelar, "cancelado")):
            with self.subTest(estado=estado):
                tid = self.encolar()

                def procesar(t):
                    self.d._actualizar(tid, estado="descargando", pid=1, inicio="ayer")
                    accion(tid)
                    raise OSError(errno.ENOSPC, "No space left on device")
                with mock.patch.object(self.d, "_procesar", procesar), \
                        mock.patch.object(self.d, "_almacen_caido", return_value=None):
                    self.assertEqual(self.d.trabajar(), 0)
                fila = self.fila(tid)
                self.assertEqual((fila["estado"], fila.get("motivo_pausa")), (estado, None))

    def _procesar(self, tid, descargar, comprobar_espacio=None):
        """El recorrido real de una descarga de Hugging Face hasta la verificación, con la red cambiada por `descargar`."""
        self.nube = os.path.join(self.tmp.name, "hub")
        plan = {"origen": "hf", "repo": "org/modelo", "sha": "a" * 40, "bytes": 10, "destino": self.nube,
                "plan": {"patrones": ["*.json"], "archivos": ["config.json"]}, "archivos_info": []}
        self.d._actualizar(tid, plan=plan)
        with mock.patch.object(self.d, "_exigir_aceptacion_local"), mock.patch.object(rutas, "exigir_nvme"), \
                mock.patch.object(rutas, "HF_HUB", self.nube), mock.patch.object(self.d.credenciales, "leer", return_value=None), \
                mock.patch.object(self.d, "_almacen_caido", return_value=None), \
                mock.patch.object(self.d, "_espacio", comprobar_espacio or (lambda *a: None)), \
                mock.patch.object(self.d, "_archivos_exactos", return_value=None), \
                mock.patch.object(hf, "descargar", descargar), \
                mock.patch.object(hf, "info_modelo", side_effect=RuntimeError("llega a la verificación")):
            self.d.trabajar()

    def test_cancelar_al_acabar_la_descarga_no_la_pasa_a_verificando(self):
        tid = self.encolar()

        def descargar(*a, **k):
            self.d.cancelar(tid)
            return "/instantanea"
        self._procesar(tid, descargar)
        self.assertEqual(self.fila(tid)["estado"], "cancelado")

    def test_una_descarga_normal_si_llega_a_verificarse_y_la_vigilancia_acaba_con_ella(self):
        tid = self.encolar()
        self._procesar(tid, lambda *a, **k: "/instantanea")
        fila = self.fila(tid)
        self.assertEqual((fila["estado"], fila["mensaje"]), ("fallo", "llega a la verificación"))
        self.assertEqual([h.name for h in threading.enumerate() if "_vigilar_espacio" in h.name], [])

    def test_cancelar_mientras_espera_en_la_cola_no_la_pone_a_preparar(self):
        tid = self.encolar()
        pendiente = self.fila(tid)
        self.d.cancelar(tid)
        with mock.patch.object(self.d, "_exigir_aceptacion_local"), mock.patch.object(rutas, "exigir_nvme"), \
                self.assertRaises(self.d._TurnoCedido):
            self.d._procesar(pendiente)
        self.assertEqual(self.fila(tid)["estado"], "cancelado")

    def test_en_un_mac_nuevo_la_pausa_por_espacio_se_reanuda_aunque_no_se_hubiera_bajado_nada(self):
        tid = self.encolar()

        def sin_sitio(*a):
            raise RuntimeError("no hay espacio suficiente en el volumen de destino")
        self._procesar(tid, lambda *a, **k: self.fail("no debe bajar nada"), sin_sitio)
        self.assertEqual(self.fila(tid).get("motivo_pausa"), "espacio")
        with mock.patch.object(self.d, "_almacen_caido", return_value=None), \
                mock.patch.object(self.d.shutil, "disk_usage", return_value=mock.Mock(free=900 * GIB)):
            self.assertTrue(self.d.revisar())
        self.assertEqual(self.fila(tid)["estado"], "en cola")


class TestReconexion(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)

    def test_rangos_reconecta_desde_el_ultimo_byte_sin_repetir_el_trozo(self):
        tam, mitad = 4096, 2000
        datos = bytes(range(256)) * (tam // 256)
        sha256 = hashlib.sha256(datos).hexdigest()
        peticiones: list[tuple[int, int, float | None]] = []

        class Cortada:
            def __init__(self, contenido: bytes):
                self.io = io.BytesIO(contenido)
                self.primera = True

            def read(self, n: int) -> bytes:
                if self.primera:
                    self.primera = False
                    return self.io.read(mitad)
                raise TimeoutError("timed out")

            def close(self) -> None:
                pass

        def abrir(url, *, token=None, cabeceras=None, **opciones):
            ini, fin = (int(x) for x in cabeceras["Range"].removeprefix("bytes=").split("-"))
            peticiones.append((ini, fin, opciones.get("timeout")))
            respuesta = mock.Mock()
            respuesta.status = 206
            respuesta.headers = {"Content-Range": f"bytes {ini}-{fin}/{tam}"}
            if len(peticiones) == 1:
                respuesta.read = Cortada(datos[ini:ini + mitad]).read
            else:
                cuerpo = io.BytesIO(datos[ini:fin + 1])
                respuesta.read = cuerpo.read
            respuesta.close = lambda: None
            return respuesta

        with mock.patch.object(hf, "abrir", abrir), \
                mock.patch.object(rangos, "time", mock.Mock(sleep=lambda s: None)), \
                mock.patch.object(espacio, "comprobar"):
            ruta = rangos.descargar_archivo("org/modelo", "a" * 40, "pesos.gguf", sha256, tam, self.tmp.name)
        with open(ruta, "rb") as f:
            self.assertEqual(f.read(), datos)
        self.assertEqual(len(peticiones), 2)
        self.assertEqual(peticiones[0], (0, tam - 1, rangos.SIN_AVANCE_S))
        self.assertEqual(peticiones[1], (mitad, tam - 1, rangos.SIN_AVANCE_S), "reconecta desde donde iba")

    GUION = '''#!{python}
import json, os, runpy, sys, threading, time, types
entrada = sys.stdin.read()
datos = json.loads(entrada)
marca = os.path.join(datos["cache_dir"], "intento.json")
intento = json.load(open(marca))["n"] + 1 if os.path.exists(marca) else 1
json.dump({{"n": intento}}, open(marca, "w"))
sys.stdin = __import__("io").StringIO(entrada)
def snapshot_download(**kw):
{cuerpo}
    carpeta = os.path.join(kw["cache_dir"], "models--" + kw["repo_id"].replace("/", "--"), "snapshots", kw["revision"])
    os.makedirs(carpeta, exist_ok=True)
    return carpeta
modulo = types.ModuleType("huggingface_hub")
modulo.snapshot_download = snapshot_download
sys.modules["huggingface_hub"] = modulo
runpy.run_path(sys.argv[-1], run_name="__main__")
'''

    def descargar_con(self, cuerpo: str, sin_avance: float) -> int:
        """Baja con el descargador de verdad y una biblioteca falsa que hace `cuerpo`. Devuelve cuántos hijos hicieron falta."""
        nvme = os.path.join(self.tmp.name, "NVME")
        cache = os.path.join(nvme, "huggingface", "hub")
        os.makedirs(cache)
        falso = os.path.join(self.tmp.name, "falso-python")
        with open(falso, "w", encoding="utf-8") as fh:
            fh.write(self.GUION.format(python=sys.executable, cuerpo=textwrap.indent(cuerpo, "    ")))
        os.chmod(falso, os.stat(falso).st_mode | stat.S_IXUSR)
        sha = "c" * 40
        with mock.patch.object(rutas, "NVME", nvme), mock.patch.object(hf, "_python_hf", return_value=falso), \
                mock.patch.object(hf, "INTERVALO_PROGRESO", 0.05), mock.patch.object(hf, "SIN_AVANCE_S", sin_avance), \
                mock.patch.object(descargas, "_log") as self.registro:
            try:
                ruta = hf.descargar("org/modelo", sha, ["*.json"], cache_dir=cache, archivos=[])
                self.assertEqual(ruta, os.path.join(cache, "models--org--modelo", "snapshots", sha))
            finally:
                with open(os.path.join(cache, "intento.json"), encoding="utf-8") as fh:
                    intentos = json.load(fh)["n"]
        return intentos

    def registrado(self) -> str:
        return " ".join(str(c.args[0]) for c in self.registro.call_args_list)

    def test_un_descargador_colgado_se_relanza_y_lo_que_escribio_queda_en_el_registro(self):
        # Más que un latido: si el hijo avisara siempre de que sigue vivo, un atasco de verdad no se vería nunca.
        cuerpo = ('if intento == 1:\n'
                  '    print("la conexión no contesta", file=sys.stderr, flush=True)\n'
                  '    threading.Event().wait(60)')
        inicio = time.monotonic()
        self.assertEqual(self.descargar_con(cuerpo, 4.5), 2)
        self.assertLess(time.monotonic() - inicio, 30)
        self.assertIn("la conexión no contesta", self.registrado())
        self.assertNotIn("[brida]", self.registrado())

    def test_la_comprobacion_final_de_un_archivo_enorme_no_es_un_atasco(self):
        cuerpo = 'fin = time.monotonic() + 7\nwhile time.monotonic() < fin:\n    pass'
        self.assertEqual(self.descargar_con(cuerpo, 4.5), 1)

    def test_lo_que_escribe_el_hijo_al_morir_queda_en_el_registro(self):
        cuerpo = 'print("fallo grave: no se pudo abrir el archivo", file=sys.stderr, flush=True)\nos._exit(2)'
        with self.assertRaises(hf.ErrorRemoto):
            self.descargar_con(cuerpo, 5)
        self.assertIn("fallo grave", self.registrado())
        self.assertIn("código 2", self.registrado())

    def test_el_error_que_devuelve_la_biblioteca_tambien_queda_en_el_registro(self):
        cuerpo = 'print("aviso previo", file=sys.stderr, flush=True)\nraise OSError(28, "No space left on device")'
        with self.assertRaises(hf.ErrorRemoto) as cm:
            self.descargar_con(cuerpo, 5)
        self.assertTrue(descargas._error_sin_espacio(cm.exception), "el disco lleno del hijo pausa, no falla")
        self.assertIn("aviso previo", self.registrado())
        self.assertIn("No space left on device", self.registrado())

    @unittest.skipUnless(importlib.util.find_spec("huggingface_hub"), "este Python no trae huggingface_hub")
    def test_la_espera_que_pide_el_servidor_con_un_429_no_es_un_atasco(self):
        """Con la biblioteca real y un servidor que pide esperar más de lo que se tarda en dar una descarga por atascada."""
        peticiones = []

        class Servidor(http.server.BaseHTTPRequestHandler):
            def log_message(self, *a):
                pass

            def do_GET(self):
                peticiones.append(self.path)
                cuerpo = b"[]" if "/tree/" in self.path else json.dumps(
                    {"id": "org/modelo", "sha": "d" * 40, "siblings": []}).encode()
                self.send_response(429 if len(peticiones) == 1 else 200)
                if len(peticiones) == 1:
                    self.send_header("Retry-After", "6")
                    cuerpo = b""
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(cuerpo)))
                self.end_headers()
                self.wfile.write(cuerpo)

        servidor = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Servidor)
        threading.Thread(target=servidor.serve_forever, daemon=True).start()
        self.addCleanup(servidor.server_close)
        self.addCleanup(servidor.shutdown)
        nvme = os.path.join(self.tmp.name, "NVME")
        cache = os.path.join(nvme, "huggingface", "hub")
        with mock.patch.object(hf, "HOST", f"http://127.0.0.1:{servidor.server_port}"), \
                mock.patch.object(rutas, "NVME", nvme), mock.patch.object(rutas, "exigir_nvme"), \
                mock.patch.object(hf, "_python_hf", return_value=sys.executable), \
                mock.patch.object(hf, "INTERVALO_PROGRESO", 0.05), mock.patch.object(hf, "SIN_AVANCE_S", 4.0), \
                mock.patch.object(descargas, "_log") as registro:
            hf.descargar("org/modelo", "d" * 40, ["*.json"], cache_dir=cache, archivos=[])
        self.assertEqual(registro.call_args_list, [], "no se dio por atascada")
        self.assertEqual(len(peticiones), 2, "un solo descargador: espera y repite la petición")

    def test_rangos_propaga_enospc_sin_reintentos_ni_esperas(self):
        tam = 4096
        datos = bytes(range(256)) * (tam // 256)
        sha256 = hashlib.sha256(datos).hexdigest()
        aperturas = []

        def abrir(url, *, token=None, cabeceras=None, **opciones):
            aperturas.append(cabeceras)
            respuesta = mock.Mock()
            respuesta.status = 206
            respuesta.headers = {"Content-Range": f"bytes 0-{tam - 1}/{tam}"}
            respuesta.read = io.BytesIO(datos).read
            respuesta.close = lambda: None
            return respuesta

        with mock.patch.object(hf, "abrir", abrir), \
                mock.patch.object(rangos, "time", mock.Mock(sleep=mock.Mock())) as reloj, \
                mock.patch.object(espacio, "comprobar"), \
                mock.patch.object(rangos.os, "pwrite", side_effect=OSError(errno.ENOSPC, "No space left on device")):
            with self.assertRaises(OSError) as cm:
                rangos.descargar_archivo("org/modelo", "a" * 40, "pesos.gguf", sha256, tam, self.tmp.name)
        self.assertEqual(cm.exception.errno, errno.ENOSPC)
        self.assertEqual(len(aperturas), 1)
        reloj.sleep.assert_not_called()

    def test_rangos_suelta_la_conexion_http_mientras_esta_en_pausa(self):
        tam = 4096
        datos = bytes(range(256)) * (tam // 256)
        sha256 = hashlib.sha256(datos).hexdigest()
        pausa = threading.Event()
        cerrada = threading.Event()
        aperturas = []

        def abrir(url, *, token=None, cabeceras=None, **opciones):
            ini, fin = (int(x) for x in cabeceras["Range"].removeprefix("bytes=").split("-"))
            aperturas.append((ini, fin))
            respuesta = mock.Mock()
            respuesta.status = 206
            respuesta.headers = {"Content-Range": f"bytes {ini}-{fin}/{tam}"}
            cuerpo = io.BytesIO(datos[ini:fin + 1])
            respuesta.read = lambda n: cuerpo.read(min(n, 1024))
            respuesta.close = lambda: cerrada.set()
            return respuesta

        pwrite_real = os.pwrite
        escrito = []

        def pwrite_con_pausa(fd, bloque, pos):
            hecho = pwrite_real(fd, bloque, pos)
            escrito.append(pos)
            if len(escrito) == 1:
                pausa.set()
            return hecho

        with mock.patch.object(hf, "abrir", abrir), \
                mock.patch.object(rangos, "time", mock.Mock(sleep=lambda s: None)), \
                mock.patch.object(espacio, "comprobar"), \
                mock.patch.object(rangos.os, "pwrite", side_effect=pwrite_con_pausa):
            resultado = []
            hilo = threading.Thread(target=lambda: resultado.append(
                rangos.descargar_archivo("org/modelo", "b" * 40, "pesos.gguf", sha256, tam, self.tmp.name, pausa=pausa)),
                daemon=True)
            hilo.start()
            try:
                self.assertTrue(cerrada.wait(2), "la conexión debe cerrarse al entrar en pausa")
                self.assertTrue(pausa.is_set())
            finally:
                pausa.clear()
                hilo.join(5)
        with open(resultado[0], "rb") as f:
            self.assertEqual(f.read(), datos)


if __name__ == "__main__":
    unittest.main()
