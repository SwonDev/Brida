"""Pruebas del lanzador de megakernel-zoo: el bloqueo por síntomas, la detección de un reinicio con el motor en
marcha y que el ruido normal de MLX no cuente como síntoma. Todo en una carpeta temporal: no toca el runtime real
ni arranca nada."""
from __future__ import annotations

import importlib
import json
import os
import shutil
import sys
import tempfile
import time
import unittest
from unittest import mock

from pathlib import Path

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos import rutas


class TestLanzadorMegakernel(unittest.TestCase):
    def setUp(self):
        self.lz = importlib.import_module("gestor_modelos.lanzador_megakernel")
        self.dir = tempfile.mkdtemp(prefix="megakernel-", dir=rutas.NVME_PRUEBAS)
        self.addCleanup(shutil.rmtree, self.dir, True)
        self.antes = (self.lz.RAIZ_RT, self.lz.SINTOMAS, self.lz.EN_MARCHA, self.lz.retirar_huerfanos)
        self.lz.RAIZ_RT = self.dir
        self.lz.SINTOMAS = f"{self.dir}/.sintomas.json"
        self.lz.EN_MARCHA = f"{self.dir}/.en-marcha.json"
        self.lz.retirar_huerfanos = lambda: None
        os.symlink("c-95e315c", f"{self.dir}/actual")

    def tearDown(self):
        self.lz.RAIZ_RT, self.lz.SINTOMAS, self.lz.EN_MARCHA, self.lz.retirar_huerfanos = self.antes

    def test_sin_marcas_no_hay_bloqueo(self):
        self.assertEqual(self.lz.comprobar_bloqueo(), "")

    def test_reinicio_con_el_motor_en_marcha_lo_bloquea(self):
        with open(self.lz.EN_MARCHA, "w") as f:
            json.dump({"fecha": "ayer", "arranque_mac": 1}, f)   # arrancó antes del arranque actual del Mac
        self.assertIn("se reinició", self.lz.comprobar_bloqueo())
        self.assertTrue(os.path.exists(self.lz.SINTOMAS))
        self.assertFalse(os.path.lexists(f"{self.dir}/actual"))   # se retira el enlace, no la instalación
        self.assertEqual(json.load(open(self.lz.SINTOMAS))["actual_antes"], "c-95e315c")
        self.assertIn("síntomas", self.lz.comprobar_bloqueo())   # y sigue bloqueado en el siguiente intento

    def test_marca_del_mismo_arranque_es_un_lanzador_muerto(self):
        with open(self.lz.EN_MARCHA, "w") as f:
            json.dump({"fecha": "hoy", "arranque_mac": self.lz._arranque_del_mac()}, f)
        self.assertEqual(self.lz.comprobar_bloqueo(), "")
        self.assertFalse(os.path.exists(self.lz.EN_MARCHA))
        self.assertFalse(os.path.exists(self.lz.SINTOMAS))

    def _ps_falso(self, tabla: bytes) -> str:
        """Un `ps` sintético al principio del PATH: la prueba no depende de los procesos vivos de la máquina."""
        carpeta = tempfile.mkdtemp(prefix="ps-", dir=self.dir)
        with open(os.path.join(carpeta, "tabla"), "wb") as f:
            f.write(tabla)
        ruta = os.path.join(carpeta, "ps")
        with open(ruta, "w", encoding="utf-8") as f:
            f.write('#!/bin/sh\nexec /bin/cat "$(dirname "$0")/tabla"\n')
        os.chmod(ruta, 0o755)
        return carpeta

    def test_ve_los_servidores_de_modelos_vivos(self):
        tabla = (b"  919191 /bin/sleep 30\n"   # no es servidor: no cuenta
                 b"  4242 /x/AI/runtimes/llamacpp/actual/llama-server --port 8080\n"
                 b"  4243 /x/Python -P -m mtplx.server.openai --port 8811\n")
        carpeta = self._ps_falso(tabla)
        with mock.patch.dict(os.environ, {"PATH": f"{carpeta}:{os.environ['PATH']}"}):
            servidores = self.lz.otros_servidores()
        self.assertFalse(any("pid 919191:" in o for o in servidores))
        self.assertIn("pid 4242: llama-server", servidores)
        self.assertIn("pid 4243: mtplx.server", servidores)
        self.assertTrue(self.lz._SERVIDOR.search("/x/Python -P -m mtplx.server.openai --port 8811"))
        self.assertTrue(self.lz._SERVIDOR.search("/AI/runtimes/ollama/actual/ollama serve"))
        self.assertFalse(self.lz._SERVIDOR.search("/x/Python /Users/u/.embeddinggemma/servidor.py --port 8737"))

    def test_otros_servidores_tolera_una_orden_con_bytes_que_no_son_utf8(self):
        # `ps` devuelve las órdenes como bytes: un proceso con un nombre Latin-1 no puede tumbar el lanzador.
        tabla = (b"  4244 /x/caf\xe9/llama-server --port 8081\n"
                 b"  4245 /x/Python -P -m mtplx.server.openai --port 8812\n")
        carpeta = self._ps_falso(tabla)
        with mock.patch.dict(os.environ, {"PATH": f"{carpeta}:{os.environ['PATH']}"}):
            servidores = self.lz.otros_servidores()
        self.assertIn("pid 4244: llama-server", servidores)
        self.assertIn("pid 4245: mtplx.server", servidores)

    def test_patron_de_sintomas(self):
        si = ["kernel: (AGX) GPU Restart reason: 0x3", "Execution of the command buffer was aborted due to an error "
              "during execution. Caused GPU Timeout Error (00000002:kIOGPUCommandBufferCallbackErrorTimeout)",
              "[METAL] Command buffer execution failed: Impacting Interactivity", "panic: watchdog timeout: no checkins"]
        no = ["kernel: (IOGPUFamily) virtual IOReturn IOGPUCommandDescriptor::prepare(uint32_t) <Python>: "
              "preparedBytes != requiredBytes", "[tope-wired] pedido 108.0 GB, aplicado 40.0 GB",
              "MKSERVE serving inkling-2-mini on http://127.0.0.1:8890"]
        for linea in si:
            self.assertTrue(self.lz.SINTOMA.search(linea), linea)
        for linea in no:
            self.assertFalse(self.lz.SINTOMA.search(linea), linea)


