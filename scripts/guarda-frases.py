#!/usr/bin/env python3
"""Todo texto en español que el servicio enseña a la persona tiene inglés y chino.

Lee los literales del servicio (Python por su árbol, Rust por sus cadenas) y los busca con el mismo traductor que usan las
respuestas. Falla si uno no se reconoce entero, si una frase del catálogo pierde un hueco o si deja español a la vista.

    scripts/guarda-frases.py              comprueba el servicio
    scripts/guarda-frases.py --autoprueba lo mismo, y que detecta los errores que debe detectar
    scripts/guarda-frases.py --regenera   escribe `frases/idioma.json` con los textos de `idioma.py`
"""
from __future__ import annotations

import ast
import functools
import json
import re
import sys
from pathlib import Path

RAIZ = Path(__file__).resolve().parent.parent
BACKEND = RAIZ / "backend"
SERVICIO = BACKEND / "gestor_modelos"
RUST = BACKEND / "rust"
EXENTOS = Path(__file__).with_name("guarda-frases-exentos.json")
DE_IDIOMA = SERVICIO / "frases" / "idioma.json"
sys.path.insert(0, str(BACKEND))
sys.dont_write_bytecode = True

from gestor_modelos import idioma, idioma_frases  # noqa: E402

ORDENES = ("modelos-control", "mcode-servidor", "modelos-vigilante")
# Un dato con este nombre va a un modelo o es la ayuda de la terminal.
NO_VISIBLES = frozenset((
    "content", "contenido", "description", "epilog", "en", "es", "file", "help", "instrucciones", "name", "pregunta",
    "prompt", "role", "sistema", "system", "usage", "zh-Hans",
))
# Lo que recibe una de estas funciones se registra, se busca o se compara.
NO_PINTAN = frozenset((
    "ArgumentParser", "Path", "add_argument", "bitacora", "compile", "count", "debug", "endswith", "exception", "execute",
    "executemany", "find", "findall", "fullmatch", "get", "getenv", "index", "info", "log", "match", "partition", "pop",
    "print", "registrar_log", "replace", "search", "split", "startswith", "strftime", "strptime", "sub", "warning",
))
UNEN = frozenset(("add", "append", "extend", "format", "join", "rstrip", "setdefault", "str", "strip"))
CORRIENTES = frozenset(
    "el la los las un una unos unas de del que no se con para por en sin ya es esta este al su lo y hay falta ha han son "
    "muy más todo todos cada desde hasta sobre entre cuando si a y o ni solo tras según menos vez antes después".split())
# Los catálogos del servicio y sus campos que acaban en una respuesta.
DATOS = {
    "motores.json": {"condicion", "motivo", "nombre", "resumen"},
    "plantillas_generacion/*.json": {"descripcion", "motivo"},
    "catalogo_magnitude.json": {"nota"},
    "catalogo_traduccion.json": {"nota"},
}
HUECO = "0"
# En una frase en inglés, estas palabras solo salen si un trozo se quedó en español.
QUEDA = re.compile(r"\b(?:el|los|las|un|una|del?|que|con|para|por|sin|ya|está|más|desde|hasta|según)\b|[a-z][áéíóúñ]", re.I)
FORMAS_MAXIMAS = 64
RUST_CADENA = re.compile(r'//[^\n]*|/\*.*?\*/|r(#*)"(?P<cruda>.*?)"\1|"(?P<normal>(?:[^"\\]|\\.)*)"|\'(?:[^\'\\]|\\.)\'', re.S)
# Motivos para el compilador, el registro o quien programa: no salen en ninguna respuesta.
RUST_INTERNO = re.compile(
    r"(?:reason\s*=|\.expect\(|expect_err\(|panic!\(|unreachable!\(|assert\w*!\([^;]*|e?println!\(|registro\(|registrar\(|"
    r"\blog\(|NoPortado\w*(?:::\w+)?\(|no_portado\w*\(|Regex::new\(|aviso_registro\(|\.contexto\(|Error::io\()\s*(?:&?format!\(\s*)?$", re.S)


