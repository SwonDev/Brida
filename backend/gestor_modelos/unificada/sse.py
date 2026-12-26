"""Parsing SSE incremental y motor de stream genérico para los tres protocolos."""
from __future__ import annotations

import json
import time
import uuid
from typing import Callable

from .traduccion import (
    _argumentos_a_dict,
    construir_objeto_response,
    done_reason_ollama,
    id_item_fc,
    id_item_msg,
    id_mensaje,
    id_respuesta,
    identidad_llamada,
    iso_utc_ahora,
    stop_reason_anthropic,
)


def parsear_bloque_sse(bloque: bytes) -> dict | None:
    lineas_data = []
    tipo = None
    for linea in bloque.split(b"\n"):
        t = linea.strip()
        if not t or t.startswith(b":"):
            continue
        if t.startswith(b"data:"):
            lineas_data.append(t[5:].strip())
        elif t.startswith(b"event:"):
            tipo = t[6:].decode("utf-8", "replace").strip()
    if not lineas_data:
        return None
    raw = b"\n".join(lineas_data).decode("utf-8", "replace")
    if raw == "[DONE]":
        return None
    try:
        objeto = json.loads(raw)
    except ValueError:
        return None
    if tipo and isinstance(objeto, dict):
        objeto["_event"] = tipo
    return objeto if isinstance(objeto, dict) else None


# Los clientes cortan una respuesta que lleva demasiado tiempo callada. Mientras el modelo se
# carga o razona no hay texto que enviar, así que se les avisa como mucho cada estos segundos.
SEGUNDOS_LATIDO = 5.0


def eventos_chunked(resp):
    """Generador incremental de eventos SSE del gateway usando read1(65536).

    Un bloque sin datos (el latido del gestor) sale como `None`.
    """
    buffer = b""
    while True:
        trozo = resp.read1(65536)
        if not trozo:
            break
        buffer += trozo
        while b"\n\n" in buffer:
            bloque, buffer = buffer.split(b"\n\n", 1)
            yield parsear_bloque_sse(bloque)
    if buffer.strip():
        evento = parsear_bloque_sse(buffer)
        if evento is not None:
            yield evento


def _texto_error(err: object) -> str:
    if isinstance(err, dict):
        return str(err.get("message") or err)
    return str(err or "error en el servicio local")


# ---------------------------------------------------------------------------
# Adaptadores de protocolo para el motor de stream genérico
# ---------------------------------------------------------------------------

