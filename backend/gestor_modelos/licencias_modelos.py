"""Licencias de modelos con restricciones: qué permite cada una y en qué regiones.

La región sale del ajuste del sistema (`AppleLocale` de las preferencias globales de macOS), sin consultar
servicios de internet ni deducirla de la red. Si no se puede leer, la restricción se enseña igual, no se da por
permitida y la persona decide. Cada restricción se explica en es, en y zh-Hans a través de `idioma`.
"""
from __future__ import annotations

import os
import plistlib

from . import idioma

# Unión Europea (27 Estados) más Reino Unido, Corea del Sur y Estados Unidos: territorios excluidos por la
# licencia comunitaria de MiniMax H3.
UNION_EUROPEA = frozenset({
    "AT", "BE", "BG", "HR", "CY", "CZ", "DK", "EE", "FI", "FR", "DE", "GR", "HU", "IE", "IT", "LV", "LT",
    "LU", "MT", "NL", "PL", "PT", "RO", "SK", "SI", "ES", "SE",
})
TERRITORIOS_H3 = UNION_EUROPEA | {"GB", "KR", "US"}

RESTRICCIONES = {
    "minimax-h3-community-license-agreement": {
        "nombre": "MiniMax H3 Community License Agreement",
        "uso_comercial": "con_limite",
        "territorios_excluidos": TERRITORIOS_H3,
        "texto": "licencia_minimax_h3",
        "url": "https://huggingface.co/MiniMaxAI/MiniMax-H3/blob/main/LICENSE",
    },
    "qwen-research": {
        "nombre": "Qwen Research License",
        "uso_comercial": "no",
        "territorios_excluidos": frozenset(),
        "texto": "licencia_qwen_research",
        "url": "https://huggingface.co/Qwen/Qwen-Image-2.1/blob/main/LICENSE",
    },
    "qwen-community-1.0": {
        "nombre": "Qwen Community License 1.0",
        "uso_comercial": "con_limite",
        "territorios_excluidos": frozenset(),
        "texto": "licencia_qwen_community_1_0",
        "url": "https://huggingface.co/Qwen/Qwen3.8-Flash-Next/blob/main/LICENSE",
    },
    "tencent-hy-license": {
        "nombre": "Tencent Hy License 1.0",
        "uso_comercial": "con_limite",
        "territorios_excluidos": frozenset(),
        "texto": "licencia_tencent_hy",
        "url": "https://huggingface.co/Jundot/Hy4-flash-oQ4h-mtp/blob/main/LICENSE",
    },
    "minimax-music3-community-license": {
        "nombre": "MiniMax-Music3 Community License",
        "uso_comercial": "con_limite",
        "territorios_excluidos": frozenset(),
        "texto": "licencia_minimax_music3",
        "url": "https://huggingface.co/MiniMaxAI/MiniMax-Music3/blob/main/LICENSE",
    },
}

# Repositorios cuyo nombre por sí solo identifica la licencia aunque la ficha solo diga «other», «apache-2.0»
# o no traiga licencia. Las cuantizaciones heredan la licencia del modelo original.
_REPOS = {
    "minimaxai/minimax-h3": "minimax-h3-community-license-agreement",
    "comfy-org/minimax-h3": "minimax-h3-community-license-agreement",
    "qwen/qwen-image-2.1": "qwen-research",
    "qwen/qwen3.8-flash-next": "qwen-community-1.0",
    "ista-daslab/qwen3.8-flash-next-gsq-rco-gguf": "qwen-community-1.0",
    "jundot/hy4-flash-oq4h-mtp": "tencent-hy-license",
    "tencent/hy4-flash": "tencent-hy-license",
    "minimaxai/minimax-music3": "minimax-music3-community-license",
    "mlx-community/minimax-music3-mxfp8": "minimax-music3-community-license",
    "mlx-community/minimax-music3-bf16": "minimax-music3-community-license",
}


def _normalizar(valor: object) -> str:
    texto = str(valor or "").strip().lower().replace(".", "-")
    limpio = "".join(c if c.isalnum() else "-" for c in texto)
    return "-".join(parte for parte in limpio.split("-") if parte)


def clave(licencia: object = None, repo: object = None) -> str | None:
    """La clave canónica de la restricción conocida, o `None` si no hay restricción registrada."""
    n = _normalizar(licencia)
    if "minimax" in n and "h3" in n:
        return "minimax-h3-community-license-agreement"
    if "qwen" in n and "research" in n:
        return "qwen-research"
    if "qwen" in n and "community" in n:
        return "qwen-community-1.0"
    if "tencent" in n and ("hy" in n.split("-") or "hy-license" in n or "tencent-hy" in n):
        return "tencent-hy-license"
    if "minimax" in n and "music3" in n:
        return "minimax-music3-community-license"
    r = str(repo or "").strip().lower()
    if r in _REPOS:
        return _REPOS[r]
    return None


def restriccion(licencia: object = None, repo: object = None) -> dict | None:
    c = clave(licencia, repo)
    return RESTRICCIONES.get(c) if c else None


def territorios_excluidos(licencia: object = None, repo: object = None) -> frozenset[str]:
    r = restriccion(licencia, repo)
    return frozenset(r["territorios_excluidos"]) if r else frozenset()


