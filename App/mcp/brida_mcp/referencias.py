"""De cómo se llama algo a su identificador: «Qwen4» es `qwen4-35b-a3b` si solo hay un Qwen4.

El catálogo marca los argumentos que nombran algo de Brida (`refiere`) y dice con qué consulta se listan. El servidor lo resuelve
antes de comprobar la llamada, así que lo que se prepara, se firma, se ejecuta y se audita es siempre el identificador. Nunca se
adivina: si encajan varios o ninguno, se dice cuáles hay.
"""

from __future__ import annotations

import re
import unicodedata
from typing import Any, Callable, Mapping, NamedTuple

from . import nombres_modelo
from .nucleo import ErrorHerramienta, NoSeResuelve, valor_valido

Filas = list[dict[str, Any]]
MAX_CANDIDATOS = 12
# Con menos letras no se distingue un nombre de una medida: «4b» o «v2».
_LETRAS = 3


class Resueltos(NamedTuple):
    """Los argumentos con sus identificadores y, si algún nombre no está en su lista, los que sí están."""

    argumentos: dict[str, Any]
    pista: str = ""


class Referencias:
    """`listas` es la tabla del catálogo; `leer` da todas las filas de una consulta, por su id de operación."""

    def __init__(self, listas: Mapping[str, Mapping[str, Any]], leer: Callable[[str], Filas]):
        self._listas = listas
        self._leer = leer
        # Un identificador ya visto no se vuelve a buscar: cada lista cuesta una orden del backend.
        self._vistos: dict[str, set[str]] = {}

    def resolver(self, esquema: Mapping[str, Any], argumentos: Any) -> Resueltos:
        """Cambia cada nombre por su identificador. Falla si encajan varios o si ninguno encaja y el valor no vale."""
        if not isinstance(argumentos, dict):
            return Resueltos(argumentos)
        resueltos, pista = dict(argumentos), ""
        for nombre, spec in esquema.get("properties", {}).items():
            pedido = argumentos.get(nombre)
            if "refiere" not in spec or not isinstance(pedido, str) or not pedido.strip() or len(pedido) > spec.get("maxLength", 200):
                continue
            valor = self._uno(spec, nombre, pedido.strip())
            if valor is None:
                pista = self._los_que_hay(spec["refiere"])
            else:
                resueltos[nombre] = valor
        return Resueltos(resueltos, pista)

    def _uno(self, spec: Mapping[str, Any], nombre: str, pedido: str) -> str | None:
        """El identificador de lo pedido, o `None` si no está en la lista pero el valor podría valer."""
        cual = spec["refiere"]
        lista = self._listas[cual]
        if pedido in self._vistos.get(cual, ()) or lista.get("literal") and re.fullmatch(lista["literal"], pedido):
            return pedido
        filas = self._filas(cual)
        campos = (lista["id"], *lista["names"])
        encajan = encajar(pedido, filas, campos)
        if len(encajan) == 1:
            valor = encajan[0].get(lista["value"])
            if not valor:
                raise NoSeResuelve(f"Brida no sabe de qué repositorio sale «{pedido}»: pregunta a la persona cuál es y ponlo en "
                                   f"«{nombre}» como «autor/modelo»", nombre)
            return valor
        if encajan:
            varios = _valores(encajan, lista)
            raise NoSeResuelve(f"«{pedido}» puede ser más de uno. Si no está claro cuál, pregunta a la persona; después, repite la "
                               f"llamada con uno de estos en «{nombre}»: {', '.join(varios)}", nombre, varios)
        if parecen := parecidas(pedido, filas, campos):
            varios = _valores(parecen, lista)
            raise NoSeResuelve(f"No hay nada que se llame «{pedido}» tal cual. Lo más parecido: {', '.join(varios)}. Si la persona habla "
                               f"de eso, repite la llamada con ese valor en «{nombre}»; si no está claro, pregúntale", nombre, varios)
        if valor_valido(spec, pedido) or not filas:
            return None
        raise NoSeResuelve(f"«{nombre}»: no hay nada que se llame «{pedido}». {self._los_que_hay(cual)}", nombre)

    def _filas(self, cual: str) -> Filas:
        try:
            filas = self._leer(self._listas[cual]["operation"])
        except ErrorHerramienta:
            return []   # sin la lista manda el valor tal cual: lo comprueba la orden
        self._vistos[cual] = {fila[campo] for fila in filas if (campo := self._listas[cual]["value"]) in fila}
        return filas

    def _los_que_hay(self, cual: str) -> str:
        vistos = sorted(self._vistos.get(cual, ()))
        return f"Los que hay: {', '.join(vistos[:MAX_CANDIDATOS])}." if vistos else ""


