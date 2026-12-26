"""Saneado de textos externos antes de que lleguen al modelo o a la persona."""

from __future__ import annotations

import math
import re
import unicodedata
from typing import Any

from .redaccion import sin_credenciales

_CARPETA_PERSONAL = re.compile(r"/Users/[^/\s]+")
SIN_RECORTE = 1_000_000   # más de lo que se lee de una orden


def sanear_texto(valor: object, limite: int) -> str:
    """Texto de origen externo: sin caracteres de control ni de formato, espacios colapsados, redactado.

    La carpeta personal se abrevia con `~`: lleva el nombre de la cuenta y al modelo no le hace falta.
    """
    visible = "".join(" " if c.isspace() else c for c in str(valor)
                      if c.isspace() or unicodedata.category(c)[0] != "C")
    compacto = " ".join(visible.split())
    return sin_credenciales(_CARPETA_PERSONAL.sub("~", compacto))[:limite]


def sanear_parrafos(valor: object) -> str:
    """Un texto largo saneado línea a línea, sin recortar: conserva sus párrafos."""
    lineas = (sanear_texto(linea, SIN_RECORTE) for linea in str(valor).split("\n"))
    return "\n".join(lineas).strip("\n")


def valor_saneado(valor: Any, limite: int) -> Any:
    if valor is None or isinstance(valor, bool):
        return valor
    if isinstance(valor, float) and not math.isfinite(valor):
        return None
    if isinstance(valor, (int, float)):
        return valor
    return sanear_texto(valor, limite)
