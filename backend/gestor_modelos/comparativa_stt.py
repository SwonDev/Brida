"""Corpus fijo y comparación de STT entre Parakeet MLX y Whisper MLX.

El corpus es una frase fija en español, «La brida azul cruza el río», sintetizada con la voz del sistema (TTS local
ya instalado: `say` + `afconvert` de macOS, sin descargar nada) y **fijada por hash**. La comparación mide el error de
palabra (WER) y el factor de tiempo real (RTF) de cada motor sobre el mismo WAV, usando `generacion_s` del propio
motor (no el reloj de pared con arranque de Python y carga de pesos). Si los motores no están instalados por Brida,
no se inventan cifras: se deja el corpus y el humo listo y el estado queda «pendiente».

Whisper MLX es el segundo motor porque existe como plantilla de Brida; whisper.cpp no tiene binario ni GGML fijado en
el registro. La comparación es honesta con lo que hay: nunca promete un motor que no puede medirse.

Uso:
  python -m gestor_modelos.comparativa_stt --json          estado actual (por defecto)
  python -m gestor_modelos.comparativa_stt --corpus       crea/reutiliza el WAV fijo y muestra su ficha
  python -m gestor_modelos.comparativa_stt --medir        mide los motores instalados y guarda el resultado
"""

from __future__ import annotations

import argparse
import contextlib
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import time
import unicodedata

from . import bibliotecas, motores, rutas, util

FRASE = "La brida azul cruza el río"
MUESTREO = 16000
VOZ_SISTEMA = "Mónica"
ESTADO = "comparativa-stt.json"
EJECUTOR = os.path.join(os.path.dirname(os.path.abspath(__file__)), "parakeet_ejecutor.py")
EJECUTOR_VOZ = os.path.join(os.path.dirname(os.path.abspath(__file__)), "voz_ejecutor.py")
MODELO_PARAKEET = "mlx-community/parakeet-tdt-0.6b-v3"
# Corpus fijado en el código: dos Mac con otra versión de la voz no producen cifras comparables.
CORPUS_WAV_SHA256 = "4a786e641ac0585281df9a475dab66474b6ba48ffdd1c395f093e40966d5753c"
CORPUS_DURACION_S = 3.158
LIMITE_ESTADISTICO = "una sola frase de 6 palabras: el WER es orientativo y no una tasa estable"


def _sha(texto: str) -> str:
    return hashlib.sha256(texto.encode("utf-8")).hexdigest()


def _sha_archivo(ruta: str) -> str:
    h = hashlib.sha256()
    with open(ruta, "rb") as f:
        for bloque in iter(lambda: f.read(1 << 20), b""):
            h.update(bloque)
    return h.hexdigest()


def _carpeta_corpus() -> str:
    ruta = rutas.estado("corpus-stt")
    os.makedirs(ruta, mode=0o700, exist_ok=True)
    return ruta


def _duracion_wav(ruta: str) -> float | None:
    import wave

    try:
        with wave.open(ruta, "rb") as w:
            return round(w.getnframes() / float(w.getframerate() or 1), 3)
    except (OSError, EOFError, wave.Error):
        return None


def _corpus_existente() -> dict | None:
    """La ficha del WAV fijo ya generado, validada contra el hash publicado. No genera nada."""
    carpeta = rutas.estado("corpus-stt")
    if not os.path.isdir(carpeta):
        return None
    wav = os.path.join(carpeta, "corpus.wav")
    ficha = os.path.join(carpeta, "corpus.json")
    if not (os.path.isfile(wav) and os.path.isfile(ficha)):
        return None
    datos = util.leer_json(ficha, None)
    if (
        isinstance(datos, dict)
        and datos.get("frase") == FRASE
        and datos.get("wav_sha256") == CORPUS_WAV_SHA256
        and _sha_archivo(wav) == CORPUS_WAV_SHA256
    ):
        return {**datos, "estado": "listo", "ruta": wav}
    return None


