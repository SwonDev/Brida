"""Lectura única de la tabla de procesos (`ps`, `pgrep`, `lsof`) del backend.

La línea de órdenes de un proceso puede traer bytes que no son UTF-8: cualquier programa los mete en argv (un Latin-1
0xE1, por ejemplo). Con `text=True`, `subprocess` decodifica en estricto y la lectura lanza UnicodeDecodeError. Aquí
las órdenes se leen en bytes y cada uso elige la decodificación:
- `exacta=True`, para comparar rutas: `surrogateescape`. Cada byte se conserva, así una ruta con bytes no UTF-8
  casa con la que devuelve `os.fsdecode`. Con `replace` esa comparación fallaría en silencio.
- por defecto, para mostrar o contar: `replace`. Lo que se devuelve a un mensaje se pasa antes por `visible`.

Para PID/PPID/PGID en macOS, `procesos_bsd()` usa `libproc` directamente. Así puede inspeccionar descendientes dentro
de Seatbelt, donde el ejecutable setuid `/bin/ps` no se puede lanzar.

Solo biblioteca estándar: lo cargan también los procesos que no pasan por el paquete completo.
"""
from __future__ import annotations

import ctypes
import os
import re
import struct
import subprocess
import sys


_PROC_ALL_PIDS = 1
_PROC_PIDT_SHORTBSDINFO = 13
_CTL_KERN, _KERN_PROCARGS2 = 1, 49
_ESTADO_ZOMBI = 5  # SZOMB, en sys/proc.h del SDK de macOS.


class _BSDShortInfo(ctypes.Structure):
    """Layout de proc_bsdshortinfo de sys/proc_info.h (macOS)."""

    _fields_ = [
        ("pid", ctypes.c_uint32),
        ("ppid", ctypes.c_uint32),
        ("pgid", ctypes.c_uint32),
        ("estado", ctypes.c_uint32),
        ("comando", ctypes.c_char * 16),
        ("flags", ctypes.c_uint32),
        ("uid", ctypes.c_uint32),
        ("gid", ctypes.c_uint32),
        ("uid_real", ctypes.c_uint32),
        ("gid_real", ctypes.c_uint32),
        ("uid_guardado", ctypes.c_uint32),
        ("gid_guardado", ctypes.c_uint32),
        ("reservado", ctypes.c_uint32),
    ]


