"""El guion con el que un modelo construye un objeto por piezas: leerlo, corregir lo que los modelos escriben por
costumbre y cambiar solo unas piezas.

Un guion es una lista de sentencias `nombre = expresión`. Cada pieza lleva su nombre, así que un cambio son las
sentencias que cambian: el resto del objeto no se vuelve a escribir ni se puede estropear.
"""
from __future__ import annotations

import ast
import math
import re
import unicodedata

_TEXTO = re.compile(r'"[^"\n]*"')
_IDENT = re.compile(r"(?<![\w.])[A-Za-z_]\w*")
_FORMAS = ("box cyl cylinder prism cone frustum sphere icosphere torus pipe hollow_cyl revolve extrude2d loft sheet gear bevel_gear "
           "worm arc_tube tube thread helix text3d text sweep heightfield facets").split()
_FORMA = re.compile(rf"\b(?:{'|'.join(_FORMAS)})\s*\(")
_DEFINE = re.compile(r"\s*(?:def\s+)?([A-Za-z_]\w*)\s*(?:\([^()]*\)\s*)?=(?!=)\s*")   # los parámetros pueden traer su valor: `def f(a, b=2) =`
_SIN_NOMBRE = re.compile(r"\s*(?:units|assert|del|pivot)\b")
_AGRUPA = re.compile(r'\s*\|\s*group\(\s*"[^"\n]*"\s*\)')
_BLOQUE = re.compile(r"```[^\n`]*\n(.*?)(?:```|\Z)", re.S)
_SIGUE = re.compile(r"[=+*/,|-]\s*\Z")          # una línea que acaba así continúa en la siguiente
_VISTA = re.compile(r"\A(?:F|R|T|ISO)(?:(?:\s*[,/&、和]\s*|\s+(?:y|and)\s+|\s+)(?:F|R|T|ISO)){0,3}\s*[:：]\s*")   # «F y R: …»: así se le nombran las vistas al modelo
_ARISTAS = re.compile(r"\|\s*(bevel|extrude|inset)\(\s*\[([\w\s,\"]+)\]\s*(,[^()]*)?\)")


def _sin_comentario(linea: str) -> str:
    """Sin el `# …` o el `// …` del final. `i // 2`, con un solo espacio y sin una frase detrás, es una división."""
    tapada = _TEXTO.sub(lambda m: '"' + "x" * (len(m[0]) - 2) + '"', linea)
    m = re.search(r"#|^\s*//|(?:\s{2}|[,(\[]\s*)//|//(?=\s*[^\W\d]\w*\s+[^\W\d])", tapada)
    return linea if m is None else linea[:m.start()].rstrip() + ("," if m[0].startswith(",") else m[0][0] if m[0][0] in "([" else "")


def _pelada(linea: str) -> str:
    return _TEXTO.sub('""', linea).split("#")[0]


def sentencias(guion: str) -> list[str]:
    """Las sentencias del guion, cada una con todas sus líneas y sin comentarios ni líneas vacías."""
    res: list[str] = []
    abiertos = 0
    for linea in guion.splitlines():
        linea = _sin_comentario(linea)
        pelada = _pelada(linea)
        if not pelada.strip():
            continue
        if res and (abiertos > 0 or pelada.lstrip().startswith("|") or _SIGUE.search(_pelada(res[-1]))):
            res[-1] += f" {linea.strip()}" if _pelada(res[-1]).rstrip().endswith("=") else "\n" + linea.rstrip()   # tras «=» no vale saltar
        else:
            res.append(linea.strip())
            abiertos = 0
        abiertos += sum(map(pelada.count, "([{")) - sum(map(pelada.count, ")]}"))
    return res


def nombre(sentencia: str) -> str | None:
    """Lo que define: una pieza, una medida o una función; `None` si no define nada."""
    m = _DEFINE.match(sentencia)
    return m[1] if m else None


def _usa(sentencia: str) -> set[str]:
    return set(_IDENT.findall(_TEXTO.sub('""', sentencia)))


def _expresion(sentencia: str) -> str:
    m = _DEFINE.match(sentencia)
    return (sentencia[m.end():] if m else sentencia).strip()


