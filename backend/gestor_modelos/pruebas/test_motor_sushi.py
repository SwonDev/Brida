"""MOTOR-SUSHI: Sushi 1.9.2 como motor gestionado del registro y Looped Qwen4 35B A3B · T=3 en local.

Qué se prueba: la entrada del registro (origen GitHub con digest, versión fijada 1.9.2 y sin congelar: canal
«última estable verificada»), la resolución del canal con la API de GitHub simulada, la instalación por etapas con
descargador y humo dobles, el entorno que lleva HOME, temporales y cachés de HF a la biblioteca, la orden de
`sushi serve` por la vía real de `comando_backend`/`entorno_backend` de mcode-servidor (solo loopback, `--loop` y
`--loop-depth 3`, `--no-update-check`, `--log-file off`, id del catálogo) y la prueba de humo con un binario
simulado. Todo el estado va al sandbox de pruebas; no se arranca ningún servidor real ni se carga ningún peso.
"""

from __future__ import annotations

import contextlib
import importlib.machinery
import importlib.util
import io
import json
import os
import re
import shutil
import stat
import sys
import tempfile
import unittest
import urllib.error
from pathlib import Path
from unittest import mock

from gestor_modelos import estado_sistema, humo_motores, lanzador_sushi, motores, rutas, util
from gestor_modelos.pruebas import _parches_motores as parches_motores

ASSET = "sushi-bin-macos-arm64.tar.gz"
VERSION = "1.9.2"
SHA = "7837712cdeef413ff6c2d17bbf8a667651b42b824145029b6e923ebb6a8b1d85"
TAM = 103536253
# La release anterior, con los datos que publica GitHub: sirve para el canal (nunca se ofrece por debajo de la
# verificada) y para la vuelta atrás.
ANTERIOR = "1.8.1"
SHA_ANTERIOR = "8a4769d01ab019c7123b2ff987fbb41bce3ade6723f06ad1ca9f5811b9253cfc"
TAM_ANTERIOR = 103336307
MOTIVO_CONGELADA = ("El adaptador recurrente de Looped Qwen4 35B A3B se validó contra este build exacto; se "
                    "congela mientras se comprueba el canal de «última estable verificada».")
LIB = Path(__file__).resolve().parents[2]
# En la superposición la suite vive en <superposición>/gestor_modelos y los binarios en <superposición>/bin; en el
# borrador, en <borrador>/backend/{gestor_modelos,bin}. Se acepta la primera que exista.
MCODE = next(
    (
        p
        for p in (LIB / "bin" / "mcode-servidor", LIB.parent / "bin" / "mcode-servidor")
        if p.is_file()
    ),
    LIB / "bin" / "mcode-servidor",
)

# Binario simulado: contesta a --version y a --help como el de verdad (1.9.2). No sirve HTTP.
BINARIO_FALSO = """#!/bin/sh
case "$1" in
  --version) echo "sushi 1.9.2"; echo "mlx 0.32.3"; exit 0 ;;
  --help) cat <<'FIN'
Usage: sushi <command> [options]
  --host <ip>  --port <n>  --model <dir>  --model-dir <dir>
  --ssd-budget-gb <n> [deprecated; removed in Sushi 2.0 -- use --memory-budget-gb]
  --memory-budget-gb <n>  --loop <dir|off>  --loop-depth <T>
  --no-update-check  --log-file <path>
FIN
exit 0 ;;
esac
exit 0
"""

# Binario simulado de una release que ya no trae --ssd-budget-gb (lo que anuncia Sushi 2.0): el humo tiene que
# rechazarlo antes de que nadie promueva esa versión.
BINARIO_SIN_SSD = """#!/bin/sh
case "$1" in
  --version) echo "sushi 1.9.2"; exit 0 ;;
  --help) cat <<'FIN'
Usage: sushi <command> [options]
  --host <ip>  --port <n>  --model <dir>  --model-dir <dir>
  --memory-budget-gb <n>  --loop <dir|off>  --loop-depth <T>
  --no-update-check  --log-file <path>
FIN
exit 0 ;;
esac
exit 0
"""

# Servidor simulado para la prueba de punta a punta del cableado: responde /health y /v1/models con el nombre de la
# carpeta que recibe en --model, igual que Sushi con el id del catálogo. No carga pesos.
SERVIDOR_FALSO = f"#!{sys.executable}\n" + """import json, os, sys
from http.server import BaseHTTPRequestHandler, HTTPServer

args = sys.argv[1:]
modelo = args[args.index("--model") + 1]
puerto = int(args[args.index("--port") + 1])
ident = os.path.basename(modelo)


class H(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def do_GET(self):
        if self.path == "/health":
            cuerpo = {"status": "ok"}
        elif self.path == "/v1/models":
            cuerpo = {"object": "list", "data": [{"id": ident, "object": "model", "owned_by": "sushi"}]}
        else:
            cuerpo = {"ruta": self.path, "home": os.environ.get("HOME")}
        datos = json.dumps(cuerpo).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(datos)))
        self.end_headers()
        self.wfile.write(datos)


HTTPServer(("127.0.0.1", puerto), H).serve_forever()
"""


def _entrada() -> dict:
    return json.loads(json.dumps(motores.registro()["sushi"]))


