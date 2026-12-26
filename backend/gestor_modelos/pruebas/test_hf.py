"""Pruebas de hf.py y hf_descargar.py: entrada, API con respuestas reales grabadas, clasificación, selección de
archivos, secreto de la clave y descarga en un proceso aparte. Sin red salvo `GESTOR_PRUEBAS_RED=1`.

    cd ~/.local/lib && python3.12 -m unittest discover -s gestor_modelos/pruebas -t.

Los JSON de `fixtures/hf_*.json` son respuestas reales de `GET /api/models/{repo}?blobs=true` grabadas sin
token (se quitaron `model-index`, `widgetData`, `spaces` y `transformersInfo` por tamaño).
"""
from __future__ import annotations

import copy
import hashlib
import http.server
import importlib.util
import json
import os
import socket
import stat
import sys
import tempfile
import threading
import time
import unittest
import urllib.error
import urllib.request
from unittest import mock

from pathlib import Path

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)

from gestor_modelos import hf, rutas  # noqa: E402
from gestor_modelos.pruebas.entorno import dns_falso  # noqa: E402

FIXTURES = os.path.join(os.path.dirname(os.path.abspath(__file__)), "fixtures")
TOKEN = "hf_" + "AbCdEfGhIj" * 4          # clave falsa con el formato de una real


def fixture(nombre: str):
    with open(os.path.join(FIXTURES, nombre), encoding="utf-8") as f:
        return json.load(f)


def fixtures_modelos_json() -> list[str]:
    """Las respuestas grabadas son JSON; notas de procedencia con prefijo `hf_` no son fixtures."""
    return sorted(nombre for nombre in os.listdir(FIXTURES)
                  if nombre.startswith("hf_") and nombre.endswith(".json")
                  and nombre != "hf_listado_mlx.json")


class Servidor:
    """Servidor HTTP local de pruebas. `respuestas(ruta_sin_consulta, peticion)` devuelve (codigo, cabeceras, cuerpo).
    Guarda cada petición recibida en `self.peticiones` como (metodo, ruta_completa, cabeceras_en_minusculas)."""

    def __init__(self, respuestas, host: str = "127.0.0.1"):
        self.peticiones: list[tuple] = []
        self.respuestas = respuestas
        servidor = self

        class Manejador(http.server.BaseHTTPRequestHandler):
            def log_message(self, *a):
                pass

            def do_POST(self):
                self.rfile.read(int(self.headers.get("Content-Length") or 0))
                self.do_GET()

            def do_GET(self):
                cabeceras = {k.lower(): v for k, v in self.headers.items()}
                servidor.peticiones.append((self.command, self.path, cabeceras))
                codigo, extra, cuerpo = servidor.respuestas(self.path.split("?", 1)[0], servidor.peticiones[-1])
                self.send_response(codigo)
                for k, v in extra.items():
                    self.send_header(k, v)
                if not any(k.lower() == "content-length" for k in extra):
                    self.send_header("Content-Length", str(len(cuerpo)))
                self.end_headers()
                try:
                    self.wfile.write(cuerpo)
                except OSError:
                    pass

        self.http = http.server.ThreadingHTTPServer((host, 0), Manejador)
        self.puerto = self.http.server_address[1]
        threading.Thread(target=self.http.serve_forever, kwargs={"poll_interval": 0.02}, daemon=True).start()

    def url(self, ruta: str = "", host: str = "127.0.0.1") -> str:
        return f"http://{host}:{self.puerto}{ruta}"

    def cerrar(self):
        self.http.shutdown()
        self.http.server_close()


def _json(cuerpo) -> tuple:
    return 200, {"Content-Type": "application/json"}, json.dumps(cuerpo).encode()



def _cargar_modulo(nombre: str, ruta: str):
    spec = importlib.util.spec_from_file_location(nombre, ruta)
    modulo = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(modulo)
    return modulo


class TestEntrada(unittest.TestCase):
    def test_repos_y_urls_de_hf(self):
        p = hf.parsear_entrada
        self.assertEqual(p("Qwen/Qwen3.5-0.8B"), {"origen": "hf", "repo": "Qwen/Qwen3.5-0.8B", "revision": None, "archivo": None})
        self.assertEqual(p("https://huggingface.co/org/repo")["repo"], "org/repo")
        self.assertEqual(p("hf.co/org/repo")["repo"], "org/repo")
        self.assertEqual(p("https://huggingface.co/org/repo/tree/abc123"), {"origen": "hf", "repo": "org/repo", "revision": "abc123", "archivo": None})
        self.assertEqual(p("https://huggingface.co/org/repo/blob/main/sub/model.gguf"),
                         {"origen": "hf", "repo": "org/repo", "revision": "main", "archivo": "sub/model.gguf"})
        self.assertEqual(p("https://huggingface.co/org/repo/resolve/refs%2Fpr%2F1/x.json")["revision"], "refs/pr/1")
        self.assertEqual(p("  https://www.huggingface.co/org/repo?library=mlx#x  ")["repo"], "org/repo")

    def test_civitai(self):
        p = hf.parsear_entrada
        self.assertEqual(p("https://civitai.com/models/827184"), {"origen": "civitai", "modelo": 827184, "version": None})
        self.assertEqual(p("civitai.com/models/827184/wai?modelVersionId=2514310"), {"origen": "civitai", "modelo": 827184, "version": 2514310})
        self.assertEqual(p("https://civitai.com/api/download/models/2514310?type=Model"), {"origen": "civitai", "modelo": None, "version": 2514310})
        self.assertEqual(p("civitai:2514310"), {"origen": "civitai", "modelo": None, "version": 2514310})

    def test_rechaza_lo_que_no_entiende_o_es_peligroso(self):
        for malo in ["", "   ", "solo", "../x/y", "a/../b", "org/..", "org/repo/extra", "/etc/passwd", "org/re po",
                     "org/repo\nx", "https://ejemplo.com/org/repo", "https://huggingface.co/datasets/org/x",
                     "https://huggingface.co/org", "https://huggingface.co/org/repo/discussions/1",
                     "https://huggingface.co/org/repo/tree/../x", "https://huggingface.co/org/repo/blob/main/../../x",
                     "civitai:abc", "https://civitai.com/models/abc",
                     "https://civitai.com/", "ftp://huggingface.co/a/b", "org--x/repo", "-org/repo", "a/.git"]:
            with self.subTest(malo=malo):
                with self.assertRaises(ValueError):
                    hf.parsear_entrada(malo)


