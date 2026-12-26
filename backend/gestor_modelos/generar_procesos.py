"""Archivos, entorno y procesos de una generación: PNG sin metadatos, entorno aislado, lanzamiento de procesos y ejecutores, redacción de registros y métricas de las salidas."""
from __future__ import annotations

import contextlib
import hashlib
import json
import os
import random
import shutil
import signal
import socket
import subprocess
import time
import urllib.request
from typing import TYPE_CHECKING

from . import atado, bibliotecas, motores, rutas, util
from .generar_familias import fps_de_plantilla
from .generar_reglas import TEXTOS, Cancelado, plantilla_guardada

if TYPE_CHECKING:
    from .generar_turno import _Trabajo

def _sha_archivo(ruta: str) -> str:
    h = hashlib.sha256()
    with open(ruta, "rb") as f:
        while bloque := f.read(1 << 22):
            h.update(bloque)
    return h.hexdigest()


_CHUNKS_TEXTO = {b"tEXt", b"iTXt", b"zTXt", b"eXIf"}


def sin_metadatos_png(ruta: str) -> bool:
    """Quita de un PNG los bloques de texto y EXIF (donde los motores meten el prompt), sin recodificar la imagen.
    Segunda defensa además de `--disable-metadata` (ComfyUI) y `--no-exif` (MFLUX). True si cambió algo."""
    import struct
    import zlib
    with open(ruta, "rb") as f:
        datos = f.read()
    if datos[:8] != b"\x89PNG\r\n\x1a\n":
        return False
    salida, i, quitado = [datos[:8]], 8, False
    while i + 8 <= len(datos):
        largo, tipo = struct.unpack(">I4s", datos[i:i + 8])
        fin = i + 12 + largo
        if fin > len(datos) or zlib.crc32(tipo + datos[i + 8:i + 8 + largo]) & 0xFFFFFFFF != \
                struct.unpack(">I", datos[i + 8 + largo:fin])[0]:
            raise RuntimeError("PNG dañado: no se publica")
        if tipo in _CHUNKS_TEXTO:
            quitado = True
        else:
            salida.append(datos[i:fin])
        i = fin
        if tipo == b"IEND":
            break
    if quitado:
        temporal = ruta + ".tmp"
        with open(os.open(temporal, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600), "wb") as f:
            f.write(b"".join(salida))
        os.replace(temporal, ruta)
    return quitado


def _limpiar_imagenes(carpeta: str) -> None:
    for d, _, archivos in os.walk(carpeta):
        for n in archivos:
            if n.lower().endswith(".png"):
                sin_metadatos_png(os.path.join(d, n))


def _mime(ruta: str) -> str:
    return {".png": "image/png", ".jpg": "image/jpeg", ".jpeg": "image/jpeg", ".webp": "image/webp",
            ".wav": "audio/wav", ".flac": "audio/flac", ".mp3": "audio/mpeg", ".txt": "text/plain",
            ".json": "application/json", ".ply": "application/x-ply", ".glb": "model/gltf-binary",
            ".mp4": "video/mp4", ".webm": "video/webm", ".mov": "video/quicktime", ".mkv": "video/x-matroska"}.get(
        os.path.splitext(ruta)[1].lower(), "application/octet-stream")


def _dentro(ruta: str, carpeta: str) -> bool:
    r, c = os.path.realpath(ruta), os.path.realpath(carpeta)
    return os.path.commonpath([r, c]) == c and r != c


def _puerto_alto(mensaje: str = "no hay un puerto libre para ComfyUI") -> int:
    for _ in range(50):
        p = random.SystemRandom().randrange(20000, 61000)
        with socket.socket() as s:
            if s.connect_ex(("127.0.0.1", p)) != 0:
                return p
    raise RuntimeError(mensaje)


