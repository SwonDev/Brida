"""Las respuestas del servicio en el idioma de la orden.

El código escribe sus mensajes en español: así se guardan en los estados, se comparan y entran en las huellas de
confirmación, y un gestor que arrancó sin idioma dice lo mismo que una orden. Aquí se traducen al responder. Cada
archivo de `frases/` reúne las frases de una zona («Falta {1} en {2}» → inglés y chino); una frase con huecos se
reconoce por sus trozos fijos y se vuelve a escribir en el otro idioma con sus mismos valores. `idioma.json` sale de
`idioma.py` (`scripts/guarda-frases.py --regenera`): lo que guardó un proceso sin idioma se reconoce igual.

Lo que escriben la persona, un modelo o un repositorio no se toca: lo que va «entre comillas» se copia, y en un campo que
también lleva texto de otros (`compartidos`) solo se traduce una frase entera de Brida.

`brida-nucleo/src/frases.rs` hace lo mismo con los mismos archivos: `frases_casos.json` comprueba a los dos.
"""
from __future__ import annotations

import functools
import json
import os
import re

from . import idioma

CARPETA = os.path.join(os.path.dirname(os.path.abspath(__file__)), "frases")
CODIGOS = ("en", "zh-Hans")

_HUECO = re.compile(r"\{(\d+)\}")
# Entre dos frases, o entre un nombre y lo que se dice de él.
_SEPARADOR = re.compile(r"(\. |; |: |\n+| · | — |, y )")
_SEPARADOR_CHINO = {". ": "。", "; ": "；", ": ": "：", " — ": "——", ", y ": "，"}
_SEPARADOR_INGLES = {", y ": ", and "}
_DECIMAL = re.compile(r"[-~≈]?\d+,\d+(?: ?[\w/%]+)?")
# En un hueco, esto dice que el texto son varias frases: antes de darlo por una sola se buscan por separado.
# «25,2 GB» entre dos frases no es de nadie: se dice con el decimal de cada idioma.
_CIFRA = re.compile(r"[-~≈]?\d[\d.,]*(?: ?(?:[KMGT]?B|K|M|m?s|tok/s|%))?")
_DE_VARIAS = (". ", "; ", ", y", "\n", " · ")
# Más trozos no son una frase del servicio, sino un registro pegado: no se busca en él cada combinación.
_TROZOS_MAXIMOS = 24
# Lo que tiene que fijar una frase con huecos. Las más cortas («en {1}») solo se buscan dentro de un hueco, y donde
# también escriben otros hace falta más.
_PESO = 5
_PESO_COMPARTIDO = 12
# «en {1}», «de {1}» y «a {1}» dicen dónde está algo: no valen si lo que sigue es una palabra española («en uso»).
_PESO_NOMBRE = 4
_PALABRA_SUYA = re.compile(r"[a-záéíóúñü]+(?: \d+)?\.?")
# Una frase más corta («{1} vacío») también encaja dentro de otra: no vale si deja español en un hueco.
_PESO_CORTO = 12
_ESPANOL = re.compile(r"\b(?:el|la|los|las|un|una|de|del|que|no|se|en|con|por|para|es|está)\b")
# Palabras que en inglés y chino solo salen si algo se quedó en español; lo que va entre comillas es un nombre.
_SIN_DECIR = re.compile(r"\b(?:el|los|las|del|que|una|está|para|con|pero)\b")
_CITADO = re.compile(r"“[^”]*”")
_PALABRA = re.compile(r"\w+")


