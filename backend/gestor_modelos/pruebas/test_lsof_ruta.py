"""Guarda y pruebas de comportamiento para la ruta absoluta compartida de `lsof`.

`lsof` vive en `/usr/sbin`, que no siempre figura en el `PATH` del proceso (servicios, launchd, `env -i`).
Todas las llamadas del backend Python (módulos de `gestor_modelos/` y guiones Python de `bin/`) deben usar
`tabla_procesos.RUTA_LSOF` sin duplicar el literal `"/usr/sbin/lsof"` ni invocar `"lsof"` desnudo. Se queda fuera
`gestor_modelos/testigo.py`: el testigo es independiente a propósito y no puede importar código de Brida; nombra los
programas del sistema (`/bin/ps`, `/usr/bin/footprint`, `/usr/sbin/lsof`) como cualquier otra herramienta de macOS.
"""
from __future__ import annotations

import ast
import os
import re
import shutil
import socket
import stat
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
if LIB not in sys.path:
    sys.path.insert(0, LIB)

from gestor_modelos import (  # noqa: E402
    adaptador_magnitude,
    limpieza,
    mlx_entornos,
    procesos,
    rutas,
    tabla_procesos,
)

_RAIZ = Path(LIB).resolve()
_PATH_MINIMO = "/usr/bin:/bin"


def _nodos_docstring(arbol: ast.AST) -> set[int]:
    """Identificadores de los nodos `ast.Constant` que son docstrings de módulo, clase o función."""
    ids: set[int] = set()
    for nodo in ast.walk(arbol):
        if isinstance(nodo, (ast.Module, ast.ClassDef, ast.FunctionDef, ast.AsyncFunctionDef)) and nodo.body:
            primero = nodo.body[0]
            if (
                isinstance(primero, ast.Expr)
                and isinstance(primero.value, ast.Constant)
                and isinstance(primero.value.value, str)
            ):
                ids.add(id(primero.value))
    return ids


def _literales_lsof_en(codigo: str, *, es_tabla_procesos: bool = False) -> list[tuple[int, str]]:
    """Devuelve `(linea, valor)` para cada literal de cadena `"lsof"`, `".../lsof"` o que contenga
    `"/usr/sbin/lsof"` fuera de docstrings. En `tabla_procesos.py` se admite únicamente la asignación
    de nivel superior `RUTA_LSOF = "/usr/sbin/lsof"`."""
    arbol = ast.parse(codigo)
    docstrings = _nodos_docstring(arbol)
    permitido: int | None = None
    if es_tabla_procesos:
        for sentencia in arbol.body:
            if (
                isinstance(sentencia, ast.Assign)
                and len(sentencia.targets) == 1
                and isinstance(sentencia.targets[0], ast.Name)
                and sentencia.targets[0].id == "RUTA_LSOF"
                and isinstance(sentencia.value, ast.Constant)
                and sentencia.value.value == "/usr/sbin/lsof"
            ):
                permitido = id(sentencia.value)
                break

    hallazgos: list[tuple[int, str]] = []
    for nodo in ast.walk(arbol):
        if not isinstance(nodo, ast.Constant) or not isinstance(nodo.value, str):
            continue
        if id(nodo) in docstrings or id(nodo) == permitido:
            continue
        valor = nodo.value
        if valor == "lsof" or valor.endswith("/lsof") or "/usr/sbin/lsof" in valor:
            hallazgos.append((nodo.lineno, valor))
    return sorted(hallazgos)


def _es_script_python(ruta: Path) -> bool:
    if ruta.suffix == ".py":
        return True
    try:
        with ruta.open("rb") as fh:
            primera = fh.readline(256)
    except OSError:
        return False
    return primera.startswith(b"#!") and b"python" in primera.lower()


def _archivos_producto() -> list[Path]:
    archivos: list[Path] = []
    for ruta in sorted((_RAIZ / "gestor_modelos").rglob("*.py")):
        rel = ruta.relative_to(_RAIZ)
        if "pruebas" in rel.parts or "__pycache__" in rel.parts or ruta.name == "testigo.py":
            continue
        archivos.append(ruta)
    for ruta in sorted((_RAIZ / "bin").iterdir()):
        if ruta.is_file() and _es_script_python(ruta):
            archivos.append(ruta)
    return archivos


