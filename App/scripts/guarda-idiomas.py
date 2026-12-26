#!/usr/bin/env python3
"""Falla si la app tiene un texto en español fuera de los catálogos de idiomas.

Lee cada literal de Swift, con sus interpolaciones y las cadenas unidas con «+», y lo da por español si lleva
tildes o alguna palabra que solo aparece en la columna española de los catálogos. Lo que no se pinta (registros,
argumentos de órdenes, identificadores) se reconoce por dónde está escrito; el resto de excepciones, con su
motivo, está en `guarda-idiomas-exentos.json`. También comprueba que cada clave tenga los tres idiomas con los
mismos huecos.
"""

from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path

RAICES = ("Sources", "BarraBrida/Sources")
IDIOMAS = ("es", "en", "zh-Hans")
EXENTOS = Path(__file__).with_name("guarda-idiomas-exentos.json")
PALABRA = re.compile(r"[a-záéíóúñü]+")
TILDES = re.compile(r"[áéíóúñ¿¡«»]", re.IGNORECASE)
HUECO = re.compile(r"%(?:(\d)\$)?(@|lld|ld|d)")

# Lo que va delante de un literal que no se pinta: registros, comparaciones, claves y nombres de recursos.
NO_VISIBLE = re.compile(
    r"(?:debugDescription:|assertionFailure\(|fatalError\(|precondition(?:Failure)?\(|assert\(|print\("
    r"|(?:NSLog|os_log)\(|(?:registro|log|logger|bitacora|diario|Logger\([^()]*\))\w*\s*\.\w+\("
    r"|RegistroHarnesses\.\w+\(|standardError\.write\(\(?(?:Data\()?|==|!=|~="
    r"|(?:hasPrefix|hasSuffix|contains|localizedCaseInsensitiveContains|localizedCaseInsensitiveCompare|range\(of"
    r"|components\(separatedBy|joined\(separator|trimmingPrefix|appendingPathComponent|Logger|ArgumentosCaptura\.valor)\(?:?\s*"
    r"|separatedBy:|(?:named|forKey|forResource|withName|identifier|systemName|systemImage|category|reason"
    r"|subsystem|name|aliasAnterior|textoCrudo|grupo):"
    # El motivo de un cambio de permisos va al registro.
    r"|\ba: [\w.]+, motivo:"
    # Una frase del servicio que se reconoce, no que se pinta.
    r"|valores\(\s*de:|empieza\(\w+, por:"
    r"|\bcase(?: \w+ =)?|environment\[)\s*$")
# Un respaldo repite en el código el texto de una clave que sí está en el catálogo.
RESPALDO = re.compile(r'"([\w.\-]+)",\s*(?:respaldo:\s*(?:"(?:[^"\\]|\\.)*",\s*generico:\s*)?)$')
EN_LISTA_DE_TERMINOS = re.compile(r"(?:terminos|keywords|marcasTecnicas)[^\[\n]*\[[^\]]*$")
EXPRESION_REGULAR = re.compile(r"/(?![\s/*])(?:[^/\\\n]|\\.)+/")
CLAVE_O_RUTA = re.compile(r"[\w./:@%#~+*=<>|,;?&␣\-]*[./:_\-@=][\w./:@%#~+*=<>|,;?&␣\-]*")
PINTADA = re.compile(
    r"\b(?:Text|Label|Button|Toggle)\($|\bplural\([^()\n]*(?:\([^()\n]*\)[^()\n]*)*$"
    r"|\.accessibility(?:Value|Label|Hint)\([^()\n]*$"
    r"|\b(?:singular|plural|titulo|etiqueta|detalle|ayuda|recuento|cuantizacion): $"
    r"|\b(?:partes|elementos|detalles|faltan|lineas)\.append\($"
    r"|\b(?:unidad|titulo|etiqueta|detalle|resumen|mensaje|aviso) = [^\"\n]*\?\? $")
