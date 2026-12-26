"""Si un modelo está de verdad en este Mac. Es la única definición: quien quiera saberlo pregunta aquí.

- `instalado`: están todos sus trozos, enteros y se dejan leer.
- `a_medias`: hay parte y falta parte: un trozo, lo que nombra su índice, un enlace que no lleva a nada.
- `danado`: está el archivo, pero no es lo que dice su cabecera o acaba antes de tiempo.
- `no_instalado`: no hay nada, o solo lo que acompaña a un modelo (visión, borrador, adaptador, tokenizador).
- `no_se_sabe`: no se ha podido mirar: su disco no está o no contesta, o no hay permiso. No es un «no».

Se decide leyendo la cabecera de cada archivo, nunca los pesos. La definición completa, con la de motor instalado y modelo
encendido, está en `CONTRATOS.md`; sus casos, en `pruebas/casos_deteccion.json`, valen también para su gemelo de Rust,
`brida-nucleo/src/pesos_estado.rs`.
"""
from __future__ import annotations

import functools
import json
import os
import re
import stat
import struct
from dataclasses import dataclass, field

from . import artefactos, hf, rutas, util
from .almacenamiento_config import EXISTE, FALTA, estado_ruta

INSTALADO, A_MEDIAS, DANADO = "instalado", "a_medias", "danado"
NO_INSTALADO, NO_SE_SABE = "no_instalado", "no_se_sabe"
# El número de esta definición. Sube cuando cambia lo que se contesta de un mismo disco: lo que otra Brida dejó apuntado con otra
# (`indice-instalados.json`, `detectados.json`) no vale y se rehace. El gemelo de Rust lleva el mismo.
REGLA = 3
MODELO, VISION, BORRADOR, ADAPTADOR, PIEZA = "modelo", "vision", "borrador", "adaptador", "pieza"
# De varias copias o versiones manda la primera de esta lista que haya: basta una buena, y lo que no se ha podido mirar puede serlo.
_MEJOR = (INSTALADO, NO_SE_SABE, DANADO, A_MEDIAS, NO_INSTALADO)
# De los trozos de una sola, al revés: uno malo la estropea entera.
_PEOR = (NO_SE_SABE, DANADO, A_MEDIAS, NO_INSTALADO, INSTALADO)

EXTENSIONES = (".gguf", ".safetensors", ".sft", ".bin", ".pt", ".pth", ".ckpt", ".npz", ".onnx", ".qwp", ".pte")
HONDO = 3                       # `Q4_K_M/modelo.gguf`, `transformer/…`, `split_files/vae/…`
MAX_CABECERA = 256 << 20
_TRAMO = 4 << 20
_PARTE = re.compile(r"(?P<base>.+)-(?P<n>\d{5})-of-(?P<m>\d{5})(?P<ext>\.[A-Za-z0-9]+)\Z")
_PRINCIPAL = re.compile(r"(model|pytorch_model|weights|consolidated|diffusion_pytorch_model)([-_.]\d+.*)?\.\w+\Z")
_DE_ENTRENAR = re.compile(r"(optimizer|scheduler|training_args|rng_state\w*|scaler)\.\w+\Z")
_CARPETAS_DE_MODELO = frozenset({"checkpoints", "diffusion_models", "unet"})   # las de ComfyUI que llevan un modelo suelto
_RESGUARDO_GIT = b"version https://git-lfs"

# (elementos, bytes) de un bloque de cada tipo de tensor de ggml. Uno que no esté aquí es más nuevo que Brida.
_BLOQUES = {0: (1, 4), 1: (1, 2), 2: (32, 18), 3: (32, 20), 6: (32, 22), 7: (32, 24), 8: (32, 34), 9: (32, 36), 10: (256, 84),
            11: (256, 110), 12: (256, 144), 13: (256, 176), 14: (256, 210), 15: (256, 292), 16: (256, 66), 17: (256, 74),
            18: (256, 98), 19: (256, 50), 20: (32, 18), 21: (256, 110), 22: (256, 82), 23: (256, 136), 24: (1, 1), 25: (1, 2),
            26: (1, 4), 27: (1, 8), 28: (1, 8), 29: (256, 56), 30: (1, 2), 34: (256, 54), 35: (256, 66), 39: (32, 17),
            40: (64, 36), 41: (128, 18), 42: (64, 18)}
_FIJOS = {0: "B", 1: "b", 2: "H", 3: "h", 4: "I", 5: "i", 6: "f", 7: "?", 10: "Q", 11: "q", 12: "d"}


