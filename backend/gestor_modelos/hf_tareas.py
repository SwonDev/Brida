"""Taxonomía única de tareas Hub: modalidad visible y familia de clasificación local."""
from __future__ import annotations

import re
import logging


_registro = logging.getLogger(__name__)
MAX_CONSULTAS_BASE_HF = 7


# Códigos ISO 639-1: entre las etiquetas de un repositorio van sueltos, junto a otras cortas que no son idiomas («moe», «mlx»).
_IDIOMAS = frozenset((
    "aa ab ae af ak am an ar as av ay az ba be bg bh bi bm bn bo br bs ca ce ch co cr cs cu cv cy da de "
    "dv dz ee el en eo es et eu fa ff fi fj fo fr fy ga gd gl gn gu gv ha he hi ho hr ht hu hy hz ia id "
    "ie ig ii ik io is it iu ja jv ka kg ki kj kk kl km kn ko kr ks ku kv kw ky la lb lg li ln lo lt lu "
    "lv mg mh mi mk ml mn mr ms mt my na nb nd ne ng nl nn no nr nv ny oc oj om or os pa pi pl ps pt qu "
    "rm rn ro ru rw sa sc sd se sg si sk sl sm sn so sq sr ss st su sv sw ta te tg th ti tk tl tn to tr "
    "ts tt tw ty ug uk ur uz ve vi vo wa wo xh yi yo za zh zu"
).split()) | {"multilingual"}
_IDIOMA_DE_TRES = {"eng": "en", "spa": "es", "zho": "zh", "chi": "zh", "cmn": "zh"}
# A las demás se les habla poco o nada: el idioma de quien las usa no decide.
MODALIDADES_CON_IDIOMA = frozenset({"texto", "multimodal", "audio_voz"})


def idiomas_declarados(tags) -> list[str]:
    """Los idiomas que el autor de un repositorio dice que habla su modelo, sin región. Vacío si no dice ninguno."""
    idiomas = []
    for tag in tags or []:
        codigo = str(tag).split("-", 1)[0]
        codigo = _IDIOMA_DE_TRES.get(codigo, codigo)
        if codigo in _IDIOMAS and re.fullmatch(r"[a-z]+(-[A-Z]{2}|-[A-Z][a-z]{3})?", str(tag)) and codigo not in idiomas:
            idiomas.append(codigo)
    return idiomas


def _tarea(modalidad: str, familia: str, subtipo: str | None = None) -> dict:
    return {"modalidad": modalidad, "familia": familia, "subtipo": subtipo}


# Tareas publicadas en https://huggingface.co/tasks (snapshot), más alias que siguen
# apareciendo en repositorios Hub anteriores.
TAREAS_HF = {
    "any-to-any": _tarea("multimodal", "chat"),
    "audio-text-to-text": _tarea("audio", "audio", "audio-text-to-text"),
    "document-question-answering": _tarea("multimodal", "other"),
    "visual-document-retrieval": _tarea("multimodal", "other"),
    "image-text-to-text": _tarea("multimodal", "chat"),
    "image-text-to-image": _tarea("imagen", "image"),
    "image-text-to-video": _tarea("video", "video"),
    "video-text-to-text": _tarea("multimodal", "chat"),
    "visual-question-answering": _tarea("multimodal", "chat"),
    "feature-extraction": _tarea("embeddings", "embeddings"),
    "fill-mask": _tarea("texto", "other"),
    "question-answering": _tarea("texto", "other"),
    "sentence-similarity": _tarea("embeddings", "embeddings"),
    "summarization": _tarea("texto", "other"),
    "table-question-answering": _tarea("texto", "other"),
    "text-classification": _tarea("decision", "other"),
    "text-generation": _tarea("texto", "chat"),
    "text-ranking": _tarea("embeddings", "embeddings", "reranker"),
    "token-classification": _tarea("texto", "other"),
    "translation": _tarea("texto", "other"),
    "zero-shot-classification": _tarea("decision", "other"),
    "depth-estimation": _tarea("imagen", "image"),
    "image-classification": _tarea("imagen", "image"),
    "image-feature-extraction": _tarea("imagen", "image"),
    "image-segmentation": _tarea("imagen", "image"),
    "image-to-image": _tarea("imagen", "image"),
    "image-to-text": _tarea("multimodal", "other"),
    "image-to-video": _tarea("video", "video"),
    "keypoint-detection": _tarea("imagen", "image"),
    "mask-generation": _tarea("imagen", "image"),
    "object-detection": _tarea("imagen", "image"),
    "video-classification": _tarea("video", "video"),
    "text-to-image": _tarea("imagen", "image"),
    "text-to-video": _tarea("video", "video"),
    "unconditional-image-generation": _tarea("imagen", "image"),
    "video-to-video": _tarea("video", "video"),
    "zero-shot-image-classification": _tarea("imagen", "image"),
    "zero-shot-object-detection": _tarea("imagen", "image"),
    "text-to-3d": _tarea("3d", "other"),
    "image-to-3d": _tarea("3d", "other"),
    "audio-classification": _tarea("audio", "audio", "audio-classification"),
    "audio-to-audio": _tarea("audio", "audio", "audio-to-audio"),
    "automatic-speech-recognition": _tarea("audio", "audio", "transcripcion"),
    "text-to-speech": _tarea("audio_voz", "audio", "voz"),
    "tabular-classification": _tarea("otro", "other"),
    "tabular-regression": _tarea("otro", "other"),
    "reinforcement-learning": _tarea("otro", "other"),
    # Compatibilidad de datos Hub históricos y tareas integradas fuera del índice.
    "text2text-generation": _tarea("texto", "other"),
    "text-to-audio": _tarea("audio", "audio", "text-to-audio"),
    "text-embeddings-inference": _tarea("embeddings", "embeddings"),
    "voice-activity-detection": _tarea("audio", "audio", "audio"),
}

