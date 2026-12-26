"""`modelo-probar --json-stdin`, prueba y benchmark de modelos de embeddings y de decisión con fixtures fijos y
versionados (gestor_modelos/fixtures_prueba). Nada de comandos libres, rutas ni URLs.

- Embeddings (motor `embeddinggemma`, el servicio ya instalado en 127.0.0.1:8737): dimensión, norma, similitud de pares
  positivos frente a negativos, acierto, latencias p50/p95, textos/s y tokens/s.
- Decisión (motor `laya-mlx`, por su CLI local): acierto, cobertura, abstención y latencias sobre el fixture. `route`
  solo devuelve la probabilidad calibrada de la etiqueta elegida, así que ECE y Brier van en null con su motivo. La
  prueba nunca ejecuta lo que se clasifica.
Es un trabajo con las claves de `trabajo` (`trabajo estado|cancelar`), tipo «probar_modelo». Espera memoria libre sin
desplazar a nadie y, si en 10 min no la hay, termina `completado` con `aplazado`. El servicio de Laya se arranca solo
por la acción y se apaga solo a los 90 s.
"""
from __future__ import annotations

import json
import math
import os
import subprocess
import sys
import time
import urllib.request

from . import base, motores, procesos, rutas

VERSION_CONTRATO = 1
TIPO = "probar_modelo"
AQUI = os.path.dirname(os.path.abspath(__file__))
DIR_FIXTURES = os.path.join(AQUI, "fixtures_prueba")
PRUEBAS = {"embedding-pares-v1": {"tipo": "embeddings", "motores": ("egemma",), "modelo": "embeddinggemma-2"},
           "embedding-multimodal-v1": {"tipo": "embeddings", "motores": ("mlx-vlm-embed",),
                                       "modelo": "mistral-multimodal-embed-1b"},
           "embeddings-recall-v1": {"tipo": "embeddings", "motores": ("egemma",), "modelo": "embeddinggemma-2"},
           "embeddings-recall-mistral-v1": {"tipo": "embeddings", "motores": ("mlx-vlm-embed",),
                                            "modelo": "mistral-multimodal-embed-1b",
                                            "fixture": "embeddings-recall-v1"},
           "decision-ruta-v1": {"tipo": "decision", "motores": ("laya-mlx",), "modelo": "laya-multilingual"}}
CAMPOS = {"version_contrato", "tipo", "accion", "modelo", "motor_id", "prueba_id", "opciones"}
ACCIONES = ("probar", "benchmark")
OPCIONES = {"dimensions": (128, 256, 512, 768, 1024)}
ESPERA_MAX_S = 600
ESTADOS_TERMINALES = ("completado", "fallido", "cancelado")
RESULTADO_VACIO = None


class ErrorEntrada(ValueError):
    def __init__(self, codigo: str, mensaje: str):
        super().__init__(mensaje)
        self.codigo = codigo


class Cancelado(RuntimeError):
    pass


def fixture(prueba_id: str) -> dict:
    """La prueba puede fijar otro corpus (`fixture` en PRUEBAS): varias pruebas comparten el mismo corpus fijo."""
    ruta = (PRUEBAS.get(prueba_id) or {}).get("fixture", prueba_id)
    with open(os.path.join(DIR_FIXTURES, f"{ruta}.json"), encoding="utf-8") as f:
        return json.load(f)


def validar(datos) -> dict:
    if not isinstance(datos, dict) or datos.get("version_contrato") != VERSION_CONTRATO:
        raise ErrorEntrada("entrada", "falta version_contrato 1")
    sobra = set(datos) - CAMPOS
    if sobra:
        raise ErrorEntrada("entrada", f"campos desconocidos: {', '.join(sorted(sobra))[:200]}")
    prueba_id = datos.get("prueba_id")
    if prueba_id not in PRUEBAS:
        raise ErrorEntrada("entrada", f"prueba_id: {', '.join(PRUEBAS)}")
    prueba = PRUEBAS[prueba_id]
    if datos.get("tipo") != prueba["tipo"]:
        raise ErrorEntrada("entrada", f"esa prueba es de {prueba['tipo']}")
    accion = datos.get("accion", "probar")
    if accion not in ACCIONES:
        raise ErrorEntrada("entrada", "accion: probar o benchmark")
    motor = motores.resolver(str(datos.get("motor_id") or ""))   # «Embeddinggemma» sigue valiendo (alias)
    if motor not in prueba["motores"]:
        raise ErrorEntrada("motor", f"esa prueba se hace con {', '.join(prueba['motores'])}")
    if not motores.instalado(motor):
        raise ErrorEntrada("motor", f"{motor} no está instalado")
    modelo = datos.get("modelo")
    if modelo is not None and (not isinstance(modelo, dict) or set(modelo) - {"id", "revision", "sha256"}
                               or modelo.get("id") != prueba["modelo"]):
        raise ErrorEntrada("recurso", f"el motor {motor} sirve {prueba['modelo']}")
    opciones = datos.get("opciones") or {}
    if not isinstance(opciones, dict) or set(opciones) - {"dimensions", "repeticiones"}:
        raise ErrorEntrada("entrada", "opciones: {dimensions, repeticiones}")
    dims = opciones.get("dimensions")
    if dims is not None and (prueba["tipo"] != "embeddings" or dims not in OPCIONES["dimensions"]):
        raise ErrorEntrada("entrada", f"dimensions: {', '.join(map(str, OPCIONES['dimensions']))} (solo embeddings)")
    reps = opciones.get("repeticiones", 10 if accion == "benchmark" else 1)
    if isinstance(reps, bool) or not isinstance(reps, int) or not 1 <= reps <= 30:
        raise ErrorEntrada("entrada", "repeticiones: entero de 1 a 30")
    return {"tipo": prueba["tipo"], "accion": accion, "motor_id": motor, "prueba_id": prueba_id,
            "modelo": prueba["modelo"], "dimensions": dims, "repeticiones": reps,
            "fixture_version": fixture(prueba_id)["version"]}


