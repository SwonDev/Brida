"""El gestor no sale dejando vivo al backend: espera a que muera tras el SIGTERM y escala si no muere.

`_parar_con_plazo` (la parada de emergencia cuando una carga retiene el cerrojo) manda SIGTERM al
backend y antes volvía sin esperar: el backend podía seguir vivo cuando el gestor ya había salido.
Estas pruebas usan un hijo real que tarda en salir o que ignora el primer SIGTERM, y un doble de
gestor cuyo `parar_todo` se queda bloqueado para entrar por ese camino.
"""
from __future__ import annotations

import os
import runpy
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from pathlib import Path

LIB = Path(os.environ.get("GESTOR_LIB") or Path(__file__).resolve().parents[2])
SERVIDOR = LIB / "bin" / "mcode-servidor"
PERMITIDAS = {
    "PATH", "HOME", "TMPDIR", "BRIDA_TMP", "BRIDA_DATA_ROOT", "GESTOR_PRUEBA",
    "GESTOR_PRUEBA_RAIZ", "GESTOR_LIB", "PYTHONPATH", "PYTHONDONTWRITEBYTECODE",
    "PYTHONHASHSEED", "LANG", "LC_ALL", "USER", "LOGNAME", "SHELL",
}


def _entorno():
    return {k: v for k, v in os.environ.items() if k in PERMITIDAS}


class _GestorColgado:
    """Doble de gestor: `parar_todo` espera ante el cerrojo para que salte el SIGTERM de emergencia."""

    backend_externo = False

    def __init__(self, pid):
        self.backend_pid = pid
        self.suelto = threading.Event()

    def parar_todo(self):
        self.suelto.wait()


@unittest.skipUnless(SERVIDOR.is_file(), "requiere mcode-servidor en el árbol del borrador o del paquete")
class ParadaNoDejaVivoAlBackend(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.modulo = runpy.run_path(str(SERVIDOR), run_name="mcode_parada_espera_prueba")

    def setUp(self):
        self.raiz = Path(tempfile.mkdtemp(prefix="parada-gestor-"))
        self.addCleanup(shutil.rmtree, self.raiz, ignore_errors=True)

    def _hijo(self, codigo):
        hijo = subprocess.Popen(
            [sys.executable, "-B", "-c", codigo], cwd=str(LIB), env=_entorno(),
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, start_new_session=True,
        )
        self.addCleanup(self._matar, hijo)
        listo = hijo.stdout.readline()
        if listo != "listo\n":
            detalle = hijo.stderr.read() if hijo.poll() is not None else ""
            self.fail(f"el backend simulado no quedó preparado: {listo!r} {detalle!r}")
        return hijo

    @staticmethod
    def _matar(hijo):
        if hijo.poll() is None:
            hijo.kill()
        hijo.wait()
        for tubo in (hijo.stdout, hijo.stderr):
            if tubo is not None:
                tubo.close()

    def _sale_pronto(self, hijo):
        """`_parar_con_plazo` ya esperó a que muriera y lo recogió: `poll()` lo confirma sin otro reloj."""
        self.assertIsNotNone(hijo.poll(), "el backend simulado siguió vivo tras volver _parar_con_plazo")

    def test_no_vuelve_hasta_que_muere_el_backend(self):
        tarde = self.raiz / "termino-tarde"
        codigo = "\n".join((
            "import signal, sys, time",
            "salir = False",
            "def terminar(_senal, _marco):",
            "    global salir",
            "    salir = True",
            "signal.signal(signal.SIGTERM, terminar)",
            "print('listo', flush=True)",
            "while not salir: time.sleep(0.01)",
            "time.sleep(0.5)",
            f"open({str(tarde)!r}, 'w', encoding='utf-8').write('tarde')",
            "sys.exit(0)",
        ))
        hijo = self._hijo(codigo)
        gestor = _GestorColgado(hijo.pid)
        inicio = time.monotonic()
        self.modulo["_parar_con_plazo"](gestor, plazo=0.05)
        transcurrido = time.monotonic() - inicio
        gestor.suelto.set()
        self.assertGreaterEqual(transcurrido, 0.4, "volvió antes de que el backend terminara de salir")
        self.assertTrue(tarde.is_file(), "el backend no había terminado cuando volvió _parar_con_plazo")
        self._sale_pronto(hijo)

    def test_escala_al_segundo_sigterm_si_el_primero_no_mata(self):
        veces = self.raiz / "term"
        codigo = "\n".join((
            "import signal, time",
            "cuenta = 0",
            "def terminar(_senal, _marco):",
            "    global cuenta",
            "    cuenta += 1",
            f"    with open({str(veces)!r}, 'a', encoding='utf-8') as fh: fh.write(str(cuenta) + chr(10))",
            "    if cuenta >= 2:",
            "        raise SystemExit(0)",
            "signal.signal(signal.SIGTERM, terminar)",
            "print('listo', flush=True)",
            "while True: time.sleep(0.02)",
        ))
        hijo = self._hijo(codigo)
        gestor = _GestorColgado(hijo.pid)
        inicio = time.monotonic()
        self.modulo["_parar_con_plazo"](gestor, plazo=0.05)
        transcurrido = time.monotonic() - inicio
        gestor.suelto.set()
        self.assertGreaterEqual(transcurrido, 2.5, "el segundo SIGTERM salió antes de agotar la espera del primero")
        self.assertEqual(veces.read_text(encoding="utf-8").split(), ["1", "2"], "el backend no recibió los dos SIGTERM")
        self._sale_pronto(hijo)


if __name__ == "__main__":
    unittest.main()