# Una consulta, un guion, un formato de fecha o una lista de nombres del programa.
CODIGO = re.compile(r"%[HYm]|\bNOT LIKE '|^\s*(?:import|SELECT|CREATE TABLE|UPDATE|<!DOCTYPE)\b|\(\?[:P!]|\\[Ab]|\w-\w[\w.-]*\]")
PALABRA = re.compile(r"[a-záéíóúñü]{3,}")


@functools.cache
def vocabulario() -> frozenset[str]:
    """Las palabras del español de los catálogos del servicio y de la app que no salen en su inglés: con una basta para saber
    que un texto está en español, aunque no lleve tildes ni palabras corrientes."""
    parejas = [(espanol, dichos[0]) for catalogo in (SERVICIO / "frases").glob("*.json")
               for espanol, dichos in json.loads(catalogo.read_text("utf-8")).items()]
    for catalogo in (RAIZ / "App" / "Sources").rglob("*.xcstrings"):
        for entrada in json.loads(catalogo.read_text("utf-8"))["strings"].values():
            dichos = [entrada.get("localizations", {}).get(codigo, {}).get("stringUnit", {}).get("value", "") for codigo in ("es", "en")]
            parejas.append((dichos[0], dichos[1]))
    espanol, ingles = (set(PALABRA.findall(" ".join(textos).lower())) for textos in zip(*parejas, strict=True))
    return frozenset(espanol - ingles - CORRIENTES)


def es_espanol(texto: str) -> bool:
    if CODIGO.search(texto) or sum("_" in palabra for palabra in texto.split()) * 3 > len(texto.split()):
        return False
    limpio = re.sub(r"\{[^{}]*\}", " ", texto).lower()
    palabras = set(re.findall(r"\b[a-záéíóúñü]+\b", limpio))
    return " " in texto.strip() and bool(palabras & vocabulario()) or " " in limpio.strip() and bool(
        re.search(r"[áéíóúñ¿¡«»]|\w{3}(?:ad|id)[oa]s?\b|\w{2}(?:ando|iendo)\b", limpio) or palabras & CORRIENTES)


def formas(nodo: ast.AST) -> list[str]:
    """Los textos que puede dar una expresión, con `{}` donde va un valor; ninguno si no lleva texto escrito."""
    if isinstance(nodo, ast.Constant):
        return [nodo.value] if isinstance(nodo.value, str) else []
    if isinstance(nodo, ast.IfExp):
        return [*formas(nodo.body), *formas(nodo.orelse)]
    if isinstance(nodo, ast.FormattedValue):
        # «archivo{'s' if n != 1 else ''}» son dos frases: cada una tiene la suya en los otros idiomas.
        return formas(nodo.value) if isinstance(nodo.value, ast.IfExp) else []
    if isinstance(nodo, ast.JoinedStr):
        return _unidas(nodo.values)
    if isinstance(nodo, ast.BinOp) and isinstance(nodo.op, ast.Add):
        return _unidas([nodo.left, nodo.right])
    if isinstance(nodo, ast.BinOp) and isinstance(nodo.op, ast.Mod):
        return [re.sub(r"%[\d.]*[sdf]", "{}", base) for base in formas(nodo.left)]
    return []


def _unidas(partes: list[ast.AST]) -> list[str]:
    posibles = [formas(parte) for parte in partes]
    if not any(posibles):
        return []
    textos = [""]
    for opciones in posibles:
        textos = [texto + opcion for texto in textos for opcion in opciones or ["{}"]][:FORMAS_MAXIMAS]
    return textos


def _se_pinta(nodo: ast.AST, padres: dict[ast.AST, ast.AST]) -> bool:
    actual, padre = nodo, padres.get(nodo)
    while padre is not None:
        if isinstance(padre, ast.Dict):
            if actual in padre.keys:
                return False
            clave = padre.keys[padre.values.index(actual)]
            return not (isinstance(clave, ast.Constant) and clave.value in NO_VISIBLES)
        if isinstance(padre, ast.keyword):
            return padre.arg not in NO_VISIBLES
        if isinstance(padre, ast.Compare | ast.Subscript | ast.Assert):
            return False
        if isinstance(padre, ast.Call) and actual is not padre.func:
            nombre = padre.func.attr if isinstance(padre.func, ast.Attribute) else getattr(padre.func, "id", "")
            if nombre not in UNEN:
                return nombre not in NO_PINTAN and not re.search("log|print", nombre)
        elif isinstance(padre, ast.stmt):
            return True
        actual, padre = padre, padres.get(padre)
    return True


