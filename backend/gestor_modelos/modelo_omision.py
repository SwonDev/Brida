"""Qué modelo se usa cuando la persona no ha elegido ninguno: sale del catálogo de lo instalado, nunca de un nombre fijo.

Gana el de más peso, que es el más capaz de los que se instalaron porque caben en este Mac; a igual peso, el primero por
id. Sin modelos no hay ninguno: quien pregunta no debe inventarlo. Gemelo de `modelo_omision.rs`.
"""
from __future__ import annotations

from collections.abc import Mapping


def _peso(spec: dict) -> float:
    v = spec.get("pesos_gib")
    return float(v) if isinstance(v, (int, float)) and not isinstance(v, bool) else 0.0


def ordenados(catalogo: Mapping[str, dict], *, vision: bool = False) -> list[str]:
    """Los ids de `catalogo`, el preferido primero; con `vision`, solo los que ven imágenes."""
    return [ident for _, ident in sorted(
        (-_peso(spec), ident) for ident, spec in catalogo.items()
        if isinstance(spec, dict) and not spec.get("ambiguo") and (spec.get("vision") or not vision))]


def elegir(catalogo: Mapping[str, dict], *, vision: bool = False) -> str | None:
    """El id del modelo por omisión de `catalogo`; con `vision`, solo entre los que ven imágenes."""
    return next(iter(ordenados(catalogo, vision=vision)), None)


def instalado(*, vision: bool = False) -> str | None:
    """Lo mismo sobre el catálogo publicado en este Mac."""
    from . import rutas, util
    datos = util.leer_json(rutas.CATALOGO, {})
    modelos = datos.get("modelos", datos) if isinstance(datos, dict) else {}
    return elegir(modelos, vision=vision) if isinstance(modelos, dict) else None
