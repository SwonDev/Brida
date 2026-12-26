"""Estimador de qué modelos mueve este Mac: memoria, KV, contexto que cabe y tok/s.

Todo son funciones puras salvo `calibracion`, que lee medidas reales. La memoria usa EXACTAMENTE la fórmula de la
guardia de `mcode-servidor` (`memoria_estimada_gib`, `motivo_no_cabe`): así el estimador nunca propone nada que la
guardia vaya a rechazar. La velocidad parte de las fórmulas de llmfit (AlexsJones/llmfit @495ef55, licencia MIT):
`llmfit-core/src/fit.rs:2185-2260` (tok/s = ancho de banda × eficiencia / bytes activos),
`models.rs:30-60` (bytes por parámetro), `models.rs:1498-1560` (memoria y KV) y `hardware.rs:3600-3640` (ancho de
banda de Apple Silicon, en `hardware.py`), pero con la eficiencia calibrada con las medidas de este Mac.

Unidades: los pesos y la memoria van en GiB (2³⁰ B), el KV en KiB por token y el ancho de banda en GB/s (10⁹ B/s).
Para dividir, los GiB se pasan a GB (× 1,073741824).
"""
from __future__ import annotations

import os
import re
import statistics

from . import cantidades, hardware, rutas, util

ESCALERA_CONTEXTO = (8192, 16384, 32768, 65536, 131072, 262144, 524288, 1048576)
EFICIENCIA_DEFECTO = 0.55               # constante de llmfit (fit.rs:27-30,74)
LIMITES_EFICIENCIA = (0.15, 1.5)        # la mediana por motor se recorta a este rango
FRACCION_ATIPICA = 0.25                 # una medida por debajo de esta fracción de la mejor del motor es un fallo
GB_POR_GIB = 1.073741824
ANDAMIAJE_FIJO_GIB = 1.5                # búferes de Metal/llama.cpp: 1,5 fijo + 5 % de los pesos (mcode-servidor)
ANDAMIAJE_RELATIVO = 0.05
SIN_DATOS = "sin datos"                 # prefijo de la fuente cuando el config no basta para calcular el KV
# `magnitude`, idea del recomendador de Magnitude 0.3.3: la velocidad se compara a una profundidad fija y con un
# objetivo. Magnitude usa 50K y 10 tok/s; aquí la profundidad es 32K, la de `a_32k` y una de las de
# `benchmark-ejecutar`, para poder contrastar la estimación con lo medido.
PROFUNDIDAD_REFERENCIA = 32768
OBJETIVO_TOK_S = 10.0
NIVELES = ("objetivo", "usable", "lento", "sin_dato")   # en este orden se recomiendan

# Tipos de capa que NO guardan KV proporcional al contexto: ventana deslizante o estado recurrente.
_NO_GLOBAL = ("sliding", "local", "linear", "mamba", "ssm", "conv", "recurrent", "chunk")


# ─── Config.json ──────────────────────────────────────────────────────────────

def _texto(config: dict | None) -> dict:
    """La parte de texto del config: `text_config` si existe (modelos de visión), si no el config entero."""
    config = config or {}
    sub = config.get("text_config")
    return sub if isinstance(sub, dict) else config


def _entero(tc: dict, *claves: str) -> int | None:
    for clave in claves:
        valor = tc.get(clave)
        if isinstance(valor, bool):
            continue
        if isinstance(valor, (int, float)) and valor > 0:
            return int(valor)
    return None


def _capas(tc: dict) -> int | None:
    return _entero(tc, "num_hidden_layers", "n_layer", "num_layers", "n_layers")


def _tipos_capa(tc: dict) -> list[str]:
    tipos = tc.get("layer_types")
    return [str(t).lower() for t in tipos] if isinstance(tipos, list) else []


