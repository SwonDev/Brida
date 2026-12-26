"""El turno que pide la app para cambiar de versión: que nada esté en marcha y que nadie empiece mientras dura.

La app, el backend y sus motores se actualizan cada uno por su lado. Antes de sustituirse, Brida pide este turno: si algún
modelo contesta o hay una descarga, una instalación, un entrenamiento, una medida o una actualización de motores, se le dice y
espera. Si no, se toman los mismos candados que usan el vigilante y los actualizadores, y se tienen hasta que la app cierra la
entrada: durante el cambio, ninguna de esas tareas arranca con archivos de una versión y otra a la vez.

Con el disco de los datos desconectado, o antes de elegirlo, no hay cola, trabajos ni candados que mirar y nadie puede estar
usándolos: entonces solo cuentan los modelos y el vigilante, que viven en el Mac.

`trabajos_vivos`, `descargas_activas` y `pruebas_en_curso` son también las que usa el vigilante para saber si hay reposo.
"""
from __future__ import annotations

import contextlib
import fcntl
import os
import time

from . import rutas

# Una pasada normal del vigilante dura segundos: se le espera en vez de dejarlo para otro momento.
ESPERA_VIGILANTE_S = 45.0
PASO_S = 0.5
# Nadie cambia de versión en tanto tiempo: si la app no suelta el turno, es que ha dejado de existir.
DURACION_MAXIMA_S = 900


def trabajos_vivos() -> int:
    """Los trabajos en marcha, sin contar la comprobación de archivos que Brida hace por su cuenta en reposo."""
    from . import trabajos

    def de_fondo(t: dict) -> bool:
        meta = t.get("meta") or {}
        return meta.get("actor") == "vigilante" and [p.get("accion") for p in meta.get("pasos") or []] == ["verificar_hash"]

    return sum(1 for t in trabajos.listar()
               if t.get("estado") not in trabajos.ESTADOS_TERMINALES and trabajos.vivo(t) and not de_fondo(t))


def descargas_activas() -> int:
    from . import descargas
    return sum(1 for t in descargas.cola() if t.get("estado") in descargas.ACTIVOS)


def pruebas_en_curso() -> bool:
    from . import pruebas_pesadas
    return pruebas_pesadas.en_curso()


def en_marcha() -> str | None:
    """`trabajo` o `descarga` si reiniciar Brida ahora cortaría algo. Un servidor que la persona abrió por su cuenta no cuenta: no es de
    Brida y sigue igual después."""
    from . import estado
    if any(m.get("trabajando") for m in estado.estado_menu().get("modelos") or []):
        return "trabajo"
    if not _hay_datos():
        return None
    if descargas_activas():
        return "descarga"
    return "trabajo" if trabajos_vivos() or pruebas_en_curso() else None


def _hay_datos() -> bool:
    return rutas.volumen_caido(rutas.estado("descargas.json")) is None


def _candados() -> list[tuple[str, float]]:
    """Cada candado y cuánto se le espera. El del vigilante va primero: es quien lanza a los demás."""
    vigilante = (os.path.join(rutas.H, ".local/state/harness-mantenimiento/locks/modelos-vigilante.lock"), ESPERA_VIGILANTE_S)
    if not _hay_datos():
        return [vigilante]
    from . import motores_genericos
    from .actualizaciones_elemento import CERROJO_ELEMENTOS
    return [vigilante, (CERROJO_ELEMENTOS, 0.0), (rutas.estado("actualizaciones.lock"), 0.0), (motores_genericos.ARCHIVO + ".turno", 0.0)]


def _tomar(ruta: str, espera: float) -> int | None:
    os.makedirs(os.path.dirname(ruta), mode=0o700, exist_ok=True)
    fd = os.open(ruta, os.O_RDWR | os.O_CREAT, 0o600)
    limite = time.monotonic() + espera
    while True:
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            return fd
        except BlockingIOError:
            if time.monotonic() >= limite:
                os.close(fd)
                return None
            time.sleep(PASO_S)


@contextlib.contextmanager
def turno():
    """Da `None` con el turno concedido, o el motivo por el que ahora no se puede: `trabajo`, `descarga` o `motores`."""
    tomados: list[int] = []
    try:
        for ruta, espera in _candados():
            if (fd := _tomar(ruta, espera)) is None:
                yield "motores"
                return
            tomados.append(fd)
        # Con los candados ya tomados: lo que estuviera empezando antes ya se ve, y nada nuevo arranca después.
        yield en_marcha()
    finally:
        for fd in tomados:
            os.close(fd)
