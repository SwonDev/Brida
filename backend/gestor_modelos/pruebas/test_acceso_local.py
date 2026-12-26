"""Una web no puede usar los servidores de Brida, y un programa de este Mac sí. Todo con servidores simulados."""
from __future__ import annotations

import asyncio
import http.client
import http.server
import io
import json
import os
import shutil
import socket
import subprocess
import sys
import tempfile
import textwrap
import threading
import time
import types
import unittest
import urllib.request
from email.message import Message
from pathlib import Path
from unittest import mock

from gestor_modelos import (acceso_local, adaptador_omlx, carga, claves_motor, cuerpo_http, cuerpo_peticion, guardia_motor,
                            humo_motores, humo_real, idioma, lanzador_sushi, mejora_prompt, modalidades, puente_openai, rutas,
                            texto_estudio)

AQUI = Path(__file__).resolve().parent
LIB = Path(os.environ.get("GESTOR_LIB") or AQUI.parents[1])


def _cabeceras(pares):
    mensaje = Message()
    for nombre, valor in pares:
        mensaje[nombre] = valor
    return mensaje


def _pedir(puerto, metodo, ruta, cuerpo=None, **cabeceras):
    conexion = http.client.HTTPConnection("127.0.0.1", puerto, timeout=10)
    try:
        conexion.request(metodo, ruta, body=cuerpo, headers={k.replace("_", "-"): v for k, v in cabeceras.items()})
        respuesta = conexion.getresponse()
        return respuesta.status, respuesta.read(), respuesta.getheader("Connection")
    finally:
        conexion.close()


def _pedir_crudo(puerto: int, cabeceras: dict[str, str], cuerpo: bytes = b"", *, cerrar: bool = True,
                 inicio: str = "POST /v1/chat/completions") -> tuple[int, dict[str, str], bytes]:
    """La primera respuesta a una petición escrita a mano, hasta que el servidor cierra la conexión."""
    peticion = (f"{inicio} HTTP/1.1\r\nHost: 127.0.0.1:{puerto}\r\nContent-Type: application/json\r\n"
                + "".join(f"{k}: {v}\r\n" for k, v in cabeceras.items()) + "\r\n").encode() + cuerpo
    with socket.create_connection(("127.0.0.1", puerto), timeout=5) as conexion:
        conexion.sendall(peticion)
        if cerrar:
            conexion.shutdown(socket.SHUT_WR)
        datos = bytearray()
        while trozo := conexion.recv(65536):
            datos.extend(trozo)
    cabecera, _, respuesta = bytes(datos).partition(b"\r\n\r\n")
    estado, *lineas = cabecera.decode("latin-1").split("\r\n")
    recibidas = {n.strip().lower(): v.strip() for n, _, v in (linea.partition(":") for linea in lineas)}
    return int(estado.split()[1]), recibidas, respuesta[:int(recibidas.get("content-length") or len(respuesta))]


CODIGOS = {"cuerpo_incompleto": 400, "cuerpo_largo": 400, "cuerpo_grande": 413, "cuerpo_transferencia": 501}
# Los mismos casos que `cuerpo_http.rs`.
CUERPOS = json.loads((AQUI / "datos_cuerpo_http.json").read_text(encoding="utf-8"))


def _rechazados():
    """Los cuerpos que no se admiten con el tope de verdad: nombre, cabeceras, cuerpo, si el cliente se va y el motivo."""
    for caso in CUERPOS:
        if "rechazo" in caso and "tope" not in caso and (caso.get("largo") or "").isascii():
            cabeceras = {n: caso[c] for n, c in (("Content-Length", "largo"), ("Transfer-Encoding", "transferencia")) if c in caso}
            yield caso["nombre"], cabeceras, caso["envia"].encode(), "cortado" in caso or not caso["envia"], caso["rechazo"]


def _rechazo(respuesta):
    codigo, cabeceras, cuerpo = respuesta
    return codigo, cabeceras.get("connection"), json.loads(cuerpo)["error"]["message"]


def _esperado(clave):
    return CODIGOS[clave], "close", idioma.texto(clave)


class Motor(http.server.BaseHTTPRequestHandler):
    """Un motor simulado que devuelve lo que le ha llegado."""
    protocol_version = "HTTP/1.1"
    recibido: list = []

    def log_message(self, *_a):
        pass

    def _responder(self):
        cuerpo = self.rfile.read(int(self.headers.get("Content-Length") or 0))
        type(self).recibido.append((self.path, dict(self.headers), cuerpo))
        self.send_response(200)
        self.send_header("Content-Length", "2")
        self.end_headers()
        self.wfile.write(b"{}")

    do_GET = do_POST = _responder


class Regla(unittest.TestCase):
    def test_decide_por_las_cabeceras(self):
        for caso in json.loads((AQUI / "datos_acceso_local.json").read_text(encoding="utf-8")):
            with self.subTest(caso=caso):
                red = caso.get("red")
                en_la_red = red and acceso_local.EnLaRed(red["cliente"], frozenset(red["nombres"]))
                rechazo = acceso_local.revisar(caso["metodo"], caso["ruta"], _cabeceras(caso["cabeceras"]), en_la_red)
                esperado = caso["rechazo"]
                self.assertEqual(rechazo.codigo if rechazo else None,
                                 {None: None, "acceso_tipo": 415}.get(esperado, 403))
                if rechazo:
                    self.assertEqual(rechazo.mensaje, idioma.texto(esperado))
                    self.assertNotIn("\n", rechazo.mensaje)


