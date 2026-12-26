"""Sustitución única de la detección del volumen real de datos para las pruebas.

Las pruebas que registran firmas o ejercitan el ancla resuelven la raíz de ranuras con `rutas.nvme_real()`, que
sondea el volumen real del sistema. Sin sustitución, esa detección se ejecuta dentro de la prueba (acceso al
hardware). Este módulo concentra la sustitución en un único punto: las pruebas la llaman en su `setUp` y la
detección queda reemplazada por un volumen simulado que nunca es `/Volumes`.
"""
from __future__ import annotations

import os
import shutil
import tempfile
from unittest import mock

from gestor_modelos import rutas


def volumen_simulado(prueba) -> str:
    """Crea un volumen simulado bajo el sandbox de la prueba (y registra su limpieza) y devuelve su ruta `AI`.

    El volumen nunca es `/Volumes`: vive en un directorio temporal propio dentro de `GESTOR_PRUEBA`. Sirve para
    `sustituir_deteccion`."""
    base = tempfile.mkdtemp(prefix="nvme-simulado-", dir=os.environ.get("GESTOR_PRUEBA") or tempfile.gettempdir())
    prueba.addCleanup(shutil.rmtree, base, True)
    return os.path.join(base, "AI")


def sustituir_deteccion(prueba, nvme: str) -> None:
    """Sustituye la detección del volumen real (`rutas.nvme_real`) por `nvme`, un volumen simulado, y reinicia su
    caché: la resolución ocurre al usarla, no al importar. `prueba` es el `TestCase`; los parches se revierten solos
    al terminar la prueba. El volumen simulado nunca es `/Volumes`."""
    for nombre, valor in (("_NVME_REAL_PRUEBA", None), ("_detectar_nvme_real", lambda: nvme)):
        parche = mock.patch.object(rutas, nombre, valor)
        parche.start()
        prueba.addCleanup(parche.stop)