"""Ejecutor de transcripción con parakeet-mlx.

Corre con el Python del entorno de parakeet-mlx, nunca con el del gestor, y no importa nada del gestor. Lee UNA
receta por stdin (JSON) y emite eventos JSON por stdout, uno por línea, como `voz_ejecutor.py`:

  {"evento": "listo"}                                   parakeet_mlx importado
  {"evento": "cargado", "segundos": s}                  modelo en memoria
  {"evento": "hecho", "archivos": [...], "metricas": {...}}
  {"evento": "error", "codigo": "...", "mensaje": "..."}

Todo lo que imprima parakeet-mlx (y librosa/audiofile) va a stderr. El texto transcrito nunca va por argv ni por los
eventos: solo a los archivos de la carpeta del trabajo, que quien lanza deja en 0600. Sin red: quien lanza pone
`HF_HUB_OFFLINE=1`, `PARAKEET_CACHE_DIR` dentro de la raíz de datos de Brida y el modelo se carga desde la ruta de
su instantánea local (`from_pretrained` acepta un directorio local y no consulta Hugging Face).

Receta:
  {"modelo": "<repo del registro, opcional>", "modelo_ruta": "<snapshot local>", "audio": "<wav|flac|mp3>",
   "salida": "<carpeta>", "cache_dir": "<opcional>"}
"""

import json
import os
import signal
import sys
import time
import wave

MODELO_ESPERADO = "mlx-community/parakeet-tdt-0.6b-v3"
# Los mismos valores que el CLI de parakeet-mlx 0.8.0: un audio largo se trocea en vez de cargarse entero en memoria.
CHUNK_S = 120
OVERLAP_S = 15


def _duracion_wav(ruta: str) -> float | None:
    """Duración del WAV de entrada con la biblioteca estándar; ``None`` si no es un WAV legible."""
    try:
        with wave.open(ruta, "rb") as w:
            return w.getnframes() / float(w.getframerate() or 1)
    except (OSError, EOFError, wave.Error):
        return None


def _segmento(s) -> dict | None:
    """Un segmento del resultado de Parakeet con los nombres que entiende la app. Sin claves duplicadas."""
    if isinstance(s, dict):
        texto, inicio, fin = s.get("text"), s.get("start"), s.get("end")
    else:
        texto, inicio, fin = getattr(s, "text", None), getattr(s, "start", None), getattr(s, "end", None)
    if texto is None or inicio is None or fin is None:
        return None
    try:
        inicio, fin = float(inicio), float(fin)
    except (TypeError, ValueError):
        return None
    if fin < inicio:
        fin = inicio
    return {"inicio": round(inicio, 3), "fin": round(fin, 3), "texto": str(texto)}


def main() -> int:
    salida = os.fdopen(os.dup(1), "w", encoding="utf-8")  # los eventos; el stdout normal pasa a ser stderr
    os.dup2(2, 1)
    sys.stdout = sys.stderr

    def emitir(**ev):
        salida.write(json.dumps(ev, ensure_ascii=False) + "\n")
        salida.flush()

    # Cancelar es SIGTERM: se sale sin traza y el padre lo trata como cancelación limpia.
    signal.signal(signal.SIGTERM, lambda *_a: os._exit(143))

    try:
        receta = json.loads(sys.stdin.read())
        modelo_ruta = str(receta.get("modelo_ruta") or "")
        audio = str(receta.get("audio") or "")
        destino = str(receta.get("salida") or "")
        if not (os.path.isdir(modelo_ruta) and os.path.isfile(audio) and os.path.isdir(destino)):
            emitir(evento="error", codigo="entrada", mensaje="la receta del ejecutor no es válida")
            return 2
        cache = receta.get("cache_dir")
        if isinstance(cache, str) and cache:
            os.environ["PARAKEET_CACHE_DIR"] = cache
        os.environ["HF_HUB_OFFLINE"] = "1"
        os.environ["HF_HUB_DISABLE_TELEMETRY"] = "1"
        from parakeet_mlx import from_pretrained

        emitir(evento="listo")
        inicio = time.monotonic()
        try:
            modelo = from_pretrained(modelo_ruta, cache_dir=cache)  # directorio local: no hay descarga
        except (OSError, ValueError, RuntimeError) as e:
            emitir(
                evento="error",
                codigo="modelo",
                mensaje=f"no se pudo cargar el modelo local de Parakeet ({type(e).__name__})",
            )
            return 1
        t0 = time.monotonic()
        emitir(evento="cargado", segundos=round(t0 - inicio, 2))
        try:
            resultado = modelo.transcribe(audio, chunk_duration=CHUNK_S, overlap_duration=OVERLAP_S)
        except (OSError, ValueError, RuntimeError) as e:
            emitir(
                evento="error",
                codigo="ejecucion",
                mensaje=f"Parakeet no pudo transcribir el audio ({type(e).__name__})",
            )
            return 1
        generacion = time.monotonic() - t0
        texto = str(getattr(resultado, "text", "") or "").strip()
        if not texto:
            emitir(evento="error", codigo="salida", mensaje="Parakeet no devolvió texto para este audio")
            return 1
        segmentos = [s for s in (_segmento(x) for x in (getattr(resultado, "sentences", None) or [])) if s]
        # Monótonos por inicio; nunca se inventan tiempos que el modelo no dio.
        segmentos.sort(key=lambda x: (x["inicio"], x["fin"]))
        duracion = _duracion_wav(audio)
        txt = os.path.join(destino, "transcripcion.txt")
        js = os.path.join(destino, "transcripcion.json")
        with open(txt, "w", encoding="utf-8") as f:
            f.write(texto + "\n")
        with open(js, "w", encoding="utf-8") as f:
            json.dump({"texto": texto, "idioma": None, "segmentos": segmentos}, f, ensure_ascii=False, indent=1)
        factor = round(duracion / generacion, 2) if duracion and generacion else None
        emitir(
            evento="hecho",
            archivos=[{"ruta": txt, "mime": "text/plain"}, {"ruta": js, "mime": "application/json"}],
            metricas={
                "carga_s": round(t0 - inicio, 2),
                "generacion_s": round(generacion, 2),
                "duracion_audio_s": round(duracion, 2) if duracion else None,
                "caracteres": len(texto),
                "segmentos": len(segmentos),
                "factor_tiempo_real": factor,
                "modelo": str(receta.get("modelo") or MODELO_ESPERADO),
            },
        )
        return 0
    except json.JSONDecodeError:
        emitir(evento="error", codigo="entrada", mensaje="la receta del ejecutor no es JSON válido")
        return 2
    except Exception as e:  # noqa: BLE001
        # Sin el mensaje de la excepción: podría citar el texto del audio. Solo su tipo.
        emitir(evento="error", codigo="ejecucion", mensaje=f"{type(e).__name__} en el ejecutor de Parakeet")
        return 1


if __name__ == "__main__":
    sys.exit(main())
