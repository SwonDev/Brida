"""Cómo se llama un modelo en una frase para la persona: «Explora 2 30B sin censura», no lo que trae el catálogo.

El catálogo escribe el proveedor, la cuantización y, entre paréntesis, dónde corre, qué ve y su contexto. Son datos para sus
etiquetas; en un aviso solo estorban. La app hace lo mismo en `NombreVisible.swift` y el gestor de Rust en
`nombres_modelo.rs`: los tres comparten los casos de `fixtures_prueba/nombres-modelo.json`.
"""

from __future__ import annotations

import re
import unicodedata

_EXTENSIONES = (".safetensors", ".gguf", ".mlpackage", ".onnx", ".pth", ".pt", ".bin")
_FORMATOS = frozenset({"gguf", "mlx", "safetensors", "onnx", "gptq", "awq", "fp8", "fp16", "bf16", "int4", "int8", "mxfp4",
                       "mxfp8", "scaled", "convrot", "mtp"})
_SIGLAS = {"mt3": "MT3", "a3b": "A3B", "a14b": "A14B", "vl": "VL", "tts": "TTS", "t2v": "T2V", "i2v": "I2V", "ti2v": "TI2V",
           "asr": "ASR", "moe": "MoE", "lora": "LoRA", "vae": "VAE", "lm": "LM", "xl": "XL", "sd": "SD", "aio": "AIO",
           "mflux": "MFLUX"}
_CON_GUION = frozenset({"mt3", "vl", "moe"})
_ESCRITAS = {"minimax": "MiniMax", "dreamshaper": "DreamShaper",
             "embeddinggemma": "EmbeddingGemma", "yue2": "YuE2", "flux3": "Flux 3",
             "music3": "Music 3", "qwen3tts": "Qwen3 TTS", "qwen3vl": "Qwen3-VL"}
_TAL_CUAL = frozenset({"x4plus"})
_VARIANTES = frozenset({"uncensored", "instruct", "flash", "next", "mini", "xl", "base", "turbo", "chat", "thinking"})
_SIN_CENSURA = ("sin censura", "uncensored")
_DATO = re.compile(r"local|visi[oó]n|(?:mlx|gguf)(?: lossless)?|(?:hf-)?safetensors|lossless|mtp|int[0-9]{1,2}|"
                   r"b?fp?[0-9]{1,2}|[0-9]{1,2}[ -]?bits?|(?:ud-)?i?q[0-9][a-z0-9_]*|[0-9.]+ ?bpw|[0-9]+(?:[.,][0-9]+)? ?[km]", re.I)
_PARENTESIS = re.compile(r"\s*\(([^()]*)\)")
_CUANTIZACION = re.compile(r"q[0-9]+", re.I)
_PRECISION = re.compile(r"[0-9]{1,2}bits?|oq[0-9]+[a-z]?", re.I)   # `2bit`, y `oQ4e` de oMLX
_SIGUE = frozenset({"k", "m", "s", "l", "0", "1", "xl"})


def _sin_datos(grupo: re.Match) -> str:
    datos = [d.strip() for d in grupo[1].split(",") if d.strip()]
    del_catalogo = len(datos) > 1 and datos[0].lower() == "local"
    if not datos or grupo.start() == 0 or not (del_catalogo or all(map(_DATO.fullmatch, datos))):
        return grupo[0]
    return next((f" {d}" for d in datos if d.lower() in _SIN_CENSURA), "")


def _escribir(palabra: str) -> str:
    clave = palabra.lower()
    if clave in _TAL_CUAL or clave == "sin censura":
        return palabra
    if escrita := _SIGLAS.get(clave) or _ESCRITAS.get(clave):
        return escrita
    if clave in _VARIANTES:
        return clave[:1].upper() + clave[1:]
    if re.fullmatch(r"[0-9.]*[0-9][0-9.]*[bkm]", clave):
        return palabra[:-1] + palabra[-1].upper()
    if re.fullmatch(r"v[0-9]+(?:\.[0-9]+)*", clave):
        return palabra
    return palabra[:1].upper() + palabra[1:]


def _de_origen(palabra: str) -> bool:
    """`GSQ`, `RCO`: cómo se hizo la conversión. No le dice nada a la persona."""
    return bool(re.fullmatch(r"[A-Z]{2,5}", palabra)) and palabra.lower() not in _SIGLAS and palabra.lower() not in _FORMATOS


def _palabras(texto: str) -> list[str]:
    trozos = [t for t in re.split(r"[-_ ]", texto) if t]
    palabras: list[str] = []
    i = 0
    while i < len(trozos):
        clave = trozos[i].lower()
        siguiente = trozos[i + 1].lower() if i + 1 < len(trozos) else ""
        if clave in _FORMATOS or _PRECISION.fullmatch(clave) or clave == "ud" and _CUANTIZACION.fullmatch(siguiente):
            i += 1
        elif _CUANTIZACION.fullmatch(clave):
            i += 1
            while i < len(trozos) and trozos[i].lower() in _SIGUE:
                i += 1
        elif (clave, siguiente) in (("ace", "step"), ("sin", "censura")):
            palabras.append("ACE-Step" if clave == "ace" else "sin censura")
            i += 2
        else:
            palabras.append(trozos[i])
            i += 1
    while len(palabras) > 1 and _de_origen(palabras[-1]):
        palabras.pop()
    return palabras


# Lo que puede llevar un nombre además de letras y cifras. El de un modelo lo elige quien lo publica, y lo lee otro modelo.
_PUNTUACION = frozenset(" ._-+:/()[]@#&,%'~·")
TOPE = 120


def saneado(nombre: str) -> str:
    """En una línea, con letras, cifras y puntuación simple, y como mucho `TOPE` caracteres."""
    limpio = "".join(" " if c.isspace() else c for c in nombre
                     if c.isspace() or c in _PUNTUACION or unicodedata.category(c)[0] in "LMN")
    limpio = " ".join(limpio.split())
    return limpio if len(limpio) <= TOPE else limpio[:TOPE - 1] + "…"


def visible(nombre: str) -> str:
    """El nombre con el que se habla de un modelo, a partir del que trae el catálogo o de su identificador."""
    completo = saneado(nombre)
    texto = completo.rsplit("/", 1)[-1]
    extension = next((e for e in _EXTENSIONES if texto.lower().endswith(e)), "")
    dicho, anterior = "", ""
    for palabra in _palabras(_PARENTESIS.sub(_sin_datos, texto[: len(texto) - len(extension)])):
        guion = palabra.lower() in _CON_GUION or (re.fullmatch(r"a[0-9]+b", palabra.lower())
                                                  and re.fullmatch(r"[0-9]+(?:\.[0-9]+)?b", anterior.lower()))
        dicho += ("" if not dicho else "-" if guion else " ") + _escribir(palabra)
        anterior = palabra
    return dicho or completo
