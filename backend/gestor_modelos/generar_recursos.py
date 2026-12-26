"""Catálogo de recursos del Estudio: inventario, procedencia, requisitos de memoria y contrato de recursos."""
from __future__ import annotations

import json
import os
import re
import time

from . import bibliotecas, cache_hf, cantidades, hardware, motores, pesos_estado, rutas, util
from .generar_familias import (
    _RE_FLUX3, _candidatos_codificador_h3, _candidatos_modelo_bajo, _es_peso_de_difusion, _familia,
    _familia_por_cabecera, _metadatos_lora, _nombre_visible, _origen_recurso, _palabras_trigger, base_de_mflux,
    fps_de_plantilla,
)
from .generar_reglas import (
    _RE_CIVITAI_EN_HF, CONSENTIMIENTOS, EXTENSIONES, MAX_ENTRADA_BYTES, MOTORES, REVISION, SHA256, VERSION_CONTRATO,
    _primer_salto, plantillas,
)
from .generar_turno import _bytes_en_mps, _familia_memoria, memoria_suficiente, necesidad_bytes

# Piezas que ComfyUI carga por carpeta y que la caché de HF tiene sin enlazar en AI/imagen (Comfy-Org/ Wan-2.2,
# Comfy-Org/MiniMax-H3…). Los loras de esos repos no entran: su aplicación va por otra vía.
CARPETAS_CACHE_VIDEO = ("diffusion_models", "text_encoders", "vae")


def _base_modelo(familia: str | None, repo: str | None) -> str | None:
    """Base de un derivado de MiniMax H3. Un DiT con la firma de MiniMax H3 que no sale de un repo de MiniMax H3
    (Sulphur-3) es un ajuste suyo; el de la propia MiniMax H3 no declara base. Lo decide la firma de los tensores,
    nunca el nombre."""
    if familia == "h3" and repo and "minimax-h3" not in repo.lower().replace("_", "-"):
        return "MiniMax H3"
    return None


def _es_repo_por_componentes(snap: str) -> bool:
    """Un repo guardado por componentes: diffusers (`model_index.json`) o MFLUX (`transformer/` y `vae/`, como deja
    `mflux` al bajar un Flux). Sus pesos no son los que ComfyUI carga por carpeta: su `vae/` es de otra arquitectura
    y MFLUX los carga por su cuenta. Es el mismo criterio en todo el inventario."""
    return os.path.isfile(os.path.join(snap, "model_index.json")) or (
        os.path.isdir(os.path.join(snap, "transformer")) and os.path.isdir(os.path.join(snap, "vae")))


def _revisiones_de_cache(carpeta_repo: str, snaps: str) -> list[str]:
    """Revisiones vivas de un repo de la caché de HF: las que apuntan sus `refs/<rama>` (así resuelve `huggingface_hub`
    qué instantánea está en cada rama, y lo que queda de una revisión antigua ya no se cuenta). Sin `refs/` —o si no
    apuntan a ninguna instantánea— se usan todas las que hay, como en las cachés bajadas sin rama."""
    refs = os.path.join(carpeta_repo, "refs")
    apuntadas = set()
    if os.path.isdir(refs):
        for nombre in sorted(os.listdir(refs)):
            try:
                with open(os.path.join(refs, nombre), encoding="utf-8") as f:
                    rev = f.read(64).strip()
            except OSError:
                continue
            if REVISION.fullmatch(rev) and os.path.isdir(os.path.join(snaps, rev)):
                apuntadas.add(rev)
    if apuntadas:
        return sorted(apuntadas)
    return sorted(os.listdir(snaps)) if os.path.isdir(snaps) else []


def _no_responde(ruta: str) -> bool:
    """¿Mirar `ruta` obligaría a tocar un almacenamiento que no responde? (fallo cerrado: no se mira)."""
    from .almacenamiento_config import inaccesible
    return inaccesible(ruta)


def _recursos_cache_video(hub: str, ya_enlazados: set[str], ids_ocupados: set[str]) -> list[dict]:
    """Pesos de difusión, VAE y codificador de texto de la caché de HF que AI/imagen aún no enlaza. Solo lectura: ni
    enlaza ni descarga (`_enlazar_cache` lo hace al generar). Se identifican igual que lo enlazado: sha256 del blob
    (LFS) y procedencia del repo y la revisión que apunta `refs/`. Un repo por componentes (diffusers o MFLUX) queda
    fuera: su `vae/` no es una pieza de ComfyUI. Solo cuenta lo que está bajo `<carpeta>/` o `split_files/<carpeta>/`."""
    res = []
    if _no_responde(hub) or not os.path.isdir(hub):
        return res
    for carpeta_repo in sorted(os.listdir(hub)):
        if not carpeta_repo.startswith("models--"):
            continue
        repo = carpeta_repo[len("models--"):].replace("--", "/", 1)
        snaps = os.path.join(hub, carpeta_repo, "snapshots")
        for rev in _revisiones_de_cache(os.path.join(hub, carpeta_repo), snaps):
            snap = os.path.join(snaps, rev)
            if not REVISION.fullmatch(rev) or _es_repo_por_componentes(snap):
                continue
            for raiz in (snap, os.path.join(snap, "split_files")):
                for carpeta in CARPETAS_CACHE_VIDEO:
                    dir_c = os.path.join(raiz, carpeta)
                    for nombre in sorted(os.listdir(dir_c)) if os.path.isdir(dir_c) else []:
                        if nombre.startswith(".") or not nombre.lower().endswith((".safetensors", ".sft")):
                            continue
                        ruta = os.path.join(dir_c, nombre)
                        real = os.path.realpath(ruta)
                        id_ = f"{carpeta}/huggingface/{nombre}"
                        if os.path.normcase(real) in ya_enlazados or id_ in ids_ocupados \
                                or not os.path.isfile(real) or not rutas.dentro_nvme(real):
                            continue
                        sha = cache_hf.sha256_de(ruta)
                        familia = _familia(None, nombre)
                        familia_fuente = "nombre" if familia else None
                        if familia is None:   # la cabecera se lee por la ruta con extensión (el blob no la tiene)
                            familia = _familia_por_cabecera(ruta)
                            familia_fuente = "cabecera" if familia else None
                        ids_ocupados.add(id_)
                        res.append({
                            "id": id_, "carpeta": carpeta, "motor": "comfyui", "nombre": nombre, "archivo": nombre,
                            "bytes": os.path.getsize(real), "sha256": sha, "base": None, "base_modelo": _base_modelo(familia, repo),
                            "familia": familia, "familia_fuente": familia_fuente, "origen": "huggingface",
                            "repo": repo, "revision": rev, "marcas": {"minor": False, "poi": False, "nsfw": False},
                            "verificado": sha is not None, "palabras": [], "enlazado": False,
                            # Ruta del snapshot (con su extensión; el blob del sha no la tiene): se lee a través del enlace.
                            "ruta_real": ruta})
    return res