class AdaptadorResponsesStream:
    """Traduce stream SSE de Chat Completions a OpenAI Responses API."""

    content_type = "text/event-stream; charset=utf-8"

    def __init__(self, peticion: dict) -> None:
        self.peticion = peticion
        self.modelo = peticion["model"]
        self.sid = id_respuesta()
        self.created_at = int(time.time())
        self.seq = 0
        self.next_output_index = 0
        self.msg_item_id: str | None = None
        self.msg_output_index: int | None = None
        self.msg_cerrado = False
        self.texto = ""
        self.tool_slots: dict[int, dict] = {}
        self.uso: dict | None = None
        self.fallido = False
        self.output_items: list[dict] = []

    def _emit(self, escribir: Callable[[bytes], None], tipo: str, payload: dict) -> None:
        cuerpo = {"type": tipo, "sequence_number": self.seq, **payload}
        self.seq += 1
        escribir(f"event: {tipo}\ndata: {json.dumps(cuerpo, ensure_ascii=False)}\n\n".encode())

    def _identidad(self, slot: dict) -> dict:
        return identidad_llamada(slot["name"], self.peticion.get("tools"))

    def _cerrar_mensaje_si_abierto(self, escribir: Callable[[bytes], None]) -> None:
        if self.msg_item_id is None or self.msg_cerrado:
            return
        idx = self.msg_output_index
        item = {
            "id": self.msg_item_id,
            "type": "message",
            "status": "completed",
            "role": "assistant",
            "content": [{"type": "output_text", "text": self.texto, "annotations": []}],
        }
        self._emit(escribir, "response.output_text.done", {
            "item_id": self.msg_item_id,
            "output_index": idx,
            "content_index": 0,
            "text": self.texto,
            "logprobs": [],
        })
        self._emit(escribir, "response.content_part.done", {
            "item_id": self.msg_item_id,
            "output_index": idx,
            "content_index": 0,
            "part": {"type": "output_text", "text": self.texto, "annotations": []},
        })
        self._emit(escribir, "response.output_item.done", {
            "output_index": idx,
            "item": item,
        })
        self.output_items.append(item)
        self.msg_cerrado = True

    def _en_curso(self) -> dict:
        return {"response": construir_objeto_response(
            sid=self.sid,
            modelo=self.modelo,
            status="in_progress",
            output=[],
            texto="",
            tools=self.peticion.get("tools") or [],
            tool_choice=self.peticion.get("tool_choice") or "auto",
            created_at=self.created_at,
        )}

    def iniciar(self, escribir: Callable[[bytes], None]) -> None:
        self._emit(escribir, "response.created", self._en_curso())
        self._emit(escribir, "response.in_progress", self._en_curso())

    def latido(self, escribir: Callable[[bytes], None]) -> None:
        # Codex solo cuenta como actividad un evento completo, no un comentario SSE.
        self._emit(escribir, "response.in_progress", self._en_curso())

    def procesar(self, evento: dict, escribir: Callable[[bytes], None]) -> tuple[bool, bool]:
        """Devuelve (tuvo_primer_token, detener)."""
        if evento.get("error"):
            self.fallido = True
            msg = _texto_error(evento["error"])
            self._emit(escribir, "error", {"code": None, "param": None, "message": msg})
            resp_err = construir_objeto_response(
                sid=self.sid,
                modelo=self.modelo,
                status="failed",
                output=self.output_items,
                texto=self.texto,
                error={"code": "server_error", "message": msg},
                tools=self.peticion.get("tools") or [],
                tool_choice=self.peticion.get("tool_choice") or "auto",
                created_at=self.created_at,
            )
            self._emit(escribir, "response.failed", {"response": resp_err})
            return False, True

        primer_tok = False
        for r in evento.get("choices") or []:
            delta = r.get("delta") or {}
            contenido = delta.get("content")
            if contenido:
                primer_tok = True
                self.texto += contenido
                if self.msg_item_id is None:
                    self.msg_item_id = id_item_msg()
                    self.msg_output_index = self.next_output_index
                    self.next_output_index += 1
                    self._emit(escribir, "response.output_item.added", {
                        "output_index": self.msg_output_index,
                        "item": {
                            "id": self.msg_item_id,
                            "type": "message",
                            "status": "in_progress",
                            "role": "assistant",
                            "content": [],
                        },
                    })
                    self._emit(escribir, "response.content_part.added", {
                        "item_id": self.msg_item_id,
                        "output_index": self.msg_output_index,
                        "content_index": 0,
                        "part": {"type": "output_text", "text": "", "annotations": []},
                    })
                self._emit(escribir, "response.output_text.delta", {
                    "item_id": self.msg_item_id,
                    "output_index": self.msg_output_index,
                    "content_index": 0,
                    "delta": contenido,
                    "logprobs": [],
                })
            for tc in delta.get("tool_calls") or []:
                self._cerrar_mensaje_si_abierto(escribir)
                idx = tc.get("index") or 0
                slot = self.tool_slots.get(idx)
                if slot is None:
                    slot = {
                        "item_id": id_item_fc(),
                        "call_id": tc.get("id") or f"call_{uuid.uuid4().hex[:16]}",
                        "name": "",
                        "arguments": "",
                        "output_index": self.next_output_index,
                        "abierto": False,
                    }
                    self.next_output_index += 1
                    self.tool_slots[idx] = slot
                if tc.get("id"):
                    slot["call_id"] = tc["id"]
                fn = tc.get("function") or {}
                if fn.get("name"):
                    slot["name"] = fn["name"]
                if not slot["abierto"] and slot["name"]:
                    slot["abierto"] = True
                    self._emit(escribir, "response.output_item.added", {
                        "output_index": slot["output_index"],
                        "item": {
                            "id": slot["item_id"],
                            "type": "function_call",
                            "call_id": slot["call_id"],
                            **self._identidad(slot),
                            "arguments": "",
                            "status": "in_progress",
                        },
                    })
                if fn.get("arguments"):
                    primer_tok = True
                    slot["arguments"] += fn["arguments"]
                    if slot["abierto"]:
                        self._emit(escribir, "response.function_call_arguments.delta", {
                            "item_id": slot["item_id"],
                            "output_index": slot["output_index"],
                            "delta": fn["arguments"],
                        })
        if evento.get("usage"):
            self.uso = evento["usage"]
        return primer_tok, False

    def finalizar(self, escribir: Callable[[bytes], None]) -> None:
        if self.fallido:
            return
        self._cerrar_mensaje_si_abierto(escribir)
        for idx in sorted(self.tool_slots):
            slot = self.tool_slots[idx]
            if not slot["name"]:
                continue
            if not slot["abierto"]:
                slot["abierto"] = True
                self._emit(escribir, "response.output_item.added", {
                    "output_index": slot["output_index"],
                    "item": {
                        "id": slot["item_id"],
                        "type": "function_call",
                        "call_id": slot["call_id"],
                        **self._identidad(slot),
                        "arguments": "",
                        "status": "in_progress",
                    },
                })
            args_final = slot["arguments"] or "{}"
            self._emit(escribir, "response.function_call_arguments.done", {
                "item_id": slot["item_id"],
                "output_index": slot["output_index"],
                "name": self._identidad(slot)["name"],
                "arguments": args_final,
            })
            item = {
                "id": slot["item_id"],
                "type": "function_call",
                "call_id": slot["call_id"],
                **self._identidad(slot),
                "arguments": args_final,
                "status": "completed",
            }
            self._emit(escribir, "response.output_item.done", {
                "output_index": slot["output_index"],
                "item": item,
            })
            self.output_items.append(item)
        resp_final = construir_objeto_response(
            sid=self.sid,
            modelo=self.modelo,
            status="completed",
            output=self.output_items,
            texto=self.texto,
            uso=self.uso or {},
            tools=self.peticion.get("tools") or [],
            tool_choice=self.peticion.get("tool_choice") or "auto",
            created_at=self.created_at,
        )
        self._emit(escribir, "response.completed", {"response": resp_final})