def _salida(estado: str, **campos) -> dict:
    sal = {"version_contrato": VERSION_CONTRATO, "job_id": None, "tipo": TIPO, "estado": estado, "paso": None,
           "cancelable": False, "progreso": {"hechos": None, "total": None, "unidad": "casos"}, "vista_previa": None,
           "salidas": [], "aplazado": None, "prueba": None, "resultado": None,
           "red": {"usa": False, "proveedores": [], "peticiones_estimadas": 0,
                   "coste_conocido": "local: sin red ni coste de API"}, "lee_llavero": False, "error": None}
    sal.update(campos)
    return sal


def iniciar(datos, *, lanzar=None, trabajos_mod=None) -> dict:
    from . import trabajos
    tm = trabajos_mod or trabajos
    try:
        prueba = validar(datos)
    except ErrorEntrada as e:
        return _salida("error", error={"codigo": e.codigo, "mensaje": str(e)})
    t = tm.registrar(TIPO, {"prueba": prueba, "fase": "aceptado", "paso": "en cola", "resultado": None,
                            "aplazado": None, "error": None,
                            "progreso": {"hechos": None, "total": None, "unidad": "casos"}})
    try:
        (lanzar or _lanzar)(t["id"])
    except Exception as e:   # noqa: BLE001
        tm.actualizar(t["id"], estado="fallido", meta={**t["meta"], "error": {"codigo": "trabajador",
                                                                               "mensaje": type(e).__name__}})
    return estado(t["id"], trabajos_mod=tm)


def _lanzar(jid: str) -> None:
    raiz = os.path.dirname(AQUI)
    env = {**os.environ, "PATH": rutas.PATH_COMPLETO,
           "PYTHONPATH": os.pathsep.join(p for p in (raiz, os.environ.get("PYTHONPATH")) if p)}
    subprocess.Popen([*rutas.orden_python("gestor_modelos.probar_modelo", "--job", jid)], cwd=rutas.cwd_seguro(), env=env,
                     stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                     start_new_session=True)


def estado(job_id, *, trabajos_mod=None) -> dict | None:
    from . import trabajos
    tm = trabajos_mod or trabajos
    t = tm.leer(str(job_id))
    if not t or t.get("tipo") != TIPO:
        return None
    meta = t.get("meta") or {}
    reg = t.get("estado")
    actual = {"preparado": "aceptado", "en_curso": "ejecutando", "cancelando": "cancelando"}.get(reg, reg)
    error = meta.get("error")
    if reg in ("en_curso", "cancelando") and not tm.vivo(t):
        actual = "cancelado" if reg == "cancelando" else "fallido"
        error = error or {"codigo": "trabajador", "mensaje": "el proceso del trabajo terminó sin registrar su resultado"}
    # reloj: está arrancando; darlo por muerto lanzaría otro
    elif reg == "preparado" and time.time() - float(t.get("creado") or 0) > 120:
        actual, error = "fallido", error or {"codigo": "trabajador", "mensaje": "el proceso del trabajo no arrancó"}
    if actual not in ("aceptado", "ejecutando", "cancelando", *ESTADOS_TERMINALES):
        actual = "fallido"
    return _salida(actual, job_id=str(job_id), paso=meta.get("paso"), cancelable=actual in ("aceptado", "ejecutando"),
                   progreso=meta.get("progreso") or {"hechos": None, "total": None, "unidad": "casos"},
                   aplazado=meta.get("aplazado"), prueba=meta.get("prueba"), resultado=meta.get("resultado"),
                   error=error)


def cancelar(job_id, *, trabajos_mod=None) -> dict | None:
    from . import trabajos
    tm = trabajos_mod or trabajos
    t = tm.leer(str(job_id))
    if not t or t.get("tipo") != TIPO:
        return None
    if t.get("estado") in ESTADOS_TERMINALES:
        return {**estado(job_id, trabajos_mod=tm), "error": {"codigo": "terminal", "mensaje": "el trabajo ya terminó"}}
    meta = {**(t.get("meta") or {}), "cancelacion_solicitada": True}
    if t.get("estado") == "preparado" or not tm.vivo(t):
        tm.actualizar(str(job_id), estado="cancelado", meta={**meta, "error": {"codigo": "cancelado", "mensaje": "cancelado"}})
    else:
        tm.actualizar(str(job_id), estado="cancelando", meta=meta)
    return estado(job_id, trabajos_mod=tm)


# ── Medidas ─────────────────────────────────────────────────────────────────────────────────────────────────────
def _cuantil(xs, q):
    xs = sorted(x for x in xs if isinstance(x, (int, float)))
    return round(xs[min(len(xs) - 1, int(q * len(xs)))], 2) if xs else None


def _coseno(a, b):
    na, nb = math.sqrt(sum(x * x for x in a)), math.sqrt(sum(x * x for x in b))
    return sum(x * y for x, y in zip(a, b)) / (na * nb) if na and nb else 0.0


def _post_embeddings(url: str, cuerpo: dict) -> dict:
    req = urllib.request.Request(url, data=json.dumps(cuerpo).encode(), headers={"Content-Type": "application/json"},
                                 method="POST")
    with urllib.request.urlopen(req, timeout=120) as r:
        return json.load(r)


def _escribir_png_solido(ruta: str, rgb: tuple[int, int, int], lado: int = 32) -> None:
    """Genera un PNG válido sin dependencias externas para el benchmark multimodal local."""
    import struct
    import zlib
    r, g, b = (int(c) & 0xFF for c in rgb)
    fila = b"\x00" + bytes([r, g, b]) * lado
    raw = fila * lado

    def _chunk(tipo: bytes, datos: bytes) -> bytes:
        crc = zlib.crc32(tipo + datos) & 0xFFFFFFFF
        return struct.pack(">I", len(datos)) + tipo + datos + struct.pack(">I", crc)

    ihdr = struct.pack(">IIBBBBB", lado, lado, 8, 2, 0, 0, 0)
    png = b"\x89PNG\r\n\x1a\n" + _chunk(b"IHDR", ihdr) + _chunk(b"IDAT", zlib.compress(raw)) + _chunk(b"IEND", b"")
    with open(ruta, "wb") as f:
        f.write(png)