MANUALES = {"es": "docs/MANUAL.es.md", "en": "docs/MANUAL.md", "zh-Hans": "docs/MANUAL.zh-Hans.md"}
NUMERADA = tuple(f"{numero}." for numero in range(1, 10))
CAPITULO = re.compile(r"\d+[. ]")
# Marcas, una receta y las palabras que el manual define: no son botones.
PROPIOS_DEL_MANUAL = frozenset(("bridabarra", "krea 2 raw · lora q8", "lm studio", "ollama", "⌘v"))
CLAVE_PEDIDA = re.compile(r'\bTextos\w*\.(?:t|texto|recurso|cantidad)\(\s*"([\w.\-]+)"')
# Una decisión que mira un texto traducido solo acierta en un idioma.
_TEXTO = r"Textos\w*\.\w+\((?:[^()]|\((?:[^()]|\([^()]*\))*\))*\)"
_COMPARA = r"(?:==|!=|~=|\b(?:contains|hasPrefix|hasSuffix|caseInsensitiveCompare|localized\w+)\(|\bof: )\s*"
DECIDE_CON_TEXTO = re.compile(
    rf"{_COMPARA}{_TEXTO}|{_TEXTO}\s*(?:==|!=)|\bcase [^:={{\n]*{_TEXTO}|\[[^\[\]]*{_TEXTO}[^\[\]]*\]\.(?:contains|firstIndex)"
    rf"|\b(?P<lista>\w+) = \[[^\[\]]*{_TEXTO}[^\[\]]*\](?=[\s\S]{{0,200}}\b(?P=lista)\.contains)")
CLAVE_COMPUESTA = re.compile(r'\bTextos\w*\.(?:t|texto|recurso)\(\s*"([\w\-]+\.[\w.\-]*)\\\(')
CLAVE_TRADUCIDA = re.compile(r"[\w)\]]\??\[Textos\w*\.\w+\(")
# Una cifra visible lleva los separadores del idioma de la app, no los del Mac ni los de un idioma fijo.
CIFRA_SIN_IDIOMA = re.compile(
    r"\.formatted\((?!estilo\)|\.iso8601\))(?:[^()]|\((?:[^()]|\([^()]*\))*\))*\)|String\(format: \"[^\"\n]*%\.[1-9]f[^\"\n]*\",(?! locale:)"
    r"|\.locale\(Locale\(identifier: \"[^\"]*\"\)\)|\bByteCountFormatter\(\)|of: \"\.\", with: \",\"|\\\([^\"\n]*\) %\"")
IDENTIFICADOR = re.compile(r"[a-záéíóúñü]+")


class Literal:
    __slots__ = ("inicio", "fin", "partes")

    def __init__(self, inicio: int, fin: int, partes: list[tuple[str, str]]):
        self.inicio, self.fin, self.partes = inicio, fin, partes

    @property
    def texto(self) -> str:
        """El texto sin las expresiones interpoladas."""
        return "".join("␣" if tipo == "expresión" else valor for tipo, valor in self.partes)


def _fin_expresion(fuente: str, i: int) -> int:
    """El índice tras el paréntesis que cierra una interpolación abierta en `i`."""
    abiertos = 1
    while i < len(fuente) and abiertos:
        if fuente[i] == '"':
            i = _leer(fuente, i).fin
            continue
        abiertos += {"(": 1, ")": -1}.get(fuente[i], 0)
        i += 1
    return i


def _leer(fuente: str, i: int) -> Literal:
    """El literal que empieza en `i`, de una línea o de varias."""
    inicio, cierre = i, '"""' if fuente.startswith('"""', i) else '"'
    i += len(cierre)
    partes: list[tuple[str, str]] = []
    texto = ""
    while i < len(fuente) and not fuente.startswith(cierre, i):
        if fuente.startswith("\\(", i):
            fin = _fin_expresion(fuente, i + 2)
            partes += [("texto", texto), ("expresión", fuente[i + 2:fin - 1])]
            texto, i = "", fin
        elif fuente[i] == "\\":
            escape = re.match(r"\\u\{([0-9A-Fa-f]+)\}", fuente[i:i + 12])
            texto += chr(int(escape.group(1), 16)) if escape else {"n": "\n", "t": "\t"}.get(fuente[i + 1:i + 2],
                                                                                            fuente[i + 1:i + 2])
            i += escape.end() if escape else 2
        else:
            texto += fuente[i]
            i += 1
    return Literal(inicio, i + len(cierre), partes + [("texto", texto)])


