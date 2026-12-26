"""LoRAs en Vídeo.

Cubre, con archivos temporales y sin red:
- la familia MiniMax H3 por cabecera safetensors (metadatos o firma del DiT), general para cualquier LoRA o
  checkpoint;
- el nombre presentable de un checkpoint HF que no se nombra a sí mismo (`s3` → «Sulphur-3»);
- `compatible_con` con los dos expertos de Wan 2.2 A14B y con MiniMax H3;
- el contrato publica `fps`, `restricciones` y `lora_modelos`;
- el destino `alto`/`bajo` de `_loras` y el rechazo de un destino que no existe;
- un peso de difusión guardado en checkpoints: se ofrece como modelo y se enlaza en diffusion_models al validar;
- las métricas de vídeo usan los fps de la plantilla, no 24 fijos.
"""
from __future__ import annotations

import hashlib
import json
import os
import shutil
import struct
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

LIB = os.environ.get("GESTOR_LIB") or str(Path(__file__).resolve().parents[2])
sys.path.insert(0, LIB)

from gestor_modelos import rutas  # noqa: E402
NVME_PRUEBAS = rutas.NVME_PRUEBAS


def escribir_safetensors(ruta: str, metadata: dict | None = None, claves=()) -> None:
    """Cabecera safetensors mínima y válida: los nombres y los metadatos que lee el inventario. Sin claves lleva un
    tensor de relleno, porque un safetensors sin ninguno no es un archivo que un motor pueda cargar."""
    cabecera: dict = {"__metadata__": metadata or {}}
    for clave in claves or ("peso.de.prueba",):
        cabecera[clave] = {"dtype": "F16", "shape": [1], "data_offsets": [0, 2]}
    datos = json.dumps(cabecera, ensure_ascii=False).encode("utf-8")
    with open(ruta, "wb") as f:
        f.write(struct.pack("<Q", len(datos)))
        f.write(datos)
        f.write(b"\0\0")