def _enlazar_cache(recurso: dict) -> dict:
    """Un peso que solo está en la caché de HF se enlaza en su carpeta de ComfyUI, con su sidecar `.hf.json` (la misma
    procedencia que deja `descargas`), antes de generar: ComfyUI solo ve AI/imagen. Nunca copia ni mueve."""
    if recurso.get("enlazado", True) or not recurso.get("ruta_real"):
        return recurso
    destino_dir = os.path.join(rutas.IMAGEN, recurso["carpeta"], "huggingface")
    os.makedirs(destino_dir, exist_ok=True)
    # Al blob del repositorio, que dice de quién es: el del almacén común es de varios.
    blob = cache_hf.blob_de(recurso["ruta_real"])
    destino = blob.ruta if blob else os.path.realpath(recurso["ruta_real"])
    enlace = os.path.join(destino_dir, recurso["archivo"])
    if os.path.lexists(enlace) and os.path.realpath(enlace) != os.path.realpath(destino):
        # Mismo nombre, otro peso: se distingue por revisión.
        base, ext = os.path.splitext(enlace)
        enlace = f"{base}-{str(recurso.get('revision') or '')[:8]}{ext}"
    if not os.path.lexists(enlace):
        bibliotecas.enlazar(destino, enlace)
    if not os.path.lexists(enlace + ".hf.json"):
        util.guardar_json(enlace + ".hf.json", {"origen": "huggingface", "repo": recurso.get("repo"),
                                                "revision": recurso.get("revision"), "archivo": recurso["archivo"],
                                                "fecha": time.strftime("%F %T")}, 0o644)
    return {**recurso, "id": os.path.relpath(enlace, rutas.IMAGEN), "enlazado": True}


def recursos() -> list[dict]:
    """Lo que el Estudio puede usar. Uno cortado o al que le falta una parte no: ofrecerlo acabaría en un error a mitad de la creación."""
    return [r for r in en_disco() if pesos_estado.sin_danos(donde(r))]


def danados() -> list[dict]:
    """Lo que está en el disco y no se ofrece porque sus archivos están cortados o estropeados."""
    return [r for r in en_disco() if os.path.exists(ruta := donde(r)) and not pesos_estado.sin_danos(ruta)]


def en_disco() -> list[dict]:
    """Modelos y recursos de imagen en la carpeta `imagen/` de cada biblioteca (siguiendo los enlaces de la caché de HF,
    como ComfyUI), los pesos de vídeo y sus piezas de la caché de HF aún sin enlazar y los repos Flux de la caché de HF
    para MFLUX. Nunca sale de las bibliotecas de la persona ni mira archivos ocultos."""
    res = []
    carpetas = [b.imagen for b in bibliotecas.todas()]
    por_realpath: dict[str, tuple[int, tuple[int, ...]]] = {}
    ids: set[str] = set()
    # Un almacenamiento que no responde no se recorre: sus recursos no aparecen (la app los vuelve a ver al volver).
    for raiz, dirpath, dirs, archivos in ((raiz, *paso) for raiz in carpetas
                                          if not _no_responde(raiz) and os.path.isdir(raiz)
                                          for paso in os.walk(raiz, followlinks=True)):
        dirs[:] = sorted(d for d in dirs if not d.startswith("."))
        for nombre in sorted(archivos):
            if nombre.startswith(".") or not nombre.lower().endswith(EXTENSIONES):
                continue
            ruta = os.path.join(dirpath, nombre)
            real = os.path.realpath(ruta)
            if not rutas.dentro_nvme(real) or not os.path.isfile(real):
                continue
            rel = os.path.relpath(ruta, raiz)
            if rel in ids:   # la misma ruta en dos bibliotecas: vale la primera, que es la que abre `bibliotecas.imagen`
                continue
            ids.add(rel)
            partes = rel.split(os.sep)
            ficha = util.leer_json(ruta + ".civitai.json", {}) or {}
            hf = util.leer_json(ruta + ".hf.json", {}) or {}
            sha = str(ficha.get("sha256") or "").lower() or cache_hf.sha256_de(ruta)
            if sha is None and partes[0] == "loras":
                # LoRA publicada por Brida (entrenamiento local): no trae ficha de Civitai ni es
                # un blob; su sidecar de procedencia guarda el sha256 del archivo escrito. Así el Estudio la ve.
                entrenamiento = util.leer_json(ruta + ".entrenamiento.json", None)
                if isinstance(entrenamiento, dict) and SHA256.fullmatch(str(entrenamiento.get("sha256") or "")):
                    sha = str(entrenamiento["sha256"]).lower()
            base = (ficha.get("baseModel") or hf.get("baseModel") or hf.get("base_model")
                    or hf.get("base") or None)
            familia = "upscaler" if partes[0] == "upscale_models" else _familia(base, nombre)
            familia_fuente = "base_civitai" if base else None
            if familia is None:
                # Cuando ni la ficha ni el nombre dicen la familia, manda el contenido del archivo.
                familia = _familia_por_cabecera(ruta)
                if familia is not None:
                    familia_fuente = "cabecera"
            elif familia_fuente is None and familia != "upscaler":
                familia_fuente = "nombre"
            repo = hf.get("repo") or (ficha.get("espejo") or {}).get("repo") or cache_hf.repo_de(ruta)
            recurso = {
                "id": rel, "carpeta": partes[0], "motor": "comfyui",
                "nombre": _nombre_visible(ruta, nombre, ficha, partes[0]),
                "archivo": nombre, "bytes": os.path.getsize(real), "sha256": sha, "base": base,
                "familia": familia, "familia_fuente": familia_fuente,
                "origen": _origen_recurso(ficha, hf, partes),
                "repo": repo,
                "revision": hf.get("revision") or (ficha.get("espejo") or {}).get("commit"),
                "marcas": {k: bool(ficha.get(k)) for k in ("minor", "poi", "nsfw")},
                # Aditivo: False si viene de Civitai (por un espejo de HF) sin ficha verificada.
                "verificado": not (ficha.get("sin_verificar") or (not ficha and _RE_CIVITAI_EN_HF.search(_primer_salto(ruta)))),
                "palabras": _palabras_trigger(ficha, hf),
                # Aditivo: ya enlazado en AI/imagen; `ruta_real` es el archivo que se lee.
                "enlazado": True, "ruta_real": ruta, "base_modelo": _base_modelo(familia, repo)}
            if partes[0] == "loras":
                recurso.update(_metadatos_lora(ficha, hf))
            # Varias rutas pueden apuntar al mismo peso. Se mantiene la ficha más informativa;
            # en empate conserva la primera ruta ordenada para que el id sea estable.
            prioridad = (
                int(bool(ficha.get("nombre"))), int(bool(hf.get("repo"))), int(bool(base)),
                int(bool(sha)), len(recurso["palabras"]), int(recurso["nombre"] != recurso["archivo"]),
            )
            clave = os.path.normcase(real)
            anterior = por_realpath.get(clave)
            if anterior is None:
                por_realpath[clave] = (len(res), prioridad)
                res.append(recurso)
            else:
                # El mismo peso enlazado en dos carpetas sigue siendo una sola entrada, la más informativa (regla
                # vigente). Quien pierde cede su procedencia (repo y revisión) para no perder la base de HF.
                previo = res[anterior[0]]
                nuevo_gana = prioridad > anterior[1]
                ganador, perdedor = (recurso, previo) if nuevo_gana else (previo, recurso)
                for campo in ("repo", "revision"):
                    ganador[campo] = ganador.get(campo) or perdedor.get(campo)
                if nuevo_gana:
                    res[anterior[0]] = recurso
                    por_realpath[clave] = (anterior[0], prioridad)
    for hub in bibliotecas.hubs():
        ids = {r["id"] for r in res}
        de_la_cache = _recursos_flux(hub) + _recursos_cache_video(hub, set(por_realpath), set(ids)) \
            + recursos_audio(hub) + _recursos_ace_music(hub)
        res += [r for r in de_la_cache if r["id"] not in ids]
    return res


