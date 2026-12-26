"""Un motor no se queda sin padre: se para el que lo arrancó de las tres maneras que hay y no queda ni él ni sus hijos."""
import contextlib
import os
import signal
import subprocess
import sys
import tempfile
import time
import unittest
from unittest import mock

from gestor_modelos import atado

PAQUETE = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
# El motor es una shell con su propio hijo, que es lo que hacen los de verdad; ignora TERM si se le pide.
MOTOR = "{trampa} /bin/sleep 60 & echo $$ $!; wait"
# Uno que atiende a TERM y deja detrás a un hijo que no, y a otro que se fue a su propia sesión y ya no es cosa suya.
MOTOR_CON_HIJO_SORDO = (f"'{sys.executable}' -c 'import signal, time; signal.signal(signal.SIGTERM, signal.SIG_IGN); time.sleep(60)' & "
                        "sordo=$!; "
                        f"'{sys.executable}' -c 'import os, time; os.setsid(); time.sleep(60)' & "
                        "aparte=$!; /bin/sleep 0.4; echo $$ $sordo $aparte; wait")
PADRE = """
import os, subprocess, sys, time
from gestor_modelos import atado
def arranca():
    return atado.atar(subprocess.Popen(["/bin/sh", "-c", sys.argv[1]], start_new_session=sys.argv[3] == "encabeza")).pid
arranca()          # quien lo arranca puede quedarse solo con el PID; atado.atar ya esperó al vigía
print("listo", flush=True)
time.sleep(float(sys.argv[2]))
os._exit(0)        # así salen los servicios de Brida cuando nadie los usa
"""


def _en_pie(pid: int) -> bool:
    return subprocess.run(["/bin/ps", "-p", str(pid), "-o", "stat="], capture_output=True, text=True).stdout.strip()[:1] not in ("", "Z")


