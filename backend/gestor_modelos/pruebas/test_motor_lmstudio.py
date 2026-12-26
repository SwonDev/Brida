"""LM Studio (Bionic) como motor externo secundario soportado.

Cubres tres capas: la detección y el estado en español (con un servidor falso
compatible con OpenAI en loopback, nunca el LM Studio real), la fila de `motores`
y las entradas de `mcode-catalogo`, y el reenvío de `mcode-servidor` sin arrancar
nada.

La comprobación de seguridad es explícita: ningún camino ejecuta `lms`, abre la
aplicación ni lanza un proceso. La apertura de LM Studio es solo el botón de la
app (Swift), fuera de este backend.
"""

from __future__ import annotations

import ast
import contextlib
import json
import os
import plistlib
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from unittest import mock

from gestor_modelos import lmstudio, motores, rutas
from gestor_modelos import estado_sistema as sistema

LIB = Path(__file__).resolve().parents[2]
from gestor_modelos.pruebas import entorno  # noqa: E402
BIN = (LIB.parent / "bin") if (LIB.parent / "bin").is_dir() else (LIB / "bin")
SERVER = BIN / "mcode-servidor"
CATALOGO = BIN / "mcode-catalogo"


def _raiz_tmp() -> str:
    os.makedirs(rutas.NVME_PRUEBAS, exist_ok=True)
    return rutas.NVME_PRUEBAS


def _puerto_libre() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def _terminar(proceso: subprocess.Popen) -> None:
    """Limpieza de los procesos de prueba: nunca deja un `sleep` huérfano."""
    if proceso.poll() is None:
        proceso.kill()
    with contextlib.suppress(subprocess.TimeoutExpired, ChildProcessError):
        proceso.wait(timeout=5)


def _parada_real():
    """`parar_backend` del servidor tal cual está en el árbol, sin dobles."""
    metodo = entorno.nodo_servidor("parar_backend", metodo=True)
    vivo = entorno.nodo_servidor("proceso_vivo")
    modulo = ast.Module(body=[vivo, metodo], type_ignores=[])
    ast.fix_missing_locations(modulo)
    espacio = {
        "log": lambda *a, **k: None,
        "os": os,
        "signal": signal,
        "time": time,
        "_contexto": mock.Mock(PUERTO_BACKEND=8791),
    }
    exec(compile(modulo, "mcode-servidor", "exec"), espacio)  # noqa: S102  # código del propio árbol
    return espacio["parar_backend"]


class _ServidorFalso:
    """Servidor OpenAI mínimo en loopback: `/v1/models` y `/v1/chat/completions`."""

    def __init__(self, modelos, codigo: int = 200, cuerpo_invalido: bool = False):
        self.modelos = list(modelos)
        self.codigo = codigo
        self.cuerpo_invalido = cuerpo_invalido
        self.peticiones: list[str] = []
        falso = self

        class Manejador(BaseHTTPRequestHandler):
            def _responder(self, codigo, datos):
                self.send_response(codigo)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(datos)))
                self.end_headers()
                self.wfile.write(datos)

            def do_GET(self):  # noqa: N802
                falso.peticiones.append("GET " + self.path)
                if not self.path.split("?")[0].startswith("/v1/models"):
                    return self._responder(404, b"{}")
                if falso.codigo != 200:
                    return self._responder(falso.codigo, b'{"error":"fallo"}')
                if falso.cuerpo_invalido:
                    return self._responder(200, b"no es json")
                cuerpo = json.dumps(
                    {
                        "object": "list",
                        "data": [
                            {"id": i, "object": "model", "owned_by": "lmstudio"}
                            for i in falso.modelos
                        ],
                    }
                ).encode()
                return self._responder(200, cuerpo)

            def do_POST(self):  # noqa: N802
                falso.peticiones.append("POST " + self.path)
                largo = int(self.headers.get("Content-Length") or 0)
                self.rfile.read(largo)
                if self.path.startswith("/v1/chat/completions"):
                    cuerpo = json.dumps(
                        {
                            "id": "chatcmpl-falso",
                            "object": "chat.completion",
                            "choices": [
                                {
                                    "index": 0,
                                    "message": {"role": "assistant", "content": "hola"},
                                }
                            ],
                        }
                    ).encode()
                    return self._responder(200, cuerpo)
                return self._responder(404, b"{}")

            def log_message(self, *args):  # silencio: ni una línea por petición
                return

        self.httpd = ThreadingHTTPServer(("127.0.0.1", 0), Manejador)
        self.puerto = self.httpd.server_address[1]
        self.hilo = threading.Thread(target=self.httpd.serve_forever, daemon=True)

    def __enter__(self):
        self.hilo.start()
        return self

    def __exit__(self, *exc):
        self.httpd.shutdown()
        self.httpd.server_close()
        self.hilo.join(timeout=5)
        return False


