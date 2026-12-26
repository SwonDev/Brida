"""La edad de lo guardado, que se mira en un solo sitio.

El servidor de herramientas (`App/mcp/brida_mcp`) usa este mismo archivo por un enlace: por eso no importa nada de Brida.
En Rust es `brida_nucleo::util::reciente`.
"""
from __future__ import annotations

import time

# Lo que puede adelantarse una marca sin que el reloj esté mal: otra pasada la escribió después de leerse la hora.
MARGEN_RELOJ_S = 5.0


def reciente(marca, plazo: float, ahora: float | None = None) -> bool:
    """Si `marca` (segundos desde 1970; vacía, nunca) es de hace menos de `plazo` segundos.

    Una marca en el futuro no es reciente: se escribió con el reloj adelantado, y esperar a alcanzarla dejaría parado lo
    que depende de ella. Toda edad de algo guardado se mira aquí (`scripts/guarda-relojes.py`)."""
    edad = (time.time() if ahora is None else ahora) - float(marca or 0)
    return -MARGEN_RELOJ_S <= edad < plazo
