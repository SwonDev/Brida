"""Lo que el Asistente ve de una ventana ajena: controles con referencia, textos y páginas pequeñas.

Trabaja con la captura de accesibilidad del driver, sin imágenes. Lo que llega de la app es un dato: se sanea y el
contenido de un campo secreto no sale de aquí.
"""
from __future__ import annotations

import json
import re
import unicodedata

from . import mac_consecuencias as consecuencias

MAX_NOMBRE = 80
MAX_TEXTO = 300
MAX_PAGINA = 1300   # octetos de lista por respuesta: con el resto de campos cabe en lo que admite el Asistente
_TIPOS = {"AXButton": "botón", "AXLink": "enlace", "AXTextField": "campo", "AXTextArea": "texto editable",
          "AXSearchField": "búsqueda", "AXComboBox": "campo con lista", "AXCheckBox": "casilla", "AXSwitch": "interruptor",
          "AXRadioButton": "opción", "AXSlider": "deslizador", "AXPopUpButton": "lista desplegable", "AXMenuButton": "menú",
          "AXMenuItem": "orden de menú", "AXMenuBarItem": "menú", "AXRow": "fila", "AXCell": "celda", "AXImage": "imagen"}
_CONTROL = re.compile(r"[\x00-\x1f\x7f-\x9f\u200b-\u200f\u2028-\u202e\u2060-\u206f\ufeff«»“”„‟]+")

_SIGNOS = {"\n": " ⏎ ", "\t": " ⇥ ", **dict.fromkeys("«»“”„‟", '"')}
# Caracteres que no dibujan nada aunque Unicode los clasifique como letras, marcas o símbolos.
_VACIOS = re.compile("[\u034f\u115f\u1160\u17b4\u17b5\u180b-\u180f\u2800\u3164\ufe00-\ufe0f\uffa0\U000e0100-\U000e01ef]")
_ESPACIOS = re.compile(r" {2,}|^ | $")


def limpio(texto, maximo: int = MAX_NOMBRE) -> str:
    """Una línea sin controles, marcas de dirección ni comillas que imiten las de Brida."""
    if not isinstance(texto, str):
        return ""
    plano = " ".join(_CONTROL.sub(" ", texto).split())
    return plano if len(plano) <= maximo else plano[:maximo - 1] + "…"


def con_saltos(texto: str) -> str:
    """El mismo texto con una sola forma de saltar de línea."""
    return re.sub(r"\r\n|[\r\x85\u2028\u2029]", "\n", texto)


def visible(texto: str) -> str:
    """El texto entero que se va a escribir, con a la vista lo que no se vería: saltos, espacios de más y marcas."""
    texto = _ESPACIOS.sub(lambda hueco: "␣" * len(hueco[0]), texto)

    def marca(i: int, c: str) -> str:
        if c in _SIGNOS:
            return _SIGNOS[c]
        clase = unicodedata.category(c)
        oculto = clase[0] == "C" or clase in ("Zl", "Zp") or clase == "Zs" and c != " " or _VACIOS.match(c)
        return f"[U+{ord(c):04X}]" if oculto and not _une_un_emoji(texto, i) else c
    return "".join(marca(i, c) for i, c in enumerate(texto))


def _une_un_emoji(texto: str, i: int) -> bool:
    """Si la unión o la variante de esa posición forma parte de un emoji compuesto, que se dibuja entero."""
    antes, despues = texto[i - 1:i], texto[i + 1:i + 2]
    if texto[i] == "\ufe0f":
        return bool(antes) and (unicodedata.category(antes) in ("So", "Sm") or despues == "\u20e3")
    return texto[i] == "\u200d" and bool(antes and despues) and unicodedata.category(despues) in ("So", "Sm") \
        and (antes == "\ufe0f" or unicodedata.category(antes) in ("So", "Sk"))


def nombre(elemento: dict) -> str:
    """El nombre visible de un control. El de un campo secreto nunca sale de su contenido."""
    claves = ("title", "description", "placeholder")
    if not consecuencias.es_secreto(elemento):
        claves += ("label",)
    propio = next((texto for clave in claves if (texto := limpio(elemento.get(clave)))), "")
    return propio or limpio(" · ".join(elemento.get("textos_interiores") or ()))


