"""Pruebas del cliente único de GitHub contra un servidor HTTP local, sin red real:
304 desde caché, límite compartido agotado hasta el reinicio, vía sin API (`ls-remote` y
redirección de `releases/latest`), el token que nunca sale de GitHub y la antigüedad de la caché.
"""

from __future__ import annotations

import io
import json
import os
import shutil
import subprocess
import tempfile
import threading
import time
import unittest
import urllib.error
from http.server import BaseHTTPRequestHandler, HTTPServer
from unittest import mock

from gestor_modelos import cliente_github, motores, rutas
from gestor_modelos.pruebas import _parches_motores as parches_motores


class _Manejador(BaseHTTPRequestHandler):
    def do_GET(self):
        doble = self.server.dobles[0]
        doble.peticiones += 1
        doble.autorizacion = self.headers.get("Authorization")
        if doble.con_304:
            self.send_response(304)
            self.send_header("ETag", doble.etag)
            self.end_headers()
            return
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("ETag", doble.etag)
        self.send_header("X-RateLimit-Remaining", doble.restante)
        self.send_header("X-RateLimit-Reset", str(doble.reset))
        self.end_headers()
        self.wfile.write(doble.cuerpo)

    def log_message(self, *_args):
        pass


class Servidor:
    """Servidor HTTP local que cuenta las peticiones y controla el 304 y el límite."""

    def __init__(self, prueba, caso=None):
        self.peticiones = 0
        self.con_304 = False
        self.restante = "5"
        self.reset = 0
        self.autorizacion = None
        self.etag = 'W/"1"'
        self.cuerpo = json.dumps({"items": ["ok"]}).encode()
        self._servidor = HTTPServer(("127.0.0.1", 0), _Manejador if caso is None else caso)
        self._servidor.dobles = [self]
        self._hilo = threading.Thread(target=self._servidor.serve_forever, daemon=True)
        self._hilo.start()
        prueba.addCleanup(self._hilo.join)
        prueba.addCleanup(self._servidor.server_close)
        prueba.addCleanup(self._servidor.shutdown)

    @property
    def url(self) -> str:
        return f"http://127.0.0.1:{self._servidor.server_address[1]}"

    def __call__(self, peticion, timeout=None):
        self.peticiones += 1
        self.autorizacion = peticion.get_header("Authorization")
        if self.con_304:
            raise urllib.error.HTTPError(peticion.full_url, 304, "Not Modified", {"ETag": self.etag}, None)
        return _Respuesta(self.cuerpo, {"ETag": self.etag,
                                        "X-RateLimit-Remaining": self.restante,
                                        "X-RateLimit-Reset": str(self.reset)})


class _Respuesta:
    """La respuesta de un servidor, como la da `urlopen`."""

    def __init__(self, cuerpo, cabeceras=None):
        self._cuerpo = cuerpo
        self.headers = cabeceras or {}

    def read(self, n=-1):
        return self._cuerpo

    def geturl(self):
        return "http://127.0.0.1/tag/v9.9.9"

    def __enter__(self):
        return self

    def __exit__(self, *args):
        return False


class Prueba(unittest.TestCase):
    def parchear(self, objeto, nombre, valor):
        p = parches_motores.parchear(objeto, nombre, valor)
        p.start()
        self.addCleanup(p.stop)

    def setUp(self):
        self.assertTrue(rutas.aislado(), "esta prueba necesita el aislamiento de pruebas")
        self.dir = tempfile.mkdtemp(dir=rutas.PRUEBA)
        self.addCleanup(shutil.rmtree, self.dir, ignore_errors=True)
        cliente_github._escribir("cache", {})
        cliente_github._escribir("limite", {"restante": 5, "reinicia": 0})
        self.parchear(cliente_github, "_gh", lambda: None)


