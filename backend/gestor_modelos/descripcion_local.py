"""Lo que se sabe de un modelo sin red: la ficha que vino con sus pesos, su configuración y las piezas que usa."""
from __future__ import annotations

import glob
import os
import re

from . import bibliotecas, idioma, modelo_metadatos, recomendaciones, rutas, util
from .almacenamiento_config import realpath_seguro

MAX_FICHA = 256 * 1024
# De la modalidad que publica el inventario a la plantilla que la explica.
PLANTILLAS = ("texto", "codigo", "embeddings", "imagen", "video", "musica", "audio_voz", "3d")
PIEZAS = (("borrador", ("draft", "draft_gguf")), ("vision", ("mmproj",)))


def _spec(ident) -> dict:
    catalogo = util.leer_json(rutas.CATALOGO, {})
    modelos = catalogo.get("modelos") if isinstance(catalogo, dict) else None
    spec = modelos.get(ident) if isinstance(modelos, dict) and isinstance(ident, str) else None
    return spec if isinstance(spec, dict) else {}


def _del_motor(spec: dict) -> list[dict]:
    """La ficha del motor elegido y la general, en ese orden: lo propio del motor manda."""
    motores = spec.get("motores")
    elegido = motores.get(spec.get("motor_elegido") or spec.get("motor")) if isinstance(motores, dict) else None
    return [x for x in (elegido, spec) if isinstance(x, dict)]


def _carpeta_hub(ruta: str) -> str | None:
    m = re.match(r"(.*?/models--[^/]+?--[^/]+)", ruta)
    return m.group(1) if m else None


def _carpetas(spec: dict, repo: str | None) -> list[str]:
    """Dónde puede estar la ficha: junto a los pesos y en su repositorio de la caché."""
    salida: list[str] = []
    for sub in _del_motor(spec):
        for clave in ("ruta", "modelo_dir", "pesos"):
            valor = sub.get(clave)
            if not isinstance(valor, str) or not valor.startswith(("/", "~/")):
                continue
            real = realpath_seguro(os.path.expanduser(valor))
            if real:
                salida.append(real if os.path.isdir(real) else os.path.dirname(real))
                salida += _instantaneas(_carpeta_hub(real))
    if repo and recomendaciones.RE_REPO.fullmatch(repo):
        salida += _instantaneas(bibliotecas.repositorio(repo))
    return list(dict.fromkeys(salida))


def _instantaneas(carpeta: str | None) -> list[str]:
    return sorted(glob.glob(os.path.join(glob.escape(carpeta), "snapshots", "*"))) if carpeta else []


def _ficha(carpetas: list[str]) -> str:
    for carpeta in carpetas:
        try:
            with open(os.path.join(carpeta, "README.md"), encoding="utf-8", errors="replace") as f:
                return f.read(MAX_FICHA)
        except OSError:
            continue
    return ""


def _cabecera(ficha: str) -> tuple[dict[str, list[str]], str]:
    """({campo: valores}, cuerpo) de la cabecera YAML de una ficha, solo con los campos simples que se usan."""
    if not ficha.startswith("---"):
        return {}, ficha
    yaml, _, cuerpo = ficha[3:].partition("\n---")
    campos: dict[str, list[str]] = {}
    for campo in ("license", "pipeline_tag", "base_model", "base_model_relation", "library_name"):
        m = re.search(rf"^{campo}:[ \t]*([^\n]*)((?:\n[ \t]*-[ \t]+[^\n]+)*)", yaml, re.M)
        if m:
            valores = [m.group(1), *re.findall(r"-[ \t]+([^\n]+)", m.group(2))]
            campos[campo] = [v for v in (x.strip().strip("'\"") for x in valores) if v]
    return campos, cuerpo.lstrip("-\n")


def _arquitectura(spec: dict, carpetas: list[str]) -> str | None:
    config = modelo_metadatos._config_de_spec(spec) if spec else None
    for carpeta in [] if isinstance(config, dict) else carpetas:
        config = util.leer_json(os.path.join(carpeta, "config.json"), None)
        if isinstance(config, dict):
            break
    if not isinstance(config, dict):
        return None
    clases = config.get("architectures")
    valor = clases[0] if isinstance(clases, list) and clases else config.get("model_type")
    return valor if isinstance(valor, str) else None


def _piezas(spec: dict) -> list[dict]:
    """El borrador que acelera al modelo y el proyector con el que ve imágenes, si los declara."""
    salida = []
    for papel, claves in PIEZAS:
        valor = next((sub[c] for sub in _del_motor(spec) for c in claves
                      if isinstance(sub.get(c), str) and sub[c]), None)
        if valor is None:
            continue
        local = valor.startswith(("/", "~/"))
        real = realpath_seguro(os.path.expanduser(valor)) if local else None
        repo = recomendaciones.repo_de_cache(valor) or recomendaciones.repo_de_cache(real)
        if not local and recomendaciones.RE_REPO.fullmatch(valor):
            repo = valor
        presente = bool(real and os.path.exists(real)) if local else bool(
            repo and _instantaneas(bibliotecas.repositorio(repo)))
        salida.append({"papel": papel, "nombre": repo or os.path.basename(valor.rstrip("/")), "repo": repo,
                       "instalado": presente})
    return salida


def reunir(ident, tarjeta: dict) -> dict:
    """`tarjeta` completada con lo local (nunca pisa lo que ya trae), más `bases`, `piezas` y la modalidad."""
    spec = _spec(ident)
    repo = tarjeta.get("repo") if isinstance(tarjeta.get("repo"), str) else None
    carpetas = _carpetas(spec, repo or (recomendaciones.repo_de(spec) if spec else None))
    cabecera, cuerpo = _cabecera(_ficha(carpetas))
    completa = dict(tarjeta)
    if not any(tarjeta.get(c) for c in ("descripcion", "descripcion_civitai", "model_card_markdown", "model_card")):
        completa["model_card"] = cuerpo.strip() or None
    if not any(tarjeta.get(c) for c in ("arquitectura", "gguf_architecture", "architecture")):
        completa["arquitectura"] = _arquitectura(spec, carpetas)
    if not any(tarjeta.get(c) for c in ("licencia", "license", "licencia_hf")):
        completa["licencia"] = next(iter(cabecera.get("license", [])), None)
    modalidades = [m for m in str(tarjeta.get("modalidades") or "").split(",") if m]
    if not modalidades and spec:
        modalidades = ["texto"] + (["multimodal"] if any(sub.get("vision") for sub in _del_motor(spec)) else [])
    return {"tarjeta": {k: v for k, v in completa.items() if v is not None}, "modalidades": modalidades,
            "bases": [b for b in cabecera.get("base_model", []) if recomendaciones.RE_REPO.fullmatch(b)],
            "piezas": _piezas(spec)}


def describir(modalidades: list[str], codigo: str) -> dict[str, str]:
    """{resumen, uso} de un modelo por lo que hace; vacío si no se sabe ni eso."""
    ve = "multimodal" in modalidades and modalidades[0] in ("texto", "multimodal")
    clave = "vision" if ve else next((m for m in modalidades if m in PLANTILLAS), None)
    if clave is None:
        return {}
    return {"resumen": idioma.texto(f"modelo_es_{clave}", codigo=codigo),
            "uso": idioma.texto(f"modelo_sirve_{clave}", codigo=codigo)}