@dataclass(frozen=True)
class Archivo:
    """Lo que dice un archivo de pesos de sí mismo."""
    estado: str
    bytes: int = 0
    arquitectura: str = ""
    clase: str = ""                     # `general.type` de un GGUF
    trozo: tuple[int, int, int] | None = None   # (cuál es, cuántos son, tensores en total) de un GGUF repartido
    tensores: int = 0
    lora: bool = False
    nombre: str = ""                    # `general.name`, cuando la cabecera lo dice


@dataclass
class Conjunto:
    """Los archivos que juntos son una sola cosa: un modelo repartido, su visión, una LoRA…"""
    carpeta: str
    nombre: str
    papel: str = PIEZA
    estado: str = INSTALADO
    archivos: list[str] = field(default_factory=list)
    trozos: list[Archivo] = field(default_factory=list)


# ── Un archivo ───────────────────────────────────────────────────────────────────────────────────────────────────

class _Corta(Exception):
    """Hace falta leer más para entender la cabecera."""


class _Mala(ValueError):
    pass


class _Lector:
    def __init__(self, datos: bytes):
        self.datos, self.pos = datos, 0

    def saltar(self, n: int) -> None:
        if n > MAX_CABECERA:
            raise _Mala
        self.pos += n

    def uno(self, tipo: str):
        n = struct.calcsize(tipo)
        if self.pos + n > len(self.datos):
            raise _Corta
        valor = struct.unpack_from("<" + tipo, self.datos, self.pos)[0]
        self.pos += n
        return valor

    def texto(self) -> str:
        n, desde = self.uno("Q"), self.pos
        self.saltar(n)
        if self.pos > len(self.datos):
            raise _Corta
        return self.datos[desde:self.pos].decode("utf-8", "replace")

    def valor(self, tipo: int):
        if tipo == 8:
            return self.texto()
        if tipo != 9:
            if tipo not in _FIJOS:
                raise _Mala
            return self.uno(_FIJOS[tipo])
        dentro, cuantos = self.uno("I"), self.uno("Q")
        if dentro in _FIJOS:
            self.saltar(cuantos * struct.calcsize("<" + _FIJOS[dentro]))
        elif dentro == 8 and cuantos <= MAX_CABECERA // 8:
            datos, pos, leer, fin = self.datos, self.pos, struct.Struct("<Q").unpack_from, len(self.datos) - 8
            for _ in range(cuantos):   # el vocabulario: cientos de miles, y es casi todo el tiempo de la lectura
                if pos > fin:
                    raise _Corta
                pos += 8 + leer(datos, pos)[0]
            self.pos = pos
        else:
            raise _Mala
        return None


def _gguf(datos: bytes, total: int) -> Archivo:
    l = _Lector(datos)
    if datos[:4] != b"GGUF":
        raise _Mala
    l.pos = 4
    if not 1 <= l.uno("I") <= 3:
        raise _Mala
    tensores, claves = l.uno("Q"), l.uno("Q")
    if tensores > 1_000_000 or claves > 100_000:
        raise _Mala
    meta = {}
    for _ in range(claves):
        clave = l.texto()
        meta[clave] = l.valor(l.uno("I"))
    ultimo = (0, 0, 0)
    for _ in range(tensores):
        l.texto()
        ejes = l.uno("I")
        if ejes > 8:
            raise _Mala
        elementos = 1
        for _ in range(ejes):
            elementos *= l.uno("Q")
        tipo, desde = l.uno("I"), l.uno("Q")
        ultimo = max(ultimo, (desde, elementos, tipo))
    paso = meta.get("general.alignment") or 32
    if not isinstance(paso, int) or isinstance(paso, bool) or not 0 < paso <= 1 << 20:
        raise _Mala
    desde, elementos, tipo = ultimo
    bloque = _BLOQUES.get(tipo)
    acaba = (l.pos + paso - 1) // paso * paso + desde + (-(-elementos // bloque[0]) * bloque[1] if bloque else 0)
    # De un tipo que Brida no conoce no se sabe dónde acaba el último tensor, pero sí que empieza dentro del archivo.
    estado = DANADO if tensores and total < acaba else NO_SE_SABE if tensores and bloque is None else INSTALADO
    numeros = [meta.get(k) for k in ("split.no", "split.count", "split.tensors.count")]
    repartido = all(isinstance(n, int) for n in numeros) and numeros[1] > 1
    return Archivo(estado, total, str(meta.get("general.architecture") or ""), str(meta.get("general.type") or ""),
                   tuple(numeros) if repartido else None, tensores, nombre=str(meta.get("general.name") or ""))


