# portabilidad: fixture sintético — app, auxiliar y servicios inventados en una carpeta temporal
"""Nada de lo que Brida registra en launchd ni de lo que copia de su app lleva la marca de lo bajado de Internet.

Un launchd simulado hace como el de macOS 27: no carga un plist que la tenga."""
import os
import plistlib
import shutil
import subprocess
import tempfile
import unittest
from unittest import mock

from gestor_modelos import acceso_almacenamiento, agentes_brida, cuarentena, rutas
from gestor_modelos.pruebas import test_agentes_brida as agentes

MARCA = "0083;00000000;Safari;"
GESTOR = f"{rutas.ETIQUETA}.mcode-servidor"


def marcar(*archivos: str) -> None:
    for archivo in archivos:
        subprocess.run(["/usr/bin/xattr", "-w", "com.apple.quarantine", MARCA, archivo], check=True)


class LaunchdDeMacOS27(agentes.LaunchdFalso):
    def __call__(self, orden, destino, ruta=None):
        if orden == "bootstrap" and cuarentena.tiene(ruta):
            return subprocess.CompletedProcess([orden], 5, "", "Bootstrap failed: 5: Input/output error")
        return super().__call__(orden, destino, ruta)


class TestTareas(agentes.ConLaunchd):
    def setUp(self):
        super().setUp()
        self.launchd = LaunchdDeMacOS27()
        parche = mock.patch.object(agentes_brida, "_launchctl", self.launchd)
        parche.start()
        self.addCleanup(parche.stop)

    def test_una_tarea_que_vuelve_de_una_copia_de_seguridad_se_carga(self):
        agentes_brida.asegurar()
        marcar(self.ruta(GESTOR))
        self.launchd.cargadas.clear()
        self.assertEqual(self.resultados(agentes_brida.asegurar())[GESTOR], "cargada")
        self.assertFalse(cuarentena.tiene(self.ruta(GESTOR)))

    def test_en_marcha_se_le_quita_sin_reiniciarla(self):
        agentes_brida.asegurar()
        marcar(self.ruta(GESTOR))
        fila = next(t for t in agentes_brida.estado()["tareas"] if t["etiqueta"] == GESTOR)
        self.assertFalse(fila["al_dia"], "en la próxima sesión launchd no la cargaría")
        self.launchd.cambios.clear()
        self.assertEqual(self.resultados(agentes_brida.asegurar())[GESTOR], "al_dia")
        self.assertEqual(self.launchd.cambios, [])
        self.assertFalse(cuarentena.tiene(self.ruta(GESTOR)))

    def test_una_ajena_con_ese_nombre_no_se_carga_ni_vuelve(self):
        self.instalar(GESTOR, "/tmp/de-otro", cargada=False)
        marcar(self.ruta(GESTOR))
        self.launchd.rechaza.add(GESTOR)
        self.assertEqual(self.resultados(agentes_brida.asegurar())[GESTOR], "error")
        self.assertFalse(os.path.lexists(self.ruta(GESTOR)), "no se le quita la marca para dejarla otra vez")
        self.launchd.rechaza.clear()
        self.assertEqual(self.resultados(agentes_brida.asegurar())[GESTOR], "actualizada")
        self.assertEqual(self.leer(GESTOR), agentes_brida.deseada("mcode-servidor"))

    def test_la_barra_tambien_la_quita_aunque_nadie_abra_brida(self):
        agentes_brida.asegurar()
        marcar(self.ruta(GESTOR))
        agentes_brida.reponer()
        self.assertFalse(cuarentena.tiene(self.ruta(GESTOR)))

    def test_lo_que_se_retiro_y_vuelve_no_la_trae(self):
        etiqueta = f"{rutas.ETIQUETA}.brida-red"
        agentes_brida.asegurar()
        self.instalar(etiqueta, *agentes_brida.deseada("brida-red")["ProgramArguments"])
        marcar(self.ruta(etiqueta))
        agentes_brida.retirar(confirmado=True)
        agentes_brida.activar()
        self.assertIn(etiqueta, self.launchd.cargadas)
        self.assertFalse(cuarentena.tiene(self.ruta(etiqueta)))


class TestCopiasDeLaApp(unittest.TestCase):
    def setUp(self):
        self.base = os.path.realpath(tempfile.mkdtemp(prefix="cuarentena-"))
        self.addCleanup(shutil.rmtree, self.base, True)
        self.incluido = os.path.join(self.base, "Brida.app", "Acceso almacenamiento.app")
        macos = os.path.join(self.incluido, "Contents", "MacOS")
        os.makedirs(macos)
        self.ejecutable = os.path.join(macos, acceso_almacenamiento.EJECUTABLE)
        with open(self.ejecutable, "w", encoding="utf-8") as f:
            f.write("#!/bin/sh\n")
        os.chmod(self.ejecutable, 0o755)
        with open(os.path.join(self.incluido, "Contents", "Info.plist"), "wb") as f:
            f.write(acceso_almacenamiento.info_plist_nuevo())
        for raiz, _, archivos in os.walk(self.incluido):
            marcar(raiz, *(os.path.join(raiz, n) for n in archivos))

    def test_el_auxiliar_que_sale_de_una_brida_bajada_con_safari_no_la_hereda(self):
        for equipo in (True, False):
            with self.subTest(equipo=equipo), \
                    mock.patch.object(acceso_almacenamiento, "_incluido", lambda: self.incluido), \
                    mock.patch.object(acceso_almacenamiento, "_firmado_por_equipo", lambda _app, de=equipo: de):
                app = acceso_almacenamiento.crear_desde_cero(
                    os.path.join(self.base, str(equipo), "Acceso almacenamiento.app"), firmar=lambda _app: None)
                dentro = [os.path.join(raiz, n) for raiz, c, a in os.walk(app) for n in (*c, *a)]
                self.assertGreater(len(dentro), 3)
                self.assertEqual([r for r in (app, *dentro) if cuarentena.tiene(r)], [])
        self.assertTrue(cuarentena.tiene(self.ejecutable), "la app de la persona no se toca")


class TestQuitar(unittest.TestCase):
    def test_quitarla_de_lo_que_no_la_tiene_no_falla(self):
        with tempfile.NamedTemporaryFile() as f:
            self.assertTrue(cuarentena.quitar(f.name))
        self.assertTrue(cuarentena.quitar("/no/existe"))


if __name__ == "__main__":
    unittest.main()
