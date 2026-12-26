"""Pruebas del lanzador de nanoattention: no arranca sin validación del banco, con otra revisión o con la etiqueta
movida, con un binario distinto del validado, con opciones añadidas en la spec (también por prefijo), sin instalar,
con un shard que falta, con otro servidor vivo o con memoria cableada alta; arranca con la orden del adaptador, el
id del catálogo y el contexto acotado; el envoltorio no deja que un prefijo reasigne --tools; la orden real la
acepta el argparse del adaptador de la revisión fijada; el registro, el instalador y la instalación real fijan la
MISMA revisión (etiqueta anotada, commit y sha256 del binario); el canal «fijado» congela el motor sin tocar el
estado real; y el catálogo no cambia el motor por defecto. Los directorios de trabajo son temporales y se borran."""
from __future__ import annotations

import ast
import fcntl
import hashlib
import importlib
import importlib.machinery
import importlib.util
import io
import json
import os
import shutil
import subprocess
import sys
import tarfile
import tempfile
import time
import unittest
import urllib.error
from pathlib import Path
from types import SimpleNamespace
from unittest import mock

import gestor_modelos
from gestor_modelos import lanzador_nanoattention as LZ
from gestor_modelos import rutas
from gestor_modelos.pruebas import entorno
from gestor_modelos.pruebas import _parches_motores as parches_motores

PAQUETE = Path(gestor_modelos.__file__).resolve().parent
ADAPTADOR = PAQUETE / "adaptador_nanoattention.py"
MOTORES = PAQUETE / "motores.json"
BIN = Path(entorno.binarios(str(PAQUETE.parent)))
# En una superposición el servidor va junto al paquete (lib/mcode-servidor); instalado, en ~/.local/bin.
_SERVIDOR = BIN / "mcode-servidor"
if not _SERVIDOR.is_file():
    _SERVIDOR = PAQUETE.parent / "mcode-servidor"
SCRIPT = BIN / "nanoattention-actualizar"
TOOLCHAIN = BIN / "nanoattention-toolchain"
# Compilación real de la revisión fijada (su carpeta `actual`); sin la variable, esas pruebas se omiten.
INSTALACION = Path(os.environ.get("NANOATTENTION_INSTALACION_REAL") or os.devnull)
ORIGEN = INSTALACION / "ORIGEN.txt"
PYTHON = shutil.which("python3.12") or ""


def _tocar(ruta, contenido: bytes = b"") -> None:
    os.makedirs(os.path.dirname(ruta), exist_ok=True)
    with open(ruta, "wb") as f:
        f.write(contenido)


def _sha(ruta) -> str:
    with open(ruta, "rb") as f:
        return hashlib.sha256(f.read()).hexdigest()


def _ejecutable(ruta, contenido: bytes = b"#!/bin/sh\nexit 0\n") -> None:
    _tocar(ruta, contenido)
    os.chmod(ruta, 0o755)


GIT_FALSO = """#!/bin/sh
if [ "$1" = "clone" ]; then
  for destino in "$@"; do :; done
  mkdir -p "$destino/src/mega"
  printf '%s\n' \
    'pub const lfm_source = @embedFile("kernels.metal") ++ "\n" ++ @embedFile("fused.metal") ++ "\n" ++ @embedFile("decode.metal") ++ "\n" ++ @embedFile("prefill.metal") ++ "\n" ++ @embedFile("mlx.metal") ++' \
    '    "\n" ++ @embedFile("mlx2.metal") ++ "\n" ++ @embedFile("decode2.metal") ++ "\n" ++ @embedFile("exact2.metal");' > "$destino/src/mega/gpu.zig"
  exit 0
fi
if [ "$1" = "-C" ]; then
  shift 2
  case "$1" in
    rev-parse)
      case "$2" in
        *"^{}") echo "$FAKE_COMMIT" ;;
        *refs/tags/*) echo "$FAKE_OBJ" ;;
        *) echo "$FAKE_COMMIT" ;;
      esac ;;
  esac
  exit 0
fi
exit 0
"""
ZIG_FALSO = """#!/bin/sh
if [ "$1" = "version" ]; then echo 0.17.0; exit 0; fi
[ "$1" = "build" ] || exit 1
if [ -n "$FAKE_BUILDS" ]; then echo "$*" >> "$FAKE_BUILDS"; sleep 2; fi
mkdir -p zig-out/bin .zig-cache
printf '#!/bin/sh\\necho nano\\n' > zig-out/bin/nano
chmod 755 zig-out/bin/nano
"""
LEAN_FALSO = b'#!/bin/sh\necho "Lean (version 4.35.0, arm64-apple-darwin, commit 0)"\n'
PYTHON_FALSO = r"""#!/bin/sh
while [ "$1" = "-I" ] || [ "$1" = "-B" ]; do shift; done
case "$*" in
  *"sys.version_info"*) echo "${FAKE_PYTHON_VERSION:-3.12}"; exit 0 ;;
esac
if [ "$1" = "-m" ] && [ "$2" = "venv" ]; then
  mkdir -p "$3/bin"
  printf '%s\n' \
    '#!/bin/sh' \
    'while [ "$1" = "-I" ] || [ "$1" = "-B" ]; do shift; done' \
    'case "$*" in' \
    '  *"pip install"*)' \
    '    echo "$*" >> "$FAKE_TRANSFORMERS_LOG"' \
    '    if [ "${FAKE_TRANSFORMERS_FAIL:-}" = 1 ]; then echo "transformers install failed" >&2; exit 23; fi' \
    '    exit 0 ;;' \
    '  *"pip check"*) exit 0 ;;' \
    '  *"-c import transformers"*) echo 5.27.0; exit 0 ;;' \
    'esac' \
    'exit 0' > "$3/bin/python"
  chmod 755 "$3/bin/python"
  exit 0
fi
exec "$FAKE_REAL_PYTHON" "$@"
"""


def _lib_falsa(destino: str, runtimes: str, *, en_red: bool = False) -> str:
    """Un gestor_modelos mínimo para los scripts en subproceso: la detección de red va inyectada."""
    paquete = os.path.join(destino, "gestor_modelos")
    _tocar(os.path.join(paquete, "__init__.py"))
    _tocar(os.path.join(paquete, "rutas.py"), (
        "import os\n"
        f"RUNTIMES_DEDICADOS = {runtimes!r}\n"
        "SI = 'si'\n"
        "def permiso_ruta(r, permiso, *, archivo=False, avisos=None):\n"
        "    return SI if os.path.isfile(r) and os.access(r, permiso) else 'no'\n").encode())
    _tocar(os.path.join(paquete, "almacenamiento_config.py"), (
        "INACCESIBLE = 'inaccesible'\n"
        "def estado_ruta(r):\n    return 'existe', r\n"
        "def real_de_la_ruta(r):\n    return 'existe', r\n"
        f"def en_volumen_de_red(r):\n    return {en_red}\n").encode())
    return destino


def _tools_falsos(dir_: str) -> str:
    """Un tools/ mínimo: el MODEL_ID del adaptador upstream y un inkling_adapter que muestra lo que recibe."""
    tools = os.path.join(dir_, "tools")
    os.makedirs(tools)
    with open(os.path.join(tools, "codegraff_adapter.py"), "w", encoding="utf-8") as f:
        f.write("MODEL_ID = 'flint'\n")
    with open(os.path.join(tools, "inkling_adapter.py"), "w", encoding="utf-8") as f:
        f.write("import json, sys\nimport codegraff_adapter\n\n"
                "def main():\n"
                "    print(json.dumps({'model': codegraff_adapter.MODEL_ID, 'argv': sys.argv[1:]}))\n")
    return tools


