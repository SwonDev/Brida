"""Registro auditable: una línea JSON por evento, con argumentos y detalles redactados."""

import json
import os
import time
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Callable

from .redaccion import redactar


# Tamaño a partir del cual el fichero se rota. Se conservan cinco copias anteriores.
LIMITE_ROTACION_BYTES = 5 * 1024 * 1024
COPIAS_ROTACION = 5


class Auditoria:
    def __init__(self, ruta: Path, ahora: Callable[[], float] = time.time,
                 limite_bytes: int = LIMITE_ROTACION_BYTES):
        self._ruta = Path(ruta)
        self._ahora = ahora
        self._limite = limite_bytes

    def registrar(self, *, herramienta: str | None, nivel: str | None, argumentos: Any,
                  estado: str, detalle: str | None = None, confirmado_por: str | None = None,
                  confirmacion_id: str | None = None, resumen: dict | None = None,
                  causa: str | None = None) -> None:
        linea = {
            "ts": datetime.fromtimestamp(self._ahora(), timezone.utc).isoformat(timespec="seconds"),
            "herramienta": herramienta,
            "nivel": nivel,
            "argumentos": redactar(argumentos or {}),
            "estado": estado,
            "causa": causa,
            "detalle": redactar(detalle) if detalle else None,
            "resumen": redactar(resumen) if resumen else None,
            "confirmado_por": confirmado_por,
            "confirmacion_id": confirmacion_id,
        }
        self._ruta.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        self._rotar_si_hace_falta()
        descriptor = os.open(self._ruta, os.O_WRONLY | os.O_CREAT | os.O_APPEND, 0o600)
        # Un sustituto suelto no cabe en UTF-8: se escribe como su escape JSON para no perder el evento.
        with os.fdopen(descriptor, "a", encoding="utf-8", errors="backslashreplace") as fichero:
            fichero.write(json.dumps(linea, ensure_ascii=False) + "\n")

    def _rotar_si_hace_falta(self) -> None:
        """Al superar el límite, conserva hasta cinco generaciones antes de abrir un fichero nuevo."""
        try:
            if self._ruta.stat().st_size < self._limite:
                return
        except FileNotFoundError:
            return
        for numero in range(COPIAS_ROTACION, 1, -1):
            anterior = self._ruta.with_name(self._ruta.name + f".{numero - 1}")
            destino = self._ruta.with_name(self._ruta.name + f".{numero}")
            if anterior.exists():
                os.replace(anterior, destino)
        os.replace(self._ruta, self._ruta.with_name(self._ruta.name + ".1"))

    def leer(self) -> list[dict]:
        if not self._ruta.exists():
            return []
        return [json.loads(linea) for linea in self._ruta.read_text(encoding="utf-8").splitlines()]
