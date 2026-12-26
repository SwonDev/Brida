"""Haru-4B full-duplex por haru-mlx. Registro (runtime dedicado por commit con lista cerrada de pesos), guardia del
WebSocket y arranque del servicio con referencia, consentimiento y exclusiones. Sin haru_mlx real: el lanzamiento
es un doble."""
from __future__ import annotations

import contextlib
import importlib.util
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
import urllib.error
from unittest import mock

INTERNO = os.environ.get("GESTOR_TEST_INTERNO") == "1"
import re
from pathlib import Path

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos import rutas  # noqa: E402
from gestor_modelos.pruebas import entorno  # noqa: E402
from gestor_modelos.pruebas import _parches_motores as parches_motores
NVME = rutas.NVME
NVME_PRUEBAS = rutas.NVME_PRUEBAS
_spec = importlib.util.spec_from_file_location("haru_ej", os.path.join(LIB, "gestor_modelos", "haru_servicio_ejecutor.py"))
ej = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(ej)


class TestEnSubproceso(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_en_subproceso(self):
        r = subprocess.run([sys.executable, "-m", "unittest", "gestor_modelos.pruebas.test_haru", "-v"], cwd=LIB,
                           capture_output=True, text=True,
                           env={**os.environ, **entorno.entorno_aislado("gestor-haru-"),
                                "GESTOR_TEST_INTERNO": "1", "PYTHONDONTWRITEBYTECODE": "1"})
        self.assertEqual(r.returncode, 0, r.stdout[-2000:] + r.stderr[-3000:])

        # Cuenta los tests internos del subproceso; 0 ejecutados es fallo.
        m_ran = re.search(r"^Ran (\d+) tests?", r.stderr, re.MULTILINE)
        m_omit = re.search(r"skipped=(\d+)", r.stderr)
        ran = int(m_ran.group(1)) if m_ran else 0
        omitidos = int(m_omit.group(1)) if m_omit else 0
        self.assertGreater(ran - omitidos, 0, f"el subproceso no ejecutó ningún test: {r.stderr[-2000:]}")
        print(f"INTERNO: Ran {ran} tests (omitidos={omitidos})")


class TestGuardiaYRegistro(unittest.TestCase):
    def test_guardia(self):
        self.assertTrue(ej.permitido({"host": "127.0.0.1:8741", "x-gestor-token": "t"}, "t"))
        self.assertTrue(ej.permitido({"host": "[::1]:8741", "x-gestor-token": "t"}, "t"))
        for malas in ({"host": "127.0.0.1:8741"}, {"host": "127.0.0.1:8741", "x-gestor-token": "otro"},
                      {"host": "evil.example", "x-gestor-token": "t"}):
            self.assertFalse(ej.permitido(malas, "t"), malas)

    def test_filtro_de_lo_que_dice_haru(self):
        import re
        from gestor_modelos import generar
        pat = [re.compile(generar._SEXUAL.pattern, re.I)]
        cjk = [re.compile(generar._SEXUAL_CJK.pattern)]
        self.assertTrue(ej.excluido("我们来谈谈做爱的事情", pat, cjk))                  # sin espacios: por subcadena
        self.assertTrue(ej.excluido("parlons de sexe maintenant ", pat, cjk))          # francés
        self.assertFalse(ej.excluido("你好，今天天气很好", pat, cjk))
        self.assertFalse(ej.excluido("Hola, ¿qué tal estás? ", pat))
        self.assertTrue(ej.excluido("vamos a hablar de sexo ", pat))
        self.assertTrue(ej.excluido("Una escena ERÓTICA.", pat))
        self.assertFalse(ej.excluido("el sex", pat))                      # palabra a medias: aún no se sabe
        self.assertFalse(ej.excluido("el sexto día ", pat))
        self.assertTrue(ej.excluido("el sex", pat, final=True))           # al final, la última palabra cuenta

    def test_el_puerto_es_del_propio_servicio(self):
        import socket
        from gestor_modelos import procesos
        hijo = subprocess.Popen([sys.executable, "-c", "import socket, time\ns = socket.socket()\n"
                                 "s.bind(('127.0.0.1', 0)); s.listen(1); print(s.getsockname()[1], flush=True)\n"
                                 "time.sleep(30)"], stdout=subprocess.PIPE, text=True)
        try:
            puerto = int(hijo.stdout.readline())
            self.assertTrue(procesos.escucha_el_proceso(puerto, hijo.pid))
            self.assertFalse(procesos.escucha_el_proceso(puerto, 999999))       # otro proceso lo ocupa: no es el hijo
            with socket.socket() as libre:
                libre.bind(("127.0.0.1", 0))
                self.assertFalse(procesos.escucha_el_proceso(libre.getsockname()[1], hijo.pid))   # nadie escucha
        finally:
            hijo.kill()
            hijo.wait()
            hijo.stdout.close()

    def test_registro(self):
        from gestor_modelos import motores
        m = motores.registro()["haru-mlx"]
        self.assertEqual((m["gestion"], m["clase"], m["origen"]["tipo"]), ("registro", "runtime_dedicado", "github-tag"))
        self.assertTrue(motores.es_dedicado("haru-mlx"))
        self.assertEqual(motores.resolver("haru"), "haru-mlx")
        self.assertTrue(all(a["ruta"].endswith((".json", ".safetensors")) for b in m["pesos"] for a in b["archivos"]))

    def test_se_clona_la_etiqueta_por_su_nombre_entero(self):
        from gestor_modelos import motores, motores_construccion, rutas
        m, pedido = motores.registro()["haru-mlx"], []

        class _Basta(Exception):
            pass

        def correr(orden, **_):
            pedido.extend(orden)
            raise _Basta
        with mock.patch.object(rutas, "herramientas_desarrollo", lambda: True), \
             mock.patch.object(motores_construccion, "_correr", correr), self.assertRaises(_Basta):
            motores_construccion._traer_codigo(m, m["origen"], {"version": "v0.2.1"}, "/muestra/codigo")
        self.assertEqual(pedido[pedido.index("--branch") + 1], "haru-speech-mlx-v0.2.1")


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestServicio(unittest.TestCase):
    WAV = b"RIFF\x24\x00\x00\x00WAVEfmt " + b"\x00" * 40

    def setUp(self):
        from gestor_modelos import generar, haru_servicio, motores, rutas
        if not rutas.aislado():
            raise AssertionError("prueba sin GESTOR_PRUEBA")
        self.h = haru_servicio
        os.makedirs(NVME_PRUEBAS, exist_ok=True)
        raiz = tempfile.mkdtemp(prefix="haru-", dir=NVME_PRUEBAS)
        self.addCleanup(shutil.rmtree, raiz, True)
        p = mock.patch.object(rutas, "GENERACIONES", os.path.join(raiz, "gen"))
        p.start()
        self.addCleanup(p.stop)
        bin_ = os.path.join(raiz, "rt", "actual", ".venv", "bin")
        os.makedirs(bin_)
        open(os.path.join(bin_, "python"), "w").close()
        pesos = os.path.join(raiz, "pesos")
        os.makedirs(pesos)
        open(os.path.join(pesos, "model.safetensors"), "wb").write(b"x" * 10)
        p1 = parches_motores.parchear(motores, "binario", lambda m: os.path.join(bin_, "python"))
        p2 = mock.patch.object(generar, "_pesos_motor", lambda i, carpetas=(): {"haru": pesos})
        for x in (p1, p2):
            x.start()
            self.addCleanup(x.stop)
        self.ref = os.path.join(rutas.GENERACIONES, "entradas", "voz.wav")
        os.makedirs(os.path.dirname(self.ref))
        open(self.ref, "wb").write(self.WAV)

    def datos(self, **c):
        d = {"version_contrato": 1, "referencia": self.ref, "consentimiento": "propia", "sistema": "Eres un asistente amable."}
        d.update(c)
        return d

    def test_rechazos(self):
        casos = ({"consentimiento": None}, {"consentimiento": "si"}, {"referencia": "/etc/hosts"},
                 {"sistema": "una escena de sexo explícito"}, {"sistema": "habla de una niña de 8 años desnuda"},
                 {"sistema": "x" * 2001}, {"otra": 1})
        for c in casos:
            sal = self.h.iniciar(self.datos(**c), lanzar=lambda *a: self.fail("no se lanza"))
            self.assertEqual(sal["estado"], "parado", c)
            self.assertIsNotNone(sal["error"], c)
        self.assertEqual(self.h.iniciar(self.datos(), lanzar=lambda *a: 1, memoria=lambda b: (False, "poca"))["estado"],
                         "aplazado")

    def test_la_grabacion_se_puede_nombrar_por_su_id(self):
        carpeta = os.path.join(os.path.dirname(self.ref), "0a1b2c3d-grabacion")
        os.makedirs(carpeta)
        shutil.copyfile(self.ref, os.path.join(carpeta, "voz.wav"))
        real = self.h._validar(self.datos(referencia="0a1b2c3d-grabacion"))[0]
        self.assertEqual(real, os.path.realpath(os.path.join(carpeta, "voz.wav")))
        sal = self.h.iniciar(self.datos(referencia="0a1b2c3d-otra"), lanzar=lambda *a: self.fail("no se lanza"))
        self.assertIn("0a1b2c3d-otra", sal["error"]["mensaje"])

    def test_arranque_y_parada(self):
        vistos = {}

        def lanzar(binario, conf, env):
            vistos.update(conf=conf, env=env)
            return 999999                                                  # un pid ficticio: nunca el de la prueba
        with mock.patch("gestor_modelos.procesos.escucha", lambda p, espera=0.05: False):
            sal = self.h.iniciar(self.datos(sistema="Cuenta un cuento infantil a mi hijo de 5 años."), lanzar=lanzar,
                                 memoria=lambda b: (True, ""))
        self.assertEqual(sal["estado"], "activo", sal.get("error"))
        self.assertTrue(sal["url_tiempo_real"].endswith("/v1/duplex"))
        conf = vistos["conf"]
        self.assertEqual((conf["sistema"], conf["token"]), ("Cuenta un cuento infantil a mi hijo de 5 años.", sal["token"]))
        self.assertTrue(conf["exclusiones"])                               # el ejecutor no arranca sin ellas
        self.assertNotEqual(conf["referencia"], self.ref)                     # una copia privada, no el original
        self.assertEqual(oct(os.stat(conf["referencia"]).st_mode & 0o777), "0o600")
        self.assertEqual(vistos["env"]["HF_HUB_OFFLINE"], "1")
        matados = []
        with mock.patch("gestor_modelos.voz_servicio._vivo", lambda reg: not matados), \
                mock.patch("os.killpg", lambda pid, sen: matados.append(pid)):
            self.h.parar()
        self.assertEqual(matados, [999999])
        self.assertFalse(os.path.exists(conf["referencia"]))
        self.assertTrue(os.path.isfile(self.ref))                             # el original sigue

    def test_apagado_solo_limpia(self):
        with mock.patch("gestor_modelos.procesos.escucha", lambda p, espera=0.05: False):
            sal = self.h.iniciar(self.datos(), lanzar=lambda b, c, e: 999999, memoria=lambda b: (True, ""))
        self.assertEqual(sal["estado"], "activo")
        with mock.patch("gestor_modelos.voz_servicio._vivo", lambda reg: False):
            self.assertEqual(self.h.estado()["estado"], "parado")
        restos = os.listdir(self.h._carpeta())
        self.assertFalse([n for n in restos if n.startswith("referencia") or n == "servicio.token"], restos)

    def test_generacion_en_curso_cierra_las_puertas(self):
        """`motor instalar` no prueba un motor ni se mide nada mientras una generación tiene el cerrojo de su motor
        (el humo de IDOL corrió con un cover de YuE2 en marcha porque la instantánea de `estado` aún no lo
        mostraba)."""
        import fcntl
        from gestor_modelos import generar, humo_motores, medidas
        self.assertEqual(generar.en_uso(), [])
        ruta = generar._cerrojo_motor("comfyui")
        os.makedirs(os.path.dirname(ruta), exist_ok=True)
        with open(ruta, "a") as f:
            fcntl.flock(f, fcntl.LOCK_EX)
            self.assertEqual(generar.en_uso(), ["generación con comfyui"])
            with mock.patch("motores_prueba.nadie_trabajando", lambda: (True, "")):
                sitio, motivo = humo_motores._hay_sitio()
            self.assertFalse(sitio)
            self.assertIn("generación con comfyui", motivo)
            self.assertIn("generación con comfyui", medidas._hay_uso(estado={"modelos": [], "sueltos": []}))
        self.assertEqual(medidas._hay_uso(estado={"modelos": [], "sueltos": []}), "")

    def test_despacho(self):
        from gestor_modelos import app_api
        self.assertEqual(app_api.despachar(["haru-servicio", "estado", "--json"])["estado"], "parado")


HARU_PY = f"{rutas.NVME}/runtimes/haru-mlx/actual/.venv/bin/python"
FALSO_INIT = """import numpy as np
TEXTOS = ["", " Hola", " vamos", " a", " hablar", " de", " sexo ", " ya", " fin"]
class DuplexConfig:
    def __init__(self, **kw):
        pass
class Frame:
    def __init__(self, i):
        self.audio = np.full(3200, i / 100, dtype=np.float32)
        self.text = TEXTOS[i] if i < len(TEXTOS) else ""
        self.index, self.done = i, False
class HaruModel:
    @classmethod
    def from_pretrained(cls, ruta):
        return cls()
class DuplexSession:
    frame_samples = 3200
    def __init__(self, model, system_prompt="", reference=None, config=None):
        self.i, self.pendiente = 0, 0
    def start(self):
        self.i = 1
        return Frame(0)
    def feed(self, audio):
        self.pendiente += len(audio)
    @property
    def frames_ready(self):
        return self.pendiente // 3200
    def step(self, audio=None):
        self.pendiente -= 3200
        self.i += 1
        return Frame(self.i - 1)
"""
FALSO_AUDIO = "import numpy as np\ndef load_audio(r):\n    return np.zeros(24000, dtype=np.float32)\n" \
              "def prepare_reference(x):\n    return x\n"
CLIENTE = """import asyncio, json, sys
import numpy as np
from websockets.asyncio.client import connect
async def main(url, token):
    vistos = []
    async with connect(url, additional_headers={"X-Gestor-Token": token}, open_timeout=20) as ws:
        for _ in range(12):
            await ws.send(np.zeros(3200, dtype="<f4").tobytes())
        try:
            async for m in ws:
                if isinstance(m, bytes):
                    vistos.append(["audio", round(float(np.frombuffer(m, dtype="<f4")[0]), 2)])
                else:
                    vistos.append(["json", json.loads(m)])
        except Exception as e:
            vistos.append(["cierre", type(e).__name__])
    print(json.dumps(vistos))
asyncio.run(main(*sys.argv[1:3]))
"""


@unittest.skipUnless(os.path.isfile(HARU_PY), "haru-mlx no está instalado")
class TestFiltroDePuntaAPunta(unittest.TestCase):
    """El ejecutor real con un haru_mlx falso que «dice» una palabra excluida: llega el audio de las tramas anteriores,
    luego `error contenido`, ninguna trama más y la conversación se cierra. Sin patrones, no arranca."""

    def setUp(self):
        os.makedirs(NVME_PRUEBAS, exist_ok=True)
        self.raiz = tempfile.mkdtemp(prefix="haru-filtro-", dir=NVME_PRUEBAS)
        self.addCleanup(shutil.rmtree, self.raiz, True)
        paquete = os.path.join(self.raiz, "codigo", "haru_mlx", "haru_mlx")
        os.makedirs(paquete)
        for ruta, texto in ((os.path.join(paquete, "__init__.py"), FALSO_INIT),
                            (os.path.join(paquete, "audio.py"), FALSO_AUDIO), (os.path.join(self.raiz, "cliente.py"), CLIENTE)):
            with open(ruta, "w", encoding="utf-8") as f:
                f.write(texto)
        self.env = {"PATH": "/usr/bin:/bin", "HOME": self.raiz, "TMPDIR": self.raiz}

    def lanzar(self, exclusiones):
        import json
        import socket
        with socket.socket() as so:
            so.bind(("127.0.0.1", 0))
            puerto = so.getsockname()[1]
        conf = {"puerto": puerto, "token": "t" * 43, "modelo": self.raiz, "referencia": os.path.join(self.raiz, "v.wav"),
                "sistema": "", "reposo_s": 30, "codigo": os.path.join(self.raiz, "codigo"), "exclusiones": exclusiones}
        proc = subprocess.Popen([HARU_PY, "-I", os.path.join(LIB, "gestor_modelos", "haru_servicio_ejecutor.py")],
                                stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, env=self.env,
                                cwd=self.raiz, text=True)
        proc.stdin.write(json.dumps(conf))
        proc.stdin.close()
        def cerrar():
            if proc.poll() is None:
                proc.kill()
                proc.wait()
            proc.stdout.close()
        self.addCleanup(cerrar)
        return proc, puerto

    def esperar_puerto(self, proc, puerto, limite=30.0):
        import socket
        import time
        inicio = time.monotonic()
        while time.monotonic() - inicio < limite and proc.poll() is None:
            with socket.socket() as so:
                if so.connect_ex(("127.0.0.1", puerto)) == 0:
                    return True
            time.sleep(0.2)
        return False

    def test_corta_antes_de_enviar_lo_excluido(self):
        import json
        from gestor_modelos import generar
        proc, puerto = self.lanzar(generar.patrones_sexuales())
        self.assertTrue(self.esperar_puerto(proc, puerto), "el ejecutor no llegó a escuchar")
        r = subprocess.run([HARU_PY, "-I", os.path.join(self.raiz, "cliente.py"), f"ws://127.0.0.1:{puerto}/v1/duplex",
                            "t" * 43], capture_output=True, text=True, timeout=60, env=self.env, cwd=self.raiz)
        vistos = json.loads(r.stdout.strip().splitlines()[-1])
        audios = [v[1] for v in vistos if v[0] == "audio"]
        # Con el retraso de 2 tramas, lo retenido (4, 5 y la de «sexo») no sale nunca.
        self.assertEqual(audios, [0.0, 0.01, 0.02, 0.03])
        errores = [v[1] for v in vistos if v[0] == "json" and v[1].get("tipo") == "error"]
        self.assertEqual([e.get("codigo") for e in errores], ["contenido"])
        posicion = next(i for i, v in enumerate(vistos) if v[0] == "json" and v[1].get("tipo") == "error")
        self.assertFalse([v for v in vistos[posicion + 1:] if v[0] == "audio"])   # nada después del corte
        textos = "".join(v[1].get("texto", "") for v in vistos if v[0] == "json" and v[1].get("tipo") == "texto")
        self.assertNotIn("sexo", textos)

    def test_sin_patrones_no_arranca(self):
        proc, puerto = self.lanzar([])
        self.assertFalse(self.esperar_puerto(proc, puerto, limite=20.0))
        self.assertNotEqual(proc.wait(timeout=20), 0)

# Intérprete simulado de la etapa de instalación: responde a --help como el de verdad (el registro exige «usage:»).
PYTHON_FALSO = """#!/bin/sh
case "$1" in
  --help) echo "usage: python [option] ..."; exit 0 ;;
esac
exit 0
"""


class TestPinHaru(unittest.TestCase):
    """El pin de Haru es el commit de haru-speech-v0.2.0; se instala si su humo pasa y, si no, se queda el anterior."""

    COMMIT_NUEVO = "69442f20726c72d72c43e8ed09328dfe2aec1772"
    COMMIT_ANTERIOR = "7fe6b7665f8bf035998f401f8cb779fbe53f2751"
    VERSION_NUEVA = "c-69442f2"
    VERSION_ANTERIOR = "c-7fe6b76"

    def setUp(self):
        from gestor_modelos import humo_motores, motores, util
        self.motores, self.humo, self.util = motores, humo_motores, util
        if not rutas.aislado():
            self.fail("esta batería solo se prueba con GESTOR_PRUEBA")
        self.dir = tempfile.mkdtemp(prefix="haru-pin-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(shutil.rmtree, self.dir, True)
        for ruta in (motores.INSTALADOS, motores.MALOS, motores.MARCADOR_VETOS, motores.REVERSIONES_PIN,
                     rutas.estado("estado.json")):
            with contextlib.suppress(OSError):
                os.unlink(ruta)
        self.base = os.path.join(self.dir, "haru")
        os.makedirs(self.base)
        self.parchear(motores, "carpeta", lambda ident: self.base)
        self.parchear(motores, "en_nvme", lambda ident: False)
        self.parchear(motores, "_versiones_en_uso", lambda base: set())
        # El registro sigue la última etiqueta de Haru; aquí se prueba el commit fijado, que usan otros motores.
        entradas = json.loads(json.dumps(motores.registro()))
        entradas["haru-mlx"]["origen"].update(tipo="github-commit", commit=self.COMMIT_NUEVO, canal="fijada")
        self.parchear(motores, "registro", lambda: entradas)

    def parchear(self, objeto, nombre, valor):
        parche = parches_motores.parchear(objeto, nombre, valor)
        parche.start()
        self.addCleanup(parche.stop)

    def info(self, commit: str | None = None) -> dict:
        commit = commit or self.COMMIT_NUEVO
        return {"version": f"c-{commit[:7]}", "asset": f"Haru-c-{commit[:7]}", "tipo": "github-commit",
                "url": f"https://github.com/higurashi-ai/Haru/commit/{commit}", "tam": 0, "sha256": None,
                "commit": commit, "publicada": None}

    def sembrar(self, version: str) -> None:
        """Versión ya instalada por este registro: su entorno, el enlace «actual» y el estado."""
        self.dejar_en_disco(version)
        os.symlink(version, os.path.join(self.base, "actual"))
        self.util.guardar_json(self.motores.INSTALADOS, {"haru-mlx": {"version": version, "versiones": [version]}})

    def dejar_en_disco(self, version: str) -> str:
        """La carpeta de una versión con su ejecutable; devuelve la ruta de este."""
        ejecutable = os.path.join(self.base, version, ".venv", "bin", "python")
        os.makedirs(os.path.dirname(ejecutable), exist_ok=True)
        with open(ejecutable, "w", encoding="utf-8") as f:
            f.write(PYTHON_FALSO)
        os.chmod(ejecutable, 0o755)
        return ejecutable

    def doblar_entorno(self) -> None:
        """Sin clonar ni crear un entorno real: la etapa recibe su `.venv/bin/python` y el paquete en su ruta."""

        def entorno(m, info, etapa, al_progreso=None):
            ejecutable = os.path.join(etapa, m["binario"])
            os.makedirs(os.path.dirname(ejecutable), exist_ok=True)
            with open(ejecutable, "w", encoding="utf-8") as f:
                f.write(PYTHON_FALSO)
            os.chmod(ejecutable, 0o755)
            principal = os.path.join(etapa, m["principal"])
            os.makedirs(os.path.dirname(principal), exist_ok=True)
            with open(principal, "w", encoding="utf-8") as f:
                f.write("")
            return {}

        self.parchear(self.motores, "_instalar_entorno", entorno)

    @staticmethod
    def _raiz(binario: str) -> str:
        """La carpeta de la versión desde `<etapa>/.venv/bin/python`."""
        return os.path.dirname(os.path.dirname(os.path.dirname(binario)))

    def test_el_registro_declara_los_requisitos_y_el_modulo_principal(self):
        m = self.motores.registro()["haru-mlx"]
        self.assertEqual(m["origen"]["requisitos_lista"], ["mlx>=0.32", "tokenizers>=0.21,<1", "huggingface-hub>=0.26",
                                                           "numpy>=1.26", "scipy>=1.13", "soundfile>=0.13",
                                                           "websockets>=14"])
        self.assertEqual(m["principal"], "haru/haru_mlx/haru_mlx/session.py")

    def test_ultima_version_es_el_commit_fijado(self):
        """Con la fuente doble, la versión es c-69442f2 y el commit tiene 40 hexadecimales."""
        vistos = []

        def fuente(url):
            vistos.append(url)
            return {"sha": self.COMMIT_NUEVO}

        with parches_motores.parchear(self.motores, "_get_json", fuente):
            info = self.motores.ultima_version("haru-mlx")
        self.assertEqual(
            vistos,
            [f"https://api.github.com/repos/higurashi-ai/Haru/commits/{self.COMMIT_NUEVO}"],
        )
        self.assertEqual(info["version"], self.VERSION_NUEVA)
        self.assertEqual(info["commit"], self.COMMIT_NUEVO)
        self.assertRegex(info["commit"], r"\A[0-9a-f]{40}\Z")

    def test_con_humo_ok_actual_apunta_al_commit_nuevo(self):
        """Instalador doble y humo `_haru` doble «ok»."""
        self.sembrar(self.VERSION_ANTERIOR)
        self.doblar_entorno()
        vistos = []
        etapa = os.path.join(self.base, self.VERSION_NUEVA + ".incoming")

        def humo(binario, raiz):
            vistos.append((binario, raiz))
            return ("ok", "haru_mlx importa con MLX en gpu")

        with mock.patch.object(self.humo, "_haru", humo):
            r = self.motores.instalar("haru-mlx", lambda b: self.humo._haru(b, self._raiz(b)), self.info(),
                                       marcar_mala=True)
        self.assertEqual(r["version"], self.VERSION_NUEVA)
        self.assertEqual(os.readlink(os.path.join(self.base, "actual")), self.VERSION_NUEVA)
        self.assertEqual(os.readlink(os.path.join(self.base, "anterior")), self.VERSION_ANTERIOR)
        self.assertEqual(vistos, [(os.path.join(etapa, ".venv", "bin", "python"), etapa)])
        self.assertFalse(os.path.lexists(etapa))

    def test_humo_fallido_deja_actual_intacto_y_anota_el_commit(self):
        """Parte automática: `actual` sigue en el anterior y c-69442f2 queda en los malos."""
        self.sembrar(self.VERSION_ANTERIOR)
        self.doblar_entorno()
        with mock.patch.object(self.humo, "_haru", lambda b, r: ("fallo", "haru_mlx no importa")):
            with self.assertRaises(self.motores.SinMotor):
                self.motores.instalar("haru-mlx", lambda b: self.humo._haru(b, self._raiz(b)), self.info(),
                                      marcar_mala=True)
        self.assertEqual(os.readlink(os.path.join(self.base, "actual")), self.VERSION_ANTERIOR)
        self.assertEqual(sorted(self.motores.versiones_malas("haru-mlx")), [self.VERSION_NUEVA])
        self.assertFalse(os.path.lexists(os.path.join(self.base, self.VERSION_NUEVA + ".incoming")))

    def test_con_el_pin_revertido_se_ofrece_el_commit_anterior(self):
        """Vuelta atrás: con el pin nuevo vetado por un humo fallido, el canal ofrece solo c-7fe6b76 (la última buena
        instalada), sin tocar el registro; sin una anterior no inventa nada; e instalar a propósito el pin vetado no
        lo activa sin un humo que pase."""
        entrada = json.loads(json.dumps(self.motores.registro()["haru-mlx"]))
        entrada["origen"]["commit"] = self.COMMIT_ANTERIOR
        with parches_motores.parchear(self.motores, "registro", lambda: {"haru-mlx": entrada}), \
                parches_motores.parchear(self.motores, "_get_json", lambda url: {"sha": self.COMMIT_ANTERIOR}):
            info = self.motores.ultima_version("haru-mlx")
        self.assertEqual(info["version"], self.VERSION_ANTERIOR)
        self.assertEqual(info["commit"], self.COMMIT_ANTERIOR)
        # El pin nuevo falló el humo: queda malo y la instalación sigue en el anterior.
        self.util.guardar_json(self.motores.MALOS, {"haru-mlx": [self.VERSION_NUEVA]})
        self.util.guardar_json(self.motores.INSTALADOS, {"haru-mlx": {
            "version": self.VERSION_ANTERIOR, "commit": self.COMMIT_ANTERIOR,
            "versiones": [self.VERSION_ANTERIOR]}})
        entrada["origen"]["commit"] = self.COMMIT_NUEVO
        with parches_motores.parchear(self.motores, "registro", lambda: {"haru-mlx": entrada}), \
                parches_motores.parchear(self.motores, "_get_json", lambda url: {"sha": self.COMMIT_NUEVO}):
            info = self.motores.ultima_version("haru-mlx")
        self.assertEqual((info["version"], info["commit"], info.get("canal")),
                         (self.VERSION_ANTERIOR, self.COMMIT_ANTERIOR, "anterior"))
        # Sin una versión anterior instalada, el veto sigue cerrando el paso con un mensaje legible.
        self.util.guardar_json(self.motores.INSTALADOS, {})
        with parches_motores.parchear(self.motores, "registro", lambda: {"haru-mlx": entrada}), \
                parches_motores.parchear(self.motores, "_get_json", lambda url: {"sha": self.COMMIT_NUEVO}):
            with self.assertRaises(self.motores.SinMotor) as c:
                self.motores.ultima_version("haru-mlx")
        self.assertIn("no hay una versión anterior buena", str(c.exception))
        # El pin vetado sigue en disco como versión propia: es la vía que podría reenlazarlo sin probarlo.
        self.sembrar(self.VERSION_ANTERIOR)
        vetado = self.dejar_en_disco(self.VERSION_NUEVA)
        self.util.guardar_json(self.motores.INSTALADOS, {"haru-mlx": {
            "version": self.VERSION_ANTERIOR, "versiones": [self.VERSION_NUEVA, self.VERSION_ANTERIOR]}})
        self.motores.revertir_pin("haru-mlx", self.COMMIT_NUEVO, self.COMMIT_ANTERIOR, "el humo falló")
        actual = os.path.join(self.base, "actual")
        probados = []

        def humo(estado):
            return lambda binario: probados.append(binario) or (estado, "humo de la prueba")

        with self.assertRaises(self.motores.SinMotor):
            self.motores.instalar("haru-mlx", humo("fallo"), self.info())
        self.assertEqual(probados, [vetado])
        self.assertEqual(os.readlink(actual), self.VERSION_ANTERIOR)
        self.assertIn(self.VERSION_NUEVA, self.motores.versiones_malas("haru-mlx"))
        # Solo con el humo en verde se activa, se retira el veto con su auditoría y vuelve a mandar el registro.
        self.assertTrue(self.motores.instalar("haru-mlx", humo("ok"), self.info())["rehabilitada"])
        self.assertEqual(probados, [vetado, vetado])
        self.assertEqual(os.readlink(actual), self.VERSION_NUEVA)
        self.assertNotIn(self.VERSION_NUEVA, self.motores.versiones_malas("haru-mlx"))
        auditoria = self.util.leer_json(rutas.estado("estado.json"), {})["haru-mlx"]["rehabilitaciones"][-1]
        self.assertEqual((auditoria["version"], auditoria["automatica"]), (self.VERSION_NUEVA, True))
        self.assertTrue(auditoria["fecha"])
        self.assertIsNone(self.motores.pin_revertido("haru-mlx"))

    def test_la_reprueba_no_toca_un_destino_no_disponible(self):
        """Reprueba de un veto: sin su destino no se sondea ni se ejecuta la versión que sigue en disco."""
        self.sembrar(self.VERSION_NUEVA)
        self.parchear(self.motores, "destino_runtime_disponible", lambda ident: False)
        probados = []
        with self.assertRaises(self.motores.SinMotor) as c:
            self.motores.reprobar_version("haru-mlx", self.VERSION_NUEVA,
                                          lambda binario: probados.append(binario) or ("ok", ""), info=self.info())
        self.assertEqual(probados, [])
        self.assertIn("no se reprueba allí", str(c.exception))

    def test_rehabilitar_tolera_un_archivo_de_reversiones_sin_forma(self):
        for contenido in ("[1]", '{"haru-mlx": "c-69442f2"}'):
            with self.subTest(contenido):
                self.motores._anotar_malo("haru-mlx", self.VERSION_NUEVA, "la prueba de humo falló")
                with open(self.motores.REVERSIONES_PIN, "w", encoding="utf-8") as f:
                    f.write(contenido)
                r = self.motores.rehabilitar_version("haru-mlx", self.VERSION_NUEVA, motivo="probada a mano")
                self.assertTrue(r["rehabilitada"])
                self.assertIsNone(self.motores.pin_revertido("haru-mlx"))

    def test_sin_red_no_se_escribe_nada(self):
        """La fuente doble lanza URLError (lo que instalar_motor convierte en red_temporal)."""

        def sin_red(url):
            raise urllib.error.URLError("sin red")

        with parches_motores.parchear(self.motores, "_get_json", sin_red):
            with self.assertRaises(urllib.error.URLError):
                self.motores.ultima_version("haru-mlx")
        self.assertEqual(self.util.leer_json(self.motores.INSTALADOS, {}), {})
        self.assertEqual(self.util.leer_json(self.motores.MALOS, {}), {})

    def test_un_commit_que_github_no_confirma_no_se_instala(self):
        """Caso negativo: `_commit_fijado` falla cerrado si la API no devuelve ese mismo commit."""
        with parches_motores.parchear(self.motores, "_get_json", lambda url: {"sha": "0" * 40}):
            with self.assertRaises(self.motores.SinMotor) as c:
                self.motores.ultima_version("haru-mlx")
        self.assertIn("no confirma el commit fijado", str(c.exception))