class TestHttp(unittest.TestCase):
    """Reintentos, redirecciones y secreto de la clave contra servidores locales."""

    def setUp(self):
        self.dormidos: list[float] = []
        self.parche = mock.patch.object(hf, "_dormir", self.dormidos.append)
        self.parche.start()
        self.addCleanup(self.parche.stop)
        self.servidores: list[Servidor] = []
        self.addCleanup(lambda: [s.cerrar() for s in self.servidores])

    def servidor(self, respuestas, host="127.0.0.1") -> Servidor:
        s = Servidor(respuestas, host)
        self.servidores.append(s)
        return s

    def test_la_clave_no_llega_a_otro_host_pero_si_se_mantiene_en_el_mismo(self):
        destino = self.servidor(lambda r, p: (200, {}, b"ok"))
        origen = self.servidor(lambda r, p: (
            (302, {"Location": destino.url("/cdn", host="localhost")}, b"") if r == "/a" else
            (302, {"Location": "/b"}, b"") if r == "/mismo" else (200, {}, b"origen")))
        # El doble de servidor se autoriza explícitamente como destino de la clave y, aparte, como
        # destino de redirección que no se comprueba (la clave no exime de la comprobación).
        host_local = {"127.0.0.1", "localhost"}
        for nombre in ("_hosts_exentos", "_redirecciones_exentas"):
            parche = mock.patch.object(hf, nombre, lambda: frozenset(host_local))
            parche.start()
            self.addCleanup(parche.stop)
        with hf.abrir(origen.url("/a"), token=TOKEN, hosts_autorizados=host_local) as r:
            self.assertEqual(r.read(), b"ok")
        self.assertEqual(origen.peticiones[0][2].get("authorization"), f"Bearer {TOKEN}")
        self.assertNotIn("authorization", destino.peticiones[0][2])
        with hf.abrir(origen.url("/mismo"), token=TOKEN, hosts_autorizados=host_local) as r:  # mismo host y puerto
            self.assertEqual(r.read(), b"origen")
        self.assertEqual(origen.peticiones[-1][2].get("authorization"), f"Bearer {TOKEN}")

    def test_la_clave_no_cruza_a_otro_puerto_ni_se_va_en_la_url(self):
        destino = self.servidor(lambda r, p: (200, {}, b"ok"))
        origen = self.servidor(lambda r, p: (307, {"Location": destino.url("/x")}, b""))
        with mock.patch.object(hf, "_redirecciones_exentas", lambda: frozenset({"127.0.0.1"})):
            hf.abrir(origen.url("/a"), token=TOKEN, hosts_autorizados={"127.0.0.1"}).close()
        self.assertNotIn("authorization", destino.peticiones[0][2])
        for s in (origen, destino):
            for _, ruta, cab in s.peticiones:
                self.assertNotIn(TOKEN, ruta)
                self.assertNotIn("token", ruta.lower())

    def test_redireccion_a_un_esquema_no_http_se_rechaza(self):
        origen = self.servidor(lambda r, p: (302, {"Location": "file:///etc/passwd"}, b""))
        with self.assertRaises(hf.ErrorRemoto):
            hf.abrir(origen.url("/a"))

    def test_redireccion_a_destino_no_publico_se_rechaza_en_cada_salto(self):
        manejador = hf.RedireccionSegura()
        for destino in ("http://127.0.0.1:8080/x", "http://169.254.169.254/latest/meta-data/",
                        "http://100.64.0.1/v1", "http://10.0.0.1/x", "http://[::1]/x"):
            with self.subTest(destino=destino):
                with self.assertRaises(urllib.error.HTTPError):
                    manejador.redirect_request(
                        urllib.request.Request("https://huggingface.co/a"),
                        None, 302, "Found", {}, destino)

    def test_redireccion_a_servidor_privado_no_entrega_su_cuerpo(self):
        cuerpo = b"SECRETO-DEL-SERVIDOR-INTERNO"
        interna = self.servidor(lambda r, p: (200, {}, cuerpo))
        origen = self.servidor(lambda r, p: (302, {"Location": interna.url("/solo-interna")}, b""))
        with self.assertRaises(hf.ErrorRemoto) as cm:
            hf.abrir(origen.url("/a"), timeout=0.5).close()
        self.assertEqual([], interna.peticiones)   # nunca se contactó al destino privado
        self.assertNotIn("SECRETO-DEL-SERVIDOR-INTERNO", str(cm.exception))
        self.assertNotIn("SECRETO-DEL-SERVIDOR-INTERNO", "".join(str(p) for p in origen.peticiones))

    def test_un_nombre_que_no_resuelve_no_es_publico(self):
        parche, _ = dns_falso({"no-resuelve.prueba": None, "sin-direcciones.prueba": [],
                               "mixto.prueba": ["8.8.8.8", "10.0.0.1"], "publico.prueba": ["8.8.8.8"]})
        with parche:
            self.assertFalse(rutas.host_publico("no-resuelve.prueba"))
            self.assertFalse(rutas.host_publico("sin-direcciones.prueba"))
            self.assertFalse(rutas.host_publico("mixto.prueba"))
            self.assertTrue(rutas.host_publico("publico.prueba"))
            with self.assertRaises(rutas.EspejoSinResolver) as cm:
                rutas.validar_espejo("https://no-resuelve.prueba")
            self.assertIn("no se pudo resolver el nombre del espejo", str(cm.exception))
            self.assertIn("conexión a la red", str(cm.exception))
            with mock.patch.object(rutas, "ajuste", lambda clave: "https://no-resuelve.prueba" if clave == "hf_endpoint" else None):
                with self.assertRaises(hf.ErrorHf) as cm:
                    hf.endpoint()
            self.assertIn("no se pudo resolver el nombre del espejo", str(cm.exception))
            self.assertNotIn("no es válido", str(cm.exception))

    def test_los_hosts_que_reciben_la_clave_no_se_libran_de_la_comprobacion(self):
        """`hosts_autorizados` (Civitai) solo decide a quién va la clave: una redirección a
        civitai.com que resuelve a la red interna se rechaza igual."""
        from gestor_modelos import civitai

        interna = self.servidor(lambda r, p: (200, {}, b"SECRETO-DEL-SERVIDOR-INTERNO"))
        origen = self.servidor(lambda r, p: (
            302, {"Location": f"http://civitai.com:{interna.puerto}/x"}, b""))
        parche, consultas = dns_falso({"civitai.com": ["127.0.0.1"]})
        with parche, self.assertRaises(hf.ErrorRemoto) as cm:
            hf.abrir(origen.url("/a"), token=TOKEN, servicio="Civitai", hosts_autorizados=civitai.HOSTS_AUTH)
        self.assertEqual(cm.exception.codigo, 302)
        self.assertEqual(consultas, ["civitai.com"])
        self.assertEqual([], interna.peticiones)

    def test_redireccion_a_un_nombre_que_no_resuelve_se_rechaza(self):
        origen = self.servidor(lambda r, p: (302, {"Location": "http://no-resuelve.prueba/x"}, b""))
        parche, consultas = dns_falso({"no-resuelve.prueba": None})
        with parche, self.assertRaises(hf.ErrorRemoto) as cm:
            hf.abrir(origen.url("/a"))
        self.assertEqual(cm.exception.codigo, 302)     # se rechaza el salto, no es un fallo de red
        self.assertEqual(consultas, ["no-resuelve.prueba"])
        self.assertEqual(self.dormidos, [])

    def test_la_conexion_no_sigue_un_cambio_de_dns_a_la_red_interna(self):
        """DNS rebinding: la comprobación del salto ve una IP pública y la conexión el bucle local."""
        interna = self.servidor(lambda r, p: (200, {}, b"SECRETO-DEL-SERVIDOR-INTERNO"))
        origen = self.servidor(lambda r, p: (
            302, {"Location": f"http://rebinding.prueba:{interna.puerto}/solo-interna"}, b""))
        respuestas = iter(["8.8.8.8", "127.0.0.1"] * 3)
        parche, consultas = dns_falso({"rebinding.prueba": lambda: [next(respuestas)]})
        with parche, self.assertRaises(hf.ErrorRed) as cm:
            hf.abrir(origen.url("/a"))
        self.assertEqual([], interna.peticiones)       # nunca llega a la dirección privada
        self.assertEqual(len(consultas), 6)            # tres intentos: comprobación y conexión
        self.assertEqual(self.dormidos, [0.5, 1.0])    # es un fallo de red con sus reintentos
        self.assertNotIn("SECRETO", str(cm.exception))

    def test_la_busqueda_tampoco_sigue_un_cambio_de_dns_a_la_red_interna(self):
        from gestor_modelos import explorar

        interna = self.servidor(lambda r, p: (200, {}, b"SECRETO-DEL-SERVIDOR-INTERNO"))
        origen = self.servidor(lambda r, p: (
            302, {"Location": f"http://rebinding.prueba:{interna.puerto}/solo-interna"}, b""))
        respuestas = iter(["8.8.8.8", "127.0.0.1"] * 3)
        parche, consultas = dns_falso({"rebinding.prueba": lambda: [next(respuestas)]})
        with parche, self.assertRaises(RuntimeError) as cm:
            explorar._abrir_plazo(origen.url("/a"), None, explorar._Plazo(20), "Hugging Face",
                                  dormir=lambda _: None)
        self.assertIn("no se pudo conectar", str(cm.exception))
        self.assertEqual([], interna.peticiones)
        self.assertEqual(len(consultas), 6)

    def _abridores(self):
        """Las dos salidas del gestor, con su error de conexión: `hf.abrir` y la búsqueda."""
        from gestor_modelos import explorar

        def busqueda(url):
            return explorar._abrir_plazo(url, None, explorar._Plazo(20), "Hugging Face", dormir=lambda _: None)

        return (("hf", hf.abrir, hf.ErrorRed), ("explorar", busqueda, RuntimeError))

    def _entorno_proxy(self, **variables):
        limpias = {f"{e}_proxy": "" for e in ("http", "https", "no", "all")}
        limpias |= {k.upper(): "" for k in limpias}
        parche = mock.patch.dict(os.environ, {**limpias, **variables})
        parche.start()
        self.addCleanup(parche.stop)

    def test_un_proxy_solo_para_https_no_apaga_la_comprobacion_de_lo_directo(self):
        interna = self.servidor(lambda r, p: (200, {}, b"SECRETO-DEL-SERVIDOR-INTERNO"))
        self._entorno_proxy(https_proxy="http://127.0.0.1:9")
        parche, _ = dns_falso({"interno.prueba": ["127.0.0.1"]})
        with parche, mock.patch.object(hf, "opciones_proxy", lambda: {"https": "http://127.0.0.1:9"}):
            for nombre, abrir, error in self._abridores():
                with self.subTest(salida=nombre), self.assertRaises(error):
                    abrir(f"http://interno.prueba:{interna.puerto}/x")
        self.assertEqual([], interna.peticiones)

    def test_un_host_en_no_proxy_se_comprueba_aunque_haya_proxy(self):
        interna = self.servidor(lambda r, p: (200, {}, b"SECRETO-DEL-SERVIDOR-INTERNO"))
        proxy = self.servidor(lambda r, p: (200, {}, b"por el proxy"))
        self._entorno_proxy(http_proxy=proxy.url(), no_proxy="interno.prueba")
        parche, _ = dns_falso({"interno.prueba": ["127.0.0.1"]})
        with parche, mock.patch.object(hf, "opciones_proxy", lambda: {"http": proxy.url()}):
            for nombre, abrir, error in self._abridores():
                with self.subTest(salida=nombre), self.assertRaises(error):
                    abrir(f"http://interno.prueba:{interna.puerto}/x")
        self.assertEqual([], interna.peticiones)
        self.assertEqual([], proxy.peticiones)

    def test_la_peticion_que_pasa_por_un_proxy_local_no_se_comprueba(self):
        proxy = self.servidor(lambda r, p: (200, {}, b"por el proxy"))
        self._entorno_proxy()
        ajustes = {"http": f"http://proxy.prueba:{proxy.puerto}"}
        parche, _ = dns_falso({"proxy.prueba": ["127.0.0.1"], "publico.prueba": ["8.8.8.8"]})
        with parche, mock.patch.object(hf, "opciones_proxy", lambda: ajustes):
            for nombre, abrir, _error in self._abridores():
                with self.subTest(salida=nombre), abrir("http://publico.prueba/x") as r:
                    self.assertEqual(r.read(), b"por el proxy")
        self.assertEqual([p[1] for p in proxy.peticiones], ["http://publico.prueba/x"] * 2)

    def test_una_redireccion_del_proxy_a_un_host_directo_se_comprueba(self):
        interna = self.servidor(lambda r, p: (200, {}, b"SECRETO-DEL-SERVIDOR-INTERNO"))
        proxy = self.servidor(lambda r, p: (
            302, {"Location": f"http://rebinding.prueba:{interna.puerto}/x"}, b""))
        self._entorno_proxy(http_proxy=proxy.url(), no_proxy="rebinding.prueba")
        for nombre, abrir, error in self._abridores():
            respuestas = iter(["8.8.8.8", "127.0.0.1"] * 3)
            parche, _ = dns_falso({"rebinding.prueba": lambda: [next(respuestas)]})
            with self.subTest(salida=nombre), parche, \
                    mock.patch.object(hf, "opciones_proxy", lambda: {"http": proxy.url()}), \
                    self.assertRaises(error):
                abrir("http://publico.prueba/x")
        self.assertEqual([], interna.peticiones)

    def test_cada_reintento_https_vuelve_a_pedir_el_tunel(self):
        """Con la misma petición, el tercer intento saldría en claro hacia el proxy con la clave."""
        recibido = []

        def tunel_caido(sock, _dir):
            recibido.append(sock.recv(4096))
            sock.close()

        with socket.socket() as escucha:
            escucha.bind(("127.0.0.1", 0))
            escucha.listen(5)
            hilo = threading.Thread(target=lambda: [tunel_caido(*escucha.accept()) for _ in range(3)], daemon=True)
            hilo.start()
            self._entorno_proxy()
            proxy = f"http://127.0.0.1:{escucha.getsockname()[1]}"
            with mock.patch.object(hf, "opciones_proxy", lambda: {"https": proxy}), \
                    self.assertRaises(hf.ErrorRed):
                hf.abrir("https://huggingface.co/x", token=TOKEN)
            hilo.join(5)
        self.assertEqual(len(recibido), 3)
        for peticion in recibido:
            self.assertTrue(peticion.startswith(b"CONNECT huggingface.co:443"), peticion[:40])
            self.assertNotIn(TOKEN.encode(), peticion)

    def test_el_hub_oficial_no_depende_del_dns_para_ser_el_endpoint(self):
        parche, consultas = dns_falso({"huggingface.co": None})
        with parche, mock.patch.object(rutas, "ajuste", lambda clave: None), \
                mock.patch.dict(os.environ, {"HF_ENDPOINT": ""}):
            self.assertEqual(hf.endpoint(), "https://huggingface.co")
        self.assertEqual(consultas, [])

    def test_429_con_retry_after_espera_con_tope_y_reintenta_dos_veces(self):
        llamadas = []

        def resp(r, p):
            llamadas.append(1)
            return (429, {"Retry-After": "9999"}, b"{}") if len(llamadas) <= 5 else (200, {}, b"ok")
        s = self.servidor(resp)
        with self.assertRaises(hf.ErrorRemoto) as cm:
            hf.abrir(s.url("/x"))
        self.assertEqual(len(llamadas), 3)                      # 1 + 2 reintentos
        self.assertEqual(self.dormidos, [hf.TOPE_RETRY_AFTER] * 2)
        self.assertEqual(cm.exception.codigo, 429)

    def test_429_se_recupera_si_el_reintento_funciona(self):
        n = []
        s = self.servidor(lambda r, p: (429, {"Retry-After": "3"}, b"") if not n.append(1) and len(n) == 1 else (200, {}, b"bien"))
        with hf.abrir(s.url("/x")) as r:
            self.assertEqual(r.read(), b"bien")
        self.assertEqual(self.dormidos, [3.0])

    def test_5xx_backoff_corto_y_luego_error(self):
        s = self.servidor(lambda r, p: (503, {}, b'{"error":"caido"}'))
        with self.assertRaises(hf.ErrorRemoto) as cm:
            hf.abrir(s.url("/x"))
        self.assertEqual(len(s.peticiones), 3)
        self.assertEqual(self.dormidos, [0.5, 1.0])
        self.assertEqual(cm.exception.codigo, 503)

    def test_otros_4xx_error_claro_sin_reintentar(self):
        casos = {401: hf.AccesoDenegado, 403: hf.AccesoDenegado, 404: hf.NoEncontrado, 400: hf.ErrorRemoto}
        for codigo, clase in casos.items():
            with self.subTest(codigo=codigo):
                s = self.servidor(lambda r, p, c=codigo: (c, {}, b'{"error":"motivo"}'))
                with self.assertRaises(clase) as cm:
                    hf.abrir(s.url("/x"), token=TOKEN)
                self.assertEqual(len(s.peticiones), 1)
                self.assertNotIn(TOKEN, str(cm.exception))
                self.assertIn("motivo", str(cm.exception))
        self.assertEqual(self.dormidos, [])

    def test_el_error_del_servidor_no_puede_devolver_la_clave(self):
        s = self.servidor(lambda r, p: (401, {}, json.dumps({"error": f"clave {TOKEN} caducada"}).encode()))
        with self.assertRaises(hf.AccesoDenegado) as cm:
            hf.abrir(s.url("/x"), token=TOKEN)
        self.assertNotIn(TOKEN, str(cm.exception))
        self.assertIn("***", str(cm.exception))

    def test_conexion_rechazada_da_error_en_espanol(self):
        with socket.socket() as sk:
            sk.bind(("127.0.0.1", 0))
            libre = sk.getsockname()[1]
        with self.assertRaises(hf.ErrorRemoto) as cm:
            hf.abrir(f"http://127.0.0.1:{libre}/x?firma=SECRETA")
        self.assertIn("no se pudo conectar", str(cm.exception))
        self.assertNotIn("SECRETA", str(cm.exception))

    def test_las_credenciales_del_proxy_nunca_llegan_a_un_mensaje(self):
        proxy = "http://usuario:clave-proxy@proxy.example:8080"
        with mock.patch.object(hf, "opciones_proxy", lambda: {"https": proxy}):
            limpio = hf.limpiar_secreto(f"no se pudo conectar vía {proxy}")
            self.assertNotIn("clave-proxy", limpio)
            self.assertNotIn("usuario", limpio)
            self.assertIn("http://***@proxy.example:8080", limpio)
        self.assertEqual("https://***@servidor.example/ruta",
                         hf.url_corta("https://otro:secreto@servidor.example/ruta?firma=ABC"))

    def test_token_invalido_se_rechaza_sin_repetirlo(self):
        for malo in ["hf_x\r\nX-Evil: 1", "con espacio abc", "corto", "ñ" * 20]:
            with self.subTest(malo=malo):
                with self.assertRaises(ValueError) as cm:
                    hf.validar_token(malo)
                self.assertNotIn("Evil", str(cm.exception))
        self.assertIsNone(hf.validar_token(None))
        self.assertEqual(hf.validar_token(TOKEN), TOKEN)

    def test_solo_http_y_https(self):
        with self.assertRaises(ValueError):
            hf.abrir("file:///etc/passwd")
        with self.assertRaises(ValueError):
            hf.abrir("ftp://x/y")

    def test_un_cuerpo_cortado_da_error_en_espanol_y_se_reintenta(self):
        truncado = (200, {"Content-Type": "application/json", "Content-Length": "5000"}, b'{"a": 1')
        srv = self.servidor(lambda r, p: truncado)
        with self.assertRaises(hf.ErrorRed) as cm:
            hf.json_get(srv.url("/api/x"))
        self.assertIn("cortada", str(cm.exception))
        self.assertNotIn("Expecting", str(cm.exception))
        self.assertEqual(len(srv.peticiones), 3)
        self.assertEqual(len(self.dormidos), 2)

    def test_un_corte_pasajero_se_recupera_con_el_reintento(self):
        truncado = (200, {"Content-Type": "application/json", "Content-Length": "5000"}, b'{"a": 1')
        completo = (200, {"Content-Type": "application/json"}, json.dumps({"a": 1}).encode())
        intentos = iter([truncado, completo])
        srv = self.servidor(lambda r, p: next(intentos))
        self.assertEqual(hf.json_get(srv.url("/api/x")), {"a": 1})
        self.assertEqual(len(srv.peticiones), 2)
        self.assertEqual(len(self.dormidos), 1)

    def test_los_reintentos_de_un_corte_y_los_de_la_conexion_no_se_multiplican(self):
        truncado = (200, {"Content-Type": "application/json", "Content-Length": "5000"}, b'{"a": 1')
        ocupado = (429, {"Retry-After": "30"}, b"")
        srv = self.servidor(lambda r, p: next(respuestas))
        for respuestas, peticiones, esperas in (
                (iter([(503, {}, b""), (503, {}, b""), truncado] * 5), 4, [0.5, 1.0, 0.5]),
                (iter([ocupado, truncado] * 5), 3, [30.0, 0.5])):
            with self.subTest(peticiones=peticiones):
                srv.peticiones.clear()
                self.dormidos.clear()
                with self.assertRaises(hf.ErrorRemoto):
                    hf.json_get(srv.url("/api/x"))
                self.assertEqual(len(srv.peticiones), peticiones)
                self.assertEqual(self.dormidos, esperas)

    def test_sin_reintentos_un_corte_se_dice_a_la_primera(self):
        srv = self.servidor(lambda r, p: (200, {"Content-Length": "5000"}, b'{"a": 1'))
        with self.assertRaises(hf.ErrorRed):
            hf.json_get(srv.url("/api/x"), max_reintentos=0)
        self.assertEqual((len(srv.peticiones), self.dormidos), (1, []))

    def test_un_archivo_y_paths_info_tambien_se_recuperan_de_un_corte(self):
        fila = [{"path": "a.json", "oid": "a" * 40, "size": 3}]
        for cuerpo, leer, esperado in (
                (b'{"a": 1}', lambda: hf.leer_archivo("org/repo", "b" * 40, "config.json"), b'{"a": 1}'),
                (json.dumps(fila).encode(), lambda: hf.paths_info("org/repo", "b" * 40, ["a.json"], "hf_clave_falsa"),
                 [{"ruta": "a.json", "tam": 3, "oid": "a" * 40}])):
            intentos = iter([(200, {"Content-Length": "5000"}, cuerpo[:4]), (200, {}, cuerpo)])
            srv = self.servidor(lambda r, p, i=intentos: next(i))
            with mock.patch.object(hf, "HOST", srv.url("")), \
                    mock.patch.object(hf, "_hosts_pesos_extra", lambda: ("127.0.0.1",)):
                self.assertEqual(leer(), esperado)
            self.assertEqual(len(srv.peticiones), 2)

    def test_paths_info_con_un_portal_lo_dice_sin_error_de_python(self):
        srv = self.servidor(lambda r, p: (200, {"Content-Type": "text/html"}, b"<html>Hotel</html>"))
        with mock.patch.object(hf, "HOST", srv.url("")), \
                mock.patch.object(hf, "_hosts_pesos_extra", lambda: ("127.0.0.1",)), \
                self.assertRaises(hf.ErrorRemoto) as cm:
            hf.paths_info("org/repo", "b" * 40, ["a.json"], "hf_clave_falsa")
        self.assertIn("no es JSON", str(cm.exception))


