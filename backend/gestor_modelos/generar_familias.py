"""Reconocimiento de familias de modelos y fichas de recursos: nombre, cabecera safetensors, metadatos y huellas.

Clasifica los pesos por su base de Civitai, su nombre o su contenido; lee cabeceras de safetensors sin recorrer el
archivo entero; extrae metadatos de LoRA, procedencia y cuantización, y calcula huellas con caché.
"""
from __future__ import annotations

import hashlib
import os
import re

from . import rutas, util
from .generar_reglas import _normal, plantillas

_RE_H3 = re.compile(r"minimax[\s_-]*h3|(^|[^a-z0-9])h3([^a-z0-9]|$)")
# `componentes` parte 4: familias de los modelos de solo difusión. Por la base de Civitai (sus valores reales de
# /api/v1/enums) y, sin ficha, por el nombre de los archivos oficiales. MiniMax H3 Image es otro modelo que MiniMax
# H3 (vídeo): otras LoRA y otro VAE.
_RE_H3_IMAGEN = re.compile(r"minimax[\s_-]*h3[\s_-]*image|p[\s_-]*h3[\s_-]*image")
_RE_QWEN21 = re.compile(r"(qwen|p[\s_-]*q)[\s_-]*(image[\s_-]*)?2[._]1(?![0-9])")   # p_q_image_2.1: LoRA oficiales
_RE_QWEN = re.compile(r"qwen[\s_-]*image")
_RE_ZIMAGE = re.compile(r"z[\s_-]?image")
_RE_KREA2 = re.compile(r"krea[\s_-]?2")
_RE_FLUX3 = re.compile(r"flux[\s._-]?3(?![0-9a-z])")   # no «flux_3d_style»
_RE_MING = re.compile(r"(?<![a-z0-9])ming[\s_-]?image")   # Ming-Image (DiT, codificador ling-mini y VAE de Comfy-Org); con límite de palabra: «gaming_image»/«streaming_image» siguen siendo FLUX, no Ming
_RE_IDEOGRAM46 = re.compile(r"ideogram[\s_-]*4[._]6(?![0-9])")
_RE_WAN22_14B = re.compile(
    r"wan[\s_-]*(?:video[\s_-]*)?2[._]?2[\s_-]*(t2v|i2v)[\s_-].*?(high|low)"
    r"(?:[\s_-]*noise)?(?=$|[^a-z0-9])", re.I)


def _familia_wan14b(nombre: str) -> str | None:
    """Wan 2.2 A14B: dos modelos (ruido alto y bajo) por modo; el nombre dice cuál es cuál."""
    g = _RE_WAN22_14B.search(nombre)
    return f"wan22_{g.group(1).lower()}_{'alto' if g.group(2).lower() == 'high' else 'bajo'}" if g else None


_NOMBRES_DE_ARCHIVO_GENERICOS = {"model", "modelo", "models", "weights", "pesos", "checkpoint", "diffusion", "unet"}
_RE_TENSOR_BLOQUES = re.compile(r"^blocks\.\d+\.")
_RE_TENSOR_VAE = re.compile(r"^(?:first_stage_model|cond_stage_model|conditioner|vae)\.", re.I)
_RE_TENSOR_LORA = re.compile(r"(lora_(a|b|up|down)|\.lora\.|lora_unet|lora_te)", re.I)


def _cabecera_safetensors(ruta: str) -> dict:
    """Cabecera local de un safetensors (metadatos y nombres de tensores), o {} si no se puede leer.
    Solo lee la cabecera: nunca descarga ni recorre el archivo entero."""
    if not ruta.lower().endswith(".safetensors"):
        return {}
    try:
        from . import identificar
        return identificar.cabecera_safetensors(ruta) or {}
    except Exception:   # noqa: BLE001 — un archivo ajeno o truncado no tumba el inventario
        return {}


def _familia_por_cabecera(ruta: str) -> str | None:
    """Familia por el contenido cuando ni la ficha ni el nombre la dicen, con una regla general: los metadatos de un
    derivado de MiniMax H3 (`minimax_h3_*`, `base_model` o `ss_base_model_version` con «MiniMax-H3») o la firma de
    tensores del DiT de MiniMax H3 (`adaln_t_table` y sus bloques). Un checkpoint completo, con VAE o codificador
    dentro, no se confunde con un modelo de difusión."""
    cabecera = _cabecera_safetensors(ruta)
    if not cabecera:
        return None
    meta = cabecera.get("__metadata__") or {}
    pistas = " ".join([str(k) for k in meta] + [str(v) for v in meta.values()])
    texto = _normal(pistas)
    if _RE_H3_IMAGEN.search(texto):
        return "h3_imagen"
    if _RE_H3.search(texto):
        return "h3"
    claves = [k for k in cabecera if k != "__metadata__"]
    if any(_RE_TENSOR_VAE.match(k) for k in claves):
        return None
    if "adaln_t_table" in claves and any(
            _RE_TENSOR_BLOQUES.match(k) and k.endswith("attn.qkv_proj.weight") for k in claves):
        return "h3"
    return None