def medir_embeddings_multimodal(
    prueba: dict,
    *,
    pedir=None,
    comprobar=lambda: None,
    avanzar=lambda h, t: None,
) -> dict:
    """Mide imágenes/s, clips/s, top-1 cross-modal y latencias de Mistral Multimodal Embed."""
    import tempfile
    spec = motores.registro()["mlx-vlm-embed"]
    base = (os.environ.get("GESTOR_MISTRAL_EMBED_URL") or spec["servicio"]["url"]).rstrip("/")
    url_embed = base + "/embed"
    fx = fixture(prueba["prueba_id"])
    casos_texto = fx.get("casos_texto") or []
    casos_img = fx.get("casos_imagen") or []
    casos_clip = fx.get("casos_clip") or []
    reps = int(prueba.get("repeticiones") or 1)
    llamar = pedir or _post_embeddings

    lat_img, lat_clip, lat_txt = [], [], []
    top1_aciertos, top1_total = 0, 0
    dim = int(spec["modelo"].get("dimension") or 1024)
    normas = []

    carpeta_tmp = rutas.estado("bench-multimodal")
    os.makedirs(carpeta_tmp, mode=0o700, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="emb01-", dir=carpeta_tmp) as tmpdir:
        rutas_img = []
        for c in casos_img:
            p = os.path.join(tmpdir, f"{c['id']}.png")
            _escribir_png_solido(p, tuple(c["rgb"]))
            rutas_img.append((c, p))

        # Clips sintéticos (PNG o MP4 mínimo si ffmpeg está disponible)
        rutas_clip = []
        ffmpeg = _ruta_ffmpeg()
        for c in casos_clip:
            p_png = os.path.join(tmpdir, f"{c['id']}.png")
            _escribir_png_solido(p_png, tuple(c["rgb_inicio"]))
            p_mp4 = os.path.join(tmpdir, f"{c['id']}.mp4")
            entrada_clip = {"image": p_png}
            if ffmpeg:
                r_ff = subprocess.run(
                    [ffmpeg, "-y", "-loop", "1", "-i", p_png, "-t", "0.5", "-r", "4",
                     "-pix_fmt", "yuv420p", p_mp4],
                    capture_output=True, timeout=15,
                )
                if r_ff.returncode == 0 and os.path.isfile(p_mp4):
                    entrada_clip = {"video": p_mp4}
            rutas_clip.append((c, entrada_clip))

        for rep in range(reps):
            comprobar()
            # 1) Imágenes
            t0 = time.monotonic()
            resp_img = llamar(url_embed, {"model": spec["modelo"]["id"],
                                          "inputs": [{"image": p} for _, p in rutas_img]})
            lat_img.append((time.monotonic() - t0) * 1000)
            vecs_img = resp_img.get("embeddings") or []

            # 2) Consultas texto para imágenes (top-1 cross-modal)
            t0 = time.monotonic()
            resp_q = llamar(url_embed, {"model": spec["modelo"]["id"],
                                        "inputs": [c["consulta"] for c, _ in rutas_img]})
            lat_txt.append((time.monotonic() - t0) * 1000)
            vecs_q = resp_q.get("embeddings") or []

            if rep == 0 and len(vecs_img) == len(rutas_img) and len(vecs_q) == len(rutas_img):
                dim = len(vecs_img[0])
                normas.extend(math.sqrt(sum(x * x for x in v)) for v in vecs_img + vecs_q)
                for idx_i, qv in enumerate(vecs_q):
                    scores = [_coseno(qv, iv) for iv in vecs_img]
                    ganador = max(range(len(scores)), key=lambda k: scores[k])
                    top1_aciertos += int(ganador == idx_i)
                    top1_total += 1

            # 3) Clips
            if rutas_clip:
                t0 = time.monotonic()
                resp_clip = llamar(url_embed, {"model": spec["modelo"]["id"],
                                               "inputs": [ent for _, ent in rutas_clip]})
                lat_clip.append((time.monotonic() - t0) * 1000)
                vecs_clip = resp_clip.get("embeddings") or []
                if rep == 0 and len(vecs_clip) == len(rutas_clip):
                    resp_qc = llamar(url_embed, {"model": spec["modelo"]["id"],
                                                 "inputs": [c["consulta"] for c, _ in rutas_clip]})
                    vecs_qc = resp_qc.get("embeddings") or []
                    if len(vecs_qc) == len(rutas_clip):
                        for idx_c, qv in enumerate(vecs_qc):
                            scores = [_coseno(qv, cv) for cv in vecs_clip]
                            ganador = max(range(len(scores)), key=lambda k: scores[k])
                            top1_aciertos += int(ganador == idx_c)
                            top1_total += 1

            avanzar(rep + 1, reps)

    cal_img = lat_img[1:] or lat_img
    seg_img = sum(cal_img) / 1000 / len(cal_img) if cal_img else 0
    cal_clip = lat_clip[1:] or lat_clip
    seg_clip = sum(cal_clip) / 1000 / len(cal_clip) if cal_clip else 0
    top1 = round(top1_aciertos / top1_total, 4) if top1_total else 0.0
    return {
        "tipo": "embeddings",
        "modalidad_benchmark": "multimodal",
        "dimension": dim,
        "vector_norm_media": round(sum(normas) / len(normas), 4) if normas else None,
        "top1": top1,
        "acierto": top1,
        "imagenes": len(rutas_img),
        "clips": len(rutas_clip),
        "casos_texto": len(casos_texto),
        "imagenes_s": round(len(rutas_img) / seg_img, 2) if seg_img else None,
        "clips_s": round(len(rutas_clip) / seg_clip, 2) if seg_clip and rutas_clip else None,
        "latencia_primera_ms": round(lat_img[0], 1) if lat_img else None,
        "latencia_p50_ms": _cuantil(cal_img, .5),
        "latencia_p95_ms": _cuantil(cal_img, .95),
        "repeticiones": reps,
        "modelo": spec["modelo"]["id"],
        "motor": "mlx-vlm-embed",
    }


# ─────────────────────────── recall@10 y nDCG@10 por modalidad ───────────────────────────

COLECCIONES_RECALLE = ("texto_codigo", "imagen", "audio", "video")
LOTE_RECALLE = {"texto_codigo": 16, "imagen": 8, "audio": 4, "video": 4}
K_RECALLE = 10
MIN_ITEMS_RECALLE = 12
MIN_CONSULTAS_RECALLE = 4


