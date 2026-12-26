"""Adaptador y ejecutor de Mistral Multimodal Embed (1,24B, Apache 2.0) vía MLX-VLM 0.8.5.

Sirve el modelo multimodal (texto, imagen, clip de vídeo y fotograma en un mismo espacio de 1024
dimensiones) en 127.0.0.1 a través de `mcode-servidor` sin exponer las rutas de clúster ni red del
servidor completo de mlx-vlm:
- pesos fijados por revisión y SHA-256 en la caché configurada (nunca bajo `~/`);
- `HF_HUB_OFFLINE=1` y `trust_remote_code=False`; sin descargas ni peticiones externas en ejecución;
- elige BF16 (≥ 24 GiB disponibles) o 4 bits (16–24 GiB disponibles) respetando el suelo de 16 GiB;
- en pruebas acepta un binario simulado (`--binario`) que habla el mismo contrato HTTP en loopback;
- con SIGTERM apaga el subproceso hijo de inmediato para no dejar modelos en memoria.

Uso (adaptador):
  python3 adaptador_mistral_embed.py --puerto P --binario B --id ID --modelo RUTA_PESOS
      [--variante auto|bf16|4bit] [--raices R1:R2] [--sandbox DIR] [--interno P2]

Uso (ejecutor interno, dentro del venv de mlx-vlm 0.8.5 con `python -I`):
  python -I adaptador_mistral_embed.py --modo-ejecutor --host 127.0.0.1 --puerto P
      --modelo RUTA_PESOS --id ID --variante 4bit [--raices R1:R2]
"""
from __future__ import annotations

import argparse
import base64
import http.client
import json
import math
import os
import re
import signal
import socket
import subprocess
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

# ─────────────────────────── Metadatos fijados ───────────────────────────

MLX_VLM_VERSION = "0.8.5"
MLX_VLM_PR = 2859
MLX_VLM_REPO = "Neywa-Labs/mlx-vlm"
MLX_VLM_LICENCIA = "MIT"
MLX_VLM_MERGE_COMMIT = "c745aa70655fdac34307a6b7471787bd5038a376"
MLX_VLM_WHEEL_SHA256 = "7c5220d0d69191fca2c1d26713307002fd1a5cf24d32e740a404ed2dc56010e8"
MLX_VLM_SDIST_SHA256 = "5754d4d75dbfc608fd2836d211d75db039cd506481f7f1000baf038d7126cb29"

MODELO_ID = "mistral-multimodal-embed-1b"
MODELO_NOMBRE = "Mistral Multimodal Embed"
MODELO_LICENCIA = "apache-2.0"
MODELO_DIMENSION = 1024
MODELO_PARAMETROS_B = 1.24
MODELO_REPO_OFICIAL = "mistralai/Mistral-Multimodal-Embed-1B"
MODELO_REVISION_OFICIAL = "bfdaf7bd6fd65a1c3c5cbb3cecf884ce153751ff"
MODELO_SHA256_OFICIAL = "e1ce98fbbe92b6110f5ce54a6e3dcc80d045f0b85409c63fae2358eb36e00641"
# Licencia confirmada leyendo el LICENSE del repositorio oficial en la
# revisión fijada (Apache License, Version 2.0); sha256 del fichero leído ese día. Condición para
# catalogarlo como candidato medible de embeddings multimodales.
MODELO_LICENCIA_VERIFICADA = {
    "licencia": MODELO_LICENCIA,
    "revision": MODELO_REVISION_OFICIAL,
    "sha256_license": "56c6305bcec42b766e93e39d38cdce24f61588719afee085d86c0fa741c20a61",
    "fuente": "LICENSE del repositorio oficial mistralai/Mistral-Multimodal-Embed-1B",
    "fecha": "2026-12-13",
}

VARIANTES = {
    "bf16": {
        "repo": "nativ-community/Mistral-Multimodal-Embed-1B-bf16",
        "revision": "625384b8f5ea38fa937235ec1c544a48dfec9566",
        "sha256_safetensors": "bcaf394c300bc47bbdc3d6397db749c744c85a4fcbb4d9f12091023e73387553",
        "bytes_safetensors": 2483290282,
        "pesos_gib": 2.31,
        "ram_trabajo_gib": 4.0,
        "licencia": MODELO_LICENCIA,
        "cuantizacion": "bf16",
    },
    "4bit": {
        "repo": "nativ-community/Mistral-Multimodal-Embed-1B-4bit",
        "revision": "c7cbea8bbb872f6482fe8c5822e0f6568107db47",
        "sha256_safetensors": "dc17b18314c48fe15aa1700004e0de68d0a34f04ec802ead78d31568d6a6c1d2",
        "bytes_safetensors": 1360919124,
        "pesos_gib": 1.27,
        "ram_trabajo_gib": 2.2,
        "licencia": MODELO_LICENCIA,
        "cuantizacion": "4bit",
    },
}