def asegurar_corpus() -> dict:
    """Crea el WAV fijo con el TTS del sistema si no existe y comprueba su hash publicado.

    Nunca descarga nada ni usa un motor de voz de Brida: `say`/`afconvert` son del sistema. Si el WAV resultante no
    coincide con el hash fijado (otra versión de la voz), no se comparan cifras: el estado es «pendiente».
    """
    existente = _corpus_existente()
    if existente is not None:
        return existente
    carpeta = _carpeta_corpus()
    wav = os.path.join(carpeta, "corpus.wav")
    ficha = os.path.join(carpeta, "corpus.json")
    say, afconvert = shutil.which("say"), shutil.which("afconvert")
    if not say or not afconvert:
        return {
            "estado": "pendiente",
            "motivo": "el TTS del sistema (say/afconvert) no está disponible",
            "frase": FRASE,
            "frase_sha256": _sha(FRASE),
        }
    aiff = os.path.join(carpeta, "corpus.aiff")
    try:
        subprocess.run(
            # La frase con silencios de 0,7 s a cada lado dura ~3,158 s (el WAV fijado por la unidad).
            [say, "-v", VOZ_SISTEMA, "-r", "120", "-o", aiff, f"[[slnc 700]]{FRASE}[[slnc 700]]"],
            check=True,
            capture_output=True,
            timeout=60,
        )
        subprocess.run(
            [afconvert, "-f", "WAVE", "-d", f"LEI16@{MUESTREO}", "-c", "1", aiff, wav],
            check=True,
            capture_output=True,
            timeout=60,
        )
    except (OSError, subprocess.SubprocessError):
        return {
            "estado": "pendiente",
            "motivo": "el TTS del sistema no pudo generar el corpus",
            "frase": FRASE,
            "frase_sha256": _sha(FRASE),
        }
    finally:
        with contextlib.suppress(OSError):
            os.unlink(aiff)
    sha = _sha_archivo(wav)
    if sha != CORPUS_WAV_SHA256:
        return {
            "estado": "pendiente",
            "motivo": "el WAV del sistema no coincide con el corpus fijado (voz o versión distinta); no se compara",
            "frase": FRASE,
            "frase_sha256": _sha(FRASE),
            "wav_sha256": sha,
        }
    datos = {
        "frase": FRASE,
        "frase_sha256": _sha(FRASE),
        "voz": VOZ_SISTEMA,
        "muestreo_hz": MUESTREO,
        "duracion_s": CORPUS_DURACION_S,
        "bytes": os.path.getsize(wav),
        "wav_sha256": CORPUS_WAV_SHA256,
        "creado": time.strftime("%F %T"),
    }
    util.guardar_json(ficha, datos, 0o600)
    return {**datos, "estado": "listo", "ruta": wav}


def normalizar(texto: str) -> list[str]:
    """Palabras comparables: minúsculas, sin acentos ni puntuación, espacios colapsados."""
    sin = unicodedata.normalize("NFD", str(texto or ""))
    sin = "".join(c for c in sin if unicodedata.category(c) != "Mn").lower()
    sin = re.sub(r"[^a-z0-9ñü ]+", " ", sin)
    return [p for p in sin.split() if p]


def _levenshtein(a: list[str], b: list[str]) -> int:
    if not a:
        return len(b)
    if not b:
        return len(a)
    anterior = list(range(len(b) + 1))
    for i, pa in enumerate(a, 1):
        actual = [i]
        for j, pb in enumerate(b, 1):
            actual.append(min(actual[-1] + 1, anterior[j] + 1, anterior[j - 1] + (pa != pb)))
        anterior = actual
    return anterior[-1]


def wer(referencia: str, hipotesis: str) -> float | None:
    """Error de palabra (0 = perfecto, 1 = todas mal). ``None`` si la referencia no tiene palabras."""
    ref = normalizar(referencia)
    hip = normalizar(hipotesis)
    if not ref:
        return None
    return round(_levenshtein(ref, hip) / len(ref), 4)


