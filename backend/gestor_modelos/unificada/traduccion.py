"""Funciones puras de traducción entre OpenAI (Chat/Responses), Anthropic y Ollama."""
from __future__ import annotations

import json
import re
import time
import uuid
from datetime import datetime, timezone

_IMAGEN_INCRUSTADA = re.compile(r"data:image/(?:png|jpeg|gif|webp);base64,")


def iso_utc_ahora() -> str:
    """Marca temporal ISO 8601 UTC con sufijo Z (formato Ollama)."""
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.%fZ")


def id_respuesta() -> str:
    return f"resp_{uuid.uuid4().hex[:24]}"


def id_mensaje() -> str:
    return f"msg_{uuid.uuid4().hex[:24]}"


def id_item_msg() -> str:
    return f"msg_{uuid.uuid4().hex[:24]}"


def id_item_fc() -> str:
    return f"fc_{uuid.uuid4().hex[:24]}"


def _argumentos_a_dict(argumentos) -> dict:
    if isinstance(argumentos, str):
        if not argumentos.strip():
            return {}
        try:
            parsed = json.loads(argumentos)
            return parsed if isinstance(parsed, dict) else {"_raw": parsed}
        except Exception:
            return {"_raw": argumentos}
    if isinstance(argumentos, dict):
        return argumentos
    return {"_raw": argumentos} if argumentos is not None else {}


def _argumentos_a_string(args) -> str:
    if isinstance(args, str):
        return args if args.strip() else "{}"
    if args is None:
        return "{}"
    try:
        return json.dumps(args, ensure_ascii=False)
    except Exception:
        return str(args or "")


# ---------------------------------------------------------------------------
# Orden de los mensajes
# ---------------------------------------------------------------------------

def _partes_de(contenido) -> list:
    if isinstance(contenido, list):
        return contenido
    return [{"type": "text", "text": contenido}] if contenido else []


def _unir_contenidos(previo, siguiente) -> str | list:
    if isinstance(previo, list) or isinstance(siguiente, list):
        return _partes_de(previo) + _partes_de(siguiente)
    return "\n\n".join(texto for texto in (previo, siguiente) if texto)


def ordenar_mensajes(mensajes: list) -> list:
    """Una sola instrucción de sistema, al principio, y ningún autor dos veces seguidas.

    Claude Code intercala mensajes `system` y Codex reparte en varios sus instrucciones, su
    contexto y sus llamadas. Muchas plantillas de modelos locales rechazan ese orden. Una
    instrucción que llega a media conversación se queda en su sitio, marcada, como turno de
    la persona: moverla al principio obligaría a releer toda la conversación en cada petición.
    """
    salida: list[dict] = []
    for mensaje in mensajes:
        rol = mensaje["role"]
        contenido = mensaje["content"]
        if rol in ("system", "developer"):
            if not contenido:
                continue
            rol = "system"
            if salida and salida[-1]["role"] != "system":
                rol = "user"
                contenido = _unir_contenidos(
                    _unir_contenidos("<system>", contenido), "</system>"
                )
        previo = salida[-1] if salida else None
        if previo is None or previo["role"] != rol or rol == "tool":
            salida.append({**mensaje, "role": rol, "content": contenido})
            continue
        unido = _unir_contenidos(previo["content"], contenido)
        previo["content"] = unido or (None if rol == "assistant" else "")
        if mensaje.get("tool_calls"):
            previo["tool_calls"] = previo.get("tool_calls", []) + mensaje["tool_calls"]
    return salida


# ---------------------------------------------------------------------------
# Herramientas comunes
# ---------------------------------------------------------------------------

def _herramientas_del_espacio(herramienta: dict) -> list[tuple[str, dict]]:
    """Herramientas de un `namespace` de Responses, con el nombre plano que ve el modelo."""
    return [
        (f"{herramienta.get('name')}__{interna['name']}", interna)
        for interna in herramienta.get("tools") or []
        if isinstance(interna, dict) and interna.get("name")
    ]


