"""De quién es la versión activa de un motor o de una pieza: la puso Brida o es de la persona.

Cada mantenedor deja un `ORIGEN.txt` en la carpeta de la versión que instala, dentro de la del motor, y enlaza `actual` a
ella. Cuenta su texto exacto, no el nombre del archivo: quien compila por su cuenta también apunta ahí lo que hizo. Los de
todos los mantenedores están en `procedencia_textos.json`, que comparte el porte a Rust; uno nuevo tiene que estar ahí. Lo
que no encaja en eso (una compilación propia, un enlace a otra carpeta, una carpeta suelta) es de la persona:
nada automático lo sustituye ni lo borra. Solo se cambia si ella pide ese motor en concreto, y entonces lo suyo queda en
`anterior`."""
from __future__ import annotations

import contextlib
import json
import os
import re
import time

from . import idioma, motores_desinstalados, rutas

ORIGEN = "ORIGEN.txt"
_MAX_BYTES = 8192
with open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "procedencia_textos.json"), encoding="utf-8") as _textos:
    _TEXTOS = [re.compile(patron) for patron in json.load(_textos)["textos"]]


def _es_su_carpeta(version: str, carpeta: str) -> bool:
    """La carpeta lleva la etiqueta tal cual o solo su número, con o sin «v»: `bun-v1.5.0` se instala en `v1.5.0`."""
    numero = re.sub(r"^[^0-9]*", "", version)
    return carpeta in (version, numero, f"v{numero}")


def puesta_por_brida(carpeta: str) -> bool:
    """¿Es una versión que instaló un mantenedor de Brida? Su texto tiene que ser de uno de ellos y hablar de esta misma
    carpeta: una copia modificada con otro nombre conserva el de la original."""
    ruta = os.path.join(carpeta, ORIGEN)
    if os.path.islink(carpeta) or os.path.islink(ruta):
        return False
    try:
        with open(ruta, "rb") as archivo:
            texto = archivo.read(_MAX_BYTES + 1).decode("utf-8")
    except (OSError, UnicodeDecodeError):
        return False
    raiz, version = os.path.split(os.path.abspath(carpeta))
    for patron in _TEXTOS:
        if encaje := patron.fullmatch(texto.removesuffix("\n")):
            partes = {"nombre": None, "version": None, "etiqueta": None, **encaje.groupdict()}
            if partes["nombre"] not in (None, os.path.basename(raiz)):
                return False
            if partes["version"] is not None:
                return _es_su_carpeta(partes["version"], version)
            return version == f"{partes['etiqueta'] or 'c'}-{partes['corto']}"
    return False


def motivo_carpeta(nombre: str, carpeta: str) -> str | None:
    """Por qué no se instala una versión si su carpeta ya existe y es de la persona; `None` si está libre o es de Brida."""
    if not os.path.lexists(carpeta) or puesta_por_brida(carpeta):
        return None
    return idioma.texto("motor_carpeta_suya", nombre=nombre, version=os.path.basename(carpeta))


def es_suya(raiz: str | None, propias=()) -> bool:
    """¿La versión activa de esta carpeta es de la persona? `propias` son las que Brida tiene anotadas en su registro.

    Con el enlace roto manda su forma: fuera de la carpeta puede ser un disco desconectado; dentro, ya no hay nada."""
    actual = os.path.join(raiz or "", "actual")
    if not raiz or not os.path.lexists(actual):
        return False
    if not os.path.islink(actual):
        return True
    destino = os.readlink(actual).removeprefix(raiz + "/")   # con la ruta entera es la misma carpeta
    nombre = destino.removeprefix("versiones/")   # la subcarpeta de nanoattention
    if not nombre or "/" in nombre or nombre in (".", ".."):
        return True
    carpeta = os.path.join(raiz, destino)
    return os.path.lexists(carpeta) and nombre not in propias and not puesta_por_brida(carpeta)


def motivo(ident: str, raiz: str | None, nombre: str | None = None, *, propias=()) -> str | None:
    """Por qué no se cambia la versión activa, o `None` si se puede: es de Brida, o la persona ha pedido este motor."""
    if motores_desinstalados.pedido(ident) or not es_suya(raiz, propias):
        return None
    return idioma.texto("motor_version_suya", nombre=nombre or ident)


def reconocer_antiguas(nombres) -> None:
    """`runtimes-locales` no siempre dejó el origen junto a la versión, pero sí anotó en su registro la carpeta en la que
    puso cada una. A esas se les escribe el que falta; sin él pasarían por versiones de la persona."""
    try:
        with open(os.path.join(rutas.H, ".minimax", "runtimes-locales.log"), encoding="utf-8", errors="replace") as archivo:
            anotadas = set(re.findall(r"verificada e instalada en (\S+)$", archivo.read(), re.M))
    except OSError:
        return
    for carpeta in map(os.path.expanduser, anotadas):
        raiz, version = os.path.split(carpeta)
        if (os.path.dirname(raiz) == rutas.RUNTIMES_LOCALES and os.path.basename(raiz) in nombres and version
                and os.path.isdir(carpeta) and not os.path.islink(carpeta) and not puesta_por_brida(carpeta)):
            with contextlib.suppress(OSError), open(os.path.join(carpeta, ORIGEN), "x", encoding="utf-8") as archivo:
                print(f"{os.path.basename(raiz)} {version}, verificada e instalada según el registro de runtimes-locales", file=archivo)


def como_enlace(raiz: str | None) -> None:
    """Si `actual` es una carpeta de verdad, le da nombre y deja un enlace a ella: así la de Brida puede ocupar su sitio
    sin perderla. Solo cuando la persona pide el cambio."""
    actual = os.path.join(raiz or "", "actual")
    if not raiz or os.path.islink(actual) or not os.path.isdir(actual):
        return
    nombre = f"propia-{time.strftime('%Y%m%d-%H%M%S')}"
    os.rename(actual, os.path.join(raiz, nombre))
    os.symlink(nombre, actual)


def raiz_de(ident: str, registro: dict | None = None) -> str | None:
    """La carpeta con los enlaces de un motor que tiene mantenedor propio. Magnitude los lleva un nivel más abajo y el
    registro no lo dice."""
    from . import actualizador_verificable, magnitude_runtime
    if ident == "magnitude":
        return os.path.join(magnitude_runtime.raiz(), "cli")
    return actualizador_verificable.raiz_de(ident, registro)


def motivo_de(ident: str, registro: dict | None = None) -> str | None:
    """`motivo` para un motor del registro, con la carpeta y las versiones que Brida le conoce."""
    from . import motores
    registro = motores.registro() if registro is None else registro
    fila = registro.get(ident) or {}
    if fila.get("gestion") == "registro":
        return motivo(ident, motores.carpeta(ident), fila.get("nombre"), propias=motores._versiones_propias(ident))
    return motivo(ident, raiz_de(ident, registro), fila.get("nombre"))
