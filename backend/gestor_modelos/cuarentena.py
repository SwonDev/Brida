"""La marca de cuarentena que macOS pone a lo que llega de Internet.

Desde macOS 27, launchd no carga un `.plist` que la lleve. Lo que Brida escribe no la tiene, pero sí puede tenerla lo que
vuelve de una copia de seguridad, y un archivo que se reescribe en su sitio la conserva. También la arrastra lo que se copia
desde dentro de una Brida bajada con un navegador: `shutil`, `cp` y `ditto` copian los atributos.

Solo se quita a lo que se sabe que es de Brida: la tarea que dice exactamente lo que Brida escribiría y lo que saca de su propia
app, que la persona ya aceptó abrir. A cualquier otra cosa se le deja: la marca impide que se cargue algo que nadie ha mirado.
"""
from __future__ import annotations

import ctypes
import errno
import os

ATRIBUTO = b"com.apple.quarantine"
_SIN_SEGUIR = 1   # XATTR_NOFOLLOW

_libc = ctypes.CDLL(None, use_errno=True)
_libc.getxattr.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_void_p, ctypes.c_size_t, ctypes.c_uint32, ctypes.c_int]
_libc.getxattr.restype = ctypes.c_ssize_t
_libc.removexattr.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_int]
_libc.removexattr.restype = ctypes.c_int


def tiene(ruta: str) -> bool:
    return _libc.getxattr(os.fsencode(ruta), ATRIBUTO, None, 0, 0, _SIN_SEGUIR) >= 0


def quitar(ruta: str) -> bool:
    """Si se queda sin la marca. No falla con un archivo que no está o que no se puede cambiar: launchd dirá el motivo."""
    return _libc.removexattr(os.fsencode(ruta), ATRIBUTO, _SIN_SEGUIR) == 0 \
        or ctypes.get_errno() in (errno.ENOATTR, errno.ENOENT)


def quitar_de(carpeta: str) -> None:
    """Lo mismo con todo lo que hay dentro."""
    quitar(carpeta)
    for raiz, carpetas, archivos in os.walk(carpeta):
        for nombre in (*carpetas, *archivos):
            quitar(os.path.join(raiz, nombre))
