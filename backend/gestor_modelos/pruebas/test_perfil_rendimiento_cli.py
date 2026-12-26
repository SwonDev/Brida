"""El CLI real `modelos-control perfil-rendimiento` (del borrador, en la superposición).

Se ejecuta como lo hace la app: proceso aparte, JSON por stdin, sobre común con version_contrato y error: null.
Estado aislado con GESTOR_PRUEBA; nada toca el estado real."""
from __future__ import annotations

import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

from gestor_modelos.pruebas import entorno

PAQUETE = Path(__file__).resolve().parents[1]
CLI = Path(entorno.binarios(str(PAQUETE.parent))) / "modelos-control"


def _correr(argv, aislado, entrada=None):
    """Ejecuta la CLI como la app. `aislado` (dentro de NVME_PRUEBAS, lo exige rutas.py) lo crea cada prueba."""
    env = entorno.entorno_aislado(sandbox=aislado, GESTOR_LIB=str(PAQUETE.parent), PYTHONDONTWRITEBYTECODE="1")
    datos = json.dumps(entrada) if entrada is not None else None
    r = subprocess.run([sys.executable, str(CLI), *argv], input=datos, capture_output=True, text=True,
                       env=env, timeout=120)
    return r, json.loads(r.stdout)


class TestCliPerfilRendimiento(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import rutas
        self.aislado = tempfile.mkdtemp(prefix="perfil-cli-", dir=rutas.NVME_PRUEBAS)

    def tearDown(self):
        shutil.rmtree(self.aislado, ignore_errors=True)

    def test_lectura_responde_con_sobre_comun_y_error_null(self):
        r, sal = _correr(["perfil-rendimiento", "--json"], self.aislado)
        self.assertEqual(r.returncode, 0, r.stderr[-800:])
        self.assertEqual(sal["version_contrato"], 1)
        self.assertIsNone(sal["error"])
        self.assertEqual(sal["estado"], "ok")

    def test_aplicar_y_revertir_con_version_contrato_en_stdin(self):
        r, sal = _correr(["perfil-rendimiento", "--json-stdin"], self.aislado,
                         {"version_contrato": 1, "accion": "aplicar", "perfil": "economico"})
        self.assertEqual(r.returncode, 0, r.stderr[-800:])
        self.assertEqual((sal["activo"], sal["error"]), ("economico", None))
        r, sal = _correr(["perfil-rendimiento", "--json-stdin"], self.aislado,
                         {"version_contrato": 1, "accion": "revertir"})
        self.assertEqual(r.returncode, 0, r.stderr[-800:])
        self.assertEqual((sal["activo"], sal["error"]), ("equilibrado", None))

    def test_sin_version_contrato_se_rechaza_con_error_accionable(self):
        r, sal = _correr(["perfil-rendimiento", "--json-stdin"], self.aislado, {"accion": "revertir"})
        self.assertNotEqual(r.returncode, 0)
        self.assertEqual(sal["estado"], "error")
        self.assertEqual(sal["error"]["codigo"], "entrada")

    def test_el_segundo_revertir_se_rechaza_y_no_borra_el_perfil_activo(self):
        """Por la vía real del CLI: A, B, revertir → A; el segundo revertir avisa y A sigue activo."""
        _correr(["perfil-rendimiento", "--json-stdin"], self.aislado,
                {"version_contrato": 1, "accion": "aplicar", "perfil": "economico"})
        _correr(["perfil-rendimiento", "--json-stdin"], self.aislado,
                {"version_contrato": 1, "accion": "aplicar", "perfil": "maximo"})
        r, sal = _correr(["perfil-rendimiento", "--json-stdin"], self.aislado,
                         {"version_contrato": 1, "accion": "revertir"})
        self.assertEqual((r.returncode, sal["activo"], sal["previo_disponible"]), (0, "economico", False))
        r, sal = _correr(["perfil-rendimiento", "--json-stdin"], self.aislado,
                         {"version_contrato": 1, "accion": "revertir"})
        self.assertNotEqual(r.returncode, 0)
        self.assertEqual((sal["estado"], sal["error"]["codigo"]), ("error", "entrada"))
        self.assertIn("deshacer", sal["error"]["mensaje"])
        _, sal = _correr(["perfil-rendimiento", "--json"], self.aislado)
        self.assertEqual(sal["activo"], "economico")           # el perfil elegido no se pierde
        self.assertIsNone(sal["error"])


if __name__ == "__main__":
    unittest.main()