def identidad_llamada(nombre: str, herramientas) -> dict:
    """Devuelve `name` y, si la herramienta vive en un `namespace`, también `namespace`."""
    for herramienta in herramientas or []:
        if isinstance(herramienta, dict) and herramienta.get("type") == "namespace":
            for plano, interna in _herramientas_del_espacio(herramienta):
                if plano == nombre:
                    return {"name": interna["name"], "namespace": herramienta.get("name")}
    return {"name": nombre}


def herramientas_chat(herramientas) -> list | None:
    """Traduce definiciones de tool (Responses, Anthropic u Ollama) a OpenAI chat."""
    if not herramientas:
        return None
    salida = []
    for h in herramientas:
        if not isinstance(h, dict):
            continue
        if isinstance(h.get("function"), dict):
            salida.append(h)
            continue
        tipo = h.get("type")
        if tipo == "web_search_preview":
            salida.append({"type": "web_search_preview"})
            continue
        if tipo == "namespace":
            salida.extend(herramientas_chat([
                {**interna, "name": plano} for plano, interna in _herramientas_del_espacio(h)
            ]) or [])
            continue
        nombre = h.get("name")
        if not nombre:
            continue
        salida.append({
            "type": "function",
            "function": {
                "name": nombre,
                "description": h.get("description", ""),
                "parameters": (
                    h.get("parameters")
                    or h.get("input_schema")
                    or {"type": "object", "properties": {}}
                ),
            },
        })
    return salida or None


# ---------------------------------------------------------------------------
# OpenAI Responses API
# ---------------------------------------------------------------------------

def _contenido_responses_a_chat(contenido) -> str | list:
    if isinstance(contenido, str):
        return contenido
    if not isinstance(contenido, list):
        return str(contenido) if contenido else ""
    partes = []
    tiene_imagen = False
    for bloque in contenido:
        if isinstance(bloque, str):
            if bloque:
                partes.append({"type": "text", "text": bloque})
            continue
        if not isinstance(bloque, dict):
            continue
        tipo = bloque.get("type", "text")
        if tipo in ("input_text", "output_text", "text"):
            texto = bloque.get("text") or ""
            if texto:
                partes.append({"type": "text", "text": texto})
        elif tipo == "input_image":
            url = bloque.get("image_url") or bloque.get("url") or ""
            if isinstance(url, dict):
                url = url.get("url") or ""
            if url:
                tiene_imagen = True
                img_obj: dict = {"url": url}
                if bloque.get("detail"):
                    img_obj["detail"] = bloque["detail"]
                partes.append({"type": "image_url", "image_url": img_obj})
    if not tiene_imagen:
        return "".join(p["text"] for p in partes if p.get("type") == "text")
    return partes


def _imagenes_de_herramienta(partes: list) -> list:
    """Imágenes que una herramienta entrega dentro de su resultado, listas para el modelo.

    Ese resultado puede venir de una web o de un archivo ajenos: una dirección ahí haría que el
    motor abriera lo que otro eligió, así que solo valen las imágenes incrustadas.
    """
    return [
        parte for parte in partes
        if parte["type"] == "image_url"
        and _IMAGEN_INCRUSTADA.match(str(parte["image_url"]["url"]))
    ]


