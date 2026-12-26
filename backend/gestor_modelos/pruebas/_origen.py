"""El `ORIGEN.txt` que deja cada mantenedor, para que una versión de prueba cuente como puesta por Brida."""
from __future__ import annotations

import os

_SHA, _COMMIT = "a" * 64, "b" * 40


def texto(carpeta: str, motor: str | None = None) -> str:
    raiz, version = os.path.split(os.path.abspath(carpeta))
    motor = motor or os.path.basename(raiz)
    if motor == "qwegn":
        return f"Qwegn v{version} compilado desde el código fuente (commit {_COMMIT}) el 2026-12-08 con Swift version 6.4.2.\n"
    if motor == "splash":
        return (f"Splash {version} (incoai/splash), asset splash-{version}-arm64-macos26.tar.gz sha256 {_SHA} (digest de la API "
                "de GitHub). Descargado el 2026-12-21; sin ejecutar hasta confirmar #735.\n")
    if motor == "cli":
        return (f"Magnitude {version}, https://github.com/magnitudedev/magnitude/x.tar.gz\nsha256 {_SHA}\nfirma Developer ID "
                "ABCDE12345 notarizada y humo superado el 2026-12-01\n")
    return (f"{motor} {version} (ejemplo/{motor}), asset oficial {motor}.tar.gz sha256 {_SHA} (digest de la API de GitHub), "
            "verificado e instalado el 2026-12-01.\n")


def escribir(carpeta: str | os.PathLike, motor: str | None = None) -> None:
    with open(os.path.join(carpeta, "ORIGEN.txt"), "w", encoding="utf-8") as archivo:
        archivo.write(texto(os.fspath(carpeta), motor))
