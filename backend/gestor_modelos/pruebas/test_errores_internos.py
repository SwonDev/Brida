"""Lo que falla por dentro deja rastro: el tipo, el archivo y la línea, sin rutas personales ni contenido."""
from __future__ import annotations

import os
import unittest
from unittest import mock

from gestor_modelos import app_api_frontera, errores_internos, rutas, util

SECRETO = "/Users/persona/Documentos/diario privado.txt"


class ErroresInternos(unittest.TestCase):
    def setUp(self):
        if not rutas.aislado():
            raise AssertionError("prueba sin GESTOR_PRUEBA")
        self.ruta = rutas.estado(errores_internos.NOMBRE)
        self.addCleanup(lambda: os.path.exists(self.ruta) and os.unlink(self.ruta))

    def filas(self):
        return util.leer_json(self.ruta, {}).get("errores")

    def fallar(self, error, argv=("estado-app", "--json")):
        with mock.patch.object(app_api_frontera, "estado_app", side_effect=error):
            return app_api_frontera.despachar(list(argv))

    def test_la_app_recibe_lo_de_siempre_y_el_registro_dice_donde(self):
        salida = self.fallar(KeyError(SECRETO))
        self.assertEqual(salida["error"], {"codigo": "orden", "mensaje": "error interno de preparación"})
        fila = self.filas()[0]
        self.assertEqual((fila["orden"], fila["tipo"], fila["archivo"]), ("estado-app", "KeyError", "gestor_modelos/app_api_frontera.py"))
        self.assertGreater(fila["linea"], 0)

    def test_ni_el_texto_del_error_ni_los_argumentos_ni_carpetas(self):
        self.fallar(ValueError(SECRETO))
        app_api_frontera.despachar([SECRETO, "--json"])
        texto = open(self.ruta, encoding="utf-8").read()
        self.assertNotIn("persona", texto)
        self.assertNotIn(os.path.expanduser("~"), texto)
        self.assertEqual({f["orden"] for f in self.filas()}, {"estado-app", "otra"})

    def test_el_mismo_error_se_cuenta_y_no_se_repite(self):
        for _ in range(3):
            self.fallar(TypeError("x"))
        self.assertEqual([f["veces"] for f in self.filas()], [3])

    def test_no_crece_sin_fin_y_un_registro_roto_se_rehace(self):
        for roto in ("", "{", "[]", '{"errores": 3}', '{"errores": [null, 4]}'):
            with open(self.ruta, "w", encoding="utf-8") as f:
                f.write(roto)
            self.fallar(TypeError("x"))
            self.assertEqual(len(self.filas()), 1, roto)
        for i in range(errores_internos.MAX_ERRORES + 5):
            errores_internos.anotar(f"orden-{i}", RuntimeError())
        self.assertEqual(len(self.filas()), errores_internos.MAX_ERRORES)

    def test_sin_donde_escribir_se_responde_igual(self):
        with mock.patch.object(util, "guardar_json", side_effect=OSError("sin sitio")):
            self.assertEqual(self.fallar(TypeError("x"))["estado"], "error")


if __name__ == "__main__":
    unittest.main()