HOST_LOCAL = "127.0.0.1"
PUERTO_DEFECTO = 8829
DESPLAZAMIENTO_INTERNO = 20000
RAM_SUELO_GIB = 16.0
RAM_UMBRAL_BF16_GIB = 24.0
VIDEO_FRAMES_DEFECTO = 16
VIDEO_FRAMES_MAX = 32
MAX_CUERPO_BYTES = 16 * 1024 * 1024
MAX_ENTRADAS_LOTE = 64
IDENT_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$")
MODO_EJECUTOR_FLAG = "--modo-ejecutor"


def metadatos_fijados() -> dict:
    """Resumen verificable de versiones, licencia y hashes fijados."""
    return {
        "modelo_id": MODELO_ID,
        "nombre": MODELO_NOMBRE,
        "licencia": MODELO_LICENCIA,
        "dimension": MODELO_DIMENSION,
        "parametros_b": MODELO_PARAMETROS_B,
        "repo_oficial": MODELO_REPO_OFICIAL,
        "revision_oficial": MODELO_REVISION_OFICIAL,
        "sha256_oficial": MODELO_SHA256_OFICIAL,
        "licencia_verificada": dict(MODELO_LICENCIA_VERIFICADA),
        "runtime": {
            "paquete": "mlx-vlm",
            "version": MLX_VLM_VERSION,
            "pr": MLX_VLM_PR,
            "repo": MLX_VLM_REPO,
            "licencia": MLX_VLM_LICENCIA,
            "merge_commit": MLX_VLM_MERGE_COMMIT,
            "wheel_sha256": MLX_VLM_WHEEL_SHA256,
            "sdist_sha256": MLX_VLM_SDIST_SHA256,
        },
        "variantes": {k: dict(v) for k, v in VARIANTES.items()},
    }


# ─────────────────────────── Memoria y selección BF16 / 4 bits ───────────────────────────

def _medida_de_prueba(variable: str) -> str | None:
    """Valor fijado por una prueba para la medida de memoria. Solo vale dentro del aislamiento validado
    (`rutas.PRUEBA`): fuera de él la variable cruda se ignora y manda la medida real del sistema."""
    valor = os.environ.get(variable)
    if not valor:
        return None
    try:
        return valor if _importar_rutas().PRUEBA else None
    except (ImportError, RuntimeError):
        return None


def memoria_disponible_gib() -> float | None:
    """Memoria disponible en GiB según `vm_stat` (libres + inactivas + especulativas + purgables)."""
    if (fijada := _medida_de_prueba("GESTOR_RAM_LIBRE_GIB")) is not None:
        try:
            return float(fijada)
        except ValueError:
            return None
    try:
        salida = subprocess.check_output(["/usr/bin/vm_stat"], text=True, timeout=5)
    except (OSError, subprocess.SubprocessError):
        return None
    m_tam = re.search(r"page size of (\d+) bytes", salida)
    tam_pagina = int(m_tam.group(1)) if m_tam else 16384
    claves = ("Pages free", "Pages inactive", "Pages speculative", "Pages purgeable")
    paginas = 0
    encontradas = 0
    for linea in salida.splitlines():
        for clave in claves:
            if linea.startswith(clave + ":"):
                m = re.search(r":\s+(\d+)", linea)
                if m:
                    paginas += int(m.group(1))
                    encontradas += 1
    if not encontradas:
        return None
    return round((paginas * tam_pagina) / (1024 ** 3), 2)


def presion_memoria_nivel() -> int | None:
    """Nivel de presión de memoria de macOS (`kern.memorystatus_vm_pressure_level`: 1 normal, 2 aviso, 4 crítico).

    En una prueba aislada lo fija `GESTOR_PRESION_MEMORIA` (si existe) o, si no, `BRIDA_PRESION_PRUEBA` (1, 2 o 4).
    """
    if (fijada := _medida_de_prueba("GESTOR_PRESION_MEMORIA")) is not None:
        try:
            return int(fijada)
        except ValueError:
            return None
    if (de_prueba := _medida_de_prueba("BRIDA_PRESION_PRUEBA")) in ("1", "2", "4"):
        return int(de_prueba)
    try:
        salida = subprocess.check_output(
            ["/usr/sbin/sysctl", "-n", "kern.memorystatus_vm_pressure_level"],
            text=True, timeout=3,
        ).strip()
        return int(salida)
    except (OSError, subprocess.SubprocessError, ValueError):
        return None


def snapshot_local(variante: str, *, hf_hub: str | None = None) -> str | None:
    """Devuelve la carpeta del snapshot local configurado, o None si no está descargado."""
    spec = VARIANTES.get(variante)
    if not spec:
        return None
    hubs = []
    if hf_hub is not None:
        hubs.append(hf_hub)
    else:
        try:
            from .almacenamiento_config import raiz_modelos_biblioteca
            raiz = raiz_modelos_biblioteca("modelos")
            if raiz is not None:
                hubs.append(str(raiz / "huggingface" / "hub"))
            from . import bibliotecas
            for indicada in (*bibliotecas.hubs(), os.environ.get("HF_HUB_CACHE")):
                if indicada and indicada not in hubs:
                    hubs.append(indicada)
        except ImportError:
            return None
    repo_dir = "models--" + spec["repo"].replace("/", "--")
    for hub in hubs:
        cand = os.path.join(hub, repo_dir, "snapshots", spec["revision"])
        if os.path.isdir(cand) and os.path.isfile(os.path.join(cand, "model.safetensors")):
            return cand
    return None


