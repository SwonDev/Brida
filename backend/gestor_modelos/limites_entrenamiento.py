"""Topes del entrenamiento LoRA: los mismos en el esquema del catálogo, la orden del CLI y la app."""
from __future__ import annotations

LIMITES = {
    "steps": (1, 100_000),
    "epochs": (1, 1_000),
    "save_frequency": (1, 100_000),
}
PREDETERMINADOS = {"steps": 200, "epochs": 4, "save_frequency": 25}