def _capas_atencion(tc: dict, n: int) -> tuple[int, int, str]:
    """(capas de atención global, capas con ventana deslizante, descripción de la regla usada)."""
    tipos = _tipos_capa(tc)
    if tipos:
        completas = [t for t in tipos if "full" in t]
        if completas:                        # «full_attention» marca la atención completa
            globales = len(completas)
        else:                                # p. ej. «deepseek_sparse_attention»: todo lo que no sea ventana/recurrente
            globales = sum(1 for t in tipos if not any(p in t for p in _NO_GLOBAL))
        ventana = sum(1 for t in tipos if "sliding" in t or "local" in t)
        return globales, ventana, f"layer_types ({globales} globales de {len(tipos)})"
    intervalo = _entero(tc, "full_attention_interval")
    if intervalo:
        return n // intervalo, 0, f"una de cada {intervalo} capas es de atención completa"
    return n, 0, "todas las capas"


def _pasadas_bucle(tc: dict, n: int) -> tuple[float, str]:
    """Factor de los modelos «en bucle» (Inkling): las capas del núcleo se ejecutan `num_passes` veces y los motores
    MLX guardan KV de cada pasada. Con core 6..18 × 3 pasadas son 6 + 12×3 + 6 = 48 pasadas para 24 capas (×2)."""
    bucle = tc.get("loop_config")
    if not isinstance(bucle, dict) or not n:
        return 1.0, ""
    try:
        inicio, fin, pasadas = int(bucle["core_start"]), int(bucle["core_end"]), int(bucle["num_passes"])
    except (KeyError, TypeError, ValueError):
        return 1.0, ""
    if pasadas <= 1 or not 0 <= inicio < fin <= n:
        return 1.0, ""
    total = n - (fin - inicio) + (fin - inicio) * pasadas
    return total / n, f"bucle {inicio}..{fin} × {pasadas} pasadas = {total} pasadas de {n} capas"


def kv_kib_por_token(config: dict, bits: int = 16, contexto: int | None = None) -> tuple[float, str]:
    """KiB de KV por token y de dónde sale la cifra. `bits` es la precisión de la KV (16 = fp16).

    - Atención estándar: capas de atención completa × 2 (K y V) × cabezas KV × head_dim × bits/8. Las capas son las de
      `layer_types` que contienen «full» (o, si ninguna, todas las que no sean de ventana/recurrentes), o
      `num_hidden_layers // full_attention_interval`, o todas. Con config estándar da lo mismo que `activar_detectado`
      de `modelos-control`.
    - MLA (`kv_lora_rank` + `qk_rope_head_dim`): (kv_lora_rank + qk_rope_head_dim) × bits/8 por capa, sin factor 2.
    - Ventana deslizante (`sliding_window` + capas «sliding»): no crece con el contexto. Por defecto no suma KiB/token
      (son unos MiB constantes que cubre el andamiaje de 1,5 GiB); con `contexto` se reparte la ventana entre los
      tokens para dar el KiB/token efectivo a ese contexto.
    - Modelos en bucle (`loop_config`): se multiplican las capas por las pasadas efectivas, como hace oMLX (192 KiB/token
      medidos en Inkling frente a los 96 de la fórmula estándar).

    Si el config no basta devuelve (0.0, "sin datos…"): el llamante NO debe tomar ese 0 como «no ocupa nada».
    """
    tc = _texto(config)
    n = _capas(tc)
    if not n:
        return 0.0, f"{SIN_DATOS}: falta num_hidden_layers"
    globales, ventana, regla = _capas_atencion(tc, n)
    bytes_elem = bits / 8.0
    rank, rope = _entero(tc, "kv_lora_rank"), _entero(tc, "qk_rope_head_dim")
    if rank and rope:
        por_capa = (rank + rope) * bytes_elem
        forma = f"MLA ({rank}+{rope})"
    else:
        cabezas = _entero(tc, "num_key_value_heads", "num_attention_heads", "n_head")
        atencion = _entero(tc, "num_attention_heads", "n_head")
        dim = _entero(tc, "head_dim")
        if not dim and atencion and _entero(tc, "hidden_size", "n_embd"):
            dim = _entero(tc, "hidden_size", "n_embd") // atencion
        if not (cabezas and dim):
            return 0.0, f"{SIN_DATOS}: faltan cabezas KV o head_dim"
        por_capa = 2 * cabezas * dim * bytes_elem
        forma = f"{cabezas} cabezas KV × head_dim {dim}"
    factor, nota_bucle = _pasadas_bucle(tc, n)
    kib = globales * factor * por_capa / 1024.0
    fuente = f"{forma}; {regla}" + (f"; {nota_bucle}" if nota_bucle else "")
    ventana_tokens = _entero(tc, "sliding_window", "sliding_window_size")
    if ventana and ventana_tokens:
        if contexto and contexto > 0:
            kib += ventana * min(ventana_tokens, contexto) * por_capa / 1024.0 / contexto
            fuente += f"; {ventana} capas con ventana de {ventana_tokens} contadas a {contexto} tokens"
        else:
            fuente += f"; {ventana} capas con ventana de {ventana_tokens} (constante, sin KB/token)"
    return kib, fuente


