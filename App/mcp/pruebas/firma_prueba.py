"""Firmante de prueba: hace de la app. La clave privada solo existe en memoria de cada prueba.

Usa las mismas operaciones de curva que el verificador de brida_mcp.firma; la firma se comprueba
contra los vectores de la RFC 8032 en test_firma.py.
"""

import hashlib
import os

from brida_mcp.firma import B, L, codificar, mensaje_decision, multiplicar

# El verbo de la CLI («aprobar») y el texto que firma la app («aprobada») no son lo mismo.
DECISION_DE_VERBO = {"aprobar": "aprobada", "cancelar": "cancelada"}


def _expandir(secreto: bytes) -> tuple[int, bytes]:
    digesto = hashlib.sha512(secreto).digest()
    escalar = int.from_bytes(digesto[:32], "little")
    escalar &= (1 << 254) - 8
    escalar |= 1 << 254
    return escalar, digesto[32:]


def clave_publica(secreto: bytes) -> bytes:
    escalar, _ = _expandir(secreto)
    return codificar(multiplicar(B, escalar))


def nuevo_par() -> tuple[bytes, bytes]:
    """Clave privada (solo de la prueba) y su clave pública."""
    secreto = os.urandom(32)
    return secreto, clave_publica(secreto)


def firmar(secreto: bytes, mensaje: bytes) -> bytes:
    escalar, prefijo = _expandir(secreto)
    publica = codificar(multiplicar(B, escalar))
    r = int.from_bytes(hashlib.sha512(prefijo + mensaje).digest(), "little") % L
    punto_r = codificar(multiplicar(B, r))
    k = int.from_bytes(hashlib.sha512(punto_r + publica + mensaje).digest(), "little") % L
    return punto_r + ((r + k * escalar) % L).to_bytes(32, "little")


def firmar_decision(secreto: bytes, cid: str, decision: str,
                    herramienta: str, huella: str, expira_ms: int) -> bytes:
    return firmar(secreto, mensaje_decision(cid, herramienta, huella, expira_ms, decision))


def firmar_pendiente(secreto: bytes, confirmaciones, cid: str, decision: str) -> bytes:
    """Hace de la app: firma la herramienta, la huella y la caducidad de la solicitud que se mostró.

    Leerlas del pendiente reproduce lo que ve el usuario; si un atacante las cambia después,
    la firma deja de verificar y el consumo la rechaza.
    """
    registro = confirmaciones.pendiente(cid)
    return firmar_decision(secreto, cid, decision, registro["herramienta"], registro["huella"],
                           registro["expira_ms"])