class TestCacheY304(Prueba):
    def test_las_busquedas_viejas_salen_de_la_cache_y_lo_demas_se_queda(self):
        self.parchear(cliente_github, "obtener_gh", lambda _url: None)
        servidor, dia = Servidor(self), 86400
        ahora = 1_800_000_000.0
        entrada = lambda dias: {"etag": "x", "fecha": ahora - dias * dia, "cuerpo": {}}
        api = cliente_github.API_GITHUB
        cliente_github._escribir("cache", {f"{api}search/repositories?q=vieja": entrada(40),
                                           f"{api}search/repositories?q=reciente": entrada(3),
                                           f"{api}repos/a/b": entrada(400)})
        cliente_github.obtener(f"{api}repos/c/d", abrir=servidor, ahora=ahora)
        self.assertEqual(set(cliente_github._leer("cache")),
                         {f"{api}search/repositories?q=reciente", f"{api}repos/a/b", f"{api}repos/c/d"})

    def test_el_304_se_sirve_desde_cache(self):
        srv = Servidor(self)
        url = "https://api.github.com/repos/x/y/tags"
        datos, antiguedad = cliente_github.obtener_con_antiguedad(url, abrir=srv)
        self.assertEqual(datos["items"], ["ok"])
        self.assertIsNone(antiguedad)
        srv.con_304 = True
        datos, antiguedad = cliente_github.obtener_con_antiguedad(url, abrir=srv, ahora=time.time() + 100)
        self.assertEqual(datos["items"], ["ok"])          # el contenido de la caché
        self.assertAlmostEqual(antiguedad, 100, delta=2)  # con su antigüedad
        self.assertEqual(srv.peticiones, 2)              # el 304 sí se pidió

    def test_cada_url_tiene_su_cache(self):
        srv = Servidor(self)
        cliente_github.obtener(f"https://api.github.com/repos/x/y/tags", abrir=srv)
        cliente_github.obtener(f"https://api.github.com/repos/x/z/tags", abrir=srv)
        self.assertEqual(len(cliente_github._leer("cache")), 2)

    def test_el_token_nunca_sale_de_github(self):
        srv = Servidor(self)
        cliente_github.obtener(f"https://api.github.com/repos/x/y/tags", abrir=srv)
        self.assertIsNone(srv.autorizacion)


class TestLimiteCompartido(Prueba):
    def test_con_remaining_0_no_sale_nada_hasta_el_reset(self):
        srv = Servidor(self)
        srv.restante = "0"
        srv.reset = time.time() + 3600
        url = "https://api.github.com/repos/x/y/tags"
        cliente_github.obtener_con_antiguedad(url, abrir=srv)
        antes = srv.peticiones
        datos, antiguedad = cliente_github.obtener_con_antiguedad(url, abrir=srv, ahora=time.time() + 10)
        self.assertEqual(datos["items"], ["ok"])       # se responde de la caché
        self.assertIsNotNone(antiguedad)
        self.assertEqual(srv.peticiones, antes)        # ninguna petición nueva

    def test_agotado_sin_cache_lanza_limite_con_la_hora_real(self):
        reinicia = time.time() + 3600
        cliente_github._escribir("limite", {"restante": 0, "reinicia": reinicia})
        url = f"https://api.github.com/repos/x/y/tags"
        with self.assertRaises(cliente_github.LimiteAgotado) as lanzado:
            cliente_github.obtener(url)
        hora = time.strftime("%H:%M", time.localtime(reinicia))
        self.assertIn(hora, str(lanzado.exception))

    def test_una_respuesta_html_o_cortada_da_error_claro_en_espanol(self):
        url = "https://api.github.com/repos/x/y/tags"
        cabeceras = {"ETag": 'W/"1"', "X-RateLimit-Remaining": "5", "X-RateLimit-Reset": "0"}

        class _Cortada(_Respuesta):
            def __init__(self, cuerpo):
                super().__init__(cuerpo, cabeceras)
                self.length = 100

        for respuesta, texto in ((_Respuesta(b"<html>Hotel: identificate</html>", cabeceras), "no es JSON"),
                                 (_Cortada(b'{"items": ["ok"'), "llegó cortada: la conexión")):
            with self.subTest(texto=texto):
                with self.assertRaises(cliente_github.ErrorRespuesta) as cm:
                    cliente_github.obtener_con_antiguedad(url, abrir=lambda peticion, timeout=None, r=respuesta: r)
                self.assertIn(texto, str(cm.exception))
                self.assertNotIn("Expecting", str(cm.exception))

    def test_el_limite_con_reloj_atrasado_se_mide_por_la_cabecera_date(self):
        import email.utils
        T = 1_800_000_000.0
        cabeceras = {"ETag": 'W/"1"', "X-RateLimit-Remaining": "0",
                     "X-RateLimit-Reset": str(T + 600),
                     "Date": email.utils.formatdate(T, usegmt=True)}
        cuerpo = json.dumps({"items": ["ok"]}).encode()
        abrir = lambda peticion, timeout=None: _Respuesta(cuerpo, cabeceras)
        url = "https://api.github.com/repos/x/y/tags"
        for desfase in (-7200, 0, 7200):
            with self.subTest(desfase=desfase):
                ahora = T + desfase
                cliente_github._escribir("limite", {})
                cliente_github.obtener_con_antiguedad(url, abrir=abrir, ahora=ahora)
                self.assertIsNotNone(cliente_github._agotado(ahora + 599))
                self.assertIsNone(cliente_github._agotado(ahora + 601))
                self.assertIsNone(cliente_github._agotado(ahora - 60), "el reloj se corrigió: se pregunta otra vez")

    def test_el_reposo_y_un_reinicio_del_mac_cuentan_como_tiempo_pasado(self):
        cabeceras = {"X-RateLimit-Remaining": "0", "X-RateLimit-Reset": str(time.time() + 600)}
        abrir = lambda peticion, timeout=None: _Respuesta(b"{}", cabeceras)
        cliente_github.obtener_con_antiguedad("https://api.github.com/repos/x/y/tags", abrir=abrir)
        self.assertIsNotNone(cliente_github._agotado(time.time()))
        # En reposo el reloj monótono se para, y al reiniciar vuelve a cero: solo la hora dice cuánto ha pasado.
        for monotono in (time.monotonic(), 1.0):
            with mock.patch.object(time, "monotonic", lambda m=monotono: m):
                self.assertIsNone(cliente_github._agotado(time.time() + 601))

    def test_el_limite_es_de_github_no_de_otros_anfitriones(self):
        srv = Servidor(self)
        cliente_github._escribir("limite", {"restante": 0, "reinicia": time.time() + 600})
        datos, antiguedad = cliente_github.obtener_con_antiguedad(f"{srv.url}/pypi/x/json", abrir=srv)
        self.assertEqual(datos["items"], ["ok"])       # PyPI va directo
        self.assertIsNone(antiguedad)
        self.assertEqual(srv.peticiones, 1)


