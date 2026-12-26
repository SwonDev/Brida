"""Ejecutor de voz del gestor. Corre con el Python del entorno de mlx-audio (`python -E -s`), nunca con el del gestor, y no
importa nada del gestor.

Lee UNA receta por stdin (JSON) y emite eventos JSON por stdout, uno por línea:
  {"evento": "listo"}                                   mlx-audio importado
  {"evento": "cargado", "segundos": s}                  modelo en memoria
  {"evento": "hecho", "archivos": [...], "metricas": {...}}
  {"evento": "error", "codigo": "...", "mensaje": "..."}
Todo lo que impriman mlx-audio y sus dependencias va a stderr. El texto (lo que se dice o se transcribe) nunca va por
argv ni a los eventos: solo a los archivos de la carpeta del trabajo, que quien lanza deja en 0600. Sin red: quien lanza
pone HF_HUB_OFFLINE=1 y los modelos se cargan desde la ruta de su snapshot.

Receta:
  {"modo": "tts"|"clonacion"|"stt", "familia": "...", "modelo_ruta": "...", "salida": "<carpeta>",
   "texto": "...", "voz": "...", "voz_ruta": "...", "instrucciones": "...", "idioma": "...", "velocidad": 1.0,
   "temperatura": null, "seed": 0, "referencia": "<wav>", "texto_referencia": "...", "audio": "<wav>",
   "referencia_min_s": 3}
"""
import contextlib
import json
import os
import sys
import time

TIPOS_MODELO = {"qwen3_tts_custom": "qwen3_tts", "qwen3_tts_base": "qwen3_tts", "kokoro": "kokoro",
                "cohere_asr_v2": "cohere_asr_v2", "qwen3_asr": "qwen3_asr",
                "voxtral_realtime": "voxtral_realtime", "whisper": "whisper", "minimax_music3": "minimax_music3",
                "gradium_phonon_tts": "gradium_phonon_tts"}


