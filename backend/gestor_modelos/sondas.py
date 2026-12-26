"""Contratos de la app para prever memoria, sondear y probar. Son aditivos y van en el bloque único de modelos-control.

- `prever-memoria --json-stdin` («Antes de cargar»): la guardia de memoria evaluada para varios contextos. La
  calcula `mcode-servidor --prever` con las MISMAS funciones que una carga real; aquí no se estima nada.
- `sondear --json-stdin`: comprueba `tool_calls`, cómo sale el razonamiento y la respuesta estructurada, con prompts
  fijos y cortos. Usa el modelo si ya está cargado. Si no, solo con `"cargar": true`: lo carga en un puerto de
  prueba con la guardia de siempre (nunca aparta a nadie, y una carga de verdad la cancela) y lo descarga al
  terminar. La salida no lleva ni prompt ni respuesta, solo los resultados.
- `playground --json-stdin`: una petición desechable al modelo YA cargado. Nunca carga nada, ni de rebote: va
  directa al puerto del backend que ya lo sirve (no al proxy del gestor, que podría cargarlo). Este módulo no
  persiste nada. Lo que el propio motor guarde se declara en `persistencia.motor`, y `persistencia.guarda_contenido`
  dice si el proceso cargado guarda texto de la conversación (true/false; null si no se puede comprobar).
Nunca se usa la instancia `studio`: es el segundo equipo a través del túnel.
"""
from __future__ import annotations

import json
import os
import re
import subprocess
import sys
import time
import urllib.error
import urllib.request

from gestor_modelos import cantidades, rutas
from .tabla_procesos import ruta_lsof, salida_ps, salida_ps_pid


VERSION = 1
CARACTERES_POR_TOKEN = 3   # la misma estimación por lo alto que mcode-servidor (PresupuestoKV)
H = os.path.expanduser("~")
MCODE = rutas.orden_propia("mcode-servidor")
MAX_ENTRADA = 256 * 1024
MAX_MENSAJES = 64
MAX_TOKENS_PLAYGROUND = 4096
RE_ID = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]{0,127}")
NIVELES = ("off", "none", "minimal", "low", "medium", "high", "xhigh", "max")
# Lo que cada motor guarda del contenido con los flags del gestor (auditado en sus registros y su código). MTPLX
# y mlx-serve lo guardaban; Mcode-servidor lo redacta al arrancarlos (gestor_modelos/privacidad.py), así que se
# comprueba en el PROCESO vivo: uno arrancado antes sigue guardándolo.
PERSISTENCIA_MOTOR = {
    "mtplx": "ninguna: las vistas previas (text_preview) se redactan en origen y no se copian las respuestas cortadas",
    "mlx-serve": "ninguna: sin fichero propio y con su salida filtrada (los prompts quedan en «[redactado]»)",
    "llamacpp": "ninguna con la configuración actual (sin --verbose)",
    "atomic": "ninguna: el registro propio del motor va apagado",
    "ollama": "ninguna (solo progreso y estadísticas)",
    "omlx": "ninguna (solo métricas y avisos)",
    "megakernel": "ninguna (solo el estado del servidor)",
}
PERSISTENCIA_ANTIGUA = {
    "mtplx": "este proceso de MTPLX arrancó sin la redacción: guarda en su registro los primeros 120 caracteres de "
             "cada respuesta y, si una se corta, la respuesta entera, hasta que se vuelva a cargar",
    "mlx-serve": "este proceso de mlx-serve arrancó sin la redacción: guarda el inicio de cada prompt hasta que se "
                 "vuelva a cargar",
}


def _arranco_con_privacidad(motor: str, puerto: int) -> bool | None:
    """Si el proceso que escucha en `puerto` arrancó con la redacción de mcode-servidor (None si no se puede ver)."""
    try:
        pid = salida_ps([ruta_lsof(), "-nP", f"-iTCP:{int(puerto)}", "-sTCP:LISTEN", "-t"], timeout=10).split()[0]
        orden = salida_ps_pid(pid, opciones_ps=("-E", "-ww"), timeout=10)
    except (OSError, IndexError, ValueError, subprocess.SubprocessError):
        return None
    if not orden.strip():
        return None
    if motor == "mtplx":
        return ("MTPLX_FLIGHT_TEXT=off" in orden and "privacidad_mtplx" in orden
                and "MTPLX_REQUEST_LOG_CONTENT=0" in orden)
    return "--log-file off" in orden


