"""Tabla de fabricantes: identificador estable -> orgs de Hugging Face y aliases.

Tabla mantenible y versionada en el backend. Su identificador de fabricante (id en
minúsculas, sin tildes, con guiones: «qwen», «black-forest-labs») es el único contrato
compartido con los logos de la app: la app resuelve el logo desde el mismo id y nunca desde
el nombre en español. Cada entrada:

    {"nombre": str, "orgs": tuple[str, ...], "alias": tuple[str, ...]}

- `nombre`: nombre dependiente en español para mostrar (no se usa para filtrar).
- `orgs`: orgs de Hugging Face (sin barra inicial, en minúsculas) cuyo modelo es
  de este fabricante: «meta-llama» → meta, «deepseek-ai» → deepseek. Solo orgs
  reales de publicación: los nombres de modelos NO son orgs (p. ej. «gemma-2» no
  es una org).
- `alias`: palabras para el parser de consultas («MoE de Qwen»). No incluyen
  nombres de packers («mlx-community», «unsloth», «AtomicChat»…): esas orgs
  alojan re-cuantizaciones de otro fabricante, no son fabricantes.

API:
    fabricante_de(repo)  -> str | None
        org del repo → id; si la org no es de la tabla (p. ej. un empaquetador),
        heurística de TOKENS del nombre («Qwen3» → qwen, «llama3.2» → meta).
    fabricante_de_ficha(info) -> str | None
        ficha (hf.info_modelo o resumen reducido): base_model ANTES que org/nombre.
    familia_base_de(nombre) -> str | None
        familia base de un modelo (p. ej. Civitai «SDXL») → id de fabricante.
    creador_de(ficha) -> str | None
        creador de una ficha Civitai (usuario de la comunidad), sin confundir con fabricante.
    fabricante_por_alias(alias) -> str | None
        alias único de la tabla → id (sin acceso privado).
    aliases_ordenados() -> list[str]
        aliases de la tabla, largos primero (para el parser, no para subcadenas).
    nombre_de(id)       -> str | None
    aliases_de(id)      -> tuple[str, ...]
    tabla()             -> dict[str, dict]  # copia profunda inmutable: la app la lee
    serializar()        -> str              # JSON de tabla (con aliases) para la app
"""
from __future__ import annotations

import json
import re
from copy import deepcopy

FABRICANTES: dict[str, dict] = {
    "qwen": {"nombre": "Qwen (Alibaba)", "orgs": ("qwen",), "alias": ("qwen", "alibaba qwen")},
    "meta": {"nombre": "Meta", "orgs": ("meta-llama", "meta"), "alias": ("meta", "llama")},
    "mistral": {"nombre": "Mistral", "orgs": ("mistralai", "mistral-common"), "alias": ("mistral", "mixtral")},
    "google": {"nombre": "Google", "orgs": ("google",), "alias": ("google", "gemma")},
    "deepseek": {"nombre": "DeepSeek", "orgs": ("deepseek-ai",), "alias": ("deepseek",)},
    "tencent": {"nombre": "Tencent (Hy4/Hunyuan)", "orgs": ("tencent", "tencent-hunyuan", "tencentcloud"),
               "alias": ("tencent", "hy", "hy4", "hunyuan", "hy4-flash")},
    "openai": {"nombre": "OpenAI", "orgs": ("openai",), "alias": ("openai", "gpt")},
    "microsoft": {"nombre": "Microsoft", "orgs": ("microsoft",), "alias": ("microsoft", "phi")},
    "black-forest-labs": {"nombre": "Black Forest Labs", "orgs": ("black-forest-labs",), "alias": ("black forest",)},
    "stability": {"nombre": "Stability AI", "orgs": ("stabilityai", "stability-ai"), "alias": ("stability",)},
    "alibaba": {"nombre": "Alibaba (Wan)", "orgs": ("alibaba",), "alias": ("alibaba", "wan")},
    "minimax": {"nombre": "MiniMax", "orgs": ("minimax-ai", "minimax"), "alias": ("minimax", "abab")},
    "nvidia": {"nombre": "NVIDIA", "orgs": ("nvidia",), "alias": ("nvidia",)},
    "apple": {"nombre": "Apple", "orgs": ("apple",), "alias": ("apple",)},
    "ibm": {"nombre": "IBM", "orgs": ("ibm",), "alias": ("ibm", "granite")},
    "moonshot": {"nombre": "Moonshot AI", "orgs": ("moonshot-ai",), "alias": ("moonshot", "kimi")},
    "zhipu": {"nombre": "Zhipu AI", "orgs": ("zhipuai",), "alias": ("zhipu", "glm")},
    "baidu": {"nombre": "Baidu", "orgs": ("baidu",), "alias": ("baidu", "ernie")},
    "liquidai": {"nombre": "Liquid AI", "orgs": ("liquidai",), "alias": ("liquidai", "lfm")},
    "inkling": {"nombre": "Inkling (Osaurus)", "orgs": ("inkling",), "alias": ("inkling", "osaurus")},
}

