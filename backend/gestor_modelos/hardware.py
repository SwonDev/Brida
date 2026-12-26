"""Perfil de hardware de este Mac, cacheado en `hardware.json`.

Reúne lo que el estimador (`ajuste.py`) necesita saber de la máquina: chip, RAM, núcleos de GPU, ancho de banda de
memoria, los techos de wired de la guardia de `mcode-servidor` y el wired en reposo. La caché se rehace si tiene
más de 24 h, si cambia la RAM o con `refrescar=True`; `system_profiler` (el paso lento, ~250 ms) solo se ejecuta al
rehacerla y, si falla, `gpu_nucleos` queda en `None` sin bloquear nada.

Guarda además lo estable que la admisión necesita (arquitectura y Metal operativo) y expone `memoria_medida()`, la
medición de memoria del momento que usan la admisión y el fallback por hardware.
"""
from __future__ import annotations

import ctypes
import ctypes.util
import os
import platform
import re
import subprocess
import time

from . import procesos, rutas, util

VERSION_PERFIL = 2
CADUCIDAD_S = 24 * 3600
# Wired de un Mac con la sesión abierta y ningún modelo cargado, hasta que se mida de verdad. Es para uno de 32 GB o más;
# en los pequeños macOS fija menos (`_reposo_estimado`).
WIRED_REPOSO_DEFECTO_GIB = 6.0

# Ancho de banda de memoria unificada (GB/s, decimales) por chip, en el orden de búsqueda de llmfit.
# Fuente: AlexsJones/llmfit @495ef55 (MIT), llmfit-core/src/hardware.rs:3621-3690. Se busca la primera subcadena
# que aparezca en el nombre del chip en minúsculas, así que «m5 max» va antes que «m5».
_ANCHO_BANDA_APPLE: tuple[tuple[str, float], ...] = (
    ("m5 max", 614.0), ("m5 pro", 307.0), ("m5", 153.6),
    ("m4 ultra", 819.0), ("m4 max", 546.0), ("m4 pro", 273.0), ("m4", 120.0),
    ("m3 ultra", 800.0), ("m3 max", 400.0), ("m3 pro", 150.0), ("m3", 100.0),
    ("m2 ultra", 800.0), ("m2 max", 400.0), ("m2 pro", 200.0), ("m2", 100.0),
    ("m1 ultra", 800.0), ("m1 max", 400.0), ("m1 pro", 200.0), ("m1", 68.0),
)


def ancho_banda_gbs(chip: str | None) -> float | None:
    """GB/s de memoria del chip (tabla de llmfit), o None si no es un Apple Silicon conocido."""
    nombre = (chip or "").lower()
    for clave, gbs in _ANCHO_BANDA_APPLE:
        if clave in nombre:
            return gbs
    return None


def _ruta() -> str:
    # Se resuelve en cada llamada: en las pruebas `rutas.ESTADO` apunta a una carpeta temporal.
    return rutas.estado("hardware.json")


def _ejecutar(orden: list[str], espera: float = 15.0) -> str:
    try:
        return subprocess.run(orden, capture_output=True, text=True, timeout=espera).stdout.strip()
    except (OSError, subprocess.TimeoutExpired):
        return ""


def _ram_gib() -> float:
    """RAM exacta (128.0 en un Mac de 128 GiB): los techos de la guardia se calculan con ella, sin redondear antes."""
    memoria = procesos.sysctl_u64("hw.memsize")
    return round(memoria / 1024**3, 3) if memoria else 0.0


def _nucleos_gpu() -> int | None:
    """Núcleos de GPU según `system_profiler` (clave `sppci_cores`). None si falla o no los da."""
    return _gpu()[0]


# `system_profiler SPDisplaysDataType` pregunta a WindowServer por las pantallas: una ráfaga de llamadas (cada prueba
# con su HOME aislado y sin `hardware.json`) lo tumbó y cerró la sesión del usuario. Por eso:
# - `BRIDA_HARDWARE_GPU=<núcleos>,<familia Metal>` sustituye la llamada (pruebas y arneses la fijan siempre);
# - sin ella, como mucho una llamada real cada 10 minutos por arranque del Mac en toda la máquina: la salida se guarda
#   en una carpeta temporal del sistema (no en el HOME) con la marca del arranque, y un cerrojo deja pasar a uno solo.
GPU_FIJA = "BRIDA_HARDWARE_GPU"
GPU_CARPETA = "BRIDA_HARDWARE_CACHE_DIR"
GPU_INTERVALO_S = 600
ORDEN_GPU = ["system_profiler", "SPDisplaysDataType", "-json"]