def donde(r: dict) -> str:
    """El archivo de un recurso o, si es un repositorio entero, la carpeta de su revisión."""
    m = _RE_ID_HF.fullmatch(str(r.get("id") or ""))
    return bibliotecas.snapshot(m.group(1), r["revision"]) if m else r["ruta_real"]


def repo_de_recurso(r: dict) -> str | None:
    """El repositorio de Hugging Face de un recurso. Los de MFLUX, MLX-Audio y ACE Music son un repositorio entero y lo
    llevan en su id (`hf:org/modelo@revisión`)."""
    if r.get("repo"):
        return str(r["repo"])
    m = _RE_ID_HF.fullmatch(str(r.get("id") or ""))
    return m.group(1) if m else None


def _recursos_flux(hub: str) -> list[dict]:
    """Los repos Flux de una caché de HF que sabe cargar MFLUX."""
    res = []
    for carpeta in sorted(os.listdir(hub)) if not _no_responde(hub) and os.path.isdir(hub) else []:
        if not carpeta.startswith("models--") or "flux" not in carpeta.lower():
            continue
        snaps = os.path.join(hub, carpeta, "snapshots")
        for rev in sorted(os.listdir(snaps)) if os.path.isdir(snaps) else []:
            snap = os.path.join(snaps, rev)
            # Diffusers (model_index.json) o pesos guardados por MFLUX (transformer/ y vae/ por componentes).
            if not REVISION.fullmatch(rev) or not _es_repo_por_componentes(snap):
                continue
            repo = carpeta[len("models--"):].replace("--", "/", 1)
            total = sum(os.path.getsize(os.path.join(d, f)) for d, _, fs in os.walk(snap, followlinks=True) for f in fs)
            res.append({"id": f"hf:{repo}@{rev}", "carpeta": "huggingface", "motor": "mflux", "nombre": repo,
                        "archivo": None, "bytes": total, "sha256": None, "revision": rev, "base": None,
                        "familia": "flux3" if _RE_FLUX3.search(repo.lower()) else (
                            "flux2" if re.search(r"flux[._-]?2|klein", repo, re.I) else "flux"),
                        "origen": "huggingface", "marcas": {"minor": False, "poi": False, "nsfw": False},
                        "palabras": [], "verificado": True})
    return res


def familia_audio(config: dict, repo: str) -> str | None:
    """Familia de un modelo de mlx-audio por su `config.json` (y Kokoro, que no declara `model_type`, por su forma y
    su nombre)."""
    tipo = str(config.get("model_type") or "")
    if tipo == "qwen3_tts":
        return {"custom_voice": "qwen3_tts_custom", "base": "qwen3_tts_base"}.get(str(config.get("tts_model_type") or ""))
    if tipo == "qwen3_asr":   # el alineador forzado declara el mismo tipo, pero no transcribe
        pensador = config.get("thinker_config")
        alineador = isinstance(pensador, dict) and pensador.get("model_type") == "qwen3_forced_aligner"
        return None if alineador else tipo
    if tipo in ("cohere_asr_v2", "voxtral_realtime", "whisper", "minimax_music3", "gradium_phonon_tts"):
        return tipo
    if not tipo and "istftnet" in config and "kokoro" in repo.lower():
        return "kokoro"
    return None


PHONON_VOCES_45 = ["Tilly", "Reuben", "Sterling", "Russell", "Toby", "Harper", "Marlowe", "Brooklyn", "Freya"]
PHONON_IDIOMAS_MULTILINGUE = ["en", "fr", "de", "es", "pt"]


def _idiomas_phonon(repo: str) -> list[str]:
    """Los repos Phonon fijan el idioma; solo 40M-multilingual cubre cinco idiomas."""
    nombre = repo.rsplit("/", 1)[-1].lower()
    if nombre == "phonon-40m-multilingual":
        return list(PHONON_IDIOMAS_MULTILINGUE)
    m = re.search(r"phonon-[0-9.]+m-([a-z]{2})(?:-|$)", nombre)
    return [m.group(1)] if m else []