class AdaptadorAnthropicStream:
    """Traduce stream SSE de Chat Completions a Anthropic Messages con índices secuenciales desde 0."""

    content_type = "text/event-stream; charset=utf-8"

    def __init__(self, peticion: dict) -> None:
        self.modelo = peticion["model"]
        self.sid = id_mensaje()
        self.next_index = 0
        self.bloque_activo: int | None = None
        self.texto_index: int | None = None
        self.tool_slots: dict[int, dict] = {}
        self.uso: dict | None = None
        self.finish: str | None = None
        self.fallido = False

    def _emit(self, escribir: Callable[[bytes], None], tipo: str, objeto: dict) -> None:
        escribir(f"event: {tipo}\ndata: {json.dumps(objeto, ensure_ascii=False)}\n\n".encode())

    def _cerrar_bloque_activo(self, escribir: Callable[[bytes], None]) -> None:
        if self.bloque_activo is not None:
            self._emit(escribir, "content_block_stop", {
                "type": "content_block_stop",
                "index": self.bloque_activo,
            })
            self.bloque_activo = None

    def iniciar(self, escribir: Callable[[bytes], None]) -> None:
        self._emit(escribir, "message_start", {
            "type": "message_start",
            "message": {
                "id": self.sid,
                "type": "message",
                "role": "assistant",
                "model": self.modelo,
                "content": [],
                "stop_reason": None,
                "stop_sequence": None,
                "usage": {"input_tokens": 0, "output_tokens": 0},
            },
        })

    def latido(self, escribir: Callable[[bytes], None]) -> None:
        self._emit(escribir, "ping", {"type": "ping"})

    def procesar(self, evento: dict, escribir: Callable[[bytes], None]) -> tuple[bool, bool]:
        if evento.get("error"):
            self.fallido = True
            self._emit(escribir, "error", {
                "type": "error",
                "error": {"type": "api_error", "message": _texto_error(evento["error"])},
            })
            return False, True

        primer_tok = False
        for r in evento.get("choices") or []:
            delta = r.get("delta") or {}
            contenido = delta.get("content")
            if contenido:
                primer_tok = True
                if self.texto_index is None:
                    self._cerrar_bloque_activo(escribir)
                    self.texto_index = self.next_index
                    self.next_index += 1
                    self.bloque_activo = self.texto_index
                    self._emit(escribir, "content_block_start", {
                        "type": "content_block_start",
                        "index": self.texto_index,
                        "content_block": {"type": "text", "text": ""},
                    })
                self._emit(escribir, "content_block_delta", {
                    "type": "content_block_delta",
                    "index": self.texto_index,
                    "delta": {"type": "text_delta", "text": contenido},
                })
            for tc in delta.get("tool_calls") or []:
                idx = tc.get("index") or 0
                slot = self.tool_slots.setdefault(
                    idx, {"id": None, "name": None, "args_pendientes": "", "bloque": None}
                )
                if tc.get("id"):
                    slot["id"] = tc["id"]
                fn = tc.get("function") or {}
                if fn.get("name"):
                    slot["name"] = fn["name"]
                if slot["bloque"] is None and slot["name"]:
                    self._cerrar_bloque_activo(escribir)
                    slot["id"] = slot["id"] or f"toolu_{uuid.uuid4().hex[:16]}"
                    slot["bloque"] = self.next_index
                    self.next_index += 1
                    self.bloque_activo = slot["bloque"]
                    self._emit(escribir, "content_block_start", {
                        "type": "content_block_start",
                        "index": slot["bloque"],
                        "content_block": {
                            "type": "tool_use",
                            "id": slot["id"],
                            "name": slot["name"],
                            "input": {},
                        },
                    })
                    if slot["args_pendientes"]:
                        self._emit(escribir, "content_block_delta", {
                            "type": "content_block_delta",
                            "index": slot["bloque"],
                            "delta": {
                                "type": "input_json_delta",
                                "partial_json": slot["args_pendientes"],
                            },
                        })
                        slot["args_pendientes"] = ""
                if fn.get("arguments"):
                    primer_tok = True
                    if slot["bloque"] is not None:
                        self._emit(escribir, "content_block_delta", {
                            "type": "content_block_delta",
                            "index": slot["bloque"],
                            "delta": {
                                "type": "input_json_delta",
                                "partial_json": fn["arguments"],
                            },
                        })
                    else:
                        slot["args_pendientes"] += fn["arguments"]
            fin = r.get("finish_reason")
            if fin:
                self.finish = fin
        if evento.get("usage"):
            self.uso = evento["usage"]
        return primer_tok, False

    def finalizar(self, escribir: Callable[[bytes], None]) -> None:
        if self.fallido:
            return
        self._cerrar_bloque_activo(escribir)
        self._emit(escribir, "message_delta", {
            "type": "message_delta",
            "delta": {
                "stop_reason": stop_reason_anthropic(self.finish),
                "stop_sequence": None,
            },
            "usage": {
                "input_tokens": int((self.uso or {}).get("prompt_tokens") or 0),
                "output_tokens": int((self.uso or {}).get("completion_tokens") or 0),
            },
        })
        self._emit(escribir, "message_stop", {"type": "message_stop"})


