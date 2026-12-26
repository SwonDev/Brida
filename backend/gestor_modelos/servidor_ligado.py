"""Un servidor que no sobrevive a quien lo pidió, y del que nunca hay dos.

`python -I -B servidor_ligado.py <cerrojo> <orden…>`: arranca la orden y la vigila. Quien lo lanza le deja abierta su entrada; en
cuanto se cierra —porque acaba, falla, lo matan o se va con `os._exit`, que no limpia nada— para el servidor y sale. macOS no
tiene otra forma de atar un proceso a la vida de otro, y un modelo huérfano son decenas de GB que nadie devuelve.

El cerrojo lo hereda el servidor, así que está tomado mientras viva alguno. Si al arrancar lo tiene uno sin padre —murió hasta este
vigilante—, se para y se sigue. Si es de otro que está en uso, no se arranca un segundo: sale con 75.

`servidor_ligado.py --recoge <cerrojo> <programa>` solo para el que quedó sin vigilante, si lo hay. Lo pide el servicio cuando el
vigilante muere antes que él.
"""
import fcntl
import os
import select
import signal
import subprocess
import sys
import time

OCUPADO = 75
ESPERA_S = 10.0


def _de(pid: int) -> tuple[int, str]:
    """El padre de un proceso y su programa; `(0, "")` si ya no está."""
    r = subprocess.run(["/bin/ps", "-p", str(pid), "-o", "ppid=,comm="], capture_output=True, text=True, timeout=10)
    padre, _, programa = r.stdout.strip().partition(" ")
    return (int(padre), programa.strip()) if padre.isdigit() else (0, "")


def _toma(fd: int, espera_s: float) -> bool:
    limite = time.monotonic() + espera_s
    while True:
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            return True
        except BlockingIOError:
            if time.monotonic() >= limite:
                return False
            time.sleep(0.05)


def _recoge_huerfano(fd: int, programa: str) -> bool:
    """Para el servidor que tiene el cerrojo si es nuestro y nadie lo vigila. Dice si el cerrojo ha quedado tomado."""
    apuntado = os.pread(fd, 32, 0).decode("ascii", "ignore").strip()
    if not apuntado.isdigit() or _de(int(apuntado)) != (1, programa):
        return False
    for senal in (signal.SIGTERM, signal.SIGKILL):
        try:
            os.kill(int(apuntado), senal)
        except ProcessLookupError:
            pass
        if _toma(fd, ESPERA_S):
            return True
    return False


def main(argv: list[str]) -> int:
    solo_recoger = argv[0] == "--recoge"
    ruta, *orden = argv[1:] if solo_recoger else argv
    fd = os.open(ruta, os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW, 0o600)
    if not _toma(fd, 0) and not _recoge_huerfano(fd, orden[0]):
        return OCUPADO
    if solo_recoger:
        return 0
    parar = {"ya": False}
    for senal in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP):
        signal.signal(senal, lambda *_: parar.update(ya=True))
    hijo = subprocess.Popen(orden, stdin=subprocess.DEVNULL, pass_fds=(fd,))
    os.ftruncate(fd, 0)
    os.pwrite(fd, str(hijo.pid).encode(), 0)
    os.close(fd)                                            # desde aquí solo lo tiene el servidor
    while hijo.poll() is None and not parar["ya"]:
        listos, _, _ = select.select([0], [], [], 0.25)
        if listos and not os.read(0, 1024):
            break
    if hijo.poll() is None:
        hijo.terminate()
        try:
            hijo.wait(ESPERA_S)
        except subprocess.TimeoutExpired:
            hijo.kill()
            hijo.wait()
        return 0
    return hijo.returncode if hijo.returncode >= 0 else 128 - hijo.returncode


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