class TestApi(unittest.TestCase):
    """info_modelo, leer_archivo, listar y whoami con las respuestas reales grabadas."""

    @classmethod
    def setUpClass(cls):
        cls.por_repo = {}
        for nombre in fixtures_modelos_json():
            datos = fixture(nombre)
            cls.por_repo[datos["id"]] = datos
        cls.listado = fixture("hf_listado_mlx.json")

        def respuestas(ruta, peticion):
            if ruta.startswith("/api/models/") and "/revision/" not in ruta:
                repo = ruta[len("/api/models/"):]
                return _json(cls.por_repo[repo]) if repo in cls.por_repo else (404, {}, b'{"error":"Repository not found"}')
            if ruta.startswith("/api/models/") and "/revision/" in ruta:
                repo = ruta[len("/api/models/"):].split("/revision/")[0]
                return _json(cls.por_repo[repo])
            if ruta == "/api/models":
                return _json(cls.listado)
            if ruta == "/api/whoami-v2":
                auth = peticion[2].get("authorization")
                return _json({"name": "persona", "type": "user"}) if auth == f"Bearer {TOKEN}" else (401, {}, b'{"error":"Invalid username or password."}')
            if ruta.endswith("/config.json"):
                return _json({"architectures": ["X"], "vision_config": {}})
            if ruta.endswith("/grande.bin"):
                return 200, {}, b"x" * 100
            return 404, {}, b"{}"
        cls.srv = Servidor(respuestas)
        cls.parche = mock.patch.object(hf, "HOST", cls.srv.url())
        cls.parche.start()

    @classmethod
    def tearDownClass(cls):
        cls.parche.stop()
        cls.srv.cerrar()

    def setUp(self):
        self.srv.peticiones.clear()

    def test_solo_se_seleccionan_fixtures_json(self):
        with mock.patch.object(os, "listdir", return_value=[
            "hf_comfyorg_ming_image.json.PROVENANCE.txt",
            "hf_modelo.json",
            "hf_listado_mlx.json",
        ]):
            self.assertEqual(fixtures_modelos_json(), ["hf_modelo.json"])

    def test_info_modelo_safetensors(self):
        info = hf.info_modelo("Qwen/Qwen3.5-0.8B")
        self.assertEqual(info["repo"], "Qwen/Qwen3.5-0.8B")
        self.assertRegex(info["sha"], r"^[0-9a-f]{40}$")
        self.assertEqual(info["pipeline_tag"], "image-text-to-text")
        self.assertEqual(info["library_name"], "transformers")
        self.assertIs(info["gated"], False)
        self.assertEqual(info["licencia"], "apache-2.0")
        self.assertEqual(info["safetensors_total"], 873438784)
        self.assertIsNone(info["gguf"])
        self.assertIn("qwen3_5", info["tags"])
        self.assertTrue(info["chat_template"].startswith("{%"))
        por_ruta = {a["ruta"]: a for a in info["archivos"]}
        self.assertEqual(por_ruta["model.safetensors-00001-of-00001.safetensors"]["tam"], 1746942600)
        self.assertEqual(len(por_ruta["model.safetensors-00001-of-00001.safetensors"]["sha256"]), 64)
        self.assertIsNone(por_ruta["config.json"]["sha256"])            # no es LFS
        self.assertGreater(info["descargas"], 0)
        ruta = self.srv.peticiones[0][1]
        self.assertEqual(ruta, "/api/models/Qwen/Qwen3.5-0.8B?blobs=true")

    def test_info_modelo_gguf_sin_chat_template_y_con_revision(self):
        info = hf.info_modelo("unsloth/Qwen3.5-0.8B-GGUF", revision="refs/pr/3")
        self.assertNotIn("chat_template", info["gguf"])
        self.assertEqual(info["gguf"]["architecture"], "qwen35")
        self.assertTrue(info["chat_template"])                        # la plantilla se conserva aparte
        self.assertEqual(self.srv.peticiones[0][1], "/api/models/unsloth/Qwen3.5-0.8B-GGUF/revision/refs%2Fpr%2F3?blobs=true")

    def test_info_modelo_gated_y_errores(self):
        self.assertEqual(hf.info_modelo("meta-llama/Llama-3.2-1B")["gated"], "manual")
        with self.assertRaises(hf.NoEncontrado):
            hf.info_modelo("org/no-existe")
        for malo in ["sin-barra", "../x/y", "a/b/c"]:
            with self.assertRaises(ValueError):
                hf.info_modelo(malo)
        with self.assertRaises(ValueError):
            hf.info_modelo("org/repo", revision="../main")

    def test_token_viaja_en_cabecera_no_en_url(self):
        hf.info_modelo("Qwen/Qwen3.5-0.8B", token=TOKEN)
        _, ruta, cab = self.srv.peticiones[0]
        self.assertEqual(cab["authorization"], f"Bearer {TOKEN}")
        self.assertNotIn(TOKEN, ruta)

    def test_leer_archivo(self):
        sha = "a" * 40
        datos = hf.leer_archivo("org/repo", sha, "sub dir/grande.bin")
        self.assertEqual(datos, b"x" * 100)
        self.assertEqual(self.srv.peticiones[0][1], f"/org/repo/resolve/{sha}/sub%20dir/grande.bin")
        with self.assertRaises(hf.ErrorRemoto):
            hf.leer_archivo("org/repo", sha, "grande.bin", max_bytes=10)
        for malo in ["../secreto", "/abs", "a//b", "a\\b"]:
            with self.assertRaises(ValueError):
                hf.leer_archivo("org/repo", sha, malo)

    def test_completar_config_trae_vision_config(self):
        info = hf.info_modelo("Qwen/Qwen3.5-0.8B")
        self.assertNotIn("vision_config", info["config"])
        hf.completar_config(info)
        self.assertIn("vision_config", info["config"])
        self.assertEqual(info["config"]["model_type"], "qwen3_5")      # conserva lo de la API

    def test_un_config_desmedido_deja_la_informacion_como_estaba(self):
        info = hf.info_modelo("Qwen/Qwen3.5-0.8B")
        antes = dict(info["config"])
        with mock.patch.object(hf, "leer_archivo", side_effect=hf.RespuestaExcesiva("pesa demasiado")):
            hf.completar_config(info)
        self.assertEqual(info["config"], antes)
        with mock.patch.object(hf, "leer_archivo", side_effect=hf.ErrorRemoto("error del servidor", 503)), \
                self.assertRaises(hf.ErrorRemoto):
            hf.completar_config(info)

    def test_listar(self):
        res = hf.listar("mlx", "text-generation", limit=5)
        consulta = self.srv.peticiones[0][1]
        self.assertIn("filter=mlx", consulta)
        self.assertIn("pipeline_tag=text-generation", consulta)
        self.assertIn("sort=trendingScore", consulta)
        self.assertIn("limit=5", consulta)
        self.assertNotIn("usedStorage", consulta)
        self.assertEqual(consulta.count("expand%5B%5D="), 9)
        self.assertEqual(res[0]["repo"], "OBLITERATUS/Qwen3.8-27B-OBLITERATED")
        self.assertGreater(res[0]["tendencia"], 10)
        self.assertEqual(res[0]["safetensors_total"], 27781427952)
        self.assertEqual(res[0]["library_name"], "mlx")
        with self.assertRaises(ValueError):
            hf.listar("mlx", None, sort="usedStorage")

    def test_whoami(self):
        self.assertEqual(hf.whoami(TOKEN), {"usuario": "persona"})
        with self.assertRaises(ValueError) as cm:
            hf.whoami("hf_" + "Z" * 30)
        self.assertNotIn("ZZZZ", str(cm.exception))
        with self.assertRaises(ValueError):
            hf.whoami("")


