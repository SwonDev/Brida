"""Versión que el MCP da a sus clientes: la de Brida, que el backend declara en un único archivo.

Dentro de la app el backend está en `Resources/backend`; en el repositorio, en `backend`. Este módulo
no importa nada del paquete: el empaquetado lo carga con el Python del sistema para compararla.
"""

from __future__ import annotations

from pathlib import Path


def version_brida(paquete: Path = Path(__file__).resolve().parent) -> str:
    for raiz in (paquete.parent, paquete.parents[2]):
        try:
            return (raiz / "backend/gestor_modelos/RELEASE_VERSION").read_text("utf-8").strip()
        except OSError:
            continue
    return "desconocida"


VERSION = version_brida()
