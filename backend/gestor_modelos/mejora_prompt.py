"""Mejora de prompts y traducción automática al inglés para Imagen, Vídeo y Música del Estudio.

Contrato JSON (versión 1). La app envía una línea JSON por stdin con `mejora-prompt --json-stdin`.

Entrada:
  {"version_contrato": 1,
   "operacion": "mejorar" | "traducir_ingles" | "modelo_estado" | "preparar_modelo",
   "modalidad": "imagen" | "video" | "musica"          (obligatoria en «mejorar»; opcional en «traducir_ingles»)
   "texto": "…"                                         (1..4000 caracteres; sin «⟦» ni «⟧»)
   "protegidos": ["…"]                                  (opcional, ≤ 50 términos de 2..120 caracteres: nombres,
                                                         constantes y triggers fijados por la app)
   "variante": 0..9                                     (opcional; 0 = la mejor; otro número = otra propuesta)
   "confirmar_descarga": true | false                   (solo «preparar_modelo»: confirmación del plan de `planificar`)}

Salida (siempre con `version_contrato`, `operacion`, `estado`, `error`):
  estado ∈ {"ok", "en_cache", "sin_cambios", "requiere_carga", "requiere_confirmacion", "descargado",
            "descargado-sin-alta", "sin_modelo", "error"}
  - `texto_original` y `texto_resultado`: la app los muestra en vista previa y guarda el original para deshacer.
  - `protegidos_conservados`: cuántos fragmentos literales (protegidos, etiquetas, triggers, nombres) se devolvieron.
  - `accion_sugerida`: {"accion": "cargar", "ident": …} cuando hace falta cargar un modelo (la app lo hace por
    `modelo`).
  - `plan_descarga`: plan de `planificar` con su huella; la confirmación queda ligada a esa huella.
  - `error`: {"codigo": …, "mensaje": …} con códigos tipados: entrada, ocupado, sin-modelo, salida-no-valida,
    motor, sin-nvme, destino, descarga. Los mensajes son fijos o nuestros: nunca eco del texto recibido.
  - `motivo`: por qué se eligió (o no) un modelo, en «modelo_estado», «preparar_modelo» y «sin_modelo».
  - `modelo`: {"ident", "origen": "cargado" | "instalado" | "descarga"}, o null si no se usó ninguno.

Reglas de texto: se devuelven literales los términos protegidos, las etiquetas `<nombre:…>` (lora, lyco, embedding,
hypernet…), los triggers de las LoRA citadas (de sus metadatos locales), las constantes en mayúsculas y los nombres
propios a mitad de frase, los comodines `{a|b}` y `BREAK`. El peso `(palabra:1.2)` conserva su sintaxis y su contenido
se traduce. Un resultado se acepta solo si cada marcador aparece una vez y en orden; si no, se reintenta una vez y
después se devuelve `salida-no-valida` con el original intacto.

La traducción no cambia nada si el texto ya está en inglés. Un texto sin palabras de ningún idioma y solo ASCII se
toma como inglés (tags como «1girl, red hair»).

La caché responde antes de elegir modelo (la clave no lleva el modelo). Un único proceso a la vez genera: el bloqueo
es un `flock` de fichero, así que dos órdenes simultáneas reciben `ocupado` aunque vengan de procesos distintos.
"""
from __future__ import annotations

import contextlib
from collections import Counter
import json
import os
import re
import urllib.request

from . import mejora_prompt_cache as _cache
from . import mejora_prompt_modelo as _modelo
from . import claves_motor, rutas, util

VERSION_CONTRATO = 1
VERSION_PLANTILLAS = 3
MAX_TEXTO = 4000
MAX_PROTEGIDOS = 50
MIN_PROTEGIDO = 2
MAX_PROTEGIDO = 120
MAX_TRIGGERS = 40
MAX_ENTRADA = 64 * 1024
# `describir_modelo` recibe la ficha completa (README incluido; `descripcion_modelo.MAX_ENTRADA`, 2 MiB) más el sobre JSON:
# solo esa operación puede superar MAX_ENTRADA en stdin; el resto sigue limitado a 64 KiB.
MAX_ENTRADA_DESCRIBIR = 2 * 1024 * 1024 + 64 * 1024
OPERACIONES = ("mejorar", "traducir_ingles", "modelo_estado", "preparar_modelo", "describir_modelo")
MODALIDADES = ("imagen", "video", "musica")
TIMEOUT_GENERAR_S = 120.0
ARCHIVO_BLOQUEO = "mejora-prompt.lock"