class CuerpoHTTP(unittest.TestCase):
    def test_el_descarte_no_se_fia_de_la_primera_de_dos_cabeceras(self):
        for nombre, valores in (("Content-Length", ("0", "4")), ("Transfer-Encoding", ("", "chunked"))):
            with self.subTest(cabecera=nombre):
                servidor, cliente = socket.socketpair()
                with servidor, cliente, servidor.makefile("rb") as entrada:
                    cliente.sendall(b"abcd")
                    acceso_local.descartar_cuerpo(mock.Mock(connection=servidor, rfile=entrada,
                                                            headers=_cabeceras([(nombre, v) for v in valores])))
                    cliente.close()
                    self.assertEqual(servidor.recv(8), b"")

    def test_lee_y_rechaza_cada_cuerpo(self):
        for caso in CUERPOS:
            cabeceras = _cabeceras([(n, caso[c]) for n, c in (("Content-Length", "largo"), ("Transfer-Encoding", "transferencia"))
                                    if c in caso])
            entrada = io.BufferedReader(io.BytesIO(caso["envia"].encode() + (b"" if caso.get("cortado") else b"GET /")))
            with self.subTest(caso=caso["nombre"]), \
                    mock.patch.object(cuerpo_http, "MAX_CUERPO_BYTES", caso.get("tope", cuerpo_http.MAX_CUERPO_BYTES)):
                try:
                    leido = cuerpo_http._leer(cabeceras, entrada)
                except cuerpo_http._Rechazado as rechazo:
                    self.assertEqual((rechazo.codigo, rechazo.clave), (CODIGOS.get(caso.get("rechazo")), caso.get("rechazo")))
                else:
                    self.assertEqual(leido, caso.get("cuerpo", "se esperaba un rechazo").encode())
                    self.assertEqual(entrada.read(), b"GET /", "la petición siguiente queda intacta")


