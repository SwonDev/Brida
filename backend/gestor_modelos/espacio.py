"""Comprobación de espacio en el volumen que recibirá una descarga."""
from __future__ import annotations

import math
import os
import shutil

from . import cantidades

GIB = 1024**3
MARGEN_GIB = 20
FACTOR = 1.1


def _directorio_existente(ruta: str) -> str:
    actual = os.path.abspath(os.path.expanduser(ruta))
    if os.path.isfile(actual):
        actual = os.path.dirname(actual)
    while not os.path.isdir(actual):
        padre = os.path.dirname(actual)
        if padre == actual:
            raise OSError("no se encuentra el volumen de destino")
        actual = padre
    return actual


def requerido_bytes(bytes_pendientes: int, *, margen_gib: int = MARGEN_GIB,
                    factor: float = FACTOR) -> int:
    """Bytes que deben quedar libres para dejar entrar `bytes_pendientes`, con el margen de siempre.

    Es la misma cuenta que aplica `comprobar`, expuesta para quien necesita decidir (admisión) sin lanzar ni
    capturar una excepción.
    """
    if not isinstance(bytes_pendientes, int) or isinstance(bytes_pendientes, bool) or bytes_pendientes < 0:
        raise ValueError("los bytes pendientes deben ser un entero no negativo")
    if not isinstance(margen_gib, int) or isinstance(margen_gib, bool) or margen_gib < 0 \
            or not isinstance(factor, (int, float)) or isinstance(factor, bool) \
            or not math.isfinite(float(factor)) or factor < 1:
        raise ValueError("margen o factor de espacio no válido")
    return math.ceil(bytes_pendientes * factor) + margen_gib * GIB


def comprobar(destino: str, bytes_pendientes: int, *, margen_gib: int = MARGEN_GIB,
              factor: float = FACTOR, libre: int | None = None) -> dict:
    """Exige espacio en el volumen de `destino`; no presupone que todos los destinos estén en la biblioteca."""
    necesario = requerido_bytes(bytes_pendientes, margen_gib=margen_gib, factor=factor)
    carpeta = _directorio_existente(destino)
    disponible = int(libre) if libre is not None else shutil.disk_usage(carpeta).free
    if disponible < necesario:
        raise RuntimeError(f"no hay espacio suficiente en el volumen de destino: hacen falta "
                           f"{cantidades.disco(necesario)} y quedan {cantidades.disco(disponible)}")
    return {"disponible_bytes": disponible, "necesario_bytes": necesario, "destino": carpeta}
