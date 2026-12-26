"""Ejecutor de conversión de voz del gestor: Seed-VC v1 (variante de habla). Corre con el Python del entorno de Seed-VC
(`python -I`) y no importa nada del gestor.

Lee UNA receta por stdin y emite eventos JSON por stdout (listo, cargado, hecho, error), como `voz_ejecutor.py`.
Seguridad:
- TORCH_FORCE_WEIGHTS_ONLY_LOAD=1 (lo pone quien lanza y se repite aquí antes de importar torch): todo `torch.load`
  usa el desempaquetado seguro de pesos aunque el código pida otra cosa; un pickle con objetos arbitrarios falla cerrado;
- sin red (HF_HUB_OFFLINE=1): los pesos son los de la lista cerrada del registro, ya verificados por `plan ejecutar`, y
  se dan por su ruta; cualquier otra descarga que intente Seed-VC lanza un error;
- el código de Seed-VC es el del commit fijado e instalado por `motor instalar`.

Receta: {"codigo": "<carpeta de seed-vc>", "pesos": {"dit": archivo, "campplus": archivo, "bigvgan": carpeta,
"whisper": carpeta}, "fuente": wav, "referencia": wav, "salida": carpeta, "pasos": 30, "ajuste_longitud": 1.0,
"cfg": 0.7, "media_precision": false}
"""
import json
import os
import sys
import time
import types

PRESET = os.path.join("configs", "presets", "config_dit_mel_seed_uvit_whisper_small_wavenet.yml")


def main() -> int:
    os.environ["TORCH_FORCE_WEIGHTS_ONLY_LOAD"] = "1"
    os.environ["HF_HUB_OFFLINE"] = "1"
    salida = os.fdopen(os.dup(1), "w", encoding="utf-8")
    os.dup2(2, 1)
    sys.stdout = sys.stderr

    def emitir(**ev):
        salida.write(json.dumps(ev, ensure_ascii=False) + "\n")
        salida.flush()

    try:
        r = json.loads(sys.stdin.read())
        pesos = r["pesos"]
        for clave, es_carpeta in (("dit", False), ("campplus", False), ("bigvgan", True), ("whisper", True)):
            ruta = pesos.get(clave) or ""
            if not (os.path.isdir(ruta) if es_carpeta else os.path.isfile(ruta)):
                emitir(evento="error", codigo="entrada", mensaje=f"falta el peso «{clave}» de Seed-VC")
                return 2
        import yaml
        sys.path.insert(0, r["codigo"])
        os.chdir(r["salida"])
        # La configuración del commit fijado, con el codificador y el vocoder apuntando a sus carpetas locales.
        with open(os.path.join(r["codigo"], PRESET), encoding="utf-8") as f:
            config = yaml.safe_load(f)
        config["model_params"]["speech_tokenizer"]["name"] = pesos["whisper"]
        config["model_params"]["vocoder"]["name"] = pesos["bigvgan"]
        config_ruta = os.path.join(r["salida"], ".config-seed-vc.yml")
        with open(config_ruta, "w", encoding="utf-8") as f:
            yaml.safe_dump(config, f)
        inicio = time.monotonic()
        import inference as inf   # el módulo del commit fijado
        emitir(evento="listo")

        def solo_locales(repo_id, model_filename="pytorch_model.bin", config_filename=None):
            if (repo_id, model_filename) == ("funasr/campplus", "campplus_cn_common.bin") and config_filename is None:
                return pesos["campplus"]
            raise RuntimeError("Seed-VC pidió un peso fuera de la lista cerrada; no se descarga nada")
        inf.load_custom_model_from_hf = solo_locales
        args = types.SimpleNamespace(
            source=r["fuente"], target=r["referencia"], output=r["salida"], diffusion_steps=int(r.get("pasos") or 30),
            length_adjust=float(r.get("ajuste_longitud") or 1.0), inference_cfg_rate=float(r.get("cfg") or 0.7),
            f0_condition=False, auto_f0_adjust=False, semi_tone_shift=0, checkpoint=pesos["dit"], config=config_ruta,
            fp16=bool(r.get("media_precision")))
        t0 = time.monotonic()
        inf.main(args)
        generacion = time.monotonic() - t0
        hechos = [n for n in os.listdir(r["salida"]) if n.startswith("vc_") and n.endswith(".wav")]
        if len(hechos) != 1:
            emitir(evento="error", codigo="ejecucion", mensaje="Seed-VC no dejó un único audio de salida")
            return 1
        final = os.path.join(r["salida"], "salida.wav")
        os.replace(os.path.join(r["salida"], hechos[0]), final)
        os.unlink(config_ruta)
        import soundfile
        info = soundfile.info(final)
        emitir(evento="hecho", archivos=[{"ruta": final, "mime": "audio/wav"}],
               metricas={"carga_s": round(t0 - inicio, 2), "generacion_s": round(generacion, 2),
                         "duracion_audio_s": round(info.duration, 2), "muestreo_hz": int(info.samplerate),
                         "factor_tiempo_real": round(info.duration / generacion, 2) if generacion else None})
        return 0
    except Exception as e:   # noqa: BLE001
        emitir(evento="error", codigo="ejecucion", mensaje=f"{type(e).__name__} en el ejecutor de conversión")
        return 1


if __name__ == "__main__":
    sys.exit(main())