def literales_python(fuente: str) -> list[tuple[int, str]]:
    arbol = ast.parse(fuente)
    padres = {hijo: nodo for nodo in ast.walk(arbol) for hijo in ast.iter_child_nodes(nodo)}
    hallados = []
    for nodo in ast.walk(arbol):
        if not isinstance(nodo, ast.Constant | ast.JoinedStr | ast.BinOp):
            continue
        padre = padres.get(nodo)
        if isinstance(padre, ast.Expr) or _es_parte(nodo, padres):   # documentación, o un trozo de otro texto
            continue
        # Lo que se añade a otro texto se busca detrás de un valor: así lo ve el traductor.
        delante = "{}" if isinstance(padre, ast.AugAssign) and isinstance(padre.op, ast.Add) else ""
        textos = [delante + texto for texto in formas(nodo) if es_espanol(texto)]
        if textos and _se_pinta(nodo, padres):
            hallados += [(nodo.lineno, texto) for texto in dict.fromkeys(textos)]
    return hallados


def palabras_python(fuente: str) -> list[tuple[int, str]]:
    """Las palabras sueltas que ve la persona: las que se ponen en un hueco y las de un campo que las admite."""
    campos = set(idioma_frases._campos()["palabras"])
    hallados = []
    for nodo in ast.walk(ast.parse(fuente)):
        if isinstance(nodo, ast.FormattedValue):
            valores = [nodo.value]
        elif isinstance(nodo, ast.Dict):
            valores = [v for k, v in zip(nodo.keys, nodo.values, strict=True)
                       if isinstance(k, ast.Constant) and k.value in campos]
        else:
            valores = [nodo.value] if isinstance(nodo, ast.keyword) and nodo.arg in campos else []
        hallados += [(nodo.lineno, palabra) for valor in valores for palabra in _hojas(valor)
                     if re.fullmatch(r"[A-Za-záéíóúñÁÉÍÓÚÑ]{4,}", palabra)]
    return hallados


def _hojas(nodo: ast.AST) -> list[str]:
    """Los textos entre los que elige una expresión: `a if x else b`, `x or b`, `d.get(k, b)`."""
    if isinstance(nodo, ast.IfExp):
        return [*_hojas(nodo.body), *_hojas(nodo.orelse)]
    if isinstance(nodo, ast.BoolOp):
        return [hoja for valor in nodo.values for hoja in _hojas(valor)]
    if isinstance(nodo, ast.Call) and getattr(nodo.func, "attr", "") == "get" and len(nodo.args) == 2:
        return _hojas(nodo.args[1])
    return [nodo.value] if isinstance(nodo, ast.Constant) and isinstance(nodo.value, str) else []


def _es_parte(nodo: ast.AST, padres: dict[ast.AST, ast.AST]) -> bool:
    """Si el texto va dentro de otro mayor que ya lo cuenta."""
    padre = padres.get(nodo)
    while isinstance(padre, ast.IfExp) and nodo is not padre.test:
        nodo, padre = padre, padres.get(padre)
    if isinstance(padre, ast.FormattedValue):
        return isinstance(nodo, ast.IfExp)
    return isinstance(padre, ast.JoinedStr) or isinstance(padre, ast.BinOp) and bool(formas(padre))


def literales_rust(fuente: str) -> list[tuple[int, str]]:
    if pruebas := re.search(r"#\[cfg\(test\)\]\s*(?:pub )?mod \w+ \{", fuente):
        fuente = fuente[:pruebas.start()]
    hallados = []
    for cadena in RUST_CADENA.finditer(fuente):
        texto = cadena["normal"] if cadena["cruda"] is None else cadena["cruda"]
        if not texto or not es_espanol(texto):
            continue
        if RUST_INTERNO.search(fuente[max(0, cadena.start() - 160):cadena.start()]):
            continue
        if cadena["normal"] is not None:
            texto = re.sub(r"\\\n\s*", "", texto).replace('\\"', '"').replace("\\n", "\n").replace("\\\\", "\\")
        texto = re.sub(r"(?<!\{)\{[^{}]*\}(?!\})", "{}", texto).replace("{{", "{").replace("}}", "}")
        hallados.append((fuente.count("\n", 0, cadena.start()) + 1, texto))
    return hallados