def _voces_phonon(repo: str, config: dict) -> list[str]:
    """Lee las voces declaradas en el LUT `voice_name`; usa el respaldo solo si falta en el snapshot."""
    tabla = config.get("voice_name")
    nombres = tabla.keys() if isinstance(tabla, dict) else tabla if isinstance(tabla, list) else []
    voces = sorted({n.strip() for n in nombres if isinstance(n, str) and n.strip() and len(n) <= 80
                    and not any(ord(c) < 32 or ord(c) == 127 for c in n)})
    if voces:
        return voces
    nombre = repo.rsplit("/", 1)[-1].lower()
    # La ficha gated no permite contrastar aquí este respaldo con los pesos reales.
    return list(PHONON_VOCES_45) if nombre == "phonon-4.5m-en-9voices" else ["default"]


def recursos_audio(hub: str) -> list[dict]:
    """Los repos de la caché de HF que sirve mlx-audio (voz y música), con sus voces e idiomas si los declaran."""
    res = []
    for carpeta in sorted(os.listdir(hub)) if not _no_responde(hub) and os.path.isdir(hub) else []:
        if not carpeta.startswith("models--"):
            continue
        repo = carpeta[len("models--"):].replace("--", "/", 1)
        snaps = os.path.join(hub, carpeta, "snapshots")
        for rev in sorted(os.listdir(snaps)) if os.path.isdir(snaps) else []:
            snap = os.path.join(snaps, rev)
            config = util.leer_json(os.path.join(snap, "config.json"), None) if REVISION.fullmatch(rev) else None
            familia = familia_audio(config, repo) if isinstance(config, dict) else None
            # Las instantáneas de Parakeet no declaran `model_type` de mlx-audio; se reconocen por su nombre de repo y
            # por las piezas que el cargador necesita (config.json y model.safetensors).
            motor = "mlx-audio"
            if (
                not familia
                and isinstance(config, dict)
                and "parakeet" in repo.lower()
                and os.path.isfile(os.path.join(snap, "model.safetensors"))
            ):
                familia, motor = "parakeet", "parakeet-mlx"
            if not familia or not any(n.endswith(".safetensors") for n in os.listdir(snap)):
                continue
            voces, idiomas = [], []
            talker = config.get("talker_config") or {}
            if familia == "qwen3_tts_custom":
                voces = sorted(talker.get("spk_id") or {})
            if familia.startswith("qwen3_tts"):
                idiomas = ["auto"] + [i for i in (talker.get("codec_language_id") or {}) if "_" not in i]
            if familia == "kokoro":
                carpeta_voces = os.path.join(snap, "voices")
                voces = sorted(n[:-len(".safetensors")] for n in (os.listdir(carpeta_voces) if os.path.isdir(carpeta_voces)
                                                                 else []) if n.endswith(".safetensors"))
                idiomas = sorted(KOKORO_IDIOMAS)
            if familia == "gradium_phonon_tts":
                voces = _voces_phonon(repo, config)
                idiomas = _idiomas_phonon(repo)
            total = sum(os.path.getsize(os.path.join(d, f)) for d, _, fs in os.walk(snap, followlinks=True) for f in fs)
            res.append({"id": f"hf:{repo}@{rev}", "carpeta": "huggingface", "motor": motor, "nombre": repo,
                        "archivo": None, "bytes": total, "sha256": None, "revision": rev, "base": None,
                        "familia": familia, "origen": "huggingface",
                        "marcas": {"minor": False, "poi": False, "nsfw": False}, "palabras": [], "verificado": True,
                        "voces": voces, "idiomas": idiomas})
    return res


# Kokoro sin red: solo los idiomas que misaki resuelve por espeak (el inglés pide spacy y un modelo que se descarga).
KOKORO_IDIOMAS = {"e": "español", "f": "francés", "h": "hindi", "i": "italiano", "p": "portugués de Brasil"}


_RE_ID_HF = re.compile(r"hf:([^@]+)@([0-9a-f]{40})")
_RE_SNAP_HF = re.compile(r"/models--([^/]+?)--([^/]+)/snapshots/([0-9a-f]{40})/(.+)$")


def _licencia_readme(snapshot: str) -> str | None:
    """La licencia de la cabecera YAML del README de una instantánea de HF, si se bajó."""
    try:
        with open(os.path.join(snapshot, "README.md"), encoding="utf-8", errors="replace") as f:
            cabecera = f.read(8192)
    except OSError:
        return None
    if not cabecera.startswith("---"):
        return None
    m = re.search(r"^license:\s*([^\n]+)$", cabecera.split("\n---", 1)[0], re.M)
    return m.group(1).strip().strip("'\"")[:80] if m else None


def procedencia(r: dict) -> dict:
    """De dónde viene un recurso (fuente, repo y revisión o ids de Civitai) y su licencia como dato, sin avisos (la
    app es privada)."""
    vacia = {"fuente": r.get("origen") or "local", "repo": None, "revision": None, "archivo": None, "modelo_id": None,
             "version_id": None, "licencia": None}
    if r.get("motor") == "comfyui" and not r.get("enlazado", True):   # Solo en la caché de HF
        snap = bibliotecas.snapshot(str(r.get("repo") or ""), str(r.get("revision") or ""))
        return {**vacia, "fuente": "huggingface", "repo": r.get("repo"), "revision": r.get("revision"),
                "archivo": r.get("archivo"), "licencia": _licencia_readme(snap)}
    if r.get("motor") == "comfyui":
        ruta = bibliotecas.imagen(r["id"])
        ficha = util.leer_json(ruta + ".civitai.json", {}) or {}
        if ficha:
            if str(ficha.get("origen") or "").lower() in ("hf", "huggingface"):
                hfj = util.leer_json(ruta + ".hf.json", {}) or {}
                return {**vacia, "fuente": "huggingface",
                        "repo": ficha.get("repo") or hfj.get("repo"),
                        "revision": ficha.get("revision") or hfj.get("revision"),
                        "archivo": ficha.get("archivo") or hfj.get("archivo"),
                        "licencia": ficha.get("licencia") or hfj.get("licencia")}
            espejo = ficha.get("espejo") or {}
            return {**vacia, "fuente": "civitai", "modelo_id": ficha.get("modelo_id"), "version_id": ficha.get("version_id"),
                    "repo": espejo.get("repo"), "revision": espejo.get("commit"), "archivo": ficha.get("archivo"),
                    "licencia": ficha.get("licencia")}
        hfj = util.leer_json(ruta + ".hf.json", {}) or {}
        if hfj:
            return {**vacia, "fuente": "huggingface", "repo": hfj.get("repo"), "revision": hfj.get("revision"),
                    "archivo": hfj.get("archivo"), "licencia": hfj.get("licencia")}
        m = _RE_SNAP_HF.search(_primer_salto(ruta))
        if m:
            snap = bibliotecas.snapshot(f"{m.group(1)}/{m.group(2)}", m.group(3))
            return {**vacia, "fuente": "huggingface", "repo": f"{m.group(1)}/{m.group(2)}", "revision": m.group(3),
                    "archivo": m.group(4), "licencia": _licencia_readme(snap)}
        return vacia
    m = _RE_ID_HF.fullmatch(str(r.get("id") or ""))
    if m:
        snap = bibliotecas.snapshot(m.group(1), m.group(2))
        return {**vacia, "fuente": "huggingface", "repo": m.group(1), "revision": m.group(2),
                "licencia": _licencia_readme(snap)}
    return vacia


