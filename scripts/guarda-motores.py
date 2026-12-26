#!/usr/bin/env python3
"""Los motores se cuentan y se llaman igual en el registro del servicio, en la app y en los README, los cambios y las notas de cada versión, y
cada uno tiene decidido cómo se protege su servidor.

    scripts/guarda-motores.py            falla si una cifra o un nombre no coincide con `backend/gestor_modelos/motores.json`, o si
                                         falta un motor en las tablas de `backend/gestor_modelos/claves_motor.py`
    scripts/guarda-motores.py --aplica   escribe en los cambios y en las notas las cifras que da el registro
"""
from __future__ import annotations

import os
import re
import sys
import tempfile
from pathlib import Path

RAIZ = Path(__file__).resolve().parent.parent
NOMBRES_APP = RAIZ / "App/Sources/GestorModelosCore/Presentacion/NombreModelo.swift"
README = tuple(sorted(p.name for p in RAIZ.glob("README*.md") if re.fullmatch(r"README(\.(es|en|zh-Hans))?\.md", p.name)))
ORDENES = RAIZ / "backend/gestor_modelos/servidor/ordenes_motor.py"
SEGURIDAD = tuple(sorted(RAIZ.glob("SECURITY*.md")))
# Así empieza, en cada idioma, el punto que los nombra.
SIN_CLAVE = ("contestan sin clave", "answer without a key", "无需密钥即可应答")


def del_registro() -> tuple[dict[str, str], int]:
    """({motor: nombre}, cuántos instala Brida), leído con un HOME vacío para no mirar los de este Mac."""
    with tempfile.TemporaryDirectory() as casa:
        os.environ["HOME"] = casa
        sys.path.insert(0, str(RAIZ / "backend"))
        from gestor_modelos import estado_sistema, motores
        registro = motores.registro()
        instala = sum(motores.instalable(i, registro) or estado_sistema._repone_su_mantenedor(i, None, False) for i in registro)
    return {i: spec["nombre"] for i, spec in registro.items()}, instala


def fallos(nombres: dict[str, str], instala: int, app: str, readmes: dict[str, str]) -> list[str]:
    en_app = dict(re.findall(r'"([\w.-]+)": "([^"]+)"', app.split("var motoresConocidos", 1)[-1].split("] }", 1)[0]))
    res = [f"{NOMBRES_APP.name}: «{i}» se llama «{en_app.get(i)}» y en el registro «{n}»" for i, n in nombres.items() if en_app.get(i) != n]
    for archivo, texto in readmes.items():
        seccion = texto[re.search(r"^### \d", texto, re.M).start():]
        cifras = [tuple(map(int, re.findall(r"\d+(?![\dD])", parte)[:2])) for parte in seccion.split("\n\n")[:2]]
        if any(c != (len(nombres), instala) for c in cifras):
            res.append(f"{archivo}: dice {cifras} y son {len(nombres)} motores, {instala} instalables")
    return res


def cifras_sueltas(textos: dict[str, str], conocidos: int, instala: int) -> list[str]:
    """«39 motores conocidos y 30 instalables» en los cambios, y «Instalar 30 motores» en las notas."""
    res = []
    for archivo, texto in textos.items():
        dichas = [(int(a), int(b or instala)) for a, b in re.findall(
            r"^- (?:收录 )?(\d+) (?:motores conocidos|known engines|种引擎)(?:[^.。\n]*? (\d+) (?:instalables|of them installable|种可安装))?", texto, re.M)]
        dichas += [(conocidos, int(n)) for n in re.findall(r"^- (?:Install|Instalar|安装) (\d+) (?:engines|motores|种引擎)", texto, re.M)]
        if not dichas:
            res.append(f"{archivo}: ya no dice cuántos motores hay, o lo dice de otra manera")
        res += [f"{archivo}: dice {d} y son {conocidos} motores, {instala} instalables" for d in dichas if d != (conocidos, instala)]
    return res


_CAMBIO = re.compile(
    r"^(- (?:收录 )?)(\d+)( (?:motores conocidos|known engines|种引擎))"
    r"(?:(?P<medio>[^.。\n]*?) (?P<cuantos>\d+)(?P<sep> )(?P<fin>instalables|of them installable|种可安装))?",
    re.M,
)
_NOTA = re.compile(r"^(- (?:Install|Instalar|安装) )(\d+)( (?:engines|motores|种引擎))", re.M)


