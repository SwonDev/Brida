"""Parser de consultas en lenguaje natural hacia facetas estructuradas.

La consulta natural «MoE de Qwen en MLX que quepa» se traduce a facetas:
{"moe": true, "fabricante": "qwen", "formato": "mlx", "cabe": true}.

El resultado lleva además el texto restante (`texto_libre`) para la parte semántica
de la búsqueda híbrida: lo que no es faceta no se contamina el embedding de la
consulta. No se inventa información: lo que no se reconoce queda en el texto
restante o se ignora, y `avisos` deja constancia de lo que se descartó.

Facetas soportadas (claves del dict devuelto en `facetas`):
  fabricante  str (de la tabla de `fabricantes.py`)
  formato     str («mlx», «gguf», «safetensors», «coreml», «onnx»; los motores van en «motor»)
  cuantizacion str (p. ej. «q4_k_m», «4bit», «fp8»)
  moe         bool (True | False)
  modalidad   str («chat», «vision», «imagen», «audio», «otro»)
  motor       str («llamacpp», «omlx», «magnitude», «strata», «qwegn», «mtplx»…)
  tamano_gib  {"min": float|None, "max": float|None}   (solo un extremo basta)
  licencia    str («apache-2.0», «mit», «bsd», «gpl»…)
  parametros_totales {"min": int|None}                  (p. ej. 30B)
  parametros_activos {"min": int|None}                  (p. ej. 30B·A3B)
  cabe        bool (True | False)                        («que quepa / que no quepa»)

Semántica de los rangos:
  «más de 20 GB» / «sobre 20 GB» / «> 20 GB» → tamano_gib.min = 20 (al menos 20 GiB)
  «hasta 20 GB» / «a lo sumo 20 GB» / «bajo 20 GB» / «menos de 20 GB» / «< 20 GB» →
  tamano_gib.max = 20 (a lo sumo 20 GiB)
  Un tamaño sin dirección («20 GB» a secas) NO genera faceta: el número queda en el
  texto libre. La dirección no se infiere: «más de» no se lee como máximo.
  «30B» es un MÍNIMO conservador de parámetros totales (un modelo de 4B no cumple;
  un de 120B sí). Parámetros activos («30B·A3B») actúan igual.

API:
    analizar(consulta) -> dict
        {"facetas": dict, "texto_libre": str, "avisos": list[str]}
    aplicar_filtro(facetas, doc) -> bool
        True si el doc (dict con las claves de las facetas) cumple todos los
        requisitos: doc.X (no None) debe compararse con el valor de la faceta.
        Las claves ausentes del dict de las facetas se ignoran.
    etiquetas_de(facetas) -> list[str]
        Etiquetas en español para mostrar en la salida (p. ej. «formato MLX»).
"""
from __future__ import annotations

import re

from . import cantidades, fabricantes