def elegir_variante(
    disponible_gib: float | None = None,
    *,
    presion: int | None = None,
    hf_hub: str | None = None,
    exigir_local: bool = False,
    forzar: str | None = None,
    medir_sistema: bool = True,
) -> tuple[str | None, str]:
    """Elige `bf16` o `4bit` respetando el suelo de 16 GiB y la presión de memoria.

    Devuelve `(variante, motivo)`. Si `variante` es `None`, el indexado debe aplazarse.
    Con `medir_sistema=False`, un `None` inyectado no vuelve a consultar `vm_stat`/`sysctl`.
    """
    if presion is None and medir_sistema:
        presion = presion_memoria_nivel()
    if presion is None:
        if forzar not in VARIANTES:
            return None, (
                "No se pudo comprobar la carga de memoria del equipo; "
                "el indexado queda en pausa por seguridad hasta poder medirla."
            )
    elif presion >= 2:
        return None, (
            "El equipo está usando casi toda la memoria disponible; "
            "el indexado queda en pausa hasta que baje la carga."
        )

    if disponible_gib is None:
        disp = memoria_disponible_gib() if medir_sistema else None
    else:
        disp = float(disponible_gib)
    if disp is None:
        if forzar not in VARIANTES:
            return None, (
                "No se pudo medir la memoria libre del equipo; "
                "el indexado queda en pausa por seguridad hasta poder medirla."
            )
    elif disp < RAM_SUELO_GIB:
        return None, (
            f"Hay poca memoria libre en el equipo ({disp:.1f} GB); "
            "el indexado queda en pausa hasta que haya espacio suficiente."
        )

    if forzar in VARIANTES:
        preferida = forzar
        alternativa = "4bit" if forzar == "bf16" else "bf16"
    elif disp < RAM_UMBRAL_BF16_GIB:
        preferida = "4bit"
        alternativa = "bf16"
    else:
        preferida = "bf16"
        alternativa = "4bit"

    nombre_pref = "modo de máxima precisión" if preferida == "bf16" else "modo ligero"
    nombre_alt = "modo de máxima precisión" if alternativa == "bf16" else "modo ligero"

    if not exigir_local:
        etiqueta = f"{disp:.1f} GB libres" if disp is not None else "memoria no medida"
        return preferida, f"{nombre_pref.capitalize()} ({etiqueta})"

    if snapshot_local(preferida, hf_hub=hf_hub):
        etiqueta = f"{disp:.1f} GB libres" if disp is not None else "instalación local"
        return preferida, f"{nombre_pref.capitalize()} ({etiqueta})"
    if snapshot_local(alternativa, hf_hub=hf_hub):
        if alternativa == "bf16" and disp is not None and disp < RAM_UMBRAL_BF16_GIB:
            return None, (
                f"No hay suficiente memoria libre para el modo de máxima precisión ({disp:.1f} GB libres) "
                f"y falta la versión ligera {_nombre_visible('en')}."
            )
        return alternativa, f"{nombre_alt.capitalize()} (respaldo local)"
    return None, "Faltan los archivos del modelo Mistral Multimodal Embed en el disco externo."


# ─────────────────────────── Contención de rutas y entorno ───────────────────────────

def _dentro_de(ruta: str, raiz: str) -> bool:
    try:
        return os.path.commonpath((os.path.realpath(ruta), os.path.realpath(raiz))) == os.path.realpath(raiz)
    except ValueError:
        return False


def _importar_rutas():
    if __package__:
        from . import rutas
        return rutas
    lib = os.path.dirname(os.path.dirname(os.path.realpath(__file__)))
    if lib not in sys.path:
        sys.path.insert(0, lib)
    from gestor_modelos import rutas
    return rutas


def _solo_este_mac() -> type:
    _importar_rutas()   # deja el paquete a mano cuando esto corre con el Python del motor
    from gestor_modelos.acceso_local import SoloEsteMac
    return SoloEsteMac


def _nombre_visible(forma: str) -> str:
    """Nombre visible del almacenamiento; importación diferida: el adaptador también se ejecuta como script suelto."""
    from gestor_modelos.almacenamiento_config import nombre_visible
    return nombre_visible(forma)


def _raices_nvme(rutas_mod, sandbox: str | None = None) -> list[str]:
    from gestor_modelos import bibliotecas
    raices = [*bibliotecas.raices(), rutas_mod.NVME_PRUEBAS]
    if sandbox:
        raices.append(os.path.realpath(os.path.abspath(os.path.expanduser(sandbox))))
    if rutas_mod.PRUEBA:
        raices.append(rutas_mod.PRUEBA)
    return raices


def _validar_sandbox(sandbox: str, rutas_mod) -> str:
    base = os.path.realpath(os.path.abspath(os.path.expanduser(sandbox)))
    permitidas = [rutas_mod.NVME, rutas_mod.NVME_PRUEBAS]
    if rutas_mod.PRUEBA:
        permitidas.append(rutas_mod.PRUEBA)
    if not any(_dentro_de(base, raiz) for raiz in permitidas):
        raise ValueError(f"el sandbox de Mistral Multimodal Embed debe vivir bajo {_nombre_visible('frase')} o GESTOR_PRUEBA")
    return base


