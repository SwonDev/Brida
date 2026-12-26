#!/usr/bin/env python3
"""Genera lo que la app y sus pruebas leen del catálogo de operaciones del backend.

Uso: generar-catalogo-operaciones.py [--comprobar]

Escribe las herramientas del Asistente que usa la app (títulos, límites, área, si solo consulta, lo que firma y si trae texto de fuera), y la copia del catálogo que usan las
pruebas de Swift y de Rust. Con `--comprobar` no escribe: termina con 1 si algo quedó atrasado.
"""
from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

APP = Path(__file__).resolve().parents[1]
CATALOGO = APP / "Tests/GestorModelosTests/Fixtures/catalogo_operaciones_backend.json"
HERRAMIENTAS = APP / "Sources/GestorModelosCore/Resources/herramientas-brida.json"


def limites(esquema: dict) -> dict[str, dict[str, int]]:
    """Mínimo y máximo de cada argumento entero, para que la app valide lo mismo que el backend."""
    return {campo: {"minimo": reglas["minimum"], "maximo": reglas["maximum"]}
            for campo, reglas in esquema["properties"].items()
            if reglas.get("type") == "integer" and "minimum" in reglas and "maximum" in reglas}


def contenidos() -> dict[Path, str]:
    """Cada archivo generado con el contenido que le corresponde al catálogo actual."""
    from gestor_modelos.catalogo_operaciones import CATALOGO as OPERACIONES
    from gestor_modelos.catalogo_operaciones import catalogo_a_json

    catalogo = catalogo_a_json()
    herramientas = {
        "areas": [{"id": id_, "titulos": area["titles"]} for id_, area in catalogo["areas"].items()],
        "herramientas": [{"nombre": operacion.id, "area": operacion.area, "titulos": dict(operacion.titulos),
                          "limites": limites(operacion.entrada), "firma": sorted(operacion.acciones_firmadas()),
                          "pide_aprobacion": operacion.aprobacion is not None,
                          "pregunta_segun_el_efecto": bool(operacion.aprobacion and operacion.aprobacion.solo_con),
                          "consulta": operacion.riesgo == "lectura",
                          "de_fuera": operacion.trae_texto_de_fuera()}
                         for operacion in OPERACIONES],
    }
    return {ruta: json.dumps(datos, ensure_ascii=False, indent=2) + "\n"
            for ruta, datos in ((CATALOGO, catalogo), (HERRAMIENTAS, herramientas))}


def main() -> int:
    analizador = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    analizador.add_argument("--comprobar", action="store_true", help="no escribe; falla si algo quedó atrasado")
    comprobar = analizador.parse_args().comprobar
    sys.path.insert(0, str(APP.parent / "backend"))
    sys.dont_write_bytecode = True
    atrasados = [(ruta, texto) for ruta, texto in contenidos().items()
                 if not ruta.is_file() or ruta.read_text(encoding="utf-8") != texto]
    for ruta, texto in atrasados:
        if not comprobar:
            ruta.write_text(texto, encoding="utf-8")
        print(f"{'atrasado' if comprobar else 'generado'}: {ruta.relative_to(APP)}")
    return 1 if comprobar and atrasados else 0


if __name__ == "__main__":
    raise SystemExit(main())
