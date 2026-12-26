"""Vueltas atrás de `motor instalar` (versión anterior de un motor) y `actualizar-modelo` (revisión anterior de un
modelo), en el estado aislado y con dobles de la prueba de humo y de `alta.actualizar`. La de `limpieza` está en
test_limpieza."""
from __future__ import annotations

import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

INTERNO = os.environ.get("GESTOR_TEST_INTERNO") == "1"
import re
from pathlib import Path

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos import firmas, rutas  # noqa: E402
from gestor_modelos.pruebas import _firma_clave  # noqa: E402
from gestor_modelos.pruebas import _parches_motores as parches_motores


def _registrar_clave(caso):
    caso._tmpfirma = tempfile.mkdtemp(prefix="firma-prueba-", dir=os.environ["GESTOR_PRUEBA"])
    caso.addCleanup(shutil.rmtree, caso._tmpfirma, True)
    _firma_clave.limpiar_estado(firmas, rutas)
    caso.clave = _firma_clave.Clave(caso._tmpfirma)
    _firma_clave.registrar(firmas, caso.clave)
    caso.addCleanup(_firma_clave.limpiar_estado, firmas, rutas)


def _firmar(caso, accion, huella):
    return _firma_clave.confirmacion(firmas, caso.clave, accion, huella)