class Puente(unittest.TestCase):
    """El puente de un motor, delante de uno simulado."""

    def setUp(self):
        Motor.recibido = []
        self.motor = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Motor)
        self.puente = puente_openai.servidor(0, self.motor.server_address[1], "m", lambda: "interno", "/health", "prueba")
        for servidor in (self.motor, self.puente):
            threading.Thread(target=servidor.serve_forever, daemon=True).start()
            self.addCleanup(servidor.server_close)
            self.addCleanup(servidor.shutdown)
        self.puerto = self.puente.server_address[1]

    def test_una_web_no_llega_al_motor(self):
        cuerpo = json.dumps({"model": "m"}).encode()
        for metodo, cabeceras in (("POST", {"Content_Type": "text/plain"}),
                                  ("POST", {"Content_Type": "application/json", "Origin": "https://web.example"}),
                                  ("DELETE", {"Origin": "null"}), ("GET", {"Host": "web.example"})):
            with self.subTest(metodo=metodo, cabeceras=cabeceras):
                codigo, respuesta, conexion = _pedir(self.puerto, metodo, "/v1/chat/completions", cuerpo, **cabeceras)
                self.assertIn(codigo, (403, 415))
                self.assertEqual(conexion, "close")
                self.assertTrue(json.loads(respuesta)["error"]["message"])
        self.assertEqual(Motor.recibido, [])

    def test_un_programa_si(self):
        codigo, _, _ = _pedir(self.puerto, "POST", "/v1/chat/completions", b'{"model": "m"}', Content_Type="application/json",
                              Origin="app://-")
        self.assertEqual(codigo, 200)
        self.assertEqual(json.loads(Motor.recibido[0][2]), {"model": "interno"})

    def test_un_cuerpo_chunked_llega_al_motor_y_no_desincroniza_la_conexion(self):
        cuerpo = json.dumps({"model": "m"}).encode()
        conexion = http.client.HTTPConnection("127.0.0.1", self.puerto, timeout=10)
        try:
            conexion.request("POST", "/v1/chat/completions", body=[cuerpo[:7], cuerpo[7:]],
                             headers={"Content-Type": "application/json"}, encode_chunked=True)
            primera = conexion.getresponse()
            primera.read()
            self.assertEqual(primera.status, 200)
            conexion.request("POST", "/v1/chat/completions", body=cuerpo,
                             headers={"Content-Type": "application/json"})
            segunda = conexion.getresponse()
            segunda.read()
            self.assertEqual(segunda.status, 200)
        finally:
            conexion.close()
        self.assertEqual([json.loads(c) for _, _, c in Motor.recibido],
                         [{"model": "interno"}, {"model": "interno"}])

    def test_un_get_con_cuerpo_no_lo_deja_en_la_conexion(self):
        conexion = http.client.HTTPConnection("127.0.0.1", self.puerto, timeout=5)
        self.addCleanup(conexion.close)
        conexion.connect()
        misma = conexion.sock
        for ruta in ("/health", "/v1/models", "/health"):
            conexion.request("GET", ruta, b"{}")
            respuesta = conexion.getresponse()
            respuesta.read()
            self.assertEqual((ruta, respuesta.status), (ruta, 200))
            self.assertIs(conexion.sock, misma)

    def test_un_cuerpo_que_supera_el_tope_se_rechaza_con_413(self):
        with mock.patch.object(cuerpo_http, "MAX_CUERPO_BYTES", 32):
            casos = {
                "content-length": ({"Content-Length": "33"}, b"x" * 33),
                "trozo": ({"Transfer-Encoding": "chunked"}, b"22\r\n" + b"x" * 34 + b"\r\n0\r\n\r\n"),
                "trozo que solo se anuncia": ({"Transfer-Encoding": "chunked"}, b"7fffffffffffff00\r\nabc"),
                "trailer": ({"Transfer-Encoding": "chunked"},
                            b"1\r\na\r\n0\r\nX-A: 123456789012345678901234567890\r\n\r\n"),
            }
            for nombre, (cabeceras, cuerpo) in casos.items():
                with self.subTest(caso=nombre):
                    estado, recibidas, respuesta = _pedir_crudo(self.puerto, cabeceras, cuerpo, cerrar=False)
                    self.assertEqual(estado, 413, respuesta)
                    self.assertEqual(recibidas.get("connection"), "close")
                    self.assertEqual(json.loads(respuesta)["error"]["message"],
                                     idioma.texto("cuerpo_grande"))
        self.assertEqual(Motor.recibido, [])

    def test_los_cuerpos_mal_formados_se_rechazan_sin_llegar_al_motor(self):
        for nombre, cabeceras, cuerpo, cerrar, clave in _rechazados():
            with self.subTest(caso=nombre):
                self.assertEqual(_rechazo(_pedir_crudo(self.puerto, cabeceras, cuerpo, cerrar=cerrar)), _esperado(clave))
        self.assertEqual(Motor.recibido, [])

    def test_un_cuerpo_con_content_length_corto_no_llega_al_motor(self):
        estado, recibidas, respuesta = _pedir_crudo(self.puerto, {"Content-Length": "13"}, b'{"mo')
        self.assertEqual(estado, 400, respuesta)
        self.assertEqual(recibidas.get("connection"), "close")
        self.assertEqual(json.loads(respuesta)["error"]["message"],
                         idioma.texto("cuerpo_incompleto"))
        self.assertEqual(Motor.recibido, [])

    def test_una_conexion_a_medias_tiene_plazo_y_libera_el_hilo(self):
        with mock.patch.object(cuerpo_http, "PLAZO_CUERPO_S", 0.2):
            inicio = time.monotonic()
            estado, recibidas, respuesta = _pedir_crudo(self.puerto, {"Content-Length": "13"}, b'{"mo', cerrar=False)
            self.assertLess(time.monotonic() - inicio, 3)
            self.assertEqual(estado, 400, respuesta)
            self.assertEqual(recibidas.get("connection"), "close")
            self.assertEqual(json.loads(respuesta)["error"]["message"],
                             idioma.texto("cuerpo_incompleto"))
        self.assertEqual(Motor.recibido, [])

    def test_el_tamano_del_trozo_solo_admite_hexadecimales(self):
        casos = {
            "0x1": b"0x1\r\nx\r\n0\r\n\r\n",
            "+1": b"+1\r\nx\r\n0\r\n\r\n",
            "1_0": b"1_0\r\n0123456789abcdef\r\n0\r\n\r\n",
        }
        for nombre, cuerpo in casos.items():
            with self.subTest(caso=nombre):
                estado, recibidas, respuesta = _pedir_crudo(self.puerto, {"Transfer-Encoding": "chunked"}, cuerpo, cerrar=False)
                self.assertEqual(estado, 400, respuesta)
                self.assertEqual(recibidas.get("connection"), "close")
                self.assertEqual(json.loads(respuesta)["error"]["message"],
                                 idioma.texto("cuerpo_incompleto"))
        self.assertEqual(Motor.recibido, [])

    def test_un_cierre_justo_en_el_ultimo_salto_no_se_da_por_bueno(self):
        estado, recibidas, respuesta = _pedir_crudo(self.puerto, {"Transfer-Encoding": "chunked"}, b"2\r\n{}\r\n0\r\n")
        self.assertEqual(estado, 400, respuesta)
        self.assertEqual(recibidas.get("connection"), "close")
        self.assertEqual(json.loads(respuesta)["error"]["message"],
                         idioma.texto("cuerpo_incompleto"))
        self.assertEqual(Motor.recibido, [])

    def test_un_cuerpo_rechazado_que_no_cabe_en_el_bufer_no_borra_la_respuesta(self):
        cuerpo = b"x" * 600_000
        for nombre, cabeceras in (("content-length", {"Content-Length": str(len(cuerpo))}),
                                  ("gzip", {"Transfer-Encoding": "gzip"})):
            with self.subTest(caso=nombre), mock.patch.object(cuerpo_http, "MAX_CUERPO_BYTES", 32):
                estado, _, respuesta = _pedir_crudo(self.puerto, cabeceras, cuerpo, cerrar=False)
                self.assertIn(estado, (413, 501))
                self.assertTrue(json.loads(respuesta)["error"]["message"])
        self.assertEqual(Motor.recibido, [])

    def test_quien_envia_el_cuerpo_despacio_ve_por_que_se_le_rechaza(self):
        with socket.create_connection(("127.0.0.1", self.puerto), timeout=5) as conexion:
            conexion.sendall(f"POST /v1/chat/completions HTTP/1.1\r\nHost: 127.0.0.1:{self.puerto}\r\n"
                             "Origin: https://web.example\r\nContent-Length: 4\r\n\r\n".encode())
            for parte in (b"ab", b"cd"):
                time.sleep(0.3)
                conexion.sendall(parte)
            time.sleep(0.1)
            self.assertIn(b" 403 ", conexion.recv(65536).split(b"\r\n", 1)[0])

    def test_enviar_de_byte_en_byte_no_alarga_el_descarte(self):
        with mock.patch.object(acceso_local, "PLAZO_DESCARTE_S", 0.4), \
                socket.create_connection(("127.0.0.1", self.puerto), timeout=0.1) as conexion:
            conexion.sendall(f"POST /v1/chat/completions HTTP/1.1\r\nHost: 127.0.0.1:{self.puerto}\r\n"
                             "Origin: https://web.example\r\nContent-Length: 1000\r\n\r\n".encode())
            respuesta, fin = b"", time.monotonic() + 3
            while not respuesta and time.monotonic() < fin:
                conexion.sendall(b"x")
                try:
                    respuesta = conexion.recv(65536)
                except TimeoutError:
                    pass
            self.assertIn(b" 403 ", respuesta.split(b"\r\n", 1)[0])

    def test_el_plazo_del_cuerpo_no_alcanza_a_lo_que_viene_despues(self):
        with mock.patch.object(cuerpo_http, "PLAZO_CUERPO_S", 0.2):
            conexion = http.client.HTTPConnection("127.0.0.1", self.puerto, timeout=5)
            self.addCleanup(conexion.close)
            conexion.connect()
            misma = conexion.sock
            for _ in range(2):
                conexion.request("POST", "/v1/chat/completions", body=b"{}", headers={"Content-Type": "application/json"})
                respuesta = conexion.getresponse()
                respuesta.read()
                self.assertEqual(respuesta.status, 200)
                time.sleep(0.5)
            self.assertIs(conexion.sock, misma)