def _escribir_wav_tono(ruta: str, frecuencia_hz: float, duracion_s: float, framerate: int = 16000,
                       amplitud: float = 0.75) -> None:
    """Genera un WAV mono senoidal determinista sin dependencias externas (corpus de audio del benchmark)."""
    import math
    import struct
    import wave
    n = int(round(framerate * duracion_s))
    datos = b"".join(struct.pack("<h", max(-32768, min(32767, int(32767 * amplitud
                * math.sin(2 * math.pi * frecuencia_hz * t / framerate))))) for t in range(n))
    with wave.open(ruta, "wb") as f:
        f.setnchannels(1)
        f.setsampwidth(2)
        f.setframerate(framerate)
        f.writeframes(datos)


def _validar_item_media(mod: str, it: dict) -> None:
    """El ítem trae el medio que su colección necesita, con valores medibles (nunca se improvisa un medio)."""
    if mod == "texto_codigo":
        if not str(it.get("texto") or "").strip():
            raise ValueError(f"el ítem {it['id']} de texto_codigo necesita texto")
    elif mod == "imagen":
        rgb = it.get("rgb")
        if not isinstance(rgb, list) or len(rgb) != 3 or not all(isinstance(c, int) and 0 <= c <= 255 for c in rgb):
            raise ValueError(f"el ítem {it['id']} de imagen necesita rgb de tres enteros 0-255")
    elif mod == "audio":
        f, d = it.get("frecuencia_hz"), it.get("duracion_s")
        if not isinstance(f, (int, float)) or isinstance(f, bool) or not 20 <= f <= 20000 \
                or not isinstance(d, (int, float)) or isinstance(d, bool) or not 0.2 <= d <= 5:
            raise ValueError(f"el ítem {it['id']} de audio necesita frecuencia 20-20000 Hz y duración 0.2-5 s")
    else:
        frames = it.get("fotogramas_rgb")
        if not isinstance(frames, list) or not 2 <= len(frames) <= 8:
            raise ValueError(f"el ítem {it['id']} de vídeo necesita de 2 a 8 fotogramas rgb")
        for c in frames:
            if not isinstance(c, list) or len(c) != 3 or not all(isinstance(x, int) and 0 <= x <= 255 for x in c):
                raise ValueError(f"el ítem {it['id']} de vídeo tiene un fotograma rgb inválido")


def validar_corpus(fx) -> dict:
    """Valida el corpus fijo del benchmark: las cuatro colecciones, ítems y consultas coherentes y juicios
    de relevancia que apuntan a ítems reales. ValueError con motivo en español si algo falta: nunca se
    mide sobre un corpus roto. Devuelve {mod: {items, consultas}}."""
    if not isinstance(fx, dict) or fx.get("version") != 1:
        raise ValueError("el corpus de recall debe tener version 1")
    colecciones = fx.get("colecciones")
    if not isinstance(colecciones, dict) or set(colecciones) != set(COLECCIONES_RECALLE):
        raise ValueError(f"el corpus debe traer las colecciones {', '.join(COLECCIONES_RECALLE)}")
    resumen = {}
    for mod, col in colecciones.items():
        items = col.get("items") if isinstance(col, dict) else None
        consultas = col.get("consultas") if isinstance(col, dict) else None
        if not isinstance(items, list) or len(items) < MIN_ITEMS_RECALLE:
            raise ValueError(f"la colección {mod} necesita al menos {MIN_ITEMS_RECALLE} ítems")
        if not isinstance(consultas, list) or len(consultas) < MIN_CONSULTAS_RECALLE:
            raise ValueError(f"la colección {mod} necesita al menos {MIN_CONSULTAS_RECALLE} consultas")
        ids = set()
        for it in items:
            if not isinstance(it, dict) or not it.get("id"):
                raise ValueError(f"la colección {mod} tiene un ítem sin id")
            if it["id"] in ids:
                raise ValueError(f"la colección {mod} repite el id {it['id']}")
            ids.add(it["id"])
            _validar_item_media(mod, it)
        qids = set()
        for q in consultas:
            if not isinstance(q, dict) or not q.get("id") or not str(q.get("texto") or "").strip():
                raise ValueError(f"la colección {mod} tiene una consulta sin texto")
            if q["id"] in qids:
                raise ValueError(f"la colección {mod} repite la consulta {q['id']}")
            qids.add(q["id"])
            rel = q.get("relevantes")
            if not isinstance(rel, list) or not rel:
                raise ValueError(f"la consulta {q['id']} de {mod} necesita juicios de relevancia")
            for r in rel:
                if not isinstance(r, dict) or r.get("id") not in ids \
                        or not isinstance(r.get("rel"), int) or isinstance(r.get("rel"), bool) or not 1 <= r["rel"] <= 3:
                    raise ValueError(f"la consulta {q['id']} de {mod} tiene un juicio de relevancia inválido")
        resumen[mod] = {"items": len(items), "consultas": len(consultas)}
    return resumen


def recall_at_k(rank_ids: list, rel_por_id: dict, k: int = K_RECALLE) -> float:
    """Fracción de los ítems relevantes (relación > 0) que quedan en las k primeras posiciones del ranking."""
    relevantes = {i for i, r in rel_por_id.items() if r > 0}
    if not relevantes:
        return 0.0
    top = set(rank_ids[:k])
    return round(len(relevantes & top) / len(relevantes), 4)


def ndcg_at_k(rank_ids: list, rel_por_id: dict, k: int = K_RECALLE) -> float:
    """nDCG@k con relaciones graduadas 1-3: DCG = Σ rel / log2(posición+1); el ideal ordena los relevantes."""
    dcg = sum(rel_por_id.get(i, 0) / math.log2(pos + 2) for pos, i in enumerate(rank_ids[:k]))
    ideal = sorted(rel_por_id.values(), reverse=True)[:k]
    idcg = sum(r / math.log2(pos + 2) for pos, r in enumerate(ideal))
    return round(dcg / idcg, 4) if idcg > 0 else 0.0


def _ruta_ffmpeg() -> str | None:
    """Ruta del ffmpeg utilizable declarado en el manifiesto de bases, o None si no lo está."""
    return base.ejecutable("ffmpeg")


