"""De qué modelo sale cada repositorio, para saber qué modelos ya tiene la persona aunque los publique otro.

El mismo modelo con otra precisión o en otro formato es una versión suya. Un ajuste fino, una mezcla, un podado, un LoRA o uno sin
censura son otro modelo. Que la ficha nombre un modelo base no basta: Hugging Face marca `quantized` cualquier GGUF, MLX o FP8 cuyo
autor no diga la relación, también los de un afinado. Por eso una versión tiene que decirlo su autor (la relación o la frase de
conversión de su ficha) o llamarse como su origen, sin más palabras que las de formato. Ante la duda es otro modelo.
Tiene su gemelo en Rust, `brida-ordenes/src/modelos_control/recomendaciones/origen.rs`, para lo que no mira el disco.
"""
from __future__ import annotations

import os
import re

from . import artefactos, util

RE_REPO = re.compile(r"[A-Za-z0-9][\w.-]{0,95}/[\w.-]{1,95}", re.ASCII)
_ES_VERSION = "base_model:quantized:"
_URL_HF = "https://huggingface.co/"
MAX_PASOS = 5

# Las palabras de un nombre que solo dicen cómo está guardado el modelo. Lista cerrada: una que no esté aquí es de otro modelo.
_FORMATO = re.compile(
    r"mlx|gguf|safetensors|onnx|exl[23]?|exllamav?[23]|mlc|mnn|uqff|openvino|ov|ct2|hf|(?:auto)?(?:gptq|awq)|autoround|bnb|bitsandbytes|"
    r"torchao|modelopt|squeezellm|hqq|ptq|qat|rtn|a?sym|imatrix|imat|i1|o?dwq|ud|unsloth|dynamic|mixed|quant|quants|quantized|quantization|"
    r"lossless|optimized|quality|mtp|mtplx|gsq|rco|[iou]?q[0-9][a-z0-9]*|w[0-9]+(?:a[a-z]*[0-9]+)?|[0-9.]+bpw|[0-9.]+bits?|"
    r"(?:mxfp|mxint|nvfp|blockfp|bf|fp|nf|int|uint)[0-9][a-z0-9]*|f16|f32|instruct|it|chat|preview")
_CUANTIZACION = re.compile(r"[iou]?q[0-9][a-z0-9]*|o?dwq|mixed")
_SIGUE = re.compile(r"[kmsl]|x+[sl]|[0-9]|[0-9]{4,8}")   # Q4_K_M, Q4_0, mixed_4_6, DWQ-053125
_PEGADA = re.compile(r"([a-z]{2,})([0-9][0-9.]*)")   # «qwen3.5» y «qwen-3.5» son el mismo nombre
# Lo que delata a un ajuste aunque su autor lo publique como una cuantización del original.
_AJUSTADO = re.compile(r"cens[ou]r|ablit|oblit|heretic|(?:de|un)restrict|unfilter|finetun|distil|^(?:q?lora|merged?|tuned)$")
_CONVERTIDO = r"\b(?:conver|quanti[sz]|cuanti[sz]|repack)\w*[^.\n]{0,60}?\b(?:of|from|de|desde)[\s\[`*\"'(]+(?:https://huggingface\.co/)?"
_AFINADO = re.compile(r"fine-?\s?tun|\bmerge", re.I)


def _trozos(texto: str) -> list[str]:
    """Las palabras de un nombre; el punto solo une cifras: «3.1», pero «google.gemma»."""
    partido = re.sub(r"(?<![0-9])\.|\.(?![0-9])", "-", re.sub(r"[^a-z0-9.]+", "-", texto.lower()))
    return [t for t in partido.split("-") if t]


def palabras(repo: str) -> list[str]:
    """Las del nombre de un repositorio que dicen qué modelo es: «mlx-community/Tal3-7B-Instruct-Q4_K_M» → tal, 3, 7b."""
    dichas: list[str] = []
    tras_cuantizacion = False
    for trozo in _trozos(repo.rsplit("/", 1)[-1]):
        if tras_cuantizacion and _SIGUE.fullmatch(trozo):
            continue
        tras_cuantizacion = bool(_CUANTIZACION.fullmatch(trozo))
        if trozo in ("bit", "bits") and dichas and dichas[-1].isdigit():
            dichas.pop()   # «4-bit»
        elif not _FORMATO.fullmatch(trozo):
            pegada = _PEGADA.fullmatch(trozo)
            dichas += pegada.groups() if pegada else [trozo]
    return dichas


def _se_llama_igual(repo: str, base: str) -> bool:
    """El nombre de `repo` no añade nada al de `base` salvo su formato o quién hizo el original. Puede ser más corto, pero no callar
    que el original es una versión base, sin entrenar para conversar."""
    suyas, originales = palabras(repo), palabras(base)
    quien = _trozos(base.split("/")[0])
    return set(suyas) <= {*originales, *quien} and any(p in originales for p in suyas) \
        and not ("base" in originales and "base" not in suyas)


