"""`estado-app` declara los modelos instalados del inventario con su modalidad.

Antes solo se publicaban los dos servicios locales (embeddings y decisión), por lo
que las filas de uso de los modelos de chat no tenían modalidad declarada y la app
mostraba todos los recuentos a cero. Sin red real: la salud de los servicios se
sustituye por un doble y el inventario se inyecta, sin arrancar nada.
"""

from __future__ import annotations

import os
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


from gestor_modelos import rutas  # noqa: E402
from gestor_modelos.pruebas import entorno  # noqa: E402
from gestor_modelos.pruebas import _parches_motores as parches_motores
class TestEnSubproceso(unittest.TestCase):
    @unittest.skipIf(INTERNO, "ya estamos dentro")
    def test_en_subproceso(self):
        r = subprocess.run(
            [
                sys.executable,
                "-m",
                "unittest",
                "gestor_modelos.pruebas.test_servicios_uso",
                "-v",
            ],
            cwd=LIB,
            capture_output=True,
            text=True,
            env={
                **os.environ,
                **entorno.entorno_aislado("gestor-b21-uso-"),
                "GESTOR_TEST_INTERNO": "1",
                "PYTHONDONTWRITEBYTECODE": "1",
            },
        )
        self.assertEqual(r.returncode, 0, r.stdout[-2000:] + r.stderr[-3000:])

        # Cuenta los tests internos del subproceso; 0 ejecutados es fallo.
        m_ran = re.search(r"^Ran (\d+) tests?", r.stderr, re.MULTILINE)
        m_omit = re.search(r"skipped=(\d+)", r.stderr)
        ran = int(m_ran.group(1)) if m_ran else 0
        omitidos = int(m_omit.group(1)) if m_omit else 0
        self.assertGreater(ran - omitidos, 0, f"el subproceso no ejecutó ningún test: {r.stderr[-2000:]}")
        print(f"INTERNO: Ran {ran} tests (omitidos={omitidos})")