# ─── Memoria y contexto ──────────────────────────────────────────────────────

CLAVES_CONTEXTO = ("max_position_embeddings", "model_max_length", "max_seq_len", "max_sequence_length",
                   "seq_length", "n_positions")


def contexto_del_config(config: dict | None, defecto: int | None = 32768) -> int | None:
    """Contexto máximo que declara un config.json (en `text_config` o en la raíz). Cada familia lo llama de una
    manera: Inkling 2 Mini usa `model_max_length` (sin esto las recomendaciones lo daban a 32K)."""
    config = config or {}
    for bloque in (config.get("text_config") or {}, config):
        for clave in CLAVES_CONTEXTO:
            v = bloque.get(clave)
            if isinstance(v, (int, float)) and not isinstance(v, bool) and 0 < v < 1e8:
                return int(v)
    return defecto


def memoria_gib(pesos_gib: float, kv_kib_por_token: float, contexto: int) -> float:
    """Lo que sumará un modelo al wired: pesos + KV(contexto) + 1,5 + 5 % de los pesos. Idéntica a
    `memoria_estimada_gib` de `mcode-servidor`."""
    kv = contexto * kv_kib_por_token / 1048576
    return pesos_gib + kv + ANDAMIAJE_FIJO_GIB + pesos_gib * ANDAMIAJE_RELATIVO


def contexto_que_cabe(pesos_gib: float, kv_kib: float, contexto_modelo: int, perfil: dict,
                      wired_base: float | None = None) -> int | None:
    """El mayor contexto de la escalera 8K…1M que admite el modelo y cabe: `wired_base + memoria ≤ techo`.
    Con un modelo de menos de 8K devuelve su propio contexto si cabe. None si no cabe ni con el mínimo.
    `wired_base` es el wired del sistema sin el modelo (por defecto, el wired en reposo medido)."""
    if not contexto_modelo or contexto_modelo <= 0:
        return None
    base = perfil.get("wired_reposo_gib", hardware.WIRED_REPOSO_DEFECTO_GIB) if wired_base is None else wired_base
    if base > perfil.get("techo_wired_actual_gib", float("inf")):   # primera guardia de `motivo_no_cabe`
        return None
    techo = perfil["techo_wired_gib"]
    opciones = [c for c in ESCALERA_CONTEXTO if c <= contexto_modelo] or [int(contexto_modelo)]
    if contexto_modelo <= ESCALERA_CONTEXTO[-1] and int(contexto_modelo) not in opciones:
        opciones.append(int(contexto_modelo))   # p. ej. 40.960 entre 32K y 64K: su máximo, si cabe
    for c in sorted(opciones, reverse=True):
        if base + memoria_gib(pesos_gib, kv_kib, c) <= techo:
            return c
    return None


def comodo(cuenta: dict, contexto_modelo: int | None) -> bool:
    """Si cabe con contexto de sobra para trabajar con archivos: 32K, o el del modelo si es menor. Entre dos versiones que
    caben va antes esta que otra de más calidad con menos."""
    return bool(cuenta.get("cabe")) and (cuenta.get("contexto") or 0) >= min(PROFUNDIDAD_REFERENCIA, contexto_modelo or 0)


