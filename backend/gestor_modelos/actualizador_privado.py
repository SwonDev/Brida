"""Mecánica privada del ciclo verificable: candado por motor, copia verificada del mantenedor y barrido
de residuos de la raíz. Se separa de `actualizador_verificable` para que cada parte tenga su propia
prueba. Aquí no se decide nada: solo se ejecuta la mecánica sobre la raíz del motor, bajo el candado
(un solo ciclo a la vez). Nunca toca el estado real del usuario.
"""
import fcntl
import os
import re
import shutil
import tempfile
import time

SUFIGO_STAGING = ".incoming"  # el staging es «<candidata>.incoming», nunca el activo
SUFIGO_PRIVADO = ".mantenedor-"  # carpeta privada (0700) de la tarea: la copia verificada del mantenedor
VIEJO_PRIVADO = 3600  # un residuo más viejo que esto es huérfano de una tarea muerta
# Los temporales que `_enlazar_atomic` crea al cambiar un enlace: `.<nombre>.<pid>.tmp` (nombre
# «actual» o «anterior»). El barrido los reconoce todos, con `os.lstat` (no sigue el enlace) para que
# un enlace colgante tampoco se quede para siempre.
_TEMPORAL = re.compile(r"\.(?:actual|anterior)\.[0-9]+\.tmp\Z")


def _copia_privada(canonica, raiz, nombre) -> str:
    """Copia el mantenedor fijado a una carpeta privada (0700) de la tarea y devuelve la ruta de la
    copia. Lo que se ejecuta es esta copia hasheada, nunca la ruta original: una sustitución del
    original entre la comprobación de identidad y la ejecución no alcanza lo que se ejecuta."""
    privada = tempfile.mkdtemp(prefix=SUFIGO_PRIVADO, dir=raiz)
    try:
        os.chmod(privada, 0o700)                  # carpeta privada de la tarea: solo el propietario
        copia = os.path.join(privada, nombre)
        shutil.copyfile(canonica, copia)
        os.chmod(copia, 0o755)
    except OSError:
        shutil.rmtree(privada, ignore_errors=True)
        raise
    return copia


def _barrar_privados(raiz, ahora=None) -> None:
    """Barre los residuos de tareas muertas en la raíz. Se llama bajo el candado del motor (no hay
    ciclo concurrente), así que todo lo que queda de una tarea anterior es huérfano: las carpetas
    privadas (.mantenedor-*) viejas (>1 h), los temporales de enlace que `_enlazar_atomic` crea
    (.<nombre>.<pid>.tmp, «actual» o «anterior») —con `os.lstat`, que no sigue el enlace, para que un
    enlace colgante tampoco se quede para siempre— y los staging huérfanos (<candidata>.incoming)
    sea cual sea la candidata."""
    if not raiz or not os.path.isdir(raiz):
        return
    limite = (time.time() if ahora is None else ahora) - VIEJO_PRIVADO
    try:
        nombres = os.listdir(raiz)
    except OSError:
        return
    for nombre in nombres:
        ruta = os.path.join(raiz, nombre)
        if nombre.startswith(SUFIGO_PRIVADO):
            if not os.path.isdir(ruta) or os.path.islink(ruta):
                continue
            try:
                # reloj: sin saber su edad no se borra
                if os.stat(ruta).st_mtime < limite:
                    shutil.rmtree(ruta, ignore_errors=True)
            except OSError:
                pass
        elif _TEMPORAL.fullmatch(nombre):
            try:                                 # enlace temporal de un ciclo que murió a mitad
                # reloj: sin saber su edad no se borra
                if os.lstat(ruta).st_mtime < limite:   # lstat: un enlace colgante no lanza
                    os.unlink(ruta)
            except OSError:
                pass
        elif (nombre.endswith(SUFIGO_STAGING) and len(nombre) > len(SUFIGO_STAGING)
              and os.path.isdir(ruta) and not os.path.islink(ruta)):
            try:                                 # staging huérfano de una tarea muerta (bajo el candado)
                shutil.rmtree(ruta, ignore_errors=True)
            except OSError:
                pass


def _candado(raiz):
    """Candado por motor y raíz: flock no bloqueante sobre `<raiz>/.lock`. Devuelve el descriptor si se
    toma; None si otro ciclo ya lo tiene o la raíz no responde. Un solo ciclo verificable a la vez:
    dos llamadas concurrentes sobre la misma candidata no pisan el staging."""
    if not raiz or not os.path.isdir(raiz):
        return None
    try:
        fd = os.open(os.path.join(raiz, ".lock"), os.O_CREAT | os.O_RDWR, 0o600)
    except OSError:
        return None
    try:
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:
        os.close(fd)
        return None
    return fd


def _soltar(fd) -> None:
    try:
        fcntl.flock(fd, fcntl.LOCK_UN)
    except OSError:
        pass
    try:
        os.close(fd)
    except OSError:
        pass