# Orgs de empaquetado/re-cuantización: alojan re-cuantizaciones de OTRO fabricante. Nunca
# se usan como fabricante (van por tokens del nombre o por base_model).
ORGS_PACKERS: tuple[str, ...] = (
    "mlx-community", "lmstudio-community", "unsloth", "atomicchat", "thebloke",
    "bartowski", "mradermacher", "huihui", "phncdz", "doublepipe", "turbomlx",
)

# Familias base de Civitai (campo baseModel/baseModels) → fabricante. El «creador» es el
# usuario de la comunidad; la familia base es la del modelo preentrenado, p. ej. SDXL → Stability.
FAMILIAS_BASE: dict[str, str] = {
    # Stable Diffusion 1.x–3.x y SDXL (Stability AI)
    "sd1": "stability", "sd 1": "stability", "sd-1": "stability", "sd-1.5": "stability",
    "sd 1.5": "stability", "sd 1.4": "stability", "sd 2.0": "stability", "sd 2.1": "stability",
    "sd 2.2": "stability", "sd2.0": "stability", "sd2.1": "stability",
    "sdxl": "stability", "sd xl": "stability", "stable diffusion xl": "stability",
    "sdxl 1 0": "stability", "sdxl10": "stability", "sdxl-1.0": "stability",
    "sdxl-turbo": "stability", "sdxl turbo": "stability", "sd xl turbo": "stability",
    "sdxl-turbo 1 0": "stability", "sdxlturbo10": "stability", "sdxl-turbo-1.0": "stability",
    "sd3": "stability", "sd 3": "stability", "sd3.5": "stability", "sd 3.5": "stability",
    "sd 3.5 large": "stability", "stable-diffusion-3": "stability", "stable-diffusion-3-5": "stability",
    "illustrious": "stability", "animagine": "stability", "pony": "stability",
    "wai-illustrious-sdxl": "stability", "wai-nsfw-illustrious-sdxl": "stability",
    # Flux (Black Forest Labs)
    "flux": "black-forest-labs", "flux.1": "black-forest-labs", "black-forest-labs/flux": "black-forest-labs",
    "flux-1 dev": "black-forest-labs", "flux-pro": "black-forest-labs",
    # Wan (Alibaba)
    "wan": "alibaba", "wan2.1": "alibaba", "wan2.2": "alibaba",
}

_ORGS_PACKERS = frozenset(ORGS_PACKERS)

_ORG_INDEX: dict[str, str] = {}
_ALIAS_INDEX: dict[str, str] = {}
for _id, _e in FABRICANTES.items():
    for _org in _e["orgs"]:
        _ORG_INDEX[_org.lower()] = _id
    for _alias in _e["alias"]:
        _ALIAS_INDEX[_alias.lower()] = _id


def _tokens(nombre: str) -> list[str]:
    """Tokens alfanuméricos del nombre (minúsculas), p. ej. «Qwen2.5-7B» → [«qwen2», «5», «7b»]."""
    return [t for t in re.split(r"[^a-z0-9]+", str(nombre or "").lower()) if t]


def _alias_casa_token(token: str, alias: str) -> bool:
    """Un alias casa con un token del nombre: exacto, o con sufijo de números («qwen3» → «qwen»)."""
    if token == alias:
        return True
    if token.startswith(alias) and len(token) > len(alias):
        resto = token[len(alias):]
        return resto[:1].isdigit()
    return False


# Aliases de UNA palabra → id (los multi-palabra solo para el parser de texto).
_ALIAS_TOKEN_INDEX: list[tuple[str, str]] = [
    (alias.lower(), _id)
    for _id, _e in FABRICANTES.items()
    for alias in _e["alias"]
    if " " not in alias and alias.isalnum()
]


def _token_en_nombre(nombre: str) -> str | None:
    for alias, fabricante in _ALIAS_TOKEN_INDEX:
        for token in _tokens(nombre):
            if _alias_casa_token(token, alias):
                return fabricante
    return None


def fabricante_de(repo: str | None) -> str | None:
    """Fabricante de un repo o org de HF: org de la tabla primero; si la org es un empaquetador
    o desconocida, heurística de tokens del nombre («Qwen3-30B-A3B» → qwen)."""
    if not isinstance(repo, str):
        return None
    origen = repo.split("/", 1)[0].lower()
    nombre = repo.split("/", 1)[-1] if "/" in repo else repo
    if "/" in repo and origen not in _ORGS_PACKERS:
        directa = _ORG_INDEX.get(origen)
        if directa:
            return directa
    return _token_en_nombre(nombre)


def _base_models_de(info: dict) -> list[str]:
    """Bases de una ficha: tags `base_model:…`, `cardData.base_model` (lista o texto) y
    `config.base_model` (objeto o texto). El orden: tags → cardData → config."""
    bases: list[str] = []
    for tag in info.get("tags") or []:
        if isinstance(tag, str) and tag.lower().startswith("base_model:"):
            base = tag.split(":", 1)[1].strip()
            if base:
                bases.append(base)
    card = info.get("cardData") or {}
    for base in (card.get("base_model") or card.get("baseModels") or []):
        if isinstance(base, str) and base.strip() and base not in bases:
            bases.append(base.strip())
    cfg = info.get("config") or {}
    for base in (cfg.get("base_model") or cfg.get("baseModel") or []):
        if isinstance(base, str) and base.strip() and base not in bases:
            bases.append(base.strip())
        elif isinstance(base, dict):
            b = base.get("id") or base.get("repo")
            if isinstance(b, str) and b.strip() and b not in bases:
                bases.append(b.strip())
    return bases