class _Frase:
    def __init__(self, espanol: str, traducciones: list[str]):
        self.espanol = espanol
        self.trozos = _HUECO.split(espanol)[::2]
        self.peso = sum(map(len, self.trozos))
        self.traducciones = dict(zip(CODIGOS, traducciones, strict=True))
        huecos = _HUECO.findall(espanol)
        self.citados = {hueco for i, hueco in enumerate(huecos)
                        if self.trozos[i].endswith("«") and self.trozos[i + 1].startswith("»")}

    @property
    def clave(self) -> str:
        """La palabra más larga que la frase lleva siempre entera; vacía si no lleva ninguna."""
        palabras = []
        for i, trozo in enumerate(self.trozos):
            for palabra in _PALABRA.finditer(trozo):
                pegada = palabra.start() == 0 and i > 0 or palabra.end() == len(trozo) and i + 1 < len(self.trozos)
                if not pegada:
                    palabras.append(palabra.group().lower())
        return max(palabras, key=len, default="")

    @functools.cached_property
    def _patron(self) -> re.Pattern[str]:
        return re.compile("(.+?)".join(map(re.escape, self.trozos)), re.DOTALL)

    def valores(self, texto: str, estricta: bool) -> dict[str, str] | None:
        """Lo que hay en cada hueco si `texto` sale de esta frase; `estricta`, sin otra frase en un hueco."""
        if len(texto) <= self.peso or not all(trozo in texto for trozo in self.trozos):
            return None
        hallado = self._patron.fullmatch(texto)
        if hallado is None or estricta and any(marca in valor for valor in hallado.groups() for marca in _DE_VARIAS):
            return None
        return dict(zip(_HUECO.findall(self.espanol), hallado.groups(), strict=True))


@functools.lru_cache(maxsize=1)
def _catalogo() -> tuple[dict[str, _Frase], list[_Frase], dict[str, list[int]]]:
    """Las frases fijas, las que tienen huecos (primero las que más texto fijan) y, de estas, cuáles llevan cada palabra."""
    fijas: dict[str, _Frase] = {}
    con_huecos: list[_Frase] = []
    leidas: dict[str, list[str]] = {}
    for archivo in sorted(os.listdir(CARPETA)):
        if not archivo.endswith(".json"):
            continue
        with open(os.path.join(CARPETA, archivo), encoding="utf-8") as fh:
            leidas |= json.load(fh)
    for espanol, traducciones in leidas.items():
        frase = _Frase(espanol, traducciones)
        if len(frase.trozos) > 1:
            con_huecos.append(frase)
        else:
            fijas[espanol] = frase
    con_huecos.sort(key=lambda frase: (-frase.peso, frase.espanol))
    por_palabra: dict[str, list[int]] = {}
    for i, frase in enumerate(con_huecos):
        por_palabra.setdefault(frase.clave, []).append(i)
    return fijas, con_huecos, por_palabra


@functools.lru_cache(maxsize=4096)
def _candidatas(texto: str) -> tuple[_Frase, ...]:
    """Las frases con huecos de las que puede salir `texto`, en su orden."""
    _, con_huecos, por_palabra = _catalogo()
    palabras = {"", *_PALABRA.findall(texto.lower())}
    return tuple(con_huecos[i] for i in sorted(i for palabra in palabras for i in por_palabra.get(palabra, ())))


@functools.lru_cache(maxsize=1)
def _campos() -> dict:
    """Qué campos de una respuesta lee la persona. Los demás son valores para el programa y no se traducen.

    - `de_brida`: solo llevan mensajes del servicio.
    - `palabras`: del servicio, y una palabra suelta («generando») también es para la persona.
    - `compartidos`: también llevan nombres o textos de la persona, de un modelo o de un repositorio.
    - `con_hermano`: son del servicio cuando a su lado va alguno de esos otros campos.
    - `mapas`: cada clave es un nombre (un repositorio) y su valor, un mensaje del servicio.
    """
    with open(CARPETA + "_campos.json", encoding="utf-8") as fh:
        return json.load(fh)


def _valor(valor: str, codigo: str) -> str:
    return valor.replace(",", ".", 1) if _DECIMAL.fullmatch(valor) else traducir(valor, codigo, 0)