def _dicha(texto: str) -> bool:
    """Si es una frase del catálogo y ningún hueco se queda con un trozo en español."""
    dicho = idioma_frases._frase(texto, "en")
    if dicho is None:
        return False
    dicho = re.sub(r"“[^”]*”|`[^`]*`|<[^>]*>|\{\w+\}", "", dicho)
    return not QUEDA.search(dicho) and vocabulario().isdisjoint(re.findall(r"(?<![\w.|-])[a-záéíóúñü]{3,}(?![\w.|-]*\w)", dicho))


def se_traduce(texto: str) -> bool:
    """El traductor reconoce el texto entero, con un valor cualquiera en cada hueco."""
    entero = texto.replace("{}", HUECO)
    muestra = re.sub(r"^[\s;,.:]+(?=[^\s;,.:])", "", entero).strip()
    # Un texto que empieza por un espacio o una coma va detrás de otro: también vale la frase que lo dice así.
    if _dicha(muestra) or re.match(r"[ ,;.(]", entero) and _dicha(HUECO + entero.rstrip()):
        return True
    piezas = idioma_frases._SEPARADOR.split(muestra)
    desde = 0
    while desde < len(piezas):
        for hasta in range(len(piezas), desde, -2):
            tramo = "".join(piezas[desde:hasta])
            if not es_espanol(tramo + " ") or _dicha(tramo):
                break
        else:
            return False
        desde = hasta + 1
    return True


def _en_tres_idiomas(datos) -> list[dict[str, str]]:
    if isinstance(datos, dict):
        return [datos] if {"es", "en", "zh"} <= datos.keys() else [t for v in datos.values() for t in _en_tres_idiomas(v)]
    return [t for v in datos for t in _en_tres_idiomas(v)] if isinstance(datos, list) else []


def de_idioma() -> str:
    """`frases/idioma.json`: los textos de `idioma.py` y los de `motores.json` que ya traen los tres idiomas, con los huecos
    numerados. Uno que se añade a otro (« y todavía no…») va detrás de un hueco; los que solo unen valores no son frases. Los
    sucesos de Actividad se quedan fuera: nadie los guarda, y «No se pudo {hacer}.» se llevaría por delante cualquier otra."""
    frases = {t["es"]: [t["en"], t["zh"]] for t in _en_tres_idiomas(json.loads((SERVICIO / "motores.json").read_text("utf-8")))}
    for clave in idioma.claves():
        if clave.startswith("suceso_"):
            continue
        nombres: list[str] = []

        def numerado(m: re.Match[str], nombres=nombres) -> str:
            if m[1] is None:   # una llave escrita
                return m[0][0]
            if m[1] not in nombres:
                nombres.append(m[1])
            return "{%d}" % (nombres.index(m[1]) + 1)

        espanol, *dichos = (re.sub(r"\{\{|\}\}|\{(\w+)\}", numerado, idioma.plantilla(clave, codigo))
                            for codigo in ("es", *idioma_frases.CODIGOS))
        if re.match(r"[ ,;]", espanol):
            detras = "{%d}" % (len(nombres) + 1)
            espanol, dichos = detras + espanol, [detras + dicho for dicho in dichos]
        if not clave.endswith("_prompt") and re.search(r"[a-záéíóúñ]{3}", re.sub(r"\{\d+\}", "", espanol)):
            frases[espanol] = dichos
    # «ningún motor de {modalidad}»: el nombre de una modalidad manda sobre otro texto que se escriba igual.
    dichas = [idioma.nombres_modalidad(codigo) for codigo in idioma_frases.CODIGOS]
    frases |= {nombre: [nombres[clave] for nombres in dichas] for clave, nombre in idioma.nombres_modalidad("es").items()}
    return json.dumps(frases, ensure_ascii=False, indent=1) + "\n"