def _es_peso_de_difusion(ruta: str) -> bool:
    """Un safetensors que ComfyUI carga con `UNETLoader`: firma de DiT y ni VAE ni codificador dentro."""
    claves = [k for k in _cabecera_safetensors(ruta) if k != "__metadata__"]
    if not claves or any(_RE_TENSOR_VAE.match(k) for k in claves):
        return False
    if any(_RE_TENSOR_LORA.search(k) for k in claves):
        return False
    return ("adaln_t_table" in claves and any(_RE_TENSOR_BLOQUES.match(k) for k in claves)) \
        or any(k.startswith("diffusion_model.") for k in claves)


def _nombre_visible(ruta: str, archivo: str, ficha: dict, carpeta: str) -> str:
    """Nombre de la ficha de Civitai; sin ella, el del repo de HF cuando un modelo principal no se nombra a sí mismo
    (`s3.safetensors` → «Sulphur-3»). Solo para pesos principales: un VAE o un codificador conservan su archivo.
    Nunca se decide por un modelo concreto, solo por la procedencia y la carpeta."""
    if ficha.get("nombre"):
        return ficha["nombre"]
    tallo = os.path.splitext(archivo)[0]
    generico = len(tallo) <= 3 or tallo.strip().lower() in _NOMBRES_DE_ARCHIVO_GENERICOS
    if carpeta not in ("checkpoints", "diffusion_models") or not generico:
        return archivo
    sidecar = util.leer_json(ruta + ".hf.json", {}) or {}
    repo = str(sidecar.get("repo") or "").rsplit("/", 1)[-1].strip()
    return repo or archivo


def fps_de_plantilla(plantilla: dict) -> float | None:
    """Fotogramas por segundo reales de una plantilla: `fps` de primer nivel o, si no está, el del nodo
    `CreateVideo` del grafo. Nada se deduce del nombre del modelo."""
    valor = plantilla.get("fps")
    if isinstance(valor, (int, float)) and not isinstance(valor, bool) and valor > 0:
        return float(valor)
    for nodo in (plantilla.get("grafo") or {}).values():
        if not isinstance(nodo, dict) or nodo.get("class_type") != "CreateVideo":
            continue
        fps = (nodo.get("inputs") or {}).get("fps")
        if isinstance(fps, (int, float)) and not isinstance(fps, bool) and fps > 0:
            return float(fps)
    return None


def _cuantizacion_recurso(recurso: dict) -> str | None:
    """Cuantización normalizada a partir del archivo real, también para el inventario sin enriquecer."""
    from . import benchmark_multimedia
    return benchmark_multimedia.cuantizacion(recurso.get("archivo"), recurso.get("id"))


def _candidatos_modelo_bajo(regla: dict, principal: dict, inventario: list[dict]) -> list[dict]:
    """Wan 2.2 A14B necesita los dos expertos con la misma cuantización."""
    from . import componentes as comp
    candidatos = [r for _, r in comp.candidatos(regla, inventario)]
    if not str(principal.get("familia") or "").endswith("_alto"):
        return candidatos
    cuantizacion = _cuantizacion_recurso(principal)
    if not cuantizacion:
        return []
    return [r for r in candidatos if _cuantizacion_recurso(r) == cuantizacion]


def _candidatos_codificador_h3(principal: dict, candidatos: list[dict]) -> list[dict]:
    """Prefiere el codificador MiniMax H3 con la misma cuantización del DiT, si está
    instalado."""
    if principal.get("familia") != "h3":
        return candidatos
    cuantizacion = _cuantizacion_recurso(principal)
    if not cuantizacion:
        return candidatos
    emparejados = [r for r in candidatos if _cuantizacion_recurso(r) == cuantizacion]
    return emparejados or candidatos


_RE_WAN22_5B = re.compile(r"wan[\s_-]*(video[\s_-]*)?2[._]?2[\s_-]*ti2v[\s_-]*5b")   # la A14B lleva dos modelos: aparte
_RE_YUE2 = re.compile(r"yue2|sheetsage2")
_RE_ACE15 = re.compile(r"ace[\s_-]?step[\s_-]?(v)?1[._]?5|ace_1\.5")
_RE_IDOL = re.compile(r"^idol_(?!decoder)")   # el decodificador es una pieza, no el modelo


