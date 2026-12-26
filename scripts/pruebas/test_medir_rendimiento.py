# portabilidad: fixture sintético — modelos, puertos y medidas inventados
"""El guion de medida compara bien lo medido con lo calculado, sin cargar ningún modelo."""
import importlib.util
import unittest
from pathlib import Path
from unittest import mock

_ruta = Path(__file__).resolve().parents[1] / "medir-rendimiento.py"
_spec = importlib.util.spec_from_file_location("medir_rendimiento", _ruta)
guion = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(guion)


class Convivencia(unittest.TestCase):
    def _medir(self, memoria, respuestas, *, cabe=True, esperas=(), cargados=("a", "b")):
        calculo = {"presupuesto_gib": 100, "suma_gib": 84, "cabe": cabe, "esperas": [{"id": i} for i in esperas],
                   "modelos": [m for m in ({"id": "a", "gib": 64}, {"id": "b", "gib": 20}) if m["id"] in cargados]}
        with mock.patch.object(guion.procesos, "wired_gib", side_effect=memoria), \
                mock.patch.object(guion.medidas, "peticion", side_effect=respuestas), \
                mock.patch.object(guion.perfil_rendimiento, "informe", lambda: {"convivencia": calculo}):
            return guion.convivencia([("a", 1), ("b", 2)], 4.0)

    def test_lo_medido_se_compara_con_lo_calculado(self):
        datos, correcto = self._medir([10, 73, 92], [{"tok_s": 40}, {"tok_s": 30}])
        self.assertTrue(correcto)
        self.assertEqual([m["memoria_medida_gib"] for m in datos["modelos"]], [63, 19])
        self.assertFalse(self._medir([10, 80, 110], [{"tok_s": 40}, {"tok_s": 30}])[1])
        self.assertFalse(self._medir([10, 73, 92], [{"tok_s": 40}, {"tok_s": 30}], cabe=False)[1])

    def test_no_responder_solo_vale_si_espera_sitio(self):
        self.assertTrue(self._medir([10, 73, 73], [{"tok_s": 40}, OSError()], esperas=["b"], cargados=["a"])[1])
        self.assertFalse(self._medir([10, 73, 73], [{"tok_s": 40}, OSError()])[1])

    def test_si_el_segundo_echo_al_primero_no_convivieron(self):
        datos, correcto = self._medir([10, 73, 30], [{"tok_s": 40}, {"tok_s": 30}], cargados=["b"])
        self.assertFalse(correcto)
        self.assertEqual(datos["descargados"], ["a"])

    def test_sin_lectura_de_memoria_no_da_resultado(self):
        with self.assertRaises(SystemExit):
            self._medir([None], [])


class Motores(unittest.TestCase):
    def test_si_alguien_usa_los_modelos_lo_dice_y_no_da_cifras(self):
        with mock.patch.object(guion.medidas, "medir", side_effect=guion.medidas.Aplazada("hay modelos respondiendo")):
            datos, correcto = guion.motores("a", ["mtplx"])
        self.assertFalse(correcto)
        self.assertEqual((datos["tok_s"], datos["aplazada"]), ({}, "hay modelos respondiendo"))


if __name__ == "__main__":
    unittest.main()
