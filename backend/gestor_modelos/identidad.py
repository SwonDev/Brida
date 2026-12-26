"""Cómo se llama esta Brida y cómo se llamó antes.

El identificador sale del paquete que lleva dentro este código: `empaquetar.sh` lo sella en el Info.plist
(`BridaIdentificador`). Fuera de un paquete vale el del proyecto. Es el mismo que calculan `IdentidadBrida` en la app
y `identidad.rs` en Rust.

`nombres_anteriores.json` guarda los nombres con los que una instalación antigua dejó cosas en el Mac. Solo sirve para
encontrarlas y mudarlas: el archivo no se publica y, sin él, no hay ningún nombre anterior.
"""
from __future__ import annotations

import functools
import json
import os
import re

POR_OMISION = "dev.swon.brida"
CLAVE_PLIST = "BridaIdentificador"
VARIABLE_ANTERIORES = "BRIDA_NOMBRES_ANTERIORES"
_VALIDO = re.compile(r"[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+")


def app_contenedora() -> str | None:
    """La Brida.app que lleva dentro este código, o None si se ejecuta desde el repositorio u otra carpeta."""
    partes = os.path.realpath(__file__).rsplit("/Contents/Resources/backend/gestor_modelos/", 1)
    return partes[0] if len(partes) == 2 and partes[0].endswith(".app") else None


def identificadores(app: str | None) -> tuple[str, ...]:
    """El identificador base sellado en `app` y, si es otro (una copia de pruebas), el del propio paquete."""
    if not app:
        return (POR_OMISION,)
    import plistlib
    try:
        with open(os.path.join(app, "Contents", "Info.plist"), "rb") as archivo:
            info = plistlib.load(archivo)
    except (OSError, ValueError, plistlib.InvalidFileException):
        return (POR_OMISION,)
    declarados = [info.get(clave) for clave in (CLAVE_PLIST, "CFBundleIdentifier")] if isinstance(info, dict) else []
    validos = [ident for ident in declarados if isinstance(ident, str) and _VALIDO.fullmatch(ident)]
    return tuple(dict.fromkeys(validos)) or (POR_OMISION,)


def identificador(app: str | None) -> str:
    """El identificador base de `app`; el del proyecto si no hay paquete."""
    return identificadores(app)[0]


@functools.cache
def _anteriores() -> dict:
    ruta = os.environ.get(VARIABLE_ANTERIORES) or os.path.join(os.path.dirname(os.path.abspath(__file__)),
                                                               "nombres_anteriores.json")
    try:
        with open(ruta, encoding="utf-8") as archivo:
            datos = json.load(archivo)
    except (OSError, ValueError):
        return {}
    return datos if isinstance(datos, dict) else {}


def anterior(clave: str) -> str | None:
    """El nombre que tuvo `clave` en las versiones anteriores, o None si nunca tuvo otro."""
    valor = _anteriores().get(clave)
    return valor if isinstance(valor, str) and valor else None


def anteriores(clave: str) -> tuple[str, ...]:
    valor = _anteriores().get(clave)
    return tuple(v for v in valor if isinstance(v, str) and v) if isinstance(valor, list) else ()