class TestAtado(unittest.TestCase):
    def test_soltar_vigia_recoge_el_proceso_hijo(self):
        vigia = mock.Mock()
        vigia.stdin = mock.Mock()
        vigia.stdout = None
        atado._vigias[123456] = (vigia, mock.Mock())
        atado._soltar(123456)
        vigia.stdin.close.assert_called_once_with()
        vigia.wait.assert_called_once_with()

    def _padre(self, *, dura=60.0, trampa="", motor=MOTOR, encabeza=True):
        padre = subprocess.Popen([sys.executable, "-B", "-c", PADRE, motor.replace("{trampa}", trampa), str(dura),
                                  "encabeza" if encabeza else "con el grupo de su padre"], stdout=subprocess.PIPE,
                                 text=True, env={**os.environ, "PYTHONPATH": PAQUETE})
        self.addCleanup(padre.stdout.close)
        self.addCleanup(padre.wait)
        self.addCleanup(padre.kill)
        lineas = [padre.stdout.readline().split(), padre.stdout.readline().split()]
        pids = [int(p) for p in next(x for x in lineas if x != ["listo"])]
        for pid in pids:
            self.addCleanup(self._mata, pid)
        self.assertTrue(all(map(_en_pie, pids)))
        return padre, pids

    def _mata(self, pid):
        if _en_pie(pid):
            with contextlib.suppress(OSError):
                os.kill(pid, signal.SIGKILL)

    def _no_queda(self, pids, plazo=6):
        limite = time.monotonic() + plazo
        while any(map(_en_pie, pids)) and time.monotonic() < limite:
            time.sleep(0.05)
        self.assertEqual([p for p in pids if _en_pie(p)], [])

    def test_muere_con_kill_9_con_term_y_al_salir_sin_cerrarlo(self):
        for senal in (signal.SIGKILL, signal.SIGTERM):
            with self.subTest(senal=senal.name):
                padre, pids = self._padre()
                os.kill(padre.pid, senal)
                self._no_queda(pids)
        with self.subTest(senal="_exit"):
            _, pids = self._padre(dura=0.3)
            self._no_queda(pids)

    def test_el_que_no_atiende_a_term_se_para_igual(self):
        padre, pids = self._padre(trampa='trap "" TERM;')
        padre.kill()
        self._no_queda(pids, plazo=18)

    def test_no_quedan_sus_hijos_aunque_el_acabe_antes_y_no_se_toca_al_que_va_por_su_cuenta(self):
        """Encabece su grupo, como los del gestor, o comparta el de quien lo arranca, como los de los adaptadores."""
        casos = [self._padre(motor=MOTOR_CON_HIJO_SORDO, encabeza=encabeza) for encabeza in (True, False)]
        for padre, _ in casos:
            padre.kill()
        for _, (motor, sordo, aparte) in casos:
            self._no_queda([motor], plazo=6)
            self._no_queda([sordo], plazo=18)
            self.assertTrue(_en_pie(aparte))

    def test_un_numero_de_proceso_reutilizado_no_es_el_suyo(self):
        """Un `ps` que, desde que se le dice, da otra hora de inicio: es lo que se ve cuando el número ya es de otro."""
        with tempfile.TemporaryDirectory() as carpeta:
            ps, otro, guion = (os.path.join(carpeta, n) for n in ("ps", "otro", "vigia.sh"))
            with open(ps, "w", encoding="utf-8") as f:
                f.write(f'#!/bin/sh\nif [ -e "{otro}" ]; then /bin/ps "$@" | /usr/bin/sed "s/20[0-9][0-9] *$/1999/"; else /bin/ps "$@"; fi\n')
            os.chmod(ps, 0o755)
            with open(atado.VIGIA, encoding="utf-8") as f:
                original = f.read()
            self.assertIn("PATH=/usr/bin:/bin", original)
            with open(guion, "w", encoding="utf-8") as f:
                f.write(original.replace("PATH=/usr/bin:/bin", f"PATH={carpeta}:/usr/bin:/bin"))
            for reutilizado in (True, False):
                with self.subTest(reutilizado=reutilizado):
                    proceso = subprocess.Popen(["/bin/sleep", "60"], start_new_session=True)
                    self.addCleanup(proceso.wait)
                    self.addCleanup(proceso.kill)
                    vigia = subprocess.Popen(["/bin/sh", guion, str(proceso.pid)], stdin=subprocess.PIPE,
                                             stdout=subprocess.PIPE, text=True, start_new_session=True)
                    self.assertEqual(vigia.stdout.readline(), "listo\n", "el vigía no avisó de que ya vigilaba")
                    if reutilizado:
                        open(otro, "w").close()
                    vigia.stdin.close()
                    vigia.wait()
                    vigia.stdout.close()
                    self.assertEqual(proceso.poll() is None, reutilizado)
                    if reutilizado:
                        os.unlink(otro)

    def test_un_motor_que_acaba_no_deja_vigias(self):
        hijo = atado.atar(subprocess.Popen(["/bin/sleep", "0.2"], start_new_session=True))
        vigia = atado._vigias[hijo.pid][0]
        hijo.wait()
        from gestor_modelos.servidor import carga_motor
        with mock.patch.object(carga_motor, "avisar_cambio_de_modelo"):
            carga_motor.CargaMotorMixin()._olvidar_backend()   # el gestor sigue abierto sin modelo
        self.assertNotIn(hijo.pid, atado._vigias)
        self.assertIsNotNone(vigia.returncode, "al soltarlo ya se recogió el vigía; no queda zombi")
        self.assertEqual(vigia.wait(), 0)

    def test_atarlo_dos_veces_no_lo_para(self):
        hijo = subprocess.Popen(["/bin/sleep", "60"], start_new_session=True)
        self.addCleanup(hijo.wait)
        self.addCleanup(hijo.kill)
        atado.atar(hijo)
        vigia = atado._vigias[hijo.pid][0]
        atado.atar(hijo)
        self.assertIsNone(hijo.poll())
        self.assertIs(atado._vigias[hijo.pid][0], vigia)
        hijo.kill()
        hijo.wait()
        atado._vigias.pop(hijo.pid)[0].communicate()