class TestViasSinAPI(Prueba):
    def _repo_etiquetado(self) -> str:
        raiz = os.path.join(self.dir, "repo")
        for orden in (["git", "init", "-q", raiz],
                      ["git", "-C", raiz, "-c", "user.name=prueba", "-c", "user.email=prueba@localhost",
                       "commit", "-q", "--allow-empty", "-m", "primero"]):
            subprocess.run(orden, check=True, capture_output=True)
        subprocess.run(["git", "-C", raiz, "tag", "v1.2.3"], check=True, capture_output=True)
        return raiz

    def test_ls_remote_da_etiquetas_y_commits_sin_api(self):
        raiz = self._repo_etiquetado()
        sha = cliente_github.sha_de_etiqueta(f"file://{raiz}", "v1.2.3")
        self.assertRegex(sha, r"^[0-9a-f]{40}$")
        refs = cliente_github.ls_remote(f"file://{raiz}", "refs/tags/*")
        self.assertIn("refs/tags/v1.2.3", refs)

    def test_una_etiqueta_anotada_sale_una_vez_y_con_su_commit(self):
        raiz = self._repo_etiquetado()
        subprocess.run(["git", "-C", raiz, "-c", "user.name=prueba", "-c", "user.email=prueba@localhost",
                        "tag", "-a", "v1.2.4", "-m", "anotada"], check=True, capture_output=True)
        commit = subprocess.run(["git", "-C", raiz, "rev-parse", "HEAD"], check=True, capture_output=True,
                                text=True).stdout.strip()
        refs = cliente_github.ls_remote(f"file://{raiz}", "refs/tags/*")
        self.assertNotEqual(refs["refs/tags/v1.2.4"], commit)  # el objeto de la etiqueta, no el commit
        with mock.patch.object(cliente_github, "ls_remote", return_value=refs):
            self.assertEqual(motores._etiquetas_repo("org/repo"),
                             [{"name": n, "commit": {"sha": commit}} for n in ("v1.2.3", "v1.2.4")])

    def test_si_git_no_contesta_las_etiquetas_salen_de_la_api(self):
        de_la_api = [{"name": "v1.0.0", "commit": {"sha": "a" * 40}}]
        with mock.patch.object(cliente_github, "ls_remote", side_effect=subprocess.TimeoutExpired("git", 30)), \
                mock.patch.object(cliente_github, "obtener", return_value=de_la_api):
            self.assertEqual(motores._etiquetas_repo("org/repo"), de_la_api)

    def test_sha_de_etiqueta_rechaza_nombres_de_ruta(self):
        with self.assertRaises(ValueError):
            cliente_github.sha_de_etiqueta("org/repo", "../../etc")

    def test_la_ultima_release_va_por_la_redireccion_sin_api(self):
        class _Redirige(BaseHTTPRequestHandler):
            def do_GET(self):
                self.send_response(302)
                self.send_header("Location", "/tag/v9.9.9")
                self.end_headers()

            def log_message(self, *_args):
                pass

        srv = Servidor(self, caso=_Redirige)
        etiqueta = cliente_github.ultima_etiqueta_release("ejemplo/repo", abrir=srv)
        self.assertEqual(etiqueta, "v9.9.9")

    def test_sin_release_publicada_el_404_se_lanza(self):
        def abrir(peticion, timeout=None):
            raise urllib.error.HTTPError(peticion.full_url, 404, "Not Found", {}, None)

        with self.assertRaises(urllib.error.HTTPError):
            cliente_github.ultima_etiqueta_release("ejemplo/repo", abrir=abrir)