def main() -> int:
    salida = os.fdopen(os.dup(1), "w", encoding="utf-8")   # los eventos; el stdout normal pasa a ser stderr
    os.dup2(2, 1)
    sys.stdout = sys.stderr

    def emitir(**ev):
        salida.write(json.dumps(ev, ensure_ascii=False) + "\n")
        salida.flush()

    try:
        receta = json.loads(sys.stdin.read())
        modo, familia = receta["modo"], receta["familia"]
        if familia not in TIPOS_MODELO or not os.path.isdir(receta["modelo_ruta"]) or not os.path.isdir(receta["salida"]):
            emitir(evento="error", codigo="entrada", mensaje="receta del ejecutor no válida")
            return 2
        import numpy as np
        import mlx.core as mx
        from mlx_audio import audio_io
        emitir(evento="listo")
        if receta.get("seed") is not None:
            mx.random.seed(int(receta["seed"]))
        inicio = time.monotonic()
        mx.reset_peak_memory()
        if modo in ("tts", "clonacion"):
            from mlx_audio.tts.utils import load_model
            modelo = load_model(receta["modelo_ruta"], model_type=TIPOS_MODELO[familia])
            emitir(evento="cargado", segundos=round(time.monotonic() - inicio, 2))
            opciones = {"text": receta["texto"], "verbose": False}
            if familia != "gradium_phonon_tts":
                opciones["speed"] = float(receta.get("velocidad") or 1.0)
            if familia == "kokoro":
                opciones.update(voice=receta["voz_ruta"], lang_code=receta.get("idioma") or "e")
            elif familia == "qwen3_tts_custom":
                opciones.update(voice=receta.get("voz"), lang_code=receta.get("idioma") or "auto")
                if receta.get("instrucciones"):
                    opciones["instruct"] = receta["instrucciones"]
            elif familia == "gradium_phonon_tts":
                opciones["voice"] = receta.get("voz")
            else:   # qwen3_tts_base: clonación desde la referencia
                info = audio_io.read(receta["referencia"])
                audio_ref, sr_ref = info[0], info[1]
                dur_ref = len(audio_ref) / float(sr_ref or 1)
                if dur_ref < float(receta.get("referencia_min_s") or 3):
                    emitir(evento="error", codigo="entrada",
                           mensaje=f"la referencia dura {dur_ref:.1f} s; hacen falta al menos {receta.get('referencia_min_s') or 3}")
                    return 2
                opciones.update(ref_audio=receta["referencia"], ref_text=receta["texto_referencia"],
                                lang_code=receta.get("idioma") or "auto")
            if receta.get("temperatura") is not None:
                opciones["temperature"] = float(receta["temperatura"])
            t0 = time.monotonic()
            primer_audio_s = None
            trozos, sr = [], None
            for r in modelo.generate(**opciones):
                if getattr(r, "audio", None) is not None and r.audio.size:
                    if primer_audio_s is None:
                        primer_audio_s = time.monotonic() - inicio
                    trozos.append(np.array(r.audio, dtype=np.float32))
                    sr = r.sample_rate
            if not trozos:
                emitir(evento="error", codigo="ejecucion", mensaje="el modelo no generó audio")
                return 1
            audio = np.concatenate(trozos)
            ruta = os.path.join(receta["salida"], "salida.wav")
            audio_io.write(ruta, audio, sr, format="wav")
            duracion = len(audio) / float(sr)
            generacion = time.monotonic() - t0
            emitir(evento="hecho", archivos=[{"ruta": ruta, "mime": "audio/wav"}],
                   metricas={"carga_s": round(t0 - inicio, 2), "generacion_s": round(generacion, 2),
                             "tiempo_primer_audio_s": round(primer_audio_s, 2) if primer_audio_s is not None else None,
                             "duracion_audio_s": round(duracion, 2), "muestreo_hz": int(sr),
                             "factor_tiempo_real": round(duracion / generacion, 2) if generacion else None,
                             "memoria_pico_gib": round(mx.get_peak_memory() / 1024 ** 3, 2)})
            return 0
        if modo == "stt":
            from mlx_audio.stt.utils import load_model
            modelo = load_model(receta["modelo_ruta"], model_type=TIPOS_MODELO[familia])
            emitir(evento="cargado", segundos=round(time.monotonic() - inicio, 2))
            info = audio_io.read(receta["audio"])
            duracion = len(info[0]) / float(info[1] or 1)
            opciones = {"verbose": False}
            if familia == "cohere_asr_v2":
                opciones["language"] = receta.get("idioma") or "auto"   # sin decírselo, supone inglés
            elif familia == "whisper" and receta.get("idioma") not in (None, "", "auto"):
                opciones["language"] = receta["idioma"]
            t0 = time.monotonic()
            with contextlib.redirect_stdout(sys.stderr):
                r = modelo.generate(receta["audio"], **opciones)
            generacion = time.monotonic() - t0
            texto = str(getattr(r, "text", "") or "").strip()
            segmentos = []
            for s in getattr(r, "segments", None) or []:
                if isinstance(s, dict):
                    segmentos.append({k: s.get(k) for k in ("start", "end", "text")})
                else:
                    segmentos.append({"start": getattr(s, "start", None), "end": getattr(s, "end", None),
                                      "text": getattr(s, "text", None)})
            txt = os.path.join(receta["salida"], "transcripcion.txt")
            js = os.path.join(receta["salida"], "transcripcion.json")
            with open(txt, "w", encoding="utf-8") as f:
                f.write(texto + "\n")
            with open(js, "w", encoding="utf-8") as f:
                json.dump({"texto": texto, "idioma": getattr(r, "language", None), "segmentos": segmentos}, f,
                          ensure_ascii=False, indent=1, default=float)
            emitir(evento="hecho", archivos=[{"ruta": txt, "mime": "text/plain"}, {"ruta": js, "mime": "application/json"}],
                   metricas={"carga_s": round(t0 - inicio, 2), "generacion_s": round(generacion, 2),
                             "duracion_audio_s": round(duracion, 2), "caracteres": len(texto),
                             "factor_tiempo_real": round(duracion / generacion, 2) if generacion else None,
                             "memoria_pico_gib": round(mx.get_peak_memory() / 1024 ** 3, 2)})
            return 0
        if modo == "musica":   # MiniMax Music 3 (descripción + letra con secciones o «[instrumental]»)
            from mlx_audio.music.utils import load_model
            modelo = load_model(receta["modelo_ruta"], model_type=TIPOS_MODELO[familia])
            emitir(evento="cargado", segundos=round(time.monotonic() - inicio, 2))
            t0 = time.monotonic()
            trozos, sr = [], None
            for r in modelo.generate(text=receta["texto"], lyrics=receta["letra"],
                                     duration=float(receta.get("duracion") or 30), steps=int(receta.get("pasos") or 30),
                                     seed=int(receta.get("seed") or 0)):
                trozos.append(np.array(r.audio, dtype=np.float32))
                sr = r.sample_rate
            if not trozos:
                emitir(evento="error", codigo="ejecucion", mensaje="el modelo no generó audio")
                return 1
            audio = np.concatenate(trozos, axis=0)
            ruta = os.path.join(receta["salida"], "salida.wav")
            audio_io.write(ruta, audio, sr, format="wav")
            duracion = audio.shape[0] / float(sr)
            generacion = time.monotonic() - t0
            emitir(evento="hecho", archivos=[{"ruta": ruta, "mime": "audio/wav"}],
                   metricas={"carga_s": round(t0 - inicio, 2), "generacion_s": round(generacion, 2),
                             "duracion_audio_s": round(duracion, 2), "muestreo_hz": int(sr),
                             "factor_tiempo_real": round(duracion / generacion, 2) if generacion else None,
                             "memoria_pico_gib": round(mx.get_peak_memory() / 1024 ** 3, 2)})
            return 0
        emitir(evento="error", codigo="entrada", mensaje=f"modo desconocido: {str(modo)[:20]}")
        return 2
    except Exception as e:   # noqa: BLE001
        # Sin el mensaje de la excepción: podría citar el texto. Solo su tipo y dónde.
        emitir(evento="error", codigo="ejecucion", mensaje=f"{type(e).__name__} en el ejecutor de voz")
        return 1


if __name__ == "__main__":
    sys.exit(main())