def _snapshot_parakeet() -> str | None:
    """Instantánea local del modelo Parakeet **en la revisión fijada por el registro**, o ``None``.

    Sin revisión registrada para el repositorio, o sin la instantánea de esa revisión, no hay medición: no se usa
    ninguna otra carpeta de la caché.
    """
    entrada = motores.registro().get("parakeet-mlx") or {}
    fijadas = sorted(
        {p.get("commit") for p in (entrada.get("pesos") or []) if p.get("repo") == MODELO_PARAKEET and p.get("commit")}
    )
    for rev in fijadas:
        snap = bibliotecas.snapshot(MODELO_PARAKEET, rev)
        if os.path.isfile(os.path.join(snap, "model.safetensors")) and rutas.dentro_nvme(snap):
            return snap
    return None


def _snapshot_whisper() -> str | None:
    """Instantánea local de Whisper (MLX) reconocida por el inventario de audio de Brida."""
    from . import generar

    for r in (r for hub in bibliotecas.hubs() for r in generar.recursos_audio(hub)):
        if r.get("motor") != "mlx-audio" or r.get("familia") != "whisper":
            continue
        repo, _, rev = str(r.get("id") or "")[3:].partition("@")
        snap = bibliotecas.snapshot(repo, rev)
        if os.path.isfile(os.path.join(snap, "config.json")) and rutas.dentro_nvme(snap):
            return snap
    return None


def _parakeet_instalado() -> tuple[str, str] | None:
    """(python, instantánea) del motor Parakeet instalado por Brida, o None."""
    binario = motores.binario("parakeet-mlx")
    python = os.path.join(os.path.dirname(binario or ""), "python")
    snap = _snapshot_parakeet()
    if not binario or not os.path.isfile(python) or not snap:
        return None
    return python, snap


def _whisper_instalado() -> tuple[str, str] | None:
    """(python, instantánea) de Whisper (MLX) con mlx-audio instalado, o None."""
    binario = motores.binario("mlx-audio")
    python = os.path.join(os.path.dirname(binario or ""), "python")
    snap = _snapshot_whisper()
    if not binario or not os.path.isfile(python) or not snap:
        return None
    return python, snap


ETIQUETA_MOTOR = {"parakeet": "Parakeet MLX", "whisper": "Whisper (MLX)"}


def _modelo_de_snapshot(snap: str) -> str:
    """`repo@revisión` de una instantánea de la caché de Hugging Face (la revisión es el nombre de su carpeta)."""
    repo = next((p[len("models--"):].replace("--", "/") for p in snap.split(os.sep) if p.startswith("models--")), "")
    return f"{repo}@{os.path.basename(snap)}"


def _huella(*archivos: str) -> str | None:
    """Tamaño y fecha de modificación: cambian si el binario o el modelo se reinstalan con la misma versión."""
    partes = []
    for ruta in archivos:
        try:
            st = os.stat(ruta)
        except OSError:
            return None
        partes.append(f"{st.st_size}:{st.st_mtime_ns}")
    return "|".join(partes)


def _identidad_instalada(clave: str) -> dict | None:
    """Identidad de lo instalado ahora para un motor de la comparativa; ``None`` si falta."""
    if clave == "parakeet":
        instalado, paquete, archivo = _parakeet_instalado(), "parakeet-mlx", "model.safetensors"
    else:
        instalado, paquete, archivo = _whisper_instalado(), "mlx-audio", "config.json"
    if not instalado:
        return None
    _python, snap = instalado
    return {
        "motor": "parakeet-mlx" if clave == "parakeet" else "whisper-mlx",
        "version": motores.version_instalada(paquete),
        "modelo": _modelo_de_snapshot(snap),
        "huella": _huella(motores.binario(paquete) or "", os.path.join(snap, archivo)),
    }