def persistencia(motor: str | None, puerto: int | None) -> dict:
    """Lo que queda guardado de una petición: nada en modelos-control; en el motor, según el proceso vivo."""
    texto, guarda = PERSISTENCIA_MOTOR.get(motor or ""), False
    if texto is None:
        texto, guarda = "no comprobado para este motor", None
    elif motor in PERSISTENCIA_ANTIGUA and puerto:
        con = _arranco_con_privacidad(motor, puerto)
        if con is False:
            texto, guarda = PERSISTENCIA_ANTIGUA[motor], True
        elif con is None:
            texto, guarda = texto + " (no se pudo comprobar el proceso cargado)", None
    return {"modelos_control": "ninguna", "motor": texto, "guarda_contenido": guarda}


def _respuesta(estado: str, error: dict | None = None, **datos) -> dict:
    return {"version_contrato": VERSION, "estado": estado, "error": error, **datos}


def _error(codigo: str, mensaje: str) -> dict:
    return _respuesta("error", {"codigo": codigo, "mensaje": mensaje})


def leer_entrada(stdin) -> dict:
    texto = (stdin or sys.stdin).read(MAX_ENTRADA + 1)
    if len(texto) > MAX_ENTRADA:
        raise ValueError("entrada demasiado grande")
    datos = json.loads(texto or "{}")
    if not isinstance(datos, dict):
        raise ValueError("la entrada debe ser un objeto JSON")
    return datos


def _ident(entrada: dict) -> str:
    ident = entrada.get("modelo")
    if not isinstance(ident, str) or not RE_ID.fullmatch(ident):
        raise ValueError("«modelo» no es un id válido")
    return ident


def _motor(entrada: dict) -> str | None:
    motor = entrada.get("motor")
    if motor is not None and (not isinstance(motor, str) or not RE_ID.fullmatch(motor)):
        raise ValueError("«motor» no es válido")
    return motor


def _get(url: str, timeout: float = 3):
    try:
        with urllib.request.urlopen(url, timeout=timeout) as r:
            return json.load(r)
    except Exception:   # noqa: BLE001
        return None


def trabajando(ident: str) -> bool | None:
    """¿El modelo está respondiendo a alguien? Lo dice `modelos-control estado` (None si no se puede saber)."""
    try:
        e = json.loads(subprocess.run([rutas.orden_propia("modelos-control"), "estado"], capture_output=True, text=True,
                                      timeout=30).stdout)
    except (OSError, ValueError, subprocess.SubprocessError):
        return None
    return any(m.get("id") == ident and m.get("trabajando") for m in e.get("modelos") or [])


def sigue_cargado(ident: str, ya: dict) -> bool:
    """El backend que se eligió sigue sirviendo ese modelo (el gestor puede haberlo cambiado entretanto, y
    llama-server responde con lo que tenga cargado sin mirar `model`)."""
    otra = cargado(ident)
    return bool(otra) and otra["puerto"] == ya["puerto"] and otra["modelo_servido"] == ya["modelo_servido"]


def _catalogo() -> dict:
    from gestor_modelos.estado import catalogo
    return catalogo()


def cargado(ident: str) -> dict | None:
    """El backend que YA sirve `ident` en este Mac: {"puerto", "modelo_servido", "via", "motor"}, o None."""
    from gestor_modelos.estado import instancias
    spec = _catalogo().get(ident) or {}
    puerto = via = None
    if spec.get("propio") and spec.get("puerto") and _get(f"http://127.0.0.1:{spec['puerto']}/health"):
        puerto, via = int(spec["puerto"]), "servicio"
    else:
        for nombre, (p, backend) in instancias().items():
            if nombre == "studio":
                continue
            salud = _get(f"http://127.0.0.1:{p}/health")
            if salud and salud.get("modelo") == ident:
                puerto, via = int(backend), f"instancia:{nombre}"
                break
    if not puerto:
        return None
    ids = [d.get("id") for d in ((_get(f"http://127.0.0.1:{puerto}/v1/models", 5) or {}).get("data") or [])]
    if not ids:
        return None
    return {"puerto": puerto, "modelo_servido": ident if ident in ids else ids[0], "via": via,
            "motor": spec.get("motor")}


