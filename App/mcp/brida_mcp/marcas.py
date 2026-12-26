"""Lo que ya ha entrado en la conversación: algo de la persona y texto escrito por otros.

El servidor lo anota al leerlo y la app, cuando llega por otro lado: un documento, una imagen, una búsqueda suya o una
conversación que se retoma con otro servidor. La app deja un archivo vacío por marca en la carpeta de la sesión, y así vale
también con la sesión ya abierta. Una marca puesta no se quita, salvo `HABLADO`: dice cómo se pide el turno en marcha.
"""

import logging
from pathlib import Path

log = logging.getLogger("brida_mcp")

VARIABLE_MARCAS = "BRIDA_MARCAS_SESION"
DE_FUERA = "texto-de-fuera"
PRIVADO = "algo-privado"
HABLADO = "de-viva-voz"


class Marcas:
    def __init__(self, carpeta: str | None = None):
        self._carpeta = Path(carpeta) if carpeta else None
        self._puestas: set[str] = set()

    def poner(self, marca: str) -> None:
        if marca in self._puestas:
            return
        self._puestas.add(marca)
        if self._carpeta is not None:
            try:
                (self._carpeta / marca).touch(mode=0o600)
            except OSError:
                log.warning("no se pudo guardar la marca %s de la sesión", marca)

    def puesta(self, marca: str) -> bool:
        """Sin la carpeta que dijo la app no se sabe qué ha entrado: cuenta como puesta."""
        if marca not in self._puestas and self._carpeta is not None and (
                not self._carpeta.is_dir() or (self._carpeta / marca).exists()):
            self._puestas.add(marca)
        return marca in self._puestas

    def hablando(self) -> bool:
        """Lo que se pide ahora se ha oído, no leído. La app la pone y la quita en cada turno, así que se mira cada vez."""
        return self._carpeta is not None and (not self._carpeta.is_dir() or (self._carpeta / HABLADO).exists())
