"""`motores --json` ya no mezcla modelos con motores. El id es el runtime real (idol-sdk, haru-mlx, acestep, yue,
egemma) y el anterior queda como alias; cada entrada lleva `tipo` (motor, runtime_dedicado, servicio o adaptador);
la versión es la del runtime, nunca el repo del modelo; y `modelos` lista los instalados que usa."""
from __future__ import annotations

import json
import os
import sys
import tempfile
import unittest
from unittest import mock

from pathlib import Path

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)
from gestor_modelos import estado_sistema, motores, pesos_presentes  # noqa: E402
from gestor_modelos.pruebas import _parches_motores as parches_motores


class TestRegistro(unittest.TestCase):
    def setUp(self):
        self.reg = motores.registro()

    def test_ids_de_runtime_con_alias_de_los_anteriores(self):
        for viejo, nuevo in (("idol", "idol-sdk"), ("haru", "haru-mlx"), ("ace-step", "acestep"), ("yue2", "yue"),
                             ("embeddinggemma", "egemma")):
            self.assertNotIn(viejo, self.reg)
            self.assertIn(viejo, self.reg[nuevo]["alias"])
            self.assertEqual(motores.resolver(viejo), nuevo)
        self.assertEqual(motores.resolver("comfyui"), "comfyui")
        self.assertEqual(motores.modalidades("idol"), ["3d"])               # el alias sigue funcionando

    def test_clases(self):
        clases = {k: v.get("clase") for k, v in self.reg.items() if isinstance(v, dict)}
        self.assertTrue(set(clases.values()) <= {"motor", "runtime_dedicado", "servicio", "adaptador"})
        self.assertEqual((clases["laya-mlx"], clases["egemma"], clases["comfyui"]),
                         ("runtime_dedicado", "runtime_dedicado", "motor"))

    def test_ningun_motor_se_llama_como_uno_de_sus_modelos(self):
        for ident, spec in self.reg.items():
            if isinstance(spec, dict):
                modelos = {m["id"] for m in spec.get("modelos_conocidos") or []} | {(spec.get("modelo") or {}).get("id")}
                self.assertNotIn(ident, modelos, ident)


