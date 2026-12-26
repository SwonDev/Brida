#!/usr/bin/env python3
"""La edad de algo guardado se mira en un solo sitio por lenguaje: `relojes.reciente` en Python (también `util.reciente`) y `util::reciente` en Rust.

Con «ahora - marca < plazo» escrito a mano, una marca hecha con el reloj del Mac adelantado cuenta como reciente hasta que
la hora la alcanza: entretanto no se comprueban novedades, no se actualiza y no se reintenta nada.

    scripts/guarda-relojes.py    falla si una comparación usa la hora del Mac sin pasar por `reciente`

Mira el servicio en Python y en Rust y el servidor de herramientas, sin sus pruebas. No mira lo que se mide con un reloj monótono ni lo que empieza y acaba en
la misma función. Donde una marca del futuro deba contar de otra forma (borrar, una espera de seguridad, un trabajo que arranca),
la línea lleva `reloj: <motivo>` en un comentario; una marca que ya no exime nada también falla.

No ve una edad que se devuelve desde otra función o se guarda en un campo antes de compararla.
"""
from __future__ import annotations

import ast
import re
import sys
from pathlib import Path

RAIZ = Path(__file__).resolve().parent.parent
MARCA = re.compile(r"(?:#|//)\s*(?:.*\s)?reloj:[ \t]*(.*)$")
EXENTOS = ("/relojes.py", "brida-nucleo/src/util.rs")
HORA_PY = {"time.time", "_time.time", "_t.time", "datetime.now", "datetime.datetime.now", "_dt.datetime.now", "dt.datetime.now",
           "_ahora"}
NOMBRES_HORA = {"ahora", "now"}
_AHORA_RS = r"(?:\bahora\b(?:\(\)|\)\(\))?|SystemTime::now\(\)|Timestamp::now\(\))"
RESTA_RS = re.compile(_AHORA_RS + r"(?:\.as_secs(?:_f64)?\(\))?\s*(?:-(?![>=])|\.(?:saturating_sub|checked_sub|duration_since)\()(?!\s*(?:UNIX_EPOCH|SystemTime::UNIX_EPOCH|std::time::UNIX_EPOCH))"
                      r"|\.elapsed\(\)\s*\.(?:ok|is_ok_and|map|map_or|unwrap_or\w*)\(")
COMPARA_RS = re.compile(r"\.contains\(|\s[<>]=?\s")
EDAD_RS = re.compile(r"\blet\s+(?:mut\s+)?(\w+)(?:\s*:[^=]+)?\s*=")
TEXTOS_RS = re.compile(r'(//[^\n]*|/\*.*?\*/)|r?#+".*?"#+|"(?:\\.|[^"\\])*"|\x27(?:\\.|[^\x27\\])\x27', re.S)


def _es_hora(nodo: ast.AST, asignados: dict[str, list[ast.AST]]) -> bool:
    """Si el valor es la hora del Mac. Un nombre lo es si lo dice su nombre o su asignación, salvo que venga de un reloj monótono."""
    if isinstance(nodo, ast.Call):
        return ast.unparse(nodo.func) in HORA_PY
    if isinstance(nodo, (ast.IfExp, ast.BoolOp)):
        return any(_es_hora(n, asignados) for n in ast.iter_child_nodes(nodo))
    if not isinstance(nodo, ast.Name):
        return False
    valores = asignados.get(nodo.id, [])
    if any(re.search(r"monotonic|perf_counter|reloj", ast.unparse(v)) for v in valores):
        return False
    return nodo.id in NOMBRES_HORA or any(isinstance(v, (ast.Call, ast.IfExp, ast.BoolOp)) and _es_hora(v, {}) for v in valores)


def _nace_aqui(nodo: ast.AST, asignados: dict[str, list[ast.AST]]) -> bool:
    """La marca se tomó en esta misma función: es una duración, no algo guardado."""
    valores = asignados.get(nodo.id, []) if isinstance(nodo, ast.Name) else []
    return bool(valores) and all(_es_hora(v, {}) or isinstance(v, ast.Constant) for v in valores) and any(_es_hora(v, {}) for v in valores)


def _edades(nodo: ast.AST, asignados: dict[str, list[ast.AST]]) -> bool:
    return any(isinstance(n, ast.BinOp) and isinstance(n.op, ast.Sub) and _es_hora(n.left, asignados)
               and not _nace_aqui(n.right, asignados) for n in _cuentas(nodo))


def _cuentas(nodo: ast.AST):
    """El valor y sus partes, sin entrar en otra comparación: «cuántas son recientes» no es una edad."""
    yield nodo
    for hijo in ast.iter_child_nodes(nodo):
        if not isinstance(hijo, ast.Compare):
            yield from _cuentas(hijo)


def _propios(funcion: ast.AST):
    """Los nodos de una función sin los de las que contiene."""
    pendientes = list(ast.iter_child_nodes(funcion))
    while pendientes:
        nodo = pendientes.pop()
        yield nodo
        if not isinstance(nodo, (ast.FunctionDef, ast.AsyncFunctionDef, ast.Lambda)):
            pendientes += ast.iter_child_nodes(nodo)