def _arbol(
    raiz: str | None = None, *, modelos=None, puerto=None, apps=True, version="0.9.9"
):
    """Instalación falsa de LM Studio: estado, app, plist y carpeta de modelos."""
    base = Path(raiz or tempfile.mkdtemp(prefix="lmstudio-", dir=_raiz_tmp()))
    interno = base / ".internal"
    interno.mkdir(parents=True, exist_ok=True)
    puerto = puerto if puerto is not None else _puerto_libre()
    (interno / "http-server-config.json").write_text(
        json.dumps({"port": puerto, "networkInterface": "0.0.0.0"}), encoding="utf-8"
    )
    modelos_dir = base / "modelos-reales"
    modelos_dir.mkdir(exist_ok=True)
    enlace = base / "models"
    if not enlace.exists():
        os.symlink(modelos_dir, enlace)
    app = None
    if apps:
        app = base / "Bionic.app"
        ejecutable = app / "Contents" / "MacOS" / "Bionic"
        ejecutable.parent.mkdir(parents=True, exist_ok=True)
        ejecutable.write_bytes(b"#!/bin/sh\n")
        with open(app / "Contents" / "Info.plist", "wb") as fh:
            plistlib.dump(
                {
                    "CFBundleShortVersionString": version,
                    "CFBundleIdentifier": "ai.lmstudio.app",
                },
                fh,
            )
        (interno / "app-install-location.json").write_text(
            json.dumps({"path": str(ejecutable)}), encoding="utf-8"
        )
    return base, modelos_dir, app, puerto


class TestDeteccion(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="lmstudio-det-", dir=_raiz_tmp()))
        self.addCleanup(shutil.rmtree, self.tmp, True)

    def test_instalado_por_carpeta_y_por_app(self):
        raiz = self.tmp / "solo-carpeta"
        (raiz / ".internal").mkdir(parents=True)
        self.assertTrue(lmstudio.instalado(str(raiz)))
        with mock.patch.object(lmstudio, "APPS_CONOCIDAS", ()):
            self.assertIsNone(lmstudio.app_instalada(str(raiz)))
            self.assertFalse(lmstudio.instalado(str(self.tmp / "no-existe")))

    def test_puerto_lee_config_y_cae_al_de_por_defecto(self):
        raiz = self.tmp / "cfg"
        (raiz / ".internal").mkdir(parents=True)
        (raiz / ".internal" / "http-server-config.json").write_text(
            '{"port": 13456}', encoding="utf-8"
        )
        self.assertEqual(lmstudio.puerto_servidor(str(raiz)), 13456)
        (raiz / ".internal" / "http-server-config.json").write_text(
            '{"port": 70}', encoding="utf-8"
        )
        self.assertEqual(lmstudio.puerto_servidor(str(raiz)), 1234)
        (raiz / ".internal" / "http-server-config.json").write_text(
            "roto", encoding="utf-8"
        )
        self.assertEqual(lmstudio.puerto_servidor(str(raiz)), 1234)

    def test_version_del_bundle(self):
        base, _, app, _ = _arbol(str(self.tmp / "app"), version="0.3.31")
        self.assertEqual(os.path.realpath(str(app)), lmstudio.app_instalada(str(base)))
        self.assertEqual(lmstudio.version(None, str(base)), "0.3.31")

    def test_carpeta_de_modelos_sigue_el_enlace(self):
        base, modelos, _, _ = _arbol(str(self.tmp / "modelos"))
        self.assertEqual(
            os.path.realpath(str(modelos)), lmstudio.resuelve_modelos(str(base))["ruta"]
        )

    def test_carpeta_de_modelos_configurada(self):
        base, _, _, _ = _arbol(str(self.tmp / "propia"), apps=False)
        propia = self.tmp / "otra-carpeta"
        propia.mkdir()
        (base / ".internal" / "models-dir.json").write_text(
            json.dumps({"path": str(propia)}), encoding="utf-8"
        )
        self.assertEqual(
            os.path.realpath(str(propia)), lmstudio.resuelve_modelos(str(base))["ruta"]
        )

    def test_troncal_y_disco_interno(self):
        base, modelos, _, _ = _arbol(str(self.tmp / "troncal"))
        self.assertTrue(lmstudio.en_troncal(str(modelos), str(base)))
        fuera = self.tmp / "mac" / "models"
        fuera.mkdir(parents=True)
        self.assertFalse(lmstudio.en_troncal(str(fuera), str(base)))

    def test_sin_troncal_configurada_no_inventa_ruta_personal(self):
        with mock.patch.object(rutas, "NVME", None):
            self.assertFalse(lmstudio.en_troncal(str(self.tmp), None))
        fuente = Path(lmstudio.__file__).read_text(encoding="utf-8")
        self.assertNotIn('"/Volumes/', fuente)