def prever_memoria(entrada: dict, *, ejecutar=None) -> dict:
    ident, motor = _ident(entrada), _motor(entrada)
    contextos = entrada.get("contextos")
    if contextos is not None:
        if (not isinstance(contextos, list) or not 0 < len(contextos) <= 8
                or not all(isinstance(c, int) and 0 < c <= 1 << 21 for c in contextos)):
            raise ValueError("«contextos» debe ser una lista de 1 a 8 enteros entre 1 y 2097152")
    orden = [MCODE, "--prever", ident] + (["--motor", motor] if motor else []) + \
            (["--contextos", ",".join(map(str, contextos))] if contextos else [])
    r = (ejecutar or (lambda o: subprocess.run(o, capture_output=True, text=True, timeout=60)))(orden)
    try:
        datos = json.loads(r.stdout)
    except (ValueError, TypeError):
        return _error("guardia", "la guardia de memoria no respondió")
    if datos.get("error"):
        return _respuesta("error", datos["error"])
    datos.pop("error", None)
    ya = cargado(ident)
    bloqueo = arranque_bloqueado(datos.get("motor"))
    for e in datos.get("evaluaciones") or []:
        e["puede_cargar"] = bool(e.get("cabe_ahora")) and not bloqueo["bloqueado"]
    return _respuesta("ok", None, **datos, fuente="motivo_no_cabe", cargado=bool(ya), arranque_bloqueado=bloqueo,
                      nota=("el modelo ya está cargado: su memoria ya cuenta en wired_gib" if ya else None))


def prevision_para_carga(ident: str, motor: str | None, contexto: int, *, ejecutar=None) -> dict:
    if not isinstance(contexto, int) or isinstance(contexto, bool) or not 0 < contexto <= 1 << 21:
        raise ValueError("el contexto debe ser un entero entre 1 y 2097152")
    entrada = {"modelo": ident, "contextos": [contexto]}
    if motor:
        entrada["motor"] = motor
    return prever_memoria(entrada, ejecutar=ejecutar)


def arranque_bloqueado(motor: str | None) -> dict:
    """Lo que, además de la guardia de memoria, impediría arrancar con ese motor: un bloqueo del registro (Splash,
    megakernel sin probar o con síntomas) o la guarda propia del lanzador de megakernel (nada más cargado). Se usan
    las funciones de verdad, no una copia."""
    from gestor_modelos.estado import _motores_bloqueados
    if motivo := _motores_bloqueados().get(motor or ""):
        return {"bloqueado": True, "motivo": motivo}
    if motor == "megakernel":
        from gestor_modelos import lanzador_megakernel as lz
        if otros := lz.otros_servidores():
            return {"bloqueado": True, "motivo": f"megakernel solo arranca con nada cargado y hay {len(otros)} "
                                                 f"servidores de modelos vivos ({otros[0]})"}
        wired = lz._wired_gib()
        if wired is None or wired > lz.MAX_WIRED_PREVIO_GIB:
            return {"bloqueado": True, "motivo": f"megakernel solo arranca con ≤ {cantidades.memoria(lz.MAX_WIRED_PREVIO_GIB)} de "
                                                 "memoria cableada"}
    return {"bloqueado": False, "motivo": None}


# ── Peticiones ─────────────────────────────────────────────────────────────────────────────────────────────
def _con_razonamiento(cuerpo: dict, spec: dict, nivel: str | None) -> dict:
    """Lo mismo que traducir_razonamiento de mcode-servidor (el backend directo no pasa por el gestor): el nivel
    pedido, o el del menú si no se pide ninguno (o siempre, si está marcado «imponer»), va a la variable de la
    plantilla en chat_template_kwargs; sin plantilla en el catálogo, se manda como `reasoning_effort`."""
    defecto, forzar = spec.get("razonamiento_defecto"), bool(spec.get("razonamiento_forzar"))
    if defecto and (forzar or nivel is None):
        nivel = defecto
    if nivel is None:
        return cuerpo
    conf = spec.get("razonamiento_plantilla")
    if not conf:
        return {**cuerpo, "reasoning_effort": nivel}
    kw = dict(cuerpo.get("chat_template_kwargs") or {})
    kw[conf["clave"]] = (conf.get("mapa") or {}).get(str(nivel), nivel)
    return {**cuerpo, "chat_template_kwargs": kw}