def _validar_modelo(modelo: str, rutas_mod, sandbox: str | None = None) -> str:
    if not modelo or not isinstance(modelo, str):
        raise ValueError("falta la ruta local de los pesos del modelo")
    if "://" in modelo:
        raise ValueError(f"los pesos deben ser una carpeta local {_nombre_visible('en')}, nunca una URL")
    real = os.path.realpath(os.path.abspath(os.path.expanduser(modelo)))
    if not os.path.isdir(real):
        raise ValueError(f"carpeta de pesos inexistente: {real}")
    raices = _raices_nvme(rutas_mod, sandbox)
    if not any(_dentro_de(real, raiz) for raiz in raices):
        raise ValueError(f"los pesos de Mistral Multimodal Embed deben estar bajo {_nombre_visible('frase')} o GESTOR_PRUEBA")
    return real


def entorno_mistral_embed(sandbox: str | None = None, *, rutas_mod=None) -> dict[str, str]:
    """Entorno limpio sin secretos; toda caché y temporal queda bajo el almacenamiento (o sandbox)."""
    rm = rutas_mod or _importar_rutas()
    if sandbox:
        base = _validar_sandbox(sandbox, rm)
    else:
        if not rm.aislado() and not os.path.isdir(rm.NVME):
            # Importación diferida, como `rutas`: el adaptador también se ejecuta como script suelto.
            from gestor_modelos.almacenamiento_config import aviso_sin_almacen
            raise rm.SinNvme(f"{aviso_sin_almacen(rm.NVME)}; no se puede crear caché de Mistral Multimodal Embed")
        base = os.path.join(rm.RUNTIMES_DEDICADOS, "mlx-vlm", ".cache-mistral-embed")
    home = os.path.join(base, "home")
    tmp = os.path.join(base, "tmp")
    hf = os.path.join(base, "hf")
    cache = os.path.join(base, "cache")
    uv_cache = os.path.join(base, "uv")
    pip_cache = os.path.join(base, "pip")
    torch_cache = os.path.join(base, "torch")
    for carpeta in (base, home, tmp, hf, cache, uv_cache, pip_cache, torch_cache):
        os.makedirs(carpeta, mode=0o700, exist_ok=True)
    return {
        "PATH": "/opt/homebrew/bin:/usr/bin:/bin",
        "HOME": home,
        "TMPDIR": tmp,
        "XDG_CACHE_HOME": cache,
        "XDG_CONFIG_HOME": os.path.join(base, "config"),
        "XDG_DATA_HOME": os.path.join(base, "data"),
        "XDG_STATE_HOME": os.path.join(base, "state"),
        "UV_CACHE_DIR": uv_cache,
        "PIP_CACHE_DIR": pip_cache,
        "TORCH_HOME": torch_cache,
        "HF_HOME": hf,
        "HF_HUB_CACHE": rm.HF_HUB,
        "HF_ASSETS_CACHE": os.path.join(hf, "assets"),
        "HF_XET_CACHE": os.path.join(hf, "xet"),
        "HF_HUB_OFFLINE": "1",
        "TRANSFORMERS_OFFLINE": "1",
        "TOKENIZERS_PARALLELISM": "false",
        "PYTHONDONTWRITEBYTECODE": "1",
        "LANG": "C.UTF-8",
    }


def _es_python(binario: str) -> bool:
    nombre = os.path.basename(binario).lower()
    return nombre == "python" or nombre.startswith("python3")


def comando_ejecutor(
    binario: str,
    interno: int,
    *,
    modelo: str,
    ident: str,
    variante: str,
    raices: list[str] | None = None,
) -> list[str]:
    """Construye la orden del proceso hijo (ejecutor MLX-VLM o binario simulado en pruebas)."""
    if _es_python(binario):
        orden = [
            binario, "-I", "-B", os.path.realpath(__file__), MODO_EJECUTOR_FLAG,
            "--host", HOST_LOCAL, "--puerto", str(interno),
            "--modelo", modelo, "--id", ident, "--variante", variante,
        ]
    else:
        orden = [
            binario,
            "--host", HOST_LOCAL, "--puerto", str(interno),
            "--modelo", modelo, "--id", ident, "--variante", variante,
        ]
    if raices:
        orden += ["--raices", os.pathsep.join(raices)]
    return orden


def _puerto_libre(preferido: int) -> int:
    for cand in (preferido, 0):
        with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
            try:
                s.bind((HOST_LOCAL, cand))
                return s.getsockname()[1]
            except OSError:
                continue
    raise RuntimeError("no se encontró un puerto libre en este Mac")


# ─────────────────────────── Ejecutor interno (mlx-vlm 0.8.5) ───────────────────────────

def _normalizar_vec(vec: list[float]) -> list[float]:
    norma = math.sqrt(sum(float(x) * float(x) for x in vec))
    if norma <= 0.0:
        return [float(x) for x in vec]
    return [float(x) / norma for x in vec]


