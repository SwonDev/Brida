"""Desinstalar un motor y liberar espacio desde la terminal, en palabras.

Enseña lo mismo que la app antes de confirmar y dice dónde se confirma: lo destructivo lleva la firma de Brida, que solo
puede poner ella."""
from __future__ import annotations

import sys

from . import cantidades, desinstalar_motor, idioma, limpieza
from .idioma_frases import dicho


def _di(texto: str, file=None) -> None:
    print(dicho(texto), file=file)


def _tamano(b: int | None) -> str:
    return cantidades.disco(b, idioma.resolver())


def desinstalar(motor: str) -> int:
    previa = desinstalar_motor.preparar(motor)
    if previa["estado"] == "error":
        _di(previa["error"]["mensaje"], file=sys.stderr)
        return 1
    _di(idioma.texto("terminal_libera", nombre=previa["nombre"], gb=_tamano(previa["bytes"])))
    for m in previa["modelos"]:
        _di("  " + (idioma.texto("terminal_sigue", modelo=m["nombre"], motor=m["nombre_motor_despues"]) if m["motor_despues"]
                      else idioma.texto("terminal_sin_motor", modelo=m["nombre"])))
    if previa["deja_de_poderse"]:
        _di("  " + idioma.texto("terminal_deja", modalidades=", ".join(map(dicho, previa["deja_de_poderse"]))))
    if previa["se_queda"]:
        _di("  " + idioma.texto("terminal_se_queda", carpetas=", ".join(previa["se_queda"])))
    _di("  " + idioma.texto("espacio_motor_pierde"))
    _di(idioma.texto("terminal_confirmar_en_brida", donde=idioma.texto("terminal_donde_motores")))
    return 0


def liberar(numeros: list[str], *, preparar=limpieza.preparar) -> int:
    """Sin números, la lista; con ellos, lo que pasaría al liberar esas líneas a la vez."""
    lectura = preparar({"version_contrato": 1})
    if lectura["error"]:
        _di(lectura["error"]["mensaje"], file=sys.stderr)
        return 1
    lista = [e for e in lectura["elementos"] if e["ejecutable"]]
    if not numeros:
        if not lista:
            _di(idioma.texto("terminal_nada_que_liberar"))
            return 0
        for i, e in enumerate(lista, 1):
            _di(f"{i:3}  {_tamano(e['bytes']):>9}  {e.get('nombre') or e['ubicacion']}: {dicho(e['motivo'])}\n{'':16}{dicho(e['pierde'])}")
        _di(idioma.texto("terminal_como_liberar"))
        return 0
    if not all(n.isdecimal() and 1 <= int(n) <= len(lista) for n in numeros):
        _di(idioma.texto("terminal_numero_no_valido"), file=sys.stderr)
        return 2
    elegidos = [lista[int(n) - 1]["id"] for n in dict.fromkeys(numeros)]
    preparada = preparar({"version_contrato": 1, "seleccion": elegidos})
    if preparada["error"]:
        _di(preparada["error"]["mensaje"], file=sys.stderr)
        return 1
    for e in preparada["seleccion"]["elementos"]:
        _di(f"  {_tamano(e['bytes']):>9}  {e.get('nombre') or e['ubicacion']}. {dicho(e['pierde'])}")
    _di(preparada["seleccion"]["destino"])
    _di(idioma.texto("terminal_confirmar_en_brida", donde=idioma.texto("terminal_donde_almacenamiento")))
    return 0
