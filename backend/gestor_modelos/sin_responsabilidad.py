"""Se cambia por el programa que recibe, sin que macOS le atribuya los permisos de la app que lo lanza.

macOS concede Accesibilidad, Grabación de pantalla y los demás permisos a la app «responsable» de un proceso, y un hijo
la hereda. Lanzado desde aquí, el programa responde por sí mismo. Conserva el pid, el grupo, la entrada y la salida.

Uso: python -I -S sin_responsabilidad.py <programa con su ruta absoluta> [argumentos…]
"""
import ctypes
import os
import signal
import sys

SETEXEC = 0x0040   # POSIX_SPAWN_SETEXEC, de <spawn.h>: sustituye a este proceso en vez de crear otro


def _comprobar(codigo: int, paso: str) -> None:
    if codigo:
        raise SystemExit(f"{paso}: {os.strerror(codigo)}")


def main(orden: list[str]) -> None:
    sistema = ctypes.CDLL(None)
    atributos = ctypes.c_void_p()
    _comprobar(sistema.posix_spawnattr_init(ctypes.byref(atributos)), "posix_spawnattr_init")
    _comprobar(sistema.posix_spawnattr_setflags(ctypes.byref(atributos), ctypes.c_short(SETEXEC)), "posix_spawnattr_setflags")
    _comprobar(sistema.responsibility_spawnattrs_setdisclaim(ctypes.byref(atributos), 1), "setdisclaim")
    for senal in (signal.SIGPIPE, signal.SIGXFSZ):   # Python las ignora, y lo ignorado se hereda
        signal.signal(senal, signal.SIG_DFL)
    entorno = [f"{clave}={valor}" for clave, valor in os.environ.items()]
    argumentos = (ctypes.c_char_p * (len(orden) + 1))(*map(os.fsencode, orden))
    variables = (ctypes.c_char_p * (len(entorno) + 1))(*map(os.fsencode, entorno))
    _comprobar(sistema.posix_spawn(None, os.fsencode(orden[0]), None, ctypes.byref(atributos), argumentos, variables), orden[0])


if __name__ == "__main__":
    main(sys.argv[1:])