FORMATOS = ("mlx", "gguf", "safetensors", "coreml", "onnx")  # archivos; los motores van en la faceta motor
_FORMATO_RE = {
    "mlx": ("mlx",),
    "gguf": ("gguf",),
    "safetensors": ("safetensors", "safe tensors", "safetensor", "safe-tensors", "safe tensor"),
    "coreml": ("coreml", "core-ml", "core ml"),
    "onnx": ("onnx",),
}
_FORMATO_PATRON = re.compile(r"\b(" + "|".join(re.escape(t) for t in sorted({t for v in _FORMATO_RE.values() for t in v}, key=len, reverse=True)) + r")\b", re.IGNORECASE)
_MOTOR_PATRONES: tuple[tuple[str, str], ...] = (
    ("llamacpp", r"\b(?:llama\.?cpp|llamacpp|llama[-\s]server)\b"),
    ("mlx-audio", r"\bmlx[-_ ]audio\b"),
    ("mlx-serve", r"\bmlx[-_ ]serve\b"),
    ("omlx", r"\bomlx\b"),
    ("magnitude", r"\bmagnitude\b"),
    ("strata", r"\bstrata\b"),
    ("qwegn", r"\bqwegn\b"),
    ("mtplx", r"\bmtplx\b"),
    ("atomic", r"\batomic(?:\s*chat)?\b"),
    ("mflux", r"\bmflux\b"),
    ("lmstudio", r"\blm\s*studio\b"),
)
_MOTORES_CERRADOS = tuple(m for m, _ in _MOTOR_PATRONES)
_CUANT_RE = re.compile(r"\b((?:UD-)?(?:IQ[1-4]_[A-Z0-9]+|Q[2-8]_(?:K(?:_[A-Z]+)?|[01](?:_[48]_[48])?)|BF16|FP16|F16|F32|FP32|FP8|INT8|INT4|4bit|8bit))\b", re.IGNORECASE)
_MODALIDADES = (
    ("vision", ("vision", "visión", "visión multimodal", "multimodal", "multi-modal")),
    ("imagen", ("imagenes", "imágenes", "image", "images")),
    ("video", ("video", "videos", "vídeo", "vídeos")),
    ("audio", ("audio", "audios", "voz", "voices", "musica", "música")),
    ("chat", ("chat", "chats", "conversacional", "conversational", "diálogo", "dialogue", "texto")),
)
MODALIDADES_VALIDAS = _MODALIDADES_CERRADAS = ("chat", "vision", "imagen", "video", "audio", "otro")
FORMATO_VALIDOS = FORMATOS + ("audio-mlx", "imagen-diffusers", "imagen-archivo", "imagen-mflux")
MOTORES_VALIDOS = _MOTORES_CERRADOS
_LICENCIAS = {
    "apache": "apache-2.0",
    "apache-2.0": "apache-2.0",
    "apache 2.0": "apache-2.0",
    "mit": "mit",
    "bsd": "bsd",
    "bsd-3": "bsd",
    "bsd-2": "bsd",
    "gpl": "gpl",
    "gpl-3.0": "gpl-3.0",
    "gpl-2.0": "gpl-2.0",
}
_LICENCIAS_CERRADO = tuple(dict.fromkeys(_LICENCIAS.values()))
LICENCIAS_VALIDAS = _LICENCIAS_CERRADO
CUANT_PATRON = _CUANT_RE
_RE_LICENSE = re.compile(r"\blicencia\s+([a-z0-9\s.\-]+?)(?:\s|,|;|$)", re.IGNORECASE)
# Dirección de tamaño: «más de» / «sobre» / «mayor que» / «>» / «≥» → mínimo;
# «hasta» / «a lo sumo» / «bajo» / «menos de» / «≤» / «<» → máximo. NUNCA «de».
_RE_TAMANO_L = re.compile(r"(?:\b(?:más\s+de|mas\s+de|sobre|mayor\s+(?:que|de)|más|mas)|(?<!\w)(?:>|>=|≥))\s*(\d+(?:[.,]\d+)?)\s*(g[ib]{0,2})?\b", re.IGNORECASE)
_RE_TAMANO_S = re.compile(r"(?:\b(?:hasta|a\s+lo\s+sumo|bajo|menos\s+de)|(?<!\w)(?:≤|<|<=))\s*(\d+(?:[.,]\d+)?)\s*(g[ib]{0,2})?\b", re.IGNORECASE)
_RE_PARAMS_B = re.compile(r"\b(\d+(?:[.,]\d+)?)\s*b(?:i[o]n)?\b", re.IGNORECASE)
_STOPWORDS = {"de", "en", "el", "la", "los", "las", "un", "una", "que", "y", "o", "con",
              "por", "para", "al", "del", "es", "se", "lo", "le", "a"}

# Términos de dominio (fuentes/ámbitos del gestor) que NO tienen faceta en la taxonomía:
# se detectan en el texto libre y se avisan explícitamente ("no reconocido: …").
# Lista extensible, no exhaustiva: crece con los dominios del gestor.
_TERMINOS_DOMINIO_SIN_FACETE = ("hf", "huggingface", "hugging face", "hugging-face", "civitai")