_AUDIO = {
    "separation": {"separation", "source-separation", "audio-separation", "music-separation", "stem-separation"},
    "enhancement": {"enhancement", "speech-enhancement", "audio-enhancement", "noise-reduction", "denoising"},
    "effects": {"effects", "audio-effects", "sound-effects", "foley"},
    "transcripcion": {"transcription", "transcribe", "asr", "speech-to-text", "automatic-speech-recognition", "whisper"},
    "musica": {"music", "music-generation", "text-to-music", "musicgen", "music3"},
    "voz": {"voice", "speech", "text-to-speech", "tts", "voice-generation"},
}
_VECTOR = re.compile(
    r"(?:image\s*(?:-|\s)?to\s*(?:-|\s)?svg|images?\s+(?:as|into|to)\s+(?:[\w-]+\s+){0,6}svg|"
    r"svg\s+(?:conversion|generation|drawing)|"
    r"(?:vectori[sz]|trace|redraw)[\w ,;:-]{0,80}svg)", re.I
)
_ETIQUETAS_3D = frozenset({"3d", "mesh", "gaussian-splatting", "3d-generation", "nerf", "point-cloud",
                           "text-to-3d", "image-to-3d", "trellis", "hunyuan3d"})


def modelos_base(datos: dict) -> list[str]:
    """Normaliza los repos base declarados por la ficha y las etiquetas del Hub."""
    if not isinstance(datos, dict):
        return []
    card = datos.get("cardData")
    card = card if isinstance(card, dict) else {}
    crudo = card.get("base_model") or card.get("baseModel")
    candidatos = [crudo] if isinstance(crudo, str) else list(crudo) if isinstance(crudo, list) else []
    for clave in ("baseModels", "base_models"):
        expandido = datos.get(clave)
        candidatos += list(expandido) if isinstance(expandido, list) else []
    candidatos += [tag.rsplit(":", 1)[-1] for tag in _lista(datos.get("tags")) if tag.startswith("base_model:")]
    repo = str(datos.get("id") or datos.get("repo") or "")
    bases = []
    for valor in candidatos:
        if isinstance(valor, dict):
            valor = valor.get("id") or valor.get("repo") or valor.get("model")
        if (isinstance(valor, str) and re.fullmatch(
                r"[A-Za-z0-9][A-Za-z0-9._-]{0,95}/[A-Za-z0-9][A-Za-z0-9._-]{0,95}", valor)
                and valor != repo and valor not in bases):
            bases.append(valor)
    return bases[:8]