_ETIQUETA = re.compile(r"<[A-Za-z][\w-]{0,30}:[^<>\n]{1,200}>")
_NOMBRE_LORA = re.compile(r"<(?:lora|lyco):([^:<>\n]{1,200})", re.IGNORECASE)
_PESO = re.compile(r"(\([^()\n]{1,200}?)(:\s*[-+]?\d+(?:\.\d+)?\))")
_COMODIN = re.compile(r"\{[^{}\n]{1,200}\}")
_BREAK = re.compile(r"\bBREAK\b")
_CONSTANTE = re.compile(r"\b[A-Z][A-Z0-9_]{2,}\b")
_MAYUSCULA = re.compile(r"[A-ZÁÉÍÓÚÑ][\wÁÉÍÓÚÑáéíóúñ'-]*")
_FIN_FRASE = ".!?¡¿\n"
_IDIOMAS_ADMITIDOS = {"en", "es", "fr", "de", "it", "pt"}
_PALABRAS_FUNCION_INGLES = {"the", "and", "for", "with", "from", "this", "that", "are", "was", "were",
                            "has", "have", "had", "you", "your", "its", "his", "her", "a", "an", "of",
                            "to", "in", "on", "at", "by", "or", "as"}
_PREAMBULO = re.compile(
    r"^\s*(?:here(?:'s| is)|sure|translation|translated prompt|improved prompt|enhanced prompt|"
    r"traducci[oó]n|prompt (?:mejorado|traducido|mejorada))[^:\n]{0,40}:\s*", re.IGNORECASE)
_PARES = (('"', '"'), ("'", "'"), ("«", "»"), ("“", "”"))

# Plantillas inspiradas en los enhancers más usados (estructura por capas, sin inventar el sujeto ni el estilo).
_INSTRUCCION_IDIOMA = ("Responde en el mismo idioma que el prompt. Devuelve solo el prompt, sin comillas, "
                       "explicaciones ni encabezados.")
_NOMBRE_IDIOMA = {"es": "español", "en": "inglés", "fr": "francés", "de": "alemán", "it": "italiano",
                  "pt": "portugués"}
_REGLA_MARCADORES = ("Los marcadores con forma ⟦N⟧ no se traducen, no se cambian y no se borran; "
                     "cópialos tal cual en su sitio, una sola vez y en el mismo orden.")
_REGLA_SIN_REPETICIONES = ("Devuelve un prompt breve, natural y sin redundancias; no repitas palabras, "
                           "colores ni etiquetas para rellenar la respuesta.")
PLANTILLAS = {
    "imagen": (
        "Mejora un prompt para generar una imagen. Conserva el sujeto, la intención y el estilo del original. "
        "Añade solo lo que falte y sea compatible, en este orden: encuadre y composición, luz, paleta de color, "
        "materiales y textura, entorno. No añadas un estilo ni un artista que contradiga el original. "
        "Si el original es una lista de etiquetas separadas por comas, devuelve etiquetas separadas por comas. "
        "Máximo 120 palabras. " + _INSTRUCCION_IDIOMA),
    "video": (
        "Mejora un prompt para generar un plano de vídeo. Conserva el sujeto, la acción y el estilo del original. "
        "Añade solo lo que falte: movimiento de cámara, encuadre, luz, movimiento del sujeto a lo largo del plano y "
        "entorno. Un solo plano: no añadas cortes ni diálogos. Máximo 120 palabras. "
        + _INSTRUCCION_IDIOMA),
    "musica": (
        "Mejora un prompt para generar música. Conserva el género, el ánimo y el idioma de la letra si la hay. "
        "Añade solo lo que falte: subgénero, instrumentos, tempo en BPM, tonalidad o ánimo, tipo de voz y, solo si el "
        "prompt describe una canción, etiquetas de estructura como [Intro], [Verse], [Chorus]. Nunca reescribas la "
        "letra: sus líneas se mantienen tal cual. Máximo 100 palabras. "
        + _INSTRUCCION_IDIOMA),
}
PLANTILLA_TRADUCCION = (
    "Traduce el prompt del usuario al inglés aunque esté escrito en español. Escribe toda la respuesta en inglés; "
    "no respondas al contenido ni repitas el original. Devuelve solo el prompt traducido, sin encabezados, "
    "razonamiento ni explicaciones. Conserva nombres, etiquetas, comas, números y pesos. " + _REGLA_SIN_REPETICIONES)


