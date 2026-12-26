"""Operación compartida para resolver páginas oficiales de licencias.

Solo admite identificadores de recurso, nunca URL ni credenciales. Así ninguna
consulta puede transportar parámetros firmados al backend ni a su registro.
"""
from __future__ import annotations

import re

RECURSO_HF = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,95}/[A-Za-z0-9][A-Za-z0-9._-]{0,95}$")
RECURSO_CIVITAI = re.compile(r"^[1-9][0-9]{0,11}$")


def abrir(proveedor: str, recurso: str) -> dict:
    """Devuelve un destino HTTPS canónico, sin token, query ni URL aportada por quien llama."""
    if not isinstance(proveedor, str) or not isinstance(recurso, str):
        return _fallo("proveedor y recurso deben ser texto")
    recurso = recurso.strip()
    if proveedor == "huggingface" and RECURSO_HF.fullmatch(recurso) and ".." not in recurso:
        destino = f"https://huggingface.co/{recurso}"
    elif proveedor == "civitai" and RECURSO_CIVITAI.fullmatch(recurso):
        destino = f"https://civitai.com/models/{recurso}"
    else:
        return _fallo("proveedor o identificador de recurso no admitido")
    return {"version_contrato": 1, "estado": "ok", "proveedor": proveedor,
            "recurso": recurso, "url": destino, "error": None}


def _fallo(mensaje: str) -> dict:
    return {"version_contrato": 1, "estado": "error",
            "error": {"codigo": "entrada", "mensaje": mensaje}}
