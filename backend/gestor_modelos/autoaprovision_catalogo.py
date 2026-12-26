"""Catálogo versionado de los modelos con los que Brida se pone en marcha.

Por cada capacidad y tamaño de Mac dice qué modelo se instala, con qué motor y con qué receta se comprueba. De cada modelo
fija los archivos que su motor necesita, con revisión, tamaño, huella y licencia. No descarga ni escribe estado, y un
catálogo que no valida no se usa nunca.
"""

from __future__ import annotations

import copy
import hashlib
import json
import os
import re
from functools import lru_cache
from urllib.parse import urlsplit

from . import hf, licencias_modelos

VERSION = 5
ARCHIVO = os.path.join(os.path.dirname(__file__), "autoaprovision_catalogo.json")
CAPACIDADES = ("chat", "vlm", "imagen", "video", "tts", "clonacion", "stt", "musica", "3d", "embeddings")
# Cada perfil con la memoria del Mac, en GiB, desde la que vale.
PERFILES = {"basico": 0, "compacto": 24, "medio": 32, "amplio": 64}
CONSENTIMIENTOS = {"ninguno", "licencia_especifica"}
# Dónde se lee una licencia que no está en Hugging Face. Los pesos solo salen de `hf.HOSTS_PESOS`.
HOSTS_TERMINOS = {"github.com", "raw.githubusercontent.com"}
RE_ID = re.compile(r"[a-z0-9][a-z0-9-]{0,60}")
RE_CLAVE_TEXTO = re.compile(r"condicion_[a-z0-9_]{1,40}")
RE_REPO = re.compile(r"[A-Za-z0-9][\w.-]*/[A-Za-z0-9][\w.-]*")
RE_SHA1, RE_SHA256 = re.compile(r"[0-9a-f]{40}"), re.compile(r"[0-9a-f]{64}")
RE_RUTA = re.compile(r"[A-Za-z0-9][A-Za-z0-9._/-]*")

CLAVES = {
    "raiz": ("version", "actualizado", "verificado_contra", "perfiles", "motores", "candidatos"),
    "candidato": ("id", "nombre", "modalidades", "motor", "memoria_minima_gib", "fuente", "licencia", "tamano_bytes",
                  "archivos", "dependencias", "prueba"),
    "dependencia": ("id", "fuente", "licencia", "archivos"),
    "fuente": ("repo", "revision"),
    "licencia": ("identificador", "nombre", "url", "consentimiento", "condicion", "texto_url", "texto_bytes",
                 "texto_sha256"),
    "archivo": ("ruta", "bytes", "sha256", "sha1"),
    "prueba": ("plantilla", "parametros"),
    "motor": ("descarga_bytes", "ocupa_bytes"),
}


def _exigir(condicion, mensaje):
    if not condicion:
        raise ValueError(mensaje)


def _objeto(valor, donde):
    _exigir(isinstance(valor, dict), donde)
    sobran = sorted(set(valor) - set(CLAVES[donde]))
    _exigir(not sobran, f"{donde}: clave no reconocida: {', '.join(sobran)}")
    return valor


def _texto(objeto, clave, donde, patron=None):
    valor = objeto.get(clave)
    _exigir(isinstance(valor, str) and valor.strip() and (patron is None or patron.fullmatch(valor)), f"{donde}: {clave}")
    return valor


def _entero(objeto, clave, donde):
    valor = objeto.get(clave)
    _exigir(isinstance(valor, int) and not isinstance(valor, bool) and valor > 0, f"{donde}: {clave}")
    return valor


def _url(objeto, clave):
    partes = urlsplit(_texto(objeto, clave, "licencia"))
    anfitrion = (partes.hostname or "").lower()
    _exigir(partes.scheme == "https" and (hf.host_peso_permitido(anfitrion) or anfitrion in HOSTS_TERMINOS)
            and partes.netloc == anfitrion, f"licencia: {clave} no es https o su sitio no está en la lista")


