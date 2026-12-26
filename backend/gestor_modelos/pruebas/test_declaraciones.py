"""Lo que la persona declara en `~/.config/brida`: su archivo de claves y las apps que saben soltar su modelo."""
from __future__ import annotations

import json
import os
import shutil
import tempfile
import unittest
from unittest import mock

from gestor_modelos import credenciales, declaraciones, rutas
from gestor_modelos.servidor import procesos_motor

SUPERVISOR = "/Applications/Ejemplo.app/Contents/Resources/supervisor"
APLICACION = "/Applications/Ejemplo.app/Contents/MacOS/Ejemplo"
AVISO = "com.ejemplo.app.liberar"
FILA = {"proceso": SUPERVISOR, "aviso": AVISO}


class ConCarpeta(unittest.TestCase):
    def setUp(self):
        if not rutas.aislado():
            self.skipTest("GESTOR_PRUEBA aislado requerido")
        os.makedirs(rutas.NVME_PRUEBAS, exist_ok=True)
        self.dir = tempfile.mkdtemp(prefix="declaraciones-", dir=rutas.NVME_PRUEBAS)
        self.addCleanup(shutil.rmtree, self.dir, True)
        self.enterContext(mock.patch.object(rutas, "CONFIG_DIR_RAICES", self.dir))

    def escribir(self, nombre: str, datos: object, modo: int = 0o600) -> str:
        ruta = os.path.join(self.dir, nombre)
        with open(ruta, "w", encoding="utf-8") as f:
            f.write(datos if isinstance(datos, str) else json.dumps(datos))
        os.chmod(ruta, modo)
        return ruta


class ArchivoDeClaves(ConCarpeta):
    def setUp(self):
        super().setUp()
        self.propio = os.path.join(self.dir, "claves.env")

    def test_sin_declarar_es_el_de_brida_y_fuera_de_las_pruebas_se_lee(self):
        self.assertEqual(declaraciones.archivo_de_claves(), self.propio)
        self.escribir("claves.env", "HF_TOKEN=valor-inventado\n")
        with mock.patch.object(rutas, "PRUEBA", ""):
            self.assertEqual(credenciales._clave_respaldo("hf"), "valor-inventado")

    def test_el_declarado_manda_con_las_mismas_comprobaciones(self):
        otro = self.escribir("otras.env", "HF_TOKEN=la-otra\n")
        self.escribir("claves.env", "HF_TOKEN=la-de-brida\n")
        self.escribir("claves-respaldo.json", {"archivo": otro})
        with mock.patch.object(rutas, "PRUEBA", ""):
            self.assertEqual(credenciales.ruta_respaldo(), otro)
            self.assertEqual(credenciales._clave_respaldo("hf"), "la-otra")
            os.chmod(otro, 0o644)
            self.assertIsNone(credenciales._clave_respaldo("hf"))

    def test_la_carpeta_del_usuario_se_puede_abreviar(self):
        self.escribir("claves-respaldo.json", {"archivo": "~/mis claves/todas.env"})
        self.assertEqual(declaraciones.archivo_de_claves(), os.path.join(rutas.H, "mis claves/todas.env"))

    def test_una_declaracion_que_no_vale_es_como_no_tenerla(self):
        for malo in ({"archivo": "relativa.env"}, {"archivo": "/a/../b"}, {"archivo": 3}, [], "{"):
            with self.subTest(malo):
                self.escribir("claves-respaldo.json", malo)
                self.assertEqual(declaraciones.archivo_de_claves(), self.propio)
        for ilegible in ('{"archivo": "/x/y.env", "n": NaN}', '{"archivo": "/x/y.env", "n": 1e999}',
                         r'{"archivo": "/x/\ud800.env"}'):
            with self.subTest(ilegible):
                self.escribir("claves-respaldo.json", ilegible)
                self.assertEqual(declaraciones.archivo_de_claves(), self.propio)
        ruta = self.escribir("claves-respaldo.json", {"archivo": "/x/y.env"}, 0o666)
        self.assertEqual(declaraciones.archivo_de_claves(), self.propio)
        os.rename(ruta, ruta + ".real")
        os.chmod(ruta + ".real", 0o600)
        os.symlink(ruta + ".real", ruta)
        self.assertEqual(declaraciones.archivo_de_claves(), self.propio)