def _release_github(version: str = VERSION, sha: str = SHA, *, tam: int = TAM,
                    draft: bool = False) -> dict:
    return {
        "draft": draft,
        "prerelease": False,
        "tag_name": f"v{version}",
        "published_at": "2026-12-05T08:00:56Z",
        "body": f"v{version}",
        "assets": [
            {
                "name": ASSET,
                "size": tam,
                "digest": f"sha256:{sha}",
                "browser_download_url": f"https://github.com/beamivalice/sushi/releases/"
                f"download/v{version}/{ASSET}",
            }
        ],
    }


class Api:
    """Doble de la API de GitHub: el listado del canal y las etiquetas exactas; apunta cada URL consultada."""

    def __init__(self, lista=(), exactas=None):
        self.lista, self.exactas, self.vistos = list(lista), exactas or {}, []

    def __call__(self, url):
        self.vistos.append(url)
        if "/releases?per_page=" in url:
            return self.lista
        etiqueta = url.rsplit("/releases/tags/", 1)[1]
        if etiqueta in self.exactas:
            return self.exactas[etiqueta]
        for rel in self.lista:
            if rel["tag_name"] == etiqueta:
                return rel
        raise urllib.error.HTTPError(url, 404, "no existe", {}, None)


def _volumen_de_prueba(caso: unittest.TestCase) -> str:
    """Volumen de datos simulado dentro del sandbox: el mismo efecto que GESTOR_PRUEBA_RAIZ, aplicado con rutas ya
    importado (el paquete lo carga antes que este módulo). La guardia exigir_nvme sigue siendo la real: es la que
    exige que el volumen exista y no sea el marcador de «sin montar»."""
    volumen = os.path.join(os.environ["GESTOR_PRUEBA"], "volumen")
    os.makedirs(volumen, exist_ok=True)
    parche = mock.patch.object(rutas, "NVME", volumen)
    parche.start()
    caso.addCleanup(parche.stop)
    return volumen


def _rutas_del_catalogo() -> tuple[str, str]:
    """El pack y el adaptador que declara el catálogo propuesto (el fixture es copia exacta de
    propuesta/catalogo-sushi.json): la prueba que lo arranca necesita que estén en DiscoTrabajo."""
    datos = json.loads(
        (Path(__file__).resolve().parent / "fixtures" / "catalogo-sushi.json").read_text(encoding="utf-8")
    )
    entrada = datos["looped-qwen4-35b-a3b"]
    extra = entrada.get("extra_args") or []
    adaptador = extra[extra.index("--loop") + 1] if "--loop" in extra else ""
    return str(entrada.get("ruta") or ""), adaptador


PACK_CATALOGO, ADAPTADOR_CATALOGO = _rutas_del_catalogo()


def _cargar_mcode():
    nombre = "mcode_servidor_motor_sushi"
    cargador = importlib.machinery.SourceFileLoader(nombre, str(MCODE))
    modulo = importlib.util.module_from_spec(
        importlib.util.spec_from_loader(nombre, cargador)
    )
    cargador.exec_module(modulo)
    return modulo