def de_respuesta(texto: str, *, a_medias: bool = False) -> str:
    """El guion que hay en la respuesta de un modelo: su bloque de código más largo o, si no usó ninguno, las líneas que
    son sentencias. `a_medias`: la respuesta aún se está escribiendo y la última sentencia puede estar sin acabar."""
    texto = re.sub(r"(?s)\A.*</think>", "", texto)
    bloques = _BLOQUE.findall(texto)
    if bloques:
        guion = max(bloques, key=len)
    elif a_medias:
        return ""
    else:
        guion = "\n".join(s for s in sentencias(texto) if nombre(s) and _parejo(s) and " " not in s.split("=")[0].strip().removeprefix("def ")
                          or re.match(r'\s*del\("\w+"\)\s*\Z', s))
    if a_medias and guion:
        return "\n".join(sentencias(guion)[:-1])
    return guion.strip()


def _parejo(s: str) -> bool:
    pelada = _pelada(s)
    return all(pelada.count(a) == pelada.count(c) for a, c in ("()", "[]"))


def explicacion(texto: str) -> list[str]:
    """Lo que el modelo dice que va a arreglar, línea a línea y sin su numeración."""
    fuera = _BLOQUE.sub("", re.sub(r"(?s)\A.*</think>", "", texto))
    lineas = [_VISTA.sub("", re.sub(r"^\s*(?:[-*•]|\d+[.)])\s*|\*\*|`", "", li).strip()) for li in fuera.splitlines()]
    return [li[:300] for li in lineas if len(li) > 12 and not li.endswith(":") and not nombre(li) and not li.startswith("del(")][:5]


# ── Costumbres de los modelos ────────────────────────────────────────────────────────────────────────────────────
def _partes(lista: str) -> list[str]:
    """Los elementos de una lista de argumentos, sin partir los que llevan comas dentro."""
    res, dentro, comillas = [""], 0, False
    for c in lista:
        comillas ^= c == '"'
        dentro += 0 if comillas else (c in "([{") - (c in ")]}")
        if c == "," and not dentro and not comillas:
            res.append("")
        else:
            res[-1] += c
    return [p.strip() for p in res if p.strip()]


def _cierre(s: str, abre: int) -> int:
    """Dónde se cierra el paréntesis que se abre en `abre`; -1 si no se cierra."""
    dentro, comillas = 0, False
    for i in range(abre, len(s)):
        comillas ^= s[i] == '"'
        dentro += 0 if comillas else (s[i] in "([{") - (s[i] in ")]}")
        if not dentro:
            return i
    return -1


def _terna(valor: str) -> str | None:
    """`(x, y, z)` o `[x, y, z]` como `x, y, z`; `None` si es otra cosa."""
    partes = _partes(valor[1:-1]) if valor[:1] in ("(", "[") and _cierre(valor, 0) == len(valor) - 1 else []
    return ", ".join(partes) if len(partes) == 3 and not any(p[0] in "([" and _cierre(p, 0) == len(p) - 1 and len(_partes(p[1:-1])) > 1
                                                             or re.search(r"\bfor\b", p) for p in partes) else None


def _copia(argumentos: str) -> str | None:
    """`inst(pieza, at=…, rot=…)` escrito como geometría."""
    partes = _partes(argumentos)
    opciones = dict((m[1], m[2]) for p in partes[1:] if (m := re.match(r"(?s)(\w+)\s*=\s*(.+)", p)))
    if not partes or len(opciones) != len(partes) - 1 or set(opciones) - {"at", "rot", "group", "name"}:
        return None
    giro = _terna(opciones["rot"]) if "rot" in opciones else ""
    if giro is None:
        return None
    pieza = (f"({partes[0]})" if "|" in partes[0] else partes[0]) + (f" | rot({giro})" if giro else "")
    if "at" not in opciones:
        return f"({pieza})"
    sitio = _terna(opciones["at"])
    return f"({pieza} | move({sitio}))" if sitio else f"union([{pieza} | move(sitio) for sitio in {opciones['at']}])"


def _sin_copias(s: str) -> str:
    """Las copias con `inst` no cuentan como piezas: ni se comprueba si están cerradas o flotan, y de una lista solo sale una."""
    desde = 0
    while m := re.compile(r"(?<![\w.|])inst\(").search(s, desde):
        fin = _cierre(s, m.end() - 1)
        nueva = _copia(s[m.end():fin]) if fin > 0 else None
        if nueva is None:
            desde = m.end()
        else:
            s = s[:m.start()] + nueva + s[fin + 1:]
            desde = m.start()
    return s


