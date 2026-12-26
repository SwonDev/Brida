"""Pruebas del ayudante compartido de firma (`firmas_auto.firmar`): firmador ausente, rechazo, JSON no
válido, plazo agotado y huella vacía. Cada caso usa un firmador falso en el sandbox de la prueba (nunca el
HOME real ni el llavero)."""
from __future__ import annotations

import os
import shutil
import stat
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

LIB = os.environ.get("GESTOR_LIB") or os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
sys.path.insert(0, LIB)
from gestor_modelos import firmas_auto, firmas_nucleo  # noqa: E402
from gestor_modelos.pruebas import _firma_clave  # noqa: E402


def _escribir_firmador(carpeta: str, contenido: str) -> str:
    """Un firmador falso: escribe `contenido` y sale con código 0 (o 1 si `contenido` empieza por «reject»)."""
    ruta = os.path.join(carpeta, "gestor-operador")
    reject = contenido.startswith("reject")
    cuerpo = contenido[7:] if reject else contenido
    with open(ruta, "w", encoding="utf-8") as f:
        f.write(f'#!/bin/sh\necho {cuerpo!r}\nexit {1 if reject else 0}\n')
    os.chmod(ruta, os.stat(ruta).st_mode | stat.S_IXUSR)
    return ruta


class TestFirmar(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp(prefix="firmas-auto-", dir=os.environ["GESTOR_PRUEBA"] or None)
        self.addCleanup(shutil.rmtree, self.dir, True)
        self.firmador = _escribir_firmador(self.dir, '{"firmante": "operador", "accion": "a", "huella": "h"}')
        patch = mock.patch("gestor_modelos.firmas_auto.RUTA_FIRMANDO_OPERADOR", self.firmador)
        patch.start()
        self.addCleanup(patch.stop)

    def test_firma_valida(self):
        firma = firmas_auto.firmar("a", "h")
        self.assertEqual(firma, {"firmante": "operador", "accion": "a", "huella": "h"})

    def test_firmador_ausente(self):
        with mock.patch("gestor_modelos.firmas_auto.RUTA_FIRMANDO_OPERADOR", os.path.join(self.dir, "no-existe")):
            with self.assertRaises(firmas_auto.ErrorFirmaAuto) as ctx:
                firmas_auto.firmar("a", "h")
        self.assertIn("no está disponible", ctx.exception.args[0])

    def test_firmador_rechaza(self):
        with mock.patch("gestor_modelos.firmas_auto.RUTA_FIRMANDO_OPERADOR", _escribir_firmador(self.dir, "reject")):
            with self.assertRaises(firmas_auto.ErrorFirmaAuto) as ctx:
                firmas_auto.firmar("a", "h")
        self.assertIn("rechazó la firma", ctx.exception.args[0])

    def test_json_no_valido(self):
        with mock.patch("gestor_modelos.firmas_auto.RUTA_FIRMANDO_OPERADOR", _escribir_firmador(self.dir, "hola")):
            with self.assertRaises(firmas_auto.ErrorFirmaAuto) as ctx:
                firmas_auto.firmar("a", "h")
        self.assertIn("no devolvió una firma válida", ctx.exception.args[0])

    def test_json_que_no_es_diccionario(self):
        with mock.patch("gestor_modelos.firmas_auto.RUTA_FIRMANDO_OPERADOR", _escribir_firmador(self.dir, "[]")):
            with self.assertRaises(firmas_auto.ErrorFirmaAuto) as ctx:
                firmas_auto.firmar("a", "h")
        self.assertIn("no devolvió una firma válida", ctx.exception.args[0])

    def test_plazo_agotado(self):
        with mock.patch("gestor_modelos.firmas_auto.subprocess.run",
                        side_effect=subprocess.TimeoutExpired("gestor-operador", 30)):
            with self.assertRaises(firmas_auto.ErrorFirmaAuto) as ctx:
                firmas_auto.firmar("a", "h")
        self.assertIn("no se pudo firmar", ctx.exception.args[0])

    def test_huella_vacia_o_ausente_se_rechaza_sin_llamar_al_firmador(self):
        run = mock.patch("gestor_modelos.firmas_auto.subprocess.run")
        with run as spy:
            with self.assertRaises(firmas_auto.ErrorFirmaAuto) as ctx:
                firmas_auto.firmar("a", "")
            self.assertIn("la huella está vacía", ctx.exception.args[0])
            spy.assert_not_called()


class TestFirmadorOperadorReal(unittest.TestCase):
    """El firmador falso produce la firma de operador con el formato REAL de `gestor-operador`
    y la acepta `firmas.verificar` sin sustituirlo, el 26 (compatibilidad) y el 27 (obligatoria). Una
    firma de otra huella o de otra acción se rechaza. La clave de operador vive en el sandbox."""

    def setUp(self):
        from gestor_modelos import firmas, rutas
        if not rutas.aislado():
            raise AssertionError("prueba sin GESTOR_PRUEBA: no se toca el estado real")
        self.firmas = firmas
        self.dir = tempfile.mkdtemp(prefix="firma-op-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(shutil.rmtree, self.dir, True)
        _firma_clave.limpiar_estado(firmas, rutas)
        self.addCleanup(_firma_clave.limpiar_estado, firmas, rutas)
        # La clave principal de Brida (ledger de nonces y sello) y la de operador, ésta la que firman
        # los caminos automáticos. Distintas: la de operador no puede ser la de Brida.
        self.clave_brida = _firma_clave.Clave(self.dir)
        _firma_clave.registrar(firmas, self.clave_brida)
        carpeta_op = os.path.join(self.dir, "op")
        os.makedirs(carpeta_op, exist_ok=True)
        self.clave_op = _firma_clave.Clave(carpeta_op)
        _firma_clave.registrar_operador(firmas, self.clave_op)
        # Firmador falso con el formato real; lo lanza `firmas_auto.firmar` como subprocess.
        self.firmador = _firma_clave.firmador_operador(self.dir, self.clave_op)
        patch = mock.patch("gestor_modelos.firmas_auto.RUTA_FIRMANDO_OPERADOR", self.firmador)
        patch.start()
        self.addCleanup(patch.stop)

    def _reloj(self, dia):
        import datetime
        return mock.patch.object(firmas_nucleo, "_ahora",
                                 lambda d=dia: datetime.datetime(2026, 12, d, tzinfo=datetime.timezone.utc))

    def _entorno_firmador(self, dia):
        import datetime
        fecha = datetime.datetime(2026, 12, dia, tzinfo=datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
        return mock.patch.dict(os.environ, {"FIRMA_AUTO_FECHA": fecha,
                                            "FIRMA_AUTO_PRIV": self.clave_op.priv,
                                            "FIRMA_AUTO_PREFIJO": self.firmas.PREFIJO_OPERADOR})

    def test_firma_de_operador_valida_en_los_dias(self):
        huella = "b" * 64
        for dia in (26, 27):
            with self.subTest(dia=dia), self._reloj(dia), self._entorno_firmador(dia):
                firma = firmas_auto.firmar("motor.instalar", huella)
                self.assertEqual(firma["firmante"], "operador")
                conf = {"confirmado": True, "huella": huella, "firma": firma}
                self.assertIsNone(self.firmas.verificar(conf, accion="motor.instalar", huella=huella))

    def test_un_motor_sin_politica_se_actualiza_con_la_clave_de_operador(self):
        from gestor_modelos import actualizaciones_elemento as ae, motores_reconciliar as rec
        politica = {"canal": "estable", "fijada": None, "automatico": True, "autorizacion": None, "actualizado": None}
        casos = (("nadie la guardó", {}, True), ("desactivado", {"automatico": False}, False),
                 ("fijado", {"canal": "fijado"}, False), ("autorización no válida", {"autorizacion": {"canal": "x"}}, False))
        for nombre, cambios, esperado in casos:
            with self.subTest(nombre), self._reloj(27), self._entorno_firmador(27), \
                    mock.patch.object(ae, "_politica_de", return_value={**politica, **cambios}):
                self.assertEqual(rec.autorizado_para_instalar("omlx")[0], esperado)

    def test_sin_firmador_el_motor_no_se_actualiza_y_se_dice_por_que(self):
        from gestor_modelos import motores_reconciliar as rec
        with self._reloj(27), mock.patch("gestor_modelos.firmas_auto.RUTA_FIRMANDO_OPERADOR", "/no/existe"):
            permitido, motivo = rec.autorizado_para_instalar("omlx")
        self.assertFalse(permitido)
        self.assertIn("no está disponible", motivo)

    def test_firma_de_otra_huella_o_de_otra_accion_se_rechaza(self):
        huella = "b" * 64
        with self._reloj(27), self._entorno_firmador(27):
            firma = firmas_auto.firmar("motor.instalar", huella)
            conf = {"confirmado": True, "huella": huella, "firma": firma}
            # Otra huella: la firma no corresponde a esa huella (se rechaza antes de consumir el nonce).
            self.assertIsNotNone(self.firmas.verificar(conf, accion="motor.instalar", huella="c" * 64))
            # Otra acción: la firma está atada a «motor.instalar»; «plan.ejecutar» la rechaza.
            self.assertIsNotNone(self.firmas.verificar(conf, accion="plan.ejecutar", huella=huella))


if __name__ == "__main__":
    unittest.main()