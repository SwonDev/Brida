"""Metadatos normalizados por modelo: extracción y normalización.

Cada fuente produce un dict con las mismas claves; `normalizar()` las fusiona por
orden de prioridad (la primera fuente con valor NO nulo manda) y añade «cabe en
este Mac» cuando hay tamaño + KV + contexto + perfil.

Claves normalizadas (None = sin dato, nunca «desconocido» o falso):
  fabricante      id de fabricante (tabla de fabricantes.py)
  formato         «mlx» | «gguf» | «safetensors» | «coreml» | «onnx» (+ imagen y audio, literales)
  cuantizacion    p. ej. «q4_k_m», «q8_0», «4bit», «fp8»
  moe             bool True/False (None si el config no dice)
  parametros_totales   int
  parametros_activos   int (None si el config no dice; denso = total si se conoce)
  modalidad       «vision» | «chat» | «imagen» | «audio» | «otro»
  motor           motor preferido/elegido (p. ej. «omlx», «llamacpp»)
  tamano_gib      float (GiB)
  licencia        str (p. ej. «apache-2.0»)
  contexto        int (tokens)
  cabe            bool (None si no se puede decidir)
  cabe_fuente     «medido» | «estimado» | None («medido»: perfil + KV; «estimado»:
                  sin perfil ni KV, estimación conservadora documentada)

La estimación conservadora de «cabe» (ver `estimar_cabe()`) supone KV de
`KV_CONSERVADOR_KIB_POR_TOKEN` (KiB/token) y, si falta el contexto, no se decide
«cabe» ni memoria: no se inventa un 32 K ni una cota que no se puede calcular.

API pública:
    extraer_config(config)        # config.json real o resumen API
    extraer_gguf(metadatos)       # resultado de gguf_cabecera.analizar()
    extraer_ficha(info)           # ficha HF (hf.info_modelo)
    extraer_civitai(ficha)        # resultado de civitai.ficha()
    extraer_recomendado(cand)     # entrada de recomendaciones.json
    extraer_inventario      # entrada del catálogo local (inventario)
    normalizar(*fuentes, perfil=None, cabe=None) -> dict
    estimar_cabe(pesos_gib, cuant, contexto, perfil, params)  # cota conservadora
"""
from __future__ import annotations

import os
import re
import struct

from . import ajuste, fabricantes, hardware, hf, util

CLAVE_FORMATOS_FASETA = ("mlx", "gguf", "safetensors", "coreml", "onnx")

# Estimación conservadora (ver `estimar_cabe()`): KV por token más alto que el real en la
# mayoría de los modelos (el más grande medido está en el orden de decenas de KiB/token).
KV_CONSERVADOR_KIB_POR_TOKEN = 128.0

# «Sin dato»: faceta desconocida. Solo para facetas de texto y la presentación;
# las facetas booleanas y numéricas conservan None (el contrato de la app, FacetasDocumento,
# espera null en moe/cabe/tamano_gib — una cadena «sin dato» rompería la decodificación o
# el recuento).
SIN_DATO = "sin dato"

# Claves de facetas de texto: las únicas que publican «sin dato» cuando falta el dato.
# Booleanas (moe, cabe y cualquier otra Bool) y numéricas conservan None.
_CLAVES_TEXTO = frozenset({
    "fabricante", "formato", "cuantizacion", "modalidad", "motor", "licencia",
    "arquitectura", "nombre", "creador", "cabe_fuente",
})

# El motor solo decide el formato en un caso: MLX. El resto de motores queda fuera del mapa
# (llamacpp→gguf, strata→gguf, mflux→imagen-mflux, atomic→gguf): la extensión y el contenido
# mandan y el motor solo actúa como último recurso.
_MOTORES_MLX = frozenset({"omlx", "mlx-serve", "mlx-audio"})


def _motor_a_formato(motor) -> str | None:
    """Formato desde el motor (último recurso, solo MLX). El resto devuelve None."""
    m = str(motor or "").strip().lower()
    if m in _MOTORES_MLX or "mlx" in m:
        return "mlx"
    return None


def _con_sin_dato(valores: dict) -> dict:
    """Publica «sin dato» en lugar de None (o de cadena vacía) para las facetas de texto.

    Las booleanas (moe, cabe) y las numéricas (parámetros, contexto, tamaño) conservan
    None cuando el dato no existe: «sin dato» queda solo para las facetas de texto y
    la presentación, y el contrato de la app (FacetasDocumento) espera null en los
    campos booleanos y numéricos — una cadena rompería la decodificación.
    """
    return {k: (SIN_DATO if k in _CLAVES_TEXTO and (v is None or (isinstance(v, str) and not v.strip())) else v)
            for k, v in valores.items()}


