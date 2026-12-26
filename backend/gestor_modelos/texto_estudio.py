"""Generación de texto con los LLM locales instalados.

Contrato JSON (versión 1). La app envía una línea JSON por stdin con `texto-estudio --json-stdin`.

Entrada:
  {"version_contrato": 1, "accion": "estado"}
  {"version_contrato": 1, "accion": "encender", "modelo": "<ident>",
   "si_cabe": true}   (opcional: solo si cabe ahora mismo, sin apagar ningún otro modelo ni esperar a nadie)
  {"version_contrato": 1, "accion": "generar", "modelo": "<ident>", "prompt": "…",
   "sistema": "…"                                    (opcional),
   "parametros": {"temperatura": 0.7, "top_p": 0.95, "max_tokens": 512},   (opcional)
   "solo_encendido": true}   (opcional: usa el modelo solo si ya está encendido y no atiende a nadie)

Salida (siempre con `version_contrato`, `accion`, `estado`, `modelos`, `parametros`, `texto`, `modelo`,
`metricas` y `error`):
  - `modelos`: LLM de texto instalados en este Mac, con su motor, puerto, si están cargados, peticiones en vuelo,
    visión, contexto y tamaño de pesos. Con `estado` solo se consulta `/health` en loopback: no carga ni descarga nada.
  - `estado`: "ok" o "error". Los errores llevan un código fijo (`entrada`, `contenido`, `sin-modelo`,
    `ocupado`, `salida-vacia`, `motor`) y un mensaje propio: nunca se hace eco del texto recibido ni de rutas.
  - `accion: encender`: deja cargado el modelo, por el mismo camino que cuando lo pide un harness. Si no puede,
    `sin-modelo` con la causa (no cabe, espera a otro…). Con `si_cabe`, lo que Brida adelanta por su cuenta: se mide en el
    momento y, si haría falta apagar o esperar algo, sale `sin-modelo` sin tocar nada.
  - `accion: generar`: enciende el modelo si hace falta, habla con `/v1/chat/completions` en loopback y devuelve el texto literal (sin el bloque `<think>…</think>` inicial) listo
    para copiar. Si el modelo está respondiendo, la petición espera su turno en un programa libre; sin ninguno, `ocupado`.
    Con `solo_encendido`, lo que Brida hace por su cuenta no enciende nada ni se pone a la cola: sale `sin-modelo` u
    `ocupado` en el acto.
    No sustituye al Asistente: es la generación directa del Estudio.

Límites de tamaño: `MAX_ENTRADA` (64 KiB del cuerpo JSON crudo) lo aplica el despacho
(`app_api_frontera.py`, orden `texto-estudio --json-stdin`, con `_leer_json_limitado`), no este módulo. Al llamar
a `validar` sin pasar por el despacho se comprueban los límites de contenido: `MAX_PROMPT` (32 000
caracteres de prompt) y `MAX_SISTEMA` (16 000 de instrucción de sistema).
"""
from __future__ import annotations

import json
import os
import re
import time
import urllib.request

from . import claves_motor, estado as _estado, idioma

VERSION_CONTRATO = 1
MAX_ENTRADA = 64 * 1024
MAX_PROMPT = 32000
MAX_SISTEMA = 16000
TIMEOUT_GENERAR_S = 300.0   # 4096 tokens en un modelo lento, y lo que espere detrás de otra respuesta

