"""Las copias de los mantenedores que dejó una Brida anterior en `~/.local/bin` pasan a ser un enlace a los de la app.

Aquellas copias usan otro candado que las de la app, así que las dos pueden trabajar a la vez sobre las mismas carpetas, y
no conocen lo que se ha arreglado después. Quien las llama por esa ruta (un guion de la persona, omp, mcode) no tiene que
cambiar nada. La copia se guarda aparte; si la persona la repone, se queda la suya."""
from __future__ import annotations

import contextlib
import hashlib
import os
import re
import shutil

from . import rutas, util

# Con lo que empiezan todas las versiones que se copiaron: un guion de la persona con el mismo nombre no se toca.
CABECERAS = {
    "runtimes-locales": re.compile(rb'#![^\n]*\n"""Mantiene al d\S+ los runtimes de modelos locales'),
    "qwegn-actualizar": re.compile(rb'#![^\n]*\n"""Mantiene Qwegn \(qwegnai/qwegn\)'),
    "strata-actualizar": re.compile(rb'#![^\n]*\n"""Mantiene Strata \(Niko1221/Strata\)'),
}
_MAX_BYTES = 4 * 1024 * 1024


def _ruta(orden: str) -> str:
    return os.path.join(rutas.H, ".local", "bin", orden)


def _carpeta() -> str:
    return os.path.join(os.path.dirname(rutas.PARADAS_DELIBERADAS), "ordenes-anteriores")


def _relevadas() -> str:
    return os.path.join(_carpeta(), "relevadas.json")


def _copia(orden: str) -> bytes | None:
    """La orden de Brida copiada en esa ruta; None si hay un enlace, un programa de la persona o nada."""
    ruta = _ruta(orden)
    if os.path.islink(ruta) or not os.path.isfile(ruta) or os.path.getsize(ruta) > _MAX_BYTES:
        return None
    with open(ruta, "rb") as archivo:
        contenido = archivo.read()
    return contenido if CABECERAS[orden].match(contenido) else None


def _es_enlace_roto(orden: str) -> bool:
    """El enlace a una Brida que ya no está ahí: la persona la movió de carpeta o la sustituyó."""
    ruta = _ruta(orden)
    return (os.path.islink(ruta) and not os.path.exists(ruta)
            and os.readlink(ruta).endswith(f".app/Contents/Resources/backend/bin/{orden}"))


def _enlazar(orden: str, destino: str) -> None:
    ruta = _ruta(orden)
    provisional = os.path.join(os.path.dirname(ruta), f".{orden}.{os.getpid()}")
    os.symlink(destino, provisional)
    try:
        os.replace(provisional, ruta)
    except OSError:
        os.unlink(provisional)
        raise


def _relevar(orden: str) -> str | None:
    destino = rutas.orden_propia(orden)
    if not os.path.isfile(destino):
        return None
    if _es_enlace_roto(orden):
        _enlazar(orden, destino)
        return None
    contenido = _copia(orden)
    if contenido is None:
        return None
    huella = hashlib.sha256(contenido).hexdigest()
    relevadas = util.leer_json(_relevadas(), []) or []
    if huella in relevadas:   # ya se relevó una vez: si está ahí de nuevo, la ha repuesto la persona
        return None
    guardada = os.path.join(_carpeta(), f"{orden}.{huella[:16]}")
    if not os.path.isfile(guardada):
        os.makedirs(_carpeta(), mode=0o700, exist_ok=True)
        shutil.copy2(_ruta(orden), f"{guardada}.parcial")
        os.replace(f"{guardada}.parcial", guardada)
    _enlazar(orden, destino)
    util.guardar_json(_relevadas(), [*relevadas, huella])
    return guardada


def relevar() -> list[dict]:
    """`{orden, copia}` de cada una que se releva y `{orden, fallo}` de la que no se puede. Una no frena a las demás."""
    hechas = []
    for orden in CABECERAS:
        try:
            if copia := _relevar(orden):
                hechas.append({"orden": orden, "copia": copia})
        except OSError as error:
            hechas.append({"orden": orden, "fallo": f"{type(error).__name__}: {error}"})
    return hechas


def _enlaces_propios() -> list[str]:
    return [orden for orden in CABECERAS
            if os.path.islink(_ruta(orden)) and os.readlink(_ruta(orden)) == rutas.orden_propia(orden)]


def puestos() -> dict:
    """Lo que quita `retirar_enlaces`, para poder devolverlo con `reponer`."""
    return {"enlaces": _enlaces_propios(), "relevadas": util.leer_json(_relevadas(), []) or []}


def reponer(previo: dict, *, con_relevadas: bool) -> None:
    """Lo que hubiera ahora en esas rutas lo ha puesto la persona: se queda."""
    for orden in previo["enlaces"]:
        if not os.path.lexists(_ruta(orden)):
            os.makedirs(os.path.dirname(_ruta(orden)), exist_ok=True)
            _enlazar(orden, rutas.orden_propia(orden))
    if con_relevadas and previo["relevadas"] and not os.path.exists(_relevadas()):
        util.guardar_json(_relevadas(), previo["relevadas"])


def retirar_enlaces() -> None:
    """Al desinstalar Brida, que no queden apuntando a una app borrada."""
    for orden in _enlaces_propios():
        os.unlink(_ruta(orden))
    with contextlib.suppress(FileNotFoundError):
        os.unlink(_relevadas())   # si vuelve a instalarse una Brida anterior, sus copias son nuevas