def _validar_media_local(ruta: str, raices: list[str] | None) -> str:
    if not isinstance(ruta, str) or not ruta.strip():
        raise ValueError("ruta de archivo vacía")
    if "://" in ruta or ruta.startswith("data:"):
        raise ValueError("solo se admiten rutas locales, nunca URLs")
    if not os.path.isabs(ruta):
        raise ValueError("la ruta del archivo debe ser absoluta")
    if os.path.islink(ruta):
        raise ValueError("no se admiten enlaces simbólicos")
    real = os.path.realpath(ruta)
    if not os.path.isfile(real):
        raise ValueError("el archivo no existe")
    if raices:
        if not any(_dentro_de(real, r) for r in raices):
            raise ValueError("archivo fuera de las raíces autorizadas")
    return real


def _extraer_fotogramas_video(ruta: str, *, max_frames: int = VIDEO_FRAMES_DEFECTO) -> list:
    """Extrae hasta `max_frames` fotogramas RGB uniformemente distribuidos como imágenes PIL."""
    from PIL import Image
    import cv2

    cap = cv2.VideoCapture(ruta)
    if not cap.isOpened():
        raise ValueError("no se pudo abrir el vídeo")
    try:
        total = int(cap.get(cv2.CAP_PROP_FRAME_COUNT) or 0)
        n = max(1, min(int(max_frames or VIDEO_FRAMES_DEFECTO), VIDEO_FRAMES_MAX))
        frames = []
        if total > 0:
            indices = sorted({int(round(i * (total - 1) / max(1, n - 1))) for i in range(min(n, total))})
            for idx in indices:
                cap.set(cv2.CAP_PROP_POS_FRAMES, idx)
                ok, frame = cap.read()
                if ok and frame is not None:
                    rgb = cv2.cvtColor(frame, cv2.COLOR_BGR2RGB)
                    frames.append(Image.fromarray(rgb))
        else:
            while len(frames) < n:
                ok, frame = cap.read()
                if not ok or frame is None:
                    break
                rgb = cv2.cvtColor(frame, cv2.COLOR_BGR2RGB)
                frames.append(Image.fromarray(rgb))
        if not frames:
            raise ValueError("el vídeo no contiene fotogramas legibles")
        return frames
    finally:
        cap.release()


def _extraer_fotograma_en(ruta: str, segundo: float):
    """Extrae un único fotograma RGB en `segundo` (acotado a la duración del vídeo)."""
    from PIL import Image
    import cv2

    if isinstance(segundo, bool) or not isinstance(segundo, (int, float)) or not math.isfinite(segundo) or segundo < 0:
        raise ValueError("segundo de fotograma no válido")
    cap = cv2.VideoCapture(ruta)
    if not cap.isOpened():
        raise ValueError("no se pudo abrir el vídeo")
    try:
        fps = float(cap.get(cv2.CAP_PROP_FPS) or 0.0)
        total = int(cap.get(cv2.CAP_PROP_FRAME_COUNT) or 0)
        if fps > 0 and total > 0:
            dur = total / fps
            objetivo = min(float(segundo), max(0.0, dur - (1.0 / fps)))
            idx = min(max(0, int(round(objetivo * fps))), total - 1)
            cap.set(cv2.CAP_PROP_POS_FRAMES, idx)
        else:
            cap.set(cv2.CAP_PROP_POS_MSEC, float(segundo) * 1000.0)
        ok, frame = cap.read()
        if not ok or frame is None:
            cap.set(cv2.CAP_PROP_POS_FRAMES, 0)
            ok, frame = cap.read()
        if not ok or frame is None:
            raise ValueError("no se pudo decodificar el fotograma del vídeo")
        rgb = cv2.cvtColor(frame, cv2.COLOR_BGR2RGB)
        return Image.fromarray(rgb)
    finally:
        cap.release()