def literales(fuente: str) -> list[Literal]:
    """Los literales del archivo; las cadenas unidas con «+» cuentan como una."""
    sueltos: list[Literal] = []
    i = 0
    while i < len(fuente):
        if fuente.startswith("//", i):
            i = fuente.find("\n", i) % (len(fuente) + 1)
        elif fuente.startswith("/*", i):
            i = fuente.find("*/", i) + 2 or len(fuente)
        elif fuente[i] == "#" and (cruda := re.match(r'(#+)("""|")', fuente[i:i + 8])):
            cierre = fuente.find(cruda.group(2) + cruda.group(1), i + cruda.end())
            i = cierre + len(cruda.group(0)) if cierre >= 0 else len(fuente)
        elif fuente[i] == "/" and (patron := EXPRESION_REGULAR.match(fuente, i)) and fuente[i - 1:i] in tuple("( [,"):
            i = patron.end()
        elif fuente[i] == '"':
            sueltos.append(_leer(fuente, i))
            i = sueltos[-1].fin
        else:
            i += 1
    juntos: list[Literal] = []
    for literal in sueltos:
        if juntos and re.fullmatch(r"\s*\+\s*", fuente[juntos[-1].fin:literal.inicio]):
            juntos[-1] = Literal(juntos[-1].inicio, literal.fin, juntos[-1].partes + literal.partes)
        else:
            juntos.append(literal)
    return juntos


class Catalogos:
    """Las claves de los catálogos y el vocabulario que solo aparece en español."""

    def __init__(self, raiz: Path):
        self.claves: dict[str, dict[str, str]] = {}
        self.problemas: list[str] = []
        self.castellano: set[str] = set()
        self.nombres: dict[str, set[str]] = {codigo: set() for codigo in IDIOMAS}
        otros: set[str] = set()
        for ruta in sorted(p for r in RAICES for p in (raiz / r).rglob("*.xcstrings")):
            for clave, entrada in json.loads(ruta.read_text(encoding="utf-8"))["strings"].items():
                valores = {codigo: self._valores(entrada, codigo) for codigo in IDIOMAS}
                self.claves[clave] = {codigo: " ".join(v) for codigo, v in valores.items()}
                self.castellano |= set(PALABRA.findall(self.claves[clave]["es"].lower()))
                otros |= set(PALABRA.findall(self.claves[clave]["en"].lower()))
                for codigo in IDIOMAS:
                    self.nombres[codigo] |= {v.strip().rstrip("….").casefold() for v in valores[codigo]}
                self._comprobar(ruta.name, clave, valores)
        self.castellano = {p for p in self.castellano - otros if len(p) > 1}

    @staticmethod
    def _valores(entrada: dict, codigo: str) -> list[str]:
        local = entrada.get("localizations", {}).get(codigo, {})
        unidades = [local] if "stringUnit" in local else [
            forma for formas in local.get("variations", {}).values() for forma in formas.values()]
        return [unidad["stringUnit"]["value"] for unidad in unidades]

    def _comprobar(self, archivo: str, clave: str, valores: dict[str, list[str]]) -> None:
        faltan = [codigo for codigo in IDIOMAS if not valores[codigo] or not all(v.strip() for v in valores[codigo])]
        if faltan:
            self.problemas.append(f"{archivo}: a «{clave}» le falta {', '.join(faltan)}")
            return
        huecos = {codigo: _huecos(valores[codigo][-1]) for codigo in IDIOMAS}
        if len(set(map(tuple, huecos.values()))) > 1:
            self.problemas.append(f"{archivo}: «{clave}» no tiene los mismos huecos en los tres idiomas")
        for codigo in ("en", "zh-Hans"):
            if any(re.search("[«»¿¡]", valor) for valor in valores[codigo]):
                self.problemas.append(f"{archivo}: «{clave}» lleva puntuación española en {codigo}")
        if any("您" in valor for valor in valores["zh-Hans"]):
            self.problemas.append(f"{archivo}: «{clave}» trata de usted (您); el glosario pide 你")

    def tiene(self, clave: str) -> bool:
        """Si la clave existe, sola o con el prefijo de zona que añade quien la pide."""
        return clave in self.claves or any(entera.endswith("." + clave) for entera in self.claves)

    def es_espanol(self, texto: str) -> bool:
        return bool(TILDES.search(texto)) or any(p in self.castellano for p in PALABRA.findall(texto.lower()))