def _valor_compartido(valor: str, codigo: str) -> str:
    return valor.replace(",", ".", 1) if _DECIMAL.fullmatch(valor) else _compartido(valor, codigo)


def _fija(texto: str, codigo: str) -> str | None:
    frase = _catalogo()[0].get(texto)
    return frase.traducciones[codigo] if frase else None


def _lleva_otra(principio: str, codigo: str) -> bool:
    """«aplazado: el registro», delante de «está dañado», no es un nombre: es otra frase y el comienzo de esta."""
    return any(_fija(parte, codigo) or _otras_formas(parte, codigo, _fija) for parte in principio.split(": ")[:-1])


def _con_huecos(texto: str, codigo: str, estricta: bool = True, peso: int = _PESO, valor=_valor) -> str | None:
    for frase in _candidatas(texto):
        if frase.peso >= peso and (valores := frase.valores(texto, estricta)) is not None:
            if not frase.trozos[0] and _lleva_otra(next(iter(valores.values())), codigo):
                continue
            dichos = {h: v if h in frase.citados else valor(v, codigo) for h, v in valores.items()}
            if frase.peso < _PESO_NOMBRE and any(dichos[h] == v and _PALABRA_SUYA.fullmatch(v) for h, v in valores.items()):
                continue
            if frase.peso < _PESO_CORTO and any(dichos[h] == v and _ESPANOL.search(v) for h, v in valores.items()):
                continue
            return _HUECO.sub(lambda m: dichos[m.group(1)], frase.traducciones[codigo])
    return None


def _otras_formas(texto: str, codigo: str, buscar) -> str | None:
    """La frase con la inicial o el punto final cambiados, como la deja quien la une a otra."""
    con_punto = texto.endswith(".") and not texto.endswith("..")
    otro_punto = texto[:-1] if con_punto else texto + "."
    mayuscula = texto[:1].isupper()
    otra_inicial = texto[:1].lower() if mayuscula else texto[:1].upper()
    for forma, cambia_inicial, cambia_punto in (
        (otra_inicial + texto[1:], True, False),
        (otro_punto, False, True),
        (otra_inicial + otro_punto[1:], True, True),
    ):
        if len(forma) < 2 or (dicho := buscar(forma, codigo)) is None:
            continue
        if cambia_inicial:
            dicho = (dicho[:1].upper() if mayuscula else dicho[:1].lower()) + dicho[1:]
        if cambia_punto:
            dicho = dicho.rstrip(".。")
            if con_punto:
                dicho += "." if codigo == "en" else "。"
        return dicho
    return None


def _frase(texto: str, codigo: str, peso: int = _PESO, valor=_valor) -> str | None:
    for buscar in (_fija, functools.partial(_con_huecos, peso=peso, valor=valor)):
        if (dicho := buscar(texto, codigo) or _otras_formas(texto, codigo, buscar)) is not None:
            return dicho
    return None


def _separador(texto: str, codigo: str) -> str:
    return (_SEPARADOR_CHINO if codigo == "zh-Hans" else _SEPARADOR_INGLES).get(texto, texto)


def _por_trozos(texto: str, codigo: str) -> tuple[str | None, bool]:
    """Las frases de un texto que son varias, una a una, y si se conocen todas."""
    piezas = _SEPARADOR.split(texto)
    if not 1 < len(piezas) < 2 * _TROZOS_MAXIMOS:
        return None, False
    dicho, desde, hallada, completa = "", 0, False, True
    while desde < len(piezas):
        # Cada vez, el tramo más largo que sea una frase.
        for hasta in range(len(piezas), desde, -2):
            if hasta - desde < len(piezas) and (parte := _frase("".join(piezas[desde:hasta]), codigo)) is not None:
                hallada = True
                break
        else:
            hasta, parte = desde + 1, piezas[desde]
            if _CIFRA.fullmatch(parte):
                parte = parte.replace(",", ".")
            else:
                completa = False
        dicho += parte
        if hasta < len(piezas):
            dicho += _separador(piezas[hasta], codigo)
        desde = hasta + 1
    return (dicho if hallada else None), completa


