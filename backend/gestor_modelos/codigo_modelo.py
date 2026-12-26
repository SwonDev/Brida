"""El código que trae un modelo no se ejecuta fuera de un recinto.

Los motores de Python cargan un modelo de su carpeta y, si su configuración lo pide, ejecutan los `.py` que haya en ella:
`mlx_lm` anterior a su aviso y MTPLX, el `model_file` de `config.json`; los procesadores de `mlx_vlm` y los conversores, las
clases de `auto_map`. Ese código tendría los permisos de la persona, así que un modelo que lo pide no arranca con ellos. El
motor `transformers` y los integrados automáticamente sí pueden: corren en el recinto de `aislamiento`.

Muchos modelos declaran `auto_map` y funcionan sin él, porque el motor ya conoce su arquitectura. Brida no descarga `.py`, y sin
el archivo no hay nada que ejecutar: solo cuenta si está o si apunta a otro repositorio.

Gemelo en Rust: `servidor/codigo_modelo.rs`. Los dos comparten los casos de `datos_codigo_modelo.json`.
"""
from __future__ import annotations

import json
import os
import subprocess

from . import idioma

# Programas compilados que no ejecutan código del modelo, y los que ya van en un recinto. Uno que no esté aquí se comprueba.
SIN_PYTHON = frozenset({"llamacpp", "mlx-serve", "qwegn", "sushi", "uzu", "sd-cpp", "ollama", "externo", "lmstudio", "transformers"})
CONFIGURACIONES = ("config.json", "tokenizer_config.json", "processor_config.json", "preprocessor_config.json",
                   "video_preprocessor_config.json")
_RUTAS = ("ruta", "modelo_dir", "draft", "draft_model", "pesos", "adapter", "adapter_path")
_PICKLE = (".pkl", ".pickle")   # leerlos ya es ejecutarlos
_MAX_JSON = 16 << 20


def _json(ruta: str) -> dict | None:
    """El objeto de una configuración, `{}` si no la hay o no lo es, y None si es tan grande que no se puede juzgar."""
    try:
        if os.path.getsize(ruta) > _MAX_JSON:
            return None
        with open(ruta, encoding="utf-8") as f:
            datos = json.load(f)
    except RecursionError:
        return None
    except (OSError, ValueError):
        return {}
    return datos if isinstance(datos, dict) else {}


def _referencias(valor) -> list[str]:
    if isinstance(valor, dict):
        return [r for v in valor.values() for r in _referencias(v)]
    if isinstance(valor, list):
        return [r for v in valor for r in _referencias(v)]
    return [valor] if isinstance(valor, str) and valor else []


def _instantaneas(carpeta: str) -> list[str]:
    """La carpeta y, si es la de un repositorio de la caché de Hugging Face, cada una de sus revisiones."""
    try:
        with os.scandir(os.path.join(carpeta, "snapshots")) as revisiones:
            return [carpeta, *sorted(r.path for r in revisiones if r.is_dir())]
    except OSError:
        return [carpeta]


def archivo_con_codigo(carpeta: str) -> str | None:
    """El archivo de código que un motor de Python ejecutaría al cargar el modelo de `carpeta`, o None."""
    for base in _instantaneas(carpeta):
        for nombre in CONFIGURACIONES:
            datos = _json(os.path.join(base, nombre))
            if datos is None:
                return nombre
            if datos.get("model_file"):
                return str(datos["model_file"])[:80]
            for referencia in _referencias(datos.get("auto_map")):
                if "--" in referencia:
                    return referencia[:80]
                modulo = referencia.rpartition(".")[0].replace(".", "/") + ".py"
                if os.path.lexists(os.path.join(base, modulo)):
                    return modulo[:80]
        try:
            pickle = next((n for n in sorted(os.listdir(base)) if n.lower().endswith(_PICKLE)), None)
        except OSError:
            pickle = None
        if pickle:
            return pickle[:80]
    return None


def _carpetas(spec: dict):
    for clave in _RUTAS:
        if isinstance(spec.get(clave), str) and spec[clave]:
            yield spec[clave]
    for argumento in spec.get("extra_args") or []:
        if isinstance(argumento, str):
            yield argumento.partition("=")[2] if argumento.startswith("--") else argumento


def motivo(ident: str, spec: dict) -> str | None:
    """Por qué `ident` no puede arrancar con el motor de `spec`, o None si puede."""
    if (spec.get("motor") or "llamacpp") in SIN_PYTHON or spec.get("adaptador") == "generico":
        return None
    for argumento in spec.get("extra_args") or []:
        opcion = str(argumento).partition("=")[0]
        if opcion.startswith("--trust"):
            return idioma.texto("codigo_confiado", modelo=ident, opcion=opcion[:60])
    for ruta in _carpetas(spec):
        carpeta = os.path.expanduser(ruta)
        if os.path.isdir(carpeta) and (archivo := archivo_con_codigo(carpeta)):
            return idioma.texto("codigo_propio", modelo=ident, archivo=archivo)
    return None


# El fallo de `mlx_lm` se corrigió añadiendo ese argumento, que por omisión no confía.
SONDA_MLX_LM = ("import inspect; from mlx_lm.utils import load_model; "
                "raise SystemExit('trust_remote_code' not in inspect.signature(load_model).parameters)")


def mlx_lm_pregunta(python: str) -> bool:
    """Si el `mlx_lm` de ese intérprete se niega a ejecutar el código de un modelo mientras no se le diga que confíe. Su
    servidor carga la carpeta que nombre una petición, así que comprobar solo el modelo de Brida no basta."""
    from . import rutas

    try:
        # La sonda no hereda el cwd de quien la lanza: cwd privado 0700 (nada plantado ahí).
        return subprocess.run([python, "-P", "-c", SONDA_MLX_LM], capture_output=True, timeout=25,
                              cwd=rutas.cwd_seguro()).returncode == 0
    except (OSError, subprocess.SubprocessError):
        return False


def exigir_sin_codigo(carpeta: str) -> None:
    """Para lo que carga un modelo sin pasar por el gestor: lanza `ValueError` con el motivo."""
    if archivo := archivo_con_codigo(carpeta):
        raise ValueError(idioma.texto("codigo_propio", modelo=os.path.basename(carpeta.rstrip("/")), archivo=archivo))
