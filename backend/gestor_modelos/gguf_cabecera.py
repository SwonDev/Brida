"""Lectura acotada y caché por SHA-256 de metadatos GGUF sin bajar sus pesos."""
from __future__ import annotations

import json
import os
import re
import struct
import urllib.parse

from . import hf, rutas, util

VERSION = 1
MAX_CABECERA = 16 * 1024**2
MAX_CACHE = 512 * 1024**2
TRAMOS = (64 * 1024, 256 * 1024, 1024**2, 4 * 1024**2, MAX_CABECERA)
RE_SHA256 = re.compile(r"[0-9a-f]{64}")
RE_RANGO = re.compile(r"bytes (\d+)-(\d+)/(\d+)")
_FORMATOS = {0: "F32", 1: "F16", 2: "Q4_0", 3: "Q4_1", 4: "Q4_1_SOME_F16", 7: "Q8_0", 8: "Q5_0", 9: "Q5_1",
             10: "Q2_K", 11: "Q3_K_S", 12: "Q3_K_M", 13: "Q3_K_L", 14: "Q4_K_S", 15: "Q4_K_M", 16: "Q5_K_S",
             17: "Q5_K_M", 18: "Q6_K", 19: "IQ2_XXS", 20: "IQ2_XS", 21: "Q2_K_S", 22: "IQ3_XS", 23: "IQ3_XXS",
             24: "IQ1_S", 25: "IQ4_NL", 26: "IQ3_S", 27: "IQ3_M", 28: "IQ2_S", 29: "IQ2_M", 30: "IQ4_XS",
             31: "IQ1_M", 32: "BF16", 36: "TQ1_0", 37: "TQ2_0", 38: "MXFP4_MOE", 39: "NVFP4", 40: "Q1_0",
             41: "Q2_0", 42: "F8_E4M3", 143: "PTQ1_0"}
_TIPOS = {0: (1, "B"), 1: (1, "b"), 2: (2, "H"), 3: (2, "h"), 4: (4, "I"), 5: (4, "i"),
          6: (4, "f"), 7: (1, "?"), 10: (8, "Q"), 11: (8, "q"), 12: (8, "d")}


class _Incompleta(Exception):
    pass


class _Invalida(ValueError):
    pass


class _Lector:
    def __init__(self, datos: bytes):
        self.datos = datos
        self.pos = 0

    def _tomar(self, n: int) -> bytes:
        if n < 0 or n > MAX_CABECERA:
            raise _Invalida()
        if self.pos + n > len(self.datos):
            raise _Incompleta()
        b = self.datos[self.pos:self.pos + n]
        self.pos += n
        return b

    def entero(self, fmt: str):
        return struct.unpack("<" + fmt, self._tomar(struct.calcsize(fmt)))[0]

    def cadena(self, limite: int = MAX_CABECERA) -> str | None:
        n = self.entero("Q")
        if n > limite:
            raise _Invalida()
        b = self._tomar(n)
        try:
            return b.decode("utf-8")
        except UnicodeDecodeError:
            return None

    def saltar(self, tipo: int) -> object | None:
        if tipo == 8:
            self.cadena()
            return None
        if tipo == 9:
            elemento, n = self.entero("I"), self.entero("Q")
            fijo = _TIPOS.get(elemento)
            if fijo:
                if n * fijo[0] > MAX_CABECERA:
                    raise _Invalida()
                self._tomar(fijo[0] * n)
            elif elemento == 8:
                # Cada texto ocupa al menos su longitud (8 bytes): más entradas que bytes de cabecera es imposible.
                if n > MAX_CABECERA // 8:
                    raise _Invalida()
                for _ in range(n):
                    longitud = self.entero("Q")
                    self._tomar(longitud)
            else:
                raise _Invalida()
            return None
        fijo = _TIPOS.get(tipo)
        if not fijo:
            raise _Invalida()
        return self.entero(fijo[1])

    def valor(self, tipo: int):
        if tipo == 8:
            return self.cadena(4096)
        fijo = _TIPOS.get(tipo)
        if not fijo:
            return self.saltar(tipo)
        return self.entero(fijo[1])


def analizar(datos: bytes) -> dict:
    """Extrae metadatos del preámbulo; `ValueError` ante GGUF malformado."""
    l = _Lector(datos)
    if l._tomar(4) != b"GGUF":
        raise ValueError("cabecera GGUF no válida")
    version, tensores, cantidad = l.entero("I"), l.entero("Q"), l.entero("Q")
    if version not in (1, 2, 3) or not 0 <= tensores <= 10_000_000 or not 0 <= cantidad <= 100_000:
        raise ValueError("cabecera GGUF no válida")
    valores = {}
    for _ in range(cantidad):
        clave = l.cadena(1024)
        if clave is None:
            raise ValueError("metadato GGUF no válido")
        tipo = l.entero("I")
        if clave in ("general.architecture", "general.name", "general.file_type", "tokenizer.ggml.model") \
                or clave.endswith(".context_length"):
            valor = l.valor(tipo)
            if clave in ("general.architecture", "general.name", "tokenizer.ggml.model") and isinstance(valor, str):
                valores[clave] = valor[:160]
            elif clave.endswith(".context_length") and isinstance(valor, int) and not isinstance(valor, bool):
                if 0 < valor <= 10_000_000:
                    valores["contexto_maximo"] = valor
            elif clave == "general.file_type" and isinstance(valor, int) and not isinstance(valor, bool):
                valores["tipo_archivo"] = valor
        else:
            l.saltar(tipo)
        if all(k in valores for k in ("general.architecture", "contexto_maximo", "tipo_archivo")):
            break
    arquitectura = valores.get("general.architecture")
    if not arquitectura:
        raise _Incompleta()
    return {"estado": "verificada", "version": version, "tensores": tensores,
            "arquitectura": arquitectura, "nombre": valores.get("general.name"),
            "contexto_maximo": valores.get("contexto_maximo"),
            "tipo_archivo": valores.get("tipo_archivo"),
            "formato_aproximado": _FORMATOS.get(valores.get("tipo_archivo"))}