class AdaptadorOllamaChatStream:
    """Traduce stream SSE de Chat Completions a NDJSON de Ollama /api/chat."""

    content_type = "application/x-ndjson"

    def __init__(self, peticion: dict) -> None:
        self.modelo = peticion["model"]
        self.tool_slots: dict[int, dict] = {}
        self.uso: dict | None = None
        self.finish: str | None = None
        self.fallido = False

    def _emit(self, escribir: Callable[[bytes], None], linea: dict) -> None:
        escribir((json.dumps(linea, ensure_ascii=False) + "\n").encode())

    def iniciar(self, escribir: Callable[[bytes], None]) -> None:
        pass

    def latido(self, escribir: Callable[[bytes], None]) -> None:
        pass

    def procesar(self, evento: dict, escribir: Callable[[bytes], None]) -> tuple[bool, bool]:
        if evento.get("error"):
            self.fallido = True
            self._emit(escribir, {"error": _texto_error(evento["error"])})
            return False, True
        primer_tok = False
        for r in evento.get("choices") or []:
            delta = r.get("delta") or {}
            contenido = delta.get("content")
            if contenido:
                primer_tok = True
                self._emit(escribir, {
                    "model": self.modelo,
                    "created_at": iso_utc_ahora(),
                    "message": {"role": "assistant", "content": contenido},
                    "done": False,
                })
            for tc in delta.get("tool_calls") or []:
                idx = tc.get("index") or 0
                slot = self.tool_slots.setdefault(idx, {"id": None, "name": None, "arguments": ""})
                if tc.get("id"):
                    slot["id"] = tc["id"]
                fn = tc.get("function") or {}
                if fn.get("name"):
                    slot["name"] = fn["name"]
                if fn.get("arguments"):
                    primer_tok = True
                    slot["arguments"] += fn["arguments"]
            fin = r.get("finish_reason")
            if fin:
                self.finish = fin
        if evento.get("usage"):
            self.uso = evento["usage"]
        return primer_tok, False

    def finalizar(self, escribir: Callable[[bytes], None]) -> None:
        if self.fallido:
            return
        if self.tool_slots:
            tc_salida = [
                {
                    "type": "function",
                    "function": {
                        "name": s.get("name") or "",
                        "arguments": _argumentos_a_dict(s["arguments"]),
                    },
                }
                for _, s in sorted(self.tool_slots.items())
            ]
            self._emit(escribir, {
                "model": self.modelo,
                "created_at": iso_utc_ahora(),
                "message": {"role": "assistant", "content": "", "tool_calls": tc_salida},
                "done": False,
            })
        uso = self.uso or {}
        self._emit(escribir, {
            "model": self.modelo,
            "created_at": iso_utc_ahora(),
            "message": {"role": "assistant", "content": ""},
            "done": True,
            "done_reason": done_reason_ollama(self.finish),
            "prompt_eval_count": int(uso.get("prompt_tokens") or 0),
            "eval_count": int(uso.get("completion_tokens") or 0),
        })