class TestRegistroSushi(unittest.TestCase):
    def setUp(self):
        if not rutas.aislado():
            self.fail("Esta prueba necesita GESTOR_PRUEBA")
        self.base = os.path.join(os.environ["GESTOR_PRUEBA"], "motor-sushi")
        os.makedirs(self.base, exist_ok=True)
        # El canal parte de la semilla del registro: sin estado previo que suba o baje la «última verificada».
        for ruta in (motores.INSTALADOS, motores.MALOS, motores.MARCADOR_VETOS):
            with contextlib.suppress(OSError):
                os.unlink(ruta)

    def test_entrada_del_registro_fija_1_9_2_en_el_canal_con_digest_y_sin_barra(self):
        m = motores.registro()["sushi"]
        self.assertEqual(m["gestion"], "registro")
        self.assertEqual(m["clase"], "runtime_dedicado")
        self.assertEqual(m["carpeta"], "sushi")
        self.assertEqual(m["licencia"], "MIT")
        self.assertEqual(m["tipo"], "chat")
        self.assertEqual(m["humo"], "sushi")
        origen = m["origen"]
        self.assertEqual(origen["tipo"], "github-release")
        self.assertEqual(origen["repo"], "beamivalice/sushi")
        self.assertEqual(origen["canal"], motores.CANAL_VERIFICADA)
        self.assertEqual(origen["ultima_verificada"], VERSION)
        self.assertNotIn("version_fijada", origen)
        self.assertNotIn("congelada", origen)
        self.assertIsNone(motores.congelada(origen))
        self.assertTrue(motores._canal_movil(m))
        self.assertEqual(origen["verificacion"], "digest")
        self.assertTrue(re.fullmatch(origen["asset"], ASSET))
        self.assertFalse(re.fullmatch(origen["asset"], "sushi-bin-macos-x86_64.tar.gz"))
        # El tarball trae una carpeta de primer nivel; el binario se declara dentro de ella.
        self.assertEqual(m["binario"], "sushi-macos-arm64/sushi")
        self.assertTrue(motores.instalable("sushi"))
        self.assertEqual(
            motores.modalidades("sushi"), ["texto", "codigo", "multimodal"]
        )
        modelos = {x["id"]: x for x in m["modelos_conocidos"]}
        self.assertEqual(
            modelos["looped-qwen4-35b-a3b"]["nombre"], "Looped Qwen4 35B A3B · T=3"
        )
        self.assertEqual(
            modelos["looped-qwen4-35b-a3b"]["repo"],
            "beamster/Qwen4-35B-A3B-Sushi-STQ-4bpw",
        )
        self.assertNotIn("deepseek-v41-flash-1017", modelos)

    def test_el_canal_ofrece_1_9_2_verificada_con_su_sha(self):
        """Con la fuente doble, la versión es 1.9.2, el canal es «verificada» y el sha256 tiene 64 hex."""
        api = Api([_release_github(), _release_github(ANTERIOR, SHA_ANTERIOR, tam=TAM_ANTERIOR)])
        with parches_motores.parchear(motores, "_get_json", api):
            info = motores.ultima_version("sushi")
        self.assertEqual(
            api.vistos,
            ["https://api.github.com/repos/beamivalice/sushi/releases?per_page=20"],
        )
        self.assertEqual(
            (info["version"], info["canal"], info["verificada"]),
            (VERSION, motores.CANAL_VERIFICADA, VERSION),
        )
        self.assertEqual((info["asset"], info["sha256"], info["tam"]), (ASSET, SHA, TAM))
        self.assertRegex(info["sha256"], r"\A[0-9a-f]{64}\Z")

    def test_sin_nada_mejor_en_el_listado_pide_la_etiqueta_de_la_verificada(self):
        """El canal nunca baja de la última verificada: con solo la anterior y una pre-release, pide v1.9.2."""
        api = Api(
            [_release_github(ANTERIOR, SHA_ANTERIOR, tam=TAM_ANTERIOR), _release_github("1.9.3rc1", "b" * 64)],
            {"v1.9.2": _release_github()},
        )
        with parches_motores.parchear(motores, "_get_json", api):
            info = motores.ultima_version("sushi")
        self.assertEqual(
            api.vistos[-1],
            "https://api.github.com/repos/beamivalice/sushi/releases/tags/v1.9.2",
        )
        self.assertEqual(
            (info["version"], info["canal"], info["sha256"]),
            (VERSION, motores.CANAL_VERIFICADA, SHA),
        )

    def test_una_release_mas_nueva_estable_con_digest_gana(self):
        """Descongelado: el canal ofrece la mejor estable con digest, no la versión fijada a mano."""
        api = Api([_release_github("1.9.3", "c" * 64), _release_github()])
        with parches_motores.parchear(motores, "_get_json", api):
            info = motores.ultima_version("sushi")
        self.assertEqual((info["version"], info["canal"]), ("1.9.3", motores.CANAL_VERIFICADA))

    def test_una_release_sin_digest_o_en_borrador_no_se_instala(self):
        sin_digest = _release_github()
        sin_digest["assets"][0].pop("digest")
        with parches_motores.parchear(motores, "_get_json", Api([], {"v1.9.2": sin_digest})):
            with self.assertRaises(motores.SinMotor):
                motores.ultima_version("sushi")
        with parches_motores.parchear(motores, "_get_json", Api([], {"v1.9.2": _release_github(draft=True)})):
            with self.assertRaises(motores.SinMotor):
                motores.ultima_version("sushi")

    def test_sin_red_no_se_escribe_nada(self):
        """La fuente doble lanza URLError (lo que instalar_motor convierte en red_temporal) y no queda estado."""

        def sin_red(url):
            raise urllib.error.URLError("sin red")

        with parches_motores.parchear(motores, "_get_json", sin_red):
            with self.assertRaises(urllib.error.URLError):
                motores.ultima_version("sushi")
        self.assertEqual(util.leer_json(motores.INSTALADOS, {}), {})
        self.assertEqual(util.leer_json(motores.MALOS, {}), {})


class TestEntornoYSesion(unittest.TestCase):
    def setUp(self):
        if not rutas.aislado():
            self.fail("Esta prueba necesita GESTOR_PRUEBA")
        _volumen_de_prueba(self)

    def test_home_temporales_y_cache_de_hf_quedan_en_la_biblioteca(self):
        env = lanzador_sushi.entorno_servidor()
        home = os.path.realpath(env["HOME"])
        self.assertEqual(home, os.path.realpath(rutas.SUSHI_HOME))
        self.assertTrue(home.startswith(os.path.realpath(os.environ["GESTOR_PRUEBA"])))
        for clave in ("TMPDIR", "HF_HOME", "HF_HUB_CACHE", "XDG_CACHE_HOME"):
            self.assertTrue(env[clave].startswith(env["HOME"]), clave)
            self.assertTrue(os.path.isdir(env[clave]), clave)
        self.assertEqual(env["HF_HUB_OFFLINE"], "1")

    def test_un_home_de_sandbox_propio_tambien_vale(self):
        home = os.path.join(self._base(), "home-propio")
        env = lanzador_sushi.entorno_servidor(home)
        self.assertEqual(env["HOME"], os.path.realpath(home))
        self.assertTrue(os.path.isdir(os.path.join(env["HOME"], "tmp")))

    def _base(self) -> str:
        base = os.path.join(os.environ["GESTOR_PRUEBA"], "motor-sushi")
        os.makedirs(base, exist_ok=True)
        return base