def mensajes_de_input(input_: object) -> list:
    """Convierte el `input` de Responses API en mensajes de OpenAI chat."""
    if isinstance(input_, str):
        return [{"role": "user", "content": input_}] if input_ else []
    if not isinstance(input_, list):
        return [{"role": "user", "content": str(input_)}] if input_ else []
    mensajes = []
    imagenes: list[dict] = []

    def entregar_imagenes() -> None:
        # Un mensaje de herramienta solo admite texto; sus imágenes van detrás del último resultado.
        if imagenes:
            mensajes.append({"role": "user", "content": list(imagenes)})
            imagenes.clear()

    for item in input_:
        if not (isinstance(item, dict) and item.get("type") == "function_call_output"):
            entregar_imagenes()
        if not isinstance(item, dict):
            mensajes.append({"role": "user", "content": str(item)})
            continue
        tipo = item.get("type")
        if tipo == "message" or (tipo is None and "role" in item):
            mensajes.append({
                "role": item.get("role", "user"),
                "content": _contenido_responses_a_chat(item.get("content")),
            })
        elif tipo == "function_call_output":
            resultado = item.get("output", "")
            if isinstance(resultado, list):
                partes = _partes_de(_contenido_responses_a_chat(resultado))
                imagenes.extend(_imagenes_de_herramienta(partes))
                resultado = "".join(p["text"] for p in partes if p["type"] == "text")
            mensajes.append({
                "role": "tool",
                "tool_call_id": item.get("call_id") or item.get("id"),
                "content": str(resultado),
            })
        elif tipo == "reasoning":
            # Razonamiento cifrado por otro proveedor: un modelo local no puede leerlo.
            continue
        elif tipo == "function_call":
            espacio = item.get("namespace")
            nombre = item.get("name", "")
            mensajes.append({
                "role": "assistant",
                "content": None,
                "tool_calls": [{
                    "id": item.get("call_id") or item.get("id"),
                    "type": "function",
                    "function": {
                        "name": f"{espacio}__{nombre}" if espacio else nombre,
                        "arguments": _argumentos_a_string(item.get("arguments")),
                    },
                }],
            })
        elif tipo == "input_image":
            part = _contenido_responses_a_chat([item])
            mensajes.append({"role": "user", "content": part})
        else:
            mensajes.append({"role": "user", "content": json.dumps(item, ensure_ascii=False)})
    entregar_imagenes()
    return mensajes


def tool_choice_responses(choice):
    """Traduce `tool_choice` de Responses API al formato OpenAI chat."""
    if isinstance(choice, dict):
        if choice.get("type") == "function" and "name" in choice and "function" not in choice:
            return {"type": "function", "function": {"name": choice["name"]}}
    return choice


def peticion_responses_a_chat(peticion: dict) -> tuple[dict, list[str]]:
    """Traduce una petición /v1/responses a /v1/chat/completions y devuelve avisos."""
    avisos: list[str] = []
    if peticion.get("previous_response_id"):
        avisos.append("previous_response_id no soportado; ignorado")
    instrucciones = peticion.get("instructions")
    mensajes = mensajes_de_input(peticion.get("input", ""))
    if instrucciones:
        contenido_sys = (
            instrucciones
            if isinstance(instrucciones, str)
            else json.dumps(instrucciones, ensure_ascii=False)
        )
        mensajes = [{"role": "system", "content": contenido_sys}] + mensajes
    mensajes = ordenar_mensajes(mensajes)
    es_stream = peticion.get("stream") is True
    chat: dict = {
        "model": peticion["model"],
        "messages": mensajes,
        "stream": es_stream,
    }
    if es_stream:
        chat["stream_options"] = {"include_usage": True}
    herramientas = herramientas_chat(peticion.get("tools"))
    if herramientas:
        chat["tools"] = herramientas
    if peticion.get("tool_choice") is not None:
        chat["tool_choice"] = tool_choice_responses(peticion["tool_choice"])
    max_out = peticion.get("max_output_tokens") or peticion.get("max_tokens")
    if max_out is not None:
        chat["max_tokens"] = max_out
    if peticion.get("temperature") is not None:
        chat["temperature"] = peticion["temperature"]
    if peticion.get("top_p") is not None:
        chat["top_p"] = peticion["top_p"]
    return chat, avisos