class TestClasificar(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        def respuestas(ruta, peticion):
            repo = ruta[len("/api/models/"):]
            return _json(cls.por_repo[repo])
        cls.por_repo = {}
        for nombre in fixtures_modelos_json():
            datos = fixture(nombre)
            cls.por_repo[datos["id"]] = datos
        cls.srv = Servidor(respuestas)
        with mock.patch.object(hf, "HOST", cls.srv.url()):
            cls.info = {repo: hf.info_modelo(repo) for repo in cls.por_repo}

    @classmethod
    def tearDownClass(cls):
        cls.srv.cerrar()

    def clase(self, repo: str, **cambios) -> dict:
        info = copy.deepcopy(self.info[repo])
        info.update(cambios)
        return hf.clasificar(info)

    def test_formatos_reales(self):
        casos = {
            "Qwen/Qwen3.5-0.8B": ("hf-safetensors", "chat", True),
            "unsloth/Qwen3.5-0.8B-GGUF": ("gguf", "chat", True),
            "mlx-community/Qwen3.5-0.8B-4bit": ("mlx", "chat", True),
            "Youssofal/Inkling-2-Mini-MTPLX-Optimized-Quality": ("mtplx", "chat", True),
            "stabilityai/sdxl-turbo": ("imagen-diffusers", "imagen", False),
            "LyliaEngine/waiIllustriousSDXL_v170": ("imagen-archivo", "imagen", False),
            "openai/whisper-tiny": ("hf-safetensors", "otro", False),
            "BAAI/bge-reranker-base": ("onnx", "otro", False),
            "meta-llama/Llama-3.2-1B": ("hf-safetensors", "chat", False),
        }
        for repo, (formato, tipo, vision) in casos.items():
            with self.subTest(repo=repo):
                r = hf.clasificar(self.info[repo])
                self.assertEqual((r["formato"], r["tipo"], r["vision"]), (formato, tipo, vision), r)
                self.assertTrue(r["motivo"])

    def test_qwegn_y_vision_por_config(self):
        info = copy.deepcopy(self.info["Qwen/Qwen3.5-0.8B"])
        info["archivos"].append({"ruta": "model.qwp", "tam": 10, "sha256": None})
        self.assertEqual(hf.clasificar(info)["formato"], "qwegn")
        info = copy.deepcopy(self.info["meta-llama/Llama-3.2-1B"])
        info["config"]["vision_config"] = {}
        self.assertTrue(hf.clasificar(info)["vision"])

    def test_mtplx_por_manifiesto_y_mlx_por_cuantizacion(self):
        info = copy.deepcopy(self.info["meta-llama/Llama-3.2-1B"])
        info["archivos"].append({"ruta": "MTPLX_PACK_MANIFEST.json", "tam": 10, "sha256": None})
        self.assertEqual(hf.clasificar(info)["formato"], "mtplx")
        info = copy.deepcopy(self.info["meta-llama/Llama-3.2-1B"])
        info["config"]["quantization"] = {"bits": 4, "group_size": 64}
        self.assertEqual(hf.clasificar(info)["formato"], "mlx")

    def test_mlx_de_voz_es_audio_para_mlx_audio(self):
        # Antes de la etapa 4 de `generar` era «otro» (sin motor); ahora la voz en MLX es para mlx-audio, no un MLX de
        # chat.
        info = copy.deepcopy(self.info["openai/whisper-tiny"])
        info["tags"].append("mlx")
        r = hf.clasificar(info)
        self.assertEqual((r["formato"], r["tipo"]), ("audio-mlx", "audio"))

    def test_varios_safetensors_de_imagen_no_son_archivo_unico(self):
        info = copy.deepcopy(self.info["LyliaEngine/waiIllustriousSDXL_v170"])
        info["archivos"].append({"ruta": "otro.safetensors", "tam": 6 * 1024**3, "sha256": "0" * 64})
        self.assertEqual(hf.clasificar(info)["formato"], "desconocido")


def _gguf(nombre: str, tam: int) -> dict:
    return {"ruta": nombre, "tam": tam, "sha256": "0" * 64}


class TestSeleccion(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        datos = fixture("hf_unsloth_qwen35_gguf.json")
        cls.srv = Servidor(lambda r, p: _json(datos))
        with mock.patch.object(hf, "HOST", cls.srv.url()):
            cls.gguf = hf.info_modelo("unsloth/Qwen3.5-0.8B-GGUF")
        datos = fixture("hf_qwen35_08b.json")
        cls.srv2 = Servidor(lambda r, p: _json(datos))
        with mock.patch.object(hf, "HOST", cls.srv2.url()):
            cls.st = hf.info_modelo("Qwen/Qwen3.5-0.8B")
        datos = fixture("hf_sdxl_turbo.json")
        cls.srv3 = Servidor(lambda r, p: _json(datos))
        with mock.patch.object(hf, "HOST", cls.srv3.url()):
            cls.sdxl = hf.info_modelo("stabilityai/sdxl-turbo")

    @classmethod
    def tearDownClass(cls):
        for s in (cls.srv, cls.srv2, cls.srv3):
            s.cerrar()

    def test_gguf_real_por_defecto_q4_k_m_con_mmproj_f16(self):
        r = hf.elegir_archivos(self.gguf, "gguf")
        self.assertEqual(r["gguf"], "Qwen3.5-0.8B-Q4_K_M.gguf")
        self.assertEqual(r["cuantizacion"], "Q4_K_M")
        self.assertEqual(r["mmproj"], "mmproj-F16.gguf")
        self.assertIn("Qwen3.5-0.8B-Q4_K_M.gguf", r["archivos"])
        self.assertEqual(r["bytes"], 532517120 + 204987232 + sum(a["tam"] for a in self.gguf["archivos"] if a["ruta"] == "README.md"))
        for no in ("imatrix_unsloth.gguf_file", "Qwen3.5-0.8B-Q8_0.gguf", "mmproj-F32.gguf", "mmproj-BF16.gguf"):
            self.assertNotIn(no, r["archivos"])
        self.assertNotIn("*.safetensors", r["patrones"])

    def test_gguf_con_cabe_toma_la_mejor_que_cumpla(self):
        r = hf.elegir_archivos(self.gguf, "gguf", cabe=lambda b: b < 10 * 1024**3)
        self.assertEqual(r["cuantizacion"], "Q8_0")
        r = hf.elegir_archivos(self.gguf, "gguf", cabe=lambda b: b < 690 * 1024**2)       # sin Q8/Q6/Q5/Q4: IQ4_XS
        self.assertEqual(r["cuantizacion"], "IQ4_XS")
        r = hf.elegir_archivos(self.gguf, "gguf", cabe=lambda b: b < 600 * 1024**2)
        self.assertIn(r["cuantizacion"], ("Q3_K_M", "UD-Q3_K_XL", "Q3_K_S", "UD-IQ3_XXS", "IQ3_XXS"))
        with self.assertRaises(hf.NoCabe):
            hf.elegir_archivos(self.gguf, "gguf", cabe=lambda b: False)
        self.assertTrue(issubclass(hf.NoCabe, ValueError))

    def test_gguf_preferido_respeta_la_cuantizacion_pedida(self):
        # Se pidió el Q2_0 de Qwen3.8-Flash-Next-GSQ-RCO y el plan bajó IQ3_S (84,5 GB) porque ignoraba el archivo pedido.
        # Con `preferido` (cualquiera de sus partes) manda esa cuantización, con todas sus partes y mmproj.
        info = {"archivos": [
            _gguf("IQ3_S/M-IQ3_S-00001-of-00002.gguf", 55), _gguf("IQ3_S/M-IQ3_S-00002-of-00002.gguf", 29),
            _gguf("Q2_0/M-Q2_0-00001-of-00002.gguf", 38), _gguf("Q2_0/M-Q2_0-00002-of-00002.gguf", 29),
            _gguf("mmproj-BF16.gguf", 1)]}
        self.assertEqual(hf.elegir_archivos(info, "gguf", cabe=lambda b: True)["cuantizacion"], "IQ3_S")
        q2 = ["Q2_0/M-Q2_0-00001-of-00002.gguf", "Q2_0/M-Q2_0-00002-of-00002.gguf"]
        for parte in q2:
            r = hf.elegir_archivos(info, "gguf", cabe=lambda b: True, preferido=parte)
            self.assertEqual(r["gguf"], q2[0])
            self.assertEqual(sorted(a for a in r["archivos"] if a.endswith(".gguf")), q2 + ["mmproj-BF16.gguf"])
        with self.assertRaises(ValueError):   # el proyector no es una cuantización: no se adivina cuál
            hf.elegir_archivos(info, "gguf", preferido="mmproj-BF16.gguf")

    def test_gguf_de_un_adaptador_no_es_un_modelo(self):
        info = {"archivos": [_gguf("bonsai2.5-abliterate-lora.gguf", 8_680_584), _gguf("adapter-q8_0.gguf", 9)]}
        with self.assertRaises(ValueError):
            hf.elegir_archivos(info, "gguf")
        info["archivos"].append(_gguf("Flora-7B-Q4_K_M.gguf", 40))   # «Flora» no es «lora»
        self.assertEqual(hf.elegir_archivos(info, "gguf")["gguf"], "Flora-7B-Q4_K_M.gguf")

    def test_gguf_por_partes_carpetas_y_exclusiones(self):
        info = {"archivos": [
            _gguf("Q4_K_M/Modelo-Q4_K_M-00001-of-00002.gguf", 40), _gguf("Q4_K_M/Modelo-Q4_K_M-00002-of-00002.gguf", 30),
            _gguf("UD-Q4_K_XL/Modelo-UD-Q4_K_XL-00001-of-00002.gguf", 41), _gguf("UD-Q4_K_XL/Modelo-UD-Q4_K_XL-00002-of-00002.gguf", 31),
            _gguf("Q8_0/Modelo-Q8_0-00001-of-00003.gguf", 50), _gguf("Q8_0/Modelo-Q8_0-00002-of-00003.gguf", 50),   # incompleto
            _gguf("Modelo-Q6_K-draft.gguf", 5), _gguf("Modelo-dspark-Q4_K_M.gguf", 5), _gguf("imatrix-Q4_K_M.gguf", 5),
            _gguf("mmproj-F16.gguf", 7), _gguf("mmproj-F32.gguf", 14),
            {"ruta": "config.json", "tam": 1, "sha256": None}, {"ruta": "pesos.bin", "tam": 99, "sha256": None},
        ]}
        r = hf.elegir_archivos(info, "gguf")
        self.assertEqual(r["gguf"], "Q4_K_M/Modelo-Q4_K_M-00001-of-00002.gguf")
        self.assertEqual(sorted(a for a in r["archivos"] if a.endswith(".gguf")),
                         ["Q4_K_M/Modelo-Q4_K_M-00001-of-00002.gguf", "Q4_K_M/Modelo-Q4_K_M-00002-of-00002.gguf", "mmproj-F16.gguf"])
        self.assertEqual(r["bytes"], 40 + 30 + 7 + 1)
        self.assertNotIn("pesos.bin", r["archivos"])
        # con holgura total gana Q6_K? no existe completo (solo draft): lo mejor completo es Q4_K_M; Q8_0 está incompleto
        r = hf.elegir_archivos(info, "gguf", cabe=lambda b: True)
        self.assertEqual(r["cuantizacion"], "Q4_K_M")

    def test_gguf_la_pieza_que_acelera_no_es_una_cuantizacion(self):
        """Así publican sus repositorios unsloth, Meta e ISTA: la pieza en Q8_0 junto al modelo en otra cuantización."""
        info = {"archivos": [
            _gguf("Modelo-30B-UD-Q4_K_M.gguf", 180), _gguf("mtp-Modelo-30B-Q8_0.gguf", 12), _gguf("mtp/mtp-Modelo-BF16.gguf", 20),
            _gguf("dflash-Modelo-30B-Q8_0.gguf", 16), _gguf("ngram/Modelo-30B-ngram-Q8_0.gguf", 200),
            _gguf("engram/Modelo-30B-engram-Q8_0.gguf", 200), _gguf("Modelo-30B-MTP.gguf", 14)]}
        for cabe in (None, lambda b: True):
            self.assertEqual(hf.elegir_archivos(info, "gguf", cabe)["gguf"], "Modelo-30B-UD-Q4_K_M.gguf")
        info["archivos"].append(_gguf("Modelo-30B-MTP-Q6_K.gguf", 250))   # el modelo con su cabezal dentro
        self.assertEqual(hf.elegir_archivos(info, "gguf", lambda b: True)["gguf"], "Modelo-30B-MTP-Q6_K.gguf")

    def test_gguf_ud_equivale_a_su_familia_y_va_despues_de_la_estandar(self):
        solo_ud = {"archivos": [_gguf("M-UD-Q4_K_XL.gguf", 10), _gguf("M-UD-Q3_K_XL.gguf", 8), _gguf("M-IQ2_M.gguf", 4)]}
        self.assertEqual(hf.elegir_archivos(solo_ud, "gguf")["cuantizacion"], "UD-Q4_K_XL")
        self.assertEqual(hf.elegir_archivos(solo_ud, "gguf", cabe=lambda b: b <= 9)["cuantizacion"], "UD-Q3_K_XL")
        ambos = {"archivos": solo_ud["archivos"] + [_gguf("M-Q4_K_M.gguf", 11)]}
        self.assertEqual(hf.elegir_archivos(ambos, "gguf")["cuantizacion"], "Q4_K_M")

    def test_gguf_sin_q4_elige_la_mas_cercana_y_sin_cuantizacion_reconocible(self):
        info = {"archivos": [_gguf("M-Q8_0.gguf", 8), _gguf("M-Q6_K.gguf", 6), _gguf("M-BF16.gguf", 16)]}
        self.assertEqual(hf.elegir_archivos(info, "gguf")["cuantizacion"], "Q6_K")
        unico = {"archivos": [_gguf("modelo.gguf", 3)]}
        r = hf.elegir_archivos(unico, "gguf")
        self.assertEqual((r["gguf"], r["cuantizacion"]), ("modelo.gguf", None))
        with self.assertRaises(ValueError):
            hf.elegir_archivos({"archivos": [_gguf("solo-imatrix.gguf", 1), _gguf("mmproj-F16.gguf", 1)]}, "gguf")

    def test_patrones_con_corchetes_se_escapan(self):
        info = {"archivos": [_gguf("Modelo [v2]-Q4_K_M.gguf", 4)]}
        r = hf.elegir_archivos(info, "gguf")
        self.assertIn("Modelo [[]v2]-Q4_K_M.gguf", r["patrones"])
        self.assertEqual(r["archivos"], ["Modelo [v2]-Q4_K_M.gguf"])

    def test_safetensors_lista_blanca(self):
        r = hf.elegir_archivos(self.st, "hf-safetensors")
        self.assertIn("model.safetensors-00001-of-00001.safetensors", r["archivos"])
        for si in ("config.json", "tokenizer.json", "chat_template.jinja", "merges.txt", "README.md", "vocab.json"):
            self.assertIn(si, r["archivos"])
        for no in ("LICENSE", ".gitattributes"):
            self.assertNotIn(no, r["archivos"])
        self.assertIsNone(r["gguf"])
        self.assertIsNone(r["mmproj"])
        self.assertEqual(r["patrones"], hf.PERMITIDOS)

    def test_nunca_pickle_codigo_ni_onnx(self):
        info = {"archivos": [{"ruta": n, "tam": 1, "sha256": None} for n in [
            "a.safetensors", "pytorch_model.bin", "x.pt", "x.pth", "x.ckpt", "x.pkl", "x.pickle", "modeling.py", "m.onnx",
            "onnx/model.onnx_data", "x.h5", "x.msgpack", "tokenizer.model", "tiktoken/tokenizer.model", "t.tiktoken",
            "assets/logo.png", "otro/logo.png", "mtplx_runtime.json", "MTPLX_PACK_MANIFEST.json", "model.qwp",
            "sub/modeling_custom.py", "sub/pesos.bin"]]}
        r = hf.elegir_archivos(info, "mtplx")
        self.assertEqual(sorted(r["archivos"]), sorted([
            "a.safetensors", "tokenizer.model", "tiktoken/tokenizer.model", "t.tiktoken", "assets/logo.png",
            "mtplx_runtime.json", "MTPLX_PACK_MANIFEST.json", "model.qwp"]))

    def test_diffusers_sin_onnx(self):
        r = hf.elegir_archivos(self.sdxl, "imagen-diffusers")
        self.assertIn("model_index.json", r["archivos"])
        self.assertIn("unet/diffusion_pytorch_model.fp16.safetensors", r["archivos"])
        self.assertFalse([a for a in r["archivos"] if "onnx" in a or a.endswith(".png") or a.endswith(".jpg")])

    def test_lista_negra_coincide_con_el_descargador(self):
        modulo = _cargar_modulo("hf_descargar_t", os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "hf_descargar.py"))
        self.assertEqual(modulo.IGNORAR, hf.PROHIBIDOS)


class TestVerificar(unittest.TestCase):
    def test_verificacion_de_blobs_y_symlinks(self):
        with tempfile.TemporaryDirectory() as tmp:
            sha = "b" * 40
            base = os.path.join(tmp, "models--org--repo")
            os.makedirs(os.path.join(base, "blobs"))
            os.makedirs(os.path.join(base, "snapshots", sha))
            bien, mal = b"contenido correcto" * 1000, b"corrupto" * 1000
            sha_bien = hashlib.sha256(bien).hexdigest()
            for nombre, datos in (("blob_bien", bien), ("blob_mal", mal)):
                with open(os.path.join(base, "blobs", nombre), "wb") as f:
                    f.write(datos)
            for nombre, blob in (("bien.safetensors", "blob_bien"), ("mal.safetensors", "blob_mal")):
                os.symlink(os.path.join("..", "..", "blobs", blob), os.path.join(base, "snapshots", sha, nombre))
            with open(os.path.join(base, "snapshots", sha, "config.json"), "w") as f:
                f.write("{}")
            os.symlink(os.path.join("..", "..", "blobs", "no_existe"), os.path.join(base, "snapshots", sha, "roto.safetensors"))
            info = {"archivos": [
                {"ruta": "bien.safetensors", "tam": len(bien), "sha256": sha_bien.upper()},
                {"ruta": "mal.safetensors", "tam": len(mal), "sha256": sha_bien},
                {"ruta": "config.json", "tam": 2, "sha256": None},
                {"ruta": "ausente.safetensors", "tam": 1, "sha256": "0" * 64},      # no descargado: se ignora
            ]}
            problemas = hf.verificar(tmp, "org/repo", sha, info)
            self.assertEqual(len(problemas), 1)
            self.assertIn("mal.safetensors", problemas[0])
            info["archivos"].append({"ruta": "roto.safetensors", "tam": 1, "sha256": "1" * 64})
            self.assertEqual(len(hf.verificar(tmp, "org/repo", sha, info)), 2)
            info["archivos"] = info["archivos"][:1]
            self.assertEqual(hf.verificar(tmp, "org/repo", sha, info), [])

    def test_bytes_descargados_suma_blobs_e_incompletos(self):
        with tempfile.TemporaryDirectory() as tmp:
            self.assertEqual(hf.bytes_descargados(tmp, "org/repo"), 0)
            blobs = os.path.join(tmp, "models--org--repo", "blobs")
            os.makedirs(blobs)
            os.makedirs(os.path.join(blobs, "8f"))
            os.makedirs(os.path.join(tmp, "blobs", "8f"))
            for nombre, n in (("models--org--repo/blobs/a", 100), ("models--org--repo/blobs/b.incomplete", 50),
                              ("models--org--repo/blobs/8f/c", 7), ("blobs/8f/ajeno", 999)):    # el último es de otro repo
                with open(os.path.join(tmp, nombre), "wb") as f:
                    f.write(b"x" * n)
            self.assertEqual(hf.bytes_descargados(tmp, "org/repo"), 157)


# Sustituto de `python -I hf_descargar.py` para probar el proceso aparte sin huggingface_hub ni red: inyecta un
# `huggingface_hub` falso y ejecuta el script real. Deja en `<HF_HUB_CACHE>/registro.json` lo que el hijo recibió.
_FALSO_PYTHON = '''#!{python}
import json, os, runpy, sys, time, types
registro = os.path.join(os.environ["HF_HUB_CACHE"], "registro.json")
entrada = sys.stdin.read()
datos = json.loads(entrada)
with open(registro, "w") as f:
    json.dump({{"argv": sys.argv, "env": dict(os.environ), "entrada": datos}}, f)
sys.stdin = __import__("io").StringIO(entrada)
def snapshot_download(**kw):
    with open(registro + ".llamada", "w") as f:
        json.dump(kw, f)
    repo = kw["repo_id"]
    if repo.endswith("/falla"):
        raise RuntimeError("fallo con clave " + str(kw["token"]))
    if repo.endswith("/lento"):
        time.sleep(60)
    carpeta = os.path.join(kw["cache_dir"], "models--" + repo.replace("/", "--"), "snapshots", kw["revision"])
    os.makedirs(carpeta, exist_ok=True)
    print("ruido de la biblioteca que no debe ensuciar stdout")
    return carpeta
modulo = types.ModuleType("huggingface_hub")
modulo.snapshot_download = snapshot_download
sys.modules["huggingface_hub"] = modulo
runpy.run_path(sys.argv[-1], run_name="__main__")
'''


class TestDescargar(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.nvme = os.path.join(self.tmp.name, "NVME")
        self.cache = os.path.join(self.nvme, "huggingface", "hub")
        os.makedirs(self.cache)
        self.falso = os.path.join(self.tmp.name, "falso-python")
        with open(self.falso, "w") as f:
            f.write(_FALSO_PYTHON.format(python=sys.executable))
        os.chmod(self.falso, os.stat(self.falso).st_mode | stat.S_IXUSR)
        for parche in (mock.patch.object(rutas, "NVME", self.nvme),
                       mock.patch.object(hf, "_python_hf", return_value=self.falso)):
            parche.start()
            self.addCleanup(parche.stop)
        self.sha = "c" * 40

    def registro(self) -> dict:
        with open(os.path.join(self.cache, "registro.json")) as f:
            return json.load(f)

    def test_flujo_correcto_y_secreto_de_la_clave(self):
        ruta = hf.descargar("org/modelo", self.sha, ["*.json", "model.safetensors"], token=TOKEN, cache_dir=self.cache)
        self.assertEqual(ruta, os.path.join(self.cache, "models--org--modelo", "snapshots", self.sha))
        r = self.registro()
        self.assertEqual(r["entrada"], {"repo": "org/modelo", "revision": self.sha, "patrones": ["*.json", "model.safetensors"],
                                         "token": TOKEN, "cache_dir": self.cache})
        self.assertNotIn(TOKEN, " ".join(r["argv"]))                                   # nada en argv
        self.assertEqual(r["argv"][1], "-I")
        self.assertFalse([k for k in r["env"] if "TOKEN" in k.upper() and k != "HF_HUB_DISABLE_IMPLICIT_TOKEN"])
        self.assertNotIn(TOKEN, "".join(f"{k}={v}" for k, v in r["env"].items()))      # ni en el entorno
        for k, v in (("HF_HUB_DISABLE_TELEMETRY", "1"), ("HF_HUB_DISABLE_UPDATE_CHECK", "1"),
                     ("HF_HUB_DISABLE_PROGRESS_BARS", "1"), ("HF_HUB_CACHE", self.cache)):
            self.assertEqual(r["env"].get(k), v)
        self.assertEqual(r["env"]["HF_HUB_DISABLE_SHARED_BLOBS"], "1")
        self.assertEqual(r["env"]["HF_XET_CACHE"], os.path.join(self.nvme, "huggingface", "xet"))
        with open(os.path.join(self.cache, "registro.json.llamada")) as f:
            llamada = json.load(f)
        self.assertNotIn("local_dir", llamada)
        self.assertEqual(llamada["revision"], self.sha)
        self.assertEqual(llamada["allow_patterns"], ["*.json", "model.safetensors"])
        self.assertEqual(llamada["ignore_patterns"], hf.PROHIBIDOS)
        self.assertEqual(llamada["token"], TOKEN)

    def test_sin_token_no_usa_ninguno_guardado(self):
        hf.descargar("org/modelo", self.sha, ["*.json"], cache_dir=self.cache)
        with open(os.path.join(self.cache, "registro.json.llamada")) as f:
            self.assertIs(json.load(f)["token"], False)

    def test_error_del_hijo_no_filtra_la_clave(self):
        with self.assertRaises(hf.ErrorHf) as cm:
            hf.descargar("org/falla", self.sha, ["*.json"], token=TOKEN, cache_dir=self.cache)
        self.assertNotIn(TOKEN, str(cm.exception))
        self.assertIn("fallo con clave ***", str(cm.exception))

    def test_cancelacion_mata_al_hijo_y_avisa(self):
        avisos = []

        def al_progreso(n, total):
            avisos.append(n)
            return True
        with mock.patch.object(hf, "INTERVALO_PROGRESO", 0.2):
            inicio = time.monotonic()
            with self.assertRaises(hf.Cancelado):
                hf.descargar("org/lento", self.sha, ["*.json"], cache_dir=self.cache, al_progreso=al_progreso)
        self.assertLess(time.monotonic() - inicio, 20)
        self.assertEqual(avisos, [0])

    def test_progreso_se_informa_al_terminar(self):
        avisos = []
        # INTERVALO_PROGRESO muy grande: la espera vuelve al terminar el hijo, sin avisos de
        # intervalo — el aviso único verificado es el final («progreso se informa al terminar»).
        with mock.patch.object(hf, "INTERVALO_PROGRESO", 9999):
            hf.descargar("org/modelo", self.sha, ["*.json"], cache_dir=self.cache, al_progreso=lambda n, t: avisos.append(n), total=7)
        self.assertEqual(len(avisos), 1)

    def test_validaciones_previas(self):
        with self.assertRaises(ValueError):
            hf.descargar("org/modelo", "main", ["*.json"], cache_dir=self.cache)            # exige commit fijado
        with self.assertRaises(ValueError):
            hf.descargar("org/modelo", self.sha, [], cache_dir=self.cache)
        with self.assertRaises(ValueError):
            hf.descargar("org/modelo", self.sha, ["*.json"], cache_dir=os.path.expanduser("~/.cache/huggingface/hub"))
        with self.assertRaises(ValueError):
            hf.descargar("org/modelo", self.sha, ["*.json"], token="mal token\n", cache_dir=self.cache)

    def test_sin_nvme_no_descarga(self):
        with mock.patch.object(rutas, "NVME", os.path.join(self.tmp.name, "no-montado")):
            with self.assertRaises(rutas.SinNvme):
                hf.descargar("org/modelo", self.sha, ["*.json"], cache_dir=self.cache)

    def test_el_trabajador_valida_y_traduce_errores_en_proceso(self):
        modulo = _cargar_modulo("hf_descargar_p", os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "hf_descargar.py"))
        llamadas = {}

        def falso(**kw):
            llamadas.update(kw)
            raise type("GatedRepoError", (Exception,), {})(f"401 con {TOKEN}")
        entrada = {"repo": "org/modelo", "revision": self.sha, "patrones": ["*.json"], "token": TOKEN, "cache_dir": self.cache}
        r = modulo.ejecutar(dict(entrada), snapshot_download=falso)
        self.assertFalse(r["ok"])
        self.assertNotIn(TOKEN, r["error"])
        self.assertIn("restringido", r["error"])
        for malo in ({"revision": "main"}, {"repo": "../x/y"}, {"patrones": []}, {"cache_dir": "relativa"}):
            with self.assertRaises(ValueError):
                modulo.ejecutar({**entrada, **malo}, snapshot_download=falso)


@unittest.skipUnless(os.environ.get("GESTOR_PRUEBAS_RED") == "1", "prueba con red: usa GESTOR_PRUEBAS_RED=1")
class TestRed(unittest.TestCase):
    """Contra el Hub real, sin token. Descarga solo un tokenizer.json (13 MB, ningún peso) para comprobar la ruta completa."""

    def test_info_clasificar_y_elegir(self):
        info = hf.info_modelo("Qwen/Qwen3.5-0.8B")
        self.assertRegex(info["sha"], r"^[0-9a-f]{40}$")
        hf.completar_config(info)
        r = hf.clasificar(info)
        self.assertEqual((r["formato"], r["tipo"], r["vision"]), ("hf-safetensors", "chat", True))
        sel = hf.elegir_archivos(info, r["formato"])
        self.assertIn("model.safetensors-00001-of-00001.safetensors", sel["archivos"])
        self.assertIn("config.json", sel["archivos"])
        self.assertGreater(sel["bytes"], 1_700_000_000)
        gguf = hf.info_modelo("unsloth/Qwen3.5-0.8B-GGUF")
        cg = hf.clasificar(gguf)
        self.assertEqual(cg["formato"], "gguf")
        eleccion = hf.elegir_archivos(gguf, "gguf")
        self.assertEqual((eleccion["cuantizacion"], eleccion["mmproj"]), ("Q4_K_M", "mmproj-F16.gguf"))
        self.assertTrue(hf.listar("mlx", "text-generation", limit=3))
        with self.assertRaises(ValueError):
            hf.whoami("hf_" + "x" * 34)

    def test_descarga_real_pequena_y_verificacion(self):
        info = hf.info_modelo("Qwen/Qwen3.5-0.8B")
        base = os.path.join(os.environ.get("GESTOR_TMP_PRUEBAS", rutas.NVME_PRUEBAS), f"t3-{os.getpid()}")       # aquí quedan también xet y assets
        cache = os.path.join(base, "hub")
        self.addCleanup(lambda: __import__("shutil").rmtree(base, ignore_errors=True))
        ruta = hf.descargar("Qwen/Qwen3.5-0.8B", info["sha"], ["tokenizer.json", "config.json"], cache_dir=cache)
        self.assertTrue(os.path.isfile(os.path.join(ruta, "tokenizer.json")))
        self.assertEqual(hf.verificar(cache, "Qwen/Qwen3.5-0.8B", info["sha"], info), [])
        self.assertGreater(hf.bytes_descargados(cache, "Qwen/Qwen3.5-0.8B"), 12_000_000)    # en la carpeta del repo, sin blobs compartidos


if __name__ == "__main__":
    unittest.main()
