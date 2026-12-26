"""Resumen de Autopiloto para la barra.

Dos garantías: (1) los 20 planes del resumen se eligen por fecha de modificación, no por nombre
(el `plan_id` es aleatorio); (2) un plan solo cuenta como vigente con huella y sin caducar. La
integración usa un subproceso con `BRIDA_CONFIG_DIR` y `raices.json`: la raíz de estado es la
configurada, no una ruta fija del HOME.
"""
from __future__ import annotations

import json
import os
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos import autopiloto  # noqa: E402
from gestor_modelos.pruebas import _parches_motores as parches_motores


class PlanesRecientesPorFecha(unittest.TestCase):
    def test_elige_los_20_mas_recientes_por_fecha_no_por_nombre(self):
        with tempfile.TemporaryDirectory() as tmp:
            base = time.time() - 10_000
            # El más reciente tiene el nombre que ordena primero: con orden por nombre quedaría fuera.
            for i in range(25):
                nombre = ("0" if i == 24 else "f") + f"{i:03d}.json"
                ruta = os.path.join(tmp, nombre)
                with open(ruta, "w", encoding="utf-8") as f:
                    f.write("{}")
                os.utime(ruta, (base + i, base + i))
            elegidos = autopiloto._planes_recientes(tmp)
            self.assertEqual(len(elegidos), 20)
            self.assertIn("0024.json", elegidos)
            self.assertNotIn("f000.json", elegidos)
            self.assertEqual(elegidos[-1], "0024.json")

    def test_carpeta_inexistente_devuelve_lista_vacia(self):
        self.assertEqual(autopiloto._planes_recientes("/no/existe/planes"), [])


class ResumenConRaizConfigurada(unittest.TestCase):
    """Caso de producción: `raices.json` fija `estado` fuera del HOME; el resumen la lee de ahí."""

    def _escribir_plan(self, planes: str, nombre: str, *, huella: str | None, expira_en: float,
                       firma: str | None) -> None:
        plan = {"estado": "listo", "objetivo": {"tipo": "modelo", "id": "hf:demo/x"}}
        if huella is not None:
            plan["huella"] = huella
        datos = {"plan": plan, "expira": time.time() + expira_en, "firma_barata": firma}
        with open(os.path.join(planes, nombre), "w", encoding="utf-8") as f:
            json.dump(datos, f)

    def test_resumen_lee_la_raiz_configurada_y_exige_huella(self):
        # La guardia (`rechazo_de_biblioteca`, rutas.py) rechaza una raíz «nvme» bajo HOME: el
        # sandbox NVMe vive en un directorio temporal propio, fuera de la HOME del test (tmp).
        with tempfile.TemporaryDirectory() as tmp, tempfile.TemporaryDirectory() as nvme_tmp:
            cfg = os.path.join(tmp, "cfg")
            nvme = os.path.join(nvme_tmp, "nvme")
            estado = os.path.join(tmp, "estado-configurado")
            for d in (cfg, nvme, estado):
                os.makedirs(d)
            with open(os.path.join(cfg, "raices.json"), "w", encoding="utf-8") as f:
                json.dump({"nvme": nvme, "estado": estado}, f)
            planes = os.path.join(estado, "autopiloto", "planes")
            os.makedirs(planes)
            entorno = dict(os.environ, HOME=tmp, BRIDA_CONFIG_DIR=cfg, PYTHONPATH=LIB)
            entorno.pop("GESTOR_PRUEBA", None)
            entorno.pop("GESTOR_PRUEBA_RAIZ", None)
            # La firma se calcula con el mismo código y entorno que usa el resumen (no se fija a mano).
            firma = subprocess.run([sys.executable, "-c", "from gestor_modelos import autopiloto as a; "
                                    "print(a._firma_barata({'tipo': 'modelo', 'id': 'hf:demo/x'}) or '')"],
                                   env=entorno, capture_output=True, text=True, timeout=120, check=True).stdout.strip()
            self.assertTrue(firma.startswith("sha256:"), firma)
            self._escribir_plan(planes, "con-huella.json", huella="a" * 64, expira_en=600, firma=firma)
            self._escribir_plan(planes, "sin-huella.json", huella=None, expira_en=600, firma=firma)
            self._escribir_plan(planes, "caducado.json", huella="b" * 64, expira_en=-5, firma=firma)

            codigo = ("import json; from gestor_modelos import autopiloto; "
                      "print(json.dumps(autopiloto.estado_resumen()))")
            salida = subprocess.run([sys.executable, "-c", codigo], env=entorno, capture_output=True,
                                    text=True, timeout=120, check=True).stdout
            resumen = json.loads(salida)
            vigentes = [p for p in resumen["planes"] if p["vigente"]]
            self.assertEqual(len(vigentes), 1, resumen["planes"])
            self.assertEqual(vigentes[0]["huella"], "a" * 64)
            self.assertIsNone(resumen["error"])