# Motores del catálogo que sirven modelos de texto (LLM). Lista cerrada y explícita.
MOTORES_TEXTO = frozenset({
    "omlx", "mtplx", "mlx-serve", "llamacpp", "llamacpp-prism", "qwegn", "strata", "splash", "rapid-mlx",
    "sushi", "uzu", "atomic", "ollama", "megakernel", "nanoattention", "mlx-vlm", "vllm-mlx",
})
ACCIONES = ("estado", "encender", "generar")
CAMPOS_ESTADO = frozenset({"version_contrato", "accion"})
CAMPOS_ENCENDER = frozenset({"version_contrato", "accion", "modelo", "si_cabe"})
CAMPOS_GENERAR = frozenset({"version_contrato", "accion", "modelo", "prompt", "sistema", "parametros", "solo_encendido"})
PARAMETROS = {
    "temperatura": {"min": 0.0, "max": 2.0, "defecto": 0.7, "paso": 0.1, "tipo": "real"},
    "top_p": {"min": 0.0, "max": 1.0, "defecto": 0.95, "paso": 0.05, "tipo": "real"},
    "max_tokens": {"min": 1, "max": 4096, "defecto": 512, "paso": 1, "tipo": "entero"},
}


class ErrorEntrada(ValueError):
    """La entrada no cumple el contrato. El mensaje es nuestro, nunca el texto recibido."""


def reglas_parametros() -> dict:
    """Reglas de los parámetros básicos que la app usa para sus controles y validaciones."""
    return {k: dict(v) for k, v in PARAMETROS.items()}


def _resultado(accion, estado: str, **campos) -> dict:
    base = {"version_contrato": VERSION_CONTRATO, "accion": accion, "estado": estado, "modelos": [],
            "parametros": reglas_parametros(), "texto": None, "modelo": None, "metricas": None, "error": None}
    base.update(campos)
    return base


def _error(accion, codigo: str, mensaje: str, **campos) -> dict:
    return _resultado(accion, "error", error={"codigo": codigo, "mensaje": mensaje}, **campos)


# ─────────────────────────── Modelos locales de texto ───────────────────────────


def _motores_de(spec: dict) -> list[str]:
    """Motores declarados por una ficha del catálogo, sin repetir y en orden."""
    motores: list[str] = []
    principal = spec.get("motor")
    if isinstance(principal, str) and principal:
        motores.append(principal)
    otros = spec.get("motores")
    if isinstance(otros, dict):
        otros = list(otros.keys())
    if isinstance(otros, list):
        for m in otros:
            if isinstance(m, str) and m and m not in motores:
                motores.append(m)
    return motores


def _es_texto(spec: dict) -> bool:
    return any(m in MOTORES_TEXTO for m in _motores_de(spec))


def _pesos_en_disco(spec: dict) -> bool:
    """Si los pesos que carga su motor están enteros en este Mac."""
    from . import actualizaciones
    return actualizaciones.pesos_en_disco(spec) == "correcto"


def _pesos_gib(spec: dict) -> float | None:
    v = spec.get("pesos_gib")
    return float(v) if isinstance(v, (int, float)) and not isinstance(v, bool) else None


def _contexto(spec: dict) -> int | None:
    v = spec.get("contexto")
    if isinstance(v, int) and not isinstance(v, bool) and v > 0:
        return v
    return None


def _puerto(spec: dict) -> int | None:
    if not spec.get("propio"):
        return None
    v = spec.get("puerto")
    return int(v) if isinstance(v, int) and not isinstance(v, bool) and 0 < v < 65536 else None


def sin_mirar(_ident: str, _spec: dict) -> dict:
    """Para quien solo necesita saber qué hay instalado: ningún modelo se da por cargado y no se pregunta a nadie."""
    return {"cargado": False, "puerto": None, "en_vuelo": 0}


def listar_modelos(catalogo: dict | None = None, servido=None) -> list[dict]:
    """LLM de texto instalados en este Mac, con su estado de servicio. Solo lectura. `servido(ident, spec)` dice dónde
    contesta cada uno; por omisión, `carga.servido`."""
    cat = catalogo if catalogo is not None else _estado.catalogo()
    if servido is None:
        from . import carga
        instancias = carga.salud_instancias()
        servido = lambda ident, spec: carga.servido(ident, spec, instancias)  # noqa: E731
    filas = []
    for ident in sorted(cat or {}):
        spec = cat.get(ident)
        if not isinstance(spec, dict) or not _es_texto(spec) or not _pesos_en_disco(spec):
            continue
        motores = _motores_de(spec)
        ahora = servido(ident, spec)
        filas.append({
            "ident": ident,
            "nombre": str(spec.get("nombre") or ident)[:120],
            "motor": motores[0] if motores else "",
            "motores": motores,
            "puerto": ahora["puerto"] or _puerto(spec),
            "cargado": ahora["cargado"],
            "en_vuelo": ahora["en_vuelo"],
            "instalado": True,
            "vision": bool(spec.get("vision")),
            "contexto": _contexto(spec),
            "pesos_gib": _pesos_gib(spec),
        })
    return filas


