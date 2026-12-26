"""Sustituciones de pruebas sobre `motores` que alcanzan a todos sus módulos.

Los módulos nuevos importan los nombres entre sí, así que sustituir un nombre solo en la fachada
dejaría sin efecto las llamadas internas. Estos ayudantes aplican cada sustitución en la fachada y
en los módulos donde existe el nombre, y la restauran al salir.
"""
from __future__ import annotations

from unittest import mock

from gestor_modelos import (
    motores,
    motores_construccion,
    motores_destino,
    motores_entorno,
    motores_estado,
    motores_instalacion,
    motores_mantenimiento,
    motores_registro,
    motores_versiones,
    motores_vetos,
)

_MODULOS = (
    motores,
    motores_registro,
    motores_destino,
    motores_vetos,
    motores_mantenimiento,
    motores_versiones,
    motores_entorno,
    motores_construccion,
    motores_estado,
    motores_instalacion,
)


class _Destino:
    """Destino de `mock.patch` que propaga cada cambio a la fachada y a los módulos que tienen el nombre."""

    @property
    def __dict__(self):
        return vars(motores)

    def __getattr__(self, nombre: str):
        return getattr(motores, nombre)

    def __setattr__(self, nombre: str, valor) -> None:
        setattr(motores, nombre, valor)
        for modulo in _MODULOS[1:]:
            if hasattr(modulo, nombre):
                setattr(modulo, nombre, valor)

    def __delattr__(self, nombre: str) -> None:
        if hasattr(motores, nombre):
            delattr(motores, nombre)
        for modulo in _MODULOS[1:]:
            if hasattr(modulo, nombre):
                delattr(modulo, nombre)


_DESTINO = _Destino()


def parchear(objetivo, nombre, *args, **kwargs):
    """Como `mock.patch.object`; si el objetivo es `motores`, sustituye el nombre en todos sus módulos."""
    if objetivo is motores:
        return mock.patch.object(_DESTINO, nombre, *args, **kwargs)
    return mock.patch.object(objetivo, nombre, *args, **kwargs)


def parchear_motores(nombre, *args, **kwargs):
    """Sustituye un nombre de `motores` en la fachada y en los módulos que lo usan."""
    return parchear(motores, nombre, *args, **kwargs)


def multiple(objetivo, **kwargs):
    """Como `mock.patch.multiple`; si el objetivo es `motores`, propaga cada nombre a todos sus módulos."""
    if objetivo is motores:
        return mock.patch.multiple(_DESTINO, **kwargs)
    return mock.patch.multiple(objetivo, **kwargs)


def asignar(nombre: str, valor) -> None:
    """Asigna un atributo de `motores` en la fachada y en todos los módulos que ya lo tienen."""
    setattr(_DESTINO, nombre, valor)