def _familia(base: str | None, nombre: str = "") -> str | None:
    """Familia por la base de Civitai si la hay y es conocida; si no, por el nombre. MiniMax H3 se reconoce en las
    dos, pero una base conocida (SDXL…) manda sobre un «h3» casual en el nombre."""
    b = _normal(base or "")
    if _RE_H3_IMAGEN.search(b):
        return "h3_imagen"
    if _RE_H3.search(b):
        return "h3"
    n_ = _normal(nombre)
    n_sfx = re.sub(r"[\s_-]+", " ", n_)
    if "stable audio 3 small sfx" in n_sfx or "stable audio 3 sfx" in n_sfx:
        return "stable_audio_3_sfx"
    if _RE_YUE2.search(b) or _RE_YUE2.search(n_):      # música por ComfyUI (YuE2, ACE-Step 1.5)
        return "yue2"
    if _RE_ACE15.search(b) or _RE_ACE15.search(n_):
        return "ace_step15"
    # El codificador y su LoRA de redacción llevan «ideogram_4.6» en el nombre, pero son piezas, no el modelo.
    if _RE_IDEOGRAM46.search(b) or (not b and _RE_IDEOGRAM46.search(n_)):
        return None if "qwen3vl" in n_ else "ideogram46"
    if b:
        if b == "qwen 2.1":
            return "qwen_image21"
        if b == "qwen":
            return "qwen_image"
        if b in ("zimageturbo", "zimagebase"):
            return "zimage"
        if b == "wan video 2.2 ti2v-5b":
            return "wan22_5b"
        if b in ("wan video 2.2 t2v-a14b", "wan video 2.2 i2v-a14b"):   # el modo por la base; alto o bajo, por el nombre
            g = re.search(r"(?:^|[^a-z])(high|low)(?=[^a-z]|$|noise)", _normal(nombre))
            modo = "t2v" if "t2v" in b else "i2v"
            # Sin «high»/«low» en el nombre: de A14B sin saber de cuál (una LoRA así vale para los dos).
            return f"wan22_{modo}_{'alto' if g.group(1) == 'high' else 'bajo'}" if g else f"wan22_{modo}"
        if b.startswith("krea 2"):
            return "krea2"
        if b in ("flux.3", "flux.3 klein", "flux.3 klein-base"):     # «Flux 3 Video» es otro modelo
            return "flux3"
        if "flux.3" in b or "flux 3" in b:
            return None
        if "flux.2" in b or "flux 2" in b or "klein" in b:
            return "flux2"
        if "flux" in b:
            return "flux"
        if any(x in b for x in ("sdxl", "pony", "illustrious", "noobai", "playground v2")):
            return "sdxl"
        if b.startswith(("sd 1.", "sd1.")):
            return "sd15"
        return "h3" if _RE_H3.search(_normal(nombre)) else None
    n = _normal(nombre)           # sin ficha (enlaces de HF): una pista por el nombre
    if _RE_H3_IMAGEN.search(n):
        return "h3_imagen"
    if _RE_H3.search(n):
        return "h3"
    if _RE_QWEN21.search(n):
        return "qwen_image21"
    if _RE_QWEN.search(n):
        return "qwen_image"
    if _RE_ZIMAGE.search(n):
        return "zimage"
    if _RE_WAN22_5B.search(n):
        return "wan22_5b"
    if _familia_wan14b(n):
        return _familia_wan14b(n)
    if _RE_KREA2.search(n):
        return "krea2"
    if _RE_FLUX3.search(n):
        return "flux3"
    if _RE_MING.search(n):
        return "ming"
    if _RE_IDOL.search(n):
        return "idol"
    if re.search(r"flux[\s._-]?2|klein", n):
        return "flux2"
    if "flux" in n:
        return "flux"
    if re.search(r"(^|[^a-z])(sdxl|xl)([^a-z]|$)", n):
        return "sdxl"
    if re.search(r"(sd[-_ ]?1[._-]?5|v1[-_]5)", n):
        return "sd15"
    return None


# Las que Brida sabe usar y ya nadie elige para empezar: salen si se buscan o se filtran.
FAMILIAS_ANTIGUAS = frozenset({"sd15", "sdxl", "flux"})


def bases_vigentes(bases: list[str]) -> list[str]:
    """De los modelos base que publica Civitai, los de hoy que Brida sabe usar: los que tienen una plantilla de ComfyUI, que
    es quien abre un archivo suelto. Lo que saliera de otra base no se podría usar."""
    usables = {f for p in plantillas().values() if p["motor"] == "comfyui" for f in p.get("familias") or []} - FAMILIAS_ANTIGUAS

    def usable(familia: str | None) -> bool:   # Wan A14B: la base dice el modo; si es el de ruido alto o bajo, el archivo
        return bool(familia) and any(u == familia or u.startswith(f"{familia}_") for u in usables)
    return [b for b in bases if usable(_familia(b))]