def _huecos(plantilla: str) -> list[int]:
    """Las posiciones de los argumentos que usa una plantilla, en orden."""
    sueltos = 0
    posiciones = []
    for hueco in HUECO.finditer(plantilla.replace("%%", "")):
        sueltos += not hueco.group(1)
        posiciones.append(int(hueco.group(1) or sueltos))
    return sorted(posiciones)


def revisar(ruta: str, fuente: str, catalogos: Catalogos, exentos: dict, desde: int = 0) -> list[str]:
    """Los textos en español de un archivo que no salen de un catálogo."""
    exento = exentos.get(ruta, {}).get("textos", [])
    if exento == "*":
        return []
    # Un texto largo se anota por su principio, con «⋯» donde se corta.
    comienzos = tuple(texto[:-1] for texto in exento if texto.endswith("⋯")) or ("\0",)
    problemas: list[str] = []
    for literal in literales(fuente):
        linea = desde + fuente.count("\n", 0, literal.inicio) + 1
        for tipo, expresion in literal.partes:
            if tipo == "expresión" and '"' in expresion:
                problemas += revisar(ruta, expresion, catalogos, exentos, linea - 1)
        texto = literal.texto
        visible = texto.replace("␣", " ").strip()
        antes = fuente[max(0, literal.inicio - 600):literal.inicio]
        if (visible in catalogos.claves
                or texto.replace("␣", "…") in exento or texto.replace("␣", "…").startswith(comienzos)
                or not catalogos.es_espanol(visible)
                or CLAVE_O_RUTA.fullmatch(texto)
                or NO_VISIBLE.search(antes) or EN_LISTA_DE_TERMINOS.search(antes)):
            continue
        respaldo = RESPALDO.search(antes)
        if respaldo and catalogos.tiene(respaldo.group(1)):
            continue
        # Una palabra suelta en minúsculas es un identificador, salvo que siga a una cifra, la pinte SwiftUI o sea
        # una forma de plural.
        if IDENTIFICADOR.fullmatch(visible) and " " not in texto and not PINTADA.search(antes):
            continue
        problemas.append(f"{ruta}:{linea}: texto en español fuera del catálogo: {texto.replace('␣', '…')!r}")
    return problemas


def claves_que_faltan(ruta: str, fuente: str, catalogos: Catalogos) -> list[str]:
    """Una clave que nadie tiene se pinta tal cual."""
    compuestas = [f"{ruta}:{fuente.count(chr(10), 0, c.start()) + 1}: ninguna clave empieza por «{c.group(1)}»"
                  for c in CLAVE_COMPUESTA.finditer(fuente)
                  if not any(clave.startswith(c.group(1)) or "." + c.group(1) in clave for clave in catalogos.claves)]
    return compuestas + [f"{ruta}:{fuente.count(chr(10), 0, c.start()) + 1}: la clave «{c.group(1)}» no está en ningún catálogo"
            for c in CLAVE_PEDIDA.finditer(fuente) if not catalogos.tiene(c.group(1))]


def claves_traducidas(ruta: str, fuente: str) -> list[str]:
    """Un dato que se busca con su nombre traducido solo aparece en español."""
    return [f"{ruta}:{fuente.count(chr(10), 0, c.start()) + 1}: el nombre de un dato no se traduce: {c.group()}…"
            for c in CLAVE_TRADUCIDA.finditer(fuente)]


def decide_con_texto(ruta: str, fuente: str, exentos: dict) -> list[str]:
    """La app decide con códigos: lo que se lee en pantalla cambia con el idioma."""
    if "decisiones" in exentos.get(ruta, {}):
        return []
    return [f"{ruta}:{fuente.count(chr(10), 0, c.start()) + 1}: decide con un texto traducido: {c.group()[:70]!r}"
            for c in DECIDE_CON_TEXTO.finditer(fuente)]


def formas_de_plural(catalogos: Catalogos) -> list[str]:
    """«{modelo|modelos}» necesita una cifra en la frase y dos formas distintas."""
    return [f"«{clave}» tiene un plural mal escrito en {codigo}: {texto[:60]!r}"
            for clave, valores in catalogos.claves.items() for codigo, texto in valores.items()
            if "|" in texto and "{" in texto and ("%" not in texto or any(
                len(grupo.split("|")) != 2 or len(set(grupo.split("|"))) == 1 for grupo in re.findall(r"\{([^{}]*)\}", texto) if "|" in grupo))]