# Formatos de archivo. Un nombre de motor nunca es un formato.
_FORMATOS_ARCHIVO = frozenset({"mlx", "gguf", "safetensors", "coreml", "onnx"})


def _pesos_real(spec):
    """Ruta (tal cual está en el catálogo) de los pesos del spec, o None si no hay.

    No se resuelve con realpath: los enlaces del hub llevan el nombre del archivo de
    pesos (p. ej. `.safetensors` o `.gguf`), que es la evidencia del formato. El resto
    del módulo mantiene su propio `_config_de_spec`, que sí sigue enlaces para leer
    el config.json.
    """
    ruta = spec.get("pesos") if isinstance(spec, dict) else None
    if not isinstance(ruta, str) or not ruta.strip():
        ruta = spec.get("ruta") if isinstance(spec, dict) else None
    if isinstance(ruta, str) and ruta.strip():
        return os.path.expanduser(ruta)
    return None


def _archivos_pesos(ruta_pesos):
    """Archivos (.gguf/.safetensors) que representan los pesos del modelo."""
    if not ruta_pesos:
        return []
    try:
        if os.path.isfile(ruta_pesos):
            return [os.path.basename(ruta_pesos)]
        if os.path.isdir(ruta_pesos):
            return sorted(f for f in os.listdir(ruta_pesos)
                          if f.lower().endswith((".gguf", ".safetensors")))
    except OSError:
        return []
    return []


def _cuant_mlx_en_config(config):
    """True si el config.json declara cuantización MLX (tipo o bits)."""
    if not isinstance(config, dict):
        return False
    for clave in CLAVES_CUANTIZACION:
        valor = config.get(clave)
        if isinstance(valor, dict) and (valor.get("bits") or valor.get("type") or valor.get("scheme")):
            return True
        if isinstance(valor, str) and valor.strip():
            return True
    return False


def _formato_de(spec, pesos_ruta=None, config=None):
    """Formato canónico por estructura del contenido, no por el nombre del motor.

    Prioridad: formato declarado (si es un formato de archivo conocido) → extensión
    .gguf → motor MLX (solo MLX; cualquier otro motor no decide formato) →
    cuantización MLX + safetensors → safetensors → «otro». Sin ruta de pesos local, la
    extensión del id del catálogo (p. ej. ComfyUI) cuenta como evidencia de archivo.
    """
    declarado = str(spec.get("formato") or "").lower()
    if declarado in _FORMATOS_ARCHIVO:
        return declarado
    if pesos_ruta is None:
        pesos_ruta = _pesos_real(spec)
    if config is None:
        config = _config_de_spec(spec)
    archivos = [f.lower() for f in _archivos_pesos(pesos_ruta)]
    id_spec = spec.get("id")
    if not archivos and isinstance(id_spec, str) and id_spec.lower().endswith((".gguf", ".safetensors")):
        archivos = [os.path.basename(id_spec).lower()]
    if any(f.endswith(".gguf") for f in archivos):
        return "gguf"
    motor = str(spec.get("motor_elegido") or spec.get("motor") or "").lower()
    mapeado = _motor_a_formato(motor)
    if mapeado:
        return mapeado
    if any(f.endswith(".safetensors") for f in archivos):
        return "mlx" if _cuant_mlx_en_config(config) else "safetensors"
    return "otro"


_FAMILIAS_MOE_CONOCIDAS = frozenset({"mixtral", "deepseek_v2", "deepseek_v3", "gpt_oss"})
_RE_MOE_NOMBRE = re.compile(r"\d+B-A\d+B", re.IGNORECASE)
_RE_MOE_EXPLICITO = re.compile(r"\bmoe\b", re.IGNORECASE)


def _texto_nombre(ident, nombre):
    partes = []
    for valor in (ident, nombre):
        if isinstance(valor, str) and valor.strip():
            partes.append(valor.strip())
    return " ".join(partes)


def _moe_de_config(config):
    """True/False/None: True si la config declara MoE (>1 expert o modelo de familia MoE),
    False si es densa y sus parámetros son computables, None si no hay señal concluyente."""
    if not isinstance(config, dict) or not config:
        return None
    tc = ajuste._texto(config)
    expertos = ajuste._entero(tc, "num_experts", "num_local_experts", "n_routed_experts", "moe_num_experts")
    if expertos and expertos > 1:
        return True
    if any(str(clave).lower().startswith("moe_") for clave in config):
        return True
    mtype = str(config.get("model_type") or "").lower()
    if mtype in _FAMILIAS_MOE_CONOCIDAS or mtype.endswith("_moe"):
        return True
    total = ajuste.parametros_totales(config)
    if total:
        return False
    return None


