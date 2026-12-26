"""Lo que la persona declara a mano en la configuración de Brida (`~/.config/brida`). Solo se lee.

- `claves-respaldo.json`, `{"archivo": "<ruta>"}`: el archivo con sus claves, si no es `claves.env`.
- `apps-que-liberan.json`, `[{"proceso": "<ruta>", "aviso": "<nombre>"}]`: aplicaciones con motor propio que saben soltar
  su modelo. `proceso` es el ejecutable que lanza el motor y `aviso`, la notificación distribuida de macOS que la
  aplicación atiende. Sin ese archivo no se avisa a ninguna.

Un archivo que no es del usuario, que otros pueden escribir o que es un enlace no cuenta: vale lo mismo que no tenerlo.
"""
from __future__ import annotations

import json
import os
import re
import stat
from typing import NamedTuple

from . import rutas

CLAVES = "claves.env"
CLAVES_RESPALDO = "claves-respaldo.json"
APPS_QUE_LIBERAN = "apps-que-liberan.json"
_TOPE_BYTES = 64 * 1024
_TOPE_APPS = 16
# Un nombre como `com.ejemplo.app.liberar`: sin espacios ni rutas, y nunca uno del sistema.
_AVISO = re.compile(r"[A-Za-z0-9_-]+(?:\.[A-Za-z0-9_-]+){2,}")


class App(NamedTuple):
    proceso: str
    aviso: str

    @property
    def paquete(self) -> str | None:
        """La aplicación que contiene el ejecutable, `/Applications/Ejemplo.app`, si está dentro de una."""
        antes, punto, _ = self.proceso.partition(".app/")
        return antes + ".app" if punto and not antes.endswith("/") else None

    @property
    def nombre(self) -> str:
        return os.path.basename(self.paquete or self.proceso).removesuffix(".app")


def _leer(nombre: str, carpeta: str | None = None) -> object:
    ruta = os.path.join(carpeta or rutas.CONFIG_DIR_RAICES, nombre)
    try:
        fd = os.open(ruta, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
        with os.fdopen(fd, "rb") as f:
            info = os.fstat(f.fileno())
            if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o022 \
                    or info.st_size > _TOPE_BYTES:
                return None
            datos = json.loads(f.read(_TOPE_BYTES + 1).decode("utf-8"))
        # JSON estricto, como en Rust: ni `NaN`, ni infinitos, ni medio par sustituto.
        json.dumps(datos, ensure_ascii=False, allow_nan=False).encode("utf-8")
        return datos
    except (OSError, ValueError, RecursionError):
        return None


def _ruta(valor: object) -> str | None:
    """Una ruta absoluta y sin rodeos; `~/` es la carpeta del usuario."""
    if not isinstance(valor, str) or any(ord(c) < 32 for c in valor):
        return None
    if valor.startswith("~/"):
        valor = rutas.H.rstrip("/") + valor[1:]
    partes = valor.split("/")
    return valor if valor.startswith("/") and all(p not in ("", ".", "..") for p in partes[1:]) else None


def archivo_de_claves(carpeta: str | None = None) -> str:
    """El archivo de claves declarado o, si no hay uno válido, `claves.env`."""
    datos = _leer(CLAVES_RESPALDO, carpeta)
    declarado = _ruta(datos.get("archivo")) if isinstance(datos, dict) else None
    return declarado or os.path.join(carpeta or rutas.CONFIG_DIR_RAICES, CLAVES)


def apps_que_liberan(carpeta: str | None = None) -> list[App]:
    datos = _leer(APPS_QUE_LIBERAN, carpeta)
    apps = []
    for fila in datos[:_TOPE_APPS] if isinstance(datos, list) else ():
        proceso, aviso = (_ruta(fila.get("proceso")), fila.get("aviso")) if isinstance(fila, dict) else (None, None)
        if proceso and isinstance(aviso, str) and len(aviso) <= 128 and _AVISO.fullmatch(aviso) \
                and not aviso.lower().startswith("com.apple."):
            apps.append(App(proceso, aviso))
    return apps
