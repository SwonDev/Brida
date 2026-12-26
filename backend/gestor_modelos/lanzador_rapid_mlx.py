"""MOTOR-RAPID: cómo arranca Rapid-MLX dentro del gestor (mcode-servidor y la prueba de humo).

Rapid-MLX (paquete `rapid-mlx` 1.1.5 de PyPI, Apache-2.0) sirve la API de OpenAI sobre MLX. Decisiones que no son
obvias:

  · Se arranca como `python -m rapid_mlx` y no con el script `rapid-mlx`: ese script pasa por un envoltorio que, si
    falla una importación, reinstala el paquete con uv, brew o pip y rompería el lock con hashes del registro.

  · Solo loopback (127.0.0.1). El host, el puerto y el nombre servido los fija este módulo; los argumentos extra del
    catálogo no pueden cambiarlos.

  · Todo lo que el servidor escribiría en `~` (estado de telemetría, avisos, alias, cachés) va a una sesión junto a
    su runtime: HOME, temporales y cachés se redirigen, y la telemetría y las descargas de modelos quedan apagadas.
    Con el runtime en el disco del Mac no hace falta el volumen de datos; si vive dentro de él, sí.

  · `--loop N` (release v1.1.5): ejecuta las capas núcleo varias veces por token con un adapter entrenado. Solo 1–3
    están soportados (4+ falla con error oficial); el valor recomendado es 3. El serve looped es solo texto: rechaza
    `--mllm` y `--force-spec-decode`. El adapter es el bundle de la biblioteca de modelos
    `AI/models/Looped-Qwen4-35B-A3B/mlx/default_t<N>` (mismo repo y subcarpeta que Rapid-MLX descarga por defecto,
    `sliderforthewin/Looped-Qwen4-35B-A3B`, misma recurrencia T=N: equivalencia por identidad). Si falta,
    `predescargar_adapter_loop` lo trae a la biblioteca; nunca se cachea bajo `~`.

  · `--ssd-offload`: explícito, nunca automático. Solo se añade si los ajustes lo piden; en Macs de 32-47 GB Brida
    propone el comando exacto en vez de activarlo en silencio (lo hace el propio Rapid-MLX al negarse).
"""
from __future__ import annotations

import json
import os
import re
import subprocess

from . import bibliotecas, motores, rutas

MOTOR = "rapid-mlx"
HOST_LOCAL = "127.0.0.1"
IDENT = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]{0,127}\Z")
PUERTO_MINIMO, PUERTO_MAXIMO = 1024, 65535
# Argumentos que el adaptador fija: un argumento extra del catálogo no puede cambiarlos.
RESERVADOS = ("--host", "--port", "--served-model-name", "--loop", "--loop-adapter", "--ssd-offload")
# El serve looped es solo texto: estos tampoco pueden colarse cuando el razonamiento profundo está activo.
SOLO_TEXTO_RESERVADOS = ("--mllm", "--force-spec-decode")
# Sin cachés en disco ni descargas de modelos: solo se sirve lo que ya está en la biblioteca. El log del servidor se queda
# en WARNING: el registro de peticiones solo escribe método, ruta y estado en DEBUG, y no se quiere ni eso persistido.
PRIVACIDAD = ("--disable-disk-caches", "--disable-model-downloads", "--log-level", "WARNING")
# Subdirectorios de la sesión: HOME y XDG, temporales, cachés de Hugging Face (offline) y de uv/pip.
SUBDIRS_SESION = {"HOME": "home", "TMPDIR": "tmp", "XDG_CACHE_HOME": "cache", "XDG_CONFIG_HOME": "config",
                  "XDG_STATE_HOME": "estado", "XDG_DATA_HOME": "datos", "HF_HOME": "hf", "HF_HUB_CACHE": "hf/hub"}