class LanzadorNanoattention(unittest.TestCase):
    def setUp(self):
        self.lz = importlib.import_module("gestor_modelos.lanzador_nanoattention")
        self.dir = tempfile.mkdtemp(prefix="nanoattention-")
        self.addCleanup(shutil.rmtree, self.dir, True)
        self.raiz = os.path.join(self.dir, "runtime")
        self.version = os.path.join(self.raiz, "versiones", self.lz.VERSION)
        self.nano = os.path.join(self.version, "zig-out", "bin", "nano")
        _tocar(self.nano, b"binario de prueba")
        os.chmod(self.nano, 0o755)
        self.escribir_origen()
        os.symlink(f"versiones/{self.lz.VERSION}", os.path.join(self.raiz, "actual"))
        self.ckpt = os.path.join(self.dir, "Inkling-2-Mini")
        _tocar(os.path.join(self.ckpt, "config.json"), b"{}")
        _tocar(os.path.join(self.ckpt, "model.safetensors"))
        self.draft = os.path.join(self.dir, "Inkling-2-Mini-DFlash2")
        _tocar(os.path.join(self.draft, "config.json"), b"{}")
        _tocar(os.path.join(self.draft, "model.safetensors"))
        self.validar()
        self.otros = self.parchear("otros_servidores", return_value=[])
        self.wired = self.parchear("_wired_gib", return_value=5.0)
        self.spec = {"ruta": self.ckpt, "draft": self.draft, "contexto": 262144}

    def parchear(self, nombre, **kwargs):
        p = parches_motores.parchear(self.lz, nombre, **kwargs)
        self.addCleanup(p.stop)
        return p.start()

    def escribir_origen(self, commit: str | None = None, etiqueta: str | None = None) -> None:
        with open(os.path.join(self.version, "ORIGEN.txt"), "w", encoding="utf-8") as f:
            f.write("repo: justrach/nanoattention (público, MIT)\n"
                    f"{etiqueta or f'etiqueta: {self.lz.ETIQUETA} (objeto de etiqueta {self.lz.OBJETO_ETIQUETA}, '
                                'peel a commit)'}\n"
                    f"commit: {commit or self.lz.COMMIT}\n")

    def validar(self, commit: str | None = None, sha: str | None = None) -> None:
        datos = {"commit": commit or self.lz.COMMIT, "binario_sha256": sha or _sha(self.nano)}
        with open(os.path.join(self.raiz, ".validado.json"), "w", encoding="utf-8") as f:
            json.dump(datos, f)

    def comando(self):
        return self.lz.comando(self.spec, "inkling-2-mini", 8820, raiz=self.raiz)

    def test_registro_lanzador_y_script_fijan_la_misma_revision(self):
        with open(MOTORES, encoding="utf-8") as f:
            entrada = json.load(f)["nanoattention"]
        self.assertEqual(entrada["origen"]["commit"], self.lz.COMMIT)
        self.assertEqual(entrada["origen"]["etiqueta"], self.lz.ETIQUETA)
        self.assertEqual(entrada["origen"]["objeto_etiqueta"], self.lz.OBJETO_ETIQUETA)
        # La raíz del registro cuelga de `rutas.RUNTIMES_DEDICADOS`, la raíz de runtimes dedicados de Brida
        # que usan también el lanzador y el mantenedor.
        self.assertTrue(entrada["raiz"].startswith("{runtimes_dedicados}/"), entrada["raiz"])
        motores = importlib.import_module("gestor_modelos.motores")
        with mock.patch.object(rutas, "RUNTIMES_DEDICADOS", "/Volumes/Datos de prueba/AI/runtimes"):
            self.assertEqual(motores.ruta_registro(entrada["raiz"]), self.lz.raiz_nanoattention())
            self.assertEqual(motores.ruta_registro(entrada["binario"]),
                             os.path.join(self.lz.raiz_nanoattention(), "actual", "zig-out", "bin", "nano"))
        self.assertTrue(entrada["experimental"])
        self.assertEqual(entrada["contexto_max"], self.lz.CONTEXTO_MAX)

    @unittest.skipUnless(SCRIPT.is_file(), "requiere el mantenedor en el mismo árbol que la superposición")
    def test_el_mantenedor_fija_la_misma_etiqueta_objeto_y_commit(self):
        texto = SCRIPT.read_text(encoding="utf-8")
        lz = self.lz
        self.assertIn(f'ETIQUETA="{lz.ETIQUETA}"', texto)
        self.assertIn(f'OBJETO_ETIQUETA="{lz.OBJETO_ETIQUETA}"', texto)
        self.assertIn(f'COMMIT="{lz.COMMIT}"', texto)

    @unittest.skipUnless(ORIGEN.is_file(), "requiere la instalación real de nanoattention")
    def test_la_instalacion_real_fija_la_revision_y_el_sha_del_binario(self):
        lineas = ORIGEN.read_text(encoding="utf-8").splitlines()
        self.assertIn(f"commit: {self.lz.COMMIT}", lineas)
        self.assertTrue(any(ln.startswith(f"etiqueta: {self.lz.ETIQUETA} (objeto de etiqueta "
                                         f"{self.lz.OBJETO_ETIQUETA}") for ln in lineas))
        sha = next((ln.split(":", 1)[1].strip() for ln in lineas if ln.startswith("binario_sha256:")), None)
        self.assertRegex(sha or "", r"^[0-9a-f]{64}$")
        self.assertEqual(_sha(INSTALACION / "zig-out" / "bin" / "nano"), sha)

    def test_sin_validacion_no_arranca(self):
        os.remove(os.path.join(self.raiz, ".validado.json"))
        with self.assertRaisesRegex(self.lz.NoArrancaError, "no está validado"):
            self.comando()

    def test_validacion_de_otra_revision_no_arranca(self):
        self.validar(commit="0" * 40)
        with self.assertRaisesRegex(self.lz.NoArrancaError, "no corresponde a la revisión activa"):
            self.comando()

    def test_validacion_que_no_es_un_objeto_no_arranca(self):
        with open(os.path.join(self.raiz, ".validado.json"), "w", encoding="utf-8") as f:
            json.dump([], f)
        with self.assertRaisesRegex(self.lz.NoArrancaError, "no corresponde a la revisión activa"):
            self.comando()

    def test_binario_distinto_del_validado_no_arranca(self):
        _tocar(self.nano, b"otro binario")
        with self.assertRaisesRegex(self.lz.NoArrancaError, "cambió desde la validación"):
            self.comando()

    def test_spec_con_otro_binario_no_arranca(self):
        self.spec["binario"] = "/otro/nano"
        with self.assertRaisesRegex(self.lz.NoArrancaError, "solo arranca con su binario validado"):
            self.comando()

    def test_commit_como_subcadena_no_cuenta_como_instalado(self):
        self.escribir_origen(commit=f"{self.lz.COMMIT}0")
        with self.assertRaisesRegex(self.lz.NoArrancaError, "commit válido"):
            self.comando()

    def test_etiqueta_movida_a_otro_objeto_no_cuenta_como_instalada(self):
        self.escribir_origen(etiqueta=f"etiqueta: {self.lz.ETIQUETA} (objeto de etiqueta {'0' * 40}, peel a commit)")
        with self.assertRaisesRegex(self.lz.NoArrancaError, "la etiqueta de la revisión activa no coincide"):
            self.comando()

    def test_version_activa_de_otra_revision_sin_validar_no_arranca(self):
        self.escribir_origen(commit="1" * 40)
        with self.assertRaisesRegex(self.lz.NoArrancaError, "no corresponde a la revisión activa"):
            self.comando()

    def test_otro_servidor_vivo_no_arranca(self):
        self.otros.return_value = ["pid 7: mtplx serve"]
        with self.assertRaisesRegex(self.lz.NoArrancaError, "1 servidores de modelos vivos"):
            self.comando()

    def test_memoria_cableada_alta_no_arranca(self):
        self.wired.return_value = 20.0
        with self.assertRaisesRegex(self.lz.NoArrancaError, "≤ 12 GB"):
            self.comando()

    def test_checkpoint_incompleto_no_arranca(self):
        os.remove(os.path.join(self.ckpt, "config.json"))
        with self.assertRaisesRegex(self.lz.NoArrancaError, "falta el checkpoint"):
            self.comando()

    def test_checkpoint_con_un_shard_que_falta_no_arranca(self):
        with open(os.path.join(self.ckpt, "model.safetensors.index.json"), "w", encoding="utf-8") as f:
            json.dump({"weight_map": {"a": "model-1-of-2.safetensors", "b": "model-2-of-2.safetensors"}}, f)
        _tocar(os.path.join(self.ckpt, "model-1-of-2.safetensors"))
        with self.assertRaisesRegex(self.lz.NoArrancaError, "faltan shards"):
            self.comando()

    def test_orden_de_arranque_con_id_del_catalogo_y_contexto_acotado(self):
        orden = self.comando()
        self.assertEqual(orden[orden.index("--id") + 1], "inkling-2-mini")
        self.assertEqual(orden[orden.index("--port") + 1], "8820")
        self.assertEqual(orden[orden.index("--context") + 1], "32768")
        self.assertNotIn("--draft", orden)   # 32K: el banco no demostró paridad; se sirve base
        self.assertEqual(orden[orden.index("--loop-passes") + 1], "3")
        self.assertEqual(orden[orden.index("--loopcd") + 1], "hidden")
        self.assertEqual(orden[orden.index("--drop-knob") + 1], "d2_gate")
        self.assertNotIn("--knob", orden)   # el adaptador upstream no lo tiene: sería «--knobs» abreviado
        self.assertEqual(orden[orden.index("--binary") + 1],
                         os.path.realpath(os.path.join(self.raiz, "actual", "zig-out", "bin", "nano")))

    def test_el_preset_llega_entero_al_adaptador_y_d2_gate_va_apagado(self):
        # Un doble con el argparse del upstream (admite abreviaturas): «--knob x» acabaría en «--knobs x».
        tools = os.path.join(self.dir, "tools-argparse")
        _tocar(os.path.join(tools, "codegraff_adapter.py"), b"MODEL_ID = 'flint'\n")
        _tocar(os.path.join(tools, "inkling_adapter.py"), (
            "import argparse, json, os\n"
            "def main():\n"
            "    p = argparse.ArgumentParser()\n"
            "    p.add_argument('checkpoint')\n"
            "    for o in ('--engine', '--binary', '--knobs', '--draft', '--loop-passes', '--loopcd',\n"
            "              '--loopcd-omega', '--port', '--context'):\n"
            "        p.add_argument(o)\n"
            "    a = p.parse_args()\n"
            "    print(json.dumps({'knobs': a.knobs, 'apagados': os.environ.get('NANO_DROP_KNOBS')}))\n").encode())
        orden = self.comando()
        preset = orden[orden.index("--knobs") + 1]
        orden[orden.index("--tools") + 1] = tools
        salida = subprocess.run([sys.executable, *orden[1:]], capture_output=True, text=True,
                                env={**os.environ, "NANO_DROP_KNOBS": "heredado", "PYTHONDONTWRITEBYTECODE": "1"})
        self.assertEqual(salida.returncode, 0, salida.stderr[-300:])
        self.assertTrue(preset.endswith("inkling.json"), preset)
        self.assertEqual(json.loads(salida.stdout), {"knobs": preset, "apagados": "d2_gate"})

    def test_sobre_el_contexto_de_paridad_se_sirve_sin_drafter(self):
        # A 32K el banco dio divergencia base/draft y ninguna ventaja: se sirve base, sin --draft.
        orden = self.lz.comando({**self.spec, "contexto": 32768}, "inkling-2-mini", 8820, raiz=self.raiz)
        self.assertNotIn("--draft", orden)
        self.assertEqual(orden[orden.index("--context") + 1], "32768")
        # En el contexto validado (8K) sí se usa el drafter.
        orden_8k = self.lz.comando({**self.spec, "contexto": 8192}, "inkling-2-mini", 8820, raiz=self.raiz)
        self.assertEqual(orden_8k[orden_8k.index("--draft") + 1], self.draft)

    def test_extra_args_no_se_admiten_tampoco_por_prefijo(self):
        for extra in (["--lsa"], ["--contex", "262144"], ["--bin=/otro/nano"], ["--eng", "mlx"]):
            with self.subTest(extra=extra):
                self.spec["extra_args"] = extra
                with self.assertRaisesRegex(self.lz.NoArrancaError, "extra_args no está admitido"):
                    self.comando()

    def test_la_raiz_no_depende_del_troncal(self):
        with mock.patch.object(rutas, "RUNTIMES_DEDICADOS", "/tmp/runtimes-dedicados"):
            self.assertEqual(self.lz.raiz_nanoattention(), "/tmp/runtimes-dedicados/nanoattention")

    def test_la_revision_activa_puede_ser_la_anterior(self):
        vieja = os.path.join(self.raiz, "versiones", "v0.3.4-b5f30899")
        binario = os.path.join(vieja, "zig-out", "bin", "nano")
        _tocar(binario, b"binario anterior")
        os.chmod(binario, 0o755)
        _tocar(os.path.join(vieja, "ORIGEN.txt"),
               b"repo: justrach/nanoattention (MIT)\n"
               b"etiqueta: v0.3.4 (objeto de etiqueta a542450cbaacf052a6907490a893bf0d2a141486, peel a commit)\n"
               b"commit: b5f30899256a62a8095a61c06825faefade18c99\n")
        os.remove(os.path.join(self.raiz, "actual"))
        os.symlink("versiones/v0.3.4-b5f30899", os.path.join(self.raiz, "actual"))
        self.validar(commit="b5f30899256a62a8095a61c06825faefade18c99", sha=_sha(binario))
        orden = self.lz.comando(self.spec, "inkling-2-mini", 8820, raiz=self.raiz)
        self.assertEqual(orden[orden.index("--binary") + 1], os.path.realpath(binario))

    def test_motivo_no_arranca_es_none_si_esta_listo_y_el_motivo_si_no(self):
        self.assertIsNone(self.lz.motivo_no_arranca(self.spec, "inkling-2-mini", 8820, raiz=self.raiz))
        os.remove(os.path.join(self.raiz, ".validado.json"))
        self.assertIn("no está validado", self.lz.motivo_no_arranca(self.spec, "inkling-2-mini", 8820, raiz=self.raiz))


