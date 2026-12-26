"""Deducción del control de razonamiento y del muestreo a partir de la plantilla de chat y `generation_config.json`.

El gestor no inventa nada: lee qué variable de Jinja gobierna el razonamiento (`enable_thinking`,
`reasoning_effort`…) y qué valores literales acepta la plantilla, y construye el mismo mapa `razonamiento_plantilla`
que ya usan los overrides (sensenova y qwen3.8 con `enable_thinking`; inkling y hy4 con `reasoning_effort`).
Solo biblioteca estándar; no ejecuta la plantilla, solo la analiza como texto.
"""
from __future__ import annotations

import math
import re

_ABRE = re.compile(r"\{[#%{]")
_CIERRA = {"{#": "#}", "{%": "%}", "{{": "}}"}
_COMILLA = re.compile("[\"']")
_HASTA_SU_COMILLA = {'"': re.compile(r'(?:[^"\\]|\\.)*+"', re.S), "'": re.compile(r"(?:[^'\\]|\\.)*+'", re.S)}

NIVELES = ["off", "none", "minimal", "low", "medium", "high", "xhigh", "max"]
_RANGO_NIVEL = {"off": 0, "none": 0, "no_think": 0, "nothink": 0, "no-think": 0, "minimal": 1, "low": 2, "medium": 3,
                "mid": 3, "high": 4, "xhigh": 5, "x-high": 5, "max": 6, "maximum": 6}
_PREFERENCIA_CERO = ["none", "no_think", "off", "nothink", "no-think"]
_BOOLEANOS = ("enable_thinking", "thinking", "enable_reasoning")
_MAPA_BOOLEANO = {"off": False, "none": False, "minimal": False, "low": True, "medium": True, "high": True,
                  "xhigh": True, "max": True}
# Si la plantilla usa `reasoning_effort` pero no lista literales (p. ej. los pasa tal cual al texto del sistema),
# se asume la escala estándar low/medium/high.
_MAPA_ESCALA_ESTANDAR = {"off": "low", "none": "low", "minimal": "low", "low": "low", "medium": "medium",
                         "high": "high", "xhigh": "high", "max": "high"}
_NOMBRE_CONTROL = re.compile(r"think|reason|effort|budget", re.I)


def _sentencias(plantilla: str) -> list[str]:
    """Lo que hay dentro de cada `{% … %}` y `{{ … }}`: ni el texto fijo de la plantilla ni sus comentarios cuentan."""
    trozos, pos, sin_cierre = [], 0, set()
    while abre := _ABRE.search(plantilla, pos):
        marca, pos = abre.group(), abre.end()
        if marca in sin_cierre:   # ya se buscó hasta el final: repetirlo con cada una costaría el cuadrado
            continue
        fin = plantilla.find(_CIERRA[marca], pos)
        if fin < 0:
            sin_cierre.add(marca)
            continue
        if marca != "{#":
            trozos.append(plantilla[pos:fin].removeprefix("-").removesuffix("-"))
        pos = fin + 2
    return trozos


def _codigo(plantilla: str) -> str:
    return "\n".join(_sentencias(plantilla))


def _separar_literales(codigo: str) -> tuple[str, list[str]]:
    """El código con cada texto entrecomillado vacío (`""`) y, aparte, esos textos sin sus comillas."""
    trozos, literales, copiado, pos, sin_cierre = [], [], 0, 0, set()
    while abre := _COMILLA.search(codigo, pos):
        comilla, pos = abre.group(), abre.end()
        if comilla in sin_cierre:   # como en `_sentencias`: las que quedan tampoco se cierran
            continue
        if not (cierra := _HASTA_SU_COMILLA[comilla].match(codigo, pos)):
            sin_cierre.add(comilla)
            continue
        literales.append(codigo[pos:cierra.end() - 1])
        trozos += (codigo[copiado:abre.start()], '""')
        copiado = pos = cierra.end()
    return "".join(trozos) + codigo[copiado:], literales


def _usa(codigo_sin_literales: str, nombre: str, permitir_atributo: bool = True) -> bool:
    previo = r"(?<!\w)" if permitir_atributo else r"(?<![\w.])"
    return re.search(previo + re.escape(nombre) + r"(?!\w)", codigo_sin_literales) is not None


def razonamiento_plantilla(chat_template: str) -> dict | None:
    """`{"clave", "mapa"}` si la plantilla tiene un control de razonamiento reconocible; si no, None.

    - `reasoning_effort`: el mapa lleva los valores literales con los que la plantilla compara el esfuerzo (o su
      mapa interno); los niveles que faltan se asignan al más cercano disponible (en empate, al de más
      razonamiento). Si la plantilla solo reenvía el valor al texto (gpt-oss: `Reasoning: {{ reasoning_effort }}`,
      con «medium» como único literal por defecto) se usa la escala estándar low/medium/high.
    - `enable_thinking`, `thinking` o `enable_reasoning`: booleano (off/none/minimal → False, el resto → True)."""
    if not isinstance(chat_template, str) or not chat_template.strip():
        return None
    limpio, _ = _separar_literales(_codigo(chat_template))
    if _usa(limpio, "reasoning_effort"):
        literales = _niveles_literales(chat_template)
        if len(literales) < 2:                  # un solo literal es el valor por defecto, no un conjunto cerrado
            return {"clave": "reasoning_effort", "mapa": dict(_MAPA_ESCALA_ESTANDAR)}
        return {"clave": "reasoning_effort", "mapa": {n: _mas_cercano(n, literales) for n in NIVELES}}
    for clave in _BOOLEANOS:
        if _usa(limpio, clave, permitir_atributo=clave != "thinking"):
            return {"clave": clave, "mapa": dict(_MAPA_BOOLEANO)}
    return None


