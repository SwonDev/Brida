"""Búsqueda por significado de las salidas generadas — backend.

Índice privado del gestor para las salidas de las generaciones guardadas (galería de Brida,
`rutas.GENERACIONES`) y para raíces extra explícitas del usuario (`raices.json`). Imagen, audio
y vídeo se embeben con EmbeddingGemma 2 (API local compatible `/embed`, `dimensions=256`);
3D entra por metadatos (ficha, prompt, modelo) sin embedding.

Seguridad: solo loopback (la URL se valida antes de llamarla). El estado vive en
`rutas.estado("artefactos-busqueda")` (carpeta 0700, `indice.json` y `raices.json` 0600, escritura
atómica). Los trabajos y los registros nunca llevan contenido — solo rutas y conteos. Las
metadatas de la galería (receta, prompt, modelo) se conservan truncados, nunca el texto de salidas
del usuario. Las claves de trabajos siguen el patrón de los documentos.

Anudas de exclusión: pesos, secretos, carpetas no autorizadas y enlaces simbólicos que salen de
la raíz. Tamaño de un artefacto: máximo `MAX_MEDIA_BYTES`.
"""
from __future__ import annotations

import hashlib
import json
import math
import os
import re
import stat
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

from . import adaptador_mistral_embed as _mistral_emb, cantidades
from . import busqueda_semantica as _busq
from . import embeddings_servicio, idioma, procesos, relojes, trabajos, rutas, util
from .almacenamiento_config import nombre_visible

VERSION_CONTRATO = 1
TIPO_TRABAJO = "indexar_artefactos"
MAX_STDIN = 16 * 1024
MAX_ROOT = 1024
MAX_RAICES = 20
MAX_CONSULTA = 500
MAX_LIMITE = 50
MAX_MEDIA_BYTES = 64 * 1024 * 1024
MAX_IMAGEN_PIXELES = 100_000_000
MAX_ARCHIVOS = 5000
MAX_RECETA_BYTES = 1024 * 1024
MAX_PROMPT = 500
DIMENSIONES = 256
TIMEOUT_S = 60.0
REINTENTO_S = 24 * 3600   # lo que falló se vuelve a probar solo, como mucho una vez al día
URL_DEFAULT = "http://127.0.0.1:8737"
URL_MISTRAL_DEFAULT = f"http://127.0.0.1:{_mistral_emb.PUERTO_DEFECTO}"
MODELO_DEFECTO = "embeddinggemma-2"
MODELO_MISTRAL = _mistral_emb.MODELO_ID
MODELOS_EMBED = {
    MODELO_DEFECTO: {
        "id": MODELO_DEFECTO,
        "nombre": "EmbeddingGemma 2",
        "dimension": 256,
        "licencia": "Apache-2.0",
        "video_max_frames": 114,
        "modalidades": ("imagen", "audio", "video", "prompt", "documento"),
    },
    MODELO_MISTRAL: {
        "id": MODELO_MISTRAL,
        "nombre": _mistral_emb.MODELO_NOMBRE,
        "dimension": _mistral_emb.MODELO_DIMENSION,
        "licencia": _mistral_emb.MODELO_LICENCIA,
        "video_max_frames": _mistral_emb.VIDEO_FRAMES_DEFECTO,
        "modalidades": ("imagen", "video", "prompt", "documento"),
    },
}
LOTE = 16
LOTE_POR_MODALIDAD = {"imagen": 8, "audio": 4, "video": 1, "documento": 8}
AUDIO_VENTANA_S = 30.0
AUDIO_SOLAPE_S = 5.0
VIDEO_MAX_FRAMES = 114  # máximo permitido por la API de EmbeddingGemma
MAX_TRAMOS = 60
MAX_SEGUNDO_FOTOGRAMA = 86400.0
_ENLACES_SISTEMA_MAC = {"/tmp", "/var", "/etc"}

_EXTENSIONES_IMAGEN = (".png", ".jpg", ".jpeg", ".webp", ".gif", ".avif")
_EXTENSIONES_AUDIO = (".wav", ".flac", ".mp3", ".m4a", ".ogg", ".opus", ".aac", ".wma", ".aiff")
_EXTENSIONES_VIDEO = (".mp4", ".mov", ".mkv", ".webm", ".m4v", ".avi", ".mpg", ".mpeg")
_EXTENSIONES_3D = (".ply", ".glb", ".gltf", ".obj", ".fbx")
_EXTENSIONES_MEDIA = (
    _EXTENSIONES_IMAGEN + _EXTENSIONES_AUDIO + _EXTENSIONES_VIDEO + _EXTENSIONES_3D
)
_EXTENSIONES_PESO = (".gguf", ".safetensors", ".pt", ".pth", ".bin", ".onnx", ".ckpt", ".h5",
                     ".pb", ".tflite", ".mlpackage", ".pkl", ".mlx", ".pt2", ".mxnet")
_EXTENSIONES_SECRETO = (".pem", ".key", ".p12", ".pfx", ".crt", ".cer", ".der", ".p7b",
                        ".keystore", ".vpp", ".p8", ".jks")
_NOMBRE_SECRETO = re.compile(r"(?:^|[-_./])(?:secret|credential|private[_-]?key|service[_-]?account)", re.I)
_NOMBRE_SECRETO_EXACTO = {".env", "id_rsa", "id_rsa.pub", "id_ed25519", "id_ed25519.pub", "id_ecdsa",
                          "service-account.json", ".npmrc", ".pypirc", ".netrc"}
_RE_FECHA = re.compile(r"\d{4}-\d{2}-\d{2}\Z")
_RE_JOB = re.compile(r"[0-9a-f]{6,32}\Z")
_MIME = {
    ".png": "image/png", ".jpg": "image/jpeg", ".jpeg": "image/jpeg",
    ".webp": "image/webp", ".gif": "image/gif", ".avif": "image/avif",
    ".wav": "audio/wav", ".flac": "audio/flac", ".mp3": "audio/mpeg",
    ".m4a": "audio/mp4", ".ogg": "audio/ogg", ".opus": "audio/opus",
    ".aac": "audio/aac", ".wma": "audio/x-ms-wma", ".aiff": "audio/aiff",
    ".mp4": "video/mp4", ".mov": "video/quicktime", ".mkv": "video/x-matroska",
    ".webm": "video/webm", ".m4v": "video/mp4", ".avi": "video/x-msvideo",
    ".mpg": "video/mpeg", ".mpeg": "video/mpeg",
    ".ply": "model/ply", ".glb": "model/gltf-binary", ".gltf": "model/gltf+json",
    ".obj": "model/obj", ".fbx": "model/fbx",
}


# ─────────────────────────── Utilidades ───────────────────────────

def _dir_estado() -> str:
    return rutas.estado("artefactos-busqueda")


def _ruta_indice() -> str:
    return os.path.join(_dir_estado(), "indice.json")


def _ruta_raices() -> str:
    return os.path.join(_dir_estado(), "raices.json")


def _url_servicio(modelo_embed: str | None = None) -> str:
    modelo = _normalizar_modelo_embed(modelo_embed)
    if modelo == MODELO_MISTRAL:
        # Explícito para Mistral: nunca hace fallback silencioso a GESTOR_EMBEDDINGS_URL (EmbeddingGemma).
        return (os.environ.get("GESTOR_MISTRAL_EMBED_URL") or URL_MISTRAL_DEFAULT).rstrip("/")
    return (os.environ.get("GESTOR_EMBEDDINGS_URL") or URL_DEFAULT).rstrip("/")


def _normalizar_modelo_embed(modelo_embed: str | None) -> str:
    if modelo_embed is None or not str(modelo_embed).strip():
        return MODELO_DEFECTO
    clave = str(modelo_embed).strip().lower()
    if clave in ("mistral", "mistral-embed", "mistral-multimodal-embed", MODELO_MISTRAL):
        return MODELO_MISTRAL
    if clave in ("egemma", "embeddinggemma", MODELO_DEFECTO):
        return MODELO_DEFECTO
    return clave


def _validar_modelo_embed(valor) -> tuple[str | None, dict | None]:
    if valor is None:
        return None, None
    if not isinstance(valor, str) or not valor.strip():
        return None, {"codigo": "entrada", "mensaje": "modelo_embed debe ser un identificador válido"}
    norm = _normalizar_modelo_embed(valor)
    if norm not in MODELOS_EMBED:
        validos = ", ".join(sorted(MODELOS_EMBED))
        return None, {"codigo": "entrada", "mensaje": f"modelo_embed desconocido (válidos: {validos})"}
    return norm, None


def _dimension_de(modelo_embed: str) -> int:
    return int((MODELOS_EMBED.get(modelo_embed) or MODELOS_EMBED[MODELO_DEFECTO])["dimension"])


def _modelos_disponibles_resumen(*, disponible_gib: float | None = None, presion: int | None = None) -> list[dict]:
    variante_m, motivo_m = _mistral_emb.elegir_variante(
        disponible_gib=disponible_gib, presion=presion, exigir_local=False
    )
    snap_m = bool(
        _mistral_emb.snapshot_local("4bit") or _mistral_emb.snapshot_local("bf16")
    )
    return [
        {
            "id": MODELO_DEFECTO,
            "nombre": MODELOS_EMBED[MODELO_DEFECTO]["nombre"],
            "dimension": MODELOS_EMBED[MODELO_DEFECTO]["dimension"],
            "cuantizacion": "bf16",
            "licencia": MODELOS_EMBED[MODELO_DEFECTO]["licencia"],
            "disponible": True,
            "motivo": "servicio local en 127.0.0.1:8737",
        },
        {
            "id": MODELO_MISTRAL,
            "nombre": MODELOS_EMBED[MODELO_MISTRAL]["nombre"],
            "dimension": MODELOS_EMBED[MODELO_MISTRAL]["dimension"],
            "cuantizacion": variante_m or "4bit",
            "licencia": MODELOS_EMBED[MODELO_MISTRAL]["licencia"],
            "disponible": snap_m and variante_m is not None,
            "motivo": motivo_m if snap_m else f"pesos de Mistral Multimodal Embed no descargados {nombre_visible('en')}",
        },
    ]


def _error(codigo, mensaje, campo=None, errores=None):
    error = {"codigo": codigo, "mensaje": mensaje}
    if campo is not None:
        error["campo"] = campo
    r = {"version_contrato": VERSION_CONTRATO, "estado": "error", "error": error}
    if errores:
        r["errores"] = list(errores)
    return r


def _hash_fichero(ruta):
    h = hashlib.sha256()
    with open(ruta, "rb") as f:
        while True:
            trozo = f.read(1024 * 1024)
            if not trozo:
                break
            h.update(trozo)
    return h.hexdigest()


def _dentro(ruta, raiz):
    real = os.path.realpath(ruta)
    base = os.path.realpath(raiz)
    return real == base or real.startswith(base + os.sep)


def _ruta_limpia(ruta) -> str:
    p = os.path.expanduser(str(ruta).strip())
    return os.path.normpath(os.path.abspath(p))


def _es_enlace_lstat(ruta) -> bool:
    try:
        return stat.S_ISLNK(os.lstat(ruta).st_mode)
    except OSError:
        return False


def _tiene_enlace_en_ruta(ruta, *, base=None) -> bool:
    """Recorre los componentes con lstat antes de realpath() para detectar symlinks."""
    p = _ruta_limpia(ruta)
    if base is not None:
        b = _ruta_limpia(base)
        if p != b and not p.startswith(b + os.sep):
            return True
        actual = b
        if _es_enlace_lstat(actual):
            return True
        if p == b:
            return False
        for parte in p[len(b) + 1:].split(os.sep):
            if not parte:
                continue
            actual = os.path.join(actual, parte)
            if _es_enlace_lstat(actual):
                return True
        return False

    partes = [x for x in p.split(os.sep) if x]
    actual = os.sep
    for parte in partes:
        actual = os.path.join(actual, parte)
        if actual in _ENLACES_SISTEMA_MAC and actual != p:
            continue
        if _es_enlace_lstat(actual):
            return True
    return False


def _dimensiones_imagen(ruta):
    """Compatibilidad: el lector único vive en `util.dimensiones_imagen`."""
    return util.dimensiones_imagen(ruta)


def _normalizar(ruta):
    return os.path.realpath(os.path.expanduser(str(ruta).strip()))


def _modalidad_de(ruta):
    ext = os.path.splitext(str(ruta).lower())[1]
    if ext in _EXTENSIONES_IMAGEN:
        return "imagen"
    if ext in _EXTENSIONES_AUDIO:
        return "audio"
    if ext in _EXTENSIONES_VIDEO:
        return "video"
    if ext in _EXTENSIONES_3D:
        return "3d"
    return None


def _es_peso(ruta):
    return os.path.splitext(str(ruta).lower())[1] in _EXTENSIONES_PESO


def es_secreto(ruta):
    base = os.path.basename(str(ruta)).lower()
    ext = os.path.splitext(base)[1]
    if ext in _EXTENSIONES_SECRETO:
        return True
    if base in _NOMBRE_SECRETO_EXACTO:
        return True
    if _NOMBRE_SECRETO.search(base):
        return True
    if base.startswith(".env") and ext in _EXTENSIONES_MEDIA:
        return True
    return False


def _id_de(raiz, ruta_logica):
    return hashlib.sha256(f"{raiz}/{ruta_logica}".encode("utf-8")).hexdigest()[:16]


def _texto_corto(s, limite=MAX_PROMPT):
    if not isinstance(s, str):
        return None
    return s.strip()[:limite] if s.strip() else None


# ─────────────────────────── Raíces ───────────────────────────