def _salida_fija(valor: str) -> str:
    """La salida de `system_profiler` que corresponde a `<núcleos>,<familia>` (cualquiera de las dos puede faltar)."""
    import json
    nucleos, _, familia = valor.partition(",")
    gpu = {}
    if nucleos.strip():
        gpu["sppci_cores"] = nucleos.strip()
    if familia.strip():
        gpu["spdisplays_mtlgpufamilysupport"] = familia.strip()
    return json.dumps({"SPDisplaysDataType": [gpu]})


def _arranque() -> int | None:
    """`kern.boottime` en segundos: cambia en cada arranque del Mac."""
    try:
        libc = ctypes.CDLL(ctypes.util.find_library("c"))
        bufer, largo = ctypes.create_string_buffer(16), ctypes.c_size_t(16)
        if libc.sysctlbyname(b"kern.boottime", bufer, ctypes.byref(largo), None, ctypes.c_size_t(0)) != 0:
            return None
        return int.from_bytes(bufer.raw[:8], "little", signed=True)
    except (OSError, AttributeError):
        return None


def _carpeta_gpu() -> str | None:
    """La carpeta compartida de la caché: propia del usuario, sin enlaces y sin escritura de otros; si no, None."""
    import stat
    carpeta = os.environ.get(GPU_CARPETA) or f"/private/tmp/brida-hardware-{os.getuid()}"
    try:
        os.mkdir(carpeta, 0o700)
    except FileExistsError:
        pass
    except OSError:
        return None
    try:
        info = os.lstat(carpeta)
    except OSError:
        return None
    if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o022:
        return None
    return carpeta


def _salida_gpu() -> str:
    """La salida de `system_profiler SPDisplaysDataType -json`, fija, de la caché de la máquina o, como mucho una vez
    cada `GPU_INTERVALO_S` por arranque, de la llamada real. Sin caché utilizable no se llama: vacía."""
    import fcntl
    fija = os.environ.get(GPU_FIJA)
    if fija is not None:
        return _salida_fija(fija)
    carpeta = _carpeta_gpu()
    if carpeta is None:
        return ""
    arranque, ruta = _arranque(), os.path.join(carpeta, "gpu.json")

    def guardada() -> str | None:
        d = util.leer_json(ruta, None)
        if not isinstance(d, dict) or d.get("arranque") != arranque or not isinstance(d.get("salida"), str):
            return None
        t = d.get("t")
        if isinstance(t, bool) or not isinstance(t, (int, float)) or not util.reciente(t, GPU_INTERVALO_S):
            return None
        return d["salida"]

    salida = guardada()
    if salida is not None:
        return salida
    try:
        fd = os.open(os.path.join(carpeta, "gpu.lock"), os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW, 0o600)
    except OSError:
        return ""
    try:
        fcntl.flock(fd, fcntl.LOCK_EX)
        salida = guardada()   # quien tenía el cerrojo acaba de llamar: se reutiliza
        if salida is not None:
            return salida
        salida = _ejecutar(ORDEN_GPU)
        try:
            util.guardar_json(ruta, {"arranque": arranque, "t": time.time(), "salida": salida}, 0o600)
        except OSError:
            pass
        return salida
    except OSError:
        return ""
    finally:
        os.close(fd)


def _gpu() -> tuple[int | None, str | None]:
    """(núcleos, familia de Metal) de la primera GPU de `system_profiler` (ver `_salida_gpu`)."""
    import json
    crudo = _salida_gpu()
    try:
        for gpu in json.loads(crudo).get("SPDisplaysDataType", []):
            familia = gpu.get("spdisplays_mtlgpufamilysupport")
            nucleos = gpu.get("sppci_cores")
            return (int(nucleos) if nucleos is not None else None,
                    str(familia).replace("spdisplays_", "") if familia else None)
    except (ValueError, TypeError, AttributeError):
        pass
    return None, None


_METAL: dict | None = None


def metal() -> dict:
    """¿Hay Metal operativo en este Mac? `{"operativo", "familia"}`.

    Se pregunta a Metal por su dispositivo por defecto (la prueba que hace el sistema, no una inferencia por
    chip). Se mide una vez por proceso: no cambia sin reiniciar. Sin biblioteca o sin dispositivo, `operativo`
    es False; la admisión trata ese caso como «no lo sé» y falla cerrada.
    """
    global _METAL
    if _METAL is not None:
        return _METAL
    operativo = False
    try:
        biblioteca = ctypes.CDLL(ctypes.util.find_library("Metal"))
        biblioteca.MTLCreateSystemDefaultDevice.restype = ctypes.c_void_p
        operativo = bool(biblioteca.MTLCreateSystemDefaultDevice())
    except (OSError, AttributeError):
        operativo = False
    _METAL = {"operativo": operativo, "familia": _gpu()[1] if operativo else None}
    return _METAL