def _sin_tildes(s: str) -> str:
    """Los nombres solo admiten letras sin tilde; los textos entre comillas se quedan como están."""
    trozos = re.split(r'("[^"\n]*")', s)
    return "".join(t if t.startswith('"') else unicodedata.normalize("NFD", t).encode("ascii", "ignore").decode() for t in trozos)


def _varias(m: re.Match) -> str:
    """`| add(a, b)` se escribe con una orden por pieza."""
    partes = _partes(m[2])
    return m[0] if len(partes) < 2 or any(re.match(r"\w+\s*=", p) for p in partes) else " ".join(f"| {m[1]}({p})" for p in partes)


def _como_python(ss: list[str]) -> list[str]:
    """Lo que los modelos escriben de memoria: `pieza cut(otra)` sin su barra, `rot=45`, que aquí son tres giros, `| at=(…)` o
    `move(z=1)` para mover y nombres con tilde."""
    ss = [_sin_tildes(s) for s in ss if nombre(s) != "pi"]
    ss = [re.sub(r"\|\s*(add|union|cut)\(((?:[^()]|\([^()]*\))*)\)", _varias, s) for s in ss]
    ss = [re.sub(r"\|\s*at\s*=\s*[(\[]((?:[^()\[\]]|\([^()]*\))*)[)\]]", r"| move(\1)", s) for s in ss]
    ss = [re.sub(r"\bmove\(\s*([xyz])\s*=\s*((?:[^(),=]|\([^()]*\))+)\)",
                 lambda m: "move(" + ", ".join(m[2] if e == m[1] else "0" for e in "xyz") + ")", s) for s in ss]
    numeros = {nombre(s) for s in ss if re.fullmatch(r"-?[\d.]+", _expresion(s))}

    def giro(m: re.Match) -> str:
        return f"rot=(0, 0, {m[1]})" if m[1] in numeros or re.fullmatch(r"-?[\d.]+", m[1]) else m[0]
    return [re.sub(r"\brot\s*=\s*(-?[\w.]+)(?=\s*[,)])", giro,
                   re.sub(r"(?<=[\w)\]])(?<!\bin)(?<!\bif)(?<!\belse)[ \t]+(cut|add|intersect)\(", r" | \1(", s)) for s in ss]


# ── Grados y radianes ────────────────────────────────────────────────────────────────────────────────────────────
_TRIGONOMETRIA = ("sin", "cos", "tan")
_YA_EN_RADIANES = {"pi", "tau", "radians", "atan", "atan2", "asin", "acos"}


def _arbol(sentencia: str) -> tuple[ast.expr | None, dict[str, int]]:
    """Lo que hay tras el «=», leído como una expresión de Python, que es a lo que se parece; y los parámetros, si es una función."""
    m = re.match(r"\s*def\s+\w+\s*\(([^)]*)\)", sentencia)
    try:
        return ast.parse(f"({_expresion(sentencia)}\n)", mode="eval").body, \
            {p.split("=")[0].strip(): i for i, p in enumerate(_partes(m[1]))} if m else {}
    except (SyntaxError, ValueError, RecursionError):
        return None, {}


def _hasta(e: ast.AST, nombres: dict[str, float]) -> float | None:
    """Lo más grande, sin signo, que puede valer una cuenta; `None` si no se sabe."""
    if isinstance(e, ast.Constant):
        return abs(float(e.value)) if type(e.value) in (int, float) else None
    if isinstance(e, ast.Name):
        return nombres.get(e.id)
    if isinstance(e, ast.UnaryOp):
        return _hasta(e.operand, nombres)
    if isinstance(e, ast.BinOp):
        a, b = _hasta(e.left, nombres), _hasta(e.right, nombres)
        if a is None or b is None:
            return None
        return a * b if isinstance(e.op, ast.Mult) else a + b if isinstance(e.op, (ast.Add, ast.Sub)) \
            else a / b if isinstance(e.op, ast.Div) and b else None
    if isinstance(e, ast.Call) and isinstance(e.func, ast.Name) and e.func.id == "range" and e.args:
        topes = [_hasta(a, nombres) for a in e.args[:2]]
        return None if None in topes else max(topes[-1] - 1, topes[0] if len(topes) > 1 else 0)
    if isinstance(e, (ast.List, ast.Tuple)):
        topes = [_hasta(x, nombres) for x in e.elts]
        return None if None in topes else max(topes, default=None)
    return None