def _safetensors(datos: bytes, total: int) -> Archivo:
    if len(datos) < 8:
        raise _Mala
    largo = int.from_bytes(datos[:8], "little")
    if not 2 <= largo <= MAX_CABECERA or 8 + largo > total:
        raise _Mala
    if len(datos) < 8 + largo:
        raise _Corta
    tabla = json.loads(datos[8:8 + largo])
    tensores = {k: v for k, v in tabla.items() if k != "__metadata__"}
    acaba = 8 + largo + max((v["data_offsets"][1] for v in tensores.values()), default=0)
    if not tensores or total != acaba:
        raise _Mala
    return Archivo(INSTALADO, total, tensores=len(tensores), lora=all("lora" in k.lower() or k.endswith(".alpha") for k in tensores))


def _mirar(ruta: str) -> Archivo:
    leer = {".gguf": _gguf, ".safetensors": _safetensors, ".sft": _safetensors}.get(os.path.splitext(ruta)[1].lower())
    with open(ruta, "rb") as f:
        total = os.fstat(f.fileno()).st_size
        datos = f.read(_TRAMO if leer else 64)
        if not datos:
            return Archivo(DANADO)
        if datos.startswith(_RESGUARDO_GIT):   # lo que deja git cuando no se bajan los pesos
            return Archivo(A_MEDIAS, total)
        while leer:
            try:
                return leer(datos, total)
            except _Corta:
                mas = f.read(len(datos) * 3) if len(datos) < MAX_CABECERA else b""
                if not mas:
                    return Archivo(DANADO, total)
                datos += mas
            except (ValueError, KeyError, TypeError, AttributeError, IndexError, RecursionError):
                return Archivo(DANADO, total)
    return Archivo(INSTALADO, total, arquitectura="ggml" if datos[:4] in (b"lmgg", b"ggml") else "")


@functools.lru_cache(maxsize=512)
def _recordado(ruta: str, disco: int, inodo: int, bytes_: int, cambiado: int, cambiado_clase: int) -> Archivo:
    return _mirar(ruta)


def archivo(ruta: str) -> Archivo:
    """Un solo archivo, sin mirar si le faltan compañeros."""
    marca, real = estado_ruta(ruta)
    if marca == FALTA:   # un enlace que no lleva a nada es lo que queda de unos pesos que sí estuvieron
        return Archivo(NO_SE_SABE if rutas.volumen_caido(ruta) else A_MEDIAS if os.path.islink(os.path.expanduser(ruta)) else NO_INSTALADO)
    if marca != EXISTE or real is None:
        return Archivo(NO_SE_SABE)
    try:
        s = os.stat(real)
        if not stat.S_ISREG(s.st_mode):
            return Archivo(NO_INSTALADO)
        # Con el nombre con el que se pide, que dice el formato: el del blob es una huella.
        # La fecha de cambio de metadatos no se puede poner hacia atrás desde fuera: un archivo reescrito aunque le devuelvan su mtime se vuelve a mirar.
        return _recordado(os.path.abspath(os.path.expanduser(ruta)), s.st_dev, s.st_ino, s.st_size, s.st_mtime_ns, s.st_ctime_ns)
    except OSError:   # sin permiso, o el disco se ha ido mientras se leía
        return Archivo(NO_SE_SABE)


# ── Una carpeta ──────────────────────────────────────────────────────────────────────────────────────────────────

def _primero(estados, orden: tuple[str, ...]) -> str:
    vistos = set(estados)
    return next((e for e in orden if e in vistos), NO_INSTALADO)


def _papel_gguf(c: Conjunto) -> str:
    cabeza = next((t for t in c.trozos if t.arquitectura), Archivo(INSTALADO))
    nombre = c.nombre.lower()
    if cabeza.clase == "mmproj" or cabeza.arquitectura == "clip" or artefactos.NOMBRE_MMPROJ.search(nombre + "."):
        return VISION
    if cabeza.clase in ("adapter", "imatrix"):
        return ADAPTADOR if cabeza.clase == "adapter" else PIEZA
    if cabeza.arquitectura:
        if artefactos.ARQ_DRAFT.search(cabeza.arquitectura):
            return BORRADOR
        # La cabecera manda sobre llamarse como un borrador; la memoria Engram y las LoRA llevan la de su modelo.
        limpio = artefactos.NOMBRE_DRAFT.sub("-", re.sub("draft|dspark", "-", nombre + ".gguf"))
        return PIEZA if hf.es_pieza_gguf(limpio) or not cabeza.tensores else MODELO
    if artefactos.NOMBRE_DRAFT.search(nombre + "."):
        return BORRADOR
    # Sin arquitectura solo es de un modelo si dice de cuántos trozos es uno, o si no se ha podido leer.
    suelto = any(t.trozo or t.estado != INSTALADO for t in c.trozos)
    return MODELO if suelto and not hf.es_pieza_gguf(nombre + ".gguf") else PIEZA