class TestEnSubproceso(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_en_subproceso(self):
        # La raíz y la biblioteca temporal viven bajo el aislamiento de pruebas (BRIDA_TMP), no bajo el volumen
        # de modelos: la prueba corre igual con o sin él montado.
        os.makedirs(rutas.NVME_PRUEBAS, exist_ok=True)
        caja = tempfile.mkdtemp(prefix="gestor-rev-", dir=rutas.NVME_PRUEBAS)
        nvme_prueba = os.path.join(caja, "nvme")
        os.makedirs(nvme_prueba, exist_ok=True)
        try:
            r = subprocess.run([sys.executable, "-m", "unittest", "gestor_modelos.pruebas.test_reversibles", "-v"], cwd=LIB,
                               capture_output=True, text=True,
                               env={**os.environ, "GESTOR_PRUEBA": caja,
                                    "GESTOR_TEST_INTERNO": "1", "GESTOR_PRUEBA_RAIZ": nvme_prueba,
                                    "PYTHONDONTWRITEBYTECODE": "1"})
        finally:
            shutil.rmtree(caja, ignore_errors=True)
        self.assertEqual(r.returncode, 0, r.stdout[-3000:] + r.stderr[-3000:])

        # Cuenta los tests internos del subproceso; 0 ejecutados es fallo.
        m_ran = re.search(r"^Ran (\d+) tests?", r.stderr, re.MULTILINE)
        m_omit = re.search(r"skipped=(\d+)", r.stderr)
        ran = int(m_ran.group(1)) if m_ran else 0
        omitidos = int(m_omit.group(1)) if m_omit else 0
        self.assertGreater(ran - omitidos, 0, f"el subproceso no ejecutó ningún test: {r.stderr[-2000:]}")
        print(f"INTERNO: Ran {ran} tests (omitidos={omitidos})")


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestMotor(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import motores, reversibles, rutas, trabajos, util
        if not rutas.aislado():
            raise AssertionError("prueba sin GESTOR_PRUEBA")
        _registrar_clave(self)
        self.m, self.r, self.rutas, self.tm, self.util = motores, reversibles, rutas, trabajos, util
        self.raiz = tempfile.mkdtemp(prefix="rt-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(shutil.rmtree, self.raiz, True)
        reg = {"falso": {"nombre": "Falso", "gestion": "registro", "clase": "motor", "binario": ".venv/bin/python"}}
        for objetivo, nombre, valor in ((rutas, "RUNTIMES", self.raiz), (motores, "registro", lambda: reg)):
            p = parches_motores.parchear(objetivo, nombre, valor)
            p.start()
            self.addCleanup(p.stop)
        base = os.path.join(self.raiz, "falso")
        for v in ("1.0", "2.0"):
            os.makedirs(os.path.join(base, v, ".venv", "bin"))
            open(os.path.join(base, v, ".venv", "bin", "python"), "w").close()
        os.symlink("2.0", os.path.join(base, "actual"))
        os.symlink("1.0", os.path.join(base, "anterior"))
        util.guardar_json(motores.INSTALADOS, {"falso": {"version": "2.0", "versiones": ["1.0", "2.0"]}})
        self.base = base

    def test_prepara_confirma_prueba_y_cambia(self):
        prep = self.r.motor_revertir({"version_contrato": 1, "motor": "falso"})
        self.assertEqual((prep["estado"], prep["de"], prep["a"]), ("preparado", "2.0", "1.0"))
        self.assertEqual(self.r.motor_revertir({"version_contrato": 1, "motor": "falso", "confirmacion": {
            "confirmado": True, "huella": "otra"}})["error"]["codigo"], "confirmacion")
        sal = self.r.motor_revertir({"version_contrato": 1, "motor": "falso", "confirmacion": _firmar(
            self, "motor.revertir", prep["confirmacion"]["huella"])}, lanzar=lambda j: None)
        self.assertEqual(sal["estado"], "aceptado")
        probados = []
        self.r.ejecutar_trabajo(sal["job_id"], probar=lambda i, b: probados.append(b) or ("ok", "probado"))
        self.assertEqual(self.r.estado(sal["job_id"])["estado"], "completado")
        self.assertTrue(probados[0].endswith("/1.0/.venv/bin/python"))           # se probó la ANTERIOR
        self.assertEqual((os.readlink(os.path.join(self.base, "actual")), os.readlink(os.path.join(self.base, "anterior"))),
                         ("1.0", "2.0"))
        self.assertEqual(self.util.leer_json(self.m.INSTALADOS, {})["falso"]["version"], "1.0")

    def test_si_la_anterior_no_pasa_no_cambia_nada(self):
        prep = self.r.motor_preparar("falso")
        sal = self.r.motor_revertir({"version_contrato": 1, "motor": "falso", "confirmacion": _firmar(
            self, "motor.revertir", prep["confirmacion"]["huella"])}, lanzar=lambda j: None)
        self.r.ejecutar_trabajo(sal["job_id"], probar=lambda i, b: ("fallo", "no arranca"))
        e = self.r.estado(sal["job_id"])
        self.assertEqual(e["estado"], "fallido")
        self.assertIn("se queda 2.0", e["error"]["mensaje"])
        self.assertEqual(os.readlink(os.path.join(self.base, "actual")), "2.0")

    def test_sin_anterior_no_disponible(self):
        os.unlink(os.path.join(self.base, "anterior"))
        self.assertEqual(self.r.motor_preparar("falso")["estado"], "no_disponible")


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestActualizacion(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import reversibles, rutas, util
        if not rutas.aislado():
            raise AssertionError("prueba sin GESTOR_PRUEBA")
        _registrar_clave(self)
        self.r, self.rutas, self.util = reversibles, rutas, util
        self.repo = f"prueba-rev/m{os.getpid()}"
        # HF_HUB apunta al volumen por defecto; la prueba lo pone dentro de su sandbox (bajo GESTOR_PRUEBA)
        # para no escribir fuera de él, con o sin el volumen de modelos montado.
        raiz_hf = tempfile.mkdtemp(prefix="hf-", dir=os.environ["GESTOR_PRUEBA"])
        self.addCleanup(shutil.rmtree, raiz_hf, True)
        parche_hf = mock.patch.object(rutas, "HF_HUB", raiz_hf)
        parche_hf.start()
        self.addCleanup(parche_hf.stop)
        raiz = os.path.join(rutas.HF_HUB, "models--" + self.repo.replace("/", "--"))
        self.addCleanup(shutil.rmtree, raiz, True)
        self.viejo, self.nuevo = "a" * 40, "b" * 40
        os.makedirs(os.path.join(raiz, "snapshots", self.viejo))
        util.guardar_json(rutas.OVERRIDES, {"modelo-x": {"motor_elegido": "mlx", "origen_descarga": {
            "repo": self.repo, "commit": self.nuevo, "anterior": self.viejo}}})

    def test_vuelve_a_la_revision_anterior_tras_probarla(self):
        prep = self.r.actualizacion_revertir({"version_contrato": 1, "modelo_id": "modelo-x"})
        self.assertEqual((prep["estado"], prep["de"], prep["a"]), ("preparado", self.nuevo, self.viejo))
        sal = self.r.actualizacion_revertir({"version_contrato": 1, "modelo_id": "modelo-x", "confirmacion": _firmar(
            self, "actualizar_modelo.revertir", prep["confirmacion"]["huella"])}, lanzar=lambda j: None)
        llamadas = []
        self.r.ejecutar_trabajo(sal["job_id"], actualizar=lambda *a, **k: llamadas.append(a) or {"estado": "ok", "detalle": "ok"})
        self.assertEqual(self.r.estado(sal["job_id"])["estado"], "completado")
        self.assertEqual((llamadas[0][0], llamadas[0][1], llamadas[0][2]), ("modelo-x", self.repo, self.viejo))
        sal2 = self.r.actualizacion_revertir({"version_contrato": 1, "modelo_id": "modelo-x", "confirmacion": _firmar(
            self, "actualizar_modelo.revertir", prep["confirmacion"]["huella"])}, lanzar=lambda j: None)
        self.r.ejecutar_trabajo(sal2["job_id"], actualizar=lambda *a, **k: {"estado": "fallo", "detalle": "no pasó"})
        self.assertEqual(self.r.estado(sal2["job_id"])["estado"], "fallido")

    def test_sin_la_revision_anterior_en_disco(self):
        shutil.rmtree(os.path.join(self.rutas.HF_HUB, "models--" + self.repo.replace("/", "--"), "snapshots", self.viejo))
        self.assertEqual(self.r.actualizacion_preparar("modelo-x")["estado"], "no_disponible")
        self.assertEqual(self.r.actualizacion_preparar("../x")["estado"], "error")

    def test_firma_conoce_las_acciones_nuevas(self):
        from gestor_modelos import firmas
        self.assertTrue({"motor.revertir", "actualizar_modelo.revertir", "limpieza.restaurar"} <= set(firmas.ACCIONES))


if __name__ == "__main__":
    unittest.main()