def _cargar_raices_config():
    datos = util.leer_json(_ruta_raices(), None)
    raices = datos.get("raíces") if isinstance(datos, dict) else None
    if not isinstance(raices, list):
        return []
    salida = []
    visto = set()
    for r in raices:
        if not isinstance(r, dict) or not isinstance(r.get("ruta"), str):
            continue
        cruda = r["ruta"].strip()
        if not cruda or not os.path.isabs(cruda):
            continue
        limpia = _ruta_limpia(cruda)
        if _es_enlace_lstat(limpia) or _tiene_enlace_en_ruta(limpia):
            continue
        try:
            lst = os.lstat(limpia)
        except OSError:
            continue
        if not stat.S_ISDIR(lst.st_mode):
            continue
        real = _normalizar(limpia)
        if not os.path.isdir(real):
            continue
        if real in visto:
            continue
        visto.add(real)
        salida.append({"ruta": real, "origen": "usuario"})
    return salida


def _guardar_raices_config(raices):
    carpeta = _dir_estado()
    os.makedirs(carpeta, mode=0o700, exist_ok=True)
    os.chmod(carpeta, 0o700)
    util.guardar_json(_ruta_raices(), {"version": 1,
                                       "raíces": [{"ruta": r["ruta"], "origen": r["origen"]} for r in raices]},
                      modo=0o600)


def _raices_configuradas():
    """Raíces activas: galería como defecto + las extra explícitas."""
    salida = [{"ruta": os.path.realpath(rutas.GENERACIONES), "origen": "defecto"}]
    for r in _cargar_raices_config():
        if r["ruta"] == salida[0]["ruta"]:
            continue
        salida.append({"ruta": r["ruta"], "origen": "usuario"})
    return salida


def _validar_raiz(ruta):
    if not isinstance(ruta, str) or not ruta.strip():
        return {"codigo": "entrada", "mensaje": "la ruta debe ser un texto no vacío"}
    p = ruta.strip()
    if len(p) > MAX_ROOT:
        return {"codigo": "entrada", "mensaje": "la ruta es demasiado larga"}
    if not os.path.isabs(os.path.expanduser(p)):
        return {"codigo": "entrada", "mensaje": "la ruta debe ser absoluta"}
    limpia = _ruta_limpia(p)
    try:
        lst = os.lstat(limpia)
    except OSError:
        return {"codigo": "ruta", "mensaje": "la carpeta no existe"}
    if stat.S_ISLNK(lst.st_mode) or _tiene_enlace_en_ruta(limpia):
        return {"codigo": "ruta", "mensaje": "la raíz no puede ser un enlace simbólico"}
    if not stat.S_ISDIR(lst.st_mode):
        return {"codigo": "ruta", "mensaje": "la ruta debe ser una carpeta"}
    real = _normalizar(limpia)
    if real == os.path.sep:
        return {"codigo": "ruta", "mensaje": "no se puede indexar la raíz del sistema"}
    estado = os.path.realpath(_dir_estado())
    if real == estado or real == os.path.dirname(estado) or _dentro(estado, real):
        return {"codigo": "ruta", "mensaje": "la carpeta del gestor y sus padres no son raíces válidas"}
    return None


# ─────────────────────────── Índice ───────────────────────────

def _leer_indice():
    return _cargar_indice()


def _cargar_indice():
    datos = util.leer_json(_ruta_indice(), None)
    if not isinstance(datos, dict):
        return {"version": 1, "estado": "sin_indice", "modelo_embed": MODELO_DEFECTO,
                "dimension": DIMENSIONES, "cuantizacion_embed": "bf16",
                "ram_libre_gib": None, "aplazado_ram": None,
                "archivos": {}, "errores": [],
                "raíces": [], "creado": None, "actualizado": None, "comprobado": None}
    archivos = datos.get("archivos")
    if not isinstance(archivos, dict):
        archivos = {}
    saneados = {}
    for ruta, a in archivos.items():
        if not isinstance(a, dict):
            continue
        if not isinstance(a.get("ruta_logica"), str):
            continue
        emb = a.get("embedding")
        if a.get("modalidad") in ("imagen", "audio", "video", "documento") and not (isinstance(emb, list) and emb):
            emb = None
        if a.get("modalidad") == "3d":
            emb = None
        pemb = a.get("prompt_embedding")
        if not (isinstance(pemb, list) and pemb):
            pemb = None
        saneados[ruta] = {
            "id": a.get("id") if isinstance(a.get("id"), str) else _id_de(a.get("raiz") or "", a.get("ruta_logica") or ""),
            "raiz": a.get("raiz") if isinstance(a.get("raiz"), str) else None,
            "ruta_logica": a.get("ruta_logica"),
            "modalidad": a.get("modalidad") if isinstance(a.get("modalidad"), str) else None,
            "ext": a.get("ext") if isinstance(a.get("ext"), str) else None,
            "job_id": a.get("job_id") if isinstance(a.get("job_id"), str) else None,
            "modelo": a.get("modelo") if isinstance(a.get("modelo"), dict) else None,
            "receta": a.get("receta") if isinstance(a.get("receta"), dict) else None,
            "fecha": a.get("fecha") if isinstance(a.get("fecha"), str) else None,
            "duracion_s": a.get("duracion_s") if isinstance(a.get("duracion_s"), (int, float)) and not isinstance(a.get("duracion_s"), bool) else None,
            "minuto": a.get("minuto") if isinstance(a.get("minuto"), int) and not isinstance(a.get("minuto"), bool) else None,
            "bytes": a.get("bytes") if isinstance(a.get("bytes"), int) and not isinstance(a.get("bytes"), bool) else None,
            "sha256": a.get("sha256") if isinstance(a.get("sha256"), str) else None,
            "mime": a.get("mime") if isinstance(a.get("mime"), str) else None,
            "prompt": _texto_corto(a.get("prompt")),
            "proyecto": _texto_corto(a.get("proyecto"), 128),
            "tipo": a.get("tipo") if isinstance(a.get("tipo"), str) else None,
            "coleccion_id": a.get("coleccion_id") if isinstance(a.get("coleccion_id"), str) else None,
            "mtime": a.get("mtime") if isinstance(a.get("mtime"), int) else None,
            "size": a.get("size") if isinstance(a.get("size"), int) else None,
            "embedding": emb if isinstance(emb, list) else None,
            "prompt_embedding": pemb,
            "tramos": a.get("tramos") if isinstance(a.get("tramos"), list) else None,
            "error": a.get("error") if isinstance(a.get("error"), dict) else None,
            "actualizado": a.get("actualizado") if isinstance(a.get("actualizado"), (int, float)) else None,
        }
    modelo_idx = _normalizar_modelo_embed(datos.get("modelo_embed"))
    if modelo_idx not in MODELOS_EMBED:
        modelo_idx = MODELO_DEFECTO
    dim_idx = datos.get("dimension")
    if not isinstance(dim_idx, int) or dim_idx <= 0:
        dim_idx = _dimension_de(modelo_idx)
    return {"version": 1,
            "estado": datos.get("estado") if isinstance(datos.get("estado"), str) else "sin_indice",
            "modelo_embed": modelo_idx,
            "dimension": dim_idx,
            "cuantizacion_embed": datos.get("cuantizacion_embed") if isinstance(datos.get("cuantizacion_embed"), str) else "bf16",
            "ram_libre_gib": datos.get("ram_libre_gib") if isinstance(datos.get("ram_libre_gib"), (int, float)) else None,
            "aplazado_ram": datos.get("aplazado_ram") if isinstance(datos.get("aplazado_ram"), str) else None,
            "archivos": saneados,
            "errores": list(datos.get("errores") or []) if isinstance(datos.get("errores"), list) else [],
            "raíces": list(datos.get("raíces") or []) if isinstance(datos.get("raíces"), list) else [],
            "creado": datos.get("creado") if isinstance(datos.get("creado"), (int, float)) else None,
            "actualizado": datos.get("actualizado") if isinstance(datos.get("actualizado"), (int, float)) else None,
            "comprobado": datos.get("comprobado") if isinstance(datos.get("comprobado"), (int, float)) else None}


def _guardar_indice(idx):
    carpeta = _dir_estado()
    os.makedirs(carpeta, mode=0o700, exist_ok=True)
    os.chmod(carpeta, 0o700)
    util.guardar_json(_ruta_indice(), idx, modo=0o600)


# ─────────────────────────── Descubrimiento ───────────────────────────

def _leer_receta(carpeta):
    ruta = os.path.join(carpeta, "receta.json")
    try:
        lst = os.lstat(ruta)
        if stat.S_ISLNK(lst.st_mode) or not stat.S_ISREG(lst.st_mode) or lst.st_size > MAX_RECETA_BYTES:
            return None
        datos = util.leer_json(ruta, None)
    except OSError:
        return None
    return datos if isinstance(datos, dict) else None


def _salidas_de_ficha(receta, carpeta, errores):
    """Las salidas válidas de una receta: dentro de la carpeta, sin enlaces ni ocultos."""
    sal = []
    for s in (receta.get("salidas") if isinstance(receta, dict) else None) or []:
        if not isinstance(s, dict) or not isinstance(s.get("ruta"), str):
            continue
        ruta = s["ruta"]
        if not ruta.startswith(carpeta + os.sep):
            ruta = os.path.join(carpeta, os.path.basename(ruta))
        if not ruta.startswith(carpeta + os.sep):
            continue
        if os.path.basename(ruta).startswith("."):
            continue
        if _es_enlace_lstat(ruta) or _tiene_enlace_en_ruta(ruta, base=carpeta):
            errores.append({"codigo": "enlace", "mensaje": "la salida es un enlace simbólico", "ruta": ruta})
            continue
        real = os.path.realpath(ruta)
        if not _dentro(real, carpeta):
            errores.append({"codigo": "enlace", "mensaje": "la salida sale de la carpeta", "ruta": ruta})
            continue
        if os.path.isfile(real):
            sal.append({"ruta": real, "mime": s.get("mime"), "bytes": s.get("bytes"), "sha256": s.get("sha256")})
    return sal


def _carpetas_generaciones():
    raiz = rutas.GENERACIONES
    if _es_enlace_lstat(raiz) or not os.path.isdir(raiz):
        return []
    tipos = ("imagen", "audio_voz", "musica", "video", "3d", "otros")
    sal = []
    for tipo in tipos:
        base = os.path.join(raiz, tipo)
        if _es_enlace_lstat(base) or not os.path.isdir(base):
            continue
        for fecha in sorted(os.listdir(base)):
            dia = os.path.join(base, fecha)
            if not _RE_FECHA.match(fecha) or _es_enlace_lstat(dia) or not os.path.isdir(dia):
                continue
            for jid in sorted(os.listdir(dia)):
                carpeta = os.path.join(dia, jid)
                if _RE_JOB.match(jid) and not _es_enlace_lstat(carpeta) and os.path.isdir(carpeta) and _dentro(carpeta, raiz):
                    sal.append({"job_id": jid, "tipo": tipo, "fecha": fecha, "carpeta": carpeta})
    return sal


def _modelo_limpio(modelo):
    if not isinstance(modelo, dict):
        return None
    return {"id": modelo.get("id") if isinstance(modelo.get("id"), str) else None,
            "familia": modelo.get("familia") if isinstance(modelo.get("familia"), str) else None,
            "base": modelo.get("base") if isinstance(modelo.get("base"), str) else None,
            "nombre": modelo.get("nombre") if isinstance(modelo.get("nombre"), str) else None,
            "revision": modelo.get("revision") if isinstance(modelo.get("revision"), str) else None,
            "sha256": modelo.get("sha256") if isinstance(modelo.get("sha256"), str) else None}