class TestResuelveModelos(unittest.TestCase):
    """La ruta de modelos se resuelve una sola vez, con sus avisos."""

    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="lmstudio-res-", dir=_raiz_tmp()))
        self.addCleanup(shutil.rmtree, self.tmp, True)

    def test_predeterminada_sigue_el_enlace(self):
        base, modelos, _, _ = _arbol(str(self.tmp / "def"))
        r = lmstudio.resuelve_modelos(str(base))
        self.assertEqual(r["ruta"], os.path.realpath(str(modelos)))
        self.assertEqual(r["fuente"], "predeterminada")
        self.assertIsNone(r["aviso"])
        self.assertFalse(r["enlace_colgante"])

    def test_configurada_con_los_dos_nombres_json(self):
        for nombre in ("models-dir.json", "models_dir.json"):
            base, _, _, _ = _arbol(str(self.tmp / nombre.replace(".", "-")), apps=False)
            propia = self.tmp / ("propia-" + nombre.replace(".", "-"))
            propia.mkdir()
            (base / ".internal" / nombre).write_text(
                json.dumps({"path": str(propia)}), encoding="utf-8"
            )
            r = lmstudio.resuelve_modelos(str(base))
            self.assertEqual(r["ruta"], os.path.realpath(str(propia)))
            self.assertEqual(r["fuente"], "configurada")
            self.assertIsNone(r["aviso"])
            self.assertFalse(r["enlace_colgante"])

    def test_configurada_con_claves_alternativas(self):
        for clave in ("ruta", "models_dir"):
            base, _, _, _ = _arbol(str(self.tmp / ("clave-" + clave)), apps=False)
            propia = self.tmp / ("otra-" + clave)
            propia.mkdir()
            (base / ".internal" / "models-dir.json").write_text(
                json.dumps({clave: str(propia)}), encoding="utf-8"
            )
            r = lmstudio.resuelve_modelos(str(base))
            self.assertEqual(r["fuente"], "configurada")
            self.assertEqual(r["ruta"], os.path.realpath(str(propia)))
            self.assertIsNone(r["aviso"])

    def test_configurada_con_guisapo_se_expande_contra_la_casa_del_proceso(self):
        """`~` se expande contra la casa del proceso (aquí, self.tmp), nunca contra la
        real; sin expanduser esta prueba falla."""
        base, _, _, _ = _arbol(str(self.tmp / "guisapo"), apps=False)
        propia = self.tmp / "carpeta-guisapo"
        propia.mkdir()
        (base / ".internal" / "models-dir.json").write_text(
            json.dumps({"path": "~/carpeta-guisapo"}), encoding="utf-8"
        )
        with mock.patch.dict(os.environ, {"HOME": str(self.tmp)}):
            r = lmstudio.resuelve_modelos(str(base))
        self.assertEqual(r["fuente"], "configurada")
        self.assertEqual(r["ruta"], os.path.realpath(str(propia)))
        self.assertIsNone(r["aviso"])
        self.assertFalse(r["enlace_colgante"])

    def test_formato_invalido_avisa_y_cae_a_predeterminada(self):
        casos = ("{no json", '["lista"]', "{}", '{"path": "  "}', '{"path": 123}')
        for i, crudo in enumerate(casos):
            base, modelos, _, _ = _arbol(str(self.tmp / f"roto-{i}"), apps=False)
            (base / ".internal" / "models-dir.json").write_text(crudo, encoding="utf-8")
            r = lmstudio.resuelve_modelos(str(base))
            self.assertEqual(r["fuente"], "predeterminada")
            self.assertEqual(r["ruta"], os.path.realpath(str(modelos)))
            self.assertIn("cambió el formato", r["aviso"])
            self.assertFalse(r["enlace_colgante"])

    def test_archivo_roto_con_el_otro_valido_usa_el_valido(self):
        base, _, _, _ = _arbol(str(self.tmp / "mixto"), apps=False)
        propia = self.tmp / "mixta"
        propia.mkdir()
        (base / ".internal" / "models-dir.json").write_text("{roto", encoding="utf-8")
        (base / ".internal" / "models_dir.json").write_text(
            json.dumps({"path": str(propia)}), encoding="utf-8"
        )
        r = lmstudio.resuelve_modelos(str(base))
        self.assertEqual(r["fuente"], "configurada")
        self.assertEqual(r["ruta"], os.path.realpath(str(propia)))
        self.assertIsNone(r["aviso"])

    def test_enlace_colgante_configurado_se_informa(self):
        base, _, _, _ = _arbol(str(self.tmp / "colgante"), apps=False)
        enlace = self.tmp / "enlace-colgante"
        os.symlink(str(self.tmp / "destino-que-no-existe"), str(enlace))
        (base / ".internal" / "models-dir.json").write_text(
            json.dumps({"path": str(enlace)}), encoding="utf-8"
        )
        r = lmstudio.resuelve_modelos(str(base))
        self.assertEqual(r["fuente"], "configurada")
        self.assertTrue(r["enlace_colgante"])
        self.assertIn("enlace colgante", r["aviso"])

    def test_enlace_colgante_predeterminado_se_informa(self):
        base = self.tmp / "colgante-def"
        (base / ".internal").mkdir(parents=True)
        os.symlink(str(self.tmp / "nada"), str(base / "models"))
        r = lmstudio.resuelve_modelos(str(base))
        self.assertEqual(r["fuente"], "predeterminada")
        self.assertTrue(r["enlace_colgante"])
        self.assertIn("enlace colgante", r["aviso"])

    def test_estado_y_fila_llevan_el_aviso_de_formato(self):
        base, _, _, _ = _arbol(str(self.tmp / "aviso"), apps=False)
        (base / ".internal" / "models-dir.json").write_text("{roto", encoding="utf-8")
        detalle = lmstudio.estado(
            raiz=str(base), detectar_instalado=True, pedir=lambda _url: {"data": []}
        )
        self.assertEqual(detalle["modelos_dir_fuente"], "predeterminada")
        self.assertIn("cambió el formato", detalle["aviso_configuracion"])
        fila = lmstudio.fila(detalle)
        self.assertIsNotNone(fila)
        self.assertIn("cambió el formato", fila["aviso_configuracion"])

    def test_estado_sin_avisos_cuando_la_configuración_es_sana(self):
        base, _, _, _ = _arbol(str(self.tmp / "sano"))
        detalle = lmstudio.estado(
            raiz=str(base), detectar_instalado=True, pedir=lambda _url: {"data": []}
        )
        self.assertEqual(detalle["modelos_dir_fuente"], "predeterminada")
        self.assertIsNone(detalle["aviso_configuracion"])
        fila = lmstudio.fila(detalle)
        self.assertIsNone(fila["aviso_configuracion"])