class AdaptadorNanoattention(unittest.TestCase):
    def ejecutar(self, tools: str, *argumentos: str) -> subprocess.CompletedProcess:
        return subprocess.run([sys.executable, str(ADAPTADOR), "--id", "inkling-2-mini", "--tools", tools,
                               *argumentos],
                              capture_output=True, text=True, env={**os.environ, "PYTHONDONTWRITEBYTECODE": "1"})

    def test_sirve_el_id_pedido_y_reenvia_el_resto_de_argumentos(self):
        dir_ = tempfile.mkdtemp(prefix="adaptador-")
        self.addCleanup(shutil.rmtree, dir_, True)
        tools = _tools_falsos(dir_)
        salida = self.ejecutar(tools, "/ruta/checkpoint", "--engine", "native", "--port", "8820")
        self.assertEqual(salida.returncode, 0, salida.stderr[-300:])
        datos = json.loads(salida.stdout)
        self.assertEqual(datos["model"], "inkling-2-mini")
        self.assertEqual(datos["argv"], ["/ruta/checkpoint", "--engine", "native", "--port", "8820"])

    def test_un_prefijo_no_reasigna_tools(self):
        dir_ = tempfile.mkdtemp(prefix="adaptador-")
        self.addCleanup(shutil.rmtree, dir_, True)
        tools = _tools_falsos(dir_)
        salida = self.ejecutar(tools, "--to", "/otro", "/ruta/checkpoint")
        self.assertEqual(salida.returncode, 0, salida.stderr[-300:])
        datos = json.loads(salida.stdout)
        self.assertEqual(datos["model"], "inkling-2-mini")
        self.assertEqual(datos["argv"], ["--to", "/otro", "/ruta/checkpoint"])

    @unittest.skipUnless(ORIGEN.is_file() and os.path.isfile(PYTHON),
                         "requiere la instalación real de nanoattention")
    def test_la_orden_real_llega_a_nano_con_el_preset_y_d2_gate_apagado(self):
        lz = importlib.import_module("gestor_modelos.lanzador_nanoattention")
        dir_ = tempfile.mkdtemp(prefix="nanoattention-real-")
        self.addCleanup(shutil.rmtree, dir_, True)
        version = os.path.realpath(INSTALACION)
        raiz = os.path.join(dir_, "runtime")
        os.makedirs(raiz)
        os.symlink(version, os.path.join(raiz, "actual"))
        binario = os.path.join(version, "zig-out", "bin", "nano")
        with open(os.path.join(raiz, ".validado.json"), "w", encoding="utf-8") as f:
            json.dump({"commit": lz.COMMIT, "binario_sha256": _sha(binario)}, f)
        ckpt, draft = os.path.join(dir_, "ckpt"), os.path.join(dir_, "draft")
        for carpeta in (ckpt, draft):
            _tocar(os.path.join(carpeta, "config.json"),
                   b'{"text_config": {"model_max_length": 262144, "unpadded_vocab_size": 9}, "eos_token_id": 1}')
            _tocar(os.path.join(carpeta, "model.safetensors"))
        with parches_motores.parchear(lz, "otros_servidores", return_value=[]), \
                parches_motores.parchear(lz, "_wired_gib", return_value=5.0):
            orden = lz.comando({"ruta": ckpt, "draft": draft}, "inkling-2-mini", 8820, raiz=raiz)
        # Se intercepta la orden de `nano` que compone el adaptador real, antes de cargar tokenizador o pesos.
        espia = ("import json, runpy, sys\n"
                 "sys.path.insert(0, sys.argv[2])\n"
                 "import inkling_adapter\n"
                 "real = inkling_adapter.native_command\n"
                 "def mirar(*a, **k):\n"
                 "    print(json.dumps(real(*a, **k)))\n"
                 "    raise SystemExit(0)\n"
                 "inkling_adapter.native_command = mirar\n"
                 "runpy.run_path(sys.argv[1])['main'](sys.argv[3:])\n")
        salida = subprocess.run([orden[0], "-c", espia, orden[1], orden[orden.index("--tools") + 1], *orden[2:]],
                                capture_output=True, text=True, timeout=120,
                                env={**os.environ, "PYTHONDONTWRITEBYTECODE": "1"})
        self.assertEqual(salida.returncode, 0, salida.stderr[-400:])
        nano = json.loads(salida.stdout)
        self.assertEqual(nano[1], "session")
        self.assertTrue(os.path.isfile(nano[nano.index("--knobs") + 1]), nano)
        self.assertIn("d2_gate=false", nano)


class DeteccionNanoattention(unittest.TestCase):
    """La versión activa se lee de la raíz declarada por el motor con mantenedor propio; los demás, de su carpeta."""

    def setUp(self):
        self.motores = importlib.import_module("gestor_modelos.motores")
        self.raiz = tempfile.mkdtemp(prefix="nanoattention-det-")
        self.addCleanup(shutil.rmtree, self.raiz, True)

    def registro(self, entrada):
        p = parches_motores.parchear(self.motores, "registro", return_value={"nanoattention": entrada})
        self.addCleanup(p.stop)
        p.start()

    def test_devuelve_la_version_activa_de_la_raiz_declarada(self):
        self.registro({"gestion": "actualizador", "raiz": self.raiz, "version_raiz": True})
        os.makedirs(os.path.join(self.raiz, "versiones", LZ.VERSION))
        os.symlink(f"versiones/{LZ.VERSION}", os.path.join(self.raiz, "actual"))
        self.assertEqual(self.motores.version_instalada("nanoattention"), f"versiones/{LZ.VERSION}")

    def test_sin_enlace_actual_no_hay_version(self):
        self.registro({"gestion": "actualizador", "raiz": self.raiz, "version_raiz": True})
        self.assertIsNone(self.motores.version_instalada("nanoattention"))

    def test_actualizador_con_raiz_sin_version_raiz_no_cambia_de_sitio(self):
        gestor = os.path.join(self.raiz, "gestor")
        os.makedirs(os.path.join(gestor, "versiones", "1.0"))
        os.symlink("versiones/1.0", os.path.join(gestor, "actual"))
        self.registro({"gestion": "actualizador", "raiz": self.raiz})   # la raíz no tiene «actual»
        with parches_motores.parchear(self.motores, "carpeta", return_value=gestor):
            self.assertEqual(self.motores.version_instalada("nanoattention"), "versiones/1.0")

    def test_motor_sin_raiz_declarada_sigue_bajo_la_carpeta_del_gestor(self):
        self.registro({"gestion": "registro"})
        os.makedirs(os.path.join(self.raiz, "versiones", "1.0"))
        os.symlink("versiones/1.0", os.path.join(self.raiz, "actual"))
        with parches_motores.parchear(self.motores, "carpeta", return_value=self.raiz):
            self.assertEqual(self.motores.version_instalada("nanoattention"), "versiones/1.0")

    @unittest.skipUnless(ORIGEN.is_file(), "requiere la instalación real de nanoattention")
    def test_la_version_instalada_real_llega_al_canal_de_r4_06a(self):
        motores = self.motores
        with parches_motores.parchear(motores, "registro", return_value=json.loads(MOTORES.read_text("utf-8"))), \
                mock.patch.object(rutas, "RUNTIMES_DEDICADOS", str(INSTALACION.parent.parent)):
            self.assertTrue(motores.instalado("nanoattention"))
            self.assertEqual(motores.version_instalada("nanoattention"), f"versiones/{LZ.VERSION}")


class CanalFijadoR406a(unittest.TestCase):
    """El canal «fijado» congela el motor y se ve en el inventario sin aplicar actualizaciones (estado aislado)."""

    def setUp(self):
        self.ae = importlib.import_module("gestor_modelos.actualizaciones_elemento")
        # Instalación mínima del actualizador en el sandbox: el inventario solo lista motores instalados.
        from gestor_modelos import motores, rutas
        self._raiz_motor = os.path.join(rutas.RUNTIMES_DEDICADOS, "nanoattention")
        # La guarda borra `self._raiz_motor` al terminar: fuera de un sandbox tocaría el runtime real de nanoattention.
        # Se exige un modo aislado y que la ruta cuelgue de la raíz de pruebas antes de escribir o borrar nada.
        self._exigir_sandbox(rutas)
        version = os.path.join(self._raiz_motor, "versiones", LZ.VERSION, "zig-out", "bin")
        os.makedirs(version, exist_ok=True)
        binario = os.path.join(version, "nano")
        with open(binario, "w", encoding="utf-8") as f:
            f.write("#!/bin/sh\nexit 0\n")
        os.chmod(binario, 0o755)
        if not os.path.lexists(os.path.join(self._raiz_motor, "actual")):
            os.symlink(f"versiones/{LZ.VERSION}", os.path.join(self._raiz_motor, "actual"))
        self.addCleanup(shutil.rmtree, self._raiz_motor, True)
        self.assertTrue(motores.instalado("nanoattention"))

    def _exigir_sandbox(self, rutas):
        """Falla antes de escribir si la carpeta del motor no cuelga de un sandbox de pruebas.

        `addCleanup` borra `self._raiz_motor` al terminar. Fuera de la suite (`unittest` directo) esa carpeta sería
        `{NVME}/runtimes/nanoattention`, el runtime REAL del usuario: la prueba crearía una versión falsa y lo borraría.
        Por eso se exige modo aislado y que la ruta viva dentro del espacio reservado de pruebas (`GESTOR_PRUEBA` o su
        raíz de pruebas); si no, la prueba falla con mensaje claro y no borra nada.
        """
        if not rutas.aislado():
            self.fail("CanalFijadoR406a escribe y borra un runtime: solo con GESTOR_PRUEBA (prueba aislada)")
        real = os.path.realpath(self._raiz_motor)
        for raiz in (rutas.PRUEBA, rutas.NVME_PRUEBAS):
            raiz = os.path.realpath(raiz) if raiz else ""
            if not raiz:
                continue
            try:
                if real != raiz and os.path.commonpath((real, raiz)) == raiz:
                    return
            except ValueError:
                continue
        self.fail(f"la carpeta del motor no cuelga del sandbox de pruebas: {real}")

    def test_un_motor_actualizador_aparece_y_se_puede_fijar(self):
        version = LZ.VERSION
        res = self.ae.canal({"elemento": "motor:nanoattention", "canal": "fijado",
                             "fijada": version, "automatico": False})
        self.assertEqual(res["estado"], "completado", res.get("error"))
        self.assertEqual(res["canal"], "fijado")
        self.assertEqual(res["fijada"], version)
        elementos = self.ae.elementos(categoria="motor")["elementos"]
        nano = next(e for e in elementos if e["id"] == "motor:nanoattention")
        self.assertEqual(nano["gestion"], "actualizador")
        self.assertEqual(nano["canal"], "fijado")
        self.assertEqual(nano["estado"], "fijado")
        self.assertEqual(nano["instalada"], f"versiones/{version}")
        por_id = {a["id"]: a for a in nano["acciones"]}
        self.assertFalse(por_id["comprobar"]["habilitada"])
        self.assertIn("propio actualizador", por_id["comprobar"]["motivo"])
        self.assertFalse(por_id["actualizar"]["habilitada"])
        self.assertTrue(por_id["canal"]["habilitada"])

    def test_el_canal_no_toca_el_estado_real(self):
        from gestor_modelos import rutas
        sandbox = os.environ.get("GESTOR_PRUEBA")
        self.assertTrue(sandbox, "la suite aísla cada archivo con GESTOR_PRUEBA")
        self.assertTrue(os.path.realpath(rutas.estado("actualizaciones-elementos.json")).startswith(
            os.path.realpath(sandbox)))