class TestComandoSushi(unittest.TestCase):
    def setUp(self):
        if not rutas.aislado():
            self.fail("Esta prueba necesita GESTOR_PRUEBA")
        _volumen_de_prueba(self)
        self.base = os.path.join(os.environ["GESTOR_PRUEBA"], "motor-sushi")
        os.makedirs(self.base, exist_ok=True)
        self.binario = os.path.join(self.base, "sushi")
        with open(self.binario, "w", encoding="utf-8") as f:
            f.write(BINARIO_FALSO)
        os.chmod(self.binario, os.stat(self.binario).st_mode | stat.S_IXUSR)
        self.pack = os.path.join(self.base, "pack")
        os.makedirs(self.pack, exist_ok=True)
        with open(os.path.join(self.pack, "config.json"), "w", encoding="utf-8") as f:
            f.write("{}")

    def _spec(self, **extra) -> dict:
        spec = {
            "motor": "sushi",
            "ruta": self.pack,
            "vision": True,
            "binario_forzado": self.binario,
            # Presupuesto fijo: si no, se mide el disco real de la máquina y el resultado depende de su uso.
            "ssd_budget_gb": 96,
        }
        spec.update(extra)
        return spec

    def test_la_orden_solo_escucha_en_loopback_con_id_del_catalogo_y_sin_avisos(self):
        args = lanzador_sushi.comando(
            self._spec(contexto=262144, ssd_budget_gb=96),
            "looped-qwen4-35b-a3b",
            28123,
        )
        self.assertEqual(args[0], self.binario)
        self.assertEqual(args[1], "serve")
        self.assertEqual(args[args.index("--host") + 1], "127.0.0.1")
        self.assertEqual(args[args.index("--port") + 1], "28123")
        self.assertEqual(args[args.index("--no-update-check")], "--no-update-check")
        self.assertEqual(args[args.index("--log-file") + 1], "off")
        self.assertEqual(args[args.index("--ssd-budget-gb") + 1], "96")
        self.assertEqual(args[args.index("--ctx-size") + 1], "262144")
        modelo = args[args.index("--model") + 1]
        self.assertEqual(os.path.basename(modelo), "looped-qwen4-35b-a3b")
        self.assertEqual(os.path.realpath(modelo), os.path.realpath(self.pack))
        # Sin --model-dir, Sushi descubre $HOME/.sushi/models y registra el pack como beamster/<repo>.
        self.assertEqual(args[args.index("--model-dir") + 1], os.path.dirname(modelo))
        self.assertEqual(
            os.path.basename(os.path.dirname(modelo)), "looped-qwen4-35b-a3b"
        )
        self.assertNotIn("--no-vision", args)

    def test_sin_vision_declarada_se_apaga_la_torre(self):
        args = lanzador_sushi.comando(
            self._spec(vision=False), "looped-qwen4-35b-a3b", 28124
        )
        self.assertIn("--no-vision", args)

    def test_los_extra_del_catalogo_no_pueden_cambiar_host_puerto_modelo_ni_home(self):
        for valor in (
            "--host",
            "--port",
            "--model",
            "--model-dir",
            "--no-update-check",
            "--log-file",
            "--api-key",
        ):
            with self.assertRaises(ValueError, msg=valor):
                lanzador_sushi.comando(
                    self._spec(extra_args=[valor, "0.0.0.0"]),
                    "looped-qwen4-35b-a3b",
                    28125,
                )

    def test_el_bucle_y_sus_pasadas_llegan_al_comando(self):
        adaptador = os.path.join(self.base, "adaptador")
        os.makedirs(adaptador, exist_ok=True)
        args = lanzador_sushi.comando(
            self._spec(extra_args=["--loop", adaptador, "--loop-depth", "3"]),
            "looped-qwen4-35b-a3b",
            28132,
        )
        self.assertEqual(args[args.index("--loop") + 1], os.path.realpath(adaptador))
        self.assertEqual(args[args.index("--loop-depth") + 1], "3")

    def test_un_adaptador_fuera_de_la_biblioteca_se_rechaza(self):
        # Carpetas del sistema, existentes y fuera de la biblioteca y del sandbox. No se usa el HOME: la prueba no lo lee.
        for carpeta in ("/etc", "/usr"):
            with self.assertRaises(ValueError, msg=carpeta):
                lanzador_sushi.comando(
                    self._spec(extra_args=["--loop", carpeta, "--loop-depth", "3"]),
                    "looped-qwen4-35b-a3b",
                    28133,
                )

    def test_profundidad_de_bucle_invalida_o_sin_valor_se_rechaza(self):
        adaptador = os.path.join(self.base, "adaptador")
        os.makedirs(adaptador, exist_ok=True)
        for arg in (["--loop-depth", "0"], ["--loop-depth", "9"], ["--loop"]):
            with self.assertRaises(ValueError, msg=str(arg)):
                lanzador_sushi.comando(
                    self._spec(extra_args=["--loop", adaptador] + arg),
                    "looped-qwen4-35b-a3b",
                    28134,
                )

    def test_loop_off_para_la_comparativa_del_mismo_servidor(self):
        args = lanzador_sushi.comando(
            self._spec(extra_args=["--loop", "off"]),
            "looped-qwen4-35b-a3b",
            28135,
        )
        self.assertEqual(args[args.index("--loop") + 1], "off")
        self.assertNotIn("--loop-depth", args)

    def test_pack_fuera_de_la_biblioteca_o_puerto_invalido_no_arranca(self):
        with self.assertRaises(ValueError):
            lanzador_sushi.comando(
                self._spec(ruta="/etc"), "looped-qwen4-35b-a3b", 28126
            )
        for puerto in (0, 80, 70000):
            with self.assertRaises(ValueError, msg=puerto):
                lanzador_sushi.comando(self._spec(), "looped-qwen4-35b-a3b", puerto)
        with self.assertRaises(ValueError):
            lanzador_sushi.comando(
                self._spec(ssd_budget_gb=2), "looped-qwen4-35b-a3b", 28127
            )

    def test_por_la_via_real_de_mcode_servidor(self):
        mcode = _cargar_mcode()
        gestor = mcode.Gestor.__new__(mcode.Gestor)
        gestor.catalogo = {}
        args = gestor.comando_backend(
            "looped-qwen4-35b-a3b", self._spec(ssd_budget_gb=96), puerto=28128
        )
        self.assertEqual(args[0], self.binario)
        self.assertEqual(args[args.index("--host") + 1], "127.0.0.1")
        self.assertEqual(args[args.index("--port") + 1], "28128")
        env = mcode.entorno_backend(self._spec())
        self.assertEqual(
            os.path.realpath(env["HOME"]), os.path.realpath(rutas.SUSHI_HOME)
        )
        self.assertEqual(env["HF_HUB_OFFLINE"], "1")
        self.assertTrue(callable(mcode.pids_sushi))

    @unittest.skipUnless(os.path.isdir(PACK_CATALOGO) and os.path.isdir(ADAPTADOR_CATALOGO),
                         "requiere los pesos reales del pack de Looped Qwen4 y su adaptador, que solo existen en el almacenamiento de datos del usuario")
    def test_la_entrada_del_catalogo_propuesto_llega_al_comando_de_arranque(self):
        # El fixture es copia exacta de `propuesta/catalogo-sushi.json`: la suite corre también desde el árbol
        # vivo, donde `propuesta/` no existe, y esta prueba no puede omitirse.
        fixture = Path(__file__).resolve().parent / "fixtures" / "catalogo-sushi.json"
        datos = json.loads(fixture.read_text(encoding="utf-8"))
        for raiz in (
            Path(__file__).resolve().parents[2],
            Path(__file__).resolve().parents[3],
        ):
            propuesto = raiz / "propuesta" / "catalogo-sushi.json"
            if propuesto.is_file():
                # Si el catálogo propuesto viaja al lado, no puede haber derivado del fixture.
                self.assertEqual(
                    json.loads(propuesto.read_text(encoding="utf-8")),
                    datos,
                    f"{propuesto} y el fixture de pruebas han divergido",
                )
        entrada = datos["looped-qwen4-35b-a3b"]
        self.assertEqual(entrada["motor"], "sushi")
        self.assertEqual(entrada["nombre"], "Looped Qwen4 35B A3B · T=3")
        # La clave del pack es la misma que lee el lanzador; «pesos» no vale.
        self.assertIn("ruta", entrada)
        self.assertNotIn("pesos", entrada)
        self.assertEqual(entrada["contexto"], 262144)
        self.assertEqual(
            entrada["pesos_gib"], 18.4
        )  # tabla Memory del README de Sushi 1.9.1
        self.assertNotIn("kv_kib_por_token", entrada)  # no documentado: pendiente
        self.assertNotIn("memoria_optima_gib", entrada)  # no documentado: pendiente
        self.assertEqual(len(entrada["extra_args"]), 4)
        self.assertEqual(entrada["extra_args"][0], "--loop")
        self.assertTrue(
            entrada["extra_args"][1].endswith("/AI/models/Looped-Qwen4-35B-A3B/sushi/default_t3")
        )
        self.assertEqual(entrada["extra_args"][2:], ["--loop-depth", "3"])
        spec = dict(entrada, binario_forzado=self.binario, ssd_budget_gb=96)
        args = lanzador_sushi.comando(spec, "looped-qwen4-35b-a3b", 28130)
        self.assertEqual(args[0], self.binario)
        self.assertEqual(args[1], "serve")
        self.assertEqual(args[args.index("--host") + 1], "127.0.0.1")
        self.assertEqual(args[args.index("--port") + 1], "28130")
        self.assertEqual(args[args.index("--ssd-budget-gb") + 1], "96")
        self.assertEqual(args[args.index("--ctx-size") + 1], "262144")
        self.assertEqual(
            os.path.realpath(args[args.index("--model") + 1]),
            os.path.realpath(entrada["ruta"]),
        )
        self.assertEqual(
            args[args.index("--loop") + 1],
            os.path.realpath(entrada["extra_args"][1]),
        )
        self.assertEqual(args[args.index("--loop-depth") + 1], "3")
        self.assertNotIn("--no-vision", args)

    def test_la_clave_vieja_pesos_no_arranca(self):
        spec = self._spec()
        spec.pop("ruta")
        spec["pesos"] = self.pack
        with self.assertRaises(ValueError):
            lanzador_sushi.comando(spec, "looped-qwen4-35b-a3b", 28131)

    def test_el_comando_usa_el_presupuesto_dinamico_si_el_catalogo_no_lo_fija(self):
        spec = self._spec()
        spec.pop("ssd_budget_gb")   # esta prueba verifica justo el cálculo dinámico
        with mock.patch.object(
            lanzador_sushi.procesos,
            "memoria_disponible",
            lambda: {"disponible_gib": 80.0},
        ):
            args = lanzador_sushi.comando(spec, "looped-qwen4-35b-a3b", 28129)
        self.assertEqual(args[args.index("--ssd-budget-gb") + 1], "64")

    def test_punta_a_punta_simulada_responde_health_y_el_id_del_catalogo(self):
        import socket
        import subprocess
        import time
        import urllib.request

        mcode = _cargar_mcode()
        binario = os.path.join(self.base, "sushi-servidor")
        with open(binario, "w", encoding="utf-8") as f:
            f.write(SERVIDOR_FALSO)
        os.chmod(binario, 0o755)
        with socket.socket() as s:
            s.bind(("127.0.0.1", 0))
            puerto = s.getsockname()[1]
        spec = self._spec(binario_forzado=binario)
        gestor = mcode.Gestor.__new__(mcode.Gestor)
        gestor.catalogo = {}
        args = gestor.comando_backend("looped-qwen4-35b-a3b", spec, puerto)
        proceso = subprocess.Popen(
            args,
            env=mcode.entorno_backend(spec),
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            start_new_session=True,
        )
        try:
            modelos = None
            for _ in range(80):
                try:
                    with urllib.request.urlopen(
                        f"http://127.0.0.1:{puerto}/v1/models", timeout=1
                    ) as r:
                        modelos = json.load(r)
                    break
                except OSError:
                    time.sleep(0.1)
            if modelos is None:
                self.fail("el servidor simulado no respondió")
            self.assertEqual(modelos["data"][0]["id"], "looped-qwen4-35b-a3b")
            with urllib.request.urlopen(
                f"http://127.0.0.1:{puerto}/health", timeout=2
            ) as r:
                self.assertEqual(json.load(r)["status"], "ok")
            with urllib.request.urlopen(f"http://127.0.0.1:{puerto}/", timeout=2) as r:
                self.assertEqual(
                    os.path.realpath(json.load(r)["home"]),
                    os.path.realpath(rutas.SUSHI_HOME),
                )
        finally:
            os.kill(proceso.pid, 15)
            proceso.wait(timeout=10)

    def test_la_guardia_de_memoria_ve_un_serve_pero_no_un_pull(self):
        from types import SimpleNamespace

        mcode = _cargar_mcode()
        ordenes = {
            "111": "/x/sushi pull beamster/demo",
            "222": "/x/sushi serve --model /p --port 1",
        }

        def falso(cmd, **kw):
            # La tabla completa se lee por el lector único (pids_de_patrones); las lecturas por PID, como antes.
            if "-axo" in cmd:
                return SimpleNamespace(stdout=b"111 /x/sushi pull beamster/demo\n"
                                      b"222 /x/sushi serve --model /p --port 1\n")
            if "comm=" in cmd:
                return SimpleNamespace(stdout=b"sushi\n")
            if "command=" in cmd:
                return SimpleNamespace(stdout=ordenes[cmd[-1]].encode())
            return SimpleNamespace(stdout="")

        with mock.patch.object(mcode.subprocess, "run", falso):
            self.assertEqual(mcode.pids_sushi(), ["222"])


