# portabilidad: fixture sintético — modelos, puertos y programas inventados
"""Varios programas piden modelos que no caben a la vez: a ninguno se le corta la respuesta, ninguno espera a otro que le
espera a él, y el motivo que lee cada uno es verdad."""
from __future__ import annotations

import json
import os
import subprocess
import sys
import threading
import time
import unittest
from pathlib import Path
from unittest import mock
from urllib.request import Request, urlopen

from gestor_modelos.pruebas import banco_gestores, entorno
from gestor_modelos.pruebas.banco_gestores import INTERNO, RUTAS, ConGestores, interna


class EnSubproceso(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_cada_clase_en_su_proceso(self):
        banco_gestores.pasar(self, "gestor_modelos.pruebas.test_varios_gestores",
                             ("NadieSeCorta", "NadieSeCortaEnOtro", "SinEsperasCruzadas", "MotivoCierto"))


class SinCortar(ConGestores):
    """Alfa es un motor sin `/slots`: que está respondiendo solo lo saben los gestores."""

    def _no_se_corta(self, programa: str, destino: str) -> None:
        for ruta in RUTAS:
            with self.subTest(ruta=ruta):
                self.alfa.piensa = self.PLAZO + 1.5
                respuesta = self._a_la_vez("alfa-7b", a=programa, ruta=ruta)
                self._hasta(lambda: self.alfa.respondiendo)
                codigo, motivo, segundos = self._pedir(destino)
                self.assertEqual(codigo, 503, motivo)
                self.assertIn("«Alfa 7B» está respondiendo a otra petición", motivo)
                self.assertLess(segundos, self.PLAZO + 4)
                self.assertEqual((respuesta()[0], self.apagados, self.alfa.cortadas), (200, [], 0))


@interna
class NadieSeCorta(SinCortar):
    def test_por_ninguna_ruta_en_el_mismo_programa(self):
        self._no_se_corta("mcode", "beta-9b")

    def test_ni_para_encender_uno_que_carga_el_propio_gestor(self):
        del self.catalogo["beta-9b"]["compartido"]
        with mock.patch.object(self.m.gestor, "_asegurar_backend", lambda *_a: self.fail("carga encima")):
            self._no_se_corta("mcode", "beta-9b")

    def test_una_modalidad_tampoco(self):
        """Voz, OCR y las demás van directas a su servidor, sin turno."""
        self.catalogo["alfa-7b"]["modalidad"] = "asr"
        self.alfa.piensa = self.PLAZO + 1.5
        respuesta = self._a_la_vez("alfa-7b", a="omp", ruta="/v1/audio/transcriptions")
        self._hasta(lambda: self.alfa.respondiendo)
        self.assertEqual(self._pedir()[0], 503)
        self.assertEqual((respuesta()[0], self.alfa.cortadas), (200, 0))


@interna
class NadieSeCortaEnOtro(SinCortar):
    def test_por_ninguna_ruta_desde_otro_programa(self):
        self._no_se_corta("omp", "beta-9b")

    def test_si_acaba_a_tiempo_el_pedido_entra_solo(self):
        self.alfa.piensa = 0.8
        respuesta = self._a_la_vez("alfa-7b", a="omp", ruta="/v1/responses")
        self._hasta(lambda: self.alfa.respondiendo)
        codigo, cuerpo, _ = self._pedir()
        self.assertEqual((codigo, json.loads(cuerpo)), (200, {"de": "beta-9b"}))
        self.assertEqual((respuesta()[0], self.apagados, self.alfa.cortadas), (200, ["alfa-7b"], 0))


@interna
class SinEsperasCruzadas(ConGestores):
    def test_quien_espera_el_turno_de_cargar_no_ocupa_el_modelo_que_tenia(self):
        """OMP usó Alfa y acabó. mcode pide Beta y OMP pide Gamma, que espera a que mcode acabe de cargar."""
        self.assertEqual(self._pedir("alfa-7b", a="omp")[0], 200)
        self.tarda_en_arrancar = 0.6
        beta = self._a_la_vez("beta-9b")
        time.sleep(0.2)
        gamma = self._a_la_vez("gamma-3b", a="omp")
        codigo, cuerpo, _ = beta()
        self.assertEqual((codigo, json.loads(cuerpo)), (200, {"de": "beta-9b"}))
        self.assertEqual(self.apagados[0], "alfa-7b")
        codigo, cuerpo, _ = gamma()
        self.assertTrue(codigo == 200 or "«Beta 9B»" in cuerpo, cuerpo)

    def _descargar(self) -> tuple[int, dict]:
        peticion = Request(f"http://127.0.0.1:{self.puertos['omp']}/descargar?si_ocioso=1", data=b"{}",
                           headers={"Content-Type": "application/json"})
        try:
            with urlopen(peticion, timeout=10) as r:
                return r.status, json.load(r)
        except OSError as error:
            with error:
                return error.code, json.load(error)

    def test_un_modelo_propio_ocioso_se_suelta_aunque_su_programa_espere_a_otro(self):
        self.omp.gestor.backend_modelo = "delta-2b"
        with self.m.cerrojo_global(5):
            gamma = self._a_la_vez("gamma-3b", a="omp")
            self._hasta(lambda: self.omp.gestor.en_vuelo)
            self.assertEqual(self._descargar()[0], 200)
            gamma()

    def test_y_no_si_esta_respondiendo(self):
        self.omp.gestor.backend_modelo = "delta-2b"
        self.omp.gestor.contar_respuesta("delta-2b", 1)
        self.assertEqual(self._descargar(), (409, {"ocupado": "delta-2b", "instancia": "omp"}))

    def test_un_rechazo_a_otro_programa_no_vale_para_quien_hacia_cola(self):
        """OMP se rinde mientras mcode, con plazo de sobra, espera en su cola. Entonces acaba Alfa."""
        self.enterContext(entorno.sustituir_en_modulos(self.m, "OCIOSO_PARA_CAMBIAR_S", 60))
        self.alfa.piensa = 60
        alfa = self._a_la_vez("alfa-7b")
        self._hasta(lambda: self.alfa.respondiendo)
        mcode = self._a_la_vez("beta-9b")
        self._hasta(lambda: self.m.gestor.kv.estado()["en_cola"])
        self.assertEqual(self._pedir("beta-9b", a="omp")[0], 503)
        self.alfa.acaba.set()
        codigo, cuerpo, _ = mcode()
        self.assertEqual((alfa()[0], codigo, self.alfa.cortadas), (200, 200, 0), cuerpo)

    def test_si_el_cliente_se_va_mientras_se_enciende_el_modelo_no_queda_ocupado(self):
        turno = self.m.Turno(self.m.gestor.kv, 0, 0, modelo="beta-9b")
        turno.soltar()
        turno.responde(self.m.gestor)   # el hilo que lo encendía acaba después
        self.assertEqual(self.m.gestor.respondiendo(), {})

    def test_varias_peticiones_al_mismo_modelo_no_repiten_el_plazo_en_fila(self):
        self.alfa.slots, self.alfa.ocupado_hasta = True, time.monotonic() + 600
        pedidas = [self._a_la_vez("beta-9b", a=a) for a in ("mcode", "omp") * 3]
        for resultado in pedidas:
            codigo, motivo, segundos = resultado()
            self.assertEqual(codigo, 503)
            self.assertIn("«Alfa 7B» está respondiendo", motivo)
            self.assertLess(segundos, self.PLAZO + 3)

    def test_el_que_espera_al_modelo_de_otro_programa_tambien_lo_publica(self):
        """Quien ya esperaba el mismo modelo no vuelve a pedírselo."""
        from gestor_modelos import convivencia
        del self.catalogo["beta-9b"]["compartido"]
        desde, ocupado = time.time(), self.m.Ocupado("«alfa-7b» está respondiendo")
        with mock.patch.object(self.m.gestor, "_hacer_sitio", lambda *_a: None), \
                mock.patch.object(self.m.gestor, "_asegurar_backend", lambda *_a: (False, ocupado)):
            self.assertEqual(self.m.gestor.asegurar_backend("beta-9b"), (False, ocupado))
        self.assertEqual(convivencia.espera_desde("beta-9b", desde), ocupado)

    def test_un_servidor_colgado_sin_nadie_conectado_deja_sitio(self):
        self.alfa.tarda = 30
        codigo, cuerpo, _ = self._pedir()
        self.assertEqual((codigo, self.apagados), (200, ["alfa-7b"]), cuerpo)

    def test_un_corte_no_es_que_no_haya_nadie(self):
        """Una conexión que se corta a medias no dice que el modelo esté libre: con alguien usándolo, no se apaga."""
        import http.server
        corta = [b""]

        class Corta(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                self.wfile.write(corta[0])
                self.close_connection = True

            def log_message(self, *_):
                pass
        servidor = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Corta)
        self.addCleanup(servidor.server_close)
        self.addCleanup(servidor.shutdown)
        threading.Thread(target=servidor.serve_forever, daemon=True).start()
        self.alfa.puerto = servidor.server_port
        ocioso = self.servicio._liberar_para.__globals__["_esperar_ocioso"]
        for corta[0] in (b"", b"HTTP/1.1 200 OK\r\nContent-Length: 9\r\n\r\n{"):
            with self.subTest(corta[0]):
                self.assertTrue(ocioso(self.alfa.puerto, 0, "alfa-7b"))
        self._conectar_con_alfa()
        for corta[0] in (b"", b"HTTP/1.1 200 OK\r\nContent-Length: 9\r\n\r\n{"):
            with self.subTest(corta[0], conectado=True):
                self.assertFalse(ocioso(self.alfa.puerto, 0, "alfa-7b"))

    def test_quien_se_lanza_desde_aqui_no_es_cliente_hasta_su_exec(self):
        """Hasta entonces tiene una copia de nuestras conexiones, también de la que aquí ya se ha cerrado."""
        orden = f"""if True:
            import os, signal, socket, sys
            from gestor_modelos import procesos
            conexion = socket.create_connection(('127.0.0.1', {self.alfa.puerto}))
            hijo = os.fork()
            if not hijo:
                signal.pause()
            conexion.close()
            try:
                print(procesos.con_clientes({self.alfa.puerto}))
            finally:
                os.kill(hijo, signal.SIGKILL)
                os.waitpid(hijo, 0)"""
        salida = subprocess.run([sys.executable, "-c", orden], cwd=banco_gestores.LIB, capture_output=True, text=True, timeout=30)
        self.assertEqual(salida.stdout.strip(), "False", salida.stderr)

    def _conectar_con_alfa(self) -> None:
        """Otro programa habla con el motor sin pasar por ningún gestor."""
        orden = f"import socket, sys; c = socket.create_connection(('127.0.0.1', {self.alfa.puerto})); sys.stdin.read()"
        cliente = subprocess.Popen([sys.executable, "-c", orden], stdin=subprocess.PIPE)
        self.addCleanup(cliente.wait)
        self.addCleanup(cliente.stdin.close)
        self._hasta(lambda: self.servicio.procesos.con_clientes(self.alfa.puerto))

    def test_a_quien_habla_directamente_con_el_motor_tampoco_se_le_corta(self):
        self._conectar_con_alfa()
        self.assertIn("«Alfa 7B» está respondiendo", self._pedir()[1])
        self.assertEqual(self.apagados, [])

    def test_y_con_alguien_conectado_no(self):
        self.alfa.tarda = 30
        self._conectar_con_alfa()
        self.assertIn("«Alfa 7B» está respondiendo", self._pedir()[1])
        self.assertEqual(self.apagados, [])


@interna
class MotivoCierto(ConGestores):
    def test_repetir_nada_mas_leer_el_motivo_no_devuelve_el_de_antes(self):
        self.alfa.slots, self.alfa.ocupado_hasta = True, time.monotonic() + 600
        self.assertEqual(self._pedir()[0], 503)
        self.alfa.ocupado_hasta = 0
        codigo, cuerpo, _ = self._pedir()
        self.assertEqual((codigo, self.apagados), (200, ["alfa-7b"]), cuerpo)

    def test_uno_que_se_enciende_no_esta_respondiendo(self):
        self.alfa.encendido = False
        self.tarda_en_arrancar = self.PLAZO + 2
        alfa = self._a_la_vez("alfa-7b")
        time.sleep(0.3)
        for programa in ("mcode", "omp"):
            with self.subTest(programa=programa):
                codigo, motivo, segundos = self._pedir(a=programa)
                self.assertEqual(codigo, 503)
                self.assertTrue(motivo.startswith("«Beta 9B» no puede entrar ahora: «Alfa 7B» se está encendiendo"), motivo)
                self.assertLess(segundos, self.PLAZO + 1.5)
        self.assertEqual(alfa()[0], 200)

    def test_el_modelo_que_carga_otro_programa_se_nombra_y_se_espera(self):
        """OMP responde con un modelo que cargó él; mcode pide uno con servicio."""
        self.alfa.encendido = False
        self.catalogo["delta-2b"] = {"motor": "llamacpp", "contexto": 4096, "pesos_gib": 60, "medir": False}
        self.propios["omp"] = 64.0
        omp = self.omp.gestor
        omp.backend_modelo = "delta-2b"
        omp.contar_respuesta("delta-2b", 1)
        with mock.patch.object(omp, "parar_backend", lambda: self.propios.clear()):
            codigo, motivo, _ = self._pedir()
            self.assertEqual(codigo, 503)
            self.assertIn("«Delta 2B» está respondiendo a otra petición", motivo)
            self.assertTrue(self.propios)
            threading.Timer(0.8, omp.contar_respuesta, ("delta-2b", -1)).start()
            codigo, cuerpo, _ = self._pedir()
        self.assertEqual((codigo, json.loads(cuerpo), self.propios), (200, {"de": "beta-9b"}, {}))

    def test_un_modelo_de_brida_no_es_de_fuera(self):
        """En un Mac con poca memoria, con un solo modelo a la vez."""
        orden = (77, f"/x/llama-server --port {self.alfa.puerto} -m x")
        del self.catalogo["beta-9b"]["compartido"]
        turno = self.m.Turno(self.m.gestor.kv, 0, 0, modelo="beta-9b")
        with entorno.sustituir_en_modulos(self.m, "_RAM_GIB", 32.0), \
                entorno.sustituir_en_modulos(self.m, "otros_llama_servers", lambda: [orden]):
            for motivo in (self.m.gestor._estorba_un_servicio("beta-9b"),
                           self.m.gestor._asegurar_backend("beta-9b", False, turno)[1]):
                self.assertIn("«alfa-7b» sigue encendido", motivo)
                self.assertNotIn("fuera de Brida", motivo)
        ajeno = (78, "/x/llama-server --port 9 -m x")
        with entorno.sustituir_en_modulos(self.m, "_RAM_GIB", 32.0), \
                entorno.sustituir_en_modulos(self.m, "otros_llama_servers", lambda: [ajeno]):
            self.assertIn("fuera de Brida", self.m.gestor._asegurar_backend("beta-9b", False, turno)[1])

    def test_ocupado_no_cuenta_como_fallo_del_que_carga_el_propio_gestor(self):
        del self.catalogo["beta-9b"]["compartido"]
        self.alfa.slots, self.alfa.ocupado_hasta = True, time.monotonic() + 600
        corte = mock.MagicMock()
        with entorno.sustituir_en_modulos(self.m, "anotar_corte", corte):
            self.assertIn("«Alfa 7B» está respondiendo", self._pedir()[1])
        corte.assert_not_called()

    def test_quien_no_carga_todavia_se_va_antes_de_volver_a_encenderlo(self):
        """El servicio publica el motivo y después sale: encenderlo mientras tanto no haría nada."""
        puertos, vistos = self.m.registro_puertos, []
        pids = iter([500, 500, 501])
        with mock.patch.object(puertos, "_pid_del_servicio", lambda _s: vistos.append(1) or next(pids)):
            puertos.esperar_a_que_salga("ai.prueba.beta-9b", 500)
        self.assertEqual(len(vistos), 3)

    def test_launchd_puede_tardar_en_volver_a_arrancarlo(self):
        puertos = self.m.registro_puertos
        for pids, hasta in (([0] * 30, puertos.SIN_ARRANCAR_S), ([7, *[0] * 30], 1 + puertos.PARADO_S)):
            with self.subTest(visto=pids[0]), mock.patch.object(puertos, "_pid_del_servicio", lambda _s, i=iter(pids): next(i)):
                arranque, veces = puertos.Arranque("ai.prueba.beta-9b"), 1
                while not arranque.cerrado():
                    veces += 1
                self.assertEqual(veces, hasta)

    # ── Imagen ───────────────────────────────────────────────────────────────────────────────────────────────
    def _con_imagen(self):
        from gestor_modelos import rutas
        self.alfa.encendido = False
        imagen = banco_gestores.Motor(self, "flux-1b")
        Path(rutas.CATALOGO_IMAGEN).parent.mkdir(parents=True, exist_ok=True)
        Path(rutas.CATALOGO_IMAGEN).write_text(json.dumps({"modelos": {"flux-1b": {
            "puerto": imagen.puerto, "servicio": "ai.prueba.flux-1b", "nombre": "flux-1b"}}}))
        self.addCleanup(os.unlink, rutas.CATALOGO_IMAGEN)
        self.propios["imagen"] = 64.0
        for doble, valor in (("_servicios_imagen", lambda: [("flux-1b", {"puerto": imagen.puerto, "servicio": "x", "pesos_gib": 60})]),
                             ("_detener_imagen", lambda _m: (imagen.apagar(), self.propios.clear()))):
            self.enterContext(entorno.sustituir_en_modulos(self.servicio, doble, valor))
        return imagen

    def _crear(self, imagen, segundos: float):
        """Un programa pide una imagen que tarda esos segundos."""
        imagen.piensa = segundos
        orden = (f"import urllib.request as u; u.urlopen(u.Request('http://127.0.0.1:{imagen.puerto}/v1/images/generations', "
                 "data=b'{}')).read()")
        cliente = subprocess.Popen([sys.executable, "-c", orden])
        self.addCleanup(cliente.wait)
        self._hasta(lambda: imagen.respondiendo)

    def test_una_imagen_que_no_acaba_se_dice_por_su_nombre(self):
        imagen = self._con_imagen()
        self._crear(imagen, self.PLAZO + 2)
        codigo, motivo, _ = self._pedir()
        self.assertEqual((codigo, imagen.cortadas), (503, 0))
        self.assertIn("«Flux 1B» está creando una imagen", motivo)

    def test_y_si_acaba_a_tiempo_el_pedido_entra_solo(self):
        imagen = self._con_imagen()
        self._crear(imagen, 0.8)
        self.assertEqual((self._pedir()[0], imagen.encendido, imagen.cortadas), (200, False, 0))

    def test_los_ajustes_y_la_barra_la_llaman_igual(self):
        from gestor_modelos import estado
        self._con_imagen()
        self.assertEqual((estado.nombre_visible("flux-1b"), estado.nombre_visible("nadie")), ("Flux 1B", None))

    # ── Quién usa cada modelo ────────────────────────────────────────────────────────────────────────────────
    def test_se_apunta_el_programa_que_pidio_el_modelo(self):
        uso = Path(self.m.USO_DIR, "alfa-7b.json")
        orden = (f"import json, urllib.request as u; u.urlopen(u.Request('http://127.0.0.1:{self.puertos['mcode']}{RUTAS[0]}', "
                 "data=json.dumps({'model': 'alfa-7b', 'messages': []}).encode(), headers={'Content-Type': 'application/json'})).read()")
        mock.patch.stopall()
        original = banco_gestores._modulo("mcode", "banco_uso")
        with entorno.sustituir_en_modulos(self.m, "registrar_uso", original.registrar_uso), \
                mock.patch.object(original.contexto, "PUERTO", self.puertos["mcode"]):
            cliente = subprocess.Popen([sys.executable, "-c", orden])
            self.assertEqual(cliente.wait(20), 0)
        self.assertEqual(list(json.loads(uso.read_text())), [str(cliente.pid)])


if __name__ == "__main__":
    unittest.main()
