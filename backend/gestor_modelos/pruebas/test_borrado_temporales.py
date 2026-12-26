"""Pruebas focales del borrado robusto de temporales.

Cubren el borrado de uchg/solo-lectura sin seguir enlaces, y el caso — un hijo que recrea el árbol
mientras se borra: o no se informa de éxito, o al terminar el hijo la ruta queda ausente. Todo
ocurre en sandboxes del espacio de pruebas; nada de datos reales.
"""

from __future__ import annotations

import os
import stat
import subprocess
import sys
import time
import unittest
from pathlib import Path
from unittest import mock

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos import borrado_temporales, rutas  # noqa: E402

# Hijo que recrea <base>/d/f cada 2 ms hasta que lo terminan: simula un proceso que sigue escribiendo
# mientras el padre borra. Avisa por stdout cuando ya recreó el árbol una vez, para que el padre
# espere al hecho y no a un plazo.
_RECREADOR = """
import os, sys, time
base = sys.argv[1]
d = os.path.join(base, "d")
os.makedirs(d, exist_ok=True)
with open(os.path.join(d, "f"), "w", encoding="utf-8"):
    pass
sys.stdout.write("listo\\n")
sys.stdout.flush()
while True:
    os.makedirs(d, exist_ok=True)
    with open(os.path.join(d, "f"), "w", encoding="utf-8"):
        pass
    time.sleep(0.002)
"""


