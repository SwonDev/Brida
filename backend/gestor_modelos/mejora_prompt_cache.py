"""Caché SQLite de las mejoras y traducciones de prompts.

Repetir una misma petición responde al instante, antes de elegir ningún modelo: la clave une lo que cambia el
resultado (operación, modalidad, texto, términos protegidos, variante y versión de plantillas). El modelo que produjo
la respuesta se guarda como metadato, no como parte de la clave: así una petición repetida no exige cargar nada.
La base vive en el estado de Brida (la biblioteca), con permisos 0600, modo WAL y tamaño acotado: al pasar de `MAX_FILAS`
se descartan las entradas menos usadas.

La caché es una optimización, nunca una condición: si SQLite no responde (bloqueo entre procesos, disco lleno) la
lectura devuelve None y la escritura se omite. La petición sigue su curso sin caché.
"""
from __future__ import annotations

import contextlib
import hashlib
import json
import os
import sqlite3
import time

from . import rutas

MAX_FILAS = 2000
ESPERA_BLOQUEO_S = 5.0

_ESQUEMA = """
CREATE TABLE IF NOT EXISTS mejoras (
    clave TEXT PRIMARY KEY,
    resultado TEXT NOT NULL,
    creado REAL NOT NULL,
    usado REAL NOT NULL
)
"""


def clave(datos: dict) -> str:
    """Huella estable de todo lo que determina el resultado (JSON canónico)."""
    canonico = json.dumps(datos, sort_keys=True, ensure_ascii=False, separators=(",", ":"))
    return hashlib.sha256(canonico.encode("utf-8")).hexdigest()


class CacheMejoras:
    def __init__(self, ruta: str | None = None, *, max_filas: int = MAX_FILAS):
        self.ruta = ruta or rutas.estado("mejora-prompt-cache.sqlite")
        self.max_filas = max_filas

    @contextlib.contextmanager
    def _conexion(self):
        """Abre, usa y CIERRA la conexión: `with sqlite3.connect()` solo hace commit, no cierra."""
        os.makedirs(os.path.dirname(self.ruta) or ".", exist_ok=True)
        nueva = not os.path.exists(self.ruta)
        con = sqlite3.connect(self.ruta, timeout=ESPERA_BLOQUEO_S)
        try:
            con.execute("PRAGMA journal_mode=WAL")
            con.execute(_ESQUEMA)
            if nueva:
                os.chmod(self.ruta, 0o600)
            yield con
            con.commit()
        except Exception:
            con.rollback()
            raise
        finally:
            con.close()

    def leer(self, k: str) -> dict | None:
        try:
            with self._conexion() as con:
                fila = con.execute("SELECT resultado FROM mejoras WHERE clave = ?", (k,)).fetchone()
                if fila is None:
                    return None
                con.execute("UPDATE mejoras SET usado = ? WHERE clave = ?", (time.time(), k))
        except (sqlite3.Error, OSError):
            return None  # la caché no es una condición: sin ella, la petición sigue
        try:
            dato = json.loads(fila[0])
        except ValueError:
            return None
        return dato if isinstance(dato, dict) else None

    def guardar(self, k: str, resultado: dict) -> None:
        ahora = time.time()
        try:
            with self._conexion() as con:
                con.execute("INSERT OR REPLACE INTO mejoras (clave, resultado, creado, usado) VALUES (?, ?, ?, ?)",
                            (k, json.dumps(resultado, ensure_ascii=False), ahora, ahora))
                total = con.execute("SELECT COUNT(*) FROM mejoras").fetchone()[0]
                exceso = total - self.max_filas
                if exceso > 0:
                    con.execute("DELETE FROM mejoras WHERE clave IN "
                                "(SELECT clave FROM mejoras ORDER BY usado ASC LIMIT ?)", (exceso,))
        except (sqlite3.Error, OSError):
            return  # sin escritura no hay acierto futuro, nada más

    def total(self) -> int:
        with self._conexion() as con:
            return con.execute("SELECT COUNT(*) FROM mejoras").fetchone()[0]