def construir_objeto_response(
    sid: str,
    modelo: str,
    status: str,
    output: list[dict],
    texto: str = "",
    uso: dict | None = None,
    tools: list | None = None,
    tool_choice: object = "auto",
    parallel_tool_calls: bool = True,
    error: dict | None = None,
    created_at: int | None = None,
) -> dict:
    """Construye un objeto `response` conforme al esquema oficial de Responses API."""
    uso_dict = uso or {}
    in_tok = int(uso_dict.get("prompt_tokens") or 0)
    out_tok = int(uso_dict.get("completion_tokens") or 0)
    tot_tok = int(uso_dict.get("total_tokens") or (in_tok + out_tok))
    obj: dict = {
        "id": sid,
        "object": "response",
        "created_at": created_at if created_at is not None else int(time.time()),
        "status": status,
        "error": error,
        "incomplete_details": None,
        "instructions": None,
        "max_output_tokens": None,
        "model": modelo,
        "output": output,
        "output_text": texto,
        "parallel_tool_calls": parallel_tool_calls,
        "temperature": 1.0,
        "tool_choice": tool_choice if tool_choice is not None else "auto",
        "tools": tools if tools is not None else [],
        "top_p": 1.0,
        "metadata": {},
    }
    if status == "completed" or uso is not None:
        obj["usage"] = {
            "input_tokens": in_tok,
            "input_tokens_details": {"cached_tokens": 0},
            "output_tokens": out_tok,
            "output_tokens_details": {"reasoning_tokens": 0},
            "total_tokens": tot_tok,
        }
    else:
        obj["usage"] = None
    return obj


def respuesta_responses_desde_chat(peticion: dict, chat_resp: dict, sid: str | None = None) -> dict:
    choice_wrap = (chat_resp.get("choices") or [{}])[0]
    message = choice_wrap.get("message") or {}
    uso = chat_resp.get("usage") or {}
    texto = message.get("content") or ""
    if not isinstance(texto, str):
        texto = ""
    tool_calls = message.get("tool_calls") or []
    salidas: list[dict] = []
    if texto:
        salidas.append({
            "id": id_item_msg(),
            "type": "message",
            "status": "completed",
            "role": "assistant",
            "content": [{"type": "output_text", "text": texto, "annotations": []}],
        })
    for tc in tool_calls:
        fn = tc.get("function") or {}
        call_id = tc.get("id") or f"call_{uuid.uuid4().hex[:16]}"
        salidas.append({
            "id": id_item_fc(),
            "type": "function_call",
            "call_id": call_id,
            **identidad_llamada(fn.get("name", ""), peticion.get("tools")),
            "arguments": _argumentos_a_string(fn.get("arguments")),
            "status": "completed",
        })
    return construir_objeto_response(
        sid=sid or id_respuesta(),
        modelo=peticion["model"],
        status="completed",
        output=salidas,
        texto=texto,
        uso=uso,
        tools=peticion.get("tools") or [],
        tool_choice=peticion.get("tool_choice") or "auto",
    )


# ---------------------------------------------------------------------------
# Anthropic Messages API
# ---------------------------------------------------------------------------

def tool_choice_anthropic(choice):
    """Traduce `tool_choice` de Anthropic al formato OpenAI chat."""
    if isinstance(choice, dict):
        tipo = choice.get("type")
        if tipo == "auto":
            return "auto"
        if tipo == "any":
            return "required"
        if tipo == "none":
            return "none"
        if tipo == "tool":
            return {"type": "function", "function": {"name": choice.get("name")}}
    return choice


def _imagen_anthropic_a_url(fuente: dict) -> str:
    if fuente.get("type") == "base64" or fuente.get("data"):
        media = fuente.get("media_type") or "image/png"
        datos = fuente.get("data") or ""
        return f"data:{media};base64,{datos}"
    return fuente.get("url") or fuente.get("source") or ""


def _contenido_tool_result(contenido) -> str:
    if isinstance(contenido, str):
        return contenido
    if isinstance(contenido, list):
        return "".join(
            b.get("text", "")
            for b in contenido
            if isinstance(b, dict) and b.get("type") == "text"
        )
    if contenido is not None:
        return json.dumps(contenido, ensure_ascii=False)
    return ""