def moe_de_gguf(ruta):
    """True/False/None desde la cabecera GGUF (lectura acotada, sin cargar pesos).

    Reutiliza el lector del repositorio (`gguf_cabecera`), que ya tolera cabeceras
    malformadas o truncados: solo lee hasta `MAX_CABECERA` y nunca consume el cuerpo.
    Solo mira claves «*.expert_count» (o «expert_count» exacto); las demás se saltan.
    """
    from . import gguf_cabecera
    try:
        with open(ruta, "rb") as f:
            datos = f.read(4 * 1024 * 1024)  # acotado: nunca leer más de 4 MiB
    except OSError:
        return None
    try:
        lector = gguf_cabecera._Lector(datos)
        if lector._tomar(4) != b"GGUF":
            return None
        version = lector.entero("I")
        _tensores = lector.entero("Q")
        cantidad = lector.entero("Q")
        if version not in (1, 2, 3) or cantidad > 100_000:
            return None
        for _ in range(cantidad):
            clave = lector.cadena(1024)
            if clave is None:
                return None
            tipo = lector.entero("I")
            if clave.lower().endswith(".expert_count") or clave.lower() == "expert_count":
                valor = lector.valor(tipo)
                if isinstance(valor, int) and not isinstance(valor, bool):
                    return valor > 1
                return None
            lector.saltar(tipo)
    except (gguf_cabecera._Invalida, gguf_cabecera._Incompleta, ValueError, struct.error):
        return None
    return None


def moe_de(spec, ident=None):
    """MoE por orden de fiabilidad: cabecera GGUF, luego config.json, luego nombre. La primera
    señal concluyente gana (un config denso vence a un nombre «30B-A3B»). Devuelve True/False/None;
    nunca finge un valor si no hay señal concluyente."""
    if not isinstance(spec, dict):
        return None
    ruta_pesos = _pesos_real(spec)
    if ruta_pesos:
        if os.path.isfile(ruta_pesos):
            señal = moe_de_gguf(ruta_pesos)
            if señal is not None:
                return señal
        elif os.path.isdir(ruta_pesos):
            for f in sorted(os.listdir(ruta_pesos)):
                if f.lower().endswith(".gguf"):
                    señal = moe_de_gguf(os.path.join(ruta_pesos, f))
                    if señal is not None:
                        return señal
    config = _config_de_spec(spec)
    if isinstance(config, dict) and config:
        señal = _moe_de_config(config)
        if señal is not None:
            return señal
    nombre = _texto_nombre(ident, spec.get("nombre"))
    if _RE_MOE_NOMBRE.search(nombre) or _RE_MOE_EXPLICITO.search(nombre):
        return True
    return None


def cuantizacion_de(info=None, formato=None, ruta=None) -> str | None:
    """Cuantización desde el nombre del archivo (GGUF) o del config.json.

    None si no hay cuantización, O si un único repo lleva varias distinctas (p. ej.
    Q2_K y Q4_K_M en archivos distintos): tomar la primera fingiría uniformidad que no
    existe — se documenta, no se inventa.
    """
    vistos: list[str] = []

    def _nombre(cadena):
        c = hf._cuantizacion(str(cadena))
        if c:
            c = c.lower()
            if c not in vistos:
                vistos.append(c)

    for ruta_cand in ([ruta] if ruta else []):
        _nombre(ruta_cand)
    if info is not None:
        for a in info.get("archivos") or []:
            cadena = a.get("ruta") or ""
            if formato == "gguf" or str(cadena).lower().endswith(".gguf"):
                _nombre(cadena)
    if vistos:
        return vistos[0] if len(vistos) == 1 else None
    cfg = (info or {}).get("config") or {}
    bits = (cfg.get("quantization_config") or {}).get("bits")
    if isinstance(bits, bool):
        return None
    if isinstance(bits, int):
        return f"{bits}bit"
    if isinstance(bits, float):
        return f"{int(bits)}bit"
    return None


def modalidad_de(tipo=None, vision=None, formato=None, config=None) -> str | None:
    """Modalidad canónica: vision | chat | imagen | audio | otro."""
    if vision:
        return "vision"
    if tipo == "imagen" or (formato in ("imagen-diffusers", "imagen-archivo", "imagen-mflux")):
        return "imagen"
    if tipo == "audio" or (formato == "audio-mlx"):
        return "audio"
    if tipo == "chat" or tipo == "otro" or formato in ("mlx", "gguf", "safetensors", "coreml", "onnx"):
        return "chat"
    if formato:
        return "otro"
    return None