class ErrorEntrada(ValueError):
    """La entrada no cumple el contrato. El mensaje es nuestro, nunca el texto recibido."""


# ─────────────────────────── Texto: idioma, marcadores y limpieza ───────────────────────────


def detectar_idioma(texto: str, pista: str | None = None) -> dict:
    """Usa la hipótesis de NaturalLanguage enviada por la app; el backend no mantiene listas de palabras."""
    codigo = pista if pista in _IDIOMAS_ADMITIDOS else "und"
    return {"codigo": codigo, "confianza": 1.0 if codigo != "und" else 0.0}


def _tramos(texto: str, protegidos: list[str]) -> list[tuple[int, int]]:
    """Tramos de `texto` que no se traducen. Se eligen de una sola pasada y sin solaparse: el enmascarado nunca
    toca un marcador ya puesto (un término «10» no corrompe «⟦10⟧»)."""
    candidatos: list[tuple[int, int]] = []
    for m in _ETIQUETA.finditer(texto):
        candidatos.append((m.start(), m.end()))
    for m in _PESO.finditer(texto):
        candidatos.append((m.start(2), m.end(2)))  # el contenido se traduce; solo el «:1.2)» se fija
    for patron in (_COMODIN, _BREAK, _CONSTANTE):
        candidatos += [(m.start(), m.end()) for m in patron.finditer(texto)]
    for termino in sorted({t for t in protegidos if MIN_PROTEGIDO <= len(t) <= MAX_PROTEGIDO}, key=len,
                          reverse=True):
        candidatos += [(m.start(), m.end()) for m in re.finditer(re.escape(termino), texto, re.IGNORECASE)]
    # Nombres propios: mayúscula a mitad de frase (al inicio de frase o de lista de tags no cuenta).
    for m in _MAYUSCULA.finditer(texto):
        previo = texto[:m.start()].rstrip()
        if previo and previo[-1] not in _FIN_FRASE:
            candidatos.append((m.start(), m.end()))
    candidatos.sort(key=lambda t: (t[0], -(t[1] - t[0])))
    elegidos, fin = [], -1
    for ini, fin_t in candidatos:
        if ini >= fin:
            elegidos.append((ini, fin_t))
            fin = fin_t
    return elegidos


def enmascarar(texto: str, protegidos: list[str]) -> tuple[str, dict[str, str]]:
    """Sustituye lo que no se traduce por marcadores ⟦N⟧, numerados en orden de aparición."""
    mapa: dict[str, str] = {}
    trozos, ultimo = [], 0
    for ini, fin in _tramos(texto, protegidos):
        marcador = f"⟦{len(mapa)}⟧"
        mapa[marcador] = texto[ini:fin]
        trozos.append(texto[ultimo:ini])
        trozos.append(marcador)
        ultimo = fin
    trozos.append(texto[ultimo:])
    return "".join(trozos), mapa


def restaurar(texto: str, mapa: dict[str, str]) -> str | None:
    """Devuelve el texto con los originales. None si un marcador falta, se repite o sale de orden."""
    anterior = -1
    for marcador in mapa:
        if texto.count(marcador) != 1:
            return None
        posicion = texto.index(marcador)
        if posicion < anterior:
            return None
        anterior = posicion
    for marcador, original in mapa.items():
        texto = texto.replace(marcador, original)
    return None if "⟦" in texto or "⟧" in texto else texto