def mensajes_anthropic(mensajes, system) -> list:
    """Convierte mensajes de Anthropic Messages a OpenAI chat preservando adyacencia de tool_result."""
    salida = []
    if system:
        salida.append({"role": "system", "content": system})
    for mensaje in mensajes or []:
        if not isinstance(mensaje, dict):
            continue
        rol = mensaje.get("role", "user")
        contenido = mensaje.get("content", "")
        if isinstance(contenido, str):
            salida.append({"role": rol, "content": contenido})
            continue
        if not isinstance(contenido, list):
            salida.append({"role": rol, "content": str(contenido)})
            continue
        if rol == "assistant":
            texto = ""
            tool_calls = []
            for bloque in contenido:
                if not isinstance(bloque, dict):
                    continue
                tipo = bloque.get("type")
                if tipo == "text":
                    texto += bloque.get("text", "")
                elif tipo == "tool_use":
                    entrada = bloque.get("input")
                    tool_calls.append({
                        "id": bloque.get("id"),
                        "type": "function",
                        "function": {
                            "name": bloque.get("name", ""),
                            "arguments": _argumentos_a_string(entrada if entrada is not None else {}),
                        },
                    })
            salida.append({
                "role": "assistant",
                "content": texto or None,
                **({"tool_calls": tool_calls} if tool_calls else {}),
            })
            continue
        if rol == "user":
            texto = ""
            bloques_img = []
            tool_results = []
            for bloque in contenido:
                if not isinstance(bloque, dict):
                    if isinstance(bloque, str) and bloque:
                        texto += bloque
                    continue
                tipo = bloque.get("type")
                if tipo == "text":
                    texto += bloque.get("text", "")
                elif tipo == "image":
                    fuente = bloque.get("source") or {}
                    uri = _imagen_anthropic_a_url(fuente)
                    bloques_img.append({"type": "image_url", "image_url": {"url": uri}})
                elif tipo == "tool_result":
                    tool_results.append({
                        "role": "tool",
                        "tool_call_id": bloque.get("tool_use_id") or bloque.get("id"),
                        "content": _contenido_tool_result(bloque.get("content")),
                    })
                    resultado = bloque.get("content")
                    bloques_img.extend(_imagenes_de_herramienta([
                        {"type": "image_url", "image_url": {"url": _imagen_anthropic_a_url(b.get("source") or {})}}
                        for b in (resultado if isinstance(resultado, list) else [])
                        if isinstance(b, dict) and b.get("type") == "image"
                    ]))
            # Emitir tool_results primero para mantener adyacencia assistant -> tool(s) -> user.
            if tool_results:
                salida.extend(tool_results)
            if bloques_img:
                content_parts = []
                if texto:
                    content_parts.append({"type": "text", "text": texto})
                content_parts.extend(bloques_img)
                salida.append({"role": "user", "content": content_parts})
            elif texto:
                salida.append({"role": "user", "content": texto})
            elif not tool_results:
                salida.append({"role": "user", "content": ""})
            continue
        salida.append({
            "role": rol,
            "content": "".join(
                b.get("text", "")
                for b in contenido
                if isinstance(b, dict) and b.get("type") == "text"
            ),
        })
    return salida


def peticion_anthropic_a_chat(peticion: dict) -> dict:
    system = peticion.get("system")
    if isinstance(system, list):
        system = "\n".join(b.get("text", "") for b in system if isinstance(b, dict))
    if system is not None and not isinstance(system, str):
        system = None
    mensajes = ordenar_mensajes(mensajes_anthropic(peticion.get("messages") or [], system))
    es_stream = peticion.get("stream") is True
    chat: dict = {
        "model": peticion["model"],
        "messages": mensajes,
        "max_tokens": peticion["max_tokens"],
        "stream": es_stream,
    }
    if es_stream:
        chat["stream_options"] = {"include_usage": True}
    herramientas = herramientas_chat(peticion.get("tools"))
    if herramientas:
        chat["tools"] = herramientas
    if peticion.get("tool_choice") is not None:
        chat["tool_choice"] = tool_choice_anthropic(peticion["tool_choice"])
    if peticion.get("temperature") is not None:
        chat["temperature"] = peticion["temperature"]
    if peticion.get("top_p") is not None:
        chat["top_p"] = peticion["top_p"]
    if peticion.get("stop_sequences") is not None:
        chat["stop"] = peticion["stop_sequences"]
    return chat


def stop_reason_anthropic(finish: str | None) -> str:
    if finish == "tool_calls":
        return "tool_use"
    if finish in ("length", "max_tokens"):
        return "max_tokens"
    return "end_turn"