class TestGuardaRutaLsof(unittest.TestCase):
    """Guarda AST: una única definición de la ruta absoluta de `lsof` en todo el backend Python."""

    def test_constante_unica_y_absoluta(self):
        self.assertEqual(tabla_procesos.RUTA_LSOF, "/usr/sbin/lsof")
        self.assertTrue(os.path.isabs(tabla_procesos.RUTA_LSOF))
        self.assertTrue(os.path.isfile(tabla_procesos.RUTA_LSOF) and os.access(tabla_procesos.RUTA_LSOF, os.X_OK))

    def test_ningun_archivo_de_producto_repite_lsof_ni_ruta_literal(self):
        archivos = _archivos_producto()
        self.assertGreaterEqual(len(archivos), 10)
        violaciones: list[str] = []
        for ruta in archivos:
            es_tabla = ruta.resolve() == (_RAIZ / "gestor_modelos" / "tabla_procesos.py").resolve()
            codigo = ruta.read_text(encoding="utf-8")
            for linea, valor in _literales_lsof_en(codigo, es_tabla_procesos=es_tabla):
                rel = ruta.relative_to(_RAIZ)
                violaciones.append(f"{rel}:{linea}: {valor!r}")
        self.assertEqual(violaciones, [], f"literales de lsof fuera de tabla_procesos.RUTA_LSOF: {violaciones}")

    def test_guarda_detecta_mutaciones_de_lsof(self):
        self.assertEqual(
            _literales_lsof_en('salida_ps(["lsof", "-nP"])\n'),
            [(1, "lsof")],
        )
        self.assertEqual(
            _literales_lsof_en('salida_ps(["/usr/sbin/lsof", "-nP"])\n'),
            [(1, "/usr/sbin/lsof")],
        )
        self.assertEqual(
            _literales_lsof_en('_LSOF = "/usr/sbin/lsof"\n'),
            [(1, "/usr/sbin/lsof")],
        )
        self.assertEqual(
            _literales_lsof_en('ruta = os.path.join("/usr/sbin", "lsof")\n'),
            [(1, "lsof")],
        )
        self.assertEqual(
            _literales_lsof_en('ruta = f"{base}/lsof"\n'),
            [(1, "/lsof")],
        )
        self.assertEqual(
            _literales_lsof_en('ruta = "/opt/local/bin/lsof"\n'),
            [(1, "/opt/local/bin/lsof")],
        )
        # En tabla_procesos.py, la primera definición se permite y una segunda falla.
        self.assertEqual(
            _literales_lsof_en('RUTA_LSOF = "/usr/sbin/lsof"\n', es_tabla_procesos=True),
            [],
        )
        self.assertEqual(
            _literales_lsof_en(
                'RUTA_LSOF = "/usr/sbin/lsof"\nOTRA = "/usr/sbin/lsof"\n',
                es_tabla_procesos=True,
            ),
            [(2, "/usr/sbin/lsof")],
        )
        # Los docstrings y el uso de la constante no disparan falsos positivos.
        limpio = (
            '"""Usa lsof para inspeccionar sockets."""\n'
            'def f():\n'
            '    """Ejecuta /usr/sbin/lsof."""\n'
            '    return salida_ps([RUTA_LSOF, "-nP"])\n'
        )
        self.assertEqual(_literales_lsof_en(limpio), [])

    def test_adaptador_magnitude_usa_constante_compartida(self):
        fake = mock.Mock(return_value="")
        with mock.patch.object(adaptador_magnitude, "salida_ps", fake):
            adaptador_magnitude._retirar_huerfano()
        fake.assert_called_once_with(
            [tabla_procesos.RUTA_LSOF, "-nP", f"-iTCP:{adaptador_magnitude.PUERTO_MAGNITUDE}", "-sTCP:LISTEN", "-t"]
        )

    def test_ningun_archivo_rust_de_producto_repite_lsof_ni_ruta_literal(self):
        rust_raiz = _RAIZ / "rust"
        if not rust_raiz.is_dir():
            self.skipTest("sin árbol rust")
        patron = re.compile(r'"(/usr/sbin/)?lsof"')
        violaciones: list[str] = []
        for crate in ("brida-nucleo", "brida-ordenes", "brida-prueba", "app", "brida-suministro"):
            src = rust_raiz / crate / "src"
            if not src.is_dir():
                continue
            for ruta in sorted(src.rglob("*.rs")):
                es_tabla = ruta.resolve() == (rust_raiz / "brida-nucleo" / "src" / "tabla_procesos.rs").resolve()
                en_tests = False
                for num, linea in enumerate(ruta.read_text(encoding="utf-8").splitlines(), 1):
                    limpia = linea.strip()
                    if limpia.startswith("#[cfg(test)]"):
                        en_tests = True
                        continue
                    if en_tests or limpia.startswith("//"):
                        continue
                    if es_tabla and limpia == 'pub const RUTA_LSOF: &str = "/usr/sbin/lsof";':
                        continue
                    if patron.search(linea):
                        violaciones.append(f"{ruta.relative_to(_RAIZ)}:{num}: {limpia}")
        self.assertEqual(violaciones, [], f"literales de lsof en Rust fuera de RUTA_LSOF: {violaciones}")

    def test_ruta_lsof_seam_solo_bajo_aislamiento_validado(self):
        os.makedirs(rutas.NVME_PRUEBAS, exist_ok=True)
        raiz = tempfile.mkdtemp(prefix="ruta-lsof-seam-", dir=rutas.NVME_PRUEBAS)
        self.addCleanup(shutil.rmtree, raiz, True)
        shim = os.path.join(raiz, "shim-lsof")
        with open(shim, "w", encoding="utf-8") as fh:
            fh.write("#!/bin/sh\nexit 0\n")
        os.chmod(shim, stat.S_IRWXU | stat.S_IRGRP | stat.S_IXGRP | stat.S_IROTH | stat.S_IXOTH)
        shim_real = os.path.realpath(shim)

        no_ejec = os.path.join(raiz, "no-ejec")
        with open(no_ejec, "w", encoding="utf-8") as fh:
            fh.write("texto")
        os.chmod(no_ejec, 0o644)

        enlace = os.path.join(raiz, "enlace-fuera")
        os.symlink("/bin/echo", enlace)

        with mock.patch.dict(os.environ, {}, clear=False):
            os.environ.pop("BRIDA_LSOF_PRUEBA", None)
            self.assertEqual(tabla_procesos.ruta_lsof(), tabla_procesos.RUTA_LSOF)

        with mock.patch.object(rutas, "PRUEBA", raiz), mock.patch.dict(
            os.environ, {"BRIDA_LSOF_PRUEBA": shim}
        ):
            self.assertEqual(tabla_procesos.ruta_lsof(), shim_real)

        with mock.patch.object(rutas, "PRUEBA", ""), mock.patch.dict(
            os.environ, {"BRIDA_LSOF_PRUEBA": shim}
        ):
            self.assertEqual(tabla_procesos.ruta_lsof(), tabla_procesos.RUTA_LSOF)

        for invalida in ("/bin/echo", no_ejec, enlace):
            with mock.patch.object(rutas, "PRUEBA", raiz), mock.patch.dict(
                os.environ, {"BRIDA_LSOF_PRUEBA": invalida}
            ):
                self.assertEqual(tabla_procesos.ruta_lsof(), tabla_procesos.RUTA_LSOF)


