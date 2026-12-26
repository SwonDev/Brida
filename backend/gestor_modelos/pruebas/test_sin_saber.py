# portabilidad: fixture sintético — modelos, puertos y programas inventados
"""Con el Mac apretado, que `lsof`, `ps` o `launchctl` no contesten no dice que el servidor de un modelo sea otro programa,
ni que esté apagado: se le pide igual, o se dice que no se ha podido comprobar. Los motores escuchan en este proceso."""
from __future__ import annotations

import os
import socket
import subprocess
import threading
import time
import unittest
from pathlib import Path
from unittest import mock

from gestor_modelos.pruebas import banco_gestores
from gestor_modelos.pruebas.banco_gestores import INTERNO, ConGestores, interna


class EnSubproceso(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_cada_clase_en_su_proceso(self):
        banco_gestores.pasar(self, "gestor_modelos.pruebas.test_sin_saber", ("SinSaber", "SinEsperarAOtro", "ElNucleo"))


class Apretado(ConGestores):
    """`lsof` y `ps` no contestan nunca."""

    def setUp(self):
        from gestor_modelos import tabla_procesos
        super().setUp()
        for programa in ("lsof", "ps"):
            colgado = self.falsos / programa
            colgado.write_text("#!/bin/sh\nexec /bin/sleep 30\n")
            colgado.chmod(0o755)
        self.enterContext(mock.patch.object(tabla_procesos, "RUTA_LSOF", str(self.falsos / "lsof")))
        self.encendidos: list[str] = []
        for modulo in self.gestores.values():
            modulo.gestor.comprobados.clear()
            modulo.gestor.ajenos.clear()
            self.enterContext(mock.patch.object(modulo.servicio_launchd, "encender", self._encender_nada))

    def _encender_nada(self, servicio):
        """launchd lo acepta, y el servidor nunca abre su puerto."""
        self.encendidos.append(servicio)
        return 0, ""

    def _en_marcha(self, ident: str) -> None:
        self._launchd_dice(ident, os.getpid())

    def _nadie_culpa_a_otro(self, dicho: str = "") -> None:
        self.assertEqual([linea for linea in (*self.registro, dicho) if "otro programa" in linea], [])


@interna
class SinSaber(Apretado):
    def test_sin_lsof_ni_ps_el_modelo_encendido_contesta(self):
        self._en_marcha("alfa-7b")
        codigo, dicho, segundos = self._pedir("alfa-7b")
        self.assertEqual(codigo, 200, dicho)
        self.assertLess(segundos, 3)
        self._nadie_culpa_a_otro()
        self.assertEqual(self.encendidos, [])

    def test_sin_launchctl_vale_lo_que_anuncia_el_servidor(self):
        for dicho in ("tarda", "falla"):
            with self.subTest(launchctl=dicho):
                self.m.gestor.comprobados.clear()
                self._launchd_dice("alfa-7b", dicho)
                self.assertEqual(self._pedir("alfa-7b")[0], 200)
                self._nadie_culpa_a_otro()
        self.assertEqual(self.encendidos, [])

    def test_sin_poder_comprobarlo_se_dice_y_no_se_enciende_nada(self):
        self._launchd_dice("alfa-7b", "falla")
        self.alfa.callado, self.catalogo["alfa-7b"]["espera_s"] = True, 2
        codigo, dicho, _s = self._pedir("alfa-7b")
        self.assertEqual(codigo, 503)
        self.assertIn("no se puede comprobar", dicho)
        self._nadie_culpa_a_otro(dicho)
        self.assertEqual(self.encendidos, [])
        self._en_marcha("alfa-7b")
        self.assertEqual(self._pedir("alfa-7b")[0], 200, "en cuanto launchd contesta, le llega")

    def test_una_modalidad_que_no_se_puede_comprobar_no_es_otro_programa(self):
        from gestor_modelos.pruebas import entorno
        self.catalogo["alfa-7b"]["modalidad"] = "asr"
        self._launchd_dice("alfa-7b", "falla")
        self.alfa.callado = True
        with entorno.sustituir_en_modulos(self.m, "PLAZO_COMPROBAR_S", 1):
            codigo, dicho, _s = self._pedir("alfa-7b", ruta="/v1/audio/transcriptions")
        self.assertEqual(codigo, 503)
        self.assertIn("no se puede comprobar", dicho)
        self._nadie_culpa_a_otro(dicho)

    def test_a_otro_programa_de_verdad_sigue_sin_mandarsele_nada(self):
        suyo = subprocess.Popen(["/bin/sleep", "60"])
        self.addCleanup(suyo.wait)
        self.addCleanup(suyo.kill)
        self._launchd_dice("alfa-7b", suyo.pid)
        self.catalogo["alfa-7b"]["espera_s"] = 1
        self.assertEqual(self._pedir("alfa-7b")[0], 503)
        self.assertTrue(any("contesta otro programa" in linea for linea in self.registro), self.registro)
        self.assertEqual(self.alfa.atendidas, 0)


@interna
class SinEsperarAOtro(Apretado):
    def setUp(self):
        super().setUp()
        self._en_marcha("alfa-7b")
        self.catalogo["beta-9b"]["espera_s"] = 6

    def _atascar(self, programa: str):
        """`programa` enciende Beta, que no llega a responder; lo que contesta al final."""
        beta = self._a_la_vez("beta-9b", a=programa)
        self._hasta(lambda: self.encendidos)
        return beta

    def _alfa_contesta_ya(self) -> None:
        codigo, dicho, segundos = self._pedir("alfa-7b")
        self.assertEqual(codigo, 200, dicho)
        self.assertLess(segundos, 3)

    def test_con_otro_gestor_atascado_encendiendo(self):
        beta = self._atascar("omp")
        self._alfa_contesta_ya()
        self.assertEqual(beta()[0], 503)

    def test_con_el_mismo_gestor_atascado_encendiendo(self):
        beta = self._atascar("mcode")
        self._alfa_contesta_ya()
        self.assertEqual(beta()[0], 503)

    def test_muchas_que_acaban_durante_una_carga_dejan_un_solo_hilo(self):
        gestor, antes = self.m.gestor, threading.active_count()
        cargando, acaba = threading.Event(), threading.Event()

        def cargar():
            with gestor.lock:
                cargando.set()
                acaba.wait(10)
        hilo = threading.Thread(target=cargar)
        hilo.start()
        cargando.wait(5)
        for _ in range(50):
            gestor.programar_descarga_si_sin_envoltorio()
        self.assertLessEqual(threading.active_count() - antes, 2)   # el que carga y uno que espera
        acaba.set()
        hilo.join(5)
        self._hasta(lambda: not gestor._por_programar)
        with gestor.lock:
            self.assertTrue(gestor.temporizador and gestor.temporizador.is_alive(), "la descarga quedó programada")
            gestor.temporizador.cancel()

    def test_el_que_calla_mientras_responde_a_otro_recibe_tambien_la_segunda(self):
        self.assertEqual(self._pedir("alfa-7b")[0], 200)
        self.alfa.piensa = 6
        primera = self._a_la_vez("alfa-7b")
        self._hasta(lambda: self.alfa.respondiendo)
        self.alfa.tarda = 20   # hasta acabar no contesta a nada más
        self.assertEqual(self._pedir("alfa-7b")[0], 200)
        self.assertEqual((primera()[0], self.encendidos), (200, []))

    def test_uno_encendido_que_tarda_se_espera_sin_el_cerrojo_de_cargas(self):
        beta = self._atascar("omp")
        self.alfa.tarda = 3
        threading.Timer(3, lambda: setattr(self.alfa, "tarda", 0)).start()
        self.assertEqual(self._pedir("alfa-7b")[0], 200)
        self.assertEqual(self.encendidos, ["ai.prueba.beta-9b"])
        beta()


@interna
class ElNucleo(unittest.TestCase):
    def test_quien_escucha_en_loopback_gana_a_quien_escucha_en_todas(self):
        from gestor_modelos import procesos
        with socket.socket() as reserva:
            reserva.bind(("127.0.0.1", 0))
            puerto = reserva.getsockname()[1]
        en_todas = subprocess.Popen(["/usr/bin/nc", "-l", str(puerto)], stdin=subprocess.PIPE)
        self.addCleanup(en_todas.wait)
        self.addCleanup(en_todas.kill)
        fin = time.monotonic() + 10
        while procesos.oyentes(puerto) != [en_todas.pid] and time.monotonic() < fin:
            time.sleep(0.05)
        self.assertIs(procesos.escucha_el_proceso(puerto, en_todas.pid), True)
        with socket.socket() as mio:
            mio.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            mio.bind(("127.0.0.1", puerto))
            mio.listen()
            self.assertEqual(procesos.oyentes(puerto), [os.getpid()])
            self.assertIs(procesos.escucha_el_proceso(puerto, en_todas.pid), False)
            self.assertIs(procesos.escucha_el_proceso(puerto, os.getpid()), True)

    def test_no_poder_leer_no_es_que_no_haya_nadie(self):
        from gestor_modelos import procesos, registro_puertos
        with mock.patch.object(procesos, "procesos_bsd", lambda *_a: {}):
            self.assertIsNone(procesos.oyentes(1))
            self.assertIsNone(procesos.escucha_el_proceso(1, os.getpid()))
        with mock.patch.object(registro_puertos, "_pid_del_servicio", lambda _s: registro_puertos._SIN_RESPUESTA):
            self.assertIsNone(registro_puertos.puerto_propietario("alfa", 1))
            with self.assertRaises(registro_puertos.SinComprobar):
                registro_puertos._entrada_para_arrancar("alfa", {"alfa": {"puerto": 8810}}, 8810, (8810, 8811),
                                                        lambda _p: True, registro_puertos.puerto_propietario)

    def test_el_dueno_de_un_socket_de_archivo(self):
        from gestor_modelos import procesos
        ruta = Path(os.environ["TMPDIR"], "s")
        with socket.socket(socket.AF_UNIX) as escucha:
            os.chdir(ruta.parent)   # la ruta entera no cabe en `sun_path`
            escucha.bind("s")
            escucha.listen()
            self.assertEqual(procesos.dueno_del_socket("s"), os.getpid())
        sin_nombre = socket.socketpair()
        self.addCleanup(sin_nombre[0].close)
        self.addCleanup(sin_nombre[1].close)
        for nadie in (str(ruta), ""):
            self.assertEqual(procesos.dueno_del_socket(nadie), 0)


if __name__ == "__main__":
    unittest.main()
