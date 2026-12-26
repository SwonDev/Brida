"""Turno de pruebas de motores_prueba (crítico de la revisión): dos pruebas simultáneas podían pasar la guardia a
la vez. Con el turno, la segunda se aplaza sin esperar; y también si hay una carga real en marcha."""
from __future__ import annotations

import fcntl
import os
import shutil
import tempfile
import unittest
from unittest import mock

from gestor_modelos import motores_prueba as mp, rutas  # noqa: E402


class TestTurno(unittest.TestCase):
    def setUp(self):
        d = tempfile.mkdtemp(prefix="gestor-turno-", dir=rutas.NVME_PRUEBAS)
        self.addCleanup(shutil.rmtree, d, ignore_errors=True)
        for nombre, ruta in (("TURNO", f"{d}/prueba.lock"), ("CERROJO_CARGA", f"{d}/carga.lock")):
            p = mock.patch.object(mp, nombre, ruta)
            p.start()
            self.addCleanup(p.stop)

    def _ocupar(self, ruta):
        fd = os.open(ruta, os.O_RDWR | os.O_CREAT, 0o600)
        fcntl.flock(fd, fcntl.LOCK_EX)
        self.addCleanup(os.close, fd)

    def test_libre_ejecuta(self):
        self.assertEqual(mp._con_turno(3)(lambda: ("ok", "hecho", 1.0))(), ("ok", "hecho", 1.0))

    def test_otra_prueba_en_curso_aplaza(self):
        self._ocupar(mp.TURNO)
        r = mp._con_turno(3)(lambda: ("ok", "", 1.0))()
        self.assertEqual(r[0], "aplazada")
        self.assertIn("otra prueba", r[1])
        self.assertEqual(len(r), 3)
        self.assertEqual(len(mp._con_turno(2)(lambda: ("ok", ""))()), 2)

    def test_carga_real_en_marcha_aplaza(self):
        self._ocupar(mp.CERROJO_CARGA)
        r = mp._con_turno(3)(lambda: ("ok", "", 1.0))()
        self.assertEqual(r[:1], ("aplazada",))
        self.assertIn("cargando", r[1])

    def test_las_funciones_publicas_llevan_turno(self):
        for f in (mp.probar, mp.probar_spec, mp.probar_imagen_spec):
            self.assertTrue(hasattr(f, "__wrapped__"), f.__name__)


if __name__ == "__main__":
    unittest.main()