def limpiar_salida(texto: str) -> str:
    """Quita el razonamiento oculto, los bloques de código, los preámbulos y las comillas envolventes."""
    texto = re.sub(r"<think>.*?</think>", "", texto or "", flags=re.DOTALL)
    texto = re.sub(r"<think>.*\Z", "", texto, flags=re.DOTALL).strip()
    texto = re.sub(r"^```[A-Za-z]*\s*|\s*```$", "", texto).strip()
    texto = _PREAMBULO.sub("", texto, count=1).strip()
    for abre, cierra in _PARES:
        if len(texto) >= 2 and texto.startswith(abre) and texto.endswith(cierra):
            texto = texto[len(abre):-len(cierra)].strip()
    return texto


def _longitud_ok(resultado: str, original: str) -> bool:
    return bool(resultado.strip()) and len(resultado) <= max(400, 6 * len(original)) and "⟦" not in resultado


# Ruido típico de un modelo pequeño: marcadores «N/A», encabezados o viñetas en un prompt que debe ser prosa o tags.
_RUIDO_INLINE = re.compile(r"\bN/A\b", re.IGNORECASE)
_RUIDO_LINEA = re.compile(r"^\s*(?:[-*#•]|[^\n]{1,30}:\s*$)", re.MULTILINE)


def _utilizable(op: str, resultado: str, original: str) -> bool:
    """Una mejora debe seguir siendo un prompt y conservar algo del contenido original (la intención)."""
    if _RUIDO_INLINE.search(resultado) or _RUIDO_LINEA.search(resultado):
        return False
    palabras_resultado = re.findall(r"[^\W\d_]+", resultado.lower())
    if not palabras_resultado:
        return False
    ignorar_repeticion = {"the", "and", "of", "with", "in", "on", "at", "by", "from", "to", "a", "an",
                          "el", "la", "de", "que", "y", "en", "un", "una", "con", "los", "las", "por",
                          "para", "del", "al"}
    contenido = [p for p in palabras_resultado if len(p) >= 3 and p not in ignorar_repeticion]
    if contenido:
        cuenta = Counter(contenido)
        mas_repetida = max(cuenta.values())
        if mas_repetida >= 8:
            return False
    if op == "traducir_ingles":
        # Una palabra aislada («the», «red») no demuestra una traducción útil.
        contenido_ingles = [p for p in palabras_resultado if len(p) >= 3 and p not in _PALABRAS_FUNCION_INGLES]
        return (len(contenido_ingles) >= 2 and
                resultado.strip().casefold() != original.strip().casefold())
    palabras = set(re.findall(r"[^\W\d_]{4,}", original.lower()))
    return not palabras or any(p in resultado.lower() for p in palabras)


def _nombres_lora(texto: str) -> list[str]:
    return sorted({m.group(1).strip() for m in _NOMBRE_LORA.finditer(texto) if m.group(1).strip()})


def _palabras_lora_local(nombres: list[str]) -> list[str]:
    """Triggers («trainedWords») de las LoRA citadas, leídos de su ficha local. Sin ficha, no hay ninguno."""
    if not nombres:
        return []
    try:
        from . import generar
        inventario = generar.recursos()
    except Exception:  # noqa: BLE001 — sin inventario, la app debe pasar los triggers en «protegidos»
        return []
    buscados = {n.lower() for n in nombres}
    salida: list[str] = []
    for recurso in inventario if isinstance(inventario, list) else []:
        if not isinstance(recurso, dict):
            continue
        nombre_archivo = os.path.splitext(str(recurso.get("archivo") or ""))[0].lower()
        if {str(recurso.get("nombre") or "").lower(), nombre_archivo} & buscados:
            salida += [p for p in recurso.get("palabras") or [] if isinstance(p, str)]
    return salida[:MAX_TRIGGERS]


# ─────────────────────────── Motor ───────────────────────────