class AppsQueLiberan(ConCarpeta):
    def test_solo_cuentan_las_bien_declaradas(self):
        self.assertEqual(declaraciones.apps_que_liberan(), [])
        self.escribir("apps-que-liberan.json", [
            FILA, {"proceso": "supervisor", "aviso": AVISO}, {"proceso": "/x/y", "aviso": "com.apple.sistema.apagar"},
            {"proceso": "/x/y", "aviso": "con espacios.a.b"}, {"proceso": "/x/y"}, 7])
        [app] = declaraciones.apps_que_liberan()
        self.assertEqual((app.proceso, app.aviso, app.nombre, app.paquete),
                         (SUPERVISOR, AVISO, "Ejemplo", "/Applications/Ejemplo.app"))

    def tabla(self, **cambios):
        procesos = {50: (40, "/x/llama-server"), 40: (30, SUPERVISOR), 30: (1, APLICACION), 60: (2, "/bin/sleep"),
                    2: (1, "/bin/zsh")} | {int(k[1:]): v for k, v in cambios.items()}

        def salida(pid, _campos, **_):
            if pid not in procesos:
                raise OSError("no existe")
            return "{} {}\n".format(*procesos[pid])
        return mock.patch.object(procesos_motor, "salida_ps_pid", salida)

    def test_el_motor_es_de_la_app_si_lo_lanzo_su_proceso_y_ella_sigue_abierta(self):
        apps = [declaraciones.App(SUPERVISOR, AVISO)]
        with self.tabla():
            self.assertEqual(procesos_motor.app_del_motor(50, apps), apps[0])
            for otro in (40, 60, 99):
                self.assertIsNone(procesos_motor.app_del_motor(otro, apps))
            self.assertIsNone(procesos_motor.app_del_motor(50, []))
        with self.tabla(p30=(1, "/Applications/Otra.app/x")):
            self.assertIsNone(procesos_motor.app_del_motor(50, apps))

    def esperar(self, rondas, *, baja=True, limite=2.0):
        avisos = []
        rondas = iter(rondas)
        ultima = []

        def otros():
            ultima[:] = next(rondas, ultima)
            return [(pid, "llama-server") for pid in ultima]
        gestor = mock.Mock()
        gestor.esperar_a_que_baje_el_wired.return_value = baja
        with self.tabla(), mock.patch.object(procesos_motor, "gestor", gestor), \
                mock.patch.object(procesos_motor, "otros_llama_servers", otros), \
                mock.patch.object(procesos_motor, "wired_gib", lambda: 30.0), \
                mock.patch.object(procesos_motor, "avisar_para_liberar", avisos.append):
            try:
                procesos_motor.esperar_apps_que_liberan(limite)
                return avisos, None
            except TimeoutError as error:
                return avisos, str(error)

    def test_se_avisa_una_vez_y_se_espera_a_que_suelte(self):
        self.assertEqual(self.esperar([[50]]), ([], None))
        self.escribir("apps-que-liberan.json", [FILA])
        self.assertEqual(self.esperar([[60]]), ([], None))
        self.assertEqual(self.esperar([[60, 50], [50], [60]]), ([AVISO], None))
        self.assertEqual(self.esperar([[50], []], baja=False), ([AVISO], "Ejemplo no liberó su memoria a tiempo"))
        self.assertEqual(self.esperar([[50]], limite=0.4),
                         ([AVISO], "Ejemplo sigue procesando; vuelve a intentarlo cuando termine"))


if __name__ == "__main__":
    unittest.main()
