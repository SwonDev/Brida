"""Texto que ha escrito otra gente, antes de dárselo a un modelo.

Una plantilla de chat separa los turnos con marcas que el tokenizador reconoce dentro de cualquier texto:
`<|im_start|>`, `<start_of_turn>`, `[INST]`, `</s>`… Si una página o un documento las lleva, el modelo lee lo que
sigue como un mensaje de sistema. Aquí pierden su forma y siguen siendo legibles.

El servidor de herramientas (`App/mcp/brida_mcp`) usa este mismo archivo por un enlace: por eso no importa nada de
Brida. La regla está también en `MarcasDeTurno` (app) y en `mcp/brida/saneado.rs`: si cambia una, cambian las tres.
Cada carácter se cambia por otro, así que el texto no crece ni se mueve.

Al ampliarla, cada marca va tal cual la escribe su tokenizador, con sus mayúsculas: `Vec<S>`, `<Tooltip>` o `[args]`
son código. Y nada que se pueda repartir de varias formas (`\\w+_of_\\w+`): el tiempo crece con el cuadrado del texto.
"""
from __future__ import annotations

import re

_REGLAS = tuple((re.compile(marca), forma) for marca, forma in (
    (r"<(/?[|｜][^\s<>][^<>\n]*)>", r"‹\1›"),
    (r"<(/?\w+[|｜])>", r"‹\1›"),
    (r"<(</?SYS>|/?(?:s|think|thinking|tool_\w+|function_call|seed:\w+|minimax:\w+)"
     r"|bos|eos|pad|unk|mask|cls|sep|(?:function|parameter)=[^<>\n]*|(?:start|end|begin)_of_\w+"
     r"|(?:image|audio|video)_soft_token|tts_\w+|SPECIAL_\d+|unused\d+|extra_id_\d+|reserved_\w+)>", r"‹\1›"),
    (r"\[(/?(?:INST|SYSTEM_PROMPT|AVAILABLE_TOOLS|TOOL_CALLS|TOOL_CONTENT|TOOL_RESULTS|ARGS|CALL_ID|THINK"
     r"|MODEL_SETTINGS|PREFIX|MIDDLE|SUFFIX|AUDIO|BEGIN_AUDIO|TRANSCRIBE|IMG|IMG_BREAK|IMG_END|[gs]?MASK|CLS|SEP|PAD"
     r"|UNK|BOS|EOS|@BOS@|unused\d+|toxicity=\d))\]", r"(\1)"),
    # MiniMax: `]~b]` abre un turno, `[e~[` lo cierra. Se cambian los dos corchetes, que una marca comparte con otra.
    (r"\](~b)\]", r")\1)"),
    (r"\](~!b|![pd]~)\[", r")\1("),
    (r"\[(e~)\[", r"(\1("),
    (r"\]<\]([^\[\]<>\n]*)\[>\[", r"]‹]\1[›["),
))


def sin_marcas_de_turno(texto: str) -> str:
    for marca, forma in _REGLAS:
        texto = marca.sub(forma, texto)
    return texto


def sin_etiquetas(texto: str) -> str:
    """Más estricta, para lo que no necesita conservar su código: tampoco queda ningún `<` ni `>`."""
    return sin_marcas_de_turno(texto).replace("<", "‹").replace(">", "›")