class Cuerpo(unittest.TestCase):
    def test_solo_pasan_los_campos_de_la_lista(self):
        peticion = {"model": "m", "messages": [], "draft_model": "otro/modelo", "adapters": "/x", "adapter_path": "/x",
                    "chat_template": "{{ x }}", "output_path": "/x", "temperature": 0.2, "chat_template_kwargs": {}}
        self.assertEqual(cuerpo_peticion.quitar_ajenos(peticion),
                         ["draft_model", "adapters", "adapter_path", "chat_template", "output_path"])
        self.assertEqual(list(peticion), ["model", "messages", "temperature", "chat_template_kwargs"])

    def test_sin_nada_que_quitar_los_bytes_son_los_mismos(self):
        crudo = b'{ "model" : "m",\n "prompt":"\\u00f1" }'
        self.assertEqual(cuerpo_peticion.revisar_json(crudo), (crudo, [], None))
        self.assertEqual(cuerpo_peticion.revisar_json(b'{"model":"m","draft_model":"x"}'), (b'{"model":"m"}', ["draft_model"], None))

    def test_los_medios_solo_valen_dentro_de_la_peticion(self):
        casos = json.loads((AQUI / "datos_medios_peticion.json").read_text(encoding="utf-8"))
        for peticion in casos["admitidas"]:
            with self.subTest(peticion=peticion):
                self.assertIsNone(cuerpo_peticion.motivo_medios(peticion))
        for peticion in casos["rechazadas"]:
            with self.subTest(peticion=peticion):
                self.assertIn("data:image/png;base64", cuerpo_peticion.motivo_medios(peticion))

    def test_un_formulario_con_otro_campo_no_pasa(self):
        def formulario(*campos):
            partes = b"".join(b'--x\r\nContent-Disposition: form-data; name="' + c.encode() + b'"\r\n\r\nv\r\n' for c in campos)
            return [n for n, _ in modalidades.campos_de_formulario("multipart/form-data; boundary=x", partes + b"--x--\r\n")]
        self.assertIsNone(cuerpo_peticion.motivo_formulario(formulario("file", "model", "timestamp_granularities[]")))
        self.assertIn("diarization_model", cuerpo_peticion.motivo_formulario(formulario("file", "model", "diarization_model")))

    def test_un_formulario_que_se_puede_leer_de_dos_formas_no_pasa(self):
        parte = b'--x\r\nContent-Disposition: form-data; name="file"\r\n\r\nv\r\n'
        fin = b"--x--\r\n"
        for caso, cuerpo in {
            "sin partes": b"hola",
            "sin cierre": parte,
            "algo antes": b"hola\r\n" + parte + fin,
            "algo después": parte + fin + parte,
            "saltos sueltos": (parte + fin).replace(b"\r\n", b"\n"),
            "separador a media línea": parte.replace(b"v\r\n", b"v --x\r\n") + fin,
            "campo sin nombre": parte + b"--x\r\nContent-Disposition: form-data\r\n\r\nv\r\n" + fin,
            "sin cabecera": parte + b"--x\r\n\r\nv\r\n" + fin,
            "dos nombres": parte.replace(b'"file"', b'"file"; name="diarization_model"') + fin,
            "dos cabeceras": parte.replace(b"\r\n\r\n", b'\r\nContent-Disposition: form-data; name="otro"\r\n\r\n') + fin,
            "parte anidada": parte + b'--x\r\nContent-Disposition: form-data; name="diarization_model"\r\n'
                             b"Content-Type: multipart/mixed; boundary=y\r\n\r\n--y\r\n\r\nv\r\n--y--\r\n" + fin,
            "mensaje anidado": parte + b'--x\r\nContent-Disposition: form-data; name="diarization_model"\r\n'
                               b"Content-Type: message/rfc822\r\n\r\nA: b\r\n\r\nv\r\n" + fin,
        }.items():
            with self.subTest(caso):
                self.assertIsNone(modalidades.campos_de_formulario("multipart/form-data; boundary=x", cuerpo))
        for tipo in ("multipart/form-data", "multipart/form-data; boundary=x; boundary=y"):
            self.assertIsNone(modalidades.campos_de_formulario(tipo, parte + fin), tipo)
        # La biblioteca de OpenAI para Node deja una línea en blanco tras el cierre.
        for cuerpo in (parte + fin, parte + fin + b"\r\n", parte + b"--x--", b"".join((parte, parte, fin))):
            self.assertTrue(modalidades.campos_de_formulario("multipart/form-data; boundary=x", cuerpo))
        for nombre in ("nota de voz ñ.wav", "a; b (1).m4a"):
            grabacion = parte.replace(b'"file"', f'"file"; filename="{nombre}"'.encode()) + fin
            self.assertEqual(modalidades.campos_de_formulario("multipart/form-data; boundary=x", grabacion), [("file", b"v")])
        self.assertIn("formulario", cuerpo_peticion.motivo_formulario(None))


MOTOR_HTTP = """
import http.server, os, sys
import vecino
class Motor(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200); self.end_headers()
        self.wfile.write(repr([sys.argv[1:], __name__, "BRIDA_CLAVE_MOTOR" in os.environ]).encode())
    do_POST = do_GET
    def log_message(self, *_a): pass
http.server.HTTPServer(("127.0.0.1", int(sys.argv[2])), Motor).serve_forever()
"""
# Lo que `guardia_motor` toca de uvicorn: quien lo usa le da una aplicación, y él la sirve después de `Config.load`.
UVICORN = """
class Config:
    def __init__(self, app, workers=1, reload=False): self.app, self.workers, self.reload = app, workers, reload
    def load(self): self.loaded_app = self.app
"""


