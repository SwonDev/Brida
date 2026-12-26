# portabilidad: fixture sintético — apps y nombres inventados en una carpeta temporal
"""Cómo se llama esta Brida y cómo encuentra lo que guardó con otros nombres."""
import json
import os
import plistlib
import shutil
import tempfile
import unittest
from unittest import mock

from gestor_modelos import identidad, mac_consecuencias, rutas


class TestIdentificador(unittest.TestCase):
    def setUp(self):
        self.base = tempfile.mkdtemp(prefix="identidad-")
        self.addCleanup(shutil.rmtree, self.base, True)

    def app(self, **claves) -> str:
        app = os.path.join(self.base, "Brida.app")
        os.makedirs(os.path.join(app, "Contents"), exist_ok=True)
        with open(os.path.join(app, "Contents", "Info.plist"), "wb") as f:
            plistlib.dump(claves, f)
        return app

    def test_fuera_de_un_paquete_vale_el_del_proyecto(self):
        self.assertEqual(identidad.identificador(None), "dev.swon.brida")
        self.assertEqual(identidad.identificador(os.path.join(self.base, "No.app")), "dev.swon.brida")

    def test_una_copia_de_pruebas_declara_el_de_la_instalada_y_el_suyo(self):
        app = self.app(BridaIdentificador="org.ejemplo.brida", CFBundleIdentifier="org.ejemplo.brida.pruebas.2")
        self.assertEqual(identidad.identificador(app), "org.ejemplo.brida")
        self.assertEqual(identidad.identificadores(app), ("org.ejemplo.brida", "org.ejemplo.brida.pruebas.2"))

    def test_sin_sellar_vale_el_del_paquete_y_uno_mal_escrito_no_vale(self):
        self.assertEqual(identidad.identificador(self.app(CFBundleIdentifier="org.ejemplo.otra")), "org.ejemplo.otra")
        self.assertEqual(identidad.identificador(self.app(BridaIdentificador="../fuera")), "dev.swon.brida")


class TestNombresAnteriores(unittest.TestCase):
    def leer(self, contenido: str | None) -> None:
        carpeta = tempfile.mkdtemp(prefix="nombres-")
        self.addCleanup(shutil.rmtree, carpeta, True)
        ruta = os.path.join(carpeta, "nombres.json")
        if contenido is not None:
            with open(ruta, "w", encoding="utf-8") as f:
                f.write(contenido)
        parche = mock.patch.dict(os.environ, {identidad.VARIABLE_ANTERIORES: ruta})
        parche.start()
        identidad._anteriores.cache_clear()
        self.addCleanup(identidad._anteriores.cache_clear)
        self.addCleanup(parche.stop)

    def test_sin_el_archivo_o_ilegible_no_hay_ningun_nombre_anterior(self):
        for contenido in (None, "{", "[]", json.dumps({"etiquetas": "", "etiquetas_ajenas": "texto"})):
            with self.subTest(contenido):
                self.leer(contenido)
                self.assertIsNone(identidad.anterior("etiquetas"))
                self.assertEqual(identidad.anteriores("etiquetas_ajenas"), ())

    def test_sin_etiqueta_anterior_no_se_descarga_ninguna_tarea(self):
        with mock.patch.object(rutas, "ETIQUETA_HEREDADA", None), mock.patch.object(rutas, "PRUEBA", ""), \
                mock.patch("subprocess.run", side_effect=AssertionError("no hay nada que retirar")):
            self.assertIsNone(rutas.etiqueta_heredada("mcode-servidor"))
            self.assertEqual(rutas.etiqueta_servicio("mcode-servidor"), f"{rutas.ETIQUETA}.mcode-servidor")
            rutas.migrar_agente(f"{rutas.ETIQUETA}.mcode-servidor")


class TestVetoDeLaPropiaBrida(unittest.TestCase):
    def test_el_asistente_no_maneja_brida_con_ninguno_de_sus_nombres(self):
        for ident in ("dev.swon.brida", "dev.swon.brida.pruebas.3", rutas.ACCESO_BUNDLE_ID,
                      identidad.anterior("aplicacion"), identidad.anterior("acceso_identificador")):
            with self.subTest(ident):
                self.assertEqual(mac_consecuencias.app(ident).motivo, "app_brida")
        self.assertNotEqual(mac_consecuencias.app("com.ejemplo.notas").motivo, "app_brida")


if __name__ == "__main__":
    unittest.main()