def _es_ajuste(repo: str, base: str) -> bool:
    """El nombre dice que `repo` no es `base` con otra precisión, sino ajustado: sin censura, afinado, mezclado…"""
    return any(map(_AJUSTADO.search, palabras(repo))) and not any(map(_AJUSTADO.search, palabras(base)))


def nombre_comun(repo: str) -> str:
    """Lo que comparten los nombres de las versiones de un modelo. Uno sin censura no es el original, aunque se llame casi igual."""
    return "-".join(palabras(repo)) or repo.lower()


def de_etiquetas(repo: str, etiquetas) -> str:
    """El origen de un repositorio de Hugging Face según las etiquetas que publica el Hub; él mismo si no es una versión de otro."""
    bases = {t[len(_ES_VERSION):] for t in etiquetas or [] if isinstance(t, str) and t.startswith(_ES_VERSION)}
    base = next(iter(bases)) if len(bases) == 1 else None
    return base if base and RE_REPO.fullmatch(base) and _se_llama_igual(repo, base) else repo


def _dice_que_convierte(cuerpo: str, base: str) -> bool:
    """La ficha dice con sus palabras que es una conversión de `base`: «converted to MLX format from [`base`]»."""
    for dicho in re.finditer(_CONVERTIDO + re.escape(base) + r"(?![\w-])", cuerpo, re.I):
        if not _AFINADO.search(cuerpo[cuerpo.rfind("\n", 0, dicho.start()) + 1:dicho.end()]):
            return True
    return False


def _declarado(repo: str, carpeta: str, pesos: list[str]) -> str | None:
    """El modelo del que la copia del disco es otra versión, según su ficha o, si no la trae, la cabecera del GGUF."""
    from .descripcion_local import _cabecera, _ficha
    campos, cuerpo = _cabecera(_ficha([carpeta]))
    bases, relacion = campos.get("base_model", []), next(iter(campos.get("base_model_relation", [])), None)
    if not bases:
        # La cabecera guarda el modelo base del que se convirtió: en la de un afinado es su padre.
        gguf = next((p for p in pesos if p.lower().endswith(".gguf")), None)
        url = artefactos.cabecera_gguf(gguf, ("general.base_model.0.repo_url",)).get("general.base_model.0.repo_url") if gguf else None
        bases = [url[len(_URL_HF):]] if isinstance(url, str) and url.startswith(_URL_HF) else []
    if len(bases) != 1 or not RE_REPO.fullmatch(bases[0]) or relacion not in (None, "quantized") or _es_ajuste(repo, bases[0]):
        return None
    if relacion or _se_llama_igual(repo, bases[0]) or _dice_que_convierte(cuerpo, bases[0]):
        return bases[0]
    return None


def de_disco(repo: str, carpetas: list[str]) -> str | None:
    """El origen de lo que hay de `repo` en estas instantáneas de la caché; `None` si solo es una pieza de otro modelo (su visión o
    el borrador que lo acelera): tenerla no es tener el modelo."""
    for carpeta in carpetas:
        pesos = [os.path.join(actual, n) for actual, _, nombres in os.walk(carpeta) for n in nombres
                 if n.lower().endswith(artefactos.PESOS)]
        principales = [p for p in pesos if artefactos.clasificar_archivo(p)["rol"] == "principal"]
        if principales:
            return _declarado(repo, carpeta, principales) or repo
    return None


def seguir(repo: str, conocidos: dict[str, str]) -> str:
    """El primer origen de la cadena, con los que se conocen: una versión de una versión es del mismo modelo."""
    for _ in range(MAX_PASOS):
        siguiente = conocidos.get(repo.lower())
        if not siguiente or siguiente.lower() == repo.lower():
            break
        repo = siguiente
    return repo


def lo_que_tengo() -> dict[str, str]:
    """{modelo de origen o familia del nombre: repositorio o id del catálogo} de lo que hay en este Mac."""
    from . import indice_instalados, recomendaciones, rutas
    origenes = {r.lower(): o for r, o in indice_instalados.origenes().items()}
    cat = util.leer_json(rutas.CATALOGO, {}) or {}
    fichas = cat.get("modelos", cat)
    tengo: dict[str, str] = {}
    for ident, spec in fichas.items():
        repo = recomendaciones.repo_de(spec) if isinstance(spec, dict) else None
        origen = seguir(repo, origenes) if repo else None
        for clave in (repo, origen):
            if clave:
                tengo.setdefault(clave.lower(), ident)
        for nombre in (ident, origen):
            if nombre:
                tengo.setdefault(nombre_comun(nombre), ident)
    for repo in origenes:
        origen = seguir(repo, origenes)
        for clave in (repo, origen.lower(), nombre_comun(origen)):
            tengo.setdefault(clave, repo)
    return tengo


def ya_esta(repo: str, origen: str, tengo: dict[str, str]) -> str | None:
    """Lo que hay en este Mac que es el mismo modelo que `repo`; `None` si no hay nada."""
    return tengo.get(repo.lower()) or tengo.get(origen.lower()) or tengo.get(nombre_comun(origen))
