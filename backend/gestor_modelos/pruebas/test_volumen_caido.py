# portabilidad: fixture sintético — volúmenes, cola y repositorios inventados en una carpeta temporal
"""La cola y el registro de descargas con su volumen desmontado o sin responder: no se cuelgan, dicen la causa, no
escriben nada encima y, al volver el disco, la cola sigue donde estaba.

El volumen es de mentira: «desmontado» es una carpeta retirada cuya identidad pasa a `desconectado`; «sin responder»
es una sonda que no termina. Se ejecuta en un subproceso con `GESTOR_PRUEBA` (cola temporal)."""
from __future__ import annotations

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
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path
from unittest import mock

INTERNO = os.environ.get("GESTOR_TEST_INTERNO") == "1"
LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)

from gestor_modelos.pruebas import entorno  # noqa: E402


class TestVolumenCaidoAislado(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_en_subproceso(self):
        r = subprocess.run([sys.executable, "-m", "unittest", "gestor_modelos.pruebas.test_volumen_caido", "-v"],
                           cwd=LIB, capture_output=True, text=True, timeout=120,
                           env={**os.environ, **entorno.entorno_aislado("gestor-volumen-"),
                                "GESTOR_TEST_INTERNO": "1", "PYTHONDONTWRITEBYTECODE": "1",
                                "BRIDA_IDIOMA_ORDEN": "es"})
        self.assertEqual(r.returncode, 0, r.stderr[-3000:])


class VolumenDeMentira:
    """El disco del estado (y, si se pide, el de los modelos) que se quita y se vuelve a poner."""

    def __init__(self, caso: unittest.TestCase):
        from gestor_modelos import almacenamiento_config, rutas
        self.caso, self.ac, self.rutas = caso, almacenamiento_config, rutas
        self.parches: list = []
        caso.addCleanup(self.volver)

    def _parchear(self, parche) -> None:
        parche.start()
        self.parches.append(parche)

    def desmontar(self, raiz: str) -> None:
        raiz = os.path.abspath(raiz)
        self.apartado = (raiz, raiz + ".fuera")
        os.rename(*self.apartado)
        original = self.ac.identidad_raiz

        def identidad(ruta, **opciones):
            if os.path.abspath(ruta).startswith(raiz):
                return {"confianza": self.ac.DESCONECTADO, "volumen": "Datos"}
            return original(ruta, **opciones)

        self._parchear(mock.patch.object(self.ac, "identidad_raiz", identidad))

    def colgar(self, raiz: str) -> None:
        """Toda E/S en `raiz` se queda esperando, como en un recurso de red sin cable."""
        raiz, self.libre = os.path.abspath(raiz), threading.Event()
        stat_real, open_real = self.rutas._stat_responde, open

        def esperar(ruta):
            if os.path.abspath(ruta).startswith(raiz):
                self.libre.wait(30)
            return stat_real(ruta)

        def abrir(ruta, *args, **kwargs):
            if isinstance(ruta, str) and os.path.abspath(ruta).startswith(raiz):
                self.libre.wait(30)
            return open_real(ruta, *args, **kwargs)

        self._parchear(mock.patch.object(self.rutas, "_stat_responde", esperar))
        self._parchear(mock.patch("builtins.open", abrir))
        self.rutas._SONDAS.clear()

    def volver(self) -> None:
        if getattr(self, "libre", None):
            self.libre.set()
        while self.parches:
            self.parches.pop().stop()
        if getattr(self, "apartado", None):
            os.rename(self.apartado[1], self.apartado[0])
            self.apartado = None
        self.rutas._SONDAS.clear()
        fin = time.monotonic() + 5   # la sonda que se quedó esperando termina en su hilo
        while not self.rutas.responde(os.environ["GESTOR_PRUEBA"]) or self.rutas.volumen_caido(self.caso.raiz):
            self.rutas._SONDAS.clear()
            if time.monotonic() > fin:
                raise AssertionError("el volumen no vuelve")
            time.sleep(0.02)


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestVolumenCaido(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import descargas, rutas
        self.d, self.rutas = descargas, rutas
        self.volumen = VolumenDeMentira(self)
        self.raiz = os.path.dirname(descargas.COLA)
        for resto in (Path(descargas.COLA), Path(rutas.estado("vigilante.json")), *self._apartadas()):
            resto.unlink(missing_ok=True)
        parche = mock.patch.object(descargas, "lanzar_trabajador")
        self.lanzar = parche.start()
        self.addCleanup(parche.stop)

    def _encolar(self, **campos) -> str:
        tid = self.d.encolar({"origen": "hf", "repo": "org/modelo"}, {"que": "org/modelo"})["id"]
        if campos:
            self.d._actualizar(tid, **campos)
        return tid

    def _fila(self, tid: str) -> dict:
        return next(t for t in self.d.cola() if t["id"] == tid)

    def _averias(self):
        """(nombre, provocar, frase de la causa) de las dos formas de perder un disco."""
        return (("desmontado", self.volumen.desmontar, "Datos no está conectado"),
                ("sin responder", self.volumen.colgar, "no responde"))

    def test_ni_leer_ni_escribir_cuelga_ni_rompe_y_la_cola_vuelve_intacta(self):
        tid = self._encolar()
        antes = Path(self.d.COLA).read_bytes()
        for nombre, provocar, frase in self._averias():
            with self.subTest(averia=nombre):
                provocar(self.raiz)
                operaciones = {
                    "leer": self.d.cola,
                    "contrato": self.d.cola_contrato,
                    "encolar": lambda: self.d.encolar({"origen": "hf", "repo": "org/otro"}),
                    "actualizar": lambda: self.d._actualizar(tid, estado="hecho"),
                    "cancelar": lambda: self.d.cancelar(tid),
                    "revisar": self.d.revisar,
                }
                for operacion, accion in operaciones.items():
                    inicio = time.monotonic()
                    with self.assertRaises(self.rutas.VolumenCaido, msg=operacion) as cm:
                        accion()
                    self.assertIn(frase, str(cm.exception))
                    self.assertLess(time.monotonic() - inicio, 5, operacion)
                salida = io.StringIO()
                with redirect_stderr(salida):
                    self.d._log("una línea del registro")
                    self.assertEqual(self.d.trabajar(), 0)
                self.assertIn("una línea del registro", salida.getvalue())
                self.assertFalse(os.path.exists(self.raiz) and nombre == "desmontado", "creó la carpeta del volumen")
                self.volumen.volver()
                self.assertEqual(Path(self.d.COLA).read_bytes(), antes)
                self.assertTrue(self.d.revisar(), "la cola tiene que seguir atendiéndose")

    def test_otro_disco_en_el_sitio_del_configurado_no_se_usa(self):
        self._encolar()
        antes = Path(self.d.COLA).read_bytes()
        ac = self.volumen.ac
        for declarado in (True, False):
            with self.subTest(declarado=declarado), mock.patch.object(ac, "identidad_raiz", return_value={
                    "confianza": ac.CONFLICTO, "volumen": "Datos", "declarado": declarado}):
                if not declarado:   # sin identidad guardada no hay con qué compararlo: sigue sirviendo
                    self.assertEqual(len(self.d.cola()), 1)
                    continue
                for operacion in (self.d.cola, lambda: self.d.encolar({"origen": "hf", "repo": "org/otro"}),
                                  self.rutas.exigir_nvme):   # ni la cola ni los pesos
                    with self.assertRaisesRegex(self.rutas.VolumenCaido, "Datos no es el que Brida"):
                        operacion()
        self.assertEqual(Path(self.d.COLA).read_bytes(), antes)

    def test_un_error_de_lectura_no_se_toma_por_una_cola_vacia(self):
        tid = self._encolar()
        antes = Path(self.d.COLA).read_bytes()
        os.chmod(self.d.COLA, 0)
        self.addCleanup(os.chmod, self.d.COLA, 0o600)
        with self.assertRaises(self.rutas.VolumenCaido):
            self.d.encolar({"origen": "hf", "repo": "org/otro"})
        os.chmod(self.d.COLA, 0o600)
        self.assertEqual(Path(self.d.COLA).read_bytes(), antes)
        self.assertEqual(self._fila(tid)["estado"], "en cola")

    def _apartadas(self) -> list[Path]:
        return sorted(Path(self.d.COLA).parent.glob("descargas.json.corrupto-*"))

    def _avisos(self) -> list[str]:
        ruta = Path(self.rutas.estado("vigilante.json"))
        avisos = json.loads(ruta.read_text(encoding="utf-8"))["avisos"] if ruta.exists() else {}
        return [a["texto"] for clave, a in avisos.items() if clave.startswith("apartado:descargas.json")]

    def test_una_cola_danada_se_guarda_aparte_se_dice_una_vez_y_se_sigue(self):
        for nombre, contenido in (("json roto", b"{no es json"), ("no es texto", b"\xff\xfe[]"), ("a medias", b""),
                                  ("anidamiento imposible", b"[" * 200_000), ("no es una lista", b'{"trabajos": []}')):
            with self.subTest(caso=nombre):
                antes, dichos = self._apartadas(), len(self._avisos())
                Path(self.d.COLA).write_bytes(contenido)
                nueva = self.d.encolar({"origen": "hf", "repo": "org/otro"})
                self.assertEqual([t["id"] for t in self.d.cola()], [nueva["id"]])
                aparte = [r for r in self._apartadas() if r not in antes]
                self.assertEqual([r.read_bytes() for r in aparte], [contenido])
                self.assertEqual(len(self._avisos()), dichos + 1)
                self.assertTrue(any(aparte[0].name in texto for texto in self._avisos()))

    def test_de_una_cola_danada_a_trozos_se_salvan_las_descargas_que_se_entienden(self):
        tid = self._encolar(bytes_hechos=1000)
        contenido = json.dumps([*self.d.cola(), 7, {"estado": "hecho"}, {"id": "sin-estado"}]).encode()
        Path(self.d.COLA).write_bytes(contenido)
        self.assertTrue(self.d.revisar())
        self.assertEqual([(t["id"], t["bytes_hechos"]) for t in json.loads(Path(self.d.COLA).read_bytes())], [(tid, 1000)])
        self.assertEqual([r.read_bytes() for r in self._apartadas()], [contenido])

    def test_no_se_aparta_la_cola_buena_que_otro_acaba_de_escribir(self):
        tid = self._encolar()
        buena = self.d._leer_cola
        with mock.patch.object(self.d, "_leer_cola", side_effect=[([], True), buena()]):
            self.assertEqual([t["id"] for t in self.d.cola()], [tid])
        self.assertEqual((self._apartadas(), self._avisos()), ([], []))

    def test_si_no_se_puede_guardar_aparte_la_cola_se_queda_como_estaba(self):
        Path(self.d.COLA).write_bytes(b"{no es json")
        fallo = OSError(28, "No space left on device")
        for nombre, parche in (("al apartar", mock.patch.object(os, "replace", side_effect=fallo)),
                               ("al empezar otra", mock.patch.object(self.d.util, "guardar_json", side_effect=fallo))):
            with self.subTest(caso=nombre), parche, self.assertRaisesRegex(self.rutas.VolumenCaido, "No space left"):
                self.d.encolar({"origen": "hf", "repo": "org/otro"})
            self.assertEqual(Path(self.d.COLA).read_bytes(), b"{no es json")
            self.assertEqual((self._apartadas(), self._avisos()), ([], []))

    def test_una_descarga_cortada_por_el_disco_del_estado_sigue_al_volver(self):
        tid = self._encolar(bytes_hechos=1000)

        def cortar(t):
            self.d._actualizar(t["id"], estado="descargando", plan={"sha": "a" * 40}, bytes_hechos=5000, **self.d._yo())
            self.volumen.desmontar(self.raiz)
            raise OSError(6, "Device not configured")

        with mock.patch.object(self.d, "_procesar", cortar), redirect_stderr(io.StringIO()):
            self.assertEqual(self.d.trabajar(), 0)
        self.volumen.volver()
        self.assertTrue(self.d.revisar())
        fila = self._fila(tid)
        self.assertEqual((fila["estado"], fila["plan"], fila["bytes_hechos"]), ("en cola", {"sha": "a" * 40}, 5000))

    def test_con_el_disco_de_los_modelos_caido_la_descarga_espera_con_su_causa(self):
        tid = self._encolar()
        with mock.patch.object(self.rutas, "NVME", os.path.join(self.raiz, "modelos")):
            os.makedirs(self.rutas.NVME)
            self.volumen.desmontar(self.rutas.NVME)
            self.assertEqual(self.d.trabajar(), 0)
            fila = self._fila(tid)
            self.assertEqual(fila["estado"], "en cola")
            self.assertIn("Datos no está conectado", fila["mensaje"])
            self.assertFalse(self.d.revisar(), "no se lanza un trabajador que no puede trabajar")
            self.volumen.volver()
            self.assertTrue(self.d.revisar())

    def test_la_cache_de_modelos_en_otro_disco_tambien_hace_esperar_a_la_descarga(self):
        tid = self._encolar()
        with mock.patch.object(self.rutas, "NVME", os.path.join(self.raiz, "biblioteca")), \
                mock.patch.object(self.rutas, "HF_HUB", os.path.join(self.raiz, "cache")):
            os.makedirs(self.rutas.NVME)
            os.makedirs(self.rutas.HF_HUB)
            medido, parar = mock.Mock(return_value=1), mock.Mock()

            def cortar(_t):
                self.volumen.desmontar(self.rutas.HF_HUB)
                parar.wait.side_effect = [False, True]
                self.d._vigilar_progreso(tid, medido, 100, parar)
                raise OSError(6, "Device not configured")

            with mock.patch.object(self.d, "_procesar", cortar), redirect_stderr(io.StringIO()):
                self.assertEqual(self.d.trabajar(), 0)
            self.assertIsNone(self.rutas.volumen_caido(self.rutas.NVME), "solo falta el disco de la caché")
            fila = self._fila(tid)
            self.assertEqual(fila["estado"], "en cola")
            self.assertIn("Datos no está conectado", fila["mensaje"])
            medido.assert_not_called()
            self.assertFalse(self.d.revisar(), "no se lanza un trabajador que no puede trabajar")
            self.volumen.volver()
            self.assertTrue(self.d.revisar())

    def test_un_corte_que_se_repite_sin_avanzar_acaba_en_fallo(self):
        tid = self._encolar()
        for vuelta in range(self.d.MAX_CORTES + 1):
            self.d._actualizar(tid, estado="descargando", pid=999999, inicio=1)
            self.d.revisar()
            esperado = "en cola" if vuelta < self.d.MAX_CORTES else "fallo"
            self.assertEqual(self._fila(tid)["estado"], esperado, f"corte {vuelta + 1}")
        self.d._actualizar(tid, estado="descargando", bytes_hechos=10)   # avanzó: el contador vuelve a empezar
        self.d.revisar()
        self.assertEqual((self._fila(tid)["estado"], self._fila(tid)["cortes"]), ("en cola", 1))

    def test_la_actividad_lleva_el_aviso_con_la_causa(self):
        from gestor_modelos import estado_sistema
        self.volumen.desmontar(self.raiz)
        eventos = estado_sistema.actividad()["eventos"]
        self.assertEqual([(e["id"], e["severidad"]) for e in eventos], [("volumen:estado", "error")])
        self.assertIn("Datos no está conectado", eventos[0]["resumen"])
        self.volumen.volver()
        self.assertNotIn("volumen:estado", [e["id"] for e in estado_sistema.actividad()["eventos"]])

    def _con_ordenes(self):
        """El vigilante y `modelos-control` del repositorio, cargados con un HOME propio."""
        from gestor_modelos.pruebas.test_vigilante_almacenamiento import _cargar_vigilante
        casa = tempfile.mkdtemp(prefix="casa-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(shutil.rmtree, casa, True)
        os.makedirs(os.path.join(casa, ".config", "modelos-locales"))
        with mock.patch.dict(os.environ, {"HOME": casa}):
            return _cargar_vigilante()

    def test_el_vigilante_avisa_una_vez_por_corte_y_sigue_al_volver(self):
        vg = self._con_ordenes()
        with mock.patch.object(vg, "notificar") as notificar, mock.patch.object(vg, "log"):
            self.volumen.desmontar(vg.DIR)
            for _ in range(2):
                avisos = vg.vigilar()["avisos"]
                self.assertIn("Datos no está conectado", avisos["volumen:estado"]["texto"])
            self.assertFalse(os.path.exists(vg.DIR), "no escribe en el punto de montaje vacío")
            notificar.assert_called_once()
            self.volumen.volver()
            self.assertIsNone(vg.estado_sin_volumen())
            self.volumen.desmontar(vg.DIR)
            vg.vigilar()
            self.assertEqual(notificar.call_count, 2, "un corte nuevo se vuelve a avisar")

    def test_la_app_recibe_la_causa_y_no_una_cola_vacia(self):
        mc = self._con_ordenes().mc
        self._encolar()
        salida = io.StringIO()
        self.volumen.desmontar(self.raiz)
        with redirect_stdout(salida):
            mc.ordenes_v2(["descargas"])
        self.assertIn("Datos no está conectado", json.loads(salida.getvalue())["error"]["mensaje"])
        from gestor_modelos import app_api
        pausa = app_api.despachar(["trabajo", "pausar", "abc", "--json"])
        self.assertEqual(pausa["error"]["codigo"], "volumen")
        self.assertIn("Datos no está conectado", pausa["error"]["mensaje"])


if __name__ == "__main__":
    unittest.main()
