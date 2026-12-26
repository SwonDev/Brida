"""La consulta de la GPU no puede volver a tumbar WindowServer: `system_profiler SPDisplaysDataType` se llama como
mucho una vez cada 10 minutos por arranque en toda la máquina, aunque cada proceso tenga su HOME aislado, y con
`BRIDA_HARDWARE_GPU` no se llama nunca.

    python3.12 -m unittest gestor_modelos.pruebas.test_hardware_gpu -v

El `system_profiler` es uno falso, primero en el PATH, que anota cada llamada; la caché va a una carpeta temporal.
"""
from __future__ import annotations

import os
import subprocess
import sys
import tempfile
import unittest
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)

from gestor_modelos import hardware  # noqa: E402

FALSO = """#!/bin/sh
echo x >> "$CUENTA_LLAMADAS"
sleep 0.2
echo '{"SPDisplaysDataType": [{"sppci_cores": "38", "spdisplays_mtlgpufamilysupport": "spdisplays_metal4"}]}'
"""
CONSULTA = "from gestor_modelos import hardware; print(hardware._gpu())"


class LimitadorGpu(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        base = self.tmp.name
        os.makedirs(os.path.join(base, "bin"))
        falso = os.path.join(base, "bin", "system_profiler")
        with open(falso, "w", encoding="utf-8") as f:
            f.write(FALSO)
        os.chmod(falso, 0o755)
        self.cuenta = os.path.join(base, "llamadas")
        entorno = {k: v for k, v in os.environ.items() if k != hardware.GPU_FIJA}
        entorno.update(PATH=f"{base}/bin:{os.environ.get('PATH', '/usr/bin:/bin')}", PYTHONPATH=LIB,
                       CUENTA_LLAMADAS=self.cuenta, **{hardware.GPU_CARPETA: os.path.join(base, "cache")})
        self.entorno = entorno

    def tearDown(self):
        self.tmp.cleanup()

    def llamadas(self) -> int:
        try:
            with open(self.cuenta, encoding="utf-8") as f:
                return len(f.read().splitlines())
        except FileNotFoundError:
            return 0

    def consultar(self, n: int, extra: dict | None = None) -> list[str]:
        """`n` consultas en procesos nuevos, diez a la vez, cada una con su HOME aislado."""
        def una(i: int) -> str:
            casa = os.path.join(self.tmp.name, f"casa-{i}")
            os.makedirs(casa, exist_ok=True)
            r = subprocess.run([sys.executable, "-c", CONSULTA], env={**self.entorno, "HOME": casa, **(extra or {})},
                               capture_output=True, text=True, timeout=60)
            self.assertEqual(r.returncode, 0, r.stderr)
            return r.stdout.strip()

        with ThreadPoolExecutor(max_workers=10) as grupo:
            return list(grupo.map(una, range(n)))

    def test_cincuenta_consultas_llaman_una_sola_vez(self):
        salidas = self.consultar(50)
        self.assertEqual(set(salidas), {"(38, 'metal4')"})
        self.assertEqual(self.llamadas(), 1)

    def test_con_la_gpu_fija_no_se_llama(self):
        salidas = self.consultar(5, {hardware.GPU_FIJA: "40,metal4"})
        self.assertEqual(set(salidas), {"(40, 'metal4')"})
        self.assertEqual(self.llamadas(), 0)

    def test_la_gpu_fija_parcial(self):
        self.assertEqual(hardware._salida_fija(""), '{"SPDisplaysDataType": [{}]}')
        self.assertEqual(hardware._salida_fija(" 10 "), '{"SPDisplaysDataType": [{"sppci_cores": "10"}]}')

    def test_una_carpeta_de_otros_no_se_usa(self):
        carpeta = os.path.join(self.tmp.name, "abierta")
        os.mkdir(carpeta)
        os.chmod(carpeta, 0o777)
        salidas = self.consultar(3, {hardware.GPU_CARPETA: carpeta})
        self.assertEqual(set(salidas), {"(None, None)"})
        self.assertEqual(self.llamadas(), 0)


if __name__ == "__main__":
    unittest.main()
