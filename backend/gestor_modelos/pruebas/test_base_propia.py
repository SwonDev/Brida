"""Brida funciona sin Homebrew, sin Python en el sistema y sin nada en `~/.local/bin`.

Las órdenes se localizan junto al código que las llama y se ejecutan con el intérprete que viaja en la app. Estas pruebas
impiden que vuelva una ruta de usuario o un intérprete del sistema, y comprueban el lanzador en una app simulada.
"""
from __future__ import annotations

import json
import os
import re
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from gestor_modelos import acceso_almacenamiento, fallback_hardware, motores, pruebas_pesadas, rutas

REPO = Path(os.environ.get("GESTOR_APP_ROOT") or Path(__file__).resolve().parents[3])
BACKEND = REPO / "backend"
INTERPRETE = REPO / "App" / "python"

# Carpetas que no se empaquetan o que hablan de otra cosa: pruebas, grabaciones, compilaciones y herramientas de desarrollo.
AJENAS = {"pruebas", "Tests", "tests", "app-cases", "target", "herramientas", "scripts", ".build", "__pycache__",
          "brida-prueba", "node_modules"}
FUENTES = {".py", ".rs", ".swift", ".sh", ".json", ".plist", ".toml", ".c", ""}

# Se quedan en el repositorio: empaquetar.sh las excluye.
SIN_EMPAQUETAR = {"backend/gestor_modelos/suite_pruebas.py", "backend/python-desarrollo.sh"}

def _fuentes(*raices: Path):
    """(ruta relativa, texto) de cada archivo de código de `raices` que acaba en la app."""
    for raiz in raices:
        for carpeta, subcarpetas, archivos in os.walk(raiz):
            subcarpetas[:] = [s for s in subcarpetas if s not in AJENAS]
            for nombre in archivos:
                ruta = Path(carpeta, nombre)
                if ruta.suffix in FUENTES and not ruta.is_symlink():
                    try:
                        yield ruta.relative_to(REPO).as_posix(), ruta.read_text(encoding="utf-8")
                    except UnicodeDecodeError:
                        continue


def _hallazgos(patron: re.Pattern, fuentes) -> list[str]:
    return [f"{ruta}:{n}: {linea.strip()[:160]}" for ruta, texto in fuentes if patron.search(texto)
            for n, linea in enumerate(texto.splitlines(), 1) if patron.search(linea)]


CARPETA_DE_USUARIO = r"""(?:\.local/bin|\.local["']\s*,\s*["']bin)["']"""


def ordenes_por_usuario(texto: str, ordenes: list[str]) -> list[str]:
    """Líneas que buscan una orden de Brida en `~/.local/bin`: con la ruta, por componentes, con una variable que guarda esa
    carpeta o, en un guion, con el nombre suelto (el PATH de los guiones empieza por ella)."""
    nombres = "|".join(sorted(map(re.escape, ordenes), key=len, reverse=True))
    formas = [rf"""\.local/bin/(?:{nombres})(?![\w.-])""",
              rf"""{CARPETA_DE_USUARIO}(?:\s*,\s*|\)\s*\.join\()["'](?:{nombres})["']"""]
    variables = set(re.findall(rf"""^\s*(?:let\s+|local\s+|export\s+|static\s+)?(\w+)\s*=[^\n]*{CARPETA_DE_USUARIO}\)*;?\s*$""",
                               texto, re.M))
    for variable in variables:
        formas += [rf"""(?:\$\{{?|\{{){variable}\}}?/(?:{nombres})(?![\w.-])""",
                   rf"""\b{variable}(?:\.join\(|\s*,\s*|\s*/\s*)["'](?:{nombres})["']""",
                   rf"""\b{variable}\s*\+\s*["']/(?:{nombres})["']"""]
    if re.match(r"#!/(?:bin/(?:z|ba)?sh|usr/bin/env (?:z|ba)?sh)\s*$", texto.partition("\n")[0]):
        formas.append(rf"""^\s*(?:[^#\n]*(?:[;|&(!]|\b(?:then|do|else|exec|if|nohup))\s*)?(?:{nombres})(?=\s|$)(?!\s*\))""")
    patron = re.compile("|".join(f"(?:{f})" for f in formas))
    return [linea.strip() for linea in texto.splitlines() if patron.search(linea)]


