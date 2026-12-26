"""Una versión que ya falló y conserva la instalada: ni se repite en cada pasada ni cuenta como un fallo nuevo."""
from __future__ import annotations

import os
import time
import unittest
from unittest import mock

from gestor_modelos import actualizaciones_elemento as ae
from gestor_modelos import autoaprovision, generar, idioma, mantenedores, motores, motores_prueba, motores_vetos, rutas, util
from gestor_modelos.motores_registro import AvisosSinArreglo
from gestor_modelos.pruebas import _parches_motores as parches_motores

ELEMENTO = "motor:mtplx"
AVISOS = AvisosSinArreglo("MTPLX 3.1.0: no hay versión corregida compatible")


class VersionQueFalla(unittest.TestCase):
    instalada, ofrecida = "2.13.3", "3.1.0"

    def setUp(self):
        if not rutas.aislado():
            raise AssertionError("prueba sin GESTOR_PRUEBA")
        for ruta in (motores_prueba.ESTADO, ae._ruta_registro(), ae._ruta_progreso()):
            self.addCleanup(lambda r=ruta: os.path.exists(r) and os.unlink(r))
        self.instalar = mock.Mock(side_effect=AVISOS)
        for objeto, nombre, valor in (
                (motores, "version_instalada", lambda _: self.instalada), (generar, "motor_ocupado", lambda _: False),
                (mantenedores, "cabe", lambda *_: (True, "")), (ae, "_snapshot_de", lambda *_: {}),
                (idioma, "de_la_orden", lambda: "es"), (idioma, "resolver", lambda *_: "es")):
            p = parches_motores.parchear(objeto, nombre, valor)
            p.start()
            self.addCleanup(p.stop)

    def registro(self):
        return {**ae._leer(), "comprobado": {ELEMENTO: {
            "ts": time.time(), "instalada": self.instalada, "estado": "actualizacion", "disponible": self.ofrecida,
            "info": {"version": self.ofrecida, "tam": 1}}}}

    def fila(self):
        return ae._elemento_motor("mtplx", motores.registro()["mtplx"], self.registro(), time.time())

    def pasada(self):
        return ae._aplicar_auto(self.fila(), self.registro(), {
            "motores": motores, "instalar_motor": self.instalar, "probar_motor": lambda _: None}, time.time())

    def test_se_intenta_una_vez_y_espera_a_otra_version(self):
        self.assertEqual(self.fila()["estado"], "actualizacion")
        self.assertEqual(self.pasada()["estado"], "fallido")
        self.assertEqual([self.pasada()["estado"] for _ in range(3)], ["repetido"] * 3)
        self.assertEqual(self.instalar.call_count, 1)
        self.ofrecida = "3.1.1"
        self.assertEqual(self.fila()["estado"], "actualizacion")
        self.pasada()
        self.assertEqual(self.instalar.call_count, 2)

    def test_otra_brida_la_vuelve_a_intentar(self):
        self.pasada()
        with mock.patch.object(motores_vetos, "huella_backend", return_value="otra"):
            self.assertEqual(self.fila()["estado"], "actualizacion")

    def test_la_fila_del_motor_dice_por_que_y_deja_pedirla(self):
        self.pasada()
        fila = self.fila()
        self.assertEqual(fila["estado"], "revertido")
        self.assertIn("avisos de seguridad", fila["detalle"])
        self.assertIn("Sigue funcionando la 2.13.3", fila["detalle"])
        self.assertTrue(next(a for a in fila["acciones"] if a["id"] == "actualizar")["habilitada"])

    def test_sin_conexion_no_dice_nada_de_la_version(self):
        import urllib.error
        error = motores.SinMotor("no se pudo descargar")
        error.__cause__ = urllib.error.URLError("sin red")
        self.instalar.side_effect = error
        self.assertEqual([self.pasada()["estado"] for _ in range(2)], ["fallido"] * 2)
        self.assertEqual(self.fila()["estado"], "actualizacion")

    def test_lo_que_nadie_esperaba_tambien_se_apunta_y_deja_de_repetirse(self):
        self.instalar.side_effect = KeyError("x")
        self.assertEqual([self.pasada()["estado"] for _ in range(3)], ["fallido", "repetido", "repetido"])
        self.assertEqual(self.instalar.call_count, 1, "espera unas horas antes de volver a probar")
        self.assertEqual(self.fila()["estado"], "actualizacion", "aún no ha fallado las veces que se intenta")

    def test_una_ficha_de_antes_o_a_medias_no_estorba(self):
        for fallo in (None, {}, "x", {"version": "3.1.0", "en": 1797947536}, {"version": "3.1.0", "en": None, "veces": None}):
            util.guardar_json(motores_prueba.ESTADO, {"mtplx": {"fallo": fallo}, "omlx": None})
            self.assertEqual(self.fila()["estado"], "actualizacion", fallo)


class CabeceraDelEstudio(unittest.TestCase):
    """Solo cuenta lo que impide crear: un motor de imagen, vídeo, voz, música o 3D que sigue sin instalar."""

    def resumen(self, elemento, instalada, lista="fallidos"):
        with parches_motores.parchear(motores, "version_instalada", lambda _: instalada):
            return autoaprovision._adaptar({"estado": "ok", lista: [{"elemento": elemento}]})["resumen"]

    def test_que_afecta_a_crear(self):
        self.assertEqual(self.resumen("motor:mtplx", None)["sin_motor_de_crear"], 0)
        self.assertEqual(self.resumen("motor:comfyui", "v0.50.0")["sin_motor_de_crear"], 0)
        self.assertEqual(self.resumen("motor:comfyui", None)["sin_motor_de_crear"], 1)
        self.assertEqual(self.resumen("runtime:bin/comfyui", None, "repetidos")["sin_motor_de_crear"], 1)
        self.assertEqual(self.resumen("motor", None)["sin_motor_de_crear"], 0)


if __name__ == "__main__":
    unittest.main()