def en_python(texto: str) -> list[tuple[int, int]]:
    """Las comparaciones sueltas, cada una con sus líneas de principio y fin."""
    sueltas: list[tuple[int, int]] = []

    def mira(funcion: ast.AST, heredados: dict[str, list[ast.AST]]) -> None:
        nodos, asignados = list(_propios(funcion)), dict(heredados)
        for n in nodos:
            destinos = n.targets if isinstance(n, ast.Assign) else [n.target] if isinstance(n, (ast.AnnAssign, ast.NamedExpr)) else []
            for d in destinos:
                pares = zip(d.elts, n.value.elts) if isinstance(d, ast.Tuple) and isinstance(n.value, ast.Tuple) else [(d, n.value)]
                for nombre, valor in pares:
                    if isinstance(nombre, ast.Name) and valor is not None:
                        asignados[nombre.id] = [*asignados.get(nombre.id, []), valor]
        for n in nodos:
            if isinstance(n, ast.Compare):
                con_edad = _edades(n, asignados) or any(
                    isinstance(x, ast.Name) and any(_edades(v, asignados) for v in asignados.get(x.id, [])) for x in ast.walk(n))
                if con_edad and any(isinstance(o, (ast.Lt, ast.LtE, ast.Gt, ast.GtE)) for o in n.ops):
                    sueltas.append((n.lineno, n.end_lineno or n.lineno))
            elif isinstance(n, (ast.FunctionDef, ast.AsyncFunctionDef, ast.Lambda)):
                mira(n, asignados)

    mira(ast.parse(texto), {})
    return sorted(set(sueltas))


def _monotono(texto: str, posicion: int) -> bool:
    """El «ahora» de esta función es un `Instant`."""
    funcion = texto[max(texto.rfind("fn ", 0, posicion), 0):posicion]
    return bool(re.search(r"\bahora\s*(?::\s*Instant|=\s*Instant::now)", funcion))


def en_rust(texto: str) -> list[tuple[int, int]]:
    """Las sentencias de Rust que restan a la hora del Mac y comparan, o que guardan esa resta en un nombre que se compara."""
    texto = texto.split("#[cfg(test)]\nmod ")[0]
    limpio = TEXTOS_RS.sub(lambda m: re.sub(r"[^\n]", " ", m[0]), texto)
    sueltas, linea = [], lambda p: limpio.count("\n", 0, p) + 1
    for s in re.finditer(r"[^;{}]+", limpio):
        if not (resta := RESTA_RS.search(s[0])) or _monotono(limpio, s.start()):
            continue
        desde = s.start() + resta.start()
        if COMPARA_RS.search(s[0]):
            sueltas.append((linea(desde), linea(s.end())))
        elif edad := EDAD_RS.search(s[0]):
            resto = limpio[s.end():].split("\nfn ")[0].split("\n}\n")[0]
            if uso := re.search(rf"\b{edad[1]}\b[^;{{}}\n]*\s[<>]=?\s|\s[<>]=?\s*{edad[1]}\b|\.contains\(&{edad[1]}\)|\|(\w+)\|\s*\1\s*[<>]=?", resto):
                sueltas.append((linea(desde), linea(s.end() + uso.end())))
    return sueltas


def revisa(texto: str, rust: bool) -> list[str]:
    """Lo que falla en un archivo, con su línea."""
    lineas, usadas, fallos = texto.splitlines(), set(), []
    marcas = {i: m[1].strip() for i, linea in enumerate(lineas, 1) if (m := MARCA.search(linea))}
    for desde, hasta in (en_rust if rust else en_python)(texto):
        # También vale un comentario en la línea de encima, para no alargar la comparación.
        encima = desde - 1 if lineas[desde - 2].lstrip().startswith(("#", "//")) else desde
        propias = [i for i in range(encima, hasta + 1) if i in marcas]
        usadas.update(propias)
        if not propias:
            fallos.append(f"{desde}: compara con la hora del Mac sin `util.reciente`: {lineas[desde - 1].strip()[:110]}")
        elif not any(marcas[i] for i in propias):
            fallos.append(f"{desde}: la marca `reloj:` no dice el motivo")
    return fallos + [f"{i}: la marca `reloj:` ya no exime nada" for i in marcas if i not in usadas]


def archivos() -> list[Path]:
    servicio = RAIZ / "backend"
    python = [p for p in [*servicio.glob("*.py"), *(servicio / "gestor_modelos").rglob("*.py"),
                         *(RAIZ / "App/mcp/brida_mcp").rglob("*.py")] if "pruebas" not in p.parts]
    ordenes = [p for p in (servicio / "bin").iterdir() if p.is_file() and b"python" in p.read_bytes()[:200].split(b"\n")[0]]
    rust = [p for c in ("brida-nucleo", "brida-ordenes", "app") for p in (servicio / "rust" / c / "src").rglob("*.rs")
            if p.stem != "pruebas" and "pruebas" not in p.parts]
    return sorted(p for p in [*python, *ordenes, *rust] if not p.as_posix().endswith(EXENTOS))


def main() -> int:
    vistos, fallos = archivos(), []
    for ruta in vistos:
        # Un archivo que no se puede leer no pasa por bueno: `ast.parse` lanza.
        fallos += [f"{ruta.relative_to(RAIZ)}:{f}" for f in revisa(ruta.read_text(encoding="utf-8"), ruta.suffix == ".rs")]
    print("\n".join([*fallos, f"relojes: {len(fallos)} por arreglar en {len(vistos)} archivos"]))
    return 1 if fallos else 0


if __name__ == "__main__":
    sys.exit(main())
