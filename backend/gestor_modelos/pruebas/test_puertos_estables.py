# portabilidad: fixture sintético — un volumen inventado que no contesta
"""Un modelo se carga aunque su puerto cambie o un disco no conteste, con el gestor y las órdenes reales.

El gestor de verdad recibe la petición por HTTP, `launchctl` es un doble que lanza el servicio simulado y este llama a
`registro_puertos.preparar_arranque` como hace `--servir-modelo`. Todo ocurre en un HOME de usar y tirar y con los
puertos del bloque de pruebas.
"""
from __future__ import annotations

import contextlib
import importlib.machinery
import importlib.util
import json
import os
import signal
import socket
import subprocess
import sys
import tempfile
import threading
import unittest
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from unittest import mock
from urllib.error import HTTPError
from urllib.request import Request, urlopen

INTERNO = os.environ.get("PUERTOS_ESTABLES_TEST_INTERNO") == "1"
LIB = Path(os.environ.get("GESTOR_LIB") or Path(__file__).resolve().parents[2])
CAIDO = "/Volumes/PruebaQueNoContesta"
PREFIJO = "ai.gestor-modelos-app.modelo."
ESPERA_S = 8

SERVICIO = '''
import json, sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
sys.path.insert(0, {lib!r})
from gestor_modelos import registro_puertos

ident, puerto = sys.argv[1], registro_puertos.preparar_arranque(sys.argv[1], int(sys.argv[2]))


class Motor(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def _responde(self):
        self.rfile.read(int(self.headers.get("Content-Length") or 0))
        cuerpo = json.dumps({{"modelo": ident}}).encode()
        self.send_response(200)
        self.send_header("Content-Length", str(len(cuerpo)))
        self.end_headers()
        self.wfile.write(cuerpo)

    do_GET = do_POST = _responde


ThreadingHTTPServer(("127.0.0.1", puerto), Motor).serve_forever()
'''

LAUNCHCTL = '''#!{python}
import os, subprocess, sys
CARPETA = {carpeta!r}
orden, etiqueta = sys.argv[1], sys.argv[-1].rsplit("/", 1)[-1]
ident = etiqueta.removeprefix({prefijo!r})
marca = os.path.join(CARPETA, ident + ".pid")


def pid():
    try:
        numero = int(open(marca).read())
        os.kill(numero, 0)
        return numero
    except (OSError, ValueError):
        return None


if orden == "kickstart":
    with open(os.path.join(CARPETA, ident + ".log"), "ab") as registro:
        proceso = subprocess.Popen([{python!r}, {servicio!r}, ident, open(os.path.join(CARPETA, ident + ".puerto")).read()],
                                   stdin=subprocess.DEVNULL, stdout=registro, stderr=registro, start_new_session=True)
    with open(marca, "w") as archivo:
        archivo.write(str(proceso.pid))
elif orden == "list" and pid():
    print('{{\\n\\t"PID" = %d;\\n}};' % pid())
elif orden != "print":
    sys.exit(113)
'''

# `mcode-catalogo` tal cual, con un volumen que no contesta: en este Mac no hay ninguno que se pueda colgar a propósito.
CATALOGO_CON_DISCO_CAIDO = '''#!{python}
import runpy, sys
sys.path.insert(0, {lib!r})
from gestor_modelos import almacenamiento_config
de_siempre = almacenamiento_config.inaccesible
almacenamiento_config.inaccesible = lambda ruta, **k: str(ruta).startswith({caido!r}) or de_siempre(ruta, **k)
runpy.run_path({orden!r}, run_name="__main__")
'''