class GuardiaMotor(unittest.TestCase):
    """Un servidor que no pide clave, arrancado como los arranca Brida, no atiende a quien no la trae."""

    def setUp(self):
        carpeta = tempfile.TemporaryDirectory()
        self.addCleanup(carpeta.cleanup)
        self.motor = Path(carpeta.name)
        (self.motor / "vecino.py").touch()
        (self.motor / "servidor.py").write_text(MOTOR_HTTP)
        with socket.socket() as s:
            s.bind(("127.0.0.1", 0))
            self.puerto = s.getsockname()[1]
        self.addCleanup(claves_motor.borrar_token, self.puerto)

    def _arrancar(self, *orden):
        env = {"PYTHONPATH": str(self.motor)} if "-m" in orden else {}
        orden = claves_motor.proteger([sys.executable, *orden, "--port", str(self.puerto)], "mlx", env)
        proceso = subprocess.Popen(orden, env=env)
        self.addCleanup(proceso.wait)
        self.addCleanup(proceso.kill)
        limite = time.monotonic() + 20
        while not claves_motor._escucha(self.puerto):
            self.assertIsNone(proceso.poll())
            self.assertLess(time.monotonic(), limite)
            time.sleep(0.05)

    def _solo_con_clave(self, *orden):
        self._arrancar(*orden)
        for metodo, cabeceras in (("GET", {}), ("GET", {"Authorization": "Bearer otra"}),
                                  ("POST", {"Origin": "https://ajena.example", "Content_Type": "text/plain"})):
            self.assertEqual(_pedir(self.puerto, metodo, "/", **cabeceras)[0], 401)
        clave = claves_motor.leer_token(self.puerto)
        estado, cuerpo, _ = _pedir(self.puerto, "GET", "/", Authorization=f"Bearer {clave}")
        self.assertEqual((estado, cuerpo.decode()), (200, repr([["--port", str(self.puerto)], "__main__", False])))

    def test_un_modulo_no_atiende_sin_la_clave(self):
        self._solo_con_clave("-P", "-m", "servidor")

    def test_un_guion_no_atiende_sin_la_clave(self):
        self._solo_con_clave(str(self.motor / "servidor.py"))

    def test_sin_clave_no_arranca(self):
        hecho = subprocess.run([sys.executable, claves_motor._GUARDIA, str(self.motor / "servidor.py")], env={},
                               capture_output=True, timeout=20)
        self.assertEqual((hecho.returncode, b"KeyError: 'BRIDA_CLAVE_MOTOR'" in hecho.stderr), (1, True))

    def test_en_uvicorn_tampoco_abre_un_websocket(self):
        """Los WebSocket no pasan por la regla de los orígenes: sin la clave, cualquier web abriría uno."""
        uvicorn, atendidas = types.ModuleType("uvicorn"), []
        exec(UVICORN, uvicorn.__dict__)

        async def motor(scope, _receive, _send):
            atendidas.append(scope["type"])

        with mock.patch.dict(sys.modules, uvicorn=uvicorn):
            guardia_motor.guardar_uvicorn("clave")
            config = uvicorn.Config(motor, workers=2, reload=True)
            config.load()
        self.assertEqual((config.workers, config.reload), (1, False))   # otro proceso serviría sin la guardia

        def pedir(tipo, *autorizaciones):
            enviado = []

            async def send(mensaje):
                enviado.append(mensaje)

            cabeceras = [(b"origin", b"https://ajena.example"), *((b"authorization", a) for a in autorizaciones)]
            asyncio.run(config.loaded_app({"type": tipo, "headers": cabeceras}, None, send))
            return [(m["type"], m.get("status")) for m in enviado]

        rechazo = [("http.response.start", 401), ("http.response.body", None)]
        self.assertEqual(pedir("http"), rechazo)
        self.assertEqual(pedir("http", b"Bearer otra"), rechazo)
        self.assertEqual(pedir("http", b"Bearer otra", b"Bearer clave"), rechazo)
        self.assertEqual(pedir("websocket"), [("websocket.close", None)])
        self.assertEqual(atendidas, [])
        for tipo in ("http", "websocket"):
            self.assertEqual(pedir(tipo, b"Bearer clave"), [])
        asyncio.run(config.loaded_app({"type": "lifespan"}, None, None))
        self.assertEqual(atendidas, ["http", "websocket", "lifespan"])