def _mp4_de_fotogramas(tmpdir: str, it: dict, ffmpeg: str | None) -> str | None:
    """El .mp4 del ítem de vídeo: sus fotogramas PNG concatenados con ffmpeg (bitexact, determinista).
    None si no hay ffmpeg o la generación falla. El adaptador de Mistral solo admite el vídeo como ruta
    única, nunca como lista de fotogramas."""
    if ffmpeg is None:
        return None
    rutas = []
    for j, rgb in enumerate(it["fotogramas_rgb"]):
        p = os.path.join(tmpdir, f"{it['id']}-{j}.png")
        _escribir_png_solido(p, tuple(rgb), int(it.get("lado") or 32))
        rutas.append(p)
    lista = os.path.join(tmpdir, f"{it['id']}-concat.txt")
    with open(lista, "w", encoding="utf-8") as f:
        for p in rutas:
            f.write(f"file '{p}'\nduration 0.25\n")
        f.write(f"file '{rutas[-1]}'\n")   # el concat demuxer ignora la duración del último: se repite
    p_mp4 = os.path.join(tmpdir, f"{it['id']}.mp4")
    r = subprocess.run([ffmpeg, "-y", "-bitexact", "-f", "concat", "-safe", "0", "-i", lista,
                        "-fps_mode", "vfr", "-pix_fmt", "yuv420p", p_mp4], capture_output=True, timeout=30)
    if r.returncode == 0 and os.path.isfile(p_mp4):
        return p_mp4
    return None


def _materializar_corpus(fx: dict, tmpdir: str, motor_id: str = "egemma", ffmpeg: str | None = None,
                         sin_dato: dict | None = None) -> dict:
    """Crea los medios del corpus bajo tmpdir y devuelve {mod: (entradas_items, entradas_consultas)}.

    Texto/código van como texto; imagen como PNG sólido; audio como WAV senoidal; vídeo como la lista de
    fotogramas PNG. Todo determinista: el mismo corpus genera siempre los mismos bytes.

    El adaptador de Mistral (motor `mlx-vlm-embed`) solo admite texto, image, video (ruta única) y frame:
    el vídeo se genera como .mp4 (ffmpeg). El audio sí se materializa, pero quien mide lo declara «sin dato»
    (`sin_dato`) y no lo envía al servicio. Lo que no se puede crear se anota en `sin_dato` con su motivo.
    """
    medios = {}
    for mod, col in fx["colecciones"].items():
        if mod == "video" and motor_id == "mlx-vlm-embed":
            mp4s = [_mp4_de_fotogramas(tmpdir, it, ffmpeg) for it in col["items"]]
            if any(p is None for p in mp4s):
                if sin_dato is not None:
                    sin_dato.setdefault("video", "el vídeo no se pudo generar con ffmpeg")
                continue
            medios[mod] = ([{"video": p} for p in mp4s], [q["texto"] for q in col["consultas"]])
            continue
        entradas_items = []
        for it in col["items"]:
            if mod == "texto_codigo":
                entradas_items.append(it["texto"])
            elif mod == "imagen":
                p = os.path.join(tmpdir, f"{it['id']}.png")
                _escribir_png_solido(p, tuple(it["rgb"]), int(it.get("lado") or 32))
                entradas_items.append({"image": p})
            elif mod == "audio":
                p = os.path.join(tmpdir, f"{it['id']}.wav")
                _escribir_wav_tono(p, float(it["frecuencia_hz"]), float(it["duracion_s"]))
                entradas_items.append({"audio": p})
            else:
                rutas_f = []
                for j, rgb in enumerate(it["fotogramas_rgb"]):
                    p = os.path.join(tmpdir, f"{it['id']}-{j}.png")
                    _escribir_png_solido(p, tuple(rgb), int(it.get("lado") or 32))
                    rutas_f.append(p)
                entradas_items.append({"video": rutas_f})
        medios[mod] = (entradas_items, [q["texto"] for q in col["consultas"]])
    return medios


def _salud_memoria(base: str) -> tuple:
    """(pico de memoria en GiB, motivo) que el servicio declara en /health; (None, motivo) si no lo publica.
    Si el worker es null, el modelo se descargó tras el reposo: ese es el motivo, no «no publica»."""
    try:
        req = urllib.request.Request(base.rstrip("/") + "/health", headers={"Accept": "application/json"})
        with urllib.request.urlopen(req, timeout=5) as r:
            datos = json.load(r)
    except Exception:   # noqa: BLE001  (sin /health no hay medida: se declara, nunca se inventa)
        return None, "la búsqueda por significado no respondió a la comprobación"
    engine = datos.get("engine") if isinstance(datos, dict) else None
    worker = engine.get("worker") if isinstance(engine, dict) else None
    if isinstance(engine, dict) and worker is None:
        return None, "modelo descargado tras reposo"
    pico = worker.get("motor", {}).get("mlx_pico_bytes") if isinstance(worker, dict) else None
    if isinstance(pico, (int, float)) and not isinstance(pico, bool) and pico > 0:
        return round(pico / (1024 ** 3), 3), None
    return None, "el servicio no publica el pico de memoria de su motor"


def _vectores_respuesta(resp, n: int):
    """Los n vectores de una respuesta /embed, o None si la respuesta no es válida (n, dims uniformes)."""
    if not isinstance(resp, dict):
        return None
    vecs = resp.get("embeddings")
    if not isinstance(vecs, list) or len(vecs) != n:
        return None
    if any(not isinstance(v, list) or not v for v in vecs):
        return None
    dim = len(vecs[0])
    if any(len(v) != dim for v in vecs):
        return None
    return vecs


def _embedrar_lotes(llamar, url, modelo, entradas, task, lote, latencias_mod, latencias, quants) -> list | None:
    """Embeber `entradas` en lotes de `lote`; registra cada latencia (por modalidad y global) y devuelve
    los vectores, o None si una respuesta no es válida."""
    vectores = []
    for i in range(0, len(entradas), lote):
        chunk = entradas[i:i + lote]
        t0 = time.monotonic()
        resp = llamar(url, {"model": modelo, "inputs": chunk, "task": task})
        ms = (time.monotonic() - t0) * 1000
        latencias_mod.append(ms)
        latencias.append(ms)
        quant = resp.get("quant") if isinstance(resp, dict) else None
        if isinstance(quant, str) and quant:
            quants.append(quant)
        vecs = _vectores_respuesta(resp, len(chunk))
        if vecs is None:
            return None
        vectores.extend(vecs)
    return vectores


