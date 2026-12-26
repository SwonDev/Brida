"""Forma común de los candidatos de las unidades AUTO-* (contrato transversal).

Un solo sitio reutilizable: todo candidato de descubrimiento sale con estos ocho
campos, en esta forma. `identidad` lleva (dispositivo, inodo, tamaño, mtime) porque
el hash de verificación se cachea por esos cuatro datos y corre en segundo plano con
el pipeline de adopción; hasta que exista ese hash, `verificado` es False y el
candidato sigue siendo «candidato nuevo».
"""
from __future__ import annotations

CAMPOS = ("origen", "formato", "ruta_real", "identidad", "componentes",
          "verificado", "adoptable", "explicación")


def identidad(st) -> dict:
    """(dispositivo, inodo, tamaño, mtime) del archivo: la clave del hash en caché."""
    return {"dispositivo": st.st_dev, "inodo": st.st_ino,
            "tamaño": st.st_size, "mtime": st.st_mtime}


def campos(*, origen: str, formato: str | None, ruta_real: str, identidad: dict,
           componentes: list[str], adoptable: bool, explicación: str,
           verificado: bool = False) -> dict:
    """Los ocho campos comunes de un candidato, siempre en la misma forma."""
    return {"origen": origen, "formato": formato, "ruta_real": ruta_real,
            "identidad": identidad, "componentes": componentes,
            "verificado": verificado, "adoptable": adoptable,
            "explicación": explicación}