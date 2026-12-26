"""Todo modelo que Inicio e Inventario enseñan como instalado está en el disco.

Se finge que todos los motores están instalados sobre un disco sin ningún peso: tener el programa que usa un modelo no es
tener el modelo."""
from __future__ import annotations

import os
import sys
import unittest
from pathlib import Path

sys.path.insert(0, os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2]))
from gestor_modelos import estado_sistema, motores, rutas  # noqa: E402
from gestor_modelos.pruebas import _parches_motores as parches_motores  # noqa: E402


class InstaladoExisteTests(unittest.TestCase):
    def test_un_motor_instalado_no_trae_su_modelo(self):
        self.assertFalse(os.path.isdir(rutas.HF_HUB) and os.listdir(rutas.HF_HUB), "la prueba parte de un disco sin pesos")
        with parches_motores.parchear(motores, "instalado", lambda _ident: True):
            filas = estado_sistema.modelos_servicio(pedir=lambda _url: {}, catalogo=lambda: {}, recursos=[], plantillas={})
        self.assertEqual({f["id"]: f["motor"] for f in filas if f["instalado"]}, {})


if __name__ == "__main__":
    unittest.main()
