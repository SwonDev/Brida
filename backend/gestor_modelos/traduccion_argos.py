"""Adaptador real de Argos Translate para Brida.

El gestor guarda cada paquete como carpeta extraída bajo la raíz de traducción de Brida.
Argos, en cambio, solo traduce con paquetes que ve en `ARGOS_PACKAGES_DIR`, y nada más
importarlo crea `~/.local/share/argos-translate`, `~/.config/argos-translate` y su caché.
Por eso el adaptador NO importa Argos en el proceso del gestor: lanza un subproceso con
un entorno propio en el que

  · `ARGOS_PACKAGES_DIR` es la carpeta que el gestor le pasa (el activo, o el staging en
    el humo, y en ambos casos SOLO ese paquete es visible);
  · HOME, XDG y las cachés (`motores.entorno_aislado`) viven en una carpeta de Brida junto
    a los paquetes: no se escribe nada bajo el HOME real.

Sin red de verdad: Argos 1.11.0 segmenta frases con Stanza, cuyo `Pipeline` consulta
`resources_1.10.0.json` en GitHub y descarga modelos de Hugging Face en cada uso (parámetro
`download_method`, sin variable de entorno equivalente). El guion lo fija a `None`
—documentado por Stanza: solo se usan los archivos locales— y los recursos válidos los instala
el gestor dentro de `stanza/` del paquete con la descarga consentida (ver `traduccion.py`).

El intérprete se resuelve, por orden, con el argumento `python`, la variable
`BRIDA_ARGOS_PYTHON` y el entorno dedicado `runtimes-dedicados/argos`. Sin ninguno de
los tres, falla cerrado con `runtime-no-instalado`: jamás cae a un Argos global del sistema.
"""

from __future__ import annotations

import json
import os
import shlex
import subprocess
import tempfile

from . import motores, rutas
from .traduccion import FalloRuntime, RuntimeNoInstalado

TIMEOUT = 300
PERFIL_SIN_RED = "(version 1)(allow default)(deny network*)"
# Se ejecuta en el subproceso. Escribe el resultado en un archivo para que las trazas de
# Argos (que van a stdout) no se mezclen con el contrato.
GUION = r'''
import json, sys

salida, texto, origen, destino = sys.argv[1:5]
try:
    import stanza
    original = stanza.Pipeline.__init__

    def sin_descargas(self, *args, **kwargs):
        kwargs["download_method"] = None
        original(self, *args, **kwargs)

    stanza.Pipeline.__init__ = sin_descargas
    from argostranslate import translate
    resultado = {"ok": True, "texto": str(translate.translate(texto, origen, destino))}
except Exception as e:  # noqa: BLE001 - el fallo se devuelve tipado al gestor
    resultado = {"ok": False, "error": f"{type(e).__name__}: {e}"}
with open(salida, "w", encoding="utf-8") as f:
    json.dump(resultado, f)
'''


class Adaptador:
    """Traduce con un Argos en subproceso; los paquetes y sus datos son de Brida."""

    def __init__(self, python: str | None = None):
        self.python = python

    def interprete(self) -> str:
        dedicado = os.path.join(rutas.RUNTIMES_DEDICADOS, "argos", "bin", "python3")
        for elegido in (self.python, os.environ.get("BRIDA_ARGOS_PYTHON"), dedicado):
            if elegido and rutas.permiso_ruta(elegido, os.X_OK, archivo=True) == rutas.SI:
                return elegido
        raise RuntimeNoInstalado(
            f"Argos Translate no está instalado: falta el entorno dedicado en {dedicado} "
            "(o BRIDA_ARGOS_PYTHON); instálalo con «argos-entorno instalar»"
        )

    def traducir(self, texto, origen, destino, paquetes=None) -> str:
        if not paquetes:
            raise RuntimeNoInstalado("el adaptador necesita la carpeta de paquetes de Brida")
        # Los datos de Argos viven junto a los paquetes (`<raíz>/paquetes` o `<staging>/humo/packages`).
        entorno = {
            **motores.entorno_aislado(os.path.join(os.path.dirname(os.path.abspath(paquetes)), ".argos")),
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin",
            "LANG": "C.UTF-8",
            "LC_ALL": "C.UTF-8",
            "PYTHONDONTWRITEBYTECODE": "1",
            "PYTHONNOUSERSITE": "1",
            "ARGOS_PACKAGES_DIR": os.path.abspath(paquetes),
            "ARGOS_DEVICE_TYPE": "cpu",
        }
        with tempfile.TemporaryDirectory(dir=entorno["TMPDIR"], prefix="argos-") as temporal:
            salida = os.path.join(temporal, "salida.json")
            orden = [self.interprete(), "-I", "-c", GUION, salida, texto, origen, destino]
            try:
                r = subprocess.run(orden, capture_output=True, text=True, timeout=TIMEOUT, env=entorno, cwd=temporal)
            except (subprocess.TimeoutExpired, OSError) as e:
                raise FalloRuntime(f"Argos no se ejecutó (límite {TIMEOUT} s): {e}") from e
            if not os.path.isfile(salida):
                raise FalloRuntime(f"Argos terminó sin resultado (código {r.returncode}): "
                                   f"{(r.stderr or r.stdout or '').strip()[-400:]}")
            with open(salida, encoding="utf-8") as f:
                datos = json.load(f)
        if not datos.get("ok"):
            raise FalloRuntime(str(datos.get("error") or "Argos no pudo traducir"))
        return str(datos.get("texto") or "")


def interprete_sin_red(python: str, carpeta: str) -> str:
    """Script que lanza `python` con la red denegada por el sistema (`sandbox-exec`): prueba y humo de activación."""
    script = os.path.join(carpeta, "python-sin-red")
    with open(script, "w", encoding="utf-8") as f:
        f.write(f"#!/bin/sh\nexec /usr/bin/sandbox-exec -p {shlex.quote(PERFIL_SIN_RED)} {shlex.quote(python)} \"$@\"\n")
    os.chmod(script, 0o755)
    return script