class _Ejecutado(Exception):
    """Marca que `exec_backend` llegó a ejecutarse (en producción no vuelve)."""


class ServirModeloTodosLosCaminos(unittest.TestCase):
    """Ejecuta `servir_modelo` del mcode-servidor real (extraído con AST) por todos sus caminos, sin lanzar nada.

    Es la prueba que habría cazado el NameError de `_no_arranca_nanoattention`: la guarda de nanoattention se
    ejecuta dentro de `servir_modelo`, así que la función tiene que bastarse sola con un espacio de nombres mínimo.
    """

    def setUp(self):
        self.nodo = entorno.nodo_servidor("servir_modelo")
        self.liberados = []
        self.ejecutados = []
        self.motivo_nano = None
        self.nano = mock.patch("gestor_modelos.lanzador_nanoattention.motivo_no_arranca",
                               side_effect=lambda spec, ident, puerto: self.motivo_nano)
        self.nano.start()
        self.addCleanup(self.nano.stop)

    def servir(self, spec, *, catalogo=None, liberar=(True, ""), motor=None, binario=None, no_cabe=None,
               detener=False):
        catalogo = catalogo if catalogo is not None else {"m": spec}
        gestor = SimpleNamespace(refrescar_catalogo=lambda: None, catalogo=catalogo,
                                 comando_backend=lambda ident, s, puerto: ["comando"])
        def ejecutar(*args):
            self.ejecutados.append(args)
            if detener:   # en producción exec_backend sustituye el proceso y no vuelve; el doble lo imita
                raise _Ejecutado()

        ns = {
            "gestor": gestor,
            "spec_con_motor": lambda s, m: s,
            "wired_gib": lambda: 40.0,
            "memoria_estimada_gib": lambda i, s: (30.0, "estimado"),
            "motivo_no_cabe": lambda *a: no_cabe,
            "_hay_exclusivo": lambda i, s: False,
            "preparar_orden_backend": lambda i, s, puerto: ["comando"],
            "_liberar_para": lambda i, s: (self.liberados.append(i), liberar)[1],
            "anotar_rechazo": lambda *a: None,
            "MOTIVO_SIN_MEDIDA": "sin medida",
            "exec_backend": ejecutar,
            "time": time,
            "sys": sys,
        }
        exec(compile(ast.Module([self.nodo], []), "mcode-servidor", "exec"), ns)
        return ns["servir_modelo"]("m", 8822, motor, binario)

    def test_modelo_desconocido_sale_con_2(self):
        self.assertEqual(self.servir({"motor": "mtplx"}, catalogo={"otro": {}}), 2)
        self.assertEqual(self.liberados, [])
        self.assertEqual(self.ejecutados, [])

    def test_exclusivo_sin_inkling_carga(self):
        self.assertEqual(self.servir({"exclusivo": True, "motor": "mtplx", "contexto": 4096}), 0)
        self.assertEqual(self.liberados, ["m"])
        self.assertEqual(len(self.ejecutados), 1)

    def test_exclusivo_con_inkling_activo_sale_con_75(self):
        self.assertEqual(self.servir({"exclusivo": True, "motor": "mtplx", "contexto": 4096},
                                     liberar=(False, "exclusivo y protegido activo")), 75)
        self.assertEqual(self.liberados, ["m"])
        self.assertEqual(self.ejecutados, [])

    def test_nanoattention_sin_validar_sale_con_75_antes_de_liberar(self):
        self.motivo_nano = "nanoattention no está validado"
        self.assertEqual(self.servir({"motor": "nanoattention", "ruta": "/x", "draft": "/y"}), 75)
        self.assertEqual(self.liberados, [])       # no libera nada antes de saber que no puede arrancar
        self.assertEqual(self.ejecutados, [])

    def test_nanoattention_sin_validar_tampoco_libera_en_la_prueba(self):
        self.motivo_nano = "nanoattention no está validado"
        self.assertEqual(self.servir({"motor": "nanoattention"}, motor="nanoattention"), 75)
        self.assertEqual(self.liberados, [])
        self.assertEqual(self.ejecutados, [])

    def test_nanoattention_validado_sigue_el_camino_normal(self):
        self.assertIsNone(self.motivo_nano)
        self.assertEqual(self.servir({"motor": "nanoattention"}), 0)
        self.assertEqual(self.liberados, ["m"])
        self.assertEqual(len(self.ejecutados), 1)

    def test_prueba_con_motor_que_no_cabe_sale_con_75_sin_liberar(self):
        self.assertEqual(self.servir({"motor": "mtplx"}, motor="mtplx", no_cabe="no cabe"), 75)
        self.assertEqual(self.liberados, [])       # la prueba nunca libera
        self.assertEqual(self.ejecutados, [])

    def test_prueba_con_motor_que_cabe_ejecuta_sin_liberar(self):
        with self.assertRaises(_Ejecutado):
            self.servir({"motor": "mtplx"}, motor="mtplx", detener=True)
        self.assertEqual(self.liberados, [])       # exec_backend sustituye el proceso: no se llega a liberar
        self.assertEqual(len(self.ejecutados), 1)


class ServidoresVivos(unittest.TestCase):
    def test_el_adaptador_y_el_nano_session_de_nanoattention_cuentan_como_servidores_vivos(self):
        lm = importlib.import_module("gestor_modelos.lanzador_megakernel")
        binario = INSTALACION / "zig-out" / "bin" / "nano"
        ps = ("  4321 python3.12 -I /Users/x/.local/lib/gestor_modelos/adaptador_nanoattention.py"
              " --id inkling-2-mini\n"
              f"  4323 {binario} session /ckpt --context 32768\n"
              "  4322 /bin/zsh -c ls\n")
        with mock.patch.object(lm.subprocess, "run", return_value=subprocess.CompletedProcess([], 0, ps.encode(), b"")):
            vivos = lm.otros_servidores()
        self.assertEqual(len(vivos), 2)
        self.assertTrue(any("adaptador_nanoattention" in v for v in vivos))
        self.assertTrue(any("nano session" in v for v in vivos))


def _cargar_script(ruta: Path, nombre: str):
    cargador = importlib.machinery.SourceFileLoader(nombre, str(ruta))
    modulo = importlib.util.module_from_spec(importlib.util.spec_from_loader(nombre, cargador))
    cargador.exec_module(modulo)
    return modulo


def _tar(destino: str, entradas: dict[str, tuple[str, int]]) -> None:
    """Tar mínimo ({ruta dentro del tar: (contenido, modo)}) para los artefactos dobles, con la compresión de su nombre."""
    with tarfile.open(destino, "w:" + destino.rsplit(".", 1)[1]) as tar:
        for nombre, (contenido, modo) in entradas.items():
            datos, info = contenido.encode("utf-8"), tarfile.TarInfo(nombre)
            info.size, info.mode = len(datos), modo
            tar.addfile(info, io.BytesIO(datos))