def _requisitos_de_plantilla(r: dict, primera: dict, lista: list[dict], cabe_ahora) -> dict | None:
    """Requisitos de memoria del recurso `r` para UNA plantilla. Cada plantilla tiene los suyos; la familia
    de vídeo de un modelo no se aplica a su plantilla de imagen."""
    comp = {}
    for rol, c in (primera.get("componentes") or {}).items():
        if rol == "modelo_bajo":
            cands = _candidatos_modelo_bajo(c, r, lista)
        elif c.get("familia"):   # el contrato siempre trae la clave; con None no hay familia que comparar
            cands = [x for x in lista if x.get("carpeta") == c["carpeta"]
                     and x.get("familia") == c["familia"]]
            if rol == "codificador":
                cands = _candidatos_codificador_h3(r, cands)
        else:   # plantillas como Wan: el componente se resuelve por sus oficiales, igual que en _componentes
            from . import componentes as comp_mod
            cands = [x for _, x in comp_mod.candidatos(c, lista)]
        if cands:
            elegido = max(cands, key=lambda x: int(x.get("bytes") or 0))
            comp[rol] = {"bytes": int(elegido.get("bytes") or 0),
                         "bytes_mps": _bytes_en_mps(elegido, primera["motor"]),
                         "id": elegido.get("id"), "familia": elegido.get("familia")}
    receta = {"tipo": primera["tipo"], "motor_id": primera["motor"],
              "modelo": {"bytes": int(r.get("bytes") or 0), "id": r.get("id"), "familia": r.get("familia")},
              "componentes": comp, "loras": [], "parametros": {}}
    try:
        faltan = sorted(set(primera.get("componentes") or {}) - set(comp))
        estimada = necesidad_bytes(receta) if not faltan else None
        if estimada is not None:
            cabe, motivo = cabe_ahora(estimada)
        else:
            cabe, motivo = False, "faltan componentes" if faltan else "sin cálculo para esta modalidad"
        if faltan:
            motivo = "faltan componentes: " + ", ".join(faltan)
        familia_mem = _familia_memoria(receta)
        base_mem = int(familia_mem.get("base_gib", 0) * (1024 ** 3)) if familia_mem else None
        pesos_mem = (int(familia_mem["factor"] * (int(r.get("bytes_mps") or 0)
                       + sum(int(c.get("bytes_mps") or c.get("bytes") or 0) for c in comp.values())))
                     if familia_mem else None)
        por_mpx_mem = int(familia_mem["trabajo_mpx"] * (1024 ** 3)) if familia_mem else None
        return {"memoria_estimada_bytes": estimada, "plantilla": primera["id"],
                           "memoria_base_bytes": base_mem,
                           "memoria_pesos_bytes": pesos_mem,
                           "memoria_por_mpx_bytes": por_mpx_mem,
                           "factor_pesos": (float(familia_mem["factor"]) if familia_mem else None),
                           "familia_memoria": (familia_mem.get("clave") if familia_mem else None),
                           "con_componentes": sorted(comp), "cabe_ahora": cabe,
                           "motivo_cabe": motivo or None,
                           "nota": "estimación con los componentes compatibles de mayor tamaño; se valida otra vez antes de generar"}
    except Exception:   # noqa: BLE001
        return None


def _enriquecer(lista: list[dict], tpl: list[dict]) -> None:
    """Procedencia, licencia, cuantización, de dónde sale la familia, requisitos de memoria y, en las LoRA, con qué
    modelos encajan y por qué."""
    from . import benchmark_multimedia
    por_id = {p["id"] + "@v" + str(p["version"]): p for p in tpl}
    modelos = [x for x in lista if x.get("carpeta") != "loras" and (
        x.get("plantillas") or any(c.get("componente") == "modelo_bajo" for c in (x.get("componente_de") or [])))]
    # La misma lectura de memoria sirve para todos los modelos del inventario; se memoiza por cifra para no
    # repetir vm_stat y la reserva de chats decenas de veces en una sola consulta.
    cache_cabe: dict[int, tuple[bool, str]] = {}

    def cabe_ahora(estimada: int) -> tuple[bool, str]:
        if estimada not in cache_cabe:
            cache_cabe[estimada] = memoria_suficiente(estimada)
        return cache_cabe[estimada]

    for r in lista:
        # Misma cifra de pesos que usa `necesidad_bytes`: la app suma la receta sin repetir la regla de fp8 en MPS.
        r["bytes_mps"] = _bytes_en_mps(r, r.get("motor"))
        r["procedencia"] = procedencia(r)
        # La licencia que el registro pide aceptar manda sobre la del README del repo.
        r["licencia"] = r.get("licencia") or r["procedencia"]["licencia"]
        r["cuantizacion"] = benchmark_multimedia.cuantizacion(r.get("archivo"), r.get("id"))
        r["familia_fuente"] = r.get("familia_fuente") or (
            "base_civitai" if r.get("base") else "config" if r.get("motor") == "mlx-audio"
            else "nombre" if r.get("familia") else None)
        r["requisitos"] = None
        r["requisitos_por_plantilla"] = {}
        if r.get("carpeta") != "loras":
            validas = [q for q in (por_id.get(k) for k in r.get("plantillas") or []) if q]
            for pos, p in enumerate(validas):
                req = _requisitos_de_plantilla(r, p, lista, cabe_ahora)
                if pos == 0:
                    r["requisitos"] = req
                if req is not None:
                    r["requisitos_por_plantilla"][p["id"]] = req
        if r.get("carpeta") == "loras":
            # Una LoRA puede aplicarse a más de un modelo del mismo flujo (Wan 2.2 A14B la admite en el
            # experto alto y en el bajo). Las familias válidas salen de `lora_modelos` de las plantillas, sin
            # comparar nombres ni deducir nada por el archivo.
            familias = {r["familia"]} if r.get("familia") else set()
            for p in tpl:
                for conf in (p.get("lora_modelos") or {}).values():
                    if r.get("familia") and r["familia"] in (conf.get("familias") or []):
                        familias.update(conf.get("familias") or [])
            fuente = {"base_civitai": "su base de Civitai",
                      "cabecera": "su cabecera safetensors"}.get(r.get("familia_fuente"), "su nombre")
            if len(familias) > 1:
                motivo = ("el flujo de dos modelos la admite en " + ", ".join(sorted(familias))
                          + f"; la familia de la LoRA sale de {fuente}")
            else:
                motivo = (f"misma familia ({r.get('familia')}): la de la LoRA sale de {fuente}"
                          " y el modelo la declara")
            r["compatible_con"] = [
                {"modelo": m["id"], "familia": r.get("familia"), "motivo": motivo}
                for m in modelos if m.get("familia") in familias]