# ─────────────────────────── Validación ───────────────────────────


def _numero(valor, nombre: str, minimo: float, maximo: float) -> float:
    if isinstance(valor, bool) or not isinstance(valor, (int, float)):
        raise ErrorEntrada(f"«{nombre}» debe ser un número")
    vuelta = float(valor)
    if not (minimo <= vuelta <= maximo):
        raise ErrorEntrada(f"«{nombre}» debe estar entre {minimo} y {maximo}")
    return vuelta


def validar(entrada) -> dict:
    """Valida el contrato. Lanza ErrorEntrada con un mensaje propio."""
    if not isinstance(entrada, dict):
        raise ErrorEntrada("la entrada debe ser un objeto JSON")
    version = entrada.get("version_contrato", VERSION_CONTRATO)
    if isinstance(version, bool) or version != VERSION_CONTRATO:
        raise ErrorEntrada("versión de contrato no admitida")
    accion = entrada.get("accion")
    if accion not in ACCIONES:
        raise ErrorEntrada("acción no admitida: estado, encender o generar")
    permitidos = {"estado": CAMPOS_ESTADO, "encender": CAMPOS_ENCENDER, "generar": CAMPOS_GENERAR}[accion]
    if set(entrada) - permitidos:
        raise ErrorEntrada("la entrada tiene campos desconocidos")
    limpio = {"accion": accion}
    if accion == "estado":
        return limpio
    modelo = entrada.get("modelo")
    if not isinstance(modelo, str) or not modelo.strip() or len(modelo) > 200:
        raise ErrorEntrada("falta el modelo local")
    if accion == "encender":
        si_cabe = entrada.get("si_cabe", False)
        if not isinstance(si_cabe, bool):
            raise ErrorEntrada("«si_cabe» debe ser verdadero o falso")
        return {**limpio, "modelo": modelo.strip(), "si_cabe": si_cabe}
    prompt = entrada.get("prompt")
    if not isinstance(prompt, str) or not prompt.strip():
        raise ErrorEntrada("falta el prompt")
    if len(prompt) > MAX_PROMPT:
        raise ErrorEntrada(f"el prompt supera los {MAX_PROMPT} caracteres")
    sistema = entrada.get("sistema")
    if sistema is not None:
        if not isinstance(sistema, str):
            raise ErrorEntrada("«sistema» debe ser texto")
        if len(sistema) > MAX_SISTEMA:
            raise ErrorEntrada(f"el texto de sistema supera los {MAX_SISTEMA} caracteres")
    crudos = entrada.get("parametros")
    if crudos is None:
        crudos = {}
    if not isinstance(crudos, dict):
        raise ErrorEntrada("«parametros» debe ser un objeto")
    if set(crudos) - set(PARAMETROS):
        raise ErrorEntrada("«parametros» tiene claves desconocidas")
    temperatura = _numero(crudos.get("temperatura", PARAMETROS["temperatura"]["defecto"]),
                          "temperatura", 0.0, 2.0)
    top_p = _numero(crudos.get("top_p", PARAMETROS["top_p"]["defecto"]), "top_p", 0.0, 1.0)
    max_tokens = crudos.get("max_tokens", PARAMETROS["max_tokens"]["defecto"])
    if isinstance(max_tokens, bool) or not isinstance(max_tokens, int) or not 1 <= max_tokens <= 4096:
        raise ErrorEntrada("«max_tokens» debe ser un entero de 1 a 4096")
    solo_encendido = entrada.get("solo_encendido", False)
    if not isinstance(solo_encendido, bool):
        raise ErrorEntrada("«solo_encendido» debe ser verdadero o falso")
    limpio.update(modelo=modelo.strip(), prompt=prompt, sistema=(sistema or ""), solo_encendido=solo_encendido,
                  parametros={"temperatura": temperatura, "top_p": top_p, "max_tokens": max_tokens})
    return limpio