class TestAvisoMemoria(unittest.TestCase):
    def setUp(self):
        if not rutas.aislado():
            self.fail("Esta prueba necesita GESTOR_PRUEBA")
        self.pack = os.path.join(os.environ["GESTOR_PRUEBA"], "pack-aviso")
        os.makedirs(self.pack, exist_ok=True)

    def _catalogo(self, **extra):
        entrada = {"motor": "sushi", "ruta": self.pack, "memoria_optima_gib": 80}
        entrada.update(extra)
        return {"looped-qwen4-35b-a3b": entrada}

    def test_avisa_si_el_presupuesto_dinamico_no_llega_al_optimo(self):
        # 100 × 0,80 = 80 GiB; el óptimo es 80, así que con 99 ya avisa.
        self.assertEqual(
            estado_sistema._aviso_memoria("sushi", self._catalogo(), disponible_gib=99),
            estado_sistema.TEXTO_AVISO_MEMORIA,
        )
        self.assertEqual(
            estado_sistema.TEXTO_AVISO_MEMORIA,
            "Rinde mejor con más memoria libre: libera otros modelos",
        )

    def test_no_avisa_si_cabe_o_si_el_modelo_no_esta_en_disco(self):
        self.assertIsNone(
            estado_sistema._aviso_memoria("sushi", self._catalogo(), disponible_gib=110)
        )
        sin_pack = self._catalogo(
            ruta=os.path.join(os.environ["GESTOR_PRUEBA"], "no-existe")
        )
        self.assertIsNone(
            estado_sistema._aviso_memoria("sushi", sin_pack, disponible_gib=100)
        )
        self.assertIsNone(
            estado_sistema._aviso_memoria("otro", self._catalogo(), disponible_gib=100)
        )