def _ruta_cache(sha256: str) -> str:
    return os.path.join(rutas.estado("gguf-cabeceras"), sha256[:2], f"{sha256}.json")


def _desde_cache(sha256: str) -> dict | None:
    ruta = _ruta_cache(sha256)
    d = util.leer_json(ruta, None)
    if not isinstance(d, dict) or d.get("version_cache") != VERSION or d.get("sha256") != sha256 \
            or not isinstance(d.get("metadatos"), dict) or d["metadatos"].get("estado") != "verificada":
        return None
    return {**d["metadatos"], "fuente": "cache", "sha256": sha256}


def _cabe_en_cache(carpeta: str, entrada: dict, reemplazo: str) -> bool:
    total = 0
    for raiz, _, nombres in os.walk(carpeta):
        for nombre in nombres:
            if not nombre.endswith(".json"):
                continue
            ruta = os.path.join(raiz, nombre)
            try:
                total += os.stat(ruta, follow_symlinks=False).st_size
            except OSError:
                continue
    try:
        total -= os.stat(reemplazo, follow_symlinks=False).st_size
    except OSError:
        pass
    serializada = (json.dumps(entrada, ensure_ascii=False, indent=1) + "\n").encode("utf-8")
    # El caché nunca borra entradas previas. Si alcanza el límite, deja de añadir datos.
    return total + len(serializada) <= MAX_CACHE


def _rango(repo: str, sha: str, archivo: str, token: str | None, inicio: int, fin: int, tam: int) -> bytes | None:
    url = f"{hf.endpoint()}/{repo}/resolve/{urllib.parse.quote(sha, safe='')}/{urllib.parse.quote(archivo, safe='/')}"
    respuesta = hf.abrir(url, token=token, cabeceras={"Range": f"bytes={inicio}-{fin}"}, timeout=20)
    try:
        if respuesta.status != 206:
            return None
        m = RE_RANGO.fullmatch(str(respuesta.headers.get("Content-Range") or ""))
        if not m or (int(m.group(1)), int(m.group(2)), int(m.group(3))) != (inicio, fin, tam):
            return None
        esperado = fin - inicio + 1
        datos = respuesta.read(esperado)
        return datos if len(datos) == esperado else None
    finally:
        respuesta.close()


def leer(repo: str, commit: str, archivo: str, sha256: str | None, tam: int,
         token: str | None = None) -> dict:
    """Lee solo rangos del encabezado GGUF; si el servidor ignora Range, no consume el cuerpo."""
    hf._validar_repo(repo)
    hf._validar_revision(commit)
    hf._validar_ruta(archivo)
    if not archivo.lower().endswith(".gguf"):
        raise ValueError("el archivo debe ser GGUF")
    if not isinstance(tam, int) or isinstance(tam, bool) or tam < 24:
        return {"estado": "sin_datos", "motivo": "tamaño no disponible"}
    sha = str(sha256 or "").lower()
    if not RE_SHA256.fullmatch(sha):
        return {"estado": "sin_cache", "motivo": "Hugging Face no publica la huella de este archivo"}
    cache = _desde_cache(sha)
    if cache:
        return cache
    datos = bytearray()
    try:
        for limite in TRAMOS:
            objetivo = min(tam, limite)
            if objetivo <= len(datos):
                continue
            parte = _rango(repo, commit, archivo, token, len(datos), objetivo - 1, tam)
            if parte is None:
                return {"estado": "sin_rangos", "motivo": "el Hub o su CDN no admite cabeceras Range"}
            datos.extend(parte)
            try:
                meta = analizar(bytes(datos))
            except _Incompleta:
                continue
            entrada = {"version_cache": VERSION, "sha256": sha, "metadatos": meta}
            ruta_cache = _ruta_cache(sha)
            if _cabe_en_cache(rutas.estado("gguf-cabeceras"), entrada, ruta_cache):
                util.guardar_json(ruta_cache, entrada, 0o600)
            return {**meta, "fuente": "range", "sha256": sha}
    except (OSError, hf.ErrorRemoto, _Invalida, ValueError):
        return {"estado": "sin_datos", "motivo": "no se pudieron leer metadatos GGUF"}
    return {"estado": "incompleta", "motivo": "los metadatos exceden el límite de cabecera"}
