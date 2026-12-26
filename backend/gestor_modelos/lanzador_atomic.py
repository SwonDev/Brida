"""Arranque de las versiones estables de Atomic Engine (motor `strata-poly`).

El programa de la release habla por su entrada y su salida estándar con identificadores de tokens. La API de OpenAI
la pone `terminal/serve/server.py`, que el instalador trae del mismo commit que el programa (`origen.servidor`).

Este archivo es a la vez la orden de arranque y el proceso: crea en su sesión el tokenizador, que sale del propio
GGUF, y la configuración del servidor, y después se sustituye por él. Así preparar la orden no escribe nada.

Quien conserva la compilación anterior, un `llama-server`, sigue arrancando con las opciones de llama.cpp: el
binario de su modelo decide. Las opciones extra del catálogo son de `llama-server` y aquí no se usan.
"""
from __future__ import annotations

import argparse
import json
import os
import re
import shutil
import subprocess
import sys

MOTOR = "atomic"
PROGRAMA = "strata-poly"
HOST_LOCAL = "127.0.0.1"
IDENT = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]{0,127}\Z")
PUERTO_MINIMO, PUERTO_MAXIMO = 1024, 65535
CONTEXTO = 8192   # el del propio motor
# Lista blanca: ninguna clave ni token del usuario llega al servidor.
VARIABLES_FIJAS = {"PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "C.UTF-8", "PYTHONDONTWRITEBYTECODE": "1",
                   "PYTHONNOUSERSITE": "1"}
SUBDIRS_SESION = {"HOME": "home", "TMPDIR": "tmp", "XDG_CACHE_HOME": "cache", "XDG_CONFIG_HOME": "config",
                  "XDG_STATE_HOME": "estado", "XDG_DATA_HOME": "datos"}


def binario_de(spec: dict) -> str | None:
    """El ejecutable de un modelo: el de una prueba, el suyo o, si no declara ninguno, el activo del registro."""
    from . import motores

    propio = spec.get("binario_forzado") or spec.get("binario")
    return os.path.expanduser(propio) if propio else motores.binario_activo(MOTOR)


def es_estable(binario: str | None) -> bool:
    return os.path.basename(binario or "") == PROGRAMA


def entorno_servidor(sesion: str | None = None) -> dict[str, str]:
    """Entorno del servidor: lista blanca, con HOME, temporales y cachés junto al motor."""
    if sesion is None:
        from . import motores

        sesion = os.path.join(motores.carpeta(MOTOR), "sesion")
    env = dict(VARIABLES_FIJAS)
    for clave, sub in SUBDIRS_SESION.items():
        env[clave] = os.path.join(sesion, sub)
        os.makedirs(env[clave], mode=0o700, exist_ok=True)
    return env


def comando(spec: dict, ident: str, puerto: int) -> list[str]:
    """Orden de arranque de `ident` en `puerto`, solo en loopback."""
    from . import motores
    from .almacenamiento_config import inaccesible

    if not IDENT.fullmatch(ident or ""):
        raise ValueError(f"identificador de modelo no válido: {ident!r}")
    if not isinstance(puerto, int) or not PUERTO_MINIMO <= puerto <= PUERTO_MAXIMO:
        raise ValueError(f"puerto fuera de rango: {puerto!r}")
    binario = os.path.realpath(binario_de(spec) or "")
    if not binario.startswith(os.path.realpath(motores.carpeta(MOTOR)) + os.sep):
        raise RuntimeError("Atomic Engine no está en su almacenamiento de motores; no se arranca")
    pesos = os.path.expanduser(str(spec.get("pesos") or spec.get("ruta") or ""))
    if pesos and inaccesible(pesos):
        raise RuntimeError(f"los pesos de {ident} están en un almacenamiento que no responde; no se arranca")
    if not os.path.isfile(pesos):
        raise RuntimeError(f"faltan los pesos de {ident} en {pesos or '(sin ruta)'}")
    return orden(binario, pesos, ident, puerto, int(spec.get("contexto") or CONTEXTO),
                 os.path.join(motores.carpeta(MOTOR), "sesion"))


def orden(binario: str, pesos: str, ident: str, puerto: int, contexto: int, sesion: str) -> list[str]:
    """La misma orden para el gestor y para la prueba de una versión que aún no está activa."""
    from . import rutas

    return [rutas.PYTHON_CONTROL, "-I", "-B", os.path.abspath(__file__), "--binario", binario, "--pesos", pesos,
            "--ident", ident, "--puerto", str(puerto), "--contexto", str(contexto), "--sesion", sesion]


def preparar(binario: str, pesos: str, ident: str, contexto: int, trabajo: str,
             entorno: dict[str, str]) -> tuple[list[str], str]:
    """Crea en `trabajo` el tokenizador y la configuración; devuelve la orden del servidor sin su puerto y su carpeta.
    """
    version = os.path.dirname(binario)
    terminal = os.path.join(version, "servidor", "terminal")
    python = os.path.join(version, ".venv", "bin", "python")
    shutil.rmtree(trabajo, ignore_errors=True)
    os.makedirs(trabajo, mode=0o700)
    paquete = os.path.join(trabajo, "modelo")
    r = subprocess.run([python, "-I", os.path.join(terminal, "tools", "strata_tokenizer.py"), "--gguf", pesos,
                        "--out", paquete], capture_output=True, text=True, timeout=300, cwd=trabajo,
                       env=entorno, stdin=subprocess.DEVNULL)
    if r.returncode != 0:
        raise RuntimeError(f"Atomic Engine no pudo leer el tokenizador de {ident}: "
                           f"{(r.stderr or r.stdout).strip()[-300:]}")
    config = os.path.join(trabajo, "servidor.json")
    with open(config, "w", encoding="utf-8") as f:
        json.dump({"exe": binario, "args": ["--model", pesos, "--max-context", str(contexto), "--no-draft"],
                   "cwd": terminal, "tokenizer": os.path.join(paquete, "tokenizer"), "model_name": ident,
                   # Su registro apunta los tokens de cada petición, que se pueden volver a leer como texto.
                   "log": "", "port": 0}, f)
    return [python, "-I", os.path.join(terminal, "serve", "server.py"), "--engine", "strata", "--config", config,
            "--host", HOST_LOCAL, "--offline",
            *([] if entorno.get("STRATA_API_KEY") else ["--no-api-key"])], terminal


def main(argv: list[str]) -> int:
    p = argparse.ArgumentParser(allow_abbrev=False)
    for opcion in ("--binario", "--pesos", "--ident", "--sesion"):
        p.add_argument(opcion, required=True)
    p.add_argument("--puerto", type=int, required=True)
    p.add_argument("--contexto", type=int, default=CONTEXTO)
    a = p.parse_args(argv)
    # Una carpeta por puerto: dos servidores a la vez no comparten tokenizador ni configuración.
    trabajo = os.path.join(a.sesion, "servir", str(a.puerto))
    try:
        servidor, carpeta = preparar(a.binario, a.pesos, a.ident, a.contexto, trabajo, dict(os.environ))
    except (OSError, RuntimeError, subprocess.TimeoutExpired) as e:
        print(e, file=sys.stderr)
        return 1
    os.chdir(carpeta)
    os.execv(servidor[0], [*servidor, "--port", str(a.puerto)])


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