def completar_procedencia_hf(*, info=None) -> list[str]:
    """Escribe el sidecar `.hf.json` de los archivos de ComfyUI que bajó `planificar` antes de que existiera
    (procedencia por su enlace a la caché de HF y licencia por la API de HF). Devuelve los ids completados."""
    from . import hf
    hechos = []
    for r in recursos():
        if r.get("motor") != "comfyui" or not r.get("enlazado", True):   # Sin enlace no hay sidecar que completar
            continue
        ruta = bibliotecas.imagen(r["id"])
        if os.path.exists(ruta + ".civitai.json") or os.path.exists(ruta + ".hf.json"):
            continue
        m = _RE_SNAP_HF.search(_primer_salto(ruta))
        if not m:
            continue
        repo = f"{m.group(1)}/{m.group(2)}"
        try:
            datos = (info or hf.info_modelo)(repo, m.group(3))
        except Exception:   # noqa: BLE001
            datos = {}
        util.guardar_json(ruta + ".hf.json", {"origen": "huggingface", "repo": repo, "revision": m.group(3),
                                              "archivo": m.group(4), "licencia": (datos or {}).get("licencia"),
                                              "gated": (datos or {}).get("gated"), "fecha": time.strftime("%F %T"),
                                              "completado_despues": True}, 0o644)
        hechos.append(r["id"])
    return hechos


def _modelo_sirve_para(r: dict, p: dict) -> bool:
    """Un recurso puede ser el modelo de una plantilla: mismo motor y familia y, en ComfyUI, en la carpeta que
    declara la plantilla o, si el archivo demuestra ser un peso de difusión, en `diffusion_models` (una
    variante de MiniMax H3 guardada en checkpoints se enlaza al generar como cualquier peso de `UNETLoader`)."""
    if r.get("motor") != p.get("motor") or not p.get("requiere_modelo"):
        return False
    if r.get("familia") not in (p.get("familias") or []):
        return False
    if r.get("motor") == "mflux":
        # La plantilla solo sirve si el repo parte de uno de sus modelos base (el ControlNet Canny es el de
        # FLUX.1-dev); antes se ofrecía y la generación fallaba al no saber de qué modelo partía.
        try:
            base_de_mflux(str(r.get("id") or "").removeprefix("hf:").split("@", 1)[0], p)
        except RuntimeError:
            return False
        return True
    if r.get("motor") != "comfyui" or r.get("carpeta") == p.get("carpeta_modelo"):
        return True
    return p.get("carpeta_modelo") == "diffusion_models" and _es_peso_de_difusion(
        r.get("ruta_real") or bibliotecas.imagen(r.get("id") or ""))


def _comparativa_stt() -> dict:
    """El estado de la comparación STT (medido o pendiente), leído sin romper el contrato de recursos."""
    try:
        from . import comparativa_stt

        return comparativa_stt.estado()
    except Exception:  # noqa: BLE001
        return {"estado": "pendiente", "motivo": "sin medición"}


