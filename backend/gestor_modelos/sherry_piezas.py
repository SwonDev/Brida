"""Las piezas de SherryOmni entera, sacadas de los pesos oficiales en este Mac.

SherryOmni es Qwen4-35B-A3B con un oído propio y un ajuste de rango 32 en las proyecciones de atención, ya sumado a sus
pesos. En vez de bajar otra vez el Qwen4 (122 GB), se usa el GGUF de ISTA instalado y se crean:
- `ajuste.gguf`: la diferencia con el Qwen4 oficial, como LoRA. De 1.102 tensores cambian 130: solo se bajan esos, a trozos;
- `oido.gguf`: el codificador acústico y su proyector, a 8 bits (oye igual que a 16).

Nada se da por bueno sin comprobarlo: lo que el ajuste no explica tiene que ser menor que el redondeo de los pesos, y el
Qwen4 instalado tiene que ser, fila a fila, el mismo al que se le resta. Corre con el Python de mlx-audio (`python -I`), que
trae numpy. Configuración por stdin: {"oido": carpeta con los pesos del oído, "qwen4": [{"ruta", "sha256"} del
modelo y de su tabla n-gram], "destino"}. Por la salida va una línea JSON por avance, `{"parte": 0…1}`, y si falla, `{"error": "red" | "qwen4" | "interno", "detalle"}`:
el detalle es para el registro.
"""
from __future__ import annotations

import concurrent.futures
import contextlib
import hashlib
import json
import math
import mmap
import os
import re
import struct
import sys
import time
import urllib.error
import urllib.request

import numpy as np

SHERRY = ("valendra/sherryomni-1.0", "80c5e4e53d184d7efbc189d5569d27d502a37d23")
QWEN4 = ("Qwen/Qwen4-35B-A3B", "c93e56b88723044caa5fb44d752795e41f7a0cc8")
RANGO = 32
RESTO_MAXIMO = 1.5              # veces el redondeo de bf16; en este modelo sale entre 0,6 y 1
PARECIDO_MINIMO = 0.999         # con las cabezas mal colocadas cae a menos de 0,1
K, V, ANCHO = 16, 32, 128       # cabezas de claves y de valores de la atención lineal
CAPAS = 40
F32, Q8, BF16, F16 = 0, 8, 30, 1
PIEZAS = ("ajuste.gguf", "oido.gguf")
# llama.cpp busca la segunda parte por el nombre de la primera; en el repositorio de ISTA se llaman de otra forma.
PARTES = ("Qwen4-00001-of-00002.gguf", "Qwen4-00002-of-00002.gguf")