class TestEstado(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="lmstudio-est-", dir=_raiz_tmp()))
        self.addCleanup(shutil.rmtree, self.tmp, True)

    def test_no_instalado_no_toca_la_red(self):
        def pedir(_url):  # nunca debería llamarse
            raise AssertionError("no se consulta un LM Studio que no está instalado")

        detalle = lmstudio.estado(
            raiz=str(self.tmp / "nada"),
            pedir=pedir,
            troncal=str(self.tmp),
            detectar_instalado=False,
        )
        self.assertFalse(detalle["instalado"])
        self.assertEqual(detalle["estado"], "no instalado")
        self.assertIsNone(lmstudio.fila(detalle))

    def test_apagado_en_espanol(self):
        base, _, _, _ = _arbol(str(self.tmp / "apagado"), puerto=_puerto_libre())
        detalle = lmstudio.estado(raiz=str(base), troncal=str(self.tmp))
        self.assertEqual(detalle["estado"], "apagado")
        self.assertIn("no lo arranca por su cuenta", detalle["mensaje"])
        fila = lmstudio.fila(detalle)
        self.assertEqual(fila["estado"], "apagado")
        self.assertTrue(fila["externo"])
        # Sin prioridad fija por debajo del resto.
        self.assertNotEqual(fila.get("prioridad"), "ultima")
        self.assertFalse(fila["instalable"])
        self.assertFalse(fila["abrir_app"] is None)

    def test_en_marcha_lista_los_modelos(self):
        with _ServidorFalso(["qwen/qwen3-8b", "lmstudio-community/Mistral-7B"]) as srv:
            base, _, app, _ = _arbol(str(self.tmp / "marcha"), puerto=srv.puerto)
            detalle = lmstudio.estado(raiz=str(base), troncal=str(self.tmp))
        self.assertEqual(detalle["estado"], "en marcha")
        self.assertEqual(
            detalle["modelos"], ["lmstudio-community/Mistral-7B", "qwen/qwen3-8b"]
        )
        self.assertIn("2 modelos disponibles", detalle["mensaje"])
        fila = lmstudio.fila(detalle, ahora="2026-12-03T10:00:00+00:00")
        self.assertEqual(fila["modelos_compatibles"], detalle["modelos"])
        self.assertEqual(fila["comprobado"], "2026-12-03T10:00:00+00:00")
        self.assertEqual(os.path.realpath(str(app)), fila["app_ruta"])

    def test_sin_modelos(self):
        with _ServidorFalso([]) as srv:
            base, _, _, _ = _arbol(str(self.tmp / "vacio"), puerto=srv.puerto)
            detalle = lmstudio.estado(raiz=str(base), troncal=str(self.tmp))
        self.assertEqual(detalle["estado"], "sin modelos")
        self.assertEqual(detalle["modelos"], [])
        self.assertIn("no tiene ningún modelo", detalle["mensaje"])

    def test_error_de_conexion_http(self):
        with _ServidorFalso([], codigo=500) as srv:
            base, _, _, _ = _arbol(str(self.tmp / "error"), puerto=srv.puerto)
            detalle = lmstudio.estado(raiz=str(base), troncal=str(self.tmp))
        self.assertEqual(detalle["estado"], "error de conexión")
        self.assertIn("HTTP 500", detalle["mensaje"])

    def test_error_de_conexion_json(self):
        with _ServidorFalso([], cuerpo_invalido=True) as srv:
            base, _, _, _ = _arbol(str(self.tmp / "json"), puerto=srv.puerto)
            detalle = lmstudio.estado(raiz=str(base), troncal=str(self.tmp))
        self.assertEqual(detalle["estado"], "error de conexión")
        self.assertIn("no es JSON", detalle["mensaje"])

    def test_estado_http_desconocido_es_error(self):
        """BAJA: un `status` ausente no se da por bueno."""

        class Respuesta:
            def __enter__(self):
                return self

            def __exit__(self, *exc):
                return False

            def read(self, _limite):
                return b'{"data": []}'

        base, _, _, _ = _arbol(str(self.tmp / "sin-status"), puerto=_puerto_libre())
        with mock.patch.object(
            lmstudio.urllib.request, "urlopen", return_value=Respuesta()
        ):
            detalle = lmstudio.estado(raiz=str(base), troncal=str(self.tmp))
        self.assertEqual(detalle["estado"], "error de conexión")
        self.assertIn("no informó del estado HTTP", detalle["mensaje"])

    def test_ids_inseguros_se_descartan(self):
        class Pedir:
            def __call__(self, _url):
                return {
                    "data": [
                        {"id": "bien"},
                        {"id": " "},
                        {"id": 7},
                        "malo",
                        {"id": "bien"},
                    ]
                }

        self.assertEqual(lmstudio.modelos(pedir=Pedir()), ["bien"])

    def test_aviso_de_disco_interno_solo_fuera_de_troncal(self):
        base, _, _, _ = _arbol(str(self.tmp / "disco"), puerto=_puerto_libre())
        detalle = dict(
            lmstudio.estado(raiz=str(base), troncal=str(base / "otro-sitio"))
        )
        aviso = lmstudio.aviso_almacenamiento(detalle)
        self.assertIn("disco interno", aviso)
        troncal = str(Path(detalle["modelos_dir"]).parent)
        self.assertIsNone(
            lmstudio.aviso_almacenamiento({**detalle, "en_troncal": True})
        )
        self.assertTrue(troncal)