class Claves(unittest.TestCase):
    """La clave con la que arranca cada motor, sin arrancar ninguno."""

    def setUp(self):
        with socket.socket() as s:
            s.bind(("127.0.0.1", 0))
            self.puerto = s.getsockname()[1]
        self.addCleanup(claves_motor.borrar_token, self.puerto)

    def _proteger(self, motor, *args):
        env = {}
        return claves_motor.proteger(["motor", "--port", str(self.puerto), *args], motor, env), env

    def test_cada_motor_recibe_una_clave_nueva_que_no_sale_en_la_orden(self):
        for motor, variable in claves_motor.VARIABLES.items():
            with self.subTest(motor=motor):
                claves = set()
                for _ in range(2):
                    args, env = self._proteger(motor)
                    self.assertGreaterEqual(len(env[variable]), 40)
                    self.assertNotIn(env[variable], " ".join(args))
                    self.assertEqual(claves_motor.leer_token(self.puerto), env[variable])
                    claves.add(env[variable])
                self.assertEqual(len(claves), 2)
        self.assertEqual(os.stat(claves_motor.archivo_token(self.puerto)).st_mode & 0o777, 0o600)

    def test_un_llama_server_arranca_cerrado_se_llame_como_se_llame(self):
        """El gestor arranca como llama.cpp todo nombre que no conoce, así que ese nombre no puede dejarlo sin clave."""
        for motor in ("llamacpp-prism", "atomic", "un-nombre-nuevo", None):
            with self.subTest(motor=motor):
                _, env = self._proteger(motor)
                self.assertEqual(env, {"LLAMA_ARG_CORS_ORIGINS": "localhost",
                                       "LLAMA_API_KEY": claves_motor.leer_token(self.puerto)})
                self.assertGreaterEqual(len(env["LLAMA_API_KEY"]), 40)

    def test_un_adaptador_que_pone_su_clave_no_recibe_otra(self):
        orden = ["python3", "/x/adaptador_generico.py", "--puerto", str(self.puerto)]
        env = {}
        self.assertEqual(claves_motor.proteger(orden, "un-nombre-nuevo", env), orden)
        self.assertEqual((env, claves_motor.leer_token(self.puerto)), ({}, None))

    def test_el_que_no_la_pide_arranca_detras_de_la_guardia(self):
        guardia = str(LIB / "gestor_modelos" / "guardia_motor.py")
        ordenes = {
            "mlx-audio": (["/py", "-P", "-m", "mlx_audio.server"], ["/py", "-P", guardia, "mlx_audio.server"]),
            "mlx": (["/py", "/x/envoltorio.py"], ["/py", guardia, "/x/envoltorio.py"]),
            "acestep": (["/py", "/x/api_server.py"], ["/py", guardia, "/x/api_server.py"]),
        }
        self.assertEqual(set(ordenes), claves_motor.GUARDADOS)
        for motor, (orden, protegida) in ordenes.items():
            with self.subTest(motor=motor):
                env, puerto = {}, ["--port", str(self.puerto)]
                self.assertEqual(claves_motor.proteger([*orden, *puerto], motor, env), [*protegida, *puerto])
                self.assertEqual(env[claves_motor.VARIABLE], claves_motor.leer_token(self.puerto))

    def test_las_pruebas_de_humo_tambien_arrancan_el_motor_con_clave(self):
        class Arrancado(Exception):
            pass

        def arranca(_orden, env, **_k):
            arrancados.append((env.get(variable), claves_motor.leer_token(self.puerto)))
            raise Arrancado

        base = tempfile.mkdtemp(dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(shutil.rmtree, base)
        orden = ["/x/motor", "--port", str(self.puerto)]
        responde = subprocess.CompletedProcess([], 0, "1.0 --no-update-check --ssd-budget-gb --model-dir --log-file", "")
        humos = {
            "RAPID_MLX_API_KEY": lambda: humo_motores._turno_de_chat("rapid-mlx", "Rapid-MLX", orden, {}, base, self.puerto, "m", "p"),
            "OMLX_API_KEY": lambda: humo_motores._omlx("/x/omlx", "/x/1.0"),
            claves_motor.VARIABLE: lambda: humo_motores._sushi("/x/sushi", "/x/1.0"),
            "LLAMA_API_KEY": lambda: humo_real._lanzar_por_defecto("llamacpp", "texto", None, base, 0, "/x/llama-server"),
        }
        with mock.patch.object(humo_motores, "_puerto", return_value=self.puerto), \
             mock.patch.object(humo_real, "_puerto_libre", return_value=self.puerto), \
             mock.patch.object(humo_real, "_orden_produccion", return_value=orden), \
             mock.patch.object(humo_real, "_ruta_modelo", return_value="/m"), \
             mock.patch.object(humo_real, "_popen", lambda orden, env, _cwd: arranca(orden, env)), \
             mock.patch.object(rutas, "exigir_nvme"), mock.patch.object(rutas, "OMLX_SMOKE", base), \
             mock.patch.object(adaptador_omlx, "entorno_omlx", return_value={}), \
             mock.patch.object(lanzador_sushi, "entorno_servidor", return_value={}), \
             mock.patch.object(humo_motores.subprocess, "run", return_value=responde), \
             mock.patch.object(humo_motores.subprocess, "Popen", arranca):
            for variable, humo in humos.items():
                with self.subTest(variable):
                    arrancados = []
                    self.assertRaises(Arrancado, humo)
                    self.assertIsNotNone(arrancados[0][0])
                    self.assertEqual(*arrancados[0])

    def test_un_motor_que_ya_contesta_conserva_su_clave(self):
        claves_motor.guardar_token(self.puerto, "la-del-que-contesta")
        with socket.socket() as s:
            s.bind(("127.0.0.1", self.puerto))
            s.listen(1)
            args, env = self._proteger("llamacpp")
        self.assertEqual((args[-1], env), (str(self.puerto), {}))
        self.assertEqual(claves_motor.leer_token(self.puerto), "la-del-que-contesta")

    def test_la_clave_viaja_en_las_peticiones_de_brida_a_ese_puerto(self):
        Motor.recibido = []
        motor = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Motor)
        threading.Thread(target=motor.serve_forever, daemon=True).start()
        self.addCleanup(motor.server_close)
        self.addCleanup(motor.shutdown)
        puerto = motor.server_address[1]
        self.addCleanup(claves_motor.borrar_token, puerto)
        claves_motor.guardar_token(puerto, "clave")
        urllib.request.urlopen(f"http://127.0.0.1:{puerto}/slots", timeout=5).close()
        claves_motor.borrar_token(puerto)
        urllib.request.urlopen(f"http://127.0.0.1:{puerto}/slots", timeout=5).close()
        self.assertEqual([c.get("Authorization") for _, c, _ in Motor.recibido], ["Bearer clave", None])

    def test_el_estudio_y_la_mejora_de_prompts_hablan_con_un_motor_que_exige_la_clave(self):
        """MTPLX dice cómo está sin la clave, pero sin ella no responde."""
        class Exigente(http.server.BaseHTTPRequestHandler):
            def log_message(self, *_a):
                pass

            def do_POST(self):
                self.rfile.read(int(self.headers.get("Content-Length") or 0))
                vale = self.headers.get("Authorization") == "Bearer clave"
                cuerpo = json.dumps({"choices": [{"message": {"content": "hola"}}]} if vale else {"error": "clave"}).encode()
                self.send_response(200 if vale else 401)
                self.send_header("Content-Length", str(len(cuerpo)))
                self.end_headers()
                self.wfile.write(cuerpo)

        motor = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Exigente)
        threading.Thread(target=motor.serve_forever, daemon=True).start()
        self.addCleanup(motor.server_close)
        self.addCleanup(motor.shutdown)
        puerto = motor.server_address[1]
        self.addCleanup(claves_motor.borrar_token, puerto)
        claves_motor.guardar_token(puerto, "clave")
        r = texto_estudio._post_por_omision(f"http://127.0.0.1:{puerto}/v1/chat/completions", {"model": "m"}, 5)
        self.assertEqual(r["choices"][0]["message"]["content"], "hola")
        self.assertEqual(mejora_prompt.MotorServicio("m", puerto).chat([], max_tokens=8, temperatura=0), "hola")
        self.assertTrue(carga._responder("m", puerto)["responde"])   # el encendido desde el Estudio

    def test_lo_local_nunca_sale_por_el_proxy_del_entorno(self):
        """urllib lee el proxy al crear cada conexión, así que se comprueba en un proceso que arranca con él."""
        class Proxy(Motor):
            recibido: list = []

        class Local(Motor):
            recibido: list = []

        puertos = []
        for clase in (Local, Proxy):
            servidor = http.server.ThreadingHTTPServer(("127.0.0.1", 0), clase)
            threading.Thread(target=servidor.serve_forever, daemon=True).start()
            self.addCleanup(servidor.server_close)
            self.addCleanup(servidor.shutdown)
            puertos.append(servidor.server_address[1])
        puerto, proxy = puertos
        self.addCleanup(claves_motor.borrar_token, puerto)
        claves_motor.guardar_token(puerto, "clave")
        guion = textwrap.dedent('''
            import sys, urllib.request
            sys.path.insert(0, sys.argv[1])
            from gestor_modelos import carga, claves_motor
            puerto = sys.argv[2]
            assert carga._get(puerto, "/health") == {}
            claves_motor.abrir(f"http://127.0.0.1:{puerto}/abrir", 5).close()
            urllib.request.urlopen(f"http://localhost:{puerto}/localhost", timeout=5).close()
            urllib.request.urlopen("http://fuera.invalid/fuera", timeout=5).close()
        ''')
        entorno = {k: v for k, v in os.environ.items() if not k.lower().endswith("_proxy")}
        r = subprocess.run([rutas.PYTHON_CONTROL, "-c", guion, str(LIB), str(puerto)], capture_output=True, text=True, timeout=60,
                           env={**entorno, "http_proxy": f"http://127.0.0.1:{proxy}"})
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual([(ruta, c.get("Authorization")) for ruta, c, _ in Local.recibido],
                         [("/health", "Bearer clave"), ("/abrir", "Bearer clave"), ("/localhost", None)])
        self.assertEqual([ruta for ruta, _, _ in Proxy.recibido], ["http://fuera.invalid/fuera"])   # internet sí lo usa