def _papel(c: Conjunto, config: dict, nombres: set[str]) -> str:
    if c.archivos[0].lower().endswith(".gguf"):
        return _papel_gguf(c)
    if "adapter_config.json" in nombres or (c.trozos and all(t.lora for t in c.trozos)):
        return ADAPTADOR
    if all(_DE_ENTRENAR.match(a) for a in c.archivos):
        return PIEZA
    if artefactos.rol_config(config):
        return BORRADOR
    if config or os.path.basename(c.carpeta) in _CARPETAS_DE_MODELO or any(t.arquitectura for t in c.trozos):
        return MODELO
    return PIEZA


def _objeto(ruta: str) -> dict:
    try:
        datos = util.leer_json(ruta, None)
    except RecursionError:   # lo escribe cualquiera: un JSON sin fondo no puede tumbar a quien pregunta
        return {}
    return datos if isinstance(datos, dict) else {}


def _listado(carpeta: str) -> dict[str, int]:
    """{archivo: bytes} de lo que publica el repositorio en esa revisión, si la caché lo guarda. Solo lo de esa carpeta."""
    m = re.match(r"(.+/models--[^/]+)/snapshots/([^/]+)(?:/(.+))?\Z", carpeta)
    archivos = _objeto(os.path.join(m[1], "trees", m[2] + ".json")).get("files") if m else None
    if not isinstance(archivos, dict):
        return {}
    dentro = m[3] + "/" if m[3] else ""
    return {n[len(dentro):]: a["size"] for n, a in archivos.items() if n.startswith(dentro) and "/" not in n[len(dentro):]
            and isinstance(a, dict) and isinstance(a.get("size"), int)}


def _agrupar(carpeta: str, nombres: list[str]) -> list[tuple[Conjunto, int]]:
    """Los conjuntos de una carpeta y cuántos trozos tiene que tener cada uno."""
    grupos: dict[str, tuple[Conjunto, int]] = {}
    sueltos = []
    for n in sorted(nombres):
        if n.startswith(".") or not n.lower().endswith(EXTENSIONES):
            continue
        if parte := _PARTE.match(n):
            c, _ = grupos.setdefault(parte["base"] + parte["ext"].lower(), (Conjunto(carpeta, parte["base"]), int(parte["m"])))
            c.archivos.append(n)
        elif n.lower().endswith(".gguf"):
            grupos[n] = (Conjunto(carpeta, n[:-5], archivos=[n]), 1)
        else:
            sueltos.append(n)
    for indice in (n for n in nombres if n.endswith((".safetensors.index.json", ".bin.index.json"))):
        mapa = _objeto(os.path.join(carpeta, indice)).get("weight_map")
        pedidos = {str(v) for v in mapa.values()} if isinstance(mapa, dict) else set()
        if not pedidos:
            continue
        for clave in [k for k, (c, _) in grupos.items() if pedidos & set(c.archivos)]:
            del grupos[clave]
        grupos[indice] = (Conjunto(carpeta, indice.split(".")[0], archivos=sorted(pedidos & set(nombres))), len(pedidos))
        sueltos = [n for n in sueltos if n not in pedidos]
    # Sin índice, los que llevan el nombre de siempre son cada uno un modelo; los demás van juntos.
    for n in [n for n in sueltos if _PRINCIPAL.match(n) or os.path.basename(carpeta) in _CARPETAS_DE_MODELO]:
        grupos[n] = (Conjunto(carpeta, os.path.splitext(n)[0], archivos=[n]), 1)
        sueltos.remove(n)
    if sueltos:
        grupos["*"] = (Conjunto(carpeta, os.path.basename(carpeta), archivos=sueltos), len(sueltos))
    return list(grupos.values())