class TestCatalogo(unittest.TestCase):
    def test_entradas_externas_y_prioridad_local(self):
        detalle = {
            "instalado": True,
            "estado": "en marcha",
            "puerto": 12345,
            "modelos": ["nuevo/modelo", "repetido/modelo"],
            "modelos_dir": "/tmp/x",
            "en_troncal": True,
            "app": None,
            "version": None,
            "mensaje": "",
        }
        entradas = lmstudio.entradas_catalogo(
            detalle=detalle, catalogo={"repetido/modelo": {"motor": "llamacpp"}}
        )
        self.assertEqual(set(entradas), {"nuevo/modelo"})
        entrada = entradas["nuevo/modelo"]
        self.assertEqual(
            (entrada["motor"], entrada["proxy_externo"], entrada["puerto_proxy"]),
            ("lmstudio", True, 12345),
        )
        self.assertEqual(entrada["contexto"], 32768)

    def test_sin_servidor_no_publica_nada(self):
        self.assertEqual(
            lmstudio.entradas_catalogo(
                detalle={
                    "instalado": True,
                    "estado": "apagado",
                    "modelos": ["x"],
                    "puerto": 1234,
                }
            ),
            {},
        )
        self.assertEqual(
            lmstudio.entradas_catalogo(
                detalle={"instalado": False, "estado": "no instalado"}
            ),
            {},
        )

    def test_mcode_catalogo_publica_los_modelos_externos(self):
        """Vía real: el `mcode-catalogo` del árbol añade los modelos de LM Studio al JSON."""
        if not CATALOGO.is_file():
            self.skipTest(f"no está {CATALOGO}")
        with _ServidorFalso(["publisher/modelo-externo"]) as srv:
            casa = self._casa(srv.puerto)
            salida = casa / "catalogo.json"
            (casa / "sandbox").mkdir(exist_ok=True)
            env = entorno.entorno_aislado(sandbox=str(casa / "sandbox"), HOME=str(casa), MODELOS_CATALOGO_SALIDA=str(salida), MODELOS_OVERRIDES=str(casa / "sin-overrides.json"), MODELOS_SERVICIOS=str(casa / "sin-servicios.json"), LMSTUDIO_HOME=str(casa / "lmstudio"), PYTHONDONTWRITEBYTECODE="1")
            proceso = subprocess.run(
                [sys.executable, str(CATALOGO), "--ver"],
                env=env,
                capture_output=True,
                text=True,
                timeout=60,
            )
        self.assertEqual(proceso.returncode, 0, proceso.stderr)
        self.assertIn("publisher/modelo-externo", proceso.stdout)
        self.assertRegex(proceso.stdout, r"publisher/modelo-externo\s+lmstudio")

    def _casa(self, puerto: int) -> Path:
        casa = Path(tempfile.mkdtemp(prefix="lmstudio-casa-", dir=_raiz_tmp()))
        self.addCleanup(shutil.rmtree, casa, True)
        _arbol(str(casa / "lmstudio"), puerto=puerto)
        return casa


