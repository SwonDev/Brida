"""Ids de archivo de ComfyUI en la gestión y en la actualización.

Un recurso de imagen se identifica por su ruta relativa a `imagen` (el mismo id del inventario), con carpeta o
sin ella, y su archivo puede ser un enlace a la caché de HF dentro de la raíz. `actualizaciones` informa de su
revisión con ese id, pero no ofrece aplicarla en el sitio: la app muestra el aviso sin un botón que el backend
vaya a rechazar.

NUNCA toca modelos reales: todo ocurre en un sandbox `GESTOR_PRUEBA`.
"""
from __future__ import annotations

import os
import re
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

INTERNO = os.environ.get("GESTOR_TEST_INTERNO") == "1"
LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos.pruebas import entorno  # noqa: E402
from gestor_modelos import rutas  # noqa: E402
NVME_PRUEBAS = rutas.NVME_PRUEBAS
A, B = "a" * 40, "b" * 40
RECURSO = "checkpoints/huggingface/ace_step_1.5_turbo_aio.safetensors"


class TestEnSubproceso(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_en_subproceso(self):
        os.makedirs(NVME_PRUEBAS, exist_ok=True)
        raiz = tempfile.mkdtemp(prefix="gestor-ids-", dir=NVME_PRUEBAS)
        try:
            r = subprocess.run([sys.executable, "-m", "unittest",
                                "gestor_modelos.pruebas.test_hallazgos_ids_archivo", "-v"],
                               cwd=LIB, capture_output=True, text=True,
                               env=entorno.entorno_aislado(sandbox=raiz, GESTOR_TEST_INTERNO="1", GESTOR_LIB=LIB, PYTHONDONTWRITEBYTECODE="1"))
        finally:
            shutil.rmtree(raiz, ignore_errors=True)
        self.assertEqual(r.returncode, 0, r.stdout[-2500:] + r.stderr[-6000:])
        m_ran = re.search(r"^Ran (\d+) tests?", r.stderr, re.MULTILINE)
        m_omit = re.search(r"skipped=(\d+)", r.stderr)
        ran, omitidos = int(m_ran.group(1)) if m_ran else 0, int(m_omit.group(1)) if m_omit else 0
        self.assertGreater(ran - omitidos, 0, f"el subproceso no ejecutó ningún test: {r.stderr[-2000:]}")
        print(f"INTERNO: Ran {ran} tests (omitidos={omitidos})")


@unittest.skipUnless(INTERNO, "en el subproceso aislado")
class TestRecursoComfyUI(unittest.TestCase):
    def setUp(self):
        from gestor_modelos.pruebas import _sin_procesos
        _sin_procesos.poner(self)
        from gestor_modelos import actualizaciones, rutas
        if not rutas.aislado():
            raise AssertionError("prueba sin GESTOR_PRUEBA")
        self.a, self.rutas = actualizaciones, rutas
        self.P = os.path.realpath(rutas.PRUEBA)
        self.recursos = [{
            "id": RECURSO, "nombre": "ACE-Step 1.5 Turbo AIO", "tipo": "recurso_imagen",
            "origen": "huggingface", "instalado": {"repo": "Comfy-Org/ACE-Step-1.5", "revision": A},
            "base": None, "_sidecar": os.path.join(rutas.IMAGEN, RECURSO) + ".civitai.json",
        }]

    def llamadas(self, sha=A, archivos=None):
        info = {"sha": sha, "modificado": "2026-11-30", "archivos": archivos or []}

        def info_hf(repo, token):
            self.assertEqual(repo, "Comfy-Org/ACE-Step-1.5")
            return info
        return {"info_hf": info_hf, "modelo_cv": lambda ident, token: {}, "token": lambda proveedor: None}

    def test_instalados_usa_el_id_del_inventario(self):
        lista = self.a.instalados(catalogo={}, sidecars=[], recursos=self.recursos)
        m = next(x for x in lista if x["id"] == RECURSO)
        self.assertEqual(m["origen"], "huggingface")
        self.assertEqual(m["instalado"], {"repo": "Comfy-Org/ACE-Step-1.5", "revision": A})
        self.assertFalse(m["_aplicable"])
        self.assertIn("ComfyUI", m["_motivo_aplicable"])

    def test_comprobar_publica_el_estado_y_no_lo_marca_aplicable(self):
        datos = self.a.comprobar(llamadas=self.llamadas(), catalogo={}, sidecars=[], recursos=self.recursos,
                                 ahora=100.0)
        m = next(x for x in datos["modelos"] if x["id"] == RECURSO)
        self.assertEqual(m["estado"], "al_dia")
        self.assertFalse(m["aplicable"])
        self.assertIn("ComfyUI", m["motivo_aplicacion"])
        self.assertNotIn("_aplicable", m)

    def test_revision_nueva_reporta_actualizacion(self):
        archivos = [{"ruta": "checkpoints/ace_step_1.5_turbo_aio.safetensors", "sha256": "1" * 64}]
        datos = self.a.comprobar(llamadas=self.llamadas(sha=B, archivos=archivos), catalogo={}, sidecars=[],
                                 recursos=self.recursos, ahora=100.0)
        m = next(x for x in datos["modelos"] if x["id"] == RECURSO)
        self.assertEqual(m["estado"], "actualizacion")
        self.assertEqual(m["disponible"]["revision"], B)
        self.assertFalse(m["aplicable"])

    def test_el_sidecar_cubierto_no_duplica_la_entrada(self):
        sidecar = {"modelo_id": 16014, "version_id": 28907, "_ruta": self.recursos[0]["_sidecar"]}
        lista = self.a.instalados(catalogo={}, sidecars=[sidecar], recursos=self.recursos)
        self.assertEqual([x["id"] for x in lista], [RECURSO])

    def test_impacto_resuelve_eliminar_respaldar_y_mover_un_id_de_archivo(self):
        """Las cuatro acciones de la ficha comparten `_calcular`; el id del inventario las resuelve todas."""
        from gestor_modelos import gestion
        rev = A
        raiz = gestion.raiz()
        destino_hf = os.path.join(raiz, "huggingface", "hub", "models--Comfy-Org--ACE-Step-1.5",
                                  "snapshots", rev, "checkpoints", "ace_step_1.5_turbo_aio.safetensors")
        os.makedirs(os.path.dirname(destino_hf), exist_ok=True)
        with open(destino_hf, "wb") as f:
            f.write(b"A" * 4096)
        enlace = os.path.join(raiz, "imagen", RECURSO)
        os.makedirs(os.path.dirname(enlace), exist_ok=True)
        os.symlink(destino_hf, enlace)
        salida = os.path.join(self.P, "destino")
        os.makedirs(salida, exist_ok=True)
        os.makedirs(os.path.join(raiz, "models", "movido"), exist_ok=True)
        for operacion, extra in (("eliminar", {"modo": "papelera"}),
                                 ("respaldar", {"destino": salida}),
                                 ("mover", {"destino": os.path.join(raiz, "models", "movido")})):
            with self.subTest(operacion=operacion):
                res = gestion.impacto({"id": RECURSO, "operacion": operacion, **extra})
                self.assertEqual(res["estado"], "ok", res)
                self.assertEqual(res["datos"]["id"], RECURSO)
                self.assertGreater(res["datos"]["bytes_total"], 0)
                bloqueos = res["datos"]["bloqueos"]
                if operacion == "mover":
                    # Un recurso detectado por escaneo no se mueve: la ficha lo dice con su causa, no falla.
                    self.assertEqual([b["codigo"] for b in bloqueos], ["sin_alta"])
                else:
                    self.assertFalse(bloqueos)

    def test_el_catalogo_sigue_siendo_aplicable(self):
        catalogo = {"chat": {"nombre": "Chat", "ruta": os.path.join(self.rutas.NVME, "models", "chat")}}
        datos = self.a.comprobar(llamadas=self.llamadas(), catalogo=catalogo, sidecars=[], recursos=[],
                                 ahora=100.0)
        m = next(x for x in datos["modelos"] if x["id"] == "chat")
        self.assertTrue(m["aplicable"])
        self.assertIsNone(m["motivo_aplicacion"])


if __name__ == "__main__":
    unittest.main()
