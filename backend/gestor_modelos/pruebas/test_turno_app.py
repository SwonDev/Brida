"""El turno con el que Brida cambia de versión: qué lo impide, qué aparta mientras dura y cómo se cuenta después."""
from __future__ import annotations

import fcntl
import json
import os
import subprocess
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

from gestor_modelos import idioma, operaciones, trabajos, turno_app
from gestor_modelos.generar_reglas import TIPO

ORDEN = Path(__file__).resolve().parents[2] / "bin" / "brida-turno"


def _tomado(ruta: str) -> bool:
    with open(ruta, "a") as archivo:
        try:
            fcntl.flock(archivo, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            return True
    return False


class TurnoTests(unittest.TestCase):
    def setUp(self):
        carpeta = tempfile.TemporaryDirectory()
        self.addCleanup(carpeta.cleanup)
        self.vigilante, self.elementos = (os.path.join(carpeta.name, n) for n in ("vigilante.lock", "elementos.lock"))
        for objeto, valor in (("_candados", lambda: [(self.vigilante, 0.3), (self.elementos, 0.0)]),
                              ("PASO_S", 0.02), ("en_marcha", lambda: None)):
            parche = mock.patch.object(turno_app, objeto, valor)
            parche.start()
            self.addCleanup(parche.stop)

    def test_con_todo_quieto_aparta_a_los_demas_hasta_que_se_suelta(self):
        with turno_app.turno() as motivo:
            self.assertIsNone(motivo)
            self.assertTrue(_tomado(self.vigilante) and _tomado(self.elementos))
        self.assertFalse(_tomado(self.vigilante) or _tomado(self.elementos))

    def test_una_actualizacion_de_motores_en_marcha_lo_impide_y_no_deja_nada_tomado(self):
        with open(self.elementos, "a") as archivo:
            fcntl.flock(archivo, fcntl.LOCK_EX)
            with turno_app.turno() as motivo:
                self.assertEqual(motivo, "motores")
        self.assertFalse(_tomado(self.vigilante))

    def test_al_vigilante_se_le_espera(self):
        archivo = open(self.vigilante, "a")
        self.addCleanup(archivo.close)
        fcntl.flock(archivo, fcntl.LOCK_EX)
        with turno_app.turno() as motivo:
            self.assertEqual(motivo, "motores")
        with mock.patch.object(turno_app.time, "sleep", lambda _s: fcntl.flock(archivo, fcntl.LOCK_UN)):
            with turno_app.turno() as motivo:
                self.assertIsNone(motivo)

    def test_se_mira_lo_que_hay_en_marcha_con_los_candados_ya_tomados(self):
        def mirar():
            self.assertTrue(_tomado(self.vigilante) and _tomado(self.elementos))
            return "trabajo"
        with mock.patch.object(turno_app, "en_marcha", mirar), turno_app.turno() as motivo:
            self.assertEqual(motivo, "trabajo")


class EnMarchaTests(unittest.TestCase):
    def _con(self, modelos=(), trabajos=0, descargas=0, pruebas=False, sueltos=(), datos=True):
        from gestor_modelos import estado
        with mock.patch.object(estado, "estado_menu", lambda: {"modelos": list(modelos), "sueltos": list(sueltos)}), \
                mock.patch.object(turno_app, "_hay_datos", lambda: datos), \
                mock.patch.object(turno_app, "trabajos_vivos", lambda: trabajos), \
                mock.patch.object(turno_app, "descargas_activas", lambda: descargas), \
                mock.patch.object(turno_app, "pruebas_en_curso", lambda: pruebas):
            return turno_app.en_marcha()

    def test_cada_cosa_en_marcha_cuenta(self):
        self.assertIsNone(self._con(modelos=[{"id": "m", "trabajando": False, "cargado": True}]))
        self.assertEqual(self._con(modelos=[{"id": "m", "trabajando": True}]), "trabajo")
        self.assertEqual(self._con(trabajos=1), "trabajo")
        self.assertEqual(self._con(descargas=1), "descarga")
        self.assertEqual(self._con(pruebas=True), "trabajo")

    def test_una_creacion_lanzada_cuenta_mientras_vive_su_proceso(self):
        """La app ya no la está enviando y con la ventana detrás deja de releerla: solo lo sabe el registro de trabajos."""
        with tempfile.TemporaryDirectory() as carpeta, mock.patch.object(trabajos, "_dir_trabajos", lambda: carpeta):
            creacion = trabajos.registrar(TIPO, {"fase": "generando"})["id"]
            proceso = subprocess.Popen(["/bin/sleep", "30"])
            trabajos.iniciar(creacion, pid=proceso.pid)
            self.assertEqual(self._con(trabajos=turno_app.trabajos_vivos()), "trabajo")
            proceso.terminate()
            proceso.wait()
            self.assertIsNone(self._con(trabajos=turno_app.trabajos_vivos()))

    def test_sin_el_disco_de_los_datos_solo_cuentan_los_modelos(self):
        """Quien aún no lo ha elegido, o lo ha desconectado, también tiene que recibir las versiones nuevas."""
        self.assertIsNone(self._con(trabajos=1, descargas=1, pruebas=True, datos=False))
        self.assertEqual(self._con(modelos=[{"id": "m", "trabajando": True}], datos=False), "trabajo")
        with mock.patch.object(turno_app, "_hay_datos", lambda: False):
            self.assertEqual([os.path.basename(ruta) for ruta, _ in turno_app._candados()], ["modelos-vigilante.lock"])

    def test_un_servidor_abierto_por_la_persona_no_deja_a_brida_sin_actualizar(self):
        self.assertIsNone(self._con(sueltos=[{"pid": 1}]))


class OrdenTests(unittest.TestCase):
    def _orden(self, *argumentos, **opciones):
        return subprocess.Popen([str(ORDEN), *argumentos], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                stderr=subprocess.PIPE, text=True, **opciones)

    def test_pedir_contesta_y_sigue_hasta_que_se_cierra_la_entrada(self):
        proceso = self._orden("pedir")
        self.addCleanup(proceso.kill)
        respuesta = json.loads(proceso.stdout.readline())
        self.assertEqual(set(respuesta), {"libre", "motivo"})
        if respuesta["libre"]:
            time.sleep(0.3)
            self.assertIsNone(proceso.poll(), "soltó el turno antes de tiempo")
        proceso.communicate(timeout=20)
        self.assertEqual(proceso.returncode, 0)

    def test_rechaza_lo_que_no_entiende(self):
        for argumentos in ([], ["otra"], ["anotar", "instalada", "0.1.1"], ["anotar", "borrada", "0.1.1", "0.1.0"],
                           ["anotar", "instalada", "../x", "0.1.0"]):
            with self.subTest(argumentos=argumentos):
                proceso = self._orden(*argumentos)
                proceso.communicate(timeout=20)
                self.assertEqual(proceso.returncode, 2)


class ActividadTests(unittest.TestCase):
    def test_actividad_dice_en_cada_idioma_que_brida_cambio_de_version(self):
        with tempfile.TemporaryDirectory() as carpeta:
            ruta = os.path.join(carpeta, "operaciones.jsonl")
            with mock.patch.object(operaciones, "_ruta", lambda: ruta):
                operaciones.registrar_version_app("instalada", "0.1.1", "0.1.0")
                operaciones.registrar_version_app("revertida", "0.1.2", "0.1.1")
                vacio = mock.Mock(listar=lambda: [], vivo=lambda _t: False)
                filas = operaciones.historial(tipo="version_app", trabajos_mod=vacio)["entradas"]
        por_resultado = {f["resultado"]: f["frase"] for f in filas}
        self.assertEqual(por_resultado["completado"], idioma.texto("suceso_version_app", version="0.1.1", anterior="0.1.0"))
        self.assertEqual(por_resultado["revertido"],
                         idioma.texto("suceso_version_app_revertida", version="0.1.2", anterior="0.1.1"))
        for lengua in ("es", "en", "zh-Hans"):
            for clave in ("suceso_version_app", "suceso_version_app_revertida"):
                frase = idioma.TEXTOS_SUCESOS[clave][lengua]
                self.assertIn("{version}", frase)
                self.assertIn("{anterior}", frase)


if __name__ == "__main__":
    unittest.main()