def tarea_base_hf(info: dict, consultar, limite: int = MAX_CONSULTAS_BASE_HF) -> str | None:
    """Consulta bases hasta hallar una tarea publicada, con tope y errores saneados."""
    if not isinstance(info, dict) or info.get("pipeline_tag") in TAREAS_HF:
        return None
    limite = limite if isinstance(limite, int) and not isinstance(limite, bool) else MAX_CONSULTAS_BASE_HF
    for repo in modelos_base(info)[:max(0, min(limite, MAX_CONSULTAS_BASE_HF))]:
        try:
            base = consultar(repo)
        except Exception as error:
            from . import hf
            from .logs_servidor import redactar
            motivo = " ".join(str(error).split()) or type(error).__name__
            motivo = redactar(hf.ocultar_credenciales(motivo))[:300]
            _registro.warning("No se pudo consultar la tarea base de HF %s: %s", repo, motivo)
            continue
        tarea = base.get("pipeline_tag") if isinstance(base, dict) else None
        if tarea in TAREAS_HF:
            return tarea
    return None


def _lista(valor) -> list[str]:
    if not isinstance(valor, (list, tuple, set)):
        valor = [valor]
    return [str(x).strip() for x in valor if isinstance(x, (str, int)) and str(x).strip()]


def _es_vectorial(info: dict, tags: set[str], card: str, arquitectura: str) -> bool:
    base = " ".join(modelos_base(info)).lower()
    texto = " ".join((card, " ".join(tags), arquitectura, str(info.get("model_type") or ""), base)).lower()
    uso_svg = bool(_VECTOR.search(texto)) or "image-to-svg" in tags or "svg-generation" in tags
    contexto_vision = ("deepseekocr" in texto or "image-to-svg" in tags or "svg-generation" in tags
                       or ("image-text-to-text" == info.get("pipeline_tag") and bool(card)))
    base_vectorial = not base or "svg" in base or "image-to-svg" in base
    uso_svg |= bool(base and base_vectorial and "deepseekocr" in texto)
    return uso_svg and contexto_vision and base_vectorial


def _es_ocr(tags: set[str], card: str, arquitectura: str) -> bool:
    señales = {"ocr", "text-recognition", "text-detection-recognition", "paddleocr", "trocr"}
    texto = " ".join((card, arquitectura)).lower()
    return bool(tags & señales) or bool(re.search(r"\b(?:ocr|optical character recognition|text recognition)\b", texto))