def _region_de_locale(valor: object) -> str | None:
    """Región ISO de un locale de macOS: `es_ES` → ES; `en_US@rg=eszzzz` → ES; `en_US@currency=USD` → US.
    Un `rg` presente que no sea una región ISO válida (o sea ZZ, la región desconocida de CLDR) da `None`:
    no se cae a la base porque el atributo manda."""
    if not isinstance(valor, str) or not valor.strip():
        return None
    texto = valor.strip()
    base, _, atributos = texto.partition("@")
    for parte in atributos.split(";"):
        if "=" not in parte:
            continue
        clave_reg, valor_reg = parte.split("=", 1)
        if clave_reg.strip().lower() == "rg":
            region = valor_reg.strip()
            if len(region) < 2 or not region[:2].isalpha():
                return None
            codigo = region[:2].upper()
            return None if codigo == "ZZ" else codigo
    base = base.split(".", 1)[0].replace("-", "_")
    partes = [p for p in base.split("_") if p]
    for parte in partes[1:]:
        if len(parte) == 2 and parte.isalpha():
            return parte.upper()
    return None


def _region_de_preferencias() -> str | None:
    ruta = os.path.expanduser("~/Library/Preferences/.GlobalPreferences.plist")
    try:
        with open(ruta, "rb") as archivo:
            locale = plistlib.load(archivo).get("AppleLocale")
    except (OSError, ValueError, AttributeError, plistlib.InvalidFileException):
        return None
    return _region_de_locale(locale)


def _region_explicita(valor: object) -> tuple[str | None, bool]:
    """La región de `BRIDA_REGION` y si el valor existe y no está en blanco."""
    if not isinstance(valor, str) or not valor.strip():
        return None, False
    region = _region_de_locale(valor)
    if region:
        return region, True
    limpio = valor.strip().upper()
    if len(limpio) == 2 and limpio.isalpha():
        return limpio, True
    return None, True


def region_del_sistema(entorno: dict[str, str] | None = None) -> str | None:
    """Región configurada en el sistema. `BRIDA_REGION` solo se lee cuando quien llama pasa `entorno`
    (pruebas y diagnósticos); el funcionamiento normal lee únicamente las preferencias del sistema."""
    if entorno is not None:
        region, presente = _region_explicita(entorno.get("BRIDA_REGION"))
        if presente:
            return region
    return _region_de_preferencias()


def permitido_en_region(licencia: object = None, repo: object = None, *, region: str | None = None,
                        entorno: dict[str, str] | None = None) -> bool | None:
    """`False` si la licencia excluye la región leída; `None` si tiene restricción y la región no se sabe;
    `True` si no tiene restricción territorial o la región está permitida."""
    excluidos = territorios_excluidos(licencia, repo)
    if not excluidos:
        return True
    actual = region if region is not None else region_del_sistema(entorno)
    if not actual:
        return None
    return actual.upper() not in excluidos


def motivo_no_recomendado(licencia: object = None, repo: object = None, *, codigo: str | None = None,
                          region: str | None = None, entorno: dict[str, str] | None = None) -> str | None:
    """Por qué no se recomienda aquí, o `None` si la licencia no excluye la región leída o no se sabe cuál es."""
    if permitido_en_region(licencia, repo, region=region, entorno=entorno) is not False:
        return None
    actual = region if region is not None else region_del_sistema(entorno)
    r = restriccion(licencia, repo)
    nombre = (r or {}).get("nombre") or str(licencia or repo or "")
    return idioma.texto("licencia_no_permitida_region", codigo=codigo, licencia=nombre, region=actual)


def aviso_region_incierta(licencia: object = None, repo: object = None, *, codigo: str | None = None,
                          region: str | None = None, entorno: dict[str, str] | None = None) -> str | None:
    """Aviso para una licencia con restricción territorial cuando la región no se pudo leer."""
    if permitido_en_region(licencia, repo, region=region, entorno=entorno) is not None:
        return None
    r = restriccion(licencia, repo)
    nombre = (r or {}).get("nombre") or str(licencia or repo or "")
    return idioma.texto("licencia_region_desconocida", codigo=codigo or idioma.resolver(), licencia=nombre)


def ficha(licencia: object = None, repo: object = None, *, codigo: str | None = None,
          region: str | None = None, entorno: dict[str, str] | None = None) -> dict:
    """Lo que hay que decir antes de descargar: la condición, los territorios excluidos y si esta región vale.
    `permitido_en_region` es `None` cuando hay restricción territorial y la región no se pudo leer."""
    c = clave(licencia, repo)
    r = RESTRICCIONES.get(c) if c else None
    idioma_codigo = codigo or idioma.resolver()
    actual = region if region is not None else region_del_sistema(entorno)
    if not r:
        return {"clave": None, "licencia": str(licencia or "") or None, "uso_comercial": None,
                "territorios_excluidos": [], "region": actual, "permitido_en_region": True,
                "aviso": None, "explicacion_region": None}
    excluidos = sorted(r["territorios_excluidos"])
    permitido = permitido_en_region(licencia, repo, region=actual or None, entorno=entorno)
    if not excluidos:
        permitido = True
    nombre = r["nombre"]
    aviso = idioma.texto(r["texto"], codigo=idioma_codigo)
    explicacion = None
    if excluidos:
        explicacion = idioma.texto("licencia_region_explicacion", codigo=idioma_codigo)
        if not actual:
            estado = idioma.texto("licencia_region_desconocida", codigo=idioma_codigo, licencia=nombre)
        elif permitido:
            estado = idioma.texto("licencia_region_permitida", codigo=idioma_codigo, region=actual)
        else:
            estado = idioma.texto("licencia_region_excluida", codigo=idioma_codigo, region=actual)
        aviso = f"{aviso} {estado} {explicacion}"
    return {"clave": c, "licencia": nombre, "uso_comercial": r["uso_comercial"],
            "territorios_excluidos": excluidos, "region": actual, "permitido_en_region": permitido,
            "aviso": aviso, "explicacion_region": explicacion}
