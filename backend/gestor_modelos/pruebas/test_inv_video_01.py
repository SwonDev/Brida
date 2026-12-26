"""El inventario de generación ve los modelos de vídeo y sus piezas de la caché de Hugging Face.

Árbol de HF de fixture dentro del sandbox (GESTOR_PRUEBA) con la estructura real de `huggingface/hub`
(`blobs/<sha256>`, `snapshots/<revisión>/` con enlaces relativos y `refs/<rama>`): Comfy-Org/Wan-2.2 y
SulphurAI/Sulphur-3 sin `refs/` (como están en la caché real), Comfy-Org/MiniMax-H3 con `refs/main` y una
instantánea vieja, un repo de MFLUX y un DiT de MiniMax H3 sin nombre. Sulphur-3 está enlazado en AI/imagen. La
detección de ComfyUI se simula: estas pruebas no arrancan ningún proceso ni descargan nada.
"""
from __future__ import annotations

import hashlib
import json
import os
import shutil
import struct
import tempfile
import unittest
from unittest import mock

from gestor_modelos import rutas
from gestor_modelos.pruebas import casos_deteccion as banco

REV_WAN = "5" * 40
REV_H3 = "6" * 40
REV_H3_VIEJA = "4" * 40
REV_SULPHUR = "9" * 40
REV_MFLUX = "c" * 40
REV_SIN_NOMBRE = "d" * 40
REV_FLUX_COMFY = "e" * 40
DIT_H3 = ["adaln_t_table", "blocks.0.attn.qkv_proj.weight", "blocks.0.mlp.weight", "video_patch_proj.weight"]


def _safetensors(ruta: str, claves: list[str]) -> None:
    cab = json.dumps({c: {"dtype": "F16", "shape": [1], "data_offsets": [0, 2]} for c in claves}).encode()
    with open(ruta, "wb") as f:
        f.write(struct.pack("<Q", len(cab)) + cab + b"\0\0")


def _blob(raiz: str, repo: str, nombre: str, claves: list[str]) -> str:
    """Crea el blob de la caché (`blobs/<sha256>`) de un archivo, con nombre de contenido como hace HF."""
    carpeta = os.path.join(raiz, "models--" + repo.replace("/", "--"), "blobs")
    os.makedirs(carpeta, exist_ok=True)
    blob = os.path.join(carpeta, hashlib.sha256(f"{repo}/{nombre}".encode()).hexdigest())
    _safetensors(blob, claves)
    return blob


def _enlace_snapshot(raiz: str, repo: str, rev: str, ruta_en_snap: str, blob: str) -> None:
    destino = os.path.join(raiz, "models--" + repo.replace("/", "--"), "snapshots", rev, ruta_en_snap)
    os.makedirs(os.path.dirname(destino), exist_ok=True)
    os.symlink(os.path.relpath(blob, os.path.dirname(destino)), destino)


def _ref(raiz: str, repo: str, rev: str, rama: str = "main") -> None:
    """Escribe `refs/<rama>` con su revisión, como deja la caché real de `huggingface_hub`."""
    carpeta = os.path.join(raiz, "models--" + repo.replace("/", "--"), "refs")
    os.makedirs(carpeta, exist_ok=True)
    with open(os.path.join(carpeta, rama), "w") as f:
        f.write(rev)