def _mediana_recalle(vals: list) -> float | None:
    # Las colecciones «sin dato» no aportan métrica: la mediana solo usa las numéricas.
    xs = sorted(v for v in vals if isinstance(v, (int, float)) and not isinstance(v, bool))
    if not xs:
        return None
    n = len(xs)
    mitad = n // 2
    return round(xs[mitad] if n % 2 else (xs[mitad - 1] + xs[mitad]) / 2, 4)


def medir_recall_ndcg(prueba: dict, *, pedir=None, comprobar=lambda: None, avanzar=lambda h, t: None,
                      salud_fn=None) -> dict:
    """recall@10 y nDCG@10 sobre el corpus fijo de las cuatro modalidades, con revisión y
    cuantización fijadas del registro, repeticiones, latencia y pico de memoria de este equipo.

    Mide lo que el servicio sirve de verdad, en lotes por modalidad como la vía de producción. La calidad
    se mediana entre repeticiones; la latencia se publica sin la primera petición (fría), como
    `modelos-servicios`, y la latencia por colección tampoco la incluye: solo la colección que la contiene
    pierde su primera muestra.

    Cada candidato solo recibe las modalidades que su adaptador admite de verdad: el adaptador de Mistral
    (`adaptador_mistral_embed.embeber`) rechaza el audio y las listas de vídeo, así que con
    `mlx-vlm-embed` el audio queda «sin dato» con motivo y el vídeo se envía como .mp4 (ffmpeg); sin
    ffmpeg, también el vídeo queda «sin dato». El recomendador ignora las colecciones sin métrica.
    """
    import tempfile
    motor_id = prueba["motor_id"]
    spec = motores.registro()[motor_id]
    base = str(spec["servicio"]["url"]).rstrip("/")
    if motor_id == "mlx-vlm-embed" and os.environ.get("GESTOR_MISTRAL_EMBED_URL"):
        base = os.environ["GESTOR_MISTRAL_EMBED_URL"].rstrip("/")
    url_embed = base + "/embed"
    fx = fixture(prueba["prueba_id"])
    validar_corpus(fx)
    modelo_spec = spec["modelo"]
    modelo_id = modelo_spec["id"]
    reps = int(prueba.get("repeticiones") or 3)
    llamar = pedir or _post_embeddings
    leer_memoria = salud_fn or _salud_memoria
    quants: list = []

    # El candidato Mistral solo recibe las modalidades que su adaptador admite; las que no, se
    # declaran «sin dato» con motivo y nunca se envían (el adaptador las rechazaría).
    sin_dato: dict = {}
    ffmpeg = None
    if motor_id == "mlx-vlm-embed":
        sin_dato["audio"] = "el modelo no admite audio"
        ffmpeg = _ruta_ffmpeg()
        if ffmpeg is None:
            sin_dato["video"] = "el vídeo requiere ffmpeg"

    latencias: list = []
    latencias_por_mod = {m: [] for m in COLECCIONES_RECALLE}
    por_rep = {m: [] for m in COLECCIONES_RECALLE}
    primera_mod: str | None = None
    memoria = None
    motivo_memoria = "el servicio no publica el pico de memoria de su motor"
    elementos_total = 0
    carpeta = rutas.estado("bench-recall")
    os.makedirs(carpeta, mode=0o700, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="emb-recall-", dir=carpeta) as tmpdir:
        medios = _materializar_corpus(fx, tmpdir, motor_id=motor_id, ffmpeg=ffmpeg, sin_dato=sin_dato)
        casos = sum(len(col["consultas"]) for m, col in fx["colecciones"].items() if m not in sin_dato)
        for rep in range(reps):
            comprobar()
            pico, motivo = leer_memoria(base)
            if memoria is None and isinstance(pico, (int, float)):
                memoria, motivo_memoria = pico, None
            for mod in COLECCIONES_RECALLE:
                if mod in sin_dato:
                    continue
                comprobar()
                lote = LOTE_RECALLE[mod]
                col = fx["colecciones"][mod]
                ids_items = [it["id"] for it in col["items"]]
                rel_por_consulta = [{r["id"]: r["rel"] for r in q["relevantes"]} for q in col["consultas"]]
                vecs_items = _embedrar_lotes(llamar, url_embed, modelo_id, medios[mod][0], "document", lote,
                                             latencias_por_mod[mod], latencias, quants)
                vecs_q = _embedrar_lotes(llamar, url_embed, modelo_id, medios[mod][1], "query", lote,
                                         latencias_por_mod[mod], latencias, quants)
                if vecs_items is None or vecs_q is None:
                    raise ValueError(f"la búsqueda por significado devolvió una respuesta no válida en {mod}")
                if primera_mod is None:
                    primera_mod = mod
                recalls, ndcgs = [], []
                for qi, qv in enumerate(vecs_q):
                    puntajes = [(i, _coseno(qv, iv)) for i, iv in enumerate(vecs_items)]
                    ranking = [ids_items[i] for i, _ in sorted(puntajes, key=lambda par: (-par[1], par[0]))]
                    recalls.append(recall_at_k(ranking, rel_por_consulta[qi]))
                    ndcgs.append(ndcg_at_k(ranking, rel_por_consulta[qi]))
                por_rep[mod].append((round(sum(recalls) / len(recalls), 4), round(sum(ndcgs) / len(ndcgs), 4)))
                elementos_total += len(medios[mod][0]) + len(medios[mod][1])
            avanzar((rep + 1) * casos, reps * casos)
        # A4: el pico del worker acumula la corrida entera, así que se lee tras la última
        # repetición; con repeticiones: 1 la lectura inicial no ve nada medido (el modelo aún
        # no ha cargado) y el motivo del servicio (reposo) se conserva si sigue sin pico.
        pico, motivo = leer_memoria(base)
        if isinstance(pico, (int, float)):
            memoria, motivo_memoria = pico, None
        elif memoria is None:
            motivo_memoria = motivo

    colecciones_res = {}
    recalls_medios, ndcgs_medios = [], []
    for mod in COLECCIONES_RECALLE:
        r = _mediana_recalle([v[0] for v in por_rep[mod]])
        n = _mediana_recalle([v[1] for v in por_rep[mod]])
        recalls_medios.append(r)
        ndcgs_medios.append(n)
        # La latencia por colección tampoco incluye la petición fría; solo la colección que la
        # contiene pierde su primera muestra (la global ya la excluye con `caliente`).
        lat_mod = latencias_por_mod[mod]
        if mod == primera_mod and lat_mod:
            lat_mod = lat_mod[1:]
        colecciones_res[mod] = {
            "recall10": r, "ndcg10": n,
            "items": len(fx["colecciones"][mod]["items"]),
            "consultas": len(fx["colecciones"][mod]["consultas"]),
            "latencia_p50_ms": _cuantil(lat_mod, .5),
            "latencia_p95_ms": _cuantil(lat_mod, .95),
            "sin_dato": sin_dato.get(mod),
        }
    recall_media = _mediana_recalle(recalls_medios)
    ndcg_media = _mediana_recalle(ndcgs_medios)
    caliente = latencias[1:] or latencias
    cuantizacion = (quants[0] if quants else None) or modelo_spec.get("cuantizacion")
    return {
        "tipo": "embeddings",
        "modalidad_benchmark": "recall-ndcg",
        "colecciones": colecciones_res,
        "recall10_media": recall_media,
        "ndcg10_media": ndcg_media,
        "acierto": recall_media,
        "elementos": elementos_total,
        "textos_s": round(elementos_total / (sum(caliente) / 1000), 1) if caliente and elementos_total else None,
        "latencia_primera_ms": round(latencias[0], 1) if latencias else None,
        "latencia_p50_ms": _cuantil(caliente, .5),
        "latencia_p95_ms": _cuantil(caliente, .95),
        "memoria_pico_gib": memoria,
        "motivo_sin_memoria": motivo_memoria if memoria is None else None,
        "repeticiones": reps,
        "modelo": modelo_id,
        "motor": motor_id,
        "revision": modelo_spec.get("revision") or modelo_spec.get("revision_oficial"),
        "cuantizacion": cuantizacion,
        "licencia": spec.get("licencia"),
        "casos": casos,
        "batch_size": dict(LOTE_RECALLE),
    }