class TestEnSubproceso(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_en_un_home_aislado(self):
        with tempfile.TemporaryDirectory(prefix="puertos-estables-") as temporal:
            home, tmp = Path(temporal, "casa"), Path(temporal, "tmp")
            tmp.mkdir()
            # Antes de que nada importe `gestor_modelos`: sin biblioteca elegida la buscaría en los volúmenes del Mac.
            (home / ".config/brida").mkdir(parents=True)
            (home / "nvme/models").mkdir(parents=True)
            (home / ".config/brida/raices.json").write_text(json.dumps({"nvme": str(home / "nvme")}), encoding="utf-8")
            entorno = {**os.environ, "HOME": str(home), "TMPDIR": str(tmp), "GESTOR_LIB": str(LIB),
                       "PUERTOS_ESTABLES_TEST_INTERNO": "1", "PYTHONDONTWRITEBYTECODE": "1", "LANG": "es_ES.UTF-8",
                       "BRIDA_CONFIG_DIR": str(home / ".config" / "brida"), "GESTOR_BIN": str(home / "ordenes")}
            for clave in ("BRIDA_TMP", "BRIDA_DATA_ROOT", "BRIDA_PROJECT_ROOT", "GESTOR_PRUEBA", "GESTOR_TEST_INTERNO",
                          "GESTOR_TMP_PRUEBAS", "GESTOR_PRUEBA_RAIZ", "MODELOS_LOCALES", "BRIDA_IDIOMA_ORDEN"):
                entorno.pop(clave, None)
            resultado = subprocess.run(
                [sys.executable, "-m", "unittest", "gestor_modelos.pruebas.test_puertos_estables", "-v"],
                cwd=LIB, env=entorno, capture_output=True, text=True, timeout=180)
        self.assertEqual(resultado.returncode, 0, resultado.stdout + resultado.stderr)
        self.assertRegex(resultado.stderr, r"Ran [1-9][0-9]* tests")


@unittest.skipUnless(INTERNO, "se ejecuta en el HOME temporal del subproceso")
class UnModeloSeCargaSiempre(unittest.TestCase):
    """`mistral` va antes que `qwen` por orden alfabético, como en el caso que lo dejó sin puerto."""

    @classmethod
    def setUpClass(cls):
        casa = Path.home()
        cls.casa, cls.falsos = casa, casa / "falsos"
        for carpeta in (".minimax", ".config/modelos-locales", "falsos", "ordenes"):
            (casa / carpeta).mkdir(parents=True, exist_ok=True)
        for orden in (LIB / "bin").iterdir():
            (casa / "ordenes" / orden.name).symlink_to(orden)
        cls._ejecutable(casa / "falsos/launchctl", LAUNCHCTL.format(
            python=sys.executable, carpeta=str(cls.falsos), prefijo=PREFIJO, servicio=str(cls.falsos / "servicio.py")))
        cls._ejecutable(casa / "falsos/sysctl", "#!/bin/sh\nprintf '137438953472\\n'\n")
        (cls.falsos / "servicio.py").write_text(SERVICIO.format(lib=str(LIB)), encoding="utf-8")
        os.environ["PATH"] = f"{cls.falsos}:/usr/bin:/bin:/usr/sbin:/sbin"
        sys.path.insert(0, str(LIB))
        from gestor_modelos import puertos_prueba, rutas
        cls.base = puertos_prueba.rango().start
        cls.rutas = rutas
        assert not rutas.aislado() and rutas.SERVICIOS.startswith(str(casa)), rutas.SERVICIOS
        cargador = importlib.machinery.SourceFileLoader("mcode_puertos_estables", str(LIB / "bin/mcode-servidor"))
        cls.m = importlib.util.module_from_spec(importlib.util.spec_from_loader(cargador.name, cargador))
        sys.modules[cargador.name] = cls.m
        cargador.exec_module(cls.m)
        cls.frente = ThreadingHTTPServer(("127.0.0.1", 0), cls.m.Handler)
        hilo = threading.Thread(target=cls.frente.serve_forever, daemon=True)
        hilo.start()
        cls.addClassCleanup(hilo.join)
        cls.addClassCleanup(cls.frente.server_close)
        cls.addClassCleanup(cls.frente.shutdown)

    @staticmethod
    def _ejecutable(ruta: Path, texto: str) -> None:
        ruta.unlink(missing_ok=True)
        ruta.write_text(texto, encoding="utf-8")
        ruta.chmod(0o755)

    def setUp(self):
        self.puertos = {"mistral": self.base + 3, "qwen": self.base}
        self._guardar(".config/modelos-locales/gestor.json", {"puertos_rango": [self.base, self.base + 5]})
        self.overrides = {}
        for ident in self.puertos:
            pesos = self.casa / f"nvme/models/{ident}/{ident}.gguf"
            pesos.parent.mkdir(parents=True, exist_ok=True)
            pesos.write_bytes(b"GGUF")
            self.overrides[ident] = {"pesos": str(pesos), "motor": "llamacpp", "contexto": 4096, "espera_s": ESPERA_S,
                                     "medir": False}
            (self.falsos / f"{ident}.puerto").write_text(str(self.puertos[ident]))
        self._registrar()
        self._ejecutable(self.casa / "ordenes/mcode-catalogo", CATALOGO_CON_DISCO_CAIDO.format(
            python=sys.executable, lib=str(LIB), caido=CAIDO, orden=str(LIB / "bin/mcode-catalogo")))
        Path(self.rutas.OVERRIDES).parent.mkdir(parents=True, exist_ok=True)
        Path(self.rutas.OVERRIDES).write_text(json.dumps(self.overrides), encoding="utf-8")
        self._catalogar()
        # Un ajuste de un modelo que nunca estuvo en el catálogo, en un disco que no contesta.
        Path(self.rutas.OVERRIDES).write_text(json.dumps(
            {**self.overrides, "sin-descargar": {"motor": "mlx", "ruta": f"{CAIDO}/sin-descargar"}}), encoding="utf-8")
        self.addCleanup(self._apagar)

    def _guardar(self, ruta: str, datos) -> None:
        (self.casa / ruta).write_text(json.dumps(datos), encoding="utf-8")

    def _registrar(self, **fijo: bool) -> None:
        self._guardar(".config/modelos-locales/servicios.json", {
            ident: {"puerto": puerto, "servicio": PREFIJO + ident, "puerto_fijo": fijo.get(ident, False)}
            for ident, puerto in self.puertos.items()})

    def _catalogar(self) -> None:
        subprocess.run([self.casa / "ordenes/mcode-catalogo"], check=True, capture_output=True, timeout=60)

    def _apagar(self) -> None:
        for marca in self.falsos.glob("*.pid"):
            with contextlib.suppress(OSError, ValueError):
                os.kill(int(marca.read_text()), signal.SIGKILL)
            marca.unlink()

    def _registro(self) -> dict:
        datos = json.loads(Path(self.rutas.SERVICIOS).read_text(encoding="utf-8"))
        return {ident: entrada["puerto"] for ident, entrada in datos.items()}

    def _en_el_catalogo(self) -> dict:
        datos = json.loads(Path(self.rutas.CATALOGO).read_text(encoding="utf-8"))
        return {ident: entrada["compartido"]["puerto"] for ident, entrada in datos.items()}

    @contextlib.contextmanager
    def _programa_ajeno(self, puerto: int):
        """Otro servidor en `puerto`, que contesta 200 a todo; da lo que le han mandado."""
        recibido = []

        class Ajeno(BaseHTTPRequestHandler):
            def log_message(self, *_):
                pass

            def _responde(self):
                recibido.append(self.rfile.read(int(self.headers.get("Content-Length") or 0)))
                cuerpo = b'{"modelo": "ajeno", "data": [{"id": "ajeno"}]}'
                self.send_response(200)
                self.send_header("Content-Length", str(len(cuerpo)))
                self.end_headers()
                self.wfile.write(cuerpo)

            do_GET = do_POST = _responde
        with ThreadingHTTPServer(("127.0.0.1", puerto), Ajeno) as servidor:
            hilo = threading.Thread(target=servidor.serve_forever, daemon=True)
            hilo.start()
            try:
                yield recibido
            finally:
                servidor.shutdown()
                hilo.join()

    @contextlib.contextmanager
    def _ocupar(self, puerto: int):
        with socket.create_server(("127.0.0.1", puerto)):
            yield

    def _pedir(self, ident: str) -> tuple[int, dict]:
        cuerpo = json.dumps({"model": ident, "messages": [{"role": "user", "content": "hola"}]}).encode()
        peticion = Request(f"http://127.0.0.1:{self.frente.server_port}/v1/chat/completions", cuerpo,
                           {"Content-Type": "application/json"})
        try:
            with urlopen(peticion, timeout=60) as respuesta:
                return respuesta.status, json.loads(respuesta.read())
        except HTTPError as error:
            return error.code, json.loads(error.read())

    def _log(self, ident: str) -> str:
        ruta = self.falsos / f"{ident}.log"
        return ruta.read_text(encoding="utf-8") if ruta.exists() else ""

    def test_arrancar_uno_no_toca_el_puerto_de_otro_aunque_este_ocupado(self):
        with self._ocupar(self.puertos["mistral"]):
            estado, cuerpo = self._pedir("qwen")
        self.assertEqual((estado, cuerpo), (200, {"modelo": "qwen"}), self._log("qwen"))
        self.assertEqual(self._registro(), self.puertos)

    def test_la_peticion_sigue_al_modelo_que_cambia_de_puerto_al_arrancar(self):
        with self._ocupar(self.puertos["qwen"]):
            estado, cuerpo = self._pedir("qwen")
            self.assertEqual((estado, cuerpo), (200, {"modelo": "qwen"}), self._log("qwen"))
            nuevo = self._registro()
            self.assertEqual(nuevo["mistral"], self.puertos["mistral"])
            self.assertNotIn(nuevo["qwen"], self.puertos.values())
            # El disco que no contesta no impide que el catálogo diga dónde está ahora.
            self.assertEqual(self._en_el_catalogo(), nuevo)
            # Otra petición lo encuentra a la primera, y también un gestor que solo conoce el puerto anterior.
            self.m.gestor.catalogo["qwen"]["compartido"]["puerto"] = self.puertos["qwen"]
            self.m.gestor._mtime_catalogo = 0.0
            self.assertEqual(self._pedir("qwen"), (200, {"modelo": "qwen"}))

    def test_si_el_catalogo_no_se_puede_rehacer_el_modelo_arranca_y_se_encuentra(self):
        self._ejecutable(self.casa / "ordenes/mcode-catalogo", "#!/bin/sh\nexit 3\n")
        with self._ocupar(self.puertos["qwen"]):
            self.assertEqual(self._pedir("qwen"), (200, {"modelo": "qwen"}), self._log("qwen"))
        self.assertNotEqual(self._registro()["qwen"], self.puertos["qwen"])

    def test_a_un_programa_ajeno_que_contesta_en_su_puerto_no_se_le_manda_nada(self):
        with self._programa_ajeno(self.puertos["qwen"]) as recibido:
            self.assertEqual(self._pedir("qwen"), (200, {"modelo": "qwen"}), self._log("qwen"))
            self.assertNotEqual(self._registro()["qwen"], self.puertos["qwen"])
            # Ya comprobado, no se vuelve a preguntar a launchd mientras viva ese proceso.
            with mock.patch.object(self.m.registro_puertos, "es_su_servidor", side_effect=AssertionError):
                self.assertEqual(self._pedir("qwen"), (200, {"modelo": "qwen"}))
        self.assertFalse([cuerpo for cuerpo in recibido if cuerpo])

    def test_con_el_puerto_fijado_tampoco_y_se_dice_quien_lo_usa(self):
        self._registrar(qwen=True)
        with self._programa_ajeno(self.puertos["qwen"]) as recibido:
            estado, cuerpo = self._pedir("qwen")
        self.assertEqual(estado, 503)
        self.assertIn("automático", cuerpo["error"]["message"])
        self.assertFalse([cuerpo for cuerpo in recibido if cuerpo])

    def test_un_puerto_fijado_y_ocupado_dice_quien_lo_usa_y_que_hacer(self):
        self._registrar(qwen=True)
        with self._ocupar(self.puertos["qwen"]):
            estado, cuerpo = self._pedir("qwen")
        mensaje = cuerpo["error"]["message"]
        self.assertEqual(estado, 503, mensaje)
        for parte in ("«Qwen»", str(self.puertos["qwen"]), "automático"):
            self.assertIn(parte, mensaje)
        self.assertNotIn("LaunchAgent", mensaje)
        self.assertEqual(self._registro(), self.puertos)


if __name__ == "__main__":
    unittest.main()
