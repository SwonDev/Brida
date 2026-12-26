"""El backend no habla con SwiftBar.

La barra superior es el panel nativo (App/BarraBrida), que se refresca por eventos: vigila
~/.local/state/modelos-motores con eventos del sistema de archivos y hace además una pasada cada
15 s. Estas pruebas fallan si vuelve una URL swiftbar:// a los programas instalados o si la marca
de refresco deja de publicarse como un cambio de directorio que el vigilante pueda ver.
"""
from __future__ import annotations

import json
import os
import re
import select
import subprocess
import sys
import unittest

from pathlib import Path
from unittest import mock

LIB = Path(os.environ.get("GESTOR_LIB") or Path(__file__).resolve().parents[2])
sys.path.insert(0, str(LIB))
from gestor_modelos import panel, rutas, util  # noqa: E402
from gestor_modelos.pruebas import entorno  # noqa: E402

PAQUETE = LIB / "gestor_modelos"
BIN = Path(entorno.binarios(str(LIB)))
URL = re.compile(rb"swiftbar://", re.IGNORECASE)
TAMANO_MAXIMO = 2 * 1024 * 1024


def _programas():
    """Los guiones del bin (empiezan por #!); los binarios grandes no se leen."""
    for ruta in sorted(BIN.iterdir()):
        if ruta.is_symlink() or not ruta.is_file() or ruta.stat().st_size > TAMANO_MAXIMO:
            continue
        with open(ruta, "rb") as f:
            if f.read(2) != b"#!":
                continue
        yield ruta


def _fuentes():
    for ruta in sorted(PAQUETE.rglob("*.py")):
        relativa = ruta.relative_to(PAQUETE)
        if "pruebas" in relativa.parts or "__pycache__" in relativa.parts:
            continue
        yield ruta


class TestSinURLDeSwiftBar(unittest.TestCase):
    def test_ningun_programa_ni_fuente_abre_una_url_swiftbar(self):
        hallazgos = []
        for ruta in (*_programas(), *_fuentes()):
            for numero, linea in enumerate(ruta.read_bytes().splitlines(), 1):
                if URL.search(linea):
                    hallazgos.append(f"{ruta}:{numero}: {linea.decode('utf-8', 'replace').strip()}")
        self.assertEqual([], hallazgos, "reaparece una llamada a SwiftBar:\n" + "\n".join(hallazgos))


class TestMarcaDeRefresco(unittest.TestCase):
    def setUp(self):
        self.marca = Path(rutas.estado(panel.MARCA))
        self.marca.unlink(missing_ok=True)

    def test_la_marca_vive_en_el_directorio_que_vigila_el_panel(self):
        self.assertEqual(Path(rutas.ESTADO), self.marca.parent)
        self.assertEqual(str(self.marca), panel.avisar("prueba"))
        datos = json.loads(self.marca.read_text(encoding="utf-8"))
        self.assertEqual("prueba", datos["origen"])
        self.assertIsInstance(datos["refresco"], float)

    def test_cada_aviso_despierta_a_un_vigilante_del_directorio(self):
        """El panel escucha el directorio con kqueue: reescribir el archivo en el sitio no le llega."""
        os.makedirs(rutas.ESTADO, exist_ok=True)
        descriptor = os.open(rutas.ESTADO, os.O_RDONLY)
        self.addCleanup(os.close, descriptor)
        cola = select.kqueue()
        self.addCleanup(cola.close)
        cola.control([select.kevent(descriptor, filter=select.KQ_FILTER_VNODE,
                                    flags=select.KQ_EV_ADD | select.KQ_EV_ENABLE,
                                    fflags=select.KQ_NOTE_WRITE)], 0, 0)
        panel.avisar("uno")   # el alta inicial también cambia el directorio
        self.assertTrue(cola.control(None, 10, 2.0))
        cola.control(None, 10, 0)   # vaciar lo pendiente
        panel.avisar("dos")
        self.assertTrue(cola.control(None, 1, 2.0), "el aviso no produjo un cambio en el directorio")
        self.assertEqual("dos", json.loads(self.marca.read_text(encoding="utf-8"))["origen"])

    def test_un_fallo_de_disco_no_tumba_la_orden(self):
        with mock.patch.object(util, "guardar_json", side_effect=OSError("disco lleno")):
            self.assertIsNone(panel.avisar("prueba"))


class TestOrdenModelosPanel(unittest.TestCase):
    def setUp(self):
        self.marca = Path(rutas.estado(panel.MARCA))
        self.marca.unlink(missing_ok=True)
        self.orden = BIN / "modelos-panel"

    def _ejecutar(self, *args):
        return subprocess.run([str(self.orden), *args], capture_output=True, text=True,
                              env={**os.environ, "GESTOR_LIB": str(LIB)}, timeout=30)

    def test_publica_la_marca(self):
        self.assertTrue(self.orden.is_file(), self.orden)
        r = self._ejecutar("cli")
        self.assertEqual(0, r.returncode, r.stderr)
        self.assertEqual("cli", json.loads(self.marca.read_text(encoding="utf-8"))["origen"])

    def test_la_ayuda_no_escribe_nada(self):
        for argumento in ("-h", "--help", "help"):
            with self.subTest(argumento=argumento):
                self.marca.unlink(missing_ok=True)
                r = self._ejecutar(argumento)
                self.assertEqual(0, r.returncode, r.stderr)
                self.assertIn("modelos-panel", r.stdout)
                self.assertFalse(self.marca.exists())

    def test_un_origen_de_mas_es_uso_incorrecto(self):
        self.assertEqual(2, self._ejecutar("uno", "dos").returncode)


if __name__ == "__main__":
    unittest.main()