class ToolchainNanoattention(unittest.TestCase):
    """Zig 0.17.0 y Lean 4.35.0 con hash publicado, raíz `runtimes` y dobles (sin red real)."""

    def setUp(self):
        self.tc = _cargar_script(TOOLCHAIN, "nanoattention_toolchain")
        self.ac = importlib.import_module("gestor_modelos.almacenamiento_config")
        self.dir = tempfile.mkdtemp(prefix="nanoattention-toolchain-", dir=rutas.NVME_PRUEBAS)
        self.addCleanup(shutil.rmtree, self.dir, True)
        self.base, self.llamadas, self.artefactos, self.sha = os.path.join(self.dir, "runtimes"), [], {}, {}
        self.entorno = {"PATH": "/usr/bin:/bin"}
        self.red = mock.patch.object(self.ac, "en_volumen_de_red", return_value=False)
        self.red.start()
        self.addCleanup(self.red.stop)
        self.sonda = mock.patch.object(self.ac, "estado_ruta", return_value=(self.ac.EXISTE, self.base))
        self.sonda.start()
        self.addCleanup(self.sonda.stop)
        piezas = {
            # Como el Zig real: `version` sí, `--version` no.
            "zig": {"zig-aarch64-macos-0.17.0/zig":
                    ('#!/bin/sh\n[ "$1" = version ] || exit 1\necho 0.17.0\n', 0o755)},
            "lean": {"lean-4.35.0-darwin_aarch64/bin/lean":
                     ('#!/bin/sh\necho "Lean (version 4.35.0, arm64-apple-darwin, commit 0)"\n', 0o755),
                     "lean-4.35.0-darwin_aarch64/bin/lake": ("#!/bin/sh\necho lake\n", 0o755)},
        }
        for clave, entradas in piezas.items():
            ruta = os.path.join(self.dir, f"{clave}.tar.{'xz' if clave == 'zig' else 'zst'}")
            _tar(ruta, entradas)
            self.artefactos[clave], self.sha[clave] = ruta, _sha(ruta)

    def descargar(self, url: str, destino: str, *, entorno=None) -> None:
        self.llamadas.append(url)
        shutil.copyfile(self.artefactos[{self.tc.ZIG_URL: "zig", self.tc.LEAN_URL: "lean"}[url]], destino)

    def instalar(self, **cambios):
        opciones = {"descargar_": self.descargar, "entorno": self.entorno, "modulos": (rutas, self.ac)}
        opciones.update(cambios)
        return self.tc.instalar(self.base, **opciones)

    def hashes(self):
        return mock.patch.multiple(self.tc, ZIG_SHA256=self.sha["zig"], LEAN_SHA256=self.sha["lean"])

    def _no_descargar(self, url: str, destino: str, *, entorno=None) -> None:
        raise AssertionError(f"una segunda pasada no debe descargar: {url}")

    def test_hashes_publicados_y_estado(self):
        self.assertEqual((self.tc.ZIG_VERSION, self.tc.LEAN_VERSION), ("0.17.0", "4.35.0"))
        self.assertEqual(self.tc.ZIG_SHA256,
                         "b607e9b9234790a008116ae5bdb71c6243b84b9fb42a53a9e70fde41c06c536a")
        self.assertEqual(self.tc.LEAN_SHA256,
                         "c0c6f34f35ba1dcc5c4a5fd106fefab9eb5e8469712624dd2c868d51b63177c2")
        self.assertIn("ziglang.org/download/0.17.0", self.tc.ZIG_URL)
        self.assertIn("leanprover/lean4/releases/download/v4.35.0", self.tc.LEAN_URL)
        datos = self.tc.estado(self.base, entorno=self.entorno, modulos=(rutas, self.ac))
        self.assertFalse(datos["zig"] or datos["lean"])
        entorno = {**os.environ, "NANOATTENTION_RAIZ": os.path.join(self.dir, "nanoattention"),
                   "GESTOR_LIB": str(PAQUETE.parent), "PYTHONDONTWRITEBYTECODE": "1"}
        salida = subprocess.run([sys.executable, str(TOOLCHAIN), "--estado"], capture_output=True, text=True,
                                env=entorno)
        self.assertEqual(salida.returncode, 0, salida.stderr)
        self.assertIn("zig: falta", salida.stdout)
        self.assertIn("lean: falta", salida.stdout)

    def test_instala_con_hash_y_es_idempotente(self):
        with self.hashes():
            datos = self.instalar()
        self.assertTrue(datos["zig"] and datos["lean"], datos)
        zig, bin_lean = (os.path.join(self.base, "zig", "0.17.0", "zig"),
                         os.path.join(self.base, "lean", "elan", "toolchains", self.tc.LEAN_TOOLCHAIN, "bin"))
        self.assertEqual(subprocess.run([zig, "version"], capture_output=True, text=True).stdout.strip(), "0.17.0")
        for carpeta, clave in ((os.path.dirname(zig), "zig"), (os.path.dirname(bin_lean), "lean")):
            self.assertTrue(os.path.islink(carpeta), carpeta)   # publicada por enlace: se cambia de un golpe
            with open(os.path.join(carpeta, "BRIDA-SHA256"), encoding="utf-8") as f:
                self.assertEqual(f.read().strip(), self.sha[clave])
        self.assertIn("4.35.0", subprocess.run([os.path.join(bin_lean, "lean"), "--version"],
                                               capture_output=True, text=True).stdout)
        self.assertTrue(os.access(os.path.join(bin_lean, "lake"), os.X_OK))
        self.assertEqual(len(self.llamadas), 2)
        with self.hashes():
            segunda = self.instalar(descargar_=self._no_descargar)
        self.assertTrue(segunda["zig"] and segunda["lean"])

    def test_hash_distinto_y_sin_red_no_instalan(self):
        with mock.patch.object(self.tc, "ZIG_SHA256", "0" * 64), self.assertRaises(self.tc.Fallo) as ctx:
            self.instalar()
        self.assertEqual(ctx.exception.codigo, "hash")
        self.assertIn("no es el publicado", ctx.exception.mensaje)
        self.assertFalse(os.path.exists(self.base))

        def sin_red(url, destino, *, entorno=None):
            raise urllib.error.URLError("sin red")
        with self.hashes(), self.assertRaises(self.tc.Fallo) as ctx:
            self.instalar(descargar_=sin_red)
        self.assertEqual(ctx.exception.codigo, "red_temporal")
        self.assertFalse(os.path.exists(self.base))

    def test_un_enlace_local_hacia_la_red_tambien_se_rechaza(self):
        remota = os.path.join(self.dir, "recurso-de-red")
        os.makedirs(remota)
        os.symlink(remota, self.base)
        real = os.path.realpath(remota)
        with mock.patch.object(self.ac, "en_volumen_de_red", side_effect=lambda r: str(r).startswith(real)), \
                self.assertRaises(self.tc.Fallo) as ctx:
            self.instalar()
        self.assertEqual((ctx.exception.codigo, os.listdir(remota)), ("red", []))

    def test_raiz_de_red_colgada_y_destino_de_solo_lectura(self):
        with mock.patch.object(self.ac, "en_volumen_de_red", return_value=True), \
                self.assertRaises(self.tc.Fallo) as ctx:
            self.instalar()
        self.assertEqual((ctx.exception.codigo, os.path.exists(self.base)), ("red", False))
        with mock.patch.object(self.ac, "estado_ruta", return_value=(self.ac.INACCESIBLE, None)), \
                self.assertRaises(self.tc.Fallo) as ctx:
            self.instalar()
        self.assertEqual(ctx.exception.codigo, "colgado")
        os.makedirs(self.base)
        os.chmod(self.base, 0o500)
        self.addCleanup(os.chmod, self.base, 0o700)
        with self.hashes(), self.assertRaises(self.tc.Fallo) as ctx:
            self.instalar()
        self.assertEqual((ctx.exception.codigo, os.listdir(self.base)), ("destino", []))

    def test_raiz_con_rutas_y_mensaje_del_actualizador(self):
        with mock.patch.object(rutas, "RUNTIMES_DEDICADOS", "/tmp/runtimes-de-prueba"):
            self.assertEqual(self.tc.base_runtimes(entorno={}, modulos=(rutas, self.ac)),
                             "/tmp/runtimes-de-prueba")
        nano = os.path.join(self.dir, "nanoattention")
        os.makedirs(nano)
        self.assertEqual(self.tc.base_runtimes(entorno={"NANOATTENTION_RAIZ": nano},
                                               modulos=(rutas, self.ac)), self.dir)
        # El mantenedor ya no encadena comandos; instala el toolchain él mismo. Con un artefacto cuya
        # prueba de hash no pasa, la pasada entera falla y no deja instalación a medias.
        origen = os.path.join(self.dir, "origen-mantenedor")
        os.makedirs(origen)
        for url in (self.tc.ZIG_URL, self.tc.LEAN_URL):
            _tocar(os.path.join(origen, os.path.basename(url)), b"artefacto que no es el publicado")
        salida = subprocess.run([str(SCRIPT), "--instalar"], capture_output=True, text=True, timeout=120,
                                env={**os.environ, "NANOATTENTION_RAIZ": nano, "PYTHONDONTWRITEBYTECODE": "1",
                                     "NANOATTENTION_TOOLCHAIN_ORIGEN": origen})
        self.assertNotEqual(salida.returncode, 0)
        self.assertIn("nanoattention-toolchain", salida.stderr)
        self.assertIn("queda sin instalar", salida.stderr)
        self.assertFalse(os.path.lexists(os.path.join(nano, "actual")))

    def test_un_segundo_instalar_espera_al_candado(self):
        # Copia del script con los hashes de los dobles y la detección de red inyectada: corre entero.
        origen = os.path.join(self.dir, "origen")
        os.makedirs(origen)
        shutil.copyfile(self.artefactos["zig"], os.path.join(origen, os.path.basename(self.tc.ZIG_URL)))
        shutil.copyfile(self.artefactos["lean"], os.path.join(origen, os.path.basename(self.tc.LEAN_URL)))
        copia = os.path.join(self.dir, "copia", "nanoattention-toolchain")
        texto = TOOLCHAIN.read_text(encoding="utf-8").replace(self.tc.ZIG_SHA256, self.sha["zig"]) \
            .replace(self.tc.LEAN_SHA256, self.sha["lean"])
        _ejecutable(copia, texto.encode("utf-8"))
        entorno = {**os.environ, "GESTOR_LIB": _lib_falsa(os.path.join(self.dir, "lib-falsa"), self.base),
                   "NANOATTENTION_TOOLCHAIN_RAIZ": self.base, "NANOATTENTION_TOOLCHAIN_ORIGEN": origen,
                   "PYTHONDONTWRITEBYTECODE": "1"}
        for variable in ("NANOATTENTION_RAIZ", "NANOATTENTION_BLOQUEADO"):
            entorno.pop(variable, None)
        os.makedirs(self.base)
        with open(os.path.join(self.base, ".nanoattention.lock"), "w") as candado:
            fcntl.flock(candado, fcntl.LOCK_EX)
            proceso = subprocess.Popen([sys.executable, copia, "--instalar"], env=entorno, text=True,
                                       stdout=subprocess.PIPE, stderr=subprocess.PIPE)
            self.addCleanup(proceso.kill)
            with self.assertRaises(subprocess.TimeoutExpired):
                proceso.communicate(timeout=8)
            self.assertFalse(os.path.lexists(os.path.join(self.base, "zig")))
            fcntl.flock(candado, fcntl.LOCK_UN)
        salida, error = proceso.communicate(timeout=120)
        self.assertEqual(proceso.returncode, 0, error)
        self.assertIn("zig: 0.17.0", salida)

    def test_funciona_instalado_en_local_bin_con_lib_hermana(self):
        casa = os.path.join(self.dir, "casa")
        copia = os.path.join(casa, ".local", "bin", "nanoattention-toolchain")
        os.makedirs(os.path.dirname(copia))
        os.makedirs(os.path.join(casa, ".local", "lib"))
        shutil.copy2(TOOLCHAIN, copia)
        os.symlink(str(PAQUETE), os.path.join(casa, ".local", "lib", "gestor_modelos"))
        entorno = {**os.environ, "HOME": casa, "GESTOR_LIB": "",
                   "NANOATTENTION_TOOLCHAIN_RAIZ": os.path.join(self.dir, "instalado")}
        # -I: sin PYTHONPATH ni carpeta del script, así que solo vale la búsqueda del propio ejecutable.
        # La envoltura fija pwd al HOME temporal: dentro del sandbox, Directory Services no resuelve el uid y
        # nunca se consulta el HOME canónico para este caso de prueba.
        bootstrap = (
            "import os, pwd, runpy, sys\n"
            "from types import SimpleNamespace\n"
            "pwd.getpwuid = lambda _uid: SimpleNamespace(pw_dir=os.environ['HOME'])\n"
            "script, *args = sys.argv[1:]\n"
            "sys.argv = [script, *args]\n"
            "runpy.run_path(script, run_name='__main__')\n"
        )
        salida = subprocess.run([sys.executable, "-I", "-B", "-c", bootstrap, copia, "--estado"],
                                capture_output=True, text=True, env=entorno)
        self.assertEqual(salida.returncode, 0, salida.stderr)
        self.assertIn("zig: falta", salida.stdout)

    def test_lean_de_otra_version_se_reinstala(self):
        pistas = self.tc._pistas(self.base)
        _tocar(pistas["lean"], b'#!/bin/sh\necho "Lean (version 4.0.0, arm64-apple-darwin, commit 0)"\n')
        os.chmod(pistas["lean"], 0o755)
        _tocar(pistas["lake"], b"#!/bin/sh\nexit 0\n")
        os.chmod(pistas["lake"], 0o755)
        with self.hashes():
            datos = self.instalar()
        self.assertEqual(len(self.llamadas), 2)
        self.assertTrue(datos["lean"], datos)
        self.assertIn("4.35.0", subprocess.run([pistas["lean"], "--version"], capture_output=True,
                                               text=True).stdout)

    def test_descargar_solo_admite_https(self):
        with self.assertRaises(self.tc.Fallo) as ctx:
            self.tc.descargar("http://ejemplo/artefacto.tar.zst", os.path.join(self.dir, "x"),
                              entorno=self.entorno)
        self.assertEqual(ctx.exception.codigo, "origen")

    def publicable(self, marca: str) -> str:
        origen = tempfile.mkdtemp(prefix="origen-", dir=self.dir)
        _tocar(os.path.join(origen, "marca"), marca.encode())
        return origen

    def leer_marca(self, destino: str) -> str:
        with open(os.path.join(destino, "marca"), encoding="utf-8") as f:
            return f.read()

    def test_publicar_sustituye_sin_ningun_instante_sin_destino(self):
        padre = os.path.join(self.dir, "publicado")
        destino = os.path.join(padre, "0.17.0")
        self.tc._publicar(self.publicable("vieja"), destino)
        vistas, real = [], os.replace

        def vigilar(a, b):
            vistas.append(os.path.exists(os.path.join(destino, "marca")))
            real(a, b)
            vistas.append(os.path.exists(os.path.join(destino, "marca")))
        with mock.patch.object(self.tc.os, "replace", side_effect=vigilar):
            self.tc._publicar(self.publicable("nueva"), destino)
        self.assertTrue(vistas and all(vistas), vistas)
        self.assertEqual(self.leer_marca(destino), "nueva")
        self.assertEqual(sorted(os.listdir(padre)), sorted(["0.17.0", os.readlink(destino)]))

    def test_publicar_fallido_deja_lo_que_habia(self):
        for heredada in (False, True):
            with self.subTest(carpeta_real_heredada=heredada):
                padre = tempfile.mkdtemp(prefix="publicar-", dir=self.dir)
                destino = os.path.join(padre, "0.17.0")
                if heredada:
                    os.replace(self.publicable("vieja"), destino)
                else:
                    self.tc._publicar(self.publicable("vieja"), destino)
                antes, real = sorted(os.listdir(padre)), os.replace

                def fallar_al_final(a, b):
                    if str(a).endswith(".enlace"):
                        raise OSError("fallo simulado")
                    real(a, b)
                with mock.patch.object(self.tc.os, "replace", side_effect=fallar_al_final), \
                        self.assertRaises(OSError):
                    self.tc._publicar(self.publicable("nueva"), destino)
                self.assertEqual(self.leer_marca(destino), "vieja")
                self.assertEqual(sorted(os.listdir(padre)), antes)

    def test_publicar_sobre_una_carpeta_heredada_la_sustituye(self):
        destino = os.path.join(self.dir, "heredado", "0.17.0")
        _tocar(os.path.join(destino, "marca"), b"a mano")
        self.tc._publicar(self.publicable("nueva"), destino)
        self.assertEqual(self.leer_marca(destino), "nueva")
        self.assertEqual(len(os.listdir(os.path.dirname(destino))), 2)


