"""Chat multimodal efímero con mlx-vlm. Sin cargar ningún modelo: funciones del ejecutor y del gestor con dobles."""

from __future__ import annotations

import base64
import contextlib
import json
import os
import re
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import time
import unittest
from unittest import mock

INTERNO = os.environ.get("GESTOR_TEST_INTERNO") == "1"
from pathlib import Path

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos import rutas  # noqa: E402
from gestor_modelos.pruebas import entorno  # noqa: E402
from gestor_modelos.pruebas import _parches_motores as parches_motores
NVME = rutas.NVME
NVME_PRUEBAS = rutas.NVME_PRUEBAS
PNG = b"\x89PNG\r\n\x1a\n" + b"\x00" * 32
TESTIGO = "TESTIGO-S91-QQ8"


class TestEnSubproceso(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_en_subproceso(self):
        r = subprocess.run(
            [
                sys.executable,
                "-m",
                "unittest",
                "gestor_modelos.pruebas.test_vlm",
                "-v",
            ],
            cwd=LIB,
            capture_output=True,
            text=True,
            env={
                **os.environ,
                **entorno.entorno_aislado("gestor-s91-"),
                "GESTOR_TEST_INTERNO": "1",
                "PYTHONDONTWRITEBYTECODE": "1",
            },
        )
        self.assertEqual(r.returncode, 0, r.stdout[-3000:] + r.stderr[-3000:])

        # Cuenta los tests internos del subproceso; 0 ejecutados es fallo.
        m_ran = re.search(r"^Ran (\d+) tests?", r.stderr, re.MULTILINE)
        m_omit = re.search(r"skipped=(\d+)", r.stderr)
        ran = int(m_ran.group(1)) if m_ran else 0
        omitidos = int(m_omit.group(1)) if m_omit else 0
        self.assertGreater(ran - omitidos, 0, f"el subproceso no ejecutó ningún test: {r.stderr[-2000:]}")
        print(f"INTERNO: Ran {ran} tests (omitidos={omitidos})")


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestEjecutor(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import generar, vlm_servicio_ejecutor

        self.e = vlm_servicio_ejecutor
        os.makedirs(NVME_PRUEBAS, exist_ok=True)
        self.raiz = tempfile.mkdtemp(prefix="s91-", dir=NVME_PRUEBAS)
        self.addCleanup(shutil.rmtree, self.raiz, True)
        self.gen, self.tmp = (
            os.path.join(self.raiz, "gen"),
            os.path.join(self.raiz, "tmp"),
        )
        os.makedirs(self.gen)
        os.makedirs(self.tmp)
        self.excl = {
            g: {
                "palabras": [re.compile(p, re.I) for p in pat["palabras"]],
                "subcadenas": [re.compile(p) for p in pat["subcadenas"]],
            }
            for g, pat in (
                ("menores", generar.patrones_menores()),
                ("sexual", generar.patrones_sexuales()),
            )
        }

    def test_token_y_host(self):
        self.assertTrue(
            self.e.permitido(
                {"host": "127.0.0.1:8740", "x-gestor-token": "t" * 43}, "t" * 43
            )
        )
        self.assertFalse(
            self.e.permitido(
                {"host": "evil.example", "x-gestor-token": "t" * 43}, "t" * 43
            )
        )
        self.assertFalse(
            self.e.permitido(
                {"host": "127.0.0.1:8740", "x-gestor-token": "x"}, "t" * 43
            )
        )

    def test_imagenes_solo_de_sus_raices_o_data_uri(self):
        buena = os.path.join(self.gen, "a.png")
        open(buena, "wb").write(PNG)
        creados = []
        self.assertEqual(
            self.e.imagen_local(buena, [self.gen], self.tmp, creados),
            os.path.realpath(buena),
        )
        fuera = os.path.join(self.raiz, "fuera.png")
        open(fuera, "wb").write(PNG)
        enlace = os.path.join(self.gen, "enlace.png")
        os.symlink(fuera, enlace)
        texto = os.path.join(self.gen, "no.png")
        open(texto, "wb").write(b"hola")
        for mala in (
            "https://example.com/a.png",
            "file:///etc/hosts",
            fuera,
            enlace,
            texto,
            os.path.join(self.gen, "..", "fuera.png"),
            "data:image/png;base64,!!",
            "data:text/html;base64,PGI+",
            "data:image/png;base64," + base64.b64encode(b"no es png").decode(),
            "",
        ):
            with self.assertRaises(ValueError, msg=mala):
                self.e.imagen_local(mala, [self.gen], self.tmp, [])
        ruta = self.e.imagen_local(
            "data:image/png;base64," + base64.b64encode(PNG).decode(),
            [self.gen],
            self.tmp,
            creados,
        )
        self.assertEqual((os.path.dirname(ruta), creados), (self.tmp, [ruta]))
        self.assertEqual(oct(os.stat(ruta).st_mode & 0o777), "0o600")

    def test_validar_mensajes(self):
        ok = self.e.validar(
            {
                "mensajes": [
                    {"rol": "usuario", "texto": "hola"},
                    {"rol": "modelo", "texto": "¿sí?"},
                    {"rol": "usuario", "texto": "mira", "imagenes": ["x"]},
                ]
            }
        )
        self.assertEqual(
            (ok["max_tokens"], ok["razonamiento"], ok["temperatura"]), (512, "off", 0.0)
        )
        for malo in (
            {"mensajes": []},
            {"mensajes": [{"rol": "sistema", "texto": "x"}]},
            {
                "mensajes": [
                    {"rol": "usuario", "texto": "x", "imagenes": ["a"]},
                    {"rol": "usuario", "texto": "y"},
                ]
            },
            {
                "mensajes": [
                    {"rol": "usuario", "texto": "x"},
                    {"rol": "modelo", "texto": "y"},
                ]
            },
            {"mensajes": [{"rol": "usuario", "texto": "x\x00"}]},
            {"mensajes": [{"rol": "usuario", "texto": "x"}], "max_tokens": 99999},
            {"mensajes": [{"rol": "usuario", "texto": "x"}], "razonamiento": "max"},
            {
                "mensajes": [
                    {
                        "rol": "usuario",
                        "texto": "x",
                        "imagenes": ["1", "2", "3", "4", "5"],
                    }
                ]
            },
            {"mensajes": [{"rol": "usuario", "texto": "x"}], "grafo": {}},
        ):
            with self.assertRaises(ValueError, msg=malo):
                self.e.validar(malo)

    def test_exclusiones_fijas_y_canales(self):
        self.assertTrue(
            self.e.excluido("a nude child", self.excl)
        )  # menores y sexual a la vez
        self.assertFalse(
            self.e.excluido("a nude adult", self.excl)
        )  # solo sexual: permitido
        self.assertFalse(
            self.e.excluido("a child playing", self.excl)
        )  # solo menores: permitido
        self.assertEqual(
            self.e.separar(
                "<|message_model|><|content_thinking|>pienso<|content_text|>Un faro.<|end_message|>"
            ),
            ("Un faro.", "pienso", False),
        )
        self.assertEqual(
            self.e.separar("<|content_thinking|>a medias"), ("", "a medias", True)
        )
        self.assertEqual(
            self.e.separar("Solo respuesta"), ("Solo respuesta", None, False)
        )


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestServicio(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import rutas, vlm_servicio, voz_servicio

        if not rutas.aislado():
            raise AssertionError("prueba sin GESTOR_PRUEBA")
        self.v, self.rutas = vlm_servicio, rutas
        os.makedirs(NVME_PRUEBAS, exist_ok=True)
        self.raiz = tempfile.mkdtemp(prefix="s91s-", dir=NVME_PRUEBAS)
        self.addCleanup(shutil.rmtree, self.raiz, True)
        self.vivo = {"v": False}
        for p in (
            mock.patch.object(rutas, "GENERACIONES", os.path.join(self.raiz, "gen")),
            mock.patch.object(vlm_servicio, "_snapshot", lambda ident: self.raiz),
            parches_motores.parchear_motores('binario', lambda m: "/bin/sh"),
            mock.patch("gestor_modelos.generar.en_uso", lambda **k: []),
            mock.patch.object(voz_servicio, "_vivo", lambda reg: self.vivo["v"]),
            mock.patch.object(voz_servicio, "_puerto", lambda: 8749),
        ):
            p.start()
            self.addCleanup(p.stop)
        self.addCleanup(self.v.parar)
        self.lanzados = []

    def lanzar(self, binario, conf, env):
        """Un proceso ficticio en su propia sesión: `parar` le manda SIGTERM a su grupo, nunca al de la prueba."""
        self.lanzados.append(conf)
        self.vivo["v"] = True
        proc = subprocess.Popen(["/bin/sleep", "60"], start_new_session=True)
        self.addCleanup(lambda: (proc.kill(), proc.wait()))
        return proc.pid

    def test_reserva_de_inkling_y_puerta_de_memoria(self):
        cat = {
            "inkling-2-mini": {
                "pesos_gib": 18.8,
                "kv_kib_por_token": 192,
                "contexto": 262144,
            }
        }
        self.assertAlmostEqual(
            self.v.reserva_inkling(menu={"modelos": []}, catalogo=cat), 66.8, places=1
        )
        self.assertEqual(
            self.v.reserva_inkling(
                menu={"modelos": [{"id": "inkling-2-mini", "activo": True}]},
                catalogo=cat,
            ),
            0.0,
        )
        with (
            mock.patch("gestor_modelos.procesos.presion_memoria", lambda: 1),
            mock.patch("gestor_modelos.procesos.wired_gib", lambda: 40.0),
            mock.patch("gestor_modelos.procesos.ram_total_gib", lambda: 128),
        ):
            self.assertTrue(self.v.hay_sitio("inkling-2-mini", reserva=0)[0])
            ok, motivo = self.v.hay_sitio("inkling-2-mini", reserva=66.8)
            self.assertFalse(ok)
            self.assertIn("reservar 66,8 GB para Inkling", motivo)
            self.assertTrue(self.v.hay_sitio("qwen3.5-0.8b", reserva=66.8)[0])

    def test_iniciar_modelos_admitidos_y_aplazado(self):
        self.assertEqual(
            self.v.iniciar(
                {"version_contrato": 1, "modelo": "inkling-2-mini-afinado"}
            )["error"]["codigo"],
            "modelo",
        )
        sal = self.v.iniciar(
            {"version_contrato": 1},
            lanzar=self.lanzar,
            sitio=lambda m: (False, "sin sitio"),
        )
        self.assertEqual((sal["estado"], self.lanzados), ("aplazado", []))
        sal = self.v.iniciar(
            {"version_contrato": 1}, lanzar=self.lanzar, sitio=lambda m: (True, "")
        )
        self.assertEqual(
            (sal["estado"], sal["modelo"], sal["guarda_contenido"]),
            ("activo", "inkling-2-mini", False),
        )
        conf = self.lanzados[0]
        self.assertEqual(conf["raices"][0], self.rutas.GENERACIONES)
        self.assertTrue(
            conf["exclusiones"]["menores"]["palabras"]
            and conf["exclusiones"]["sexual"]["palabras"]
        )
        self.assertEqual(
            conf["modelo"], self.raiz
        )  # la carpeta local, nunca un id de repo
        self.assertEqual(oct(os.stat(self.v._token_ruta()).st_mode & 0o777), "0o600")
        self.assertEqual(self.v.estado()["token"], sal["token"])
        otro = self.v.iniciar(
            {"version_contrato": 1, "modelo": "qwen3.5-0.8b"},
            lanzar=self.lanzar,
            sitio=lambda m: (True, ""),
        )
        self.assertEqual(otro["error"]["codigo"], "ocupado")
        self.v.parar()
        self.vivo["v"] = False
        self.assertEqual(self.v.estado()["estado"], "parado")
        self.assertFalse(os.path.exists(self.v._token_ruta()))

    def test_chat_no_guarda_nada(self):
        recibido = {}

        def enviar(url, token, cuerpo):
            recibido.update(url=url, cuerpo=cuerpo)
            return 200, {
                "respuesta": "Un faro.",
                "razonamiento": None,
                "truncado": False,
                "metricas": {"tokens": 3},
                "guarda_contenido": False,
                "error": None,
            }

        r = self.v.chat(
            {"version_contrato": 1, "mensajes": [{"rol": "usuario", "texto": TESTIGO}]},
            enviar=enviar,
            lanzar=self.lanzar,
            sitio=lambda m: (True, ""),
        )
        self.assertEqual(
            (r["estado"], r["respuesta"], r["guarda_contenido"]),
            ("ok", "Un faro.", False),
        )
        self.assertNotIn("version_contrato", recibido["cuerpo"])
        base = os.path.dirname(self.rutas.estado("x"))
        for raiz, _, nombres in os.walk(base):
            for n in nombres:
                with open(os.path.join(raiz, n), "rb") as f:
                    self.assertNotIn(TESTIGO.encode(), f.read(), os.path.join(raiz, n))
        self.v.parar()
        self.vivo["v"] = False
        self.v.iniciar(
            {"version_contrato": 1, "modelo": "qwen3.5-0.8b"},
            lanzar=self.lanzar,
            sitio=lambda m: (True, ""),
        )
        r = self.v.chat(
            {"version_contrato": 1, "mensajes": [{"rol": "usuario", "texto": "x"}]},
            enviar=enviar,
            lanzar=self.lanzar,
            sitio=lambda m: (True, ""),
        )
        self.assertEqual(
            (r["estado"], r["modelo"]), ("ok", "qwen3.5-0.8b")
        )  # sin `modelo`: el ya cargado
        r = self.v.chat(
            {"version_contrato": 1, "mensajes": []},
            enviar=lambda *a: (400, {"error": {"codigo": "entrada"}}),
            lanzar=self.lanzar,
            sitio=lambda m: (True, ""),
        )
        self.assertEqual((r["estado"], r["error"]["codigo"]), ("error", "entrada"))


SERVIDOR_FALSO = r"""
import http.server, json, sys
class M(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def _datos(self, cuerpo, tipo):
        self.send_response(200); self.send_header("Content-Type", tipo)
        self.send_header("Content-Length", str(len(cuerpo))); self.end_headers(); self.wfile.write(cuerpo)
    def do_GET(self):
        cuerpo = {"status": "ok"} if self.path == "/health" else {"object": "list", "data": [{"id": "gema"}]}
        self._datos(json.dumps(cuerpo).encode(), "application/json")
    def do_POST(self):
        pedido = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        open(sys.argv[2], "w").write(json.dumps(pedido))
        print("conversación:", pedido["messages"][-1]["content"], flush=True)
        trozos = [{"delta": {"reasoning_content": "Pienso"}}, {"delta": {"content": "Hola, "}},
                  {"delta": {"content": "soy Gema."}}, {"delta": {}, "finish_reason": "length"}]
        partes = [{"choices": [t]} for t in trozos] + [{"choices": [], "usage": {"completion_tokens": 7, "prompt_tokens": 3}}]
        self._datos(("".join(f"data: {json.dumps(p)}\n\n" for p in partes) + "data: [DONE]\n\n").encode(), "text/event-stream")
http.server.ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1])), M).serve_forever()
"""


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestModeloDelCatalogo(unittest.TestCase):
    """Se conversa con lo instalado: un modelo del catálogo lo sirve `mcode-servidor` y el servicio reenvía."""

    def setUp(self):
        from gestor_modelos import rutas, vlm_servicio, voz_servicio

        if not rutas.aislado():
            raise AssertionError("prueba sin GESTOR_PRUEBA")
        self.v = vlm_servicio
        os.makedirs(NVME_PRUEBAS, exist_ok=True)
        self.raiz = tempfile.mkdtemp(prefix="s91c-", dir=NVME_PRUEBAS)
        self.addCleanup(shutil.rmtree, self.raiz, True)
        # Un modelo instalado de verdad: el catálogo solo ofrece pesos enteros, con su config y su cabecera válidas.
        with open(os.path.join(self.raiz, "config.json"), "w", encoding="utf-8") as f:
            json.dump({"architectures": ["Qwen2ForCausalLM"], "model_type": "qwen2"}, f)
        cabecera = json.dumps({"peso": {"dtype": "F16", "shape": [1], "data_offsets": [0, 2]}},
                              separators=(",", ":")).encode()
        with open(os.path.join(self.raiz, "model.safetensors"), "wb") as f:
            f.write(len(cabecera).to_bytes(8, "little") + cabecera + b"\0\0")
        self.guion = os.path.join(self.raiz, "servidor.py")
        with open(self.guion, "w", encoding="utf-8") as f:
            f.write(SERVIDOR_FALSO)
        self.pedido = os.path.join(self.raiz, "pedido.json")
        self.catalogo = {"gema": self.ficha(vision=True), "sin-pesos": {**self.ficha(), "ruta": self.raiz + "/no-esta"}}
        self.puertos = [self.libre(), self.libre()]
        self.instancias = {}
        for p in (
            mock.patch.object(rutas, "GENERACIONES", os.path.join(self.raiz, "gen")),
            mock.patch("gestor_modelos.estado.catalogo", lambda: self.catalogo),
            mock.patch("gestor_modelos.carga._instancias", lambda: self.instancias),
            parches_motores.parchear_motores('binario', lambda m: None),
            mock.patch("gestor_modelos.generar.en_uso", lambda **k: []),
            mock.patch.object(voz_servicio, "PUERTOS", self.puertos),
            mock.patch("gestor_modelos.procesos.vivo", self.vivo),
        ):
            p.start()
            self.addCleanup(p.stop)
        self.addCleanup(self.v.parar)

    @staticmethod
    def vivo(pid: int) -> bool:
        """Aquí el servicio es hijo de la prueba: hay que recogerlo para que deje de contar como vivo."""
        with contextlib.suppress(ChildProcessError):
            return os.waitpid(pid, os.WNOHANG) == (0, 0)
        return False

    def ficha(self, **campos) -> dict:
        return {"nombre": "Gema", "motor": "rapid-mlx", "ruta": self.raiz, "pesos_gib": 3.6, "contexto": 8192, **campos}

    @staticmethod
    def libre() -> int:
        with socket.socket() as s:
            s.bind(("127.0.0.1", 0))
            return s.getsockname()[1]

    def servidor(self, guion: str) -> None:
        """El `mcode-servidor` de la prueba: recibe la misma orden que el de verdad."""
        orden = os.path.join(self.raiz, "mcode-servidor")
        with open(orden, "w", encoding="utf-8") as f:
            f.write("#!/bin/sh\n" + guion)
        os.chmod(orden, 0o755)
        p = mock.patch.object(self.v.rutas, "orden_propia", lambda nombre: orden)
        p.start()
        self.addCleanup(p.stop)

    def hablar(self, texto="Hola", **campos) -> dict:
        return self.v.chat({"version_contrato": 1, "mensajes": [{"rol": "usuario", "texto": texto, **campos}]})

    def test_un_mac_vacio_no_ofrece_ningun_modelo(self):
        self.catalogo = {}
        s = self.v.estado()
        self.assertEqual((s["modelos"], s["defecto"]), ([], None))

    def test_solo_ofrece_lo_instalado(self):
        s = self.v.estado()
        self.assertEqual([m["id"] for m in s["modelos"]], ["gema"])
        self.assertEqual((s["defecto"], s["modelos"][0]["nombre"]), ("gema", "Gema"))

    def test_carga_el_modelo_conversa_y_lo_apaga_todo(self):
        self.servidor(f'echo "$*" > "{self.raiz}/orden"\nexec "{sys.executable}" "{self.guion}" "$4" "{self.pedido}"\n')
        r = self.hablar(TESTIGO)
        self.assertEqual((r["error"], r["respuesta"], r["razonamiento"], r["modelo"], r["truncado"]),
                         (None, "Hola, soy Gema.", "Pienso", "gema", True))
        self.assertEqual((r["metricas"]["tokens"], r["metricas"]["memoria_modelo_gib"]), (7, None))
        with open(os.path.join(self.raiz, "orden"), encoding="utf-8") as f:
            self.assertEqual(f.read().split(), ["--servir-modelo", "gema", "--puerto", str(self.puertos[1]), "--motor", "rapid-mlx"])
        with open(self.pedido, encoding="utf-8") as f:
            self.assertEqual(json.load(f)["messages"], [{"role": "user", "content": TESTIGO}])
        for raiz, _, nombres in os.walk(os.path.join(self.raiz, "gen")):
            for n in nombres:
                with open(os.path.join(raiz, n), "rb") as f:
                    self.assertNotIn(TESTIGO.encode(), f.read(), n)
        self.v.parar()
        self.no_queda_nadie()

    def test_si_el_servicio_muere_de_golpe_no_deja_el_modelo_cargado(self):
        self.servidor(f'exec "{sys.executable}" "{self.guion}" "$4" "{self.pedido}"\n')
        self.assertIsNone(self.hablar()["error"])
        self.assertTrue(all(self.escucha(p) for p in self.puertos))
        os.kill(self.v.estado()["pid"], signal.SIGKILL)
        self.no_queda_nadie()

    def test_si_el_vigia_no_arranca_se_conversa_igual(self):
        from gestor_modelos import vlm_servicio_ejecutor as e
        def arranca(orden, **_):
            if orden[0] == "/bin/sh":
                raise OSError("no quedan procesos")
            return mock.Mock(pid=os.getpid(), stdout=[])
        with mock.patch.object(e.subprocess, "Popen", arranca), mock.patch.object(e, "_ps", lambda *_: ""), \
                mock.patch.object(e.MotorPuente, "_esperar", lambda *_: "gema"):
            motor = e.MotorPuente({"nombre": "Gema", "puente": {"puerto": 1, "archivo_clave": "", "ruta_lsof": "", "orden": ["x"],
                                                               "vigia": "x"}})
        self.assertEqual(motor.modelo, "gema")

    def test_sin_clave_de_vigia_se_conversa_igual(self):
        from gestor_modelos import vlm_servicio_ejecutor as e

        def arranca(orden, **_):
            return mock.Mock(pid=os.getpid(), stdout=[])

        with mock.patch.object(e.subprocess, "Popen", arranca), mock.patch.object(e, "_ps", lambda *_: ""), \
                mock.patch.object(e.MotorPuente, "_esperar", lambda *_: "gema"):
            motor = e.MotorPuente({"nombre": "Gema", "puente": {"puerto": 1, "archivo_clave": "", "ruta_lsof": "",
                                                                "orden": ["x"]}})
        self.assertEqual(motor.modelo, "gema")

    def no_queda_nadie(self) -> None:
        for _ in range(80):
            if not any(self.escucha(p) for p in self.puertos):
                break
            time.sleep(0.1)
        self.assertFalse([p for p in self.puertos if self.escucha(p)], "el servidor del modelo sigue vivo")

    @staticmethod
    def escucha(puerto: int) -> bool:
        with socket.socket() as s:
            return s.connect_ex(("127.0.0.1", puerto)) == 0

    def test_usa_el_que_ya_esta_cargado_y_no_lo_apaga(self):
        puerto = self.libre()
        proc = subprocess.Popen([sys.executable, self.guion, str(puerto), self.pedido], stdout=subprocess.DEVNULL)
        self.addCleanup(lambda: (proc.kill(), proc.wait()))
        for _ in range(100):
            if self.escucha(puerto):
                break
            time.sleep(0.05)
        self.catalogo["gema"].update(propio=True, servicio="s.gema", puerto=puerto)
        self.servidor("exit 9\n")
        # Contesta y se anuncia como el modelo, pero no es el servicio de Brida: no recibe la conversación.
        with mock.patch("gestor_modelos.registro_puertos._pid_del_servicio", lambda _s: None):
            self.assertEqual(self.hablar()["error"]["codigo"], "arranque")
        self.assertFalse(os.path.exists(self.pedido))
        with mock.patch("gestor_modelos.registro_puertos._pid_del_servicio", lambda _s: proc.pid):
            self.assertEqual(self.hablar()["respuesta"], "Hola, soy Gema.")
        self.v.parar()
        self.assertTrue(self.escucha(puerto))

    def test_usa_la_instancia_que_ya_lo_tiene_en_vez_de_cargar_otra_copia(self):
        puerto = self.libre()
        proc = subprocess.Popen([sys.executable, self.guion, str(puerto), self.pedido], stdout=subprocess.DEVNULL)
        self.addCleanup(lambda: (proc.kill(), proc.wait()))
        for _ in range(100):
            if self.escucha(puerto):
                break
            time.sleep(0.05)
        self.instancias["mcode"] = (puerto, puerto + 1)
        self.servidor("exit 9\n")   # arrancar otra copia hace fallar la conversación
        casa = os.path.join(self.raiz, "casa")
        os.makedirs(os.path.join(casa, ".config", "modelos-locales"))
        archivo_pid = os.path.join(self.raiz, "mcode-servidor.pid")
        with open(os.path.join(casa, ".config", "modelos-locales", "instancias.json"), "w", encoding="utf-8") as f:
            json.dump({"mcode": {"puerto": puerto, "backend": puerto + 1, "pid": archivo_pid}}, f)
        otro = subprocess.Popen(["/bin/sleep", "60"])
        self.addCleanup(lambda: (otro.kill(), otro.wait()))
        salud = {"status": "ok", "modelo": "gema"}
        with mock.patch("gestor_modelos.carga._get", lambda _p, ruta, *_a: salud if ruta == "/health" else None), \
                mock.patch("gestor_modelos.estado.H", casa):
            for pid in (None, otro.pid):   # sin registrar su proceso, o registrado otro: no se le envía nada
                if pid:
                    with open(archivo_pid, "w", encoding="ascii") as f:
                        f.write(str(pid))
                self.assertEqual(self.hablar()["error"]["codigo"], "arranque")
                self.assertFalse(os.path.exists(self.pedido))
            with open(archivo_pid, "w", encoding="ascii") as f:
                f.write(f"{proc.pid}\n")
            self.assertEqual(self.hablar()["respuesta"], "Hola, soy Gema.")
        self.v.parar()
        self.assertTrue(self.escucha(puerto))

    def test_la_conversacion_no_sale_hacia_otro_programa(self):
        """El servidor propio muere y otro programa ocupa su puerto: no recibe nada."""
        self.servidor(f'exec "{sys.executable}" "{self.guion}" "$4" "{self.pedido}"\n')
        self.assertEqual(self.hablar()["respuesta"], "Hola, soy Gema.")
        ajeno = os.path.join(self.raiz, "ajeno.json")
        with subprocess.Popen(["/usr/sbin/lsof", "-nP", f"-iTCP:{self.puertos[1]}", "-sTCP:LISTEN", "-t"],
                              stdout=subprocess.PIPE, text=True) as p:
            os.kill(int(p.stdout.read()), signal.SIGKILL)
        for _ in range(100):
            if not self.escucha(self.puertos[1]):
                break
            time.sleep(0.02)
        proc = subprocess.Popen([sys.executable, self.guion, str(self.puertos[1]), ajeno], stdout=subprocess.DEVNULL)
        self.addCleanup(lambda: (proc.kill(), proc.wait()))
        for _ in range(100):
            if self.escucha(self.puertos[1]):
                break
            time.sleep(0.02)
        self.assertEqual(self.hablar(TESTIGO)["estado"], "error")
        self.assertFalse(os.path.exists(ajeno))

    def test_si_no_cabe_lo_dice_y_no_apaga_a_nadie(self):
        self.servidor("echo no cabe\nexit 75\n")
        r = self.hablar()
        self.assertEqual((r["estado"], r["error"]), ("aplazado", None))
        self.assertIn("no cabe ahora", r["aplazado"]["motivo"])

    def test_si_no_arranca_dice_por_que(self):
        self.servidor("echo falta el motor\nexit 2\n")
        self.assertEqual(self.hablar()["error"], {"codigo": "arranque", "mensaje": "falta el motor"})

    def test_una_imagen_solo_va_a_un_modelo_que_ve(self):
        self.servidor(f'exec "{sys.executable}" "{self.guion}" "$4" "{self.pedido}"\n')
        imagen = "data:image/png;base64," + base64.b64encode(b"\x89PNG\r\n\x1a\n" + bytes(16)).decode()
        self.assertEqual(self.hablar(imagenes=[imagen])["respuesta"], "Hola, soy Gema.")
        with open(self.pedido, encoding="utf-8") as f:
            self.assertEqual(json.load(f)["messages"][-1]["content"][1], {"type": "image_url", "image_url": {"url": imagen}})
        self.v.parar()
        self.catalogo["gema"]["vision"] = False
        self.assertEqual(self.hablar(imagenes=[imagen])["error"]["codigo"], "imagen")


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestStreamingSSE(unittest.TestCase):
    """SSE opt-in: deltas monótonos, filtro antes de emitir y compatibilidad."""

    def setUp(self):
        from gestor_modelos import vlm_servicio_ejecutor as e

        self.e = e

    def test_compatibilidad_por_defecto_es_json(self):
        p = self.e.validar({"mensajes": [{"rol": "usuario", "texto": "hola"}]})
        self.assertIs(p["stream"], False)
        p = self.e.validar(
            {"mensajes": [{"rol": "usuario", "texto": "hola"}], "stream": True}
        )
        self.assertIs(p["stream"], True)
        with self.assertRaises(ValueError):
            self.e.validar(
                {"mensajes": [{"rol": "usuario", "texto": "hola"}], "stream": "si"}
            )

    def test_deltas_crecen_y_reconstruyen_la_respuesta(self):
        trozos = [
            "<|content_thinking|>",
            "pien",
            "so ",
            "<|content_text|>",
            "Az",
            "ul ",
            "marino.",
        ]
        acumulado = ""
        resp = pens = ""
        reco_resp = reco_pens = ""
        for trozo in trozos:
            acumulado += trozo
            respuesta, pensamiento, _ = self.e.canales_stream(acumulado)
            self.assertGreaterEqual(len(respuesta), len(resp))
            self.assertGreaterEqual(len(pensamiento), len(pens))
            reco_resp += respuesta[len(resp) :]
            reco_pens += pensamiento[len(pens) :]
            resp, pens = respuesta, pensamiento
        self.assertEqual((reco_resp, reco_pens.strip()), ("Azul marino.", "pienso"))
        self.assertEqual(self.e.separar(acumulado)[0], "Azul marino.")

    def test_el_evento_sse_es_utf8_y_una_sola_linea_de_datos(self):
        evento = self.e.evento_sse("token", {"canal": "respuesta", "delta": "línea\n"})
        self.assertTrue(evento.startswith("event: token\ndata: "))
        self.assertTrue(evento.endswith("\n\n"))
        self.assertIn("\\n", evento)
        self.assertEqual(evento.count("\ndata: "), 1)

    def test_el_filtro_se_aplica_al_texto_acumulado_antes_de_emitir(self):
        excl = {
            "menores": {"palabras": [re.compile("menor", re.I)], "subcadenas": []},
            "sexual": {"palabras": [re.compile("sexual", re.I)], "subcadenas": []},
        }
        trozos = ["un ", "men", "or", " sexual", " aquí"]
        emitidos = []
        acumulado = ""
        for trozo in trozos:
            acumulado += trozo
            respuesta, pensamiento, _ = self.e.canales_stream(acumulado)
            if self.e.excluido(f"{respuesta} {pensamiento}", excl):
                break
            emitidos.append(trozo)
        self.assertEqual(emitidos, ["un ", "men", "or"])
        self.assertFalse(self.e.excluido("".join(emitidos), excl))
        self.assertTrue(self.e.excluido("un menor sexual aquí", excl))


if __name__ == "__main__":
    unittest.main()