def _vigencia(datos: dict) -> dict:
    """Una medición guardada vale como «medido» solo si lo instalado hoy es lo medido (versión, modelo y huella).

    Si falta un motor o cambió, sale como «historica» con su fecha, sus versiones guardadas y lo que cambió. Si ya
    no corresponde a ningún motor instalado, se invalida: no se muestra ninguna cifra.
    """
    guardadas = datos.get("motores") or {}
    cambios, presentes = [], 0
    for clave, etiqueta in ETIQUETA_MOTOR.items():
        previa = (guardadas.get(clave) or {}).get("identidad")
        actual = _identidad_instalada(clave)
        if actual is None:
            cambios.append(f"{etiqueta} ya no está instalado")
            continue
        presentes += 1
        if not isinstance(previa, dict):
            cambios.append(f"{etiqueta}: la medición no guardó su identidad y no se puede verificar")
        elif previa.get("version") != actual["version"]:
            cambios.append(f"{etiqueta} cambió de versión: {previa.get('version')} → {actual['version']}")
        elif previa.get("modelo") != actual["modelo"]:
            cambios.append(f"{etiqueta} usa otro modelo: {previa.get('modelo')} → {actual['modelo']}")
        elif previa.get("huella") != actual["huella"]:
            cambios.append(f"{etiqueta} se reinstaló con la misma versión; hay que volver a medir")
    fecha = datos.get("medido")
    if not cambios:
        return {**datos, "estado": "medido", "vigencia": "vigente", "fecha": fecha}
    if presentes == 0:
        return {
            "estado": "pendiente",
            "vigencia": "invalidada",
            "motivo": f"la medición del {fecha} ya no corresponde a ningún motor instalado; hay que volver a medir",
            "fecha": fecha,
            "corpus": datos.get("corpus"),
            "limite": datos.get("limite"),
        }
    return {
        **datos,
        "estado": "historica",
        "vigencia": "historica",
        "fecha": fecha,
        "cambios": cambios,
        "motivo": f"medición del {fecha}, no vigente: {'; '.join(cambios)}. Vuelve a medir para actualizarla.",
    }


def _entorno_medicion(salida: str) -> dict:
    """Entorno aislado: HOME y cachés dentro de la carpeta de la medición, sin tocar `~`."""
    home = os.path.join(salida, "home")
    tmp = os.path.join(salida, "tmp")
    for ruta in (home, tmp):
        os.makedirs(ruta, mode=0o700, exist_ok=True)
    return {
        "PATH": rutas.PATH_COMPLETO,
        "HOME": home,
        "XDG_CACHE_HOME": os.path.join(home, ".cache"),
        "MPLCONFIGDIR": os.path.join(home, ".matplotlib"),
        "TMPDIR": tmp,
        "LANG": "C.UTF-8",
        "HF_HUB_OFFLINE": "1",
        "HF_HUB_DISABLE_TELEMETRY": "1",
        "DO_NOT_TRACK": "1",
    }


def _eventos(stdout: str) -> list[dict]:
    eventos = []
    for linea in (stdout or "").splitlines():
        if not linea.startswith("{"):
            continue
        try:
            evento = json.loads(linea)
        except ValueError:
            continue
        if isinstance(evento, dict):
            eventos.append(evento)
    return eventos


def _motivo_error(proc: subprocess.CompletedProcess) -> str | None:
    """El mensaje del evento de error; nunca el de `listo` ni el aluvión de stderr."""
    for evento in _eventos(proc.stdout):
        if evento.get("evento") == "error" and evento.get("mensaje"):
            return str(evento["mensaje"])[:300]
    return None


def _generacion_s(proc: subprocess.CompletedProcess, reloj: float) -> float:
    """Segundos de inferencia que publica el motor; si no los da, el reloj de pared como respaldo."""
    for evento in _eventos(proc.stdout):
        if evento.get("evento") == "hecho":
            try:
                valor = float((evento.get("metricas") or {}).get("generacion_s"))
            except (TypeError, ValueError):
                continue
            if valor > 0:
                return round(valor, 3)
    return round(max(reloj, 0.001), 3)


