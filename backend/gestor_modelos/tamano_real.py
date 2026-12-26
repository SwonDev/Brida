"""Lo que de verdad se libera al borrar unas carpetas.

Sumar tamaños de archivo cuenta de más: un enlace duro es el mismo archivo con otro nombre, y un clon de APFS comparte
sus bloques con el original (uv clona cada paquete de su caché al entorno del motor). Aquí cada archivo cuenta una vez,
y lo que comparte con algo de fuera no cuenta, porque seguirá ocupando.

En un disco que no es APFS no hay clones y vale el espacio asignado."""

from __future__ import annotations

import ctypes
import functools
import os
import stat
import struct
from collections.abc import Iterable

# sys/attr.h y sys/stat.h
_ATTR_BIT_MAP_COUNT = 5
_FSOPT_NOFOLLOW = 0x1
_FSOPT_ATTR_CMN_EXTENDED = 0x20
_ATTR_CMN_RETURNED_ATTRS = 0x80000000
_CMNEXT_PRIVATESIZE = 0x8
_CMNEXT_CLONEID = 0x100
_CMNEXT_EXT_FLAGS = 0x200
_CMNEXT_CLONE_REFCNT = 0x1000
_EF_MAY_SHARE_BLOCKS = 0x1
_PEDIDOS = _CMNEXT_PRIVATESIZE | _CMNEXT_CLONEID | _CMNEXT_EXT_FLAGS | _CMNEXT_CLONE_REFCNT


class _Attrlist(ctypes.Structure):
    _fields_ = [("bitmapcount", ctypes.c_ushort), ("reservado", ctypes.c_ushort), ("commonattr", ctypes.c_uint32),
                ("volattr", ctypes.c_uint32), ("dirattr", ctypes.c_uint32), ("fileattr", ctypes.c_uint32),
                ("forkattr", ctypes.c_uint32)]


@functools.cache
def _libc():
    libc = ctypes.CDLL("/usr/lib/libSystem.B.dylib", use_errno=True)
    libc.getattrlist.argtypes = [ctypes.c_char_p, ctypes.c_void_p, ctypes.c_void_p, ctypes.c_size_t, ctypes.c_ulong]
    libc.getattrlist.restype = ctypes.c_int
    return libc


def _clon(ruta: str) -> tuple[int, int, int] | None:
    """`(id del clon, cuántos archivos lo comparten, bytes que solo son de este)`; `None` si no comparte bloques o el
    disco no lo dice."""
    lista = _Attrlist(_ATTR_BIT_MAP_COUNT, 0, _ATTR_CMN_RETURNED_ATTRS, 0, 0, 0, _PEDIDOS)
    buf = ctypes.create_string_buffer(128)
    if _libc().getattrlist(os.fsencode(ruta), ctypes.byref(lista), buf, len(buf),
                           _FSOPT_NOFOLLOW | _FSOPT_ATTR_CMN_EXTENDED) != 0:
        return None
    if struct.unpack_from("=I", buf.raw, 20)[0] & _PEDIDOS != _PEDIDOS:   # el disco no ha dado todos
        return None
    # Longitud (4), atributos devueltos (20) y los pedidos, en el orden de sus bits y sin relleno.
    privado, clon, marcas, comparten = struct.unpack_from("=qQQI", buf.raw, 24)
    return (clon, comparten, privado) if marcas & _EF_MAY_SHARE_BLOCKS else None


def _archivos(rutas: Iterable[str]):
    """`(ruta, lstat)` de lo que cuelga de `rutas`, sin seguir enlaces ni salir de su disco."""
    for ruta in rutas:
        try:
            info = os.lstat(ruta)
        except OSError:
            continue
        yield ruta, info
        if not stat.S_ISDIR(info.st_mode):
            continue
        for carpeta, subcarpetas, nombres in os.walk(ruta):
            for nombre in list(subcarpetas):
                completa = os.path.join(carpeta, nombre)
                try:
                    suya = os.lstat(completa)
                except OSError:
                    subcarpetas.remove(nombre)
                    continue
                if suya.st_dev != info.st_dev:
                    subcarpetas.remove(nombre)
            for nombre in nombres:
                completa = os.path.join(carpeta, nombre)
                try:
                    yield completa, os.lstat(completa)
                except OSError:
                    continue


def liberable(*rutas: str, clon=_clon) -> int:
    """Los bytes que quedarían libres al borrar todas `rutas` juntas."""
    inodos: dict[tuple[int, int], list] = {}
    for ruta, info in _archivos(dict.fromkeys(rutas)):
        if not stat.S_ISREG(info.st_mode):
            continue
        fila = inodos.setdefault((info.st_dev, info.st_ino), [ruta, info, 0])
        fila[2] += 1
    total = 0
    clones: dict[tuple[int, int], list] = {}
    for (disco, _), (ruta, info, nombres) in inodos.items():
        asignado = info.st_blocks * 512
        if nombres < info.st_nlink or not asignado:   # con otro nombre fuera de aquí, sigue ocupando
            continue
        datos = clon(ruta)
        if datos is None:
            total += asignado
            continue
        ident, comparten, privado = datos
        clones.setdefault((disco, ident), []).append((asignado, max(0, privado), comparten))
    for grupo in clones.values():
        # Lo propio de cada uno se libera siempre. Lo común, solo si todos los clones están aquí; de uno que se modificó
        # después (cuenta 1 y aun así comparte) no se sabe con quién comparte, y no se promete.
        total += sum(privado for _, privado, _ in grupo)
        if len(grupo) >= max(2, *(comparten for _, _, comparten in grupo)):
            total += max(asignado - privado for asignado, privado, _ in grupo)
    return total