def sin_razonar(control: dict | None) -> dict:
    """Los campos de la petición que apagan el razonamiento de un modelo con ese `razonamiento_plantilla`."""
    clave = (control or {}).get("clave")
    if clave is None:
        return {}
    return {clave: "none" if clave == "reasoning_effort" else False}


def _niveles_literales(plantilla: str) -> list[str]:
    """Niveles literales (`low`, `high`, `no_think`…) que la plantilla relaciona con el esfuerzo de razonamiento:
    los de las sentencias que nombran `reasoning_effort` y los de un mapa o lista con ≥3 niveles cuyo código habla
    de esfuerzo/razonamiento (p. ej. `effort_map`). Un `tool_choice == 'none'` suelto no cuenta."""
    encontrados: list[str] = []
    for segmento in _sentencias(plantilla):
        limpio, literales = _separar_literales(segmento)
        niveles = [literal for literal in literales if literal.lower() in _RANGO_NIVEL]
        if _usa(limpio, "reasoning_effort") or (len(set(niveles)) >= 3 and re.search(r"effort|reason|think", limpio, re.I)):
            for valor in niveles:
                if valor not in encontrados:
                    encontrados.append(valor)
    return encontrados


def _mas_cercano(nivel: str, literales: list[str]) -> str:
    for valor in literales:
        if valor.lower() == nivel:
            return valor
    rango = _RANGO_NIVEL[nivel]

    def clave(valor: str):
        r = _RANGO_NIVEL[valor.lower()]
        cero = _PREFERENCIA_CERO.index(valor.lower()) if valor.lower() in _PREFERENCIA_CERO else 99
        return (abs(r - rango), -r, cero)
    return min(literales, key=clave)


def controles_desconocidos(chat_template: str) -> list[str]:
    """Variables externas de la plantilla que parecen controles de razonamiento (nombres con think/reason/effort/
    budget) y que `razonamiento_plantilla` no reconoce, para que otro módulo consulte a un modelo local.

    Se excluyen los atributos (`message.reasoning_content`) y las variables que la plantilla solo asigna ella misma
    (`{% set x = … %}`, bucles, `namespace`); se conservan las que comprueba con `is defined`."""
    if not isinstance(chat_template, str) or not chat_template.strip():
        return []
    limpio, _ = _separar_literales(_codigo(chat_template))
    reconocidos = set(_BOOLEANOS) | {"reasoning_effort"}
    asignadas = set(re.findall(r"\bset\s+([A-Za-z_]\w*)\s*=", limpio))
    for m in re.finditer(r"\bfor\s+([A-Za-z_]\w*)(?:\s*,\s*([A-Za-z_]\w*))?\s+in\b", limpio):
        asignadas.update(n for n in m.groups() if n)
    asignadas |= set(re.findall(r"\bmacro\s+([A-Za-z_]\w*)", limpio))
    asignadas |= set(re.findall(r"\bnamespace\(\s*([A-Za-z_]\w*)", limpio))
    definidas = set(re.findall(r"(?<!\w)([A-Za-z_]\w*)\s+is\s+(?:not\s+)?defined", limpio))
    encontradas: dict[str, None] = {}
    for m in re.finditer(r"(?<![\w.])([A-Za-z_]\w*)", limpio):
        nombre = m.group(1)
        if (_NOMBRE_CONTROL.search(nombre) and nombre not in reconocidos and nombre not in encontradas
                and (nombre in definidas or nombre not in asignadas)):
            # `ns.reasoning`: el atributo de un namespace tampoco es un control; el nombre base ya queda fuera.
            encontradas[nombre] = None
    return list(encontradas)


def _numero(valor) -> bool:
    return isinstance(valor, (int, float)) and not isinstance(valor, bool) and math.isfinite(valor)


_CLAVES_GGUF = {"general.sampling.temp": "temperature", "general.sampling.top_p": "top_p",
                "general.sampling.top_k": "top_k", "general.sampling.min_p": "min_p",
                "general.sampling.penalty_repeat": "repetition_penalty"}


def muestreo_gguf(meta: dict) -> dict:
    """Muestreo recomendado incrustado en la cabecera GGUF (`general.sampling.*`), con las mismas reglas que `muestreo`."""
    if not isinstance(meta, dict):
        return {}
    crudo = {nuestro: round(meta[suyo], 6) if isinstance(meta[suyo], float) else meta[suyo]
             for suyo, nuestro in _CLAVES_GGUF.items() if suyo in meta}
    return muestreo(crudo)


def muestreo(generation_config: dict) -> dict:
    """temperature, top_p, top_k, min_p y repetition_penalty de `generation_config.json`, si están y son válidos.

    `top_k <= 0` (p. ej. -1 en Hy4) significa «desactivado» y se omite, como en los overrides actuales."""
    if not isinstance(generation_config, dict):
        return {}
    salida: dict = {}
    for clave in ("temperature", "top_p", "top_k", "min_p", "repetition_penalty"):
        valor = generation_config.get(clave)
        if not _numero(valor):
            continue
        if clave == "top_k":
            if valor <= 0:
                continue
            valor = int(valor)
        elif clave == "temperature" and valor < 0:
            continue
        elif clave in ("top_p", "min_p") and not 0 <= valor <= 1:
            continue
        elif clave == "repetition_penalty" and valor <= 0:
            continue
        salida[clave] = valor
    return salida