class TestPresupuestoSsd(unittest.TestCase):
    def test_ram_disponible_menos_la_reserva_del_veinte_por_ciento(self):
        self.assertEqual(lanzador_sushi.presupuesto_ssd_gb(120), 96)  # 120 × 0,80
        self.assertEqual(lanzador_sushi.presupuesto_ssd_gb(80), 64)  # 80 × 0,80
        self.assertEqual(lanzador_sushi.presupuesto_ssd_gb(60), 48)  # 60 × 0,80
        self.assertEqual(
            lanzador_sushi.presupuesto_ssd_gb(44), 35
        )  # 44 × 0,80 redondeado abajo

    def test_el_tope_de_96_gib_y_el_fallo_bajo_el_minimo(self):
        self.assertEqual(lanzador_sushi.presupuesto_ssd_gb(200), 96)
        with self.assertRaises(RuntimeError):
            lanzador_sushi.presupuesto_ssd_gb(
                22
            )  # 17,6 GiB: por debajo del mínimo de Sushi
        with self.assertRaises(RuntimeError):
            lanzador_sushi.presupuesto_ssd_gb(0)

    def test_si_no_se_puede_medir_la_ram_falla_en_vez_de_adivinar(self):
        with mock.patch.object(
            lanzador_sushi.procesos, "memoria_disponible", lambda: None
        ):
            with self.assertRaises(RuntimeError):
                lanzador_sushi.presupuesto_ssd_gb(None)