class MantenedorNanoattention(unittest.TestCase):
    """El mantenedor instala la revisión fijada con dobles de git/zig, conserva la anterior y permite volver."""

    VIEJA = "v0.3.4-b5f30899"

    def setUp(self):
        self.dir = tempfile.mkdtemp(prefix="nanoattention-mant-", dir=rutas.NVME_PRUEBAS)
        self.addCleanup(shutil.rmtree, self.dir, True)
        runtimes = os.path.join(self.dir, "runtimes")
        self.raiz = os.path.join(runtimes, "nanoattention")
        self.fakes = os.path.join(self.dir, "fakes")
        _ejecutable(os.path.join(self.fakes, "git"), GIT_FALSO.encode())
        _ejecutable(os.path.join(self.fakes, "python3.12"), PYTHON_FALSO.encode())
        self.zig = os.path.join(runtimes, "zig", "0.17.0", "zig")
        _ejecutable(self.zig, ZIG_FALSO.encode())
        lean = os.path.join(runtimes, "lean", "elan", "toolchains", "leanprover--lean4---v4.35.0", "bin")
        _ejecutable(os.path.join(lean, "lean"), LEAN_FALSO)
        _ejecutable(os.path.join(lean, "lake"))
        ruta_path = os.environ.get("PATH") or "/usr/bin:/bin"
        self.env = {**os.environ, "NANOATTENTION_RAIZ": self.raiz,
                    "PATH": f"{self.fakes}{os.pathsep}{ruta_path}",
                    "PYTHONDONTWRITEBYTECODE": "1", "FAKE_OBJ": LZ.OBJETO_ETIQUETA, "FAKE_COMMIT": LZ.COMMIT,
                    "FAKE_BUILDS": "", "NANOATTENTION_PYTHON": "python3.12",
                    "FAKE_REAL_PYTHON": sys.executable, "FAKE_PYTHON_VERSION": "3.12",
                    "NANOATTENTION_TRANSFORMERS_WHEELS": os.path.join(self.dir, "wheels"),
                    "FAKE_TRANSFORMERS_LOG": os.path.join(self.dir, "transformers-installs")}
        self.env.pop("NANOATTENTION_BLOQUEADO", None)

    def ejecutar(self, *argumentos: str) -> subprocess.CompletedProcess:
        return subprocess.run([str(SCRIPT), *argumentos], capture_output=True, text=True, env=self.env, timeout=120)

    def test_python_39_falla_antes_de_crear_la_raiz_o_el_candado(self):
        casa = os.path.join(self.dir, "home-python-39")
        os.makedirs(casa)
        falso = os.path.join(self.dir, "python-3.9")
        _ejecutable(falso, b'#!/bin/sh\necho 3.9\n')
        entorno = {**self.env, "HOME": casa, "NANOATTENTION_PYTHON": falso}

        salida = subprocess.run([str(SCRIPT), "--estado"], capture_output=True, text=True, env=entorno, timeout=30)

        self.assertEqual(salida.returncode, 78, salida.stderr)
        self.assertIn("se requiere Python 3.12", salida.stderr)
        self.assertFalse(os.path.exists(self.raiz))
        self.assertFalse(os.path.exists(os.path.join(os.path.dirname(self.raiz), ".nanoattention.lock")))

    def enlace(self, nombre: str) -> str:
        return os.readlink(os.path.join(self.raiz, nombre))

    def version_instalada_antes(self, nombre: str = VIEJA, enlace: str = "actual") -> str:
        carpeta = os.path.join(self.raiz, "versiones", nombre)
        _ejecutable(os.path.join(carpeta, "zig-out", "bin", "nano"))
        _tocar(os.path.join(carpeta, "ORIGEN.txt"),   # el texto que dejaba entonces, sin los paquetes de Transformers
               "repo: justrach/nanoattention (público, MIT)\n"
               "etiqueta: v0.3.4 (objeto de etiqueta a542450cbaacf052a6907490a893bf0d2a141486, peel a commit)\n"
               "commit: b5f30899256a62a8095a61c06825faefade18c99\n"
               f"zig: 0.17.0 (sha256 {'a' * 64})\n"
               "lean: 4.35.0 (elan 4.4.0, toolchain leanprover/lean4:v4.35.0)\n"
               "compilación: zig build -Doptimize=ReleaseSafe, en el almacenamiento de datos de Brida (ELAN_HOME propio)\n"
               f"binario_sha256: {'b' * 64}\n".encode())
        os.symlink(f"versiones/{nombre}", os.path.join(self.raiz, enlace))
        return carpeta

    def _par_con_hashes_dobles(self):
        """Copia del par actualizar+toolchain con los hashes de los dobles y sus artefactos locales:
        corre entero sin red. Devuelve (carpeta bin, carpeta origen)."""
        par = os.path.join(self.dir, "par")
        bin_dir = os.path.join(par, "bin")
        os.makedirs(bin_dir)
        os.symlink(str(PAQUETE), os.path.join(par, "gestor_modelos"))  # la superposición usa la biblioteca bajo
                                                                       # prueba
        origen = os.path.join(self.dir, "origen-toolchain")
        os.makedirs(origen)
        zig_art = os.path.join(origen, "zig-aarch64-macos-0.17.0.tar.xz")
        lean_art = os.path.join(origen, "lean-4.35.0-darwin_aarch64.tar.zst")
        _tar(zig_art, {"zig-aarch64-macos-0.17.0/zig": (ZIG_FALSO, 0o755)})
        _tar(lean_art, {"lean-4.35.0-darwin_aarch64/bin/lean": (LEAN_FALSO.decode(), 0o755),
                           "lean-4.35.0-darwin_aarch64/bin/lake": ("#!/bin/sh\necho lake\n", 0o755)})
        texto = TOOLCHAIN.read_text(encoding="utf-8")
        for constante, artefacto in (("ZIG_SHA256", zig_art), ("LEAN_SHA256", lean_art)):
            inicio = texto.index(f'{constante} = "') + len(constante) + 4
            texto = texto[:inicio] + _sha(artefacto) + texto[inicio + 64:]
        _ejecutable(os.path.join(bin_dir, "nanoattention-toolchain"), texto.encode("utf-8"))
        shutil.copy2(SCRIPT, os.path.join(bin_dir, "nanoattention-actualizar"))
        return bin_dir, origen

    def assertFalla(self, salida: subprocess.CompletedProcess, motivo: str) -> None:
        self.assertNotEqual(salida.returncode, 0, salida.stdout)
        self.assertIn(motivo, salida.stderr)

    def test_cierre_fijado_incluye_jinja_para_la_plantilla_local(self):
        cierre = (PAQUETE / "datos" / "nanoattention-transformers-5.27.0.txt").read_text(encoding="utf-8")
        self.assertIn("jinja2==3.1.6 \\\n    --hash=sha256:", cierre)
        self.assertIn("markupsafe==3.0.4 \\\n    --hash=sha256:", cierre)

    def test_estado_sin_instalacion(self):
        salida = self.ejecutar("--estado")
        self.assertEqual(salida.returncode, 0, salida.stderr)
        self.assertIn("activa: ninguna", salida.stdout)
        self.assertIn("instalada: no", salida.stdout)
        self.assertFalse(os.path.exists(self.raiz))

    def test_instala_y_vuelve_a_la_anterior(self):
        self.version_instalada_antes()
        _tocar(os.path.join(os.path.dirname(self.zig), "BRIDA-SHA256"), b"abc123\n")
        salida = self.ejecutar("--instalar")
        self.assertEqual(salida.returncode, 0, salida.stderr)
        self.assertFalse(os.path.exists(os.path.join(self.raiz, "tmp")), "no debe quedar tmp vacío en la raíz")
        nueva = Path(self.raiz, "versiones", LZ.VERSION)
        self.assertTrue((nueva / "zig-out" / "bin" / "nano").is_file())
        self.assertFalse((nueva / ".zig-cache").exists())
        self.assertEqual((self.enlace("actual"), self.enlace("anterior")),
                         (f"versiones/{LZ.VERSION}", f"versiones/{self.VIEJA}"))
        origen = (nueva / "ORIGEN.txt").read_text(encoding="utf-8")
        self.assertIn(f"commit: {LZ.COMMIT}", origen)
        self.assertIn(f"etiqueta: {LZ.ETIQUETA} (objeto de etiqueta {LZ.OBJETO_ETIQUETA}", origen)
        self.assertIn("zig: 0.17.0 (tarball verificado, sha256 abc123)", origen)   # solo lo anotado
        self.assertIn("sha256 del tarball sin registrar", origen)                   # Lean puesto a mano
        self.assertIn("transformers: 5.27.0", origen)
        self.assertIn("parche-local: qwen35-m1-metal-v1", origen)
        fuente = (nueva / "src/mega/gpu.zig").read_text(encoding="utf-8")
        self.assertIn('@embedFile("qwen4.metal")', fuente)
        self.assertIn('@embedFile("m1_opt.metal")', fuente)
        self.assertTrue(os.path.isfile(nueva / ".venv" / "bin" / "python"))
        salida = self.ejecutar("--volver")
        self.assertEqual(salida.returncode, 0, salida.stderr)
        self.assertIn("--forzar", salida.stdout)   # avisa de lo que hará falta para reactivar la fijada
        self.assertEqual((self.enlace("actual"), self.enlace("anterior")),
                         (f"versiones/{self.VIEJA}", f"versiones/{LZ.VERSION}"))
        self.assertFalla(self.ejecutar("--instalar"), "vuelta atrás")
        self.assertEqual(self.enlace("actual"), f"versiones/{self.VIEJA}")
        salida = self.ejecutar("--instalar", "--forzar")
        self.assertEqual(salida.returncode, 0, salida.stderr)
        self.assertEqual(self.enlace("actual"), f"versiones/{LZ.VERSION}")
        self.assertIn("vuelta_atras: no", self.ejecutar("--estado").stdout)

    def test_los_enlaces_solo_cambian_con_un_rename(self):
        # `ln` y `rm` vigilados: ninguno puede tocar `actual` ni `anterior`; solo `mv` los cambia.
        registro = os.path.join(self.dir, "ordenes")
        for orden in ("ln", "rm", "mv"):
            _ejecutable(os.path.join(self.fakes, orden),
                        f'#!/bin/sh\necho "{orden} $*" >> "{registro}"\nexec /bin/{orden} "$@"\n'.encode())
        self.version_instalada_antes()
        for orden in (("--instalar",), ("--volver",), ("--instalar", "--forzar")):
            salida = self.ejecutar(*orden)
            self.assertEqual(salida.returncode, 0, salida.stderr)
        lineas = Path(registro).read_text(encoding="utf-8").splitlines()
        vivos = tuple(os.path.join(self.raiz, n) for n in ("actual", "anterior"))
        tocan = [ln for ln in lineas if ln.split()[-1] in vivos]
        self.assertTrue(tocan)
        self.assertTrue(all(ln.startswith("mv -fh ") for ln in tocan), tocan)

    def test_interrupcion_de_volver_se_recupera_en_el_siguiente_estado(self):
        self.version_instalada_antes(enlace="actual")
        nueva = os.path.join(self.raiz, "versiones", LZ.VERSION)
        _ejecutable(os.path.join(nueva, "zig-out", "bin", "nano"))
        _tocar(os.path.join(nueva, "ORIGEN.txt"), f"commit: {LZ.COMMIT}\n".encode())
        os.symlink(f"versiones/{self.VIEJA}", os.path.join(self.raiz, "anterior"))
        # Simula el corte tras cambiar `actual` y antes de cambiar `anterior`.
        _tocar(os.path.join(self.raiz, ".volver"),
               f"estado=pendiente\nactual=versiones/{self.VIEJA}\nanterior=versiones/{LZ.VERSION}\n".encode())
        salida = self.ejecutar("--estado")
        self.assertEqual(salida.returncode, 0, salida.stderr)
        self.assertEqual(self.enlace("actual"), f"versiones/{self.VIEJA}")
        self.assertEqual(self.enlace("anterior"), f"versiones/{LZ.VERSION}")
        self.assertIn("vuelta_atras: sí", salida.stdout)
        self.assertIn("estado=completada", Path(self.raiz, ".volver").read_text(encoding="utf-8"))

    def test_estado_solo_acepta_marca_completa_y_ligada_al_binario_activo(self):
        salida = self.ejecutar("--instalar")
        self.assertEqual(salida.returncode, 0, salida.stderr)
        self.assertIn("instalada: sí", self.ejecutar("--estado").stdout)
        self.assertIn("validada: no", self.ejecutar("--estado").stdout)
        binario = os.path.join(self.raiz, "actual", "zig-out", "bin", "nano")
        _tocar(os.path.join(self.raiz, ".validado.json"), json.dumps({
            "banco": "qwen35-numpy-float64-v0.3.75", "commit": LZ.COMMIT,
            "binario_sha256": _sha(binario), "cantidad_prompts": 3,
            "temperatura": 0, "logits_max_abs": 0.0007, "ocultos_max_abs": 0.0006,
            "feed_1_4_logits_max_abs": 0.0003, "feed_1_4_ocultos_max_abs": 0.0002,
            "tokens_identicos": True,
        }).encode())
        self.assertIn("validada: sí", self.ejecutar("--estado").stdout)
        _tocar(binario, b"binario sustituido")
        self.assertIn("validada: no", self.ejecutar("--estado").stdout)

    def test_fallo_de_transformers_conserva_la_version_activa(self):
        self.version_instalada_antes()
        self.env["FAKE_TRANSFORMERS_FAIL"] = "1"
        salida = self.ejecutar("--instalar")
        self.assertFalla(salida, "transformers")
        self.assertEqual(self.enlace("actual"), f"versiones/{self.VIEJA}")
        self.assertFalse(os.path.exists(os.path.join(self.raiz, "versiones", LZ.VERSION)))
        self.assertFalse(os.path.exists(os.path.join(self.raiz, "tmp")))

    def test_dos_instalar_a_la_vez_compilan_una_sola_vez(self):
        self.env["FAKE_BUILDS"] = os.path.join(self.dir, "compilaciones")
        procesos = [subprocess.Popen([str(SCRIPT), "--instalar"], env=self.env, text=True,
                                     stdout=subprocess.PIPE, stderr=subprocess.PIPE) for _ in range(2)]
        salidas = [p.communicate(timeout=180) for p in procesos]
        self.assertEqual([p.returncode for p in procesos], [0, 0], salidas)
        self.assertEqual(len(Path(self.env["FAKE_BUILDS"]).read_text().splitlines()), 1, salidas)

    def test_instalacion_repetida_no_recompila_ni_reinstala_transformers(self):
        self.env["FAKE_BUILDS"] = os.path.join(self.dir, "compilaciones")
        primera = self.ejecutar("--instalar")
        self.assertEqual(primera.returncode, 0, primera.stderr)
        llamadas = Path(self.env["FAKE_TRANSFORMERS_LOG"]).read_text(encoding="utf-8").splitlines()
        compilaciones = Path(self.env["FAKE_BUILDS"]).read_text(encoding="utf-8").splitlines()
        self.assertIn("--require-hashes", llamadas[0])
        self.assertIn("--no-index", llamadas[0])
        self.assertIn("nanoattention-transformers-5.27.0.txt", llamadas[0])
        segunda = self.ejecutar("--instalar")
        self.assertEqual(segunda.returncode, 0, segunda.stderr)
        self.assertIn("ya instalada", segunda.stdout)
        self.assertEqual(Path(self.env["FAKE_TRANSFORMERS_LOG"]).read_text(encoding="utf-8").splitlines(), llamadas)
        self.assertEqual(Path(self.env["FAKE_BUILDS"]).read_text(encoding="utf-8").splitlines(), compilaciones)

    def test_volver_espera_al_candado(self):
        self.version_instalada_antes(enlace="anterior")
        with open(os.path.join(os.path.dirname(self.raiz), ".nanoattention.lock"), "w") as candado:
            fcntl.flock(candado, fcntl.LOCK_EX)
            proceso = subprocess.Popen([str(SCRIPT), "--volver"], env=self.env, text=True,
                                       stdout=subprocess.PIPE, stderr=subprocess.PIPE)
            self.addCleanup(proceso.kill)
            with self.assertRaises(subprocess.TimeoutExpired):
                proceso.communicate(timeout=8)
            self.assertFalse(os.path.lexists(os.path.join(self.raiz, "actual")))
            fcntl.flock(candado, fcntl.LOCK_UN)
        _, error = proceso.communicate(timeout=120)
        self.assertEqual(proceso.returncode, 0, error)
        self.assertEqual(self.enlace("actual"), f"versiones/{self.VIEJA}")

    def test_volver_sin_anterior_falla(self):
        self.assertFalla(self.ejecutar("--volver"), "no hay versión anterior")

    def test_volver_valida_el_destino_de_anterior(self):
        os.makedirs(os.path.join(self.raiz, "versiones"))
        fuera = os.path.join(self.dir, "fuera")
        _ejecutable(os.path.join(fuera, "zig-out", "bin", "nano"))
        _tocar(os.path.join(fuera, "ORIGEN.txt"), f"commit: {'a' * 40}\n".encode())
        os.symlink(fuera, os.path.join(self.raiz, "versiones", "enlazada"))
        anterior = os.path.join(self.raiz, "anterior")
        for destino, motivo in ((fuera, "ruta de versión válida"),
                                ("versiones/../../../fuera", "nombre de versión simple"),
                                ("versiones/a/b", "nombre de versión simple"),
                                ("versiones/enlazada", "no está instalada completa"),
                                ("versiones/no-existe", "no está instalada completa")):
            with self.subTest(destino=destino):
                if os.path.lexists(anterior):
                    os.remove(anterior)
                os.symlink(destino, anterior)
                self.assertFalla(self.ejecutar("--volver"), motivo)
                self.assertFalse(os.path.lexists(os.path.join(self.raiz, "actual")))

    def test_volver_rechaza_una_anterior_incompleta_o_sin_toolchain(self):
        carpeta = self.version_instalada_antes(enlace="anterior")
        self.version_instalada_antes("v0.3.4-activa", enlace="actual")
        os.rename(os.path.join(carpeta, "ORIGEN.txt"), os.path.join(carpeta, "ORIGEN.bak"))
        self.assertFalla(self.ejecutar("--volver"), "ORIGEN.txt válido")
        os.rename(os.path.join(carpeta, "ORIGEN.bak"), os.path.join(carpeta, "ORIGEN.txt"))
        os.remove(self.zig)
        self.assertFalla(self.ejecutar("--volver"), "nanoattention-toolchain --instalar")
        self.assertEqual(self.enlace("actual"), "versiones/v0.3.4-activa")
        self.assertFalse(os.path.exists(os.path.join(self.raiz, ".volver")))

    def test_volver_a_la_que_ya_esta_activa_no_marca_vuelta_atras(self):
        self.version_instalada_antes()
        os.symlink(f"versiones/{self.VIEJA}", os.path.join(self.raiz, "anterior"))
        self.assertFalla(self.ejecutar("--volver"), "ya es la activa")
        self.assertFalse(os.path.exists(os.path.join(self.raiz, ".volver")))

    def test_no_reemplaza_una_version_referenciada(self):
        version = os.path.join(self.raiz, "versiones", LZ.VERSION)
        _ejecutable(os.path.join(version, "zig-out", "bin", "nano"))   # sin ORIGEN.txt: no cuenta como instalada
        for enlace, destino in (("actual", f"versiones/{LZ.VERSION}"), ("anterior", f"versiones/{LZ.VERSION}"),
                                ("actual", version)):
            with self.subTest(enlace=enlace, destino=destino):
                os.symlink(destino, os.path.join(self.raiz, enlace))
                salida = self.ejecutar("--instalar")   # sin origen no la puso Brida: se dice y no se toca
                self.assertEqual(salida.returncode, 0, salida.stderr)
                self.assertIn("la pusiste tú", salida.stdout)
                self.assertEqual(os.readlink(os.path.join(self.raiz, enlace)), destino)
                self.assertTrue(os.path.isfile(os.path.join(version, "zig-out", "bin", "nano")))
                os.remove(os.path.join(self.raiz, enlace))

    def test_etiqueta_o_commit_movidos_no_instalan(self):
        for variable, valor, motivo in (("FAKE_OBJ", "0" * 40, "objeto de la etiqueta"),
                                        ("FAKE_COMMIT", "1" * 40, "no resuelve al commit")):
            with self.subTest(variable=variable), mock.patch.dict(self.env, {variable: valor}):
                self.assertFalla(self.ejecutar("--instalar"), motivo)
                self.assertFalse(os.path.lexists(os.path.join(self.raiz, "actual")))
                self.assertFalse(os.path.exists(os.path.join(self.raiz, "versiones", LZ.VERSION)))

    def test_falta_toolchain_se_instola_solo_y_continua(self):
        # --instalar detecta que faltan Zig y Lean y llama él mismo al instalador; el usuario nunca
        # encadena comandos y la instalación continúa hasta el final.
        runtimes = os.path.dirname(self.raiz)
        shutil.rmtree(os.path.join(runtimes, "zig"))
        shutil.rmtree(os.path.join(runtimes, "lean"))
        bin_dir, origen = self._par_con_hashes_dobles()
        zig_art = os.path.join(origen, "zig-aarch64-macos-0.17.0.tar.xz")
        lean_art = os.path.join(origen, "lean-4.35.0-darwin_aarch64.tar.zst")
        entorno = {**self.env, "NANOATTENTION_TOOLCHAIN_ORIGEN": origen}
        salida = subprocess.run([os.path.join(bin_dir, "nanoattention-actualizar"), "--instalar"],
                                capture_output=True, text=True, env=entorno, timeout=180)
        self.assertEqual(salida.returncode, 0, salida.stderr)
        self.assertIn("lo instalo solo con nanoattention-toolchain", salida.stdout)
        self.assertNotIn("instálalo con", salida.stderr)   # ningún paso manual queda
        zig = os.path.join(runtimes, "zig", "0.17.0", "zig")
        self.assertEqual(subprocess.run([zig, "version"], capture_output=True, text=True).stdout.strip(), "0.17.0")
        lean_dir = os.path.join(runtimes, "lean", "elan", "toolchains", "leanprover--lean4---v4.35.0")
        self.assertIn("4.35.0", subprocess.run([os.path.join(lean_dir, "bin", "lean"), "--version"],
                                               capture_output=True, text=True).stdout)
        self.assertTrue(os.access(os.path.join(lean_dir, "bin", "lake"), os.X_OK))
        for carpeta, artefacto in ((os.path.dirname(zig), zig_art), (lean_dir, lean_art)):
            with open(os.path.join(carpeta, "BRIDA-SHA256"), encoding="utf-8") as f:
                self.assertEqual(f.read().strip(), _sha(artefacto))
        # la compilación y la instalación continuaron: versión fijada activa y ORIGEN con el toolchain verificado
        self.assertIn("instalada:", salida.stdout)
        nueva = os.path.join(self.raiz, "versiones", LZ.VERSION)
        self.assertTrue(os.path.isfile(os.path.join(nueva, "zig-out", "bin", "nano")))
        self.assertEqual(os.readlink(os.path.join(self.raiz, "actual")), f"versiones/{LZ.VERSION}")
        texto_origen = Path(nueva, "ORIGEN.txt").read_text(encoding="utf-8")
        self.assertIn(f"zig: 0.17.0 (tarball verificado, sha256 {_sha(zig_art)})", texto_origen)
        self.assertIn(f"lean: 4.35.0 (leanprover/lean4:v4.35.0 sin elan; tarball verificado, sha256 {_sha(lean_art)})",
                      texto_origen)

    def test_fallo_del_toolchain_no_instala_y_avisa(self):
        # Un fallo de verdad da rc ≠ 0 con mensaje accionable; nada queda a medio instalar.
        runtimes = os.path.dirname(self.raiz)
        shutil.rmtree(os.path.join(runtimes, "zig"))
        shutil.rmtree(os.path.join(runtimes, "lean"))
        bin_dir, origen = self._par_con_hashes_dobles()
        _tocar(os.path.join(origen, "zig-aarch64-macos-0.17.0.tar.xz"), b"artefacto que no es el publicado")
        entorno = {**self.env, "NANOATTENTION_TOOLCHAIN_ORIGEN": origen}
        salida = subprocess.run([os.path.join(bin_dir, "nanoattention-actualizar"), "--instalar"],
                                capture_output=True, text=True, env=entorno, timeout=180)
        self.assertFalla(salida, "nanoattention queda sin instalar")
        self.assertIn("no es el publicado", salida.stderr)   # la causa del toolchain llega entera
        self.assertIn("repite nanoattention-actualizar --instalar", salida.stderr)
        self.assertFalse(os.path.lexists(os.path.join(self.raiz, "actual")))
        self.assertFalse(os.path.exists(os.path.join(self.raiz, "versiones")))
        self.assertFalse(os.path.lexists(os.path.join(runtimes, "zig")))
        self.assertFalse(os.path.lexists(os.path.join(runtimes, "lean")))

    def test_sin_instalador_toolchain_avisa(self):
        # Si el instalador falta de la instalación, el mensaje nombra la pieza que falta (rc ≠ 0).
        runtimes = os.path.dirname(self.raiz)
        shutil.rmtree(os.path.join(runtimes, "zig"))
        shutil.rmtree(os.path.join(runtimes, "lean"))
        bin_dir, origen = self._par_con_hashes_dobles()
        os.remove(os.path.join(bin_dir, "nanoattention-toolchain"))
        entorno = {**self.env, "NANOATTENTION_TOOLCHAIN_ORIGEN": origen}
        salida = subprocess.run([os.path.join(bin_dir, "nanoattention-actualizar"), "--instalar"],
                                capture_output=True, text=True, env=entorno, timeout=120)
        self.assertFalla(salida, "no encuentro nanoattention-toolchain")
        self.assertFalse(os.path.lexists(os.path.join(self.raiz, "actual")))

    def test_sin_raiz_de_prueba_no_usa_una_raiz_de_red(self):
        casa = os.path.join(self.dir, "casa")
        runtimes = os.path.join(self.dir, "runtimes")
        del self.env["NANOATTENTION_RAIZ"]
        self.env["HOME"] = casa
        for en_red in (True, False):
            with self.subTest(en_red=en_red):
                self.env["GESTOR_LIB"] = _lib_falsa(os.path.join(casa, ".local", "lib"), runtimes, en_red=en_red)
                salida = self.ejecutar("--estado")
                self.assertEqual(salida.returncode, 75 if en_red else 0, salida.stderr)
                self.assertIn("en red" if en_red else "activa: ninguna", salida.stderr + salida.stdout)


if __name__ == "__main__":
    unittest.main()