class _MotorMistralEmbed:
    """Envoltorio thread-safe de `mlx_vlm` para Mistral Multimodal Embed (texto, imagen, vídeo y fotograma)."""

    def __init__(self, modelo_path: str, ident: str, variante: str, raices: list[str] | None = None):
        import mlx.core as mx
        import mlx_vlm

        self.mx = mx
        self.modelo_path = modelo_path
        self.ident = ident
        self.variante = variante
        self.raices = raices or None
        self.lock = threading.Lock()
        self.version_mlx_vlm = getattr(mlx_vlm, "__version__", MLX_VLM_VERSION)
        self.model, self.processor = mlx_vlm.load(modelo_path, trust_remote_code=False)
        self.dimension = int(getattr(getattr(self.model, "config", None), "embed_dim", MODELO_DIMENSION))

    def _embed_textos(self, textos: list[str]) -> tuple[list[list[float]], int]:
        tok = getattr(self.processor, "tokenizer", self.processor)
        max_len = min(int(getattr(tok, "model_max_length", 512) or 512), 4096)
        enc = tok(textos, padding=True, truncation=True, max_length=max_len, return_tensors="np")
        out = self.model(
            input_ids=self.mx.array(enc["input_ids"]),
            attention_mask=self.mx.array(enc["attention_mask"]),
        )
        embeds = out.text_embeds
        self.mx.eval(embeds)
        return [_normalizar_vec(v) for v in embeds.tolist()], int(enc["attention_mask"].sum())

    def _embed_imagenes_pil(self, imagenes: list) -> list[list[float]]:
        proc = self.processor(images=imagenes, return_tensors="mlx")
        out = self.model(pixel_values=proc["pixel_values"])
        embeds = out.image_embeds
        self.mx.eval(embeds)
        return [_normalizar_vec(v) for v in embeds.tolist()]

    def _embed_video_frames(self, frames: list) -> list[float]:
        proc = self.processor(videos=[frames], return_tensors="mlx")
        out = self.model(video_pixel_values=proc["video_pixel_values"])
        embeds = out.video_embeds
        self.mx.eval(embeds)
        return _normalizar_vec(embeds.tolist()[0])

    def _cargar_imagen_item(self, spec) -> object:
        from PIL import Image
        if isinstance(spec, str):
            real = _validar_media_local(spec, self.raices)
            with Image.open(real) as im:
                return im.convert("RGB")
        raise ValueError("entrada de imagen no válida")

    def embeber(self, entradas: list) -> tuple[list[list[float]], int]:
        if not entradas or len(entradas) > MAX_ENTRADAS_LOTE:
            raise ValueError(f"entre 1 y {MAX_ENTRADAS_LOTE} entradas por petición")
        vectores: list[list[float] | None] = [None] * len(entradas)
        textos_idx: list[tuple[int, str]] = []
        imagenes_idx: list[tuple[int, object]] = []
        videos_idx: list[tuple[int, str, int]] = []

        for i, item in enumerate(entradas):
            if isinstance(item, str):
                textos_idx.append((i, item))
            elif isinstance(item, dict):
                if "text" in item and isinstance(item["text"], str):
                    textos_idx.append((i, item["text"]))
                elif "image" in item:
                    imagenes_idx.append((i, self._cargar_imagen_item(item["image"])))
                elif "frame" in item and isinstance(item["frame"], dict):
                    f = item["frame"]
                    real = _validar_media_local(f.get("video") or f.get("ruta") or "", self.raices)
                    seg = float(f.get("timestamp_s", f.get("segundo", 0.0)))
                    imagenes_idx.append((i, _extraer_fotograma_en(real, seg)))
                elif "video" in item:
                    vspec = item["video"]
                    if isinstance(vspec, dict):
                        real = _validar_media_local(vspec.get("src") or vspec.get("ruta") or "", self.raices)
                        nf = int(vspec.get("max_frames") or VIDEO_FRAMES_DEFECTO)
                    else:
                        real = _validar_media_local(str(vspec), self.raices)
                        nf = int(item.get("video_max_frames") or VIDEO_FRAMES_DEFECTO)
                    videos_idx.append((i, real, nf))
                else:
                    raise ValueError("entrada no admitida (use texto, image, video o frame)")
            else:
                raise ValueError("cada entrada debe ser texto u objeto")

        tokens = 0
        with self.lock:
            try:
                if textos_idx:
                    vecs, tok_n = self._embed_textos([t for _, t in textos_idx])
                    tokens += tok_n
                    for (idx, _), v in zip(textos_idx, vecs):
                        vectores[idx] = v
                if imagenes_idx:
                    vecs = self._embed_imagenes_pil([im for _, im in imagenes_idx])
                    for (idx, _), v in zip(imagenes_idx, vecs):
                        vectores[idx] = v
                for idx, real, nf in videos_idx:
                    frames = _extraer_fotogramas_video(real, max_frames=nf)
                    vectores[idx] = self._embed_video_frames(frames)
            finally:
                self.mx.clear_cache()

        return [v for v in vectores if v is not None], tokens


