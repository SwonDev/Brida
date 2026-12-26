"""Rol y modalidad de un ARCHIVO de modelo: un repo multimodal puede publicar, o tener en disco, un draft de
decodificación especulativa (DFlash, DSpark, MTP) que es solo texto y no sirve como modelo por sí mismo. Aquí se
clasifica cada archivo por su contenido: la cabecera GGUF (`general.architecture`, `general.type`) o el
`config.json` de su carpeta (`architectures`, `dflash_config`, `model_type`); el nombre solo cuando no hay nada más.

Roles: `principal` (pesos utilizables), `draft` (decodificación especulativa: no es un modelo utilizable),
`mmproj` (proyector de visión: acompaña a un principal), `auxiliar` (otro componente). La lectura de la cabecera es
acotada (como mucho 1 MiB y 512 claves) y nunca sigue enlaces fuera de la caché de HF.
"""
from __future__ import annotations

import json
import os
import re
import struct

MAX_CABECERA = 1024 * 1024   # las claves general.* van al principio, antes del vocabulario
MAX_CLAVES = 512
CLAVES_GGUF = ("general.architecture", "general.type", "general.name")
ARQ_DRAFT = re.compile(r"^(?:dflash\d*|dspark\d*|eagle\d*|medusa)$|-mtp$|^mtp$", re.I)
NOMBRE_DRAFT = re.compile(r"(?:^|[-_./])(?:dspark|dflash\d*|draft|eagle\d*)(?:[-_.]|$)|(?:^|[-_/])mtp(?:[-_.]|$)", re.I)
NOMBRE_MMPROJ = re.compile(r"(?:^|[-_./])mmproj(?:[-_.]|$)", re.I)
PESOS = (".gguf", ".safetensors")

# Tipos de valor de GGUF: tamaño fijo en bytes; 8 = cadena, 9 = lista.
_TAM = {0: 1, 1: 1, 2: 2, 3: 2, 4: 4, 5: 4, 6: 4, 7: 1, 10: 8, 11: 8, 12: 8}


def cabecera_gguf(ruta: str, claves=CLAVES_GGUF) -> dict:
    """Las claves pedidas de la cabecera GGUF (solo cadenas). {} si no es GGUF o no se puede leer."""
    try:
        with open(ruta, "rb") as f:
            datos = f.read(MAX_CABECERA)
    except OSError:
        return {}
    if datos[:4] != b"GGUF" or len(datos) < 24:
        return {}
    pos, sal = 24, {}   # magia(4) + versión(4) + n_tensores(8) + n_claves(8)
    n_claves = struct.unpack_from("<Q", datos, 16)[0]

    def cadena(p):
        n = struct.unpack_from("<Q", datos, p)[0]
        if n > 1 << 20 or p + 8 + n > len(datos):
            raise ValueError("cadena fuera de la cabecera leída")
        return datos[p + 8:p + 8 + n].decode("utf-8", "replace"), p + 8 + n

    try:
        for _ in range(min(int(n_claves), MAX_CLAVES)):
            clave, pos = cadena(pos)
            tipo = struct.unpack_from("<I", datos, pos)[0]
            pos += 4
            if tipo == 8:
                valor, pos = cadena(pos)
                if clave in claves:
                    sal[clave] = valor[:200]
            elif tipo == 9:
                sub, n = struct.unpack_from("<IQ", datos, pos)
                pos += 12
                if sub == 8:
                    for _ in range(n):
                        _, pos = cadena(pos)
                elif sub in _TAM:
                    pos += _TAM[sub] * n
                else:
                    break
            elif tipo in _TAM:
                pos += _TAM[tipo]
            else:
                break
            if all(c in sal for c in claves) or pos > len(datos):
                break
    except (struct.error, ValueError):
        pass
    return sal


def _config_de(carpeta: str) -> dict:
    try:
        with open(os.path.join(carpeta, "config.json"), encoding="utf-8") as f:
            datos = json.load(f)
        return datos if isinstance(datos, dict) else {}
    except (OSError, ValueError):
        return {}


def rol_config(config: dict) -> tuple[str, str] | None:
    """(rol, fuente) por el config.json, o None si no dice nada de draft."""
    dichas = config.get("architectures")
    arqs = [str(a) for a in dichas] if isinstance(dichas, list) else []
    if any("draft" in a.lower() for a in arqs) or "dflash_config" in config:
        return "draft", f"config: {', '.join(arqs) or 'dflash_config'}"
    if str(config.get("model_type") or "").lower().endswith("-mtp"):
        return "draft", f"config: model_type {config['model_type']}"
    return None


