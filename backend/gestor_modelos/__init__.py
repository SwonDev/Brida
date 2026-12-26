"""Gestor de modelos locales v2: piezas comunes del menú, el vigilante, las descargas y las altas.

Al importarlo solo hace falta la biblioteca estándar: los módulos que usan las bibliotecas que viajan con la app
(`huggingface_hub`, `pypdfium2`…) las cargan cuando las necesitan.
"""
from __future__ import annotations

import sys as _sys

# `motores_prueba` vive dentro del paquete, pero media instalación lo importa por
# su nombre de nivel superior (`import motores_prueba`) porque antes era un
# hermano del paquete. Al importar el paquete se registra ese
# alias si no hay uno real: es el mismo objeto, así que los dobles de las
# pruebas y los parches por nombre siguen alcanzando al módulo que usa `alta`.
# Sin esto, una copia del paquete en otro HOME no encontraba el probador.
if "motores_prueba" not in _sys.modules:
    try:
        from . import motores_prueba as _motores_prueba
    except ImportError:  # pragma: no cover - solo si la instalación está incompleta
        pass
    else:
        _sys.modules.setdefault("motores_prueba", _motores_prueba)