# `--loop`: oficial 1–3 (4+ no está soportado y falla); 3 es el valor recomendado por el autor de la release v1.1.5.
LOOP_RECOMENDADO = 3
LOOP_MAX = 3
# Adapter looped: el bundle ya descargado en la biblioteca es el mismo repo y subcarpeta que Rapid-MLX usa por defecto.
ADAPTER_REPO = "sliderforthewin/Looped-Qwen4-35B-A3B"
ADAPTER_SUBDIR = "mlx/default_t{pases}"


def raiz_sesion(motor: str = MOTOR, nombre: str = "Rapid-MLX") -> str:
    """Carpeta de HOME, temporales y cachés del servidor: junto al runtime, en su disco.

    La sesión va con el runtime: si el runtime está en el disco del Mac, la sesión también, sin exigir el
    volumen de datos. Solo si el runtime vive dentro del volumen se exige que esté montado. Nunca cae a `~`.
    """
    runtime = os.path.join(rutas.RUNTIMES_DEDICADOS, motor)
    if not motores.destino_instalable(runtime):
        raise rutas.SinNvme(f"el destino del runtime de {nombre} no está disponible: ni el volumen de datos ni su "
                            "disco están listos; no se arranca con la sesión bajo ~")
    return os.path.join(runtime, "sesion")


# Lista blanca del entorno del servidor: nada del entorno del usuario (tokens, claves) pasa al proceso.
VARIABLES_FIJAS = {"PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "C.UTF-8", "PYTHONDONTWRITEBYTECODE": "1",
                   "PYTHONNOUSERSITE": "1", "HF_HUB_OFFLINE": "1", "TRANSFORMERS_OFFLINE": "1", "DO_NOT_TRACK": "1"}
VARIABLES_RAPID = {"RAPID_MLX_TELEMETRY": "0", "RAPID_MLX_DISABLE_VERSION_CHECK": "1",
                   "RAPID_MLX_DISABLE_DISK_CACHES": "1", "RAPID_MLX_DISABLE_MODEL_DOWNLOADS": "1"}


def entorno_servidor(raiz: str | None = None, propias=tuple(VARIABLES_RAPID.items())) -> dict[str, str]:
    """Entorno del proceso servidor: lista blanca (sin os.environ), HOME y cachés dentro de la sesión, telemetría apagada."""
    base = raiz or raiz_sesion()
    env = {**VARIABLES_FIJAS, **dict(propias)}
    for clave, sub in SUBDIRS_SESION.items():
        env[clave] = os.path.join(base, sub)
        os.makedirs(env[clave], mode=0o700, exist_ok=True)
    return env


def adapter_loop_bundle(pases: int = LOOP_RECOMENDADO) -> str:
    """Carpeta del adapter loop T=`pases` dentro del bundle de la biblioteca de modelos (no se descarga nada aquí)."""
    rutas.exigir_nvme()
    return bibliotecas.modelo("Looped-Qwen4-35B-A3B", ADAPTER_SUBDIR.format(pases=pases))


def _adapter_completo(carpeta: str, pases: int) -> bool:
    """El bundle sirve si trae manifiesto y pesos, y el manifiesto declara el formato y los pases esperados."""
    ruta_json = os.path.join(carpeta, "loop_adapter_mlx.json")
    if not os.path.isfile(ruta_json) or not os.path.isfile(os.path.join(carpeta, "loop_adapter_mlx.safetensors")):
        return False
    try:
        with open(ruta_json, encoding="utf-8") as fichero:
            meta = json.load(fichero)
    except (OSError, ValueError):
        return False
    return meta.get("format") == "mlx_serve_looped_qwen4_exp_v1" and meta.get("num_passes") == pases


