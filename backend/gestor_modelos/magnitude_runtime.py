"""Runtime de Magnitude: raíz única, entorno aislado y casa sin autoactualización. Lo comparten el lanzador
`magnitude-aislado` y el mantenedor `magnitude-actualizar`: el humo prueba la candidata en el mismo entorno
con el que luego se sirve.
"""
from __future__ import annotations

import json
import os

from . import rutas, util


def raiz() -> str:
    """`<RUNTIMES_DEDICADOS>/magnitude` (`MAGNITUDE_RAIZ` la mueve en pruebas y la guarda se le aplica igual):
    `cli/<versión>` con los enlaces «actual» y «anterior», más `home/` y `tmp/`."""
    return os.environ.get("MAGNITUDE_RAIZ") or os.path.join(rutas.RUNTIMES_DEDICADOS, "magnitude")


def entorno_aislado(base: str, hf: str) -> dict:
    casa = os.path.join(base, "home")
    return {"HOME": casa, "TMPDIR": os.path.join(base, "tmp", ""), "XDG_CONFIG_HOME": f"{casa}/.config",
            "XDG_CACHE_HOME": f"{casa}/.cache", "XDG_DATA_HOME": f"{casa}/.local/share",
            "XDG_STATE_HOME": f"{casa}/.local/state", "HF_HUB_CACHE": hf, "HF_HUB_DISABLE_TELEMETRY": "1",
            "DO_NOT_TRACK": "1", "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"}


def preparar_casa(base: str) -> None:
    """Carpetas del aislamiento y `autoDownloadUpdates: false`: sin ello `serve` descarga e instala solo cada versión
    nueva (`magnitude docs headless`), saltándose el mantenedor verificado. Un `config.json` ilegible no se pisa."""
    entorno = entorno_aislado(base, "")
    os.makedirs(entorno["TMPDIR"], exist_ok=True)
    config = os.path.join(entorno["HOME"], ".magnitude", "config.json")
    datos = {}
    if os.path.exists(config):
        with open(config, encoding="utf-8") as f:
            datos = json.load(f)
        if not isinstance(datos, dict):
            raise ValueError(f"{config} no es un objeto JSON")
    if datos.get("autoDownloadUpdates") is not False:
        util.guardar_json(config, {**datos, "autoDownloadUpdates": False})