def _tamano_total(info=None, config=None, pesos_gib=None) -> float | None:
    """Tamaño en GiB: pesos_gib declarado → suma de archivos → parámetros×2 (bf16).

    `safetensors_total` es el número de PARÁMETROS (no bytes): se usa para
    `parametros_totales` y nunca para el tamaño. Nunca se divide parámetros por 2^30.
    """
    if pesos_gib and isinstance(pesos_gib, (int, float)):
        return float(pesos_gib)
    if info is not None:
        archivos = info.get("archivos") or []
        suma = sum(int(a.get("tam") or 0) for a in archivos)
        if suma > 0:
            return round(suma / 2**30, 3)
        config = config or info.get("config")
    if config is not None:
        total = ajuste.parametros_totales(config)
        if total:
            # tamaño estimado por parámetros (16 bits por peso)
            return round(total * 2 / 2**30, 3)
    return None


# De un repositorio cuantizado (MLX, 4/8 bits), Hugging Face puede dar como parámetros los pesos ya comprimidos: bastante
# menos que los reales. Solo se corrige si está comprimido y la diferencia es clara: sin comprimir, lo de Hugging Face es
# exacto y la estimación, en un modelo auxiliar con el config del grande, puede triplicarlo.
FACTOR_EMPACADO = 1.5
BYTES_SIN_COMPRIMIR = 1.5   # en 16 bits, cada parámetro ocupa 2 bytes
CLAVES_CUANTIZACION = ("quantization", "quantization_config", "quantization_scheme")


def _comprimido(info: dict, config: dict, parametros: float) -> bool:
    """¿Guarda los pesos comprimidos? Lo dice el config o, si calla, que ocupen menos que en 16 bits."""
    if any(config.get(clave) for clave in CLAVES_CUANTIZACION):
        return True
    pesos = sum(a.get("tam") or 0 for a in info.get("archivos") or [] if str(a.get("ruta")).endswith(".safetensors"))
    return 0 < pesos < parametros * BYTES_SIN_COMPRIMIR


def parametros_del_config(info, config) -> int | None:
    """El total de parámetros del config cuando Hugging Face cuenta los pesos ya comprimidos y se queda muy por debajo
    (más de `FACTOR_EMPACADO` veces): None si no está comprimido, no da total o no supera claramente al de HF."""
    if not isinstance(config, dict) or not config:
        return None
    dado = info.get("safetensors_total") if isinstance(info, dict) else None
    if isinstance(dado, bool) or not isinstance(dado, (int, float)) or dado <= 0:
        return None
    if not _comprimido(info, config, dado):
        return None
    estimado = ajuste.parametros_totales(config)
    if not estimado or not estimado > dado * FACTOR_EMPACADO:
        return None
    return int(estimado)


def _parametros(info=None, config=None) -> tuple[int | None, int | None]:
    total = info.get("safetensors_total") if info else None
    config = config if config is not None else (info.get("config") if info else None)
    if not isinstance(total, (int, float)) or total <= 0:
        total = ajuste.parametros_totales(config) if config else None
    elif (del_config := parametros_del_config(info, config)) is not None:
        total = del_config
    if not total:
        return None, None
    activos = ajuste.parametros_activos(config, total) if config else None
    return int(total), (int(activos) if activos else None)


def _contexto(info=None, config=None, gguf=None, contexto=None) -> int | None:
    if gguf and isinstance(gguf.get("contexto_maximo"), int):
        return gguf["contexto_maximo"]
    if contexto:
        return int(contexto)
    if config:
        c = ajuste.contexto_del_config(config, None)
        if isinstance(c, int) and c > 0:
            return c
    return None


def extraer_config(config: dict | None) -> dict:
    """Extracción desde el config.json real (o el resumen de la API): MoE y parámetros.

    Las facetas de texto desconocidas se publican como «sin dato»; las booleanas y
    numéricas conservan None (el contrato de la app espera null en esos campos).
    """
    if not isinstance(config, dict):
        return {}
    total, activos = _parametros(None, config)
    return _con_sin_dato({
        "parametros_totales": total,
        "parametros_activos": activos,
        "moe": _moe_de_config(config),
        "contexto": ajuste.contexto_del_config(config, None),
    })


