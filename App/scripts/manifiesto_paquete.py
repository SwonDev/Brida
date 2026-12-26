#!/usr/bin/env python3
"""Manifiesto de contenido de Brida.app: una versión y tres huellas SHA-256.

    manifiesto_paquete.py generar <Brida.app> --version <x.y.z>
    manifiesto_paquete.py verificar <Brida.app>

`generar` falla si alguna parte declara otra versión y escribe
`Contents/Resources/manifiesto-brida.json` antes de firmar. No lleva fechas ni rutas del equipo:
el mismo contenido produce el mismo manifiesto.

`verificar` comprueba la app ya firmada. Firmar reescribe los ejecutables, así que la huella de la
app identifica lo empaquetado, pero de su integridad responde `codesign`; las de backend y MCP, que
no llevan ejecutables, se recalculan. La app hace la misma comprobación en `ManifiestoPaqueteBrida`.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import plistlib
import stat
import subprocess
import sys
from pathlib import Path
from typing import BinaryIO

FORMATO = 1
MANIFIESTO = "Contents/Resources/manifiesto-brida.json"
BACKEND = "Contents/Resources/backend"
MCP = "Contents/Resources/brida_mcp"
#: `hiutil` escribe estos índices distintos cada vez aunque las páginas no cambien. La huella cuenta las
#: páginas de las que sale; de la integridad de los índices responde la firma.
INDICES_AYUDA = tuple(f"Contents/Resources/Brida.help/Contents/Resources/{idioma}.lproj/search.helpindex"
                      for idioma in ("es", "en", "zh-Hans"))
VERSION_BACKEND = f"{BACKEND}/gestor_modelos/RELEASE_VERSION"
#: Bundles que se instalan con la app y tienen que decir su misma versión.
BUNDLES = {
    "app": "Contents/Info.plist",
    "barra": "Contents/Library/LoginItems/BridaBarra.app/Contents/Info.plist",
    "widget": "Contents/PlugIns/BridaWidget.appex/Contents/Info.plist",
    "compartir": "Contents/PlugIns/BridaCompartir.appex/Contents/Info.plist",
}


class PaqueteInvalido(Exception):
    """El paquete no se puede publicar; el mensaje dice por qué."""


def huella_arbol(raiz: Path, excluidos: tuple[str, ...] = ()) -> str:
    """SHA-256 de un árbol: ruta, tipo, permiso de ejecución y contenido de cada archivo.

    Los enlaces cuentan por su destino y no se siguen. El orden es el de los bytes de la ruta.
    """
    entradas: list[bytes] = []
    for carpeta, subcarpetas, archivos in os.walk(raiz):
        base = Path(carpeta)
        enlaces = [nombre for nombre in subcarpetas if (base / nombre).is_symlink()]
        subcarpetas[:] = [
            nombre for nombre in subcarpetas
            if nombre not in enlaces and (base / nombre).relative_to(raiz).as_posix() not in excluidos
        ]
        for nombre in archivos + enlaces:
            ruta = base / nombre
            relativa = ruta.relative_to(raiz).as_posix()
            if relativa in excluidos:
                continue
            modo = ruta.lstat().st_mode
            if stat.S_ISLNK(modo):
                tipo, contenido = "l", hashlib.sha256(os.fsencode(os.readlink(ruta))).hexdigest()
            elif stat.S_ISREG(modo):
                tipo = "x" if modo & 0o100 else "f"
                with ruta.open("rb") as archivo:
                    contenido = _huella(archivo)
            else:
                raise PaqueteInvalido(f"{relativa} no es un archivo ni un enlace")
            entradas.append(os.fsencode(relativa) + f"\0{tipo}\0{contenido}\n".encode())
    if not entradas:
        raise PaqueteInvalido(f"{raiz.name} está vacío")
    total = hashlib.sha256()
    for entrada in sorted(entradas):
        total.update(entrada)
    return total.hexdigest()


def _huella(archivo: BinaryIO) -> str:
    huella = hashlib.sha256()
    for trozo in iter(lambda: archivo.read(1 << 20), b""):
        huella.update(trozo)
    return huella.hexdigest()


def version_mcp(app: Path) -> str:
    """La versión que da el propio código del MCP empaquetado, no la que debería dar."""
    guion = ("import sys; sys.path.insert(0, sys.argv[1]); "
             "from brida_mcp.version import VERSION; print(VERSION)")
    proceso = subprocess.run(
        [sys.executable, "-I", "-B", "-c", guion, str((app / MCP).parent)],
        capture_output=True, text=True, timeout=60, check=False)
    if proceso.returncode != 0:
        raise PaqueteInvalido(f"el MCP no dice su versión: {proceso.stderr.strip()[-400:]}")
    return proceso.stdout.strip()


def versiones(app: Path) -> dict[str, str]:
    """Versión que declara cada parte del paquete."""
    declaradas: dict[str, str] = {}
    for parte, relativa in BUNDLES.items():
        try:
            with (app / relativa).open("rb") as archivo:
                declaradas[parte] = str(plistlib.load(archivo).get("CFBundleShortVersionString", ""))
        except (OSError, plistlib.InvalidFileException) as error:
            raise PaqueteInvalido(f"no se puede leer {relativa}: {error}") from error
    try:
        declaradas["backend"] = (app / VERSION_BACKEND).read_text("utf-8").strip()
    except OSError as error:
        raise PaqueteInvalido(f"el backend no declara su versión: {error}") from error
    declaradas["mcp"] = version_mcp(app)
    return declaradas


def exigir_version(app: Path, version: str) -> None:
    distintas = {parte: dicha for parte, dicha in versiones(app).items() if dicha != version}
    if not version or distintas:
        detalle = ", ".join(f"{parte} dice «{dicha}»" for parte, dicha in distintas.items())
        raise PaqueteInvalido(f"la versión de Brida es «{version}», pero {detalle or 'está vacía'}")


def huellas(app: Path) -> dict[str, str]:
    return {
        "app": huella_arbol(app, excluidos=(BACKEND, MCP, MANIFIESTO, *INDICES_AYUDA)),
        "backend": huella_arbol(app / BACKEND),
        "mcp": huella_arbol(app / MCP),
    }


def generar(app: Path, version: str) -> None:
    exigir_version(app, version)
    contenido = {"formato": FORMATO, "sha256": huellas(app), "version": version}
    (app / MANIFIESTO).write_text(json.dumps(contenido, indent=2, sort_keys=True) + "\n", "utf-8")


def verificar(app: Path) -> None:
    try:
        contenido = json.loads((app / MANIFIESTO).read_text("utf-8"))
        formato, version, esperadas = contenido["formato"], contenido["version"], contenido["sha256"]
    except (OSError, ValueError, KeyError, TypeError) as error:
        raise PaqueteInvalido(f"el manifiesto no se puede leer: {error}") from error
    if formato != FORMATO:
        raise PaqueteInvalido(f"formato de manifiesto desconocido: {formato}")
    exigir_version(app, version)
    for parte, ruta in (("backend", BACKEND), ("mcp", MCP)):
        if huella_arbol(app / ruta) != esperadas.get(parte):
            raise PaqueteInvalido(f"el contenido de {parte} no es el del manifiesto")


def main() -> int:
    analizador = argparse.ArgumentParser(description="Manifiesto de contenido de Brida.app")
    ordenes = analizador.add_subparsers(dest="orden", required=True)
    orden_generar = ordenes.add_parser("generar")
    orden_generar.add_argument("app", type=Path)
    orden_generar.add_argument("--version", required=True)
    ordenes.add_parser("verificar").add_argument("app", type=Path)
    opciones = analizador.parse_args()
    try:
        if opciones.orden == "generar":
            generar(opciones.app, opciones.version)
        else:
            verificar(opciones.app)
    except PaqueteInvalido as error:
        print(f"error: {error}", file=sys.stderr)
        return 1
    print(f"==> Manifiesto del paquete: {opciones.orden} correcto")
    return 0


if __name__ == "__main__":
    sys.exit(main())
