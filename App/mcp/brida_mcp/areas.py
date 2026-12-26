"""Qué herramientas ve el modelo en cada momento.

El catálogo entero no cabe en el contexto de un modelo local, y elegir entre cien herramientas falla más
que elegir entre veinte. El modelo ve siempre las del núcleo y las de una sola área; `abrir_area` cambia
de área y el servidor avisa al harness de que la lista cambió. El área decide lo que se enseña, nunca lo
que se permite: de eso se encargan el nivel, la firma y la lista de la persona.
"""

from __future__ import annotations

from typing import Iterable, Mapping

from .nucleo import Vetado

NUCLEO = "nucleo"
ABRIR = "abrir_area"
# Lo lee el modelo con la lista ya cambiada: sin decírselo, alguno espera a otro mensaje para usarlas.
LISTAS = "Ya las tienes: llama ahora a la que haga falta."
# Con una persona que usa pocas herramientas no hace falta abrir nada: caben todas a la vez.
MAX_DIRECTAS = 12


class Areas:
    """`por_herramienta` asigna a cada herramienta su área; `permitidas`, las de la persona o `None`."""

    def __init__(self, por_herramienta: Mapping[str, str], permitidas: Iterable[str] | None = None):
        self._areas = dict(por_herramienta)
        self._permitidas = None if permitidas is None else frozenset(permitidas)
        self._abierta: str | None = None
        self._retenida: str | None = None
        fuera = [nombre for nombre, area in self._areas.items() if area != NUCLEO and self.permitida(nombre)]
        self._directas = self._permitidas is not None and len(fuera) <= MAX_DIRECTAS
        self._anunciadas = self._visibles()

    def permitida(self, nombre: str) -> bool:
        """`abrir_area` no actúa sobre nada: la persona no tiene que elegirla."""
        return self._permitidas is None or nombre in self._permitidas or nombre == ABRIR

    def visible(self, nombre: str) -> bool:
        if not self.permitida(nombre):
            return False
        if nombre == ABRIR:
            return not self._directas
        area = self._areas.get(nombre, NUCLEO)
        return self._directas or nombre == self._retenida or area in (NUCLEO, self._abierta)

    def abrir(self, area: str) -> dict:
        """Cambia el área abierta y dice qué herramientas trae."""
        nombres = [nombre for nombre, suya in self._areas.items() if suya == area and self.permitida(nombre)]
        if not nombres:
            raise Vetado("esta conversación no puede usar las herramientas de esa área")
        self._abierta = area
        return {"area": area, "herramientas": nombres, "aviso": LISTAS}

    def retener(self, nombre: str | None) -> None:
        """Mantiene a la vista la herramienta que espera a la persona, sin el resto de su área: el modelo la repite."""
        self._retenida = nombre

    def consumir_cambio(self) -> bool:
        """Si la lista cambió desde la última vez que se preguntó."""
        antes, self._anunciadas = self._anunciadas, self._visibles()
        return antes != self._anunciadas

    def _visibles(self) -> frozenset[str]:
        return frozenset(nombre for nombre in self._areas if self.visible(nombre))