def _swap_gib() -> tuple[float | None, float | None]:
    """(usado, total) de la swap en GiB, o (None, None) si no se puede leer."""
    crudo = _ejecutar(["sysctl", "-n", "vm.swapusage"], 5.0)
    total = re.search(r"total = ([\d.]+)([KMG])", crudo)
    usado = re.search(r"used = ([\d.]+)([KMG])", crudo)
    if not total or not usado:
        return None, None
    escala = {"K": 1024**2, "M": 1024.0, "G": 1.0}
    return (round(float(usado.group(1)) / escala[usado.group(2)], 2),
            round(float(total.group(1)) / escala[total.group(2)], 2))


def memoria_medida() -> dict:
    """Memoria de este momento: total, disponible para el sistema y swap.

    Contrato: devuelve al menos `total_gib` y `disponible_gib`, o deja pasar la excepción de la lectura. No
    consulta ni altera `procesos.wired_gib`. `disponible_gib` viene de `procesos.memoria_disponible()` (libres +
    inactivas + especulativas + purgables), la misma lectura que usan las guardias. Si no se puede medir,
    `disponible_gib` es None y quien decide falla cerrado: nunca se supone memoria libre.
    """
    datos = procesos.memoria_disponible() or {}
    usado, total = _swap_gib()
    return {
        "total_gib": _ram_gib(),
        "disponible_gib": datos.get("disponible_gib"),
        "libre_gib": datos.get("libre_gib"),
        "swap_usado_gib": usado,
        "swap_total_gib": total,
        "medido": time.time(),
    }


_TOPE_METAL: list[float | None] = []


def _tope_de_metal() -> float | None:
    """`recommendedMaxWorkingSetSize` en GiB: lo que macOS deja tener a la vez a la gráfica de este Mac. Se le pregunta a
    Metal una vez por proceso; no se deduce de la RAM, porque cambia con el chip y con la versión de macOS."""
    if _TOPE_METAL:
        return _TOPE_METAL[0]
    tope = None
    try:
        crear = ctypes.CDLL(ctypes.util.find_library("Metal")).MTLCreateSystemDefaultDevice
        crear.restype = ctypes.c_void_p
        objc = ctypes.CDLL(ctypes.util.find_library("objc"))
        objc.sel_registerName.restype, objc.sel_registerName.argtypes = ctypes.c_void_p, [ctypes.c_char_p]
        enviar = ctypes.CFUNCTYPE(ctypes.c_uint64, ctypes.c_void_p, ctypes.c_void_p)(("objc_msgSend", objc))
        if grafica := crear():
            tope = enviar(grafica, objc.sel_registerName(b"recommendedMaxWorkingSetSize")) / 1024**3 or None
    except (OSError, AttributeError, TypeError):
        tope = None
    _TOPE_METAL.append(tope)
    return tope


def _tope_medido() -> float | None:
    """El tope de la gráfica o, con `BRIDA_HARDWARE_GPU`, el que diga su tercera parte: las pruebas no miran la de verdad."""
    fija = os.environ.get(GPU_FIJA)
    if fija is None:
        return _tope_de_metal()
    try:
        return float(fija.split(",")[2])
    except (IndexError, ValueError):
        return None


def tope_gpu_gib(datos: dict) -> float | None:
    """Lo que la gráfica puede tener a la vez, en GiB: el límite que alguien haya puesto en este Mac
    (`iogpu.wired_limit_mb`, que cambia sin reiniciar) o el que dio Metal al rehacer el perfil. `None` si no se sabe."""
    puesto = None if os.environ.get(GPU_FIJA) is not None else procesos.sysctl_u64("iogpu.wired_limit_mb")
    if puesto:
        return round(puesto / 1024, 1)
    valor = datos.get("tope_gpu_gib")
    return float(valor) if isinstance(valor, (int, float)) and not isinstance(valor, bool) and valor > 0 else None


def techos(ram_gib: float, tope_gpu_gib: float | None = None, reposo_gib: float = 0.0) -> tuple[float, float]:
    """(techo de la memoria fijada con un modelo más dentro, techo de la que ya hay para meter otro), en GiB.

    Se midieron en un Mac de 24 GiB (19,5 y 16) y escalan con la RAM. Donde la gráfica admite menos, manda ella: su tope es
    solo para los modelos y a la memoria fijada se le suma lo que tiene el sistema en reposo."""
    lleno, previo = ram_gib * 19.5 / 24.0, ram_gib * 16.0 / 24.0
    if tope_gpu_gib:
        lleno = min(lleno, tope_gpu_gib + reposo_gib)
    return round(lleno, 1), round(min(previo, lleno), 1)