class TestSinProcesos(unittest.TestCase):
    def test_ningun_camino_ejecuta_lms_ni_open_a(self):
        fuente = Path(lmstudio.__file__).read_text(encoding="utf-8")
        self.assertNotIn("subprocess", fuente)
        self.assertNotIn("os.system", fuente)
        self.assertNotIn("os.exec", fuente)
        self.assertNotIn("open -a", fuente)

        with _ServidorFalso(["modelo"]) as srv:
            segun = tempfile.mkdtemp(prefix="lmstudio-seg-", dir=_raiz_tmp())
            self.addCleanup(shutil.rmtree, segun, True)
            base, _, _, _ = _arbol(segun, puerto=srv.puerto)
            defensa = AssertionError("LM Studio no debe ejecutar procesos")
            with (
                mock.patch("subprocess.run", side_effect=defensa),
                mock.patch("subprocess.Popen", side_effect=defensa),
                mock.patch("os.system", side_effect=defensa),
            ):
                detalle = lmstudio.estado(raiz=str(base), troncal=str(base))
                lmstudio.fila(detalle)
                lmstudio.entradas_catalogo(detalle=detalle)
                lmstudio.app_instalada(str(base))
                lmstudio.resuelve_modelos(str(base))

    def test_el_proxy_externo_no_arranca_ni_usa_launchd(self):
        if not SERVER.is_file():
            self.skipTest(f"no está {SERVER}")
        funcion = entorno.nodo_servidor("_usar_proxy_externo", metodo=True)
        texto = ast.unparse(funcion)
        for prohibido in (
            "launchctl",
            "Popen",
            "subprocess",
            "kickstart",
            "popen_backend",
        ):
            self.assertNotIn(prohibido, texto)


