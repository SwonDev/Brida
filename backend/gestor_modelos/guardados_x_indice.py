"""El índice por significado de lo guardado de X: un vector por publicación, hecho con el EmbeddingGemma de este Mac.

Vive en `rutas.estado("busqueda/guardados-x.json")` (0600) y no lleva texto: solo el id de cada publicación, la huella de
lo que se leyó de ella y su vector. Se pone al día al buscar, sin sondear: se rehace lo que cambia, se quita lo que ya no
está guardado y se añade lo nuevo hasta `PLAZO_S`. Lo que no quepa en ese plazo queda para la búsqueda siguiente y se dice
cuánto es (`sin_indexar`). El texto solo sale al servicio de 127.0.0.1, con la misma regla que el historial del chat.
"""
from __future__ import annotations

import array
import base64
import binascii
import hashlib
import json
import logging
import math
import os
import stat
import time
from dataclasses import dataclass
from typing import Mapping

from . import rutas, util

VERSION, MODELO = 1, "embeddinggemma-2"
PLAZO_S, LOTE = 10.0, 64
# Un lote que falla se parte para dar con la publicación que lo estropea. Con más fallos, el que no va es el servicio.
MAX_FALLOS = 8
MAX_BYTES = 128 * 1024 * 1024

_log = logging.getLogger(__name__)


@dataclass(frozen=True)
class Parecidos:
    """Cuánto se parece cada publicación a la consulta; `None` si no se pudo buscar por significado."""

    puntuaciones: dict[str, float] | None
    sin_indexar: int = 0


def _ruta() -> str:
    return rutas.estado("busqueda/guardados-x.json")


def _huella(texto: str) -> str:
    return hashlib.sha256(texto.encode("utf-8", "replace")).hexdigest()


def _unitario(vector: list[float]) -> array.array | None:
    """El vector con norma 1, para que el producto escalar sea el coseno; `None` si no se puede usar."""
    norma = math.hypot(*vector)
    return array.array("f", (v / norma for v in vector)) if math.isfinite(norma) and norma else None


def _cargar() -> dict[str, tuple[str, array.array]]:
    """{id: (huella, vector)}. Un índice que no se entiende se rehace."""
    try:
        descriptor = os.open(_ruta(), os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC)
        with os.fdopen(descriptor, "rb") as archivo:
            estado = os.fstat(archivo.fileno())
            if not stat.S_ISREG(estado.st_mode) or estado.st_size > MAX_BYTES:
                return {}
            datos = json.load(archivo)
        if datos["version"] != VERSION or datos["modelo"] != MODELO:
            return {}
        indice = {}
        for ident, (huella, codificado) in datos["publicaciones"].items():
            vector = array.array("f")
            vector.frombytes(base64.b64decode(codificado, validate=True))
            indice[ident] = (str(huella), vector)
        return indice
    except FileNotFoundError:
        return {}
    except (OSError, ValueError, TypeError, KeyError, AttributeError, binascii.Error) as error:
        _log.warning("el índice de lo guardado de X se rehace: %s", type(error).__name__)
        return {}


def _guardar(indice: Mapping[str, tuple[str, array.array]]) -> None:
    ruta = _ruta()
    os.makedirs(os.path.dirname(ruta), exist_ok=True)
    os.chmod(os.path.dirname(ruta), 0o700)
    util.guardar_json(ruta, {"version": VERSION, "modelo": MODELO, "publicaciones": {
        ident: [huella, base64.b64encode(vector.tobytes()).decode("ascii")] for ident, (huella, vector) in indice.items()}},
        modo=0o600)


def _pedir(url: str, textos: list[str], tarea: str, limite: float) -> list[array.array | None] | None:
    from . import busqueda_semantica as semantica

    restante = limite - time.monotonic()
    if restante <= 0.05:
        return None
    respuesta = semantica._post_embeddings(url, {"model": f"{MODELO}:{tarea}", "input": textos, "task": tarea}, restante)
    vectores = semantica._extraer_vectores(respuesta, len(textos))
    return None if vectores is None else [_unitario(v) for v in vectores]


def _completar(url: str, indice: dict[str, tuple[str, array.array]], faltan: list[tuple[str, str]], limite: float) -> None:
    """Añade a `indice` las publicaciones que faltan, en su orden, mientras quede tiempo para otro lote."""
    tamano, fallos, tardo = LOTE, 0, 0.0
    while faltan and fallos <= MAX_FALLOS and limite - time.monotonic() > tardo:
        lote, inicio = faltan[:tamano], time.monotonic()
        vectores = _pedir(url, [texto for _, texto in lote], "document", limite)
        if vectores is None:
            fallos += 1
            if len(lote) == 1:
                faltan = faltan[1:]
            tamano = LOTE if len(lote) == 1 else max(1, len(lote) // 4)
            continue
        tardo = time.monotonic() - inicio
        indice.update((ident, (_huella(texto), vector)) for (ident, texto), vector in zip(lote, vectores) if vector is not None)
        faltan = faltan[len(lote):]


def vectores(textos: list[str], plazo_s: float) -> list[array.array | None] | None:
    """Un vector de cada texto, sin guardarlos; `None` si el servicio de este Mac no contesta a tiempo. Para comparar
    lo que se encuentra fuera con lo guardado (`descubrir_x`)."""
    from . import busqueda_semantica as semantica

    limite, url, salida = time.monotonic() + plazo_s, semantica._url_servicio(), []
    if not semantica._loopback_conversaciones(url):
        return None
    for inicio in range(0, len(textos), LOTE):
        lote = _pedir(url, textos[inicio:inicio + LOTE], "document", limite)
        if lote is None:
            return None
        salida += lote
    return salida


def parecidos(consulta: str, textos: Mapping[str, str]) -> Parecidos:
    """Compara la consulta con `textos` ({id: lo que se lee de esa publicación}), que son todas las guardadas: lo que no
    esté ahí sale del índice. Se indexan en el orden en que vienen."""
    from . import busqueda_semantica as semantica

    limite = time.monotonic() + PLAZO_S
    url = semantica._url_servicio()
    pedida = _pedir(url, [consulta], "query", limite) if textos and semantica._loopback_conversaciones(url) else None
    buscada = pedida[0] if pedida else None
    indice: dict[str, tuple[str, array.array]] = {}
    try:
        with util.cerrojo(_ruta() + ".lock", plazo_s=1.0, no_seguir=True) as turno:
            previo = _cargar()
            indice.update((ident, previo[ident]) for ident, texto in textos.items()
                          if ident in previo and previo[ident][0] == _huella(texto)
                          and (buscada is None or len(previo[ident][1]) == len(buscada)))
            quedaban = len(indice)
            # Si otra búsqueda lo está poniendo al día, esta usa lo que ya hay.
            if turno.adquirido:
                if buscada is not None:
                    _completar(url, indice, [(i, t) for i, t in textos.items() if i not in indice], limite)
                if len(indice) != quedaban or quedaban != len(previo):
                    _guardar(indice)
    except OSError as error:   # sin poder escribirlo se busca igual, con lo que se haya podido leer
        _log.warning("no se pudo poner al día el índice de lo guardado de X: %s", type(error).__name__)
    if buscada is None:
        return Parecidos(None, len(textos) - len(indice))
    consulta_vector = buscada.tolist()
    return Parecidos({ident: math.sumprod(consulta_vector, vector) for ident, (_, vector) in indice.items()
                      if len(vector) == len(buscada)}, len(textos) - len(indice))
