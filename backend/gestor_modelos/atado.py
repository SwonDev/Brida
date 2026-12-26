"""Un motor no sobrevive a quien lo arrancó, acabe como acabe: por falta de uso, por una señal, por un fallo o con `kill -9`.
Su gemelo en Rust es `servidor/atado.rs`; los dos usan el mismo guion."""
from __future__ import annotations

import contextlib
import os
import weakref
from subprocess import DEVNULL, PIPE, Popen

VIGIA = os.path.join(os.path.dirname(os.path.abspath(__file__)), "plantillas", "vigia_hijo.sh")
# Los vigías en marcha, por el PID que vigilan, con el motor de cada uno. Mientras están aquí, su entrada sigue abierta; soltar el de
# un motor vivo lo pararía. No cuelgan del `Popen` del motor: hay quien solo se queda con su PID.
_vigias: dict[int, tuple[Popen, weakref.ref]] = {}


def _en_pie(pid: int) -> bool:
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        return True
    return True


def soltar_acabados() -> None:
    """Despide a los vigías de los motores que ya acabaron."""
    for pid in [p for p in list(_vigias) if not _en_pie(p)]:
        _soltar(pid)


def _soltar(pid: int) -> None:
    if suyo := _vigias.pop(pid, None):
        suyo[0].stdin.close()
        if suyo[0].stdout is not None:
            suyo[0].stdout.close()
        suyo[0].wait()   # recoge el vigía: si no, queda <defunct> en el proceso que sigue vivo


def atar(hijo: Popen) -> Popen:
    """Deja un vigía que para `hijo`, con los suyos, en cuanto muera este proceso. Devuelve el mismo `hijo`."""
    if not isinstance(hijo, Popen):                         # quien lo inyecta en una prueba no arranca nada
        return hijo
    if hijo.pid in _vigias and _vigias[hijo.pid][1]() is hijo:
        return hijo
    _soltar(hijo.pid)   # el que tuviera este mismo número era de otro que ya acabó
    soltar_acabados()
    # Sin vigía el motor funciona igual: solo se pierde la garantía de que no quede huérfano.
    with contextlib.suppress(OSError):
        vigia = Popen(["/bin/sh", VIGIA, str(hijo.pid)], stdin=PIPE, stdout=PIPE, stderr=DEVNULL, start_new_session=True, env={}, text=True)
        # Espera a que el vigía ya sepa a quién vigila: el motor no queda solo si este proceso muere justo después.
        if vigia.stdout.readline() == "listo\n":
            _vigias[hijo.pid] = vigia, weakref.ref(hijo)
        else:
            vigia.stdout.close()
            vigia.wait()   # el motor ya no estaba vivo o el vigía no pudo arrancar
    return hijo