def revisar_catalogo(frases: dict[str, list[str]]) -> list[str]:
    fallos = []
    for espanol, traducciones in frases.items():
        huecos = sorted(re.findall(r"\{\w+\}", espanol))
        for codigo, dicho in zip(idioma_frases.CODIGOS, traducciones, strict=True):
            if not dicho.strip() or sorted(re.findall(r"\{\w+\}", dicho)) != huecos:
                fallos.append(f"{codigo}: «{espanol}» y «{dicho}» no llevan los mismos valores")
            elif re.search(r"[«»¿¡ñ]|[áéíóú]\w* ", dicho):
                fallos.append(f"{codigo}: «{dicho}» conserva español")
            elif "您" in dicho:
                fallos.append(f"{codigo}: «{dicho}» trata de usted; el glosario pide 你")
    return fallos


def revisar_fuente(ruta: str, literales: list[tuple[int, str]], exentos: dict[str, str]) -> list[str]:
    """Una exención vale para lo que empieza por ella o, si acaba en `$`, solo para ese texto entero."""
    return [f"{ruta}:{linea}: sin inglés ni chino: {texto!r}" for linea, texto in literales
            if not any(f"{texto}$".startswith(e) for e in exentos) and not se_traduce(texto)]


def revisar_palabras(ruta: str, palabras: list[tuple[int, str]], exentas: dict[str, str]) -> list[str]:
    return [f"{ruta}:{linea}: palabra sin inglés ni chino: {palabra!r}" for linea, palabra in palabras
            if palabra not in exentas and idioma_frases.traducir.__wrapped__(palabra, "zh-Hans", 0) == palabra]


def textos_de_datos(datos, campos: set[str], campo: str = "") -> list[str]:
    """Los textos en español que un catálogo del servicio lleva en esos campos."""
    if isinstance(datos, dict):
        return [t for clave, valor in datos.items() for t in textos_de_datos(valor, campos, clave)]
    if isinstance(datos, list):
        return [t for valor in datos for t in textos_de_datos(valor, campos, campo)]
    return [datos] if isinstance(datos, str) and campo in campos and es_espanol(datos) else []


def revisar_datos(exentos: dict[str, str]) -> list[str]:
    fallos = []
    for patron, campos in DATOS.items():
        for ruta in sorted(SERVICIO.glob(patron)):
            textos = [(0, texto) for texto in textos_de_datos(json.loads(ruta.read_text("utf-8")), campos)]
            fallos += revisar_fuente(ruta.relative_to(BACKEND).as_posix(), textos, exentos)
    return fallos


def revisar() -> list[str]:
    exentos = json.loads(EXENTOS.read_text(encoding="utf-8"))
    fallos = []
    if DE_IDIOMA.read_text("utf-8") != de_idioma():
        fallos.append("frases/idioma.json no sigue a idioma.py: ejecuta scripts/guarda-frases.py --regenera")
    vistas: dict[str, tuple[str, list[str]]] = {}
    en_rust = (RUST / "brida-nucleo" / "src" / "frases.rs").read_text("utf-8")
    for catalogo in sorted((SERVICIO / "frases").glob("*.json")):
        frases = json.loads(catalogo.read_text("utf-8"))
        fallos += [f"{catalogo.name}: {fallo}" for fallo in revisar_catalogo(frases)]
        fallos += [f"{catalogo.name}: «{espanol}» ya está en {vistas[espanol][0]} con otra traducción"
                   for espanol, dichos in frases.items() if espanol in vistas and vistas[espanol][1] != dichos]
        vistas |= {espanol: (catalogo.name, dichos) for espanol, dichos in frases.items()}
        if f"/frases/{catalogo.name}" not in en_rust:
            fallos.append(f"{catalogo.name}: brida-nucleo/src/frases.rs no lo lee")
    fuentes = [*sorted(SERVICIO.rglob("*.py")), *(BACKEND / "bin" / orden for orden in ORDENES)]
    fuentes += [r for zona in ("brida-nucleo", "brida-ordenes") for r in sorted((RUST / zona / "src").rglob("*.rs"))
                if "prueba" not in r.stem]
    for fuente in fuentes:
        ruta = fuente.relative_to(BACKEND).as_posix()
        if any(re.fullmatch(patron, ruta) for patron in exentos["archivos"]):
            continue
        texto = fuente.read_text("utf-8")
        if fuente.suffix == ".rs":
            fallos += revisar_fuente(ruta, literales_rust(texto), exentos["textos"])
        else:
            fallos += revisar_fuente(ruta, literales_python(texto), exentos["textos"])
            fallos += revisar_palabras(ruta, palabras_python(texto), exentos["palabras"])
    return fallos + revisar_datos(exentos["textos"])


