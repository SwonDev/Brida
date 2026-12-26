"""Ayuda y opciones desconocidas de los CLI del gestor, resueltas antes de tocar estado.

Regla única (incidencia de `modelos-control liberar --help`): `-h`, `--help` y `help`
muestran la ayuda y salen con 0; cualquier opción desconocida muestra la ayuda y sale con
2. Se comprueba al principio de `main`, antes de leer el catálogo, coger cerrojos o
escribir nada, para que una errata no ejecute una orden destructiva o de estado.
"""
from __future__ import annotations

import os
import sys

from . import rutas

AYUDA = ("-h", "--help", "help")


def revisar(nombre: str, argv: list[str], ayuda: str, conocidas: set[str] | frozenset[str] = frozenset(),
            valores: set[str] | frozenset[str] = frozenset()) -> int | None:
    """Devuelve 0 si pidió ayuda (ya impresa), 2 si la orden no es válida (ayuda impresa), o None.

    `conocidas` son las opciones con efecto; `valores`, las que además necesitan el argumento
    siguiente. Los argumentos posicionales no se miran aquí: cada orden valida los suyos.
    """
    if any(x in AYUDA for x in argv):
        print(ayuda)
        return 0
    for x in argv:
        if x.startswith("-") and x not in conocidas:
            print(f"{nombre}: opción desconocida «{x}»", file=sys.stderr)
            print(ayuda)
            return 2
    for opcion in valores:
        if opcion in argv:
            i = argv.index(opcion)
            if i + 1 >= len(argv) or argv[i + 1].startswith("-"):
                print(f"{nombre}: {opcion} necesita un valor", file=sys.stderr)
                print(ayuda)
                return 2
    return None


def puerta_rust(script: str) -> str | None:
    """La puerta Rust (`brida`) a la que corta el CLI `script`, o None para seguir en Python.

    `BRIDA_PUERTA` la fija (desarrollo y pruebas; vacía, no se corta). Si no, la del bundle:
    `Contents/Helpers/brida` junto a `Contents/Resources/backend/bin/<script>`. Un `target/` del
    árbol de fuentes no cuenta: podría ser una compilación vieja y, en el diferencial y las
    grabaciones, el original acabaría comparándose con Rust.
    """
    ruta = os.environ.get("BRIDA_PUERTA")
    if ruta is None:
        contents = os.path.normpath(os.path.join(os.path.dirname(os.path.realpath(script)), "..", "..", ".."))
        if os.path.basename(contents) != "Contents":
            return None
        ruta = os.path.join(contents, "Helpers", "brida")
    return ruta if ruta and os.path.isfile(ruta) and rutas.permiso_ruta(ruta, os.X_OK, archivo=True) == rutas.SI else None