def _en_radianes(ss: list[str]) -> list[str]:
    """`rot` gira en grados, pero `sin`, `cos` y `tan` van en radianes, y los modelos usan el mismo ángulo en los dos sitios: una
    pieza inclinada acababa lejos de las que la sujetan. Se pasa a radianes lo que se usa tal cual para girar y lo que da más de
    una vuelta."""
    arboles = [_arbol(s) for s in ss]
    if not any(isinstance(n, ast.Name) and n.id in _TRIGONOMETRIA for a, _ in arboles if a for n in ast.walk(a)):
        return ss
    fijos = {nombre(s): v for s, (a, ps) in zip(ss, arboles) if a and not ps and (v := _hasta(a, {})) is not None}
    llamadas: dict[str, list[ast.Call]] = {}
    for a, _ in arboles:
        for n in ast.walk(a) if a else ():
            if isinstance(n, ast.Call) and isinstance(n.func, ast.Name):
                llamadas.setdefault(n.func.id, []).append(n)
    radianes = set(_YA_EN_RADIANES)
    while nuevos := {nombre(s) for s in ss if not s.lstrip().startswith("def ") and _usa(_expresion(s)) & radianes} - radianes:
        radianes |= nuevos

    def giros(a: ast.AST) -> set[str]:
        """Los nombres que se dan tal cual a `rot`: están en grados."""
        ternas = [n.args for n in ast.walk(a) if isinstance(n, ast.Call) and isinstance(n.func, ast.Name) and n.func.id == "rot"]
        ternas += [n.value.elts for n in ast.walk(a) if isinstance(n, ast.keyword) and n.arg == "rot" and isinstance(n.value, (ast.Tuple, ast.List))]
        return {x.id for t in ternas for e in t if not _nombres(e) & radianes for x in ast.walk(e) if isinstance(x, ast.Name)}
    de_giro = {n for a, _ in arboles if a for n in giros(a)} & set(fijos)
    return [_con_trigonometria(s, a, {**fijos, **_de_llamadas(ps, llamadas.get(nombre(s) or "", []), fijos)}, radianes, de_giro | giros(a))
            if a else s for s, (a, ps) in zip(ss, arboles)]


def _nombres(e: ast.AST) -> set[str]:
    return {n.id for n in ast.walk(e) if isinstance(n, ast.Name)}


def _de_llamadas(parametros: dict[str, int], llamadas: list[ast.Call], fijos: dict[str, float]) -> dict[str, float]:
    """Hasta dónde llega cada parámetro de una función en las veces que se la llama."""
    res = {}
    for p, i in parametros.items():
        topes = [_hasta(c.args[i], fijos) if i < len(c.args) else next((_hasta(k.value, fijos) for k in c.keywords if k.arg == p), None)
                 for c in llamadas]
        if sabidos := [t for t in topes if t is not None]:
            res[p] = max(sabidos)
    return res


def _con_trigonometria(s: str, a: ast.expr, topes: dict[str, float], radianes: set[str], grados: set[str]) -> str:
    propios = set(radianes)
    for n in ast.walk(a):
        for g in getattr(n, "generators", ()):
            if isinstance(g.target, ast.Name):
                topes = {k: v for k, v in topes.items() if k != g.target.id}
                if (tope := _hasta(g.iter, topes)) is not None:
                    topes[g.target.id] = tope
                if _nombres(g.iter) & propios:
                    propios.add(g.target.id)
    # `ast` cuenta en bytes y desde el paréntesis añadido.
    lineas = f"({_expresion(s)}".encode().split(b"\n")
    inicio = [sum(len(li) + 1 for li in lineas[:i]) for i in range(len(lineas))]
    texto = b"\n".join(lineas)
    cambios = []
    for n in ast.walk(a):
        if isinstance(n, ast.Call) and isinstance(n.func, ast.Name) and n.func.id in _TRIGONOMETRIA and len(n.args) == 1:
            angulo, usados = n.args[0], _nombres(n.args[0])
            if not usados & propios and (usados & grados or (_hasta(angulo, topes) or 0) > 2 * math.pi):
                cambios.append((inicio[angulo.lineno - 1] + angulo.col_offset, inicio[angulo.end_lineno - 1] + angulo.end_col_offset))
    if not cambios:
        return s
    for desde, hasta in sorted(cambios, reverse=True):
        texto = texto[:desde] + b"(" + texto[desde:hasta] + b") * pi / 180" + texto[hasta:]
    cabeza = _DEFINE.match(s)
    return (cabeza[0] if cabeza else "") + texto[1:].decode()