def extraer_gguf(metadatos: dict | None) -> dict:
    """Extracción desde la cabecera GGUF (gguf_cabecera.analizar): nombre, contexto, cuantización.

    Las facetas de texto desconocidas se publican como «sin dato»; las booleanas y
    numéricas conservan None (el contrato de la app espera null en esos campos).
    """
    if not isinstance(metadatos, dict) or metadatos.get("estado") != "verificada":
        return {}
    formato = "gguf"
    cuant = None
    fa = metadatos.get("formato_aproximado")
    if isinstance(fa, str):
        mapa = {"F32": "f32", "F16": "fp16", "Q4_0": "q4_0", "Q4_1": "q4_1", "Q8_0": "q8_0", "Q5_0": "q5_0",
                "Q5_1": "q5_1", "Q2_K": "q2_k", "Q3_K": "q3_k", "Q4_K": "q4_k", "Q5_K": "q5_k",
                "Q6_K": "q6_k", "Q8_K": "q8_k"}
        cuant = mapa.get(fa.upper(), fa.lower())
    return _con_sin_dato({
        "formato": formato,
        "cuantizacion": cuant,
        "contexto": metadatos.get("contexto_maximo"),
        "nombre": metadatos.get("nombre"),
        "arquitectura": metadatos.get("arquitectura"),
    })


def _ficha_reducida(info: dict | None) -> dict:
    """Adapta la respuesta cruda de la API de HF (siblings, cardData…) a la forma
    reducida que devuelven `hf.info_modelo` (archivos, licencia, safetensors_total).

    El contrato de extraer_ficha acepta ambos formatos; sin esta adaptación, la
    respuesta cruda no tiene `archivos` y `hf.clasificar` falla con KeyError.
    """
    if not isinstance(info, dict):
        return {}
    if info.get("archivos") is None:
        archivos = []
        for s in info.get("siblings") or []:
            if not isinstance(s, dict) or not s.get("rfilename"):
                continue
            lfs = s.get("lfs") or {}
            tam = s.get("size") if s.get("size") is not None else lfs.get("size")
            try:
                tam = int(tam or 0)
            except (TypeError, ValueError):
                tam = 0
            archivos.append({"ruta": s["rfilename"], "tam": tam, "sha256": (lfs.get("sha256") or None)})
        info = {**info, "archivos": archivos}
    if not info.get("licencia"):
        lic = (info.get("cardData") or {}).get("license")
        if isinstance(lic, list):
            lic = ", ".join(str(x) for x in lic)
        if not lic:
            for t in info.get("tags") or []:
                if isinstance(t, str) and t.startswith("license:"):
                    lic = t.split(":", 1)[1]
                    break
        if lic:
            info = {**info, "licencia": str(lic)}
    if info.get("safetensors_total") is None:
        sv = info.get("safetensors")
        if isinstance(sv, dict):
            info = {**info, "safetensors_total": sv.get("total")}
    return info


def extraer_ficha(info: dict | None) -> dict:
    """Extracción desde una ficha de HF (hf.info_modelo): formato, modalidad, licencia, tamaño, parámetros.

    Las facetas de texto desconocidas se publican como «sin dato»; las booleanas y
    numéricas conservan None (el contrato de la app espera null en esos campos).
    """
    if not isinstance(info, dict):
        return {}
    info = _ficha_reducida(info)
    clas = hf.clasificar(info)
    config = info.get("config") or {}
    formato = clas.get("formato")
    # La faceta cerrada de formato usa «safetensors», no «hf-safetensors».
    if formato == "hf-safetensors":
        formato = "safetensors"
    cuant = cuantizacion_de(info, formato)
    ficha_config = extraer_config(config)
    total, activos = _parametros(info, config)
    contexto = _contexto(info, config)
    return _con_sin_dato({
        "fabricante": fabricantes.fabricante_de_ficha(info),
        "formato": formato,
        "cuantizacion": cuant,
        "moe": ficha_config.get("moe"),
        "parametros_totales": total,
        "parametros_activos": activos,
        "modalidad": modalidad_de(clas.get("tipo"), clas.get("vision"), formato, config),
        "tamano_gib": _tamano_total(info, config),
        "licencia": info.get("licencia"),
        "contexto": contexto,
        "arquitectura": (config.get("architectures") or [None])[0] if config else None,
    })