class TestHumo(unittest.TestCase):
    def setUp(self):
        if not rutas.aislado():
            self.fail("Esta prueba necesita GESTOR_PRUEBA")
        _volumen_de_prueba(self)
        self.base = os.path.join(os.environ["GESTOR_PRUEBA"], "motor-sushi")
        os.makedirs(self.base, exist_ok=True)

    def test_el_humo_esta_registrado_como_prueba_sin_modelo(self):
        self.assertIn("sushi", humo_motores.SIN_MODELO)
        self.assertIs(humo_motores.SIN_MODELO["sushi"], humo_motores._sushi)

    def test_un_binario_que_miente_sobre_su_version_falla(self):
        raiz = os.path.join(self.base, "1.8.1")
        os.makedirs(raiz, exist_ok=True)
        binario = os.path.join(raiz, "sushi-macos-arm64", "sushi")
        os.makedirs(os.path.dirname(binario), exist_ok=True)
        with open(binario, "w", encoding="utf-8") as f:
            f.write('#!/bin/sh\necho "sushi 0.9.9"\n')
        os.chmod(binario, os.stat(binario).st_mode | stat.S_IXUSR)
        estado, detalle = humo_motores._sushi(binario, raiz + ".incoming")
        self.assertEqual(estado, "fallo")
        self.assertIn("no informa 1.8.1", detalle)

    def test_si_falta_una_opcion_del_gestor_falla(self):
        raiz = os.path.join(self.base, "1.8.2")
        os.makedirs(raiz, exist_ok=True)
        binario = os.path.join(raiz, "sushi-macos-arm64", "sushi")
        os.makedirs(os.path.dirname(binario), exist_ok=True)
        with open(binario, "w", encoding="utf-8") as f:
            f.write(
                '#!/bin/sh\ncase "$1" in --version) echo "sushi 1.8.2";; --help) echo "Usage: sushi --host";; esac\n'
            )
        os.chmod(binario, os.stat(binario).st_mode | stat.S_IXUSR)
        estado, detalle = humo_motores._sushi(binario, raiz)
        self.assertEqual(estado, "fallo")
        self.assertIn("--no-update-check", detalle)