def _con_materiales(ss: list[str]) -> list[str]:
    """`rojo = mat(…)` no existe en el lenguaje: el material se escribe en cada pieza que lo usa."""
    mats = {nombre(s): _expresion(s) for s in ss if nombre(s) and re.match(r"mat\(", _expresion(s)) and "|" not in _pelada(_expresion(s))}
    res = []
    for s in ss:
        if nombre(s) in mats:
            continue
        for n, valor in mats.items():
            s = re.sub(rf"\bmat\(\s*{n}\s*\)", lambda _, v=valor: v, s)
            s = re.sub(rf"\|\s*{n}\b(?:\s*\(\s*\))?(?!\s*\()", lambda _, v=valor: f"| {v}", s)
        res.append(s)
    return res


def _con_llamadas(ss: list[str]) -> list[str]:
    """`pieza | barro`, con `barro` una función del guion, se escribe `pieza | barro()`."""
    funciones = {nombre(s) for s in ss if s.lstrip().startswith("def ")}
    return [re.sub(r"\|\s*(\w+)\b(?!\s*\()", lambda m: f"| {m[1]}()" if m[1] in funciones else m[0], s) for s in ss]


def _con_nombre(ss: list[str]) -> list[str]:
    usados = {nombre(s) for s in ss}
    res, k = [], 0
    for s in ss:
        if nombre(s) is None and not _SIN_NOMBRE.match(s):
            k += 1
            while f"pieza_{k}" in usados:
                k += 1
            s = f"pieza_{k} = {s.strip()}"
        res.append(s)
    return res


def _es_pieza(s: str) -> bool:
    return bool(nombre(s)) and not s.lstrip().startswith("def ") and _FORMA.search(_pelada(s)) is not None


def _con_forma(ss: list[str]) -> set[str]:
    """Lo que se ve si se deja a la vista: lo que hace una forma, usa otra que la tiene o llama a una función que la hace."""
    funciones = {nombre(s) for s in ss if s.lstrip().startswith("def ") and _FORMA.search(_pelada(s))}
    res: set[str] = set()
    while nuevas := {n for s in ss if (n := nombre(s)) and n not in res and not s.lstrip().startswith("def ")
                     and (_es_pieza(s) or _usa(_expresion(s)) & (res | funciones))}:
        res |= nuevas
    return res


def _con_material(ss: list[str]) -> set[str]:
    """Las piezas y funciones que llevan material, suyo o de lo que usan."""
    res = {n for s in ss if (n := nombre(s)) and re.search(r"\bmat\s*\(", _pelada(s))}
    while nuevas := {n for s in ss if (n := nombre(s)) and n not in res and _usa(_expresion(s)) & res}:
        res |= nuevas
    return res


def _a_la_vista(ss: list[str]) -> list[str]:
    """Una pieza auxiliar (`_casa`) que nadie usa es una pieza mal nombrada: sin el guion bajo sale en el resultado. Y al revés: la
    que sirve para hacer otra y no lleva material, cuando las demás sí, es un molde o un corte que no se tiene que ver."""
    vestidas = _con_material(ss)
    if vestidas:
        moldes = {n for s in ss if (n := nombre(s)) and n not in vestidas and not n.startswith("_") and _es_pieza(s)
                  and any(n in _usa(_expresion(o)) for o in ss if nombre(o) in vestidas)}
        ss = ocultar(ss, moldes)
    nombres, con_forma = {nombre(s) for s in ss}, _con_forma(ss)
    if vestidas:
        con_forma &= vestidas
    for s in list(ss):
        n = nombre(s) or ""
        limpio = n.lstrip("_")
        if n.startswith("_") and limpio and n in con_forma and limpio not in nombres \
                and not any(n in _usa(o) for o in ss if nombre(o) != n):
            ss = [re.sub(rf"(?<![\w.]){n}\b", limpio, o) if nombre(o) == n else o for o in ss]
            nombres.add(limpio)
    return ss