def clasificar(info: dict) -> dict:
    """Resuelve modalidad por tarea, etiquetas, arquitectura, base y ficha; el nombre no determina el audio."""
    if not isinstance(info, dict):
        info = {}
    tarea = str(info.get("pipeline_tag") or "").strip()
    base_models = info.get("base_models") or []
    if isinstance(base_models, (str, dict)):
        base_models = [base_models]
    elif not isinstance(base_models, list):
        base_models = []
    base_tarea = info.get("base_pipeline_tag") or next(
        (str(b.get("pipeline_tag") or b.get("pipelineTag")) for b in base_models
         if isinstance(b, dict) and (b.get("pipeline_tag") or b.get("pipelineTag"))), "")
    if not isinstance(base_tarea, str):
        base_tarea = ""
    efectiva = tarea if tarea in TAREAS_HF else (base_tarea if base_tarea in TAREAS_HF else tarea)
    tags = {x.lower() for x in _lista(info.get("tags"))}
    config = info.get("config")
    config = config if isinstance(config, dict) else {}
    arquitecturas = _lista(info.get("architectures") or config.get("architectures"))
    arquitectura = " ".join(arquitecturas + [str(config.get("model_type") or "")])
    card = str(info.get("model_card_markdown") or info.get("card") or info.get("description") or "")
    if not tarea and tags & _ETIQUETAS_3D:
        return {"tarea": None, "modalidad": "3d", "familia": "other", "subtipo": "3d", "descripcion": None}
    if efectiva in TAREAS_HF and _es_vectorial({**info, "pipeline_tag": efectiva}, tags, card, arquitectura):
        return {"tarea": efectiva or tarea or "image-text-to-text", "modalidad": "vector", "familia": "vector",
                "subtipo": "image-to-svg", "descripcion": "Convierte imágenes en dibujos vectoriales (SVG) editables"}
    if efectiva in {"image-text-to-text", "image-to-text"} and _es_ocr(tags, card, arquitectura):
        return {"tarea": efectiva, "modalidad": "imagen", "familia": "image",
                "subtipo": "ocr", "descripcion": "Reconoce texto en imágenes"}
    registro = TAREAS_HF.get(efectiva)
    if registro is None:
        if not tarea:
            archivos = info.get("archivos") or []
            rutas = {str(a.get("ruta") or a.get("rfilename") or "").lower()
                     for a in archivos if isinstance(a, dict)}
            biblioteca = str(info.get("library_name") or "").lower()
            if "model_index.json" in rutas:
                return {"tarea": None, "modalidad": "imagen", "familia": "image",
                        "subtipo": "image", "descripcion": None}
            if biblioteca == "mlx-audio" or "mlx-audio" in tags:
                return {"tarea": None, "modalidad": "audio", "familia": "audio",
                        "subtipo": "audio", "descripcion": None}
            if biblioteca == "sentence-transformers" or "sentence-transformers" in tags:
                reranker = (bool(tags & {"reranker", "cross-encoder", "text-ranking", "rerank"})
                            or bool(re.search(r"rerank", str(info.get("repo") or ""), re.I))
                            or any(a.endswith("ForSequenceClassification") for a in arquitecturas))
                return {"tarea": None, "modalidad": "embeddings", "familia": "embeddings",
                        "subtipo": "reranker" if reranker else "embedding", "descripcion": None}
            if any(a.endswith(("ForCausalLM", "ForConditionalGeneration")) for a in arquitecturas):
                return {"tarea": None, "modalidad": "texto", "familia": "chat",
                        "subtipo": "text-generation", "descripcion": None}
            if biblioteca == "uzu" or tags & {"gguf", "mlx", "mtplx", "qwegn", "mirai"}:
                return {"tarea": None, "modalidad": "texto", "familia": "chat",
                        "subtipo": "chat", "descripcion": None}
        return {"tarea": tarea or None, "modalidad": "otro", "familia": "other",
                "subtipo": f"pipeline_tag:{tarea}" if tarea else None, "descripcion": None}
    modalidad, familia, subtipo = registro["modalidad"], registro["familia"], registro["subtipo"]
    repo = str(info.get("repo") or "")
    if modalidad == "texto" and (tags & {"code", "code-generation", "programming"}
                                  or re.search(r"coder|codestral|code-?llama", repo, re.I)):
        modalidad = "codigo"
    arqs = _lista(info.get("architectures") or config.get("architectures"))
    reranker = (efectiva == "text-ranking" or bool(tags & {"reranker", "cross-encoder", "text-ranking", "rerank"})
                or bool(re.search(r"rerank", repo, re.I))
                or (any(a.endswith("ForSequenceClassification") for a in arqs) and efectiva != "feature-extraction"))
    if reranker:
        modalidad, familia, subtipo = "embeddings", "embeddings", "reranker"
    elif familia == "embeddings":
        subtipo = "embedding"
    elif modalidad == "decision":
        if "router" in tags or re.search(r"router", repo, re.I):
            subtipo = "router"
        elif efectiva == "zero-shot-classification":
            subtipo = "zero_shot"
        else:
            subtipo = "clasificador"
    if not reranker and registro["familia"] == "audio":
        señales = tags | {x.lower() for x in re.findall(r"[a-z][a-z0-9-]+", card.lower())}
        señales |= {x.lower() for x in re.findall(r"[a-z][a-z0-9-]+", arquitectura.lower())}
        categoria = next((k for k, claves in _AUDIO.items() if señales & claves), None)
        if efectiva == "automatic-speech-recognition": categoria = "transcripcion"
        elif efectiva == "text-to-speech": categoria = "voz"
        if categoria == "musica": modalidad, subtipo = "musica", "musica"
        elif categoria == "voz": modalidad, subtipo = "audio_voz", "voz"
        else: modalidad, subtipo = "audio", categoria or subtipo or "audio"
    return {"tarea": efectiva or tarea or None, "modalidad": modalidad, "familia": familia,
            "subtipo": subtipo, "descripcion": None}
