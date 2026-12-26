"""Los textos guardados que salieron de una conversación con texto de otros: al volver a leerlos, la marcan también.

Un recuerdo, un prompt, las instrucciones de un proyecto o la descripción de una imagen se guardan en un sitio y se leen en otra
conversación. En vez de una marca en cada almacén hay un registro común con la huella de cada texto y de cada una de sus
líneas, nunca el texto. Lo escriben este servidor, al guardar algo desde una conversación marcada, y la app, con «Recordar»,
«Copiar» y lo que llega en un archivo. Si la persona reescribe el texto deja de coincidir, y vuelve a ser suyo.

La misma regla está en `procedencia.rs` y en `ProcedenciaTextos.swift`, con las muestras de `procedencia-textos.json`.
"""

import hashlib
import json
import os
import re
import unicodedata
from pathlib import Path
from typing import Any, Iterable, Iterator

from .texto_ajeno import sin_marcas_de_turno

ARCHIVO = "textos-de-fuera.txt"
MINIMO = 8
_EMPIEZA_ELEMENTO = re.compile(r"^[-·•] ")


def _limpio(texto: str) -> str:
    return " ".join("".join(" " if unicodedata.category(c) == "Cc" else c for c in texto).split())


def _cuenta(texto: str) -> bool:
    """Un nombre suelto o un identificador no dicen qué hacer, y coincidirían con cualquier cosa."""
    return len(texto) >= MINIMO and (" " in texto or any(ord(c) >= 0x2E80 for c in texto))


def _lineas(texto: str) -> list[str]:
    texto = sin_marcas_de_turno(texto)
    return [texto, *texto.split("\n")]


def huellas_de(texto: str) -> set[str]:
    """Las de un texto que se guarda: entero y línea a línea."""
    return _huellas(_lineas(texto))


def huellas_leidas(texto: str) -> set[str]:
    """Las de un texto que se lee, que puede venir tras su etiqueta o dentro de una lista."""
    trozos = []
    for linea in _lineas(texto):
        suelta = _EMPIEZA_ELEMENTO.sub("", linea)
        trozos += [linea, suelta, suelta.partition(": ")[2], *suelta.split(", "), *suelta.split(" · ")]
    return _huellas(trozos)


def _huellas(trozos: Iterable[str]) -> set[str]:
    return {hashlib.sha256(limpio.encode("utf-8", "surrogatepass")).hexdigest()
            for limpio in map(_limpio, trozos) if _cuenta(limpio)}


def textos_en(valor: Any) -> Iterator[str]:
    if isinstance(valor, str):
        yield valor
    elif isinstance(valor, dict):
        for parte in valor.values():
            yield from textos_en(parte)
    elif isinstance(valor, list):
        for parte in valor:
            yield from textos_en(parte)


class Procedencia:
    def __init__(self, directorio: Path):
        self._archivo = Path(directorio) / ARCHIVO

    def anotar(self, textos: Iterable[str]) -> None:
        """Lanza `OSError` si no se puede: quien guarda no sigue."""
        nuevas = set().union(*map(huellas_de, textos)) - self._leer()
        if not nuevas:
            return
        self._archivo.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        descriptor = os.open(self._archivo, os.O_WRONLY | os.O_APPEND | os.O_CREAT, 0o600)
        with os.fdopen(descriptor, "wb") as archivo:
            archivo.write("".join(f"{huella}\n" for huella in sorted(nuevas)).encode())

    def reconoce(self, valor: Any) -> bool:
        """Si algún texto de esa respuesta salió de una conversación marcada. Un registro que no se puede leer no lo descarta."""
        try:
            conocidas = self._leer()
        except OSError:
            return True
        return bool(conocidas) and any(not conocidas.isdisjoint(huellas_leidas(texto)) for texto in textos_en(valor))

    def _leer(self) -> set[str]:
        try:
            return set(self._archivo.read_text(encoding="ascii", errors="replace").split())
        except FileNotFoundError:
            return set()