def extraer_civitai(ficha: dict | None) -> dict:
    """Extracción desde una ficha de Civitai.

    Distingue «creador» (el usuario de la comunidad, campo `creador`/`creator`) de
    «familia base» (la del modelo preentrenado, campo `baseModel`/`baseModels`): el
    fabricante de una ficha Civitai es la familia base, nunca el creador.

    Las facetas de texto desconocidas se publican como «sin dato»; las booleanas y
    numéricas conservan None (el contrato de la app espera null en esos campos).
    """
    if not isinstance(ficha, dict):
        return {}

    # Tamano: campo directo, archivo/files desde la respuesta cruda de la API.
    tamano = ficha.get("tamano_gib")
    if not isinstance(tamano, (int, float)) or tamano <= 0:
        tamano = None
    if tamano is None:
        archivo = ficha.get("archivo") or ficha.get("files")
        archivos = archivo if isinstance(archivo, list) else ([archivo] if isinstance(archivo, (str, dict)) else [])
        for f in archivos:
            if isinstance(f, dict):
                size_kb = f.get("sizeKB") or f.get("size_kb")
                if isinstance(size_kb, (int, float)) and size_kb > 0:
                    tamano = round(float(size_kb) / 1048576.0, 3)
                    break
            elif isinstance(f, str):
                continue
        if tamano is None:
            files = ficha.get("files")
            if isinstance(files, list):
                for f in files:
                    size_kb = (f or {}).get("sizeKB")
                    if isinstance(size_kb, (int, float)) and size_kb > 0:
                        tamano = round(float(size_kb) / 1048576.0, 3)
                        break

    # Formato: de la extensión del archivo o del metadata.format de la respuesta cruda.
    formato = None
    archivo = ficha.get("archivo")
    if isinstance(archivo, str):
        baja = archivo.lower()
        if baja.endswith(".gguf"):
            formato = "gguf"
        elif baja.endswith(".safetensors"):
            formato = "safetensors"
        elif baja.endswith((".mlmodel", ".mlpackage")):
            formato = "coreml"
        elif baja.endswith(".onnx"):
            formato = "onnx"
    if formato is None:
        files = ficha.get("files")
        meta = ((files[0] if isinstance(files, list) and files else {}) or {}).get("metadata")
        if isinstance(meta, dict):
            mf = str(meta.get("format") or "").lower().replace("safetensor", "safetensors")
            if mf in ("safetensors", "gguf", "coreml", "onnx"):
                formato = mf

    # Licencia: dict de allow* → marca «commercial-use» si aplica; str → literal.
    lic = ficha.get("licencia")
    licencia = None
    if isinstance(lic, dict):
        licencia = "commercial-use" if lic.get("allowCommercialUse") else None
    elif isinstance(lic, str) and lic.strip():
        licencia = lic.strip()

    creador = fabricantes.creador_de(ficha)

    # Familia base → fabricante («Illustrious» → stability, «Wan» → alibaba…).
    base = ficha.get("baseModel")
    if base is None and isinstance(ficha.get("baseModels"), list):
        base = next((b for b in ficha["baseModels"] if isinstance(b, str) and b.strip()), None)
    fabricante = fabricantes.familia_base_de(base)

    return _con_sin_dato({
        "creador": creador,
        "fabricante": fabricante,
        "formato": formato,
        "tamano_gib": tamano,
        "licencia": licencia,
        "modalidad": "imagen" if str(ficha.get("tipo") or "").lower() in ("checkpoint", "lora", "style", "embedding") else "otro",
    })


def estimar_cabe(pesos_gib=None, cuant=None, contexto=None, perfil=None,
                 parametros=None, activos=None) -> dict:
    """Estimación conservadora de memoria de un documento sin perfil/KV medido.

    Reglas (conservadoras a propósito):
    - Si falta el tamaño en GiB, se deduce de parámetros totales × bytes/parámetro
      de la cuantización («mlx-4bit» → 0.5 B/parámetro; sin cuantización → 2 B/parámetro).
    - KV supuesto: `KV_CONSERVADOR_KIB_POR_TOKEN` KiB/token (128, cota superior típica).
    - Contexto: solo el declarado. Si falta, memoria y cabe quedan None (no se finge un
      32 K inventado ni una cota que no se puede decidir sin ese dato).
    - Memoria = pesos + KV(contexto) + 1.5 + pesos×5 % (idéntico a `ajuste.memoria_gib`).
    - «cabe» se decide contra `perfil["techo_wired_gib"]` menos el wired en reposo, igual
      que `ajuste.contexto_que_cabe`. Si no hay perfil, no se decide (cabe=None — no se
      finge). Siempre se devuelve además la fuente «estimado».

    Devuelve {"cabe": bool|None, "memoria_gib": float|None, "contexto": int|None,
               "kv_kib": float, "fuente": "estimado"}.
    """
    # Peso: pesos declarados → parámetros × bytes/parámetro
    pesos = pesos_gib if isinstance(pesos_gib, (int, float)) and pesos_gib > 0 else None
    if pesos is None and isinstance(parametros, (int, float)) and parametros > 0:
        bytes_p = ajuste.bytes_por_parametro(cuant)
        if isinstance(bytes_p, (int, float)) and bytes_p > 0:
            pesos = float(parametros) * bytes_p / 2**30
    if pesos is None:
        return {"cabe": None, "memoria_gib": None, "contexto": None,
                "kv_kib": KV_CONSERVADOR_KIB_POR_TOKEN, "fuente": "estimado"}
    contexto = int(contexto) if isinstance(contexto, (int, float)) and contexto > 0 else None
    if contexto is None:
        # Sin contexto no se puede estimar KV ni decidir cabe: no se inventa.
        return {"cabe": None, "memoria_gib": None, "contexto": None,
                "kv_kib": KV_CONSERVADOR_KIB_POR_TOKEN, "fuente": "estimado"}
    memoria = ajuste.memoria_gib(pesos, KV_CONSERVADOR_KIB_POR_TOKEN, contexto)
    claves = {"memoria_gib": round(memoria, 2), "contexto": contexto,
              "kv_kib": KV_CONSERVADOR_KIB_POR_TOKEN, "fuente": "estimado"}
    base = perfil.get("wired_reposo_gib", hardware.WIRED_REPOSO_DEFECTO_GIB) if isinstance(perfil, dict) else None
    techo = perfil.get("techo_wired_gib") if isinstance(perfil, dict) else None
    if isinstance(techo, (int, float)):
        base = base if base is not None else hardware.WIRED_REPOSO_DEFECTO_GIB
        claves["cabe"] = bool(base + memoria <= techo)
    else:
        claves["cabe"] = None
    return claves


