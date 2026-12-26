"""Registro local de los errores internos de Brida: qué orden falló y en qué línea.

La app solo recibe «error interno de preparación», porque el texto de una excepción puede llevar rutas o parte de la
entrada. Aquí queda lo que hace falta para arreglarlo y nada más: la orden sin sus argumentos, el tipo de la excepción y
el archivo del programa con su línea. «Copiar diagnóstico» lo añade a lo que copia. El port en Rust escribe el mismo
archivo (`brida-nucleo/src/errores_internos.rs`).
"""
from __future__ import annotations

import os
import re
import time

from . import rutas, util

NOMBRE = "errores-internos.json"
MAX_ERRORES = 40
_ORDEN = re.compile(r"[a-z][a-z0-9-]{0,39}")
_PROGRAMA = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def _sitio(error: BaseException) -> tuple[str, int]:
    """El último punto de Brida por el que pasó el error, relativo a su programa. Lo que falla dentro de una biblioteca
    se arregla en quien la llamó."""
    sitio, traza = ("desconocido", 0), error.__traceback__
    while traza is not None:
        archivo = os.path.abspath(traza.tb_frame.f_code.co_filename)
        if archivo.startswith(_PROGRAMA + os.sep):
            sitio = (os.path.relpath(archivo, _PROGRAMA), traza.tb_lineno)
        traza = traza.tb_next
    return sitio


def anotar(orden: str, error: BaseException) -> None:
    """Apunta el error. Nunca lanza ni espera: quien lo llama ya está respondiendo por un fallo."""
    try:
        archivo, linea = _sitio(error)
        clave = {"orden": orden if _ORDEN.fullmatch(orden) else "otra", "tipo": type(error).__name__,
                 "archivo": archivo, "linea": linea}
        ruta, ahora = rutas.estado(NOMBRE), time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
        with util.cerrojo(ruta + ".lock", plazo_s=1) as turno:
            if not turno.adquirido:
                return
            datos = util.leer_json(ruta, {})
            filas = datos.get("errores") if isinstance(datos, dict) else None
            filas = [f for f in filas if isinstance(f, dict)] if isinstance(filas, list) else []
            previa = next((f for f in filas if all(f.get(k) == v for k, v in clave.items())), {})
            veces = previa.get("veces")
            fila = {**clave, "veces": (veces if isinstance(veces, int) else 0) + 1,
                    "primera": previa.get("primera") or ahora, "ultima": ahora}
            util.guardar_json(ruta, {"version": 1, "errores": [*(f for f in filas if f is not previa), fila][-MAX_ERRORES:]})
    except Exception:   # noqa: BLE001 — sin registro se responde igual
        pass


def respuesta(argv: list[str], error: BaseException, version_contrato: int = 1) -> dict:
    """Lo que recibe la app cuando una orden lanza algo que nadie esperaba, con el error ya apuntado."""
    anotar(str(argv[0]) if argv else "", error)
    return {"version_contrato": version_contrato, "estado": "error",
            "error": {"codigo": "orden", "mensaje": "error interno de preparación"}}
