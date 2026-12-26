"""Trabajador de descarga de Hugging Face: lo lanza `gestor_modelos.hf.descargar` con el Python del uv tool
`huggingface-hub` (huggingface_hub 2.4.0) como `python -I hf_descargar.py`.

Protocolo (sin la clave en argv ni en el entorno):
  stdin: un JSON {"repo", "revision", "patrones", "token", "cache_dir"} (`token` puede ser null).
  stdout: una línea JSON final {"ok": true, "ruta": <instantánea>} o {"ok": false, "error": <texto sin clave>}. salida:
  0 si fue bien, 1 si falló.
Todo lo demás (avisos de bibliotecas) va a stderr, junto con dos avisos para quien lo lanzó, uno por línea:
  `[brida] espera N`: el servidor pide esperar N segundos (429 o reintento de la biblioteca).
  `[brida] trabajando`: no crece ningún archivo pero sigue gastando procesador (comprobar o recolocar uno muy grande).
Un descargador colgado no gasta procesador ni anuncia esperas, así que calla y se le nota.
Nunca usa `local_dir`: solo la caché de HF indicada.
Solo biblioteca estándar más huggingface_hub; no importa nada del paquete del gestor (corre aislado).
"""
from __future__ import annotations

import json
import logging
import math
import os
import re
import sys
import threading
import time

# Copia de `hf.PROHIBIDOS` (una prueba comprueba que coinciden): defensa en profundidad, aunque los patrones
# permitidos del llamante ya excluyan pickle y código del repositorio.
IGNORAR = ["*.bin", "*.pt", "*.pth", "*.ckpt", "*.pkl", "*.pickle", "*.py", "*.onnx", "*.onnx_data", "*.h5",
           "*.msgpack"]
RE_REPO = re.compile(r"^[A-Za-z0-9][\w.-]{0,95}/[\w.-]{1,95}$", re.ASCII)
RE_SHA = re.compile(r"^[0-9a-f]{40}$")
LATIDO_S = 2.0                                  # cada cuánto se mira si sigue trabajando
TRABAJO_MINIMO = 0.02                           # parte de un núcleo que gasta quien trabaja; colgado, casi cero
# Lo que escribe huggingface_hub antes de dormir: «Rate limited. Waiting 61.0s before retry» o «Retrying in 2s».
RE_ESPERA = re.compile(r"\b(?:Waiting|Retrying in) (\d+(?:\.\d+)?)s\b")


def _limpiar(texto: str, token: str | None) -> str:
    if token:
        texto = texto.replace(token, "***")
    return texto[:600]


def _validar(entrada: dict) -> None:
    if not isinstance(entrada.get("repo"), str) or not RE_REPO.match(entrada["repo"]) or ".." in entrada["repo"]:
        raise ValueError("repositorio no válido")
    if not isinstance(entrada.get("revision"), str) or not RE_SHA.match(entrada["revision"]):
        raise ValueError("la revisión debe ser un commit de 40 hexadecimales")
    patrones = entrada.get("patrones")
    if not isinstance(patrones, list) or not patrones or not all(isinstance(p, str) and p for p in patrones):
        raise ValueError("faltan los patrones permitidos")
    if not isinstance(entrada.get("cache_dir"), str) or not os.path.isabs(entrada["cache_dir"]):
        raise ValueError("la caché debe ser una ruta absoluta")
    token = entrada.get("token")
    if token is not None and not isinstance(token, str):
        raise ValueError("clave con formato no válido")


def ejecutar(entrada: dict, snapshot_download=None) -> dict:
    """Valida la entrada, descarga y devuelve el resultado; `snapshot_download` se inyecta en las pruebas."""
    _validar(entrada)
    token = entrada.get("token") or None
    os.environ["HF_HUB_CACHE"] = entrada["cache_dir"]
    for variable, valor in (("HF_HUB_DISABLE_TELEMETRY", "1"), ("HF_HUB_DISABLE_UPDATE_CHECK", "1"),
                            ("HF_HUB_DISABLE_PROGRESS_BARS", "1")):
        os.environ.setdefault(variable, valor)
    os.environ.pop("HF_TOKEN", None)
    os.environ.pop("HUGGING_FACE_HUB_TOKEN", None)
    if snapshot_download is None:
        from huggingface_hub import snapshot_download
    try:
        ruta = snapshot_download(
            repo_id=entrada["repo"],
            revision=entrada["revision"],
            allow_patterns=entrada["patrones"],
            ignore_patterns=IGNORAR,
            cache_dir=entrada["cache_dir"],
            token=token if token else False,       # False: ni siquiera usa un token guardado en el Mac
            max_workers=4,
        )
    except Exception as e:                          # noqa: BLE001 - se traduce a un resultado con mensaje sin clave
        nombre = type(e).__name__
        explicacion = {
            "GatedRepoError": "el repositorio es restringido: acepta sus condiciones con la cuenta vinculada",
            "RepositoryNotFoundError": "repositorio no encontrado (o privado) con esa cuenta",
            "RevisionNotFoundError": "la revisión indicada no existe",
        }.get(nombre)
        return {"ok": False, "error": _limpiar(f"{explicacion} [{nombre}]" if explicacion else f"{nombre}: {e}", token)}
    return {"ok": True, "ruta": str(ruta)}


def _log(texto: str) -> None:
    try:
        os.write(2, f"[brida] {texto}\n".encode())
    except OSError:
        pass


class _Esperas(logging.Handler):
    """Convierte en aviso las esperas que anuncia la biblioteca."""

    def emit(self, registro: logging.LogRecord) -> None:
        if m := RE_ESPERA.search(registro.getMessage()):
            _log(f"espera {math.ceil(float(m[1]))}")


def _latido(parar: threading.Event) -> None:
    """Avisa mientras el proceso gasta procesador. Un latido fijo taparía justo lo que hay que ver: que se ha colgado."""
    reloj, gastado = time.monotonic(), time.process_time()
    while not parar.wait(LATIDO_S):
        antes, gastado_antes = reloj, gastado
        reloj, gastado = time.monotonic(), time.process_time()
        if gastado - gastado_antes >= TRABAJO_MINIMO * (reloj - antes):
            _log("trabajando")


def main() -> int:
    salida = sys.stdout
    sys.stdout = sys.stderr                         # nada de la biblioteca debe ensuciar la línea JSON final
    logging.getLogger("huggingface_hub").addHandler(_Esperas())
    parar_latido = threading.Event()
    threading.Thread(target=_latido, args=(parar_latido,), daemon=True).start()
    try:
        entrada = json.loads(sys.stdin.read())
        if not isinstance(entrada, dict):
            raise ValueError("la entrada debe ser un objeto JSON")
        resultado = ejecutar(entrada)
    except Exception as e:                          # noqa: BLE001
        token = entrada.get("token") if "entrada" in locals() and isinstance(entrada, dict) else None
        resultado = {"ok": False, "error": _limpiar(f"{type(e).__name__}: {e}", token)}
    finally:
        parar_latido.set()
    salida.write(json.dumps(resultado, ensure_ascii=False) + "\n")
    salida.flush()
    return 0 if resultado.get("ok") else 1


if __name__ == "__main__":
    sys.exit(main())