def _numero_faceta(valor):
    """Facetas numéricas: el valor es numérico o None — nunca una cadena «sin dato»."""
    return valor if isinstance(valor, (int, float)) and not isinstance(valor, bool) else None


def extraer_recomendado(cand: dict | None, techo_gib: float | None = None) -> dict:
    """Extracción desde una entrada de recomendaciones.json.

    Las facetas de texto desconocidas se publican como «sin dato»; las booleanas y
    numéricas conservan None (el contrato de la app espera null en esos campos).
    """
    if not isinstance(cand, dict):
        return {}
    formato = cand.get("formato")
    vision = cand.get("vision")
    cuant = cand.get("cuantizacion")
    bytes_total = cand.get("bytes")
    tamano = round(float(bytes_total) / 2**30, 3) if isinstance(bytes_total, (int, float)) else None
    if not tamano:
        tamano = cand.get("memoria_gib")
    # «cabe» medido: el recomendado solo existe si cabe — se guarda el contexto máximo
    # que cabe, nunca un 32K fijo. Si el candidato no trae contexto, se cae a la
    # comparación memoria ≤ techo (honesto, no inventado).
    memoria = cand.get("memoria_gib")
    cabe = cand.get("cabe") if cand.get("cabe") is not None else None
    cabe_fuente = "medido" if cabe is not None else None
    if cabe is None:
        a_32k = cand.get("a_32k")
        if isinstance(a_32k, dict) and isinstance(a_32k.get("cabe"), bool):
            cabe = bool(a_32k["cabe"])
            cabe_fuente = "medido"
    if cabe is None and isinstance(memoria, (int, float)) and isinstance(techo_gib, (int, float)):
        cabe = bool(float(memoria) <= float(techo_gib))
        cabe_fuente = "estimado"
    return _con_sin_dato({
        "fabricante": fabricantes.fabricante_de(cand.get("repo")),
        "formato": formato,
        "cuantizacion": cuant.lower() if isinstance(cuant, str) else None,
        "moe": cand.get("moe") if isinstance(cand.get("moe"), bool) else None,
        "parametros_totales": _numero_faceta(cand.get("parametros_totales") or cand.get("parametros")),
        "parametros_activos": _numero_faceta(cand.get("parametros_activos")),
        "modalidad": modalidad_de(None, vision, formato),
        "motor": cand.get("motor"),
        "tamano_gib": _numero_faceta(tamano),
        "licencia": cand.get("licencia"),
        "contexto": _numero_faceta(cand.get("contexto")),
        "cabe": bool(cabe) if cabe is not None else None,
        "cabe_fuente": cabe_fuente if cabe is not None else None,
    })