class Gestor(unittest.TestCase):
    """El gestor de verdad en un proceso aparte, con un motor simulado en lugar del que cargaría."""

    GUION = textwrap.dedent('''
        import http.server, json, os, runpy, sys, threading
        lib, sitio, pruebas = sys.argv[1:4]
        os.environ.update(HOME=sitio, GESTOR_LIB=lib)
        sys.path[:0] = [lib, pruebas]
        sys.argv = [lib + "/bin/mcode-servidor"]
        from test_acceso_local import Motor
        from gestor_modelos.pruebas import entorno
        motor = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Motor)
        threading.Thread(target=motor.serve_forever, daemon=True).start()
        m = runpy.run_path(sys.argv[0], run_name="mcode_servidor_prueba")
        class Falso(m["Gestor"]):
            def __init__(self):
                super().__init__()
                self.catalogo = {"m": {"motor": "llamacpp"}, "x": {"motor": "mlx"},
                                 "ded": {"motor": "mlx-vlm", "ruta": sitio + "/con-codigo", "espera_s": 1}}
            def refrescar_catalogo(self): pass
            def asegurar_backend(self, ident, solo_respaldo=False, turno=None):
                if ident == "ded":
                    return self._asegurar_dedicado(ident, self.catalogo[ident], 1, turno)
                self.puerto_activo = motor.server_address[1]
                self.backend_modelo = "m"
                return True, ""
            def parar_backend(self, *_a, **_k): return True
        def nada(*_a, **_k): return None
        dobles = {"gestor": Falso(), "puerto_de_modelo": lambda _i: motor.server_address[1], "registrar_uso": nada,
                  "volcar_peticion": nada, "registrar_peticion": nada, "_anotar_huella": nada, "_anotar_huella_puerto": nada}
        for nombre, doble in dobles.items():
            entorno.sustituir_en_modulos(m, nombre, doble)
        srv = m["ServidorGestor"](("127.0.0.1", 0), m["Handler"])
        threading.Thread(target=srv.serve_forever, daemon=True).start()
        print(json.dumps(srv.server_address[1]), flush=True)
        for _linea in sys.stdin:
            print(json.dumps([[r, h, c.decode("latin-1")] for r, h, c in Motor.recibido]), flush=True)
            Motor.recibido.clear()
    ''')

    @classmethod
    def setUpClass(cls):
        import tempfile

        cls.sitio = tempfile.TemporaryDirectory(dir=os.environ.get("BRIDA_TMP") or None)
        cls.addClassCleanup(cls.sitio.cleanup)
        modelo = Path(cls.sitio.name) / "con-codigo"
        modelo.mkdir()
        (modelo / "config.json").write_text('{"model_file": "raro.py"}', encoding="utf-8")
        cls.proceso = subprocess.Popen([rutas.PYTHON_CONTROL, "-c", cls.GUION, str(LIB), cls.sitio.name, str(AQUI)], text=True,
                                       stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        cls.addClassCleanup(cls._cerrar)
        for linea in cls.proceso.stdout:
            if linea.strip().isdigit():
                cls.puerto = int(linea)
                return
        raise AssertionError(cls.proceso.stderr.read()[-2000:])

    @classmethod
    def _cerrar(cls):
        cls.proceso.stdin.close()
        cls.proceso.wait(timeout=20)
        cls.proceso.stdout.close()
        cls.proceso.stderr.close()

    def _llegado(self):
        self.proceso.stdin.write("\n")
        self.proceso.stdin.flush()
        for linea in self.proceso.stdout:
            if linea.startswith("[["):
                return json.loads(linea)
            if linea.strip() == "[]":
                return []
        raise AssertionError("el gestor terminó")

    def _chat(self, peticion, ruta="/v1/chat/completions", **cabeceras):
        return _pedir(self.puerto, "POST", ruta, json.dumps(peticion).encode(),
                      **{"Content_Type": "application/json", **cabeceras})

    def test_una_web_no_carga_ni_descarga_un_modelo(self):
        intentos = (("POST", "/descargar", {"Origin": "https://web.example"}), ("POST", "/descargar", {"Host": "web.example"}),
                    ("POST", "/v1/chat/completions", {"Content_Type": "text/plain"}),
                    ("GET", "/v1/audio?model=m", {"Sec_Fetch_Site": "cross-site"}))
        for metodo, ruta, cabeceras in intentos:
            with self.subTest(ruta=ruta, cabeceras=cabeceras):
                codigo, respuesta, _ = _pedir(self.puerto, metodo, ruta, b'{"model": "m"}' if metodo == "POST" else None, **cabeceras)
                self.assertIn(codigo, (403, 415), respuesta)
        self.assertEqual(self._llegado(), [])

    def test_ningun_campo_que_cargue_algo_llega_al_motor(self):
        for ruta in ("/v1/chat/completions", "/v1/completions"):
            for modelo, llega in (("m", "m"), ("x", "default_model")):
                with self.subTest(ruta=ruta, modelo=modelo):
                    codigo, respuesta, _ = self._chat({"model": modelo, "messages": [], "prompt": "ñ", "draft_model": "otro/modelo",
                                                       "adapters": "/x", "top_k": 4}, ruta)
                    self.assertEqual(codigo, 200, respuesta)
                    (_, _, cuerpo), = self._llegado()
                    self.assertEqual(json.loads(cuerpo.encode("latin-1")),
                                     {"model": llega, "messages": [], "prompt": "ñ", "top_k": 4})

    def test_un_dedicado_con_codigo_propio_no_se_enciende(self):
        codigo, respuesta, _ = self._chat({"model": "ded", "messages": []})
        self.assertEqual(codigo, 503)
        self.assertIn("raro.py", str(respuesta))
        self.assertEqual(self._llegado(), [])

    def test_de_un_formulario_que_no_se_lee_se_dice_eso_y_no_que_falta_el_modelo(self):
        parte = b'--x\r\nContent-Disposition: form-data; name="model"\r\n\r\nm\r\n'
        for cuerpo, dice in ((parte, "No se puede leer el formulario"), (parte + b"--x--\r\n\r\n", None)):
            codigo, respuesta, _ = _pedir(self.puerto, "POST", "/v1/audio/transcriptions", cuerpo,
                                          Content_Type="multipart/form-data; boundary=x")
            with self.subTest(dice=dice):
                self.assertEqual(codigo, 400 if dice else 200, respuesta)
                self.assertIn(dice or "", str(respuesta))
        self.assertEqual(len(self._llegado()), 1)

    def test_el_motor_recibe_el_nombre_del_catalogo(self):
        self.assertEqual(self._chat({"model": "ajeno/m", "messages": []})[0], 200)
        (_, _, cuerpo), = self._llegado()
        self.assertEqual(json.loads(cuerpo)["model"], "m")

    def test_una_peticion_normal_llega_sin_tocar(self):
        crudo = b'{ "model":"m",  "messages":[{"role":"user","content":"\\u00f1"}] }'
        codigo, _, _ = _pedir(self.puerto, "POST", "/v1/chat/completions", crudo)
        self.assertEqual(codigo, 200)
        (_, _, cuerpo), = self._llegado()
        self.assertEqual(cuerpo.encode("latin-1"), crudo)

    def test_un_cuerpo_por_trozos_llega_y_la_conexion_sigue_en_su_sitio(self):
        cuerpo = json.dumps({"model": "m", "messages": []}).encode()
        conexion = http.client.HTTPConnection("127.0.0.1", self.puerto, timeout=10)
        self.addCleanup(conexion.close)
        conexion.connect()
        misma = conexion.sock
        # También las rutas que no usan el cuerpo: sin leerlo, se tomaría por la petición siguiente.
        for metodo, ruta, codigo in (("POST", "/v1/chat/completions", 200), ("POST", "/v1/completions", 200), ("POST", "/abortar", 404),
                                     ("POST", "/descargar", 200), ("POST", "/nada", 404), ("GET", "/health", 200),
                                     ("GET", "/v1/audio?model=m", 200)):
            for envio in ({"body": [cuerpo[:7], cuerpo[7:]], "encode_chunked": True}, {"body": cuerpo}):
                with self.subTest(metodo=metodo, ruta=ruta, envio=list(envio)):
                    conexion.request(metodo, ruta, headers={"Content-Type": "application/json"}, **envio)
                    respuesta = conexion.getresponse()
                    respuesta.read()
                    self.assertEqual(respuesta.status, codigo)
                    self.assertIs(conexion.sock, misma)
        self.assertEqual([json.loads(c) for _, _, c in self._llegado() if c], [json.loads(cuerpo)] * 4)

    def test_un_cuerpo_que_no_se_puede_leer_no_llega_al_motor(self):
        for inicio in ("POST /v1/chat/completions", "POST /v1/completions", "POST /descargar", "GET /health"):
            for nombre, cabeceras, cuerpo, cerrar, clave in _rechazados():
                with self.subTest(inicio=inicio, caso=nombre):
                    respuesta = _pedir_crudo(self.puerto, cabeceras, cuerpo, cerrar=cerrar, inicio=inicio)
                    self.assertEqual(_rechazo(respuesta), _esperado(clave))
        self.assertEqual(self._llegado(), [])

    def test_dos_finales_posibles_no_dejan_nada_en_la_conexion(self):
        trozos = "2\r\n{}\r\n0\r\n\r\n"
        for cabeceras, cuerpo, estados in (
                ("Transfer-Encoding:\r\nTransfer-Encoding: chunked", trozos, [501]),
                ("Transfer-Encoding: chunked\r\nTransfer-Encoding: gzip", trozos, [501]),
                ("Content-Length: 0\r\nContent-Length: 2", "{}", [400]),
                # Se atiende por los trozos y se cierra, como pide RFC 9112 (6.1).
                (f"Content-Length: {len(trozos)}\r\nTransfer-Encoding: chunked", trozos, [404]),
                # Queda más por leer de lo que se descarta.
                ("Transfer-Encoding: gzip", "x" * acceso_local.MAX_DESCARTE, [501]),
                # Una cabecera partida en dos líneas es una sola.
                ("Content-Length:\r\n 2", "{}", [404, 200]), ("Transfer-Encoding:\r\n chunked", trozos, [404, 200])):
            with self.subTest(cabeceras=cabeceras):
                peticiones = (f"POST /nada HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Type: application/json\r\n{cabeceras}\r\n\r\n{cuerpo}"
                              "GET /health HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n")
                datos = bytearray()
                with socket.create_connection(("127.0.0.1", self.puerto), timeout=5) as conexion:
                    conexion.sendall(peticiones.encode())
                    try:
                        while trozo := conexion.recv(65536):
                            datos += trozo
                    except ConnectionResetError:   # se cierra con datos sin leer
                        pass
                self.assertEqual([int(r[:3]) for r in bytes(datos).split(b"HTTP/1.1 ")[1:]], estados)

    def test_no_se_abren_imagenes_de_fuera_ni_rutas_de_administracion(self):
        imagen = [{"role": "user", "content": [{"type": "image_url", "image_url": {"url": "/Users/alguien/foto.png"}}]}]
        self.assertEqual(self._chat({"model": "m", "messages": imagen})[0], 400)
        self.assertEqual(self._chat({"model": "m", "input": imagen}, "/v1/responses")[0], 400)
        self.assertEqual(self._chat({"model": "m"}, "/v1/load-model")[0], 403)
        self.assertEqual(self._llegado(), [])


if __name__ == "__main__":
    sys.exit(unittest.main())
