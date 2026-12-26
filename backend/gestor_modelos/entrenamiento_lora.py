"""Fachada pública compatible del entrenamiento LoRA de difusión."""
from __future__ import annotations

import sys
import types

from . import entrenamiento_lora_registro as _registro


class _FachadaEntrenamientoLoRA(types.ModuleType):
    """Mantiene los imports y los puntos de parcheo públicos sobre el registro único."""

    def __getattr__(self, nombre: str):
        return getattr(_registro, nombre)

    def __setattr__(self, nombre: str, valor) -> None:
        if nombre.startswith("__") and nombre.endswith("__"):
            super().__setattr__(nombre, valor)
        else:
            setattr(_registro, nombre, valor)

    def __delattr__(self, nombre: str) -> None:
        if nombre.startswith("__") and nombre.endswith("__"):
            super().__delattr__(nombre)
        else:
            delattr(_registro, nombre)


def __dir__() -> list[str]:
    return sorted(set(globals()) | set(dir(_registro)))


types.ModuleType.__setattr__(sys.modules[__name__], "__class__", _FachadaEntrenamientoLoRA)

if __name__ == "__main__":
    sys.exit(_registro.main(sys.argv[1:], sys.stdin))
