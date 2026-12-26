"""Pruebas de la cola de descargas (regresiones de la revisión de seguridad): «Cancelar» nunca envía señales a un
PID que no sea el trabajador, y un trabajo cuyo trabajador murió no queda «descargando» para siempre. Se
ejecutan en un subproceso con GESTOR_PRUEBA (cola temporal)."""
from __future__ import annotations

import os
import subprocess
import sys
import tempfile
import time
import unittest

INTERNO = os.environ.get("GESTOR_TEST_INTERNO") == "1"
from pathlib import Path

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)


from gestor_modelos import rutas  # noqa: E402
from gestor_modelos.pruebas import entorno  # noqa: E402
class TestDescargasAislado(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_en_subproceso(self):
        r = subprocess.run([sys.executable, "-m", "unittest", "gestor_modelos.pruebas.test_descargas", "-v"],
                           cwd=LIB, capture_output=True, text=True,
                           env={**os.environ, **entorno.entorno_aislado("gestor-desc-"),
                                "GESTOR_TEST_INTERNO": "1", "PYTHONDONTWRITEBYTECODE": "1",
                                # Los mensajes de cola viajan traducidos; esta prueba fijada en ES exige el
                                # orden es explícito, no el idioma del entorno del equipo.
                                "BRIDA_IDIOMA_ORDEN": "es"})
        self.assertEqual(r.returncode, 0, r.stderr[-3000:])


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestDescargas(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import descargas, procesos
        self.d, self.p = descargas, procesos
        # Un proceso cualquiera (no es el trabajador) en su propio grupo, como haría un PID reutilizado.
        self.ajeno = subprocess.Popen(["/bin/sleep", "30"], start_new_session=True)
        self.addCleanup(self.ajeno.kill)

    def _trabajo(self, **campos):
        t = self.d.encolar({"origen": "hf", "repo": "org/modelo"}, {"que": "org/modelo"})
        self.d._actualizar(t["id"], **campos)
        return t["id"]

    def test_cancelar_no_mata_un_pid_ajeno(self):
        tid = self._trabajo(estado="descargando", pid=self.ajeno.pid, inicio=self.p.inicio(self.ajeno.pid))
        self.assertIn("cancelada", self.d.cancelar(tid).lower())
        time.sleep(0.2)
        self.assertIsNone(self.ajeno.poll(), "recibió la señal un proceso que no era el trabajador")

    def test_una_transferencia_huerfana_vuelve_a_la_cola(self):
        tid = self._trabajo(estado="descargando", pid=999999, inicio=123)
        self.assertTrue(self.d.revisar())
        self.assertEqual(next(x for x in self.d.cola() if x["id"] == tid)["estado"], "en cola")

    def test_una_prueba_de_motor_huerfana_se_marca_como_fallo(self):
        tid = self._trabajo(estado="probando", pid=999999, inicio=123)
        self.d.revisar()
        t = next(x for x in self.d.cola() if x["id"] == tid)
        self.assertEqual(t["estado"], "fallo")
        self.assertIn("se detuvo", t["mensaje"])

    def test_imagen_solo_se_descarga_por_defecto_y_se_enlaza_para_comfyui(self):
        from unittest import mock
        from gestor_modelos import imagen, rutas
        self.assertFalse(rutas.ajuste("imagen_alta_automatica"))
        tmp = tempfile.mkdtemp(prefix="gestor-img-", dir=rutas.NVME_PRUEBAS)
        archivo = os.path.join(tmp, "cache", "modelo.safetensors")
        os.makedirs(os.path.dirname(archivo))
        open(archivo, "wb").write(b"x")
        with mock.patch.object(rutas, "IMAGEN", os.path.join(tmp, "imagen")):
            enlace = imagen.enlazar_para_comfyui(archivo)
            self.assertEqual(enlace, os.path.join(tmp, "imagen", "checkpoints", "huggingface", "modelo.safetensors"))
            self.assertEqual(os.path.realpath(enlace), os.path.realpath(archivo))
            self.assertEqual(imagen.enlazar_para_comfyui(archivo), enlace)   # idempotente

    def test_cola_sin_trabajador(self):
        self._trabajo()   # queda «en cola»
        self.assertTrue(self.d.revisar())


def setUpModule():
    # Incidente: pruebas sin GESTOR_PRUEBA escribieron filas falsas en el estado real de descargas. Este módulo no
    # arranca sin aislamiento: falla antes de tocar nada, sin omitirse en silencio.
    from gestor_modelos import rutas
    if not rutas.aislado():
        raise RuntimeError("prueba sin aislamiento: lanzar con GESTOR_PRUEBA apuntando a una carpeta de pruebas; "
                           "el estado real de descargas no se toca desde las pruebas")


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestAislamientoCola(unittest.TestCase):
    """La cola y el registro no se escriben sin aislamiento, aunque una prueba lo olvide."""

    def setUp(self):
        from gestor_modelos import descargas, rutas
        self.d, self.rutas = descargas, rutas
        self.d.encolar({"origen": "hf", "repo": "org/base"}, {"que": "org/base"})
        self.antes = open(self.d.COLA, "rb").read()
        self.registro_antes = open(self.d.REGISTRO, "rb").read() if os.path.exists(self.d.REGISTRO) else b""

    def test_guardar_se_niega_sin_aislamiento_y_no_cambia_la_cola(self):
        from unittest import mock
        with mock.patch.object(self.rutas, "aislado", return_value=False):
            with self.assertRaises(RuntimeError):
                self.d.encolar({"origen": "hf", "repo": "org/fantasma"}, {"que": "org/fantasma"})
        self.assertEqual(self.antes, open(self.d.COLA, "rb").read())

    def test_log_se_niega_sin_aislamiento_y_no_cambia_el_registro(self):
        from unittest import mock
        with mock.patch.object(self.rutas, "aislado", return_value=False):
            with self.assertRaises(RuntimeError):
                self.d._log("fila de prueba")
        registro = open(self.d.REGISTRO, "rb").read() if os.path.exists(self.d.REGISTRO) else b""
        self.assertEqual(self.registro_antes, registro)

    def test_setup_del_modulo_falla_sin_aislamiento(self):
        from unittest import mock
        modulo = sys.modules[__name__]
        with mock.patch.object(self.rutas, "aislado", return_value=False):
            with self.assertRaises(RuntimeError):
                modulo.setUpModule()


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestVentanaTerminados(unittest.TestCase):
    """Un solo predicado para la ventana de 24 h: lo usan la cola al guardar y el menú al leer."""

    def setUp(self):
        from gestor_modelos import descargas
        self.d = descargas
        self.ahora = 1_800_000_000.0

    def test_oculta_solo_terminados_de_mas_de_24_h(self):
        viejo = self.ahora - 86400
        for estado in ("hecho", "fallo", "cancelado"):
            self.assertFalse(self.d.visible_en_cola({"estado": estado, "actualizado": viejo}, self.ahora), estado)
            self.assertTrue(self.d.visible_en_cola({"estado": estado, "actualizado": self.ahora - 86399},
                                                   self.ahora), estado)
        for estado in ("pendiente", "descargando", "pausada", "en cola", "verificando"):
            self.assertTrue(self.d.visible_en_cola({"estado": estado, "actualizado": viejo}, self.ahora), estado)

    def test_sin_fecha_de_actualizacion_se_muestra(self):
        self.assertTrue(self.d.visible_en_cola({"estado": "hecho"}, self.ahora))

    def test_guardar_aplica_la_misma_ventana(self):
        ahora = time.time()
        viejo = {"id": "v1", "estado": "hecho", "actualizado": ahora - 90000}
        reciente = {"id": "r1", "estado": "fallo", "actualizado": ahora - 10}
        pausa = {"id": "p1", "estado": "pausada", "actualizado": ahora - 90000}
        self.d._guardar([viejo, reciente, pausa])
        self.assertEqual(["r1", "p1"], [t["id"] for t in self.d.cola()])


if __name__ == "__main__":
    unittest.main()
