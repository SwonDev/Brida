"""Qué procesos son de un motor integrado y dónde escuchan.

`sandbox-exec` no sabe impedir que un proceso escuche fuera del bucle local (para él, «localhost» es cualquier
dirección propia), así que se mira desde fuera y se para por PID.
"""
from __future__ import annotations

import contextlib
import os
import signal
import sys
import time

from .tabla_procesos import procesos_bsd, ruta_lsof, salida_ps

LOOPBACK = ("127.0.0.1:", "[::1]:")


def procesos() -> dict[int, int]:
    """pid → padre de todo lo que está vivo (los zombis ya no escuchan)."""
    if sys.platform == "darwin":
        return {pid: padre for pid, (padre, _grupo, _estado) in procesos_bsd().items()}
    salida = salida_ps(["/bin/ps", "-axo", "pid=,ppid=,stat="])
    return {int(c[0]): int(c[1]) for c in map(str.split, salida.splitlines()) if len(c) == 3 and "Z" not in c[2]}


def _lsof(*opciones: str) -> list[tuple[int, str, list[str]]]:
    """(pid, protocolo, campos `n`/`T`) de cada archivo que devuelve `lsof`."""
    r = salida_ps([ruta_lsof(), "-nP", *opciones], timeout=30)
    archivos, pid = [], 0
    for linea in r.splitlines():
        if linea.startswith("p"):
            pid = int(linea[1:])
        elif linea.startswith("f"):
            archivos.append((pid, "", []))
        elif linea.startswith("P") and archivos:
            archivos[-1] = (archivos[-1][0], linea[1:], archivos[-1][2])
        elif archivos:
            archivos[-1][2].append(linea)
    return archivos


def escuchas_fuera() -> dict[int, list[str]]:
    """pid → direcciones en las que escucha (TCP) o está enlazado (UDP) fuera del bucle local."""
    fuera: dict[int, list[str]] = {}
    for pid, protocolo, campos in _lsof("-i", "-FpPnT"):
        direccion = next((c[1:] for c in campos if c.startswith("n")), "")
        escucha = ("TST=LISTEN" in campos if protocolo == "TCP"
                   else protocolo == "UDP" and direccion != "*:*" and "->" not in direccion)
        if escucha and not direccion.startswith(LOOPBACK):
            fuera.setdefault(pid, []).append(direccion)
    return fuera


class Familia:
    """Los procesos de este arranque del motor: sus descendientes, los que ya se vieron y los que se desligaron
    (huérfanos de launchd que trabajan en sus datos o ejecutan algo de su instalación). Otro arranque sano del mismo
    motor conserva a su padre y no entra."""

    def __init__(self, raiz: int, instalacion: str, datos: str):
        self.raiz, self.vistos = raiz, {raiz}
        self.carpetas = tuple(os.path.realpath(c) + os.sep for c in (instalacion, datos))

    def conocidos(self) -> set[int]:
        tabla = procesos()
        nuevos = set(self.vistos)
        while nuevos:
            self.vistos |= nuevos
            nuevos = {p for p, padre in tabla.items() if padre in self.vistos} - self.vistos
        self.vistos &= set(tabla)
        return set(self.vistos)

    def desligados(self) -> set[int]:
        huerfanos = {pid for pid, padre in procesos().items() if padre == 1}
        return {pid for pid, _, campos in _lsof("-d", "cwd,txt", "-Fpfn")
                if pid in huerfanos and any(c.startswith("n") and (c[1:] + os.sep).startswith(self.carpetas)
                                            for c in campos)}

    def detener(self) -> set[int]:
        """Los mata a todos por PID (parándolos antes para que no se reproduzcan) y devuelve los que sigan vivos."""
        vivos: set[int] = set()
        for _ in range(5):
            vivos = self.conocidos() | self.desligados()
            if not vivos:
                break
            for orden in (signal.SIGSTOP, signal.SIGKILL):
                for pid in vivos:
                    with contextlib.suppress(ProcessLookupError, PermissionError):
                        os.kill(pid, orden)
            self.vistos |= vivos
            time.sleep(0.2)
        return vivos


def infractores(familia: Familia) -> dict[int, list[str]]:
    """Los procesos del motor con sockets TCP/UDP enlazados fuera de loopback."""
    conocidos = familia.conocidos()
    fuera = escuchas_fuera()
    if set(fuera) - conocidos:
        conocidos |= familia.desligados()
    return {pid: direcciones for pid, direcciones in fuera.items() if pid in conocidos}
