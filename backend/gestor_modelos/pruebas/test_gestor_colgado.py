"""Regresión de streams cancelados y vigilancia del proceso gestor, con HTTP local simulado."""

from __future__ import annotations

import errno
import importlib.util
import json
import os
import queue
import runpy
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from contextlib import ExitStack
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from importlib.machinery import SourceFileLoader
from pathlib import Path
from unittest import mock

from gestor_modelos import agentes_brida, rutas
from gestor_modelos.pruebas import entorno

LIB = Path(os.environ.get("GESTOR_LIB") or Path(__file__).resolve().parents[2])
SERVIDOR = LIB / "bin" / "mcode-servidor"
VIGILANTE = LIB / "bin" / "modelos-vigilante"


def cargar_vigilante(casa):
    Path(casa).mkdir(parents=True, exist_ok=True)
    nombre = f"modelos_vigilante_colgado_{id(casa)}"
    especificacion = importlib.util.spec_from_loader(nombre, SourceFileLoader(nombre, str(VIGILANTE)))
    if especificacion is None or especificacion.loader is None:
        raise ImportError("no se pudo cargar el vigilante del borrador")
    modulo = importlib.util.module_from_spec(especificacion)
    anterior = os.environ.get("HOME")
    os.environ["HOME"] = str(casa)
    try:
        especificacion.loader.exec_module(modulo)
    finally:
        if anterior is None:
            os.environ.pop("HOME", None)
        else:
            os.environ["HOME"] = anterior
    return modulo


class GestorFalso:
    def __init__(self):
        self.lock = threading.RLock()
        self.kv = object()
        self.catalogo = {"sintetico-chat": {"motor": "simulado", "tipo": "chat"}}
        self.en_vuelo = 0
        self.backend_modelo = "sintetico-chat"
        self.backend_externo = True
        self.backend_pid = None
        self.puerto_activo = 0
        self.temporizador = None

    def refrescar_catalogo(self):
        return None

    def contar_en_vuelo(self, cuanto):
        self.en_vuelo += cuanto

    def capacidad_kv(self, _ident):
        return 1 << 20

    def asegurar_backend(self, _ident, solo_respaldo=False, turno=None):
        return True, ""

    def programar_descarga_si_sin_envoltorio(self):
        return None

    def parar_todo(self):
        return None


class TurnoFalso:
    esperado = 0
    estimados = 1
    capacidad = 1
    admitido = True

    def __init__(self, *_args, **_kwargs):
        pass

    def esperar(self, abandonado):
        return not abandonado.is_set()

    def soltar(self):
        return None

    def __bool__(self):
        return True


class BackendLento:
    def __init__(self):
        self.puertas: queue.Queue[threading.Event] = queue.Queue()
        self.solicitudes: queue.Queue[tuple[str, str | None]] = queue.Queue()
        self.codigo = 200
        self.cuerpo = b"data: respuesta-simulada\n\n"

    def handler(self):
        backend = self

        class Handler(BaseHTTPRequestHandler):
            def do_POST(self):
                puerta = threading.Event()
                backend.puertas.put(puerta)
                backend.solicitudes.put((self.path, self.headers.get("Authorization")))
                puerta.wait(20)
                try:
                    self.send_response(backend.codigo)
                    self.send_header("Content-Type", "text/event-stream")
                    self.send_header("Transfer-Encoding", "chunked")
                    self.end_headers()
                    cuerpo = backend.cuerpo if backend.codigo < 400 else b"error: motor simulado\n"
                    self.wfile.write(f"{len(cuerpo):X}\r\n".encode() + cuerpo + b"\r\n0\r\n\r\n")
                except (BrokenPipeError, ConnectionResetError, ConnectionAbortedError, TimeoutError):
                    return

            def log_message(self, *_args):
                return

        return Handler


