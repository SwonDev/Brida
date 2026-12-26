"""Redacción de secretos: nada sensible llega a la auditoría ni al modelo."""

import re
from typing import Any

MARCA = "[REDACTADO]"
LIMITE_CADENA = 500

_CLAVE_SENSIBLE = re.compile(
    r"token|secret|secreto|clave|password|passwd|contrase|credencial|api[_-]?key"
    r"|authorization|cookie|session|sesion",
    re.IGNORECASE,
)
_VALOR_SENSIBLE = re.compile(r"hf_[A-Za-z0-9]{16,}|sk-[A-Za-z0-9_-]{16,}|gh[a-z]_[A-Za-z0-9]{16,}"
                             r"|github_pat_[A-Za-z0-9_]{16,}")
# Usuario y contraseña dentro de una dirección, como los de un proxy.
_CREDENCIAL_URL = re.compile(r"://[^/\s@]+@")


def sin_credenciales(texto: str) -> str:
    """El texto entero, con las credenciales tapadas."""
    return _CREDENCIAL_URL.sub(f"://{MARCA}@", _VALOR_SENSIBLE.sub(MARCA, texto))


def redactar(valor: Any, limite: int = LIMITE_CADENA) -> Any:
    """Copia de `valor` sin credenciales y con las cadenas de más de `limite` caracteres acotadas."""
    if isinstance(valor, dict):
        return {clave: MARCA if _CLAVE_SENSIBLE.search(str(clave)) else redactar(v, limite)
                for clave, v in valor.items()}
    if isinstance(valor, list):
        return [redactar(v, limite) for v in valor]
    if isinstance(valor, str):
        limpio = sin_credenciales(valor)
        return limpio if len(limpio) <= limite else limpio[:limite] + "…"
    return valor