def _licencia(licencia):
    _objeto(licencia, "licencia")
    _texto(licencia, "identificador", "licencia")
    _texto(licencia, "nombre", "licencia")
    _url(licencia, "url")
    _exigir(licencia.get("consentimiento") in CONSENTIMIENTOS, "licencia: consentimiento")
    if licencia["consentimiento"] == "ninguno":
        return
    # Lo que la persona acepta queda ligado al texto exacto que se le enseña.
    _texto(licencia, "condicion", "licencia", RE_CLAVE_TEXTO)
    _texto(licencia, "texto_sha256", "licencia", RE_SHA256)
    _entero(licencia, "texto_bytes", "licencia")
    _url(licencia, "texto_url")


def _origen(objeto, donde):
    """Lo común de un modelo y de sus dependencias: de dónde sale, con qué licencia y qué archivos. Devuelve sus bytes."""
    _texto(objeto, "id", donde, RE_ID)
    fuente = _objeto(objeto.get("fuente"), "fuente")
    _texto(fuente, "repo", "fuente", RE_REPO)
    _texto(fuente, "revision", "fuente", RE_SHA1)
    _licencia(objeto.get("licencia"))
    archivos = objeto.get("archivos")
    _exigir(isinstance(archivos, list) and archivos, f"{donde}: archivos")
    for a in archivos:
        ruta = _texto(_objeto(a, "archivo"), "ruta", "archivo", RE_RUTA)
        _exigir(".." not in ruta, "archivo: ruta")
        _entero(a, "bytes", "archivo")
        huellas = [k for k in ("sha256", "sha1") if k in a]
        _exigir(len(huellas) == 1, f"{ruta}: una sola huella")
        _texto(a, huellas[0], "archivo", RE_SHA256 if huellas[0] == "sha256" else RE_SHA1)
        _exigir(huellas[0] == "sha256" or not ruta.endswith((".safetensors", ".gguf")), f"{ruta}: los pesos exigen sha256")
    _exigir(len({a["ruta"] for a in archivos}) == len(archivos), f"{donde}: archivo repetido")
    return sum(a["bytes"] for a in archivos)


def _candidato(c):
    _objeto(c, "candidato")
    _texto(c, "nombre", "candidato")
    _texto(c, "motor", "candidato", RE_ID)
    _entero(c, "memoria_minima_gib", "candidato")
    modalidades = c.get("modalidades")
    _exigir(isinstance(modalidades, list) and modalidades and set(modalidades) <= set(CAPACIDADES), "candidato: modalidades")
    total = _origen(c, "candidato")
    for d in c.get("dependencias", []):
        total += _origen(_objeto(d, "dependencia"), "dependencia")
    _exigir(_entero(c, "tamano_bytes", "candidato") == total, "candidato: tamano_bytes no suma sus archivos")
    if "prueba" in c:
        prueba = _objeto(c["prueba"], "prueba")
        _texto(prueba, "plantilla", "prueba", RE_ID)
        _exigir(isinstance(prueba.get("parametros"), dict), "prueba: parametros")


def validar(datos):
    _objeto(datos, "raiz")
    _exigir(datos.get("version") == VERSION, "versión")
    _texto(datos, "actualizado", "raiz")
    _texto(datos, "verificado_contra", "raiz")
    candidatos = datos.get("candidatos")
    _exigir(isinstance(candidatos, list) and candidatos, "candidatos")
    for c in candidatos:
        _candidato(c)
    por_id = {c["id"]: c for c in candidatos}
    _exigir(len(por_id) == len(candidatos), "id duplicado")
    motores = datos.get("motores")
    _exigir(isinstance(motores, dict) and set(motores) == {c["motor"] for c in candidatos}, "motores")
    for ident, motor in motores.items():
        for clave in CLAVES["motor"]:
            _entero(_objeto(motor, "motor"), clave, f"motor {ident}")
    perfiles = datos.get("perfiles")
    _exigir(isinstance(perfiles, dict) and set(perfiles) == set(PERFILES), "perfiles")
    for nombre, perfil in perfiles.items():
        _exigir(isinstance(perfil, dict) and set(perfil) == set(CAPACIDADES), f"perfil {nombre}: capacidades")
        for capacidad, ids in perfil.items():
            _exigir(isinstance(ids, list) and all(i in por_id and capacidad in por_id[i]["modalidades"] for i in ids),
                    f"perfil {nombre}: {capacidad}")
    return datos