def conjuntos(carpeta: str, *, hondo: int = HONDO, config: dict | None = None) -> list[Conjunto]:
    """Lo que hay en una carpeta y en las que cuelgan de ella. Lanza `OSError` si alguna no se deja leer."""
    with os.scandir(carpeta) as entradas:
        vistas = sorted(((e.name, e.is_dir()) for e in entradas), key=lambda e: e[0])
    nombres = [n for n, es_carpeta in vistas if not es_carpeta]
    propia = next((c for n in ("config.json", "params.json") if (c := _objeto(os.path.join(carpeta, n)))), {}) or config or {}
    publica = _listado(carpeta)
    salida = []
    for c, total in _agrupar(carpeta, nombres):
        c.trozos = [archivo(os.path.join(carpeta, n)) for n in c.archivos]
        estados = [A_MEDIAS if t.estado == NO_INSTALADO else DANADO if t.estado == INSTALADO and publica.get(n, t.bytes) != t.bytes
                   else INSTALADO if t.estado == NO_SE_SABE and t.bytes and publica.get(n) == t.bytes else t.estado
                   for n, t in zip(c.archivos, c.trozos, strict=True)]
        c.estado = _primero(estados + ([A_MEDIAS] if len(c.archivos) < total else []), _PEOR)
        c.papel = _papel(c, propia, set(nombres)) if c.archivos else MODELO
        salida.append(c)
    # Los pesos principales que publica su repositorio y aquí no están: lo que haya suelto es solo parte de ese modelo.
    ausentes = [n for n in publica if _PRINCIPAL.match(n) and n.lower().endswith(EXTENSIONES) and n not in nombres]
    if ausentes and propia and not any(_PRINCIPAL.match(a) for c in salida for a in c.archivos):
        for c in salida:
            c.estado = _primero([c.estado, A_MEDIAS], _PEOR) if c.papel == MODELO else c.estado
    if hondo:
        for n in (n for n, es_carpeta in vistas if es_carpeta and not n.startswith(".")):
            salida += conjuntos(os.path.join(carpeta, n), hondo=hondo - 1, config=propia)
    return salida


def _de_acuerdo(trozos: list[Archivo]) -> bool:
    """Si los trozos que dicen de qué modelo son dicen todos lo mismo: misma arquitectura y mismo nombre."""
    return len({t.arquitectura for t in trozos if t.arquitectura}) <= 1 and len({t.nombre for t in trozos if t.nombre}) <= 1


def _completar_repartidos(vistos: list[Conjunto]) -> None:
    """Un GGUF repartido puede tener los trozos con otro nombre, en otra carpeta o en otra revisión del mismo repositorio: los
    que comparten todas sus versiones se publican una sola vez. Los une su cabecera, que dice cuál es cada uno, y nunca se
    mezclan trozos que dicen ser de modelos distintos."""
    sueltos: dict[tuple[int, int], list[Archivo]] = {}
    for c in vistos:
        for t in c.trozos:
            if t.trozo and t.estado == INSTALADO:
                sueltos.setdefault((t.trozo[1], t.trozo[2]), []).append(t)
    for c in vistos:
        if c.estado != A_MEDIAS or c.papel != MODELO or not c.trozos or not _de_acuerdo(c.trozos):
            continue
        if not all(t.trozo and t.estado == INSTALADO for t in c.trozos):
            continue
        _, cuantos, tensores = c.trozos[0].trozo
        if cuantos < 2:
            continue
        elegidos = list(c.trozos)
        for n in range(cuantos):
            if any(t.trozo[0] == n for t in elegidos):
                continue
            candidatos = [t for t in sueltos.get((cuantos, tensores), []) if t.trozo[0] == n and _de_acuerdo(elegidos + [t])]
            if not candidatos:
                break
            elegidos.append(candidatos[0])
        else:
            c.estado = INSTALADO


def _veredicto(carpeta: str, vistos: list[Conjunto]) -> str:
    """El de una carpeta: manda el modelo que está más arriba, no lo que lleve por dentro."""
    if partes := _objeto(os.path.join(carpeta, "model_index.json")):
        piezas = [n for n, v in partes.items() if isinstance(v, list) and any(v)]
        con_pesos = {os.path.relpath(c.carpeta, carpeta).split(os.sep)[0] for c in vistos}
        faltan = [n for n in piezas if not os.path.isdir(os.path.join(carpeta, n))
                  or n not in con_pesos and os.path.isfile(os.path.join(carpeta, n, "config.json"))]
        return _primero([c.estado for c in vistos] + ([A_MEDIAS] if faltan or not vistos else []), _PEOR)
    modelos = [c for c in vistos if c.papel == MODELO]
    arriba = min((c.carpeta.count(os.sep) for c in modelos), default=0)
    return _primero([c.estado for c in modelos if c.carpeta.count(os.sep) == arriba], _MEJOR)