class BaseInstalacion(unittest.TestCase):
    """Base de las pruebas de instalación: la carpeta del motor, el estado y los enlaces viven en el sandbox, el motor
    no se trata como dedicado (así no se exige el volumen real) y no se mira ningún proceso vivo."""

    def setUp(self):
        if not rutas.aislado():
            self.fail("Esta prueba necesita GESTOR_PRUEBA")
        self.dir = tempfile.mkdtemp(prefix="sushi-instala-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(shutil.rmtree, self.dir, True)
        for ruta in (motores.INSTALADOS, motores.MALOS, motores.MARCADOR_VETOS):
            with contextlib.suppress(OSError):
                os.unlink(ruta)
        self.base = os.path.join(self.dir, "sushi")
        os.makedirs(self.base)
        self.parchear(motores, "carpeta", lambda ident: self.base)
        self.parchear(motores, "en_nvme", lambda ident: False)
        self.parchear(motores, "_versiones_en_uso", lambda base: set())

    def parchear(self, objeto, nombre, valor):
        parche = parches_motores.parchear(objeto, nombre, valor)
        parche.start()
        self.addCleanup(parche.stop)

    def info(self, version: str = VERSION, sha: str = SHA) -> dict:
        return {"version": version, "asset": ASSET, "sha256": sha, "tam": TAM, "commit": None,
                "url": f"https://github.com/beamivalice/sushi/releases/download/v{version}/{ASSET}",
                "publicada": "2026-12-05T08:00:56Z"}

    def sembrar(self, version: str) -> None:
        """Versión ya instalada por este registro: su carpeta, el enlace «actual» y el estado."""
        ejecutable = os.path.join(self.base, version, "sushi-macos-arm64", "sushi")
        os.makedirs(os.path.dirname(ejecutable), exist_ok=True)
        with open(ejecutable, "w", encoding="utf-8") as f:
            f.write(BINARIO_FALSO)
        os.chmod(ejecutable, 0o755)
        os.symlink(version, os.path.join(self.base, "actual"))
        util.guardar_json(motores.INSTALADOS, {"sushi": {"version": version, "versiones": [version]}})

    def doblar_descarga(self, binario: str = BINARIO_FALSO) -> list:
        """Sin red: el descargador deja un «tarball» y el extractor, el binario simulado en su carpeta de primer nivel."""
        descargados = []

        def descargar(url, destino, sha256, tam):
            descargados.append((url, sha256, tam))
            with open(destino, "wb") as f:
                f.write(b"tarball simulado")

        def extraer(archivo, destino):
            ejecutable = os.path.join(destino, "sushi-macos-arm64", "sushi")
            os.makedirs(os.path.dirname(ejecutable), exist_ok=True)
            with open(ejecutable, "w", encoding="utf-8") as f:
                f.write(binario)
            os.chmod(ejecutable, 0o755)

        self.parchear(motores, "_descargar", descargar)
        self.parchear(motores, "_extraer_paquete", extraer)
        return descargados

    def instantanea(self) -> tuple:
        """Todo lo que una instalación podría mover: carpetas, enlaces y estado."""
        enlaces = {n: os.readlink(os.path.join(self.base, n)) for n in sorted(os.listdir(self.base))
                   if os.path.islink(os.path.join(self.base, n))}
        return (sorted(os.listdir(self.base)), enlaces,
                util.leer_json(motores.INSTALADOS, {}), util.leer_json(motores.MALOS, {}))


class TestInstalacion(BaseInstalacion):
    """`actual` solo avanza a 1.9.2 si el humo pasa; si no, sigue en 1.8.1."""

    def setUp(self):
        super().setUp()
        self.sembrar(ANTERIOR)

    def test_con_humo_ok_actual_apunta_a_1_9_2(self):
        descargados = self.doblar_descarga()
        r = motores.instalar("sushi", lambda b: ("ok", "humo doble"), self.info(), marcar_mala=True)
        self.assertEqual(r["version"], VERSION)
        self.assertEqual(os.readlink(os.path.join(self.base, "actual")), VERSION)
        self.assertEqual(os.readlink(os.path.join(self.base, "anterior")), ANTERIOR)
        self.assertEqual(descargados, [(self.info()["url"], SHA, TAM)])
        estado = util.leer_json(motores.INSTALADOS, {})["sushi"]
        self.assertEqual((estado["version"], estado["sha256"], estado["verificada"]), (VERSION, SHA, VERSION))
        self.assertEqual(motores.version_verificada("sushi"), VERSION)
        self.assertFalse(os.path.lexists(os.path.join(self.base, VERSION + ".incoming")))
        self.assertTrue(os.path.isdir(os.path.join(self.base, ANTERIOR)))

    def test_si_el_humo_falla_actual_sigue_en_1_8_1_y_1_9_2_queda_mala(self):
        """El humo doble devuelve «fallo» con la anterior presente."""
        self.doblar_descarga()
        with self.assertRaises(motores.SinMotor):
            motores.instalar("sushi", lambda b: ("fallo", "no arranca"), self.info(), marcar_mala=True)
        self.assertEqual(os.readlink(os.path.join(self.base, "actual")), ANTERIOR)
        self.assertEqual(motores.versiones_malas("sushi"), {VERSION})   # El veto guarda su causa
        self.assertFalse(os.path.lexists(os.path.join(self.base, VERSION + ".incoming")))
        self.assertNotIn("verificada", util.leer_json(motores.INSTALADOS, {})["sushi"])

    def test_sin_ssd_budget_gb_en_el_help_el_humo_falla_y_no_se_promueve(self):
        """Caso negativo: si 1.9.2 retirara --ssd-budget-gb, el humo real lo dice, `actual` no se mueve y la versión
        queda anotada como mala (el lanzador no se cambia a ciegas)."""
        _volumen_de_prueba(self)
        self.doblar_descarga(BINARIO_SIN_SSD)
        with self.assertRaises(motores.SinMotor) as c:
            motores.instalar(
                "sushi",
                lambda b: humo_motores._sushi(b, os.path.dirname(os.path.dirname(b))),
                self.info(),
                marcar_mala=True,
            )
        self.assertIn("--ssd-budget-gb", str(c.exception))
        self.assertEqual(os.readlink(os.path.join(self.base, "actual")), ANTERIOR)
        self.assertEqual(motores.versiones_malas("sushi"), {VERSION})   # El veto guarda su causa

    def test_un_digest_distinto_del_publicado_no_se_instala(self):
        """El sha256 se comprueba al vuelo contra el publicado: con otro contenido, no se instala."""

        class Descarga(io.BytesIO):
            def __enter__(self):
                return self

            def __exit__(self, *a):
                return False

        destino = os.path.join(self.dir, "descarga.tar.gz")
        with mock.patch.object(motores.urllib.request, "urlopen", lambda *a, **k: Descarga(b"otro contenido")):
            with self.assertRaises(motores.SinMotor) as c:
                motores._descargar(self.info()["url"], destino, SHA, 1)
        self.assertIn("la huella no es la publicada", str(c.exception))


class TestCongelada(BaseInstalacion):
    """Con `congelada` presente, otra versión pedida no se instala y no se toca nada."""

    def setUp(self):
        super().setUp()
        self.entrada = _entrada()
        self.entrada["origen"]["canal"] = motores.CANAL_CONGELADA
        self.entrada["origen"]["version_fijada"] = VERSION
        self.entrada["origen"]["congelada"] = {"motivo": MOTIVO_CONGELADA}
        self.parchear(motores, "registro", lambda: {"sushi": self.entrada})
        self.sembrar(ANTERIOR)

    def test_otra_version_pedida_no_se_instala(self):
        antes = self.instantanea()
        llamadas = []
        with self.assertRaises(motores.SinMotor) as c:
            motores.instalar("sushi", lambda b: llamadas.append(b) or ("ok", "humo"), self.info("1.9.3"),
                             marcar_mala=True)
        self.assertIn("congelado", str(c.exception))
        self.assertIn(MOTIVO_CONGELADA, str(c.exception))
        self.assertEqual(llamadas, [])
        self.assertEqual(self.instantanea(), antes)

    def test_una_congelada_sin_motivo_documentado_falla_cerrada(self):
        antes = self.instantanea()
        for valor in (True, {}, {"motivo": "corto"}):
            self.entrada["origen"]["congelada"] = valor
            with self.assertRaises(motores.SinMotor, msg=repr(valor)):
                motores.instalar("sushi", lambda b: ("ok", "humo"), self.info("1.9.3"))
        self.assertEqual(self.instantanea(), antes)
