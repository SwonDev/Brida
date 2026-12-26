"""Un programa que Brida instala tal como lo publica su autor en GitHub: la última versión estable, con la suma que da
GitHub y la firma de quien lo hace.

`base_dependencias.json` lleva una versión fijada. Es la que se usa si GitHub no contesta, y nunca se instala una anterior.
"""
from __future__ import annotations

import os
import re
import shutil
import subprocess
import urllib.error
from dataclasses import dataclass

from . import base, cantidades, cliente_github, espacio, idioma, motores, rutas

NOMBRES = {"ffmpeg": "FFmpeg", "bun": "Bun", "tern": "Tern", "omp": "OMP"}
MARGEN_GIB = 2   # lo que se deja libre después: aquí no hay nada que compilar
PLAZO_FIRMA_S = 120


class ErrorPieza(RuntimeError):
    def __init__(self, codigo: str, pieza: str, **valores: str):
        super().__init__(idioma.texto(f"pieza_{codigo}", pieza=NOMBRES.get(pieza, pieza), **valores))
        self.codigo = codigo


@dataclass(frozen=True)
class Publicacion:
    version: str
    url: str
    sha256: str
    bytes: int


def _de_github(fila: dict, archivo: str) -> Publicacion | None:
    """La última estable, o None si a la respuesta le falta algo de lo que hace falta para fiarse de ella."""
    try:
        datos = cliente_github.obtener(fila["actualizacion"]["version_url"])
        if datos["draft"] or datos["prerelease"]:
            return None
        version = base._version(datos["tag_name"])
        asset = next(a for a in datos["assets"] if a["name"] == archivo.format(version=version))
        suma, tamano, url = asset["digest"], asset["size"], asset["browser_download_url"]
    except (OSError, ValueError, KeyError, TypeError, StopIteration, cliente_github.LimiteAgotado):
        return None
    repositorio = fila["actualizacion"]["paquete"].removesuffix(".git")
    fiable = (version and re.fullmatch(r"sha256:[0-9a-f]{64}", str(suma)) and isinstance(tamano, int) and tamano > 0
              and str(url).startswith(f"{repositorio}/releases/download/"))
    return Publicacion(version, url, suma.removeprefix("sha256:"), tamano) if fiable else None


def ultima(fila: dict, archivo: str) -> Publicacion:
    """`archivo` es el nombre del que se descarga, con `{version}` donde va la versión."""
    fijada = Publicacion(fila["version_fijada"], fila["origen"], fila["sha256"], fila["bytes"])
    publicada = _de_github(fila, archivo)
    if publicada and base._clave_version(publicada.version) > base._clave_version(fijada.version):
        return publicada
    return fijada


def _carpeta(pieza: str) -> str:
    return os.path.join(rutas.H, "Library/Caches/Brida/piezas", pieza)


def bajados(pieza: str) -> int | None:
    """Cuánto lleva la descarga en curso; None si no hay ninguna."""
    try:
        return os.path.getsize(os.path.join(_carpeta(pieza), "descarga"))
    except OSError:
        return None


def descargar(pieza: str, publicacion: Publicacion, *, ocupa: int) -> str:
    """La deja en la caché, ya comprobada su suma. `ocupa` es todo lo que necesitará la instalación, descarga incluida."""
    carpeta = _carpeta(pieza)
    try:
        espacio.comprobar(carpeta, ocupa, margen_gib=MARGEN_GIB)
    except RuntimeError as error:
        falta = cantidades.disco(espacio.requerido_bytes(ocupa, margen_gib=MARGEN_GIB), idioma.resolver())
        raise ErrorPieza("espacio", pieza, tamano=falta) from error
    try:
        os.makedirs(carpeta, exist_ok=True)
        archivo = os.path.join(carpeta, "descarga")
        motores._descargar(publicacion.url, archivo, publicacion.sha256, publicacion.bytes)
        return archivo
    except motores.SinMotor as error:
        raise ErrorPieza("no_valida", pieza) from error
    except (urllib.error.URLError, TimeoutError, ConnectionError) as error:
        raise ErrorPieza("red", pieza) from error


def limpiar(pieza: str) -> None:
    shutil.rmtree(_carpeta(pieza), ignore_errors=True)


def firmada(ruta: str, identificador: str, equipo: str) -> bool:
    """¿Lo firma ese equipo de Apple con ese identificador, sin cambios, y lo ha notarizado Apple? Un ejecutable suelto no
    puede llevar el certificado de Apple dentro, como una app: se le pregunta a Apple."""
    regla = (f'=identifier "{identificador}" and anchor apple generic and certificate leaf[subject.OU] = "{equipo}" '
             "and notarized")
    modo = ["--deep"] if os.path.isdir(ruta) else ["--check-notarization"]
    try:
        return subprocess.run(["/usr/bin/codesign", "--verify", "--strict", *modo, "-R", regla, ruta],
                              capture_output=True, timeout=PLAZO_FIRMA_S).returncode == 0
    except (OSError, subprocess.SubprocessError):
        return False
