#!/usr/bin/env python3
"""Avisos de seguridad de todo lo que Brida enlaza, incluye o instala: Rust, Python y Swift.

    avisos.py [--raiz REPO] [--json]

Lee las versiones de los archivos de bloqueo y las consulta en OSV. Falla si alguna tiene un aviso que no esté
en `scripts/avisos-aceptados.json` con su motivo y su fecha de caducidad, si una aceptación caducó o ya no hace
falta, y también si OSV no responde: sin respuesta no se sabe si algo es vulnerable.

Los inventarios de `datos/suministro/locks` describen motores que mantienen otros proyectos y que Brida no
instala desde ahí; sus avisos se cuentan aparte y no hacen fallar la revisión.
"""
from __future__ import annotations

import argparse
import datetime
import json
import re
import sys
import tomllib
from collections.abc import Callable, Iterator
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "backend"))
from gestor_modelos.avisos_seguridad import avisos_osv  # noqa: E402

RAIZ = Path(__file__).resolve().parents[1]
ACEPTADOS = Path("scripts/avisos-aceptados.json")
REQUISITOS = (
    "App/python/requisitos.txt",
    "backend/gestor_modelos/*requisitos*.txt",
    "backend/gestor_modelos/*requisitos*.lock",
    "backend/gestor_modelos/locks/*.lock",
)
INVENTARIOS = "datos/suministro/locks/*.txt"
POR_CONSULTA = 500
FIJADO = re.compile(r"^([A-Za-z0-9][A-Za-z0-9._-]*)(?:\[[^\]]*\])?==([^\s;\\]+)", re.M)

Consulta = Callable[[list[dict[str, str]]], dict[str, list[dict[str, str]]]]


class ErrorAvisos(Exception):
    """La revisión no se puede completar."""


def _ficha(ecosistema: str, nombre: str, version: str, origen: Path, raiz: Path) -> dict[str, str]:
    donde = origen.relative_to(raiz).as_posix()
    return {"clave": f"{donde} {nombre} {version}", "paquete": nombre, "ecosistema": ecosistema,
            "version": version, "donde": donde}


def _uno_o_mas(raiz: Path, patron: str) -> list[Path]:
    rutas = sorted(raiz.glob(patron))
    if not rutas:
        raise ErrorAvisos(f"no hay ningún archivo «{patron}»")
    return rutas


def _python(raiz: Path, ruta: Path) -> Iterator[dict[str, str]]:
    fijados = FIJADO.findall(ruta.read_text(encoding="utf-8"))
    if not fijados:
        raise ErrorAvisos(f"{ruta.relative_to(raiz)} no fija ninguna versión")
    return (_ficha("PyPI", nombre, version, ruta, raiz) for nombre, version in fijados)


def paquetes(raiz: Path) -> list[dict[str, str]]:
    """Todo lo que viaja en la app, lo que instala y las herramientas con que se compila y se prueba."""
    fichas: list[dict[str, str]] = []
    for cargo in (raiz / "backend/rust/Cargo.lock", raiz / "backend/terminal/Cargo.lock"):
        fichas += [_ficha("crates.io", p["name"], p["version"], cargo, raiz)
                   for p in tomllib.loads(cargo.read_text(encoding="utf-8"))["package"] if p.get("source")]
    swift = raiz / "App/Package.resolved"
    for pin in json.loads(swift.read_text(encoding="utf-8"))["pins"]:
        if not pin["state"].get("version"):
            raise ErrorAvisos(f"el paquete Swift «{pin['identity']}» no está fijado a una versión publicada")
        nombre = pin["location"].removeprefix("https://").removesuffix(".git")
        fichas.append(_ficha("SwiftURL", nombre, pin["state"]["version"], swift, raiz))
    uv = raiz / "uv.lock"
    fichas += [_ficha("PyPI", p["name"], p["version"], uv, raiz)
               for p in tomllib.loads(uv.read_text(encoding="utf-8"))["package"] if "registry" in p.get("source", {})]
    for patron in REQUISITOS:
        for ruta in _uno_o_mas(raiz, patron):
            fichas += _python(raiz, ruta)
    return fichas


