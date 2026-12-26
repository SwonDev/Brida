"""Inventario de almacenamientos (`almacenamientos.json`) con montajes simulados."""

from __future__ import annotations

import json
import os
import stat
import tempfile
import unittest
from unittest import mock

from gestor_modelos import inventario_almacenamientos as inv

INTERNO = {"punto": "/", "dispositivos": {1, 2}, "tipo": "interno", "id": "interno", "nombre": "Disco del Mac",
           "libre_bytes": 870, "total_bytes": 2000}
RED = {"punto": "/Volumes/DatosPrueba", "dispositivos": {9}, "tipo": "red",
       "id": "red:smbfs://192.0.2.10/DatosPrueba", "nombre": "DatosPrueba", "libre_bytes": 1400, "total_bytes": 1980}
USB = {"punto": "/Volumes/USB", "dispositivos": {7}, "tipo": "externo", "id": "AAAA-BBBB", "nombre": "USB",
       "libre_bytes": 10, "total_bytes": 20}
DISPOSITIVOS = {"/Users/a/AI/modelos-mac/qwen.gguf": 2, "/Users/a/AI/runtimes/splash/actual": 2,
                "/Volumes/DatosPrueba/AI/models/x": 9, "/Volumes/USB/modelos/y": 7, "/Volumes/DatosPrueba/AI": 9}


def _construir(**cambios):
    datos = {"volumenes": [INTERNO, RED, USB], "troncal": None, "bibliotecas": [], "modelos": {}, "motores": {},
             "dispositivo_de": DISPOSITIVOS.get, "fecha": "2026-12-07T12:00:00+01:00"}
    datos.update(cambios)
    return inv.construir(**datos)


class ConstruirTests(unittest.TestCase):
    def test_sin_papeles_no_aparece_nada(self):
        resultado = _construir()
        self.assertEqual(resultado["almacenamientos"], [])
        self.assertEqual(resultado["version"], 1)

    def test_troncal_de_red_y_disco_del_mac_con_modelos(self):
        resultado = _construir(
            troncal={"raiz": "/Volumes/DatosPrueba/AI", "id": "red:smbfs://192.0.2.10/DatosPrueba",
                     "nombre": "DatosPrueba"},
            modelos={"qwen4": "/Users/a/AI/modelos-mac/qwen.gguf", "remoto": "/Volumes/DatosPrueba/AI/models/x"},
            motores={"splash": "/Users/a/AI/runtimes/splash/actual"})
        almacenes = resultado["almacenamientos"]
        self.assertEqual([a["id"] for a in almacenes], ["red:smbfs://192.0.2.10/DatosPrueba", "interno"])
        red, interno = almacenes
        self.assertEqual((red["tipo"], red["detalle"], red["papeles"], red["ruta"]),
                         ("red", "192.0.2.10", ["troncal"], "/Volumes/DatosPrueba"))
        self.assertEqual((interno["nombre"], interno["detalle"], interno["papeles"]),
                         ("Disco del Mac", None, ["modelos_mac"]))
        self.assertEqual(resultado["modelos"]["qwen4"], {"almacenamiento": "interno",
                                                         "ruta": "/Users/a/AI/modelos-mac/qwen.gguf"})
        self.assertEqual(resultado["modelos"]["remoto"]["almacenamiento"], "red:smbfs://192.0.2.10/DatosPrueba")
        self.assertEqual(resultado["motores"]["splash"]["almacenamiento"], "interno")

    def test_lo_que_no_existe_no_aparece(self):
        resultado = _construir(modelos={"perdido": "/Volumes/DiscoExterno/AI/models/z"},
                               motores={"roto": "/Volumes/DiscoExterno/AI/runtimes/omlx"})
        self.assertEqual((resultado["modelos"], resultado["motores"], resultado["almacenamientos"]), ({}, {}, []))

    def test_troncal_no_verificado_no_da_papel(self):
        resultado = _construir(troncal=None, modelos={"q": "/Users/a/AI/modelos-mac/qwen.gguf"})
        self.assertEqual([a["id"] for a in resultado["almacenamientos"]], ["interno"])

    def test_biblioteca_y_otro_volumen_con_modelos(self):
        resultado = _construir(
            bibliotecas=[{"raiz": "/Volumes/DatosPrueba/AI", "id": "red:smbfs://192.0.2.10/DatosPrueba",
                          "nombre": "EquipoRemoto", "tipos": ["imagen", "video"]}],
            modelos={"y": "/Volumes/USB/modelos/y"})
        por_id = {a["id"]: a for a in resultado["almacenamientos"]}
        self.assertEqual(por_id["red:smbfs://192.0.2.10/DatosPrueba"]["papeles"], ["biblioteca:imagen", "biblioteca:video"])
        self.assertEqual(por_id["red:smbfs://192.0.2.10/DatosPrueba"]["nombre"], "EquipoRemoto")
        self.assertEqual(por_id["AAAA-BBBB"]["papeles"], ["modelos_mac"])
        self.assertEqual(por_id["AAAA-BBBB"]["tipo"], "externo")
        self.assertNotIn("interno", por_id)

    def test_troncal_en_el_disco_del_mac_conserva_su_nombre_visible(self):
        resultado = _construir(troncal={"raiz": "/Users/a/AI/modelos-mac/qwen.gguf", "id": "UUID-SISTEMA",
                                        "nombre": "Macintosh HD"})
        self.assertEqual(resultado["almacenamientos"][0]["id"], "UUID-SISTEMA")
        self.assertEqual(resultado["almacenamientos"][0]["nombre"], "Disco del Mac")
        self.assertEqual(resultado["almacenamientos"][0]["papeles"], ["troncal"])


