"""Catálogo declarativo de motores y nodos para descubrimiento.

No consulta fuentes ni instala componentes: combina entradas curadas con el
último resultado que `novedades.py` ya guardó en caché.
"""
from __future__ import annotations

import re

VERSION_CATALOGO = 1


_CATALOGO = (
    {
        "id": "uzu", "tipo": "motor", "nombre": "uzu", "repo": "trymirai/uzu",
        "enlace": "https://github.com/trymirai/uzu", "madurez": "Experimental",
        "licencia": "MIT", "licencia_fuente": "LICENSE del repositorio oficial",
        "modalidades": ["texto"],
        "requisitos": "macOS 27 o posterior y Apple Silicon; checkpoints de Mirai",
        "adaptador": True, "archivado": False, "alerta_archivado": False,
        "compatibilidad_m5": "Carga y genera en M5 Max (0.7.11, LFM2.5 230M); rendimiento sin comparar",
        "resumen": "Inferencia Rust/Metal para checkpoints de Mirai, con API compatible con OpenAI.",
    },
    {
        "id": "omlx", "tipo": "motor", "nombre": "oMLX", "repo": "jundot/omlx",
        "enlace": "https://github.com/jundot/omlx", "madurez": "Verificado",
        "licencia": "Apache-2.0", "licencia_fuente": "evidencia medida · repositorio oficial",
        "modalidades": ["texto", "visión", "embeddings"],
        "requisitos": "Apple Silicon; memoria y macOS por verificar en cada versión",
        "adaptador": False, "archivado": False, "alerta_archivado": False,
        "compatibilidad_m5": "Sin prueba local", "resumen": "Servidor MLX con caché KV paginada y batching.",
    },
    {
        "id": "ltx-2-mlx", "tipo": "motor", "nombre": "ltx-2-mlx", "repo": "dgrauet/ltx-2-mlx",
        "enlace": "https://github.com/dgrauet/ltx-2-mlx", "madurez": "Experimental",
        "licencia": "MIT", "licencia_fuente": "evidencia medida · repositorio oficial",
        "modalidades": ["vídeo", "audio"],
        "requisitos": "Apple Silicon; memoria y macOS por verificar en cada versión",
        "adaptador": False, "archivado": False, "alerta_archivado": False,
        "compatibilidad_m5": "Sin prueba local", "resumen": "Ejecución MLX de vídeo con audio sincronizado.",
    },
    {
        "id": "qlip-mlx", "tipo": "motor", "nombre": "qlip-mlx", "repo": "TheStageAI/qlip-mlx",
        "enlace": "https://github.com/TheStageAI/qlip-mlx", "madurez": "Experimental",
        "licencia": "MIT", "licencia_fuente": "evidencia medida · repositorio oficial",
        "modalidades": ["imagen"],
        "requisitos": "Apple Silicon; aceleración NAX sin validar localmente",
        "adaptador": False, "archivado": False, "alerta_archivado": False,
        "compatibilidad_m5": "Sin prueba local", "resumen": "Aceleración de imagen MLX; requiere benchmark y paridad visual.",
    },
    {
        "id": "parakeet-mlx", "tipo": "motor", "nombre": "parakeet-mlx", "repo": "senstella/parakeet-mlx",
        "enlace": "https://github.com/senstella/parakeet-mlx", "madurez": "Experimental",
        "licencia": "Apache-2.0", "licencia_fuente": "evidencia medida · repositorio oficial",
        "modalidades": ["audio", "voz"],
        "requisitos": "Apple Silicon y MLX; versión de macOS por verificar",
        "adaptador": False, "archivado": False, "alerta_archivado": False,
        "compatibilidad_m5": "Sin prueba local", "resumen": "Reconocimiento de voz Parakeet ejecutado con MLX.",
    },
    {
        "id": "trellis-2-mac", "tipo": "motor", "nombre": "TRELLIS.2 Mac", "repo": "microsoft/TRELLIS.2",
        "enlace": "https://github.com/microsoft/TRELLIS.2", "madurez": "Experimental",
        "licencia": "MIT", "licencia_fuente": "evidencia medida · repositorio oficial",
        "modalidades": ["imagen", "3D"],
        "requisitos": "Port Apple Silicon MPS/MLX; memoria y exportación local por verificar",
        "adaptador": False, "archivado": False, "alerta_archivado": False,
        "compatibilidad_m5": "Sin prueba local", "resumen": "Referencia 3D para generar mallas PBR; el port Mac aún requiere validación local.",
    },
    {
        "id": "heartmula", "tipo": "motor", "nombre": "HeartMuLa", "repo": "HeartMuLa/heartlib",
        "enlace": "https://github.com/HeartMuLa/heartlib", "madurez": "Experimental",
        "licencia": "Apache-2.0", "licencia_fuente": "evidencia medida · repositorio oficial",
        "modalidades": ["audio", "música"],
        "requisitos": "Apple Silicon; variante MLX y memoria por verificar",
        "adaptador": False, "archivado": False, "alerta_archivado": False,
        "compatibilidad_m5": "Sin prueba local", "resumen": "Motor de música con variante MLX.",
    },
    {
        "id": "diffusionkit", "tipo": "motor", "nombre": "DiffusionKit", "repo": "argmaxinc/DiffusionKit",
        "enlace": "https://github.com/argmaxinc/DiffusionKit", "madurez": "Archivado",
        "licencia": "MIT", "licencia_fuente": "evidencia medida · repositorio oficial",
        "modalidades": ["imagen"], "requisitos": "Archivado; no recomendado para nuevas instalaciones",
        "adaptador": False, "archivado": True, "alerta_archivado": True,
        "compatibilidad_m5": "Sin prueba local", "resumen": "Proyecto archivado; revisar alternativas activas antes de continuar.",
    },
    {
        "id": "comfyui-frame-interpolation", "tipo": "nodo", "nombre": "ComfyUI-Frame-Interpolation",
        "repo": "Fannovel16/ComfyUI-Frame-Interpolation",
        "enlace": "https://github.com/Fannovel16/ComfyUI-Frame-Interpolation",
        "madurez": "Verificado", "licencia": "MIT", "licencia_fuente": "evidencia medida · repositorio oficial",
        "modalidades": ["vídeo"], "requisitos": "ComfyUI y runtime compatible; compatibilidad local sin prueba",
        "adaptador": False, "archivado": False, "alerta_archivado": False,
        "compatibilidad_m5": "Sin prueba local", "resumen": "Nodo de interpolación temporal; revisar dependencias antes de instalar.",
    },
    {
        "id": "mmaudio", "tipo": "motor", "nombre": "MMAudio", "repo": "hkchengrex/MMAudio",
        "enlace": "https://github.com/hkchengrex/MMAudio", "madurez": "Experimental",
        "licencia": "MIT (código; licencia de pesos aparte)",
        "licencia_fuente": "evidencia medida · repositorio oficial",
        "modalidades": ["audio", "vídeo"],
        "requisitos": "ComfyUI/PyTorch; revisar por separado licencia y requisitos de los pesos",
        "adaptador": False, "archivado": False, "alerta_archivado": False,
        "compatibilidad_m5": "Sin prueba local", "resumen": "Código MIT; la licencia de cada conjunto de pesos se evalúa aparte.",
    },
)