# llama.cpp quiere las cabezas de valores alternadas; los pesos oficiales las llevan agrupadas.
CABEZAS = np.arange(V * ANCHO).reshape(K, V // K, ANCHO).transpose(1, 0, 2).reshape(-1)
LINEAL = ("linear_attn.in_proj_qkv", "linear_attn.in_proj_z", "linear_attn.out_proj")
COMPLETA = {"self_attn.q_proj": "attn_q", "self_attn.k_proj": "attn_k", "self_attn.v_proj": "attn_v", "self_attn.o_proj": "attn_output"}


def es_lineal(capa: int) -> bool:
    return capa % 4 != 3


def bf16(crudo) -> np.ndarray:
    return (np.frombuffer(crudo, "<u2").astype(np.uint32) << 16).view(np.float32)


# --- pesos oficiales, por trozos ----------------------------------------------------------------------------------------

class Remoto:
    """Lee tensores sueltos de un repositorio de Hugging Face fijado por commit."""

    def __init__(self, repo: str, commit: str):
        self.base = f"https://huggingface.co/{repo}/resolve/{commit}/"
        self.finales: dict[str, str] = {}
        with urllib.request.urlopen(self.base + "model.safetensors.index.json", timeout=60) as r:
            self.archivo_de = json.load(r)["weight_map"]
        self.cabeceras: dict[str, tuple[int, dict]] = {}

    def _trozo(self, archivo: str, desde: int, largo: int) -> bytes:
        fallo: Exception | None = None
        for intento in range(6):
            try:
                if archivo not in self.finales:            # la dirección final se pide una vez: el Hub limita las peticiones
                    with urllib.request.urlopen(urllib.request.Request(self.base + archivo, headers={"Range": "bytes=0-0"}), timeout=60) as r:
                        self.finales[archivo] = r.geturl()
                peticion = urllib.request.Request(self.finales[archivo], headers={"Range": f"bytes={desde}-{desde + largo - 1}"})
                with urllib.request.urlopen(peticion, timeout=120) as r:
                    datos = r.read(largo + 1)
                if len(datos) == largo:
                    return datos
                fallo = OSError("respuesta incompleta")
            except OSError as e:
                fallo = e
                self.finales.pop(archivo, None)            # las direcciones firmadas caducan
            time.sleep(1 + 2 * intento)
        raise SinRed(f"no se pudo leer {archivo}: {fallo}")

    def tensor(self, nombre: str, filas: tuple[int, int] | None = None) -> np.ndarray:
        archivo = self.archivo_de[nombre]
        if archivo not in self.cabeceras:
            largo, = struct.unpack("<Q", self._trozo(archivo, 0, 8))
            if largo > 64 * 1024 * 1024:
                raise RuntimeError(f"cabecera no válida en {archivo}")
            self.cabeceras[archivo] = (8 + largo, json.loads(self._trozo(archivo, 8, largo)))
        base, cabecera = self.cabeceras[archivo]
        t = cabecera[nombre]
        if t["dtype"] != "BF16" or len(t["shape"]) != 2:
            raise RuntimeError(f"{nombre}: se esperaba una matriz BF16")
        alto, ancho = t["shape"]
        desde, cuantas = filas or (0, alto)
        inicio = base + t["data_offsets"][0] + desde * ancho * 2
        return bf16(self._trozo(archivo, inicio, cuantas * ancho * 2)).reshape(cuantas, ancho)


def par(ajustado: np.ndarray, original: np.ndarray) -> tuple[np.ndarray, np.ndarray, float]:
    """A y B de rango 32 con B·A = ajustado − original, y cuántas veces el redondeo de bf16 queda fuera."""
    d = ajustado.astype(np.float64) - original
    valores, vectores = np.linalg.eigh(d.T @ d)
    valores, vectores = valores[::-1].clip(0), vectores[:, ::-1][:, :RANGO]
    paso = np.exp2(np.floor(np.log2(np.abs(ajustado) + 1e-30)) - 7)
    redondeo = float(np.square(paso, dtype=np.float64).sum() / 12)
    b = d @ vectores
    escala = np.sqrt(np.linalg.norm(b, axis=0))
    escala[escala == 0] = 1
    return (vectores * escala).T.astype(np.float32), (b / escala).astype(np.float32), float(valores[RANGO:].sum() / max(redondeo, 1e-30))


# --- GGUF ---------------------------------------------------------------------------------------------------------------

def cuantiza_q8(x: np.ndarray) -> bytes:
    """Q8_0: bloques de 32 con su escala en media precisión."""
    bloques = x.reshape(-1, 32)
    escala = np.abs(bloques).max(axis=1) / 127
    inversa = np.divide(1, escala, out=np.zeros_like(escala), where=escala > 0)
    enteros = bloques * inversa[:, None]
    enteros = np.trunc(enteros + np.copysign(0.5, enteros)).astype(np.int8)
    return np.concatenate((escala.astype("<f2")[:, None].view(np.int8), enteros), axis=1).tobytes()


def en_bytes(x: np.ndarray, tipo: int) -> bytes:
    if tipo == Q8:
        return cuantiza_q8(x.astype(np.float32))
    return x.astype("<f2" if tipo == F16 else "<f4").tobytes()


class Gguf:
    """Escribe un GGUF: metadatos, índice y tensores alineados. Los datos se escriben según llegan."""

    ALINEA = 32

    def __init__(self, arquitectura: str):
        self.meta: list[tuple[str, object]] = [("general.architecture", arquitectura)]
        self.tensores: list[tuple[str, tuple[int, ...], int, bytes]] = []

    def pon(self, nombre: str, x: np.ndarray, tipo: int = F32) -> None:
        self.tensores.append((nombre, x.shape[::-1], tipo, en_bytes(np.ascontiguousarray(x), tipo)))

    @staticmethod
    def _texto(t: str) -> bytes:
        crudo = t.encode()
        return struct.pack("<Q", len(crudo)) + crudo

    def _valor(self, v) -> bytes:
        if isinstance(v, bool):
            return struct.pack("<I?", 7, v)
        if isinstance(v, int):
            return struct.pack("<II", 4, v)
        if isinstance(v, float):
            return struct.pack("<If", 6, v)
        return struct.pack("<I", 8) + self._texto(str(v))

    def guarda(self, ruta: str) -> None:
        provisional = ruta + ".parcial"
        with open(provisional, "wb") as f:
            f.write(b"GGUF" + struct.pack("<IQQ", 3, len(self.tensores), len(self.meta)))
            for clave, valor in self.meta:
                f.write(self._texto(clave) + self._valor(valor))
            desde = 0
            for nombre, dims, tipo, datos in self.tensores:
                f.write(self._texto(nombre) + struct.pack(f"<I{len(dims)}QIQ", len(dims), *dims, tipo, desde))
                desde += -(-len(datos) // self.ALINEA) * self.ALINEA
            f.write(bytes(-f.tell() % self.ALINEA))
            for *_, datos in self.tensores:
                f.write(datos + bytes(-len(datos) % self.ALINEA))
            f.flush()
            os.fsync(f.fileno())
        os.replace(provisional, ruta)


class LectorGguf:
    """Lo justo para leer filas de un GGUF en BF16 o Q8_0."""

    def __init__(self, ruta: str):
        self.f = open(ruta, "rb")
        if self.f.read(4) != b"GGUF":
            raise OtroQwen4("no es un GGUF")
        _, tensores, claves = struct.unpack("<IQQ", self.f.read(20))
        self.meta = {self._texto(): self._valor(self._entero()) for _ in range(claves)}
        self.tensores = {}
        for _ in range(tensores):
            nombre, n = self._texto(), self._entero()
            dims = struct.unpack(f"<{n}Q", self.f.read(8 * n))
            self.tensores[nombre] = (dims, *struct.unpack("<IQ", self.f.read(12)))
        alinea = self.meta.get("general.alignment", 32)
        self.base = -(-self.f.tell() // alinea) * alinea

    def _entero(self) -> int:
        return struct.unpack("<I", self.f.read(4))[0]

    def _texto(self) -> str:
        largo, = struct.unpack("<Q", self.f.read(8))
        return self.f.read(largo).decode("utf-8", "replace")

    def _valor(self, tipo: int):
        if tipo == 8:
            return self._texto()
        if tipo == 9:
            de, cuantos = struct.unpack("<IQ", self.f.read(12))
            return [self._valor(de) for _ in range(cuantos)]
        forma = {0: "B", 1: "b", 2: "H", 3: "h", 4: "I", 5: "i", 6: "f", 7: "?", 10: "Q", 11: "q", 12: "d"}[tipo]
        return struct.unpack("<" + forma, self.f.read(struct.calcsize("<" + forma)))[0]

    def filas(self, nombre: str, desde: int, cuantas: int) -> np.ndarray:
        dims, tipo, sitio = self.tensores[nombre]
        largo = {Q8: dims[0] // 32 * 34, BF16: dims[0] * 2}.get(tipo)
        if largo is None:
            raise RuntimeError(f"{nombre}: cuantización no prevista ({tipo})")
        crudo = os.pread(self.f.fileno(), largo * cuantas, self.base + sitio + largo * desde)
        if tipo == BF16:
            return bf16(crudo).reshape(cuantas, -1)
        bloques = np.frombuffer(crudo, np.int8).reshape(-1, 34)
        return (bloques[:, 2:] * bloques[:, :2].copy().view("<f2").astype(np.float32)).reshape(cuantas, -1)


# --- ajuste ---------------------------------------------------------------------------------------------------------------

def oficial(capa: int, resto: str) -> str:
    return f"model.language_model.layers.{capa}.{resto}.weight"


def comprueba_qwen4(qwen4: LectorGguf, remoto, capa: int) -> None:
    """El Qwen4 instalado y el oficial, comparados por filas de cada matriz a la que se aplica el ajuste."""
    casos: list[tuple[str, int, str, int, bool]] = []
    if es_lineal(capa):
        junta = f"blk.{capa}.attn_qkv_gate.weight"
        cabeza = ANCHO                                      # la segunda cabeza: distinta según el orden
        casos = [(junta, 0, LINEAL[0], 0, False), (junta, 2 * K * ANCHO + cabeza, LINEAL[0], 2 * K * ANCHO + int(CABEZAS[cabeza]), False),
                 (junta, 2 * K * ANCHO + V * ANCHO + cabeza, LINEAL[1], int(CABEZAS[cabeza]), False),
                 (f"blk.{capa}.ssm_out.weight", 0, LINEAL[2], 0, True)]
    else:
        casos = [(f"blk.{capa}.{gguf}.weight", 0, nombre, 0, False) for nombre, gguf in COMPLETA.items()]
    for gguf, fila, nombre, fila_oficial, columnas in casos:
        if gguf not in qwen4.tensores:
            raise OtroQwen4(f"no tiene {gguf}")
        a, b = qwen4.filas(gguf, fila, 8), remoto.tensor(oficial(capa, nombre), (fila_oficial, 8))
        if columnas:
            b = b[:, CABEZAS]
        parecido = float((a * b).sum() / (np.linalg.norm(a) * np.linalg.norm(b) + 1e-30))
        if parecido < PARECIDO_MINIMO:
            raise OtroQwen4(f"{gguf} se parece {parecido:.3f}")


def ajuste_de_capa(sherry, qwen, capa: int) -> list[tuple[str, np.ndarray, np.ndarray]]:
    def saca(nombre: str):
        a, b, resto = par(sherry.tensor(f"model.layers.{capa}.{nombre}.weight"), qwen.tensor(oficial(capa, nombre)))
        if resto > RESTO_MAXIMO:
            raise RuntimeError(f"la diferencia de la capa {capa} ({nombre}) no cabe en rango {RANGO}: {resto:.2f}")
        return a, b
    if not es_lineal(capa):
        return [(f"blk.{capa}.{gguf}.weight", *saca(nombre)) for nombre, gguf in COMPLETA.items()]
    (a1, b1), (a2, b2), (a3, b3) = map(saca, LINEAL)
    fijas = 2 * K * ANCHO                                   # consultas y claves no cambian de sitio
    b1, b2 = np.concatenate((b1[:fijas], b1[fijas:][CABEZAS])), b2[CABEZAS]
    # El GGUF junta las dos proyecciones en una matriz: su ajuste es el de cada una en su bloque.
    b = np.zeros((len(b1) + len(b2), 2 * RANGO), np.float32)
    b[:len(b1), :RANGO], b[len(b1):, RANGO:] = b1, b2
    return [(f"blk.{capa}.attn_qkv_gate.weight", np.concatenate((a1, a2)), b), (f"blk.{capa}.ssm_out.weight", a3[:, CABEZAS], b3)]


def crea_ajuste(ruta_qwen4: str, destino: str, avance) -> None:
    qwen4 = LectorGguf(ruta_qwen4)
    if qwen4.meta.get("general.architecture") != "qwen4exp":
        raise OtroQwen4("es otra arquitectura")
    sherry, qwen = Remoto(*SHERRY), Remoto(*QWEN4)
    salida = Gguf("qwen4exp")
    salida.meta += [("general.type", "adapter"), ("adapter.type", "lora"), ("general.name", "SherryOmni 1.0"),
                    ("general.license", "mit"), ("adapter.lora.alpha", 0.0)]
    with concurrent.futures.ThreadPoolExecutor(3) as hilos:
        list(hilos.map(lambda capa: comprueba_qwen4(qwen4, qwen, capa), range(CAPAS)))
        for hechas, capa in enumerate(hilos.map(lambda capa: ajuste_de_capa(sherry, qwen, capa), range(CAPAS)), 1):
            for nombre, a, b in capa:
                salida.pon(nombre + ".lora_a", a, F16)
                salida.pon(nombre + ".lora_b", b, F16)
            avance("ajuste", hechas / CAPAS)
    salida.guarda(destino)


# --- oído -----------------------------------------------------------------------------------------------------------------

DE_CAPA = {"self_attn.q_proj": "attn_q", "self_attn.k_proj": "attn_k", "self_attn.v_proj": "attn_v", "self_attn.o_proj": "attn_out",
           "self_attn.q_norm": "attn_q_norm", "self_attn.k_norm": "attn_k_norm", "norm_self_att": "ln1", "norm_conv": "norm_conv",
           "norm_feed_forward1": "ffn_norm", "norm_feed_forward2": "ffn_norm_1", "conv.depthwise_conv": "conv_dw",
           "conv.pointwise_conv1": "conv_pw1", "conv.pointwise_conv2": "conv_pw2",
           **{f"feed_forward{n}.{p}_proj": f"ffn_{p}{'_1' if n == 2 else ''}" for n in (1, 2) for p in ("up", "gate", "down")}}


def filtros_mel(hz: int, fft: int, bandas: int) -> np.ndarray:
    """El banco de filtros de Slaney, normalizado por área, como lo calcula la referencia."""
    lineal, corte, paso = 3 / 200, 1000.0, math.log(6.4) / 27
    def a_mel(f):
        return f * lineal if f < corte else 15 + math.log(f / corte) / paso
    mel = np.linspace(a_mel(0.0), a_mel(hz / 2), bandas + 2)
    centros = np.where(mel < 15, mel / lineal, corte * np.exp(paso * (mel - 15)))
    frecuencias = np.linspace(0, hz / 2, fft // 2 + 1)
    ancho, distancia = np.diff(centros), centros[None] - frecuencias[:, None]
    filtros = np.maximum(0, np.minimum(-distancia[:, :-2] / ancho[:-1], distancia[:, 2:] / ancho[1:]))
    return (filtros * (2 / (centros[2:] - centros[:-2]))).T


def crea_oido(carpeta: str, destino: str) -> None:
    with open(os.path.join(carpeta, "config.json"), encoding="utf-8") as f:
        conf = json.load(f)
    with open(os.path.join(carpeta, "processor_config.json"), encoding="utf-8") as f:
        entrada = json.load(f)["feature_extractor"]
    ac = conf["acoustic_config"]
    with open(os.path.join(carpeta, "acoustic.safetensors"), "rb") as f, \
            contextlib.closing(mmap.mmap(f.fileno(), 0, access=mmap.ACCESS_READ)) as mapa:
        largo, = struct.unpack("<Q", mapa[:8])
        cabecera = json.loads(mapa[8:8 + largo])

        def tensor(nombre: str) -> np.ndarray:
            t = cabecera[nombre]
            crudo = mapa[8 + largo + t["data_offsets"][0]:8 + largo + t["data_offsets"][1]]
            return (bf16(crudo) if t["dtype"] == "BF16" else np.frombuffer(crudo, "<f4")).reshape(t["shape"])

        salida = Gguf("clip")
        salida.meta += [("general.type", "mmproj"), ("general.name", "SherryOmni 1.0 (oído)"), ("general.license", "apache-2.0"),
                        ("clip.has_audio_encoder", True), ("clip.audio.projector_type", "cohere_asr_v2"),
                        ("clip.projector_type", "cohere_asr_v2"),
                        ("clip.audio.projection_dim", conf["thinker_config"]["hidden_size"]),
                        ("clip.audio.embedding_length", ac["hidden_size"]), ("clip.audio.feed_forward_length", ac["intermediate_size"]),
                        ("clip.audio.block_count", ac["num_hidden_layers"]),
                        ("clip.audio.attention.head_count", ac["num_attention_heads"]),
                        ("clip.audio.num_mel_bins", ac["num_mel_bins"]),
                        ("clip.audio.attention.layer_norm_epsilon", float(ac["rms_norm_eps"])),
                        ("clip.audio.subsampling_factor", ac["subsampling_factor"]),
                        ("clip.audio.conv_kernel_size", ac["conv_kernel_size"])]
        for nombre in cabecera:
            if m := re.fullmatch(r"encoder\.layers\.(\d+)\.conv\.norm\.weight", nombre):
                # La normalización por lotes ya entrenada es una escala y un desplazamiento fijos.
                raiz, capa = nombre.removesuffix("weight"), m[1]
                escala = tensor(raiz + "weight") / np.sqrt(tensor(raiz + "running_var") + 1e-5)
                salida.pon(f"a.blk.{capa}.conv_norm.weight", escala)
                salida.pon(f"a.blk.{capa}.conv_norm.bias", tensor(raiz + "bias") - tensor(raiz + "running_mean") * escala)
            elif ".conv.norm." in nombre or nombre == "__metadata__":
                continue
            elif m := re.fullmatch(r"encoder\.layers\.(\d+)\.(.+)\.(weight|bias)", nombre):
                x = tensor(nombre)
                x = x.reshape([n for n in x.shape if n != 1]) if m[2].startswith("conv.") else x
                salida.pon(f"a.blk.{m[1]}.{DE_CAPA[m[2]]}.{m[3]}", x, Q8 if x.ndim == 2 and "depthwise" not in m[2] else F32)
            elif m := re.fullmatch(r"encoder\.subsampler\.layers\.(\d+)\.(weight|bias)", nombre):
                x = tensor(nombre)
                salida.pon(f"a.conv1d.{m[1]}.{m[2]}", x.reshape(1, -1, 1, 1) if m[2] == "bias" else x)
            elif m := re.fullmatch(r"encoder\.subsampler\.linear\.(weight|bias)", nombre):
                salida.pon(f"a.pre_encode.out.{m[1]}", tensor(nombre), Q8 if m[1] == "weight" else F32)
            elif nombre == "encoder.out_norm.weight":
                salida.pon("a.post_ln.weight", tensor(nombre))
            elif not nombre.startswith("projector.project."):
                raise RuntimeError(f"tensor no previsto en el oído: {nombre}")
        norma, sube, media, baja, final = (tensor(f"projector.project.{i}.weight") for i in range(5))
        puerta, valor = np.split(sube, 2)
        for nombre, x in (("mm.a.norm_pre", norma), ("mm.a.mlp.0", puerta), ("mm.a.mlp.1", valor), ("mm.a.norm_mid", media),
                          ("mm.a.mlp.2", baja), ("mm.a.mlp_norm.0", final * conf.get("projector_scale", 0.0115))):
            salida.pon(nombre + ".weight", x)
        salida.pon("a.mel_filters", filtros_mel(entrada["sampling_rate"], entrada["n_fft"], entrada["feature_size"]))
        n = entrada["win_length"]
        salida.pon("a.window", 0.5 - 0.5 * np.cos(2 * np.pi * np.arange(n) / (n - 1)))
        salida.guarda(destino)


# --- todo junto ----------------------------------------------------------------------------------------------------------

class OtroQwen4(RuntimeError):
    """El Qwen4 instalado está dañado o no es el que ajusta Sherry."""


class SinRed(RuntimeError):
    """Hugging Face no contesta o corta la descarga."""


def huella(ruta: str) -> str:
    h = hashlib.sha256()
    with open(ruta, "rb") as f:
        while trozo := f.read(1 << 24):
            h.update(trozo)
    return h.hexdigest()


def enlaza(origen: str, destino: str) -> None:
    provisional = destino + ".parcial"
    with contextlib.suppress(FileNotFoundError):
        os.unlink(provisional)
    os.symlink(origen, provisional)
    os.replace(provisional, destino)


def crea(conf: dict, avance) -> None:
    destino, qwen4 = conf["destino"], conf["qwen4"]
    en = {n: os.path.join(destino, n) for n in (*PIEZAS, *PARTES)}
    with contextlib.suppress(FileNotFoundError):
        os.unlink(os.path.join(destino, "hecho.json"))      # hasta el final, nada vale
    with concurrent.futures.ThreadPoolExecutor(2) as hilos:
        huellas = list(hilos.map(lambda a: huella(a["ruta"]) == a["sha256"], qwen4))
    if not all(huellas):
        raise OtroQwen4("la huella no coincide")
    avance(0.1)
    for a, parte in zip(qwen4, PARTES):
        enlaza(a["ruta"], en[parte])
    crea_oido(conf["oido"], en["oido.gguf"])
    avance(0.15)
    crea_ajuste(qwen4[0]["ruta"], en["ajuste.gguf"], lambda _, parte: avance(0.15 + 0.85 * parte))
    hecho = {"qwen4": [a["ruta"] for a in qwen4],
             "bytes": {n: os.path.getsize(en[n]) for n in (*PIEZAS, PARTES[0])}}
    with open(os.path.join(destino, "hecho.json.parcial"), "w", encoding="utf-8") as f:
        json.dump(hecho, f)
    os.replace(os.path.join(destino, "hecho.json.parcial"), os.path.join(destino, "hecho.json"))


def main() -> int:
    def di(**dato) -> None:
        print(json.dumps(dato, ensure_ascii=False), flush=True)
    try:
        crea(json.loads(sys.stdin.read()), lambda parte: di(parte=round(parte, 3)))
    except Exception as e:                                  # noqa: BLE001 — la causa se cuenta a la persona
        causa = "qwen4" if isinstance(e, OtroQwen4) else "red" if isinstance(e, (SinRed, urllib.error.URLError)) else "interno"
        di(error=causa, detalle=f"{type(e).__name__}: {e}"[:400])
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