# ─────────────────────────── Motor ───────────────────────────


def _post_por_omision(url: str, cuerpo: dict, timeout: float) -> dict:
    peticion = urllib.request.Request(url, data=json.dumps(cuerpo).encode("utf-8"), method="POST",
                                      headers={"Content-Type": "application/json"})
    with claves_motor.abrir(peticion, timeout) as r:
        return json.loads(r.read())


def _sin_razonamiento(texto: str) -> str:
    """Quita el bloque <think>…</think> inicial (o abierto sin cerrar) y los espacios de los extremos."""
    limpio = re.sub(r"<think>.*?</think>", "", texto or "", flags=re.DOTALL)
    limpio = re.sub(r"^\s*<think>.*\Z", "", limpio, flags=re.DOTALL)
    return limpio.strip()


def _fila(ident: str, catalogo, servido) -> tuple[dict | None, list[dict]]:
    filas = listar_modelos(catalogo, servido)
    return next((f for f in filas if f["ident"] == ident), None), filas


def _cabe_sin_tocar_nada(ident: str, medir) -> bool:
    """Si arrancaría ya en el sitio que hay libre. Lo que no se pueda medir cuenta como que no."""
    d = medir(ident)
    return d.get("cabe_ahora") is True and d.get("puede_cargar") is True and not d.get("apagar") and not d.get("bloqueos")


def _encendido(accion: str, ident: str, *, catalogo, servido, encender, medir=None) -> tuple[dict | None, list[dict], dict | None]:
    """La fila del modelo ya cargado, la lista de modelos y, si no se pudo encender, el error con su causa. Con `medir`, solo se
    enciende si cabe sin apagar nada."""
    fila, filas = _fila(ident, catalogo, servido)
    if fila is None:
        return None, filas, _error(accion, "sin-modelo", idioma.texto("texto_no_instalado"), modelos=filas)
    if fila["cargado"]:
        return fila, filas, None
    if medir and not _cabe_sin_tocar_nada(ident, medir):
        return None, filas, _error(accion, "sin-modelo", idioma.texto("texto_apagado"), modelos=filas)
    r = encender(ident, fila["nombre"])
    fila, filas = _fila(ident, catalogo, servido)
    if fila and fila["cargado"]:
        return fila, filas, None
    causa = (r.get("error") or {}).get("mensaje") or idioma.texto("texto_no_encendio", nombre=(fila or {}).get("nombre") or ident)
    return None, filas, _error(accion, "sin-modelo", causa, modelos=filas)