_RE_REPO = re.compile(r"^[A-Za-z0-9_.-]{1,100}/[A-Za-z0-9_.-]{1,100}$", re.ASCII)
_RE_SPDX = re.compile(r"^[A-Za-z0-9][A-Za-z0-9.+-]{1,63}$", re.ASCII)
_MODALIDADES = {
    "motor_texto": "texto", "motor_imagen": "imagen", "motor_audio": "audio_voz", "motor_video": "video",
    "text": "texto", "code": "codigo", "código": "codigo", "image": "imagen", "visión": "multimodal",
    "vídeo": "video",
    "vision": "multimodal", "audio": "audio_voz", "voz": "audio_voz", "music": "musica",
    "música": "musica", "3d": "3d",
}


def _modalidades_publicas(valores) -> list[str]:
    resultado = []
    for valor in valores if isinstance(valores, list) else []:
        if not isinstance(valor, str):
            continue
        clave = valor.strip().casefold()
        canonica = _MODALIDADES.get(clave, clave if clave in {
            "texto", "codigo", "imagen", "video", "audio_voz", "musica", "embeddings", "multimodal", "3d"
        } else None)
        if canonica and canonica not in resultado:
            resultado.append(canonica)
    return resultado


def _licencia_spdx(valor) -> str:
    if isinstance(valor, str) and _RE_SPDX.fullmatch(valor) and valor.upper() not in {"NOASSERTION", "OTHER"}:
        return valor
    return "No verificada"