# Negación: «no», «sin», «ni», «que no», «nunca», «jamás», «tampoco» JUNTO al término.
_RE_NEG_MOE = re.compile(r"\b(?:no|sin|ni|nunca|jamás|tampoco|que\s+(?:no|nunca|jamás|tampoco))\s+(?:moe|mezcla\s+de\s+expertos|mixture\s+of\s+experts|experts)\b", re.IGNORECASE)
_RE_NEG_CABE = re.compile(r"\b(?:no|sin|ni|nunca|jamás|tampoco|que\s+(?:no|nunca|jamás|tampoco))\s+(?:quepa|quepan|cabe|que\s+cabe)\b", re.IGNORECASE)
_RE_MoE = re.compile(r"\b(?:moe|mezcla\s+de\s+expertos|mixture\s+of\s+experts|experts)\b", re.IGNORECASE)
_RE_NEG_DENSO = re.compile(
    r"\b(?:no|sin|ni|nunca|jamás|tampoco|que\s+(?:no|nunca|jamás|tampoco))\s+(?:denso|densos|densas|dense|denses)\b",
    re.IGNORECASE)
_RE_DENSO = re.compile(r"\b(?:denso|densos|densas|dense|denses)\b", re.IGNORECASE)
_RE_CABE = re.compile(r"\b(?:quepa|quepan|cabe)\b", re.IGNORECASE)
_RE_PARAMS_ACTIVOS = re.compile(r"\b(\d+(?:[.,]\d+)?)\s*b(?:i[o]n)?\s*[·\-xX]\s*a(\d+(?:[.,]\d+)?)\s*b(?:i[o]n)?\b", re.IGNORECASE)


def _normalizar_tamano(valor: str, unidad: str | None) -> float | None:
    try:
        v = float(valor.replace(",", "."))
    except ValueError:
        return None
    if v <= 0:
        return None
    u = (unidad or "gb").lower()
    if u.startswith("gib"):
        return round(v, 3)
    if u.startswith("gb"):
        return round(v / 1.073741824, 3)  # GB decimales → GiB
    return round(v, 3)


def _normalizar_cuant(valor: str) -> str:
    v = valor.strip().lower()
    mapa = {"bf16": "bf16", "f16": "fp16", "fp16": "fp16", "f32": "fp32", "fp32": "fp32", "int8": "int8",
            "int4": "int4", "8bit": "8bit", "4bit": "4bit", "fp8": "fp8"}
    return mapa.get(v, v if v.startswith(("q", "iq", "ud-")) else v.lower())


def _consumir(m, texto: str) -> str:
    """Reemplaza el span [m.start(), m.end()) por un espacio en `texto`."""
    return texto[:m.start()] + " " + texto[m.end():]


def _fabricante_en_texto(texto: str) -> tuple[str | None, str]:
    """Busca el fabricante reconocible en `texto` (longest alias primero). Devuelve (id, texto sin él)."""
    for alias in fabricantes.aliases_ordenados():
        m = fabricantes.regex_alias(alias).search(texto)
        if m:
            fabricante = fabricantes.fabricante_por_alias(alias)
            return fabricante, _consumir(m, texto)
    return None, texto


def _formato_en_texto(texto: str) -> tuple[str | None, str]:
    m = _FORMATO_PATRON.search(texto)
    if not m:
        return None, texto
    fragmento = m.group(0).lower()
    for canonical, alias_list in _FORMATO_RE.items():
        if fragmento in {a.lower() for a in alias_list}:
            return canonical, _consumir(m, texto)
    return None, texto


def _motor_en_texto(texto: str) -> tuple[str | None, str]:
    for motor, patron in _MOTOR_PATRONES:
        m = re.search(patron, texto, re.IGNORECASE)
        if m:
            return motor, _consumir(m, texto)
    return None, texto


def _modalidad_en_texto(texto: str) -> tuple[str | None, str]:
    for modalidad, palabras in _MODALIDADES:
        for palabra in palabras:
            m = re.search(r"\b" + re.escape(palabra) + r"s?\b", texto, re.IGNORECASE)
            if m:
                return modalidad, _consumir(m, texto)
    return None, texto


def _cuant_en_texto(texto: str) -> tuple[str | None, str]:
    m = _CUANT_RE.search(texto)
    if not m:
        return None, texto
    return _normalizar_cuant(m.group(1)), _consumir(m, texto)


