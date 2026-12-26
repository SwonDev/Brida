"""Seguridad de los CLI del gestor: ayuda y opciones desconocidas sin ningún efecto.

    python3.12 -m unittest gestor_modelos.pruebas.test_seguridad_cli -v

Cada CLI se ejecuta con un HOME aislado (copia del paquete y enlaces a los programas) y
`ps`, `lsof`, `launchctl`, `osascript`, `open`, `ssh`, `scp` y `du` sustituidos por dobles
que solo anotan su invocación. Así una errata que llegara a ejecutar una orden destructiva
no puede tocar procesos ni servicios reales, y la prueba lo delata: el árbol del HOME debe
quedar idéntico y el registro de dobles vacío. Nunca se ejecuta `liberar --todos`.
"""
from __future__ import annotations

import hashlib
import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

LIB = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))  # raíz del paquete en uso
from gestor_modelos import borrado_temporales, rutas  # noqa: E402
from gestor_modelos.pruebas import entorno   # noqa: E402

def _cli(nombre: str) -> str:
    return entorno.binario_repositorio(nombre)

# nombre → argumento de ayuda que debe aparecer en la salida (para no confundirla con otra cosa)
CLIS = {
    "modelos-control": "modelos-control",
    "modelos-vigilante": "uso",
    "mcode-servidor": "mcode-servidor",
    "mcode-catalogo": "uso",
    "omlx-actualizar": "uso",
    "qwegn-actualizar": "uso",
    "strata-actualizar": "uso",
    "runtimes-locales": "uso",
    "modelos-servicios": "uso",
    "modelos-sincronizar": "uso",
    "modelos-descargas": "uso",
    "modelos-recomendar": "uso",
    "gentle-shell-config": "uso",
    "mcode-config": "uso",
    "omp-modelos": "uso",
    "programar-modelos": "usage",
    "modelos-harness-extra": "uso",
}
# El checkout conserva la fuente Swift del operador, no los binarios firmados de libexec. Su
# compilación y firma se validan fuera de esta suite.

DOBLES = ("ps", "lsof", "launchctl", "osascript", "open", "ssh", "scp", "du", "sleep", "security")


def _huella(raiz: str) -> list[tuple]:
    """Todo lo que un CLI no debe cambiar: nombres, tipos, enlaces, tamaños y fechas."""
    filas: list[tuple] = []
    for base, dirs, ficheros in os.walk(raiz):
        dirs.sort()
        for nombre in dirs + ficheros:
            ruta = os.path.join(base, nombre)
            rel = os.path.relpath(ruta, raiz)
            if os.path.islink(ruta):
                filas.append((rel, "l", os.readlink(ruta)))
            elif os.path.isdir(ruta):
                filas.append((rel, "d", None))
            elif os.path.isfile(ruta):
                with open(ruta, "rb") as fh:
                    filas.append((rel, "f", os.stat(ruta).st_size,
                                  os.stat(ruta).st_mtime_ns, hashlib.sha256(fh.read()).hexdigest()))
    return filas


