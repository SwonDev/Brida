"""Convivencia de modelos dedicados por la interfaz HTTP pública, con motores falsos."""

from __future__ import annotations

import importlib.machinery
import importlib.util
import json
import os
import socket
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from contextlib import contextmanager
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.error import HTTPError
from urllib.request import Request, urlopen

from gestor_modelos.pruebas import entorno

INTERNO = os.environ.get("PORT_DOS_MODELOS_TEST_INTERNO") == "1"
LIB = Path(os.environ.get("GESTOR_LIB") or Path(__file__).resolve().parents[2])


class TestEnSubproceso(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_convivencia_por_http_aislada(self):
        with tempfile.TemporaryDirectory(prefix="modelo-prueba-") as temporal:
            raiz = Path(temporal)
            home = raiz / "casa"
            tmp = raiz / "tmp"
            home.mkdir()
            tmp.mkdir()
            entorno = {
                **os.environ,
                "HOME": str(home),
                "TMPDIR": str(tmp),
                "GESTOR_LIB": str(LIB),
                "PORT_DOS_MODELOS_TEST_INTERNO": "1",
                "PYTHONDONTWRITEBYTECODE": "1",
            }
            resultado = subprocess.run(
                [sys.executable, "-m", "unittest", "gestor_modelos.pruebas.test_port_dos_modelos", "-v"],
                cwd=LIB,
                env=entorno,
                capture_output=True,
                text=True,
                timeout=30,
            )
        self.assertEqual(resultado.returncode, 0, resultado.stdout + resultado.stderr)
        self.assertRegex(resultado.stderr, r"Ran [0-9]+ tests")


@unittest.skipUnless(INTERNO, "se ejecuta en el HOME temporal del subproceso")
class TestConvivenciaHTTP(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        bin_falso = Path(os.environ["TMPDIR"]) / "bin-modelo-prueba"
        bin_falso.mkdir(parents=True, exist_ok=True)
        sysctl = bin_falso / "sysctl"
        sysctl.write_text("#!/bin/sh\nprintf '137438953472\\n'\n", encoding="utf-8")
        sysctl.chmod(0o755)
        os.environ["PATH"] = f"{bin_falso}:/usr/bin:/bin:/opt/homebrew/bin"
        os.makedirs(Path.home() / ".minimax", exist_ok=True)
        sys.path.insert(0, str(LIB))
        ruta = LIB / "bin" / "mcode-servidor"
        cargador = importlib.machinery.SourceFileLoader("mcode_port_dos_modelos", str(ruta))
        spec = importlib.util.spec_from_loader(cargador.name, cargador)
        cls.m = importlib.util.module_from_spec(spec)
        sys.modules[cargador.name] = cls.m
        cargador.exec_module(cls.m)
        cls.contador = {"ahora": 0, "max": 0}
        cls.demoras = {}
        cls.huellas_anotadas = []
        cls.lock = threading.Lock()
        cls.entrado = threading.Event()
        cls.dos_en_vuelo = threading.Event()

        def backend_falso(modelo):
            class BackendFalso(BaseHTTPRequestHandler):
                def log_message(self, *_):
                    pass

                def do_GET(self):
                    cuerpo = json.dumps({"status": "ok", "data": [{"id": modelo}]}).encode()
                    self.send_response(200)
                    self.send_header("Content-Length", str(len(cuerpo)))
                    self.send_header("Connection", "close")
                    self.end_headers()
                    self.wfile.write(cuerpo)

                def do_POST(self):
                    self.rfile.read(int(self.headers.get("Content-Length", "0")))
                    with TestConvivenciaHTTP.lock:
                        TestConvivenciaHTTP.contador["ahora"] += 1
                        TestConvivenciaHTTP.contador["max"] = max(
                            TestConvivenciaHTTP.contador["max"], TestConvivenciaHTTP.contador["ahora"]
                        )
                        if TestConvivenciaHTTP.contador["ahora"] == 2:
                            TestConvivenciaHTTP.dos_en_vuelo.set()
                        TestConvivenciaHTTP.entrado.set()
                    time.sleep(TestConvivenciaHTTP.demoras.get(modelo, 0.35))
                    cuerpo = json.dumps({"modelo": modelo}).encode()
                    self.send_response(200)
                    self.send_header("Content-Length", str(len(cuerpo)))
                    self.send_header("Connection", "close")
                    self.end_headers()
                    self.wfile.write(cuerpo)
                    with TestConvivenciaHTTP.lock:
                        TestConvivenciaHTTP.contador["ahora"] -= 1

            return BackendFalso

        cls.backends = []
        for ident in ("glimmer-falso", "ista-falso", "mistral-falso"):
            servidor = ThreadingHTTPServer(("127.0.0.1", 0), backend_falso(ident))
            hilo = threading.Thread(target=servidor.serve_forever, daemon=True)
            hilo.start()
            cls.backends.append((servidor, hilo))
        puertos = [servidor.server_port for servidor, _ in cls.backends]
        catalogo = {}
        for ident, puerto, pesos in zip(
            ("glimmer-falso", "ista-falso", "mistral-falso"), puertos, (15.0, 15.0, 110.0)
        ):
            catalogo[ident] = {
                "motor": "externo",
                "compartido": {"puerto": puerto},
                "contexto": 4096,
                "pesos_gib": pesos,
                "medir": False,
            }
        catalogo["externo-sin-puerto"] = {
            "motor": "externo",
            "compartido": {},
            "contexto": 4096,
            "pesos_gib": 15.0,
            "medir": False,
        }
        cls.m.gestor.catalogo = catalogo
        cls.m.gestor.refrescar_catalogo = lambda: None
        cls.addClassCleanup(entorno.sustituir_en_modulos(
            cls.m, "_anotar_huella_puerto",
            lambda ident, puerto, *a, **k: cls.huellas_anotadas.append((ident, puerto))).close)
        cls.addClassCleanup(entorno.sustituir_en_modulos(cls.m, "registrar_uso", lambda *a, **k: None).close)
        cls.addClassCleanup(entorno.sustituir_en_modulos(cls.m, "volcar_peticion", lambda *a, **k: None).close)
        cls.front = ThreadingHTTPServer(("127.0.0.1", 0), cls.m.Handler)
        cls.front_thread = threading.Thread(target=cls.front.serve_forever, daemon=True)
        cls.front_thread.start()
        cls.addClassCleanup(cls.front_thread.join)
        cls.addClassCleanup(cls.front.server_close)
        cls.addClassCleanup(cls.front.shutdown)
        for servidor, hilo in cls.backends:
            cls.addClassCleanup(hilo.join)
            cls.addClassCleanup(servidor.server_close)
            cls.addClassCleanup(servidor.shutdown)

    def setUp(self):
        with self.lock:
            self.contador.update(ahora=0, **{"max": 0})
            self.demoras.clear()
            self.huellas_anotadas.clear()
            self.entrado.clear()
            self.dos_en_vuelo.clear()
        self.m.gestor.backend_externo = False
        self.m.gestor.backend_modelo = None
        self.m.gestor.puerto_activo = self.m.contexto.PUERTO_BACKEND

    def _pedir(self, ident):
        estado, cuerpo = self._respuesta(ident)
        self.assertEqual(estado, 200)
        self.assertEqual(json.loads(cuerpo), {"modelo": ident})

    def _respuesta(self, ident):
        cuerpo = json.dumps({"model": ident, "stream": False, "messages": [{"role": "user", "content": "x"}]}).encode()
        peticion = Request(
            f"http://127.0.0.1:{self.front.server_port}/v1/chat/completions",
            data=cuerpo,
            headers={"Content-Type": "application/json"},
        )
        try:
            with urlopen(peticion, timeout=5) as respuesta:
                return respuesta.status, respuesta.read()
        except HTTPError as error:
            return error.code, error.read()

    def _solape(self, primero, segundo):
        a = threading.Thread(target=self._pedir, args=(primero,))
        b = threading.Thread(target=self._pedir, args=(segundo,))
        a.start()
        self.assertTrue(self.entrado.wait(3), "el primer doble no recibió la petición")
        b.start()
        a.join(5)
        b.join(5)
        self.assertFalse(a.is_alive(), "la primera petición quedó bloqueada")
        self.assertFalse(b.is_alive(), "la segunda petición quedó bloqueada")
        return self.contador["max"]

    def test_dos_modelos_que_caben_generan_a_la_vez(self):
        self.assertEqual(self._solape("glimmer-falso", "ista-falso"), 2)

    def test_health_publica_dedicados_en_vuelo_mientras_concurren(self):
        a = threading.Thread(target=self._pedir, args=("glimmer-falso",))
        b = threading.Thread(target=self._pedir, args=("ista-falso",))
        a.start()
        self.assertTrue(self.entrado.wait(3), "el primer doble no recibió la petición")
        b.start()
        self.assertTrue(self.dos_en_vuelo.wait(3), "los dos dedicados no llegaron a estar en vuelo")
        with urlopen(f"http://127.0.0.1:{self.front.server_port}/health", timeout=3) as respuesta:
            salud = json.loads(respuesta.read())
        a.join(5)
        b.join(5)
        self.assertFalse(a.is_alive(), "la primera petición quedó bloqueada")
        self.assertFalse(b.is_alive(), "la segunda petición quedó bloqueada")
        self.assertEqual(salud["dedicados_en_vuelo"], {"glimmer-falso": 1, "ista-falso": 1})

    def test_mistral_espera_a_que_quede_libre_el_modelo(self):
        self.assertEqual(self._solape("glimmer-falso", "mistral-falso"), 1)

    def test_arranque_dedicado_fallido_no_bloquea_otro_dedicado_sano(self):
        with socket.socket() as socket_temporal:
            socket_temporal.bind(("127.0.0.1", 0))
            puerto_inactivo = socket_temporal.getsockname()[1]
        self.m.gestor.catalogo["lento-ded"] = {
            "motor": "externo",
            "compartido": {"puerto": puerto_inactivo, "servicio": "servicio-falso"},
            "contexto": 4096,
            "pesos_gib": 15.0,
            "medir": False,
        }
        iniciando = threading.Event()
        resultado_lento = []
        encender_original = self.m.servicio_launchd.encender

        def encender_lento(_servicio):
            iniciando.set()
            time.sleep(0.9)
            return 1, "fallo deliberado del doble"

        self.m.servicio_launchd.encender = encender_lento
        hilo = threading.Thread(
            target=lambda: resultado_lento.append(self.m.gestor.asegurar_backend("lento-ded"))
        )
        try:
            hilo.start()
            self.assertTrue(iniciando.wait(2), "no se alcanzó el arranque falso")
            inicio = time.monotonic()
            ok, _ = self.m.gestor.asegurar_backend("glimmer-falso")
            duracion = time.monotonic() - inicio
            self.assertTrue(ok, "el servidor dedicado sano no quedó disponible")
            self.assertLess(duracion, 0.4, f"el dedicado sano esperó {duracion:.3f}s")
        finally:
            hilo.join(3)
            self.m.servicio_launchd.encender = encender_original
            self.m.gestor.catalogo.pop("lento-ded", None)
        self.assertFalse(hilo.is_alive(), "el intento de arranque no terminó")
        self.assertEqual(resultado_lento[0][0], False)

    def test_encendido_aceptado_sin_salud_rechaza_y_revierte_estado(self):
        with socket.socket() as socket_temporal:
            socket_temporal.bind(("127.0.0.1", 0))
            puerto_inactivo = socket_temporal.getsockname()[1]
        ident = "dedicado-sin-salud"
        self.m.gestor.catalogo[ident] = {
            "motor": "externo",
            "compartido": {"puerto": puerto_inactivo, "servicio": "servicio-sin-salud"},
            "espera_s": 1,
            "contexto": 4096,
            "pesos_gib": 15.0,
            "medir": False,
        }
        encender_original = self.m.servicio_launchd.encender
        self.m.servicio_launchd.encender = lambda _servicio: (0, "")
        try:
            estado, cuerpo = self._respuesta(ident)
        finally:
            self.m.servicio_launchd.encender = encender_original
            self.m.gestor.catalogo.pop(ident, None)

        self.assertEqual(estado, 503, cuerpo)
        self.assertIn("«Dedicado Sin Salud» no ha respondido", json.loads(cuerpo)["error"]["message"])
        self.assertNotIn(b"NameError", cuerpo)
        self.assertFalse(self.m.gestor.backend_externo)
        self.assertIsNone(self.m.gestor.backend_modelo)
        self.assertEqual(self.m.gestor.puerto_activo, self.m.contexto.PUERTO_BACKEND)

    def test_la_espera_de_salud_permanece_bajo_cerrojo_de_servicio(self):
        from gestor_modelos import rutas

        ident = "glimmer-falso"
        spec_anterior = self.m.gestor.catalogo[ident]
        spec_servicio = {**spec_anterior, "servicio": "servicio-salud-cerrojo"}
        self.m.gestor.catalogo[ident] = spec_servicio
        cerrojo_original = rutas.cerrojo_servicio
        encender_original = self.m.servicio_launchd.encender
        estado = {"cerrojo": False, "encendido": False, "saludes": 0}
        eventos = []

        @contextmanager
        def cerrojo_trazado(servicio, plazo):
            eventos.append(("cerrojo-entra", servicio, plazo))
            estado["cerrojo"] = True
            try:
                yield
            finally:
                estado["cerrojo"] = False
                eventos.append(("cerrojo-sale", servicio))

        def encender(servicio):
            eventos.append(("encender", servicio, estado["cerrojo"]))
            estado["encendido"] = True
            return 0, ""

        def salud(_puerto, _ruta):
            if estado["encendido"]:
                estado["saludes"] += 1
                eventos.append(("salud", estado["cerrojo"]))
                return estado["saludes"] >= 2
            return False

        self.m.gestor.comprobados.clear()   # está apagado: nadie recuerda su proceso
        rutas.cerrojo_servicio = cerrojo_trazado
        self.m.gestor.es_su_servidor = lambda *_a, **_k: True
        self.m.servicio_launchd.encender = encender
        try:
            with entorno.sustituir_en_modulos(self.m, "_salud_puerto", salud):
                self._pedir(ident)
        finally:
            rutas.cerrojo_servicio = cerrojo_original
            del self.m.gestor.es_su_servidor
            self.m.servicio_launchd.encender = encender_original
            self.m.gestor.catalogo[ident] = spec_anterior

        self.assertIn(("encender", "servicio-salud-cerrojo", True), eventos)
        salud_durante_arranque = [evento[1] for evento in eventos if evento[0] == "salud"]
        self.assertEqual(salud_durante_arranque, [True, True])
        self.assertEqual(eventos[-1], ("cerrojo-sale", "servicio-salud-cerrojo"))

    def test_dedicado_ambiguo_se_rechaza_por_el_contrato_explicito(self):
        ident = "glimmer-falso"
        spec_anterior = self.m.gestor.catalogo[ident]
        self.m.gestor.catalogo[ident] = {**spec_anterior, "ambiguo": True}
        try:
            estado, cuerpo = self._respuesta(ident)
        finally:
            self.m.gestor.catalogo[ident] = spec_anterior

        self.assertEqual(estado, 503, cuerpo)
        self.assertIn("varias cuantizaciones sin elegir".encode(), cuerpo)

    def test_anota_el_puerto_del_dedicado_de_la_peticion(self):
        self.demoras.update({"glimmer-falso": 0.7, "ista-falso": 0.05})
        hilo = threading.Thread(target=self._pedir, args=("glimmer-falso",))
        hilo.start()
        self.assertTrue(self.entrado.wait(3), "el dedicado lento no recibió la petición")
        self._pedir("ista-falso")
        hilo.join(5)
        self.assertFalse(hilo.is_alive(), "la petición Glimmer quedó bloqueada")
        puerto_glimmer = self.m.gestor.catalogo["glimmer-falso"]["compartido"]["puerto"]
        self.assertIn(("glimmer-falso", puerto_glimmer), self.huellas_anotadas)

    def test_error_sse_cierra_el_chunked(self):
        cuerpo = json.dumps(
            {"model": "externo-sin-puerto", "stream": True, "messages": [{"role": "user", "content": "x"}]}
        ).encode()
        with socket.create_connection(("127.0.0.1", self.front.server_port), timeout=3) as conexion:
            conexion.settimeout(3)
            conexion.sendall(
                b"POST /v1/chat/completions HTTP/1.1\r\n"
                + f"Host: 127.0.0.1:{self.front.server_port}\r\n".encode()
                + b"Connection: close\r\nContent-Type: application/json\r\n"
                + f"Content-Length: {len(cuerpo)}\r\n\r\n".encode()
                + cuerpo
            )
            respuesta = bytearray()
            while bloque := conexion.recv(4096):
                respuesta.extend(bloque)
        self.assertIn(b"HTTP/1.1 200", respuesta)
        self.assertIn(b"data: [DONE]", respuesta)
        self.assertTrue(respuesta.endswith(b"0\r\n\r\n"), respuesta[-80:])

    def test_dos_errores_sse_seguidos_cierran_chunked_en_keep_alive(self):
        cuerpo = json.dumps(
            {"model": "externo-sin-puerto", "stream": True, "messages": [{"role": "user", "content": "x"}]}
        ).encode()

        def exactos(conexion, cantidad):
            salida = bytearray()
            while len(salida) < cantidad:
                bloque = conexion.recv(cantidad - len(salida))
                self.assertTrue(bloque, "la conexión se cerró antes de completar la respuesta")
                salida.extend(bloque)
            return bytes(salida)

        def linea(conexion):
            salida = bytearray()
            while not salida.endswith(b"\r\n"):
                salida.extend(exactos(conexion, 1))
            return bytes(salida)

        def pedir_y_leer(conexion):
            conexion.sendall(
                b"POST /v1/chat/completions HTTP/1.1\r\n"
                + f"Host: 127.0.0.1:{self.front.server_port}\r\n".encode()
                + b"Content-Type: application/json\r\n"
                + f"Content-Length: {len(cuerpo)}\r\n\r\n".encode()
                + cuerpo
            )
            cabeceras = bytearray()
            while not cabeceras.endswith(b"\r\n\r\n"):
                cabeceras.extend(exactos(conexion, 1))
            self.assertIn(b"HTTP/1.1 200", cabeceras)
            longitud = int(linea(conexion).strip(), 16)
            datos = exactos(conexion, longitud)
            self.assertEqual(exactos(conexion, 2), b"\r\n")
            self.assertIn(b"data: [DONE]", datos)
            self.assertEqual(linea(conexion), b"0\r\n")
            self.assertEqual(exactos(conexion, 2), b"\r\n")

        with socket.create_connection(("127.0.0.1", self.front.server_port), timeout=3) as conexion:
            conexion.settimeout(1)
            pedir_y_leer(conexion)
            pedir_y_leer(conexion)

    def test_motivo_no_cabe_conserva_decimales_de_los_techos(self):
        techo_previo = self.m.motivo_no_cabe(
            "modelo-falso",
            16.1,
            0.0,
            "estimación",
            "ahora",
            {"limites_memoria": {"wired_previo_max_gib": 15.5}},
        )
        techo_resultante = self.m.motivo_no_cabe(
            "modelo-falso",
            100.0,
            5.0,
            "estimación",
            "ahora",
            {"limites_memoria": {"wired_previo_max_gib": 128.0, "techo_resultante_gib": 104.5}},
        )
        self.assertIn("el límite seguro es 15,5:", techo_previo)
        self.assertIn("límite seguro de 104,5.", techo_resultante)

    def test_limites_memoria_malformados_no_permiten_arranque(self):
        motivo = self.m.motivo_no_cabe(
            "modelo-falso",
            1.0,
            1.0,
            "estimación",
            "ahora",
            {"limites_memoria": []},
        )
        self.assertIsNotNone(motivo)
        self.assertIn("límites de memoria", motivo)


if __name__ == "__main__":
    unittest.main()
