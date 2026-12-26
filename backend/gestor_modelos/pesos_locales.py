"""Archivos de modelos que ya están en este Mac y se pueden usar en vez de descargarlos.

Busca en las cachés de Hugging Face y en las carpetas de modelos de otras apps. Encontrar un archivo no lo da por bueno:
`adoptar` comprueba su huella antes de clonarlo a la caché de Brida, donde la cola de descargas lo reutiliza.
"""

from __future__ import annotations

import os
import subprocess

from . import aprovision_pesos, bibliotecas, gguf_locales, hf, rangos, rutas

PROFUNDIDAD, MAX_ENTRADAS = 6, 50_000


def _raices() -> list[str]:
    sueltas = [*bibliotecas.hubs(), *(raiz for _, raiz in gguf_locales._rutas_configuradas()[0]),
               *(b.imagen for b in bibliotecas.todas())]
    if not rutas.aislado():
        sueltas.insert(1, os.path.expanduser("~/.cache/huggingface/hub"))
    vistas, raices = set(), []
    for raiz in sueltas:
        real = rutas.realpath_acotado(os.path.abspath(raiz))
        if real and real not in vistas and rutas.es_directorio_acotado(real) == rutas.SI:
            vistas.add(real)
            raices.append(real)
    return raices


def _huella(archivo: dict) -> str:
    return archivo.get("sha256") or archivo["sha1"]


def blob(pieza: dict, archivo: dict) -> str:
    """Dónde deja la cola ese archivo: en la biblioteca vigente, con su huella por nombre."""
    return os.path.join(hf._carpeta_repo(rutas.HF_HUB, pieza["fuente"]["repo"]), "blobs", _huella(archivo))


def buscar(archivos: list[dict]) -> dict[str, str]:
    """`{huella: ruta}` de los archivos pedidos (con `ruta`, `bytes` y huella) que parecen estar ya en este Mac: por la
    huella que da nombre a los de una caché de Hugging Face, o por nombre y tamaño en el resto."""
    huellas = {_huella(a): a["bytes"] for a in archivos}
    nombres: dict[str, list[dict]] = {}
    for a in archivos:
        nombres.setdefault(os.path.basename(a["ruta"]), []).append(a)
    seguras, probables, entradas = {}, {}, 0
    for raiz in _raices():
        base = raiz.count(os.sep)
        for carpeta, dirs, ficheros in os.walk(raiz):
            entradas += len(ficheros) + len(dirs)
            if entradas > MAX_ENTRADAS:
                return {**probables, **seguras}
            dirs[:] = sorted(d for d in dirs if d != "snapshots") if carpeta.count(os.sep) - base < PROFUNDIDAD else []
            for nombre in ficheros:
                ruta = os.path.join(carpeta, nombre)
                if nombre in huellas and nombre not in seguras:
                    if os.path.isfile(ruta) and os.path.getsize(ruta) == huellas[nombre]:
                        seguras[nombre] = ruta
                for a in nombres.get(nombre, ()):
                    if _huella(a) not in probables and os.path.isfile(ruta) and os.path.getsize(ruta) == a["bytes"]:
                        probables[_huella(a)] = os.path.realpath(ruta)
    return {**probables, **seguras}


def _coincide(ruta: str, archivo: dict) -> bool:
    if archivo.get("sha256"):
        return hf.sha256_archivo(ruta) == archivo["sha256"]
    return aprovision_pesos._huella_git(ruta) == archivo["sha1"]


def _clonar(origen: str, destino: str) -> None:
    """En el mismo volumen APFS comparte los bloques y no ocupa nada; entre volúmenes, copia."""
    os.makedirs(os.path.dirname(destino), exist_ok=True)
    temporal = f"{destino}.adoptado-{os.getpid()}"
    try:
        subprocess.run(["/bin/cp", "-c", "--", origen, temporal], check=True, stdin=subprocess.DEVNULL,
                       capture_output=True)
        os.replace(temporal, destino)
    finally:
        if os.path.lexists(temporal):
            os.unlink(temporal)


def adoptar(pieza: dict, encontrados: dict[str, str] | None = None) -> int:
    """Pone en la caché de Brida los archivos de `pieza` (un modelo o una dependencia del catálogo) que ya estén en el Mac
    con su huella exacta. Devuelve los bytes que ya no hace falta descargar. Nunca toca el original."""
    pendientes = _ausentes(_vigente(pieza), pieza)
    encontrados = buscar(pendientes) if encontrados is None else encontrados
    adoptados = 0
    for a in pendientes:
        origen = encontrados.get(_huella(a))
        destino = blob(pieza, a)
        if not origen or not _coincide(origen, a):
            continue
        if os.path.realpath(origen) != os.path.realpath(destino):
            _clonar(origen, destino)
        rangos._enlazar(destino, _en(_vigente(pieza), a))
        adoptados += a["bytes"]
    return adoptados


def _vigente(pieza: dict) -> str:
    """La instantánea de la biblioteca vigente, donde se escribe lo nuevo."""
    return os.path.join(hf._carpeta_repo(rutas.HF_HUB, pieza["fuente"]["repo"]), "snapshots", pieza["fuente"]["revision"])


def _en(instantanea: str, archivo: dict) -> str:
    return os.path.join(instantanea, *archivo["ruta"].split("/"))


def en_cache(pieza: dict, archivo: dict) -> str:
    """Dónde está el archivo en la instantánea que carga el motor, sea de la biblioteca que sea."""
    return _en(bibliotecas.snapshot(pieza["fuente"]["repo"], pieza["fuente"]["revision"]), archivo)


def _ausentes(instantanea: str, pieza: dict) -> list[dict]:
    """Los que no están ahí con su tamaño. La huella se comprobó al ponerlos."""
    return [a for a in pieza["archivos"]
            if not os.path.isfile(ruta := _en(instantanea, a)) or os.path.getsize(ruta) != a["bytes"]]


def faltan(pieza: dict, *, solo_vigente: bool = False) -> list[dict]:
    """Los archivos de `pieza` que hay que poner en la biblioteca vigente: ninguno si la que cargaría el motor ya
    está completa, sea de la biblioteca que sea. Con `solo_vigente` tiene que quedar en la vigente."""
    if not solo_vigente and not _ausentes(bibliotecas.snapshot(pieza["fuente"]["repo"], pieza["fuente"]["revision"]), pieza):
        return []
    return _ausentes(_vigente(pieza), pieza)