def _a_medio_bajar(carpeta: str) -> bool:
    repo = carpeta.partition("/snapshots/")[0]
    try:
        return repo != carpeta and any(n.endswith(".incomplete") for n in os.listdir(os.path.join(repo, "blobs")))
    except OSError:
        return False


def carpeta(ruta: str) -> str:
    """El estado del modelo que hay en una carpeta."""
    marca, real = estado_ruta(ruta)
    if marca == FALTA:
        return NO_SE_SABE if rutas.volumen_caido(ruta) else NO_INSTALADO
    if marca != EXISTE or real is None:
        return NO_SE_SABE
    try:
        vistos = conjuntos(real)
    except FileNotFoundError:
        return NO_SE_SABE if rutas.volumen_caido(ruta) else NO_INSTALADO
    except OSError:
        return NO_SE_SABE
    _completar_repartidos(vistos)
    estado = _veredicto(real, vistos)
    return A_MEDIAS if estado == NO_INSTALADO and _a_medio_bajar(real) else estado


def es_modelo(ruta: str) -> bool:
    """Si un GGUF es un modelo y no lo que acompaña a otro: su visión, su borrador, su memoria o una LoRA."""
    lugar, nombre = os.path.split(os.path.expanduser(ruta))
    parte = _PARTE.match(nombre)
    return _papel_gguf(Conjunto(lugar, parte["base"] if parte else os.path.splitext(nombre)[0], archivos=[nombre],
                                trozos=[archivo(ruta)])) == MODELO


def trozos(ruta: str) -> list[str]:
    """Los archivos que hay que abrir para cargar ese: él solo o, si va repartido, todos."""
    parte = _PARTE.match(os.path.expanduser(ruta))
    return [f"{parte['base']}-{n:05d}-of-{parte['m']}{parte['ext']}" for n in range(1, int(parte["m"]) + 1)] if parte else [ruta]


def modelo(ruta: str) -> str:
    """El estado de lo que carga un motor: un archivo, con todos sus trozos si va repartido, o una carpeta."""
    marca, real = estado_ruta(ruta)
    if marca == EXISTE and real is not None and os.path.isdir(real):
        return carpeta(ruta)
    estados = [archivo(t).estado for t in trozos(ruta)]
    if set(estados) == {NO_INSTALADO}:
        return NO_INSTALADO
    return _primero([A_MEDIAS if e == NO_INSTALADO else e for e in estados], _PEOR)


def sin_danos(ruta: str) -> bool:
    """Si de los pesos que hay ahí ninguno está dañado ni a medias, sean de un modelo o de una pieza. Lo pregunta el Estudio, que
    trabaja con piezas sueltas y ya sabe cuáles necesita."""
    if not os.path.isdir(ruta):
        return modelo(ruta) in (INSTALADO, NO_SE_SABE)
    try:
        return all(c.estado in (INSTALADO, NO_SE_SABE) for c in conjuntos(os.path.realpath(ruta)))
    except OSError:
        return True


def repositorio(carpetas: list[str]) -> tuple[str, str | None]:
    """(estado, papel) de un repositorio de Hugging Face, con todas sus revisiones de todas las bibliotecas. El papel dice qué
    es: `modelo` o, si no lleva ninguno, lo que acompaña a otro."""
    vistos, estados = [], []
    for c in carpetas:
        marca, real = estado_ruta(c)
        if marca != EXISTE or real is None:
            estados.append(NO_INSTALADO if marca == FALTA and not rutas.volumen_caido(c) else NO_SE_SABE)
            continue
        try:
            vistos.append((real, conjuntos(real)))
        except OSError:
            estados.append(NO_SE_SABE)
    _completar_repartidos([c for _, suyos in vistos for c in suyos])
    estados += [_veredicto(real, suyos) for real, suyos in vistos]
    estado = _primero(estados, _MEJOR)
    if estado == NO_INSTALADO and any(_a_medio_bajar(real) for real, _ in vistos):
        estado = A_MEDIAS
    papeles = {c.papel for _, suyos in vistos for c in suyos}
    return estado, next((p for p in (MODELO, BORRADOR, VISION, ADAPTADOR, PIEZA) if p in papeles), None)