def _peticion(puerto: int, token: str, ruta: str, cuerpo: dict | None = None, timeout: float = 10):
    req = urllib.request.Request(f"http://127.0.0.1:{puerto}{ruta}", method="POST" if cuerpo is not None else "GET",
                                 data=json.dumps(cuerpo).encode() if cuerpo is not None else None,
                                 headers={"X-Gestor-Token": token, "Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=timeout) as r:
        crudo = r.read()
        return json.loads(crudo) if crudo.strip() else {}


def _apagar(proc: subprocess.Popen | None) -> None:
    if proc is None or proc.poll() is not None:
        return
    try:
        os.killpg(proc.pid, signal.SIGTERM)
        proc.wait(timeout=30)
    except (OSError, subprocess.TimeoutExpired):
        try:
            os.killpg(proc.pid, signal.SIGKILL)
            proc.wait(timeout=10)
        except (OSError, subprocess.TimeoutExpired):
            pass


def entorno_generacion(base: str, *, binario: str | None = None, **extra) -> dict:
    """Entorno de un motor de generación: sin credenciales, sin red de HF y con TODAS las cachés en la biblioteca. Si el
    `binario` vive en la biblioteca (motor migrado por el Autopiloto), además HOME, XDG, pip, uv, torch y HF aislados en
    `<base>/aislado`, como la prueba de humo (runtimes-al-almacenamiento)."""
    from . import humo_motores
    env = humo_motores.entorno_motor()
    for k, sub in (("XDG_CACHE_HOME", "cache"), ("MPLCONFIGDIR", "matplotlib"), ("TMPDIR", "tmp"),
                   ("MFLUX_CACHE_DIR", "mflux-cache"), ("MFLUX_MODELS_DIR", "mflux-modelos")):
        env[k] = os.path.join(base, sub)
        os.makedirs(env[k], mode=0o700, exist_ok=True)
    env.update(motores.aislado_para(binario, os.path.join(base, "aislado")))
    env.update(extra)
    return env


def entorno_mlx_audio(base: str, *, binario: str | None = None, **extra) -> dict:
    """Aísla HOME, XDG y cachés de mlx-audio dentro del almacenamiento de generación de Brida."""
    raiz = os.path.realpath(os.path.abspath(base))
    almacenamiento = os.path.realpath(os.path.abspath(rutas.GENERACIONES))
    if os.path.commonpath((raiz, almacenamiento)) != almacenamiento:
        raise ValueError("la caché de mlx-audio debe estar dentro del almacenamiento de Brida")
    env = entorno_generacion(base, binario=binario, **extra)
    home = os.path.join(raiz, "home")
    env.update({
        "HOME": home,
        "XDG_CACHE_HOME": os.path.join(raiz, "cache"),
        "HF_HOME": os.path.join(raiz, "huggingface"),
        "HF_HUB_CACHE": bibliotecas.cache_unica(os.path.join(raiz, "bibliotecas")),
        "HF_XET_CACHE": os.path.join(raiz, "xet"),
        "HF_ASSETS_CACHE": os.path.join(raiz, "assets"),
    })
    for ruta in (home, os.path.join(home, ".cache"), env["XDG_CACHE_HOME"], env["HF_HOME"],
                 env["HF_XET_CACHE"], env["HF_ASSETS_CACHE"]):
        os.makedirs(ruta, mode=0o700, exist_ok=True)
    return env


def _redactar(texto: str, receta: dict) -> str:
    """Quita los textos de la petición, también en su forma JSON: un servicio que devuelve el cuerpo recibido
    escapa los saltos de línea de una letra y, según cómo serialice, las tildes."""
    for secreto in (receta.get(c) for c in TEXTOS):
        if secreto and len(secreto) >= 4:
            for forma in (secreto, json.dumps(secreto, ensure_ascii=False)[1:-1], json.dumps(secreto)[1:-1]):
                texto = texto.replace(forma, "[redactado]")
    return texto


def _cola_redactada(registro: str, receta: dict, n: int = 300) -> str:
    """La cola de un registro de motor SIN los textos de la petición: se redacta un tramo amplio y DESPUÉS se corta,
    para que un prompt partido por el corte no se escape (revisión de seguridad)."""
    try:
        with open(registro, "rb") as f:
            f.seek(0, os.SEEK_END)
            f.seek(max(0, f.tell() - 65536))
            texto = f.read().decode("utf-8", errors="replace")
    except OSError:
        return ""
    return _redactar(texto, receta)[-n:]


def _copiar_entradas(receta: dict, jid: str) -> dict:
    """Copia cada imagen de entrada a `generaciones/entradas/<job>/` (la carpeta de entrada de ComfyUI), comprobando
    antes que es la misma que se validó (sha256): nadie la cambia entre la petición y la generación."""
    destino = os.path.join(rutas.GENERACIONES, "entradas", jid)
    nombres = {}
    for e in receta.get("entradas") or []:
        if _sha_archivo(e["ruta"]) != e["sha256"]:
            raise RuntimeError(f"la entrada «{e['rol']}» cambió desde la petición; no se usa")
        os.makedirs(destino, mode=0o700, exist_ok=True)
        nombre = f"{e['rol']}{e['extension']}"
        shutil.copyfile(e["ruta"], os.path.join(destino, nombre))
        os.chmod(os.path.join(destino, nombre), 0o600)
        nombres[e["rol"]] = f"{jid}/{nombre}"
    return nombres


def _primer_fotograma(python: str, video: str, destino: str) -> dict | None:
    """Vista previa de un vídeo: su primer fotograma en JPEG (0600), con PyAV y Pillow del entorno de ComfyUI."""
    codigo = ("import av, sys\nfrom PIL import Image\nc = av.open(sys.argv[1])\n"
              "f = next(c.decode(video=0)).to_image()\nf.thumbnail((768, 768))\nf.save(sys.argv[2], quality=85)\n")
    try:
        os.makedirs(os.path.dirname(destino), mode=0o700, exist_ok=True)
        r = subprocess.run([python, "-E", "-s", "-P", "-c", codigo, video, destino], capture_output=True, timeout=120,
                           env={"PATH": "/usr/bin:/bin", "HOME": rutas.COMFYUI, "TMPDIR": "/private/tmp"},
                           cwd=rutas.cwd_seguro())
        if r.returncode != 0 or not os.path.isfile(destino):
            return None
        os.chmod(destino, 0o600)
        return {"ruta": destino, "mime": "image/jpeg", "bytes": os.path.getsize(destino), "paso": None}
    except (OSError, subprocess.TimeoutExpired):
        return None


def _lanzar_ejecutor(trabajo: _Trabajo, python: str, ejecutor: str, ej: dict, env: dict, carpeta: str, receta: dict,
                     paso: str, *, plazo_s: float | None = None) -> list[dict]:
    """Lanza un ejecutor fijo (`python -I <ejecutor>`), le da su receta por stdin (nunca por argv) y sigue sus eventos
    JSON por stdout: listo, cargado, hecho y error. Devuelve las salidas (dentro de `carpeta`, 0600). Con `plazo_s`,
    un motor que no termina en ese tiempo se cancela y el trabajo falla con un motivo claro: no se espera indefinido."""
    import queue
    import threading
    inicio_plazo = time.monotonic()
    registro = os.path.join(env["TMPDIR"], f"ejecutor-{trabajo.jid}-{os.path.basename(ejecutor)[:20]}.log")
    proc, eventos, hecho, error = None, queue.Queue(), None, None
    try:
        with util.abrir_privado(registro, "w") as log:
            proc = subprocess.Popen([python, "-I", ejecutor], cwd=carpeta, env=env, stdin=subprocess.PIPE,
                                    stdout=subprocess.PIPE, stderr=log, text=True, start_new_session=True)
        atado.atar(proc)
        threading.Thread(target=lambda: [eventos.put(l) for l in proc.stdout], daemon=True).start()
        proc.stdin.write(json.dumps(ej, ensure_ascii=False))
        proc.stdin.close()
        while True:
            if trabajo.cancelado():
                raise Cancelado()
            if plazo_s is not None and time.monotonic() - inicio_plazo > plazo_s:
                raise RuntimeError(f"el motor no terminó en {int(plazo_s)} s; se canceló el trabajo")
            try:
                linea = eventos.get(timeout=0.5)
            except queue.Empty:
                if proc.poll() is not None and eventos.empty():
                    break
                continue
            try:
                ev = json.loads(linea)
            except ValueError:
                continue
            if ev.get("evento") == "listo":
                trabajo.marca("listo")
            elif ev.get("evento") == "cargado":
                trabajo.marca("aceptado")
                trabajo.marca("primer_paso")
                trabajo.publicar(paso=paso)
            elif ev.get("evento") == "progreso":
                trabajo.publicar(progreso={"hechos": ev.get("hechos"), "total": ev.get("total"), "unidad": "trozos"},
                                 paso=f"trozo {ev.get('hechos')} de {ev.get('total')}")
            elif ev.get("evento") == "hecho":
                hecho = ev
                trabajo.marca("fin", sobrescribir=True)
            elif ev.get("evento") == "error":
                error = f"{ev.get('codigo')}: {str(ev.get('mensaje') or '')[:300]}"
        proc.wait(timeout=30)
        if error or not hecho:
            cola = _redactar(open(registro, encoding="utf-8", errors="replace").read()[-300:], receta)
            raise RuntimeError(_redactar(error or f"el ejecutor salió con {proc.returncode}: {cola.strip()}", receta))
        salidas = []
        for a in hecho.get("archivos") or []:
            ruta = str(a.get("ruta") or "")
            if not _dentro(ruta, carpeta):
                raise RuntimeError("el ejecutor dio una salida fuera de la carpeta del trabajo")
            if not os.path.isfile(ruta):
                raise RuntimeError(f"el ejecutor anunció una salida que no existe ({os.path.basename(ruta)[:60]})")
            os.chmod(ruta, 0o600)
            salidas.append({"ruta": ruta, "mime": a.get("mime") or _mime(ruta), "bytes": os.path.getsize(ruta),
                            "sha256": _sha_archivo(ruta)})
        trabajo.metricas_motor = hecho.get("metricas") or {}
        return salidas
    finally:
        _apagar(proc)
        with contextlib.suppress(OSError):
            os.unlink(registro)


def dimensiones_png(ruta: str) -> str | None:
    """«ancho x alto» por cabecera; el lector único acepta PNG, JPEG, WebP y GIF."""
    dims = util.dimensiones_imagen(ruta)
    return f"{dims[0]}x{dims[1]}" if dims else None


FPS_H3 = 24


def metricas_video(marcas: dict, inicio: float, receta: dict, salidas: list[dict]) -> dict:
    """`benchmark-multimedia` (vídeo) de una generación terminada; `null` lo que no
    se pudo medir."""
    def entre(a, b):
        return round(marcas[b] - marcas[a], 2) if a in marcas and b in marcas and marcas[b] >= marcas[a] else None
    p = receta.get("parametros") or {}
    fotogramas = p.get("fotogramas")
    datos_plantilla = receta.get("plantilla") or {}
    plantilla = plantilla_guardada(datos_plantilla.get("id"), datos_plantilla.get("version"))
    fps = (fps_de_plantilla(plantilla) if plantilla else None) or FPS_H3
    clip = round(fotogramas / fps, 2) if fotogramas else None
    generacion = entre("primer_paso", "fin")
    return {"tipo": "video", "duracion_s": round((marcas.get("fin") or time.monotonic()) - inicio, 2),
            "arranque_s": round(marcas["listo"] - inicio, 2) if "listo" in marcas else None,
            "carga_s": entre("aceptado", "primer_paso"), "generacion_s": generacion, "pasos": p.get("pasos"),
            "segundos_por_paso": round(generacion / p["pasos"], 3) if generacion and p.get("pasos") else None,
            "fotogramas": fotogramas, "fps": fps, "duracion_clip_s": clip,
            "segundos_por_segundo_de_video": round(entre("aceptado", "fin") / clip, 2) if clip and entre("aceptado", "fin") else None,
            "resolucion": f"{p['ancho']}x{p['alto']}" if p.get("ancho") and p.get("alto") else None,
            "bytes": sum(int(s.get("bytes") or 0) for s in salidas) or None,
            "motor": receta.get("motor_id"), "motor_version": motores.version_instalada(receta.get("motor_id") or "")}


def duracion_flac(ruta: str) -> tuple[float | None, int | None, int | None]:
    """(segundos, hz, canales) de un FLAC por su bloque STREAMINFO (sin dependencias)."""
    try:
        with open(ruta, "rb") as f:
            if f.read(4) != b"fLaC":
                return None, None, None
            f.read(4)
            info = f.read(34)
        x = int.from_bytes(info[10:18], "big")
        hz, canales, total = x >> 44, ((x >> 41) & 0x7) + 1, x & ((1 << 36) - 1)
        return (round(total / hz, 2) if hz else None), hz or None, canales
    except OSError:
        return None, None, None


def metricas_voz(marcas: dict, inicio: float, receta: dict, salidas: list[dict], del_motor: dict | None) -> dict:
    """Métricas de voz (las del ejecutor más las del trabajo); `null` lo que no se pudo medir."""
    m = dict(del_motor or {})
    flac = next((s["ruta"] for s in salidas if str(s.get("ruta") or "").endswith(".flac")), None)
    if flac and not m.get("duracion_audio_s"):   # música, audio y SFX por ComfyUI: lo dice el propio FLAC
        segundos, hz, _ = duracion_flac(flac)
        m.update(duracion_audio_s=segundos, muestreo_hz=hz)
        if segundos and "primer_paso" in marcas and "fin" in marcas:
            m["factor_tiempo_real"] = round(segundos / max(0.01, marcas["fin"] - marcas["primer_paso"]), 2)
        # Carga y generación de las marcas de ComfyUI (aceptado → primer paso → fin), como en imagen y vídeo.
        if "primer_paso" in marcas and "fin" in marcas and m.get("generacion_s") is None:
            m["generacion_s"] = round(marcas["fin"] - marcas["primer_paso"], 2)
            if "aceptado" in marcas:
                m["carga_s"] = round(marcas["primer_paso"] - marcas["aceptado"], 2)
    return {"tipo": receta.get("tipo") or "audio_voz", "modo": receta.get("modo"),
            "duracion_s": round((marcas.get("fin") or time.monotonic()) - inicio, 2),
            "arranque_s": round(marcas["listo"] - inicio, 2) if "listo" in marcas else None,
            "carga_s": m.get("carga_s"), "generacion_s": m.get("generacion_s"),
            "duracion_audio_s": m.get("duracion_audio_s"), "factor_tiempo_real": m.get("factor_tiempo_real"),
            "muestreo_hz": m.get("muestreo_hz"), "caracteres": m.get("caracteres"),
            "memoria_pico_gib": m.get("memoria_pico_gib"),
            # 3D: solo las claves que el motor emite. IDOL da gaussianos/pasos/dispositivo (sin cambios);
            # TRELLIS da vertices/triangulos/backend/dispositivo/pasos; Sculta, piezas, cerradas, vueltas y tokens.
            **({k: m[k] for k in ("gaussianos", "pasos", "dispositivo", "vertices", "triangulos", "backend", "piezas", "cerradas",
                                  "vueltas", "tokens")
                if k in m} if receta.get("tipo") == "3d" else {}),
            "bytes": sum(int(s.get("bytes") or 0) for s in salidas) or None,
            "motor": receta.get("motor_id"), "motor_version": motores.version_instalada(receta.get("motor_id") or "")}


def metricas_imagen(marcas: dict, inicio: float, receta: dict, imagenes: int, resolucion: str | None = None) -> dict:
    """`benchmark-multimedia` (imagen) de una generación terminada, con las marcas del adaptador. `null` lo
    que no se pudo medir:
    - duracion_s: todo el trabajo, con la espera de turno; arranque_s: hasta que el motor responde;
    - carga_s: de aceptar el grafo al primer paso (cargar el modelo y codificar el texto);
    - generacion_s: del primer paso al final; segundos_por_paso = generacion_s / pasos;
    - segundos_por_imagen e imagenes_por_s: de aceptar al final, entre las imágenes hechas."""
    def entre(a, b):
        return round(marcas[b] - marcas[a], 2) if a in marcas and b in marcas and marcas[b] >= marcas[a] else None
    p = receta.get("parametros") or {}
    pasos = p.get("pasos")
    generacion = entre("primer_paso", "fin")
    util_s = entre("aceptado", "fin")
    return {"tipo": "imagen", "duracion_s": round((marcas.get("fin") or time.monotonic()) - inicio, 2),
            "arranque_s": round(marcas["listo"] - inicio, 2) if "listo" in marcas else None,
            "carga_s": entre("aceptado", "primer_paso"), "generacion_s": generacion, "pasos": pasos,
            "segundos_por_paso": round(generacion / pasos, 3) if generacion and pasos else None,
            "imagenes": imagenes,
            "segundos_por_imagen": round(util_s / imagenes, 2) if util_s and imagenes else None,
            "imagenes_por_s": round(imagenes / util_s, 4) if util_s and imagenes else None,
            "resolucion": (f"{p['ancho']}x{p['alto']}" if p.get("ancho") and p.get("alto") else resolucion),
            "motor": receta.get("motor_id"), "motor_version": motores.version_instalada(receta.get("motor_id") or "")}
