"""Servicio de voz en tiempo real. La guardia ASGI (Host de loopback y token, también en el WebSocket), la lista cerrada
de modelos y el arranque bajo demanda con la puerta de memoria. Sin mlx-audio real: la app y el lanzamiento son dobles."""
from __future__ import annotations

import asyncio
import importlib.util
import os
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

INTERNO = os.environ.get("GESTOR_TEST_INTERNO") == "1"
import re
from pathlib import Path

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos import rutas  # noqa: E402
from gestor_modelos.pruebas import entorno  # noqa: E402
from gestor_modelos.pruebas import _parches_motores as parches_motores
_spec = importlib.util.spec_from_file_location("voz_servicio_ejecutor",
                                               os.path.join(LIB, "gestor_modelos", "voz_servicio_ejecutor.py"))
ej = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(ej)


class TestEnSubproceso(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_en_subproceso(self):
        r = subprocess.run([sys.executable, "-m", "unittest", "gestor_modelos.pruebas.test_voz_servicio", "-v"],
                           cwd=LIB, capture_output=True, text=True,
                           env={**os.environ, **entorno.entorno_aislado("gestor-voz-"),
                                "GESTOR_TEST_INTERNO": "1", "PYTHONDONTWRITEBYTECODE": "1"})
        self.assertEqual(r.returncode, 0, r.stdout[-2000:] + r.stderr[-3000:])

        # Cuenta los tests internos del subproceso; 0 ejecutados es fallo.
        m_ran = re.search(r"^Ran (\d+) tests?", r.stderr, re.MULTILINE)
        m_omit = re.search(r"skipped=(\d+)", r.stderr)
        ran = int(m_ran.group(1)) if m_ran else 0
        omitidos = int(m_omit.group(1)) if m_omit else 0
        self.assertGreater(ran - omitidos, 0, f"el subproceso no ejecutó ningún test: {r.stderr[-2000:]}")
        print(f"INTERNO: Ran {ran} tests (omitidos={omitidos})")


class TestGuardia(unittest.TestCase):
    def llamar(self, tipo, cabeceras, ruta=None, metodo="GET"):
        enviados, llamadas = [], []

        async def app(scope, receive, send):
            llamadas.append(scope["type"])

        async def send(m):
            enviados.append(m)
        g = ej.Guardia(app, "secreto")
        scope = {"type": tipo, "headers": [(k.encode(), v.encode()) for k, v in cabeceras.items()],
                 "path": ruta or ("/v1/realtime" if tipo == "websocket" else "/v1/models"), "method": metodo}
        asyncio.run(g(scope, None, send))
        return enviados, llamadas, g

    def test_token_y_host_de_loopback(self):
        ok = {"host": "127.0.0.1:8740", "x-gestor-token": "secreto"}
        _, llamadas, g = self.llamar("http", ok)
        self.assertEqual(llamadas, ["http"])
        self.assertEqual(g.ociosa_desde() is not None, True)
        for malas in ({"host": "127.0.0.1:8740"}, {"host": "127.0.0.1:8740", "x-gestor-token": "otro"},
                      {"host": "atacante.example:8740", "x-gestor-token": "secreto"}):
            enviados, llamadas, _ = self.llamar("http", malas)
            self.assertEqual((llamadas, enviados[0]["status"]), ([], 403), malas)
            enviados, llamadas, _ = self.llamar("websocket", malas)
            self.assertEqual((llamadas, enviados[0]), ([], {"type": "websocket.close", "code": 1008}), malas)
        _, llamadas, _ = self.llamar("websocket", {"host": "localhost:8740", "x-gestor-token": "secreto"})
        self.assertEqual(llamadas, ["websocket"])

    def test_solo_las_rutas_del_gestor(self):
        ok = {"host": "127.0.0.1:8740", "x-gestor-token": "secreto"}
        for ruta, metodo in (("/v1/audio/separations", "POST"), ("/v1/models", "POST"), ("/docs", "GET"),
                             ("/v1/realtime/../separations", "GET")):
            enviados, llamadas, _ = self.llamar("http", ok, ruta, metodo)
            self.assertEqual((llamadas, enviados[0]["status"]), ([], 403), ruta)
        _, llamadas, _ = self.llamar("http", ok, "/v1/audio/speech", "POST")
        self.assertEqual(llamadas, ["http"])
        enviados, llamadas, _ = self.llamar("websocket", ok, "/v1/otra")
        self.assertEqual((llamadas, enviados[0]["code"]), ([], 1008))

    def test_solo_modelos_de_la_lista(self):
        cargados = []
        provider = type("P", (), {"load_model": lambda self, n: cargados.append(n) or n})()
        ej.limitar_modelos(provider, {"voxtral-realtime": f"{rutas.NVME}/huggingface/hub/snap"})
        self.assertEqual(provider.load_model("voxtral-realtime"), f"{rutas.NVME}/huggingface/hub/snap")
        for nombre in ("mlx-community/otro", "/etc/passwd", "", None):
            with self.assertRaises(ValueError):
                provider.load_model(nombre)
        self.assertEqual(cargados, [f"{rutas.NVME}/huggingface/hub/snap"])

    def test_alias_tts_se_carga_con_su_tipo_y_perezoso(self):
        """Kokoro no declara `model_type`; el alias lleva su tipo y se carga como en `voz_ejecutor.py`."""
        cargas = []
        provider = type("P", (), {"models": {}, "load_model": lambda self, n: ("generico", n)})()
        ej.limitar_modelos(provider, {"kokoro": "/snap/kokoro", "voxtral-realtime": "/snap/vox"},
                           tipos={"kokoro": "kokoro"},
                           cargar_tts=lambda ruta, tipo: cargas.append((ruta, tipo)) or ("tts", ruta))
        self.assertEqual(cargas, [], "nada se carga al arrancar")
        self.assertEqual(provider.load_model("kokoro"), ("tts", "/snap/kokoro"))
        self.assertEqual(provider.load_model("kokoro"), ("tts", "/snap/kokoro"))
        self.assertEqual(cargas, [("/snap/kokoro", "kokoro")], "se carga una sola vez")
        self.assertEqual(provider.load_model("voxtral-realtime"), ("generico", "/snap/vox"))
        with self.assertRaises(ValueError):
            provider.load_model("kokoro-otro")

    def test_descarga_por_inactividad(self):
        """Un modelo sin uso durante `descarga_s` sale de memoria; con peticiones abiertas, nunca."""
        reloj = [100.0]
        liberados = []
        provider = type("P", (), {"models": {}})()
        provider.models["kokoro"] = object()
        d = ej.DescargaPorInactividad(provider, descarga_s=60, reloj=lambda: reloj[0],
                                      liberar=lambda: liberados.append(True))
        d.usado("kokoro")
        reloj[0] = 150.0
        self.assertEqual(d.revisar(abiertas=0), [])
        reloj[0] = 161.0
        self.assertEqual(d.revisar(abiertas=1), [], "con una petición en curso no se descarga")
        self.assertEqual(d.revisar(abiertas=0), ["kokoro"])
        self.assertNotIn("kokoro", provider.models)
        self.assertEqual(liberados, [True])
        self.assertEqual(d.revisar(abiertas=0), [])


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestServicio(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import generar, motores, rutas, voz_servicio
        if not rutas.aislado():
            raise AssertionError("prueba sin GESTOR_PRUEBA")
        self.v, self.g = voz_servicio, generar
        raiz = tempfile.mkdtemp(prefix="voz-", dir=rutas.NVME_PRUEBAS)
        self.addCleanup(__import__("shutil").rmtree, raiz, True)
        for nombre, valor in (("GENERACIONES", os.path.join(raiz, "gen")), ("HF_HUB", os.path.join(raiz, "hub"))):
            p = mock.patch.object(rutas, nombre, valor)
            p.start()
            self.addCleanup(p.stop)
        venv = os.path.join(raiz, "mlx-audio", ".venv", "bin")
        os.makedirs(venv)
        open(os.path.join(venv, "python"), "w").write("")
        p = parches_motores.parchear(motores, "binario", lambda m: os.path.join(venv, "mlx_audio.tts.generate"))
        p.start()
        self.addCleanup(p.stop)
        self.modelo = {"id": "hf:mlx-community/Voxtral-Mini-4B-Realtime-2602-fp16@" + "a" * 40, "bytes": 8 * 1024 ** 3,
                       "motor": "mlx-audio", "familia": "voxtral_realtime"}
        self.kokoro = {"id": "hf:mlx-community/Kokoro-82M-bf16@" + "b" * 40, "bytes": 330 * 1024 ** 2,
                       "motor": "mlx-audio", "familia": "kokoro", "voces": ["ef_dora", "em_alex", "af_heart"]}
        if os.path.exists(self.v._estado_ruta()):   # otra prueba del archivo dejó su registro
            os.unlink(self.v._estado_ruta())

    def instalados(self, *recursos):
        return mock.patch.object(self.g, "recursos", lambda: list(recursos))

    def test_iniciar_tts_solo_kokoro_y_su_memoria(self):
        """`iniciar-tts` arranca con Kokoro solo, pasa la puerta con SUS bytes y publica el alias y las voces."""
        vistos, pedidos = {}, []

        def lanzar(python, conf, env):
            vistos.update(conf=conf, env=env)
            return os.getpid()
        with self.instalados(self.kokoro, self.modelo):
            sal = self.v.iniciar_tts(lanzar=lanzar, memoria=lambda b: pedidos.append(b) or (True, ""))
        self.assertEqual(sal["estado"], "activo")
        conf = vistos["conf"]
        self.assertEqual(list(conf["modelos"]), ["kokoro"])
        self.assertEqual(conf["tipos"], {"kokoro": "kokoro"})
        self.assertIsNone(conf["tiempo_real"])
        self.assertGreater(conf["descarga_s"], 0)
        voxtral = self.g.necesidad_bytes({"tipo": "audio_voz", "modelo": {"bytes": self.modelo["bytes"]}})
        kokoro = self.g.necesidad_bytes({"tipo": "audio_voz", "modelo": {"bytes": self.kokoro["bytes"]}})
        self.assertEqual(pedidos[0], kokoro, "la puerta mide Kokoro, no Voxtral")
        self.assertLess(pedidos[0], voxtral)
        self.assertEqual(sal["modelo_tts"], "kokoro")
        self.assertEqual(sal["voces_tts"], ["ef_dora", "em_alex"])
        self.assertEqual((sal["tts"]["voz"], sal["tts"]["idioma"], sal["dictado"]), ("ef_dora", "e", None))
        self.assertIsNone(sal["url_tiempo_real"])
        self.assertTrue(sal["url_http"].startswith("http://127.0.0.1:874"))
        with mock.patch.object(self.v, "_vivo", lambda reg: True):
            self.assertEqual(self.v.estado()["modelo_tts"], "kokoro")

    def test_iniciar_tts_sin_voces(self):
        with self.instalados(self.modelo):
            sal = self.v.iniciar_tts(lanzar=lambda *a: 1, memoria=lambda b: (True, ""))
        self.assertEqual((sal["estado"], sal["error"]["codigo"]), ("parado", "recurso"))

    def test_dictado_con_servicio_solo_tts_lo_reinicia(self):
        """Si el servicio vivo no sirve el dictado (arrancó para TTS), `iniciar` lo para y arranca uno completo."""
        lanzados, paradas = [], []

        def lanzar(python, conf, env):
            lanzados.append(list(conf["modelos"]))
            return os.getpid()

        def parar_doble():
            # Nunca el parar real aquí: con `_vivo` simulado mandaría SIGTERM al grupo de esta prueba.
            paradas.append(True)
            os.unlink(self.v._estado_ruta())
            return self.v._salida("parado")
        with self.instalados(self.kokoro, self.modelo), \
                mock.patch.object(self.v, "_vivo", lambda reg: True), \
                mock.patch.object(self.v, "parar", parar_doble):
            self.v.iniciar_tts(lanzar=lanzar, memoria=lambda b: (True, ""))
            sal = self.v.iniciar(lanzar=lanzar, memoria=lambda b: (True, ""))
        self.assertEqual(sal["estado"], "activo")
        self.assertEqual(lanzados, [["kokoro"], ["voxtral-realtime", "kokoro"]])
        self.assertEqual(len(paradas), 1)

    def test_sin_modelo_o_sin_memoria_no_arranca(self):
        with self.instalados():
            self.assertEqual(self.v.iniciar(lanzar=lambda *a: 1)["error"]["codigo"], "recurso")
        with self.instalados(self.modelo):
            sal = self.v.iniciar(lanzar=lambda *a: 1, memoria=lambda b: (False, "hacen falta 14 GB"))
        self.assertEqual(sal["estado"], "aplazado")
        self.assertIn("no se desplazó a nadie", sal["aplazado"]["motivo"])

    def test_arranque_con_token_y_lista_cerrada(self):
        vistos = {}

        def lanzar(python, conf, env):
            vistos.update(conf=conf, env=env)
            return os.getpid()
        with self.instalados(self.modelo):
            sal = self.v.iniciar(lanzar=lanzar, memoria=lambda b: (True, ""))
        self.assertEqual(sal["estado"], "activo")
        conf = vistos["conf"]
        self.assertEqual(list(conf["modelos"]), ["voxtral-realtime"])
        self.assertTrue(conf["modelos"]["voxtral-realtime"].endswith("/snapshots/" + "a" * 40))
        self.assertEqual((sal["token"], sal["cabecera_token"]), (conf["token"], "X-Gestor-Token"))
        self.assertTrue(sal["url_tiempo_real"].startswith("ws://127.0.0.1:874"))
        self.assertEqual(vistos["env"].get("HF_HUB_OFFLINE"), "1")
        self.assertEqual(oct(os.stat(self.v._token_ruta()).st_mode & 0o777), "0o600")
        claves = {"version_contrato", "estado", "url_tiempo_real", "url_http", "cabecera_token", "token", "modelo", "pid",
                  "reposo_s", "aplazado", "error", "modelo_tts", "voces_tts", "dictado", "tts"}
        self.assertEqual(set(sal), claves)
        self.assertEqual(set(self.v.estado()), claves)

    def test_despacho(self):
        from gestor_modelos import app_api
        self.assertEqual(app_api.despachar(["voz-servicio", "estado", "--json"])["estado"], "parado")
        with mock.patch.object(self.v, "iniciar_tts", lambda: {"estado": "parado", "origen": "tts"}):
            self.assertEqual(app_api.despachar(["voz-servicio", "iniciar-tts", "--json"])["origen"], "tts")