def cifras_sin_idioma(ruta: str, fuente: str, exentos: dict) -> list[str]:
    """Un número con el separador de otro idioma se lee mal: «1.500» son mil quinientos o uno y medio."""
    if "cifras" in exentos.get(ruta, {}):
        return []
    return [f"{ruta}:{fuente.count(chr(10), 0, c.start()) + 1}: cifra sin el idioma de la app: {c.group()[:60]}"
            for c in CIFRA_SIN_IDIOMA.finditer(fuente) if "ocale" not in c.group() or "Locale(identifier" in c.group()]


def sin_capturas(fuente: str) -> str:
    """El archivo sin lo que solo se compila para las capturas o para probar el terminal: la app publicada no lo lleva."""
    lineas = []
    condiciones: list[bool] = []
    for linea in fuente.split("\n"):
        directiva = linea.strip()
        if directiva.startswith("#if"):
            condiciones.append("!BRIDA_SIN_CAPTURAS" in directiva or "BRIDA_TERMINAL_INTERNO" in directiva)
        elif directiva.startswith(("#else", "#elseif")) and condiciones:
            condiciones[-1] = False
        elif directiva.startswith("#endif") and condiciones:
            condiciones.pop()
        lineas.append("" if any(condiciones) else linea)
    return "\n".join(lineas)


def manuales(raiz: Path, catalogos: Catalogos) -> list[str]:
    """Los tres manuales tienen los mismos apartados y nombran los botones como salen en la app."""
    archivos = {codigo: raiz.parent / nombre for codigo, nombre in MANUALES.items()}
    if not all(archivo.is_file() for archivo in archivos.values()):
        return []   # el árbol solo de la app no los lleva
    problemas, formas = [], {}
    for codigo, archivo in archivos.items():
        texto = archivo.read_text(encoding="utf-8")
        formas[codigo] = [linea[:2] for linea in texto.splitlines() if linea[:1] in ("#", "|", "-") or linea[:2] in NUMERADA]
        nombres = {nombre.rstrip("….").casefold() for nombre in re.findall(r"\*\*([^*]+)\*\*", texto)}
        sobran = nombres - catalogos.nombres[codigo] - PROPIOS_DEL_MANUAL
        problemas += [f"{archivo.name}: «{nombre}» no es un nombre de la app" for nombre in sorted(sobran)
                      if not CAPITULO.match(nombre)]
    if len(set(map(tuple, formas.values()))) > 1:
        problemas.append("los manuales no tienen los mismos apartados, listas y tablas en los tres idiomas")
    return problemas


def auditar(raiz: Path) -> list[str]:
    catalogos = Catalogos(raiz)
    exentos = json.loads(EXENTOS.read_text(encoding="utf-8"))
    problemas = list(catalogos.problemas) + formas_de_plural(catalogos) + manuales(raiz, catalogos)
    for carpeta in RAICES:
        for ruta in sorted((raiz / carpeta).rglob("*.swift")):
            relativa = ruta.relative_to(raiz).as_posix()
            fuente = ruta.read_text(encoding="utf-8")
            problemas += revisar(relativa, sin_capturas(fuente), catalogos, exentos) + claves_traducidas(relativa, fuente)
            problemas += claves_que_faltan(relativa, fuente, catalogos) + cifras_sin_idioma(relativa, fuente, exentos)
            problemas += decide_con_texto(relativa, fuente, exentos)
    sobran = [ruta for ruta in exentos if not (raiz / ruta).is_file()]
    return problemas + [f"{EXENTOS.name}: {ruta} ya no existe" for ruta in sobran]