def recursos_contrato() -> dict:
    """`generar-recursos --json`: lo que el Estudio puede usar ya, con las plantillas y los motores instalados."""
    try:
        lista = recursos()
        todas = plantillas().values()
        tpl = [{**{k: p.get(k) for k in ("id", "version", "motor", "nombre", "tipo", "modo", "familias", "descripcion",
                                         "descripcion_en", "descripcion_zh", "modelo_recomendado",
                                         "admite_negativo", "parametros", "sha256")},
                # Aditivo: qué pide cada plantilla.
                "admite_loras": bool(p.get("admite_loras")), "requiere_modelo": p.get("requiere_modelo", True),
                "requiere_prompt": p.get("requiere_prompt", True), "carpeta_modelo": p.get("carpeta_modelo"),
                "loras_obligatorias": [dict(x) for x in (p.get("loras_obligatorias") or [])],
                "loras_recomendadas": [dict(x) for x in (p.get("loras_recomendadas") or [])],
                "entradas_requeridas": list(p.get("entradas_requeridas") or []),
                # Aditivos: textos y declaraciones que pide la plantilla.
                "requiere_texto_referencia": bool(p.get("requiere_texto_referencia")),
                "admite_instrucciones": bool(p.get("admite_instrucciones")),
                "requiere_letra": bool(p.get("requiere_letra")),
                "admite_letra": bool(p.get("admite_letra") or p.get("requiere_letra")),
                "requiere_consentimiento": bool(p.get("requiere_consentimiento")),
                "consentimientos": list(CONSENTIMIENTOS) if p.get("requiere_consentimiento") else [],
                # Aditivo: piezas además del modelo (codificador y VAE) y cómo se aplica la LoRA.
                "componentes": {k: {"carpeta": v["carpeta"], "familia": v.get("familia"), "contiene": v.get("contiene"),
                                    # Aditivo: nombres oficiales y equivalencia medida por ComfyUI.
                                    "oficiales": list(v.get("oficiales") or []), "te_modelo": v.get("te_modelo"),
                                    "firma_forma": v.get("firma_forma")}
                                for k, v in (p.get("componentes") or {}).items()},
                "lora_clase": p.get("lora_clase") or ("LoraLoader" if p.get("admite_loras") else None),
                # Aditivo: reglas entre parámetros ([a, "<", b]) y el flujo oficial del que sale la plantilla.
                "restricciones": [list(r) for r in p.get("restricciones") or []],
                # Aditivo: con dos modelos, a cuál puede ir cada LoRA ({destino: {familias}}); si no, None.
                "lora_modelos": ({d: {"familias": list(c["familias"])} for d, c in p["lora_modelos"].items()}
                                 if p.get("lora_modelos") else None),
                # Aditivo: fps reales del vídeo, del propio archivo o del nodo CreateVideo del grafo.
                "fps": fps_de_plantilla(p),
                "flujo_oficial": p.get("flujo_oficial"),
                # Aditivo: ControlNet de la plantilla (tipo, pesos fijados y modelo base) o null.
                "controlnet": p.get("controlnet"),
                # modelo que la plantilla 3D fija por su motor (id, revisión y licencia).
                "modelo_fijo": p.get("modelo_fijo"),
                # Aditivo: cómo se llama el modelo de la plantilla y, con repositorio y licencia, de dónde se descarga.
                "modelo_oficial": p.get("modelo_oficial"),
                # Aditivo: lo que tardó un modelo concreto, en qué chip y con qué ajustes. La app lo ajusta a su GPU.
                "medida": p.get("medida")} for p in todas]
        from . import componentes as comp
        en_cache = comp.deteccion_en_cache   # solo lo ya detectado: listar recursos nunca arranca ComfyUI
        for r in lista:
            r["componente_de"] = []   # Aditivo: [{plantilla, componente}] donde encaja como pieza
            if r.get("motor") == "comfyui":
                det = en_cache(r.get("ruta_real") or bibliotecas.imagen(r["id"]))
                for p in todas:
                    for nombre, c in (p.get("componentes") or {}).items():
                        if comp._cumple(c, r, det) is not None:
                            r["componente_de"].append({"plantilla": f"{p['id']}@v{p['version']}", "componente": nombre})
            if r["carpeta"] == "loras":
                # Para una LoRA: las plantillas donde se puede aplicar (misma familia, de cualquier motor).
                r["plantillas"] = [f"{p['id']}@v{p['version']}" for p in tpl
                                   if p["admite_loras"] and (r.get("familia") in p["familias"] or any(
                                       r.get("familia") in c["familias"] for c in (p.get("lora_modelos") or {}).values()))]
            else:
                # Con las plantillas completas (la lista publicada no lleva bases_mflux).
                r["plantillas"] = [f"{p['id']}@v{p['version']}" for p in todas
                                   if _modelo_sirve_para(r, p)]
        # Aditivo: para cada modelo, qué le falta para cada plantilla que lo usa ({estado, faltan: [{rol,
        # carpeta, oficial}]}); con lo que falte, `generar componentes {modelo, plantilla}` prepara la descarga.
        por_id = {(p["id"], p["version"]): p for p in todas}
        for r in lista:
            if r.get("motor") != "comfyui" or r["carpeta"] not in comp.PRINCIPALES:
                continue
            r["componentes"] = {}
            for clave in r.get("plantillas") or []:
                pid, ver = clave.rsplit("@v", 1)
                faltan = []
                for rol, regla in (por_id[(pid, int(ver))].get("componentes") or {}).items():
                    if not comp.candidatos(regla, lista, detectar_fn=lambda rs: {x: en_cache(x) for x in rs}):
                        faltan.append({"rol": rol, "carpeta": regla["carpeta"],
                                       "oficial": (regla.get("oficiales") or [None])[0]})
                r["componentes"][clave] = {"estado": "faltan" if faltan else "completo", "faltan": faltan}
        _enriquecer(lista, tpl)
        for r in lista:   # La ruta real del blob es interna; el contrato solo lleva ids
            r.pop("ruta_real", None)
        # Aditivo; en la app, motorAplicaLoRA: el motor aplica LoRA en sus plantillas con `admite_loras`.
        # En MFLUX manda la pila real (`mflux-capabilities`) y se publica el motivo.
        from . import motor_mflux
        contrato_motores = {}
        for m in MOTORES:
            ficha = {"instalado": motores.binario(m) is not None, "version": motores.version_instalada(m)}
            if m == "mflux":
                pila = motor_mflux.pila_lora(todas)
                ficha.update(aplica_lora=pila["aplica_lora"],
                             pila_lora={k: pila[k] for k in ("estado", "ordenes", "version", "motivo")})
            else:
                ficha["aplica_lora"] = any(p.get("admite_loras") and p["motor"] == m for p in todas)
            contrato_motores[m] = ficha
        contrato = {"version_contrato": VERSION_CONTRATO, "recursos": lista, "plantillas": tpl,
                "motores": contrato_motores,
                "limites": {"entrada_bytes_max": MAX_ENTRADA_BYTES,
                            "entradas_raiz": rutas.GENERACIONES},
                # La comparación STT medida de verdad; si no, «pendiente» con su motivo.
                "comparativa_stt": _comparativa_stt(),
                # ACE Music: el motor de música recomendado según la RAM de este Mac (el Estudio lo usa como
                # predeterminado y el motivo cuando Flash no cabe).
                "recomendacion_musica": recomendacion_musica(_ram_total_gib()),
                # La ficha distingue una medición local de una estimación por chip.
                "tiempo_real_magenta": tiempo_real_medido(),
                "error": None}
        from . import eleccion_generacion
        # Qué modelo y qué plantilla se usan en cada modo si nadie elige: el Estudio y el Asistente, los mismos.
        contrato["predeterminados"] = eleccion_generacion.predeterminados(contrato)
        return contrato
    except Exception as e:   # noqa: BLE001
        return {"version_contrato": VERSION_CONTRATO, "recursos": [], "plantillas": [], "motores": {},
                "error": {"codigo": "recursos", "mensaje": f"no se pudieron leer los recursos ({type(e).__name__})"}}