FALSO = """#!/bin/bash
# mkserve falso: un motor que ignora SIGTERM y un frontal normal, como hijos (sin cargar nada)
# Plazo propio (120 s): los hijos mueren solos aunque maten a la prueba con SIGKILL.
bash -c 'trap "" TERM; n=0; while [ $n -lt 120 ]; do sleep 1; n=$((n+1)); done' &
sleep 120 &
printf '%s\n' "$@" > "$(dirname "$0")/orden.txt"; env > "$(dirname "$0")/entorno.txt"
echo "MKSERVE serving prueba"
SINTOMA_AQUI
wait
"""


class TestLanzadorProcesos(unittest.TestCase):
    """El lanzador de verdad con un mkserve falso: nada queda vivo al pararlo, un síntoma lo bloquea y la cabecera
    de `log stream` (que repite el predicado) no lo bloquea."""

    def _esperar(self, condicion, timeout: float, intervalo: float = 0.1) -> bool:
        """Espera a una CONDICIÓN con tope: la carga de la batería no debe cambiar el resultado de la prueba."""
        fin = time.monotonic() + timeout
        while time.monotonic() < fin:
            if condicion():
                return True
            time.sleep(intervalo)
        return False

    def _lanzar(self, sintoma: str = ""):
        import subprocess
        d = tempfile.mkdtemp(prefix="megakernel-proc-", dir=rutas.NVME_PRUEBAS)
        self.addCleanup(shutil.rmtree, d, True)
        falso = f"{d}/python"
        with open(falso, "w") as f:
            # El lanzador da al motor un entorno nuevo, así que el síntoma va escrito en el propio guion.
            f.write(FALSO.replace("SINTOMA_AQUI", f'sleep 1; echo "{sintoma}"' if sintoma else ""))
        os.chmod(falso, 0o755)
        os.symlink("c-x", f"{d}/actual")
        codigo = ("import sys; sys.path.insert(0, sys.argv[1]); from gestor_modelos import lanzador_megakernel as lz; "
                  "d = sys.argv[2]; lz.MAX_WIRED_PREVIO_GIB = 10 ** 6; lz.otros_servidores = lambda: []; lz._raiz_datos_oficial = lambda: d; lz.RAIZ_RT = d; lz.NVME = d; "
                  "lz.SINTOMAS = d + '/.sintomas.json'; lz.EN_MARCHA = d + '/.en-marcha.json'; "
                  "sys.exit(lz.main(['--python', d + '/python', '--raiz', d, '--puerto', '1', '--modelo-dir', d, "
                  "'--id', 'prueba']))")
        proc = subprocess.Popen([sys.executable, "-c", codigo, LIB, d],
                                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True,
                                env={**os.environ, "BRIDA_CLAVE_MOTOR": "clave-de-prueba"})
        self._procs = [*getattr(self, "_procs", []), proc]
        self.assertTrue(self._esperar(lambda: os.path.exists(f"{d}/.en-marcha.json"), 10),
                        "el lanzador no escribió .en-marcha.json")
        # Antes un `sleep(1.5)` daba por hecho que el vigía y los hijos del mkserve falso ya estaban ahí. Con la
        # batería completa cargada pueden tardar más: se espera a lo que la prueba comprueba, no a un reloj.
        self.assertTrue(self._esperar(lambda: len(self._vivos(proc.pid)) >= 4, 10),
                        "no aparecieron los 4 procesos del grupo (lanzador, falso, sus dos hijos y el vigía)")
        return proc, d

    def tearDown(self):
        import signal
        import subprocess
        for proc in getattr(self, "_procs", []):
            try:
                os.killpg(proc.pid, signal.SIGKILL)
            except OSError:
                pass
            try:
                proc.wait()   # recoger al lanzador: los zombis ensucian la prueba siguiente
            except OSError:
                pass

    def _vivos(self, grupo):
        from gestor_modelos.tabla_procesos import salida_ps
        return salida_ps(["pgrep", "-g", str(grupo)]).split()

    def test_sigterm_al_lanzador_no_deja_nada_vivo(self):
        import signal
        proc, d = self._lanzar()
        self.assertGreaterEqual(len(self._vivos(proc.pid)), 4)   # lanzador, falso, sus dos hijos y el vigía
        self.assertFalse(os.path.exists(f"{d}/.sintomas.json"))  # la cabecera del vigía no bloquea
        self.assertTrue(self._esperar(lambda: os.path.exists(f"{d}/entorno.txt"), 10))
        self.assertIn("--api-key\nclave-de-prueba\n", Path(d, "orden.txt").read_text())   # exige la clave de Brida
        self.assertNotIn("BRIDA_CLAVE_MOTOR", Path(d, "entorno.txt").read_text())
        os.kill(proc.pid, signal.SIGTERM)                        # como lo para el gestor: solo al lanzador
        self.assertTrue(self._esperar(lambda: proc.poll() is not None, 25), "el lanzador no terminó al pararlo")
        self.assertTrue(self._esperar(lambda: not self._vivos(proc.pid), 10),
                        f"quedaron procesos vivos: {self._vivos(proc.pid)}")
        self.assertFalse(os.path.exists(f"{d}/.en-marcha.json"))

    def test_sintoma_en_la_salida_bloquea_y_para(self):
        proc, d = self._lanzar("[METAL] Command buffer execution failed: Caused GPU Timeout Error")
        self.assertTrue(self._esperar(lambda: proc.poll() is not None, 30), "el lanzador no paró ante el síntoma")
        self.assertTrue(self._esperar(lambda: not self._vivos(proc.pid), 10),
                        f"quedaron procesos vivos: {self._vivos(proc.pid)}")
        self.assertEqual(proc.returncode, 3)
        self.assertEqual(self._vivos(proc.pid), [])
        self.assertTrue(os.path.exists(f"{d}/.sintomas.json"))
        self.assertFalse(os.path.lexists(f"{d}/actual"))


if __name__ == "__main__":
    unittest.main()