def _pedir(puerto: int, cuerpo: dict, timeout: float = 300) -> tuple[int, dict]:
    req = urllib.request.Request(f"http://127.0.0.1:{puerto}/v1/chat/completions", json.dumps(cuerpo).encode(),
                                 {"Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r:
            return r.status, json.load(r)
    except urllib.error.HTTPError as e:
        return e.code, {}
    except Exception:   # noqa: BLE001
        return 0, {}


def _mensaje(resp: dict) -> tuple[dict, str | None]:
    c = (resp.get("choices") or [{}])[0]
    return c.get("message") or {}, c.get("finish_reason")


_THINK = re.compile(r"</?think>|<\|channel\|>analysis|<reasoning>", re.I)


HERRAMIENTA = {"type": "function", "function": {
    "name": "obtener_hora", "description": "Devuelve la hora actual de una ciudad.",
    "parameters": {"type": "object", "properties": {"ciudad": {"type": "string"}}, "required": ["ciudad"]}}}
ESQUEMA = {"type": "object", "properties": {"color": {"type": "string"}, "numero": {"type": "integer"}},
           "required": ["color", "numero"], "additionalProperties": False}


def _sonda_herramientas(puerto: int, modelo: str, spec: dict) -> dict:
    cuerpo = _con_razonamiento({"model": modelo, "temperature": 0, "max_tokens": 1024, "tools": [HERRAMIENTA],
                                "tool_choice": "auto", "messages": [{"role": "user", "content":
                                "¿Qué hora es en Madrid? Usa la herramienta obtener_hora."}]}, spec, "low")
    codigo, resp = _pedir(puerto, cuerpo)
    if codigo != 200:
        return {"ok": False, "formato": "error", "http": codigo}
    msg, fin = _mensaje(resp)
    llamadas = msg.get("tool_calls") or []
    if llamadas:
        f = (llamadas[0] or {}).get("function") or {}
        try:
            args = json.loads(f.get("arguments") or "")
            args_ok = isinstance(args, dict) and isinstance(args.get("ciudad"), str)
        except (ValueError, TypeError):
            args_ok = False
        return {"ok": f.get("name") == "obtener_hora" and args_ok, "formato": "tool_calls",
                "nombre_correcto": f.get("name") == "obtener_hora", "argumentos_json": args_ok,
                "llamadas": len(llamadas), "finish_reason": fin}
    texto = msg.get("content") or ""
    return {"ok": False, "formato": "texto_con_llamada" if "obtener_hora" in texto else "sin_llamada",
            "nombre_correcto": False, "argumentos_json": False, "llamadas": 0, "finish_reason": fin}


def _sonda_razonamiento(puerto: int, modelo: str, spec: dict) -> dict:
    cuerpo = _con_razonamiento({"model": modelo, "temperature": 0, "max_tokens": 1536, "messages": [
        {"role": "user", "content": "¿Cuánto es 17 × 23? Responde solo con el número."}]}, spec, "high")
    codigo, resp = _pedir(puerto, cuerpo)
    if codigo != 200:
        return {"ok": False, "http": codigo}
    msg, fin = _mensaje(resp)
    contenido = msg.get("content") or ""
    campo = next((k for k in ("reasoning_content", "reasoning", "thinking") if msg.get(k)), None)
    marca = _THINK.search(contenido)
    visible = _THINK.sub("", contenido.split("</think>")[-1])
    return {"ok": bool(campo) or bool(marca), "campo_separado": campo, "en_contenido": bool(marca),
            "etiqueta": marca.group(0) if marca else None,
            "plantilla": (spec.get("razonamiento_plantilla") or {}).get("clave"),
            "respuesta_correcta": "391" in visible, "finish_reason": fin}


def _sonda_estructurada(puerto: int, modelo: str, spec: dict) -> dict:
    base = _con_razonamiento({"model": modelo, "temperature": 0, "max_tokens": 1024, "messages": [
        {"role": "user", "content": "Devuelve un objeto JSON con color «azul» y numero 7, sin nada más."}]},
        spec, "low")
    for modo, formato in (("json_schema", {"type": "json_schema", "json_schema": {"name": "sonda", "strict": True,
                                                                                   "schema": ESQUEMA}}),
                          ("json_object", {"type": "json_object"})):
        codigo, resp = _pedir(puerto, {**base, "response_format": formato})
        if codigo != 200:
            continue
        msg, fin = _mensaje(resp)
        texto = _THINK.sub("", (msg.get("content") or "").split("</think>")[-1]).strip()
        texto = re.sub(r"^```(?:json)?\s*|\s*```$", "", texto)
        try:
            obj = json.loads(texto)
            valido = isinstance(obj, dict) and isinstance(obj.get("color"), str) and type(obj.get("numero")) is int
        except ValueError:
            valido = False
        return {"ok": valido, "modo": modo, "json_valido": valido, "finish_reason": fin}
    return {"ok": False, "modo": None, "json_valido": False, "http": codigo}


class Interrumpida(RuntimeError):
    """El backend dejó de servir el modelo a mitad de la sonda: el resultado no diría nada del modelo."""


def _pruebas(puerto: int, modelo: str, spec: dict, comprobar) -> dict:
    """Las tres sondas; `comprobar()` va después de cada una y corta (Aplazada o Interrumpida) si el servidor ya no
    es el que era: una respuesta perdida por un corte no debe leerse como «no lo soporta»."""
    res = {}
    for nombre, sonda in (("herramientas", _sonda_herramientas), ("razonamiento", _sonda_razonamiento),
                          ("estructurada", _sonda_estructurada)):
        res[nombre] = sonda(puerto, modelo, spec)
        comprobar()
        if res[nombre].get("http") == 0:   # sin conexión con el backend
            raise Interrumpida(f"el motor no respondió en la comprobación «{nombre}»")
    return res


def sondear(entrada: dict, *, servidor=None) -> dict:
    ident, motor = _ident(entrada), _motor(entrada)
    spec = _catalogo().get(ident)
    if not spec:
        return _error("modelo", f"«{ident}» no está en el catálogo")
    motor = motor or spec.get("motor")
    if motor != spec.get("motor"):
        if motor not in (spec.get("motores") or {}):
            return _error("motor", f"«{ident}» no tiene el motor «{motor}»")
        spec = {**spec, **spec["motores"][motor]}
    t0 = time.monotonic()
    ya = cargado(ident) if motor == _catalogo()[ident].get("motor") else None
    if ya:
        if trabajando(ident) is not False:   # no se sondea un modelo que está respondiendo a alguien
            return _respuesta("ocupado", None, modelo=ident, motor=motor,
                              motivo="el modelo está respondiendo a alguien; la comprobación espera a que quede libre")

        def comprobar():
            if not sigue_cargado(ident, ya):
                raise Interrumpida("el modelo dejó de estar cargado durante la comprobación")
        try:
            pruebas = _pruebas(ya["puerto"], ya["modelo_servido"], spec, comprobar)
        except Interrumpida as e:
            return _error("interrumpida", str(e))
        return _respuesta("ok", None, modelo=ident, motor=motor, cargado_para_la_sonda=False, carga_s=None,
                          pruebas=pruebas, duracion_s=round(time.monotonic() - t0, 1))
    if entrada.get("cargar") is not True:
        return _respuesta("no_cargado", None, modelo=ident, motor=motor,
                          motivo="no está cargado: con «cargar»: true se carga solo para la comprobación y luego se quita de la memoria")
    import motores_prueba as mp
    from gestor_modelos import medidas

    @mp._con_turno(2)
    def _con_servidor():
        with (servidor or medidas._Servidor)(ident, motor) as srv:
            return {"carga_s": srv.carga_s, "pruebas": _pruebas(srv.puerto, srv.modelo, spec, srv.comprobar)}

    try:
        res = _con_servidor()
    except medidas.Aplazada as e:
        return _respuesta("aplazada", None, modelo=ident, motor=motor, motivo=str(e))
    except Interrumpida as e:
        return _error("interrumpida", str(e))
    except RuntimeError as e:
        return _error("carga", str(e)[:300])
    if isinstance(res, tuple):   # el turno estaba ocupado: («aplazada», motivo)
        return _respuesta("aplazada", None, modelo=ident, motor=motor, motivo=res[1])
    return _respuesta("ok", None, modelo=ident, motor=motor, cargado_para_la_sonda=True, carga_s=res["carga_s"],
                      pruebas=res["pruebas"], duracion_s=round(time.monotonic() - t0, 1))


def _mensajes(entrada: dict) -> list[dict]:
    if isinstance(entrada.get("prompt"), str) and "mensajes" not in entrada:
        mensajes = [{"role": "user", "content": entrada["prompt"]}]
    else:
        mensajes = entrada.get("mensajes")
    if not isinstance(mensajes, list) or not 0 < len(mensajes) <= MAX_MENSAJES:
        raise ValueError(f"«mensajes» debe tener de 1 a {MAX_MENSAJES} mensajes (o usa «prompt»)")
    limpios = []
    for m in mensajes:
        if (not isinstance(m, dict) or m.get("role") not in ("system", "user", "assistant")
                or not isinstance(m.get("content"), str)):
            raise ValueError("cada mensaje necesita «role» (system, user o assistant) y «content» de texto")
        limpios.append({"role": m["role"], "content": m["content"]})
    if limpios[-1]["role"] != "user":
        raise ValueError("el último mensaje debe ser de «user»")
    return limpios


def playground(entrada: dict) -> dict:
    ident = _ident(entrada)
    mensajes = _mensajes(entrada)
    max_tokens = entrada.get("max_tokens", 512)
    if not isinstance(max_tokens, int) or not 1 <= max_tokens <= MAX_TOKENS_PLAYGROUND:
        raise ValueError(f"«max_tokens» debe estar entre 1 y {MAX_TOKENS_PLAYGROUND}")
    temperatura = entrada.get("temperatura")
    if temperatura is not None and (not isinstance(temperatura, (int, float)) or not 0 <= temperatura <= 2):
        raise ValueError("«temperatura» debe estar entre 0 y 2")
    nivel = entrada.get("razonamiento")
    if nivel is not None and nivel not in NIVELES:
        raise ValueError(f"«razonamiento» debe ser uno de {', '.join(NIVELES)}")
    spec = _catalogo().get(ident)
    if not spec:
        return _error("modelo", f"«{ident}» no está en el catálogo")
    ya = cargado(ident)
    persistencia_ = persistencia(spec.get("motor"), ya["puerto"] if ya else None)
    if not ya:
        return _respuesta("no_cargado", None, modelo=ident, motivo="no está cargado; el playground nunca lo carga",
                          persistencia=persistencia_)
    if trabajando(ident) is not False:
        # Va directo al backend, sin el PresupuestoKV del gestor: con alguien respondiendo, una petición de más
        # podría hacer que llama-server cortara también la suya («Context size has been exceeded»).
        return _respuesta("ocupado", None, modelo=ident, motivo="el modelo está respondiendo a alguien; prueba "
                          "cuando quede libre", persistencia=persistencia_)
    estimados = sum(len(m["content"]) for m in mensajes) // CARACTERES_POR_TOKEN + max_tokens
    tope = int(spec.get("contexto") or 32768) // 4
    if estimados > tope:
        return _error("demasiado_largo", f"~{estimados} tokens con la salida: el playground admite hasta {tope} "
                      "(un cuarto del contexto del modelo, para no apretar la caché de nadie)")
    if not sigue_cargado(ident, ya):
        return _respuesta("no_cargado", None, modelo=ident, motivo="el modelo dejó de estar cargado",
                          persistencia=persistencia_)
    cuerpo = {"model": ya["modelo_servido"], "messages": mensajes, "max_tokens": max_tokens, "stream": True,
              "stream_options": {"include_usage": True}}
    if temperatura is not None:
        cuerpo["temperature"] = temperatura
    cuerpo = _con_razonamiento(cuerpo, spec, nivel)
    req = urllib.request.Request(f"http://127.0.0.1:{ya['puerto']}/v1/chat/completions", json.dumps(cuerpo).encode(),
                                 {"Content-Type": "application/json"})
    t0 = time.perf_counter()
    primero, texto, razon, uso, fin = None, [], [], {}, None
    try:
        with urllib.request.urlopen(req, timeout=900) as r:
            for linea in r:
                linea = linea.decode("utf-8", "replace").strip()
                if not linea.startswith("data:") or linea == "data: [DONE]":
                    continue
                d = json.loads(linea[5:])
                uso = d.get("usage") or uso
                for c in d.get("choices") or []:
                    delta = c.get("delta") or {}
                    t, rz = delta.get("content") or "", delta.get("reasoning_content") or delta.get("reasoning") or ""
                    if (t or rz) and primero is None:
                        primero = time.perf_counter() - t0
                    texto.append(t)
                    razon.append(rz)
                    fin = c.get("finish_reason") or fin
    except urllib.error.HTTPError as e:
        return _error("motor", f"el motor respondió HTTP {e.code}")
    except Exception:   # noqa: BLE001
        return _error("motor", "el motor no respondió")
    total = time.perf_counter() - t0
    n = int(uso.get("completion_tokens") or 0)
    return _respuesta("ok", None, modelo=ident, motor=spec.get("motor"), texto="".join(texto),
                      razonamiento="".join(razon) or None, persistencia=persistencia_,
                      metricas={"ttft_s": primero and round(primero, 3), "total_s": round(total, 3),
                                "prompt_tokens": uso.get("prompt_tokens"), "completion_tokens": n or None,
                                "tok_s": round(n / (total - primero), 1) if n and primero and total > primero else None,
                                "finish_reason": fin})