class AdaptadorOllamaGenerateStream:
    """Traduce stream SSE de Chat Completions a NDJSON de Ollama /api/generate."""

    content_type = "application/x-ndjson"

    def __init__(self, peticion: dict) -> None:
        self.modelo = peticion["model"]
        self.uso: dict | None = None
        self.finish: str | None = None
        self.fallido = False

    def _emit(self, escribir: Callable[[bytes], None], linea: dict) -> None:
        escribir((json.dumps(linea, ensure_ascii=False) + "\n").encode())

    def iniciar(self, escribir: Callable[[bytes], None]) -> None:
        pass

    def latido(self, escribir: Callable[[bytes], None]) -> None:
        pass

    def procesar(self, evento: dict, escribir: Callable[[bytes], None]) -> tuple[bool, bool]:
        if evento.get("error"):
            self.fallido = True
            self._emit(escribir, {"error": _texto_error(evento["error"])})
            return False, True
        primer_tok = False
        for r in evento.get("choices") or []:
            delta = r.get("delta") or {}
            contenido = delta.get("content")
            if contenido:
                primer_tok = True
                self._emit(escribir, {
                    "model": self.modelo,
                    "created_at": iso_utc_ahora(),
                    "response": contenido,
                    "done": False,
                })
            fin = r.get("finish_reason")
            if fin:
                self.finish = fin
        if evento.get("usage"):
            self.uso = evento["usage"]
        return primer_tok, False

    def finalizar(self, escribir: Callable[[bytes], None]) -> None:
        if self.fallido:
            return
        uso = self.uso or {}
        self._emit(escribir, {
            "model": self.modelo,
            "created_at": iso_utc_ahora(),
            "response": "",
            "done": True,
            "done_reason": done_reason_ollama(self.finish),
            "prompt_eval_count": int(uso.get("prompt_tokens") or 0),
            "eval_count": int(uso.get("completion_tokens") or 0),
        })