class TestServidorProxy(unittest.TestCase):
    def _gestor(self):
        return mock.Mock(
            backend_pid=None,
            backend_externo=False,
            backend_modelo=None,
            puerto_activo=8791,
            backend_etiqueta=None,
            catalogo={},
            salud_backend=lambda **kw: False,
            parar_backend=lambda: True,
            _arrancar=lambda ident, spec: True,
            log=lambda *a, **k: None,
        )

    def _metodo(self):
        funcion = entorno.nodo_servidor("_usar_proxy_externo", metodo=True)
        modulo = ast.Module(body=[funcion], type_ignores=[])
        ast.fix_missing_locations(modulo)
        espacio = {
            "log": lambda *a, **k: None,
            "modalidades": __import__(
                "gestor_modelos.modalidades", fromlist=["ruta_salud"]
            ),
            "_contexto": mock.Mock(PUERTO_BACKEND=8791),
        }
        exec(compile(modulo, "mcode-servidor", "exec"), espacio)  # noqa: S102  # código del propio árbol
        return espacio["_usar_proxy_externo"]

    def test_apagado_avisa_sin_arrancar(self):
        gestor = self._gestor()
        gestor.backend_pid = 4242
        gestor.backend_modelo = "propio"
        gestor.backend_etiqueta = "llamacpp"
        gestor.parar_backend = mock.Mock(return_value=True)
        ok, motivo = self._metodo()(gestor, "modelo", {"puerto_proxy": 39999})
        self.assertFalse(ok)
        self.assertIn("está apagado", motivo)
        self.assertIn("no lo arranca", motivo)
        self.assertFalse(gestor.backend_externo)
        # MEDIA: no se toca el backend propio antes de saber si LM Studio responde.
        self.assertEqual(gestor.backend_pid, 4242)
        self.assertEqual(gestor.backend_modelo, "propio")
        self.assertEqual(gestor.puerto_activo, 8791)
        gestor.parar_backend.assert_not_called()

    def test_fallo_a_mitad_restaura_el_backend_propio(self):
        gestor = self._gestor()
        gestor.backend_pid = 4242
        gestor.backend_modelo = "propio"
        gestor.backend_etiqueta = "llamacpp"
        gestor.catalogo = {"propio": {"motor": "llamacpp"}}
        respuestas = iter([True, False])
        paradas = []

        def salud(**kw):
            return next(respuestas, False)

        def parar():
            paradas.append("parar")
            gestor.backend_pid = None
            gestor.backend_modelo = None
            return True

        gestor.salud_backend = salud
        gestor.parar_backend = parar
        reanudados = []
        gestor._arrancar = lambda ident, spec: reanudados.append((ident, spec)) or True

        ok, motivo = self._metodo()(gestor, "modelo", {"puerto_proxy": 4321})
        self.assertFalse(ok)
        self.assertIn("ha vuelto al motor", motivo)
        self.assertFalse(gestor.backend_externo)
        self.assertEqual(gestor.backend_modelo, "propio")
        self.assertEqual(gestor.puerto_activo, 8791)
        # LM Studio confirmó, se paró el propio y LM Studio cayó después: se relanza el propio.
        self.assertEqual(paradas, ["parar"])
        self.assertEqual(reanudados, [("propio", {"motor": "llamacpp"})])

    def test_para_el_propio_solo_tras_confirmar_el_externo(self):
        gestor = self._gestor()
        gestor.backend_pid = 4242
        gestor.backend_modelo = "propio"
        gestor.backend_etiqueta = "llamacpp"
        gestor.catalogo = {"propio": {"motor": "llamacpp"}}
        eventos = []

        def salud(**kw):
            eventos.append("salud")
            return True

        def parar():
            eventos.append("parar")
            gestor.backend_pid = None
            gestor.backend_modelo = None
            return True

        gestor.salud_backend = salud
        gestor.parar_backend = parar

        ok, _ = self._metodo()(gestor, "modelo", {"puerto_proxy": 4321})
        self.assertTrue(ok)
        # Comprobación previa de LM Studio, parada del propio y última comprobación.
        self.assertEqual(eventos, ["salud", "parar", "salud"])
        self.assertTrue(gestor.backend_externo)
        self.assertEqual(gestor.backend_modelo, "modelo")
        self.assertEqual(gestor.puerto_activo, 4321)

    def test_la_parada_real_mata_el_propio_y_no_queda_huerfano(self):
        """Usa el `parar_backend` del servidor, no un doble, sobre un `sleep` como backend propio.

        Con el orden de antes, `parar_backend` salía sin matar (backend_externo ya era True) y el
        proceso quedaba vivo. El `sleep` tiene su propio límite de vida (60 s) y la parada real
        tiene SIGKILL como último recurso, así que el test no puede colgarse.
        """
        proceso = subprocess.Popen(["sleep", "60"])
        self.addCleanup(_terminar, proceso)
        gestor = self._gestor()
        gestor.backend_pid = proceso.pid
        gestor.backend_modelo = "propio"
        gestor.backend_etiqueta = "llamacpp"
        gestor.catalogo = {"propio": {"motor": "llamacpp"}}
        gestor.salud_backend = lambda **kw: True
        gestor._olvidar_backend = lambda: setattr(gestor, "backend_pid", None)
        gestor.parar_backend = lambda espera=8: _parada_real()(gestor, espera)

        ok, motivo = self._metodo()(gestor, "modelo", {"puerto_proxy": 4321})

        self.assertTrue(ok, motivo)
        self.assertIsNone(gestor.backend_pid)
        self.assertTrue(gestor.backend_externo)
        self.assertEqual(gestor.puerto_activo, 4321)
        try:
            os.kill(proceso.pid, 0)
        except ProcessLookupError:
            return
        self.fail("el backend propio sigue vivo tras reenviar a LM Studio")

    def test_en_marcha_reenvia(self):
        with _ServidorFalso(["modelo"]) as srv:
            gestor = self._gestor()
            gestor.salud_backend = lambda **kw: kw.get("ruta") == "/v1/models"
            ok, motivo = self._metodo()(gestor, "modelo", {"puerto_proxy": srv.puerto})
        self.assertTrue(ok, motivo)
        self.assertTrue(gestor.backend_externo)
        self.assertEqual(gestor.puerto_activo, srv.puerto)

    def test_puerto_proxy_manda_en_el_enrutado(self):
        funcion = entorno.nodo_servidor("puerto_de_modelo")
        modulo = ast.Module(body=[funcion], type_ignores=[])
        ast.fix_missing_locations(modulo)
        espacio = {
            "gestor": mock.Mock(
                catalogo={"m": {"puerto_proxy": 4321}}, puerto_activo=8791
            )
        }
        exec(compile(modulo, "mcode-servidor", "exec"), espacio)  # noqa: S102  # código del propio árbol
        self.assertEqual(espacio["puerto_de_modelo"]("m"), 4321)
        self.assertEqual(espacio["puerto_de_modelo"]("otro"), 8791)

    def test_id_con_barra_solo_se_recorta_si_no_esta(self):
        funcion = entorno.nodo_servidor("ident_de_modelo")
        modulo = ast.Module(body=[funcion], type_ignores=[])
        ast.fix_missing_locations(modulo)
        espacio = {}
        exec(compile(modulo, "mcode-servidor", "exec"), espacio)  # noqa: S102  # código del propio árbol
        ident = espacio["ident_de_modelo"]
        self.assertEqual(
            ident("publisher/modelo", {"publisher/modelo": {}}), "publisher/modelo"
        )
        self.assertEqual(ident("proveedor/modelo", {"modelo": {}}), "modelo")