def _git_oid_archivo(ruta: str) -> str | None:
    """El hash de blob git de un archivo, o None si no se puede leer. Los pesos no restringidos declarados solo por
    `git_oid` se verifican con él. En la caché de Hugging Face la ruta es un enlace: cuenta lo que hay al otro lado."""
    try:
        return util.blob_git(os.path.realpath(ruta)).hex()
    except OSError:
        return None


def _sha_cacheado(ruta: str) -> str:
    """sha256 de un archivo sin ficha ni nombre de blob, con caché por ruta, tamaño, inodo y fecha."""
    st = os.stat(ruta)
    clave = f"{os.path.realpath(ruta)}|{st.st_size}|{st.st_ino}|{int(st.st_mtime)}"
    cache_ruta = rutas.estado("hashes-imagen.json")
    cache = util.leer_json(cache_ruta, {}) or {}
    if cache.get(clave):
        return cache[clave]
    h = hashlib.sha256()
    with open(ruta, "rb") as f:
        while bloque := f.read(1 << 22):
            h.update(bloque)
    cache[clave] = h.hexdigest()
    util.guardar_json(cache_ruta, cache)
    return cache[clave]


def _numero_sidecar(
    fichas: tuple[dict, ...], claves: tuple[str, ...], *, entero: bool = False,
    minimo: float = -2.0, maximo: float = 20.0,
):
    """Lee un valor explícito de la ficha; nunca deduce un peso o CFG del nombre."""
    for ficha in fichas:
        for clave in claves:
            valor = ficha.get(clave)
            if isinstance(valor, bool) or not isinstance(valor, (int, float)):
                continue
            if entero:
                if isinstance(valor, int) and 1 <= valor <= 200:
                    return valor
            elif minimo <= float(valor) <= maximo:
                return float(valor)
    return None


def _palabras_trigger(ficha: dict, hf: dict) -> list[str]:
    vistas = set()
    salida = []
    fuente = ficha.get("trainedWords") or hf.get("trainedWords") or hf.get("palabras") or hf.get("trigger_words") or []
    if not isinstance(fuente, list):
        return salida
    for bruto in fuente:
        if not isinstance(bruto, str):
            continue
        palabra = bruto.strip()[:80]
        clave = palabra.casefold()
        if palabra and clave not in vistas:
            vistas.add(clave)
            salida.append(palabra)
        if len(salida) == 20:
            break
    return salida


def _metadatos_lora(ficha: dict, hf: dict) -> dict:
    fichas = (ficha, hf)
    pasos = _numero_sidecar(fichas, ("pasos_sugeridos", "recommended_steps", "recommendedSteps", "steps"), entero=True)
    aceleradora = next((x["aceleradora"] for x in fichas if isinstance(x.get("aceleradora"), bool)), None)
    if aceleradora is None:
        aceleradora = next((x["accelerator"] for x in fichas if isinstance(x.get("accelerator"), bool)), None)
    return {
        "peso_recomendado": _numero_sidecar(
            fichas, ("peso_recomendado", "recommended_weight", "recommendedWeight", "strength_model", "weight"),
            minimo=-2.0, maximo=2.0),
        "peso_clip_recomendado": _numero_sidecar(
            fichas, ("peso_clip_recomendado", "recommended_clip_weight", "recommendedClipWeight", "strength_clip", "clip_weight"),
            minimo=-2.0, maximo=2.0),
        "aceleradora": aceleradora,
        "pasos_sugeridos": pasos,
        "cfg_sugerido": _numero_sidecar(fichas, ("cfg_sugerido", "recommended_cfg", "recommendedCfg", "cfg")),
    }


def _origen_recurso(ficha: dict, hf: dict, partes: list[str]) -> str:
    """Origen declarado por la ficha; la existencia de `.civitai.json` no convierte en Civitai una ficha de HF."""
    declarado = str((ficha or {}).get("origen") or "").lower()
    if declarado in ("hf", "huggingface"):
        return "huggingface"
    if declarado in ("civitai", "civitai.com"):
        return "civitai"
    if ficha:
        return "civitai"
    return "huggingface" if hf or "huggingface" in partes else "local"


def base_de_mflux(repo: str, plantilla: dict) -> str:
    """El modelo de MFLUX del que parte un repo, por su nombre y con la lista cerrada de la plantilla: el más largo
    que aparezca (sin separadores) en el nombre del repo. Sin coincidencia, error: no se adivina."""
    nombre = re.sub(r"[^a-z0-9]", "", repo.split("/")[-1].lower())
    for base in sorted(plantilla.get("bases_mflux") or [], key=len, reverse=True):
        if re.sub(r"[^a-z0-9]", "", base) in nombre:
            return base
    raise RuntimeError(f"no sé de qué modelo de MFLUX parte {repo}; ninguno de {plantilla.get('bases_mflux')}")
