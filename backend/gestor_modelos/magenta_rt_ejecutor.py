"""Ejecutor de acompañamiento con Magenta RealTime 3. Corre con el Python del entorno de magenta-rt
(`python -I`) y no importa nada del gestor. Lee UNA receta por stdin y emite eventos JSON por stdout (listo, cargado,
hecho, error), como los demás ejecutores.

Carga local: quien lanza pone `MAGENTA_HOME` en la raíz de datos (los pesos verificados, enlazados por `_magenta_rt_raiz`) y
`HF_HUB_OFFLINE=1`; el paquete usa `~/Documents/Magenta` por defecto y aquí se redirige, así que nada se escribe ahí.

Mide el factor de tiempo real de este Mac: segundos de acompañamiento por segundo de generación. Se emite en las
métricas; la ficha lo muestra medido, no deducido del nombre del chip.

Receta: {"audio": ruta, "salida": carpeta, "estilo": texto, "papel": "bass"|…, "temperatura": 1.0, "top_k": 30,
"cfg_estilo": 1.4, "cfg_audio": 0.6, "cfg_papel": 3.6}"""
import json
import os
import signal
import sys
import time
import wave


def _duracion_wav(ruta: str) -> tuple[float, int] | tuple[None, None]:
    """Duración en segundos y muestreo de un WAV con la biblioteca estándar; None si no es un WAV legible."""
    try:
        with wave.open(ruta, "rb") as w:
            return w.getnframes() / float(w.getframerate() or 1), w.getframerate()
    except (OSError, EOFError, wave.Error):
        return None, None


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
        r = json.loads(sys.stdin.read())
        audio = str(r.get("audio") or "")
        destino = str(r.get("salida") or "")
        if not (os.path.isfile(audio) and os.path.isdir(destino)):
            emitir(evento="error", codigo="entrada", mensaje="la receta del ejecutor no es válida")
            return 2
        t0 = time.monotonic()
        import mlx.core as mx
        from magenta_rt import MagentaRTA2AMlxfn
        from magenta_rt import audio as magenta_audio
        from magenta_rt.mlx.spectrostream.encode import SAMPLE_RATE, load_audio
        emitir(evento="listo")
        def _num(clave: str, defecto, entero: bool = False):
            # Cero es un valor válido (temperatura 0.0, CFG 0.0): solo el ausente (None) toma el defecto.
            v = r.get(clave)
            if v is None:
                v = defecto
            return int(v) if entero else float(v)

        mrt = MagentaRTA2AMlxfn(size="mrt3_base", temperature=_num("temperatura", 1.0),
                                top_k=_num("top_k", 30, entero=True),
                                cfg_scales={"musiccoca": _num("cfg_estilo", 1.4),
                                            "audio": _num("cfg_audio", 0.6),
                                            "role": _num("cfg_papel", 3.6)})
        estilo = mrt.embed_style(str(r.get("estilo") or ""), use_mapper=True)
        t_carga = time.monotonic() - t0
        emitir(evento="cargado", segundos=round(t_carga, 2))
        pista = magenta_audio.Waveform(load_audio(audio), SAMPLE_RATE)
        t_gen = time.monotonic()
        # Progreso real: trocea la pista y genera trozo a trozo pasando el state que acumula el modelo (la vía de
        # trozos del paquete); cada trozo emite su progreso. Los restos de muestra pasan en el state entre trozos.
        max_trozo = 30 * SAMPLE_RATE
        total = pista.num_samples
        n_trozos = max(1, (total + max_trozo - 1) // max_trozo)
        state = None
        trozos = []
        for i in range(n_trozos):
            a, b = i * max_trozo, min(total, (i + 1) * max_trozo)
            trozo, state = mrt.generate(pista[a:b], style=estilo, role=r.get("papel") or None, state=state)
            trozos.append(trozo)
            emitir(evento="progreso", hechos=i + 1, total=n_trozos)
        acompanamiento = magenta_audio.concatenate(trozos)
        generacion_s = time.monotonic() - t_gen
        ruta_out = os.path.join(destino, "acompanamiento.wav")
        acompanamiento.write(ruta_out)
        duracion, muestreo = _duracion_wav(ruta_out)
        factor = (duracion / generacion_s) if duracion and generacion_s > 0 else None
        emitir(evento="hecho",
               archivos=[{"ruta": ruta_out, "mime": "audio/wav"}],
               metricas={"carga_s": round(t_carga, 2), "generacion_s": round(generacion_s, 2),
                         "duracion_audio_s": round(duracion, 3) if duracion else None, "muestreo_hz": muestreo,
                         "memoria_pico_gib": round(mx.get_peak_memory() / 1024 ** 3, 2),
                         "factor_tiempo_real": round(factor, 3) if factor else None,
                         "tiempo_real": bool(factor and factor >= 1.0)})
        return 0
    except Exception as e:  # noqa: BLE001 — el motivo viaja como evento, no como traza
        emitir(evento="error", codigo="motor", mensaje=f"{type(e).__name__}: {e}"[:300])
        return 1


if __name__ == "__main__":
    sys.exit(main())