def _sin_repetir(ss: list[str]) -> list[str]:
    """Fuera las sentencias que solo juntan piezas que ya salen (`escena = union([torre, casa])`), que las repetirían, y las que
    juntan casi todo el objeto, que lo dejarían en una sola pieza: sin partes que comprobar ni que cambiar."""
    definidos, con_forma = {nombre(s) for s in ss}, _con_forma(ss)
    visibles = {n for n in con_forma if not n.startswith("_")}

    def junta(s: str) -> bool:
        n, e = nombre(s), _pelada(_expresion(s))
        ordenes = set(re.findall(r"\b(\w+)\s*\(", e))
        usa = (_usa(e) - ordenes) & definidos
        return n in visibles and not _es_pieza(s) and bool(usa) and n not in usa and ordenes <= {"union", "add", "smooth"} \
            and (usa <= visibles or usa <= con_forma and len(usa) >= max(4, len(con_forma) / 2))
    juntas = {nombre(s) for s in ss if junta(s)}
    while en_uso := {n for n in juntas if any(n in _usa(s) for s in ss if nombre(s) != n and nombre(s) not in juntas)}:
        juntas -= en_uso   # la usa otra pieza: no sobra
    return [s for s in ss if nombre(s) not in juntas]


def ocultar(ss: list[str], piezas: set[str]) -> list[str]:
    """Esas piezas pasan a ser auxiliares: ya forman parte de otra, y saldrían dos veces."""
    nombres = {nombre(s) for s in ss}
    for n in piezas:
        if n in nombres and f"_{n}" not in nombres:
            ss = [re.sub(rf"\A{n}\b", f"_{n}", re.sub(rf'(?<![\w."]){n}\b(?!\s*=(?!=))', f"_{n}", s)) for s in ss]
    return ss


def ordenar(ss: list[str]) -> list[str]:
    """Cada sentencia detrás de las que usa; por lo demás, en su orden."""
    quedan, res = list(ss), []
    while quedan:
        definen = [nombre(s) for s in quedan]
        elegida = next((i for i, s in enumerate(quedan)
                        if definen[i] not in definen[:i] and not (_usa(s) - {definen[i]}) & set(definen) - {None}), None)
        if elegida is None:   # se usan entre sí, o se redefine lo que otra usa: vale el orden en que se escribieron
            elegida = 0
        res.append(quedan.pop(elegida))
    return res


def _aristas(m: re.Match) -> str:
    """`bevel([top_rim, bottom_rim], 0.1)` se escribe con una orden por arista."""
    return " ".join(f"| {m[1]}({a.strip().strip(chr(34))}{m[3] or ''})" for a in m[2].split(",") if a.strip())


def normalizar(guion: str) -> list[str]:
    """Las sentencias listas para compilar, con las costumbres de los modelos puestas como las admite el lenguaje."""
    ss = [_sin_copias(_ARISTAS.sub(_aristas, _AGRUPA.sub("", re.sub(r"\bmath\.", "", s)))) for s in sentencias(guion)
          if not re.match(r"\s*group\s*\(", s)]   # los grupos solo ordenan el archivo, y casi siempre los escriben mal
    if any("radians(" in s for s in ss) and "radians" not in {nombre(s) for s in ss}:
        ss.insert(0, "def radians(g) = g * pi / 180")
    ss = _en_radianes(_con_nombre(_con_llamadas(_con_materiales(_como_python(ss)))))
    return ordenar(_a_la_vista(_sin_repetir(ss)))


def unir(actual: str, cambios: str) -> str:
    """El guion con esos cambios: lo que traen con un nombre que ya existe lo sustituye, lo demás se añade y
    `del("pieza")` la quita."""
    nuevas = sentencias(cambios)
    fuera = {m for s in nuevas for m in re.findall(r'^\s*del\(\s*"(\w+)"\s*\)', s)}
    nuevas = [s for s in nuevas if not re.match(r"\s*del\(", s)]
    cambian = {n for s in nuevas if (n := nombre(s))}
    res: list[str] = []
    puestas: set[str] = set()
    for s in sentencias(actual):
        n = nombre(s)
        if n in cambian:
            if n not in puestas:
                puestas.add(n)
                res.extend(x for x in nuevas if nombre(x) == n)
        elif n not in fuera:
            res.append(s)
    vistas = set(res)
    res.extend(s for s in nuevas if nombre(s) not in puestas and s not in vistas)
    antes = {n: _usada(n, sentencias(actual)) for s in res if (n := nombre(s)) and n.startswith("_") and n not in cambian}
    while sobran := {n for n, usada in antes.items() if usada and not _usada(n, res)}:   # solo servían para lo que ha cambiado
        res = [s for s in res if nombre(s) not in sobran]
        antes = {n: u for n, u in antes.items() if n not in sobran}
    return "\n".join(ordenar(res))


def _usada(n: str, ss: list[str]) -> bool:
    return any(n in _usa(_expresion(s)) for s in ss if nombre(s) != n)
