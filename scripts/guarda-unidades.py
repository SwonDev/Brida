#!/usr/bin/env python3
"""Lo que se lee en Brida dice KB, MB, GB y TB, nunca KiB, MiB, GiB ni TiB.

Disco y descargas cuentan de 1.000 en 1.000, y la memoria de 1.024 en 1.024. La cuenta la hace un solo sitio por
lenguaje: `FormatoNumeros` en Swift y `cantidades` en Python y en Rust. Hecha a mano junto al texto, la misma cifra salía
distinta en dos pantallas.

    scripts/guarda-unidades.py            falla si algún texto usa las otras unidades o hace la cuenta a mano
    scripts/guarda-unidades.py --aplica   cambia las unidades; la cuenta a mano hay que quitarla

Mira los textos de Swift, Python, Rust y los guiones, los catálogos y los documentos. No mira comentarios ni nombres de código. Una línea que repite lo que escribe otro (las opciones de un motor, una búsqueda) lleva la marca `unidad-literal`.
"""
from __future__ import annotations

import io
import re
import subprocess
import sys
import tokenize
from pathlib import Path

RAIZ = Path(__file__).resolve().parent.parent
MARCA = "unidad-literal"
UNIDAD = re.compile(r"(?<![A-Za-z_])([KMGT])iB(?![A-Za-z_])")
CATALOGOS = re.compile(r"\.xcstrings$|/gestor_modelos/frases/[^/]+\.json$|/gestor_modelos/[^/]+\.json$|/Resources/[^/]+\.json$")
_UNIDAD_ESCRITA = r" ?(?:KB|MB|GB|TB)\b"
# En Swift, cualquier número con la unidad pegada; en Python y en Rust, si en la línea además se divide.
A_MANO = re.compile(r"\\\((?:[^()]|\((?:[^()]|\([^()]*\))*\))*\)" + _UNIDAD_ESCRITA + r"|%[\d.]*[dfg@]" + _UNIDAD_ESCRITA)
A_MANO_CON_CUENTA = re.compile(r"(?=.*(?:/|//|>>) *\(?(?:1e[69]|10(?:00|24)|(?:2|10) *\*\*|1_0\d\d|GI?B|MI?B|[23]0))(?=.*\}" + _UNIDAD_ESCRITA + ")")
FORMATEADORES = ("/FormatoNumeros.swift", "/cantidades.py", "/cantidades.rs")
DOCUMENTOS = re.compile(r"(?:docs/)?(?:README|MANUAL|INSTALL|PRIVACY|SECURITY|CONTRIBUTING|CHANGELOG)(?:\.(?:es|en|zh-Hans))?\.md")
# Los comentarios de Swift y de Rust. Los textos se reconocen para no tomar por comentario el «//» de una dirección.
CON_COMENTARIOS = re.compile(r'''(//[^\n]*|/\*.*?\*/)|"""(?:\\.|[^\\])*?"""|r?#+".*?"#+|"(?:\\.|[^"\\])*"|\x27(?:\\.|[^\x27\\])\x27''', re.S)
_TROZOS_PY = {tokenize.STRING, getattr(tokenize, "FSTRING_MIDDLE", tokenize.STRING)}


def _con_marca(texto: str, posicion: int) -> bool:
    fin = texto.find("\n", posicion)
    return MARCA in texto[texto.rfind("\n", 0, posicion) + 1:fin if fin >= 0 else len(texto)]


def _fuera_de(comentarios: re.Pattern[str], texto: str) -> list[int]:
    dichos = [m.span(1) for m in comentarios.finditer(texto) if m[1]]
    return [u.start() for u in UNIDAD.finditer(texto) if not any(a <= u.start() < b for a, b in dichos)]


def _en_python(texto: str) -> list[int]:
    lineas = [0]
    for linea in texto.splitlines(keepends=True):
        lineas.append(lineas[-1] + len(linea))
    posiciones, inicio_de_orden = [], True
    for t in tokenize.generate_tokens(io.StringIO(texto).readline):
        documenta = t.type == tokenize.STRING and inicio_de_orden
        if t.type in _TROZOS_PY and not documenta and UNIDAD.search(t.string):
            desde, hasta = lineas[t.start[0] - 1] + t.start[1], lineas[t.end[0] - 1] + t.end[1]
            posiciones += [desde + u.start() for u in UNIDAD.finditer(texto[desde:hasta])]
        if t.type not in (tokenize.NL, tokenize.COMMENT):
            inicio_de_orden = t.type in (tokenize.NEWLINE, tokenize.INDENT, tokenize.DEDENT, tokenize.ENCODING)
    return posiciones


