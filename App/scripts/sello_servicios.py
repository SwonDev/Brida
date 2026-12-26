"""Sella los recursos de los servicios después de firmar el código anidado y antes de firmar Brida."""
import hashlib
import os
import plistlib
import sys
from pathlib import Path


# La barra, las extensiones y los recursos visuales no los abre el auxiliar.
# La misma selección se comprueba al arrancar en acceso_almacenamiento.c.
EXCLUIDOS = {
    "Info.plist", "_CodeSignature", "MacOS/Brida", "PlugIns", "Library/LoginItems",
    "Resources/Brida.help", "Resources/Iconos", "Resources/IconosDock", "Resources/IconosColeccion",
    "Resources/Logos", "Resources/Fuentes", "Resources/Marca", "Resources/GestorModelos_GestorModelos.bundle",
}


def sellar(app: Path) -> None:
    contenido = app.resolve() / "Contents"
    plist = contenido / "Info.plist"
    datos = plistlib.loads(plist.read_bytes())
    sello = hashlib.sha256()

    def recorrer(carpeta: Path) -> None:
        for ruta in sorted(carpeta.iterdir(), key=lambda p: os.fsencode(p.name)):
            relativa = ruta.relative_to(contenido)
            if relativa.as_posix() in EXCLUIDOS:
                continue
            if ruta.is_symlink():
                destino = os.readlink(ruta)
                final = ruta.resolve(strict=True).relative_to(contenido)
                if os.path.isabs(destino) or any(final.is_relative_to(r) for r in EXCLUIDOS):
                    raise ValueError(f"Enlace fuera de la aplicación: {relativa}")
                tipo, valor = b"L", os.fsencode(destino) + b"\0"
            elif ruta.is_dir():
                tipo, valor = b"D", b""
            elif ruta.is_file():
                with ruta.open("rb") as archivo:
                    huella = hashlib.sha256()
                    for bloque in iter(lambda: archivo.read(262144), b""):
                        huella.update(bloque)
                tipo, valor = b"F", huella.digest()
            else:
                raise ValueError(f"Archivo inesperado: {relativa}")
            sello.update(tipo + os.fsencode(relativa) + b"\0" + valor)
            if tipo == b"D":
                recorrer(ruta)

    recorrer(contenido)
    datos["BridaSelloServicios"] = sello.digest()
    plist.write_bytes(plistlib.dumps(datos, sort_keys=False))


if __name__ == "__main__":
    sellar(Path(sys.argv[1]))
