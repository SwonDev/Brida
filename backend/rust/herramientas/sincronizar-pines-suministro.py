#!/usr/bin/env python3
"""Sincroniza los pines de suministro del catálogo desde los manifiestos locales."""

from __future__ import annotations

import argparse
import json
import os
import re
import stat
import tempfile
from pathlib import Path

IDS = (
    "omlx",
    "mlx-vlm",
    "rapid-mlx",
    "comfyui",
    "mflux",
    "mlx-audio",
    "acestep",
    "mtplx",
    "megakernel",
    "haru-mlx",
)


def cierre_objeto(texto: str, inicio: int) -> int:
    profundidad = 0
    cadena = False
    escape = False
    for indice in range(inicio, len(texto)):
        caracter = texto[indice]
        if cadena:
            if escape:
                escape = False
            elif caracter == "\\":
                escape = True
            elif caracter == '"':
                cadena = False
            continue
        if caracter == '"':
            cadena = True
        elif caracter == "{":
            profundidad += 1
        elif caracter == "}":
            profundidad -= 1
            if profundidad == 0:
                return indice
    raise ValueError("objeto JSON sin cierre")


def campo_suministro(indent: str, version: str, commit: str) -> str:
    indent_hijo = indent + "  "
    return (
        f'{indent}"suministro": {{\n'
        f'{indent_hijo}"version": {json.dumps(version, ensure_ascii=False)},\n'
        f'{indent_hijo}"commit": {json.dumps(commit, ensure_ascii=False)}\n'
        f'{indent}}}'
    )


def actualizar_motor(texto: str, ident: str, version: str, commit: str) -> str:
    motor = re.search(rf'(?m)^[ \t]*"{re.escape(ident)}"\s*:\s*\{{', texto)
    if motor is None:
        raise ValueError(f"falta el motor {ident} en motores.json")
    origen = re.search(r'"origen"\s*:\s*\{', texto[motor.end() :])
    if origen is None:
        raise ValueError(f"falta origen para el motor {ident}")
    origen_abre = motor.end() + origen.end() - 1
    origen_cierra = cierre_objeto(texto, origen_abre)
    contenido = texto[origen_abre + 1 : origen_cierra]
    existente = re.search(r'(?m)^([ \t]*)"suministro"\s*:\s*\{', contenido)

    if existente:
        inicio = origen_abre + 1 + existente.start()
        abre = origen_abre + 1 + existente.end() - 1
        cierra = cierre_objeto(texto, abre)
        nuevo = campo_suministro(existente.group(1), version, commit)
        return texto[:inicio] + nuevo + texto[cierra + 1 :]

    newline = texto.find("\n", origen_abre, origen_cierra)
    if newline < 0:
        raise ValueError(f"origen no multilínea para el motor {ident}")
    posicion = newline + 1
    indent_match = re.match(r"[ \t]*", texto[posicion:])
    indent = indent_match.group(0) if indent_match else ""
    if not indent:
        linea_origen = texto.rfind("\n", 0, origen_abre) + 1
        indent = re.match(r"[ \t]*", texto[linea_origen:origen_abre]).group(0) + " "
    tiene_campos = bool(texto[posicion:origen_cierra].strip())
    nuevo = campo_suministro(indent, version, commit)
    if tiene_campos:
        nuevo += ","
    return texto[:posicion] + nuevo + "\n" + texto[posicion:]


def dentro_de(raiz: Path, ruta: Path) -> bool:
    return ruta == raiz or raiz in ruta.parents


def sincronizar(raiz: Path) -> tuple[str, ...]:
    raiz = raiz.resolve(strict=True)
    catalogo = raiz / "backend/gestor_modelos/motores.json"
    manifiestos = raiz / "datos/suministro/manifiestos"
    if not dentro_de(raiz, catalogo.resolve(strict=True)):
        raise ValueError("motores.json queda fuera de la raíz indicada")
    if not dentro_de(raiz, manifiestos.resolve(strict=True)):
        raise ValueError("los manifiestos quedan fuera de la raíz indicada")

    original = catalogo.read_text(encoding="utf-8")
    texto = original
    datos = json.loads(texto)
    actualizados = []
    for ident in IDS:
        ruta = manifiestos / f"{ident}.json"
        if not dentro_de(raiz, ruta.resolve(strict=True)):
            raise ValueError(f"el manifiesto {ident} queda fuera de la raíz indicada")
        manifiesto = json.loads(ruta.read_text(encoding="utf-8"))
        resolver = manifiesto.get("resolver")
        version = resolver.get("version") if isinstance(resolver, dict) else None
        commit = resolver.get("commit") if isinstance(resolver, dict) else None
        if not isinstance(version, str) or not version or not isinstance(commit, str) or not commit:
            raise ValueError(f"resolver sin versión o commit válidos: {ident}")
        if ident not in datos:
            raise ValueError(f"falta el motor {ident} en motores.json")
        texto = actualizar_motor(texto, ident, version, commit)
        actualizados.append(ident)

    sincronizado = json.loads(texto)
    for ident in IDS:
        resolver = json.loads((manifiestos / f"{ident}.json").read_text(encoding="utf-8"))["resolver"]
        pin = sincronizado[ident]["origen"].get("suministro")
        if pin != {"version": resolver["version"], "commit": resolver["commit"]}:
            raise ValueError(f"el pin final no coincide con el manifiesto: {ident}")

    if texto != original:
        if catalogo.read_text(encoding="utf-8") != original:
            raise ValueError("motores.json cambió mientras se generaban los pines")
        modo = stat.S_IMODE(catalogo.stat().st_mode)
        fd, temporal = tempfile.mkstemp(prefix=".motores.json.", dir=catalogo.parent)
        try:
            os.fchmod(fd, modo)
            with os.fdopen(fd, "w", encoding="utf-8", newline="") as salida:
                salida.write(texto)
                salida.flush()
                os.fsync(salida.fileno())
            os.replace(temporal, catalogo)
        finally:
            if os.path.exists(temporal):
                os.unlink(temporal)
    return tuple(actualizados)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", required=True, type=Path, help="raíz aislada del repositorio o borrador")
    args = parser.parse_args()
    try:
        motores = sincronizar(args.root)
    except (OSError, ValueError, json.JSONDecodeError) as error:
        parser.error(str(error))
    print(f"Pines de suministro sincronizados ({len(motores)}): {', '.join(motores)}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