MUTACIONES = (
    ("un motivo nuevo en Python", literales_python, 'r = {"motivo": "la luna no tiene queso para el modelo"}'),
    ("un mensaje con valores", literales_python, 'raise Fallo("red", f"la luna {x} no tiene queso de {y}")'),
    ("un mensaje partido", literales_python, 'r = error("la luna no tiene " + "queso para el modelo")'),
    ("una de las dos formas de un mensaje", literales_python, 'm = f"no cabe con {x} GiB{\' en la luna de queso\' if y else \'\'}"'),
    ("lo que se añade a un motivo", literales_python, 'm += " (sin queso en la luna)"'),
    ("una frase sin tildes ni palabras corrientes", literales_python, 'motivo = f"quedan {n} ventanas rojas abiertas"'),
    ("un valor y una palabra", literales_python, 'detalle = f"{n} ventanas"'),
    ("una palabra en español detrás de una frase conocida", literales_python, 'paso = "leyendo ventanas"'),
    ("lo que la orden dice en texto", literales_python, '_di("la luna no tiene queso para el modelo")'),
    ("un trozo en español dentro de una frase conocida", literales_python, 'm = f"falta {x}, que es la luna"'),
    ("un motivo nuevo en Rust", literales_rust, 'let m = format!("la luna {x} no tiene queso para el modelo");'),
)
VALIDAS = (
    ("la documentación", literales_python, '"""La luna no tiene queso para el modelo."""'),
    ("el registro interno", literales_python, 'log("la luna no tiene queso para el modelo")'),
    ("una comparación", literales_python, 'x = "la luna no tiene queso" in texto'),
    ("una frase del catálogo", literales_python, 'r = {"motivo": f"no cabe con {x} GiB ({y} GiB)"}'),
    ("el motivo de un permiso de clippy", literales_rust, '#[expect(clippy::x, reason = "la luna no tiene queso")]'),
)


def autoprueba() -> list[str]:
    palabra = palabras_python('m = f"queda {x or \'boquiabierto\'}"')
    fallos = [f"no detecta {que}" for que, leer, fuente in MUTACIONES if not revisar_fuente("x", leer(fuente), {})]
    fallos += [f"rechaza {que}" for que, leer, fuente in VALIDAS if revisar_fuente("x", leer(fuente), {})]
    if not revisar_palabras("x", palabra, {}):
        fallos.append("no detecta una palabra en español en un hueco")
    if textos_de_datos({"a": [{"motivo": "la luna no tiene queso"}]}, {"motivo"}) != ["la luna no tiene queso"]:
        fallos.append("no lee los textos de un catálogo del servicio")
    if not revisar_catalogo({"faltan {1} GiB": ["GiB are missing", "缺少 {1} GiB"]}):
        fallos.append("no detecta un hueco perdido en una traducción")
    if not revisar_catalogo({"no cabe": ["no cabe «así»", "放不下"]}):
        fallos.append("no detecta una traducción que sigue en español")
    return fallos


def main() -> int:
    if "--regenera" in sys.argv:
        DE_IDIOMA.write_text(de_idioma(), encoding="utf-8")
        return 0
    fallos = revisar() + (autoprueba() if "--autoprueba" in sys.argv else [])
    if fallos:
        print("\n".join(fallos))
        print(f"idiomas del servicio: {len(fallos)} fallos")
        return 1
    print("idiomas del servicio: OK")
    return 0


if __name__ == "__main__":
    sys.exit(main())
