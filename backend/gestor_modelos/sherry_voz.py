"""La voz de SherryOmni 1.0 en MLX: del texto que va llegando a audio de 24 kHz, por tramas de 80 ms.

Tres piezas, todas de `speech.safetensors`:
- Talker: un transformador con expertos que recibe el texto (ya con el vocabulario de voz) y da un código por trama;
- predictor: completa cada trama con los otros quince códigos;
- Code2Wav: convierte los códigos en onda.

El texto entra de una vez o a trozos: si el siguiente trozo no ha llegado, la voz espera; no rellena con silencio.
"""
from __future__ import annotations

import json
import math
import os
import re
import struct

import mlx.core as mx
import numpy as np

HZ = 24000
TRAMAS_MAX = 2048
# El vocabulario de voz parte el texto en estos signos y en grupos de ocho letras de las escrituras sin espacios.
CORTE = re.compile(r"[，。！？、；]|[\u3040-\u30ff\u3400-\u9fff\u0e00-\u0e7f]{8}")


def _tokenizador(carpeta: str):
    """El vocabulario de voz es el de Qwen2, que solo viene como lista de piezas y uniones.

    Se arma con el formato de `tokenizer.json`: las clases de Python de `tokenizers` cambian entre versiones."""
    from tokenizers import Tokenizer
    with open(os.path.join(carpeta, "vocab.json"), encoding="utf-8") as f:
        piezas = json.load(f)
    with open(os.path.join(carpeta, "merges.txt"), encoding="utf-8") as f:
        uniones = [l for l in f.read().split("\n") if l and not l.startswith("#version")]
    corte = (r"(?i:'s|'t|'re|'ve|'m|'ll|'d)|[^\r\n\p{L}\p{N}]?\p{L}+|\p{N}| ?[^\s\p{L}\p{N}]+[\r\n]*|\s*[\r\n]+|\s+(?!\S)|\s+")
    bytes_ = {"type": "ByteLevel", "add_prefix_space": False, "trim_offsets": False, "use_regex": False}
    tok = Tokenizer.from_str(json.dumps({
        "version": "1.0", "truncation": None, "padding": None, "added_tokens": [], "normalizer": {"type": "NFC"},
        "pre_tokenizer": {"type": "Sequence", "pretokenizers": [
            {"type": "Split", "pattern": {"Regex": corte}, "behavior": "Isolated", "invert": False}, bytes_]},
        "post_processor": None, "decoder": bytes_,
        "model": {"type": "BPE", "dropout": None, "unk_token": None, "continuing_subword_prefix": "",
                  "end_of_word_suffix": "", "fuse_unk": False, "byte_fallback": False, "vocab": piezas, "merges": uniones}}))
    return tok.compile() if hasattr(tok, "compile") else tok      # desde tokenizers 1.0 se codifica con la versión compilada


class Tensores:
    """Lee tensores sueltos de un safetensors sin cargar el archivo entero."""

    def __init__(self, ruta: str):
        self.f = open(ruta, "rb")
        largo, = struct.unpack("<Q", self.f.read(8))
        self.cabecera = json.loads(self.f.read(largo))
        self.cabecera.pop("__metadata__", None)
        self.base = 8 + largo

    def filas(self, nombre: str, indices) -> np.ndarray:
        c = self.cabecera[nombre]
        assert c["dtype"] == "BF16"
        ancho = c["shape"][1] * 2
        crudo = b"".join(os.pread(self.f.fileno(), ancho, self.base + c["data_offsets"][0] + int(i) * ancho) for i in indices)
        return (np.frombuffer(crudo, "<u2").astype(np.uint32) << 16).view(np.float32).reshape(len(indices), -1)


class Lineal:
    def __init__(self, peso, sesgo=None, bits: int = 0):
        self.sesgo, self.bits = sesgo, bits
        self.p = mx.quantize(peso, group_size=64, bits=bits) if bits else (peso,)

    def __call__(self, x):
        if self.bits:
            y = mx.quantized_matmul(x, *self.p, transpose=True, group_size=64, bits=self.bits)
        else:
            y = x @ self.p[0].T
        return y if self.sesgo is None else y + self.sesgo

    def expertos(self, x, cuales):
        if self.bits:
            return mx.gather_qmm(x, *self.p, rhs_indices=cuales, transpose=True, group_size=64, bits=self.bits)
        return mx.gather_mm(x, self.p[0].swapaxes(-1, -2), rhs_indices=cuales)


