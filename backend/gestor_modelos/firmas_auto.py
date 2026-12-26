"""Confirmación firmada de las tareas automáticas con la clave de operador (`gestor-operador`).

Los caminos automáticos (autopiloto, reinstalación automática de motores, vigilancia, entrenamiento LoRA)
confirman con la clave de operador: nunca se pide al usuario una confirmación que no puede dar. La
firma se produce justo antes del efecto, con la preparación ya revalidada; si el firmador falta o
rechaza, `ErrorFirmaAuto` termina el trabajo con un motivo claro y el camino reintenta en la
siguiente pasada.
"""

from __future__ import annotations

import json
import os
import subprocess

from . import rutas

RUTA_FIRMANDO_OPERADOR = os.path.join("~", ".local", "libexec", "gestor-modelos", "gestor-operador")


class ErrorFirmaAuto(RuntimeError):
    """El firmador de operador no está disponible, no tiene clave o rechazó la firma."""


def disponible() -> bool:
    binario = os.path.expanduser(RUTA_FIRMANDO_OPERADOR)
    return os.path.isfile(binario) and rutas.permiso_ruta(binario, os.X_OK, archivo=True) == rutas.SI


def firmar(accion: str, huella: str) -> dict:
    """Firma `accion` y `huella` con la clave de operador (`gestor-operador firmar`). Lanza
    `ErrorFirmaAuto` con motivo claro; el llamador no ejecuta el efecto sin firma."""
    if not huella:
        raise ErrorFirmaAuto("la huella está vacía; sin huella no hay nada que firmar")
    if not disponible():
        raise ErrorFirmaAuto("el firmador de operador no está disponible en este Mac")
    binario = os.path.expanduser(RUTA_FIRMANDO_OPERADOR)
    try:
        r = subprocess.run([binario, "firmar"], input=json.dumps({"accion": accion, "huella": huella}),
                           capture_output=True, text=True, timeout=30)
    except (OSError, subprocess.SubprocessError) as e:
        raise ErrorFirmaAuto(f"no se pudo firmar con el firmador de operador: {e}") from e
    if r.returncode != 0:
        raise ErrorFirmaAuto("el firmador de operador rechazó la firma")
    try:
        firma = json.loads(r.stdout)
    except ValueError:
        raise ErrorFirmaAuto("el firmador de operador no devolvió una firma válida") from None
    if not isinstance(firma, dict):
        raise ErrorFirmaAuto("el firmador de operador no devolvió una firma válida")
    return firma