def medir_embeddings(prueba: dict, *, pedir=None, comprobar=lambda: None, avanzar=lambda h, t: None) -> dict:
    if str(prueba.get("prueba_id") or "").startswith("embeddings-recall"):
        return medir_recall_ndcg(prueba, pedir=pedir, comprobar=comprobar, avanzar=avanzar)
    if prueba.get("prueba_id") == "embedding-multimodal-v1" or prueba.get("motor_id") == "mlx-vlm-embed":
        return medir_embeddings_multimodal(prueba, pedir=pedir, comprobar=comprobar, avanzar=avanzar)
    spec = motores.registro()["egemma"]
    url = spec["servicio"]["url"] + spec["servicio"]["api"]
    casos = fixture(prueba["prueba_id"])["casos"]
    textos = [t for c in casos for t in (c["ancla"], c["positivo"], c["negativo"])]
    cuerpo = {"model": spec["modelo"]["id"], "input": textos}
    if prueba.get("dimensions"):
        cuerpo["dimensions"] = prueba["dimensions"]
    latencias, primera, tokens = [], None, None
    for i in range(prueba["repeticiones"]):
        comprobar()
        t0 = time.monotonic()
        r = (pedir or _post_embeddings)(url, cuerpo)
        latencias.append((time.monotonic() - t0) * 1000)
        primera = primera or r
        tokens = ((r.get("usage") or {}).get("prompt_tokens")) or tokens
        avanzar(i + 1, prueba["repeticiones"])
    vectores = [d["embedding"] for d in sorted(primera["data"], key=lambda d: d.get("index", 0))]
    pos, neg, aciertos = [], [], 0
    for k, c in enumerate(casos):
        a, p, n = vectores[3 * k], vectores[3 * k + 1], vectores[3 * k + 2]
        sp, sn = _coseno(a, p), _coseno(a, n)
        pos.append(sp)
        neg.append(sn)
        aciertos += sp > sn
    caliente = latencias[1:] or latencias
    seg = sum(caliente) / 1000 / len(caliente)
    return {"tipo": "embeddings", "dimension": len(vectores[0]), "dimensions_pedidas": prueba.get("dimensions"),
            "vector_norm_media": round(sum(math.sqrt(sum(x * x for x in v)) for v in vectores) / len(vectores), 4),
            "similitud_positiva": round(sum(pos) / len(pos), 4), "similitud_negativa": round(sum(neg) / len(neg), 4),
            "margen": round(sum(pos) / len(pos) - sum(neg) / len(neg), 4), "acierto": round(aciertos / len(casos), 4),
            "casos": len(casos), "textos": len(textos), "batch_size": len(textos), "tokens_entrada": tokens,
            "latencia_primera_ms": round(latencias[0], 1), "latencia_p50_ms": _cuantil(caliente, .5),
            "latencia_p95_ms": _cuantil(caliente, .95), "textos_s": round(len(textos) / seg, 1) if seg else None,
            "tokens_s": round(tokens / seg, 1) if tokens and seg else None, "repeticiones": prueba["repeticiones"],
            "modelo": spec["modelo"]["id"], "motor": "egemma"}


def _laya(texto: str) -> dict:
    spec = motores.registro()["laya-mlx"]
    r = subprocess.run([os.path.expanduser(spec["binario"]), os.path.expanduser(spec["principal"]), "route"],
                       input=texto, capture_output=True, text=True, timeout=120)
    return json.loads(r.stdout or "{}")