def procesos_bsd(pids=None) -> dict[int, tuple[int, int, int]]:
    """Lee PID, PPID, PGID y estado con libproc sin invocar el `ps` setuid.

    En macOS `sandbox-exec` puede impedir que un proceso aislado ejecute `/bin/ps`, aunque solo lea la tabla.
    `proc_listpids`/`proc_pidinfo` exponen esos metadatos sin salir del sandbox. Si se indican PID concretos, solo
    consulta esos procesos; un PID que haya terminado durante la lectura se omite.
    """
    if sys.platform != "darwin":
        raise OSError("libproc solo está disponible en macOS")
    libproc = ctypes.CDLL("/usr/lib/libproc.dylib", use_errno=True)
    libproc.proc_listpids.argtypes = [ctypes.c_uint32, ctypes.c_uint32, ctypes.c_void_p, ctypes.c_int]
    libproc.proc_listpids.restype = ctypes.c_int
    libproc.proc_pidinfo.argtypes = [ctypes.c_int, ctypes.c_int, ctypes.c_uint64, ctypes.c_void_p, ctypes.c_int]
    libproc.proc_pidinfo.restype = ctypes.c_int

    if pids is None:
        capacidad = 4096
        while True:
            buffer = (ctypes.c_int32 * capacidad)()
            bytes_leidos = libproc.proc_listpids(_PROC_ALL_PIDS, 0, buffer, ctypes.sizeof(buffer))
            if bytes_leidos < 0:
                codigo = ctypes.get_errno()
                raise OSError(codigo, "proc_listpids no pudo enumerar los procesos")
            if bytes_leidos < ctypes.sizeof(buffer):
                solicitados = [pid for pid in buffer[:bytes_leidos // ctypes.sizeof(ctypes.c_int32)] if pid > 0]
                break
            if capacidad >= 1_048_576:
                raise OSError("la tabla de procesos excede el límite de lectura de libproc")
            capacidad *= 2
    else:
        if isinstance(pids, (int, str)):
            pids = [pids]
        solicitados = [int(pid) for pid in pids if int(pid) > 0]

    resultado = {}
    for pid in solicitados:
        info = _BSDShortInfo()
        bytes_info = libproc.proc_pidinfo(pid, _PROC_PIDT_SHORTBSDINFO, 0, ctypes.byref(info), ctypes.sizeof(info))
        if bytes_info != ctypes.sizeof(info) or info.pid != pid or info.estado == _ESTADO_ZOMBI:
            continue
        resultado[pid] = (info.ppid, info.pgid, info.estado)
    return resultado


def argumentos_de(pid: int) -> list[str]:
    """Los argumentos con los que se lanzó, sin el entorno; vacío si no se dejan leer."""
    libc = ctypes.CDLL(None)
    consulta = (ctypes.c_int * 3)(_CTL_KERN, _KERN_PROCARGS2, int(pid))
    largo = ctypes.c_size_t(0)
    if libc.sysctl(consulta, 3, None, ctypes.byref(largo), None, 0) != 0 or largo.value <= 4:
        return []
    datos = ctypes.create_string_buffer(largo.value)
    if libc.sysctl(consulta, 3, datos, ctypes.byref(largo), None, 0) != 0 or largo.value <= 4:
        return []
    crudo = datos.raw[:largo.value]
    cuantos, = struct.unpack_from("<i", crudo)
    # Tras el número van la ruta del ejecutable, ceros de relleno y los argumentos, cada uno con su cero.
    fin = crudo.find(b"\0", 4)
    resto = crudo[fin:].lstrip(b"\0") if fin >= 0 else b""
    return [a.decode("utf-8", "replace") for a in resto.split(b"\0")[:max(0, cuantos)]]


def ordenes() -> str:
    """`ps -axo pid=,command=` de los procesos que se dejan leer, sin lanzar nada."""
    filas = ((pid, " ".join(argumentos_de(pid)).replace("\n", " ")) for pid in procesos_bsd())
    return "".join(f"{pid} {orden}\n" for pid, orden in filas if orden)


# Ruta absoluta: `lsof` vive en /usr/sbin, que no siempre está en el PATH del proceso (launchd, servicios, env -i).
RUTA_LSOF = "/usr/sbin/lsof"


def ruta_lsof() -> str:
    """Ruta de `lsof`.

    Solo bajo aislamiento validado (`rutas.PRUEBA`), `BRIDA_LSOF_PRUEBA` puede redirigirla a un
    ejecutable real contenido en `rutas.NVME_PRUEBAS` (lo usan las pruebas y el diferencial).
    Fuera de ese aislamiento, o si la ruta no pasa la contención, devuelve siempre `RUTA_LSOF`.
    """
    candidata = os.environ.get("BRIDA_LSOF_PRUEBA", "")
    if not candidata:
        return RUTA_LSOF
    from . import rutas

    if not rutas.PRUEBA:
        return RUTA_LSOF
    base = os.path.realpath(rutas.NVME_PRUEBAS)
    real = os.path.realpath(candidata)
    try:
        dentro = os.path.commonpath((base, real)) == base
    except ValueError:
        return RUTA_LSOF
    if dentro and os.path.isfile(real) and os.access(real, os.X_OK):
        return real
    return RUTA_LSOF

# Plazo por defecto de cada lectura: sin él, un `ps` colgado bloquea al llamador para siempre. Al vencer, lanza
# TimeoutExpired; nunca devuelve una salida vacía, que un llamador leería como «no hay nada en uso».
PLAZO_S = 20


def salida_ps(argumentos: list[str], *, exacta: bool = False, **opciones) -> str:
    """Salida de `argumentos` (una orden de la tabla de procesos: `ps`, `pgrep` o `lsof`) como texto. `opciones` se reenvían a `subprocess.run` (timeout, env, check).
    Lanza OSError, TimeoutExpired y SubprocessError como `subprocess.run`: cada llamador conserva su manejo de errores."""
    opciones.setdefault("timeout", PLAZO_S)
    bruta = subprocess.run(argumentos, capture_output=True, **opciones).stdout
    return bruta.decode("utf-8", errors="surrogateescape" if exacta else "replace")


def salida_ps_pid(pids, columnas: str | tuple[str, ...] = "command=", *, ejecutable: str = "ps",
                  opciones_ps: tuple[str, ...] = (), exacta: bool = False, **opciones) -> str:
    """Salida de `ps` para un PID o una lista de PIDs (`-p`), con la misma lectura que `salida_ps`.
    `columnas` es una especificación `-o` o una tupla de ellas; `opciones_ps` van antes de `-o` (p. ej. `-E`, `-ww`).
    Un PID que no es entero lanza ValueError antes de llamar a `ps`."""
    if isinstance(pids, (int, str)):
        pids = [pids]
    lista = ",".join(str(int(p)) for p in pids)
    especificaciones = [columnas] if isinstance(columnas, str) else list(columnas)
    argumentos = [ejecutable, *opciones_ps, *(x for c in especificaciones for x in ("-o", c)), "-p", lista]
    return salida_ps(argumentos, exacta=exacta, **opciones)


def pids_de_patrones(patrones, **opciones) -> list[str]:
    """PIDs cuya línea de órdenes casa con alguno de `patrones` (un patrón o un iterable; regex de Python).

    No usa `pgrep -f`: al tropezar con una línea de órdenes ajena con bytes que no son UTF-8 aborta con «illegal byte
    sequence» y no devuelve nada, y esconde servidores reales al llamador. Aquí la tabla se lee por `salida_ps` —bytes
    decodificados con `replace`; los patrones son ASCII, así que casar no se ve afectado— y el casado lo hace Python.
    Si `ps` no contesta, la misma tabla sale del núcleo: una lista vacía se leería como «no hay ninguno». Lanza OSError
    si tampoco se puede."""
    if isinstance(patrones, str):
        patrones = [patrones]
    compilados = [re.compile(p) for p in patrones]
    pids = []
    try:
        tabla = salida_ps(["ps", "-axo", "pid=,command="], **opciones)
    except (OSError, subprocess.SubprocessError):
        tabla = ordenes()
    for linea in tabla.splitlines():
        partes = linea.split(None, 1)
        if len(partes) != 2 or not partes[0].isdigit():
            continue
        if any(r.search(partes[1]) for r in compilados):
            pids.append(partes[0])
    return pids


def visible(texto: str) -> str:
    """Texto apto para mostrar o guardar: los bytes no UTF-8 que trae `exacta=True` se sustituyen por U+FFFD."""
    return texto.encode("utf-8", errors="surrogateescape").decode("utf-8", errors="replace")