@unittest.skipUnless(INTERNO, "se ejecuta en el subproceso aislado")
class TestServiciosB21ParaUso(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import estado_sistema as es, motores

        self.es, self.motores = es, motores
        self.registro = {
            "omlx": {"gestion": "local", "tipo": "runtime"},
            "llamacpp": {"gestion": "local", "tipo": "runtime"},
            "comfyui": {"gestion": "local", "tipo": "runtime"},
            "idol-sdk": {
                "gestion": "local",
                "tipo": "runtime",
                "pesos": [{"repo": "org/idol"}],
                "modelos_conocidos": [
                    {
                        "id": "idol",
                        "nombre": "IDOL",
                        "modalidad": "3d",
                        "repo": "org/idol",
                    }
                ],
            },
            "egemma": {
                "gestion": "servicio",
                "modalidades": ["embeddings"],
                "subtipos": ["embedding"],
                "modelo": {
                    "id": "embeddinggemma-2",
                    "repo": "google/embeddinggemma-2",
                    "dimension": 768,
                },
                "servicio": {"url": "http://127.0.0.1:8737", "salud": "/health"},
            },
            "laya-mlx": {
                "gestion": "servicio",
                "modalidades": ["decision"],
                "subtipos": ["clasificador"],
                "modelo": {
                    "id": "laya-multilingual",
                    "repo": "convaiinnovations/laya-multilingual",
                },
            },
        }
        self.catalogo = {
            "hy4-flash": {"motor": "omlx", "nombre": "Hy4 flash", "vision": True},
            "inkling-2-mini": {
                "motor": "omlx",
                "nombre": "Inkling 2 Mini",
                "vision": True,
            },
            "ternary-bonsai-2.5-27b": {
                "motor": "llamacpp",
                "nombre": "Ternary Bonsai",
            },
            "qwen3.5-0.8b": {"motor": "omlx", "nombre": "Qwen 3.5", "vision": True},
        }
        self.plantillas = {
            "musica@v1": {"id": "musica", "version": 1, "tipo": "musica"},
            "video@v1": {"id": "video", "version": 1, "tipo": "video"},
            "voz@v1": {"id": "voz", "version": 1, "tipo": "audio_voz"},
            "imagen@v1": {"id": "imagen", "version": 1, "tipo": "imagen"},
        }
        self.recursos = [
            {
                "id": "checkpoints/ace.safetensors",
                "nombre": "ACE-Step",
                "motor": "comfyui",
                "carpeta": "checkpoints",
                "plantillas": ["musica@v1"],
            },
            {
                "id": "diffusion_models/h3.safetensors",
                "nombre": "H3",
                "motor": "comfyui",
                "carpeta": "diffusion_models",
                "plantillas": ["video@v1"],
            },
            {
                "id": "hf:org/kokoro@" + "a" * 40,
                "nombre": "Kokoro",
                "motor": "comfyui",
                "carpeta": "huggingface",
                "plantillas": ["voz@v1"],
            },
            {
                "id": "checkpoints/sdxl.safetensors",
                "nombre": "SDXL",
                "motor": "comfyui",
                "carpeta": "checkpoints",
                "plantillas": ["imagen@v1"],
            },
        ]
        from gestor_modelos import pesos_presentes
        for parche in (parches_motores.parchear(self.motores, "instalado", lambda ident: True),
                       mock.patch.object(pesos_presentes, "del_bloque", lambda _bloque: True),
                       mock.patch.object(pesos_presentes, "del_servicio", lambda _modelo: True)):
            parche.start()
            self.addCleanup(parche.stop)

    def filas(self, **opciones):
        return self.es.modelos_servicio(
            **{"proceso": lambda srv: None, **opciones},
            registro=lambda: self.registro,
            catalogo=lambda: self.catalogo,
            recursos=self.recursos,
            plantillas=self.plantillas,
            pedir=lambda url: {
                "status": "ok",
                "engine": {"worker": {"revision": "rev-real"}},
            },
        )

    def test_los_modelos_del_uso_real_estan_declarados_con_su_modalidad(self):
        por_id = {f["id"]: f for f in self.filas()}
        for mid in (
            "hy4-flash",
            "inkling-2-mini",
            "ternary-bonsai-2.5-27b",
            "qwen3.5-0.8b",
        ):
            self.assertIn(mid, por_id)
            self.assertIn("texto", por_id[mid]["modalidades"])
        for mid in ("hy4-flash", "inkling-2-mini", "qwen3.5-0.8b"):
            self.assertIn("multimodal", por_id[mid]["modalidades"])
        self.assertEqual(
            por_id["ternary-bonsai-2.5-27b"]["modalidades"], ["texto"]
        )
        self.assertEqual(por_id["inkling-2-mini"]["motor"], "omlx")
        self.assertTrue(all(f["instalado"] for f in por_id.values()))

    def test_cada_modelo_dice_de_que_repositorio_salen_sus_pesos(self):
        with tempfile.TemporaryDirectory(dir=rutas.PRUEBA) as base:
            base = os.path.realpath(base)
            snapshot = os.path.join(base, "hub", "models--org--Montado-GGUF", "snapshots", "a" * 40)
            montaje = os.path.join(base, "montajes", "montado")
            os.makedirs(snapshot)
            os.makedirs(montaje)
            for nombre in ("mmproj-montado.gguf", "montado-00001-of-00002.gguf"):
                Path(snapshot, nombre).write_bytes(b"x")
            os.symlink(os.path.join(snapshot, "montado-00001-of-00002.gguf"),
                       os.path.join(montaje, "montado-00001-of-00002.gguf"))
            ajeno = "/x/hub/models--otra--Vision/snapshots/b/mmproj.gguf"
            self.catalogo = {
                "por-ruta": {"motor": "omlx", "ruta": "/x/hub/models--org--Directo/snapshots/c", "mmproj": ajeno},
                "por-hf": {"motor": "omlx", "modelo_hf": "org/Declarado:Q4_K_M", "pesos": ajeno},
                "por-motor": {"motor_elegido": "omlx", "motor": "omlx", "motores": {
                    "llamacpp": {"pesos": "/x/hub/models--org--Alternativo/snapshots/d/a.gguf"},
                    "omlx": {"pesos": "/x/hub/models--org--Elegido/snapshots/e/b.gguf"}}},
                "por-montaje": {"motor": "omlx", "ruta": montaje},
                "sin-origen": {"motor": "omlx", "ruta": os.path.join(base, "nada"), "mmproj": ajeno,
                               "draft": "org/borrador"},
            }
            repos = {f["id"]: f["repo"] for f in self.filas()}
        self.assertEqual({k: repos[k] for k in self.catalogo}, {
            "por-ruta": "org/Directo", "por-hf": "org/Declarado", "por-motor": "org/Elegido",
            "por-montaje": "org/Montado-GGUF", "sin-origen": None})
        self.assertEqual(repos["idol"], "org/idol")

    def test_el_inventario_cubre_las_nueve_modalidades_y_los_servicios_sigen_reales(
        self,
    ):
        filas = self.filas()
        declaradas = {m for f in filas for m in f["modalidades"]}
        self.assertTrue(
            {
                "texto",
                "multimodal",
                "imagen",
                "video",
                "audio_voz",
                "musica",
                "embeddings",
                "decision",
                "3d",
            }.issubset(declaradas)
        )
        por_id = {f["id"]: f for f in filas}
        embedding = por_id["embeddinggemma-2"]
        self.assertEqual(
            (
                embedding["modalidad"],
                embedding["subtipo"],
                embedding["activo"],
                embedding["servicio"],
                embedding["dimension"],
                embedding["revision"],
            ),
            ("embeddings", "embedding", True, "http://127.0.0.1:8737", 768, "rev-real"),
        )
        self.assertEqual(por_id["laya-multilingual"]["modalidad"], "decision")
        self.assertEqual([f["id"] for f in filas], sorted(f["id"] for f in filas))

    def _servicio_de_prueba(self, abrir: str) -> subprocess.Popen:
        """Un proceso que abre lo que atiende y guarda su «modelo» (300 MB) en un hijo."""
        codigo = (f"import socket, subprocess, sys\n{abrir}\ns.listen()\n"
                  "h = subprocess.Popen([sys.executable, '-c', 'import sys; m = bytearray(b\"x\") * (300 << 20);"
                  " print(1, flush=True); sys.stdin.read()'], stdin=subprocess.PIPE, stdout=subprocess.PIPE)\n"
                  "h.stdout.readline(); print(1, flush=True); sys.stdin.read(); h.stdin.close(); h.wait()")
        proceso = subprocess.Popen([sys.executable, "-c", codigo], stdin=subprocess.PIPE, stdout=subprocess.PIPE)
        self.addCleanup(lambda: (proceso.stdin.close(), proceso.wait(10), proceso.stdout.close()))
        self.assertEqual(proceso.stdout.readline().strip(), b"1")
        return proceso

    def test_un_servicio_en_marcha_dice_su_memoria_con_la_del_hijo_que_lleva_el_modelo(self):
        import socket

        with socket.socket() as libre:
            libre.bind(("127.0.0.1", 0))
            puerto = libre.getsockname()[1]
        self._servicio_de_prueba(f"s = socket.socket(); s.bind(('127.0.0.1', {puerto}))")
        self.registro["egemma"]["servicio"]["url"] = f"http://127.0.0.1:{puerto}"
        fila = {f["id"]: f for f in self.filas(proceso=self.es._proceso_del_servicio)}["embeddinggemma-2"]
        self.assertTrue(fila["activo"])
        self.assertGreaterEqual(fila["memoria_gib"], 0.3)

    def test_un_servicio_por_socket_esta_en_marcha_mientras_alguien_lo_tenga_abierto(self):
        with tempfile.TemporaryDirectory(dir="/tmp") as carpeta:   # la ruta de un socket admite 104 bytes
            ruta = os.path.join(os.path.realpath(carpeta), "laya.sock")
            self.registro["laya-mlx"]["servicio"] = {"socket": ruta}

            def laya():
                return {f["id"]: f for f in self.filas(proceso=self.es._proceso_del_servicio)}["laya-multilingual"]

            self.assertEqual((laya()["activo"], laya()["memoria_gib"]), (False, None))
            servicio = self._servicio_de_prueba(f"s = socket.socket(socket.AF_UNIX); s.bind({ruta!r})")
            self.assertTrue(laya()["activo"])
            self.assertGreaterEqual(laya()["memoria_gib"], 0.3)
            servicio.stdin.close()
            servicio.wait(10)
            self.assertEqual((laya()["activo"], laya()["memoria_gib"]), (False, None), "el archivo se queda sin dueño")

    def test_lo_que_no_se_deja_medir_queda_sin_dato(self):
        por_id = {f["id"]: f for f in self.filas()}
        self.assertEqual((por_id["embeddinggemma-2"]["activo"], por_id["embeddinggemma-2"]["memoria_gib"]), (True, None))
        self.assertTrue(all(f["memoria_gib"] is None for f in por_id.values()))

    def test_estado_app_publica_las_declaraciones_sin_arrancar_nada(self):
        from gestor_modelos import app_api, estado_sistema

        filas = self.filas()
        with mock.patch.object(estado_sistema, "modelos_servicio", lambda: filas):
            estado = app_api.estado_app(
                snapshot=lambda: {
                    "modelos": [],
                    "sueltos": [],
                    "wired_gib": 1.0,
                    "ram_total_gib": 1.0,
                }
            )
        self.assertIsNone(estado["error"])
        self.assertEqual(len(estado["modelos_servicio"]), len(filas))
        self.assertTrue(
            any(f["id"] == "inkling-2-mini" for f in estado["modelos_servicio"])
        )


if __name__ == "__main__":
    unittest.main()