def _operar_generar(e: dict, *, catalogo, servido, pedir, encender, programa) -> dict:
    from . import generar as _generar

    try:
        rechazo = _generar.comprobar_contenido([e["prompt"], e["sistema"]], [])
    except Exception:  # noqa: BLE001 — sin comprobación no se genera: falla cerrado
        return _error("generar", "entrada", "no se pudo comprobar el contenido de la petición")
    if rechazo:
        return _error("generar", "contenido", "la petición no cumple las reglas de contenido del Estudio")
    if e["solo_encendido"]:
        fila, filas = _fila(e["modelo"], catalogo, servido)
        if fila is None or not fila["cargado"]:
            return _error("generar", "sin-modelo", idioma.texto("texto_apagado"), modelos=filas)
        if fila["en_vuelo"] > 0:
            return _error("generar", "ocupado", idioma.texto("texto_ocupado"), modelos=filas)
    else:
        fila, filas, fallo = _encendido("generar", e["modelo"], catalogo=catalogo, servido=servido, encender=encender)
        if fallo:
            return fallo
    puerto = fila["puerto"]
    spec = (catalogo if catalogo is not None else _estado.catalogo()).get(fila["ident"]) or {}
    if fila["en_vuelo"] > 0 and puerto == _puerto(spec):
        # Su servidor ya responde a alguien: un programa libre pone la petición en su cola en vez de amontonarla en el motor.
        puerto = programa()
        if not puerto:
            return _error("generar", "ocupado", idioma.texto("texto_ocupado"), modelos=filas)
    mensajes = []
    if e["sistema"].strip():
        mensajes.append({"role": "system", "content": e["sistema"]})
    mensajes.append({"role": "user", "content": e["prompt"]})
    cuerpo = {"model": fila["ident"], "messages": mensajes, "max_tokens": e["parametros"]["max_tokens"],
              "temperature": e["parametros"]["temperatura"], "top_p": e["parametros"]["top_p"],
              "stream": False, "chat_template_kwargs": {"enable_thinking": False}}
    url = f"http://127.0.0.1:{puerto}/v1/chat/completions"
    inicio = time.monotonic()
    try:
        respuesta = (pedir or _post_por_omision)(url, cuerpo, TIMEOUT_GENERAR_S)
    except Exception:  # noqa: BLE001 — el fallo del motor puede traer rutas o cabeceras: mensaje fijo
        return _error("generar", "motor", "el motor local no respondió correctamente; reintenta", modelos=filas)
    duracion = round(time.monotonic() - inicio, 2)
    try:
        eleccion = respuesta["choices"][0]
        contenido = eleccion["message"]["content"]
    except (KeyError, IndexError, TypeError):
        return _error("generar", "motor", "el motor local no respondió correctamente; reintenta", modelos=filas)
    if not isinstance(contenido, str):
        return _error("generar", "motor", "el motor local no respondió correctamente; reintenta", modelos=filas)
    texto = _sin_razonamiento(contenido)
    if not texto:
        return _error("generar", "salida-vacia", "el modelo no devolvió texto; prueba con otro prompt u otros parámetros",
                      modelos=filas)
    uso = respuesta.get("usage") if isinstance(respuesta, dict) else None
    tokens = uso.get("completion_tokens") if isinstance(uso, dict) else None
    if isinstance(tokens, bool) or not isinstance(tokens, int) or tokens < 0:
        tokens = None
    return _resultado("generar", "ok", modelos=filas, texto=texto,
                      modelo={"ident": fila["ident"], "puerto": fila["puerto"], "motor": fila["motor"]},
                      metricas={"caracteres": len(texto), "palabras": len(texto.split()),
                                "tokens_salida": tokens, "duracion_s": duracion})


def operar(entrada, *, catalogo: dict | None = None, servido=None, pedir=None, encender=None, programa=None,
           medir=None) -> dict:
    """Punto de entrada del contrato. Las dependencias se inyectan en las pruebas."""
    from . import carga
    encender = encender or carga.encender_al_usar
    accion = entrada.get("accion") if isinstance(entrada, dict) else None
    if accion not in ACCIONES:
        accion = None
    try:
        e = validar(entrada)
    except ErrorEntrada as ex:
        return _error(accion, "entrada", str(ex), modelos=listar_modelos(catalogo, servido) if accion == "generar" else [])
    if e["accion"] == "estado":
        return _resultado("estado", "ok", modelos=listar_modelos(catalogo, servido))
    if e["accion"] == "encender":
        _, filas, fallo = _encendido("encender", e["modelo"], catalogo=catalogo, servido=servido, encender=encender,
                                     medir=(medir or carga.diagnostico) if e["si_cabe"] else None)
        return fallo or _resultado("encender", "ok", modelos=filas)
    return _operar_generar(e, catalogo=catalogo, servido=servido, pedir=pedir, encender=encender,
                           programa=programa or carga.programa_libre)
