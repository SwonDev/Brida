"""El volcado de peticiones de mcode-servidor no escribe fuera de su carpeta.

    python3.12 -m unittest gestor_modelos.pruebas.test_volcado_peticiones -v

Un id del catálogo puede llevar `/` o `..`: el nombre del archivo lo lleva saneado. La carpeta no
puede ser un enlace y el archivo se abre sin seguir enlaces. Todo ocurre en una carpeta temporal.
"""
from __future__ import annotations

import importlib.machinery
import importlib.util
import os
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from gestor_modelos.pruebas import entorno

LIB = Path(__file__).resolve().parents[2]
MCODE = Path(entorno.binarios(str(LIB))) / "mcode-servidor"


def _cargar_mcode():
    nombre = "mcode_servidor_volcado"
    cargador = importlib.machinery.SourceFileLoader(nombre, str(MCODE))
    modulo = importlib.util.module_from_spec(importlib.util.spec_from_loader(nombre, cargador))
    cargador.exec_module(modulo)
    return modulo


class TestVolcadoPeticiones(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.mcode = _cargar_mcode()

    def setUp(self):
        temporal = tempfile.TemporaryDirectory()
        self.addCleanup(temporal.cleanup)
        self.raiz = Path(temporal.name).resolve()
        self.carpeta = self.raiz / "minimax" / "volcado"
        self.carpeta.parent.mkdir()
        interruptor = self.carpeta.parent / ".volcar-peticiones"
        interruptor.touch()
        self.registro: list[str] = []
        for nombre, valor in (("VOLCADO_DIR", str(self.carpeta)), ("VOLCADO_INTERRUPTOR", str(interruptor)),
                              ("log", self.registro.append)):
            self.addCleanup(entorno.sustituir_en_modulos(self.mcode, nombre, valor).close)

    def _volcar_a_las(self, ident: str) -> None:
        """Vuelca con la hora fija:03.004, para saber el nombre del archivo."""
        with mock.patch.object(self.mcode.time, "strftime", return_value="20261215-010203"), \
                mock.patch.object(self.mcode.time, "time", return_value=1.004):
            self.mcode.volcar_peticion(ident, b'{"model": "x"}')

    def test_el_id_con_separadores_se_sanea_dentro_de_la_carpeta(self):
        # Con la carpeta que el id sin sanear necesitaría, «X-../../../fuera.json» acabaría en `minimax/fuera.json`.
        (self.carpeta / "20261215-010203-004-..").mkdir(parents=True)
        self._volcar_a_las("../../../fuera")
        self.assertFalse((self.raiz / "minimax" / "fuera.json").exists())
        self.assertEqual(self.registro, [])
        archivo = self.carpeta / "20261215-010203-004-_________fuera.json"
        self.assertEqual(archivo.read_bytes(), b'{"model": "x"}')
        self.assertEqual(archivo.stat().st_mode & 0o777, 0o600)
        self._volcar_a_las("ñ x/y")
        self.assertTrue((self.carpeta / "20261215-010203-004-__x_y.json").is_file())

    def test_no_sigue_un_enlace_con_el_nombre_del_volcado(self):
        self.carpeta.mkdir(mode=0o700)
        fuera = self.raiz / "fuera.json"
        fuera.write_bytes(b"intacto")
        (self.carpeta / "20261215-010203-004-m.json").symlink_to(fuera)
        self._volcar_a_las("m")
        self.assertEqual(fuera.read_bytes(), b"intacto")
        self.assertEqual(len(self.registro), 1)
        self.assertIn("[Errno 62]", self.registro[0])

    def test_no_vuelca_en_una_carpeta_que_es_un_enlace(self):
        destino = self.raiz / "otra"
        destino.mkdir()
        self.carpeta.symlink_to(destino)
        self._volcar_a_las("m")
        self.assertEqual(os.listdir(destino), [])
        self.assertEqual(self.registro, [
            f"no pude volcar la petición: [Errno 62] la carpeta del volcado es un enlace: '{self.carpeta}'"])


if __name__ == "__main__":
    unittest.main()
