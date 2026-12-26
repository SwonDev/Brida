"""Los programas que aún arrancan el gestor de motores de una Brida anterior pasan a usar el de la app.

Las versiones anteriores copiaban `mcode-servidor` a `~/.local/bin`, y hay programas y tareas que lo siguen abriendo por
esa ruta. Aquella copia no conoce la clave con la que arrancan ahora los motores (`claves_motor`): recibe un 401 y el
programa se queda sin modelo. Aquí la copia se guarda aparte y en su sitio queda un enlace al gestor de la app, así que
no hay que tocar la configuración de ningún programa y las próximas versiones ya no la dejan atrás.

Quien la tenía abierta sigue con el código anterior en memoria: se relanza en cuanto deja de atender a alguien. De las
tareas de Brida se encarga `agentes_brida`; aquí, las ajenas y los gestores que abrió un programa por su cuenta.
"""
from __future__ import annotations

import contextlib
import hashlib
import os
import re
import shutil
import signal
import time

from . import rutas, tabla_procesos, util

ORDEN = "mcode-servidor"
# Con lo que empiezan todas las versiones que se copiaron. Un lanzador de la persona que solo nombre el gestor no se toca.
_CABECERA = re.compile(rb'#![^\n]*\n"""Gestor de modelos locales para MiniMax Code')
_MAX_BYTES = 128 * 1024 * 1024


def ruta() -> str:
    return os.path.join(rutas.H, ".local", "bin", ORDEN)


def _carpeta() -> str:
    return os.path.join(os.path.dirname(rutas.PARADAS_DELIBERADAS), "gestor-anterior")


def _marca() -> str:
    return os.path.join(_carpeta(), "sustituido.json")


def _relevadas() -> str:
    return os.path.join(_carpeta(), "relevadas.json")


def _copia() -> bytes | None:
    """El gestor de Brida copiado en esa ruta; None si hay un enlace, otro programa o nada."""
    archivo = ruta()
    if os.path.islink(archivo) or not os.path.isfile(archivo) or os.path.getsize(archivo) > _MAX_BYTES:
        return None
    with open(archivo, "rb") as f:
        contenido = f.read()
    return contenido if _CABECERA.match(contenido) else None


def _guardar_copia(huella: str) -> str:
    """Dónde queda la copia. Su nombre sale del contenido: repetirlo tras un fallo no deja otra."""
    guardada = os.path.join(_carpeta(), f"{ORDEN}.{huella[:16]}")
    if not os.path.isfile(guardada):
        os.makedirs(_carpeta(), mode=0o700, exist_ok=True)
        parcial = f"{guardada}.parcial"
        shutil.copy2(ruta(), parcial)
        os.replace(parcial, guardada)
    return guardada


def _es_enlace_roto() -> bool:
    """El enlace a una Brida que ya no está ahí: la persona la movió de carpeta o la sustituyó."""
    archivo = ruta()
    if not os.path.islink(archivo) or os.path.exists(archivo):
        return False
    return os.readlink(archivo).endswith(f".app/Contents/Resources/backend/bin/{ORDEN}")


def _enlazar(destino: str) -> None:
    archivo = ruta()
    provisional = os.path.join(os.path.dirname(archivo), f".{ORDEN}.{os.getpid()}")
    os.symlink(destino, provisional)
    try:
        os.replace(provisional, archivo)
    except OSError:
        os.unlink(provisional)
        raise


def sustituir() -> dict | None:
    """Pone el enlace al gestor de la app donde había una copia; `{ruta, copia}`, o None si no hacía falta.

    Una copia ya relevada que vuelve a estar ahí la ha repuesto la persona: se queda. `OSError` si no se puede cambiar."""
    destino = rutas.orden_propia(ORDEN)
    if not os.path.isfile(destino):
        return None
    if _es_enlace_roto():
        _enlazar(destino)
        return None
    contenido = _copia()
    if contenido is None:
        return None
    huella = hashlib.sha256(contenido).hexdigest()
    relevadas = util.leer_json(_relevadas(), []) or []
    if huella in relevadas:
        return None
    copia = _guardar_copia(huella)
    # La marca va antes que el enlace: si algo lo corta, quien siga con la copia abierta se relanza igualmente.
    util.guardar_json(_marca(), {"el": time.time(), "copia": copia})
    try:
        _enlazar(destino)
    except OSError:
        olvidar_sustitucion()   # la copia sigue en su sitio: relanzar a quien la usa no cambiaría nada
        raise
    util.guardar_json(_relevadas(), [*relevadas, huella])
    return {"ruta": ruta(), "copia": copia}