class RegresionRelayCancelado(unittest.TestCase):
    def setUp(self):
        # Precondición de la suite: la casa y los temporales viven bajo BRIDA_TMP. Sin ese
        # entorno la prueba se omite con motivo antes de escribir en la casa real.
        temporal = os.environ.get("BRIDA_TMP")
        if not temporal:
            self.skipTest("esta prueba exige BRIDA_TMP (suite con casa aislada bajo BRIDA_TMP)")
        temporales = os.path.realpath(temporal)
        casa = os.path.realpath(os.path.expanduser("~"))
        if os.path.commonpath((casa, temporales)) != temporales:
            self.skipTest("la casa no está bajo BRIDA_TMP: no se escribe en ella")
        self.raiz = tempfile.mkdtemp(prefix="gestor-colgado-", dir=rutas.PRUEBA)
        self.addCleanup(shutil.rmtree, self.raiz, ignore_errors=True)
        catalogo = Path(casa) / ".minimax" / "modelos-locales.json"
        catalogo.parent.mkdir(parents=True, exist_ok=True)
        catalogo.write_text('{"modelos": {}}', encoding="utf-8")
        self.modulo = self._cargar_servidor()
        self.espacio = self.modulo["Handler"]._json.__globals__
        self.enterContext(entorno.sustituir_en_modulos(self.modulo, "gestor", GestorFalso()))
        self.enterContext(entorno.sustituir_en_modulos(self.modulo, "Turno", TurnoFalso))
        self.backend_estado = BackendLento()
        self.puertas_activas = []
        self.backend = None
        self.backend_hilo = None
        self.servidor = None
        self.servidor_hilo = None
        self.addCleanup(self._cerrar_servidores)
        self.backend = ThreadingHTTPServer(("127.0.0.1", 0), self.backend_estado.handler())
        self.backend.daemon_threads = True
        self.backend.block_on_close = False
        self.espacio["gestor"].puerto_activo = self.backend.server_address[1]
        self.backend_hilo = threading.Thread(target=self.backend.serve_forever, daemon=True)
        self.backend_hilo.start()

        modulo = self.modulo
        activos = {"n": 0}
        cerrojo_activos = threading.Lock()

        class HandlerObservado(modulo["Handler"]):
            def handle(self):
                with cerrojo_activos:
                    activos["n"] += 1
                try:
                    super().handle()
                finally:
                    with cerrojo_activos:
                        activos["n"] -= 1

        self.activos = activos
        self.cerrojo_activos = cerrojo_activos
        clase_servidor = modulo.get("ServidorGestor", ThreadingHTTPServer)
        if clase_servidor is ThreadingHTTPServer:
            self.servidor = clase_servidor(("127.0.0.1", 0), HandlerObservado)
            self.servidor.daemon_threads = True
        else:
            self.servidor = clase_servidor(("127.0.0.1", 0), HandlerObservado, limite_hilos=2)
        self.servidor_hilo = threading.Thread(target=self.servidor.serve_forever, daemon=True)
        self.servidor_hilo.start()

    def _cargar_servidor(self):
        with mock.patch.object(sys, "argv", [str(SERVIDOR), "--instancia", "mcode"]):
            return runpy.run_path(str(SERVIDOR), run_name=f"mcode_servidor_prueba_{id(self)}")

    def _abrir_stream(self, ruta="/v1/chat/completions", autorizacion=None, servidor=None, **campos):
        servidor = servidor or self.servidor
        s = socket.create_connection(("127.0.0.1", servidor.server_address[1]), timeout=2)
        s.settimeout(3)
        cuerpo = json.dumps({"model": "sintetico-chat", "stream": True, "messages": [], **campos}).encode()
        auth = f"Authorization: {autorizacion}\r\n".encode() if autorizacion else b""
        s.sendall(
            f"POST {ruta} HTTP/1.1\r\n".encode()
            + f"Host: 127.0.0.1:{servidor.server_address[1]}\r\n".encode()
            + auth + b"Content-Type: application/json\r\nConnection: close\r\n"
            + f"Content-Length: {len(cuerpo)}\r\n\r\n".encode()
            + cuerpo
        )
        respuesta = b""
        while b"\r\n\r\n" not in respuesta:
            respuesta += s.recv(4096)
        self.ultima_cabecera = respuesta.partition(b"\r\n\r\n")[0]
        self.assertIn(b"200", self.ultima_cabecera.partition(b"\r\n")[0])
        return s

    def _puertas_backend(self, cantidad):
        puertas = [self.backend_estado.puertas.get(timeout=3) for _ in range(cantidad)]
        self.puertas_activas.extend(puertas)
        return puertas

    def _pedir_respuesta(self, peticion):
        with socket.create_connection(("127.0.0.1", self.servidor.server_address[1]), timeout=2) as cliente:
            cliente.settimeout(3)
            cliente.sendall(peticion)
            cliente.shutdown(socket.SHUT_WR)
            partes = []
            while parte := cliente.recv(4096):
                partes.append(parte)
        return b"".join(partes)

    def test_error_de_socket_inesperado_se_anota_y_el_cierre_normal_no(self):
        registros = []
        with entorno.sustituir_en_modulos(self.modulo, "log", registros.append):
            self.espacio["registrar_error_cierre"]("cierre", BrokenPipeError("cliente cerrado"))
            self.espacio["registrar_error_cierre"]("socket", OSError(errno.EIO, "fallo simulado"))
        self.assertEqual(len(registros), 1)
        self.assertIn("socket: OSError", registros[0])
        self.assertIn("fallo simulado", registros[0])

    def test_limite_por_defecto_del_servidor_es_64_hilos(self):
        servidor = self.modulo["ServidorGestor"](("127.0.0.1", 0), self.modulo["Handler"])
        self.addCleanup(servidor.server_close)
        semaforo = servidor._cupos_http
        tomados = 0
        try:
            for _ in range(64):
                self.assertTrue(semaforo.acquire(blocking=False), "debe admitir 64 handlers")
                tomados += 1
            self.assertFalse(semaforo.acquire(blocking=False), "el handler número 65 no debe arrancar")
        finally:
            for _ in range(tomados):
                semaforo.release()

    def test_64_clientes_que_no_leen_liberan_handlers_y_models_responde_200(self):
        handler = self.modulo["Handler"]
        plazo = self.modulo["PLAZO_ESCRITURA_CLIENTE_S"]
        self.assertEqual(plazo, 10.0, "el plazo por operación debe ser de diez segundos")
        self.assertEqual(handler.timeout, plazo, "el Handler de producción debe configurar el timeout")

        modulo = self.modulo

        class HandlerCorto(handler):
            timeout = 0.5

            def handle(self):
                with self_test.cerrojo_activos:
                    self_test.activos["n"] += 1
                try:
                    super().handle()
                finally:
                    with self_test.cerrojo_activos:
                        self_test.activos["n"] -= 1

        self_test = self
        servidor = modulo["ServidorGestor"](("127.0.0.1", 0), HandlerCorto, limite_hilos=64)
        hilo_servidor = threading.Thread(target=servidor.serve_forever, daemon=True)
        hilo_servidor.start()

        def cerrar_servidor():
            if hilo_servidor.is_alive():
                servidor.shutdown()
            servidor.server_close()
            hilo_servidor.join(2)

        self.addCleanup(cerrar_servidor)
        self.backend_estado.cuerpo = b"x" * (8 * 1024 * 1024)
        clientes = []
        puertas = []
        inicio = time.monotonic()
        try:
            for _ in range(64):
                clientes.append(self._abrir_stream(servidor=servidor))
            puertas = self._puertas_backend(64)
            with self.cerrojo_activos:
                self.assertEqual(self.activos["n"], 64, "los 64 clientes deben ocupar handlers antes del plazo")
            inicio_liberacion = time.monotonic()
            for puerta in puertas:
                puerta.set()

            limite = time.monotonic() + 8
            while time.monotonic() < limite:
                with self.cerrojo_activos:
                    if self.activos["n"] == 0:
                        break
                time.sleep(0.02)
            with self.cerrojo_activos:
                self.assertEqual(self.activos["n"], 0, "el timeout debe liberar los 64 handlers")
            self.assertLess(
                time.monotonic() - inicio_liberacion,
                1.0,
                "un relay que agotó la escritura no debe esperar un segundo timeout en el finally",
            )

            puerto = servidor.server_address[1]
            with socket.create_connection(("127.0.0.1", puerto), timeout=2) as salud:
                salud.settimeout(3)
                salud.sendall(
                    f"GET /v1/models HTTP/1.1\r\nHost: 127.0.0.1:{puerto}\r\n"
                    "Connection: close\r\n\r\n".encode()
                )
                salud.shutdown(socket.SHUT_WR)
                respuesta = bytearray()
                while parte := salud.recv(4096):
                    respuesta.extend(parte)
            self.assertIn(b"200", bytes(respuesta).partition(b"\r\n")[0])
            self.assertLess(time.monotonic() - inicio, 10.0, "/v1/models debe responder antes de 10 s")
        finally:
            for puerta in puertas:
                puerta.set()
            for cliente in clientes:
                try:
                    cliente.shutdown(socket.SHUT_RDWR)
                except OSError:
                    pass
                cliente.close()

    def test_subida_activa_lenta_de_25_s_no_se_corta_por_timeout(self):
        handler = self.modulo["Handler"]
        self.assertEqual(handler.timeout, 10.0, "el timeout de producción es por operación de socket")

        servidor = self.servidor
        cuerpo = json.dumps({
            "model": "sintetico-chat", "stream": True, "messages": [],
        }, separators=(",", ":")).encode("utf-8") + b" " * 12
        cantidad_trozos = 14
        trozos = [
            cuerpo[(i * len(cuerpo)) // cantidad_trozos:((i + 1) * len(cuerpo)) // cantidad_trozos]
            for i in range(cantidad_trozos)
        ]
        self.assertEqual(b"".join(trozos), cuerpo)
        self.assertTrue(all(trozos), "cada fragmento de la subida debe llevar datos")

        cliente = socket.create_connection(("127.0.0.1", servidor.server_address[1]), timeout=2)
        cliente.settimeout(5)
        self.addCleanup(cliente.close)
        puerto = servidor.server_address[1]
        cabecera = (
            f"POST /v1/chat/completions HTTP/1.1\r\nHost: 127.0.0.1:{puerto}\r\n"
            "Content-Type: application/json\r\nConnection: close\r\n"
            f"Content-Length: {len(cuerpo)}\r\n\r\n"
        ).encode("ascii")

        inicio = time.monotonic()
        cliente.sendall(cabecera + trozos[0])
        for trozo in trozos[1:]:
            time.sleep(2)
            cliente.sendall(trozo)
        duracion = time.monotonic() - inicio
        self.assertGreaterEqual(duracion, 25.0, "la carga activa debe durar al menos 25 segundos")
        cliente.shutdown(socket.SHUT_WR)

        puerta = self._puertas_backend(1)[0]
        puerta.set()
        respuesta = bytearray()
        while parte := cliente.recv(4096):
            respuesta.extend(parte)
        self.assertIn(b"200", bytes(respuesta).partition(b"\r\n")[0])
        self.assertIn(b"respuesta-simulada", bytes(respuesta))
        self.assertGreaterEqual(duracion, 25.0)

    def _cerrar_servidores(self):
        for puerta in self.puertas_activas:
            puerta.set()
        while not self.backend_estado.puertas.empty():
            self.backend_estado.puertas.get_nowait().set()
        for servidor, hilo in ((self.servidor, self.servidor_hilo), (self.backend, self.backend_hilo)):
            if servidor is None:
                continue
            if hilo is not None and hilo.is_alive():
                servidor.shutdown()
            servidor.server_close()
            if hilo is not None:
                hilo.join(2)

    def test_clientes_que_cancelan_no_retienen_hilos_ni_bloquean_models(self):
        for _ in range(8):
            clientes = [self._abrir_stream(), self._abrir_stream()]
            puertas = self._puertas_backend(2)
            for cliente in clientes:
                cliente.shutdown(socket.SHUT_RDWR)
                cliente.close()

            limite = time.monotonic() + 2
            while time.monotonic() < limite:
                with self.cerrojo_activos:
                    if self.activos["n"] == 0:
                        break
                time.sleep(0.02)
            with self.cerrojo_activos:
                self.assertEqual(self.activos["n"], 0, "el relé debe soltar el hilo al cerrar el cliente")

            with socket.create_connection(("127.0.0.1", self.servidor.server_address[1]), timeout=1) as salud:
                salud.sendall(
                    f"GET /v1/models HTTP/1.1\r\nHost: 127.0.0.1:{self.servidor.server_address[1]}\r\n"
                    "Connection: close\r\n\r\n".encode()
                )
                respuesta = salud.recv(4096)
            self.assertIn(b"200", respuesta.partition(b"\r\n")[0])
            for puerta in puertas:
                puerta.set()

    def _actividad(self):
        return json.loads(self._pedir_respuesta(
            f"GET /actividad HTTP/1.1\r\nHost: 127.0.0.1:{self.servidor.server_address[1]}\r\nConnection: close\r\n\r\n".encode()
        ).partition(b"\r\n\r\n")[2])

    def test_se_sabe_que_espera_una_peticion_y_de_que_sesion_es(self):
        """Mientras se enciende el modelo no hay petición en el motor: la app tiene que poder decirlo, y para quién es."""
        sesion = "11111111-1111-4111-8111-11111111111a"
        encendiendo, encendido = threading.Event(), threading.Event()
        self.addCleanup(encendido.set)

        def encender(*_args, **_campos):
            encendiendo.set()
            encendido.wait(5)
            return True, ""

        with mock.patch.object(self.espacio["gestor"], "asegurar_backend", side_effect=encender):
            cliente = self._abrir_stream(user=f"brida-{sesion}")
            self.addCleanup(cliente.close)
            self.assertTrue(encendiendo.wait(3))
            datos = self._actividad()
            self.assertEqual(datos["peticiones"], [], "todavía no lee nada")
            [espera] = datos["esperas"]
            self.assertEqual((espera["modelo"], espera["sesion"], espera["fase"]), ("sintetico-chat", sesion, "encendiendo"))
            self.assertGreater(espera["inicio"], 0)
            encendido.set()
            puerta = self._puertas_backend(1)[0]
            datos = self._actividad()
            self.assertEqual(datos["esperas"], [])
            self.assertEqual([(p["sesion"], p["fase"]) for p in datos["peticiones"]], [(sesion, "prefill")])
            puerta.set()
        for ajeno in (None, 3, sesion, "brida-x", f"brida-{sesion.upper()}", f"brida-{sesion}\n"):
            self.assertIsNone(self.espacio["sesion_de"]({"user": ajeno}), ajeno)

    def test_abortar_no_se_confunde_con_el_cierre_de_escritura_del_cliente(self):
        registros = []
        lectura_lista = threading.Event()
        liberar_lectura = threading.Event()
        self.addCleanup(liberar_lectura.set)
        selector = self.espacio["select"]
        seleccionar_original = selector.select

        def seleccionar_hasta_abortar(lectores, escritores, excepcionales, timeout=None):
            resultado = seleccionar_original(lectores, escritores, excepcionales, timeout)
            if resultado[0] and len(lectores) == 1 and not lectura_lista.is_set():
                lectura_lista.set()
                if not liberar_lectura.wait(2):
                    raise TimeoutError("la prueba no liberó la lectura pendiente del cliente")
            return resultado

        with entorno.sustituir_en_modulos(self.modulo, "log", registros.append), \
                mock.patch.object(selector, "select", side_effect=seleccionar_hasta_abortar):
            cliente = self._abrir_stream()
            cliente.shutdown(socket.SHUT_WR)
            puerta = self._puertas_backend(1)[0]

            limite = time.monotonic() + 2
            while time.monotonic() < limite:
                actividad = self._pedir_respuesta(
                    f"GET /actividad HTTP/1.1\r\nHost: 127.0.0.1:{self.servidor.server_address[1]}\r\n"
                    "Connection: close\r\n\r\n".encode()
                )
                datos = json.loads(actividad.partition(b"\r\n\r\n")[2])
                if datos["peticiones"]:
                    break
                time.sleep(0.02)
            self.assertTrue(datos["peticiones"], "el stream debe aparecer en /actividad antes de abortar")
            self.assertTrue(
                lectura_lista.wait(2),
                "el watcher debe quedar en la ventana entre select y el EOF del cliente",
            )
            identificador = datos["peticiones"][0]["id"]
            cuerpo = json.dumps({"id": identificador}).encode()
            respuesta_abortar = self._pedir_respuesta(
                f"POST /abortar HTTP/1.1\r\nHost: 127.0.0.1:{self.servidor.server_address[1]}\r\n"
                f"Content-Type: application/json\r\nContent-Length: {len(cuerpo)}\r\nConnection: close\r\n\r\n".encode()
                + cuerpo
            )
            self.assertIn(b'"abortada"', respuesta_abortar)
            liberar_lectura.set()
            puerta.set()
            partes = []
            while parte := cliente.recv(4096):
                partes.append(parte)
            cliente.close()
            respuesta = b"".join(partes)

        self.assertIn(b"petici\\u00f3n cancelada desde el gestor", respuesta)
        self.assertTrue(respuesta.endswith(b"0\r\n\r\n"), respuesta[-80:])
        self.assertTrue(any("cancelada desde la app" in registro for registro in registros), registros)
        self.assertFalse(any("el cliente se fue" in registro for registro in registros), registros)

    def test_abortar_activo_antes_del_primer_select_no_consulta_el_socket(self):
        observado = threading.Event()
        selecciones = []
        threading_real = threading.Thread
        selector = self.espacio["select"]

        def hilo_vigilante(*args, **kwargs):
            objetivo = kwargs.get("target")
            if getattr(objetivo, "__name__", "") == "vigilar_cliente":
                celdas = dict(zip(objetivo.__code__.co_freevars, objetivo.__closure__ or ()))
                abortar = celdas["abortar"].cell_contents
                comprobar_original = abortar.is_set

                def comprobar_abortado():
                    observado.set()
                    return comprobar_original()

                abortar.is_set = comprobar_abortado
                abortar.set()
            return threading_real(*args, **kwargs)

        def seleccionar(*args, **kwargs):
            selecciones.append(args[0])
            return [], [], []

        with mock.patch.object(threading, "Thread", side_effect=hilo_vigilante), \
                mock.patch.object(selector, "select", side_effect=seleccionar):
            cliente = self._abrir_stream()
            self.addCleanup(cliente.close)
            puerta = self._puertas_backend(1)[0]
            try:
                self.assertTrue(observado.wait(2), "el watcher debe observar abortar antes de select")
                self.assertEqual(selecciones, [], "abortar ya activo debe saltar el primer select")
            finally:
                puerta.set()
            while cliente.recv(4096):
                pass
            cliente.close()

    def test_peticiones_largas_superan_el_limite_con_503(self):
        clientes = [self._abrir_stream(), self._abrir_stream()]
        puertas = self._puertas_backend(2)
        with socket.create_connection(("127.0.0.1", self.servidor.server_address[1]), timeout=1) as exceso:
            exceso.sendall(
                f"GET /v1/models HTTP/1.1\r\nHost: 127.0.0.1:{self.servidor.server_address[1]}\r\n"
                "Connection: close\r\n\r\n".encode()
            )
            respuesta = exceso.recv(4096)
        self.assertIn(b"503", respuesta.partition(b"\r\n")[0])
        self.assertIn(b"Retry-After: 1", respuesta)
        self.assertIn(b"Connection: close", respuesta)
        for cliente in clientes:
            cliente.close()
        for puerta in puertas:
            puerta.set()

    def test_respuesta_sse_del_motor_llega_completa_por_el_rele(self):
        cliente = self._abrir_stream()
        puerta = self._puertas_backend(1)[0]
        puerta.set()
        bloques = []
        while True:
            bloque = cliente.recv(4096)
            if not bloque:
                break
            bloques.append(bloque)
        cliente.close()
        respuesta = b"".join(bloques)
        self.assertIn(b"HTTP/1.1 200", self.ultima_cabecera)
        self.assertIn(b"data: respuesta-simulada", respuesta)
        self.assertTrue(respuesta.endswith(b"0\r\n\r\n"), respuesta[-80:])

    def test_rele_conserva_token_del_puente_y_elimina_fragmento_de_ruta(self):
        puente = self.espacio["claves_motor"]
        ruta_token = Path(puente.archivo_token(self.backend.server_address[1]))
        brida_tmp = os.path.realpath(os.environ["BRIDA_TMP"])
        self.assertEqual(os.path.commonpath((brida_tmp, str(ruta_token))), brida_tmp)
        ruta_token.parent.mkdir(parents=True, exist_ok=True)
        ruta_token.write_text("token-de-prueba", encoding="ascii")
        ruta_token.chmod(0o600)
        self.addCleanup(ruta_token.unlink, missing_ok=True)

        cliente = self._abrir_stream(
            ruta="/v1/chat/completions?x=1#fragmento",
            autorizacion="Bearer cliente",
        )
        puerta = self._puertas_backend(1)[0]
        self.assertEqual(
            self.backend_estado.solicitudes.get(timeout=2),
            ("/v1/chat/completions?x=1", "Bearer token-de-prueba"),
        )
        puerta.set()
        respuesta = b""
        while bloque := cliente.recv(4096):
            respuesta += bloque
        cliente.close()
        self.assertIn(b"data: respuesta-simulada", respuesta)

    def test_error_http_del_motor_conserva_el_detalle_sse(self):
        self.backend_estado.codigo = 503
        cliente = self._abrir_stream()
        self._puertas_backend(1)[0].set()
        bloques = []
        while True:
            bloque = cliente.recv(4096)
            if not bloque:
                break
            bloques.append(bloque)
        cliente.close()
        respuesta = b"".join(bloques)
        self.assertIn(b"el motor devolvi", respuesta)
        self.assertIn(b"503: error: motor simulado", respuesta)
        self.assertIn(b"error: motor simulado", respuesta)


def _esperar_aviso(proceso, marca):
    """Lee la salida del hijo hasta su aviso `marca`: los registros del producto pueden ir delante."""
    for linea in proceso.stdout:
        if linea.startswith(marca):
            return linea[len(marca):].rstrip("\n")
    detalle = proceso.stderr.read() if proceso.poll() is not None else ""
    raise AssertionError(f"el proceso no publicó {marca!r}: {detalle!r}")


class ParadaTermConSolicitudColgada(unittest.TestCase):
    def test_fallback_no_senala_un_backend_externo_con_pid(self):
        raiz = tempfile.mkdtemp(prefix="gestor-term-externo-", dir=rutas.PRUEBA)
        self.addCleanup(shutil.rmtree, raiz, ignore_errors=True)
        codigo_hijo = "\n".join((
            "import time",
            "print('listo', flush=True)",
            "while True: time.sleep(1)",
        ))
        permitidas = {
            "PATH", "HOME", "TMPDIR", "BRIDA_TMP", "BRIDA_DATA_ROOT", "GESTOR_PRUEBA",
            "GESTOR_PRUEBA_RAIZ", "GESTOR_LIB", "PYTHONPATH", "PYTHONDONTWRITEBYTECODE",
            "PYTHONHASHSEED", "LANG", "LC_ALL", "USER", "LOGNAME", "SHELL",
        }
        hijo = subprocess.Popen(
            [sys.executable, "-B", "-c", codigo_hijo], cwd=LIB,
            env={k: v for k, v in os.environ.items() if k in permitidas},
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, start_new_session=True,
        )
        self.addCleanup(self._terminar_proceso, hijo)
        aviso = hijo.stdout.readline()
        if aviso != "listo\n":
            detalle = hijo.stderr.read() if hijo.poll() is not None else ""
            self.fail(f"el backend externo simulado no quedó preparado: {aviso!r} {detalle!r}")

        modulo = runpy.run_path(str(SERVIDOR), run_name="mcode_term_backend_externo_prueba")
        terminado = threading.Event()
        llamadas = []
        kill_real = os.kill

        def kill_espia(pid, senal):
            llamadas.append((pid, senal))
            return kill_real(pid, senal)

        class Gestor:
            backend_externo = True
            backend_pid = hijo.pid

            def parar_todo(self):
                terminado.wait()

        with mock.patch.object(os, "kill", side_effect=kill_espia):
            modulo["_parar_con_plazo"](Gestor(), plazo=0.02)
        terminado.set()
        self.assertEqual([c for c in llamadas if c[0] == hijo.pid], [],
                         "un backend externo no debe recibir SIGTERM")
        self.assertIsNone(hijo.poll(), "el backend externo debe seguir vivo")

    def test_sigterm_termina_sin_esperar_al_hilo_http_colgado(self):
        raiz = tempfile.mkdtemp(prefix="gestor-term-", dir=rutas.PRUEBA)
        self.addCleanup(shutil.rmtree, raiz, ignore_errors=True)
        codigo = "\n".join((
            "import json, runpy, threading",
            "from http.server import BaseHTTPRequestHandler",
            f"ns = runpy.run_path({str(SERVIDOR)!r}, run_name='mcode_term_prueba')",
            "g = ns['Handler']._json.__globals__",
            "class Gestor:",
            "    def parar_todo(self): return None",
            "g['gestor'] = Gestor()",
            "ns['arranque'].gestor = g['gestor']",
            "class Handler(BaseHTTPRequestHandler):",
            "    def do_GET(self):",
            "        print('@@recibido@@', flush=True)",
            "        threading.Event().wait(300)",
            "    def log_message(self, *_args): return",
            "srv = ns['ServidorGestor'](('127.0.0.1', 0), Handler)",
            "ns['instalar_senales_parada'](srv)",
            "print('@@listo@@' + json.dumps({'puerto': srv.server_address[1]}), flush=True)",
            "srv.serve_forever()",
        ))
        permitidas = {
            "PATH", "HOME", "TMPDIR", "BRIDA_TMP", "BRIDA_DATA_ROOT", "GESTOR_PRUEBA",
            "GESTOR_PRUEBA_RAIZ", "GESTOR_LIB", "PYTHONPATH", "PYTHONDONTWRITEBYTECODE",
            "PYTHONHASHSEED", "LANG", "LC_ALL", "USER", "LOGNAME", "SHELL",
        }
        proceso = subprocess.Popen(
            [sys.executable, "-B", "-c", codigo], cwd=LIB,
            env={k: v for k, v in os.environ.items() if k in permitidas},
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
        )
        self.addCleanup(self._terminar_proceso, proceso)
        puerto = json.loads(_esperar_aviso(proceso, "@@listo@@"))["puerto"]
        cliente = socket.create_connection(("127.0.0.1", puerto), timeout=5)
        self.addCleanup(cliente.close)
        cliente.sendall(f"GET /colgada HTTP/1.1\r\nHost: 127.0.0.1:{puerto}\r\n\r\n".encode())
        self.assertEqual(_esperar_aviso(proceso, "@@recibido@@"), "",
                         "la petición no llegó al manejador que queda colgado")

        os.kill(proceso.pid, signal.SIGTERM)
        try:
            codigo_salida = proceso.wait(timeout=30)
        except subprocess.TimeoutExpired:
            proceso.kill()
            proceso.wait()
            self.fail("SIGTERM esperó al hilo HTTP colgado en vez de salir sin esperarlo")
        self.assertEqual(codigo_salida, 128 + signal.SIGTERM)

    def test_sigterm_con_lock_de_carga_sale_y_senala_el_backend_por_pid(self):
        raiz = tempfile.mkdtemp(prefix="gestor-term-lock-", dir=rutas.PRUEBA)
        self.addCleanup(shutil.rmtree, raiz, ignore_errors=True)
        pid_hijo = Path(raiz) / "backend.pid"
        hijo_termino = Path(raiz) / "backend-term"
        codigo_hijo = "\n".join((
            "import signal, sys, time",
            "def terminar(_senal, _marco):",
            f"    open({str(hijo_termino)!r}, 'w', encoding='utf-8').write('SIGTERM')",
            "    raise SystemExit(0)",
            "signal.signal(signal.SIGTERM, terminar)",
            "print('listo', flush=True)",
            "while True: time.sleep(1)",
        ))
        codigo = "\n".join((
            "import json, os, runpy, subprocess, sys, threading, time",
            "from http.server import BaseHTTPRequestHandler",
            f"ns = runpy.run_path({str(SERVIDOR)!r}, run_name='mcode_term_lock_prueba')",
            "g = ns['Handler']._json.__globals__",
            "gestor = g['gestor']",
            f"hijo = subprocess.Popen([sys.executable, '-B', '-c', {codigo_hijo!r}], cwd={str(LIB)!r}, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)",
            f"open({str(pid_hijo)!r}, 'w', encoding='utf-8').write(str(hijo.pid))",
            "assert hijo.stdout.readline() == 'listo\\n', 'el backend simulado no quedó listo'",
            "gestor.backend_pid = hijo.pid",
            "carga = threading.Event()",
            "def cargar_modelo_simulado():",
            "    with gestor.lock:",
            "        carga.set()",
            "        threading.Event().wait(300)",
            "threading.Thread(target=cargar_modelo_simulado, daemon=True).start()",
            "carga.wait()",
            "class Handler(BaseHTTPRequestHandler):",
            "    def log_message(self, *_args): return",
            "srv = ns['ServidorGestor'](('127.0.0.1', 0), Handler)",
            "ns['instalar_senales_parada'](srv)",
            "print('@@listo@@' + json.dumps({'puerto': srv.server_address[1]}), flush=True)",
            "srv.serve_forever()",
        ))
        permitidas = {
            "PATH", "HOME", "TMPDIR", "BRIDA_TMP", "BRIDA_DATA_ROOT", "GESTOR_PRUEBA",
            "GESTOR_PRUEBA_RAIZ", "GESTOR_LIB", "PYTHONPATH", "PYTHONDONTWRITEBYTECODE",
            "PYTHONHASHSEED", "LANG", "LC_ALL", "USER", "LOGNAME", "SHELL",
        }
        proceso = subprocess.Popen(
            [sys.executable, "-B", "-c", codigo], cwd=LIB,
            env={k: v for k, v in os.environ.items() if k in permitidas},
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
        )
        self.addCleanup(self._terminar_proceso, proceso)
        self.addCleanup(self._terminar_pid_de_prueba, pid_hijo)
        json.loads(_esperar_aviso(proceso, "@@listo@@"))   # el puerto ya está publicado cuando avisa

        pid = int(pid_hijo.read_text(encoding="ascii"))
        inicio = time.monotonic()
        os.kill(proceso.pid, signal.SIGTERM)
        codigo_salida = proceso.wait(timeout=30)
        self.assertEqual(codigo_salida, 128 + signal.SIGTERM, "la salida no debe ser SIGKILL")
        self.assertLess(time.monotonic() - inicio, 30.0, "SIGTERM debe salir sin esperar el lock de carga")

        self.assertTrue(hijo_termino.is_file(), "el fallback debe señalar al hijo por su PID")
        with self.assertRaises(ProcessLookupError, msg="el backend simulado quedó vivo tras el SIGTERM por PID"):
            os.kill(pid, 0)

    @staticmethod
    def _terminar_proceso(proceso):
        if proceso.poll() is None:
            proceso.kill()
        proceso.wait()
        for tubo in (proceso.stdout, proceso.stderr):
            if tubo is not None:
                tubo.close()

    @staticmethod
    def _terminar_pid_de_prueba(ruta_pid):
        try:
            pid = int(ruta_pid.read_text(encoding="ascii"))
            os.kill(pid, signal.SIGTERM)
        except (FileNotFoundError, ProcessLookupError, ValueError):
            return
        limite = time.monotonic() + 30
        while time.monotonic() < limite:
            try:
                os.kill(pid, 0)
            except ProcessLookupError:
                return
            time.sleep(0.02)
        try:
            os.kill(pid, signal.SIGKILL)
        except ProcessLookupError:
            return


class VigilanciaGestoresColgados(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.casa = tempfile.mkdtemp(prefix="home-vigia-colgado-", dir=rutas.PRUEBA)
        cls.addClassCleanup(shutil.rmtree, cls.casa, ignore_errors=True)
        cls.vg = cargar_vigilante(cls.casa)

    def setUp(self):
        self.raiz = tempfile.mkdtemp(prefix="vigia-", dir=self.casa)
        self.addCleanup(shutil.rmtree, self.raiz, ignore_errors=True)
        self.registro = Path(self.raiz) / "instancias.json"
        self.pidfile = Path(self.raiz) / "gestor.pid"
        self.marcas = Path(f"{self.pidfile}.inicio")
        self.puerto = 8765
        self.vg.REGISTRO_INSTANCIAS = str(self.registro)

    def _registrar(self, pid, inicio, puerto=None):
        self.pidfile.write_text(str(pid), encoding="utf-8")
        self.marcas.write_text(json.dumps({"pid": pid, "inicio": inicio}), encoding="utf-8")
        self.registro.write_text(json.dumps({
            "simulado": {"puerto": puerto or self.puerto, "pid": str(self.pidfile), "inicio": str(self.marcas)}
        }), encoding="utf-8")

    def test_pasada_vigila_gestores_antes_de_reparar_catalogo(self):
        from gestor_modelos import avisos as ciclo_avisos, pruebas_pesadas as pp

        eventos = []

        def cargar(ruta, defecto):
            return defecto if ruta == self.vg.ESTADO else {"presente": True}

        def plazo(_funcion, *_args):
            return True, None

        with ExitStack() as pila:
            pila.enter_context(mock.patch.object(self.vg, "cargar_json", side_effect=cargar))
            pila.enter_context(mock.patch.object(self.vg, "guardar_json"))
            pila.enter_context(mock.patch.object(ciclo_avisos, "migrar_heredados"))
            pila.enter_context(mock.patch.object(ciclo_avisos, "reconciliar"))
            pila.enter_context(mock.patch.object(pp, "leer", return_value={}))
            pila.enter_context(mock.patch.object(self.vg.mc, "catalogo", return_value={}))
            pila.enter_context(mock.patch.object(self.vg, "vigilar_gestores",
                                                  side_effect=lambda est: eventos.append(("gestores", est))))
            pila.enter_context(mock.patch.object(agentes_brida, "reintentar",
                                                  side_effect=lambda: eventos.append(("tareas", None))))
            pila.enter_context(mock.patch.object(self.vg, "reparar_no_cargados",
                                                  side_effect=lambda _cat: eventos.append(("catalogo", None))))
            for nombre in (
                "vigilar_servicios", "recortar_registros", "revisar_salud", "vigilar_documentos",
                "extras_v2", "extras_uso", "vigilar_rutas_pass", "vigilar_splash",
                "vigilar_pruebas_pesadas", "vigilar_comparativas", "revisar_avisos", "modelos_perdidos",
            ):
                pila.enter_context(mock.patch.object(self.vg, nombre))
            pila.enter_context(mock.patch.object(self.vg, "con_plazo", side_effect=plazo))
            pila.enter_context(mock.patch.object(self.vg.mc, "estado", return_value={"sueltos": []}))
            self.vg.vigilar()

        self.assertEqual([evento[0] for evento in eventos[:3]], ["gestores", "tareas", "catalogo"])

    def test_un_fallo_al_terminar_los_cambios_de_tareas_no_corta_la_vigilancia(self):
        registros = []
        with mock.patch.object(self.vg, "log", side_effect=registros.append):
            with mock.patch.object(agentes_brida, "reintentar", side_effect=OSError("sin permiso")):
                self.vg.terminar_cambios_de_tareas({})
            with mock.patch.object(agentes_brida, "reintentar", return_value={"tareas": [
                    {"etiqueta": "uno", "resultado": "actualizada"}, {"etiqueta": "dos", "resultado": "aplazada"}]}):
                self.vg.terminar_cambios_de_tareas({})
        self.assertEqual(registros, ["tareas en segundo plano: OSError: sin permiso",
                                     "tareas en segundo plano: uno actualizada"])

    def test_sustituir_el_gestor_antiguo_queda_en_el_historial_y_no_como_aviso(self):
        estado = {}
        with mock.patch.object(self.vg, "log"), mock.patch.object(agentes_brida, "reintentar", return_value={
                "tareas": [], "gestor_antiguo": {"ruta": "/a/mcode-servidor", "copia": "/b/mcode-servidor.1"}}):
            self.vg.terminar_cambios_de_tareas(estado)
        self.assertEqual(estado.get("avisos"), {})
        self.assertIn("/b/mcode-servidor.1", estado["historial_avisos"][0]["texto"])

    def test_no_poder_cambiar_el_gestor_antiguo_avisa_una_vez_y_se_retira_al_lograrlo(self):
        estado, registros = {}, []
        fallo = {"tareas": [], "gestor_antiguo": {"ruta": "/a/mcode-servidor", "fallo": "PermissionError: x"}}
        with mock.patch.object(self.vg, "log", side_effect=registros.append), \
                mock.patch.object(self.vg, "notificar") as notificar:
            for respuesta in (fallo, fallo, fallo):
                with mock.patch.object(agentes_brida, "reintentar", return_value=respuesta):
                    self.vg.terminar_cambios_de_tareas(estado)
            self.assertIn("/a/mcode-servidor", estado["avisos"]["gestor:sin-cambiar"]["texto"])
            self.assertEqual((notificar.call_count, len(registros)), (1, 1))
            with mock.patch.object(agentes_brida, "reintentar", return_value=None):
                self.vg.terminar_cambios_de_tareas(estado)
        self.assertEqual(estado["avisos"], {})

    def test_tres_timeouts_envian_term_y_kill_solo_al_pid_registrado(self):
        codigo = "\n".join((
            "import signal, time",
            "from http.server import BaseHTTPRequestHandler, HTTPServer",
            "signal.signal(signal.SIGTERM, signal.SIG_IGN)",
            "class Handler(BaseHTTPRequestHandler):",
            "    def do_GET(self): time.sleep(60)",
            "    def log_message(self, *_args): return",
            "srv = HTTPServer(('127.0.0.1', 0), Handler)",
            "print('@@listo@@' + str(srv.server_address[1]), flush=True)",
            "srv.serve_forever()",
        ))
        proceso = subprocess.Popen(
            [sys.executable, "-B", "-c", codigo], cwd=LIB,
            env={k: v for k, v in os.environ.items() if k in {
                "PATH", "HOME", "TMPDIR", "BRIDA_TMP", "BRIDA_DATA_ROOT", "GESTOR_PRUEBA",
                "GESTOR_PRUEBA_RAIZ", "GESTOR_LIB", "PYTHONPATH", "PYTHONDONTWRITEBYTECODE",
                "PYTHONHASHSEED", "LANG", "LC_ALL", "USER", "LOGNAME", "SHELL",
            }}, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
        )
        self.addCleanup(ParadaTermConSolicitudColgada._terminar_proceso, proceso)
        self.puerto = int(_esperar_aviso(proceso, "@@listo@@"))
        inicio = self.vg.mc._proc.inicio(proceso.pid)
        self.assertIsNotNone(inicio, "el proceso hijo debe tener una marca de inicio legible")
        self._registrar(proceso.pid, inicio)

        llamadas, registros = [], []
        matar = os.kill

        def matar_pid(pid, senal):
            llamadas.append((pid, senal))
            return matar(pid, senal)

        estado = {}
        with mock.patch.object(self.vg, "PLAZO_GESTOR_S", 0.1), \
             mock.patch.object(self.vg, "PLAZO_TERM_GESTOR_S", 0.25), \
             mock.patch.object(self.vg, "PLAZO_KILL_GESTOR_S", 1.0), \
             mock.patch.object(self.vg, "log", side_effect=registros.append), \
             mock.patch.object(self.vg.os, "kill", side_effect=matar_pid):
            for _ in range(3):
                self.vg.vigilar_gestores(estado)
            self.assertEqual(llamadas, [(proceso.pid, signal.SIGTERM), (proceso.pid, signal.SIGKILL)])
        self.assertEqual(proceso.wait(), -signal.SIGKILL)
        self.assertEqual(estado["gestores"]["simulado"]["fallos"], 0)
        self.assertTrue(any("/v1/models no respondió" in linea for linea in registros), registros)
        self.assertTrue(any("SIGTERM" in linea for linea in registros), registros)
        self.assertTrue(any("SIGKILL" in linea for linea in registros), registros)

    def test_una_respuesta_correcta_reinicia_la_racha_de_fallos(self):
        pid = os.getpid()
        inicio = self.vg.mc._proc.inicio(pid)
        self.assertIsNotNone(inicio)
        self._registrar(pid, inicio)
        estado = {}
        respuestas = [None, {"object": "list", "data": []}, None]
        llamadas = []
        with mock.patch.object(self.vg.mc, "get", side_effect=lambda url, timeout: (
            llamadas.append((url, timeout)), respuestas.pop(0)
        )[1]):
            for _ in range(3):
                self.vg.vigilar_gestores(estado)
        self.assertEqual([tiempo for _, tiempo in llamadas], [self.vg.PLAZO_GESTOR_S] * 3)
        self.assertTrue(all(url.endswith("/v1/models") for url, _ in llamadas))
        self.assertEqual(estado["gestores"]["simulado"]["fallos"], 1)

    def test_pide_no_matar_un_pid_reutilizado(self):
        pid = os.getpid()
        inicio = self.vg.mc._proc.inicio(pid)
        self.assertIsNotNone(inicio)
        self._registrar(pid, inicio + 1)
        self.assertEqual(self.vg._gestores_vivos(), {})

    def test_revalida_la_marca_antes_de_enviar_sigterm(self):
        estado = {"fallos": 3}
        with mock.patch.object(self.vg, "_sigue_mismo_gestor", return_value=False), \
                mock.patch.object(self.vg.os, "kill") as matar:
            self.vg.reiniciar_gestor("simulado", {"pid": 4242, "inicio": 17}, estado)
        matar.assert_not_called()
        self.assertEqual(estado["fallos"], 0)

    def test_revalida_la_marca_antes_de_enviar_sigkill(self):
        estado = {"fallos": 3}
        valores = iter((True, True, False))

        def sigue_mismo(*_args):
            return next(valores, False)

        with mock.patch.object(self.vg, "_sigue_mismo_gestor", side_effect=sigue_mismo), \
                mock.patch.object(self.vg, "PLAZO_TERM_GESTOR_S", 0), \
                mock.patch.object(self.vg.os, "kill") as matar:
            self.vg.reiniciar_gestor("simulado", {"pid": 4242, "inicio": 17}, estado)
        matar.assert_called_once_with(4242, signal.SIGTERM)
        self.assertEqual(estado["fallos"], 0)


if __name__ == "__main__":
    unittest.main()