@unittest.skipUnless((REPO / "App" / "Sources").is_dir(), "necesita el repositorio completo")
class TestSinRutasDelUsuario(unittest.TestCase):
    ordenes = sorted(p.name for p in (BACKEND / "bin").iterdir() if p.is_file()) if (BACKEND / "bin").is_dir() else []

    def test_ninguna_orden_de_brida_se_busca_en_local_bin(self):
        # Un literal de una prueba de Rust dentro del propio módulo: describe un proceso ajeno, no lo lanza.
        permitidas = ('!coincide("omp", "zsh /Users/u/.local/bin/mcode-config")',)
        # `omp` es también el programa: su instalador lo deja en esa carpeta, y ahí se busca el de la persona.
        ordenes = [orden for orden in self.ordenes if orden != "omp"]
        hallazgos = [f"{ruta}: {linea[:160]}" for ruta, texto in _fuentes(BACKEND, REPO / "App")
                     for linea in ordenes_por_usuario(texto, ordenes) if not any(p in linea for p in permitidas)]
        self.assertEqual(hallazgos, [], "usa rutas.orden_propia, orden_propia en Rust o la carpeta de la propia orden")

    def test_reconoce_las_formas_que_habia(self):
        ordenes = ["modelos-control", "mcode", "mcode-servidor", "mcode-config", "mcode-catalogo", "omp"]
        for texto in ('x = f"{H}/.local/bin/modelos-control"', '"$HOME/.local/bin/mcode-servidor"',
                      'os.path.join(H, ".local", "bin", "mcode")', 'os.path.join(H, ".local/bin", "mcode-servidor")',
                      'L="$HOME/.local/bin"\nexec "$L/omp"', 'L="$HOME/.local/bin"\n"${L}/mcode-servidor" &',
                      'BIN = f"{H}/.local/bin"\nsubprocess.run([f"{BIN}/mcode-config"])',
                      'BIN = os.path.join(H, ".local", "bin")\nruta = os.path.join(BIN, "mcode")',
                      'let l = home.join(".local/bin");\nlet m = l.join("mcode-servidor");',
                      '#!/bin/sh\nmcode-catalogo', '#!/bin/sh\nif [ -d x ]; then mcode-catalogo --json; fi',
                      '#!/bin/zsh\nr=$(mcode-servidor estado)'):
            with self.subTest(texto=texto):
                self.assertEqual(len(ordenes_por_usuario(texto, ordenes)), 1)
        for ajeno in ("~/.local/bin/uv", "~/.local/bin/omp-otro", 'L="$HOME/.local/bin"\n"$L/omp-otro"',
                      "/.local/bin/mcode-otro", 'let l = brida.bin();\nl.join("mcode-servidor")', "mcode-catalogo",
                      '#!/bin/sh\n# mcode-catalogo lo hace\n"$ORDENES/mcode-catalogo"', '#!/bin/sh\necho "usa mcode"'):
            with self.subTest(ajeno=ajeno):
                self.assertEqual(ordenes_por_usuario(ajeno, ordenes), [])

    def test_nadie_nombra_un_python_del_sistema(self):
        patron = re.compile(r"/(?:opt/homebrew|usr/local)/(?:bin|opt)/[^\s\"']*python")
        archivos = {h.split(":", 1)[0] for h in _hallazgos(patron, _fuentes(BACKEND, REPO / "App"))}
        self.assertEqual(archivos, set())

    def test_nadie_busca_python_en_el_path(self):
        """Ni una cabecera `env python` ni un guion que llame a `python3` sin decir cuál: en un Mac limpio no hay."""
        cabecera = re.compile(r"\A#!.*\bpython[\d.]*\s*$", re.M)
        llamada = re.compile(r"""^(?!\s*#).*(?<![\w./$"'{-])python3?(?:\.\d+)?\s+-""", re.M)
        hallados = {ruta for ruta, texto in _fuentes(BACKEND, REPO / "App" / "mcp")
                    if cabecera.search(texto.partition("\n")[0])
                    or (texto.startswith(("#!/bin/zsh", "#!/bin/sh\n", "#!/bin/bash", "#!/usr/bin/env bash"))
                        and llamada.search(texto))}
        self.assertEqual(hallados - SIN_EMPAQUETAR, set())

    def test_todas_las_ordenes_de_python_usan_el_lanzador_comun(self):
        de_python = 0
        for nombre in self.ordenes:
            primera, _, resto = (BACKEND / "bin" / nombre).read_text(encoding="utf-8").partition("\n")
            if primera in ("#!/bin/zsh", "#!/bin/sh", "#!/bin/bash", "#!/usr/bin/env bash"):
                continue
            de_python += 1
            with self.subTest(orden=nombre):
                self.assertRegex(primera, r'^#!/bin/sh -c .*\$\{f%/\*\}/\.\./python-control"')
                compile(resto, nombre, "exec")
        self.assertGreater(de_python, 20)