def _params_en_texto(texto: str) -> tuple[dict | None, str]:
    m = _RE_PARAMS_ACTIVOS.search(texto)
    if m:
        total = float(m.group(1).replace(",", "."))
        activos = float(m.group(2).replace(",", "."))
        facetas = {"parametros_totales": {"min": int(total * 1e9)},
                   "parametros_activos": {"min": int(activos * 1e9)}}
        return facetas, _consumir(m, texto)
    m = _RE_PARAMS_B.search(texto)
    if m:
        valor = float(m.group(1).replace(",", "."))
        facetas = {"parametros_totales": {"min": int(valor * 1e9)}}
        return facetas, _consumir(m, texto)
    return None, texto


def analizar(consulta: str) -> dict:
    """Devuelve facetas estructuradas + texto libre + avisos. Sin red ni persistencia."""
    facetas: dict = {}
    avisos: list[str] = []
    texto = str(consulta or "").strip()
    if not texto:
        return {"facetas": facetas, "texto_libre": "", "avisos": avisos}

    # MoE / denso (con negaciones «no MoE», «sin MoE», «ni MoE», «nunca MoE», «no denso»…)
    m = _RE_NEG_MOE.search(texto)
    if m:
        facetas["moe"] = False
        texto = _consumir(m, texto)
    else:
        m = _RE_NEG_DENSO.search(texto)
        if m:
            facetas["moe"] = True
            texto = _consumir(m, texto)
        else:
            m = _RE_MoE.search(texto)
            if m:
                facetas["moe"] = True
                texto = _consumir(m, texto)
            else:
                m = _RE_DENSO.search(texto)
                if m:
                    facetas["moe"] = False
                    texto = _consumir(m, texto)

    # «cabe en este Mac» (con negaciones)
    m = _RE_NEG_CABE.search(texto)
    if m:
        facetas["cabe"] = False
        texto = _consumir(m, texto)
    else:
        m = _RE_CABE.search(texto)
        if m:
            facetas["cabe"] = True
            texto = _consumir(m, texto)

    # Motor (antes que formato/fabricante: «llama.cpp en GGUF», «MLX Audio»)
    motor, texto = _motor_en_texto(texto)
    if motor:
        facetas["motor"] = motor

    # Fabricante (la tabla es la autoridad; un alias desconocido no se inventa)
    fabricante, texto = _fabricante_en_texto(texto)
    if fabricante:
        facetas["fabricante"] = fabricante

    # Formato
    formato, texto = _formato_en_texto(texto)
    if formato:
        facetas["formato"] = formato

    # Modalidad
    modalidad, texto = _modalidad_en_texto(texto)
    if modalidad:
        facetas["modalidad"] = modalidad

    # Cuantización
    cuant, texto = _cuant_en_texto(texto)
    if cuant:
        facetas["cuantizacion"] = cuant

    # Parámetros totales/activos («30B», «30B·A3B»)
    params_facetas, texto = _params_en_texto(texto)
    if params_facetas:
        facetas.update(params_facetas)

    # Tamaño (GB/GiB): dirección primero, y un tamaño pelado no se inventa
    m = _RE_TAMANO_L.search(texto)
    if m:
        v = _normalizar_tamano(m.group(1), m.group(2))
        if v:
            facetas.setdefault("tamano_gib", {"min": None, "max": None})["min"] = v
        texto = _consumir(m, texto)
    else:
        m = _RE_TAMANO_S.search(texto)
        if m:
            v = _normalizar_tamano(m.group(1), m.group(2))
            if v:
                facetas.setdefault("tamano_gib", {"min": None, "max": None})["max"] = v
            texto = _consumir(m, texto)

    # Licencia
    m = _RE_LICENSE.search(texto)
    if m:
        fragmento = m.group(1).strip().lower()
        licencia = _LICENCIAS.get(fragmento)
        if licencia:
            facetas["licencia"] = licencia
            texto = _consumir(m, texto)
        else:
            avisos.append(f"licencia «{fragmento}» no reconocida")

    palabras = texto.lower().split()
    libre = " ".join(p for p in palabras if p not in _STOPWORDS)
    texto_libre = " ".join(libre.split())
    # Términos de dominio sin faceta: aviso explícito, nunca silencio.
    texto_libre_normalizado = " ".join(texto_libre.split())
    for termino in _TERMINOS_DOMINIO_SIN_FACETE:
        if re.search(r"(?<!\w)" + re.escape(termino) + r"(?!\w)", texto_libre_normalizado, re.IGNORECASE):
            avisos.append(f"no reconocido: {termino}")
    return {"facetas": facetas, "texto_libre": texto_libre, "avisos": avisos}