def cabe_ahora(memoria_gib: float, wired_actual: float | None, perfil: dict, hay_exclusivo: bool = False,
               ident: str = "el modelo") -> tuple[bool, str]:
    """¿Se puede cargar YA, sin liberar a nadie? Misma lógica y mensajes que `motivo_no_cabe` de `mcode-servidor`
    más la regla de los modelos exclusivos. Devuelve (cabe, motivo); el motivo está vacío si cabe."""
    if wired_actual is None:
        return False, ("no se puede medir la memoria libre de este Mac, así que no se enciende ningún modelo: a ciegas "
                       "podría bloquearse. Vuelve a intentarlo en un momento")
    techo_actual = perfil["techo_wired_actual_gib"]
    techo = perfil["techo_wired_gib"]
    if wired_actual > techo_actual:
        return False, (f"ya hay {cantidades.memoria(wired_actual)} de memoria ocupados (al encender) y el límite seguro es "
                       f"{cantidades.cifra(techo_actual)}: con «{ident}» este Mac podría bloquearse")
    if memoria_gib and wired_actual + memoria_gib > techo:
        return False, (f"«{ident}» necesita unos {cantidades.memoria(memoria_gib)} (estimado) y ya hay "
                       f"{cantidades.cifra(wired_actual)} ocupados (al encender): llegaría a {cantidades.memoria(wired_actual + memoria_gib)}, por "
                       f"encima del límite seguro de {cantidades.cifra(techo)}. Cierra el navegador u otra aplicación que "
                       "use mucha memoria y vuelve a intentarlo")
    if hay_exclusivo:
        return False, "hay un modelo exclusivo encendido"
    return True, ""


# ─── Parámetros ──────────────────────────────────────────────────────────────

def _expertos(tc: dict) -> tuple[int, int]:
    """(expertos por capa, expertos activos por token); (0, 0) si el modelo es denso."""
    total = _entero(tc, "num_experts", "num_local_experts", "n_routed_experts", "moe_num_experts")
    activos = _entero(tc, "num_experts_per_tok", "num_experts_per_token", "moe_top_k", "top_k_experts")
    if not total or not activos or total <= 1:
        return 0, 0
    return total, min(activos, total)


def _capas_moe(tc: dict, n: int) -> int:
    """Capas cuyo MLP es de expertos (las demás son densas)."""
    tipos = tc.get("mlp_layer_types")
    if isinstance(tipos, list) and tipos:
        return sum(1 for t in tipos if str(t).lower() in ("sparse", "moe"))
    densas = set(range(int(tc.get("first_k_dense_replace") or 0)))
    solo_densas = tc.get("mlp_only_layers")
    if isinstance(solo_densas, list):
        densas |= {int(i) for i in solo_densas}
    paso = _entero(tc, "decoder_sparse_step", "moe_layer_freq")
    return sum(1 for i in range(n) if i not in densas and (not paso or paso == 1 or (i + 1) % paso == 0))