class InvalidacionPorPrecondiciones(unittest.TestCase):
    """Un plan con huella y plazo vigentes deja de contar si sus precondiciones cambian."""

    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.planes = os.path.join(self._tmp.name, "planes")
        os.makedirs(self.planes)
        self.registro = {"motor-a": {"gestion": "registro"}}
        self.volumen = True
        self.ubicaciones = {"hf:demo/x": "mac"}
        parches = [
            mock.patch.object(autopiloto, "_dir", lambda *partes: os.path.join(self._tmp.name, *partes)),
            parches_motores.parchear(autopiloto.motores, "registro", lambda: self.registro),
            parches_motores.parchear(autopiloto.motores, "nvme_montado", lambda: self.volumen),
            mock.patch.object(autopiloto, "_ubicaciones_resumen", lambda: self.ubicaciones),
            mock.patch("gestor_modelos.trabajos.listar", lambda: []),
            mock.patch.object(autopiloto, "_migracion_hecha", lambda: False),
        ]
        for p in parches:
            p.start()
            self.addCleanup(p.stop)
        self.addCleanup(self._tmp.cleanup)

    def _plan(self, nombre, *, firma, tipo="modelo", huella="c" * 64, expira_en=600):
        plan = {"estado": "listo", "objetivo": {"tipo": tipo, "id": "hf:demo/x"}, "huella": huella}
        datos = {"plan": plan, "expira": time.time() + expira_en}
        if firma is not None:
            datos["firma_barata"] = firma
        with open(os.path.join(self.planes, nombre), "w", encoding="utf-8") as f:
            json.dump(datos, f)

    def test_firma_igual_con_plazo_vigente_sigue_siendo_propuesta(self):
        self._plan("ok.json", firma=autopiloto._firma_barata({"tipo": "modelo", "id": "hf:demo/x"}))
        self.assertTrue(autopiloto.estado_resumen()["planes"][0]["vigente"])

    def test_firma_cambiada_invalida_el_plan_aunque_no_haya_vencido(self):
        self._plan("viejo.json", firma=autopiloto._firma_barata({"tipo": "modelo", "id": "hf:demo/x"}))
        self.registro = {"motor-a": {"gestion": "registro", "version": "nueva"}}   # cambia el registro
        self.assertFalse(autopiloto.estado_resumen()["planes"][0]["vigente"])

    def test_cambio_de_volumen_o_ubicacion_tambien_invalida(self):
        firma = autopiloto._firma_barata({"tipo": "modelo", "id": "hf:demo/x"})
        self._plan("p.json", firma=firma)
        self.volumen = False
        self.assertFalse(autopiloto.estado_resumen()["planes"][0]["vigente"])
        self.volumen = True
        self.ubicaciones = {"hf:demo/x": "nvme"}
        self.assertFalse(autopiloto.estado_resumen()["planes"][0]["vigente"])

    def test_plan_sin_firma_guardada_no_es_vigente(self):
        self._plan("legado.json", firma=None)
        self.assertFalse(autopiloto.estado_resumen()["planes"][0]["vigente"])

    def test_firma_estable_entre_lecturas_sin_cambios(self):
        objetivo = {"tipo": "modelo", "id": "hf:demo/x"}
        self.assertEqual(autopiloto._firma_barata(objetivo), autopiloto._firma_barata(objetivo))

    def test_migracion_no_pasa_por_la_firma(self):
        # Migración pendiente (no hecha): su vigencia no depende de la firma de precondiciones.
        self._plan("mig.json", firma=None, tipo="migracion")
        self.assertTrue(autopiloto.estado_resumen()["planes"][0]["vigente"])


if __name__ == "__main__":
    unittest.main()