def predescargar_adapter_loop(pases: int = LOOP_RECOMENDADO, progreso=None) -> str:
    """Deja el adapter loop T=`pases` en el almacenamiento de datos y devuelve su carpeta.

    Reutiliza el bundle ya descargado (`AI/models/Looped-Qwen4-35B-A3B/mlx/default_t<N>`); si falta, lo descarga con
    el python del runtime (trae huggingface_hub) hacia esa misma carpeta. La caché de Hugging Face de la
    descarga es la sesión del almacenamiento; nunca se escribe bajo `~`. `progreso(msg)` informa paso a paso.
    """
    if not isinstance(pases, int) or isinstance(pases, bool) or not 1 <= pases <= LOOP_MAX:
        raise ValueError(f"pases del adapter fuera de rango: {pases!r}")
    rutas.exigir_nvme()
    carpeta = adapter_loop_bundle(pases)
    if _adapter_completo(carpeta, pases):
        if progreso:
            progreso(f"El adapter loop T={pases} ya está en el almacenamiento de datos; no se descarga nada.")
        return carpeta
    python = motores.binario_activo(MOTOR)
    if not python:
        raise RuntimeError("Rapid-MLX no está instalado en el registro de motores")
    if progreso:
        progreso(f"Descargando el adapter loop T={pases} (unos 23 MB) a la raíz de datos…")
    env = entorno_servidor()
    env.pop("HF_HUB_OFFLINE", None)      # la predescarga sí usa la red; el servidor seguirá offline
    env.pop("TRANSFORMERS_OFFLINE", None)
    env.pop("RAPID_MLX_DISABLE_MODEL_DOWNLOADS", None)
    padre = os.path.dirname(os.path.dirname(carpeta))   # …/Looped-Qwen4-35B-A3B
    script = (
        "from huggingface_hub import snapshot_download\n"
        f"snapshot_download({ADAPTER_REPO!r}, allow_patterns={[ADAPTER_SUBDIR.format(pases=pases) + '/*']},\n"
        f"                  local_dir={padre!r})\n"
    )
    proceso = subprocess.run([python, "-P", "-c", script], env=env, capture_output=True, text=True, timeout=900,
                             cwd=rutas.cwd_seguro())
    if proceso.returncode != 0 or not _adapter_completo(carpeta, pases):
        detalle = (proceso.stderr or proceso.stdout or "").strip()[-300:]
        raise RuntimeError(f"no se pudo descargar el adapter loop T={pases}: {detalle or 'sin detalle'}")
    if progreso:
        progreso(f"Adapter loop T={pases} descargado en {carpeta}.")
    return carpeta


def argumentos_extra(spec: dict, reservados: tuple[str, ...] = RESERVADOS) -> list[str]:
    extra = [str(valor) for valor in (spec.get("extra_args") or [])]
    for valor in extra:
        opcion = valor.split("=", 1)[0]
        # argparse admite abreviaturas (--hos, --ho=…): también se rechazan los prefijos de los argumentos fijados.
        if opcion in reservados or (len(opcion) > 2 and any(r.startswith(opcion) for r in reservados)):
            raise ValueError(f"{valor}: lo fija Brida, no los argumentos del catálogo ({', '.join(reservados)})")
    return extra


def _es_qwen4(ident: str) -> bool:
    return "qwen4" in (ident or "").lower()


def python_y_pesos(spec: dict, ident: str, puerto: int, motor: str = MOTOR,
                   nombre: str = "Rapid-MLX") -> tuple[str, str]:
    """El intérprete del runtime dedicado y la carpeta de pesos, comprobados. Lanza si algo no vale o falta."""
    from .almacenamiento_config import en_volumen_de_red, inaccesible

    if not IDENT.fullmatch(ident or ""):
        raise ValueError(f"identificador de modelo no válido: {ident!r}")
    if not isinstance(puerto, int) or not PUERTO_MINIMO <= puerto <= PUERTO_MAXIMO:
        raise ValueError(f"puerto fuera de rango: {puerto!r}")
    python = spec.get("binario_forzado") or motores.binario_activo(motor)  # humo o paridad de otra versión
    if not python:
        raise RuntimeError(f"{nombre} no está instalado en el registro de motores")
    # El runtime dedicado vive en la raíz `runtimes` elegida (`RUNTIMES_DEDICADOS`, la misma de `binario_activo`), que
    # nunca está en red (C0); se comprueba igualmente que el intérprete real no esté en un montaje de red.
    real = os.path.realpath(python)
    if not real.startswith(os.path.realpath(rutas.RUNTIMES_DEDICADOS) + os.sep) or en_volumen_de_red(real):
        raise RuntimeError(f"el intérprete de {nombre} no está en su almacenamiento de motores; no se arranca")
    pesos = os.path.expanduser(str(spec.get("ruta") or spec.get("pesos") or ""))
    if pesos and inaccesible(pesos):
        raise RuntimeError(f"los pesos de {ident} están en un almacenamiento que no responde; no se arranca")
    if not os.path.isdir(pesos):
        raise RuntimeError(f"faltan los pesos de {ident} en {pesos or '(sin ruta)'}")
    return python, pesos