# ── ACE Music: ACE Music v1 Flash (servicio nativo + MLX) ────────────────────────────────────────────────
ACEMUSIC_REPO = "ACE-Music/ACE-Music-V1-Flash"
ACEMUSIC_FAMILIA = "ace_music_flash"
# RAM medida en M5 Max (docs/INSTALL.md del repo del motor): en streamed permanecen residentes el LM int4 con su
# drafter (7,9 GB) y el DiT con el decodificador (17 GB, con la caché de búfer de MLX), unos 25 GB; por etapas el
# LM se descarga antes del lado de audio y el pico es ese lado (~17 GB) más el margen del sistema. --bits se queda
# en 4, el valor por defecto del programa (skills/acemusic/references/service.md del repo del motor).
RAM_STREAMED_GIB = 25.0
RAM_POR_ETAPAS_GIB = 20.0


def recomendacion_musica(ram_gib: float | None) -> dict:
    """(motor, modo, motivo) de música recomendado según la RAM del Mac. Sin medida fiable no se recomienda
    (falla cerrado, como la admisión de modalidades). ACE-Step 1.5 sigue disponible y elegible."""
    if ram_gib is None or ram_gib <= 0:
        return {"motor": None, "modo": None,
                "motivo": "sin medida fiable de RAM; no se recomienda modelo de música"}
    if ram_gib >= RAM_STREAMED_GIB:
        return {"motor": "acemusic", "modo": "streamed",
                "motivo": f"ACE Music v1 Flash cabe en streamed ({cantidades.memoria(RAM_STREAMED_GIB)} medidos en un M5 Max)"}
    if ram_gib >= RAM_POR_ETAPAS_GIB:
        return {"motor": "acemusic", "modo": "staged",
                "motivo": "ACE Music v1 Flash por etapas: el LM se descarga antes del audio (pico ~17 GB)"}
    return {"motor": "acestep", "modo": None,
            "motivo": f"ACE Music v1 Flash no cabe con {cantidades.memoria(ram_gib)} de RAM; ACE-Step 1.5 sí"}


def _ram_total_gib() -> float | None:
    """La RAM total de este Mac para la recomendación de música; None si no se puede medir. No mira la memoria
    disponible: un `vm_stat` que falla no cambia la RAM que tiene el Mac."""
    return hardware._ram_gib() or None


def _recursos_ace_music(hub: str) -> list[dict]:
    """ACE Music: la instantánea de ACE Music v1 Flash en la caché de HF cuando trae sus componentes (el servicio
    nativo lee la carpeta como directorio de modelos). Solo el repo de la lista cerrada del registro."""
    res = []
    ficha_licencia = next((p["requiere_aceptacion_local"]
                           for p in (motores.registro().get("acemusic") or {}).get("pesos") or []
                           if p.get("repo") == ACEMUSIC_REPO
                           and isinstance(p.get("requiere_aceptacion_local"), dict)), {})
    licencia = str(ficha_licencia.get("nombre") or "")
    licencia_url = str(ficha_licencia.get("url") or "")
    carpeta = "models--" + ACEMUSIC_REPO.replace("/", "--")
    snaps = os.path.join(hub, carpeta, "snapshots")
    if _no_responde(hub) or not os.path.isdir(snaps):
        return res
    for rev in sorted(os.listdir(snaps)):
        if not REVISION.fullmatch(rev):
            continue
        snap = os.path.join(snaps, rev)
        if not os.path.isdir(snap) or not os.path.isfile(os.path.join(snap, "config.json")):
            continue
        if any(not os.path.isdir(os.path.join(snap, c)) for c in ("lm", "drafter", "dit", "decoder")):
            continue
        total = sum(os.path.getsize(os.path.join(d, f)) for d, _, fs in os.walk(snap, followlinks=True) for f in fs)
        res.append({"id": f"hf:{ACEMUSIC_REPO}@{rev}", "carpeta": "huggingface", "motor": "acemusic",
                    "nombre": "ACE Music v1 Flash", "archivo": None, "bytes": total, "sha256": None,
                    "revision": rev, "base": None, "familia": ACEMUSIC_FAMILIA, "origen": "huggingface",
                    "repo": ACEMUSIC_REPO, "marcas": {"minor": False, "poi": False, "nsfw": False},
                    "palabras": [], "verificado": True, "licencia": licencia or None,
                    "licencia_url": licencia_url or None})
    return res


# Para comprobar la fuente de una conversión: de mejor a peor en español, y al final Cohere, que solo entiende 14 idiomas. No es el
# orden del dictado (`voz_eleccion.FAMILIAS`). El gemelo en Rust es `memoria_generar::stt_disponible`.
FAMILIAS_STT = ("qwen3_asr", "voxtral_realtime", "whisper", "cohere_asr_v2")


def _stt_disponible() -> dict | None:
    """El modelo de STT instalado con el que se comprueba la fuente de una conversión, por el orden de `FAMILIAS_STT`."""
    candidatos = [r for r in recursos() if r["motor"] == "mlx-audio" and r.get("familia") in FAMILIAS_STT]
    return min(candidatos, key=lambda r: FAMILIAS_STT.index(r["familia"]), default=None)


def _maquina() -> str:
    import socket
    return socket.gethostname()


def _anotar_tiempo_real(metricas: dict | None) -> None:
    """Guarda la medida de tiempo real de este Mac (el factor lo mide el ejecutor al generar). La ficha la muestra
    medida, nunca deducida del nombre del chip."""
    factor = (metricas or {}).get("factor_tiempo_real")
    if not isinstance(factor, (int, float)):
        return
    util.guardar_json(os.path.join(rutas.NVME, "magenta-rt-tiempo-real.json"),
                      {"factor": round(float(factor), 3), "tiempo_real": bool(metricas.get("tiempo_real")),
                       "medido_el": time.strftime("%Y-%m-%dT%H:%M:%S"), "maquina": _maquina()})


def tiempo_real_medido() -> dict | None:
    """La última medida de tiempo real de este Mac, o None si no se ha medido o si la medida es de otro Mac."""
    ruta = os.path.join(rutas.NVME, "magenta-rt-tiempo-real.json")
    if not os.path.isfile(ruta):
        return None
    try:
        with open(ruta, encoding="utf-8") as f:
            datos = json.load(f)
    except (OSError, ValueError):
        return None
    if not isinstance(datos, dict) or datos.get("maquina") != _maquina():
        return None   # el disco puede mudar de Mac; la medida es de este Mac
    return datos
