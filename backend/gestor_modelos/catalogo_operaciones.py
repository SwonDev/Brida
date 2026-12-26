"""Catálogo de operaciones del backend (VISION §6.1): la única fuente de verdad.

Toda capacidad de Brida es una operación con contrato tipado: qué hace, sus títulos, sus esquemas,
cómo se ejecuta, qué arriesga, si pide aprobación y quién es su dueño. Cada área declara las suyas
en el paquete `catalogo`; este módulo las reúne y las publica:

- `modelos-control operaciones --json` publica `catalogo_a_json()` (solo lectura);
- el servidor MCP del Asistente, en Python y en Rust, construye sus herramientas con él;
- `App/scripts/generar-catalogo-operaciones.py` genera de él los títulos que muestra la app;
- `catalogo.cobertura` cruza el catálogo con todas las órdenes que la app puede lanzar.

El módulo se autovalida al importarse: un catálogo roto no carga.
"""
from __future__ import annotations

from typing import Iterable

from .catalogo import (ajustes, app, archivos, automatismos, barra, busqueda, consultas, descargas, entrenamiento, espacio,
                       flujos, galeria, generacion, interfaz, mac, mantenimiento, modelos, motores, personal, red,
                       reparacion, servidores, velocidad)
from .catalogo.areas import AREAS
from .catalogo.contrato import (PROGRESOS, REFERENCIAS, REVERSIBILIDADES, RIESGOS, VACIO as ESQUEMA_VACIO,
                                Aprobacion, Ejecucion, Operacion)
from .catalogo.interfaz import (ALIAS_SECCIONES, COMANDOS_UI, ID_SECCION_ALMACENAMIENTO, PESTANAS_UI,
                                SECCIONES, SECCIONES_FILTRABLES)

__all__ = ["ALIAS_SECCIONES", "AREAS", "Aprobacion", "CATALOGO", "COMANDOS_UI", "ESQUEMA_VACIO", "Ejecucion",
           "ID_SECCION_ALMACENAMIENTO", "Operacion", "PESTANAS_UI", "PROGRESOS", "REVERSIBILIDADES", "RIESGOS",
           "SECCIONES", "SECCIONES_FILTRABLES", "VERSION_CONTRATO", "catalogo_a_json", "validar_catalogo"]

VERSION_CONTRATO = 1
MODULOS = (interfaz, consultas, modelos, descargas, archivos, motores, servidores, velocidad, ajustes, generacion,
           flujos, galeria, busqueda, reparacion, espacio, mantenimiento, automatismos, entrenamiento, mac, app, red,
           barra, personal)
CATALOGO: tuple[Operacion, ...] = tuple(operacion for modulo in MODULOS for operacion in modulo.OPERACIONES)


def validar_catalogo(operaciones: Iterable[Operacion]) -> None:
    """Falla cerrado si se repite un id, un área no existe o una consulta previa no solo lee."""
    por_id: dict[str, Operacion] = {}
    for operacion in operaciones:
        if operacion.id in por_id:
            raise ValueError(f"{operacion.id}: id de operación duplicado")
        if operacion.area not in AREAS:
            raise ValueError(f"{operacion.id}: área desconocida")
        por_id[operacion.id] = operacion
    for operacion in por_id.values():
        if operacion.aprobacion is None or operacion.aprobacion.previa is None:
            continue
        previa = por_id.get(operacion.aprobacion.previa)
        if previa is None or previa.riesgo != "lectura" or previa.ejecucion is None:
            raise ValueError(f"{operacion.id}: la consulta previa no es una lectura del catálogo")
        if any(operacion.entrada["properties"].get(nombre) != spec
               for nombre, spec in previa.entrada["properties"].items()):
            raise ValueError(f"{operacion.id}: la consulta previa no recibe los mismos argumentos")
        campos = previa.salida["properties"]["datos"].get("properties", {})
        if ausentes := sorted(operacion.aprobacion.campos_previa() - set(campos)):
            raise ValueError(f"{operacion.id}: la consulta previa no devuelve {', '.join(ausentes)}")


def catalogo_a_json() -> dict:
    """El catálogo y la superficie de la interfaz en su forma de contrato publicada."""
    return {
        "version_contrato": VERSION_CONTRATO,
        "areas": {id_: {"titles": dict(area.titulos), "description": area.descripcion}
                  for id_, area in AREAS.items()},
        "referencias": {cual: dict(lista) for cual, lista in REFERENCIAS.items()},
        "operaciones": [operacion.a_dict() for operacion in CATALOGO],
        "superficie_ui": {
            "secciones": dict(SECCIONES),
            "alias": dict(ALIAS_SECCIONES),
            "pestanas": {seccion: sorted(pestanas) for seccion, pestanas in PESTANAS_UI.items()},
            "filtrables": sorted(SECCIONES_FILTRABLES),
            "comandos": dict(COMANDOS_UI),
        },
    }


validar_catalogo(CATALOGO)