def _ejecutar_worker(args: argparse.Namespace) -> int:
    raices = [r for r in (args.raices or "").split(os.pathsep) if r] or None
    motor = _MotorMistralEmbed(args.modelo, args.id, args.variante, raices=raices)

    class HandlerEjecutor(_solo_este_mac(), BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def log_message(self, fmt, *a):
            return

        def _enviar_json(self, codigo: int, obj: dict):
            cuerpo = json.dumps(obj, ensure_ascii=False).encode("utf-8")
            self.send_response(codigo)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(cuerpo)))
            self.send_header("Connection", "close")
            self.end_headers()
            self.wfile.write(cuerpo)
            self.close_connection = True

        def _leer_json(self) -> dict:
            tam = int(self.headers.get("Content-Length") or 0)
            if tam <= 0 or tam > MAX_CUERPO_BYTES:
                raise ValueError("cuerpo vacío o demasiado grande")
            crudo = self.rfile.read(tam)
            datos = json.loads(crudo.decode("utf-8"))
            if not isinstance(datos, dict):
                raise ValueError("se esperaba un objeto JSON")
            return datos

        def do_GET(self):
            if self.path == "/health":
                return self._enviar_json(200, {
                    "status": "ok",
                    "model": motor.ident,
                    "dimension": motor.dimension,
                    "quant": motor.variante,
                    "license": MODELO_LICENCIA,
                    "engine": {
                        "loaded": True,
                        "runtime": "mlx-vlm",
                        "version": motor.version_mlx_vlm,
                        "modalities": ["text", "image", "video", "frame"],
                        "worker": {
                            "weights": VARIANTES.get(motor.variante, {}).get("repo") or motor.modelo_path,
                            "revision": VARIANTES.get(motor.variante, {}).get("revision"),
                        },
                    },
                })
            if self.path == "/v1/models":
                return self._enviar_json(200, {
                    "object": "list",
                    "data": [{
                        "id": motor.ident,
                        "object": "model",
                        "owned_by": "mistralai",
                        "dimension": motor.dimension,
                        "quant": motor.variante,
                    }],
                })
            return self._enviar_json(404, {"error": "ruta no encontrada"})

        def do_POST(self):
            if self.path not in ("/embed", "/v1/embeddings"):
                return self._enviar_json(404, {"error": "ruta no encontrada"})
            try:
                datos = self._leer_json()
                if self.path == "/embed":
                    entradas = datos.get("inputs")
                    if not isinstance(entradas, list):
                        raise ValueError("falta lista inputs")
                    vectores, tokens = motor.embeber(entradas)
                    return self._enviar_json(200, {
                        "embeddings": vectores,
                        "dimension": motor.dimension,
                        "model": motor.ident,
                        "quant": motor.variante,
                        "usage": {"prompt_tokens": tokens, "total_tokens": tokens},
                    })
                # /v1/embeddings compatible con OpenAI
                raw_in = datos.get("input")
                entradas = raw_in if isinstance(raw_in, list) else [raw_in]
                vectores, tokens = motor.embeber(entradas)
                if datos.get("encoding_format") == "base64":
                    import struct
                    vectores_out = [
                        base64.b64encode(struct.pack(f"<{len(v)}f", *v)).decode("ascii")
                        for v in vectores
                    ]
                else:
                    vectores_out = vectores
                return self._enviar_json(200, {
                    "object": "list",
                    "data": [
                        {"object": "embedding", "index": i, "embedding": v}
                        for i, v in enumerate(vectores_out)
                    ],
                    "model": motor.ident,
                    "dimension": motor.dimension,
                    "usage": {"prompt_tokens": tokens, "total_tokens": tokens},
                })
            except ValueError as e:
                return self._enviar_json(400, {"error": str(e)})
            except Exception as e:  # noqa: BLE001
                return self._enviar_json(500, {"error": f"{type(e).__name__}: {str(e)[:240]}"})

    srv = ThreadingHTTPServer((HOST_LOCAL, args.puerto), HandlerEjecutor)

    def _parar(*_):
        threading.Thread(target=srv.shutdown, daemon=True).start()

    signal.signal(signal.SIGTERM, _parar)
    signal.signal(signal.SIGINT, _parar)
    try:
        srv.serve_forever()
    finally:
        srv.server_close()
    return 0


# ─────────────────────────── Adaptador HTTP (lo que lanza mcode-servidor) ───────────────────────────

def _esperar_hijo_salud(interno: int, proc: subprocess.Popen, limite_s: float = 60.0) -> bool:
    fin = time.monotonic() + limite_s
    while time.monotonic() < fin:
        if proc.poll() is not None:
            return False
        conn = http.client.HTTPConnection(HOST_LOCAL, interno, timeout=2.0)
        try:
            conn.request("GET", "/health", headers={"Host": f"{HOST_LOCAL}:{interno}"})
            resp = conn.getresponse()
            resp.read()
            if resp.status == 200:
                return True
        except OSError:
            pass
        finally:
            conn.close()
        time.sleep(0.15)
    return False


def _terminar_hijo(proc: subprocess.Popen | None) -> None:
    if proc is None or proc.poll() is not None:
        return
    try:
        proc.terminate()
    except OSError:
        return
    try:
        proc.wait(timeout=5.0)
    except subprocess.TimeoutExpired:
        try:
            proc.kill()
            proc.wait(timeout=2.0)
        except OSError:
            pass