# ---------------------------------------------------------------------------
# Motor de stream genérico (sin copias entre protocolos)
# ---------------------------------------------------------------------------

def ejecutar_stream(
    handler,
    cuerpo_chat: bytes,
    ruta_http: str,
    ruta_metrica: str,
    adaptador,
    fallback_json: Callable[[dict], dict],
    t0: float,
    extra_headers: dict[str, str] | None = None,
) -> None:
    """Ejecuta cualquier stream traducido contra /v1/chat/completions del gateway."""
    conn, resp = handler._gateway.abrir("POST", "/v1/chat/completions", cuerpo_chat)
    ttft: float | None = None
    try:
        estatus = resp.status
        ct = resp.getheader("Content-Type") or ""
        if estatus != 200:
            cuerpo = resp.read()
            handler._error_desde_gateway(estatus, cuerpo, ruta_http, ruta_metrica, t0)
            return
        if "text/event-stream" not in ct:
            cuerpo = resp.read()
            try:
                chat_resp = json.loads(cuerpo)
            except Exception:
                handler._error_protocolo(
                    502, ruta_http, "el servicio local devolvió una respuesta que Brida no entiende", ruta_metrica=ruta_metrica, t0=t0
                )
                return
            uso = chat_resp.get("usage") or {}
            handler._registrar_metricas(
                ruta_metrica,
                t0,
                prompt=uso.get("prompt_tokens") or None,
                completion=uso.get("completion_tokens") or None,
                codigo=200,
            )
            handler._escribir_json(200, fallback_json(chat_resp), headers=extra_headers)
            return

        handler.send_response(200)
        handler.send_header("Content-Type", adaptador.content_type)
        handler.send_header("Cache-Control", "no-cache")
        handler.send_header("Transfer-Encoding", "chunked")
        for k, v in (extra_headers or {}).items():
            handler.send_header(k, v)
        handler.end_headers()

        ultima_escritura = time.monotonic()

        def escribir(datos: bytes) -> None:
            nonlocal ultima_escritura
            handler._chunked_write(datos)
            ultima_escritura = time.monotonic()

        adaptador.iniciar(escribir)
        for evento in eventos_chunked(resp):
            if evento is not None:
                primer_tok, detener = adaptador.procesar(evento, escribir)
                if primer_tok and ttft is None:
                    ttft = time.time() - t0
                if detener:
                    break
            if time.monotonic() - ultima_escritura >= SEGUNDOS_LATIDO:
                adaptador.latido(escribir)
        adaptador.finalizar(handler._chunked_write)
        handler._chunked_fin()
        uso = getattr(adaptador, "uso", None) or {}
        codigo_final = 502 if getattr(adaptador, "fallido", False) else 200
        handler._registrar_metricas(
            ruta_metrica,
            t0,
            ttft=ttft,
            prompt=uso.get("prompt_tokens") or None,
            completion=uso.get("completion_tokens") or None,
            codigo=codigo_final,
        )
    except Exception as exc:
        if not getattr(adaptador, "fallido", False):
            try:
                adaptador.procesar(
                    {"error": {"message": f"conexión con el servicio local interrumpida: {exc}"}},
                    handler._chunked_write,
                )
            except Exception:
                pass
        try:
            handler._chunked_fin()
        except Exception:
            pass
        uso = getattr(adaptador, "uso", None) or {}
        handler._registrar_metricas(
            ruta_metrica,
            t0,
            ttft=ttft,
            prompt=uso.get("prompt_tokens") or None,
            completion=uso.get("completion_tokens") or None,
            codigo=502,
        )
    finally:
        try:
            resp.close()
        finally:
            conn.close()