def _valores(filas: Filas, lista: Mapping[str, Any]) -> tuple[str, ...]:
    """Lo que hay que mandar para decir cada una. La que no tiene ese dato va por su id: al mandarlo se explica qué falta."""
    return tuple(str(fila.get(lista["value"]) or fila[lista["id"]]) for fila in filas[:MAX_CANDIDATOS])


def _nombres(fila: Mapping[str, Any], campos: tuple[str, ...]) -> list[str]:
    return [str(fila[campo]) for campo in campos if fila.get(campo)]


def encajar(pedido: str, filas: Filas, campos: tuple[str, ...]) -> Filas:
    """Las filas que se llaman así: por su identificador, por su nombre entero o, si no, porque su nombre lleva todas las palabras
    de lo pedido. Un «autor/modelo» entero es ese o ninguno: el mismo modelo de otro autor son otros archivos."""
    for vale in (lambda nombre: nombre == pedido, lambda nombre: clave(nombre) == clave(pedido),
                 lambda nombre: "/" not in pedido and _lleva(pedido, nombre)):
        if encajan := [fila for fila in filas if any(map(vale, _nombres(fila, campos)))]:
            return encajan
    return []


def parecidas(pedido: str, filas: Filas, campos: tuple[str, ...]) -> Filas:
    """Las que solo se distinguen de lo pedido en el autor, el formato o la cuantización. Pueden ser otro modelo: nunca se da por
    hecho que son esa."""
    dicho = nombres_modelo.visible(pedido)
    return [fila for fila in filas if any(_lleva(dicho, nombre) for nombre in _nombres(fila, campos))]


def clave(texto: str) -> str:
    """Solo letras y cifras, sin tildes ni mayúsculas."""
    return "".join(_palabras(texto))


def _palabras(texto: str) -> list[str]:
    llano = "".join(c for c in unicodedata.normalize("NFD", texto.lower()) if unicodedata.category(c) != "Mn")
    return re.findall(r"[^\W_]+(?:\.\d+)*", llano)


def _lleva(pedido: str, nombre: str) -> bool:
    """«Qwen 4» y «Qwen» están en «qwen4-35b-a3b»; «Qwen3» no, aunque ahí haya un 3."""
    dichas = _unidas(_palabras(pedido))
    suyas = _palabras(nombre)
    conocidas = {*suyas, *_unidas(suyas), *(letras for palabra in suyas if len(letras := re.match(r"[^\W\d]*", palabra)[0]) >= _LETRAS)}
    return bool(dichas) and set(dichas) <= conocidas and any(len(re.sub(r"\d|\.", "", palabra)) >= _LETRAS for palabra in dichas)


def _unidas(palabras: list[str]) -> list[str]:
    """La versión pegada a su nombre: «gemma», «5», «9b» son «gemma5» y «9b»."""
    juntas: list[str] = []
    for palabra in palabras:
        if juntas and re.fullmatch(r"[\d.]+", palabra) and re.fullmatch(r"[^\W\d]{2,}", juntas[-1]):
            juntas[-1] += palabra
        else:
            juntas.append(palabra)
    return juntas