def _descubrir_galeria(errores):
    candidatos = []
    raiz_gen = os.path.realpath(rutas.GENERACIONES)
    for c in _carpetas_generaciones():
        carpeta = c["carpeta"]
        receta = _leer_receta(carpeta)
        if not isinstance(receta, dict):
            errores.append({"codigo": "receta", "mensaje": "la receta no es un objeto JSON o no se puede leer",
                            "ruta": carpeta})
            continue
        salidas = _salidas_de_ficha(receta, carpeta, errores)
        modelo = _modelo_limpio(receta.get("modelo"))
        motor_version = receta.get("motor_version") if isinstance(receta.get("motor_version"), str) else None
        es_temporal = c["tipo"] in ("video", "audio_voz", "musica")
        duracion = receta.get("duracion_s") if es_temporal else None
        if not (isinstance(duracion, (int, float)) and not isinstance(duracion, bool)):
            duracion = None
        minuto = int(duracion // 60) if (es_temporal and duracion is not None) else None
        receta_publica = {
            "modo": receta.get("modo") if isinstance(receta.get("modo"), str) else None,
            "motor_id": receta.get("motor_id") if isinstance(receta.get("motor_id"), str) else None,
            "motor_version": motor_version,
        }
        proyecto = _texto_corto(receta.get("proyecto"), 128) if isinstance(receta.get("proyecto"), str) else None
        for s in salidas:
            candidatos.append({
                "ruta": s["ruta"], "raiz": raiz_gen, "ruta_logica": os.path.relpath(s["ruta"], raiz_gen),
                "job_id": c["job_id"], "tipo": c["tipo"], "fecha": c["fecha"],
                "modelo": modelo, "receta": receta_publica, "prompt": _texto_corto(receta.get("prompt")),
                "duracion_s": float(duracion) if duracion is not None else None,
                "minuto": minuto, "proyecto": proyecto,
                "mime": s.get("mime") or _MIME.get(os.path.splitext(s["ruta"])[1].lower(), "application/octet-stream"),
                "bytes_receta": s.get("bytes"), "sha256_receta": s.get("sha256"),
            })
    return candidatos


def _descubrir_extra(raiz, errores):
    raiz_limpia = _ruta_limpia(raiz)
    if _es_enlace_lstat(raiz_limpia) or _tiene_enlace_en_ruta(raiz_limpia):
        errores.append({"codigo": "enlace", "mensaje": "la raíz es un enlace simbólico", "ruta": raiz_limpia})
        return []
    raiz_real = os.path.realpath(raiz_limpia)
    salida = []
    try:
        for via, dirs, nombres in os.walk(raiz_real, followlinks=False):
            dirs_ok = []
            for d in sorted(dirs):
                if d.startswith("."):
                    continue
                sub = os.path.join(via, d)
                if _es_enlace_lstat(sub):
                    errores.append({"codigo": "enlace", "mensaje": "la carpeta es un enlace simbólico", "ruta": sub})
                    continue
                dirs_ok.append(d)
            dirs[:] = dirs_ok
            for n in sorted(nombres):
                if n.startswith("."):
                    continue
                path = os.path.join(via, n)
                try:
                    lst = os.lstat(path)
                except OSError:
                    errores.append({"codigo": "ruta", "mensaje": "no se pudo leer el archivo", "ruta": path})
                    continue
                if stat.S_ISLNK(lst.st_mode):
                    errores.append({"codigo": "enlace", "mensaje": "la entrada es un enlace simbólico", "ruta": path})
                    continue
                if not stat.S_ISREG(lst.st_mode):
                    continue
                real = os.path.realpath(path)
                if not _dentro(real, raiz_real):
                    errores.append({"codigo": "enlace", "mensaje": "la entrada sale de la raíz", "ruta": path})
                    continue
                salida.append({
                    "ruta": real, "raiz": raiz_real,
                    "ruta_logica": os.path.relpath(path, raiz_real),
                    "job_id": None, "tipo": None, "fecha": None,
                    "modelo": None, "receta": None, "prompt": None, "duracion_s": None,
                    "minuto": None, "proyecto": None,
                    "mime": _MIME.get(os.path.splitext(path)[1].lower(), "application/octet-stream"),
                    "bytes_receta": None, "sha256_receta": None,
                })
    except Exception as e:   # noqa: BLE001
        errores.append({"codigo": "ruta", "mensaje": f"no se pudo leer la raíz ({type(e).__name__})", "ruta": raiz_real})
    return salida


def _descubrir_todo(errores, raices_explicitas=None):
    """Todos los candidatos de las raíces activas o explícitas (deduplicados por realpath)."""
    candidatos = []
    raiz_gen = os.path.realpath(rutas.GENERACIONES)
    if raices_explicitas is not None:
        fuentes = [
            {"ruta": os.path.realpath(r),
             "origen": "defecto" if os.path.realpath(r) == raiz_gen else "usuario"}
            for r in raices_explicitas
        ]
    else:
        fuentes = _raices_configuradas()

    for r in fuentes:
        if r["origen"] == "defecto":
            candidatos.extend(_descubrir_galeria(errores))
        else:
            candidatos.extend(_descubrir_extra(r["ruta"], errores))
    por_real = {}
    for c in candidatos:
        real = os.path.realpath(c["ruta"])
        if real in por_real:
            continue
        por_real[real] = c

    utiles = []
    rechazados = []
    for ruta in sorted(por_real):
        c = por_real[ruta]
        modalidad = _modalidad_de(ruta)
        if modalidad is None:
            continue   # no un artefacto soportado: se ignora silenciosamente
        if _es_peso(ruta):
            rechazados.append({**c, "codigo": "peso", "mensaje": "pesos de modelos no se indexan"})
            continue
        if es_secreto(ruta):
            rechazados.append({**c, "codigo": "secreto", "mensaje": "archivos secretos no se indexan"})
            continue
        try:
            st = os.stat(ruta)
        except OSError:
            continue
        if st.st_size > MAX_MEDIA_BYTES:
            rechazados.append({**c, "codigo": "tamaño",
                               "mensaje": f"archivo demasiado grande (máx {cantidades.disco(MAX_MEDIA_BYTES)})",
                               "mtime": st.st_mtime_ns, "size": st.st_size, "bytes": st.st_size})
            continue
        if modalidad == "imagen":
            dims = _dimensiones_imagen(ruta)
            if dims is not None and dims[0] * dims[1] > MAX_IMAGEN_PIXELES:
                rechazados.append({**c, "codigo": "tamaño",
                                   "mensaje": f"imagen demasiado grande ({dims[0]}x{dims[1]} píxeles)",
                                   "mtime": st.st_mtime_ns, "size": st.st_size, "bytes": st.st_size})
                continue
        if len(utiles) >= MAX_ARCHIVOS:
            errores.append({"codigo": "limite",
                            "mensaje": f"se alcanzó el tope de {MAX_ARCHIVOS} archivos",
                            "ruta": ruta})
            break
        utiles.append({**c, "modalidad": modalidad, "ext": os.path.splitext(ruta)[1].lower(),
                       "bytes": st.st_size, "size": st.st_size, "mtime": st.st_mtime_ns})
    return utiles, rechazados


# ─────────────────────────── Embeddings ───────────────────────────

def _sin_redirects():
    class _SR(urllib.request.HTTPRedirectHandler):
        def redirect_request(self, *a, **k):   # noqa: D401 — nunca seguir 3xx fuera de loopback
            return None
    return _SR()


def _base_embed(url: str) -> str:
    base = str(url).rstrip("/")
    if base.endswith("/v1"):
        base = base[:-3].rstrip("/")
    return base


def _pedir_embed(url, cuerpo, timeout):
    base = _base_embed(url)
    if not embeddings_servicio.de_fiar(base):
        raise embeddings_servicio.NoDisponible(base)
    datos = json.dumps(cuerpo).encode("utf-8")
    req = urllib.request.Request(
        base + "/embed",
        data=datos,
        method="POST",
        headers={"Content-Type": "application/json", "Accept": "application/json"},
    )
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}), _sin_redirects())
    try:
        with opener.open(req, timeout=timeout) as r:
            return json.load(r)
    except urllib.error.HTTPError as err:
        err.close()
        raise


def _entrada_media(c):
    mod = c.get("modalidad")
    if mod == "imagen":
        return {"image": c["ruta"]}
    if mod == "audio":
        return {"audio": {"src": c["ruta"]}}
    if mod == "video":
        return {"video": c["ruta"]}
    return None


def _tramos_media(c):
    """Devuelve lista de (entrada_embed, inicio_s, fin_s) respetando ventanas de EmbeddingGemma."""
    mod = c.get("modalidad")
    ruta = c["ruta"]
    dur = c.get("duracion_s")
    if mod == "imagen":
        return [({"image": ruta}, None, None)]
    if mod == "audio":
        if isinstance(dur, (int, float)) and dur > AUDIO_VENTANA_S:
            paso = max(1.0, AUDIO_VENTANA_S - AUDIO_SOLAPE_S)
            tramos = []
            inicio = 0.0
            while inicio < dur and len(tramos) < MAX_TRAMOS:
                fin = min(float(dur), inicio + AUDIO_VENTANA_S)
                tramos.append(({"audio": {"src": ruta, "start": round(inicio, 3), "end": round(fin, 3)}},
                               round(inicio, 3), round(fin, 3)))
                if fin >= dur:
                    break
                inicio += paso
            return tramos
        return [({"audio": {"src": ruta}}, 0.0 if dur is not None else None, float(dur) if dur is not None else None)]
    if mod == "video":
        # Embedding uniforme de todo el vídeo (vía video_max_frames + video_overflow en la petición):
        # no se trocea en ventanas de start/end; si hiciera falta, tramos son solo metadatos.
        return [({"video": ruta}, 0.0 if dur is not None else None, float(dur) if dur is not None else None)]
    return []


def _validar_vectores(datos, n):
    if not isinstance(datos, dict):
        return None
    emb = datos.get("embeddings")
    if not isinstance(emb, list) or len(emb) != n:
        return None
    vectores = []
    for v in emb:
        if not isinstance(v, list) or not v:
            return None
        for x in v:
            if isinstance(x, bool) or not isinstance(x, (int, float)):
                return None
        vectores.append(list(v))
    dims = {len(v) for v in vectores}
    if len(dims) != 1:
        return None
    return vectores


def _normal(v):
    norma = sum(float(x) * float(x) for x in v) ** 0.5
    if norma <= 0:
        return list(v)
    return [float(x) / norma for x in v]


def _descubrir_documentos_colecciones(modelo_objetivo: str, dimension_objetivo: int) -> list[dict]:
    """Reutiliza las colecciones de Documentos en el índice único sin duplicar extracciones."""
    carpeta = rutas.estado("documentos")
    if not os.path.isdir(carpeta):
        return []
    salida = []
    try:
        nombres = sorted(os.listdir(carpeta))
    except OSError:
        return []
    for cid in nombres:
        indice_path = os.path.join(carpeta, cid, "indice.json")
        if not os.path.isfile(indice_path):
            continue
        datos = util.leer_json(indice_path, None)
        if not isinstance(datos, dict):
            continue
        col_nombre = _texto_corto(datos.get("nombre") or cid, 128) or cid
        col_modelo = _normalizar_modelo_embed(datos.get("modelo_embed"))
        col_dim = datos.get("dimension") if isinstance(datos.get("dimension"), int) else _dimension_de(col_modelo)
        mismo_espacio = (col_modelo == modelo_objetivo and col_dim == dimension_objetivo)
        frags_por_ruta: dict[str, list[dict]] = {}
        for frag in (datos.get("fragmentos") or []):
            if not isinstance(frag, dict) or not isinstance(frag.get("ruta"), str):
                continue
            frags_por_ruta.setdefault(frag["ruta"], []).append(frag)
        for ruta_doc, meta in (datos.get("archivos") or {}).items():
            if not isinstance(meta, dict) or meta.get("error"):
                continue
            frags = frags_por_ruta.get(ruta_doc) or []
            if not frags:
                continue
            titulo = _texto_corto(meta.get("title") or os.path.basename(ruta_doc), 160) or os.path.basename(ruta_doc)
            resumen = " ".join(str(f.get("texto") or "").strip() for f in frags[:3] if f.get("texto"))
            texto_embed = _texto_corto(f"{titulo}: {resumen}" if resumen else titulo, 1000)
            vec_reusable = None
            if mismo_espacio:
                vecs = [f.get("embedding") for f in frags if isinstance(f.get("embedding"), list) and len(f["embedding"]) == dimension_objetivo]
                if vecs:
                    suma = [0.0] * dimension_objetivo
                    for v in vecs:
                        for i_d, x in enumerate(v):
                            suma[i_d] += float(x)
                    vec_reusable = _normal(suma)
            raiz_doc = os.path.dirname(ruta_doc) if os.path.isabs(ruta_doc) else f"documento:{cid}"
            ruta_logica = f"documentos/{cid}/{os.path.basename(ruta_doc)}"
            salida.append({
                "ruta": ruta_doc,
                "raiz": raiz_doc,
                "ruta_logica": ruta_logica,
                "modalidad": "documento",
                "ext": os.path.splitext(ruta_doc)[1].lower() or ".txt",
                "job_id": None,
                "modelo": None,
                "receta": {"modo": "documento", "motor_id": col_nombre},
                "fecha": None,
                "duracion_s": None,
                "minuto": None,
                "bytes": meta.get("bytes"),
                "mime": "text/plain",
                "prompt": _texto_corto(f"{titulo} — {resumen}" if resumen else titulo, MAX_PROMPT),
                "texto_embed": texto_embed,
                "proyecto": col_nombre,
                "tipo": meta.get("tipo") or "documento",
                "coleccion_id": cid,
                "mtime": meta.get("mtime"),
                "size": meta.get("size"),
                "sha256": meta.get("hash"),
                "vec_reusable": vec_reusable,
            })
    return salida


def _embeddings_media(url, entradas, deadline, lote_max=LOTE, *, modelo_embed: str = MODELO_DEFECTO):
    """Un vector por entrada; None en los lotes que el servicio rechace."""
    lote_tam = max(1, int(lote_max or LOTE))
    dim = _dimension_de(modelo_embed)
    v_frames = int((MODELOS_EMBED.get(modelo_embed) or MODELOS_EMBED[MODELO_DEFECTO])["video_max_frames"])
    vectores = [None] * len(entradas)
    pendientes = list(range(len(entradas)))
    while pendientes:
        lote_idx = pendientes[:lote_tam]
        pendientes = pendientes[lote_tam:]
        restante = deadline - time.time()
        if restante <= 0.05:
            break
        lote = [entradas[k] for k in lote_idx]
        cuerpo = {"inputs": lote}
        if modelo_embed == MODELO_DEFECTO:
            cuerpo["dimensions"] = dim
        else:
            cuerpo["model"] = modelo_embed
        if any(isinstance(i, dict) and "video" in i for i in lote):
            cuerpo["video_max_frames"] = v_frames
            cuerpo["video_overflow"] = "uniform"
        try:
            datos = _pedir_embed(url, cuerpo, timeout=restante)
        except Exception:  # noqa: BLE001
            break
        lote_vectores = _validar_vectores(datos, len(lote_idx))
        if lote_vectores is None:
            break
        for k, vec in zip(lote_idx, lote_vectores):
            vectores[k] = _normal(vec)
    return vectores