class TestConsumidores(Prueba):
    def test_novedades_busca_con_el_cliente_sin_errores(self):
        """La búsqueda de novedades usa el cliente y no revienta el opener."""
        from gestor_modelos import novedades

        srv = Servidor(self)
        srv.cuerpo = json.dumps({"items": [{"full_name": "org/repo", "description": "x", "topics": []}]}).encode()

        class _Doble:
            def open(self, peticion, timeout=None):
                return srv(peticion, timeout=timeout)

        with mock.patch.object(novedades.urllib.request, "build_opener", lambda *a, **k: _Doble()):
            repos, errores = novedades._buscar_github(novedades._get_github, "2026-01-01")
        self.assertEqual(errores, [])
        self.assertTrue(repos)

    def test_novedades_explica_el_portal_en_vez_de_soltar_jsondecodeerror(self):
        from gestor_modelos import novedades

        cabeceras = {"ETag": 'W/"1"', "X-RateLimit-Remaining": "5", "X-RateLimit-Reset": "0"}
        html = _Respuesta(b"<html><body>Hotel: identificate</body></html>", cabeceras)

        class _Doble:
            def open(self, peticion, timeout=None):
                return html

        with mock.patch.object(novedades.urllib.request, "build_opener", lambda *a, **k: _Doble()):
            _, errores = novedades._buscar_github(novedades._get_github, "2026-01-01")
        self.assertTrue(errores)
        self.assertNotIn("JSONDecodeError", " ".join(errores))
        self.assertIn("no es JSON", errores[0])
        self.assertTrue(cliente_github.es_pasajero(cliente_github.ErrorRespuesta("x")))

    def test_novedades_sin_agotado(self):
        from gestor_modelos import novedades

        srv = Servidor(self)
        cliente_github._escribir("limite", {"restante": 0, "reinicia": time.time() + 600})

        class _Doble:
            def open(self, peticion, timeout=None):
                return srv(peticion, timeout=timeout)

        with mock.patch.object(novedades.urllib.request, "build_opener", lambda *a, **k: _Doble()):
            datos = novedades._get_github(f"{srv.url}/search")
        self.assertIn("items", datos)   # el límite no bloquea un anfitrión ajeno

    def test_el_limite_agotado_seDice_con_la_hora(self):
        """La propuesta de instalación dice `red_temporal` con la hora real."""
        from gestor_modelos import instalar_motor

        reinicia = time.time() + 3600

        def fuente(_ident):
            raise cliente_github.LimiteAgotado(reinicia)

        salida = instalar_motor._propuesta_verificada(
            "prueba", {"origen": {"tipo": "github-tag"}}, fuente, None, {})
        self.assertEqual(salida["error"]["codigo"], "red_temporal")
        self.assertIn(time.strftime("%H:%M", time.localtime(reinicia)), salida["error"]["mensaje"])

    def test_reconciliar_convierte_el_limite_en_red_temporal(self):
        from gestor_modelos import motores_reconciliar

        res = motores_reconciliar._red_o_origen(
            {}, None, cliente_github.LimiteAgotado(time.time() + 600))
        self.assertEqual(res["error"]["codigo"], "red_temporal")
        self.assertIn("GitHub limita", res["error"]["mensaje"])

    def test_cada_llamada_antigua_pasa_por_el_cliente(self):
        """Toda construcción de URL de la API pasa por el cliente; nadie usa su propio urlopen para GitHub."""
        backend = os.path.dirname(os.path.dirname(os.path.abspath(cliente_github.__file__)))
        raiz = os.path.dirname(backend)
        fuera = []
        for carpeta, _, nombres in os.walk(backend):
            if "pruebas" in carpeta.split(os.sep) or "rust" in carpeta.split(os.sep):
                continue
            for nombre in nombres:
                if not nombre.endswith((".py",)) and not nombre.startswith(("megakernel", "omp-", "qwegn", "runtimes")):
                    continue
                # base.py localiza `gh` para el cliente: usarlo desde allí sería circular. Consulta pocas
                # direcciones fijas, con su propia caché de 15 minutos, y sin respuesta dice «sin comprobar».
                # busqueda_web.py lleva lo que la persona escribe en el chat: va sin la sesión de `gh` y no se guarda en
                # la caché del cliente, como promete PRIVACY.md.
                if nombre in ("cliente_github.py", "base.py", "busqueda_web.py"):
                    continue
                ruta = os.path.join(carpeta, nombre)
                contenido = open(ruta, encoding="utf-8").read()
                if "api.github.com" in contenido and "cliente_github" not in contenido:
                    fuera.append(os.path.relpath(ruta, raiz))
        self.assertEqual(fuera, [], f"llamadas fuera del cliente: {fuera}")


if __name__ == "__main__":
    unittest.main()