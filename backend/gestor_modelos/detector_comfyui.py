"""Detecta la clase de modelo de ComfyUI de un safetensors SOLO con su cabecera (sin cargar pesos ni red), con los mismos
pasos que su cargador (`load_diffusion_model_state_dict`): prefijo, cuantizaciones antiguas y `model_config_from_unet`. Se
ejecuta con el Python del venv de ComfyUI: `python detector_comfyui.py <ComfyUI> <archivo>…`. Imprime una línea JSON por
archivo."""
import json
import struct
import sys

MAX_CABECERA = 64 * 1024 * 1024


def main() -> int:
    sys.path.insert(0, sys.argv[1])
    import torch
    import comfy.model_detection as md
    import comfy.utils as cu

    class Falso:
        def __init__(self, forma, dtype):
            self.shape, self.dtype = torch.Size(forma), dtype

        def size(self, i=None):
            return self.shape if i is None else self.shape[i]

        def __len__(self):
            return self.shape[0]

    tipos = {"F16": torch.float16, "BF16": torch.bfloat16, "F32": torch.float32, "F8_E4M3": torch.float8_e4m3fn,
             "F8_E5M2": torch.float8_e5m2, "I8": torch.int8, "U8": torch.uint8, "I32": torch.int32, "I64": torch.int64}
    for ruta in sys.argv[2:]:
        res = {"ruta": ruta, "clase": None, "modo": None, "trae_vae": None, "trae_codificador": None, "te_modelo": None,
               "firma_forma": None, "error": None}
        try:
            with open(ruta, "rb") as f:
                n = struct.unpack("<Q", f.read(8))[0]
                if not 0 < n <= MAX_CABECERA:
                    raise ValueError("cabecera de tamaño imposible")
                cab = json.loads(f.read(n))
            meta = cab.pop("__metadata__", None)
            sd = {k: Falso(v["shape"], tipos.get(v.get("dtype"), torch.float16)) for k, v in cab.items()
                  if isinstance(v, dict) and isinstance(v.get("shape"), list)}
            # Para equivalencias entre variantes de un componente (fp16 frente a fp32, int8 frente a nvfp4): el tipo de
            # codificador de texto según ComfyUI y la «forma» de la red (claves y formas, sin el tipo numérico).
            import hashlib
            res["firma_forma"] = hashlib.sha256(json.dumps(sorted((k, list(v.shape)) for k, v in sd.items()))
                                                .encode()).hexdigest()[:24]
            try:
                import comfy.sd as csd
                te = csd.detect_te_model(sd)
                res["te_modelo"] = getattr(te, "name", None) if te is not None else None
            except Exception:   # noqa: BLE001
                pass
            pref = md.unet_prefix_from_state_dict(sd)
            cfg, modo = md.model_config_from_unet(sd, pref, metadata=meta), "checkpoint"
            if cfg is None:
                sub = cu.state_dict_prefix_replace(dict(sd), {pref: ""}, filter_keys=True) or dict(sd)
                try:
                    sub, meta = cu.convert_old_quants(sub, "", metadata=meta)
                except Exception:   # noqa: BLE001 — sin cuantización antigua que convertir
                    pass
                cfg, modo = md.model_config_from_unet(sub, "", metadata=meta), "diffusion_model"
            if cfg is not None:
                # Como ComfyUI al cargar un checkpoint: cada clase sabe dónde guarda su codificador de texto
                # (SDXL: conditioner.embedders…), así que se le pregunta a ella.
                try:
                    trae_te = bool(cfg.process_clip_state_dict(dict(sd)))
                except Exception:   # noqa: BLE001 — algunas clases trocean tensores reales (SDXL): por los nombres
                    vae = tuple(cfg.vae_key_prefix)
                    trae_te = any((k.startswith(tuple(cfg.text_encoder_key_prefix)) or any(
                        x in k for x in ("conditioner.", "cond_stage_model.", "text_encoders.", "text_model.")))
                        and not k.startswith(pref) and not k.startswith(vae) for k in sd)
                res.update(clase=type(cfg).__name__, modo=modo,
                           trae_vae=any(k.startswith(tuple(cfg.vae_key_prefix)) for k in sd),
                           trae_codificador=trae_te,
                           # La forma de la red (profundidad, anchura…): distingue variantes de una misma clase
                           # (p. ej. Flux.2 Klein 4B frente a Dev). Solo valores simples.
                           config={k: v for k, v in sorted((getattr(cfg, "unet_config", None) or {}).items())
                                   if isinstance(v, (int, float, str, bool))})
        except Exception as e:   # noqa: BLE001
            res["error"] = f"{type(e).__name__}: {str(e)[:160]}"
        print(json.dumps(res), flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