def fabricante_de_ficha(info: dict) -> str | None:
    """Fabricante de una ficha: base_model ANTES que org/nombre (un empaquetador aloja un modelo ajeno)."""
    if not isinstance(info, dict):
        return None
    for base in _base_models_de(info):
        base_id = fabricante_de(base) or familia_base_de(base)
        if base_id:
            return base_id
    directa = fabricante_de(info.get("repo") or info.get("id"))
    if directa:
        return directa
    return _token_en_nombre(info.get("repo") or info.get("id") or "")


def familia_base_de(nombre: str | None) -> str | None:
    """Fabricante de una familia base (p. ej. Civitai «SDXL», «Illustrious», «Flux»)."""
    if not isinstance(nombre, str):
        return None
    normalizado = re.sub(r"[^a-z0-9.]+", " ", nombre.lower()).strip()
    normalizado = re.sub(r"\s+", " ", normalizado)
    directo = FAMILIAS_BASE.get(normalizado)
    if directo:
        return directo
    # Busca por tokens: «Illustrious» → «illustrious»; «SD3.5» → «sd3 5» no casa, así que
    # también probamos alfanumérico sin separadores: «sd3.5» → «sd35».
    plano = re.sub(r"[^a-z0-9]+", "", normalizado)
    for clave, fabricante in FAMILIAS_BASE.items():
        if re.sub(r"[^a-z0-9]+", "", clave) == plano:
            return fabricante
    return None


def creador_de(ficha: dict) -> str | None:
    """Creador de una ficha (Civitai, ficha HF reducida o resumen): el usuario de la comunidad.
    No es el fabricante: el creador es quién publicó el modelo, el fabricante es la familia base."""
    if not isinstance(ficha, dict):
        return None
    for origen in (ficha.get("creador"), ficha.get("creator"), ficha.get("autor"), ficha.get("author")):
        if isinstance(origen, str) and origen.strip():
            return origen.strip()
        if isinstance(origen, dict):
            for clave in ("username", "login", "name", "id"):
                v = origen.get(clave)
                if isinstance(v, str) and v.strip():
                    return v.strip()
    creador = (ficha.get("model") or {}).get("creator") if isinstance(ficha.get("model"), dict) else None
    if isinstance(creador, dict):
        u = creador.get("username")
        if isinstance(u, str) and u.strip():
            return u.strip()
    modelo = ficha.get("modelo") or ficha.get("model") or {}
    if isinstance(modelo, dict):
        creador = modelo.get("creator") or modelo.get("user")
        if isinstance(creador, dict):
            u = creador.get("username")
            if isinstance(u, str) and u.strip():
                return u.strip()
        elif isinstance(creador, str) and creador.strip():
            return creador.strip()
    return None


def fabricante_por_alias(alias: str | None) -> str | None:
    """Alias único → id (acceso público; el parser nunca toca índices privados)."""
    if not isinstance(alias, str):
        return None
    return _ALIAS_INDEX.get(alias.strip().lower())


def regex_alias(alias: str) -> re.Pattern:
    """Regex que casa `alias` tolerando sufijos de versión («Qwen3», «Llama3.2», «Qwen2.5-7B»).

    Cada espacio del alias casa uno o más espacios. El sufijo admite dígitos (raw o con separador),
    p. ej. «3», «3.2», «-3b» o «.5»; la letra pegada al alias solo casa con separador.
    No acepta prefijos: «Hyperion» no casa «hy».
    """
    cuerpo = re.escape(alias).replace(r"\ ", r"\s+")
    return re.compile(r"\b" + cuerpo + r"(?:(?:[.\-_]|\d)[a-z0-9.\-_]*)?\b", re.IGNORECASE)


def aliases_ordenados() -> list[str]:
    """Aliases de la tabla, largos primero (el parser consume los largos primero)."""
    return sorted({a for _id, _e in FABRICANTES.items() for a in _e["alias"]}, key=len, reverse=True)


def nombre_de(fabricante_id: str | None) -> str | None:
    """Nombre dependiente en español del id (p. ej. «qwen» → «Qwen (Alibaba)»)."""
    ent = FABRICANTES.get(fabricante_id or "")
    return ent.get("nombre") if ent else None


def aliases_de(fabricante_id: str) -> tuple[str, ...]:
    ent = FABRICANTES.get(fabricante_id or "")
    return tuple(ent.get("alias") or ()) if ent else ()


def tabla() -> dict[str, dict]:
    """Copia de la tabla; las llamadas pueden leerla sin mutar."""
    return deepcopy(FABRICANTES)


def serializar() -> str:
    return json.dumps({k: dict(v) for k, v in FABRICANTES.items()}, ensure_ascii=False, indent=1, sort_keys=True)