def _es_enlace_propio() -> bool:
    return os.path.islink(ruta()) and os.readlink(ruta()) == rutas.orden_propia(ORDEN)


def puesto() -> dict:
    """Lo que quita `retirar_enlace`, para poder devolverlo con `reponer`."""
    return {"enlace": _es_enlace_propio(), "relevadas": util.leer_json(_relevadas(), []) or []}


def reponer(previo: dict, *, con_relevadas: bool) -> None:
    """Lo que hubiera ahora en esa ruta lo ha puesto la persona: se queda."""
    if previo["enlace"] and not os.path.lexists(ruta()):
        os.makedirs(os.path.dirname(ruta()), exist_ok=True)
        _enlazar(rutas.orden_propia(ORDEN))
    if con_relevadas and previo["relevadas"] and not os.path.exists(_relevadas()):
        util.guardar_json(_relevadas(), previo["relevadas"])


def retirar_enlace() -> None:
    """Al desinstalar Brida, el enlace no debe quedar apuntando a una app borrada."""
    if _es_enlace_propio():
        os.unlink(ruta())
    with contextlib.suppress(FileNotFoundError):
        os.unlink(_relevadas())   # si vuelve a instalarse una Brida anterior, su copia es nueva


# ── Quien la tenía abierta ───────────────────────────────────────────────────────────────────────────────────

# Lo que va delante de la copia cuando se está ejecutando: nada o su intérprete. Quien la tiene abierta para leerla no cuenta.
_INTERPRETE = re.compile(r"(?:.*/)?python[\w.-]*(?: -\S+)*", re.I)


def argumentos_de(orden: str) -> list[str] | None:
    """Lo que va detrás de la copia en una orden que la ejecuta; None si no la ejecuta."""
    delante, copia, detras = orden.partition(ruta())
    delante = delante.strip()
    if not copia or (detras and not detras[0].isspace()) or (delante and not _INTERPRETE.fullmatch(delante)):
        return None
    return detras.split()


def puerto_de(argumentos: list[str]) -> int | None:
    """Dónde preguntar si ese gestor está atendiendo a alguien; None si no se sabe."""
    from .estado import instancias
    pares = dict(zip(argumentos, argumentos[1:]))
    if (puerto := pares.get("--puerto", "")).isdigit():
        return int(puerto)
    return (instancias().get(pares.get("--instancia", "mcode")) or (None,))[0]


def _segundos(etime: str) -> int:
    """Lo que lleva abierto un proceso según `ps`: `[[días-]horas:]minutos:segundos`."""
    dias, _, reloj = etime.rpartition("-")
    total = 0
    for parte in reloj.split(":"):
        total = total * 60 + int(parte)
    return int(dias or 0) * 86400 + total


def abiertos(*, ahora: float | None = None) -> list[tuple[int, list[str]]]:
    """`(pid, argumentos)` de los gestores que se abrieron con la copia antes de sustituirla."""
    desde = (util.leer_json(_marca(), {}) or {}).get("el")
    if not isinstance(desde, (int, float)):
        return []
    ahora = time.time() if ahora is None else ahora
    encontrados = []
    for linea in tabla_procesos.salida_ps(["ps", "-axo", "pid=,uid=,etime=,command="], exacta=True).splitlines():
        campos = linea.split(None, 3)
        # reloj: es la hora a la que arrancó un proceso, no una edad
        if len(campos) < 4 or int(campos[1]) != os.getuid() or ahora - _segundos(campos[2]) >= desde:
            continue
        if (argumentos := argumentos_de(campos[3])) is not None:
            encontrados.append((int(campos[0]), argumentos))
    return encontrados


def cerrar(pid: int) -> None:
    """Pide al gestor anterior que se cierre; el programa que lo abrió abre el de la app cuando lo necesita."""
    with contextlib.suppress(ProcessLookupError):
        os.kill(pid, signal.SIGTERM)


def olvidar_sustitucion() -> None:
    with contextlib.suppress(FileNotFoundError):
        os.unlink(_marca())