@lru_cache(maxsize=1)
def _leer():
    with open(ARCHIVO, encoding="utf-8") as archivo:
        return validar(json.load(archivo))


def cargar():
    return copy.deepcopy(_leer())


def candidato(ident):
    return next((copy.deepcopy(c) for c in _leer()["candidatos"] if c["id"] == ident), None)


def tamano_motor(ident):
    """Lo que baja y lo que ocupa un motor con sus dependencias, medido y redondeado hacia arriba."""
    return dict(_leer()["motores"][ident])


def nombre_perfil(ram_gib):
    return max((n for n, desde in PERFILES.items() if ram_gib >= desde), key=PERFILES.get)


def elegir(ram_gib, capacidades=CAPACIDADES, rechazadas=(), ligeras=()):
    """Qué modelo toca por capacidad en un Mac con `ram_gib` de memoria: el primero de su perfil que cabe y cuya licencia
    no ha rechazado la persona; en las `ligeras`, el que menos ocupa de esos.
    `{capacidad: {"candidato", "motivo", "memoria_minima_gib", "opciones"}}`: `opciones` son el más capaz y el más ligero, si
    no son el mismo. Sin candidato, el motivo es `no_cabe`, `no_permitida_en_region` (su licencia excluye la región
    leída del sistema) o `licencia_rechazada`, y la memoria, la del Mac más pequeño donde esa capacidad funciona. Si la
    región no se pudo leer, no se descarta: se avisa. No mira qué hay instalado ni el disco: de eso se ocupa el plan."""
    datos = _leer()
    perfil = datos["perfiles"][nombre_perfil(ram_gib)]
    por_id = {c["id"]: c for c in datos["candidatos"]}
    salida = {}
    for capacidad in capacidades:
        _exigir(capacidad in CAPACIDADES, f"capacidad desconocida: {capacidad}")
        caben = [por_id[i] for i in perfil[capacidad] if por_id[i]["memoria_minima_gib"] <= ram_gib]
        permitidos = [c for c in caben if _permitido_en_region(c) is not False]
        validos = [c for c in permitidos if not a_aceptar(c) & set(rechazadas)]
        capaz, ligero = next(iter(validos), None), min(validos, key=lambda c: c["tamano_bytes"], default=None)
        elegido = ligero if capacidad in ligeras else capaz
        motivo = None if elegido else "no_permitida_en_region" if caben and not permitidos \
            else "licencia_rechazada" if permitidos else "no_cabe"
        salida[capacidad] = {
            "candidato": copy.deepcopy(elegido),
            "motivo": motivo,
            "memoria_minima_gib": min(c["memoria_minima_gib"] for c in datos["candidatos"] if capacidad in c["modalidades"]),
            "opciones": [] if capaz is ligero else [copy.deepcopy(capaz), copy.deepcopy(ligero)]}
    return salida


def _permitido_en_region(candidato) -> bool | None:
    """`False` si alguna pieza excluye la región leída del sistema; `None` si hay restricción territorial y la región
    no se pudo leer (no se descarta: se avisa); `True` si ninguna restricción excluye esta región."""
    estados = [licencias_modelos.permitido_en_region(p["licencia"]["identificador"], p["fuente"]["repo"])
               for p in piezas(candidato)]
    if any(estado is False for estado in estados):
        return False
    return None if any(estado is None for estado in estados) else True


def piezas(candidato):
    """El modelo y sus dependencias, cada uno con su `fuente`, su `licencia` y sus `archivos`."""
    return [candidato, *candidato.get("dependencias", [])]


def a_aceptar(candidato):
    """Los identificadores de las licencias que exigen el sí de la persona."""
    return {p["licencia"]["identificador"] for p in piezas(candidato) if p["licencia"]["consentimiento"] != "ninguno"}


def huella(candidatos):
    """Huella de la identidad exacta de unos candidatos: archivos, licencias, motor y dependencias."""
    texto = json.dumps(sorted(candidatos, key=lambda c: c["id"]), ensure_ascii=False, sort_keys=True, separators=(",", ":"))
    return hashlib.sha256(texto.encode("utf-8")).hexdigest()