class TestLsofConPathMinimo(unittest.TestCase):
    """Llamadores reales ejecutados con `PATH=/usr/bin:/bin`, donde `lsof` no se resuelve por nombre."""

    def setUp(self):
        self._parche_path = mock.patch.dict(os.environ, {"PATH": _PATH_MINIMO})
        self._parche_path.start()
        self.addCleanup(self._parche_path.stop)
        self.assertIsNone(shutil.which("lsof"), "lsof no debe estar en PATH mínimo")

    def test_procesos_pids_en_escucha_y_escucha_el_proceso(self):
        sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        sock.bind(("127.0.0.1", 0))
        sock.listen(1)
        self.addCleanup(sock.close)
        puerto = sock.getsockname()[1]

        self.assertEqual(procesos.pids_en_escucha([puerto]), {puerto: os.getpid()})
        self.assertTrue(procesos.escucha_el_proceso(puerto, os.getpid()))

    def test_mlx_entornos_procesos_con_mlx(self):
        raiz = tempfile.mkdtemp(prefix="ruta-lsof-mlx-", dir=rutas.PRUEBA or None)
        self.addCleanup(shutil.rmtree, raiz, True)
        carpeta = os.path.join(raiz, "mlx")
        os.makedirs(carpeta, exist_ok=True)
        archivo = os.path.join(carpeta, "pieza.bin")
        with open(archivo, "wb") as f:
            f.write(b"prueba")
        proc = subprocess.Popen(
            [sys.executable, "-c", "import sys, time; f = open(sys.argv[1], 'rb'); time.sleep(60)", archivo],
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            env={"PATH": _PATH_MINIMO},
        )

        def cerrar():
            if proc.poll() is None:
                proc.kill()
            proc.wait(timeout=10)

        self.addCleanup(cerrar)
        pids: list[int] = []
        for _ in range(50):
            pids = mlx_entornos.procesos_con_mlx(raiz)
            if proc.pid in pids:
                break
            time.sleep(0.1)
        self.assertIn(proc.pid, pids)

    def test_limpieza_abierto(self):
        raiz = tempfile.mkdtemp(prefix="ruta-lsof-limpieza-", dir=rutas.PRUEBA or None)
        self.addCleanup(shutil.rmtree, raiz, True)
        archivo = os.path.join(raiz, "dato.bin")
        with open(archivo, "wb") as f:
            f.write(b"prueba")
        with open(archivo, "rb"):
            self.assertTrue(limpieza.abierto(archivo))
        self.assertFalse(limpieza.abierto(archivo))


if __name__ == "__main__":
    unittest.main()