class TestIntegracion(unittest.TestCase):
    def test_lmstudio_no_pertenece_al_registro_instalable(self):
        """Brida no instala ni actualiza LM Studio, así que no pertenece al registro
        instalable; pero sí entra como candidato medible del recomendador cuando está
        detectado y su servidor responde, y eso lo cubren las pruebas de
        test_fallback_hardware con doble de servidor."""
        self.assertNotIn("lmstudio", motores.registro())
        self.assertFalse(motores.instalable("lmstudio"))

    def test_ruta_de_salud_del_motor(self):
        from gestor_modelos import modalidades

        self.assertEqual(modalidades.ruta_salud("lmstudio"), "/v1/models")

    def test_estado_sistema_anade_la_fila_externa(self):
        detalle = {
            "instalado": True,
            "estado": "en marcha",
            "mensaje": "En marcha con 1 modelo disponible.",
            "modelos": ["modelo"],
            "puerto": 1234,
            "modelos_dir": "/Volumes/DiscoExterno/AI/lmstudio",
            "en_troncal": True,
            "app": "/Applications/Bionic.app",
            "version": "0.3.31",
        }
        salida = sistema.motores(
            registro=lambda: {},
            versiones=lambda: {},
            estados=lambda: {},
            instalados=lambda: {},
            version_instalada=lambda i: None,
            catalogo=lambda: {},
            bloqueados=lambda: {},
            leer_origen=lambda spec, instalada=None: None,
            registro_runtimes=lambda: [],
            resumen_mlx=lambda: {
                "estado": "sin datos",
                "generado": None,
                "motivo": None,
                "entornos": [],
                "mejoras": [],
            },
            ahora=lambda: "2026-12-03T10:00:00+00:00",
            lmstudio=detalle,
        )
        self.assertEqual(len(salida["motores"]), 1)
        fila = salida["motores"][0]
        self.assertEqual(fila["id"], "lmstudio")
        self.assertEqual(fila["estado"], "en marcha")
        self.assertTrue(fila["externo"])
        self.assertNotEqual(fila.get("prioridad"), "ultima")
        self.assertEqual(fila["comprobado"], "2026-12-03T10:00:00+00:00")
        self.assertEqual(salida["error"], None)

    def test_estado_sistema_sin_lmstudio_no_anade_nada(self):
        salida = sistema.motores(
            registro=lambda: {},
            versiones=lambda: {},
            estados=lambda: {},
            instalados=lambda: {},
            version_instalada=lambda i: None,
            catalogo=lambda: {},
            bloqueados=lambda: {},
            leer_origen=lambda spec, instalada=None: None,
            registro_runtimes=lambda: [],
            resumen_mlx=lambda: {
                "estado": "sin datos",
                "generado": None,
                "motivo": None,
                "entornos": [],
                "mejoras": [],
            },
            ahora=lambda: "2026-12-03T10:00:00+00:00",
            lmstudio=lambda: {"instalado": False},
        )
        self.assertEqual(salida["motores"], [])


if __name__ == "__main__":
    unittest.main()