def respuesta_anthropic_desde_chat(peticion: dict, chat_resp: dict, sid: str | None = None) -> dict:
    choice = (chat_resp.get("choices") or [{}])[0]
    fin = choice.get("finish_reason")
    message = choice.get("message") or {}
    uso = chat_resp.get("usage") or {}
    content_blocks: list[dict] = []
    contenido = message.get("content") or ""
    if isinstance(contenido, str) and contenido:
        content_blocks.append({"type": "text", "text": contenido})
    for tc in message.get("tool_calls") or []:
        fn = tc.get("function") or {}
        content_blocks.append({
            "type": "tool_use",
            "id": tc.get("id") or f"toolu_{uuid.uuid4().hex[:16]}",
            "name": fn.get("name", ""),
            "input": _argumentos_a_dict(fn.get("arguments")),
        })
    return {
        "id": sid or id_mensaje(),
        "type": "message",
        "role": "assistant",
        "model": peticion["model"],
        "content": content_blocks,
        "stop_reason": stop_reason_anthropic(fin),
        "stop_sequence": None,
        "usage": {
            "input_tokens": int(uso.get("prompt_tokens") or 0),
            "output_tokens": int(uso.get("completion_tokens") or 0),
        },
    }


# ---------------------------------------------------------------------------
# Ollama API
# ---------------------------------------------------------------------------

def _imagen_ollama_a_url(img: str) -> str:
    s = img.strip()
    if s.startswith(("data:", "http://", "https://")):
        return s
    if s.startswith("iVBOR"):
        mime = "image/png"
    elif s.startswith("R0lGOD"):
        mime = "image/gif"
    elif s.startswith("UklGR"):
        mime = "image/webp"
    else:
        mime = "image/jpeg"
    return f"data:{mime};base64,{s}"


def _contenido_con_imagenes_ollama(contenido, imagenes) -> str | list:
    if not imagenes or not isinstance(imagenes, list):
        return contenido if isinstance(contenido, (str, list)) else str(contenido)
    partes: list[dict] = []
    if isinstance(contenido, list):
        partes.extend(contenido)
    elif contenido:
        partes.append({"type": "text", "text": str(contenido)})
    for img in imagenes:
        if isinstance(img, str) and img.strip():
            partes.append({"type": "image_url", "image_url": {"url": _imagen_ollama_a_url(img)}})
    return partes


def mensajes_ollama(mensajes) -> list:
    salida = []
    for mensaje in mensajes or []:
        if not isinstance(mensaje, dict):
            continue
        rol = mensaje.get("role", "user")
        contenido = mensaje.get("content", "")
        salida_mensaje: dict = {
            "role": rol,
            "content": _contenido_con_imagenes_ollama(contenido, mensaje.get("images")),
        }
        if mensaje.get("tool_call_id"):
            salida_mensaje["tool_call_id"] = mensaje["tool_call_id"]
        if rol == "tool":
            nombre_tool = mensaje.get("name") or mensaje.get("tool_name")
            if nombre_tool:
                salida_mensaje["name"] = nombre_tool
        if rol == "assistant":
            tool_calls = mensaje.get("tool_calls") or []
            if tool_calls:
                salida_mensaje["tool_calls"] = []
                for tc in tool_calls:
                    fn = tc.get("function") or {}
                    raw_args = fn.get("arguments")
                    if raw_args is None:
                        raw_args = tc.get("arguments") if isinstance(tc.get("arguments"), str) else {}
                    salida_mensaje["tool_calls"].append({
                        "id": tc.get("id") or tc.get("call_id") or f"call_{uuid.uuid4().hex[:12]}",
                        "type": "function",
                        "function": {
                            "name": fn.get("name") or tc.get("name") or "",
                            "arguments": _argumentos_a_string(raw_args),
                        },
                    })
        salida.append(salida_mensaje)
    return salida


def salida_tool_calls_ollama(tool_calls) -> list:
    out = []
    for tc in tool_calls or []:
        fn = tc.get("function") or {}
        out.append({
            "type": "function",
            "function": {
                "name": fn.get("name") or "",
                "arguments": _argumentos_a_dict(fn.get("arguments")),
            },
        })
    return out


