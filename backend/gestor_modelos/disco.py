"""Lectura del volumen de modelos: los GB/s reales de la biblioteca, para estimar cuánto tarda un modelo en cargarse (la
biblioteca va por USB a ~1 GB/s; el SSD interno, a ~10 GB/s).

Idea del sondeo de volumen de Magnitude 0.3.3 (lecturas sin caché con `F_NOCACHE`), en versión simple: lectura
secuencial de 2 GiB, en bloques de 16 MiB, de un blob grande de la caché de HF que NO esté en memoria. `F_NOCACHE` no
evita leer de la caché si las páginas ya están, así que antes se comprueba con `mincore` que ese tramo no está
residente. Solo lee: no escribe nada en el volumen.

Se mide a petición (`python3 -m gestor_modelos.disco --medir`), nunca al leer. El resultado va a
`estado/disco-modelos.json`: `{volumen, lectura_gbs, medido, metodo, bytes}`.
"""
from __future__ import annotations

import ctypes
import fcntl
import glob
import json
import os
import random
import sys
import time

from . import rutas, util

ARCHIVO = rutas.estado("disco-modelos.json")
F_NOCACHE = 48            # <sys/fcntl.h> de macOS
LECTURA = 2 << 30         # 2 GiB por medida
BLOQUE = 16 << 20         # 16 MiB por lectura
PAGINA = 16384            # página de Apple Silicon
MAX_RESIDENTE = 0.05      # por encima, el tramo está en memoria y la medida sería de la caché
METODO = "lectura secuencial de 2 GB en bloques de 16 MB con F_NOCACHE, de un tramo no residente (mincore)"

_libc = ctypes.CDLL(None, use_errno=True)
_libc.mmap.restype = ctypes.c_void_p
_libc.mmap.argtypes = [ctypes.c_void_p, ctypes.c_size_t, ctypes.c_int, ctypes.c_int, ctypes.c_int, ctypes.c_longlong]
_libc.munmap.argtypes = [ctypes.c_void_p, ctypes.c_size_t]
_libc.mincore.argtypes = [ctypes.c_void_p, ctypes.c_size_t, ctypes.c_char_p]
_PROT_READ, _MAP_SHARED = 1, 1


def residencia(fd: int, desplazamiento: int, largo: int) -> float:
    """Fracción de las páginas de [desplazamiento, +largo) que ya están en memoria. Sin tocar las páginas: mapear no
    las carga. 1.0 si no se puede saber (así no se mide de la caché por error)."""
    dir_ = _libc.mmap(None, largo, _PROT_READ, _MAP_SHARED, fd, desplazamiento)
    if dir_ in (None, ctypes.c_void_p(-1).value):
        return 1.0
    try:
        buf = ctypes.create_string_buffer((largo + PAGINA - 1) // PAGINA)
        if _libc.mincore(dir_, largo, buf) != 0:
            return 1.0
        return sum(1 for b in buf.raw if b & 1) / max(len(buf.raw), 1)
    finally:
        _libc.munmap(dir_, largo)


def _candidatos(raiz: str) -> list[str]:
    """Blobs de la caché de HF de más de 4 GiB, de mayor a menor."""
    rutas_ = []
    for r in glob.glob(os.path.join(raiz, "models--*", "blobs", "*")):
        try:
            tam = os.stat(r).st_size
        except OSError:
            continue
        if tam > 4 * LECTURA and not r.endswith(".incomplete"):
            rutas_.append((tam, r))
    return [r for _, r in sorted(rutas_, reverse=True)]


def volumen_de(ruta: str) -> str:
    partes = os.path.realpath(ruta).split("/")
    return partes[2] if len(partes) > 2 and partes[1] == "Volumes" else "interno"


def medir(raiz: str | None = None, *, guardar: bool = True) -> dict:
    """Mide y guarda. RuntimeError si no hay ningún archivo grande fuera de la memoria."""
    raiz = raiz or rutas.HF_HUB
    for ruta in _candidatos(raiz)[:10]:
        fd = os.open(ruta, os.O_RDONLY)
        try:
            tam = os.fstat(fd).st_size
            desp = random.randrange(0, tam - LECTURA) & ~(BLOQUE - 1)
            if residencia(fd, desp, LECTURA) > MAX_RESIDENTE:
                continue
            fcntl.fcntl(fd, F_NOCACHE, 1)
            t0, leido = time.perf_counter(), 0
            while leido < LECTURA:
                trozo = os.pread(fd, BLOQUE, desp + leido)
                if not trozo:
                    break
                leido += len(trozo)
            segundos = time.perf_counter() - t0
        finally:
            os.close(fd)
        if leido < BLOQUE or segundos <= 0:
            continue
        res = {"volumen": volumen_de(ruta), "lectura_gbs": round(leido / segundos / 1e9, 2),
               "medido": time.strftime("%F %T"), "metodo": METODO, "bytes": leido}
        if guardar:
            util.guardar_json(ARCHIVO, res)
        return res
    raise RuntimeError("ningún archivo grande del volumen está fuera de la memoria: no se puede medir sin la caché")


def leer() -> dict | None:
    """La última medida, si su velocidad es positiva y es de un volumen que puede guardar los modelos de ahora.

    La medida dice cuánto tardaba el volumen donde estaba la caché de HF aquel día; si la caché está hoy en otro
    volumen, esa velocidad no dice nada de este y no se usa. Las medidas antiguas sin `volumen` se aceptan.
    """
    d = util.leer_json(ARCHIVO, None)
    if not (isinstance(d, dict) and isinstance(d.get("lectura_gbs"), (int, float)) and d["lectura_gbs"] > 0):
        return None
    volumen = d.get("volumen")
    if isinstance(volumen, str) and volumen != volumen_de(rutas.HF_HUB):
        return None
    return d


def carga_s(pesos_bytes: float | None, disco: dict | None = None) -> float | None:
    """Segundos para leer los pesos del volumen medido (cota baja de la carga: el motor añade su preparación)."""
    disco = disco if disco is not None else leer()
    if not disco or not pesos_bytes:
        return None
    return round(float(pesos_bytes) / (float(disco["lectura_gbs"]) * 1e9), 1)


if __name__ == "__main__":
    if sys.argv[1:] != ["--medir"]:
        raise SystemExit("uso: python3 -m gestor_modelos.disco --medir")
    os.nice(10)
    print(json.dumps(medir(), ensure_ascii=False))
