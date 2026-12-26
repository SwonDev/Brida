"""`trabajo estado` de una descarga recalculaba el sha256 completo de sus archivos en cada consulta (10 s con un blob de
8,9 GB). Ahora la verificación va a una caché y, en la lectura, solo se calcula para archivos pequeños. Estado aislado
(GESTOR_PRUEBA)."""
from __future__ import annotations

import hashlib
import os
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

INTERNO = os.environ.get("GESTOR_TEST_INTERNO") == "1"
import re
from pathlib import Path

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)


from gestor_modelos import rutas  # noqa: E402
from gestor_modelos.pruebas import entorno  # noqa: E402
class TestEnSubproceso(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_en_subproceso(self):
        r = subprocess.run([sys.executable, "-m", "unittest", "gestor_modelos.pruebas.test_trabajos_sha_cache", "-v"],
                           cwd=LIB, capture_output=True, text=True,
                           env={**os.environ, **entorno.entorno_aislado("gestor-sha-"),
                                "GESTOR_TEST_INTERNO": "1", "PYTHONDONTWRITEBYTECODE": "1"})
        self.assertEqual(r.returncode, 0, r.stdout[-3000:] + r.stderr[-3000:])

        # Cuenta los tests internos del subproceso; 0 ejecutados es fallo.
        m_ran = re.search(r"^Ran (\d+) tests?", r.stderr, re.MULTILINE)
        m_omit = re.search(r"skipped=(\d+)", r.stderr)
        ran = int(m_ran.group(1)) if m_ran else 0
        omitidos = int(m_omit.group(1)) if m_omit else 0
        self.assertGreater(ran - omitidos, 0, f"el subproceso no ejecutó ningún test: {r.stderr[-2000:]}")
        print(f"INTERNO: Ran {ran} tests (omitidos={omitidos})")


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestShaCache(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import rutas, trabajos
        if not rutas.aislado():
            raise AssertionError("prueba sin GESTOR_PRUEBA")
        self.t = trabajos
        self.dir = tempfile.mkdtemp(dir=os.environ["GESTOR_PRUEBA"])

    def archivo(self, nombre, datos):
        ruta = os.path.join(self.dir, nombre)
        with open(ruta, "wb") as f:
            f.write(datos)
        return ruta, hashlib.sha256(datos).hexdigest()

    def test_pequeno_se_calcula_una_vez_y_grande_solo_de_la_cache(self):
        from gestor_modelos import hf
        ruta, sha = self.archivo("pequeno.bin", b"x" * 1000)
        llamadas = []
        real = hf.sha256_archivo
        with mock.patch.object(hf, "sha256_archivo", lambda r: llamadas.append(r) or real(r)):
            self.assertTrue(self.t._verificado_archivo({}, ruta, 1000, sha))
            self.assertTrue(self.t._verificado_archivo({}, ruta, 1000, sha))     # de la caché
            self.assertEqual(len(llamadas), 1)
            grande, sha_g = self.archivo("grande.bin", b"y" * 4096)
            with mock.patch.object(self.t, "MAX_SHA_EN_LECTURA", 1024):
                self.assertFalse(self.t._verificado_archivo({}, grande, 4096, sha_g))   # no se calcula al leer
            self.assertEqual(len(llamadas), 1)
        with open(ruta, "ab") as f:                                                  # cambia: la clave cambia
            f.write(b"z")
        self.assertFalse(self.t._verificado_archivo({}, ruta, 1000, sha))


if __name__ == "__main__":
    unittest.main()
