"""La parada señalada dentro de un callback weakref debe sacar el gestor con su código
operativo: con sys.exit el SystemExit se descarta ahí y el proceso sobrevive. Corre sobre la raíz del backend bajo prueba
(GESTOR_LIB), con HOME y GESTOR_PRUEBA temporales.
"""
from __future__ import annotations

import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

_AQUI = Path(__file__).resolve().parent
LIB = os.environ.get("GESTOR_LIB") or str(_AQUI.parents[1])
ARNES = _AQUI / "_arnes_cierre.py"


class TestCierreWeakref(unittest.TestCase):
    def _arnes(self, modo, plazo=8):
        raiz = tempfile.TemporaryDirectory(prefix="gestor-cierre-arnes-")
        self.addCleanup(raiz.cleanup)
        proc = subprocess.Popen([sys.executable, "-B", str(ARNES), LIB, modo, raiz.name],
                                stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        try:
            proc.communicate(timeout=plazo)
            return proc.returncode
        except subprocess.TimeoutExpired:
            proc.kill()
            proc.communicate()
            return None

    def test_sigterm_atendida_en_weakref_sale_143(self):
        rc = self._arnes("term")
        self.assertIsNotNone(rc, "el gestor siguió vivo: el SystemExit de la señal se descartó "
                                 "dentro del callback weakref (falta os._exit)")
        self.assertEqual(rc, 143)

    def test_parada_pedida_sale_0(self):
        rc = self._arnes("parar")
        self.assertIsNotNone(rc, "el gestor siguió vivo tras la parada pedida")
        self.assertEqual(rc, 0)

    def test_sigint_atendida_en_weakref_sale_130(self):
        rc = self._arnes("int")
        self.assertIsNotNone(rc, "el gestor siguió vivo tras SIGINT dentro del callback weakref "
                                 "(falta os._exit)")
        self.assertEqual(rc, 130)


if __name__ == "__main__":
    unittest.main()