def parametros_totales(config: dict) -> int | None:
    """Estimación de los parámetros totales desde las dimensiones del config (embeddings + atención + MLP/expertos).
    Orientativa (±5-10 %, no cuenta cabezas MTP ni visión): sirve para repartir el peso entre expertos y resto."""
    tc = _texto(config)
    n, h = _capas(tc), _entero(tc, "hidden_size", "n_embd")
    if not (n and h):
        return None
    vocab = _entero(tc, "vocab_size") or 0
    embeddings = vocab * h * (1 if tc.get("tie_word_embeddings") else 2)
    cabezas = _entero(tc, "num_attention_heads", "n_head") or max(1, h // 128)
    dim = _entero(tc, "head_dim") or h // cabezas
    kv = _entero(tc, "num_key_value_heads") or cabezas
    atencion = n * (h * cabezas * dim + 2 * h * kv * dim + cabezas * dim * h)
    expertos, _ = _expertos(tc)
    intermedio = _entero(tc, "intermediate_size", "ffn_hidden_size") or 4 * h
    if not expertos:
        return int(embeddings + atencion + n * 3 * h * intermedio)
    i_exp = _entero(tc, "moe_intermediate_size", "expert_intermediate_size") or intermedio
    moe = _capas_moe(tc, n)
    compartidos = _entero(tc, "n_shared_experts", "num_shared_experts") or 0
    i_comp = _entero(tc, "shared_expert_intermediate_size") or (i_exp * compartidos)
    mlp = (n - moe) * 3 * h * intermedio + moe * (expertos * 3 * h * i_exp + 3 * h * i_comp)
    return int(embeddings + atencion + mlp)


def parametros_activos(config: dict, total_params: int | None) -> int | None:
    """Parámetros que se leen por token. Denso: el total. MoE: total − expertos inactivos
    ((expertos − activos) × 3 matrices × hidden × tamaño del experto × capas MoE); los expertos compartidos y las
    capas densas (`first_k_dense_replace`, `mlp_only_layers`, `mlp_layer_types`) siempre cuentan.
    Sin `total_params` se usa `parametros_totales(config)`; sin ninguno de los dos, None."""
    tc = _texto(config)
    total = int(total_params) if total_params else parametros_totales(config)
    if not total:
        return None
    expertos, por_token = _expertos(tc)
    n, h = _capas(tc), _entero(tc, "hidden_size", "n_embd")
    if not (expertos and n and h):
        return total
    i_exp = _entero(tc, "moe_intermediate_size", "expert_intermediate_size", "intermediate_size")
    if not i_exp:
        return total
    capas_moe = _capas_moe(tc, n)
    inactivos = capas_moe * (expertos - por_token) * 3 * h * i_exp
    if inactivos > 0.9 * total:
        # El `total` dado no es coherente con el tamaño de experto del config (p. ej. expertos de 2 matrices en vez
        # de 3): se reparte en proporción a lo que los expertos pesan según el config, en lugar de dar casi cero.
        estimado = parametros_totales(config) or total
        parte_expertos = min(1.0, capas_moe * expertos * 3 * h * i_exp / estimado)
        return int(total * (1 - parte_expertos * (expertos - por_token) / expertos))
    # Cota inferior: nunca menos que la fracción de expertos que se activa (el resto del modelo no es negativo).
    return int(max(total - inactivos, total * por_token / expertos))


# ─── Bytes por parámetro y velocidad ─────────────────────────────────────────

# Fuente: llmfit models.rs:30-60 (las claves en minúsculas); los i-quants no están en llmfit y salen de los bits
# por peso documentados por llama.cpp (IQ2_XXS 2,06; IQ2_XS 2,31; IQ2_S 2,5; IQ3_XXS 3,06; IQ3_S 3,44; IQ4_XS 4,25).
_BPP = {
    "f32": 4.0, "f16": 2.0, "bf16": 2.0, "fp16": 2.0, "fp8": 1.0, "int8": 1.0,
    "q8_0": 1.05, "q6_k": 0.80, "q5_k_m": 0.68, "q5_k_s": 0.68, "q5_0": 0.68, "q5_1": 0.68,
    "q4_k_m": 0.58, "q4_k_s": 0.58, "q4_0": 0.58, "q4_1": 0.58, "q3_k_m": 0.48, "q3_k_l": 0.48, "q3_k_s": 0.48,
    "q2_k": 0.37, "i2_s": 0.42, "tq2_0": 0.42, "tq1_0": 0.42,
    "mxfp4": 0.55, "nvfp4": 0.55, "fp4": 0.55,
    "iq2_xxs": 0.26, "iq2_xs": 0.29, "iq2_s": 0.31, "iq3_xxs": 0.38, "iq3_xs": 0.41, "iq3_s": 0.43,
    "iq4_xs": 0.53, "iq4_nl": 0.58,
    "awq-4bit": 0.5, "gptq-int4": 0.5, "autoround-4bit": 0.5,
}
# MLX por bits (4 y 8 son de llmfit; el resto, bits/8 más las escalas por grupo, como en esos dos).
_BPP_MLX = {2: 0.30, 3: 0.43, 4: 0.55, 5: 0.68, 6: 0.80, 8: 1.0, 16: 2.0, 32: 4.0}
_BPP_DEFECTO = 0.58   # `_ => 0.58` de llmfit


def bytes_por_parametro(cuantizacion: str | None, bits: int | None = None) -> float:
    """Bytes por parámetro de una cuantización («Q4_K_M», «mlx-4bit», «bf16», «nvfp4»…) o, sin nombre, de `bits`.
    Es el peso medio del fichero entero (incluye embeddings y capas sin cuantizar), no solo bits/8."""
    nombre = (cuantizacion or "").strip().lower()
    if nombre.startswith("ud-"):               # Unsloth Dynamic: mismo tamaño medio que su cuantización base
        nombre = re.sub(r"^q([345])_k_(?:xl|l|m|s)$", r"q\1_k_m", nombre[3:])
        nombre = re.sub(r"^q([26])_k_(?:xl|l|m|s)$", r"q\1_k", nombre)
        nombre = re.sub(r"^q8_k_(?:xl|l|m|s)$", "q8_0", nombre)
    if nombre in _BPP:
        return _BPP[nombre]
    if nombre.startswith("mlx-") or nombre.endswith("bit"):
        digitos = "".join(c for c in nombre.replace("mlx-", "") if c.isdigit())
        if digitos and int(digitos) in _BPP_MLX:
            return _BPP_MLX[int(digitos)]
    if not nombre and bits in _BPP_MLX:
        return _BPP_MLX[bits]
    return _BPP_DEFECTO


def tok_s(bytes_activos_gib: float, perfil: dict, eficiencia: float = EFICIENCIA_DEFECTO) -> float | None:
    """tok/s = ancho de banda (GB/s) × eficiencia / bytes activos por token (GB). Los bytes llegan en GiB y se pasan
    a GB (× 1,073741824). None si el chip no tiene ancho de banda conocido o no hay bytes activos."""
    ancho = perfil.get("ancho_banda_gbs")
    if not ancho or not bytes_activos_gib or bytes_activos_gib <= 0:
        return None
    return ancho * eficiencia / (bytes_activos_gib * GB_POR_GIB)


# ─── Calibración con medidas de este Mac ─────────────────────────────────────

def tok_s_a_profundidad(bytes_activos_gib: float, kv_kib: float | None, profundidad: int, perfil: dict,
                        eficiencia: float = EFICIENCIA_DEFECTO) -> float | None:
    """tok/s con `profundidad` tokens ya en la caché: cada token nuevo lee los pesos activos y además toda la KV
    (`profundidad × kv_kib`). Sin KV conocida, la de `tok_s` (cota alta)."""
    extra = profundidad * kv_kib / 1048576 if kv_kib and kv_kib > 0 and profundidad and profundidad > 0 else 0.0
    return tok_s(bytes_activos_gib + extra, perfil, eficiencia)


def nivel(tok_s_ref: float | None) -> str:
    """objetivo (≥ OBJETIVO_TOK_S a la profundidad de referencia), usable (≥ 1), lento o sin_dato."""
    if tok_s_ref is None:
        return "sin_dato"
    return "objetivo" if tok_s_ref >= OBJETIVO_TOK_S else ("usable" if tok_s_ref >= 1 else "lento")


def _config_de(spec: dict, motor_spec: dict) -> dict | None:
    """`config.json` del modelo, buscando en las rutas del motor y del catálogo (se siguen los enlaces). Tolera que
    la biblioteca no sea accesible desde este proceso."""
    for ruta in (motor_spec.get("pesos"), motor_spec.get("ruta"), spec.get("ruta")):
        if not ruta:
            continue
        try:
            real = os.path.realpath(os.path.expanduser(ruta))
            carpeta = real if os.path.isdir(real) else os.path.dirname(real)
            config = util.leer_json(os.path.join(carpeta, "config.json"), None)
        except OSError:
            continue
        if isinstance(config, dict):
            return config
    return None


def _leer_registro(ruta: str) -> list[dict]:
    import json
    filas = []
    try:
        with open(ruta, encoding="utf-8") as f:
            for linea in f:
                try:
                    fila = json.loads(linea)
                except ValueError:
                    continue
                if isinstance(fila, dict):
                    filas.append(fila)
    except OSError:
        pass
    return filas


def calibracion_detalle(ruta_pruebas: str | None = None, ruta_catalogo: str | None = None,
                        perfil_hw: dict | None = None) -> tuple[dict[str, float], list[dict]]:
    """Como `calibracion`, pero devuelve también una fila por (motor, modelo) con lo que se midió y se usó o por qué
    se omitió (útil para explicar la cifra)."""
    perfil_hw = perfil_hw or hardware.perfil()
    catalogo = util.leer_json(ruta_catalogo or rutas.CATALOGO, {}) or {}
    ancho = perfil_hw.get("ancho_banda_gbs")
    detalle: list[dict] = []
    if not ancho:
        return {}, detalle
    mejores: dict[tuple[str, str], float] = {}
    for fila in _leer_registro(ruta_pruebas or rutas.estado("pruebas.jsonl")):
        if fila.get("estado") != "ok" or not fila.get("motor") or not fila.get("modelo"):
            continue
        try:
            medida = float(fila.get("tok_s"))
        except (TypeError, ValueError):
            continue
        if medida > 0:
            clave = (fila["motor"], fila["modelo"])
            # Cada prueba son 48-64 tokens con el prefill dentro: es una cota inferior de la velocidad real
            # (las lentas son arranques en frío o contención), así que de cada pareja motor-modelo vale la mejor.
            mejores[clave] = max(mejores.get(clave, 0.0), medida)
    for motor, modelo in {(m, i) for (m, i) in mejores} | _medidas_en_catalogo(catalogo):
        spec = catalogo.get(modelo) or {}
        motor_spec = (spec.get("motores") or {}).get(motor) or {}
        medida = max(mejores.get((motor, modelo), 0.0), _numero(motor_spec.get("tok_s_medido")))
        fila = {"motor": motor, "modelo": modelo, "tok_s_medido": medida}
        pesos = motor_spec.get("pesos_gib") or spec.get("pesos_gib")
        config = _config_de(spec, motor_spec)
        total = parametros_totales(config) if config else None
        activos = parametros_activos(config, None) if config else None
        if not (pesos and total and activos and medida):
            fila["omitida"] = "sin pesos, config.json legible o medida" if medida else "sin medida"
            detalle.append(fila)
            continue
        activos_gib = pesos * min(1.0, activos / total)
        fila["eficiencia"] = round(medida * activos_gib * GB_POR_GIB / ancho, 4)
        fila["bytes_activos_gib"] = round(activos_gib, 3)
        detalle.append(fila)
    por_motor: dict[str, list[float]] = {}
    for fila in detalle:
        if "eficiencia" in fila:
            por_motor.setdefault(fila["motor"], []).append(fila["eficiencia"])
    bajo, alto = LIMITES_EFICIENCIA
    calibrado: dict[str, float] = {}
    for motor, valores in sorted(por_motor.items()):
        # Una prueba por debajo de la cuarta parte de la mejor del motor es un fallo o un arranque en frío, no su
        # capacidad: se descarta antes de la mediana.
        mejor = max(valores)
        validos = [v for v in valores if v >= FRACCION_ATIPICA * mejor]
        for fila in detalle:
            if fila["motor"] == motor and fila.get("eficiencia", mejor) < FRACCION_ATIPICA * mejor:
                fila["omitida"] = (f"eficiencia {fila['eficiencia']} atípica frente a la mejor del motor ({mejor}): "
                                   "prueba fallida o en frío")
        calibrado[motor] = round(min(alto, max(bajo, statistics.median(validos))), 4)
    return calibrado, detalle


def _numero(valor) -> float:
    try:
        return float(valor or 0)
    except (TypeError, ValueError):
        return 0.0


def _medidas_en_catalogo(catalogo: dict) -> set[tuple[str, str]]:
    """Parejas (motor, modelo) con un `tok_s_medido` estructurado en el catálogo (campo opcional del motor)."""
    return {(m, i) for i, spec in catalogo.items() if isinstance(spec, dict)
            for m, ms in (spec.get("motores") or {}).items() if isinstance(ms, dict) and ms.get("tok_s_medido")}


def calibracion(ruta_pruebas: str | None = None, ruta_catalogo: str | None = None) -> dict[str, float]:
    """Eficiencia por motor medida en este Mac: de cada prueba `ok` de `pruebas.jsonl` (tok/s reales) se despeja
    `eficiencia = tok/s × bytes activos / ancho de banda`, con los bytes activos sacados de los pesos del catálogo y
    de los parámetros activos de su `config.json`. De cada pareja motor-modelo vale la mejor medida; las eficiencias
    fuera de [0,15, 1,5] se descartan como pruebas fallidas y de lo demás se toma la mediana por motor.
    Un modelo sin `config.json` legible (GGUF, packs propios, la biblioteca inaccesible) se omite: tratarlo como denso
    daría eficiencias absurdas. Admite un `tok_s_medido` opcional en el motor del catálogo. {} si no hay datos."""
    return calibracion_detalle(ruta_pruebas, ruta_catalogo)[0]


# ─── Evaluación conjunta ─────────────────────────────────────────────────────

def evaluar(config: dict | None, pesos_gib: float, contexto_modelo: int, motor: str, perfil: dict,
            calibra: dict[str, float] | None = None, total_params: int | None = None,
            kv_kib: float | None = None, wired_base: float | None = None) -> dict:
    """Memoria, contexto que cabe, tok/s y KV de un modelo en este Mac.

    `kv_kib` (opcional) es el KiB/token MEDIDO o declarado en el catálogo y manda sobre el del config: la guardia
    usa ese, y con el del config (p. ej. 96 en Inkling frente a los 192 medidos) se propondrían contextos que la
    guardia rechaza. `memoria_gib` se da al contexto elegido (o al mínimo de la escalera si no cabe ninguno). Si no cabe,
    `falta` lleva las cifras con las que la app escribe su frase, sin leerlas de `motivo`.
    """
    fuente_kv = "catálogo (medido o declarado)"
    if kv_kib is None:
        kv_kib, fuente_kv = kv_kib_por_token(config or {})
    conocido = not str(fuente_kv).startswith(SIN_DATOS)
    contexto = contexto_que_cabe(pesos_gib, kv_kib, contexto_modelo, perfil, wired_base) if conocido else None
    minimo = min([c for c in ESCALERA_CONTEXTO if c <= (contexto_modelo or 0)] or [int(contexto_modelo or 0)])
    memoria = memoria_gib(pesos_gib, kv_kib, contexto or minimo)
    base = perfil.get("wired_reposo_gib", hardware.WIRED_REPOSO_DEFECTO_GIB) if wired_base is None else wired_base
    # Velocidad: bytes activos = pesos × (parámetros activos / totales) calculado SOLO desde el config, igual que en
    # la calibración, para que la eficiencia calibrada reproduzca lo medido. `total_params` (más exacto) solo se usa
    # para el `activos` que se devuelve. Sin config se supone denso (cota baja de velocidad).
    activos = parametros_activos(config, total_params) if config else None
    base_total, base_activos = (parametros_totales(config), parametros_activos(config, None)) if config else (None, None)
    fraccion = min(1.0, base_activos / base_total) if (base_activos and base_total) else 1.0
    eficiencia = (calibra or {}).get(motor, EFICIENCIA_DEFECTO)
    velocidad = tok_s(pesos_gib * fraccion, perfil, eficiencia)
    profundidad = min(PROFUNDIDAD_REFERENCIA, contexto or minimo)
    velocidad_ref = tok_s_a_profundidad(pesos_gib * fraccion, kv_kib if conocido else None, profundidad, perfil,
                                        eficiencia)
    falta = None
    if not conocido:
        motivo = f"no se puede calcular el KV: {fuente_kv}"
    elif contexto:
        motivo = (f"cabe con {contexto} tokens: {cantidades.memoria(memoria)} + wired base {cantidades.cifra(base)} ≤ techo "
                  f"{cantidades.memoria(perfil['techo_wired_gib'])}")
    else:
        falta = {"contexto": minimo, "necesita_gib": round(memoria, 2),
                 "tope_gib": round(max(0.0, perfil["techo_wired_gib"] - base), 1)}   # sin lo que ya usa el sistema
        motivo = (f"no cabe ni con {minimo} tokens: {cantidades.memoria(memoria)} + wired base {cantidades.cifra(base)} > techo "
                  f"{cantidades.memoria(perfil['techo_wired_gib'])}")
    if not config:
        motivo += " (sin config.json: velocidad calculada suponiendo un modelo denso)"
    return {"memoria_gib": round(memoria, 2), "contexto": contexto, "cabe": contexto is not None,
            "tok_s": None if velocidad is None else round(velocidad, 1),
            "tok_s_ref": None if velocidad_ref is None else round(velocidad_ref, 1), "profundidad_ref": profundidad,
            "kv_kib": kv_kib, "kv_fuente": fuente_kv,
            "activos": activos, "eficiencia": eficiencia, "motivo": motivo, "falta": falta}
