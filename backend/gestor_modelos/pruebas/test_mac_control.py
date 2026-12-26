# portabilidad: fixture sintético — apps inventadas en una carpeta temporal y un driver simulado
"""Órdenes `mac-control`: encontrar la app por el nombre que ve la persona, decir qué falta y no abrir nada vetado."""
from __future__ import annotations

import os
import plistlib
import shutil
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos import cua_cliente, cua_driver, mac_control as mc   # noqa: E402
from gestor_modelos.pruebas.test_catalogo_operaciones import exigir_aislado   # noqa: E402

LISTO = {"estado": "listo", "acciones": []}


class Base(unittest.TestCase):
    def setUp(self):
        exigir_aislado(self)
        self.carpeta = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.carpeta, True)
        self.estado_driver = dict(LISTO)
        for parche in (mock.patch.object(mc, "_CARPETAS", (str(self.carpeta), str(self.carpeta / "*"))),
                       mock.patch.object(cua_driver, "estado", lambda: self.estado_driver),
                       mock.patch.object(cua_cliente, "sesion", lambda: self.sesion),
                       mock.patch.object(cua_cliente, "brida", lambda: self.brida),
                       mock.patch.dict(os.environ, {"BRIDA_IDIOMA_ORDEN": "es"})):
            parche.start()
            self.addCleanup(parche.stop)
        self.sesion, self.brida = None, {"pid": os.getpid(), "inicio": 1}

    def app(self, archivo: str, ident: str, *, traducido: str | None = None, dentro: str = "", **info) -> None:
        contenido = self.carpeta / dentro / f"{archivo}.app" / "Contents"
        (contenido / "Resources").mkdir(parents=True)
        (contenido / "Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier": ident, "CFBundleName": archivo, **info}))
        if traducido:
            (contenido / "Resources" / "InfoPlist.loctable").write_bytes(
                plistlib.dumps({"es": {"CFBundleDisplayName": traducido}}))

    def pedir(self, orden: str, **datos) -> dict:
        return mc.despachar(["mac-control", orden, "--json-stdin"], lambda: datos)


class BuscarApp(Base):
    def test_encuentra_la_app_por_cualquiera_de_sus_nombres(self):
        self.app("Notes", "com.ejemplo.notas", traducido="Notas")
        self.app("Editor", "com.ejemplo.editor", dentro="Estudio")
        for pedida, nombre in (("notas", "Notas"), ("NOTES", "Notes"), ("com.ejemplo.notas", "Notes"), ("edit", "Editor")):
            with self.subTest(pedida):
                self.assertEqual(mc.buscar_app(pedida)["nombre"], nombre)

    def test_si_hay_varias_las_nombra_y_si_no_hay_lo_dice(self):
        self.app("Correo Uno", "com.ejemplo.uno")
        self.app("Correo Dos", "com.ejemplo.dos")
        varias = self.pedir("app", app="correo")["error"]
        self.assertEqual(varias["codigo"], "varias_apps")
        self.assertIn("com.ejemplo.uno", varias["mensaje"])
        self.assertIn("com.ejemplo.dos", varias["mensaje"])
        self.assertEqual(self.pedir("app", app="correo uno")["bundle_id"], "com.ejemplo.uno")
        for pedida, codigo in (("inexistente", "app_desconocida"), ("", "falta_app"), ("  ", "falta_app")):
            with self.subTest(pedida):
                self.assertEqual(self.pedir("app", app=pedida)["error"]["codigo"], codigo)

    def test_un_paquete_danado_no_oculta_los_demas(self):
        self.app("Buena", "com.ejemplo.buena")
        roto = self.carpeta / "Rota.app" / "Contents"
        roto.mkdir(parents=True)
        (roto / "Info.plist").write_bytes(b"esto no es un plist")
        self.assertEqual(mc.buscar_app("buena")["bundle_id"], "com.ejemplo.buena")