class MotorServicio:
    """Un modelo que ya sirve `/v1/chat/completions` en loopback. Sin proxy ni red externa."""

    def __init__(self, ident: str, puerto: int, *, timeout: float = TIMEOUT_GENERAR_S):
        self.ident = ident
        self.puerto = int(puerto)
        self.timeout = timeout

    def chat(self, mensajes: list[dict], *, max_tokens: int, temperatura: float) -> str:
        cuerpo = {"model": self.ident, "messages": mensajes, "max_tokens": max_tokens,
                  "temperature": temperatura, "frequency_penalty": 0.5, "repetition_penalty": 1.15,
                  "stream": False,
                  "chat_template_kwargs": {"enable_thinking": False}}
        peticion = urllib.request.Request(f"http://127.0.0.1:{self.puerto}/v1/chat/completions",
                                          data=json.dumps(cuerpo).encode("utf-8"), method="POST",
                                          headers={"Content-Type": "application/json"})
        with claves_motor.abrir(peticion, self.timeout) as r:
            datos = json.loads(r.read())
        return str(datos["choices"][0]["message"]["content"])


# ─────────────────────────── Operaciones ───────────────────────────


def _resultado(operacion: str, estado: str, **campos) -> dict:
    base = {"version_contrato": VERSION_CONTRATO, "operacion": operacion, "estado": estado,
            "modalidad": None, "idioma_detectado": None, "texto_original": None, "texto_resultado": None,
            "modelo": None, "protegidos_conservados": 0, "cache": {"acierto": False},
            "accion_sugerida": None, "plan_descarga": None, "error": None}
    base.update(campos)
    return base


def _error(operacion: str, codigo: str, mensaje: str, **campos) -> dict:
    return _resultado(operacion, "error", error={"codigo": codigo, "mensaje": mensaje}, **campos)


def validar(entrada) -> dict:
    """Valida el contrato. Lanza ErrorEntrada con un mensaje propio (nunca con el texto recibido)."""
    if not isinstance(entrada, dict):
        raise ErrorEntrada("la entrada debe ser un objeto JSON")
    version = entrada.get("version_contrato", VERSION_CONTRATO)
    if isinstance(version, bool) or version != VERSION_CONTRATO:
        raise ErrorEntrada("versión de contrato no admitida")
    op = entrada.get("operacion")
    if op not in OPERACIONES:
        raise ErrorEntrada("operación no admitida")
    limpio = {"operacion": op, "modalidad": entrada.get("modalidad"), "texto": "", "protegidos": [],
              "variante": 0, "confirmar": entrada.get("confirmar_descarga") is True}
    if op in ("mejorar", "traducir_ingles"):
        texto = entrada.get("texto")
        if not isinstance(texto, str) or not texto.strip():
            raise ErrorEntrada("falta el texto")
        if len(texto) > MAX_TEXTO:
            raise ErrorEntrada(f"el texto supera los {MAX_TEXTO} caracteres")
        if "⟦" in texto or "⟧" in texto:
            raise ErrorEntrada("el texto no puede contener «⟦» ni «⟧»")
        limpio["texto"] = texto
        idioma = entrada.get("idioma")
        if idioma is not None and (not isinstance(idioma, str) or idioma not in _IDIOMAS_ADMITIDOS):
            raise ErrorEntrada("«idioma» solo admite un código reconocido")
        limpio["idioma"] = idioma
    if op == "mejorar" and limpio["modalidad"] not in MODALIDADES:
        raise ErrorEntrada("«mejorar» necesita una modalidad: imagen, video o musica")
    if limpio["modalidad"] is not None and limpio["modalidad"] not in MODALIDADES:
        raise ErrorEntrada("modalidad no admitida")
    protegidos = entrada.get("protegidos") or []
    if not isinstance(protegidos, list) or len(protegidos) > MAX_PROTEGIDOS:
        raise ErrorEntrada(f"«protegidos» debe ser una lista de hasta {MAX_PROTEGIDOS} términos")
    for t in protegidos:
        if not isinstance(t, str) or not (MIN_PROTEGIDO <= len(t) <= MAX_PROTEGIDO):
            raise ErrorEntrada(f"cada término protegido tiene de {MIN_PROTEGIDO} a {MAX_PROTEGIDO} caracteres")
    limpio["protegidos"] = list(protegidos)
    variante = entrada.get("variante", 0)
    if not isinstance(variante, int) or isinstance(variante, bool) or not 0 <= variante <= 9:
        raise ErrorEntrada("la variante debe ser un entero de 0 a 9")
    limpio["variante"] = variante
    return limpio


