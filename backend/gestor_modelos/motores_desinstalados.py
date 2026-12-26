"""Los motores que la persona ha desinstalado: una entrada por motor.

Mientras un motor esté aquí nada automático lo vuelve a instalar; solo lo hace la persona, y entonces la entrada se
cambia por la fecha en que volvió, que ya no cuenta como desinstalado. `motores.registro()` la publica en cada motor como `desinstalado`, que es donde la mira el resto de Brida.

Con el archivo ilegible no se sabe qué desinstaló, así que lo automático no instala ningún motor que falte."""

from __future__ import annotations

import json
import os
import time

from . import idioma, rutas, util

ARCHIVO = rutas.estado("motores-desinstalados.json")
# Lo pone quien lanza un actualizador porque la persona ha pedido instalar ese motor.
VARIABLE_PEDIDO = "BRIDA_MOTOR_PEDIDO"
# Hay algo que el catálogo todavía no sabe: un `cambio` de motor de un modelo, o la `vuelta` de un motor, que además puede
# servir a modelos que se quedaron sin ninguno. Está en el mismo archivo para escribirlo a la vez.
CLAVE_SINCRONIZAR, CAMBIO, VUELTA = "_por_sincronizar", "cambio", "vuelta"
# `esperando`: hay algo usándolo. `borrando`: ya no se usa y falta terminar de borrarlo. `volviendo`: la persona lo ha
# instalado otra vez o ha decidido dejarlo, y falta devolverle sus modelos.
ESPERANDO, BORRANDO, HECHO, VOLVIENDO = "esperando", "borrando", "desinstalado", "volviendo"


def _documento() -> dict | None:
    """Las entradas, o `None` si hay archivo y no se puede leer."""
    try:
        with open(ARCHIVO, encoding="utf-8") as archivo:
            datos = json.load(archivo)
    except FileNotFoundError:
        return {}
    except (OSError, ValueError, RecursionError):
        return None
    return datos if isinstance(datos, dict) else None


def ilegible() -> bool:
    return _documento() is None


def todos() -> dict[str, dict]:
    return {ident: fila for ident, fila in (_documento() or {}).items() if isinstance(fila, dict)}


def de(ident: str) -> dict | None:
    return todos().get(ident)


def _modificar(cambio) -> None:
    with util.cerrojo(ARCHIVO + ".lock"):
        datos = _documento()
        if datos is None:
            # Se aparta para poder revisarlo: escribir encima perdería lo que la persona había desinstalado.
            os.replace(ARCHIVO, f"{ARCHIVO}.ilegible-{int(time.time())}")
            datos = {}
        cambio(datos)
        util.guardar_json(ARCHIVO, datos)


def anotar(ident: str, *, desde: tuple[str, ...] | None = None, **campos) -> dict | None:
    """Crea o actualiza la entrada de un motor con los campos que se dan. Con `desde`, solo si está en uno de esos
    estados: `None` es que otro proceso lo cambió antes, y no se escribe nada."""
    fila: dict = {}

    def cambio(datos: dict) -> None:
        previa = datos.get(ident) if isinstance(datos.get(ident), dict) else {}
        if desde is not None and previa.get("estado") not in desde:
            return
        fila.update({"fecha": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()), **previa, **campos})
        datos[ident] = fila

    _modificar(cambio)
    return fila or None


def retirar(ident: str) -> None:
    """La persona lo vuelve a tener: en lugar de la entrada queda la fecha, y que falta contarlo."""
    _modificar(lambda datos: datos.update({ident: int(time.time()), CLAVE_SINCRONIZAR: VUELTA}))


def por_sincronizar() -> str | None:
    return (_documento() or {}).get(CLAVE_SINCRONIZAR)


def marcar_sincronizar(que: str | None) -> None:
    """Apunta un `CAMBIO` o una `VUELTA`, que incluye lo del otro; `None` es que ya está hecho."""
    def cambio(datos: dict) -> None:
        if que is None:
            datos.pop(CLAVE_SINCRONIZAR, None)
        elif datos.get(CLAVE_SINCRONIZAR) != VUELTA:
            datos[CLAVE_SINCRONIZAR] = que

    _modificar(cambio)


def vuelto(ident: str) -> int | None:
    """Cuándo volvió a instalarlo o decidió dejarlo; `None` si nunca lo desinstaló."""
    fecha = (_documento() or {}).get(ident)
    return fecha if isinstance(fecha, int) and not isinstance(fecha, bool) else None


def motivo_de_modelo(spec: dict) -> str | None:
    """Por qué un modelo no puede arrancar si su motor está desinstalado, con lo que hay que instalar; `None` si puede,
    porque aún no se ha borrado o porque tiene un respaldo."""
    motor = str(spec.get("motor") or "llamacpp")
    if de(motor) is None:
        return None
    respaldo = spec.get("respaldo") if isinstance(spec.get("respaldo"), dict) else {}
    if any(x.get("binario") and os.path.isfile(os.path.expanduser(str(x["binario"]))) for x in (spec, respaldo)):
        return None
    from . import motores
    return idioma.texto("motor_desinstalado_modelo", nombre=str((motores.registro().get(motor) or {}).get("nombre") or motor))


def pedido(ident: str) -> bool:
    """¿Se ha lanzado este proceso porque la persona pidió instalar el motor?"""
    return os.environ.get(VARIABLE_PEDIDO) == ident


def frenado(ident: str, nombre: str | None = None) -> str | None:
    """Por qué un actualizador no debe instalar `ident`, o `None` si puede."""
    if pedido(ident):
        return None
    if de(ident) is not None:
        return idioma.texto("motor_desinstalado_no_vuelve", nombre=nombre or ident)
    return None
