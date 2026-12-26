"""El vigilante reinstala por `motor instalar` en automático: antes de firmar re-deriva el canal del
registro vigente —una versión fijada o congelada no se reinstala— y sella «motor.instalar» con la clave
de operador. Sin firmador o con el canal bloqueado no lanza, no marca el reintento y la pasada siguiente
lo vuelve a intentar; con firmador, la firma que pasa por `subprocess.Popen` la acepta
`firmas.verificar` real el 26 y el 27."""

from __future__ import annotations

import datetime
import json
import os
import shutil
import subprocess
import tempfile
import unittest
from unittest import mock

from gestor_modelos import firmas, firmas_nucleo, motores, motores_autoinstalar, rutas
from gestor_modelos.pruebas import _firma_clave
from gestor_modelos.pruebas.test_vigilante_almacenamiento import _cargar_vigilante
from gestor_modelos.pruebas import _parches_motores as parches_motores

HUELLA = "f" * 64


def _plan():
    return {"estado": "preparado", "motor": "seed-vc", "version": "c-51383ef",
            "confirmacion": {"requerida": True, "huella": HUELLA, "confirmado": False}}


def _plan_proceso():
    return subprocess.CompletedProcess([], 0, stdout=json.dumps(_plan()), stderr="")


class TestVigilanteB9(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        # HOME desechable: el vigilante nunca consulta Brida instalada ni el HOME real.
        pruebas = os.environ.get("GESTOR_PRUEBA")
        if not pruebas or not os.path.isdir(pruebas):
            raise RuntimeError("la prueba exige un GESTOR_PRUEBA existente")
        cls.home = tempfile.mkdtemp(prefix="home-vig-b9-", dir=pruebas)
        cls.addClassCleanup(shutil.rmtree, cls.home, True)
        previo = os.environ.get("HOME")
        os.environ["HOME"] = cls.home
        try:
            cls.vg = _cargar_vigilante()
        finally:
            if previo is None:
                os.environ.pop("HOME", None)
            else:
                os.environ["HOME"] = previo

    def setUp(self):
        pruebas = os.environ.get("GESTOR_PRUEBA")
        if not pruebas or not os.path.isdir(pruebas):
            self.fail("la prueba exige un GESTOR_PRUEBA existente")
        self.dir = tempfile.mkdtemp(prefix="vig-b9-", dir=pruebas)
        self.addCleanup(shutil.rmtree, self.dir, True)
        vg = self.vg
        # Cuándo puede añadirse un motor que falta se prueba en `test_al_dia.AnadirUnMotor`.
        for parche in (parches_motores.parchear(vg, "log"), parches_motores.parchear(vg, "notificar"),
                       mock.patch("gestor_modelos.motores_reconciliar.puede_anadirse", lambda _ident: (True, None))):
            parche.start()
            self.addCleanup(parche.stop)
        self.addCleanup(mock.patch.stopall)

    def test_canal_fijado_o_congelado_no_lanza_ni_marca_y_reintenta(self):
        for canal in (motores.CANAL_FIJADA, motores.CANAL_CONGELADA):
            with self.subTest(canal):
                est = {}
                with parches_motores.multiple(motores, canal=lambda _o: canal, registro=lambda: {}), \
                        mock.patch("subprocess.run", return_value=_plan_proceso()), \
                        mock.patch("subprocess.Popen") as popen:
                    self.assertFalse(self.vg._lanzar_b9(est, "seed-vc", "seed-vc"))
                # El rechazo debe ser por el canal, no por el firmador: si la guarda del canal
                # desaparece, el vigilante sigue sin lanzar porque el firmador falla después, y el
                # motivo correcto es el del canal, no «el firmador de operador no está disponible».
                motivo = (motores_autoinstalar.MOTIVO_FIJADA if canal == motores.CANAL_FIJADA
                          else motores_autoinstalar.MOTIVO_CONGELADA)
                self.assertTrue(any(motivo in str(c) for c in self.vg.log.call_args_list))
                self.assertNotIn("seed-vc", est.get("reinstalaciones", {}))
                popen.assert_not_called()
                # Sin marca, la ventana de una hora no frena la pasada siguiente: vuelve a pedir el plan.
                with parches_motores.multiple(motores, canal=lambda _o: canal, registro=lambda: {}), \
                        mock.patch("subprocess.run", return_value=_plan_proceso()) as run2, \
                        mock.patch("subprocess.Popen") as popen2:
                    self.assertFalse(self.vg._lanzar_b9(est, "seed-vc", "seed-vc"))
                self.assertEqual(run2.call_count, 1)
                popen2.assert_not_called()

    def test_sin_firmador_termina_con_motivo_y_reintenta(self):
        est = {}
        ausente = os.path.join(self.dir, "firmador_que_no_existe")
        with parches_motores.multiple(motores, canal=lambda _o: None, registro=lambda: {}), \
                mock.patch("gestor_modelos.firmas_auto.RUTA_FIRMANDO_OPERADOR", ausente), \
                mock.patch("subprocess.run", return_value=_plan_proceso()), \
                mock.patch("subprocess.Popen") as popen:
            self.assertFalse(self.vg._lanzar_b9(est, "seed-vc", "seed-vc"))
        self.assertNotIn("seed-vc", est.get("reinstalaciones", {}))
        popen.assert_not_called()
        self.assertTrue(any("firmador de operador no está disponible" in str(c)
                            for c in self.vg.log.call_args_list))
        # Reintento: sin marca, la pasada siguiente vuelve a intentarlo (y falla igual por el firmador).
        with parches_motores.multiple(motores, canal=lambda _o: None, registro=lambda: {}), \
                mock.patch("gestor_modelos.firmas_auto.RUTA_FIRMANDO_OPERADOR", ausente), \
                mock.patch("subprocess.run", return_value=_plan_proceso()) as run2, \
                mock.patch("subprocess.Popen"):
            self.assertFalse(self.vg._lanzar_b9(est, "seed-vc", "seed-vc"))
        self.assertEqual(run2.call_count, 1)

    def test_el_vigilante_sella_motor_instalar_que_firmas_verificar_acepta(self):
        real_run = subprocess.run
        real_popen = subprocess.Popen
        firma_dir = tempfile.mkdtemp(prefix="firma-vig-b9-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(shutil.rmtree, firma_dir, True)
        clave_op, firmador = _firma_clave.preparar_operador(firmas, rutas, firma_dir)
        escritos: list[str] = []

        class _StdinFalso:
            def __init__(self, destino):
                self._destino = destino
                self._partes: list[str] = []

            def write(self, texto):
                self._partes.append(texto)

            def close(self):
                self._destino.append("".join(self._partes))

        class _PopenConfirmar:
            """El confirmar fire-and-forget: sólo se captura lo que se le escribe por stdin."""
            def __init__(self):
                self.stdin = _StdinFalso(escritos)
                self.returncode = 0

            def poll(self):
                return 0

            def wait(self, timeout=None):
                return 0

        def fake_run(cmd, *a, **kw):
            if isinstance(cmd, (list, tuple)) and cmd and str(cmd[0]).endswith("modelos-control"):
                return _plan_proceso()
            return real_run(cmd, *a, **kw)   # el firmador falso de operador corre de verdad

        def fake_popen(cmd, *a, **kw):
            if isinstance(cmd, (list, tuple)) and cmd and "confirmar" in cmd:
                return _PopenConfirmar()
            return real_popen(cmd, *a, **kw)  # el firmador corre de verdad bajo el run real

        for dia in (26, 27):
            with self.subTest(dia):
                est = {}
                escritos.clear()
                with mock.patch.object(firmas_nucleo, "_ahora",
                                       lambda d=dia: datetime.datetime(2026, 12, d,
                                                                       tzinfo=datetime.timezone.utc)), \
                        mock.patch("gestor_modelos.firmas_auto.RUTA_FIRMANDO_OPERADOR", firmador), \
                        mock.patch.dict(os.environ, _firma_clave.entorno_firmador(
                            clave_op, firmas.PREFIJO_OPERADOR, dia)), \
                        parches_motores.multiple(motores, canal=lambda _o: None, registro=lambda: {}), \
                        mock.patch("subprocess.run", side_effect=fake_run), \
                        mock.patch("subprocess.Popen", side_effect=fake_popen):
                    self.assertTrue(self.vg._lanzar_b9(est, "seed-vc", "seed-vc"), dia)
                    # La verificación corre bajo el mismo reloj patcheado que selló la firma.
                    self.assertEqual(len(escritos), 1, dia)
                    conf = json.loads(escritos[0])["confirmacion"]
                    error = firmas.verificar(conf, accion="motor.instalar", huella=conf["huella"])
                    self.assertIsNone(error, (dia, error))
                self.assertIn("seed-vc", est.get("reinstalaciones", {}), dia)

        # La firma queda atada a la acción y la huella con que se sella. Una firma de otra acción u
        # otra huella la rechaza `firmas.verificar`; el confirmar de `motor instalar` no procede con
        # una firma ajena.
        with self.subTest("h8_firma_de_otra_accion_u_otra_huella"), \
                mock.patch("gestor_modelos.firmas_auto.RUTA_FIRMANDO_OPERADOR", firmador), \
                mock.patch.object(firmas_nucleo, "_ahora",
                                  lambda: datetime.datetime(2026, 12, 27, tzinfo=datetime.timezone.utc)), \
                mock.patch.dict(os.environ, _firma_clave.entorno_firmador(clave_op, firmas.PREFIJO_OPERADOR, 27)):
            from gestor_modelos import firmas_auto
            huella_h8 = "b" * 64
            # Otra acción: sellada «plan.ejecutar», la pedida «motor.instalar» la rechaza.
            conf_otra_accion = {"confirmado": True, "huella": huella_h8,
                                "firma": firmas_auto.firmar("plan.ejecutar", huella_h8)}
            self.assertIsNotNone(firmas.verificar(conf_otra_accion, accion="motor.instalar", huella=huella_h8))
            # Otra huella: sellada para «b»×64, otra huella la rechaza.
            conf_otra_huella = {"confirmado": True, "huella": huella_h8,
                                "firma": firmas_auto.firmar("motor.instalar", huella_h8)}
            self.assertIsNotNone(firmas.verificar(conf_otra_huella, accion="motor.instalar", huella="c" * 64))

    def test_el_broken_pipe_del_confirmar_no_tumba_la_pasada(self):
        # Si el proceso del confirmar se cierra el pipe (BrokenPipeError), `_lanzar_b9` lo captura,
        # registra el motivo y devuelve False; el estado no queda marcado y la pasada siguiente reintenta.
        est = {}

        def lanzar_roto(motor):
            raise BrokenPipeError("el confirmar cerró el pipe de entrada")

        resultado = self.vg._lanzar_b9(est, "seed-vc", "seed-vc", lanzar=lanzar_roto)
        self.assertFalse(resultado)
        self.assertNotIn("seed-vc", est.get("reinstalaciones", {}))

    def test_brida_avisa_si_se_contradice_y_lo_retira_al_cuadrar(self):
        from gestor_modelos import cuadre
        distinto = {"estado": "distinto", "sin_leer": [],
                    "diferencias": [{"que": "memoria_para_modelos", "cifras": {"capacidad": 92.8, "rendimiento": 120.0}}]}
        est = {}
        with mock.patch.object(self.vg, "notificar"):
            for resultado, avisa in ((distinto, True), ({**distinto, "estado": "sin_leer", "diferencias": [], "sin_leer": ["uso"]}, True),
                                     ({**distinto, "estado": "cuadra", "diferencias": []}, False)):
                with mock.patch.object(cuadre, "comprobar", return_value=resultado) as comprobar:
                    est["cifras_miradas"] = 0
                    self.vg.vigilar_cifras(est)
                    self.vg.vigilar_cifras(est)   # hasta dentro de media hora no se vuelve a mirar
                self.assertEqual((comprobar.call_count, "cifras" in est["avisos"]), (1, avisa), resultado["estado"])
            with mock.patch.object(cuadre, "comprobar", return_value=distinto):
                est["cifras_miradas"] = 0
                self.vg.vigilar_cifras(est)
        self.assertIn("92,8 y 120", est["avisos"]["cifras"]["texto"])


if __name__ == "__main__":
    unittest.main()