def clasificar_archivo(ruta: str | None = None, nombre: str | None = None, config: dict | None = None) -> dict:
    """{"rol", "modalidad", "fuente"}. `modalidad` solo se fija cuando el archivo la determina (un draft es texto);
    para un principal es null: manda la del repo."""
    nombre = nombre or (os.path.basename(ruta) if ruta else "")
    bajo = nombre.lower()
    if ruta and bajo.endswith(".gguf"):
        cab = cabecera_gguf(ruta)
        arq, tipo = str(cab.get("general.architecture") or ""), str(cab.get("general.type") or "")
        if tipo == "mmproj" or arq == "clip":
            return {"rol": "mmproj", "modalidad": None, "fuente": f"cabecera GGUF: {arq or tipo}"}
        if arq and ARQ_DRAFT.search(arq):
            return {"rol": "draft", "modalidad": "texto", "fuente": f"cabecera GGUF: general.architecture={arq}"}
        if arq:
            return {"rol": "principal", "modalidad": None, "fuente": f"cabecera GGUF: general.architecture={arq}"}
    if ruta and bajo.endswith(".safetensors"):
        r = rol_config(config if config is not None else _config_de(os.path.dirname(ruta)))
        if r:
            return {"rol": r[0], "modalidad": "texto", "fuente": r[1]}
    elif config is not None:
        r = rol_config(config)
        if r and bajo.endswith(PESOS):
            return {"rol": r[0], "modalidad": "texto", "fuente": r[1]}
    if NOMBRE_MMPROJ.search(bajo):
        return {"rol": "mmproj", "modalidad": None, "fuente": "nombre"}
    if NOMBRE_DRAFT.search(bajo) and bajo.endswith(PESOS):
        return {"rol": "draft", "modalidad": "texto", "fuente": "nombre"}
    if bajo.endswith(PESOS):
        return {"rol": "principal", "modalidad": None, "fuente": "nombre" if ruta is None else "archivo"}
    return {"rol": "auxiliar", "modalidad": None, "fuente": "nombre"}


def locales_hf(repo: str, cache: str | None = None, limite: int = 200) -> list[dict]:
    """Los archivos de pesos de `repo` que hay en las cachés locales de HF (todas sus instantáneas), clasificados."""
    if cache is None:
        from . import bibliotecas
        return [a for hub in bibliotecas.hubs() for a in locales_hf(repo, hub, limite)][:limite]
    if not isinstance(repo, str) or not re.fullmatch(r"[A-Za-z0-9][\w.-]{0,95}/[\w.-]{1,95}", repo, re.ASCII):
        return []
    base = os.path.join(cache, "models--" + repo.replace("/", "--"), "snapshots")
    sal = []
    try:
        instantaneas = sorted(os.listdir(base))
    except OSError:
        return []
    raiz = os.path.realpath(cache)
    for sha in instantaneas:
        carpeta = os.path.join(base, sha)
        try:
            nombres = sorted(os.listdir(carpeta))
        except OSError:
            continue
        config = _config_de(carpeta)
        for n in nombres:
            if not n.lower().endswith(PESOS):
                continue
            ruta = os.path.join(carpeta, n)
            real = os.path.realpath(ruta)
            if not real.startswith(raiz + os.sep):   # nunca fuera de la caché
                continue
            c = clasificar_archivo(real if n.lower().endswith(".gguf") else ruta, n, config if config else None)
            try:
                tam = os.path.getsize(real)
            except OSError:
                tam = None
            sal.append({"nombre": n, "revision": sha, "bytes": tam, **c})
            if len(sal) >= limite:
                return sal
    return sal


def resumen_local(archivos: list[dict], modalidad_repo: str | None = None) -> dict | None:
    """Rol del artefacto local: `draft` si todos sus pesos son drafts (no es un modelo utilizable); si hay principal,
    `principal`, con modalidad `texto` cuando falta el mmproj que daría la visión."""
    if not archivos:
        return None
    roles = {a["rol"] for a in archivos}
    if roles <= {"draft"}:
        return {"rol": "draft", "modalidad": "texto", "utilizable": False,
                "motivo": "solo hay drafts de decodificación especulativa: no es un modelo por sí mismo"}
    if "principal" in roles:
        # Un GGUF lleva la visión en un mmproj aparte; sin él en disco, el artefacto local solo hace texto. En
        # safetensors la visión va en los propios pesos: manda la modalidad del repo.
        gguf = any(a["rol"] == "principal" and str(a.get("nombre", "")).lower().endswith(".gguf") for a in archivos)
        sin_vision = gguf and "mmproj" not in roles and modalidad_repo in ("multimodal", None)
        return {"rol": "principal", "modalidad": "texto" if sin_vision else None, "utilizable": True,
                "motivo": "GGUF sin mmproj en disco: solo texto" if sin_vision else None}
    return {"rol": "auxiliar", "modalidad": None, "utilizable": False, "motivo": "solo componentes auxiliares"}