MUTACIONES = (
    'Text("Reparar motor")',
    'Button("Cancelar") {}',
    'func aviso() -> String { return "No se pudo completar la lectura." }',
    'let aviso = "No se pudo completar la lectura."',
    'let fila = ("Motor parado", 1)',
    'mostrar(detalle: "El modelo no cabe en memoria")',
    'let aviso = "Faltan \\(cifra) GB " + "para descargarlo"',
    'let aviso = TextosBrida.texto("clave", respaldo: "x") + " \\(vacio ? "sin modelos cargados" : "")"',
    'case .error: "Con errores"',
    'TarjetaSalud(valor: "\\(cifra) GiB libres")',
    'let resumen = "\\(cifra) fallos"',
    'casilla.accessibilityValue(activa ? "activada" : "desactivada")',
    'let unidad = self.unidad ?? "pasos"',
    'cantidad(total, singular: "receta", plural: "recetas")',
    'EstadoSubtipoVoz(disponible: false, motivo: "El motor no está instalado")',
    'carga = .error("No se pudo leer el catálogo.")',
    'TextosBrida.texto("clave.que.no.existe", respaldo: "Motor parado")',
)
VALIDOS = (
    '// Text("Reparar motor")',
    'Text(TextosZona02e.t("barra.comun.cancelar"))',
    'Text("Hugging Face")',
    'registro.error("no se pudo leer el archivo")',
    'if estado == "descarga en curso" {}',
    'let orden = ["modelo", "cargar"]',
)


def autoprueba(raiz: Path) -> list[str]:
    """Comprueba que la guarda ve cada forma de escribir un texto y deja pasar lo que no se pinta."""
    catalogos = Catalogos(raiz)
    problemas = [f"la guarda no ve {m}" for m in MUTACIONES if not revisar("Mutacion.swift", m, catalogos, {})]
    catalogos.problemas.clear()
    catalogos._comprobar("Mutacion.xcstrings", "clave", {"es": ["Tu Mac"], "en": ["Your Mac"], "zh-Hans": ["您的 Mac"]})
    if not catalogos.problemas:
        problemas.append("la guarda no ve un texto que trata de usted en chino")
    if not claves_traducidas("Mutacion.swift", 'let archivo = entrada?[TextosZona02e.t("archivo")]'):
        problemas.append("la guarda no ve una clave de datos traducida")
    if not claves_que_faltan("Mutacion.swift", 'TextosZona02e.t("no.existe", 1)', catalogos):
        problemas.append("la guarda no ve una clave que no existe")
    if not claves_que_faltan("Mutacion.swift", 'TextosZona02b.texto("zona02b.no-existe.causa-\\(causa)")', catalogos):
        problemas.append("la guarda no ve una clave compuesta que no existe")
    for decision in ('if estado == TextosZona02e.t("clave") {}', 'let fallos = [TextosZona02e.t("clave"), "error"]\nfallos.contains(where: x)',
                     'case ("inicio", TextosZona02d.t("clave")): break', 'texto.contains(TextosZona02c.t("clave", a.b()))'):
        if not decide_con_texto("Mutacion.swift", decision, {}):
            problemas.append(f"la guarda no ve {decision}")
    for cifra in ('Text(valor.formatted())', 'String(format: "%.1f GiB", gib)', '"\\(porcentaje) %"', 'cifra.replacingOccurrences(of: ".", with: ",")', 'n.formatted(.number.locale(Locale(identifier: "es_ES")))'):
        if not cifras_sin_idioma("Mutacion.swift", cifra, {}):
            problemas.append(f"la guarda no ve {cifra}")
    if cifras_sin_idioma("Mutacion.swift", "valor.formatted(.number.precision(.fractionLength(1)).locale(locale))", {}):
        problemas.append("la guarda rechaza una cifra con idioma")
    return problemas + [f"la guarda rechaza {v}" for v in VALIDOS if revisar("Mutacion.swift", v, catalogos, {})]


def main() -> int:
    analizador = argparse.ArgumentParser(description=__doc__)
    analizador.add_argument("--root", type=Path, default=Path(__file__).resolve().parents[1], help="carpeta App")
    analizador.add_argument("--autoprueba", action="store_true", help="comprueba antes la propia guarda")
    opciones = analizador.parse_args()
    problemas = (autoprueba(opciones.root) if opciones.autoprueba else []) + auditar(opciones.root)
    for problema in problemas:
        print(problema)
    print(f"idiomas de la app: {'OK' if not problemas else f'{len(problemas)} problemas'}")
    return 1 if problemas else 0


if __name__ == "__main__":
    sys.exit(main())