class Base(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import generar, generar_reglas, rutas
        if not rutas.aislado():
            raise AssertionError("prueba sin GESTOR_PRUEBA")
        self.g, self.rutas = generar, rutas
        os.makedirs(NVME_PRUEBAS, exist_ok=True)
        self.raiz = tempfile.mkdtemp(prefix="ue1-", dir=NVME_PRUEBAS)
        self.addCleanup(shutil.rmtree, self.raiz, True)
        for nombre, valor in (("IMAGEN", os.path.join(self.raiz, "imagen")),
                              ("HF_HUB", os.path.join(self.raiz, "hub")),
                              ("GENERACIONES", os.path.join(self.raiz, "generaciones"))):
            p = mock.patch.object(self.rutas, nombre, valor)
            p.start()
            self.addCleanup(p.stop)
        self.dir_plantillas = os.path.join(self.raiz, "plantillas")
        os.makedirs(self.dir_plantillas, exist_ok=True)
        p = mock.patch.object(generar_reglas, "DIR_PLANTILLAS", self.dir_plantillas)
        p.start()
        self.addCleanup(p.stop)

    def archivo(self, rel: str, metadata: dict | None = None, claves=()) -> str:
        ruta = os.path.join(self.rutas.IMAGEN, rel)
        os.makedirs(os.path.dirname(ruta), exist_ok=True)
        escribir_safetensors(ruta, metadata, claves)
        return rel

    def ficha_civitai(self, rel: str, base: str, nombre: str | None = None) -> None:
        ruta = os.path.join(self.rutas.IMAGEN, rel) + ".civitai.json"
        with open(ruta, "w", encoding="utf-8") as f:
            json.dump({"origen": "civitai", "nombre": nombre or os.path.basename(rel), "baseModel": base}, f)

    def sidecar_hf(self, rel: str, repo: str) -> None:
        ruta = os.path.join(self.rutas.IMAGEN, rel) + ".hf.json"
        with open(ruta, "w", encoding="utf-8") as f:
            json.dump({"origen": "huggingface", "repo": repo, "revision": "a" * 40,
                       "archivo": os.path.basename(rel)}, f)

    def plantilla(self, id_: str, **campos) -> dict:
        p = {"id": id_, "version": 1, "motor": "comfyui", "tipo": "video", "modo": "txt2vid",
             "familias": ["h3"], "fps": 24, "admite_negativo": False, "carpeta_modelo": "diffusion_models",
             "requiere_modelo": True, "requiere_prompt": True, "admite_loras": False,
             "entradas_requeridas": [], "componentes": {}, "parametros": {}, "restricciones": []}
        p.update(campos)
        with open(os.path.join(self.dir_plantillas, f"{id_}@v{p['version']}.json"), "w", encoding="utf-8") as f:
            json.dump(p, f)
        return p

    def recursos(self) -> dict:
        c = self.g.recursos_contrato()
        self.assertIsNone(c["error"])
        return c


class TestFamiliaPorCabecera(Base):
    def test_lora_h3_por_metadatos_sin_nombre_h3(self):
        rel = self.archivo("loras/huggingface/s3_raw_lora.safetensors",
                           metadata={"minimax_h3_variant": "fl2va", "minimax_h3_kind": "extracted"},
                           claves=("lora_unet_blocks_0_attn_qkv_proj.lora_down.weight",))
        self.sidecar_hf(rel, "SulphurAI/Sulphur-3")
        r = next(x for x in self.recursos()["recursos"] if x["id"] == rel)
        self.assertEqual(r["familia"], "h3")
        self.assertEqual(r["familia_fuente"], "cabecera")
        self.assertEqual(r["nombre"], "s3_raw_lora.safetensors")
        self.assertEqual(r["origen"], "huggingface")

    def test_checkpoint_h3_por_firma_de_tensores_y_nombre_del_repo(self):
        rel = self.archivo("checkpoints/huggingface/s3.safetensors", claves=(
            "adaln_t_table", "audio_patch_proj.bias", "blocks.0.attn.qkv_proj.weight"))
        self.sidecar_hf(rel, "SulphurAI/Sulphur-3")
        r = next(x for x in self.recursos()["recursos"] if x["id"] == rel)
        self.assertEqual((r["familia"], r["familia_fuente"], r["nombre"]), ("h3", "cabecera", "Sulphur-3"))

    def test_checkpoint_completo_no_se_toma_por_modelo_de_difusion(self):
        rel = self.archivo("checkpoints/huggingface/completo.safetensors", claves=(
            "adaln_t_table", "blocks.0.attn.qkv_proj.weight", "first_stage_model.decoder.weight"))
        r = next(x for x in self.recursos()["recursos"] if x["id"] == rel)
        self.assertIsNone(r["familia"])

    def test_vae_con_nombre_corto_conserva_su_archivo(self):
        rel = self.archivo("vae/huggingface/ae.safetensors", metadata={"minimax_h3_te": "{}"})
        self.sidecar_hf(rel, "Comfy-Org/Z-Image-Turbo")
        r = next(x for x in self.recursos()["recursos"] if x["id"] == rel)
        self.assertEqual((r["familia"], r["nombre"]), ("h3", "ae.safetensors"))


class TestCompatibleCon(Base):
    def test_sulphur_compatible_con_h3_y_en_sus_plantillas(self):
        self.plantilla("h3-t2v", admite_loras=True)
        modelo = self.archivo("diffusion_models/huggingface/minimax_h3_int8.safetensors",
                              metadata={"minimax_h3_variant": "fl2va"},
                              claves=("adaln_t_table", "blocks.0.attn.qkv_proj.weight"))
        lora = self.archivo("loras/huggingface/s3_raw_lora.safetensors",
                            metadata={"minimax_h3_variant": "fl2va"})
        c = self.recursos()
        por = {x["id"]: x for x in c["recursos"]}
        self.assertEqual(por[modelo]["plantillas"], ["h3-t2v@v1"])
        self.assertEqual(por[lora]["plantillas"], ["h3-t2v@v1"])
        self.assertEqual([x["modelo"] for x in por[lora]["compatible_con"]], [modelo])

    def test_wan_generica_empareja_alto_y_bajo(self):
        self.plantilla("wan22-14b-t2v", familias=["wan22_t2v_alto"], fps=16, admite_loras=True,
                       restricciones=[["pasos_alto", "<", "pasos"]],
                       lora_modelos={"alto": {"familias": ["wan22_t2v_alto", "wan22_t2v"]},
                                     "bajo": {"familias": ["wan22_t2v_bajo", "wan22_t2v"]}},
                       componentes={"modelo_bajo": {"carpeta": "diffusion_models",
                                                    "familia": "wan22_t2v_bajo"}},
                       parametros={"pasos": {"tipo": "entero", "min": 2, "max": 50, "defecto": 20},
                                   "pasos_alto": {"tipo": "entero", "min": 1, "max": 49, "defecto": 10},
                                   "guia": {"tipo": "real", "min": 1, "max": 10, "defecto": 3.5}})
        alto = self.archivo("diffusion_models/huggingface/wan2.2_t2v_high_noise_14B.safetensors")
        bajo = self.archivo("diffusion_models/huggingface/wan2.2_t2v_low_noise_14B.safetensors")
        lora = self.archivo("loras/huggingface/wan_lightx2v.safetensors")
        self.ficha_civitai(lora, "Wan Video 2.2 T2V-A14B", "Wan lightx2v")
        c = self.recursos()
        por = {x["id"]: x for x in c["recursos"]}
        # El experto bajo no tiene plantillas como modelo principal, pero sí `componente_de`.
        self.assertEqual(por[bajo]["plantillas"], [])
        self.assertIn({"plantilla": "wan22-14b-t2v@v1", "componente": "modelo_bajo"}, por[bajo]["componente_de"])
        pareja = {x["modelo"] for x in por[lora]["compatible_con"]}
        self.assertEqual(pareja, {alto, bajo})
        self.assertIn("dos modelos", por[lora]["compatible_con"][0]["motivo"])
        t = next(p for p in c["plantillas"] if p["id"] == "wan22-14b-t2v")
        self.assertEqual(t["fps"], 16.0)
        self.assertEqual(t["restricciones"], [["pasos_alto", "<", "pasos"]])
        self.assertEqual(t["lora_modelos"]["bajo"]["familias"], ["wan22_t2v_bajo", "wan22_t2v"])


class TestLorasDestino(Base):
    def setUp(self):
        super().setUp()
        self.p = self.plantilla("wan22-14b-t2v", familias=["wan22_t2v_alto"], fps=16, admite_loras=True,
                                lora_modelos={"alto": {"familias": ["wan22_t2v_alto", "wan22_t2v"]},
                                              "bajo": {"familias": ["wan22_t2v_bajo", "wan22_t2v"]}})
        self.lora = self.archivo("loras/huggingface/wan_lightx2v.safetensors")
        self.ficha_civitai(self.lora, "Wan Video 2.2 T2V-A14B", "Wan lightx2v")
        self.sha = hashlib.sha256(open(os.path.join(self.rutas.IMAGEN, self.lora), "rb").read()).hexdigest()
        self.inventario = [{"id": self.lora, "carpeta": "loras", "motor": "comfyui",
                            "nombre": "wan_lightx2v.safetensors", "familia": "wan22_t2v",
                            "sha256": self.sha, "bytes": 2}]

    def test_destino_alto_y_bajo_valen(self):
        for destino in ("alto", "bajo"):
            loras = self.g._loras({"loras": [{"id": self.lora, "sha256": self.sha, "modelo": destino}]},
                                  self.p, "wan22_t2v_alto", self.inventario)
            self.assertEqual(loras[0][1]["modelo"], destino)

    def test_destino_inexistente_y_ausente_se_rechazan(self):
        with self.assertRaises(self.g.ErrorEntrada) as c:
            self.g._loras({"loras": [{"id": self.lora, "sha256": self.sha, "modelo": "medio"}]},
                          self.p, "wan22_t2v_alto", self.inventario)
        self.assertEqual(c.exception.codigo, "entrada")
        with self.assertRaises(self.g.ErrorEntrada) as c:
            self.g._loras({"loras": [{"id": self.lora, "sha256": self.sha}]},
                          self.p, "wan22_t2v_alto", self.inventario)
        self.assertEqual(c.exception.codigo, "entrada")


class TestPesoDeDifusionEnCheckpoints(Base):
    def test_se_ofrece_y_se_enlaza_al_validar(self):
        self.plantilla("h3-t2v")
        rel = self.archivo("checkpoints/huggingface/s3.safetensors", claves=(
            "adaln_t_table", "blocks.0.attn.qkv_proj.weight"))
        sha = hashlib.sha256(open(os.path.join(self.rutas.IMAGEN, rel), "rb").read()).hexdigest()
        c = self.recursos()
        recurso = next(x for x in c["recursos"] if x["id"] == rel)
        self.assertEqual(recurso["plantillas"], ["h3-t2v@v1"])
        receta, _, _ = self.g.validar({
            "version_contrato": 1, "tipo": "video", "modo": "txt2vid", "motor_id": "comfyui",
            "plantilla": {"id": "h3-t2v", "version": 1},
            "modelo": {"id": rel, "sha256": sha}, "prompt": "un faro", "parametros": {}})
        self.assertEqual(receta["modelo"]["id"], "diffusion_models/huggingface/s3.safetensors")
        self.assertTrue(os.path.isfile(os.path.join(self.rutas.IMAGEN, "diffusion_models/huggingface/s3.safetensors")))


class TestFPSMetricas(Base):
    def test_metricas_usan_los_fps_de_la_plantilla(self):
        plantilla = self.plantilla("wan22-14b-t2v", familias=["wan22_t2v_alto"], fps=16)
        receta = {"motor_id": "comfyui", "plantilla": {"id": "wan22-14b-t2v", "version": 1},
                  "parametros": {"fotogramas": 81, "pasos": 10, "ancho": 640, "alto": 640}}
        m = self.g.metricas_video({"listo": 5.0, "aceptado": 6.0, "primer_paso": 16.0, "fin": 56.0},
                                  0.0, receta, [{"bytes": 1000}])
        self.assertEqual((m["fps"], m["duracion_clip_s"]), (16.0, round(81 / 16, 2)))
        self.assertEqual(plantilla["fps"], 16)

    def test_sin_plantilla_conserva_el_valor_de_h3(self):
        m = self.g.metricas_video({"listo": 1.0, "aceptado": 1.5, "primer_paso": 2.0, "fin": 12.0}, 0.0,
                                  {"motor_id": "comfyui", "parametros": {"fotogramas": 120, "pasos": 8}},
                                  [])
        self.assertEqual((m["fps"], m["duracion_clip_s"]), (24.0, 5.0))
