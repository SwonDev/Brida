"""Las tres causas por las que un modelo no arranca: su señal, la operación real que la resuelve y su vuelta atrás."""
from __future__ import annotations

import os
import plistlib
import shutil
import socket
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

from gestor_modelos import (asistente_reparacion as ar, averias_motor as av, instalar_motor, motores, motores_autoinstalar,
                            procesos, registro_puertos as rp, rutas, util)
from gestor_modelos.pruebas import _parches_motores as parches_motores

TRAZA = """[2026-12-22 10:00:00] sirviendo m1 con mlx en :8811
Traceback (most recent call last):
  File "server.py", line 1, in <module>
ModuleNotFoundError: No module named 'mlx_lm'
"""


class Base(unittest.TestCase):
    def setUp(self):
        self.assertTrue(rutas.aislado(), "prueba sin GESTOR_PRUEBA")
        self.dir = tempfile.mkdtemp(prefix="averias-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(shutil.rmtree, self.dir, True)

    def parche(self, objeto, **valores):
        for nombre, valor in valores.items():
            p = parches_motores.parchear(objeto, nombre, valor)
            p.start()
            self.addCleanup(p.stop)


class Senales(Base):
    def test_solo_cuenta_lo_que_termino_el_ultimo_arranque(self):
        self.assertEqual(av.pieza_ausente(TRAZA), "mlx_lm")
        self.assertEqual(av.pieza_ausente("dyld[7]: Library not loaded: @rpath/libmlx.dylib\n  Reason: x"), "libmlx.dylib")
        self.assertEqual(av.pieza_ausente("ImportError: cannot import name 'Cache' from 'mlx_lm' (x.py)"), "Cache")
        self.assertIsNone(av.pieza_ausente(TRAZA + "[2026-12-22 11:00:00] sirviendo m1 con mlx en :8811\nlisto\n"))
        self.assertIsNone(av.pieza_ausente(TRAZA + "petición atendida\n" * av.LINEAS_FINALES))
        self.assertIsNone(av.pieza_ausente(""))

    def test_el_registro_anterior_a_la_instalacion_ya_no_cuenta(self):
        registro = os.path.join(self.dir, "m1.log")
        with open(registro, "w", encoding="utf-8") as f:
            f.write(TRAZA)
        with open(os.path.join(self.dir, "org.ejemplo.modelo.m1.plist"), "wb") as f:
            plistlib.dump({"StandardOutPath": registro}, f)
        version = os.path.join(self.dir, "mlx", "1.0")
        os.makedirs(version)
        os.symlink("1.0", os.path.join(self.dir, "mlx", "actual"))
        self.parche(rutas, AGENTES=self.dir)
        self.parche(motores, carpeta=lambda _m: os.path.join(self.dir, "mlx"))
        futuro = os.path.getmtime(registro) + 60
        os.utime(registro, (futuro, futuro))
        self.assertEqual(av.registro_de("mlx", "org.ejemplo.modelo.m1"), TRAZA)
        os.utime(version, (futuro + 60, futuro + 60))
        self.assertEqual(av.registro_de("mlx", "org.ejemplo.modelo.m1"), "")

    def test_con_el_disco_de_los_motores_fuera_no_falta_nada(self):
        self.parche(motores, instalable=lambda _m: True, carpeta=lambda _m: self.dir)
        self.parche(rutas, volumen_caido=lambda _r: None)
        self.assertTrue(av.reinstalable("mlx"))
        self.parche(rutas, volumen_caido=lambda _r: "no está montado")
        self.assertFalse(av.reinstalable("mlx"))

    def test_el_puerto_real_de_un_servicio_vivo(self):
        """Con un proceso de verdad: su puerto se ve, salvo si su orden dice que se arrancó para el esperado."""
        codigo = ("import socket,sys;s=socket.socket();s.bind(('127.0.0.1',0));s.listen();"
                  "print(s.getsockname()[1],flush=True);sys.stdin.read()")
        for argumento, visto in (("nada", True), ("54321", False)):
            with self.subTest(argumento), subprocess.Popen(
                    [sys.executable, "-c", codigo, argumento], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True) as p:
                puerto = int(p.stdout.readline())
                self.assertEqual(procesos.puerto_real(p.pid, 54321), puerto if visto else None)
                self.assertIsNone(procesos.puerto_real(p.pid, puerto))
                p.stdin.close()


class Puertos(Base):
    def setUp(self):
        super().setUp()
        self.ruta = os.path.join(self.dir, "servicios.json")
        self.parche(rutas, SERVICIOS=self.ruta)
        self.antes = {"m1": {"puerto": 8811, "servicio": "org.ejemplo.modelo.m1", "puerto_fijo": True},
                      "m2": {"puerto": 8812, "servicio": "org.ejemplo.modelo.m2", "puerto_fijo": False}}
        util.guardar_json(self.ruta, self.antes)

    def _con(self, *, ocupados=(), dueno=None, sincroniza=True):
        self.parche(rp, puerto_ocupado=lambda p: p in ocupados, puerto_propietario=lambda i, p: (i, p) == dueno,
                    rango_configurado=lambda: range(8811, 8816))
        self.parche(av, _sincronizar=lambda: sincroniza)

    def test_mover_elige_uno_libre_conserva_el_pin_y_se_deshace(self):
        self._con(ocupados={8811, 8813})
        r = av.mover_puerto({"modelo": "m1"})
        self.assertTrue(r["ok"], r)
        self.assertEqual(util.leer_json(self.ruta, {})["m1"], {**self.antes["m1"], "puerto": 8814})
        self.assertTrue(av.restaurar_puerto({"modelo": "m1", **r["datos"]})["ok"])
        self.assertEqual(util.leer_json(self.ruta, {}), self.antes)

    def test_no_se_mueve_si_el_puerto_es_suyo_o_esta_libre(self):
        for campos in ({}, {"ocupados": {8811}, "dueno": ("m1", 8811)}):
            with self.subTest(campos):
                self._con(**campos)
                self.assertFalse(av.mover_puerto({"modelo": "m1"})["ok"])
                self.assertEqual(util.leer_json(self.ruta, {}), self.antes)

    def test_si_no_se_puede_aplicar_queda_como_estaba(self):
        self._con(ocupados={8811}, sincroniza=False)
        self.assertFalse(av.mover_puerto({"modelo": "m1"})["ok"])
        self.assertEqual(util.leer_json(self.ruta, {}), self.antes)

    def test_corregir_solo_se_fia_del_propio_servicio(self):
        self._con(dueno=("m1", 9000))
        for puerto in (9001, 8812, None, 80):
            with self.subTest(puerto):
                self.assertFalse(av.corregir_puerto({"modelo": "m1", "puerto": puerto})["ok"])
        with mock.patch.object(rp, "puerto_propietario", return_value=True):   # ni aunque escuche en el de otro modelo
            self.assertFalse(av.corregir_puerto({"modelo": "m1", "puerto": 8812})["ok"])
        self.assertTrue(av.corregir_puerto({"modelo": "m1", "puerto": 9000})["ok"])
        self.assertEqual(util.leer_json(self.ruta, {})["m1"]["puerto"], 9000)

    def test_deshacer_no_pisa_un_cambio_posterior(self):
        self._con(ocupados={8811})
        r = av.mover_puerto({"modelo": "m1"})
        util.guardar_json(self.ruta, {**self.antes, "m1": {**self.antes["m1"], "puerto": 8815}})
        self.assertFalse(av.restaurar_puerto({"modelo": "m1", **r["datos"]})["ok"])
        self.assertEqual(util.leer_json(self.ruta, {})["m1"]["puerto"], 8815)

    def test_un_programa_ajeno_de_verdad_se_identifica(self):
        with socket.socket() as s:
            s.bind(("127.0.0.1", 0))
            s.listen()
            puerto = s.getsockname()[1]
            self.assertEqual(ar.Entorno().ocupante(puerto), os.getpid())
            self.assertIsNone(ar.Entorno().ocupante(puerto, os.getpid()))
        self.assertIsNone(ar.Entorno().ocupante(puerto))


class Reinstalar(Base):
    """`motores.instalar` con un paquete de mentira: lo que cambia es la carpeta de la versión."""

    def setUp(self):
        super().setUp()
        self.base = os.path.join(self.dir, "motor-x")
        self.final = os.path.join(self.base, "1.0")
        os.makedirs(self.final)
        self._escribe(os.path.join(self.final, "bin"), "averiado")
        os.symlink("1.0", os.path.join(self.base, "actual"))
        spec = {"nombre": "Motor X", "gestion": "registro", "binario": "bin", "origen": {"tipo": "github-release"}}
        self.parche(motores, INSTALADOS=os.path.join(self.dir, "instalados.json"), registro=lambda: {"motor-x": spec},
                    carpeta=lambda _m: self.base, _exigir_destino=lambda *_a: None, exigir_pin_release=lambda *_a: None,
                    _descargar=lambda _u, destino, *_a: self._escribe(destino, "paquete"),
                    _extraer_paquete=lambda _p, etapa: self._escribe(os.path.join(etapa, "bin"), "completo"),
                    _exigir_firma=lambda *_a: None, _ayuda=lambda *_a: None)
        util.guardar_json(motores.INSTALADOS, {"motor-x": {"version": "1.0", "versiones": ["1.0"]}})
        self.version = {"version": "1.0", "asset": "x.zip", "url": "https://github.com/o/x", "sha256": "a" * 64, "tam": 7}

    @staticmethod
    def _escribe(ruta, texto):
        with open(ruta, "w", encoding="utf-8") as f:
            f.write(texto)

    def _binario(self):
        with open(os.path.join(self.base, "actual", "bin"), encoding="utf-8") as f:
            return f.read()

    def _instalar(self, prueba=("ok", ""), **mas):
        return motores.instalar("motor-x", lambda _b: prueba, dict(self.version), **mas)

    def test_la_misma_version_solo_se_rehace_si_se_pide(self):
        self.assertEqual(self._instalar()["detalle"], "ya estaba")
        self.assertEqual(self._binario(), "averiado")
        self._instalar(rehacer=True)
        self.assertEqual(self._binario(), "completo")
        self.assertEqual(set(os.listdir(self.base)) - {".cache"}, {"1.0", "actual"})

    def test_si_la_nueva_no_pasa_la_prueba_o_no_se_activa_sigue_la_que_habia(self):
        with self.assertRaises(motores.SinMotor):
            self._instalar(("mal", "no arranca"), rehacer=True)
        self.assertEqual(self._binario(), "averiado")
        with parches_motores.parchear(motores, "_activar", side_effect=motores.SinMotor("vetada")), \
                self.assertRaises(motores.SinMotor):
            self._instalar(rehacer=True)
        self.assertEqual(self._binario(), "averiado")
        self.assertEqual(set(os.listdir(self.base)) - {".cache"}, {"1.0", "actual"})

    def test_lo_que_se_firma_incluye_que_se_rehace(self):
        plan = {"motor": "motor-x", "version": "1.0"}
        self.assertNotEqual(instalar_motor.huella(plan), instalar_motor.huella({**plan, "rehacer": True}))

    def test_la_operacion_pide_rehacerla_y_dice_por_que_no_puede(self):
        pedidas = []
        self.parche(motores_autoinstalar, lanzar=lambda m, **k: pedidas.append((m, k)))
        self.parche(av, reinstalable=lambda _m: True, instalacion=lambda _m: {})
        self.assertTrue(av.reinstalar({"motor": "motor-x"})["ok"])
        self.assertEqual(pedidas, [("motor-x", {"rehacer": True, "automatico": False})])
        self.parche(motores_autoinstalar, lanzar=mock.Mock(side_effect=RuntimeError("no hay conexión")))
        self.assertEqual(av.reinstalar({"motor": "motor-x"}), {"ok": False, "detalle": "no hay conexión"})
        self.parche(av, reinstalable=lambda _m: False)
        self.assertFalse(av.reinstalar({"motor": "motor-x"})["ok"])


if __name__ == "__main__":
    unittest.main()