def ejecutar_parakeet(corpus: str) -> dict:
    """Transcribe el corpus con Parakeet y devuelve ``{texto, segundos, motor}``. Sin red y con su instantánea."""
    instalado = _parakeet_instalado()
    if not instalado:
        raise RuntimeError("parakeet-mlx no está instalado por Brida (o falta su modelo)")
    python, snap = instalado
    salida = os.path.join(_carpeta_corpus(), "medida-parakeet")
    shutil.rmtree(salida, ignore_errors=True)
    os.makedirs(salida, mode=0o700)
    cache = bibliotecas.hub_que_contiene(snap)
    env = {**_entorno_medicion(salida), "PARAKEET_CACHE_DIR": cache}
    receta = {
        "modelo": MODELO_PARAKEET,
        "modelo_ruta": snap,
        "audio": corpus,
        "salida": salida,
        "cache_dir": cache,
    }
    inicio = time.monotonic()
    proc = subprocess.run(
        [python, "-I", EJECUTOR],
        input=json.dumps(receta),
        text=True,
        capture_output=True,
        env=env,
        cwd=salida,
        timeout=900,
    )
    reloj = time.monotonic() - inicio
    datos = util.leer_json(os.path.join(salida, "transcripcion.json"), None)
    if proc.returncode != 0 or not isinstance(datos, dict) or not str(datos.get("texto") or "").strip():
        raise RuntimeError(_motivo_error(proc) or "Parakeet no devolvió una transcripción")
    return {
        "texto": str(datos["texto"]).strip(),
        "segundos": _generacion_s(proc, reloj),
        "motor": "parakeet-mlx",
        "version": motores.version_instalada("parakeet-mlx"),
        "identidad": _identidad_instalada("parakeet"),
        "segmentos": len(datos.get("segmentos") or []),
    }


def ejecutar_whisper(corpus: str) -> dict:
    """Transcribe el corpus con Whisper (MLX) por el ejecutor de voz existente, sin red y con su instantánea."""
    instalado = _whisper_instalado()
    if not instalado:
        raise RuntimeError("Whisper (MLX) no está instalado por Brida (o falta su modelo en mlx-audio)")
    python, snap = instalado
    salida = os.path.join(_carpeta_corpus(), "medida-whisper")
    shutil.rmtree(salida, ignore_errors=True)
    os.makedirs(salida, mode=0o700)
    env = _entorno_medicion(salida)
    receta = {
        "modo": "stt",
        "familia": "whisper",
        "modelo_ruta": snap,
        "salida": salida,
        "texto": "",
        "voz": None,
        "idioma": "es",
        "velocidad": None,
        "temperatura": None,
        "seed": None,
        "instrucciones": "",
        "texto_referencia": "",
        "referencia": None,
        "audio": corpus,
        "referencia_min_s": 3,
        "letra": "",
        "duracion": None,
        "pasos": None,
    }
    inicio = time.monotonic()
    proc = subprocess.run(
        [python, "-I", EJECUTOR_VOZ],
        input=json.dumps(receta),
        text=True,
        capture_output=True,
        env=env,
        cwd=salida,
        timeout=900,
    )
    reloj = time.monotonic() - inicio
    datos = util.leer_json(os.path.join(salida, "transcripcion.json"), None)
    if proc.returncode != 0 or not isinstance(datos, dict) or not str(datos.get("texto") or "").strip():
        raise RuntimeError(_motivo_error(proc) or "Whisper (MLX) no devolvió una transcripción")
    return {
        "texto": str(datos["texto"]).strip(),
        "segundos": _generacion_s(proc, reloj),
        "motor": "whisper-mlx",
        "version": motores.version_instalada("mlx-audio"),
        "identidad": _identidad_instalada("whisper"),
        "segmentos": len(datos.get("segmentos") or []),
    }


