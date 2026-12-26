"""Señal de refresco para el panel nativo de la barra.

El panel (App/BarraBrida) vigila la carpeta del estado (la que resuelve `rutas.ESTADO`, la misma que
publica esta señal) con eventos del sistema de archivos y hace además una pasada cada 15 s como red de seguridad.
Publicar `refresco-panel` con reemplazo atómico cambia una entrada del directorio y
el vigilante relee el estado en cuanto acaba la operación; una reescritura en el
sitio no produce ese evento.
"""
from __future__ import annotations

import time

from . import rutas, util

MARCA = "refresco-panel"


def avisar(origen: str = "") -> str | None:
    """Publica la marca de refresco. Devuelve su ruta, o None si no se pudo escribir.

    Es una señal, no una orden: un fallo de disco no debe tumbar la operación que la
    llama. El panel tiene la pasada de 15 s como red de seguridad.
    """
    destino = rutas.estado(MARCA)
    try:
        util.guardar_json(destino, {"refresco": round(time.time(), 3), "origen": str(origen or "")[:80]})
    except OSError:
        return None
    return destino