def _embeddings_textos(url, textos, deadline, *, task: str = "document", modelo_embed: str = MODELO_DEFECTO):
    """Embebe textos (prompts o documentos) en el mismo espacio vectorial del índice."""
    if not textos:
        return []
    dim = _dimension_de(modelo_embed)
    vectores = [None] * len(textos)
    for inicio in range(0, len(textos), LOTE):
        restante = deadline - time.time()
        if restante <= 0.05:
            break
        lote = textos[inicio:inicio + LOTE]
        cuerpo = {"inputs": lote}
        if modelo_embed == MODELO_DEFECTO:
            cuerpo["dimensions"] = dim
            cuerpo["task"] = task
        else:
            cuerpo["model"] = modelo_embed
        try:
            datos = _pedir_embed(url, cuerpo, timeout=restante)
        except Exception:  # noqa: BLE001
            break
        lote_vectores = _validar_vectores(datos, len(lote))
        if lote_vectores is None:
            break
        for offset, vec in enumerate(lote_vectores):
            vectores[inicio + offset] = _normal(vec)
    return vectores


def _extraer_fotograma_temporal(ruta_video: str, segundo: float) -> str:
    """Extrae un fotograma PNG temporal 0600 en el estado del gestor (para modelos sin entrada `frame`)."""
    import tempfile
    carpeta = _dir_estado()
    os.makedirs(carpeta, mode=0o700, exist_ok=True)
    fd, tmp_png = tempfile.mkstemp(prefix="fotograma-", suffix=".png", dir=carpeta)
    os.close(fd)
    os.chmod(tmp_png, 0o600)
    try:
        from . import base
        ffmpeg = base.ejecutable("ffmpeg")
        if not ffmpeg:
            raise ValueError(idioma.texto("pieza_falta", pieza="FFmpeg"))
        r = subprocess.run(
            [ffmpeg, "-y", "-ss", f"{float(segundo):.3f}", "-i", ruta_video, "-frames:v", "1", "-q:v", "2", tmp_png],
            capture_output=True, timeout=20,
        )
        if r.returncode == 0 and os.path.isfile(tmp_png) and os.path.getsize(tmp_png) > 0:
            return tmp_png
    except (OSError, subprocess.SubprocessError):
        pass
    try:
        os.unlink(tmp_png)
    except OSError:
        pass
    raise ValueError("no se pudo extraer el fotograma del vídeo")


def _cosine(a, b):
    if not a or not b:
        return 0.0
    n = min(len(a), len(b))
    return sum(float(a[i]) * float(b[i]) for i in range(n))


def _score_literal(consulta, ficha):
    términos = consulta.lower().split()
    if not términos:
        return 0.0
    cuerpo = " ".join(str(x) for x in ficha if isinstance(x, str) and x).lower()
    aciertos = sum(1 for t in términos if re.search(rf"\b{re.escape(t)}\b", cuerpo))
    base = aciertos / len(términos)
    if consulta.lower() in cuerpo:
        base = min(base + 0.5, 1.0)
    return round(base, 4)


# ─────────────────────────── Trabajo ───────────────────────────

def _job_de():
    mejor = None
    for t in trabajos.listar():
        if t.get("tipo") != TIPO_TRABAJO:
            continue
        if mejor is None or float(t.get("creado") or 0) > float(mejor.get("creado") or 0):
            mejor = t
    return mejor


def _reconciliar_trabajo():
    trabajo = _job_de()
    if trabajo is None:
        return
    if trabajo.get("estado") not in ("preparado", "en_curso", "cancelando"):
        return
    if trabajos.vivo(trabajo):
        return
    meta = dict(trabajo.get("meta") or {})
    meta["fase"] = "fallido"
    meta["paso"] = "proceso muerto"
    meta["error"] = {"codigo": "trabajador", "mensaje": "proceso muerto"}
    try:
        trabajos.actualizar(trabajo["id"], estado="fallido", meta=meta, mensaje="proceso muerto")
    except Exception:
        pass
    idx = _cargar_indice()
    if idx.get("estado") == "indexando":
        idx["estado"] = "fallido"
        _guardar_indice(idx)


def _progreso_trabajo(job_id, hechos, total):
    try:
        t = trabajos.leer(job_id)
    except ValueError:
        return
    if not isinstance(t, dict):
        return
    meta = dict(t.get("meta") or {})
    meta["progreso"] = {"hechos": hechos, "total": total}
    try:
        trabajos.actualizar(job_id, meta=meta)
    except ValueError:
        pass


def _motivo_aplazado(resultado) -> str | None:
    """Motivo de un resultado aplazado (p. ej. poca RAM), o None si el resultado no está aplazado."""
    if resultado.get("estado") != "aplazado":
        return None
    return str(resultado.get("aplazado_ram") or (resultado.get("error") or {}).get("mensaje") or "aplazado")


def _cerrar_trabajo(job_id, meta, resultado):
    """Cierra el trabajo. Un aplazamiento (p. ej. por RAM) no es un fallo: queda «completado» con
    `meta.aplazado = {"motivo": ...}`, la forma que leen el historial de operaciones y la app, y sin error."""
    meta = dict(meta or {})
    error = resultado.get("error")
    motivo_aplazado = _motivo_aplazado(resultado)
    exitoso = resultado.get("estado") == "completado" or motivo_aplazado is not None
    meta["fase"] = "completado" if exitoso else "fallido"
    meta["paso"] = motivo_aplazado or (error or {}).get("mensaje") or resultado.get("estado") or "?"
    meta["progreso"] = {"hechos": resultado.get("hechos", 0), "total": resultado.get("total", 0)}
    meta["errores"] = list(resultado.get("errores") or [])
    meta["error"] = None if motivo_aplazado else error
    if motivo_aplazado:
        meta["aplazado"] = {"motivo": motivo_aplazado}
    else:
        meta.pop("aplazado", None)
    try:
        trabajos.actualizar(job_id, estado="completado" if exitoso else "fallido",
                            meta=meta, mensaje=meta["paso"] or "")
    except ValueError:
        pass


def _cerrojo():
    """Serializa indexar/consultar/borrar y la escritura del índice (reentrante)."""
    carpeta = _dir_estado()
    os.makedirs(carpeta, mode=0o700, exist_ok=True)
    return util.cerrojo(os.path.join(carpeta, ".cerrojo"), reentrante=True)


def _archivos_resumen(idx):
    archivos = idx.get("archivos") or {}
    indexados = sum(1 for a in archivos.values() if not (a or {}).get("error"))
    con_error = sum(1 for a in archivos.values() if (a or {}).get("error"))
    return len(archivos), indexados, con_error


def _reindexar_artefactos(
    progreso=None,
    servicio=None,
    raices=None,
    *,
    modelo_embed: str | None = None,
    disponible_gib: float | None = None,
    presion: int | None = None,
    comprobar_ram=None,
) -> dict:
    try:
        return _reindexar_artefactos_inner(
            progreso=progreso,
            servicio=servicio,
            raices=raices,
            modelo_embed=modelo_embed,
            disponible_gib=disponible_gib,
            presion=presion,
            comprobar_ram=comprobar_ram,
        )
    except Exception as e:  # noqa: BLE001
        return {"estado": "fallido",
                "error": {"codigo": "ejecucion", "mensaje": f"el trabajo falló ({type(e).__name__})"},
                "hechos": 0, "total": 0,
                "archivos": {"total": 0, "indexados": 0, "con_error": 0},
                "errores": []}


def _notificar_progreso(progreso, hechos, total):
    if callable(progreso):
        try:
            progreso(int(hechos), int(total))
        except Exception:
            pass