def _tipo_dinamico(item: dict) -> str | None:
    categoria = str(item.get("categoria") or "")
    topics = {str(t).lower() for t in item.get("topics") or [] if isinstance(t, str)}
    repo = str(item.get("repo") or "")
    if topics & {"custom-node", "custom-nodes", "comfyui-node", "comfyui-custom-nodes"} \
            or repo.split("/")[-1].lower().startswith("comfyui-"):
        return "nodo"
    if categoria.startswith("motor_"):
        return "motor"
    return None


def de_confianza() -> dict[str, dict]:
    """Repo → pin de los motores que se activan sin preguntar. Una entrada del catálogo entra con `"confianza":
    {"version": "1.2.3", "sha256": "<el del binario macOS arm64>", "atestacion": True|False}` después de probar
    esos bytes; `atestacion` si el proyecto publica atestaciones de GitHub. Hoy no hay ninguna: todo motor nuevo
    espera la confirmación de la persona."""
    return {item["repo"]: dict(item["confianza"]) for item in _CATALOGO if item.get("confianza")}


def listar(novedades: list[dict] | None = None, integrados: frozenset[str] = frozenset()) -> list[dict]:
    """Devuelve fichas seguras, deduplicadas y ordenadas; no realiza consultas externas."""
    fichas = [{**{k: v for k, v in item.items() if k != "confianza"},
               "modalidades": _modalidades_publicas(item["modalidades"])} for item in _CATALOGO]
    por_repo = {item["repo"].lower(): item for item in fichas}
    por_id = {item["id"]: item for item in fichas}
    orden_curado = {item["repo"].lower(): indice for indice, item in enumerate(fichas)}

    for novedad in novedades if isinstance(novedades, list) else []:
        if not isinstance(novedad, dict):
            continue
        repo = novedad.get("repo")
        tipo = _tipo_dinamico(novedad)
        if not isinstance(repo, str) or not _RE_REPO.fullmatch(repo) or tipo is None:
            continue
        curada = por_repo.get(repo.lower())
        archivado = novedad.get("archivado") is True
        licencia = _licencia_spdx(novedad.get("licencia"))
        if curada:
            # La ficha curada conserva su madurez/licencia, salvo que GitHub
            # confirme que el repositorio ahora está archivado.
            if archivado:
                curada.update({"madurez": "Archivado", "archivado": True, "alerta_archivado": True})
            if curada["licencia"] == "No verificada" and licencia != "No verificada":
                curada.update({"licencia": licencia, "licencia_fuente": "GitHub API"})
            if novedad.get("actualizado"):
                curada["actualizado"] = novedad["actualizado"]
            continue

        identificador = re.sub(r"[^a-z0-9]+", "-", repo.lower()).strip("-")
        if identificador in por_id:
            identificador += "-github"
        enlace = f"https://github.com/{repo}"
        modalidades = _modalidades_publicas(novedad.get("modalidades"))[:8]
        ficha = {
            "id": identificador, "tipo": tipo, "nombre": str(novedad.get("nombre") or repo.split("/")[-1])[:120],
            "repo": repo, "enlace": enlace,
            "madurez": "Archivado" if archivado else "En vigilancia",
            "licencia": licencia,
            "licencia_fuente": "GitHub API" if licencia != "No verificada" else None,
            "modalidades": modalidades,
            "requisitos": "No declarados; validar en la ficha del proyecto",
            "adaptador": None, "archivado": archivado, "alerta_archivado": archivado,
            "compatibilidad_m5": "Sin prueba local",
            "resumen": str(novedad.get("resumen") or "")[:400] or None,
            "actualizado": novedad.get("actualizado"),
        }
        fichas.append(ficha)
        por_repo[repo.lower()] = ficha
        por_id[identificador] = ficha

    for ficha in fichas:
        if ficha["repo"].lower() in integrados:   # Ya probado y servible en este Mac
            ficha.update({"adaptador": True, "compatibilidad_m5": "Integrado y probado en este Mac"})

    orden = {"Archivado": 0, "En vigilancia": 1, "Experimental": 2, "Verificado": 3}
    return sorted(fichas, key=lambda item: (
        (0, orden_curado[item["repo"].lower()]) if item["repo"].lower() in orden_curado else
        (1, not item["alerta_archivado"], orden.get(item["madurez"], 4), item["nombre"].casefold())
    ))
