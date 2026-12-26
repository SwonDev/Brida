# portabilidad: fixture sintético — modelos, puertos y programas inventados
"""Por qué no entra un modelo, dicho a quien lo pide: al momento, en su idioma y con el nombre de cada modelo.

El gestor de verdad contesta por HTTP y enciende los servicios de unos motores simulados: uno que está respondiendo y
acaba, uno que no acaba, uno que no cabe, un puerto de otro programa y un motor que se cierra al arrancar.
"""
from __future__ import annotations

import importlib.machinery
import importlib.util
import io
import json
import os
import socket
import subprocess
import sys
import threading
import time
import unittest
from unittest import mock
from urllib.error import HTTPError

from gestor_modelos.pruebas import banco_gestores, entorno
from gestor_modelos.pruebas.banco_gestores import INTERNO, LIB, ConGestores, interna


class EnSubproceso(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_en_un_home_de_usar_y_tirar(self):
        banco_gestores.pasar(self, "gestor_modelos.pruebas.test_modelo_ocupado", ("OtroResponde", "SeCambia", "DemasMotivos", "Cliente"))


@interna
class OtroResponde(ConGestores):
    def setUp(self):
        super().setUp()
        self.alfa.slots = True

    def test_si_el_otro_no_acaba_se_dice_enseguida_y_no_se_le_corta(self):
        self.alfa.ocupado_hasta = time.monotonic() + 600
        for stream in (False, True):
            with self.subTest(stream=stream):
                codigo, motivo, segundos = self._pedir(stream=stream)
                self.assertEqual((codigo, motivo), (200 if stream else 503,
                    "«Beta 9B» no puede entrar ahora: «Alfa 7B» está respondiendo a otra petición y no caben los dos a la "
                    "vez en la memoria. Vuelve a intentarlo cuando termine."))
                self.assertLess(segundos, 8)
                self._sin_nada_interno(motivo)
        self.assertEqual((self.apagados, self.alfa.encendido), ([], True))
        self.assertTrue(any("beta-9b" in linea and "alfa-7b" in linea for linea in self.registro), self.registro)

    def test_en_el_idioma_de_la_persona(self):
        self.alfa.ocupado_hasta = time.monotonic() + 600
        for codigo, esperado in (("en", "“Beta 9B” can’t start right now: “Alfa 7B” is answering another request"),
                                 ("zh-Hans", "“Beta 9B”现在无法加载：“Alfa 7B”正在回答另一个请求")):
            with self.subTest(codigo=codigo), mock.patch.dict(os.environ, BRIDA_IDIOMA_PERSONA=codigo):
                self.assertIn(esperado, self._pedir()[1])


@interna
class SeCambia(ConGestores):
    def setUp(self):
        super().setUp()
        self.alfa.slots = True

    def test_si_acaba_a_tiempo_el_pedido_entra_solo(self):
        self.alfa.ocupado_hasta = time.monotonic() + 1.2
        codigo, cuerpo, _ = self._pedir()
        self.assertEqual((codigo, json.loads(cuerpo), self.apagados), (200, {"de": "beta-9b"}, ["alfa-7b"]))

    def test_tras_usar_uno_dedicado_el_propio_no_se_cuenta_a_si_mismo(self):
        """Alfa se queda como último modelo de la instancia: la petición de Beta no es una respuesta de Alfa."""
        self.assertEqual(self._pedir("alfa-7b")[0], 200)
        del self.catalogo["beta-9b"]["compartido"]

        def cargar(_gestor, _ident, _solo_respaldo, _turno):
            self.beta.encendido, self.m.gestor.puerto_activo = True, self.beta.puerto
            return True, "arrancado"
        with (mock.patch.object(self.m.Gestor, "_asegurar_backend", cargar),
              mock.patch.object(self.m.gestor, "_espera_junto_a_otros", lambda *_a: None)):
            codigo, cuerpo, _ = self._pedir()
        self.assertEqual((codigo, json.loads(cuerpo), self.apagados), (200, {"de": "beta-9b"}, ["alfa-7b"]))

    def test_el_plazo_es_uno_aunque_estorben_varios(self):
        """Uno acaba apurando el plazo; el que sigue ocupado no estrena otro entero."""
        self.gamma.encendido = self.gamma.slots = True
        self.alfa.ocupado_hasta, self.gamma.ocupado_hasta = time.monotonic() + 1.2, time.monotonic() + 600
        inicio = time.monotonic()
        ok, motivo = self.servicio._liberar_para("beta-9b", self.catalogo["beta-9b"])
        self.assertFalse(ok)
        self.assertIn("«gamma-3b» está respondiendo", motivo)
        self.assertLess(time.monotonic() - inicio, 2 * self.PLAZO + 2.5)   # el plazo y los dos segundos que asienta tras apagar

    def test_un_gestor_que_tarda_solo_cuenta_si_alguien_habla_con_el_modelo(self):
        """Con el Mac cargado siempre tarda alguno: sin nadie al otro lado, el modelo está libre."""
        for conectado in (True, False):
            with (self.subTest(conectado=conectado), entorno.sustituir_en_modulos(self.m, "INSTANCIAS", {"omp": {"puerto": 1}}),
                  mock.patch.object(self.m.urllib.request, "urlopen", side_effect=TimeoutError),
                  mock.patch.object(self.m.procesos, "con_clientes", lambda _p, c=conectado: c)):
                self.assertEqual(self.m._en_vuelo_de("alfa-7b", self.alfa.puerto), int(conectado))

    def test_el_de_otra_instancia_no_se_corta_ni_ocupado_ni_si_su_gestor_tarda(self):
        """A otra instancia se le pide que suelte su modelo: dice que está ocupada o, con el Mac cargado, tarda."""
        for error, esperado in (
            (lambda: HTTPError("u", 409, "", None, io.BytesIO(b'{"ocupado": "alfa-7b"}')), "«alfa-7b» está respondiendo"),
            (lambda: TimeoutError(), "no ha dejado libre la memoria a tiempo"),
        ):
            turno = self.m.Turno(self.m.gestor.kv, 0, 0, modelo="beta-9b")
            with (self.subTest(esperado=esperado),
                  entorno.sustituir_en_modulos(self.m, "terminar_proceso", mock.Mock(side_effect=AssertionError("cierra el modelo"))),
                  mock.patch.object(self.m.urllib.request, "urlopen", side_effect=lambda *_a, e=error, **_k: self._lanza(e()))):
                ok, motivo = self.m.soltar_hermano("omp", 1, "beta-9b", turno)
                self.assertFalse(ok)
                self.assertIn(esperado, motivo)

    @staticmethod
    def _lanza(error: Exception):
        raise error

    def test_en_la_misma_instancia_tambien_se_dice(self):
        self.alfa.piensa = 6
        primera = threading.Thread(target=self._pedir, args=("alfa-7b",))
        primera.start()
        time.sleep(0.5)
        codigo, motivo, segundos = self._pedir()
        self.assertEqual(codigo, 503)
        self.assertIn("«Alfa 7B» está respondiendo a otra petición", motivo)
        self.assertLess(segundos, 5)
        self.assertEqual(self.apagados, [])
        primera.join()

    def test_dos_peticiones_al_mismo_modelo_esperan_lo_que_haga_falta(self):
        kv = self.m.PresupuestoKV()
        primero, segundo = (self.m.Turno(kv, 1, 1, modelo="alfa-7b") for _ in range(2))
        nunca = threading.Event()
        self.assertTrue(primero.esperar(nunca))
        threading.Timer(3, primero.soltar).start()
        self.assertTrue(segundo.esperar(nunca))
        self.assertIsNone(segundo.ocupado)

    def test_otro_ocupado_no_cuenta_como_fallo_de_su_configuracion(self):
        from gestor_modelos import convivencia
        self.alfa.ocupado_hasta = time.monotonic() + 600
        corte = mock.MagicMock()
        with entorno.sustituir_en_modulos(self.servicio, "anotar_corte", corte):
            self._pedir()
        corte.assert_not_called()
        self.assertTrue(convivencia.ocupado_desde("beta-9b", 0))

    def test_ajustes_ensena_quien_espera_con_los_nombres(self):
        from gestor_modelos import convivencia
        convivencia.esperar("beta-9b", self.m.motivo_ocupado("beta-9b", "alfa-7b"),
                            {"con": ["alfa-7b"], "puertos": {"alfa-7b": self.alfa.puerto}})
        espera, = convivencia.informe(128.0)["esperas"]
        self.assertEqual(espera["id"], "beta-9b")
        self.assertIn("«Beta 9B» no puede entrar ahora: «Alfa 7B» está respondiendo", espera["motivo"])


@interna
class DemasMotivos(ConGestores):
    def test_sin_memoria_se_dice_cuanta_falta(self):
        self.protegidos.add(self.alfa.puerto)
        codigo, motivo, segundos = self._pedir()
        self.assertEqual(codigo, 503)
        self.assertRegex(motivo, r"^«Beta 9B» no cabe: necesita [\d,]+ GB .* encendidos «Alfa 7B»")
        self.assertLess(segundos, 4)
        self._sin_nada_interno(motivo)

    def test_el_puerto_fijado_lo_tiene_otro_programa(self):
        with mock.patch.object(self.m.registro_puertos, "quien_impide", lambda _i: {"puerto": 8123, "nombre": "Safari"}):
            codigo, motivo, segundos = self._pedir()
        self.assertEqual(codigo, 503)
        self.assertTrue(motivo.startswith("«Beta 9B» no puede arrancar: Safari usa el puerto 8123"), motivo)
        self.assertLess(segundos, 3)

    def test_en_su_puerto_contesta_otro_programa(self):
        self.beta.encendido, self.beta.ident = True, "otra-cosa"
        del self.catalogo["beta-9b"]["compartido"]["servicio"]
        codigo, motivo, segundos = self._pedir()
        self.assertEqual(codigo, 503)
        self.assertIn("contesta otro programa, no «Beta 9B»", motivo)
        self.assertLess(segundos, 3)

    def test_un_motor_que_se_cierra_al_arrancar_no_se_espera(self):
        self.parados.touch()
        with (mock.patch.object(self.m.servicio_launchd, "encender", lambda _s: (0, "")),
              mock.patch.object(self.m.registro_puertos, "SIN_ARRANCAR_S", 3)):
            codigo, motivo, segundos = self._pedir()
        self.assertEqual(codigo, 503)
        self.assertTrue(motivo.startswith("«Beta 9B» se ha cerrado al arrancar."), motivo)
        self.assertLess(segundos, 8)

    def test_las_rutas_y_las_ordenes_no_salen_del_registro(self):
        from gestor_modelos import motivos_encendido
        for motivo in ("no existe el binario /opt/motor/llama-server",
                       "se esperaba «beta-9b» en el motor y responde «otro»",
                       "no se pudo arrancar el motor: [Errno 8] Exec format error",
                       "macOS no ha podido encender «beta-9b»: launchctl kickstart no respondió en 20 s"):
            with self.subTest(motivo=motivo):
                self.assertEqual(motivos_encendido.para_la_persona(motivo, "beta-9b", self.m.nombre_visible),
                                 "Beta 9B no llegó a encenderse. Vuelve a intentarlo.")

    def test_un_motivo_que_se_entiende_llega_entero(self):
        from gestor_modelos import motivos_encendido
        for motivo, dicho in (("no se puede medir la memoria disponible, así que no se carga el modelo",
                               "No se puede medir la memoria disponible, así que no se carga el modelo."),
                              ("no se pudo conectar con el servicio local", "No se pudo conectar con el servicio local.")):
            with self.subTest(motivo=motivo):
                self.assertEqual(motivos_encendido.para_la_persona(motivo, "beta-9b", self.m.nombre_visible), dicho)

    def test_modelos_control_dice_el_mismo_motivo(self):
        """El botón de la app y de la barra: `modelos-control cargar`."""
        from gestor_modelos import convivencia
        cargador = importlib.machinery.SourceFileLoader("control_modelo_ocupado", str(LIB / "bin/modelos-control"))
        control = importlib.util.module_from_spec(importlib.util.spec_from_loader(cargador.name, cargador))
        cargador.exec_module(control)
        spec = {"propio": True, "puerto": self.beta.puerto, "servicio": "ai.prueba.beta-9b", "motor": "llamacpp"}
        dicho: list[str] = []

        def kickstart(_servicio):
            motivo = self.m.motivo_ocupado("beta-9b", "alfa-7b")
            threading.Timer(1, convivencia.esperar, ("beta-9b", motivo)).start()
        with (mock.patch.object(control, "catalogo", lambda: {"beta-9b": dict(spec), "alfa-7b": {}}),
              mock.patch.object(control, "kickstart", kickstart),
              mock.patch.object(control, "_di", lambda texto, **_k: dicho.append(texto))):
            inicio = time.monotonic()
            control.cargar("beta-9b")
        self.assertLess(time.monotonic() - inicio, 6)
        self.assertIn("«Alfa 7B» está respondiendo a otra petición", dicho[-1])


@interna
class Cliente(unittest.TestCase):
    """Qué programa usa un modelo se lee del núcleo: no lanza `lsof`, que con el Mac cargado no acababa a tiempo."""

    def test_el_proceso_al_otro_lado_de_una_conexion(self):
        from gestor_modelos import procesos, tabla_procesos
        with socket.create_server(("127.0.0.1", 0)) as servidor:
            puerto = servidor.getsockname()[1]
            orden = f"import socket, sys; c = socket.create_connection(('127.0.0.1', {puerto})); sys.stdin.read()"
            cliente = subprocess.Popen([sys.executable, "-c", orden], stdin=subprocess.PIPE)
            self.addCleanup(cliente.wait)
            self.addCleanup(cliente.stdin.close)
            conexion, (_, suyo) = servidor.accept()
            with conexion, mock.patch.object(tabla_procesos.subprocess, "run", side_effect=AssertionError("lanza algo")):
                self.assertEqual(procesos.cliente_de(suyo, puerto), cliente.pid)
                self.assertIsNone(procesos.cliente_de(suyo, puerto + 1))
                self.assertTrue(procesos.con_clientes(puerto))
            with socket.create_connection(("127.0.0.1", puerto)) as propia:
                self.assertIsNone(procesos.cliente_de(propia.getsockname()[1], puerto), "el gestor no es su cliente")
            for _ in range(5):
                with socket.create_server(("127.0.0.1", 0)) as sin_nadie:
                    if not procesos.con_clientes(sin_nadie.getsockname()[1]):
                        break
            else:
                self.fail("algún programa ajeno usaba los puertos probados")

    def test_una_conexion_que_el_servidor_ya_ha_cerrado_no_es_de_un_cliente(self):
        """Quien nace justo al abrirse una conexión se queda con su copia, y aquí y en el servidor ya se ha cerrado."""
        from gestor_modelos import procesos
        with socket.create_server(("127.0.0.1", 0)) as servidor:
            puerto = servidor.getsockname()[1]
            with socket.create_connection(("127.0.0.1", puerto)) as propia:
                conexion, _ = servidor.accept()
                heredero = subprocess.Popen(["/bin/sleep", "30"], pass_fds=[propia.fileno()])
            self.addCleanup(heredero.wait)
            self.addCleanup(heredero.kill)
            with conexion:
                self.assertTrue(procesos.con_clientes(puerto), "mientras el servidor no cierra, puede estar esperando la respuesta")
            limite = time.monotonic() + 5
            while procesos.con_clientes(puerto) and time.monotonic() < limite:
                time.sleep(0.05)
            self.assertFalse(procesos.con_clientes(puerto))

    def test_quien_hereda_una_conexion_no_es_el_cliente(self):
        """Un proceso recién lanzado tiene, hasta su `exec`, copia de las conexiones de quien lo lanza."""
        from gestor_modelos import procesos
        for _ in range(5):
            with socket.create_server(("127.0.0.1", 0)) as servidor:
                puerto = servidor.getsockname()[1]
                if procesos.con_clientes(puerto):
                    continue
                with socket.create_connection(("127.0.0.1", puerto)) as propia:
                    heredero = subprocess.Popen(["/bin/sleep", "30"], pass_fds=[propia.fileno()])
                    try:
                        self.assertIsNone(procesos.cliente_de(propia.getsockname()[1], puerto))
                        if procesos.con_clientes(puerto):
                            continue
                        return
                    finally:
                        heredero.kill()
                        heredero.wait()
        self.fail("la conexión es del gestor")


if __name__ == "__main__":
    unittest.main()