class TestCacheVideo(unittest.TestCase):
    def setUp(self):
        from gestor_modelos import componentes, generar
        if not rutas.aislado():
            raise AssertionError("prueba sin GESTOR_PRUEBA")
        self.generar, self.comp = generar, componentes
        # Los pesos de prueba viven en el scratch de la biblioteca (`NVME_PRUEBAS`), no dentro del sandbox: `dentro_nvme`
        # rechaza las rutas del propio sandbox, igual que hace con el estado.
        base = tempfile.mkdtemp(prefix="inv-video-01-", dir=rutas.NVME_PRUEBAS)
        self.addCleanup(shutil.rmtree, base, True)
        self.hub = os.path.join(base, "hub")
        self.imagen = os.path.join(base, "imagen")
        os.makedirs(self.imagen)
        self._parches = [mock.patch.object(rutas, "HF_HUB", self.hub), mock.patch.object(rutas, "IMAGEN", self.imagen)]
        for p in self._parches:
            p.start()
        self.addCleanup(lambda: [p.stop() for p in self._parches])
        self.blobs = {}
        self._fixture_cache()

    def _fixture_cache(self):
        b = self.blobs
        b["wan_dit"] = _blob(self.hub, "Comfy-Org/Wan-2.2", "wan2.2_ti2v_5B_fp16", ["blocks.0.self_attn.q.weight"])
        b["wan_vae"] = _blob(self.hub, "Comfy-Org/Wan-2.2", "wan2.2_vae", ["decoder.conv1.weight"])
        _enlace_snapshot(self.hub, "Comfy-Org/Wan-2.2", REV_WAN, "split_files/diffusion_models/wan2.2_ti2v_5B_fp16.safetensors", b["wan_dit"])
        _enlace_snapshot(self.hub, "Comfy-Org/Wan-2.2", REV_WAN, "split_files/vae/wan2.2_vae.safetensors", b["wan_vae"])
        b["h3_qwen"] = _blob(self.hub, "Comfy-Org/MiniMax-H3", "qwen3vl_32b_minimax_h3_int8_convrot", ["model.layers.0.weight"])
        b["h3_vvae"] = _blob(self.hub, "Comfy-Org/MiniMax-H3", "minimax_h3_video_vae_fp16", ["decoder.conv_in.weight"])
        b["h3_avae"] = _blob(self.hub, "Comfy-Org/MiniMax-H3", "minimax_h3_audio_vae_fp32", ["decoder.weight"])
        b["h3_dit"] = _blob(self.hub, "Comfy-Org/MiniMax-H3", "minimax_h3_fl2va_pruned_int8_convrot", DIT_H3)
        _enlace_snapshot(self.hub, "Comfy-Org/MiniMax-H3", REV_H3, "text_encoders/qwen3vl_32b_minimax_h3_int8_convrot.safetensors", b["h3_qwen"])
        _enlace_snapshot(self.hub, "Comfy-Org/MiniMax-H3", REV_H3, "vae/minimax_h3_video_vae_fp16.safetensors", b["h3_vvae"])
        _enlace_snapshot(self.hub, "Comfy-Org/MiniMax-H3", REV_H3, "vae/minimax_h3_audio_vae_fp32.safetensors", b["h3_avae"])
        _enlace_snapshot(self.hub, "Comfy-Org/MiniMax-H3", REV_H3, "diffusion_models/minimax_h3_fl2va_pruned_int8_convrot.safetensors", b["h3_dit"])
        # La caché real no borra la instantánea anterior hasta que se limpia: MiniMax H3 guarda una revisión
        # vieja que `refs/main` ya no apunta, y solo la apuntada cuenta.
        b["h3_vae_viejo"] = _blob(self.hub, "Comfy-Org/MiniMax-H3", "minimax_h3_video_vae_fp16_viejo", ["decoder.conv_in.weight"])
        _enlace_snapshot(self.hub, "Comfy-Org/MiniMax-H3", REV_H3_VIEJA, "vae/minimax_h3_video_vae_fp16_viejo.safetensors", b["h3_vae_viejo"])
        _ref(self.hub, "Comfy-Org/MiniMax-H3", REV_H3)
        # Lo que NO cuenta: un repo diffusers (su vae/ es de otra arquitectura) y un shard suelto de un LLM.
        flux_vae = _blob(self.hub, "ejemplo/flux-diffusers", "diffusion_pytorch_model", ["encoder.weight"])
        _enlace_snapshot(self.hub, "ejemplo/flux-diffusers", "7" * 40, "vae/diffusion_pytorch_model.safetensors", flux_vae)
        os.makedirs(os.path.join(self.hub, "models--ejemplo--flux-diffusers", "snapshots", "7" * 40), exist_ok=True)
        with open(os.path.join(self.hub, "models--ejemplo--flux-diffusers", "snapshots", "7" * 40, "model_index.json"), "w") as f:
            f.write("{}")
        shard = _blob(self.hub, "ejemplo/llm", "model-00001", ["model.embed_tokens.weight"])
        _enlace_snapshot(self.hub, "ejemplo/llm", "8" * 40, "model-00001-of-00002.safetensors", shard)
        # Un repo de MFLUX (transformer/ y vae/, sin model_index.json): sus pesos son de Flux, no piezas de ComfyUI.
        b["mflux_vae"] = _blob(self.hub, "mflux-community/flux2-klein-4b-mflux-q4", "flux2_klein_vae", ["encoder.weight"])
        b["mflux_dit"] = _blob(self.hub, "mflux-community/flux2-klein-4b-mflux-q4", "flux2_klein_transformer", ["blocks.0.attn.qkv_proj.weight"])
        _enlace_snapshot(self.hub, "mflux-community/flux2-klein-4b-mflux-q4", REV_MFLUX, "vae/flux2_klein_vae.safetensors", b["mflux_vae"])
        _enlace_snapshot(self.hub, "mflux-community/flux2-klein-4b-mflux-q4", REV_MFLUX, "transformer/flux2_klein_transformer.safetensors", b["mflux_dit"])
        # Un repo de Flux para ComfyUI (diffusion_models/ y vae/, sin transformer/ ni model_index.json): no es MFLUX.
        b["flux_comfy_dit"] = _blob(self.hub, "ejemplo/flux-comfy", "flux_comfy", ["blocks.0.attn.qkv_proj.weight"])
        b["flux_comfy_vae"] = _blob(self.hub, "ejemplo/flux-comfy", "flux_comfy_vae", ["decoder.conv1.weight"])
        _enlace_snapshot(self.hub, "ejemplo/flux-comfy", REV_FLUX_COMFY, "diffusion_models/flux_comfy.safetensors", b["flux_comfy_dit"])
        _enlace_snapshot(self.hub, "ejemplo/flux-comfy", REV_FLUX_COMFY, "vae/flux_comfy_vae.safetensors", b["flux_comfy_vae"])
        # Un DiT con la firma de MiniMax H3 cuyo nombre no dice nada: la familia tiene que salir de la
        # cabecera.
        b["sin_nombre"] = _blob(self.hub, "ejemplo/derivado-sin-nombre", "pesos", DIT_H3)
        _enlace_snapshot(self.hub, "ejemplo/derivado-sin-nombre", REV_SIN_NOMBRE, "diffusion_models/pesos.safetensors", b["sin_nombre"])
        # Sulphur-3 (SulphurAI/Sulphur-3) ya enlazado en AI/imagen: en checkpoints (con su sidecar) y en diffusion_models.
        b["s3"] = _blob(self.hub, "SulphurAI/Sulphur-3", "s3", DIT_H3)
        _enlace_snapshot(self.hub, "SulphurAI/Sulphur-3", REV_SULPHUR, "s3.safetensors", b["s3"])
        for carpeta in ("checkpoints", "diffusion_models"):
            d = os.path.join(self.imagen, carpeta, "huggingface")
            os.makedirs(d, exist_ok=True)
            os.symlink(b["s3"], os.path.join(d, "s3.safetensors"))
        with open(os.path.join(self.imagen, "checkpoints", "huggingface", "s3.safetensors.hf.json"), "w") as f:
            json.dump({"origen": "huggingface", "repo": "SulphurAI/Sulphur-3", "revision": REV_SULPHUR,
                       "archivo": "s3.safetensors"}, f)

    def _recursos(self):
        return {r["id"]: r for r in self.generar.recursos() if r.get("motor") == "comfyui"}

    def _detectar_simulado(self, rutas_):
        return {r: {"clase": "diffusion_model", "modo": "diffusion_model", "trae_vae": False,
                    "trae_codificador": False, "config": None} for r in rutas_}

    def _mapa_wan_umt5(self):
        """Mapa oficial de ComfyUI mínimo (sin red): el flujo de Wan 5B pide umt5 de Comfy-Org."""
        return {"version_contrato": 1, "comfyui": "0.0-prueba", "plantillas_oficiales": None, "descartadas": 0, "flujos": [{
            "flujo": "video_wan2_2_5B_ti2v", "fuente": "plantilla",
            "principales": [{"nombre": "wan2.2_ti2v_5B_fp16.safetensors", "carpeta": "diffusion_models",
                             "repo": "Comfy-Org/Wan-2.2", "ruta": "split_files/diffusion_models/wan2.2_ti2v_5B_fp16.safetensors", "rama": "main"}],
            "componentes": [{"nombre": "umt5_xxl_fp8_e4m3fn_scaled.safetensors", "carpeta": "text_encoders",
                             "repo": "Comfy-Org/Wan_2.1_ComfyUI_repackaged",
                             "ruta": "split_files/text_encoders/umt5_xxl_fp8_e4m3fn_scaled.safetensors", "rama": "main"}]}]}

    # ── Reconocimiento ────────────────────────────────────────────────────────────────────────────────────────────
    def test_ve_wan_y_h3_sin_enlazar_con_su_familia_y_procedencia(self):
        r = self._recursos()
        wan = r["diffusion_models/huggingface/wan2.2_ti2v_5B_fp16.safetensors"]
        self.assertEqual((wan["familia"], wan["enlazado"], wan["repo"], wan["revision"]),
                         ("wan22_5b", False, "Comfy-Org/Wan-2.2", REV_WAN))
        self.assertTrue(wan["verificado"])
        self.assertEqual(wan["sha256"], os.path.basename(self.blobs["wan_dit"]))
        self.assertEqual(r["vae/huggingface/wan2.2_vae.safetensors"]["carpeta"], "vae")
        self.assertEqual(r["text_encoders/huggingface/qwen3vl_32b_minimax_h3_int8_convrot.safetensors"]["familia"], "h3")
        self.assertEqual(r["vae/huggingface/minimax_h3_video_vae_fp16.safetensors"]["familia"], "h3")
        self.assertEqual(r["vae/huggingface/minimax_h3_audio_vae_fp32.safetensors"]["familia"], "h3")
        self.assertNotIn("text_encoders/huggingface/umt5_xxl_fp8_e4m3fn_scaled.safetensors", r)   # no está: no se inventa

    def test_excluye_repo_diffusers_y_shard_suelto(self):
        r = self._recursos()
        self.assertNotIn("vae/huggingface/diffusion_pytorch_model.safetensors", r, "el vae/ de un repo diffusers no cuenta")
        self.assertFalse(any("model-00001" in x["id"] for x in r.values()), "un shard suelto de LLM no es un modelo")

    def test_excluye_repo_de_mflux_aunque_no_tenga_model_index(self):
        r = self._recursos()
        self.assertNotIn("vae/huggingface/flux2_klein_vae.safetensors", r,
                         "el vae/ de un repo de MFLUX (transformer/ y vae/) no es una pieza de ComfyUI")
        mflux = [x["id"] for x in self.generar.recursos() if x.get("motor") == "mflux"]
        self.assertIn("hf:mflux-community/flux2-klein-4b-mflux-q4@" + REV_MFLUX, mflux,
                      "ese repo se publica como repo de MFLUX, no como piezas de ComfyUI")
        # El límite: un repo de Flux para ComfyUI (vae/ sin transformer/) no es MFLUX, y sus piezas siguen entrando.
        self.assertNotIn("hf:ejemplo/flux-comfy@" + REV_FLUX_COMFY, mflux,
                         "un repo de Flux para ComfyUI no se publica como repo de MFLUX")
        self.assertIn("vae/huggingface/flux_comfy_vae.safetensors", r,
                      "el vae/ de un repo de ComfyUI sí es una pieza de ComfyUI")

    def test_familia_por_cabecera_cuando_el_nombre_no_la_dice(self):
        r = self._recursos()
        sin_nombre = r["diffusion_models/huggingface/pesos.safetensors"]
        self.assertEqual((sin_nombre["familia"], sin_nombre["familia_fuente"]), ("h3", "cabecera"))
        self.assertEqual(sin_nombre["base_modelo"], "MiniMax H3",
                         "un DiT con la firma de H3 que no sale de un repo de H3 es un ajuste suyo")

    def test_resuelve_la_revision_por_refs_y_deja_fuera_la_instantanea_vieja(self):
        r = self._recursos()
        h3_vae = r["vae/huggingface/minimax_h3_video_vae_fp16.safetensors"]
        with open(os.path.join(self.hub, "models--Comfy-Org--MiniMax-H3", "refs", "main")) as f:
            self.assertEqual(h3_vae["revision"], f.read().strip(), "la revisión publicada es la que apunta refs/main")
        self.assertNotIn("vae/huggingface/minimax_h3_video_vae_fp16_viejo.safetensors", r,
                         "la instantánea que refs/main ya no apunta no entra en el inventario")
        # Sin refs/ se usan todas las instantáneas, como en Comfy-Org/Wan-2.2 y SulphurAI/Sulphur-3 de la caché real.
        self.assertFalse(os.path.isdir(os.path.join(self.hub, "models--Comfy-Org--Wan-2.2", "refs")))
        self.assertEqual(r["diffusion_models/huggingface/wan2.2_ti2v_5B_fp16.safetensors"]["revision"], REV_WAN)

    def test_repo_de_un_enlace_sin_sidecar_sale_de_su_ruta_en_la_cache(self):
        # No es solo de vídeo: cualquier enlace sin sidecar toma el repo de su ruta en la caché (antes era None).
        blob = _blob(self.hub, "ejemplo/pesos-sin-sidecar", "ckpt", ["model.diffusion_model.blocks.0.weight"])
        d = os.path.join(self.imagen, "checkpoints", "huggingface")
        os.makedirs(d, exist_ok=True)
        os.symlink(blob, os.path.join(d, "ckpt.safetensors"))
        r = next(x for x in self.generar.recursos() if x["id"] == "checkpoints/huggingface/ckpt.safetensors")
        self.assertEqual((r["repo"], r["revision"], r["enlazado"]), ("ejemplo/pesos-sin-sidecar", None, True))

    def test_plantillas_para_admite_un_peso_de_difusion_guardado_en_checkpoints(self):
        # Misma regla que el contrato: un DiT en checkpoints sirve a la plantilla de difusión; un checkpoint completo
        # (con VAE dentro) no.
        s3 = next(x for x in self.generar.recursos() if x.get("archivo") == "s3.safetensors")
        self.assertEqual(s3["carpeta"], "checkpoints")
        self.assertIn("h3-t2v", [p["id"] for p in self.comp.plantillas_para(s3)])
        completo = _blob(self.hub, "ejemplo/checkpoint-completo", "ckpt", ["first_stage_model.decoder.conv1.weight"])
        self.assertNotIn("h3-t2v", [p["id"] for p in self.comp.plantillas_para({**s3, "ruta_real": completo})])

    def test_sulphur_una_sola_entrada_con_procedencia_y_base_h3(self):
        r = self._recursos()
        s3 = [x for x in r.values() if x.get("archivo") == "s3.safetensors"]
        self.assertEqual(len(s3), 1, "el mismo blob enlazado en dos carpetas es un solo recurso")
        # Regla vigente: gana la ficha más informativa; el checkpoint del fixture tiene sidecar HF.
        self.assertEqual(s3[0]["carpeta"], "checkpoints")
        self.assertEqual((s3[0]["repo"], s3[0]["familia"], s3[0]["base_modelo"]),
                         ("SulphurAI/Sulphur-3", "h3", "MiniMax H3"))
        self.assertTrue(s3[0]["enlazado"])
        self.assertIsNone(r["vae/huggingface/minimax_h3_video_vae_fp16.safetensors"]["base_modelo"],
                          "el propio H3 no declara base: es la base")

    # ── Componentes y estado ──────────────────────────────────────────────────────────────────────────────────────
    def test_sulphur_completo_con_plantilla_h3_y_sus_componentes(self):
        recursos = self.generar.recursos()
        s3 = next(x for x in recursos if x.get("archivo") == "s3.safetensors")
        with mock.patch.object(self.comp, "detectar", self._detectar_simulado):
            plantillas = [p["id"] for p in self.comp.plantillas_para(s3)]
            res = self.comp.resolver(os.path.join(self.imagen, s3["id"]), inventario=recursos,
                                     detectar_fn=self._detectar_simulado, plantilla={"id": "h3-t2v", "version": 1})
        self.assertIn("h3-t2v", plantillas)
        self.assertEqual(res["estado"], "completo", res)
        self.assertEqual(res["faltan"], [], "codificador y VAE de H3 están en la caché: no falta nada")
        self.assertEqual({n["carpeta"] for n in res["necesarios"]}, {"text_encoders", "vae"})

    def test_wan_5b_falta_umt5_y_el_plan_espera_confirmacion_sin_descargar(self):
        recursos = self.generar.recursos()
        wan = next(x for x in recursos if x.get("archivo") == "wan2.2_ti2v_5B_fp16.safetensors")
        with mock.patch.object(self.comp, "detectar", self._detectar_simulado), \
                mock.patch.object(self.comp, "mapa_en_cache", self._mapa_wan_umt5):
            res = self.comp.resolver(wan["ruta_real"], inventario=recursos, detectar_fn=self._detectar_simulado,
                                     m=self._mapa_wan_umt5(), plantilla={"id": "wan22-5b-t2v", "version": 1})
            self.assertEqual(res["estado"], "faltan", res)
            self.assertEqual([f["rol"] for f in res["faltan"]], ["codificador"])
            self.assertEqual(res["faltan"][0]["nombre"], "umt5_xxl_fp8_e4m3fn_scaled.safetensors")
            llamadas = []

            def planificar(datos):
                llamadas.append(datos)
                return {"estado": "listo", "plan_id": "plan-prueba", "huella": "sha256:" + "a" * 64,
                        "referencia": {"hf": {"revision": "c" * 40}}, "destino": {"bytes_necesarios": 5 * 1024 ** 3},
                        "archivos": [{"sha256": "b" * 64}]}
            sal = self.comp.componentes({"version_contrato": 1, "modelo": wan["id"],
                                         "plantilla": {"id": "wan22-5b-t2v", "version": 1}}, planificar=planificar)
        self.assertEqual(sal["estado"], "preparado", sal)
        self.assertTrue(sal["confirmacion"]["requerida"])
        self.assertFalse(sal["confirmacion"]["confirmado"])
        self.assertEqual(len(llamadas), 1, "un plan por componente que falta, y solo ese")
        self.assertEqual(llamadas[0]["origen"], "hf")
        self.assertEqual(llamadas[0]["repo"], "Comfy-Org/Wan_2.1_ComfyUI_repackaged")
        self.assertEqual(llamadas[0]["componente_comfyui"], "text_encoders")
        self.assertEqual(sal["bytes"], 5 * 1024 ** 3)
        self.assertIsNotNone(sal["grupo_id"])
        self.assertEqual(sal["planes"][0]["repo"], "Comfy-Org/Wan_2.1_ComfyUI_repackaged")

    def test_wan_5b_sin_umt5_no_toma_otro_codificador_como_suyo(self):
        # Regresión: con un codificador ajeno instalado (Qwen3-VL-8B, sin familia), Wan 5B no debe darlo por bueno.
        blob = _blob(self.hub, "Comfy-Org/Qwen3-VL-8B", "qwen", ["model.embed_tokens.weight"])
        _enlace_snapshot(self.hub, "Comfy-Org/Qwen3-VL-8B", "b" * 40,
                         "split_files/text_encoders/qwen3vl_8b_int8_convrot.safetensors", blob)
        with mock.patch.object(self.comp, "detectar", self._detectar_simulado):
            contrato = self.generar.recursos_contrato()
        wan = next(x for x in contrato["recursos"] if x.get("archivo") == "wan2.2_ti2v_5B_fp16.safetensors")
        self.assertIsNone(wan["requisitos"]["memoria_estimada_bytes"], wan["requisitos"])
        self.assertNotIn("codificador", wan["requisitos"]["con_componentes"])
        self.assertIn("faltan componentes", wan["requisitos"]["motivo_cabe"])

    def test_wan_5b_completo_da_memoria_estimada_en_gib(self):
        blob = _blob(self.hub, "Comfy-Org/Wan_2.1_ComfyUI_repackaged", "umt5", ["shared.weight"])
        _enlace_snapshot(self.hub, "Comfy-Org/Wan_2.1_ComfyUI_repackaged", "a" * 40,
                         "split_files/text_encoders/umt5_xxl_fp8_e4m3fn_scaled.safetensors", blob)
        with mock.patch.object(self.comp, "detectar", self._detectar_simulado):
            contrato = self.generar.recursos_contrato()
        wan = next(x for x in contrato["recursos"] if x.get("archivo") == "wan2.2_ti2v_5B_fp16.safetensors")
        req = wan["requisitos"]
        estimada = req["memoria_estimada_bytes"]
        self.assertIsNotNone(estimada, req)
        # Valor fijado, no «mayor que cero»: familia wan-5b de `componentes` (factor 1,15; 0,6534 GiB por megapíxel de
        # trabajo; ancla 1280×704×49) sobre los pesos del fixture (umt5 en fp8: el doble en MPS). Un error de fórmula
        # lo cambia.
        pesos = 1.15 * (os.path.getsize(self.blobs["wan_dit"]) + os.path.getsize(self.blobs["wan_vae"])
                        + 2 * os.path.getsize(blob))
        self.assertEqual(req["memoria_pesos_bytes"], int(pesos))
        self.assertEqual(estimada, int(pesos + 0.6534 * (1280 * 704 * 49 / 1_000_000) * 1024 ** 3))
        self.assertEqual(round(estimada / 1024 ** 3, 2), 28.85)
        self.assertNotIn("ruta_real", wan, "la ruta real del blob es interna del backend")

    # ── Enlace al generar y procedencia ───────────────────────────────────────────────────────────────────────────
    def test_enlazar_al_generar_crea_enlace_con_sidecar_y_no_duplica(self):
        wan = next(x for x in self.generar.recursos() if x.get("archivo") == "wan2.2_ti2v_5B_fp16.safetensors")
        enlazado = self.generar._enlazar_cache(wan)
        self.assertEqual(enlazado["id"], "diffusion_models/huggingface/wan2.2_ti2v_5B_fp16.safetensors")
        self.assertTrue(os.path.islink(os.path.join(self.imagen, enlazado["id"])))
        with open(os.path.join(self.imagen, enlazado["id"] + ".hf.json")) as f:
            self.assertEqual(json.load(f)["repo"], "Comfy-Org/Wan-2.2")
        otra_vez = [x for x in self.generar.recursos() if x.get("archivo") == "wan2.2_ti2v_5B_fp16.safetensors"]
        self.assertEqual(len(otra_vez), 1, "ya enlazado, no aparece dos veces")
        self.assertTrue(otra_vez[0]["enlazado"])

    def test_procedencia_de_una_pieza_solo_en_cache(self):
        wan = next(x for x in self.generar.recursos() if x.get("archivo") == "wan2.2_ti2v_5B_fp16.safetensors")
        proc = self.generar.procedencia(wan)
        self.assertEqual((proc["fuente"], proc["repo"], proc["revision"]), ("huggingface", "Comfy-Org/Wan-2.2", REV_WAN))


if __name__ == "__main__":
    unittest.main()
