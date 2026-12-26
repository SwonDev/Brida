"""El motivo por el que un modelo no se enciende, en el idioma de la persona.

Los gestores arrancan con launchd, sin el idioma de la app, y por dentro explican sus rechazos en español y con los
identificadores de los modelos: así quedan en los registros y en `cargas.json`. Aquí se dicen enteros en el otro idioma, con
sus cifras y con el nombre visible de cada modelo. El gestor lo hace una vez, al contestar (`para_la_persona`): lo lee
igual quien usa el chat, un harness o la API. `servidor/motivo.rs` hace lo mismo.
"""
from __future__ import annotations

import re
from collections.abc import Callable

from . import idioma, idioma_frases

# El gestor pone delante el motor que probó («mlx-vlm: «modelo» trae…») y une los intentos con « · »: aquí no ayuda, y lo que
# impide encenderlo es lo que falló en el último.
_MOTOR_DELANTE = re.compile(r"^[\w ().+-]{1,60}: (?=«)")
# Un motivo de memoria que el catálogo no conoce se dice al menos con el aviso común. No poder medirla no es que falte.
_DE_MEMORIA = re.compile(r"no caben? |límite seguro|no liberó su memoria|se libere memoria")
# Rutas, órdenes y piezas de Brida que la persona no conoce.
_INTERNO = re.compile(r"(?:^|[\s(«:])~?/\w|\blaunch(?:ctl|d)\b|\bkickstart\b|vm_stat|pesos_gib|\bbackend\b|arrancar el motor: |en el motor y responde")
_FINALES = (".", "!", "?", "。", "！", "？")
_CITADO = re.compile(r"[«“]([^«»“”]+)[»”]")
# Lo que delata que un texto sigue en español; lo que va citado es un nombre.
_EN_ESPANOL = re.compile(r"\b(?:el|la|los|las|del|que|un|una|está|para|con|pero|por|cabe|caben)\b")
_CHINO = re.compile(r"[\u4e00-\u9fff]")


def _decir(motivo: str, codigo: str) -> str | None:
    """`motivo` entero en `codigo`, sin el motor que se probó; None si no se sabe decir. Uno que ya venía en ese idioma se
    queda como está."""
    motivo = _MOTOR_DELANTE.sub("", motivo.rsplit(" · ", 1)[-1].strip())
    if codigo == "es" or (dicho := idioma_frases.conocida(motivo, codigo)) is not None:
        return motivo if codigo == "es" else dicho
    if _EN_ESPANOL.search(_CITADO.sub("", motivo)) or codigo == "zh-Hans" and not _CHINO.search(motivo):
        return None
    return motivo


def _rematado(dicho: str, codigo: str) -> str:
    """Con la inicial en mayúscula y su punto final."""
    final = "" if dicho.endswith(_FINALES) else "。" if codigo == "zh-Hans" else "."
    marca = any(letra.isupper() for letra in dicho.split(" ", 1)[0][1:])   # «macOS» empieza por minúscula
    return (dicho if marca else dicho[:1].upper() + dicho[1:]) + final


def con_nombres(texto: str, nombre_de: Callable[[str], str | None]) -> str:
    """`texto` con el nombre visible de cada modelo que va citado por su identificador."""
    return _CITADO.sub(lambda m: m[0].replace(m[1], nombre_de(m[1]) or m[1]), texto)


def para_la_persona(motivo: str, ident: str, nombre_de: Callable[[str], str | None]) -> str:
    """Lo que lee quien pidió `ident` y no lo tuvo. Un motivo que no se sabe decir en su idioma, o que
    nombra rutas u órdenes, se resume: entero queda en el registro."""
    codigo = idioma.de_la_persona()
    if motivo and not _INTERNO.search(motivo) and (dicho := _decir(motivo, codigo)) is not None:
        return _rematado(con_nombres(dicho, nombre_de), codigo)
    if _DE_MEMORIA.search(motivo):
        return idioma.texto("chat_no_cabe", codigo=codigo)
    return idioma.texto("texto_no_encendio", codigo=codigo, nombre=nombre_de(ident) or ident)


def traducir(motivo: str, ident: str, nombre: str, codigo: str) -> str | None:
    """`motivo`, que está en español, en `codigo` y con el nombre visible del modelo; None si no se sabe decir."""
    dicho = _decir(motivo, codigo)
    if dicho is None:
        return idioma.texto("chat_no_cabe", codigo=codigo) if _DE_MEMORIA.search(motivo) else None
    for citado in (f"«{ident}»", f"“{ident}”", ident):
        dicho = dicho.replace(citado, nombre)
    if codigo == "zh-Hans":   # un nombre va separado de los caracteres chinos
        dicho = re.sub(rf"(?<=[\u4e00-\u9fff])(?={re.escape(nombre)})|(?<={re.escape(nombre)})(?=[\u4e00-\u9fff])", " ", dicho)
    return _rematado(dicho, codigo)