def done_reason_ollama(finish: str | None) -> str:
    """Ollama solo usa 'stop' o 'length' (nunca 'tool_calls')."""
    if finish in ("length", "max_tokens"):
        return "length"
    return "stop"


def _aplicar_opciones_ollama(chat: dict, opciones: dict | None) -> None:
    if not isinstance(opciones, dict):
        return
    if opciones.get("num_predict") is not None:
        chat["max_tokens"] = opciones["num_predict"]
    if opciones.get("temperature") is not None:
        chat["temperature"] = opciones["temperature"]
    if opciones.get("top_p") is not None:
        chat["top_p"] = opciones["top_p"]
    if opciones.get("stop") is not None:
        chat["stop"] = opciones["stop"]


def peticion_ollama_chat_a_chat(peticion: dict) -> tuple[dict, bool]:
    """En Ollama `stream` es True por defecto."""
    es_stream = peticion.get("stream", True) is not False
    chat: dict = {
        "model": peticion["model"],
        "messages": mensajes_ollama(peticion.get("messages") or []),
        "stream": es_stream,
    }
    if es_stream:
        chat["stream_options"] = {"include_usage": True}
    herramientas = herramientas_chat(peticion.get("tools"))
    if herramientas:
        chat["tools"] = herramientas
    _aplicar_opciones_ollama(chat, peticion.get("options"))
    return chat, es_stream


def peticion_ollama_generate_a_chat(peticion: dict) -> tuple[dict, bool]:
    """En Ollama `stream` es True por defecto."""
    es_stream = peticion.get("stream", True) is not False
    prompt = peticion.get("prompt") or ""
    mensajes = []
    if peticion.get("system"):
        mensajes.append({"role": "system", "content": str(peticion["system"])})
    contenido_usr = _contenido_con_imagenes_ollama(str(prompt), peticion.get("images"))
    mensajes.append({"role": "user", "content": contenido_usr})
    chat: dict = {
        "model": peticion["model"],
        "messages": mensajes,
        "stream": es_stream,
    }
    if es_stream:
        chat["stream_options"] = {"include_usage": True}
    _aplicar_opciones_ollama(chat, peticion.get("options"))
    return chat, es_stream


def respuesta_ollama_chat_desde_chat(peticion: dict, chat_resp: dict) -> dict:
    choice = (chat_resp.get("choices") or [{}])[0]
    fin = choice.get("finish_reason")
    message = choice.get("message") or {}
    uso = chat_resp.get("usage") or {}
    contenido = message.get("content") or ""
    tool_calls = message.get("tool_calls") or []
    if tool_calls:
        message_out: dict = {
            "role": "assistant",
            "content": contenido if isinstance(contenido, str) else "",
            "tool_calls": salida_tool_calls_ollama(tool_calls),
        }
    else:
        message_out = {
            "role": "assistant",
            "content": contenido if isinstance(contenido, str) else "",
        }
    return {
        "model": peticion["model"],
        "created_at": iso_utc_ahora(),
        "message": message_out,
        "done": True,
        "done_reason": done_reason_ollama(fin),
        "prompt_eval_count": int(uso.get("prompt_tokens") or 0),
        "eval_count": int(uso.get("completion_tokens") or 0),
    }


def respuesta_ollama_generate_desde_chat(peticion: dict, chat_resp: dict) -> dict:
    choice = (chat_resp.get("choices") or [{}])[0]
    fin = choice.get("finish_reason")
    uso = chat_resp.get("usage") or {}
    contenido = choice.get("message", {}).get("content") or ""
    return {
        "model": peticion["model"],
        "created_at": iso_utc_ahora(),
        "response": contenido if isinstance(contenido, str) else "",
        "done": True,
        "done_reason": done_reason_ollama(fin),
        "prompt_eval_count": int(uso.get("prompt_tokens") or 0),
        "eval_count": int(uso.get("completion_tokens") or 0),
    }