def _generar(op: str, modalidad: str | None, enmascarado: str, motor, *, variante: int,
             reintento: bool, idioma_codigo: str = "und") -> str:
    sistema = PLANTILLA_TRADUCCION if op == "traducir_ingles" else PLANTILLAS[modalidad]
    if op == "mejorar" and (nombre := _NOMBRE_IDIOMA.get(idioma_codigo)):
        sistema += f" El prompt original está en {nombre}. Escribe todo el resultado en {nombre}; " \
                   "no mezcles palabras de otros idiomas."
    tiene_marcadores = "⟦" in enmascarado
    if tiene_marcadores:
        sistema += " " + _REGLA_MARCADORES
    sistema += " " + _REGLA_SIN_REPETICIONES
    if reintento and tiene_marcadores:
        sistema += " Revisa la respuesta: todos los marcadores ⟦N⟧ deben aparecer una sola vez, como en el original."
    if reintento:
        sistema += " La respuesta anterior no fue válida; escribe una única versión concisa y distinta, sin bucles ni repeticiones."
    mensajes = [{"role": "system", "content": sistema},
                {"role": "user", "content": enmascarado}]
    max_tokens = min(768, len(enmascarado) // 2 + 128)
    temperatura = 0.2 if op == "traducir_ingles" else (0.35 if variante == 0 else 0.3 + 0.07 * variante)
    return motor.chat(mensajes, max_tokens=max_tokens, temperatura=temperatura)


def _generar_texto(e: dict, motor, *, idioma: dict, protegidos: list[str], ident: str, origen: str,
                   al_progreso=None) -> dict:
    op, modalidad, original = e["operacion"], e["modalidad"], e["texto"]
    enmascarado, mapa = enmascarar(original, protegidos)
    resultado = None
    for reintento in (False, True):
        if al_progreso:
            al_progreso("traduciendo" if op == "traducir_ingles" else "generando")
        salida = limpiar_salida(_generar(op, modalidad, enmascarado, motor,
                                         variante=e["variante"], reintento=reintento,
                                         idioma_codigo=idioma.get("codigo", "und")))
        restaurado = restaurar(salida, mapa)
        if restaurado is not None and _longitud_ok(restaurado, original) and _utilizable(op, restaurado, original):
            resultado = restaurado
            break
    modelo = {"ident": ident, "origen": origen}
    if resultado is None:
        return _error(op, "salida-no-valida",
                      "el modelo no devolvió el texto con sus marcadores intactos; el original no se ha tocado",
                      modalidad=modalidad, idioma_detectado=idioma, texto_original=original, modelo=modelo)
    return _resultado(op, "ok", modalidad=modalidad, idioma_detectado=idioma, texto_original=original,
                      texto_resultado=resultado, modelo=modelo, protegidos_conservados=len(mapa))


def _clave_cache(e: dict, idioma: dict, protegidos: list[str]) -> str:
    """Sin modelo: la respuesta ya producida vale para cualquier modelo que la pida (el modelo queda como metadato)."""
    return _cache.clave({"op": e["operacion"], "mod": e["modalidad"], "texto": e["texto"],
                         "idioma": e.get("idioma"),
                         "plantillas": VERSION_PLANTILLAS, "protegidos": sorted(protegidos),
                         "variante": e["variante"]})


@contextlib.contextmanager
def _bloqueo_proceso(ruta: str | None = None):
    """Exclusión entre procesos e hilos. Yield False si otro proceso ya genera."""
    ruta = ruta or rutas.estado(ARCHIVO_BLOQUEO)
    with util.cerrojo(ruta, no_bloqueante=True) as cerrojo:
        yield cerrojo.adquirido


def operar(entrada, *, motor=None, catalogo: dict | None = None, vivos: list | None = None,
           libre_gib: float | None = None, ram_gib: float | None = None, cache=None,
           ruta_estado: str | None = None, ruta_bloqueo: str | None = None, descargar=None, dar_alta=None,
           palabras_lora=None, al_progreso=None) -> dict:
    """Punto de entrada del contrato. Las dependencias se inyectan en las pruebas; en producción se resuelven aquí.
    Con `motor` inyectado (pruebas) no hay caché ni catálogo: el motor se trata como ya cargado."""
    try:
        e = validar(entrada)
    except ErrorEntrada as ex:
        op = entrada.get("operacion") if isinstance(entrada, dict) else None
        return _error(op if op in OPERACIONES else "desconocida", "entrada", str(ex))
    op = e["operacion"]
    if op == "describir_modelo":
        from . import descripcion_modelo
        return descripcion_modelo.operar(entrada)
    if op in ("modelo_estado", "preparar_modelo"):
        if op == "modelo_estado":
            return _operar_modelo(op, e, catalogo=catalogo, vivos=vivos, libre_gib=libre_gib, ram_gib=ram_gib,
                                  ruta_estado=ruta_estado, descargar=descargar, dar_alta=dar_alta,
                                  al_progreso=al_progreso)
        with _bloqueo_proceso(ruta_bloqueo) as libre:
            if not libre:
                return _error(op, "ocupado", "ya hay una preparación del modelo en curso")
            return _operar_modelo(op, e, catalogo=catalogo, vivos=vivos, libre_gib=libre_gib, ram_gib=ram_gib,
                                  ruta_estado=ruta_estado, descargar=descargar, dar_alta=dar_alta,
                                  al_progreso=al_progreso)
    idioma = detectar_idioma(e["texto"], e.get("idioma"))
    if op == "traducir_ingles" and idioma["codigo"] == "en":
        return _resultado(op, "sin_cambios", modalidad=e["modalidad"], idioma_detectado=idioma,
                          texto_original=e["texto"], texto_resultado=e["texto"])
    nombres = _nombres_lora(e["texto"])
    triggers = (palabras_lora or _palabras_lora_local)(nombres) if nombres else []
    protegidos = list(dict.fromkeys(e["protegidos"] + [t for t in triggers if isinstance(t, str)
                                                         and MIN_PROTEGIDO <= len(t) <= MAX_PROTEGIDO]))
    if cache is None and motor is None:
        cache = _cache.CacheMejoras()
    clave = _clave_cache(e, idioma, protegidos)
    if cache is not None:
        previo = cache.leer(clave)
        if previo is not None:
            return {**previo, "estado": "en_cache", "cache": {"acierto": True}}
    with _bloqueo_proceso(ruta_bloqueo) as libre:
        if not libre:
            return _error(op, "ocupado", "ya hay una mejora o traducción en curso; espera a que termine",
                          modalidad=e["modalidad"])
        if motor is not None:
            ident, origen = getattr(motor, "ident", "inyectado"), "cargado"
        else:
            cat = catalogo if catalogo is not None else _catalogo()
            plan = _modelo.elegir(operacion=op, catalogo=cat,
                                  vivos=vivos if vivos is not None else _modelo.vivos_locales(cat),
                                  libre_gib=libre_gib if libre_gib is not None else _modelo.libre_gib_actual(),
                                  ram_gib=ram_gib if ram_gib is not None else _ram())
            if plan["ocupado"]:
                return _error(op, "ocupado", plan["motivo"], modalidad=e["modalidad"])
            if plan["requiere_carga"]:
                return _resultado(op, "requiere_carga", modalidad=e["modalidad"], idioma_detectado=idioma,
                                  texto_original=e["texto"], accion_sugerida=plan["accion_sugerida"])
            if plan["origen"] is None:
                return _resultado(op, "sin_modelo", modalidad=e["modalidad"], idioma_detectado=idioma,
                                  texto_original=e["texto"], plan_descarga=plan["plan_descarga"],
                                  motivo=plan["motivo"],
                                  error={"codigo": "sin-modelo", "mensaje": plan["motivo"]})
            # Revalidación justo antes de enviar: el chat puede haber empezado a responder desde la selección.
            if not _modelo.esta_ocioso(plan["ident"], cat):
                return _error(op, "ocupado", "el modelo está respondiendo al chat; reintenta cuando termine",
                              modalidad=e["modalidad"])
            ident, origen = plan["ident"], plan["origen"]
            motor = MotorServicio(ident, plan["puerto"])
        try:
            resultado = _generar_texto(e, motor, idioma=idioma, protegidos=protegidos, ident=ident, origen=origen,
                                       al_progreso=al_progreso)
        except (OSError, ValueError, KeyError, IndexError, TypeError):
            # El texto del fallo puede traer rutas o cabeceras del servidor: se devuelve un mensaje fijo.
            return _error(op, "motor", "el modelo pequeño no respondió correctamente; reintenta",
                          modalidad=e["modalidad"], texto_original=e["texto"])
    if resultado["estado"] == "ok" and cache is not None:
        cache.guardar(clave, {k: v for k, v in resultado.items() if k not in ("estado", "cache")})
    if al_progreso:
        al_progreso("completado")
    return resultado


def _operar_modelo(op: str, e: dict, *, catalogo, vivos, libre_gib, ram_gib, ruta_estado, descargar, dar_alta,
                   al_progreso=None):
    cat = catalogo if catalogo is not None else _catalogo()
    plan = _modelo.elegir(operacion="mejorar", catalogo=cat,
                          vivos=vivos if vivos is not None else _modelo.vivos_locales(cat),
                          libre_gib=libre_gib if libre_gib is not None else _modelo.libre_gib_actual(),
                          ram_gib=ram_gib if ram_gib is not None else _ram())
    modelo = {"ident": plan["ident"], "origen": plan["origen"]} if plan["origen"] else None
    if op == "modelo_estado":
        return _resultado(op, "ok", modelo=modelo, accion_sugerida=plan["accion_sugerida"],
                          plan_descarga=plan["plan_descarga"], motivo=plan["motivo"])
    if plan.get("ocupado"):
        return _error(op, "ocupado", plan["motivo"], motivo=plan["motivo"])
    if plan["origen"] is not None:
        return _resultado(op, "ok", modelo=modelo, accion_sugerida=plan["accion_sugerida"], motivo=plan["motivo"])
    if plan["plan_descarga"] is None:
        return _resultado(op, "sin_modelo", motivo=plan["motivo"],
                          error={"codigo": "sin-modelo", "mensaje": plan["motivo"]})
    p = plan["plan_descarga"]
    confirmado = e["confirmar"] or _modelo.confirmado_para(p, _modelo.leer_estado(ruta_estado))
    res = _modelo.descargar_b2(p, confirmado=confirmado, descargar=descargar, dar_alta=dar_alta,
                               ruta_estado=ruta_estado, al_progreso=al_progreso)
    if res["estado"] == "requiere_confirmacion":
        return _resultado(op, "requiere_confirmacion", plan_descarga=p, motivo=plan["motivo"])
    if res["estado"] == "error":
        return _resultado(op, "error", plan_descarga=p, error=res["error"])
    accion = {"accion": "cargar", "ident": p["ident"]} if res["estado"] == "descargado" else None
    return _resultado(op, res["estado"], plan_descarga=p, accion_sugerida=accion,
                      modelo={"ident": p["ident"], "origen": "descarga"}, motivo=plan["motivo"])


def _catalogo() -> dict:
    from . import estado as _estado
    return _estado.catalogo()


def _ram() -> float:
    try:
        from . import hardware
        return float(hardware.perfil().get("ram_gib") or 0)
    except Exception:  # noqa: BLE001 — sin perfil se asume que no alcanza para el plan que exige RAM
        return 0.0