class RutasTests(unittest.TestCase):
    def setUp(self):
        self.base = tempfile.mkdtemp()
        self.addCleanup(lambda: __import__("shutil").rmtree(self.base, ignore_errors=True))

    def _archivo(self, *partes):
        ruta = os.path.join(self.base, *partes)
        os.makedirs(os.path.dirname(ruta), exist_ok=True)
        open(ruta, "w").close()
        return ruta

    def test_prioridad_modelo_dir_pesos_ruta_y_hub(self):
        dir_ = self._archivo("a.gguf")
        pesos = self._archivo("b.gguf")
        self.assertEqual(inv.ruta_modelo({"modelo_dir": dir_, "pesos": pesos}), dir_)
        self.assertEqual(inv.ruta_modelo({"modelo_dir": "/no/existe", "pesos": pesos}), pesos)
        os.makedirs(os.path.join(self.base, "hub", "models--Org--Modelo"))
        self.assertEqual(inv.ruta_modelo({"modelo_hf": "Org/Modelo:Q4"}, [os.path.join(self.base, "hub")]),
                         os.path.join(self.base, "hub", "models--Org--Modelo"))
        self.assertIsNone(inv.ruta_modelo({"modelo_hf": "Org/Otro"}, [os.path.join(self.base, "hub")]))

    def test_raiz_de_motor_hasta_actual(self):
        self.assertEqual(inv.raiz_motor("/u/AI/runtimes/splash/actual/splash/python/bin/python3"),
                         "/u/AI/runtimes/splash/actual")
        self.assertEqual(inv.raiz_motor("/u/.local/bin/strata"), "/u/.local/bin/strata")

    def test_escribe_atomico_con_permisos_0600(self):
        destino = os.path.join(self.base, "estado", "almacenamientos.json")
        inv.escribir({"version": 1}, destino)
        self.assertEqual(json.load(open(destino)), {"version": 1})
        self.assertEqual(stat.S_IMODE(os.stat(destino).st_mode), 0o600)
        self.assertEqual(os.listdir(os.path.dirname(destino)), ["almacenamientos.json"])

    def test_volumenes_montados_incluye_el_disco_del_mac_sin_duplicar_sus_enlaces(self):
        volumenes = os.path.join(self.base, "Volumes")
        os.makedirs(volumenes)
        os.symlink("/", os.path.join(volumenes, "Macintosh HD"))
        tabla = [{"punto": "/", "tipo": "apfs", "origen": "/dev/disk3s1s1"},
                 {"punto": os.path.join(volumenes, "Macintosh HD"), "tipo": "apfs", "origen": "/dev/disk3s1s1"}]
        with mock.patch.object(inv.almacenamiento_config, "montajes", return_value=tabla):
            resultado = inv.volumenes_montados(volumenes, tabla)
        self.assertEqual([v["id"] for v in resultado], ["interno"])
        self.assertEqual(resultado[0]["nombre"], inv.almacenamiento_config.nombre_del_disco_del_mac())
        self.assertIn(os.stat(os.path.expanduser("~")).st_dev, resultado[0]["dispositivos"])


if __name__ == "__main__":
    unittest.main()