def _reposo_estimado(ram_gib: float) -> float:
    return round(WIRED_REPOSO_DEFECTO_GIB * min(1.0, ram_gib / 32.0), 1)


def _con_techos(datos: dict) -> dict:
    """El perfil con los techos que valen ahora: el tope de la gráfica se puede cambiar sin reiniciar."""
    techo, previo = techos(float(datos["ram_gib"]), tope_gpu_gib(datos), float(datos.get("wired_reposo_gib") or 0))
    return {**datos, "techo_wired_gib": techo, "techo_wired_actual_gib": previo}


def _construir(ram_gib: float, anterior: dict) -> dict:
    medido = anterior.get("wired_reposo_gib")
    chip = _ejecutar(["sysctl", "-n", "machdep.cpu.brand_string"], 5.0) or None
    nucleos = _nucleos_gpu()
    if nucleos is None and anterior.get("chip") == chip:
        nucleos = anterior.get("gpu_nucleos")   # el mismo chip no cambia de núcleos: conserva el dato anterior
    return _con_techos({
        "version": VERSION_PERFIL,
        "generado": time.time(),
        "chip": chip,
        "arquitectura": platform.machine() or None,
        "ram_gib": ram_gib,
        "gpu_nucleos": nucleos,
        "metal": metal(),
        "ancho_banda_gbs": ancho_banda_gbs(chip),
        # Su sitio en el perfil; `_con_techos` les da el valor.
        "techo_wired_gib": None,
        "techo_wired_actual_gib": None,
        "wired_reposo_gib": medido if isinstance(medido, (int, float)) else _reposo_estimado(ram_gib),
        "wired_reposo_medido": bool(anterior.get("wired_reposo_medido", False)),
        "macos": _ejecutar(["sw_vers", "-productVersion"], 5.0) or None,
        "kernel_mayor": platform.release().split(".")[0] or None,
        "tope_gpu_gib": round(tope, 1) if (tope := _tope_medido()) else None,
    })


def perfil(refrescar: bool = False, *, guardar: bool = True) -> dict:
    """Perfil del hardware. Se lee de `hardware.json` salvo que falte, tenga más de 24 h, cambie la RAM, cambie
    la arquitectura o el kernel mayor (actualización de sistema), o se pida `refrescar`. Al rehacerlo se conserva
    el wired en reposo ya medido."""
    ruta = _ruta()
    guardado = util.leer_json(ruta, None)
    guardado = guardado if isinstance(guardado, dict) else {}
    ram = _ram_gib()
    vigente = (
        not refrescar
        and guardado.get("version") == VERSION_PERFIL
        and isinstance(guardado.get("ram_gib"), (int, float)) and abs(guardado["ram_gib"] - ram) < 0.01
        and guardado.get("arquitectura") == (platform.machine() or None)
        and guardado.get("kernel_mayor") == (platform.release().split(".")[0] or None)
        and isinstance(guardado.get("generado"), (int, float)) and util.reciente(guardado["generado"], CADUCIDAD_S)
        and "tope_gpu_gib" in guardado   # el de una versión anterior no lo trae
        and isinstance(guardado.get("wired_reposo_gib"), (int, float))
    )
    if vigente:
        return _con_techos(guardado)
    nuevo = _construir(ram, guardado)
    try:
        if guardar:
            util.guardar_json(ruta, nuevo)
    except OSError:
        pass   # sin escritura el perfil sigue siendo válido: solo se recalcula la próxima vez
    return nuevo


def anotar_wired_reposo(gib: float) -> dict:
    """Registra un wired visto con NINGÚN modelo cargado; se conserva el menor (es el suelo real del sistema).
    El primero sustituye al valor por defecto. Devuelve el perfil actualizado. El llamante es quien sabe que no hay
    modelos cargados: aquí no se comprueba."""
    datos = perfil()
    try:
        gib = round(float(gib), 1)
    except (TypeError, ValueError):
        return datos
    if gib <= 0:
        return datos
    if not datos.get("wired_reposo_medido") or gib < float(datos.get("wired_reposo_gib") or 0):
        datos = _con_techos({**datos, "wired_reposo_gib": gib, "wired_reposo_medido": True})
        try:
            util.guardar_json(_ruta(), datos)
        except OSError:
            pass
    return datos
