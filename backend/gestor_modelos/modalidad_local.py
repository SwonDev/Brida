"""De qué tipo es cada modelo que hay en el disco, para el mapa de Almacenamiento y el Inventario.

Lo que declara el catálogo o la función de Brida que lo usa manda sobre lo que diga su ficha: SherryOmni se publica como «varios
tipos», pero aquí es la voz del Asistente. Lo que acompaña a un modelo (el borrador que lo acelera, lo que le da la visión)
cuenta con él. Sin nada de eso, lo dicen su ficha y su configuración o la cabecera de sus pesos. Lo que ni así se sabe se queda
sin tipo, y se dice qué es.
"""
from __future__ import annotations

import os
import re

from . import artefactos, autoaprovision_catalogo, funciones_brida, hf_tareas, idioma, tareas_transformers, util

_BUSCAN = ("bert", "nomic-bert", "jina-bert", "gemma-embedding", "t5encoder")   # arquitecturas de GGUF que solo buscan
_OYEN = ("whisper", "ggml")
_CAMPOS = (("vision_config", "multimodal"), ("audio_config", "audio"))
_DE_VOZ = re.compile(r"TextToSpeech|TTS|SpeechSeq2Seq|ForCTC|Whisper|A(?:SR|sr)")
# Lo que hace cada modelo que ofrece Brida → su tipo. Los de ComfyUI son archivos sueltos y no lo dicen ellos.
_POR_USO = {"imagen": "imagen", "video": "video", "musica": "musica", "3d": "3d", "tts": "audio_voz", "clonacion": "audio_voz",
            "stt": "audio_voz", "embeddings": "embeddings"}


def _de_config(carpeta: str) -> str | None:
    config = util.leer_json(os.path.join(carpeta, "config.json"), None)
    if not isinstance(config, dict):
        return None
    if any(_DE_VOZ.search(str(clase)) for clase in config.get("architectures") or []):
        return "audio_voz"
    return next((tipo for campo, tipo in _CAMPOS if isinstance(config.get(campo), dict)), None)


def _de_los_que_ofrece(repo: str) -> str | None:
    return next((_POR_USO.get(c["modalidades"][0]) for c in autoaprovision_catalogo.cargar()["candidatos"]
                 if c["fuente"]["repo"].lower() == repo.lower()), None)


def _de_gguf(carpeta: str, nombres: list[str]) -> str | None:
    principales = [n for n in nombres if n.lower().endswith(".gguf")]
    for n in principales:
        cabeza = artefactos.cabecera_gguf(os.path.realpath(os.path.join(carpeta, n)))
        arquitectura = str(cabeza.get("general.architecture") or "").lower()
        if arquitectura and arquitectura != "clip" and cabeza.get("general.type") in (None, "model"):
            return "embeddings" if arquitectura in _BUSCAN else "audio_voz" if arquitectura in _OYEN else "texto"
    return None


def de_carpeta(carpeta: str) -> str | None:
    """La de un modelo por sus propios archivos: su ficha, su configuración y sus pesos. Sin red."""
    try:
        nombres = sorted(os.listdir(carpeta))
    except OSError:
        return None
    tarea = tareas_transformers.tarea_de(carpeta)
    declarada = (hf_tareas.TAREAS_HF.get(tarea) or {}).get("modalidad") if tarea else None
    if "model_index.json" in nombres and declarada is None:
        return "imagen"
    propia = _de_config(carpeta)
    if declarada == "audio" and propia == "audio_voz":
        return propia   # la tarea dice que suena; la arquitectura, que es habla
    return declarada or propia or _de_gguf(carpeta, nombres)


def de_repositorio(repo: str, carpetas: list[str], *, suyos: list[str] = (), rol: str | None = None) -> str | None:
    """La de un repositorio de la caché. `suyos`: las de los modelos del catálogo que lo usan. `rol`: qué es (`artefactos`)."""
    if suyos:
        return suyos[0]
    declarada, de_pieza = funciones_brida.modalidad(repo)
    propia = declarada or next((m for c in carpetas if (m := de_carpeta(c))), None) or _de_los_que_ofrece(repo) or de_pieza
    if propia:
        return propia
    # Un borrador solo acelera texto, y lo que da la visión, un modelo que además lee.
    return {"draft": "texto", "mmproj": "multimodal"}.get(rol or "")


def que_es(carpetas: list[str]) -> str:
    """Lo que se sabe de un modelo sin tipo, para no dejarlo en «sin clasificar» a secas."""
    for carpeta in carpetas:
        config = util.leer_json(os.path.join(carpeta, "config.json"), None)
        config = config if isinstance(config, dict) else {}
        clases = config.get("architectures")
        dice = next((str(x) for x in (clases[0] if isinstance(clases, list) and clases else None, config.get("model_type")) if x), None)
        if dice:
            return idioma.texto("sin_tipo_arquitectura", arquitectura=dice[:60])
    return idioma.texto("sin_tipo_archivos")
