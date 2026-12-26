"""Manifiesto del inventario con origen, revisión y hash reales, por lista blanca y sin hashear nada."""
from __future__ import annotations

import json
import os
import subprocess
import sys
import tempfile
import unittest

INTERNO = os.environ.get("GESTOR_TEST_INTERNO") == "1"
import re
from pathlib import Path

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos import rutas  # noqa: E402
from gestor_modelos.pruebas import entorno  # noqa: E402
NVME = rutas.NVME
NVME_PRUEBAS = rutas.NVME_PRUEBAS


class TestEnSubproceso(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_en_subproceso(self):
        r = subprocess.run([sys.executable, "-m", "unittest", "gestor_modelos.pruebas.test_manifiesto", "-v"], cwd=LIB,
                           capture_output=True, text=True,
                           env={**os.environ, **entorno.entorno_aislado("gestor-s95-"),
                                "GESTOR_TEST_INTERNO": "1", "PYTHONDONTWRITEBYTECODE": "1"})
        self.assertEqual(r.returncode, 0, r.stdout[-3000:] + r.stderr[-3000:])

        # Cuenta los tests internos del subproceso; 0 ejecutados es fallo.
        m_ran = re.search(r"^Ran (\d+) tests?", r.stderr, re.MULTILINE)
        m_omit = re.search(r"skipped=(\d+)", r.stderr)
        ran = int(m_ran.group(1)) if m_ran else 0
        omitidos = int(m_omit.group(1)) if m_omit else 0
        self.assertGreater(ran - omitidos, 0, f"el subproceso no ejecutó ningún test: {r.stderr[-2000:]}")
        print(f"INTERNO: Ran {ran} tests (omitidos={omitidos})")


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestManifiesto(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import manifiesto, rutas
        if not rutas.aislado():
            raise AssertionError("prueba sin GESTOR_PRUEBA")
        self.m, self.rutas = manifiesto, rutas
        os.makedirs(NVME_PRUEBAS, exist_ok=True)
        self.raiz = tempfile.mkdtemp(prefix="s95-", dir=NVME_PRUEBAS)
        self.addCleanup(__import__("shutil").rmtree, self.raiz, True)

    def snapshot(self, repo, commit, archivos):
        base = os.path.join(self.raiz, "hub", "models--" + repo.replace("/", "--"))
        snap = os.path.join(base, "snapshots", commit)
        os.makedirs(os.path.join(base, "blobs"), exist_ok=True)
        os.makedirs(snap, exist_ok=True)
        for nombre, sha in archivos:
            blob = os.path.join(base, "blobs", sha)
            open(blob, "wb").write(b"x")
            os.symlink(blob, os.path.join(snap, nombre))
        return snap

    def test_entradas_con_la_forma_de_la_app_y_sin_secretos(self):
        uno, dos, tres = "a" * 64, "b" * 64, "c" * 64
        snap = self.snapshot("org/chat-4bit", "1" * 40, [("model.safetensors", uno)])
        varios = self.snapshot("org/grande", "2" * 40, [("a.safetensors", dos), ("b.safetensors", tres)])
        catalogo = {
            "chat": {"ruta": snap, "motor": "mlx", "motor_elegido": "omlx", "nombre": "Chat",
                     "api_key": "hf_" + "SECRETO_DE_PRUEBA", "notas": "texto privado"},
            "grande": {"ruta": varios, "motor": "mlx"},
            "local": {"ruta": f"{rutas.NVME}/models/convertido", "motor": "mlx"},
        }
        sidecars = [{"modelo_id": 42, "version_id": 7, "sha256": "D" * 64, "nombre": "LoRA",
                     "_ruta": os.path.join(self.rutas.IMAGEN, "loras", "x.safetensors.civitai.json"),
                     "token": "civitai_SECRETO"}]
        d = self.m.manifiesto(catalogo=catalogo, sidecars=sidecars, recursos=[])
        self.assertIsNone(d["error"])
        por = {e["catalogo_id"] or e["id"]: e for e in d["manifiesto"]}
        c = por["chat"]
        self.assertEqual((c["origen"], c["id"], c["revision"], c["hash"], c["motor"]),
                         ("hf", "org/chat-4bit", "1" * 40, uno, "omlx"))      # revisión = commit, no el motor
        g = por["grande"]
        self.assertIsNone(g["hash"])
        self.assertEqual([a["sha256"] for a in g["archivos"]], [dos, tres])
        cv = por["42"]
        self.assertEqual((cv["origen"], cv["revision"], cv["hash"], cv["motor"], cv["archivo"]),
                         ("civitai", "7", "d" * 64, "comfyui", "x.safetensors"))
        self.assertEqual([s["id"] for s in d["sin_origen"]], ["local"])
        texto = json.dumps(d)
        for secreto in ("SECRETO", "texto privado"):
            self.assertNotIn(secreto, texto)
        claves = {"origen", "id", "revision", "hash", "motor"}
        self.assertTrue(all(claves <= set(e) for e in d["manifiesto"]))

    def test_por_el_verbo_de_la_app(self):
        from gestor_modelos import app_api
        d = app_api.despachar(["inventario-manifiesto", "--json"])
        self.assertEqual((d["version_contrato"], d["error"]), (1, None))
        self.assertIsInstance(d["manifiesto"], list)


if __name__ == "__main__":
    unittest.main()
