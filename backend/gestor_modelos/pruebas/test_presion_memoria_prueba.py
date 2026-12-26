"""`BRIDA_PRESION_PRUEBA` fija la presión de memoria solo en una prueba aislada."""
from __future__ import annotations

import os
import unittest
from unittest import mock

from gestor_modelos import adaptador_mistral_embed as ad
from gestor_modelos import procesos, rutas


class PresionDePruebaTests(unittest.TestCase):
    """Los dos lectores de Python: fuera de `rutas.PRUEBA` la variable cruda se ignora."""

    def test_procesos_lee_brida_presion_prueba_en_prueba_aislada(self):
        for valor in ("1", "2", "4"):
            with mock.patch.dict(os.environ, {"BRIDA_PRESION_PRUEBA": valor}), \
                    mock.patch.object(rutas, "PRUEBA", "/carpeta/aislada"), \
                    mock.patch.object(procesos, "sysctl_u64", side_effect=AssertionError("no debe medir el kernel")):
                self.assertEqual(procesos.presion_memoria(), int(valor))

    def test_procesos_ignora_brida_presion_prueba_fuera_de_prueba_aislada(self):
        with mock.patch.dict(os.environ, {"BRIDA_PRESION_PRUEBA": "4"}), \
                mock.patch.object(rutas, "PRUEBA", ""), \
                mock.patch.object(procesos, "sysctl_u64", return_value=1) as medir:
            self.assertEqual(procesos.presion_memoria(), 1)
            medir.assert_called_once_with("kern.memorystatus_vm_pressure_level")

    def test_procesos_ignora_un_valor_que_no_es_1_2_ni_4(self):
        with mock.patch.dict(os.environ, {"BRIDA_PRESION_PRUEBA": "3"}), \
                mock.patch.object(rutas, "PRUEBA", "/carpeta/aislada"), \
                mock.patch.object(procesos, "sysctl_u64", return_value=2) as medir:
            self.assertEqual(procesos.presion_memoria(), 2)
            medir.assert_called_once()

    def test_adaptador_lee_brida_presion_prueba_en_prueba_aislada(self):
        dentro = mock.Mock(PRUEBA=True)
        with mock.patch.dict(os.environ, {"GESTOR_PRESION_MEMORIA": "", "BRIDA_PRESION_PRUEBA": "2"}), \
                mock.patch.object(ad, "_importar_rutas", return_value=dentro), \
                mock.patch.object(ad.subprocess, "check_output", side_effect=AssertionError("no debe medir el kernel")):
            self.assertEqual(ad.presion_memoria_nivel(), 2)

    def test_adaptador_conserva_la_prioridad_de_gestor_presion_memoria(self):
        dentro = mock.Mock(PRUEBA=True)
        with mock.patch.dict(os.environ, {"GESTOR_PRESION_MEMORIA": "1", "BRIDA_PRESION_PRUEBA": "4"}), \
                mock.patch.object(ad, "_importar_rutas", return_value=dentro):
            self.assertEqual(ad.presion_memoria_nivel(), 1)

    def test_adaptador_ignora_brida_presion_prueba_fuera_de_prueba_aislada(self):
        fuera = mock.Mock(PRUEBA=False)
        with mock.patch.dict(os.environ, {"GESTOR_PRESION_MEMORIA": "", "BRIDA_PRESION_PRUEBA": "4"}), \
                mock.patch.object(ad, "_importar_rutas", return_value=fuera), \
                mock.patch.object(ad.subprocess, "check_output", return_value="1\n") as medir:
            self.assertEqual(ad.presion_memoria_nivel(), 1)
            medir.assert_called_once()

    def test_adaptador_ignora_un_valor_que_no_es_1_2_ni_4(self):
        dentro = mock.Mock(PRUEBA=True)
        with mock.patch.dict(os.environ, {"GESTOR_PRESION_MEMORIA": "", "BRIDA_PRESION_PRUEBA": "3"}), \
                mock.patch.object(ad, "_importar_rutas", return_value=dentro), \
                mock.patch.object(ad.subprocess, "check_output", return_value="2\n"):
            self.assertEqual(ad.presion_memoria_nivel(), 2)


if __name__ == "__main__":
    unittest.main()
