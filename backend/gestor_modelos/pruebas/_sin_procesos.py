"""Una tabla de procesos vacía para las pruebas que miran quién usa un modelo: la de este Mac puede nombrar cualquier cosa.
`lsof` sigue siendo el de verdad."""
from __future__ import annotations

from unittest import mock

from gestor_modelos import pesos_en_uso, tabla_procesos


def _salida(orden, **opciones):
    return "" if orden[0] == "ps" else tabla_procesos.salida_ps(orden, **opciones)


def poner(prueba) -> None:
    parche = mock.patch.object(pesos_en_uso, "salida_ps", _salida)
    parche.start()
    prueba.addCleanup(parche.stop)
