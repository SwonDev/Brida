"""El segundo equipo que comparte los modelos de este Mac, si la persona ha configurado uno.

La primera línea de `~/.config/modelos-locales/sincronizar-remoto` es su alias de SSH. Sin archivo, vacío o con un alias que no se podría pasar a `ssh`, no hay segundo equipo. Se lee en cada
llamada: la configuración puede cambiar con Brida abierta. Gemelo de `equipo_remoto.rs`.
"""
from __future__ import annotations

import os
import re

from . import idioma, rutas

CONFIG = os.path.join(rutas.H, ".config", "modelos-locales", "sincronizar-remoto")
_ALIAS = re.compile(rb"[A-Za-z0-9._][A-Za-z0-9._-]*\Z")
AQUI = "harnesses locales"


def nombre() -> str | None:
    """El alias configurado, o `None` si no hay segundo equipo."""
    try:
        with open(CONFIG, "rb") as archivo:
            alias = archivo.readline().strip()
    except OSError:
        return None
    return alias.decode("ascii") if _ALIAS.match(alias) else None


def nombre_visible() -> str:
    """Cómo se llama en pantalla: su alias o, sin configurar, un nombre genérico en el idioma de la orden."""
    return nombre() or idioma.texto("equipo_remoto")


def destinos() -> list[str]:
    """Hasta dónde llega un cambio del catálogo: los harnesses de aquí y, si lo hay, el segundo equipo."""
    remoto = nombre()
    return [AQUI, remoto] if remoto else [AQUI]
