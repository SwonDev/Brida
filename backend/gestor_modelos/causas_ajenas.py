"""Lo que hace fallar la prueba de un motor sin que la culpa sea del motor: su puerto, la memoria, el disco o la red.

Entre elegir un puerto libre y que el motor lo abra, otro proceso puede tomarlo. `Vigia` distingue al motor de quien se
adelantó, esté el motor vivo o muerto, y `con_puerto` repite la prueba en otro puerto del bloque. Lo demás se clasifica
por la excepción o por lo que el motor dejó escrito: se aplaza y no marca mala la versión.

La prueba solo habla con 127.0.0.1, así que una conexión cortada es un motor que se cayó, nunca un corte de red.
"""
from __future__ import annotations

import contextlib
import errno
import os
import signal
import subprocess
import urllib.error

from . import procesos, puertos_prueba

_ERRNOS = frozenset({
    errno.ENOSPC, errno.EDQUOT, errno.ENOMEM, errno.EAGAIN,
    errno.ENETDOWN, errno.ENETUNREACH, errno.EHOSTUNREACH, errno.EHOSTDOWN,
})
_MARCAS = (
    "no space left on device", "disk quota exceeded",
    "cannot allocate memory", "out of memory", "insufficient memory", "not enough memory", "memoryerror",
    "network is unreachable", "network is down", "name or service not known",
    "temporary failure in name resolution", "nodename nor servname provided",
)
_MARCAS_PUERTO = ("address already in use", "eaddrinuse", "couldn't bind http server socket")
# El sistema cierra así a quien más memoria usa; también a un binario con la firma rota, y eso sí es de la versión.
_CIERRE_FORZOSO = (-signal.SIGKILL, 128 + signal.SIGKILL)
COLA_REGISTRO = 4000
SIN_DUENO_MAXIMO = 3


class PuertoTomado(Exception):
    """El puerto de prueba es de otro proceso. `visto`: se sabe que alguien lo tiene, no solo que el motor lo dice."""

    def __init__(self, visto: bool = True):
        super().__init__("otro proceso tiene el puerto de la prueba")
        self.visto = visto


def puerto_libre(excluir: tuple[int, ...] = ()) -> int | None:
    """El primer puerto del bloque de pruebas que no ocupa nadie."""
    return next((p for p in puertos_prueba.rango() if p not in excluir and puertos_prueba._puerto_libre(p)), None)


def con_puerto(nombre: str, intento, *, elegir=puerto_libre,
               sin_puerto: str = "no hay puerto libre para la prueba") -> tuple:
    """`intento(puerto)`, repetido en otro puerto del bloque mientras alguien se adelante. Sin puertos, se aplaza."""
    probados: list[int] = []
    sin_dueno = 0
    while (puerto := elegir(tuple(probados))) and puerto not in probados:
        probados.append(puerto)
        try:
            return intento(puerto)
        except PuertoTomado as tomado:
            sin_dueno += not tomado.visto
            if sin_dueno == SIN_DUENO_MAXIMO:
                return "fallo", f"{nombre} dice que su puerto está ocupado y no lo usa nadie más"
    return "aplazada", sin_puerto


class Vigia:
    """Un motor recién lanzado (con `start_new_session=True`) y los puertos que tiene que abrir."""

    def __init__(self, proceso: subprocess.Popen, *puertos: int, registro: str | None = None):
        self.proceso, self.puertos, self.registro = proceso, puertos, registro
        self._abiertos: set[int] = set()

    def _es_suyo(self, puerto: int, oyentes: list[int] | None) -> bool:
        """También si no se puede saber: culpar a otro programa pararía al motor recién lanzado."""
        for pid in oyentes or ():   # el grupo vale también para un hijo que sobrevive al motor
            with contextlib.suppress(OSError):
                if os.getpgid(pid) == self.proceso.pid:
                    return True
        return oyentes is None or procesos.escucha_el_proceso(puerto, self.proceso.pid) is not False

    def atiende(self) -> bool:
        """El motor ya escucha en todos sus puertos. `PuertoTomado` si quien contesta en alguno es otro."""
        for puerto in self.puertos:
            if puerto in self._abiertos:
                continue
            oyentes = procesos.oyentes(puerto) if procesos.escucha(puerto, 1) else []
            if not oyentes:
                return False
            if not self._es_suyo(puerto, oyentes):
                raise PuertoTomado
            self._abiertos.add(puerto)
        return True

    def salida(self) -> int | None:
        """El código con el que terminó el motor, o `None` si sigue vivo. `PuertoTomado` si murió por no poder abrir su
        puerto."""
        codigo = self.proceso.poll()
        if codigo is None:
            return None
        for puerto in self.puertos:
            if puerto not in self._abiertos and not puertos_prueba._puerto_libre(puerto) \
                    and not self._es_suyo(puerto, procesos.oyentes(puerto)):
                raise PuertoTomado
        if not self._abiertos and any(marca in cola(self.registro).lower() for marca in _MARCAS_PUERTO):
            raise PuertoTomado(visto=False)
        return codigo


def cola(registro: str | None) -> str:
    """Lo último que escribió el motor."""
    try:
        with open(registro or "", "rb") as f:
            f.seek(max(0, os.fstat(f.fileno()).st_size - COLA_REGISTRO))
            return f.read().decode("utf-8", "replace")
    except OSError:
        return ""


def en_texto(texto: str) -> bool:
    minusculas = texto.lower()
    return any(marca in minusculas for marca in _MARCAS)


def en_error(error: BaseException) -> bool:
    if isinstance(error, MemoryError) or getattr(error, "errno", None) in _ERRNOS:
        return True
    if isinstance(error, urllib.error.URLError) and isinstance(error.reason, BaseException):
        return en_error(error.reason)
    return en_texto(str(error))


def resultado(detalle: str, *, error: BaseException | None = None, registro: str | None = None,
              codigo: int | None = None) -> tuple[str, str]:
    """(«aplazada» | «fallo», detalle) de una prueba que no salió bien."""
    if ((error is not None and en_error(error)) or en_texto(detalle) or en_texto(cola(registro))
            or (codigo in _CIERRE_FORZOSO and procesos.presion_memoria() not in (None, 1))):
        return "aplazada", f"se aplaza por falta de memoria, disco o red: {detalle}"
    return "fallo", detalle


def cerrar(proceso: subprocess.Popen | None, espera_s: float = 0) -> None:
    """Cierra el motor y todo su grupo, aunque él ya haya terminado: un hijo suelto se quedaría con el puerto."""
    if proceso is None:
        return
    if espera_s:
        with contextlib.suppress(OSError, subprocess.TimeoutExpired):
            os.killpg(proceso.pid, signal.SIGTERM)
            proceso.wait(timeout=espera_s)
    with contextlib.suppress(OSError):
        os.killpg(proceso.pid, signal.SIGKILL)
    with contextlib.suppress(OSError, subprocess.TimeoutExpired):
        proceso.wait(timeout=10)