def comparar(*, ejecutar_parakeet_fn=None, ejecutar_whisper_fn=None) -> dict:
    """Mide ambos motores sobre el corpus fijo. Solo devuelve «medido» si ambos dieron texto de verdad."""
    corpus = asegurar_corpus()
    if corpus.get("estado") != "listo":
        return {
            "estado": "pendiente",
            "motivo": corpus.get("motivo") or "corpus pendiente",
            "corpus": {k: corpus.get(k) for k in ("frase", "frase_sha256", "wav_sha256", "duracion_s")},
        }
    wav = corpus["ruta"]
    resultados, faltan = {}, []
    for clave, fn in (
        ("parakeet", ejecutar_parakeet_fn or ejecutar_parakeet),
        ("whisper", ejecutar_whisper_fn or ejecutar_whisper),
    ):
        try:
            resultados[clave] = fn(wav)
        except (RuntimeError, OSError, subprocess.SubprocessError) as e:
            faltan.append({"motor": "parakeet-mlx" if clave == "parakeet" else "whisper-mlx", "motivo": str(e)[:300]})
    if faltan or len(resultados) != 2:
        estado = {
            "estado": "pendiente",
            "motivo": "faltan motores o modelos para medir",
            "faltan": faltan,
            "corpus": {k: corpus.get(k) for k in ("frase", "frase_sha256", "wav_sha256", "duracion_s")},
            "limite": LIMITE_ESTADISTICO,
        }
        util.guardar_json(rutas.estado(ESTADO), estado, 0o600)
        return estado
    duracion = float(corpus.get("duracion_s") or 0) or None
    motores_medidos = {}
    for clave, medida in resultados.items():
        segundos = float(medida.get("segundos") or 0)
        motores_medidos[clave] = {
            "motor": medida.get("motor"),
            "version": medida.get("version"),
            "identidad": medida.get("identidad"),
            "wer": wer(FRASE, medida.get("texto") or ""),
            "factor_tiempo_real": round(duracion / segundos, 2) if duracion and segundos else None,
            "segundos": round(segundos, 3),
            "caracteres": len(medida.get("texto") or ""),
            "segmentos": medida.get("segmentos"),
        }
    estado = {
        "estado": "medido",
        "corpus": {
            k: corpus.get(k) for k in ("frase", "frase_sha256", "wav_sha256", "duracion_s", "voz", "muestreo_hz")
        },
        "motores": motores_medidos,
        "limite": LIMITE_ESTADISTICO,
        "medido": time.strftime("%F %T"),
    }
    util.guardar_json(rutas.estado(ESTADO), estado, 0o600)
    return estado


def estado() -> dict:
    """Lo que publica el contrato: el resultado medido o, si no lo hay, «pendiente» con su motivo. Nunca cifras
    inventadas."""
    datos = util.leer_json(rutas.estado(ESTADO), None)
    if (
        isinstance(datos, dict)
        and datos.get("estado") == "medido"
        and (datos.get("motores") or {}).get("whisper", {}).get("motor") == "whisper-mlx"
    ):
        return _vigencia(datos)
    corpus = _corpus_existente()
    motivos = []
    if not _parakeet_instalado():
        motivos.append("Parakeet MLX no está instalado por Brida (o falta su modelo)")
    if not _whisper_instalado():
        motivos.append("Whisper (MLX) no está instalado por Brida (o falta su modelo)")
    return {
        "estado": "pendiente",
        "motivo": "; ".join(motivos) or "sin medición",
        "corpus": (
            {k: corpus.get(k) for k in ("frase", "frase_sha256", "wav_sha256", "duracion_s")}
            if corpus
            else {"frase": FRASE, "frase_sha256": _sha(FRASE)}
        ),
        "limite": LIMITE_ESTADISTICO,
    }


def main(argv: list[str] | None = None) -> int:
    a = argparse.ArgumentParser(description="Corpus y comparación WER/RTF de Parakeet frente a Whisper (MLX)")
    a.add_argument("--corpus", action="store_true", help="crea o reutiliza el WAV fijo y muestra su ficha")
    a.add_argument("--medir", action="store_true", help="mide los motores instalados y guarda el resultado")
    a.add_argument("--json", action="store_true", help="salida JSON (por defecto: estado)")
    args = a.parse_args(argv)
    if args.corpus:
        datos = asegurar_corpus()
    elif args.medir:
        datos = comparar()
    else:
        datos = estado()
    print(json.dumps(datos, ensure_ascii=False, indent=1))
    return 0


if __name__ == "__main__":
    sys.exit(main())
