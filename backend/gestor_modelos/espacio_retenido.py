"""Archivos ya borrados que un programa mantiene abiertos: no se ven en ninguna carpeta y siguen ocupando.

Es lo que explica que el disco esté más lleno de lo que suman sus carpetas. Solo informa: dice qué programa los retiene
y qué hacer. Brida no cierra programas ajenos. Si es un motor suyo, basta con apagar el modelo."""

from __future__ import annotations

import ctypes
import os
import re
import struct
import subprocess

from . import conversaciones_disco, idioma
from .tabla_procesos import ruta_lsof, salida_ps, salida_ps_pid

VERSION_CONTRATO = 1
MINIMO_BYTES = 10 * 1000 ** 3    # por debajo no merece un aviso
MINIMO_ARCHIVO = 50 * 1000 ** 2
_PROC_PIDFDVNODEPATHINFO = 2     # sys/proc_info.h
_BLOQUES_EN = 24 + 96            # proc_fileinfo (24) y, dentro de vinfo_stat, `vst_blocks`


def _ocupa(pid: int, descriptor: str, tamano: int) -> int:
    """Lo que ocupa de verdad: un archivo con huecos dice medir más. Sin permiso para mirarlo vale su tamaño."""
    if not descriptor.isdigit():
        return tamano
    buf = ctypes.create_string_buffer(2048)
    try:
        leidos = ctypes.CDLL("/usr/lib/libproc.dylib").proc_pidfdinfo(
            pid, int(descriptor), _PROC_PIDFDVNODEPATHINFO, buf, len(buf))
    except OSError:
        return tamano
    return struct.unpack_from("=q", buf.raw, _BLOQUES_EN)[0] * 512 if leidos > _BLOQUES_EN + 8 else tamano


def _abiertos(texto: str) -> list[dict]:
    """Los archivos de `lsof +L1 -F pftDsin`, uno por cada disco e inodo aunque lo tengan abierto varios procesos."""
    vistos: dict[tuple[str, str], dict] = {}
    pid, actual = 0, {}

    def cerrar() -> None:
        if actual.get("t") == "REG" and int(actual.get("s") or 0) >= MINIMO_ARCHIVO:
            vistos.setdefault((actual.get("D", ""), actual.get("i", "")), {
                "pid": pid, "descriptor": actual["f"], "tamano": int(actual["s"]), "ruta": actual.get("n", "")})

    for linea in texto.splitlines():
        campo, valor = linea[:1], linea[1:]
        if campo in ("p", "f"):
            cerrar()
            actual = {"f": valor} if campo == "f" else {}
            pid = int(valor) if campo == "p" else pid
        elif actual:
            actual[campo] = valor
    cerrar()
    return list(vistos.values())


def _programa(ruta: str, pid: int) -> tuple[str, bool]:
    """`(nombre para la persona, si es parte de macOS)`."""
    app = re.search(r"/([^/]+)\.app/", ruta)
    nombre = app[1] if app else os.path.basename(ruta) or str(pid)
    return nombre, ruta.startswith(("/System/", "/usr/libexec/", "/usr/sbin/", "/usr/bin/", "/sbin/"))


def _modelo(rutas: list[str], catalogo: dict) -> str | None:
    """El modelo de Brida cuyas conversaciones están en alguna de esas rutas."""
    for fila in conversaciones_disco.carpetas(catalogo):
        for base in {fila["ruta"], os.path.realpath(fila["ruta"])}:
            if any(r.startswith(base + os.sep) for r in rutas):
                return fila["modelo"]
    return None


def _que_hacer(programa: str, del_sistema: bool) -> str:
    if programa == "useractivityd":
        return idioma.texto("retenido_portapapeles")
    return idioma.texto("retenido_sistema") if del_sistema else idioma.texto("retenido_programa", programa=programa)


def estado(*, listar=None, orden_de=None, ocupa=_ocupa) -> dict:
    """`espacio-retenido --json`: qué programas retienen espacio de archivos borrados, de más a menos."""
    base = {"version_contrato": VERSION_CONTRATO, "error": None, "bytes": 0, "avisar": False, "programas": []}
    try:
        texto = (listar or (lambda: salida_ps([ruta_lsof(), "-nP", "+L1", "-F", "pftDsin"], exacta=True, timeout=20)))()
    except (OSError, subprocess.SubprocessError) as error:
        return {**base, "estado": "sin_dato", "error": {"codigo": "procesos", "mensaje": type(error).__name__}}
    orden_de = orden_de or (lambda pid: salida_ps_pid(pid, "comm=", exacta=True, timeout=5).strip())
    por_pid: dict[int, list[dict]] = {}
    for archivo in _abiertos(texto):
        por_pid.setdefault(archivo["pid"], []).append(archivo)
    catalogo, programas = conversaciones_disco._catalogo(), []
    for pid, archivos in por_pid.items():
        total = sum(ocupa(pid, a["descriptor"], a["tamano"]) for a in archivos)
        try:
            nombre, del_sistema = _programa(orden_de(pid), pid)
        except (OSError, subprocess.SubprocessError):
            nombre, del_sistema = str(pid), False
        modelo = _modelo([a["ruta"] for a in archivos], catalogo)
        spec = catalogo.get(modelo) or {}
        programas.append({"programa": nombre, "pid": pid, "bytes": total, "del_sistema": del_sistema, "modelo": modelo,
                          "nombre_modelo": (spec.get("nombre") or modelo) if modelo else None,
                          "que_hacer": idioma.texto("retenido_modelo", modelo=spec.get("nombre") or modelo) if modelo
                          else _que_hacer(nombre, del_sistema)})
    programas = sorted((p for p in programas if p["bytes"] >= MINIMO_ARCHIVO), key=lambda p: -p["bytes"])
    total = sum(p["bytes"] for p in programas)
    return {**base, "estado": "ok", "bytes": total, "avisar": total >= MINIMO_BYTES, "programas": programas}
