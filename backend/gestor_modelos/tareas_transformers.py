"""Las tareas que Brida ejecuta con Transformers: qué recibe y qué devuelve cada una, y cómo se reconoce en disco.

La modalidad de cada tarea sigue saliendo de `hf_tareas.TAREAS_HF`; aquí solo está lo que hace falta para ejecutarla.
"""
from __future__ import annotations

import os
import re

from . import util
from .hf_tareas import TAREAS_HF

MOTOR = "transformers"
MAX_TEXTO = 20_000
MAX_IMAGEN = 32 << 20
MAX_AUDIO = 64 << 20
IMAGENES = ("image/png", "image/jpeg", "image/webp")
AUDIOS = ("audio/wav", "audio/flac", "audio/mpeg")


def _entrada(nombre: str, tipo: str, maximo: int, formatos: tuple[str, ...] = (), obligatoria: bool = True) -> dict:
    return {"nombre": nombre, "tipo": tipo, "obligatoria": obligatoria, "maximo": maximo, "formatos": list(formatos)}


TEXTO = _entrada("texto", "texto", MAX_TEXTO)
CONTEXTO = _entrada("contexto", "texto", MAX_TEXTO)
ETIQUETAS = _entrada("etiquetas", "lista_textos", 40)
IMAGEN = _entrada("imagen", "imagen", MAX_IMAGEN, IMAGENES)
AUDIO = _entrada("audio", "audio", MAX_AUDIO, AUDIOS)

# tarea: (entradas, tipo de resultado)
TAREAS = {
    "text-classification": ((TEXTO,), "etiquetas"),
    "token-classification": ((TEXTO,), "entidades"),
    "fill-mask": ((TEXTO,), "etiquetas"),
    "zero-shot-classification": ((TEXTO, ETIQUETAS), "etiquetas"),
    "question-answering": ((TEXTO, CONTEXTO), "texto"),
    "summarization": ((TEXTO,), "texto"),
    "translation": ((TEXTO,), "texto"),
    "text2text-generation": ((TEXTO,), "texto"),
    "text-generation": ((TEXTO,), "texto"),
    "feature-extraction": ((TEXTO,), "vector"),
    "sentence-similarity": ((TEXTO,), "vector"),
    "image-classification": ((IMAGEN,), "etiquetas"),
    "zero-shot-image-classification": ((IMAGEN, ETIQUETAS), "etiquetas"),
    "object-detection": ((IMAGEN,), "regiones"),
    "zero-shot-object-detection": ((IMAGEN, ETIQUETAS), "regiones"),
    "image-segmentation": ((IMAGEN,), "imagen"),
    "depth-estimation": ((IMAGEN,), "imagen"),
    "image-to-text": ((IMAGEN,), "texto"),
    "image-feature-extraction": ((IMAGEN,), "vector"),
    "audio-classification": ((AUDIO,), "etiquetas"),
    "automatic-speech-recognition": ((AUDIO,), "texto"),
    "text-to-speech": ((TEXTO,), "audio"),
    "text-to-audio": ((TEXTO,), "audio"),
}

# La arquitectura solo decide cuando la ficha del modelo no declara la tarea.
_POR_ARQUITECTURA = (
    ("ForSequenceClassification", "text-classification"),
    ("ForTokenClassification", "token-classification"),
    ("ForMaskedLM", "fill-mask"),
    ("ForQuestionAnswering", "question-answering"),
    ("ForImageClassification", "image-classification"),
    ("ForObjectDetection", "object-detection"),
    ("ForSemanticSegmentation", "image-segmentation"),
    ("ForInstanceSegmentation", "image-segmentation"),
    ("ForUniversalSegmentation", "image-segmentation"),
    ("ForDepthEstimation", "depth-estimation"),
    ("ForAudioClassification", "audio-classification"),
    ("ForCTC", "automatic-speech-recognition"),
    ("ForSpeechSeq2Seq", "automatic-speech-recognition"),
    ("ForCausalLM", "text-generation"),
    ("LMHeadModel", "text-generation"),
)


def ficha(carpeta: str) -> dict:
    """`{"tarea", "licencia"}` de la cabecera del README, sin red. Lo que no declare queda en None."""
    try:
        with open(os.path.join(carpeta, "README.md"), encoding="utf-8", errors="replace") as f:
            texto = f.read(64 << 10)
    except OSError:
        texto = ""
    cabecera = re.match(r"---[^\S\n]*\n(.*?)\n---[^\S\n]*(?:\n|\Z)", texto, re.S)
    campos = dict(re.findall(r"^(pipeline_tag|license)\s*:\s*[\"']?([A-Za-z0-9._-]{1,80})[\"']?\s*$",
                             cabecera.group(1) if cabecera else "", re.M))
    return {"tarea": campos.get("pipeline_tag"), "licencia": campos.get("license")}


def tarea_de(carpeta: str) -> str | None:
    """La tarea que declara la ficha del modelo o, si no la declara, la de su arquitectura. None si no se sabe."""
    declarada = ficha(carpeta)["tarea"]
    if declarada in TAREAS_HF:
        return declarada
    config = util.leer_json(os.path.join(carpeta, "config.json"), None)
    config = config if isinstance(config, dict) else {}
    declaradas = config.get("architectures")
    arquitecturas = [a for a in declaradas if isinstance(a, str)] if isinstance(declaradas, list) else []
    return next((tarea for final, tarea in _POR_ARQUITECTURA for a in arquitecturas if a.endswith(final)), None)