class TestAyudaSinEfectos(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.mkdtemp(prefix="cli-seguridad-", dir=rutas.NVME_PRUEBAS)
        try:
            cls._preparar()
        except BaseException:
            borrado_temporales.borrar_arbol(cls.tmp)   # el setUpClass falló a mitad: no deja residuo
            raise

    @classmethod
    def _preparar(cls):
        cls.home = os.path.join(cls.tmp, "home")
        for sub in (".local/bin", ".local/lib", ".minimax", ".config/modelos-locales", ".local/state/modelos-motores",
                    ".omp/agent", ".gentle-shell", "Library/LaunchAgents"):
            os.makedirs(os.path.join(cls.home, sub), exist_ok=True)
        # El paquete se copia (no se enlaza): importar no puede escribir __pycache__ en el real.
        shutil.copytree(os.path.join(LIB, "gestor_modelos"), os.path.join(cls.home, ".local/lib/gestor_modelos"),
                        ignore=shutil.ignore_patterns("__pycache__", "*.pyc"))
        # El alias de nivel superior se toma del checkout para los CLI que aún lo importan así.
        shutil.copy2(os.path.join(LIB, "gestor_modelos", "motores_prueba.py"),
                     os.path.join(cls.home, ".local/lib", "motores_prueba.py"))
        # Este ayudante externo no pertenece al checkout. El doble permite importar los CLI para --help y
        # falla explícitamente si un camino de ejecución intenta usarlo.
        ayudante = os.path.join(cls.home, ".local/lib", "harness_mantenimiento.py")
        with open(ayudante, "w", encoding="utf-8") as fh:
            fh.write(
                "def _no_disponible(*args, **kwargs):\n"
                "    raise AssertionError('el doble externo no debe ejecutarse en esta prueba')\n"
                "def edad_actualizaciones_h():\n    return 24\n"
                "def intervalo_actualizaciones_s():\n    return 86400\n"
                "politica_actualizaciones = _no_disponible\n"
            )
        # Solo se enlazan programas que pertenecen al checkout bajo prueba.
        for nombre in CLIS:
            origen = _cli(nombre)
            os.symlink(origen, os.path.join(cls.home, ".local/bin", nombre))
        # Dobles: sin salida y con registro; `ps` vacío evita que una liberación accidental vea servidores.
        cls.dobles = os.path.join(cls.tmp, "dobles")
        os.makedirs(cls.dobles)
        cls.registro = os.path.join(cls.tmp, "dobles.log")
        for nombre in DOBLES:
            ruta = os.path.join(cls.dobles, nombre)
            with open(ruta, "w", encoding="utf-8") as fh:
                fh.write(f'#!/bin/sh\nprintf "%s\\n" "{nombre} $*" >> "$DOBLES_LOG"\nexit 0\n')
            os.chmod(ruta, 0o755)
        cls.env = {
            "HOME": cls.home,
            "PATH": f"{cls.dobles}:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin",
            "TMPDIR": cls.tmp,
            "DOBLES_LOG": cls.registro,
            "PYTHONDONTWRITEBYTECODE": "1",
            "LANG": "es_ES.UTF-8",
            "LC_ALL": "es_ES.UTF-8",
        }
        cls.base = _huella(cls.home)

    @classmethod
    def tearDownClass(cls):
        borrado_temporales.borrar_arbol(cls.tmp)

    def setUp(self):
        self.assertEqual(self.base, _huella(self.home), "el HOME aislado cambió entre pruebas")
        try:
            os.unlink(self.registro)
        except FileNotFoundError:
            pass

    def tearDown(self):
        self.assertEqual(self.base, _huella(self.home), "un CLI escribió en su HOME con --help/errata")
        restos = ""
        if os.path.exists(self.registro):
            with open(self.registro, encoding="utf-8") as fh:
                restos = fh.read()
        self.assertEqual("", restos, "un CLI lanzó un comando del sistema con --help/errata")

    def _cli(self, ruta: str, *args: str) -> subprocess.CompletedProcess:
        return subprocess.run([ruta, *args], env=self.env, capture_output=True, text=True, timeout=120)

    def _salida(self, r: subprocess.CompletedProcess) -> str:
        return (r.stdout or "") + (r.stderr or "")

    def test_todos_los_cli_son_del_checkout(self):
        bin_checkout = Path(__file__).resolve().parents[2] / "bin"
        for nombre in CLIS:
            with self.subTest(cli=nombre):
                self.assertEqual(Path(_cli(nombre)), bin_checkout / nombre)
                self.assertTrue((bin_checkout / nombre).is_file())

    def test_ayuda_explicita_sin_efectos(self):
        for nombre, marca in CLIS.items():
            with self.subTest(cli=nombre):
                for opcion in ("--help", "-h", "help"):
                    r = self._cli(_cli(nombre), opcion)
                    salida = self._salida(r).lower()
                    self.assertEqual(0, r.returncode, f"{nombre} {opcion}: {self._salida(r)[-400:]}")
                    self.assertIn(marca, salida, f"{nombre} {opcion} no muestra ayuda: {salida[:200]}")
                    self.assertNotIn("traceback", salida, f"{nombre} {opcion}: {salida[-400:]}")

    def test_opcion_desconocida_muestra_ayuda_sin_efectos(self):
        for nombre, marca in CLIS.items():
            with self.subTest(cli=nombre):
                r = self._cli(_cli(nombre), "--opcion-que-no-existe")
                salida = self._salida(r).lower()
                self.assertEqual(2, r.returncode, f"{nombre}: {self._salida(r)[-400:]}")
                self.assertIn(marca, salida, f"{nombre} no muestra ayuda: {salida[:200]}")
                self.assertNotIn("traceback", salida, f"{nombre}: {salida[-400:]}")

    def test_liberar_exige_todos(self):
        r = self._cli(_cli("modelos-control"), "liberar")
        self.assertEqual(2, r.returncode)
        self.assertIn("--todos", self._salida(r))
        # La ayuda tiene prioridad incluso con la orden destructiva delante: no libera nada.
        r = self._cli(_cli("modelos-control"), "liberar", "--todos", "--help")
        self.assertEqual(0, r.returncode)
        self.assertIn("modelos-control", self._salida(r))

    def test_ordenes_de_estado_sin_sus_argumentos(self):
        casos = [
            ("modelos-control", "cerrar"),                 # falta el PID
            ("modelos-control", "reposo", "--inventado"),
            ("mcode-servidor", "--servir-modelo"),         # faltan id y puerto
            ("mcode-servidor", "--servir-imagen"),
            ("omlx-actualizar", "--volver"),               # volver a «la anterior» sin decir cuál
            ("runtimes-locales", "--solo"),                # falta la lista de runtimes
            ("modelos-descargas", "--concurrente"),        # falta el modelo
        ]
        for nombre, *args in casos:
            with self.subTest(cli=nombre, args=args):
                r = self._cli(_cli(nombre), *args)
                self.assertEqual(2, r.returncode, f"{nombre} {args}: {self._salida(r)[-400:]}")
                self.assertNotIn("traceback", self._salida(r).lower())

    def test_mcode_servidor_no_arranca_con_ayuda(self):
        # El guardia va antes de crear sus carpetas; si no, el HOME aislado tendría .minimax nuevo.
        r = self._cli(_cli("mcode-servidor"), "--help")
        self.assertEqual(0, r.returncode)
        self.assertFalse(os.path.exists(os.path.join(self.home, ".minimax/mcode-servidor.pid")))


if __name__ == "__main__":
    unittest.main()