@functools.lru_cache(maxsize=4096)
def traducir(texto: str, codigo: str, peso: int = _PESO) -> str:
    """`texto`, escrito en español, en `codigo`; lo que no sale del catálogo se queda como está. Entero o nada: media frase en
    cada idioma se entiende peor que una en español.

    Con `peso` 0 también se dice una palabra suelta. Sin él, es un código («memoria») que compara el programa."""
    limpio = texto.strip()
    if codigo == "es" or not limpio or peso and " " not in limpio:
        return texto
    if (dicho := _frase(limpio, codigo, peso)) is None:
        dicho, completa = _por_trozos(limpio, codigo)
        if not completa:
            dicho = _con_huecos(limpio, codigo, estricta=False) or dicho
            if dicho is not None and _queda_espanol(dicho):
                return texto
    return texto if dicho is None else texto.replace(limpio, dicho, 1)


def dicho(texto: str) -> str:
    """`texto` en el idioma de la orden."""
    return traducir(texto, idioma.de_la_orden(), 0)


def para_la_persona(texto: str) -> str:
    """`texto` en el idioma de la persona, para lo que un servicio le enseña sin que nadie se lo pida: una notificación."""
    return traducir(texto, idioma.de_la_persona(), 0)


def _queda_espanol(dicho: str) -> bool:
    return _SIN_DECIR.search(_CITADO.sub("", dicho)) is not None


def conocida(texto: str, codigo: str) -> str | None:
    """`texto` en `codigo` si se conoce entero: para decirlo o callarlo, sin mezclar idiomas."""
    dicho, completa = _frase(texto.strip(), codigo), True
    if dicho is None:
        dicho, completa = _por_trozos(texto.strip(), codigo)
        if not completa:
            dicho = _con_huecos(texto.strip(), codigo, estricta=False)
    return None if dicho is None or _queda_espanol(dicho) else dicho


def _compartido(texto: str, codigo: str) -> str:
    """`texto` en `codigo` si entero son frases de Brida; si no, es de otro y se queda como está. Dentro de una frase
    larga también puede ir un texto de otro («2 menciones en 7 días; la más reciente: …»), que se copia."""
    if " " not in texto.strip():
        return texto
    dicho = _frase(texto.strip(), codigo, _PESO_COMPARTIDO, _valor_compartido)
    if dicho is None:
        dicho, completa = _por_trozos(texto.strip(), codigo)
        dicho = dicho if completa else _con_huecos(texto.strip(), codigo, False, 2 * _PESO_COMPARTIDO, _valor_compartido)
    return texto if dicho is None else texto.replace(texto.strip(), dicho, 1)


def _como_se_dice(campo: str, objeto: dict):
    """Con qué se traduce ese campo de una respuesta; None si no lo lee la persona."""
    campos = _campos()
    if campo in campos["palabras"] or any(hermano in objeto for hermano in campos["con_hermano"].get(campo, ())):
        return functools.partial(traducir, peso=0)
    if campo in campos["de_brida"]:
        return traducir
    return _compartido if campo in campos["compartidos"] else None


def respuesta(datos, codigo: str, dice=None, *, mapa: bool = False):
    """Una copia de la respuesta con lo que lee la persona en `codigo`."""
    if codigo == "es":
        return datos
    if isinstance(datos, dict):
        if mapa:
            return {clave: respuesta(valor, codigo, traducir) for clave, valor in datos.items()}
        mapas = _campos()["mapas"]
        return {clave: respuesta(valor, codigo, _como_se_dice(clave, datos), mapa=clave in mapas) for clave, valor in datos.items()}
    if isinstance(datos, list | tuple):
        return [respuesta(valor, codigo, dice) for valor in datos]
    return dice(datos, codigo) if dice and isinstance(datos, str) and datos.strip() else datos