class TestVersionYModelos(unittest.TestCase):
    def test_version_del_runtime(self):
        with tempfile.TemporaryDirectory() as d:
            os.makedirs(os.path.join(d, "site", "egemma-0.1.0.dist-info"))
            self.assertEqual(estado_sistema.version_runtime(
                {"version_desde": {"dist_info": os.path.join(d, "s*"), "paquete": "egemma"}}), "0.1.0")
            lock = os.path.join(d, "lock.json")
            json.dump({"runtime": "laya-mlx==0.8.1", "revision": "a" * 40}, open(lock, "w"))
            self.assertEqual(estado_sistema.version_runtime({"version_desde": {"lock": lock, "clave": "runtime"}}), "0.8.1")
            os.makedirs(os.path.join(d, "cli", "0.3.2"))
            os.symlink("0.3.2", os.path.join(d, "cli", "actual"))
            self.assertEqual(estado_sistema.version_runtime({"version_desde": {"enlace": os.path.join(d, "cli", "actual")}}),
                             "0.3.2")
            self.assertIsNone(estado_sistema.version_runtime({}))

    def test_modelos_de_cada_motor(self):
        recursos = [{"id": "checkpoints/SDXL/x.safetensors", "nombre": "DreamShaper XL", "motor": "comfyui",
                     "carpeta": "checkpoints", "familia": "sdxl"},
                    {"id": "loras/SDXL/l.safetensors", "nombre": "LoRA", "motor": "comfyui", "carpeta": "loras", "familia": "sdxl"},
                    {"id": "diffusion_models/h/minimax_h3.safetensors", "nombre": "H3", "motor": "comfyui",
                     "carpeta": "diffusion_models", "familia": "h3"},
                    {"id": "hf:o/flux2-klein@" + "a" * 40, "nombre": "o/flux2-klein", "motor": "mflux",
                     "carpeta": "huggingface", "familia": "flux2"}]
        cat = {"qwen": {"motor": "llamacpp", "nombre": "Qwen"}, "otro": {"motor": "omlx", "motores": {"llamacpp": {}}}}
        comfy = estado_sistema.modelos_instalados_de("comfyui", {}, cat, recursos=recursos)
        self.assertEqual([(m["nombre"], m["modalidad"]) for m in comfy], [("DreamShaper XL", "imagen"), ("H3", "video")])
        self.assertEqual([m["nombre"] for m in estado_sistema.modelos_instalados_de("mflux", {}, cat, recursos=recursos)],
                         ["o/flux2-klein"])
        self.assertEqual(estado_sistema.modelos_instalados_de("mflux", {}, cat, recursos=recursos)[0]["repo"], "o/flux2-klein",
                         "sin su repositorio, la app no sabe que la copia del disco es este mismo modelo")
        self.assertEqual([m["id"] for m in estado_sistema.modelos_instalados_de("llamacpp", {}, cat, recursos=[])],
                         ["otro", "qwen"])
        with parches_motores.parchear(motores, "instalado", lambda i: True), \
                mock.patch.object(pesos_presentes, "del_servicio", lambda _modelo: True):
            srv = estado_sistema.modelos_instalados_de("egemma", motores.registro()["egemma"], {}, recursos=[])
        self.assertEqual((srv[0]["nombre"], srv[0]["modalidad"]), ("EmbeddingGemma 2", "embeddings"))

    def test_modalidad_declarada_por_las_plantillas_de_cada_recurso(self):
        """Música y voz son lo que declaran sus plantillas, no «imagen»; un componente no es modelo."""
        plantillas = {
            "ace-step15-txt2music@v1": {"id": "ace-step15-txt2music", "version": 1, "motor": "comfyui",
                                        "tipo": "musica", "familias": ["ace_step15"], "requiere_modelo": True},
            "h3-t2v@v1": {"id": "h3-t2v", "version": 1, "motor": "comfyui", "tipo": "video",
                          "familias": ["h3"], "requiere_modelo": True},
            "h3-txt2img@v1": {"id": "h3-txt2img", "version": 1, "motor": "comfyui", "tipo": "imagen",
                              "familias": ["h3"], "requiere_modelo": True},
            "kokoro-tts@v1": {"id": "kokoro-tts", "version": 1, "motor": "mlx-audio", "tipo": "audio_voz",
                              "familias": ["kokoro"], "requiere_modelo": True},
            "yue2-cover@v1": {"id": "yue2-cover", "version": 1, "motor": "comfyui", "tipo": "musica",
                              "familias": ["yue2"], "requiere_modelo": True},
        }
        recursos = [
            {"id": "checkpoints/h/ace.safetensors", "nombre": "ACE-Step", "motor": "comfyui", "carpeta": "checkpoints",
             "familia": "ace_step15", "plantillas": ["ace-step15-txt2music@v1"], "requisitos": None},
            {"id": "diffusion_models/h/h3.safetensors", "nombre": "H3", "motor": "comfyui",
             "carpeta": "diffusion_models", "familia": "h3", "plantillas": ["h3-t2v@v1", "h3-txt2img@v1"],
             "requisitos": {"memoria_estimada_bytes": 12 * 1073741824}},
            {"id": "vae/ae.safetensors", "nombre": "ae", "motor": "comfyui", "carpeta": "vae",
             "familia": None, "plantillas": [], "componente_de": [{"plantilla": "h3-txt2img@v1", "componente": "vae"}]},
            {"id": "hf:mlx-community/Kokoro@abc", "nombre": "Kokoro", "motor": "mlx-audio", "carpeta": "huggingface",
             "familia": "kokoro", "plantillas": ["kokoro-tts@v1"]},
        ]
        comfy = estado_sistema.modelos_instalados_de("comfyui", {}, {}, recursos=recursos, plantillas=plantillas)
        self.assertEqual([(m["nombre"], m["modalidad"]) for m in comfy], [("ACE-Step", "musica"), ("H3", "video")])
        # Un modelo que sirve a vídeo e imagen declara las dos; los recuentos salen de ahí.
        self.assertEqual(comfy[1]["modalidades"], ["video", "imagen"])
        self.assertEqual(comfy[1]["memoria_gib"], 12.0)
        voz = estado_sistema.modelos_instalados_de("mlx-audio", {}, {}, recursos=recursos, plantillas=plantillas)
        self.assertEqual([(m["nombre"], m["modalidad"]) for m in voz], [("Kokoro", "audio_voz")])
        # El inventario no mezcla piezas (VAE, codificadores) con modelos sueltos.
        self.assertNotIn("vae/ae.safetensors", [m["id"] for m in comfy])

    def test_chat_con_vision_declara_multimodal(self):
        cat = {"hy4": {"motor": "omlx", "nombre": "Hy4", "vision": True},
               "plano": {"motor": "omlx", "nombre": "Plano", "vision": False}}
        filas = estado_sistema.modelos_instalados_de("omlx", {}, cat, recursos=[])
        self.assertEqual([(m["id"], m["modalidades"]) for m in filas],
                         [("hy4", ["texto", "multimodal"]), ("plano", ["texto"])])

    def test_el_3d_instalado_aparece_con_su_modelo_declarado(self):
        """IDOL es el modelo 3D instalado; antes no aparecía ninguno."""
        with parches_motores.parchear(motores, "instalado", lambda i: i == "idol-sdk"), \
                mock.patch.object(pesos_presentes, "del_bloque", lambda _bloque: True):
            filas = estado_sistema.modelos_instalados_de("idol-sdk", motores.registro()["idol-sdk"], {}, recursos=[])
        self.assertEqual([(m["id"], m["modalidad"], m["fuente"]) for m in filas], [("idol", "3d", "motor")])



if __name__ == "__main__":
    unittest.main()
