"""Lo que la barra y el Asistente piden de un clic sale con 1 si no se hizo, y dice por qué."""
from __future__ import annotations

import contextlib
import importlib.machinery
import importlib.util
import io
import os
import sys
import unittest
from pathlib import Path
from unittest import mock

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)

from gestor_modelos import imagen  # noqa: E402
from gestor_modelos.pruebas import entorno  # noqa: E402

FLUJO = {"id": "flujo", "servicio": "ai.prueba.imagen.flujo", "puerto": 8990, "espera_s": 2}


def _modelos_control():
    cargador = importlib.machinery.SourceFileLoader("modelos_control_barra", str(Path(entorno.binarios(LIB)) / "modelos-control"))
    modulo = importlib.util.module_from_spec(importlib.util.spec_from_loader(cargador.name, cargador))
    cargador.exec_module(modulo)
    return modulo


class CodigoDeSalida(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.mc = _modelos_control()

    def orden(self, *argumentos: str) -> tuple[int, str]:
        """El código y lo que dice, sin pasar por la puerta de Rust ni lanzar ningún programa."""
        dicho = io.StringIO()
        with mock.patch.dict(os.environ, {"BRIDA_DERIVADO": "1"}), mock.patch.object(sys, "argv", ["modelos-control", *argumentos]), \
                mock.patch("subprocess.run"), contextlib.redirect_stdout(dicho):
            codigo = self.mc.main()
        return int(codigo or 0), dicho.getvalue()

    def imagen(self, accion: str, ident: str, *, responde: bool = True) -> tuple[int, str]:
        with mock.patch.object(imagen, "catalogo", return_value={"flujo": FLUJO}), \
                mock.patch.object(imagen, "activo", return_value=responde), mock.patch.object(imagen.time, "sleep"):
            return self.orden("imagen", accion, ident)

    def test_un_modelo_de_imagen_que_no_existe_no_se_enciende_ni_se_apaga(self):
        for accion in ("cargar", "descargar"):
            codigo, dicho = self.imagen(accion, "inexistente")
            with self.subTest(accion=accion):
                self.assertEqual(codigo, 1)
                self.assertIn("inexistente", dicho)

    def test_un_modelo_de_imagen_solo_esta_encendido_si_responde(self):
        self.assertEqual([self.imagen("cargar", "flujo", responde=responde)[0] for responde in (True, False)], [0, 1])
        self.assertEqual(self.imagen("descargar", "flujo")[0], 0)

    def test_cerrar_un_proceso_que_ya_no_es_un_servidor_suelto_no_cuenta_como_hecho(self):
        with mock.patch.object(self.mc, "estado", return_value={"sueltos": [{"pid": 4321}]}), \
                mock.patch.object(self.mc, "cerrar") as cerrar:
            self.assertEqual(self.orden("cerrar", "4322")[0], 1)
            cerrar.assert_not_called()
            self.assertEqual(self.orden("cerrar", "4321")[0], 0)
            cerrar.assert_called_once_with(4321)


if __name__ == "__main__":
    unittest.main()