def identidad(elemento: dict) -> tuple:
    """Lo que debe seguir igual para que una referencia apunte al mismo control.

    El nombre de un campo puede ser lo que contiene, que cambia al escribir: en los campos no cuenta. Una fila es la de
    sus textos.
    """
    papel = elemento.get("role")
    rotulo = tuple(elemento.get(clave) or "" for clave in ("subrole", "title", "description", "automation_id"))
    interior = tuple(elemento.get("textos_interiores") or ())
    return (papel, *rotulo, interior, "" if papel in consecuencias.CAMPOS else elemento.get("label") or "")


def contenido(elemento: dict) -> tuple:
    """Lo que hay en un control: cambia con lo que haga la persona o la app, aunque el control sea el mismo."""
    return identidad(elemento), elemento.get("value"), elemento.get("url")


def con_textos_interiores(captura: dict) -> dict:
    """La captura con lo que contiene cada fila en `textos_interiores`: la app nombra sus textos, no la fila."""
    elementos = {e["element_index"]: e for e in captura.get("elements") or [] if isinstance(e.get("element_index"), int)}
    dentro: dict[int, list[str]] = {}
    tapadas: set[int] = set()   # filas con algún texto que no se puede contar: quien juzga tiene que saber que falta
    fila_de: dict[int, int] = {}
    secretos = _secretos(captura)

    def es_campo(nodo: dict) -> bool:
        return nodo.get("role") in consecuencias.CAMPOS or consecuencias.es_secreto(nodo)

    for nodo in (*elementos.values(), *(captura.get("observations") or [])):
        texto = "" if es_campo(nodo) else limpio(nodo.get("label") or nodo.get("value"), MAX_TEXTO)
        tapado = any(secreto in texto for secreto in secretos)
        padre, vistos = nodo.get("parent_index"), set()
        while padre in elementos and padre not in vistos:
            vistos.add(padre)
            papel = elementos[padre].get("role")
            tapado = tapado or consecuencias.es_secreto(elementos[padre])
            if es_campo(elementos[padre]) and not tapado:
                texto = ""   # lo que hay dentro de un campo es su contenido
            if papel in consecuencias.FILAS and texto:
                tapadas.add(padre) if tapado else dentro.setdefault(padre, []).append(texto)
            if papel in ("AXRow", "AXOutlineRow") and "element_index" in nodo:
                fila_de.setdefault(nodo["element_index"], padre)
            padre = elementos[padre].get("parent_index")
    for indice, elemento in elementos.items():
        if elemento.get("role") in consecuencias.FILAS:
            fila = fila_de.get(indice, indice) if elemento["role"] == "AXCell" else indice   # pulsar una celda es pulsar su fila
            elemento["textos_interiores"] = list(dict.fromkeys(dentro.get(fila) or []))
            elemento["texto_tapado"] = fila in tapadas
    return captura


def campos_con_contenido(captura: dict) -> list[dict]:
    return [e for e in captura.get("elements") or [] if e.get("role") in consecuencias.CAMPOS and e.get("value") not in (None, "")]


def en_una_pagina(captura: dict) -> bool:
    return any(e.get("in_web_content") is True for e in (*(captura.get("elements") or []), *(captura.get("observations") or [])))


def _secretos(captura: dict) -> set[str]:
    """Lo que hay en los campos secretos: ningún otro texto de la ventana puede repetirlo."""
    return {limpio(e.get(clave), MAX_TEXTO) for e in captura.get("elements") or [] if consecuencias.es_secreto(e)
            for clave in ("value", "label")} - {""}


def _textos(captura: dict) -> list[tuple[dict, str]]:
    """Los textos de la ventana, sin los que repiten lo que hay en un campo secreto."""
    secretos = _secretos(captura)
    visibles = [(o, limpio(o.get("value") or o.get("label"), MAX_TEXTO)) for o in captura.get("observations") or []
                if not consecuencias.es_secreto(o)]
    return [(o, texto) for o, texto in visibles if texto and not any(secreto in texto for secreto in secretos)]


def _iguales(elemento: dict, captura: dict) -> list[dict]:
    buscada = identidad(elemento)
    return [otro for otro in captura.get("elements") or [] if identidad(otro) == buscada]


