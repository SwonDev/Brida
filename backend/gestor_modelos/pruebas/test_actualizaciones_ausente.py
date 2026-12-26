"""«Al día» significa «está y coincide», no «el remoto no cambió».

Un modelo con origen cuyos archivos no están queda `ausente` (sin ofrecer actualizar); una raíz que no responde
queda `desconocido` sin bloquear; y un cambio de catálogo, overrides o mtime de la caché de HF deja la caché
`obsoleta` para que el vigilante la recalcule en la próxima ventana ociosa. Todo en un subproceso con
GESTOR_PRUEBA y dobles de red: ni se descarga nada ni se toca el estado real.
"""

from __future__ import annotations

import json
import os
import re
import shutil
import subprocess
import sys
import time
import unittest
from pathlib import Path
from unittest import mock

INTERNO = os.environ.get("GESTOR_TEST_INTERNO") == "1"
LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos import borrado_temporales, rutas  # noqa: E402
from gestor_modelos.almacenamiento_config import INACCESIBLE, estado_ruta as sonda_ruta  # noqa: E402

A = "a" * 40
SHA1 = "1" * 64


class TestEnSubproceso(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_en_subproceso(self):
        casa = borrado_temporales.sandbox_fresca(self, "gestor-u4-", rutas.NVME_PRUEBAS)
        nvme = os.path.join(casa, "nvme")
        os.makedirs(nvme)
        r = subprocess.run(
            [
                sys.executable,
                "-m",
                "unittest",
                "gestor_modelos.pruebas.test_actualizaciones_ausente",
                "-v",
            ],
            cwd=LIB,
            capture_output=True,
            text=True,
            env={
                **os.environ,
                "GESTOR_PRUEBA": casa,
                "GESTOR_PRUEBA_RAIZ": nvme,
                "GESTOR_TEST_INTERNO": "1",
                "PYTHONDONTWRITEBYTECODE": "1",
            },
        )
        self.assertEqual(r.returncode, 0, r.stdout[-3000:] + r.stderr[-4000:])
        m_ran = re.search(r"^Ran (\d+) tests?", r.stderr, re.MULTILINE)
        m_omit = re.search(r"skipped=(\d+)", r.stderr)
        ran = int(m_ran.group(1)) if m_ran else 0
        omitidos = int(m_omit.group(1)) if m_omit else 0
        self.assertGreater(
            ran - omitidos,
            0,
            f"el subproceso no ejecutó ningún test: {r.stderr[-2000:]}",
        )
        print(f"INTERNO: Ran {ran} tests (omitidos={omitidos})")


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestAusenteYGeneracion(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import actualizaciones

        if not rutas.aislado():
            raise AssertionError("prueba sin GESTOR_PRUEBA")
        self.a = actualizaciones
        if os.path.exists(actualizaciones.CACHE):
            os.remove(actualizaciones.CACHE)
        self.hub = rutas.HF_HUB
        self.snap = os.path.join(self.hub, "models--org--modelo", "snapshots", A)
        shutil.rmtree(os.path.join(self.hub, "models--org--modelo"), ignore_errors=True)
        os.makedirs(self.snap)
        self._peso("model.safetensors")
        self.catalogo = {
            "modelo": {
                "nombre": "Modelo",
                "origen_descarga": {
                    "fuente": "huggingface",
                    "repo": "org/modelo",
                    "commit": A,
                },
            }
        }
        self.llamadas = self._llamadas()

    def _peso(self, nombre: str, carpeta: str | None = None) -> str:
        ruta = os.path.join(carpeta or self.snap, nombre)
        with open(ruta, "wb") as f:
            f.write(b"pesos")
        return ruta

    def _llamadas(self, sha=A, archivos=None):
        def info_hf(repo, token):
            return {
                "sha": sha,
                "modificado": "2026-12-07T00:00:00.000Z",
                "archivos": archivos
                if archivos is not None
                else [{"ruta": "model.safetensors", "sha256": SHA1}],
            }

        def modelo_cv(ident, token):
            return {
                "id": ident,
                "modelVersions": [{"id": 28907, "publishedAt": "2026-12-01"}],
            }

        return {"info_hf": info_hf, "modelo_cv": modelo_cv, "token": lambda p: None}

    def _comprobar(self, **kw):
        return self.a.comprobar(
            llamadas=kw.pop("llamadas", self.llamadas),
            catalogo=kw.pop("catalogo", self.catalogo),
            sidecars=kw.pop("sidecars", []),
            recursos=kw.pop("recursos", []),
            **kw,
        )

    def _por_id(self, sal):
        return {m["id"]: m for m in sal["modelos"]}

    def test_instantanea_borrada_es_ausente_sin_ofrecer_actualizar(self):
        self._comprobar(ahora=1_000_000.0)
        m = self._por_id(self.a.actualizaciones(ahora=1_000_010.0))["modelo"]
        self.assertEqual((m["estado"], m["disponible"]), ("al_dia", None))

        import shutil

        shutil.rmtree(os.path.dirname(self.snap))
        sal = self.a.actualizaciones(ahora=1_000_020.0)
        m = self._por_id(sal)["modelo"]
        self.assertEqual((sal["desde_cache"], m["estado"]), (True, "ausente"))
        self.assertIsNone(m["disponible"])
        self.assertEqual(m["motivo"], "faltan 1 archivos")
        self.assertIs(m["aplicable"], False)
        self.assertIn("restaura", (m["motivo_aplicacion"] or "").lower())
        self.assertEqual(sal["resumen"]["ausente"], 1)
        self.assertEqual(sal["resumen"]["al_dia"], 0)

    def test_un_archivo_suelto_borrado_tambien_es_ausente(self):
        self._peso("modelo-00001-of-00002.safetensors")
        self._comprobar(ahora=1_000_000.0)
        os.remove(os.path.join(self.snap, "modelo-00001-of-00002.safetensors"))
        m = self._por_id(self.a.actualizaciones(ahora=1_000_010.0))["modelo"]
        self.assertEqual((m["estado"], m["motivo"]), ("ausente", "faltan 1 archivos"))

    def test_cambio_de_generacion_marca_obsoleto_y_se_recalcula(self):
        # Esta prueba usa los archivos reales del catálogo y los overrides, que son lo que hashea la generación.
        with open(rutas.CATALOGO, "w", encoding="utf-8") as f:
            json.dump(self.catalogo, f)
        with open(rutas.OVERRIDES, "w", encoding="utf-8") as f:
            json.dump({"modelo": {"contexto": 4096}}, f)
        sal = self.a.actualizaciones(
            ahora=1_000_000.0, llamadas=self.llamadas, sidecars=[], recursos=[]
        )
        self.assertFalse(sal["desde_cache"])
        self.assertFalse(sal["obsoleto"])
        sal = self.a.actualizaciones(
            ahora=1_000_030.0, llamadas=self.llamadas, sidecars=[], recursos=[]
        )
        self.assertEqual((sal["desde_cache"], sal["obsoleto"]), (True, False))

        with open(rutas.OVERRIDES, "w", encoding="utf-8") as f:
            json.dump({"modelo": {"contexto": 8192}}, f)
        sal = self.a.actualizaciones(
            ahora=1_000_060.0, llamadas=self.llamadas, sidecars=[], recursos=[]
        )
        self.assertEqual((sal["desde_cache"], sal["obsoleto"]), (True, True))
        self.assertIn("obsoleta", sal["aviso"])

        # Una caché obsoleta sí puede refrescarse aunque no haya pasado la hora del límite de demanda.
        sal = self.a.actualizaciones(
            refrescar=True,
            ahora=1_000_090.0,
            llamadas=self.llamadas,
            sidecars=[],
            recursos=[],
        )
        self.assertEqual((sal["desde_cache"], sal["obsoleto"]), (False, False))

    def test_raiz_colgada_no_bloquea_y_da_desconocido(self):
        self._comprobar(ahora=1_000_000.0)

        def colgada(ruta, **kw):
            if str(ruta).startswith(self.hub):
                return INACCESIBLE, None
            return sonda_ruta(ruta, **kw)

        with mock.patch.object(self.a, "estado_ruta", colgada):
            t0 = time.monotonic()
            sal = self.a.actualizaciones(ahora=1_000_010.0)
            transcurrido = time.monotonic() - t0
        self.assertLess(transcurrido, 2.0, "la raíz colgada bloqueó la lectura")
        m = self._por_id(sal)["modelo"]
        self.assertEqual(m["estado"], "desconocido")
        self.assertIsNone(m["disponible"])
        self.assertIn("no responde", m["motivo"])
        self.assertEqual(sal["resumen"]["desconocido"], 1)

    def test_civitai_sin_archivo_es_ausente(self):
        base = borrado_temporales.sandbox_fresca(self, "civitai-", rutas.NVME_PRUEBAS)
        peso = os.path.join(base, "lora.safetensors")
        self._peso("lora.safetensors", carpeta=base)
        sidecars = [
            {
                "modelo_id": 16014,
                "version_id": 28907,
                "nombre": "LoRA",
                "baseModel": "SD 1.5",
                "_ruta": peso + ".civitai.json",
            }
        ]
        self._comprobar(catalogo={}, sidecars=sidecars, ahora=1_000_000.0)
        m = self._por_id(self.a.actualizaciones(ahora=1_000_010.0))[
            "civitai:16014:28907"
        ]
        self.assertEqual(m["estado"], "al_dia")
        os.remove(peso)
        m = self._por_id(self.a.actualizaciones(ahora=1_000_020.0))[
            "civitai:16014:28907"
        ]
        self.assertEqual((m["estado"], m["motivo"]), ("ausente", "faltan 1 archivos"))

    def test_estados_y_resumen_incluyen_ausente_y_desconocido(self):
        self.assertIn("ausente", self.a.ESTADOS)
        self.assertIn("desconocido", self.a.ESTADOS)
        r = self.a._resumen(
            [{"estado": "ausente"}, {"estado": "desconocido"}, {"estado": "error"}]
        )
        self.assertEqual(
            r,
            {
                "al_dia": 0,
                "actualizacion": 0,
                "ausente": 1,
                "sin_origen": 0,
                "desconocido": 1,
                "otros": 1,
            },
        )


if __name__ == "__main__":
    unittest.main()
