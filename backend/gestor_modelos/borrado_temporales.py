"""Borrado robusto de temporales: quita uchg/schg y solo-lectura antes de borrar.

Las copias del paquete instalado que traen las pruebas llevan `uchg` (inmutable) y
`shutil.rmtree` falla con «Operation not permitted»; aquí se quita la marca y se da escritura al
dueño antes de borrar, con reintento si un proceso hijo aún escribe. Lo usan las limpiezas de las
pruebas (`addCleanup`) y el scratch propio de los procesos aislados (`rutas`).

No importa `rutas` ni ningún otro módulo del paquete: `rutas` mismo lo necesita para borrar su
scratch de pruebas, y un ciclo de importación rompería el paquete entero.
"""
from __future__ import annotations

import errno
import os
import shutil
import stat
import tempfile
import time

_INMUTABLES = stat.UF_IMMUTABLE | stat.SF_IMMUTABLE | stat.UF_NOUNLINK


def _desbloquear(ruta: str) -> None:
    """Quita la marca de inmutable y da escritura al dueño. No sigue enlaces simbólicos."""
    try:
        estado = os.lstat(ruta)
    except OSError:
        return
    marcas = getattr(estado, "st_flags", 0)
    if marcas & _INMUTABLES:
        try:
            os.lchflags(ruta, marcas & ~_INMUTABLES)
        except OSError:
            pass
    if not estado.st_mode & stat.S_IWUSR:
        try:
            os.chmod(ruta, estado.st_mode | stat.S_IWUSR)
        except OSError:
            pass


def _reintentar_desbloqueado(func, ruta, exc):
    """Manejador de error de rmtree: desbloquea la entrada y su carpeta padre y reintenta.

    Sirve para `onexc` (Python 3.12+, donde `exc` es la excepción) y para `onerror` (donde es la
    tupla de `sys.exc_info()`); el tercero no se usa en ninguno de los dos casos.
    """
    _desbloquear(os.path.dirname(ruta))
    _desbloquear(ruta)
    func(ruta)


def _borrar(ruta: str) -> None:
    _desbloquear(ruta)
    if os.path.isdir(ruta) and not os.path.islink(ruta):
        try:
            shutil.rmtree(ruta, onexc=_reintentar_desbloqueado)
        except TypeError:
            # Python anterior a 3.12: no existe `onexc`; `onerror` es su equivalente obsoleto.
            shutil.rmtree(ruta, onerror=_reintentar_desbloqueado)
    else:
        os.unlink(ruta)


def borrar_arbol(ruta: str) -> None:
    """Borra `ruta` (archivo o carpeta) aunque traiga uchg/schg o sea de solo lectura.

    Al final de cada intento comprueba con `os.path.lexists` que la ruta ha desaparecido: si un
    proceso hijo la recreó durante el borrado, el intento cuenta como fallido y se reintenta. Si
    tras tres intentos la ruta sigue existiendo, lanza RuntimeError — no se informa de éxito con
    residuo en disco (la guarda de residuos lo delata en vez de ocultarlo).
    """
    if not os.path.lexists(ruta):
        return
    for intento in range(3):
        try:
            _borrar(ruta)
        except OSError:
            if intento == 2:
                raise RuntimeError(f"borrar_arbol: residuo no borrable en {ruta}") from None
            time.sleep(0.1 * (intento + 1))
            continue
        if not os.path.lexists(ruta):
            return
        if intento == 2:
            raise RuntimeError(f"borrar_arbol: la ruta sigue existiendo en {ruta} tras tres intentos")
        time.sleep(0.1 * (intento + 1))


def borrar_carpeta_vacia(ruta: str, base: str) -> bool:
    """Borra `ruta` solo si es un directorio vacío dentro de `base`."""
    if os.path.islink(ruta):
        return False
    base_real = os.path.realpath(base)
    ruta_real = os.path.realpath(ruta)
    try:
        if ruta_real == base_real or os.path.commonpath((base_real, ruta_real)) != base_real:
            return False
    except ValueError:
        return False
    try:
        os.rmdir(ruta)
    except OSError as error:
        if error.errno in (errno.ENOENT, errno.ENOTDIR, errno.ENOTEMPTY, errno.EEXIST):
            return False
        raise
    return True


def sandbox_fresca(test, prefijo: str, base: str) -> str:
    """Crea un sandbox bajo `base` y programa su borrado robusto al terminar la prueba.

    `test` es el TestCase (usa su `addCleanup`): el sandbox se borra también cuando la prueba
    falla. No sirve en `setUpClass` (el addCleanup de clase no se ejecuta si el setUpClass falla);
    ahí la limpieza va con try/except y tearDownClass.
    """
    ruta = tempfile.mkdtemp(prefix=prefijo, dir=base)
    test.addCleanup(borrar_arbol, ruta)
    return ruta
