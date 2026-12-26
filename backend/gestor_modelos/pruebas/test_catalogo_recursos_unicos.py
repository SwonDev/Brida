"""Los alias de un mismo archivo físico aparecen una sola vez en el catálogo."""
from __future__ import annotations

import json
import os
import shutil
import struct
import tempfile
import unittest
from pathlib import Path
from unittest import mock

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
NVME_PRUEBAS = os.environ.get("GESTOR_TMP_PRUEBAS")


class TestCatalogoRecursosUnicos(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import generar, rutas

        if not rutas.aislado():
            raise AssertionError("prueba sin GESTOR_PRUEBA")
        self.generar = generar
        self.rutas = rutas
        raiz_pruebas = NVME_PRUEBAS or rutas.NVME_PRUEBAS
        os.makedirs(raiz_pruebas, exist_ok=True)
        self.raiz = tempfile.mkdtemp(prefix="catalogo-unico-", dir=raiz_pruebas)
        self.addCleanup(shutil.rmtree, self.raiz, True)
        self.parches = [
            mock.patch.object(rutas, "IMAGEN", os.path.join(self.raiz, "imagen")),
            mock.patch.object(rutas, "HF_HUB", os.path.join(self.raiz, "hub")),
        ]
        for parche in self.parches:
            parche.start()
            self.addCleanup(parche.stop)

    def _peso(self, ruta: str, sidecar: dict, contenido: bytes = b"pesos de prueba", entero: bytes | None = None) -> str:
        absoluto = os.path.join(self.rutas.IMAGEN, ruta)
        os.makedirs(os.path.dirname(absoluto), exist_ok=True)
        from gestor_modelos.pruebas import casos_deteccion as banco
        with open(absoluto, "wb") as archivo:
            archivo.write(entero or banco.pesos(ruta, contenido))
        with open(absoluto + ".hf.json", "w", encoding="utf-8") as archivo:
            json.dump(sidecar, archivo)
        return absoluto

    def test_colapsa_aliases_de_modelo_y_lora_conservando_nombre_legible(self):
        cabecera = json.dumps({
            "__metadata__": {"ss_base_model_version": "MiniMaxAI/MiniMax-H3"},
            "adaln_t_table": {"dtype": "F32", "shape": [1], "data_offsets": [0, 0]},
            "blocks.0.attn.qkv_proj.weight": {"dtype": "F32", "shape": [1], "data_offsets": [0, 0]},
        }).encode("utf-8")
        checkpoint = self._peso(
            "checkpoints/huggingface/s3.safetensors",
            {"repo": "SulphurAI/Sulphur-3", "revision": "a" * 40, "base": "MiniMaxAI/MiniMax-H3"},
            entero=struct.pack("<Q", len(cabecera)) + cabecera,
        )
        diffusion = os.path.join(self.rutas.IMAGEN, "diffusion_models/huggingface/s3.safetensors")
        os.makedirs(os.path.dirname(diffusion), exist_ok=True)
        os.symlink(checkpoint, diffusion)

        lora = self._peso(
            "loras/huggingface/s3_raw_lora.safetensors",
            {"repo": "SulphurAI/Sulphur-3", "revision": "a" * 40, "base": "MiniMaxAI/MiniMax-H3",
             "palabras": ["sulphur_style"]},
        )
        lora_alias = os.path.join(self.rutas.IMAGEN, "loras/alias/s3_raw_lora.safetensors")
        os.makedirs(os.path.dirname(lora_alias), exist_ok=True)
        os.symlink(lora, lora_alias)

        contrato = self.generar.recursos_contrato()
        self.assertIsNone(contrato["error"])
        checkpointes = [r for r in contrato["recursos"] if r["nombre"] == "Sulphur-3"]
        loras = [r for r in contrato["recursos"] if r["carpeta"] == "loras"]

        self.assertEqual([r["id"] for r in checkpointes], ["checkpoints/huggingface/s3.safetensors"])
        self.assertEqual(checkpointes[0]["nombre"], "Sulphur-3")
        self.assertIn("h3-t2v@v1", checkpointes[0]["plantillas"])
        self.assertEqual([r["id"] for r in loras], ["loras/huggingface/s3_raw_lora.safetensors"])
        self.assertEqual(loras[0]["palabras"], ["sulphur_style"])
        self.assertTrue(any(x["modelo"] == checkpointes[0]["id"] for x in loras[0]["compatible_con"]))
        h3 = next(p for p in contrato["plantillas"] if p["id"] == "h3-t2v")
        self.assertEqual(h3["loras_obligatorias"][0]["id"], "loras/huggingface/s3_raw_lora.safetensors")
        self.assertEqual(h3["loras_recomendadas"][0]["pasos_sugeridos"], 8)

    def test_sidecars_publican_pesos_aceleracion_y_triggers_sin_inferirlos_del_nombre(self):
        self._peso(
            "loras/huggingface/h3_style_8steps.safetensors",
            {"repo": "org/estilo", "revision": "b" * 40, "base": "MiniMaxAI/MiniMax-H3",
             "trigger_words": ["sulphur_style", "Sulphur_Style", "h3 mood"],
             "recommended_weight": 0.75, "recommended_clip_weight": 0.4,
             "accelerator": True, "recommended_steps": 8, "recommended_cfg": 4.5},
        )
        civitai = self._peso(
            "loras/civitai/estilo-normal.safetensors",
            {"baseModel": "SDXL 1.0", "trainedWords": ["portrait", "Portrait"],
             "weight": 3.0, "clip_weight": 0.25, "accelerator": False, "steps": 8, "cfg": 6.0},
        )
        with open(civitai + ".hf.json", "w", encoding="utf-8") as archivo:
            json.dump({}, archivo)
        with open(civitai + ".civitai.json", "w", encoding="utf-8") as archivo:
            json.dump({"baseModel": "SDXL 1.0", "trainedWords": ["portrait", "Portrait"],
                       "weight": 3.0, "clip_weight": 0.25, "accelerator": False, "steps": 8, "cfg": 6.0}, archivo)

        recursos = {recurso["id"]: recurso for recurso in self.generar.recursos() if recurso["carpeta"] == "loras"}
        hf = recursos["loras/huggingface/h3_style_8steps.safetensors"]
        civ = recursos["loras/civitai/estilo-normal.safetensors"]
        self.assertEqual(hf["palabras"], ["sulphur_style", "h3 mood"])
        self.assertEqual((hf["peso_recomendado"], hf["peso_clip_recomendado"], hf["aceleradora"],
                          hf["pasos_sugeridos"], hf["cfg_sugerido"]), (0.75, 0.4, True, 8, 4.5))
        self.assertEqual(civ["palabras"], ["portrait"])
        self.assertIsNone(civ["peso_recomendado"])  # fuera del rango que admite generar
        self.assertEqual((civ["peso_clip_recomendado"], civ["aceleradora"], civ["pasos_sugeridos"],
                          civ["cfg_sugerido"]), (0.25, False, 8, 6.0))

    def test_un_peso_cortado_no_se_ofrece_y_uno_que_no_se_deja_mirar_no_desaparece(self):
        """Ofrecer un archivo a medio copiar acabaría en un error en mitad de la creación."""
        from gestor_modelos.pruebas import casos_deteccion as banco
        for nombre in ("entero", "cortado", "sin-permiso"):
            self._peso(f"checkpoints/{nombre}.safetensors", {"repo": f"org/{nombre}"}, contenido=nombre.encode())
        carpeta = Path(self.rutas.IMAGEN, "checkpoints")
        (carpeta / "cortado.safetensors").write_bytes(banco.pesos("x.safetensors", b"cortado")[:-1])
        (carpeta / "sin-permiso.safetensors").chmod(0)
        self.addCleanup((carpeta / "sin-permiso.safetensors").chmod, 0o600)
        with mock.patch.object(self.rutas, "dentro_nvme", lambda _r: True):
            ofrecidos = {r["archivo"] for r in self.generar.recursos()}
        self.assertEqual(ofrecidos, {"entero.safetensors", "sin-permiso.safetensors"})


if __name__ == "__main__":
    unittest.main()