def comando(spec: dict, ident: str, puerto: int, ajustes: dict | None = None) -> list[str]:
    """Orden de arranque de `ident` en `puerto` (loopback). Lanza RuntimeError si no hay motor o pesos.

    `ajustes` son los de la instancia: `razonamiento_profundo` sirve con `--loop 3` (solo Qwen4) y `ssd_offload`
    añade `--ssd-offload` de forma explícita. Ninguno se activa por su cuenta.
    """
    ajustes = ajustes or {}
    razonamiento = bool(ajustes.get("razonamiento_profundo"))
    ssd_offload = bool(ajustes.get("ssd_offload"))
    if razonamiento and not _es_qwen4(ident):
        raise ValueError("el razonamiento profundo (--loop 3) es solo para modelos Qwen4; este modelo no lo admite")
    python, pesos = python_y_pesos(spec, ident, puerto)
    return orden(python, pesos, ident, puerto, argumentos_extra(spec),
                 loop=LOOP_RECOMENDADO if razonamiento else 1, ssd_offload=ssd_offload)


def orden(python: str, pesos: str, ident: str, puerto: int, extra: list[str] | tuple = (), *,
          loop: int = 1, ssd_offload: bool = False) -> list[str]:
    """Línea de arranque común al gestor y a la prueba de humo: `python -m rapid_mlx serve`, loopback, sin cachés
    en disco ni descargas. No mira el registro, así que sirve también para un candidato en `.incoming`.

    `loop` > 1 añade `--loop N` y `--loop-adapter` con el bundle de la biblioteca de modelos (lo predescarga quien sirva); el serve
    looped es solo texto, así que rechaza `--mllm` y `--force-spec-decode` en los extra. `ssd_offload` añade
    `--ssd-offload` solo si es explícito.
    """
    extra = [str(valor) for valor in extra]
    if not isinstance(loop, int) or isinstance(loop, bool) or loop < 1:
        raise ValueError(f"--loop requiere N >= 1 (recibido: {loop!r})")
    if loop > LOOP_MAX:
        raise ValueError(f"--loop {loop} no está soportado: Rapid-MLX 1.1.5 falla con N >= 4; usa {LOOP_MAX}")
    if loop > 1:
        for valor in extra:
            opcion = valor.split("=", 1)[0]
            if opcion in SOLO_TEXTO_RESERVADOS or (len(opcion) > 2 and any(r.startswith(opcion) for r in SOLO_TEXTO_RESERVADOS)):
                raise ValueError(f"{valor}: el serve looped es solo texto y no admite --mllm ni --force-spec-decode")
    args = rutas.orden_python("rapid_mlx", "serve", pesos, "--host", HOST_LOCAL, "--port", str(puerto),
                              "--served-model-name", ident, *PRIVACIDAD, interprete=python)
    if loop > 1:
        bundle = adapter_loop_bundle(loop)
        if not _adapter_completo(bundle, loop):
            raise RuntimeError(f"falta el adapter loop T={loop} en la raíz de datos ({bundle}); "
                               "predescárgalo (lanzador_rapid_mlx.predescargar_adapter_loop) antes de servir")
        args += ["--loop", str(loop), "--loop-adapter", bundle]
    if ssd_offload:
        args.append("--ssd-offload")
    return args + extra