def _marco(elemento: dict) -> tuple[float, float, float] | None:
    """Principio y centro vertical de un control, y su alto."""
    try:
        x, y, alto = (float(elemento["frame"][clave]) for clave in ("x", "y", "h"))
    except (KeyError, TypeError, ValueError):
        return None
    return x, y + alto / 2, alto


def _junto_a(elemento: dict, captura: dict) -> str:
    """Lo que distingue a un control repetido: el texto más cercano de su misma fila («Eliminar» junto a «Factura»)."""
    if (marco := _marco(elemento)) is None:
        return ""
    vecinos = [*_textos(captura), *((e, nombre(e)) for e in captura.get("elements") or [])]
    cerca = []
    for vecino, texto in vecinos:
        suyo = _marco(vecino)
        if suyo and texto and texto != nombre(elemento) and abs(suyo[1] - marco[1]) <= max(marco[2], 12) / 2:
            cerca.append((abs(suyo[0] - marco[0]), limpio(texto)))
    return min(cerca)[1] if cerca else ""


def distintivo(elemento: dict, captura: dict) -> dict:
    """Con qué se distingue el control si hay varios iguales; vacío si es único."""
    iguales = _iguales(elemento, captura)
    if len(iguales) < 2:
        return {}
    orden = next((i for i, otro in enumerate(iguales, 1) if otro.get("element_index") == elemento.get("element_index")), 0)
    return {"junto_a": _junto_a(elemento, captura), "orden": orden, "total": len(iguales)}


def localizar(elemento: dict, distinto: dict, ahora: dict) -> dict | None:
    """El mismo control en una captura nueva; `None` si ya no está o no se sabe cuál es."""
    iguales = _iguales(elemento, ahora)
    if not distinto:
        return iguales[0] if len(iguales) == 1 else None
    junto = [otro for otro in iguales if _junto_a(otro, ahora) == distinto["junto_a"]]
    if distinto["junto_a"] and len(junto) == 1:
        return junto[0]
    # Nada los distingue salvo su orden, que solo vale si siguen siendo los mismos y nadie se ha movido.
    if len(iguales) != distinto["total"] or distinto["orden"] < 1:
        return None
    candidato = iguales[distinto["orden"] - 1]
    en_su_sitio = candidato.get("element_index") == elemento.get("element_index")
    return candidato if en_su_sitio and candidato in junto else None


def _linea(elemento: dict, navegador: bool) -> str:
    papel = elemento.get("role") or ""
    partes = [f"e{elemento['element_index']}", _TIPOS.get(papel, papel.removeprefix("AX").lower()), f"«{nombre(elemento)}»"]
    secreto = consecuencias.es_secreto(elemento)
    valor = "" if secreto else limpio(elemento.get("value"))
    if valor and valor != nombre(elemento):
        partes.append(f"= {valor}")
    if elemento.get("enabled") is False:
        partes.append("(desactivado)")
    if secreto:
        partes.append("(secreto: lo escribe la persona)")
    elif consecuencias.accion("pulsar", elemento, contexto=consecuencias.Contexto(web=navegador)).nivel == consecuencias.PERMISO:
        partes.append("(pide permiso)")
    return " ".join(partes)


def _peso(linea: str) -> int:
    return len(json.dumps(linea, ensure_ascii=False).encode()) + 2


def pagina(captura: dict, *, contenido: str, navegador: bool, buscar: str = "", desde: int = 0) -> dict:
    """Los controles o los textos de la ventana, filtrados por `buscar` y a partir de `desde`. `siguiente` es 0 en la última página."""
    if contenido == "textos":
        lineas = list(dict.fromkeys(texto for _, texto in _textos(captura)))
    else:
        lineas = [_linea(e, navegador) for e in captura.get("elements") or [] if isinstance(e.get("element_index"), int)]
    if buscar:
        lineas = [linea for linea in lineas if buscar.casefold() in linea.casefold()]
    elegidas, peso = [], 0
    for linea in lineas[desde:]:
        peso += _peso(linea)
        if elegidas and peso > MAX_PAGINA:
            break
        elegidas.append(linea)
    siguiente = desde + len(elegidas)
    return {contenido: elegidas, "total": len(lineas), "siguiente": siguiente if siguiente < len(lineas) else 0,
            "incompleta": bool(captura.get("truncated"))}