@unittest.skipUnless((INTERPRETE / "interprete.json").is_file(), "necesita el repositorio completo")
class TestManifiestoDelInterprete(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.fijado = json.loads((INTERPRETE / "interprete.json").read_text(encoding="utf-8"))
        cls.requisitos = dict(re.findall(r"^([A-Za-z0-9_.-]+)==([^\s\\]+)", (INTERPRETE / "requisitos.txt").read_text(
            encoding="utf-8"), re.M))
        base = json.loads((BACKEND / "gestor_modelos" / "base_dependencias.json").read_text(encoding="utf-8"))
        cls.base = {d["id"]: d for d in base["componentes"]}

    def test_la_base_describe_el_interprete_que_viaja_en_la_app(self):
        ficha = self.base["python-app"]
        self.assertEqual((ficha["version_fijada"], ficha["sha256"], ficha["bytes"]),
                         (self.fijado["version"], self.fijado["sha256"], self.fijado["bytes"]))
        self.assertEqual(ficha["resolutor"], "backend/python-control")
        self.assertTrue(os.access(REPO / ficha["resolutor"], os.X_OK))

    def test_la_descarga_esta_fijada(self):
        self.assertRegex(self.fijado["sha256"], r"^[0-9a-f]{64}$")
        self.assertTrue(self.fijado["url"].startswith("https://github.com/astral-sh/python-build-standalone/releases/"))
        self.assertIn(self.fijado["version"], self.fijado["url"])
        texto = (INTERPRETE / "requisitos.txt").read_text(encoding="utf-8")
        for bloque in re.split(r"\n(?=[A-Za-z0-9])", texto):
            if "==" in bloque.splitlines()[0]:
                self.assertIn("--hash=sha256:", bloque)
        for paquete in ("huggingface-hub", "pypdfium2", "pillow", "pyyaml", "packaging"):
            self.assertIn(paquete, self.requisitos)

    def test_una_cache_alterada_no_se_usa(self):
        """El archivo de la caché se comprueba siempre: si no coincide se vuelve a descargar, y sin red no hay intérprete."""
        with tempfile.TemporaryDirectory(dir=rutas.NVME_PRUEBAS) as tmp:
            piezas, cache, destino = Path(tmp, "python"), Path(tmp, "cache"), Path(tmp, "destino")
            piezas.mkdir()
            cache.mkdir()
            for nombre in ("preparar.sh", "requisitos.txt"):
                shutil.copy2(INTERPRETE / nombre, piezas)
            (piezas / "interprete.json").write_text(
                json.dumps({**self.fijado, "url": "https://127.0.0.1:1/python.tar.gz"}), encoding="utf-8")
            guardado = cache / "cpython-{version}-{publicacion}-{arquitectura}.tar.gz".format(**self.fijado)
            guardado.write_bytes(b"alterado")
            r = subprocess.run(["/bin/sh", str(piezas / "preparar.sh"), str(destino)], capture_output=True, text=True,
                               timeout=60, env={"PATH": "/usr/bin:/bin", "HOME": tmp, "BRIDA_CACHE_EMPAQUETADO": str(cache)})
            self.assertNotEqual(r.returncode, 0)
            self.assertFalse(destino.exists())
            self.assertEqual(sorted(p.name for p in cache.iterdir()), [guardado.name, "ruedas"])


class TestAuxiliarDeDiscos(unittest.TestCase):
    """«Acceso almacenamiento» sale de la app: un Mac sin las herramientas de desarrollo no puede compilarlo."""

    def setUp(self):
        temporal = tempfile.TemporaryDirectory(dir=rutas.NVME_PRUEBAS)
        self.addCleanup(temporal.cleanup)
        self.carpeta = Path(temporal.name)
        self.incluido = self.carpeta / "app" / "Acceso almacenamiento.app"
        for nombre, valor in (("herramienta_app", lambda _nombre: str(self.incluido)),
                              ("herramientas_desarrollo", lambda: False)):
            parche = mock.patch.object(rutas, nombre, valor)
            parche.start()
            self.addCleanup(parche.stop)

    def _crear(self) -> Path:
        app = self.carpeta / "Acceso almacenamiento.app"
        acceso_almacenamiento.crear_desde_cero(str(app), firmar=lambda _app: None)
        return app / "Contents" / "MacOS" / "acceso-almacenamiento"

    def test_usa_el_de_la_app_sin_compilar(self):
        programa = self.incluido / "Contents" / "MacOS" / "acceso-almacenamiento"
        programa.parent.mkdir(parents=True)
        programa.write_text("incluido", encoding="utf-8")
        ejecutable = self._crear()
        self.assertEqual(ejecutable.read_text(encoding="utf-8"), "incluido")
        self.assertTrue(os.access(ejecutable, os.X_OK))

    def test_sin_el_ni_herramientas_lo_dice_y_no_lanza_nada(self):
        with mock.patch.object(acceso_almacenamiento.subprocess, "run") as lanzado, \
                self.assertRaisesRegex(acceso_almacenamiento.ErrorAuxiliar, "vuelve a instalar Brida"):
            self._crear()
        lanzado.assert_not_called()


class TestLanzador(unittest.TestCase):
    """`python-control` en una app simulada: el intérprete es un doble que escribe con qué lo llaman."""

    def setUp(self):
        temporal = tempfile.TemporaryDirectory(prefix="base propia ", dir=rutas.NVME_PRUEBAS)
        self.addCleanup(temporal.cleanup)
        self.recursos = Path(temporal.name).resolve() / "Brida de prueba.app" / "Contents" / "Resources"
        self.enlaces = Path(temporal.name).resolve() / "casa" / ".local" / "bin"
        self.enlaces.mkdir(parents=True)
        self.bin = self.recursos / "backend" / "bin"
        self.bin.mkdir(parents=True)
        origen = Path(rutas.orden_propia("modelos-control")).resolve().parent
        shutil.copy2(origen.parent / "python-control", self.recursos / "backend")
        primera = (origen / "modelos-control").read_text(encoding="utf-8").splitlines()[0]
        self.orden = self.bin / "modelos-control"
        self.orden.write_text(primera + "\nraise SystemExit('no debe leerse aquí')\n", encoding="utf-8")
        self.orden.chmod(0o755)

    def _con_interprete(self) -> str:
        doble = self.recursos / "python" / "bin" / "python3"
        doble.parent.mkdir(parents=True)
        doble.write_text('#!/bin/sh\nprintf "%s\\n" "$0" "$@"\n', encoding="utf-8")
        doble.chmod(0o755)
        return str(doble)

    def _ejecutar(self, orden: Path, *argumentos: str) -> subprocess.CompletedProcess:
        return subprocess.run([str(orden), *argumentos], capture_output=True, text=True, timeout=20, cwd="/",
                              env={"PATH": "/usr/bin:/bin", "HOME": str(self.enlaces.parents[1])})

    def test_usa_el_interprete_de_la_app_tambien_por_un_enlace_y_con_espacios(self):
        interprete = self._con_interprete()
        enlace = self.enlaces / "modelos-control"
        enlace.symlink_to(self.orden)
        for llamada in (self.orden, enlace):
            with self.subTest(llamada=llamada.parent.name):
                r = self._ejecutar(llamada, "estado", "con espacio", "$HOME")
                self.assertEqual((r.returncode, r.stderr), (0, ""))
                self.assertEqual(r.stdout.splitlines(),
                                 [interprete, "-B", str(llamada), "estado", "con espacio", "$HOME"])

    def test_la_orden_recibe_el_entorno_sin_cambios(self):
        doble = Path(self._con_interprete())
        doble.write_text("#!/bin/sh\n/usr/bin/env\n", encoding="utf-8")
        propias = {"PYTHON": "/otro/python3", "BACKEND": "otro", "candidato": "otro"}
        r = subprocess.run([str(self.orden)], capture_output=True, text=True, timeout=20, cwd="/",
                           env={"PATH": "/usr/bin:/bin", "HOME": "/", **propias})
        recibido = dict(linea.split("=", 1) for linea in r.stdout.splitlines() if "=" in linea)
        self.assertEqual({k: recibido.get(k) for k in propias}, propias)

    def test_sin_interprete_la_app_lo_dice_y_no_recurre_al_del_sistema(self):
        r = self._ejecutar(self.orden, "estado")
        self.assertEqual((r.returncode, r.stdout), (127, ""))
        self.assertIn("vuelve a instalarla", r.stderr)


class TestSinPaqueteEnLaCasa(unittest.TestCase):
    """El paquete se encuentra junto al código que lo lanza, aunque la carpeta personal esté vacía."""

    def test_la_ventana_de_pruebas_pesadas_arranca(self):
        with tempfile.TemporaryDirectory(dir=rutas.NVME_PRUEBAS) as casa:
            salida = Path(casa, "ventana.log")
            entorno = {k: v for k, v in os.environ.items() if k != "PYTHONPATH"}
            with mock.patch.dict(os.environ, {**entorno, "HOME": casa}, clear=True), \
                    mock.patch.multiple(pruebas_pesadas, DIR=casa, SALIDA_RUNNER=str(salida)):
                pid = pruebas_pesadas.lanzar_runner(modo="--ver")
            self.assertIsNotNone(pid)
            _, codigo = os.waitpid(pid, 0)
            self.assertEqual(os.waitstatus_to_exitcode(codigo), 0, salida.read_text(encoding="utf-8"))

    def test_el_registro_de_motores_encuentra_las_ordenes_de_brida(self):
        """Magnitude se declara como `{ordenes}/magnitude-aislado`: ni la detección ni el respaldo pueden perderlo."""
        propia = rutas.orden_propia("magnitude-aislado")
        self.assertEqual(motores.ruta_registro("{ordenes}/magnitude-aislado"), propia)
        self.assertEqual(motores.registro()["magnitude"]["binario"], "{ordenes}/magnitude-aislado")
        self.assertIsNone(fallback_hardware._disponible("magnitude", {}))
        with mock.patch.dict(os.environ, {"GESTOR_BIN": "/carpeta-que-no-existe"}):
            self.assertIn("no está instalado", fallback_hardware._disponible("magnitude", {}))


class TestOrdenPropia(unittest.TestCase):
    def test_viaja_con_el_paquete_y_gestor_bin_manda(self):
        entorno = {k: v for k, v in os.environ.items() if k != "GESTOR_BIN"}
        with mock.patch.dict(os.environ, entorno, clear=True):
            propia = rutas.orden_propia("modelos-control")
            self.assertEqual(propia, str(Path(rutas.__file__).resolve().parents[1] / "bin" / "modelos-control"))
            os.environ["GESTOR_BIN"] = "/otra carpeta"
            self.assertEqual(rutas.orden_propia("modelos-control"), "/otra carpeta/modelos-control")


if __name__ == "__main__":
    unittest.main()