def escribe_cifras(texto: str, conocidos: int, instala: int) -> str:
    """Pone las cifras que da el registro en los cambios y en las notas, sin tocar lo demás."""
    def cambio(m: re.Match[str]) -> str:
        dicho = f"{m.group(1)}{conocidos}{m.group(3)}"
        if m.group("cuantos") is not None:
            dicho += f"{m.group('medio')} {instala}{m.group('sep')}{m.group('fin')}"
        return dicho

    return _NOTA.sub(lambda m: f"{m.group(1)}{instala}{m.group(3)}", _CAMBIO.sub(cambio, texto))


def proteccion() -> dict[str, set[str]]:
    """Las tablas de `claves_motor`. Va después de `del_registro`, que prepara la ruta de importación."""
    from gestor_modelos import claves_motor as c
    return {"VARIABLES": set(c.VARIABLES), "CON_GUARDIA": set(c.CON_GUARDIA), "ABIERTOS": set(c.ABIERTOS),
            "SIN_SERVIDOR": set(c.SIN_SERVIDOR)}


def sin_proteger(nombres: dict[str, str], tablas: dict[str, set[str]], ordenes: str, seguridad: dict[str, str]) -> list[str]:
    """Cada motor, en una sola tabla; el que arranca el gestor no puede pasar por uno sin servidor, y el que contesta sin
    clave se dice en SECURITY.md, en cada idioma."""
    arrancados = set(re.findall(r'\bmotor == "([\w.-]+)"', ordenes))
    res = []
    for ident in sorted({*nombres, *arrancados, *set().union(*tablas.values())}):
        en = [tabla for tabla, idents in tablas.items() if ident in idents]
        if ident not in nombres and ident not in arrancados:
            res.append(f"claves_motor.py: «{ident}» ya no es un motor")
        elif len(en) != 1:
            donde = f"está en {' y '.join(en)}" if en else "no está en ninguna tabla"
            res.append(f"claves_motor.py: «{ident}» {donde}; decide cómo se protege")
        elif ident in arrancados and en == ["SIN_SERVIDOR"]:
            res.append(f"claves_motor.py: «{ident}» está en SIN_SERVIDOR y {ORDENES.name} arranca su servidor")
    for archivo, texto in seguridad.items():
        abiertos = next((p for p in re.split(r"\n(?=- |\n)", texto) if any(frase in p for frase in SIN_CLAVE)), "")
        for ident in sorted(tablas["ABIERTOS"]):
            nombre = nombres.get(ident, ident.upper())
            if not re.search(rf"(?<![A-Za-z\d.-]){re.escape(nombre)}(?![A-Za-z\d-])", abiertos):
                res.append(f"{archivo}: no dice que {nombre} contesta sin clave")
    return res


def main(argumentos: list[str] | None = None) -> int:
    argumentos = sys.argv[1:] if argumentos is None else argumentos
    if set(argumentos) - {"--aplica"}:
        print("uso: scripts/guarda-motores.py [--aplica]", file=sys.stderr)
        return 2
    nombres, instala = del_registro()
    malos = fallos(nombres, instala, NOMBRES_APP.read_text(encoding="utf-8"),
                   {a: (RAIZ / a).read_text(encoding="utf-8") for a in README})
    malos += sin_proteger(nombres, proteccion(), ORDENES.read_text(encoding="utf-8"),
                          {p.name: p.read_text(encoding="utf-8") for p in SEGURIDAD})
    textos = [*RAIZ.glob("CHANGELOG*.md"), *(RAIZ / "docs").glob("CHANGELOG*.md"), *(RAIZ / ".github").glob("notas-*.md")]
    leidos = {p: p.read_text(encoding="utf-8") for p in textos}
    if "--aplica" in argumentos:
        for ruta, texto in leidos.items():
            nuevo = escribe_cifras(texto, len(nombres), instala)
            if nuevo != texto:
                ruta.write_text(nuevo, encoding="utf-8")
                leidos[ruta] = nuevo
    malos += cifras_sueltas({p.name: texto for p, texto in leidos.items()}, len(nombres), instala)
    for malo in malos:
        print(malo)
    print(f"motores: {len(malos) or 'OK'}" + (" por arreglar" if malos else f", {len(nombres)} y {instala} instalables"))
    return 1 if malos else 0


if __name__ == "__main__":
    sys.exit(main())
