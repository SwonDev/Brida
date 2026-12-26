"""Si macOS deja abrir una carpeta protegida (Documentos, Descargas, los datos de otras apps…), sin que lo pregunte.

Abrir una de esas carpetas sin permiso enseña un aviso del sistema y deja a quien la abre esperando la respuesta, que puede no
llegar nunca. Aquí se mira antes, y lo que no está permitido cuenta como lo que ya se ha denegado. macOS solo ofrece esta consulta
en una biblioteca privada: si algún día falta, no se abre ninguna.
"""
from __future__ import annotations

import ctypes
import os
import threading
import time

_TCC = "/System/Library/PrivateFrameworks/TCC.framework/TCC"
_COREFOUNDATION = "/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation"
_UTF8 = 0x08000100
_CONCEDIDO = 0
_TODO = "kTCCServiceSystemPolicyAllFiles"
_DATOS_DE_APPS = "kTCCServiceSystemPolicyAppData"
_EN_LA_NUBE = "kTCCServiceFileProviderDomain"
# Carpeta de la casa → el permiso que pide.
_PROTEGIDAS = {
    "Desktop": "kTCCServiceSystemPolicyDesktopFolder", "Documents": "kTCCServiceSystemPolicyDocumentsFolder",
    "Downloads": "kTCCServiceSystemPolicyDownloadsFolder", "Library/Containers": _DATOS_DE_APPS,
    "Library/Group Containers": _DATOS_DE_APPS, "Library/Mobile Documents": _EN_LA_NUBE, "Library/CloudStorage": _EN_LA_NUBE,
}
_VIGENCIA_S = 5   # la persona puede darlo mientras se mira
_vistos: dict[str, tuple[float, bool]] = {}
_cerrojo = threading.Lock()


def _consultar(servicio: str) -> bool:
    try:
        cf, tcc = ctypes.CDLL(_COREFOUNDATION), ctypes.CDLL(_TCC)
        cf.CFStringCreateWithCString.restype = ctypes.c_void_p
        cf.CFStringCreateWithCString.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_uint32]
        cf.CFRelease.argtypes = [ctypes.c_void_p]
        tcc.TCCAccessPreflight.restype = ctypes.c_int
        tcc.TCCAccessPreflight.argtypes = [ctypes.c_void_p, ctypes.c_void_p]
        nombre = cf.CFStringCreateWithCString(None, servicio.encode(), _UTF8)
        try:
            return tcc.TCCAccessPreflight(nombre, None) == _CONCEDIDO
        finally:
            cf.CFRelease(nombre)
    except (OSError, AttributeError):
        return False


def _concedido(servicio: str) -> bool:
    with _cerrojo:
        visto = _vistos.get(servicio)
        if visto is None or time.monotonic() - visto[0] > _VIGENCIA_S:
            visto = _vistos[servicio] = (time.monotonic(), _consultar(servicio))
        return visto[1]


def _protegidas() -> list[tuple[str, str]]:
    casa = os.path.realpath(os.path.expanduser("~"))
    return [(os.path.join(casa, carpeta).casefold() + os.sep, servicio) for carpeta, servicio in _PROTEGIDAS.items()]


def deja_abrir(ruta: str, *, sin_enlaces: bool = False) -> bool:
    """Si se puede listar esa carpeta o leer ese archivo sin que macOS pregunte. Mirar si algo existe no pide permiso.
    `sin_enlaces`: la ruta ya está resuelta."""
    real = (ruta if sin_enlaces else os.path.realpath(ruta)).casefold() + os.sep
    servicio = next((s for base, s in _protegidas() if real.startswith(base)), None)
    return servicio is None or _concedido(_TODO) or _concedido(servicio)