class TestBorradoTemporales(unittest.TestCase):
    def test_borra_uchg_y_solo_lectura_sin_seguir_enlaces(self):
        sandbox = borrado_temporales.sandbox_fresca(self, "borrado-uchg-", rutas.NVME_PRUEBAS)
        destino = os.path.join(sandbox, "destino-externo")
        os.makedirs(destino)
        with open(os.path.join(destino, "peso"), "w", encoding="utf-8") as f:
            f.write("x")
        arbol = os.path.join(sandbox, "arbol")
        sub = os.path.join(arbol, "sub")
        os.makedirs(sub)
        archivo = os.path.join(sub, "archivo")
        with open(archivo, "w", encoding="utf-8") as f:
            f.write("x")
        os.symlink(destino, os.path.join(arbol, "enlace"))
        # El chmod va antes del chflags: sobre una entrada inmutable, chmod falla con EPERM.
        os.chmod(sub, 0o555)
        os.chflags(sub, stat.UF_IMMUTABLE)
        os.chflags(archivo, stat.UF_IMMUTABLE)
        os.chflags(arbol, stat.UF_IMMUTABLE)
        borrado_temporales.borrar_arbol(arbol)
        self.assertFalse(os.path.lexists(arbol))
        self.assertTrue(os.path.lexists(destino))  # el enlace no se siguió: el destino vive

    def test_hijo_que_recrea_el_arbol(self):
        """Con hijo real: o no se informa de éxito, o al terminar el hijo la ruta queda ausente."""
        sandbox = borrado_temporales.sandbox_fresca(self, "borrado-hijo-", rutas.NVME_PRUEBAS)
        base = os.path.join(sandbox, "arbol")
        os.makedirs(os.path.join(base, "semilla"))
        with open(os.path.join(base, "semilla", "x"), "w", encoding="utf-8") as f:
            f.write("x")
        casa = os.path.join(sandbox, "home")
        os.makedirs(casa)
        hijo = subprocess.Popen(
            [sys.executable, "-c", _RECREADOR, base],
            cwd=LIB, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
            env={**os.environ, "HOME": casa, "PYTHONDONTWRITEBYTECODE": "1"},
        )
        # El addCleanup de sandbox_fresca se registra primero; en LIFO el hijo se termina antes
        # de borrar el sandbox.
        self.addCleanup(self._callar_hijo, hijo)
        # Espera al aviso del hijo por stdout: despierta cuando ya recreó el árbol (o al cerrarse).
        aviso = hijo.stdout.readline()
        if aviso != "listo\n":
            self.fail(f"el hijo no empezó a recrear el árbol: {hijo.stderr.read()[-500:]}")
        informado_exito = True
        try:
            borrado_temporales.borrar_arbol(base)
        except RuntimeError:
            informado_exito = False  # desenlace (a): no se informa de éxito
        self._callar_hijo(hijo)
        if informado_exito:
            # Desenlace (b): el hijo está terminado; la ruta debe quedar ausente.
            borrado_temporales.borrar_arbol(base)
            self.assertFalse(os.path.lexists(base))

    def test_recreacion_sincrona_no_informa_exito(self):
        """Determinista: una recreación dentro de cada intento obliga a informar de fallo.

        Es la prueba que lo delata: sin la comprobación final de `lexists`, borrar_arbol devuelve
        sin lanzar y esta prueba falla (con un hijo real la carrera es escurridiza).
        """
        sandbox = borrado_temporales.sandbox_fresca(self, "borrado-sincrona-", rutas.NVME_PRUEBAS)
        base = os.path.join(sandbox, "arbol")
        os.makedirs(base)
        real = borrado_temporales._borrar

        def _borrar_y_recrea(ruta):
            real(ruta)
            os.makedirs(ruta, exist_ok=True)  # la «recreación» del hijo, síncrona y sin carrera
            with open(os.path.join(ruta, "f"), "w", encoding="utf-8") as f:
                f.write("x")

        with mock.patch.object(borrado_temporales, "_borrar", _borrar_y_recrea):
            with self.assertRaises(RuntimeError):
                borrado_temporales.borrar_arbol(base)
        self.assertTrue(os.path.lexists(base))  # el residuo queda y se informa; lo retira el sandbox

    def test_borrar_carpeta_vacia_solo_dentro_de_la_base(self):
        sandbox = borrado_temporales.sandbox_fresca(self, "borrado-vacia-", rutas.NVME_PRUEBAS)
        base = os.path.join(sandbox, "base")
        vacia = os.path.join(base, "vacia")
        vecina = os.path.join(base, "vecina")
        externa = os.path.join(sandbox, "externa")
        os.makedirs(vacia)
        os.makedirs(vecina)
        os.makedirs(externa)
        with open(os.path.join(vecina, "archivo"), "w", encoding="utf-8") as f:
            f.write("x")

        self.assertTrue(borrado_temporales.borrar_carpeta_vacia(vacia, base))
        self.assertFalse(os.path.exists(vacia))
        self.assertFalse(borrado_temporales.borrar_carpeta_vacia(vecina, base))
        self.assertTrue(os.path.isdir(vecina))
        self.assertFalse(borrado_temporales.borrar_carpeta_vacia(externa, base))
        self.assertTrue(os.path.isdir(externa))
        self.assertFalse(borrado_temporales.borrar_carpeta_vacia(base, base))
        self.assertTrue(os.path.isdir(base))

    def test_borrar_carpeta_vacia_conserva_la_base_vacia(self):
        sandbox = borrado_temporales.sandbox_fresca(self, "borrado-base-vacia-", rutas.NVME_PRUEBAS)
        base_vacia = os.path.join(sandbox, "base-vacia")
        os.makedirs(base_vacia)

        self.assertFalse(borrado_temporales.borrar_carpeta_vacia(base_vacia, base_vacia))
        self.assertTrue(os.path.isdir(base_vacia))

    def test_borrar_carpeta_vacia_conserva_contenido_y_enlaces(self):
        sandbox = borrado_temporales.sandbox_fresca(self, "borrado-vacia-enlaces-", rutas.NVME_PRUEBAS)
        base = os.path.join(sandbox, "base")
        llena = os.path.join(base, "llena")
        externa = os.path.join(sandbox, "externa")
        os.makedirs(llena)
        os.makedirs(externa)
        with open(os.path.join(llena, "archivo"), "w", encoding="utf-8") as f:
            f.write("x")
        with open(os.path.join(externa, "archivo"), "w", encoding="utf-8") as f:
            f.write("x")
        enlace = os.path.join(base, "enlace")
        os.symlink(externa, enlace)
        vacia_real = os.path.join(base, "vacia-real")
        os.makedirs(vacia_real)
        enlace_interno = os.path.join(base, "enlace-interno")
        os.symlink(vacia_real, enlace_interno)

        self.assertFalse(borrado_temporales.borrar_carpeta_vacia(llena, base))
        self.assertTrue(os.path.isfile(os.path.join(llena, "archivo")))
        self.assertFalse(borrado_temporales.borrar_carpeta_vacia(enlace, base))
        self.assertTrue(os.path.islink(enlace))
        self.assertTrue(os.path.isfile(os.path.join(externa, "archivo")))
        self.assertFalse(borrado_temporales.borrar_carpeta_vacia(enlace_interno, base))
        self.assertTrue(os.path.islink(enlace_interno))
        self.assertTrue(os.path.isdir(vacia_real))

    @staticmethod
    def _callar_hijo(hijo):
        try:
            if hijo.poll() is None:
                hijo.terminate()
            try:
                hijo.wait(timeout=10)
            except subprocess.TimeoutExpired:
                hijo.kill()
                hijo.wait(timeout=10)
        finally:
            for flujo in (hijo.stdin, hijo.stdout, hijo.stderr):
                if flujo is not None:
                    flujo.close()
