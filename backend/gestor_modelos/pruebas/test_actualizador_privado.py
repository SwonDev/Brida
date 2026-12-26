"""Pruebas del módulo privado del ciclo verificable: copia verificada del mantenedor, barrido de
residuos y candado por motor. Se prueban directamente, sin el ciclo completo de `aplicar`.

Corren en el subproceso aislado de la suite (`GESTOR_PRUEBA`). Nunca tocan el estado real del
usuario ni el volumen de datos."""
from __future__ import annotations

import os
import shutil
import tempfile
import time
import unittest

from gestor_modelos import actualizador_privado as ap
from gestor_modelos import rutas


def setUpModule():
    if not rutas.aislado():
        raise RuntimeError("prueba sin aislamiento: lanzar con GESTOR_PRUEBA (ver suite_pruebas.py)")
    os.makedirs(rutas.NVME_PRUEBAS, exist_ok=True)


class TestActualizadorPrivado(unittest.TestCase):
    def setUp(self):
        self.base = tempfile.mkdtemp(dir=os.environ["GESTOR_PRUEBA"], prefix="actualizador-privado-")
        self.raiz = os.path.join(self.base, "raiz")
        os.makedirs(self.raiz)

    def tearDown(self):
        shutil.rmtree(self.base, ignore_errors=True)

    def test_copia_privada_copia_el_mantenedor_a_una_carpeta_0700(self):
        """La copia verificada vive en una carpeta privada (0700) de la tarea y conserva el contenido."""
        origen = os.path.join(self.base, "mantenedor")
        with open(origen, "w", encoding="utf-8") as f:
            f.write("#!/bin/sh\nexit 0\n")
        copia = ap._copia_privada(origen, self.raiz, "mantenedor")
        self.assertTrue(os.path.isfile(copia))
        self.assertTrue(copia.startswith(self.raiz + os.sep + ap.SUFIGO_PRIVADO))
        privada = os.path.dirname(copia)
        self.assertEqual(os.stat(privada).st_mode & 0o777, 0o700)   # solo el propietario
        with open(copia, encoding="utf-8") as f:
            self.assertEqual(f.read(), "#!/bin/sh\nexit 0\n")

    def test_barrar_privados_retira_la_carpeta_privada_vieja_y_conserva_la_reciente(self):
        viejo = os.path.join(self.raiz, ap.SUFIGO_PRIVADO + "tarea-muerta")
        reciente = os.path.join(self.raiz, ap.SUFIGO_PRIVADO + "tarea-reciente")
        for ruta in (viejo, reciente):
            os.makedirs(ruta)
        mtime_viejo = time.time() - ap.VIEJO_PRIVADO - 10
        os.utime(viejo, (mtime_viejo, mtime_viejo))
        ap._barrar_privados(self.raiz)
        self.assertFalse(os.path.exists(viejo))      # el residuo viejo (>1 h) se retira
        self.assertTrue(os.path.exists(reciente))    # el reciente sobrevive

    def test_barrar_privados_retira_temporales_de_enlace_viejos(self):
        temporal = os.path.join(self.raiz, ".actual.123.tmp")
        with open(temporal, "w", encoding="utf-8") as f:
            f.write("")
        mtime_viejo = time.time() - ap.VIEJO_PRIVADO - 10
        os.utime(temporal, (mtime_viejo, mtime_viejo))
        ap._barrar_privados(self.raiz)
        self.assertFalse(os.path.exists(temporal))

    def test_candado_es_exclusivo_y_se_suelta(self):
        fd1 = ap._candado(self.raiz)
        self.assertIsNotNone(fd1)
        fd2 = ap._candado(self.raiz)
        self.assertIsNone(fd2)                       # otro ciclo ya no lo toma: está en uso
        ap._soltar(fd1)
        fd3 = ap._candado(self.raiz)
        self.assertIsNotNone(fd3)                    # tras soltar, se vuelve a tomar
        ap._soltar(fd3)

    def test_candado_sin_raiz_devuelve_none(self):
        self.assertIsNone(ap._candado(None))
        self.assertIsNone(ap._candado("/no/existe/raiz"))


if __name__ == "__main__":
    unittest.main()