def _reindexar_artefactos_inner(
    progreso=None,
    servicio=None,
    raices=None,
    *,
    modelo_embed: str | None = None,
    disponible_gib: float | None = None,
    presion: int | None = None,
    comprobar_ram=None,
) -> dict:
    idx = _cargar_indice()
    modelo_objetivo = _normalizar_modelo_embed(modelo_embed or idx.get("modelo_embed") or MODELO_DEFECTO)
    if modelo_objetivo not in MODELOS_EMBED:
        modelo_objetivo = MODELO_DEFECTO
    dim_objetivo = _dimension_de(modelo_objetivo)
    cuant_objetivo = "bf16"

    def _medir_ram_y_variante() -> tuple[str | None, str, float | None]:
        if callable(comprobar_ram):
            lectura = comprobar_ram()
            if isinstance(lectura, tuple) and len(lectura) == 2:
                d_cur, p_cur = lectura
            else:
                d_cur, p_cur = lectura, presion
            var, mot = _mistral_emb.elegir_variante(
                disponible_gib=d_cur, presion=p_cur, exigir_local=False, medir_sistema=False
            )
        else:
            d_cur = _mistral_emb.memoria_disponible_gib() if disponible_gib is None else float(disponible_gib)
            p_cur = _mistral_emb.presion_memoria_nivel() if presion is None else presion
            var, mot = _mistral_emb.elegir_variante(
                disponible_gib=d_cur, presion=p_cur, exigir_local=False, medir_sistema=False
            )
        return var, mot, (float(d_cur) if d_cur is not None else None)

    ram_libre = None
    if modelo_objetivo == MODELO_MISTRAL:
        variante, motivo_ram, ram_libre = _medir_ram_y_variante()
        if variante is None:
            idx["estado"] = "listo" if (idx.get("archivos") or {}) else "sin_indice"
            idx["ram_libre_gib"] = ram_libre
            idx["aplazado_ram"] = motivo_ram
            _guardar_indice(idx)
            n_prev, idx_prev, err_prev = _archivos_resumen(idx)
            return {"estado": "aplazado",
                    "pausado_durante_indexado": False,
                    "error": {"codigo": "memoria", "mensaje": motivo_ram},
                    "aplazado_ram": motivo_ram,
                    "ram_libre_gib": ram_libre,
                    "modelo_embed": modelo_objetivo,
                    "dimension": dim_objetivo,
                    "cuantizacion_embed": idx.get("cuantizacion_embed") or "bf16",
                    "hechos": 0, "total": n_prev,
                    "archivos": {"total": n_prev, "indexados": idx_prev, "con_error": err_prev},
                    "errores": []}
        cuant_objetivo = variante
    else:
        ram_libre = _mistral_emb.memoria_disponible_gib() if disponible_gib is None else float(disponible_gib)

    errores = []
    utiles, rechazados = _descubrir_todo(errores, raices_explicitas=raices)
    docs_colecciones = [] if raices is not None else _descubrir_documentos_colecciones(modelo_objetivo, dim_objetivo)
    cupo_docs = max(0, MAX_ARCHIVOS - len(utiles))
    if len(docs_colecciones) > cupo_docs:
        docs_colecciones = docs_colecciones[:cupo_docs]
    total_candidatos = len(utiles) + len(rechazados) + len(docs_colecciones)
    _notificar_progreso(progreso, 0, total_candidatos)

    try:
        url = (servicio or embeddings_servicio.en_marcha(modelo_objetivo, _url_servicio)).rstrip("/")
        impedimento = None if _busq._loopback(url) else "la búsqueda por significado solo puede usar un servicio en este Mac"
    except embeddings_servicio.NoDisponible as e:
        impedimento = str(e)
    if impedimento:
        # Servicio ilegítimo: conservar el índice anterior; escribir índice solo si es nuevo.
        previos = (idx.get("archivos") or {})
        if not previos:
            idx["archivos"] = {}
            idx["estado"] = "fallido"
            idx["errores"] = list(errores)
            idx["raíces"] = [os.path.realpath(r) for r in raices] if raices is not None else [r["ruta"] for r in _raices_configuradas()]
            idx["actualizado"] = time.time()
            idx["creado"] = idx.get("creado") or idx["actualizado"]
            _guardar_indice(idx)
        else:
            idx["estado"] = "listo"
            _guardar_indice(idx)
        return {"estado": "fallido",
                "error": {"codigo": "servicio", "mensaje": impedimento},
                "hechos": 0, "total": len(utiles),
                "archivos": {"total": len(utiles), "indexados": 0, "con_error": len(errores)},
                "errores": list(errores)}

    # Cambio de modelo, dimensión o cuantización: nunca mezclar vectores de espacios/precisiones distintos.
    archivos_prev = idx.get("archivos") or {}
    dim_inconsistente = any(
        isinstance(reg, dict)
        and isinstance(reg.get("embedding"), list)
        and len(reg["embedding"]) != dim_objetivo
        for reg in archivos_prev.values()
    )
    cuant_prev = (idx.get("cuantizacion_embed") or "").strip().lower()
    cambio_cuantizacion = (
        modelo_objetivo == MODELO_MISTRAL
        and bool(archivos_prev)
        and bool(cuant_prev)
        and cuant_prev != cuant_objetivo
    )
    cambio_espacio = (
        idx.get("modelo_embed") != modelo_objetivo
        or idx.get("dimension") != dim_objetivo
        or dim_inconsistente
        or cambio_cuantizacion
    )
    previos = {} if cambio_espacio else archivos_prev
    actuales: dict = {}
    rechazados_por_real = {}
    for r in rechazados:
        real = os.path.realpath(r["ruta"])
        rechazados_por_real[real] = r

    pendientes_media: list = []
    pendientes_3d: list = []
    pendientes_docs: list = []
    errores_rechazo = []
    hash_cache: dict = {}
    nuevos_embeds = 0

    for c in utiles:
        real = os.path.realpath(c["ruta"])
        antiguo = previos.get(real)
        mtime, size = c["mtime"], c["size"]
        antiguo_sano = antiguo and not antiguo.get("error")
        if antiguo_sano and antiguo.get("mtime") == mtime and antiguo.get("size") == size:
            actuales[real] = antiguo
            continue
        try:
            hash_fichero = _hash_fichero(c["ruta"])
        except OSError:
            errores.append({"codigo": "ruta", "mensaje": "no se pudo leer el archivo", "ruta": real})
            actuales[real] = {
                "id": _id_de(c["raiz"], c["ruta_logica"]), "raiz": c["raiz"],
                "ruta_logica": c["ruta_logica"], "modalidad": c["modalidad"],
                "ext": c["ext"], "job_id": c.get("job_id"), "modelo": c.get("modelo"),
                "receta": c.get("receta"), "fecha": c.get("fecha"), "duracion_s": c.get("duracion_s"),
                "minuto": c.get("minuto"), "bytes": c.get("bytes"), "sha256": None,
                "mime": c.get("mime"), "prompt": c.get("prompt"), "proyecto": c.get("proyecto"),
                "mtime": mtime, "size": size, "embedding": None, "prompt_embedding": None,
                "error": {"codigo": "ruta", "mensaje": "no se pudo leer el archivo"},
                "actualizado": time.time()}
            continue
        hash_cache[real] = hash_fichero
        if antiguo_sano and antiguo.get("sha256") == hash_fichero:
            # Contenido sin cambios pese al mtime: arrastrar sin re-embeber.
            actuales[real] = antiguo
            continue
        if c["modalidad"] == "3d":
            pendientes_3d.append({**c, "sha256": hash_fichero})
        else:
            pendientes_media.append({**c, "sha256": hash_fichero})

    # Documentos ya extraídos en colecciones: reutilizar en el mismo índice único.
    for d in docs_colecciones:
        clave_doc = os.path.realpath(d["ruta"]) if os.path.isabs(d["ruta"]) and os.path.exists(d["ruta"]) else d["ruta"]
        antiguo = previos.get(clave_doc)
        antiguo_sano = antiguo and not antiguo.get("error") and isinstance(antiguo.get("embedding"), list)
        if antiguo_sano and antiguo.get("sha256") and antiguo.get("sha256") == d.get("sha256"):
            actuales[clave_doc] = antiguo
            continue
        if d.get("vec_reusable") is not None:
            actuales[clave_doc] = {
                "id": _id_de(d["raiz"], d["ruta_logica"]), "raiz": d["raiz"],
                "ruta_logica": d["ruta_logica"], "modalidad": "documento",
                "ext": d["ext"], "job_id": None, "modelo": None,
                "receta": d.get("receta"), "fecha": None, "duracion_s": None,
                "minuto": None, "bytes": d.get("bytes"), "sha256": d.get("sha256"),
                "mime": d.get("mime"), "prompt": d.get("prompt"), "proyecto": d.get("proyecto"),
                "tipo": d.get("tipo"), "coleccion_id": d.get("coleccion_id"),
                "mtime": d.get("mtime"), "size": d.get("size"),
                "embedding": d["vec_reusable"], "prompt_embedding": None, "tramos": None,
                "error": None, "actualizado": time.time()}
            nuevos_embeds += 1
        else:
            pendientes_docs.append((clave_doc, d))

    # Conservar los rechazados anteriores sin re-procesar (mismo tamaño/mtime); el resto entra.
    for r in rechazados:
        real = os.path.realpath(r["ruta"])
        antiguo = previos.get(real)
        mtime = r.get("mtime")
        size = r.get("size")
        if antiguo and antiguo.get("mtime") == mtime and antiguo.get("size") == size and antiguo.get("error"):
            actuales[real] = antiguo
            continue
        errores_rechazo.append(r)

    deadline = time.time() + TIMEOUT_S

    def _pausar_por_ram_en_curso(
        motivo_pausa: str,
        ram_actual: float | None,
        *,
        cambio_variante: bool = False,
        variante_recomendada: str | None = None,
    ) -> dict:
        # Conserva todo lo ya indexado hasta este lote en la misma cuantización (sin mezclar precisiones).
        guardados = dict(actuales)
        if not cambio_espacio:
            for k_prev, v_prev in previos.items():
                if k_prev not in guardados and isinstance(v_prev, dict) and v_prev.get("embedding"):
                    guardados[k_prev] = v_prev
        idx["archivos"] = guardados
        idx["modelo_embed"] = modelo_objetivo
        idx["dimension"] = dim_objetivo
        idx["cuantizacion_embed"] = cuant_objetivo
        idx["ram_libre_gib"] = ram_actual
        idx["aplazado_ram"] = motivo_pausa
        idx["errores"] = list(errores)
        idx["raíces"] = (
            [os.path.realpath(r) for r in raices]
            if raices is not None
            else [r["ruta"] for r in _raices_configuradas()]
        )
        idx["estado"] = "listo" if guardados else "sin_indice"
        idx["creado"] = idx.get("creado") or time.time()
        idx["actualizado"] = time.time()
        _guardar_indice(idx)
        n_p, idx_p, err_p = _archivos_resumen(idx)
        return {
            "estado": "aplazado",
            "pausado_durante_indexado": True,
            "cambio_variante_ram": cambio_variante,
            "cuantizacion_recomendada": variante_recomendada,
            "error": {"codigo": "memoria", "mensaje": motivo_pausa},
            "aplazado_ram": motivo_pausa,
            "ram_libre_gib": ram_actual,
            "modelo_embed": modelo_objetivo,
            "dimension": dim_objetivo,
            "cuantizacion_embed": cuant_objetivo,
            "hechos": nuevos_embeds,
            "total": total_candidatos,
            "archivos": {"total": n_p, "indexados": idx_p, "con_error": err_p},
            "errores": list(errores),
        }

    def _verificar_ram_durante_bucle() -> dict | None:
        if modelo_objetivo != MODELO_MISTRAL:
            return None
        var_cur, mot_cur, ram_cur = _medir_ram_y_variante()
        if var_cur is None:
            return _pausar_por_ram_en_curso(mot_cur, ram_cur)
        if var_cur != cuant_objetivo:
            # La memoria libre cruzó el umbral entre BF16 y 4 bits en mitad del indexado:
            # pausamos para no mezclar vectores de precisiones distintas; al reanudar se reindexa de forma coherente.
            modo_nuevo = "modo ligero" if var_cur == "4bit" else "modo de máxima precisión"
            detalle_ram = f" ({cantidades.memoria(ram_cur)} libres)" if ram_cur is not None else ""
            motivo_cambio = (
                f"La memoria libre cambió durante el indexado{detalle_ram}; "
                f"se pausó para pasar al {modo_nuevo} sin mezclar resultados."
            )
            return _pausar_por_ram_en_curso(
                motivo_cambio,
                ram_cur,
                cambio_variante=True,
                variante_recomendada=var_cur,
            )
        return None

    if pendientes_media:
        por_modalidad: dict[str, list] = {}
        for c in pendientes_media:
            por_modalidad.setdefault(c["modalidad"], []).append(c)

        archivos_servicio = 0
        for mod, grupo in por_modalidad.items():
            lote_max = max(1, LOTE_POR_MODALIDAD.get(mod, LOTE))
            for ini_lote in range(0, len(grupo), lote_max):
                pausa_ram = _verificar_ram_durante_bucle()
                if pausa_ram is not None:
                    return pausa_ram
                subgrupo = grupo[ini_lote:ini_lote + lote_max]
                tramos_plan = []
                if mod == "audio" and modelo_objetivo == MODELO_MISTRAL:
                    # Mistral Multimodal Embed codifica texto, imagen y vídeo (no audio crudo):
                    # indexamos los audios mediante su prompt/metadatos en el mismo espacio de 1024 d.
                    textos_audio = []
                    for c in subgrupo:
                        mod_info = c.get("modelo") if isinstance(c.get("modelo"), dict) else {}
                        partes = [
                            c.get("prompt") or "",
                            mod_info.get("nombre") or "",
                            c.get("proyecto") or "",
                            os.path.basename(c.get("ruta_logica") or c["ruta"]),
                        ]
                        desc = " · ".join(p.strip() for p in partes if isinstance(p, str) and p.strip())
                        if not desc:
                            desc = f"audio {os.path.basename(c['ruta'])}"
                        tramos_plan.append((c, [(desc, None, None)]))
                        textos_audio.append(desc)
                    vectores_planos = _embeddings_textos(
                        url, textos_audio, deadline, task="document", modelo_embed=modelo_objetivo
                    )
                else:
                    for c in subgrupo:
                        tramos_c = _tramos_media(c)
                        tramos_plan.append((c, tramos_c))
                    entradas_planas = [inp for _, tc in tramos_plan for (inp, _, _) in tc]
                    vectores_planos = _embeddings_media(
                        url, entradas_planas, deadline, lote_max=lote_max, modelo_embed=modelo_objetivo
                    )
                pos = 0
                for c, tramos_c in tramos_plan:
                    vecs_c = vectores_planos[pos:pos + len(tramos_c)]
                    pos += len(tramos_c)
                    real = os.path.realpath(c["ruta"])
                    tramos_ok = [
                        {"inicio_s": ini, "fin_s": fin, "minuto": int(ini // 60) if ini is not None else None,
                         "embedding": v}
                        for (_, ini, fin), v in zip(tramos_c, vecs_c) if v is not None
                    ]
                    if not tramos_ok:
                        antiguo = previos.get(real)
                        if antiguo and antiguo.get("embedding"):
                            # El servicio falló: conservar el registro y embedding previos sin corromper mtime/size.
                            actuales[real] = dict(antiguo)
                            continue
                        actuales[real] = {
                            "id": _id_de(c["raiz"], c["ruta_logica"]), "raiz": c["raiz"],
                            "ruta_logica": c["ruta_logica"], "modalidad": c["modalidad"],
                            "ext": c["ext"], "job_id": c.get("job_id"), "modelo": c.get("modelo"),
                            "receta": c.get("receta"), "fecha": c.get("fecha"), "duracion_s": c.get("duracion_s"),
                            "minuto": c.get("minuto"), "bytes": c.get("bytes"), "sha256": c["sha256"],
                            "mime": c.get("mime"), "prompt": c.get("prompt"), "proyecto": c.get("proyecto"),
                            "mtime": c["mtime"], "size": c["size"], "embedding": None, "prompt_embedding": None,
                            "tramos": None,
                            "error": {"codigo": "servicio", "mensaje": "la búsqueda por significado no respondió"},
                            "actualizado": time.time()}
                        errores.append({"codigo": "servicio", "mensaje": "la búsqueda por significado no respondió", "ruta": real})
                        archivos_servicio += 1
                        continue
                    if len(tramos_ok) == 1:
                        vec_principal = tramos_ok[0]["embedding"]
                        tramos_guardar = None
                        if c.get("modalidad") == "video":
                            # Vídeo = un solo embedding uniforme: no hay segmento ganador verificable
                            minuto_guardar = None
                        else:
                            minuto_guardar = tramos_ok[0]["minuto"] if tramos_ok[0]["minuto"] is not None else c.get("minuto")
                    else:
                        dims_v = len(tramos_ok[0]["embedding"])
                        suma = [0.0] * dims_v
                        for tr in tramos_ok:
                            for i_d, val in enumerate(tr["embedding"]):
                                suma[i_d] += float(val)
                        vec_principal = _normal(suma)
                        tramos_guardar = tramos_ok
                        minuto_guardar = tramos_ok[0]["minuto"]
                    actuales[real] = {
                        "id": _id_de(c["raiz"], c["ruta_logica"]), "raiz": c["raiz"],
                        "ruta_logica": c["ruta_logica"], "modalidad": c["modalidad"],
                        "ext": c["ext"], "job_id": c.get("job_id"), "modelo": c.get("modelo"),
                        "receta": c.get("receta"), "fecha": c.get("fecha"), "duracion_s": c.get("duracion_s"),
                        "minuto": minuto_guardar, "bytes": c.get("bytes"), "sha256": c["sha256"],
                        "mime": c.get("mime"), "prompt": c.get("prompt"), "proyecto": c.get("proyecto"),
                        "mtime": c["mtime"], "size": c["size"], "embedding": vec_principal,
                        "prompt_embedding": None,
                        "tramos": tramos_guardar,
                        "error": None, "actualizado": time.time()}
                    nuevos_embeds += 1
                _notificar_progreso(progreso, len(actuales), total_candidatos)

        # Embeber prompts de las nuevas/cambiadas entradas de Galería en el mismo espacio vectorial.
        con_prompt = [
            real for real, reg in actuales.items()
            if not reg.get("error")
            and reg.get("modalidad") in ("imagen", "video")
            and reg.get("prompt")
            and not reg.get("prompt_embedding")
        ]
        if con_prompt:
            for ini_p in range(0, len(con_prompt), max(1, LOTE)):
                pausa_ram = _verificar_ram_durante_bucle()
                if pausa_ram is not None:
                    return pausa_ram
                sub_p = con_prompt[ini_p:ini_p + max(1, LOTE)]
                vecs_prompt = _embeddings_textos(
                    url, [actuales[r]["prompt"] for r in sub_p], deadline,
                    task="document", modelo_embed=modelo_objetivo,
                )
                for real_p, vp in zip(sub_p, vecs_prompt):
                    if vp is not None:
                        actuales[real_p]["prompt_embedding"] = vp

    if pendientes_docs:
        for ini_d in range(0, len(pendientes_docs), max(1, LOTE)):
            pausa_ram = _verificar_ram_durante_bucle()
            if pausa_ram is not None:
                return pausa_ram
            sub_docs = pendientes_docs[ini_d:ini_d + max(1, LOTE)]
            textos_docs = [d.get("texto_embed") or d.get("prompt") or "" for _, d in sub_docs]
            vecs_docs = _embeddings_textos(
                url, textos_docs, deadline, task="document", modelo_embed=modelo_objetivo
            )
            for (clave_doc, d), vec in zip(sub_docs, vecs_docs):
                if vec is None:
                    continue
                actuales[clave_doc] = {
                    "id": _id_de(d["raiz"], d["ruta_logica"]), "raiz": d["raiz"],
                    "ruta_logica": d["ruta_logica"], "modalidad": "documento",
                    "ext": d["ext"], "job_id": None, "modelo": None,
                    "receta": d.get("receta"), "fecha": None, "duracion_s": None,
                    "minuto": None, "bytes": d.get("bytes"), "sha256": d.get("sha256"),
                    "mime": d.get("mime"), "prompt": d.get("prompt"), "proyecto": d.get("proyecto"),
                    "tipo": d.get("tipo"), "coleccion_id": d.get("coleccion_id"),
                    "mtime": d.get("mtime"), "size": d.get("size"),
                    "embedding": vec, "prompt_embedding": None, "tramos": None,
                    "error": None, "actualizado": time.time()}
                nuevos_embeds += 1
            _notificar_progreso(progreso, len(actuales), total_candidatos)

    for c in pendientes_3d:
        real = os.path.realpath(c["ruta"])
        actuales[real] = {
            "id": _id_de(c["raiz"], c["ruta_logica"]), "raiz": c["raiz"],
            "ruta_logica": c["ruta_logica"], "modalidad": "3d",
            "ext": c["ext"], "job_id": c.get("job_id"), "modelo": c.get("modelo"),
            "receta": c.get("receta"), "fecha": c.get("fecha"), "duracion_s": c.get("duracion_s"),
            "minuto": c.get("minuto"), "bytes": c.get("bytes"), "sha256": c["sha256"],
            "mime": c.get("mime"), "prompt": c.get("prompt"), "proyecto": c.get("proyecto"),
            "mtime": c["mtime"], "size": c["size"], "embedding": None, "prompt_embedding": None,
            "error": None, "actualizado": time.time()}

    for r in errores_rechazo:
        real = os.path.realpath(r["ruta"])
        if real in actuales:
            continue
        actuales[real] = {
            "id": _id_de(r.get("raiz") or "", r.get("ruta_logica") or ""),
            "raiz": r.get("raiz"), "ruta_logica": r.get("ruta_logica"),
            "modalidad": _modalidad_de(real), "ext": os.path.splitext(real)[1].lower(),
            "job_id": r.get("job_id"), "modelo": r.get("modelo"), "receta": r.get("receta"),
            "fecha": r.get("fecha"), "duracion_s": r.get("duracion_s"), "minuto": r.get("minuto"),
            "bytes": r.get("bytes"), "sha256": None, "mime": r.get("mime"),
            "prompt": r.get("prompt"), "proyecto": r.get("proyecto"),
            "mtime": r.get("mtime"), "size": r.get("size"), "embedding": None, "prompt_embedding": None,
            "error": {"codigo": r["codigo"], "mensaje": r["mensaje"]},
            "actualizado": time.time()}
        errores.append({"codigo": r["codigo"], "mensaje": r["mensaje"], "ruta": real})

    # Servicio caído y nada nuevo indexado: conservar el índice anterior, pero no con registros
    # cuyos archivos ya no existen (el índice no puede quedar obsoleto).
    if (pendientes_media or pendientes_docs) and nuevos_embeds == 0:
        actuales_resultado = list(actuales.values())
        if not previos:
            idx["archivos"] = actuales
            idx["estado"] = "fallido"
            idx["errores"] = list(errores)
            idx["raíces"] = [r["ruta"] for r in _raices_configuradas()]
            idx["creado"] = idx.get("creado") or time.time()
            idx["actualizado"] = time.time()
            _guardar_indice(idx)
        else:
            # El índice previo es válido y se conserva, descartando registros de archivos borrados.
            arch_previo = idx.get("archivos") or {}
            idx["archivos"] = {
                real: v for real, v in arch_previo.items()
                if (v or {}).get("modalidad") == "documento" or os.path.isfile(real)
            }
            idx["estado"] = "listo"
            _guardar_indice(idx)
        indexados = sum(1 for a in actuales_resultado if not a.get("error"))
        con_error = sum(1 for a in actuales_resultado if a.get("error"))
        return {"estado": "fallido",
                "error": {"codigo": "servicio", "mensaje": "la búsqueda por significado no respondió; inténtalo de nuevo más tarde"},
                "hechos": len(actuales_resultado), "total": total_candidatos,
                "archivos": {"total": len(actuales_resultado), "indexados": indexados, "con_error": con_error},
                "errores": list(errores)}

    # Descartar los registros cuyos archivos ya no existen (respetando documentos por URL).
    for real in list(actuales):
        reg = actuales[real]
        if reg.get("modalidad") == "documento":
            if os.path.isabs(real) and not os.path.isfile(real):
                del actuales[real]
        elif not os.path.isfile(real):
            del actuales[real]

    total = total_candidatos
    hechos = len(actuales)
    _notificar_progreso(progreso, hechos, total)
    indexados = sum(1 for a in actuales.values() if not a.get("error"))
    con_error = sum(1 for a in actuales.values() if a.get("error"))

    # Nada cambió: conservar el índice anterior intacto (solo las claves y los trabajos; el contenido
    # arrastrado es el mismo objeto).
    if (not cambio_espacio and set(previos) == set(actuales)
            and not pendientes_media and not pendientes_3d and not pendientes_docs
            and not errores_rechazo and not errores):
        idx["estado"] = "listo"
        idx["ram_libre_gib"] = ram_libre
        idx["aplazado_ram"] = None
        idx["actualizado"] = idx.get("actualizado") or time.time()
        idx["comprobado"] = time.time()
        _guardar_indice(idx)
        return {"estado": "completado", "error": None,
                "modelo_embed": modelo_objetivo, "dimension": dim_objetivo,
                "cuantizacion_embed": cuant_objetivo, "ram_libre_gib": ram_libre,
                "hechos": hechos, "total": total,
                "archivos": {"total": len(idx.get("archivos") or {}),
                             "indexados": sum(1 for a in (idx.get("archivos") or {}).values()
                                               if not (a or {}).get("error")),
                             "con_error": sum(1 for a in (idx.get("archivos") or {}).values()
                                               if (a or {}).get("error"))},
                "errores": list(errores)}

    idx["archivos"] = actuales
    idx["estado"] = "listo"
    idx["modelo_embed"] = modelo_objetivo
    idx["dimension"] = dim_objetivo
    idx["cuantizacion_embed"] = cuant_objetivo
    idx["ram_libre_gib"] = ram_libre
    idx["aplazado_ram"] = None
    idx["errores"] = list(errores)
    idx["raíces"] = [os.path.realpath(r) for r in raices] if raices is not None else [r["ruta"] for r in _raices_configuradas()]
    idx["actualizado"] = idx["comprobado"] = time.time()
    idx["creado"] = idx.get("creado") or idx["actualizado"]
    _guardar_indice(idx)

    return {"estado": "completado", "error": None,
            "modelo_embed": modelo_objetivo, "dimension": dim_objetivo,
            "cuantizacion_embed": cuant_objetivo, "ram_libre_gib": ram_libre,
            "hechos": hechos, "total": total,
            "archivos": {"total": len(actuales), "indexados": indexados, "con_error": con_error},
            "errores": list(errores)}


# ─────────────────────────── API pública ───────────────────────────

def indexar(entrada, *, ejecutar=None, lanzar=None) -> dict:
    """Valida y lanza el trabajo de indexado (o lo inyecta en pruebas)."""
    if entrada is None:
        entrada = {}
    if not isinstance(entrada, dict):
        return _error("entrada", "la entrada debe ser un objeto JSON")
    modelo_embed, err_modelo = _validar_modelo_embed(entrada.get("modelo_embed"))
    if err_modelo:
        return _error(err_modelo["codigo"], err_modelo["mensaje"], "modelo_embed")
    raicalos_raw = entrada.get("raíces")
    if raicalos_raw is not None and not isinstance(raicalos_raw, list):
        return _error("entrada", "raíces debe ser una lista", "raíces")
    if raicalos_raw is not None and len(raicalos_raw) > MAX_RAICES:
        return _error("entrada", f"raíces admite máximo {MAX_RAICES} entradas", "raíces")
    raices_expl = None
    if raicalos_raw is not None:
        raices_expl = []
        for r in raicalos_raw:
            err = _validar_raiz(r)
            if err:
                return _error(err["codigo"], err["mensaje"], "raíces")
            raices_expl.append(_normalizar(r))
        if len(raices_expl) != len(set(raices_expl)):
            return _error("entrada", "raíces no puede repetir rutas", "raíces")

    with _cerrojo():
        # El índice se marca como indexando (solo para el estado/consultar concurrente).
        # No pisar modelo_embed/dimension antes de reindexar: `_reindexar_artefactos_inner`
        # compara con los vigentes para detectar cambios de espacio vectorial.
        idx = _cargar_indice()
        idx["estado"] = "indexando"
        _guardar_indice(idx)

        meta = {"fase": "aceptado", "paso": "en cola", "progreso": {"hechos": 0, "total": 0},
                "modelo_embed": modelo_embed or idx.get("modelo_embed") or MODELO_DEFECTO,
                "raíces": raices_expl or [r["ruta"] for r in _raices_configuradas()]}
        if raices_expl is not None:
            meta["raíces_explicitas"] = list(raices_expl)
        t = trabajos.registrar(TIPO_TRABAJO, meta)
        job_id = t["id"]

        if ejecutar is not None:
            trabajos.iniciar(job_id, pid=os.getpid())
            try:
                resultado = ejecutar(lambda hechos, total: _progreso_trabajo(job_id, hechos, total))
            except Exception as e:  # noqa: BLE001
                resultado = {"estado": "fallido", "error": {"codigo": "ejecucion",
                                                            "mensaje": f"el trabajo falló ({type(e).__name__})"},
                             "hechos": 0, "total": 0,
                             "archivos": {"total": 0, "indexados": 0, "con_error": 0},
                             "errores": []}
            meta_cierre = dict(trabajos.leer(job_id).get("meta") or {})
            _cerrar_trabajo(job_id, meta_cierre, resultado)
            idx_final = _cargar_indice()
            motivo_aplazado = _motivo_aplazado(resultado)
            if resultado.get("estado") != "completado" and motivo_aplazado is None:
                return {"version_contrato": VERSION_CONTRATO, "estado": "error",
                        "error": resultado.get("error") or {"codigo": "trabajador", "mensaje": "el trabajo falló"},
                        "job_id": job_id,
                        "modelo_embed": idx_final.get("modelo_embed"),
                        "dimension": idx_final.get("dimension"),
                        "cuantizacion_embed": idx_final.get("cuantizacion_embed"),
                        "aplazado_ram": resultado.get("aplazado_ram"),
                        "total": resultado.get("archivos", {}).get("total", 0),
                        "errores": list(resultado.get("errores") or [])}
            return {"version_contrato": VERSION_CONTRATO, "estado": "ok", "error": None,
                    "job_id": job_id,
                    "modelo_embed": idx_final.get("modelo_embed"),
                    "dimension": idx_final.get("dimension"),
                    "cuantizacion_embed": idx_final.get("cuantizacion_embed"),
                    "total": resultado.get("archivos", {}).get("total", 0),
                    "indexados": resultado.get("archivos", {}).get("indexados", 0),
                    "con_error": resultado.get("archivos", {}).get("con_error", 0),
                    "errores": list(resultado.get("errores") or []),
                    **({"aplazado": {"motivo": motivo_aplazado}} if motivo_aplazado else {})}

        try:
            proc = (lanzar or _lanzar_trabajador)(job_id)
            trabajos.iniciar(job_id, pid=proc.pid)
        except Exception as e:  # noqa: BLE001
            meta_error = {"fase": "fallido", "paso": "fallo",
                          "error": {"codigo": "trabajador", "mensaje": f"no se pudo lanzar el trabajo ({type(e).__name__})"}}
            try:
                trabajos.actualizar(job_id, estado="fallido", meta=meta_error, mensaje=meta_error["error"]["mensaje"])
            except ValueError:
                pass
            return {"version_contrato": VERSION_CONTRATO, "estado": "error",
                    "error": {"codigo": "trabajador", "mensaje": f"no se pudo lanzar el trabajo ({type(e).__name__})"},
                    "job_id": job_id, "total": 0, "errores": []}
        return {"version_contrato": VERSION_CONTRATO, "estado": "ok", "error": None,
                "job_id": job_id,
                "modelo_embed": meta["modelo_embed"],
                "dimension": _dimension_de(meta["modelo_embed"]),
                "total": 0, "indexados": 0, "con_error": 0, "errores": []}


def _lanzar_trabajador(job_id):
    entorno = {
        **os.environ,
        "PATH": rutas.PATH_COMPLETO,
        "PYTHONPATH": os.pathsep.join(
            p for p in (os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
                        os.environ.get("PYTHONPATH")) if p),
    }
    entorno.pop("GESTOR_TEST_INTERNO", None)
    return subprocess.Popen(
        [*rutas.orden_python("gestor_modelos.artefactos_busqueda", "indexar", job_id)],
        stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
        cwd=rutas.cwd_seguro(), env=entorno, start_new_session=True)


def estado() -> dict:
    with _cerrojo():
        _reconciliar_trabajo()
        idx = _cargar_indice()
        trabajo = _job_de()
        meta = dict((trabajo or {}).get("meta") or {})
        vivo = (trabajo is not None and trabajo.get("estado") in ("preparado", "en_curso", "cancelando")
                and trabajos.vivo(trabajo))
        n, indexados, con_error = _archivos_resumen(idx)
        ram_libre = _mistral_emb.memoria_disponible_gib()
        return {"version_contrato": VERSION_CONTRATO, "estado": "ok", "error": None,
                "estado_indice": idx.get("estado"),
                "modelo_embed": idx.get("modelo_embed") or MODELO_DEFECTO,
                "dimension": idx.get("dimension") or _dimension_de(idx.get("modelo_embed") or MODELO_DEFECTO),
                "cuantizacion_embed": idx.get("cuantizacion_embed") or "bf16",
                "ram_libre_gib": ram_libre if ram_libre is not None else idx.get("ram_libre_gib"),
                "aplazado_ram": idx.get("aplazado_ram"),
                "modelos_disponibles": _modelos_disponibles_resumen(disponible_gib=ram_libre),
                "trabajando": bool(vivo),
                "trabajo": {"estado": (trabajo or {}).get("estado"),
                            "fase": meta.get("fase"),
                            "progreso": dict(meta.get("progreso") or {})},
                "archivos": {"total": n, "indexados": indexados, "con_error": con_error},
                "errores": list(idx.get("errores") or []),
                "problemas": problemas(idx),
                "actualizado": idx.get("actualizado"),
                # Cuándo se miró por última vez que no hubiera nada nuevo; `actualizado` es de cuando cambió.
                "comprobado": idx.get("comprobado")}


# Por qué un archivo no se puede buscar por lo que muestra, y si volver a probar puede arreglarlo.
_PROBLEMAS = {"servicio": ("servicio", True), "ruta": ("ruta", True), "tamaño": ("tamano", False),
              "peso": ("a_proposito", False), "secreto": ("a_proposito", False)}


def problemas(idx: dict) -> list[dict]:
    """Los archivos que se quedaron fuera, contados por causa y con una frase para cada una."""
    cuantos: dict[tuple[str, bool], int] = {}
    for a in (idx.get("archivos") or {}).values():
        if error := (a or {}).get("error"):
            causa = _PROBLEMAS.get(str(error.get("codigo")), ("otro", True))
            cuantos[causa] = cuantos.get(causa, 0) + 1
    return [{"causa": causa, "archivos": n, "reintentable": reintentable,
             "texto": idioma.texto(f"busqueda_{causa}_{'1' if n == 1 else 'n'}", n=n)}
            for (causa, reintentable), n in sorted(cuantos.items())]


def _falta_una_carpeta() -> bool:
    """Si alguna carpeta de la búsqueda no está ahora mismo: su disco puede volver, y ponerla al día sin él la olvidaría."""
    datos = util.leer_json(_ruta_raices(), None)
    extra = datos.get("raíces") if isinstance(datos, dict) else None
    elegidas = [r.get("ruta") for r in extra if isinstance(r, dict)] if isinstance(extra, list) else []
    return any(isinstance(r, str) and not os.path.isdir(r) for r in (rutas.GENERACIONES, *elegidas))


def conviene_indexar() -> bool:
    """Si hay algo nuevo, cambiado o borrado que la búsqueda no sabe, o algo que falló y puede salir bien ahora."""
    if _falta_una_carpeta():
        return False
    idx = _cargar_indice()
    archivos = idx.get("archivos") or {}
    utiles, _ = _descubrir_todo([])
    vistos = {os.path.realpath(c["ruta"]): (c["mtime"], c["size"]) for c in utiles}
    if any(r not in archivos or (archivos[r].get("mtime"), archivos[r].get("size")) != firma for r, firma in vistos.items()):
        return True
    if any(a.get("modalidad") != "documento" and not os.path.isfile(r) for r, a in archivos.items()):
        return True
    return any(p["reintentable"] for p in problemas(idx)) and not relojes.reciente(idx.get("comprobado"), REINTENTO_S)


def quizas_indexar(ocioso: bool, *, lanzar=None) -> bool:
    """Pone al día la búsqueda sin que nadie lo pida: con el Mac en reposo, si hay algo que cambiar y el servicio atiende. No
    enciende nada: si el servicio está parado, espera a que alguien lo use."""
    if not ocioso:
        return False
    with _cerrojo():
        _reconciliar_trabajo()
        trabajo = _job_de()
        if trabajo is not None and trabajo.get("estado") in ("preparado", "en_curso", "cancelando") and trabajos.vivo(trabajo):
            return False
        modelo = _cargar_indice().get("modelo_embed")
    puerto = urllib.parse.urlsplit(_url_servicio(modelo)).port
    if not puerto or not procesos.escucha(puerto) or not conviene_indexar():
        return False
    return indexar({}, lanzar=lanzar)["estado"] == "ok"


def _coerce_consulta(datos):
    if not isinstance(datos, dict):
        return None, {"codigo": "entrada", "mensaje": "la entrada debe ser un objeto JSON"}
    c = datos.get("consulta")
    if not isinstance(c, dict) or len(c) != 1:
        return None, {"codigo": "entrada", "mensaje": "consulta: exactamente una de texto, archivo o fotograma"}
    tipo, valor = next(iter(c.items()))
    if tipo not in ("texto", "archivo", "fotograma"):
        return None, {"codigo": "entrada", "mensaje": "consulta: exactamente una de texto, archivo o fotograma"}
    segundo_fotograma = None
    if tipo == "fotograma":
        if not isinstance(valor, dict):
            return None, {"codigo": "entrada", "mensaje": "fotograma debe ser un objeto con ruta y segundo"}
        ruta_f = valor.get("ruta")
        if not isinstance(ruta_f, str) or not ruta_f.strip():
            return None, {"codigo": "entrada", "mensaje": "fotograma.ruta debe ser un texto no vacío"}
        if len(ruta_f.strip()) > MAX_CONSULTA * 4:
            return None, {"codigo": "entrada", "mensaje": "archivo demasiado largo"}
        seg = valor.get("segundo", 0.0)
        if isinstance(seg, bool) or not isinstance(seg, (int, float)) or not math.isfinite(seg) or not 0.0 <= float(seg) <= MAX_SEGUNDO_FOTOGRAMA:
            return None, {"codigo": "entrada", "mensaje": "fotograma.segundo debe ser un número válido (≥ 0)"}
        valor = ruta_f.strip()
        segundo_fotograma = float(seg)
    else:
        if not isinstance(valor, str) or not valor.strip():
            return None, {"codigo": "entrada", "mensaje": f"{tipo} debe ser un texto no vacío"}
        valor = valor.strip()
        if tipo == "texto":
            if len(valor) > MAX_CONSULTA:
                return None, {"codigo": "entrada", "mensaje": f"texto de hasta {MAX_CONSULTA} caracteres"}
            if any(ord(ch) < 32 and ch not in "\n\t" for ch in valor):
                return None, {"codigo": "entrada", "mensaje": "texto con caracteres no válidos"}
        elif tipo == "archivo":
            if len(valor) > MAX_CONSULTA * 4:
                return None, {"codigo": "entrada", "mensaje": "archivo demasiado largo"}
    limite = datos.get("limite", 20)
    if isinstance(limite, bool) or not isinstance(limite, int) or not 1 <= limite <= MAX_LIMITE:
        return None, {"codigo": "entrada", "mensaje": "limite debe ser un entero entre 1 y 50"}
    umbral = datos.get("umbral", 0.0)
    if isinstance(umbral, bool) or not isinstance(umbral, (int, float)) or not -1.0 <= umbral <= 1.0:
        return None, {"codigo": "entrada", "mensaje": "umbral debe ser un número entre -1 y 1"}
    modalidad = datos.get("modalidad")
    modo_lista = None
    if modalidad is not None:
        modalidades = ("imagen", "audio", "video", "3d", "prompt", "documento")
        if isinstance(modalidad, str):
            modo_lista = [modalidad.strip().lower()]
        elif isinstance(modalidad, list) and all(isinstance(m, str) for m in modalidad):
            modo_lista = [m.strip().lower() for m in modalidad]
        if not modo_lista or any(m not in modalidades for m in modo_lista):
            return None, {"codigo": "entrada", "mensaje": "modalidad inválida (imagen, audio, video, 3d, prompt, documento)"}
        modo_lista = list(set(modo_lista))
    desde = datos.get("desde")
    hasta = datos.get("hasta")
    if desde is not None and (not isinstance(desde, str) or not _RE_FECHA.match(desde.strip())):
        return None, {"codigo": "entrada", "mensaje": "desde debe ser YYYY-MM-DD"}
    if hasta is not None and (not isinstance(hasta, str) or not _RE_FECHA.match(hasta.strip())):
        return None, {"codigo": "entrada", "mensaje": "hasta debe ser YYYY-MM-DD"}
    if desde and hasta and desde > hasta:
        return None, {"codigo": "entrada", "mensaje": "desde no puede ser posterior a hasta"}
    modelo = datos.get("modelo")
    if modelo is not None:
        if not isinstance(modelo, str) or not modelo.strip():
            return None, {"codigo": "entrada", "mensaje": "modelo debe ser un texto"}
        modelo = modelo.strip()
    proyecto = datos.get("proyecto")
    if proyecto is not None:
        if not isinstance(proyecto, str) or not proyecto.strip():
            return None, {"codigo": "entrada", "mensaje": "proyecto debe ser un texto"}
        proyecto = proyecto.strip()
    modelo_embed, err_m = _validar_modelo_embed(datos.get("modelo_embed"))
    if err_m:
        return None, err_m
    return {"tipo": tipo, "valor": valor, "segundo": segundo_fotograma,
            "limite": limite, "umbral": float(umbral),
            "modalidad": modo_lista, "desde": desde.strip() if desde else None,
            "hasta": hasta.strip() if hasta else None, "modelo": modelo,
            "proyecto": proyecto, "modelo_embed": modelo_embed}, None


def _modelo_claves(m):
    claves = []
    if not isinstance(m, dict):
        return claves
    for k in ("id", "familia", "base", "nombre", "sha256"):
        v = m.get(k)
        if isinstance(v, str) and v.strip():
            claves.append(v.strip().lower())
    return claves


def _clave_orden_resultado(r):
    fecha = r.get("fecha") or ""
    clave_fecha = tuple(-ord(ch) for ch in fecha) if fecha else (1,)
    return (-r["score"], clave_fecha, r["id"] or "")


def _buscar_en_indice(idx, consulta_entrada, vector_consulta=None):
    """Evalúa los resultados contra la consulta sobre el índice único (imágenes, clips, prompts y documentos)."""
    resultados = []
    filtro_mod = consulta_entrada["modalidad"]
    solo_prompts = filtro_mod == ["prompt"]
    for ruta, a in (idx.get("archivos") or {}).items():
        if a.get("error"):
            continue
        mod = a.get("modalidad")
        if filtro_mod:
            if solo_prompts:
                if not a.get("prompt"):
                    continue
            elif mod not in filtro_mod and not ("prompt" in filtro_mod and a.get("prompt")):
                continue
        fecha_a = a.get("fecha")
        if consulta_entrada["desde"] and (not fecha_a or fecha_a < consulta_entrada["desde"]):
            continue
        if consulta_entrada["hasta"] and (not fecha_a or fecha_a > consulta_entrada["hasta"]):
            continue
        if consulta_entrada["modelo"] and not _modelo_coincide(consulta_entrada["modelo"], a):
            continue
        if consulta_entrada["proyecto"] and (a.get("proyecto") or "").lower() != consulta_entrada["proyecto"].lower():
            continue
        minuto_res = a.get("minuto")
        pemb = a.get("prompt_embedding")
        if solo_prompts:
            if vector_consulta is not None and isinstance(pemb, list) and pemb:
                score = _cosine(vector_consulta, pemb)
                modo = "semantico"
            else:
                ficha = [a.get("prompt") or "", a.get("ruta_logica") or ""]
                ficha = [x for x in ficha if x]
                score = _score_literal(consulta_entrada["clave"], ficha) if consulta_entrada.get("clave") else 0.0
                modo = "literal"
        elif mod == "3d":
            modelo = a.get("modelo")
            ficha = [a.get("prompt") or "", (modelo.get("id") or "") if isinstance(modelo, dict) else "",
                     (a.get("receta") or {}).get("modo") or ""]
            ficha = [x for x in ficha if x]
            score = _score_literal(consulta_entrada["clave"], ficha) if consulta_entrada.get("clave") else 0.0
            modo = "metadato"
        else:
            tramos = a.get("tramos")
            emb = a.get("embedding")
            if vector_consulta is not None and isinstance(tramos, list) and tramos:
                mejor_score = None
                mejor_min = minuto_res
                for tr in tramos:
                    tvec = tr.get("embedding") if isinstance(tr, dict) else None
                    if not (isinstance(tvec, list) and tvec):
                        continue
                    s = _cosine(vector_consulta, tvec)
                    if mejor_score is None or s > mejor_score:
                        mejor_score = s
                        if tr.get("minuto") is not None:
                            mejor_min = tr["minuto"]
                if mejor_score is not None:
                    score = mejor_score
                    minuto_res = mejor_min
                    modo = "semantico"
                elif isinstance(emb, list) and emb:
                    score = _cosine(vector_consulta, emb)
                    modo = "semantico"
                else:
                    ficha = [a.get("prompt") or "", a.get("ruta_logica") or ""]
                    ficha = [x for x in ficha if x]
                    score = _score_literal(consulta_entrada["clave"], ficha) if consulta_entrada.get("clave") else 0.0
                    modo = "literal"
            elif vector_consulta is not None and isinstance(emb, list) and emb:
                score = _cosine(vector_consulta, emb)
                modo = "semantico"
                if mod != "audio" and isinstance(pemb, list) and pemb:
                    score_p = _cosine(vector_consulta, pemb)
                    if score_p > score:
                        score = score_p
            elif vector_consulta is not None and isinstance(pemb, list) and pemb:
                score = _cosine(vector_consulta, pemb)
                modo = "semantico"
            else:
                # sin vector de consulta o embedding faltante: fallback literal
                ficha = [a.get("prompt") or "", a.get("ruta_logica") or ""]
                ficha = [x for x in ficha if x]
                score = _score_literal(consulta_entrada["clave"], ficha) if consulta_entrada.get("clave") else 0.0
                modo = "literal"
        if score < consulta_entrada["umbral"]:
            continue
        resultados.append({
            "id": a.get("id"), "ruta": ruta, "ruta_logica": a.get("ruta_logica"),
            "modalidad": "prompt" if solo_prompts else a.get("modalidad"), "job_id": a.get("job_id"),
            "fecha": a.get("fecha"), "duracion_s": a.get("duracion_s"), "minuto": minuto_res,
            "modelo": a.get("modelo"), "receta": a.get("receta"), "mime": a.get("mime"),
            "bytes": a.get("bytes"), "prompt": a.get("prompt"), "proyecto": a.get("proyecto"),
            "score": round(float(score), 4), "modo": modo, "tipo": a.get("tipo"),
        })
    resultados.sort(key=_clave_orden_resultado)
    return resultados[:consulta_entrada["limite"]]


def _modelo_coincide(modelo, a):
    modelo = modelo.lower()
    claves = _modelo_claves(a.get("modelo"))
    modo = modelo.lower()
    for c in claves:
        if c == modo or modo in c or c in modo:
            return True
    return False


def consulta_archivo_entrada(idx, valor):
    """Valida la consulta de archivo antes de realpath(): entrada `/embed` o (None, error)."""
    if not isinstance(valor, str) or not valor.strip() or not os.path.isabs(valor.strip()):
        return None, {"codigo": "entrada", "mensaje": "el archivo de consulta debe ser una ruta absoluta"}
    limpia = _ruta_limpia(valor)
    try:
        lst = os.lstat(limpia)
    except OSError:
        return None, {"codigo": "ruta", "mensaje": "el archivo de consulta no existe"}
    if stat.S_ISLNK(lst.st_mode) or _tiene_enlace_en_ruta(limpia):
        return None, {"codigo": "enlace", "mensaje": "el archivo de consulta es un enlace simbólico"}
    if not stat.S_ISREG(lst.st_mode):
        return None, {"codigo": "ruta", "mensaje": "el archivo de consulta no es un archivo regular"}
    real = _normalizar(limpia)
    for r in _raices_configuradas():
        if _dentro(real, r["ruta"]):
            break
    else:
        return None, {"codigo": "raiz", "mensaje": "el archivo de consulta no está dentro de una raíz configurada"}
    modalidad = _modalidad_de(real)
    if modalidad is None:
        return None, {"codigo": "entrada", "mensaje": "el archivo de consulta no es una media soportada"}
    if modalidad == "3d":
        return None, {"codigo": "entrada", "mensaje": "3D no admite consulta por archivo"}
    return {"entrada": _entrada_media({"modalidad": modalidad, "ruta": real}),
            "modalidad": modalidad, "ruta": real}, None


def consulta_fotograma_entrada(idx, ruta_video, segundo):
    """Valida la consulta por fotograma de un vídeo en raíces autorizadas."""
    entrada, err = consulta_archivo_entrada(idx, ruta_video)
    if err:
        return None, err
    if entrada["modalidad"] != "video":
        return None, {"codigo": "entrada", "mensaje": "la consulta por fotograma exige un archivo de vídeo"}
    return {"ruta": entrada["ruta"], "segundo": float(segundo),
            "entrada": {"frame": {"video": entrada["ruta"], "timestamp_s": float(segundo)}}}, None


def consultar(datos, *, servicio=None) -> dict:
    try:
        consulta, err = _coerce_consulta(datos)
    except Exception:
        return _error("entrada", "entrada inválida")
    if err:
        return _error(err["codigo"], err["mensaje"])

    with _cerrojo():
        _reconciliar_trabajo()
        idx = _cargar_indice()
        modelo_activo = consulta.get("modelo_embed") or idx.get("modelo_embed") or MODELO_DEFECTO
        if modelo_activo not in MODELOS_EMBED:
            modelo_activo = MODELO_DEFECTO
        dim_activa = _dimension_de(modelo_activo)
        v_frames = int(MODELOS_EMBED[modelo_activo]["video_max_frames"])
        try:
            url = (servicio or embeddings_servicio.en_marcha(modelo_activo, _url_servicio)).rstrip("/")
        except embeddings_servicio.NoDisponible as e:
            return _error("servicio", str(e))
        if not _busq._loopback(url):
            return _error("servicio", "la búsqueda por significado solo puede usar un servicio en este Mac")

        # Vector de la consulta (texto, archivo o fotograma).
        vector_consulta = None
        if consulta["tipo"] == "texto":
            consulta_entrada = {
                "tipo": "texto", "clave": consulta["valor"],
                "umbral": consulta["umbral"], "limite": consulta["limite"],
                "modalidad": consulta["modalidad"], "desde": consulta["desde"],
                "hasta": consulta["hasta"], "modelo": consulta["modelo"],
                "proyecto": consulta["proyecto"],
            }
            solo_3d = consulta["modalidad"] == ["3d"]
            if not solo_3d:
                cuerpo = {"inputs": [consulta["valor"]]}
                if modelo_activo == MODELO_DEFECTO:
                    cuerpo["task"] = "query"
                    cuerpo["dimensions"] = dim_activa
                else:
                    cuerpo["model"] = modelo_activo
                try:
                    datos_resp = _pedir_embed(url, cuerpo, TIMEOUT_S)
                    lote = _validar_vectores(datos_resp, 1)
                except Exception:
                    lote = None
                if not lote or not lote[0]:
                    return _error("servicio", "la búsqueda por significado no respondió")
                vector_consulta = _normal(lote[0])
        elif consulta["tipo"] == "fotograma":
            entrada, err = consulta_fotograma_entrada(idx, consulta["valor"], consulta["segundo"])
            if err:
                return _error(err["codigo"], err["mensaje"])
            consulta_entrada = {
                "tipo": "fotograma", "clave": os.path.basename(entrada["ruta"]),
                "umbral": consulta["umbral"], "limite": consulta["limite"],
                "modalidad": consulta["modalidad"], "desde": consulta["desde"],
                "hasta": consulta["hasta"], "modelo": consulta["modelo"],
                "proyecto": consulta["proyecto"],
            }
            tmp_png = None
            try:
                if modelo_activo == MODELO_MISTRAL:
                    cuerpo = {"inputs": [entrada["entrada"]], "model": modelo_activo}
                else:
                    tmp_png = _extraer_fotograma_temporal(entrada["ruta"], entrada["segundo"])
                    cuerpo = {"inputs": [{"image": tmp_png}], "dimensions": dim_activa}
                datos_resp = _pedir_embed(url, cuerpo, TIMEOUT_S)
                lote = _validar_vectores(datos_resp, 1)
            except ValueError as e:
                return _error("entrada", str(e))
            except Exception:
                lote = None
            finally:
                if tmp_png and os.path.exists(tmp_png):
                    try:
                        os.unlink(tmp_png)
                    except OSError:
                        pass
            if not lote or not lote[0]:
                return _error("servicio", "la búsqueda por significado no respondió")
            vector_consulta = _normal(lote[0])
        else:
            entrada, err = consulta_archivo_entrada(idx, consulta["valor"])
            if err:
                return _error(err["codigo"], err["mensaje"])
            consulta_entrada = {
                "tipo": "archivo", "clave": os.path.basename(entrada["ruta"]),
                "umbral": consulta["umbral"], "limite": consulta["limite"],
                "modalidad": consulta["modalidad"], "desde": consulta["desde"],
                "hasta": consulta["hasta"], "modelo": consulta["modelo"],
                "proyecto": consulta["proyecto"],
            }
            try:
                cuerpo = {"inputs": [entrada["entrada"]]}
                if modelo_activo == MODELO_DEFECTO:
                    cuerpo["dimensions"] = dim_activa
                else:
                    cuerpo["model"] = modelo_activo
                if "video" in entrada["entrada"]:
                    cuerpo["video_max_frames"] = v_frames
                    cuerpo["video_overflow"] = "uniform"
                datos_resp = _pedir_embed(url, cuerpo, TIMEOUT_S)
                lote = _validar_vectores(datos_resp, 1)
            except Exception:
                lote = None
            if not lote or not lote[0]:
                return _error("servicio", "la búsqueda por significado no respondió")
            vector_consulta = _normal(lote[0])

        resultados = _buscar_en_indice(idx, consulta_entrada, vector_consulta)
        # Para consulta por archivo, excluir el propio archivo de consulta del ranking.
        if consulta["tipo"] == "archivo":
            real_consulta = _normalizar(consulta["valor"])
            resultados = [r for r in resultados if os.path.realpath(r.get("ruta") or "") != real_consulta]

        n, indexados, con_error = _archivos_resumen(idx)
        consulta_out = {"tipo": consulta["tipo"], "valor": consulta["valor"]}
        if consulta["tipo"] == "fotograma":
            consulta_out["segundo"] = consulta["segundo"]
        return {"version_contrato": VERSION_CONTRATO, "estado": "ok", "error": None,
                "consulta": consulta_out,
                "modelo_embed": modelo_activo,
                "dimension": dim_activa,
                "cuantizacion_embed": idx.get("cuantizacion_embed") or "bf16",
                "resultados": resultados,
                "total": len(resultados),
                "cubierto": {"total": n, "indexados": indexados, "con_error": con_error},
                "actualizado": idx.get("actualizado"),
                "aviso": None}


def raíces_listar() -> dict:
    with _cerrojo():
        _reconciliar_trabajo()
        raices = _raices_configuradas()
        idx = _cargar_indice()
        return {"version_contrato": VERSION_CONTRATO, "estado": "ok", "error": None,
                "raíces": [{**r, "indexados": sum(1 for a in (idx.get("archivos") or {}).values()
                                                        if (a or {}).get("raiz") == r["ruta"])}
                            for r in raices]}


def raíces_anadir(datos) -> dict:
    if not isinstance(datos, dict):
        return _error("entrada", "la entrada debe ser un objeto JSON")
    err = _validar_raiz(datos.get("ruta"))
    if err:
        return _error(err["codigo"], err["mensaje"], "ruta")
    real = _normalizar(datos["ruta"])
    with _cerrojo():
        existentes = _cargar_raices_config()
        if any(r["ruta"] == real for r in existentes):
            return _error("entrada", "la raíz ya está configurada", "ruta")
        if len(existentes) >= MAX_RAICES:
            return _error("entrada", f"máximo {MAX_RAICES} raíces extra", "ruta")
        nuevos = existentes + [{"ruta": real, "origen": "usuario"}]
        _guardar_raices_config(nuevos)
    return {"version_contrato": VERSION_CONTRATO, "estado": "ok", "error": None,
            "raíces": [{**r} for r in _raices_configuradas()]}


def raíces_quitar(datos) -> dict:
    if not isinstance(datos, dict):
        return _error("entrada", "la entrada debe ser un objeto JSON")
    if not isinstance(datos.get("ruta"), str) or not datos.get("ruta").strip():
        return _error("entrada", "ruta debe ser un texto no vacío", "ruta")
    real = _normalizar(datos["ruta"])
    if real == os.path.realpath(rutas.GENERACIONES):
        return _error("permisos", "la raíz de galería por defecto no se puede quitar", "ruta")
    with _cerrojo():
        existentes = _cargar_raices_config()
        reales = [r["ruta"] for r in existentes]
        if real not in reales:
            return _error("ruta", "la raíz no está configurada", "ruta")
        nuevos = [r for r in existentes if r["ruta"] != real]
        _guardar_raices_config(nuevos)
    return {"version_contrato": VERSION_CONTRATO, "estado": "ok", "error": None,
            "raíces": [{**r} for r in _raices_configuradas()]}


def borrar() -> dict:
    with _cerrojo():
        _reconciliar_trabajo()
        idx = _cargar_indice()
        eliminado = bool((idx.get("archivos") or {}))
        idx["archivos"] = {}
        idx["estado"] = "sin_indice"
        idx["errores"] = []
        idx["actualizado"] = time.time()
        idx["creado"] = None
        _guardar_indice(idx)
        return {"version_contrato": VERSION_CONTRATO, "estado": "ok", "error": None,
                "eliminado": eliminado}


def _main():
    argv = sys.argv[1:]
    if not argv:
        return 0
    comando = argv[0]
    if comando == "indexar":
        if len(argv) != 2:
            return 2
        job_id = argv[1]
        with _cerrojo():
            idx = _cargar_indice()
            idx["estado"] = "indexando"
            _guardar_indice(idx)
            meta_inicial = {}
            try:
                t = trabajos.leer(job_id) if job_id else None
                if isinstance(t, dict):
                    meta_inicial = dict(t.get("meta") or {})
            except ValueError:
                pass
            raices_expl = meta_inicial.get("raíces_explicitas")
            if not isinstance(raices_expl, list):
                raices_expl = None
            modelo_expl = meta_inicial.get("modelo_embed")
            resultado = _reindexar_artefactos(
                progreso=lambda hechos, total: _progreso_trabajo(job_id, hechos, total),
                raices=raices_expl,
                modelo_embed=modelo_expl if isinstance(modelo_expl, str) else None,
            )
            meta = dict(meta_inicial)
            try:
                t_fin = trabajos.leer(job_id) if job_id else None
                if isinstance(t_fin, dict):
                    meta = dict(t_fin.get("meta") or {})
            except ValueError:
                pass
            _cerrar_trabajo(job_id, meta, resultado)
            return 0 if resultado.get("estado") == "completado" or _motivo_aplazado(resultado) else 1
    return 2


if __name__ == "__main__":
    sys.exit(_main())