def _ejecutar_adaptador(args: argparse.Namespace) -> int:
    rutas_mod = _importar_rutas()
    puerto = int(args.puerto)
    if not 1 <= puerto <= 65535:
        raise SystemExit("puerto fuera de rango")
    if not IDENT_RE.fullmatch(args.id):
        raise SystemExit("id de modelo no válido")
    modelo_real = _validar_modelo(args.modelo, rutas_mod, args.sandbox)
    variante = args.variante
    if variante == "auto":
        v, _ = elegir_variante()
        variante = v or "4bit"
    interno = int(args.interno) if args.interno else _puerto_libre(puerto + DESPLAZAMIENTO_INTERNO)
    env = entorno_mistral_embed(args.sandbox, rutas_mod=rutas_mod)
    raices = [r for r in (args.raices or "").split(os.pathsep) if r] or None
    orden = comando_ejecutor(
        os.path.expanduser(args.binario),
        interno,
        modelo=modelo_real,
        ident=args.id,
        variante=variante,
        raices=raices,
    )

    from gestor_modelos import atado   # `_importar_rutas` ya dejó el paquete a mano
    hijo = atado.atar(subprocess.Popen(orden, env=env, stdin=subprocess.DEVNULL))
    actividad = {"ultima": time.monotonic(), "en_curso": 0}

    class HandlerProxy(_solo_este_mac(), BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def log_message(self, fmt, *a):
            return

        def _enviar_json(self, codigo: int, obj: dict):
            cuerpo = json.dumps(obj, ensure_ascii=False).encode("utf-8")
            self.send_response(codigo)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(cuerpo)))
            self.send_header("Connection", "close")
            self.end_headers()
            self.wfile.write(cuerpo)
            self.close_connection = True

        def _reenviar(self, metodo: str):
            actividad["ultima"] = time.monotonic()
            actividad["en_curso"] += 1
            try:
                self._atender(metodo)
            finally:
                actividad["en_curso"] -= 1
                actividad["ultima"] = time.monotonic()

        def _atender(self, metodo: str):
            if hijo.poll() is not None:
                return self._enviar_json(503, {"status": "error", "error": "la búsqueda por significado está detenida"})
            if metodo == "GET" and self.path == "/v1/models":
                return self._enviar_json(200, {
                    "object": "list",
                    "data": [{
                        "id": args.id,
                        "object": "model",
                        "owned_by": "mistralai",
                        "dimension": MODELO_DIMENSION,
                        "quant": variante,
                    }],
                })
            tam = int(self.headers.get("Content-Length") or 0)
            if tam > MAX_CUERPO_BYTES:
                return self._enviar_json(413, {"error": "petición demasiado grande"})
            cuerpo = self.rfile.read(tam) if tam > 0 else None
            conn = http.client.HTTPConnection(HOST_LOCAL, interno, timeout=120.0)
            try:
                cabeceras = {
                    "Host": f"{HOST_LOCAL}:{interno}",
                    "Accept": "application/json",
                    "Connection": "close",
                }
                if cuerpo is not None:
                    cabeceras["Content-Type"] = self.headers.get("Content-Type") or "application/json"
                    cabeceras["Content-Length"] = str(len(cuerpo))
                conn.request(metodo, self.path, body=cuerpo, headers=cabeceras)
                resp = conn.getresponse()
                datos_resp = resp.read()
                if resp.status == 200 and self.path in ("/health", "/embed", "/v1/embeddings"):
                    try:
                        parsed = json.loads(datos_resp.decode("utf-8"))
                        if isinstance(parsed, dict):
                            parsed["model"] = args.id
                            if self.path == "/health":
                                parsed.setdefault("dimension", MODELO_DIMENSION)
                                parsed.setdefault("quant", variante)
                                parsed.setdefault("license", MODELO_LICENCIA)
                            return self._enviar_json(200, parsed)
                    except ValueError:
                        pass
                self.send_response(resp.status)
                self.send_header("Content-Type", resp.getheader("Content-Type") or "application/json")
                self.send_header("Content-Length", str(len(datos_resp)))
                self.send_header("Connection", "close")
                self.end_headers()
                self.wfile.write(datos_resp)
                self.close_connection = True
            except OSError:
                if self.path == "/health":
                    return self._enviar_json(503, {"status": "starting", "model": args.id})
                return self._enviar_json(502, {"error": "el ejecutor local no respondió"})
            finally:
                conn.close()

        def do_GET(self):
            self._reenviar("GET")

        def do_POST(self):
            self._reenviar("POST")

    srv = ThreadingHTTPServer((HOST_LOCAL, puerto), HandlerProxy)

    def _parar(*_):
        _terminar_hijo(hijo)
        threading.Thread(target=srv.shutdown, daemon=True).start()

    signal.signal(signal.SIGTERM, _parar)
    signal.signal(signal.SIGINT, _parar)

    def _apagar_en_reposo():
        """Sin peticiones durante `--reposo` segundos, suelta el modelo y termina."""
        while actividad["en_curso"] or time.monotonic() - actividad["ultima"] < args.reposo:
            time.sleep(min(5.0, args.reposo))
        _parar()

    if args.reposo:
        threading.Thread(target=_apagar_en_reposo, daemon=True).start()

    try:
        srv.serve_forever()
    finally:
        _terminar_hijo(hijo)
        srv.server_close()
    return 0


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Adaptador loopback de Mistral Multimodal Embed",
                                     allow_abbrev=False)
    parser.add_argument(MODO_EJECUTOR_FLAG, action="store_true")
    parser.add_argument("--host", default=HOST_LOCAL)
    parser.add_argument("--puerto", type=int, required=True)
    parser.add_argument("--binario")
    parser.add_argument("--id", default=MODELO_ID)
    parser.add_argument("--modelo", required=True)
    parser.add_argument("--variante", default="auto", choices=("auto", "bf16", "4bit"))
    parser.add_argument("--raices", default="")
    parser.add_argument("--sandbox")
    parser.add_argument("--interno", type=int)
    parser.add_argument("--reposo", type=float, default=0.0)
    args = parser.parse_args(argv)
    if args.modo_ejecutor:
        return _ejecutar_worker(args)
    if not args.binario:
        raise SystemExit("falta --binario")
    return _ejecutar_adaptador(args)


if __name__ == "__main__":
    raise SystemExit(main())