def medir_decision(prueba: dict, *, consultar=None, comprobar=lambda: None, avanzar=lambda h, t: None) -> dict:
    casos = fixture(prueba["prueba_id"])["casos"]
    filas, total = [], len(casos) * prueba["repeticiones"]
    for rep in range(prueba["repeticiones"]):
        for c in casos:
            comprobar()
            t0 = time.monotonic()
            r = (consultar or _laya)(c["texto"])
            ms = (time.monotonic() - t0) * 1000
            filas.append({"idioma": c["idioma"], "esperado": c["esperado"], "etiqueta": r.get("label"),
                          "recomendacion": r.get("recommendation"), "inferencia_ms": r.get("inference_ms"),
                          "ms": ms, "rep": rep, "error": r.get("error")})
            avanzar(len(filas), total)
    primera = [f for f in filas if f["rep"] == 0]
    con_etiqueta = [f for f in primera if f["etiqueta"]]
    cubiertas = [f for f in primera if f["recomendacion"] in ("read", "build")]
    por_idioma = {}
    for idioma in sorted({f["idioma"] for f in primera}):
        fs = [f for f in primera if f["idioma"] == idioma]
        por_idioma[idioma] = round(sum(f["etiqueta"] == f["esperado"] for f in fs) / len(fs), 4)
    caliente = [f["ms"] for f in filas[1:]] or [f["ms"] for f in filas]
    return {"tipo": "decision", "casos": len(primera),
            "acierto": round(sum(f["etiqueta"] == f["esperado"] for f in primera) / len(primera), 4),
            "acierto_por_idioma": por_idioma,
            "cobertura": round(len(cubiertas) / len(primera), 4),
            "acierto_cubiertos": round(sum(f["etiqueta"] == f["esperado"] for f in cubiertas) / len(cubiertas), 4)
            if cubiertas else None,
            "abstencion": round(sum(f["recomendacion"] in ("uncertain", "primary") for f in primera) / len(primera), 4),
            "sin_etiqueta": len(primera) - len(con_etiqueta), "errores": sum(bool(f["error"]) for f in filas),
            "latencia_primera_ms": round(filas[0]["ms"], 1), "latencia_p50_ms": _cuantil(caliente, .5),
            "latencia_p95_ms": _cuantil(caliente, .95),
            "inferencia_p50_ms": _cuantil([f["inferencia_ms"] for f in filas], .5),
            "ece": None, "brier": None,
            "motivo_sin_calibracion": "route solo devuelve la probabilidad calibrada de la etiqueta elegida, no la "
                                      "distribución completa",
            "repeticiones": prueba["repeticiones"], "modelo": "laya-multilingual", "motor": "laya-mlx"}


def ejecutar(jid: str, *, trabajos_mod=None, medir=None, memoria=None, dormir=time.sleep, recomendacion_fn=None) -> dict:
    from . import generar, medidas, trabajos
    tm = trabajos_mod or trabajos
    t = tm.leer(jid) or {}
    if t.get("tipo") != TIPO or t.get("estado") != "preparado":
        return {"job_id": jid, "estado": "ignorado"}
    pgid = os.getpgid(0)
    tm.iniciar(jid, pid=pgid, inicio=procesos.inicio(pgid))
    meta = dict(t.get("meta") or {})
    prueba = meta["prueba"]

    def publicar(**campos):
        actual = (tm.leer(jid) or {}).get("meta") or {}
        meta.update(campos)
        if actual.get("cancelacion_solicitada"):
            meta["cancelacion_solicitada"] = True
        tm.actualizar(jid, meta=dict(meta))

    def comprobar():
        t_ = tm.leer(jid) or {}
        if (t_.get("meta") or {}).get("cancelacion_solicitada") or t_.get("estado") == "cancelando":
            raise Cancelado()

    def avanzar(hechos, total):
        publicar(progreso={"hechos": hechos, "total": total, "unidad": "casos"}, paso=f"{hechos}/{total}")

    try:
        limite = time.monotonic() + ESPERA_MAX_S
        while True:   # ~1 GiB como mucho: el servicio de embeddings o Laya (322 M de parámetros en fp16)
            comprobar()
            ok, motivo = (memoria or generar.memoria_suficiente)(6 * 1024 ** 3)
            if ok:
                break
            if time.monotonic() >= limite:
                publicar(fase="completado", paso="aplazado", aplazado={"motivo": f"sin memoria libre en "
                                                                                 f"{ESPERA_MAX_S // 60} min ({motivo}); no se desplazó a nadie"})
                tm.actualizar(jid, estado="completado", meta=dict(meta))
                return {"job_id": jid, "estado": "completado"}
            publicar(fase="esperando", paso=f"esperando memoria libre ({motivo})")
            dormir(5)
        publicar(fase="midiendo", paso="midiendo")
        funcion = medir or (medir_embeddings if prueba["tipo"] == "embeddings" else medir_decision)
        resultado = funcion(prueba, comprobar=comprobar, avanzar=avanzar)
        resultado.update(prueba_id=prueba["prueba_id"], fixture_version=prueba["fixture_version"], accion=prueba["accion"])
        try:   # historial persistente, como `benchmark-ejecutar`
            medidas.registrar({"tipo": f"prueba-{prueba['tipo']}", "job_id": jid, "modelo": prueba["modelo"],
                               "motor": prueba["motor_id"], **resultado})
        except Exception:   # noqa: BLE001
            pass
        if resultado.get("modalidad_benchmark") == "recall-ndcg":
            # la recomendación por datos se recalcula con la medida recién registrada.
            resultado["recomendacion"] = (recomendacion_fn or medidas.recomendacion_embeddings)()
        publicar(fase="completado", paso="completado", resultado=resultado)
        tm.actualizar(jid, estado="completado", meta=dict(meta))
        return {"job_id": jid, "estado": "completado"}
    except Cancelado:
        publicar(fase="cancelado", paso="cancelado", error={"codigo": "cancelado", "mensaje": "cancelado"})
        tm.actualizar(jid, estado="cancelado", meta=dict(meta))
        return {"job_id": jid, "estado": "cancelado"}
    except Exception as e:   # noqa: BLE001
        publicar(fase="fallido", paso="fallido", error={"codigo": "ejecucion", "mensaje": f"{type(e).__name__}: {str(e)[:200]}"})
        tm.actualizar(jid, estado="fallido", meta=dict(meta))
        return {"job_id": jid, "estado": "fallido"}


if __name__ == "__main__":
    import argparse
    a = argparse.ArgumentParser(description="Proceso de una prueba de modelo")
    a.add_argument("--job", required=True)
    print(json.dumps(ejecutar(a.parse_args().job), ensure_ascii=False))