def _config_de_spec(spec: dict) -> dict | None:
    """config.json del modelo, buscando en la ruta de pesos local del catálogo (best effort).

    Sin red ni Llavero: solo rutas locales ya presentes en el catálogo.
    """
    ruta_pesos = spec.get("pesos")
    if isinstance(ruta_pesos, str) and ruta_pesos:
        try:
            real = os.path.realpath(os.path.expanduser(ruta_pesos))
            carpeta = real if os.path.isdir(real) else os.path.dirname(real)
            config = util.leer_json(os.path.join(carpeta, "config.json"), None)
        except OSError:
            config = None
        if isinstance(config, dict):
            return config
    motores = spec.get("motores")
    motor = spec.get("motor_elegido") or spec.get("motor")
    if isinstance(motores, dict) and isinstance(motor, str):
        motor_spec = motores.get(motor)
        if isinstance(motor_spec, dict):
            config = ajuste._config_de(spec, motor_spec)
            if isinstance(config, dict):
                return config
    return None


def extraer_inventario(spec: dict | None, perfil: dict | None = None, ident: str | None = None) -> dict:
    """Extracción desde el inventario local (entrada del catálogo).

    Conecta `extraer_config` con el config.json local (best effort, sin red) para
    obtener MoE y parámetros del modelo local. `cabe` se decide así:
    - perfil + KV → medido (`ajuste.contexto_que_cabe`);
    - perfil sin KV → estimado (`estimar_cabe`, fuente «estimado»);
    - sin perfil → None (no se finge).

    MoE y formato vienen de las señales disponibles (cabecera GGUF, config.json, nombre,
    estructura de los pesos); el motor solo actúa como último recurso y solo reconoce
    MLX: cualquier otro motor no decide el formato. Si ninguna señal concluye, la faceta
    «moe» queda en None y «formato» es «otro».
    """
    if not isinstance(spec, dict):
        return {}
    motor = spec.get("motor_elegido") or spec.get("motor")
    pesos = spec.get("pesos_gib")
    contexto = spec.get("contexto_max") or spec.get("contexto")
    kv = spec.get("kv_kib_por_token")
    pesos = float(pesos) if isinstance(pesos, (int, float)) else None
    contexto = int(contexto) if isinstance(contexto, (int, float)) else None
    ruta_pesos = _pesos_real(spec)
    cuant = None
    if isinstance(ruta_pesos, str):
        cuant = hf._cuantizacion(ruta_pesos)

    config = _config_de_spec(spec)
    extra_config = extraer_config(config) if config else None

    moe_3 = moe_de(spec, ident)
    moe_faceta = moe_3 if isinstance(moe_3, bool) else None

    formato = _formato_de(spec, ruta_pesos, config)

    vision = spec.get("vision")
    cabe = None
    cabe_fuente = None
    if isinstance(pesos, float) and contexto and contexto > 0:
        if isinstance(kv, (int, float)) and perfil is not None:
            cabe = ajuste.contexto_que_cabe(pesos, float(kv), contexto, perfil) is not None
            cabe_fuente = "medido"
        elif perfil is not None:
            est = estimar_cabe(pesos, cuant=cuant, contexto=contexto, perfil=perfil)
            cabe = est["cabe"]
            cabe_fuente = "estimado"
    def _parametros_de_extra_config(clave):
        # extraer_config publica el valor numérico o None (nunca la cadena «sin dato»).
        return extra_config.get(clave) if extra_config else None

    return {
        "formato": formato,
        "cuantizacion": cuant.lower() if isinstance(cuant, str) else None,
        "moe": moe_faceta,
        "parametros_totales": _parametros_de_extra_config("parametros_totales"),
        "parametros_activos": _parametros_de_extra_config("parametros_activos"),
        "modalidad": modalidad_de(None, bool(vision), formato),
        "motor": motor,
        "tamano_gib": pesos,
        "licencia": None,
        "contexto": contexto,
        "cabe": cabe,
        "cabe_fuente": cabe_fuente,
        "arquitectura": None,
    }


def normalizar(*fuentes, perfil: dict | None = None, cabe: bool | None = None) -> dict:
    """Fusiona las extracciones en orden de prioridad. Claves None no pisan."""
    claves = ("fabricante", "formato", "cuantizacion", "moe", "parametros_totales", "parametros_activos",
              "modalidad", "motor", "tamano_gib", "licencia", "contexto", "cabe")
    out: dict = {k: None for k in claves}
    for fuente in fuentes:
        if not isinstance(fuente, dict):
            continue
        for clave in claves:
            valor = fuente.get(clave)
            if valor is None or ou_vacio(valor):
                continue
            if out[clave] is not None:
                continue
            out[clave] = valor
    # cabe explícito manda (p. ej. desde la ficha o el recomendado)
    if cabe is not None:
        out["cabe"] = cabe
    return out


def ou_vacio(valor) -> bool:
    if isinstance(valor, str):
        return not valor.strip()
    if isinstance(valor, (list, tuple, dict)):
        return len(valor) == 0
    return False