class Cache:
    """Claves y valores de una capa, en un búfer que crece por bloques."""

    def __init__(self):
        self.k = self.v = None
        self.n = 0

    def suma(self, k, v):
        fin = self.n + k.shape[2]
        if self.k is None or fin > self.k.shape[2]:
            forma = (*k.shape[:2], (k.shape[2] + 255) // 256 * 256, k.shape[3])
            nk, nv = mx.zeros(forma, k.dtype), mx.zeros(forma, v.dtype)
            self.k = nk if self.k is None else mx.concatenate([self.k[:, :, :self.n], nk], axis=2)
            self.v = nv if self.v is None else mx.concatenate([self.v[:, :, :self.n], nv], axis=2)
        self.k[:, :, self.n:fin], self.v[:, :, self.n:fin] = k, v
        self.n = fin
        return self.k[:, :, :fin], self.v[:, :, :fin]


class Atencion:
    def __init__(self, w, p, cabezas, grupos, ancho, theta, bits=0, norma=True):
        self.q, self.k, self.v, self.o = (Lineal(w[f"{p}.{n}_proj.weight"], bits=bits) for n in "qkvo")
        self.nq = w[f"{p}.q_norm.weight"] if norma else None
        self.nk = w[f"{p}.k_norm.weight"] if norma else None
        self.cabezas, self.grupos, self.ancho, self.theta = cabezas, grupos, ancho, theta

    def __call__(self, x, cache=None, mascara="causal"):
        b, n, _ = x.shape
        q = self.q(x).reshape(b, n, self.cabezas, self.ancho)
        k = self.k(x).reshape(b, n, self.grupos, self.ancho)
        v = self.v(x).reshape(b, n, self.grupos, self.ancho).transpose(0, 2, 1, 3)
        if self.nq is not None:
            q, k = mx.fast.rms_norm(q, self.nq, 1e-6), mx.fast.rms_norm(k, self.nk, 1e-6)
        desde = cache.n if cache is not None else 0
        giro = dict(traditional=False, base=self.theta, scale=1.0, offset=desde)
        q = mx.fast.rope(q.transpose(0, 2, 1, 3), self.ancho, **giro)
        k = mx.fast.rope(k.transpose(0, 2, 1, 3), self.ancho, **giro)
        if cache is not None:
            k, v = cache.suma(k, v)
        if n == 1 and isinstance(mascara, str):
            mascara = None                      # una sola posición ve todo lo anterior
        y = mx.fast.scaled_dot_product_attention(q, k, v, scale=self.ancho ** -0.5, mask=mascara)
        return self.o(y.transpose(0, 2, 1, 3).reshape(b, n, -1))


class Mlp:
    def __init__(self, w, p, bits=0):
        self.g, self.u, self.d = (Lineal(w[f"{p}.{n}_proj.weight"], bits=bits) for n in ("gate", "up", "down"))

    def __call__(self, x):
        return self.d(mx.sigmoid(g := self.g(x)) * g * self.u(x))


class Expertos:
    """Mezcla de expertos con un experto compartido. La puerta se queda en su precisión original."""

    def __init__(self, w, p, n, usa, bits):
        def pila(x):
            return Lineal(mx.stack([w.pop(f"{p}.experts.{e}.{x}_proj.weight") for e in range(n)]), bits=bits)
        self.g, self.u, self.d = pila("gate"), pila("up"), pila("down")
        self.puerta, self.usa = Lineal(w[f"{p}.gate.weight"]), usa
        self.comun, self.puerta_comun = Mlp(w, f"{p}.shared_expert", bits), Lineal(w[f"{p}.shared_expert_gate.weight"])

    def __call__(self, x):
        reparto = mx.softmax(self.puerta(x).astype(mx.float32), axis=-1, precise=True)
        cuales = mx.argpartition(reparto, kth=-self.usa, axis=-1)[..., -self.usa:]
        peso = mx.take_along_axis(reparto, cuales, axis=-1)
        peso = (peso / peso.sum(-1, keepdims=True)).astype(x.dtype)
        e = x[..., None, None, :]
        g = self.g.expertos(e, cuales)
        y = self.d.expertos(mx.sigmoid(g) * g * self.u.expertos(e, cuales), cuales).squeeze(-2)
        return (y * peso[..., None]).sum(-2) + mx.sigmoid(self.puerta_comun(x)) * self.comun(x)


class Capa:
    def __init__(self, w, p, atencion, mlp, eps, escalas=False):
        self.a, self.m, self.eps = atencion, mlp, eps
        self.n1, self.n2 = w[f"{p}.input_layernorm.weight"], w[f"{p}.post_attention_layernorm.weight"]
        self.e1 = w[f"{p}.self_attn_layer_scale.scale"] if escalas else None
        self.e2 = w[f"{p}.mlp_layer_scale.scale"] if escalas else None

    def __call__(self, x, cache=None, mascara="causal"):
        y = self.a(mx.fast.rms_norm(x, self.n1, self.eps), cache, mascara)
        x = x + (y if self.e1 is None else self.e1 * y)
        y = self.m(mx.fast.rms_norm(x, self.n2, self.eps))
        return x + (y if self.e2 is None else self.e2 * y)


class Code2Wav:
    """De códigos a onda, por trozos y con estado: cada trozo sigue donde quedó el anterior, así que el resultado es el
    mismo que decodificar todo de una vez y solo se calculan las tramas nuevas."""

    def __init__(self, w, cfg):
        self.cfg = cfg
        # Las convoluciones de MLX llevan los canales al final.
        for k in [k for k in w if k.startswith("code2wav.") and w[k].ndim == 3]:
            traspuesta = re.search(r"upsample\.\d+\.0\.conv|decoder\.\d+\.block\.1\.conv", k)
            w[k] = w[k].transpose(1, 2, 0) if traspuesta else w[k].transpose(0, 2, 1)
        self.w = {k[9:]: v.astype(mx.float32) for k, v in w.items() if k.startswith("code2wav.")}
        c, eps = cfg, cfg["rms_norm_eps"]
        ancho = c["hidden_size"] // c["num_attention_heads"]
        self.capas = []
        for i in range(c["num_hidden_layers"]):
            p = f"pre_transformer.layers.{i}"
            a = Atencion(self.w, f"{p}.self_attn", c["num_attention_heads"], c["num_key_value_heads"], ancho,
                         c["rope_theta"], norma=False)
            self.capas.append(Capa(self.w, p, a, Mlp(self.w, f"{p}.mlp"), eps, escalas=True))
        self._sigue = mx.compile(self._onda)
        self.vacio = {}
        self._onda(mx.zeros((1, c["num_quantizers"], 1), mx.int32), {}, mx.array(0))   # apunta las formas del estado

    def nuevo(self) -> dict:
        """El estado de una frase que empieza: todo a cero."""
        return {"tramas": mx.array(0), "memoria": {k: mx.zeros(f) for k, f in self.vacio.items()}}

    def onda(self, codigos, estado: dict):
        """`codigos`: [1, 16, tramas]. Devuelve sus muestras, entre −1 y 1, y deja el estado listo para el trozo siguiente."""
        y, estado["memoria"] = self._sigue(codigos, estado["memoria"], estado["tramas"])
        estado["tramas"] = estado["tramas"] + codigos.shape[2]
        return y

    def _previo(self, memoria, nueva, clave, x, n):
        """Antepone a `x` sus `n` posiciones anteriores y guarda las últimas para el trozo siguiente."""
        previo = memoria.get(clave)
        if previo is None:
            previo = mx.zeros((1, n, x.shape[-1]))
            self.vacio[clave] = previo.shape
        x = mx.concatenate([previo, x], axis=1)
        nueva[clave] = x[:, -n:]
        return x

    def _onda(self, codigos, memoria, tramas):
        c, w, nueva = self.cfg, self.w, {}

        def conv(x, p, dilatacion=1, grupos=1):
            peso = w[f"{p}.conv.weight"]
            if peso.shape[1] > 1:
                x = self._previo(memoria, nueva, p, x, (peso.shape[1] - 1) * dilatacion)
            return mx.conv1d(x, peso, dilation=dilatacion, groups=grupos) + w[f"{p}.conv.bias"]

        def sube(x, p, paso):
            peso, n = w[f"{p}.conv.weight"], x.shape[1] * paso
            previas = peso.shape[1] // paso - 1             # cuántas tramas anteriores se solapan con cada una
            if previas:
                x = self._previo(memoria, nueva, p, x, previas)
            y = mx.conv_transpose1d(x, peso, stride=paso)[:, previas * paso:previas * paso + n]
            return y + w[f"{p}.conv.bias"]

        def snake(x, p):
            return x + mx.square(mx.sin(x * mx.exp(w[f"{p}.alpha"]))) / (mx.exp(w[f"{p}.beta"]) + 1e-9)

        saltos = (mx.arange(c["num_quantizers"]) * c["codebook_size"])[None, :, None]
        x = w["code_embedding.weight"][codigos + saltos].mean(1)
        n, ventana = x.shape[1], c["sliding_window"]
        fila, columna = mx.arange(n)[:, None] + ventana - 1, mx.arange(ventana - 1 + n)[None]
        mascara = (columna <= fila) & (columna > fila - ventana) & (columna >= ventana - 1 - tramas)
        for i, capa in enumerate(self.capas):
            x = capa(x, CacheVentana(self, memoria, nueva, f"atencion.{i}", ventana - 1, tramas), mascara)
        x = mx.fast.rms_norm(x, w["pre_transformer.norm.weight"], c["rms_norm_eps"])
        for i, paso in enumerate(c["upsampling_ratios"]):
            x = sube(x, f"upsample.{i}.0", paso)
            p = f"upsample.{i}.1"
            y = conv(x, f"{p}.dwconv", grupos=x.shape[-1])
            y = mx.fast.layer_norm(y, w[f"{p}.norm.weight"], w[f"{p}.norm.bias"], 1e-6)
            y = y @ w[f"{p}.pwconv1.weight"].T + w[f"{p}.pwconv1.bias"]
            y = 0.5 * y * (1 + mx.erf(y / math.sqrt(2)))
            x = x + w[f"{p}.gamma"] * (y @ w[f"{p}.pwconv2.weight"].T + w[f"{p}.pwconv2.bias"])
        x = conv(x, "decoder.0")
        for i, paso in enumerate(c["upsample_rates"]):
            p = f"decoder.{i + 1}.block"
            x = sube(snake(x, f"{p}.0"), f"{p}.1", paso)
            for j, dilatacion in enumerate((1, 3, 9)):
                q = f"{p}.{j + 2}"
                y = conv(snake(x, f"{q}.act1"), f"{q}.conv1", dilatacion)
                x = x + conv(snake(y, f"{q}.act2"), f"{q}.conv2")
        k = len(c["upsample_rates"]) + 1
        return mx.clip(conv(snake(x, f"decoder.{k}"), f"decoder.{k + 1}"), -1, 1)[0, :, 0], nueva


class CacheVentana:
    """Claves y valores de las últimas tramas de una capa de Code2Wav, con forma fija."""

    def __init__(self, dueño, memoria, nueva, clave, largo, tramas):
        self.dueño, self.memoria, self.nueva, self.clave, self.largo, self.n = dueño, memoria, nueva, clave, largo, tramas

    def suma(self, k, v):
        sal = []
        for nombre, x in (("k", k), ("v", v)):
            clave = f"{self.clave}.{nombre}"
            previo = self.memoria.get(clave)
            if previo is None:
                previo = mx.zeros((*x.shape[:2], self.largo, x.shape[3]))
                self.dueño.vacio[clave] = previo.shape
            x = mx.concatenate([previo, x], axis=2)
            self.nueva[clave] = x[:, :, -self.largo:]
            sal.append(x)
        return sal


class Voz:
    def __init__(self, carpeta: str, bits: int = 8):
        self.cfg = json.load(open(os.path.join(carpeta, "config.json")))
        ruta = os.path.join(carpeta, "speech.safetensors")
        self.tensores = Tensores(ruta)
        w = mx.load(ruta)
        w.pop("speech_embedding.weight")        # se leen del disco solo las filas que hacen falta
        t, tc = self.cfg["talker_config"], self.cfg["talker_config"]["text_config"]
        self.t, self.tc, self.voces = t, tc, t["speaker_id"]
        pc = t["code_predictor_config"]
        self.capas = []
        for i in range(tc["num_hidden_layers"]):
            p = f"talker.model.layers.{i}"
            a = Atencion(w, f"{p}.self_attn", tc["num_attention_heads"], tc["num_key_value_heads"], tc["head_dim"],
                         tc["rope_theta"], bits)
            self.capas.append(Capa(w, p, a, Expertos(w, f"{p}.mlp", tc["num_experts"], tc["num_experts_per_tok"], bits),
                                   tc["rms_norm_eps"]))
            mx.eval([x.p for x in (self.capas[-1].m.g, self.capas[-1].m.u, self.capas[-1].m.d)])   # sin acumular dos copias
        self.norma, self.cabeza = w["talker.model.norm.weight"], w["talker.codec_head.weight"].T
        self.codec = w["talker.model.codec_embedding.weight"]
        self.proy = [Lineal(w[f"talker.text_projection.linear_fc{i}.weight"], w[f"talker.text_projection.linear_fc{i}.bias"])
                     for i in (1, 2)]
        self.pred = []
        for i in range(pc["num_hidden_layers"]):
            p = f"talker.code_predictor.model.layers.{i}"
            a = Atencion(w, f"{p}.self_attn", pc["num_attention_heads"], pc["num_key_value_heads"], pc["head_dim"], pc["rope_theta"])
            self.pred.append(Capa(w, p, a, Mlp(w, f"{p}.mlp"), pc["rms_norm_eps"]))
        self.pred_norma = w["talker.code_predictor.model.norm.weight"]
        self.pred_emb = [w[f"talker.code_predictor.model.codec_embedding.{i}.weight"] for i in range(15)]
        self.pred_cab = [w[f"talker.code_predictor.lm_head.{i}.weight"].T for i in range(15)]
        self.c2w = Code2Wav(w, self.cfg["code2wav_config"])
        self._completa = mx.compile(self._trama)
        # Solo valen los 2.048 códigos de audio y el de fin.
        self.prohibidos = mx.zeros((tc["vocab_size"],))
        self.prohibidos[tc["vocab_size"] - 1024:] = -mx.inf
        self.prohibidos[t["codec_eos_token_id"]] = 0
        self.tok = _tokenizador(os.path.join(carpeta, "speech_tokenizer"))
        mx.eval(self.codec, self.cabeza)

    # --- texto -----------------------------------------------------------------------------------------------------

    def ids(self, texto: str) -> list[int]:
        return self.tok.encode(texto, add_special_tokens=False).ids

    def proyecta(self, ids):
        x = mx.array(self.tensores.filas("speech_embedding.weight", ids)).astype(mx.bfloat16)
        x = self.proy[0](x)
        return self.proy[1](mx.sigmoid(x) * x)

    def arranque(self, pregunta: str, primero: int, voz: str):
        """La entrada del Talker: la pregunta como contexto, el hablante y el primer token de la respuesta."""
        c, t = self.cfg, self.t
        user = [c["im_start_token_id"], c["user_token_id"], 198, *self.ids(pregunta)[-1024:], c["im_end_token_id"], 198]
        ids = user + [c["im_start_token_id"], c["assistant_token_id"], 198]
        x = self.proyecta(ids + [primero, c["tts_bos_token_id"], c["tts_eos_token_id"], c["tts_pad_token_id"]])
        n = len(ids)
        bos, self.eos, self.pad = x[n + 1:n + 2], x[n + 2:n + 3], x[n + 3:n + 4]
        especiales = self.codec[mx.array([t["codec_nothink_id"], t["codec_think_bos_id"], t["codec_think_eos_id"],
                                          self.voces[voz], t["codec_pad_id"], t["codec_bos_id"]])]
        cola = mx.concatenate([mx.repeat(self.pad, 4, axis=0), bos, x[n:n + 1]]) + especiales
        return mx.concatenate([x[:n], cola])[None]

    # --- tramas ----------------------------------------------------------------------------------------------------

    def paso(self, x, caches):
        for capa, cache in zip(self.capas, caches):
            x = capa(x, cache)
        x = mx.fast.rms_norm(x, self.norma, self.tc["rms_norm_eps"])
        return x[:, -1:], (x[:, -1] @ self.cabeza).astype(mx.float32)

    def _elige(self, logits, k: int, p: float, temperatura: float, clave):
        if temperatura == 0:
            return mx.argmax(logits, axis=-1)
        orden = mx.argsort(-logits, axis=-1)[:, :k]
        l = mx.take_along_axis(logits, orden, axis=-1) / temperatura
        if p < 1:
            s = mx.softmax(l, axis=-1)
            l = mx.where(mx.cumsum(s, axis=-1) - s < p, l, -mx.inf)
        return mx.take_along_axis(orden, mx.random.categorical(l, key=clave)[:, None], axis=-1)[:, 0]

    def _trama(self, oculto, codigo, clave, temperatura):
        """Los otros quince códigos de la trama y la suma de sus vectores, que es la entrada siguiente del Talker."""
        caches = [Cache3() for _ in self.pred]
        propio = self.codec[codigo][:, None]
        x, suma, codigos = mx.concatenate([oculto, propio], axis=1), propio, [codigo]
        claves = mx.random.split(clave, 15)
        for i in range(15):
            for capa, cache in zip(self.pred, caches):
                x = capa(x, cache)
            l = (mx.fast.rms_norm(x[:, -1], self.pred_norma, 1e-6) @ self.pred_cab[i]).astype(mx.float32)
            c = self._elige(l, 50, 0.8, 1.0, claves[i]) if temperatura else mx.argmax(l, axis=-1)
            x = self.pred_emb[i][c][:, None]
            suma = suma + x
            codigos.append(c)
        return suma, mx.stack(codigos, axis=1)

    def codigos(self, tokens, pregunta="", voz="dave", temperatura=0.9, penaliza=1.05, semilla=None):
        """Genera las tramas de códigos. `tokens` es un iterable de ids; se le pide el siguiente solo cuando hace falta."""
        clave = mx.random.key(np.random.randint(1 << 31) if semilla is None else semilla)
        tokens = iter(tokens)
        primero = next(tokens, None)
        if primero is None:
            return
        caches = [Cache() for _ in self.capas]
        oculto, logits = self.paso(self.arranque(pregunta, primero, voz), caches)
        vistos = mx.zeros((self.tc["vocab_size"],), mx.bool_)
        acabado = None
        self.a_medias = True                              # hasta que el propio modelo dé la frase por acabada
        for _ in range(TRAMAS_MAX):
            l = mx.where(vistos, mx.where(logits > 0, logits / penaliza, logits * penaliza), logits) + self.prohibidos
            clave, a, b = mx.random.split(clave, 3)
            codigo = self._elige(l, 50, 1.0, temperatura, a)
            suma, trama = self._completa(oculto, codigo, b, bool(temperatura))
            mx.async_eval(codigo, trama, suma)
            if codigo.item() == self.t["codec_eos_token_id"]:
                self.a_medias = False
                return
            yield trama
            vistos[codigo] = True
            if acabado is None:
                siguiente = next(tokens, None)
                if siguiente is None:
                    acabado, texto = True, self.eos
                else:
                    texto = self.proyecta([siguiente])
            else:
                texto = self.pad
            oculto, logits = self.paso(suma + texto[None], caches)
            mx.async_eval(oculto, logits)

    def audio(self, tokens, bloque=5, primero=3, **op):
        """Audio en trozos de float32: el primero, corto, para empezar antes; los demás, de `bloque` tramas."""
        tramas, espera, estado = [], primero, self.c2w.nuevo()
        for t in self.codigos(tokens, **op):
            tramas.append(t)
            if len(tramas) == espera:
                yield np.array(self.c2w.onda(mx.stack(tramas, axis=2), estado))
                tramas, espera = [], bloque
        if tramas:
            yield np.array(self.c2w.onda(mx.stack(tramas, axis=2), estado))


class Cache3:
    """Caché del predictor: 17 posiciones como mucho y formas fijas, para poder compilar la trama entera."""

    def __init__(self):
        self.k = self.v = None
        self.n = 0

    def suma(self, k, v):
        self.k = k if self.k is None else mx.concatenate([self.k, k], axis=2)
        self.v = v if self.v is None else mx.concatenate([self.v, v], axis=2)
        self.n = self.k.shape[2]
        return self.k, self.v