def _en_catalogo(ruta: str, texto: str) -> list[int]:
    if ruta.endswith(".xcstrings"):
        return [m.start(1) + u.start() for m in re.finditer(r'"value": "((?:\\.|[^"\\])*)"', texto) for u in UNIDAD.finditer(m[1])]
    return [u.start() for u in UNIDAD.finditer(texto)]


def posiciones(ruta: str, texto: str) -> list[int]:
    """Dónde usa ese archivo una unidad que no toca, sin las líneas marcadas."""
    if DOCUMENTOS.fullmatch(ruta):
        hallazgos = [u.start() for u in UNIDAD.finditer(texto)]
    elif CATALOGOS.search(ruta):
        hallazgos = _en_catalogo(ruta, texto)
    elif ruta.endswith((".swift", ".rs")):
        hallazgos = _fuera_de(CON_COMENTARIOS, texto)
    elif ruta.endswith(".py") or texto.startswith("#!") and "python" in texto.split("\n", 1)[0]:
        hallazgos = _en_python(texto)
    elif ruta.endswith((".sh", ".zsh")) or re.match(r"#!.*\b(?:ba|z)?sh\b", texto):
        hallazgos = _fuera_de(re.compile(r"^\s*(#.*)$", re.M), texto)
    else:
        return []
    return [p for p in hallazgos if not _con_marca(texto, p)]


def a_mano(ruta: str, texto: str) -> list[int]:
    """Las líneas que escriben una cantidad sin pasar por el formateador."""
    if ruta.endswith(FORMATEADORES) or "/Vendor/" in ruta or "/pruebas/" in ruta or "Tests/" in ruta or "/herramientas/" in ruta:
        return []
    es_swift = ruta.endswith(".swift")
    if not es_swift and not ruta.endswith((".py", ".rs")) and "/bin/" not in ruta:
        return []
    patron = A_MANO if es_swift else A_MANO_CON_CUENTA
    return [n for n, linea in enumerate(texto.splitlines(), 1)
            if patron.search(linea) and MARCA not in linea and not linea.lstrip().startswith(("//", "#"))]


def archivos() -> list[str]:
    salida = subprocess.run(["git", "-C", str(RAIZ), "ls-files", "-z", "App", "backend", ":(glob)*.md", ":(glob)docs/*.md",
                             ":!App/scripts", ":!App/python",
                             ":!backend/gestor_modelos/frases/idioma.json"],   # sale de `idioma.py`, que sí se mira
                            capture_output=True, text=True, check=True).stdout
    return [r for r in salida.split("\0") if r and (RAIZ / r).is_file() and not (RAIZ / r).is_symlink()]


def main(argumentos: list[str]) -> int:
    if set(argumentos) - {"--aplica"}:
        print(__doc__, file=sys.stderr)
        return 2
    mal = cuentas = 0
    for ruta in archivos():
        try:
            texto = (RAIZ / ruta).read_text(encoding="utf-8")
        except UnicodeDecodeError:
            continue
        for linea in a_mano(ruta, texto):
            cuentas += 1
            print(f"{ruta}:{linea}: cuenta a mano: {texto.splitlines()[linea - 1].strip()[:140]}")
        if not UNIDAD.search(texto) or not (hallazgos := posiciones(ruta, texto)):
            continue
        mal += len(hallazgos)
        if argumentos:
            for p in reversed(hallazgos):
                texto = texto[:p] + texto[p] + "B" + texto[p + 3:]
            (RAIZ / ruta).write_text(texto, encoding="utf-8")
        else:
            for p in hallazgos:
                linea = texto.count("\n", 0, p) + 1
                print(f"{ruta}:{linea}: {texto.splitlines()[linea - 1].strip()[:160]}")
    print(f"unidades: {mal} {'cambiadas' if argumentos else 'por cambiar'}; {cuentas} cuentas a mano")
    return min(cuentas if argumentos else mal + cuentas, 1)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