class AbrirSesion(Base):
    def setUp(self):
        super().setUp()
        self.app("Correo", "com.ejemplo.correo")
        self.app("Consola", "com.apple.Terminal")
        abrir = mock.patch.object(cua_cliente, "abrir")
        self.abrir = abrir.start()
        self.addCleanup(abrir.stop)

    def test_abre_la_app_encontrada(self):
        self.assertNotIn("impedimento", self.pedir("app", app="correo"))
        self.assertEqual(self.pedir("abrir", app="correo"), {"version_contrato": 1, "error": None, "app": "Correo", "minutos": 60})
        self.abrir.assert_called_once_with("com.ejemplo.correo", "Correo", navegador=False)

    def test_reconoce_un_navegador_por_lo_que_declara_abrir(self):
        for i, (tipos, esperado) in enumerate((([{"CFBundleURLSchemes": ["mailto"]}, {"CFBundleURLSchemes": ["HTTPS"]}], True),
                                               ([{"CFBundleURLSchemes": ["mailto"]}], False), ("http", False),
                                               ([{"CFBundleURLSchemes": "http"}, 3], False))):
            with self.subTest(tipos):
                self.app(f"Navega {i}", f"com.ejemplo.n{i}", CFBundleURLTypes=tipos)
                self.pedir("abrir", app=f"navega {i}")
                self.assertEqual(self.abrir.call_args.kwargs, {"navegador": esperado})
        self.app("Navega 0", "com.ejemplo.n0", dentro="Otra")
        self.assertTrue(mc.buscar_app("navega 0")["navegador"], "con dos copias basta con que una lo sea")

    def test_sin_brida_en_marcha_no_se_abre(self):
        self.brida = None
        self.assertEqual(self.pedir("abrir", app="correo")["error"]["codigo"], "sin_brida")
        self.assertIn("Brida", self.pedir("app", app="correo")["impedimento"])
        self.abrir.assert_not_called()

    def test_lo_que_impide_abrir_se_dice_antes_de_pedir_permiso(self):
        casos = (("consola", "listo", None, "veto_"), ("correo", "sin_instalar", None, "sin_driver"),
                 ("correo", "rota", None, "sin_driver"), ("correo", "sin_permisos", None, "sin_permisos"),
                 ("correo", "trabajando", {"app": {}}, "ocupada"))
        for app, estado, sesion, codigo in casos:
            with self.subTest(app=app, estado=estado):
                self.estado_driver, self.sesion = {"estado": estado, "acciones": []}, sesion
                error = self.pedir("abrir", app=app)["error"]
                self.assertTrue(error["codigo"].startswith(codigo), error)
                self.assertEqual(self.pedir("app", app=app)["impedimento"], error["mensaje"])
        self.abrir.assert_not_called()


class Estado(Base):
    def test_cuenta_la_sesion_sin_sus_datos_internos(self):
        self.sesion = {"app": {"bundle_id": "com.ejemplo.correo", "nombre": "Correo"}, "desde": "2026-01-01T00:00:00Z",
                       "accion": None, "enchufe": "/privado", "pid": 7}
        dato = mc.despachar(["mac-control", "estado", "--json"], dict)
        self.assertEqual(dato["sesion"], {"app": self.sesion["app"], "desde": "2026-01-01T00:00:00Z", "accion": None})

    def test_instalar_repara_lo_que_esta_roto(self):
        for estado, orden in (("sin_instalar", "instalar"), ("rota", "reparar")):
            with self.subTest(estado), mock.patch.object(cua_driver, "instalar") as instalar, \
                    mock.patch.object(cua_driver, "reparar") as reparar:
                self.estado_driver = {"estado": estado, "acciones": []}
                mc.despachar(["mac-control", "instalar", "--json"], dict)
                self.assertEqual((instalar.called, reparar.called), (orden == "instalar", orden == "reparar"))

    def test_una_orden_desconocida_se_rechaza(self):
        with self.assertRaises(ValueError):
            mc.despachar(["mac-control", "ver", "--json"], dict)


if __name__ == "__main__":
    unittest.main()