def aplicar_filtro(facetas: dict | None, doc: dict) -> bool:
    """¿El doc cumple todas las facetas? Sin faceta en `facetas` se ignora."""
    if not facetas:
        return True
    if doc is None:
        return False
    for clave, valor in facetas.items():
        if valor is None:
            continue
        if clave == "moe":
            if doc.get("moe") is not valor:
                return False
        elif clave == "cabe":
            if doc.get("cabe") is not valor:
                return False
        elif clave == "tamano_gib":
            tam = doc.get("tamano_gib")
            if not isinstance(tam, (int, float)) or isinstance(tam, bool):
                return False
            if isinstance(valor, dict):
                if valor.get("min") is not None and tam < valor["min"]:
                    return False
                if valor.get("max") is not None and tam > valor["max"]:
                    return False
        elif clave.startswith("parametros_"):
            valor_doc = doc.get(clave)
            if not isinstance(valor_doc, (int, float)) or isinstance(valor_doc, bool):
                return False
            if isinstance(valor, dict):
                if valor.get("min") is not None and valor_doc < valor["min"]:
                    return False
        elif clave == "motor":
            valor_doc = doc.get("motor")
            if not isinstance(valor_doc, str):
                return False
            if valor_doc.lower() != valor.lower() and not valor_doc.lower().startswith(valor.lower() + "-"):
                return False
        else:
            valor_doc = doc.get(clave)
            if valor_doc is None:
                return False
            if isinstance(valor, str):
                if str(valor_doc).lower() != valor.lower():
                    return False
            elif isinstance(valor, list):
                if str(valor_doc).lower() not in [str(v).lower() for v in valor]:
                    return False
    return True


def etiquetas_de(facetas: dict | None) -> list[str]:
    """Etiquetas en español de las facetas (orden estable), para la salida."""
    if not facetas:
        return []
    etiquetas = []
    for clave in ("fabricante", "formato", "cuantizacion", "moe", "modalidad", "motor", "tamano_gib", "licencia", "parametros_totales", "parametros_activos", "cabe"):
        if clave not in facetas:
            continue
        valor = facetas[clave]
        if valor is None:
            continue
        if clave == "fabricante":
            nombre = fabricantes.nombre_de(valor) or valor
            etiquetas.append(f"fabricante {nombre}")
        elif clave == "moe":
            etiquetas.append("MoE" if valor else "denso")
        elif clave == "cabe":
            etiquetas.append("cabe en este Mac" if valor else "no cabe en este Mac")
        elif clave == "tamano_gib":
            if valor.get("min") and valor.get("max"):
                etiquetas.append(f"{cantidades.disco(valor['min'] * cantidades.GIB)}–{cantidades.disco(valor['max'] * cantidades.GIB)}")
            elif valor.get("min"):
                etiquetas.append(f"≥ {cantidades.disco(valor['min'] * cantidades.GIB)}")
            elif valor.get("max"):
                etiquetas.append(f"≤ {cantidades.disco(valor['max'] * cantidades.GIB)}")
        elif clave in ("parametros_totales", "parametros_activos"):
            nombre = "parámetros totales" if clave == "parametros_totales" else "parámetros activos"
            if valor.get("min"):
                etiquetas.append(f"{nombre} ≥ {valor['min']/1e9:.0f} B" if valor["min"] >= 1e9 else f"{nombre} ≥ {valor['min']:.0f}")
        elif clave == "formato":
            etiquetas.append(f"formato {valor.upper()}")
        elif clave == "cuantizacion":
            etiquetas.append(f"cuantización {valor}")
        elif clave == "modalidad":
            etiquetas.append(f"modalidad {valor}")
        elif clave == "motor":
            etiquetas.append(f"motor {valor}")
        elif clave == "licencia":
            etiquetas.append(f"licencia {valor}")
    return etiquetas