def inventarios(raiz: Path) -> list[dict[str, str]]:
    return [ficha for ruta in sorted(raiz.glob(INVENTARIOS)) for ficha in _python(raiz, ruta)]


def consultar(fichas: list[dict[str, str]], osv: Consulta) -> list[dict[str, str]]:
    """Un hallazgo por aviso, paquete y archivo."""
    hallazgos = []
    for inicio in range(0, len(fichas), POR_CONSULTA):
        lote = fichas[inicio:inicio + POR_CONSULTA]
        try:
            respuesta = osv(lote)
        except (OSError, ValueError) as error:
            raise ErrorAvisos(f"OSV no ha respondido: {error}") from error
        hallazgos += [{**ficha, "aviso": aviso["id"]} for ficha in lote for aviso in respuesta.get(ficha["clave"], [])]
    return hallazgos


def _nombre(paquete: str) -> str:
    return re.sub(r"[-_.]+", "-", paquete).lower()


def contrastar(hallazgos: list[dict[str, str]], aceptados: list[dict], hoy: datetime.date) -> list[str]:
    """Lo que impide publicar: avisos sin aceptar y aceptaciones caducadas, sin motivo o que ya sobran."""
    defectos, usadas = [], set()
    for hallazgo in hallazgos:
        hueco = (hallazgo["aviso"], _nombre(hallazgo["paquete"]), hallazgo["donde"])
        aceptacion = next((i for i, a in enumerate(aceptados)
                           if (a["aviso"], _nombre(a["paquete"])) == hueco[:2] and hueco[2] in a["donde"]), None)
        if aceptacion is None:
            defectos.append(f"{hallazgo['paquete']} {hallazgo['version']} ({hallazgo['donde']}): {hallazgo['aviso']}")
        else:
            usadas.add((aceptacion, hueco[2]))
    for indice, aceptacion in enumerate(aceptados):
        titulo = f"{aceptacion['aviso']} de {aceptacion['paquete']}"
        if not aceptacion.get("motivo", "").strip():
            defectos.append(f"la aceptación de {titulo} no dice por qué")
        if datetime.date.fromisoformat(aceptacion["caduca"]) < hoy:
            defectos.append(f"la aceptación de {titulo} caducó el {aceptacion['caduca']}")
        defectos += [f"la aceptación de {titulo} ya no hace falta en {donde}"
                     for donde in aceptacion["donde"] if (indice, donde) not in usadas]
    return defectos


def revisar(raiz: Path, osv: Consulta = avisos_osv, hoy: datetime.date | None = None) -> dict:
    propios, ajenos = paquetes(raiz), inventarios(raiz)
    aceptados = json.loads((raiz / ACEPTADOS).read_text(encoding="utf-8"))["aceptados"]
    hallazgos = consultar(propios, osv)
    return {
        "revisados": len(propios),
        "aceptados": sorted({f"{h['aviso']} ({h['paquete']} {h['version']})" for h in hallazgos}),
        "defectos": contrastar(hallazgos, aceptados, hoy or datetime.date.today()),
        "inventarios": {"revisados": len(ajenos), "avisos": len(consultar(ajenos, osv))},
    }


def main(argumentos: list[str] | None = None) -> int:
    analizador = argparse.ArgumentParser(description=(__doc__ or "").splitlines()[0])
    analizador.add_argument("--raiz", type=Path, default=RAIZ)
    analizador.add_argument("--json", action="store_true")
    opciones = analizador.parse_args(argumentos)
    try:
        informe = revisar(opciones.raiz.resolve())
    except (ErrorAvisos, OSError, KeyError, ValueError) as error:
        print(f"avisos: {error}", file=sys.stderr)
        return 2
    if opciones.json:
        print(json.dumps(informe, ensure_ascii=False, indent=2))
    else:
        for defecto in informe["defectos"]:
            print(f"avisos: {defecto}", file=sys.stderr)
        ajenos = informe["inventarios"]
        print(f"avisos: {informe['revisados']} paquetes revisados, {len(informe['defectos'])} sin resolver; "
              f"inventarios de motores: {ajenos['avisos']} avisos en {ajenos['revisados']} paquetes")
    return 1 if informe["defectos"] else 0


if __name__ == "__main__":
    raise SystemExit(main())
