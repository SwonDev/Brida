//! Parsing SSE incremental y motor de stream genérico para `OpenAI` Responses, Anthropic y Ollama.

use std::cell::Cell;
use std::collections::BTreeMap;
use std::io;
use std::time::{Duration, Instant};

use brida_nucleo::json_py::{verdadero, volcar};
use serde_json::{Map, Value, json};

use crate::unificada::http::{CierreConexion, ConexionHttp, Gateway, RespuestaGateway};
use crate::unificada::traduccion::{
    ParamsResponse, argumentos_a_dict, construir_objeto_response, done_reason_ollama, entero_uso,
    entero_uso_positivo, epoch_segundos, id_item_fc, id_item_msg, id_llamada, id_mensaje,
    id_respuesta, id_toolu, identidad_llamada, iso_utc_ahora, item_llamada, stop_reason_anthropic,
};

/// Los clientes cortan una respuesta que lleva demasiado tiempo callada. Mientras el modelo se
/// carga o razona no hay texto que enviar, así que se les avisa como mucho cada este tiempo.
const LATIDO: Duration = Duration::from_secs(5);

/// Analiza un bloque SSE (`data:` / `event:`) y devuelve el objeto JSON si es válido y no es `[DONE]`.
pub(crate) fn parsear_bloque_sse(bloque: &[u8]) -> Option<Map<String, Value>> {
    let mut lineas_data: Vec<&[u8]> = Vec::new();
    let mut tipo: Option<String> = None;
    for linea in bloque.split(|b| *b == b'\n') {
        let t = linea.trim_ascii();
        if t.is_empty() || t.starts_with(b":") {
            continue;
        }
        if let Some(resto) = t.strip_prefix(b"data:") {
            lineas_data.push(resto.trim_ascii());
        } else if let Some(resto) = t.strip_prefix(b"event:") {
            tipo = Some(String::from_utf8_lossy(resto).trim().to_owned());
        }
    }
    if lineas_data.is_empty() {
        return None;
    }
    let unido = lineas_data.join(&b'\n');
    let raw = String::from_utf8_lossy(&unido);
    if raw == "[DONE]" {
        return None;
    }
    let Value::Object(mut objeto) = serde_json::from_str::<Value>(&raw).ok()? else {
        return None;
    };
    if let Some(ev) = tipo
        && !ev.is_empty()
    {
        objeto.insert("_event".to_owned(), Value::String(ev));
    }
    Some(objeto)
}

/// Busca la primera ocurrencia de `\n\n` en `buf`.
pub(crate) fn buscar_doble_salto(buf: &[u8]) -> Option<usize> {
    buf.windows(2).position(|w| w == b"\n\n")
}

fn texto_error(err: Option<&Value>) -> String {
    match err {
        Some(Value::Object(m)) => {
            if let Some(msg) = m.get("message")
                && verdadero(Some(msg))
            {
                crate::py::texto_de(Some(msg))
            } else {
                crate::py::texto_de(err)
            }
        }
        other if verdadero(other) => crate::py::texto_de(other),
        _ => "error en el servicio local".to_owned(),
    }
}

/// Interfaz común de los cuatro adaptadores de stream (Responses, Anthropic, Ollama chat/generate).
pub(crate) trait AdaptadorStream {
    fn content_type(&self) -> &'static str;
    fn iniciar(&mut self, escribir: &mut dyn FnMut(&[u8]) -> io::Result<()>) -> io::Result<()>;
    /// Avisa al cliente de que la respuesta sigue viva; los protocolos sin aviso no envían nada.
    fn latido(&mut self, _escribir: &mut dyn FnMut(&[u8]) -> io::Result<()>) -> io::Result<()> {
        Ok(())
    }
    fn procesar(
        &mut self,
        evento: &Map<String, Value>,
        escribir: &mut dyn FnMut(&[u8]) -> io::Result<()>,
    ) -> io::Result<(bool, bool)>;
    fn finalizar(&mut self, escribir: &mut dyn FnMut(&[u8]) -> io::Result<()>) -> io::Result<()>;
    fn uso(&self) -> Option<&Map<String, Value>>;
    fn fallido(&self) -> bool;
}

// ---------------------------------------------------------------------------
// OpenAI Responses API stream
// ---------------------------------------------------------------------------

#[derive(Debug)]
struct SlotToolResponses {
    item_id: String,
    call_id: String,
    name: String,
    arguments: String,
    output_index: i64,
    abierto: bool,
}

/// Traduce stream SSE de Chat Completions a `OpenAI` Responses API.
#[derive(Debug)]
pub(crate) struct AdaptadorResponsesStream {
    modelo: String,
    tools: Value,
    tool_choice: Value,
    sid: String,
    created_at: i64,
    seq: i64,
    next_output_index: i64,
    msg_item_id: Option<String>,
    msg_output_index: Option<i64>,
    msg_cerrado: bool,
    texto: String,
    tool_slots: BTreeMap<i64, SlotToolResponses>,
    uso: Option<Map<String, Value>>,
    fallido: bool,
    output_items: Vec<Value>,
}

impl AdaptadorResponsesStream {
    pub(crate) fn nuevo(peticion: &Map<String, Value>) -> Self {
        let modelo = peticion
            .get("model")
            .and_then(Value::as_str)
            .unwrap_or("")
            .to_owned();
        let tools = peticion
            .get("tools")
            .filter(|v| verdadero(Some(v)))
            .cloned()
            .unwrap_or_else(|| Value::Array(Vec::new()));
        let tool_choice = peticion
            .get("tool_choice")
            .filter(|v| verdadero(Some(v)))
            .cloned()
            .unwrap_or_else(|| Value::String("auto".to_owned()));
        Self {
            modelo,
            tools,
            tool_choice,
            sid: id_respuesta(),
            created_at: epoch_segundos(),
            seq: 0,
            next_output_index: 0,
            msg_item_id: None,
            msg_output_index: None,
            msg_cerrado: false,
            texto: String::new(),
            tool_slots: BTreeMap::new(),
            uso: None,
            fallido: false,
            output_items: Vec::new(),
        }
    }

    fn en_curso(&self) -> Map<String, Value> {
        let respuesta = construir_objeto_response(ParamsResponse {
            sid: &self.sid,
            modelo: &self.modelo,
            status: "in_progress",
            output: Vec::new(),
            texto: "",
            uso: None,
            tools: self.tools.clone(),
            tool_choice: self.tool_choice.clone(),
            error: None,
            created_at: self.created_at,
        });
        Map::from_iter([("response".to_owned(), respuesta)])
    }

    fn emit(
        &mut self,
        escribir: &mut dyn FnMut(&[u8]) -> io::Result<()>,
        tipo: &str,
        payload: Map<String, Value>,
    ) -> io::Result<()> {
        let mut cuerpo = Map::new();
        cuerpo.insert("type".to_owned(), Value::String(tipo.to_owned()));
        cuerpo.insert("sequence_number".to_owned(), Value::from(self.seq));
        for (k, v) in payload {
            cuerpo.insert(k, v);
        }
        self.seq += 1;
        let linea = format!(
            "event: {tipo}\ndata: {}\n\n",
            volcar(&Value::Object(cuerpo))
        );
        escribir(linea.as_bytes())
    }

    fn cerrar_mensaje_si_abierto(
        &mut self,
        escribir: &mut dyn FnMut(&[u8]) -> io::Result<()>,
    ) -> io::Result<()> {
        let Some(item_id) = self.msg_item_id.clone() else {
            return Ok(());
        };
        if self.msg_cerrado {
            return Ok(());
        }
        let idx = self.msg_output_index.unwrap_or(0);
        let item = json!({
            "id": item_id,
            "type": "message",
            "status": "completed",
            "role": "assistant",
            "content": [{ "type": "output_text", "text": self.texto, "annotations": [] }],
        });
        let mut p1 = Map::new();
        p1.insert("item_id".to_owned(), Value::String(item_id.clone()));
        p1.insert("output_index".to_owned(), Value::from(idx));
        p1.insert("content_index".to_owned(), Value::from(0));
        p1.insert("text".to_owned(), Value::String(self.texto.clone()));
        p1.insert("logprobs".to_owned(), Value::Array(Vec::new()));
        self.emit(escribir, "response.output_text.done", p1)?;

        let mut p2 = Map::new();
        p2.insert("item_id".to_owned(), Value::String(item_id));
        p2.insert("output_index".to_owned(), Value::from(idx));
        p2.insert("content_index".to_owned(), Value::from(0));
        p2.insert(
            "part".to_owned(),
            json!({ "type": "output_text", "text": self.texto, "annotations": [] }),
        );
        self.emit(escribir, "response.content_part.done", p2)?;

        let mut p3 = Map::new();
        p3.insert("output_index".to_owned(), Value::from(idx));
        p3.insert("item".to_owned(), item.clone());
        self.emit(escribir, "response.output_item.done", p3)?;

        self.output_items.push(item);
        self.msg_cerrado = true;
        Ok(())
    }
    fn procesar_contenido(
        &mut self,
        contenido: &str,
        escribir: &mut dyn FnMut(&[u8]) -> io::Result<()>,
    ) -> io::Result<()> {
        self.texto.push_str(contenido);
        if self.msg_item_id.is_none() {
            let item_id = id_item_msg();
            let out_idx = self.next_output_index;
            self.next_output_index += 1;
            self.msg_item_id = Some(item_id.clone());
            self.msg_output_index = Some(out_idx);

            let mut pa = Map::new();
            pa.insert("output_index".to_owned(), Value::from(out_idx));
            pa.insert(
                "item".to_owned(),
                json!({
                    "id": item_id,
                    "type": "message",
                    "status": "in_progress",
                    "role": "assistant",
                    "content": [],
                }),
            );
            self.emit(escribir, "response.output_item.added", pa)?;

            let mut pp = Map::new();
            pp.insert("item_id".to_owned(), Value::String(item_id));
            pp.insert("output_index".to_owned(), Value::from(out_idx));
            pp.insert("content_index".to_owned(), Value::from(0));
            pp.insert(
                "part".to_owned(),
                json!({ "type": "output_text", "text": "", "annotations": [] }),
            );
            self.emit(escribir, "response.content_part.added", pp)?;
        }
        if let (Some(item_id), Some(out_idx)) = (self.msg_item_id.clone(), self.msg_output_index) {
            let mut pd = Map::new();
            pd.insert("item_id".to_owned(), Value::String(item_id));
            pd.insert("output_index".to_owned(), Value::from(out_idx));
            pd.insert("content_index".to_owned(), Value::from(0));
            pd.insert("delta".to_owned(), Value::String(contenido.to_owned()));
            pd.insert("logprobs".to_owned(), Value::Array(Vec::new()));
            self.emit(escribir, "response.output_text.delta", pd)?;
        }
        Ok(())
    }

    fn procesar_tool_call(
        &mut self,
        tc: &Value,
        escribir: &mut dyn FnMut(&[u8]) -> io::Result<()>,
    ) -> io::Result<bool> {
        self.cerrar_mensaje_si_abierto(escribir)?;
        let idx = entero_uso(tc.get("index"));
        let next_idx = &mut self.next_output_index;
        let slot = self.tool_slots.entry(idx).or_insert_with(|| {
            let out_idx = *next_idx;
            *next_idx += 1;
            SlotToolResponses {
                item_id: id_item_fc(),
                call_id: tc
                    .get("id")
                    .and_then(Value::as_str)
                    .filter(|s| !s.is_empty())
                    .map_or_else(|| id_llamada(16), str::to_owned),
                name: String::new(),
                arguments: String::new(),
                output_index: out_idx,
                abierto: false,
            }
        });
        if let Some(id) = tc.get("id").and_then(Value::as_str)
            && !id.is_empty()
        {
            id.clone_into(&mut slot.call_id);
        }
        let fn_obj = tc.get("function").and_then(Value::as_object);
        if let Some(nombre) = fn_obj.and_then(|f| f.get("name")).and_then(Value::as_str)
            && !nombre.is_empty()
        {
            nombre.clone_into(&mut slot.name);
        }
        let emitir_added = if !slot.abierto && !slot.name.is_empty() {
            slot.abierto = true;
            Some((
                slot.output_index,
                slot.item_id.clone(),
                slot.call_id.clone(),
                slot.name.clone(),
            ))
        } else {
            None
        };
        let mut primer_tok = false;
        let emitir_delta = if let Some(args) = fn_obj
            .and_then(|f| f.get("arguments"))
            .and_then(Value::as_str)
            && !args.is_empty()
        {
            primer_tok = true;
            slot.arguments.push_str(args);
            if slot.abierto {
                Some((slot.item_id.clone(), slot.output_index, args.to_owned()))
            } else {
                None
            }
        } else {
            None
        };
        if let Some((out_idx, item_id, call_id, name)) = emitir_added {
            let mut pa = Map::new();
            pa.insert("output_index".to_owned(), Value::from(out_idx));
            pa.insert(
                "item".to_owned(),
                item_llamada(
                    &item_id,
                    &json!(call_id),
                    identidad_llamada(&json!(name), &self.tools),
                    "",
                    "in_progress",
                ),
            );
            self.emit(escribir, "response.output_item.added", pa)?;
        }
        if let Some((item_id, out_idx, args)) = emitir_delta {
            let mut pd = Map::new();
            pd.insert("item_id".to_owned(), Value::String(item_id));
            pd.insert("output_index".to_owned(), Value::from(out_idx));
            pd.insert("delta".to_owned(), Value::String(args));
            self.emit(escribir, "response.function_call_arguments.delta", pd)?;
        }
        Ok(primer_tok)
    }
}

impl AdaptadorStream for AdaptadorResponsesStream {
    fn content_type(&self) -> &'static str {
        "text/event-stream; charset=utf-8"
    }

    fn iniciar(&mut self, escribir: &mut dyn FnMut(&[u8]) -> io::Result<()>) -> io::Result<()> {
        self.emit(escribir, "response.created", self.en_curso())?;
        self.emit(escribir, "response.in_progress", self.en_curso())
    }

    fn latido(&mut self, escribir: &mut dyn FnMut(&[u8]) -> io::Result<()>) -> io::Result<()> {
        // Codex solo cuenta como actividad un evento completo, no un comentario SSE.
        self.emit(escribir, "response.in_progress", self.en_curso())
    }

    fn procesar(
        &mut self,
        evento: &Map<String, Value>,
        escribir: &mut dyn FnMut(&[u8]) -> io::Result<()>,
    ) -> io::Result<(bool, bool)> {
        if verdadero(evento.get("error")) {
            self.fallido = true;
            let msg = texto_error(evento.get("error"));
            let mut pe = Map::new();
            pe.insert("code".to_owned(), Value::Null);
            pe.insert("param".to_owned(), Value::Null);
            pe.insert("message".to_owned(), Value::String(msg.clone()));
            self.emit(escribir, "error", pe)?;

            let resp_err = construir_objeto_response(ParamsResponse {
                sid: &self.sid,
                modelo: &self.modelo,
                status: "failed",
                output: self.output_items.clone(),
                texto: &self.texto,
                uso: None,
                tools: self.tools.clone(),
                tool_choice: self.tool_choice.clone(),
                error: Some(json!({ "code": "server_error", "message": msg })),
                created_at: self.created_at,
            });
            let mut pf = Map::new();
            pf.insert("response".to_owned(), resp_err);
            self.emit(escribir, "response.failed", pf)?;
            return Ok((false, true));
        }

        let mut primer_tok = false;
        if let Some(choices) = evento.get("choices").and_then(Value::as_array) {
            for r in choices {
                let Some(delta) = r.get("delta").and_then(Value::as_object) else {
                    continue;
                };
                if let Some(contenido) = delta.get("content").and_then(Value::as_str)
                    && !contenido.is_empty()
                {
                    primer_tok = true;
                    self.procesar_contenido(contenido, escribir)?;
                }
                if let Some(tcs) = delta.get("tool_calls").and_then(Value::as_array) {
                    for tc in tcs {
                        if self.procesar_tool_call(tc, escribir)? {
                            primer_tok = true;
                        }
                    }
                }
            }
        }
        if let Some(u) = evento.get("usage").and_then(Value::as_object)
            && !u.is_empty()
        {
            self.uso = Some(u.clone());
        }
        Ok((primer_tok, false))
    }

    fn finalizar(&mut self, escribir: &mut dyn FnMut(&[u8]) -> io::Result<()>) -> io::Result<()> {
        if self.fallido {
            return Ok(());
        }
        self.cerrar_mensaje_si_abierto(escribir)?;
        let claves: Vec<i64> = self.tool_slots.keys().copied().collect();
        for idx in claves {
            let Some(slot) = self.tool_slots.get_mut(&idx) else {
                continue;
            };
            if slot.name.is_empty() {
                continue;
            }
            let necesita_abrir = !slot.abierto;
            if necesita_abrir {
                slot.abierto = true;
            }
            let item_id = slot.item_id.clone();
            let call_id = json!(slot.call_id);
            let identidad = identidad_llamada(&json!(slot.name), &self.tools);
            let out_idx = slot.output_index;
            let args_final = if slot.arguments.is_empty() {
                "{}".to_owned()
            } else {
                slot.arguments.clone()
            };
            if necesita_abrir {
                let mut pa = Map::new();
                pa.insert("output_index".to_owned(), Value::from(out_idx));
                pa.insert(
                    "item".to_owned(),
                    item_llamada(&item_id, &call_id, identidad.clone(), "", "in_progress"),
                );
                self.emit(escribir, "response.output_item.added", pa)?;
            }
            let mut pd = Map::new();
            pd.insert("item_id".to_owned(), Value::String(item_id.clone()));
            pd.insert("output_index".to_owned(), Value::from(out_idx));
            pd.insert("name".to_owned(), identidad["name"].clone());
            pd.insert("arguments".to_owned(), Value::String(args_final.clone()));
            self.emit(escribir, "response.function_call_arguments.done", pd)?;

            let item = item_llamada(&item_id, &call_id, identidad, &args_final, "completed");
            let mut po = Map::new();
            po.insert("output_index".to_owned(), Value::from(out_idx));
            po.insert("item".to_owned(), item.clone());
            self.emit(escribir, "response.output_item.done", po)?;
            self.output_items.push(item);
        }
        let uso_vacio = Map::new();
        let resp_final = construir_objeto_response(ParamsResponse {
            sid: &self.sid,
            modelo: &self.modelo,
            status: "completed",
            output: self.output_items.clone(),
            texto: &self.texto,
            uso: Some(self.uso.as_ref().unwrap_or(&uso_vacio)),
            tools: self.tools.clone(),
            tool_choice: self.tool_choice.clone(),
            error: None,
            created_at: self.created_at,
        });
        let mut pc = Map::new();
        pc.insert("response".to_owned(), resp_final);
        self.emit(escribir, "response.completed", pc)
    }

    fn uso(&self) -> Option<&Map<String, Value>> {
        self.uso.as_ref()
    }

    fn fallido(&self) -> bool {
        self.fallido
    }
}

// ---------------------------------------------------------------------------
// Anthropic Messages API stream
// ---------------------------------------------------------------------------

#[derive(Debug, Default)]
struct SlotToolAnthropic {
    id: Option<String>,
    name: Option<String>,
    args_pendientes: String,
    bloque: Option<i64>,
}

/// Traduce stream SSE de Chat Completions a Anthropic Messages con índices secuenciales desde 0.
#[derive(Debug)]
pub(crate) struct AdaptadorAnthropicStream {
    modelo: String,
    sid: String,
    next_index: i64,
    bloque_activo: Option<i64>,
    texto_index: Option<i64>,
    tool_slots: BTreeMap<i64, SlotToolAnthropic>,
    uso: Option<Map<String, Value>>,
    finish: Option<String>,
    fallido: bool,
}

impl AdaptadorAnthropicStream {
    pub(crate) fn nuevo(peticion: &Map<String, Value>) -> Self {
        let modelo = peticion
            .get("model")
            .and_then(Value::as_str)
            .unwrap_or("")
            .to_owned();
        Self {
            modelo,
            sid: id_mensaje(),
            next_index: 0,
            bloque_activo: None,
            texto_index: None,
            tool_slots: BTreeMap::new(),
            uso: None,
            finish: None,
            fallido: false,
        }
    }

    fn emit(
        escribir: &mut dyn FnMut(&[u8]) -> io::Result<()>,
        tipo: &str,
        objeto: &Value,
    ) -> io::Result<()> {
        let linea = format!("event: {tipo}\ndata: {}\n\n", volcar(objeto));
        escribir(linea.as_bytes())
    }

    fn cerrar_bloque_activo(
        &mut self,
        escribir: &mut dyn FnMut(&[u8]) -> io::Result<()>,
    ) -> io::Result<()> {
        if let Some(idx) = self.bloque_activo.take() {
            Self::emit(
                escribir,
                "content_block_stop",
                &json!({ "type": "content_block_stop", "index": idx }),
            )?;
        }
        Ok(())
    }
    fn procesar_tool_call(
        &mut self,
        tc: &Value,
        escribir: &mut dyn FnMut(&[u8]) -> io::Result<()>,
    ) -> io::Result<bool> {
        let idx = entero_uso(tc.get("index"));
        let slot = self.tool_slots.entry(idx).or_default();
        if let Some(id) = tc.get("id").and_then(Value::as_str)
            && !id.is_empty()
        {
            slot.id = Some(id.to_owned());
        }
        let fn_obj = tc.get("function").and_then(Value::as_object);
        if let Some(nombre) = fn_obj.and_then(|f| f.get("name")).and_then(Value::as_str)
            && !nombre.is_empty()
        {
            slot.name = Some(nombre.to_owned());
        }
        let abrir = slot.bloque.is_none() && slot.name.is_some();
        if abrir {
            self.cerrar_bloque_activo(escribir)?;
            let bloque_idx = self.next_index;
            self.next_index += 1;
            self.bloque_activo = Some(bloque_idx);
            if let Some(slot) = self.tool_slots.get_mut(&idx) {
                let id = slot.id.get_or_insert_with(id_toolu).clone();
                let name = slot.name.clone().unwrap_or_default();
                slot.bloque = Some(bloque_idx);
                Self::emit(
                    escribir,
                    "content_block_start",
                    &json!({
                        "type": "content_block_start",
                        "index": bloque_idx,
                        "content_block": {
                            "type": "tool_use",
                            "id": id,
                            "name": name,
                            "input": {},
                        },
                    }),
                )?;
                if !slot.args_pendientes.is_empty() {
                    let pendientes = std::mem::take(&mut slot.args_pendientes);
                    Self::emit(
                        escribir,
                        "content_block_delta",
                        &json!({
                            "type": "content_block_delta",
                            "index": bloque_idx,
                            "delta": {
                                "type": "input_json_delta",
                                "partial_json": pendientes,
                            },
                        }),
                    )?;
                }
            }
        }
        if let Some(args) = fn_obj
            .and_then(|f| f.get("arguments"))
            .and_then(Value::as_str)
            && !args.is_empty()
        {
            if let Some(slot) = self.tool_slots.get_mut(&idx) {
                if let Some(bloque_idx) = slot.bloque {
                    Self::emit(
                        escribir,
                        "content_block_delta",
                        &json!({
                            "type": "content_block_delta",
                            "index": bloque_idx,
                            "delta": {
                                "type": "input_json_delta",
                                "partial_json": args,
                            },
                        }),
                    )?;
                } else {
                    slot.args_pendientes.push_str(args);
                }
            }
            return Ok(true);
        }
        Ok(false)
    }
}

impl AdaptadorStream for AdaptadorAnthropicStream {
    fn content_type(&self) -> &'static str {
        "text/event-stream; charset=utf-8"
    }

    fn iniciar(&mut self, escribir: &mut dyn FnMut(&[u8]) -> io::Result<()>) -> io::Result<()> {
        Self::emit(
            escribir,
            "message_start",
            &json!({
                "type": "message_start",
                "message": {
                    "id": self.sid,
                    "type": "message",
                    "role": "assistant",
                    "model": self.modelo,
                    "content": [],
                    "stop_reason": Value::Null,
                    "stop_sequence": Value::Null,
                    "usage": { "input_tokens": 0, "output_tokens": 0 },
                },
            }),
        )
    }

    fn latido(&mut self, escribir: &mut dyn FnMut(&[u8]) -> io::Result<()>) -> io::Result<()> {
        Self::emit(escribir, "ping", &json!({ "type": "ping" }))
    }

    fn procesar(
        &mut self,
        evento: &Map<String, Value>,
        escribir: &mut dyn FnMut(&[u8]) -> io::Result<()>,
    ) -> io::Result<(bool, bool)> {
        if verdadero(evento.get("error")) {
            self.fallido = true;
            Self::emit(
                escribir,
                "error",
                &json!({
                    "type": "error",
                    "error": {
                        "type": "api_error",
                        "message": texto_error(evento.get("error")),
                    },
                }),
            )?;
            return Ok((false, true));
        }

        let mut primer_tok = false;
        if let Some(choices) = evento.get("choices").and_then(Value::as_array) {
            for r in choices {
                if let Some(delta) = r.get("delta").and_then(Value::as_object) {
                    if let Some(contenido) = delta.get("content").and_then(Value::as_str)
                        && !contenido.is_empty()
                    {
                        primer_tok = true;
                        let idx_texto = if let Some(i) = self.texto_index {
                            i
                        } else {
                            self.cerrar_bloque_activo(escribir)?;
                            let i = self.next_index;
                            self.next_index += 1;
                            self.texto_index = Some(i);
                            self.bloque_activo = Some(i);
                            Self::emit(
                                escribir,
                                "content_block_start",
                                &json!({
                                    "type": "content_block_start",
                                    "index": i,
                                    "content_block": { "type": "text", "text": "" },
                                }),
                            )?;
                            i
                        };
                        Self::emit(
                            escribir,
                            "content_block_delta",
                            &json!({
                                "type": "content_block_delta",
                                "index": idx_texto,
                                "delta": { "type": "text_delta", "text": contenido },
                            }),
                        )?;
                    }
                    if let Some(tcs) = delta.get("tool_calls").and_then(Value::as_array) {
                        for tc in tcs {
                            if self.procesar_tool_call(tc, escribir)? {
                                primer_tok = true;
                            }
                        }
                    }
                }
                if let Some(fin) = r.get("finish_reason").and_then(Value::as_str)
                    && !fin.is_empty()
                {
                    self.finish = Some(fin.to_owned());
                }
            }
        }
        if let Some(u) = evento.get("usage").and_then(Value::as_object)
            && !u.is_empty()
        {
            self.uso = Some(u.clone());
        }
        Ok((primer_tok, false))
    }

    fn finalizar(&mut self, escribir: &mut dyn FnMut(&[u8]) -> io::Result<()>) -> io::Result<()> {
        if self.fallido {
            return Ok(());
        }
        self.cerrar_bloque_activo(escribir)?;
        let in_tok = entero_uso(self.uso.as_ref().and_then(|u| u.get("prompt_tokens")));
        let out_tok = entero_uso(self.uso.as_ref().and_then(|u| u.get("completion_tokens")));
        Self::emit(
            escribir,
            "message_delta",
            &json!({
                "type": "message_delta",
                "delta": {
                    "stop_reason": stop_reason_anthropic(self.finish.as_deref()),
                    "stop_sequence": Value::Null,
                },
                "usage": { "input_tokens": in_tok, "output_tokens": out_tok },
            }),
        )?;
        Self::emit(escribir, "message_stop", &json!({ "type": "message_stop" }))
    }

    fn uso(&self) -> Option<&Map<String, Value>> {
        self.uso.as_ref()
    }

    fn fallido(&self) -> bool {
        self.fallido
    }
}

// ---------------------------------------------------------------------------
// Ollama /api/chat stream (NDJSON)
// ---------------------------------------------------------------------------

#[derive(Debug, Default)]
struct SlotToolOllama {
    name: String,
    arguments: String,
}

/// Traduce stream SSE de Chat Completions a NDJSON de Ollama `/api/chat`.
#[derive(Debug)]
pub(crate) struct AdaptadorOllamaChatStream {
    modelo: String,
    tool_slots: BTreeMap<i64, SlotToolOllama>,
    uso: Option<Map<String, Value>>,
    finish: Option<String>,
    fallido: bool,
}

impl AdaptadorOllamaChatStream {
    pub(crate) fn nuevo(peticion: &Map<String, Value>) -> Self {
        let modelo = peticion
            .get("model")
            .and_then(Value::as_str)
            .unwrap_or("")
            .to_owned();
        Self {
            modelo,
            tool_slots: BTreeMap::new(),
            uso: None,
            finish: None,
            fallido: false,
        }
    }

    fn emit(escribir: &mut dyn FnMut(&[u8]) -> io::Result<()>, linea: &Value) -> io::Result<()> {
        let texto = format!("{}\n", volcar(linea));
        escribir(texto.as_bytes())
    }
}

impl AdaptadorStream for AdaptadorOllamaChatStream {
    fn content_type(&self) -> &'static str {
        "application/x-ndjson"
    }

    fn iniciar(&mut self, _escribir: &mut dyn FnMut(&[u8]) -> io::Result<()>) -> io::Result<()> {
        Ok(())
    }

    fn procesar(
        &mut self,
        evento: &Map<String, Value>,
        escribir: &mut dyn FnMut(&[u8]) -> io::Result<()>,
    ) -> io::Result<(bool, bool)> {
        if verdadero(evento.get("error")) {
            self.fallido = true;
            Self::emit(
                escribir,
                &json!({ "error": texto_error(evento.get("error")) }),
            )?;
            return Ok((false, true));
        }
        let mut primer_tok = false;
        if let Some(choices) = evento.get("choices").and_then(Value::as_array) {
            for r in choices {
                if let Some(delta) = r.get("delta").and_then(Value::as_object) {
                    if let Some(contenido) = delta.get("content").and_then(Value::as_str)
                        && !contenido.is_empty()
                    {
                        primer_tok = true;
                        Self::emit(
                            escribir,
                            &json!({
                                "model": self.modelo,
                                "created_at": iso_utc_ahora(),
                                "message": { "role": "assistant", "content": contenido },
                                "done": false,
                            }),
                        )?;
                    }
                    if let Some(tcs) = delta.get("tool_calls").and_then(Value::as_array) {
                        for tc in tcs {
                            let idx = entero_uso(tc.get("index"));
                            let slot = self.tool_slots.entry(idx).or_default();
                            if let Some(fn_obj) = tc.get("function").and_then(Value::as_object) {
                                if let Some(nombre) = fn_obj.get("name").and_then(Value::as_str)
                                    && !nombre.is_empty()
                                {
                                    nombre.clone_into(&mut slot.name);
                                }
                                if let Some(args) = fn_obj.get("arguments").and_then(Value::as_str)
                                    && !args.is_empty()
                                {
                                    primer_tok = true;
                                    slot.arguments.push_str(args);
                                }
                            }
                        }
                    }
                }
                if let Some(fin) = r.get("finish_reason").and_then(Value::as_str)
                    && !fin.is_empty()
                {
                    self.finish = Some(fin.to_owned());
                }
            }
        }
        if let Some(u) = evento.get("usage").and_then(Value::as_object)
            && !u.is_empty()
        {
            self.uso = Some(u.clone());
        }
        Ok((primer_tok, false))
    }

    fn finalizar(&mut self, escribir: &mut dyn FnMut(&[u8]) -> io::Result<()>) -> io::Result<()> {
        if self.fallido {
            return Ok(());
        }
        if !self.tool_slots.is_empty() {
            let tc_salida: Vec<Value> = self
                .tool_slots
                .values()
                .map(|s| {
                    let args_val = Value::String(s.arguments.clone());
                    json!({
                        "type": "function",
                        "function": {
                            "name": s.name,
                            "arguments": argumentos_a_dict(Some(&args_val)),
                        },
                    })
                })
                .collect();
            Self::emit(
                escribir,
                &json!({
                    "model": self.modelo,
                    "created_at": iso_utc_ahora(),
                    "message": { "role": "assistant", "content": "", "tool_calls": tc_salida },
                    "done": false,
                }),
            )?;
        }
        let prompt_tok = entero_uso(self.uso.as_ref().and_then(|u| u.get("prompt_tokens")));
        let eval_tok = entero_uso(self.uso.as_ref().and_then(|u| u.get("completion_tokens")));
        Self::emit(
            escribir,
            &json!({
                "model": self.modelo,
                "created_at": iso_utc_ahora(),
                "message": { "role": "assistant", "content": "" },
                "done": true,
                "done_reason": done_reason_ollama(self.finish.as_deref()),
                "prompt_eval_count": prompt_tok,
                "eval_count": eval_tok,
            }),
        )
    }

    fn uso(&self) -> Option<&Map<String, Value>> {
        self.uso.as_ref()
    }

    fn fallido(&self) -> bool {
        self.fallido
    }
}

// ---------------------------------------------------------------------------
// Ollama /api/generate stream (NDJSON)
// ---------------------------------------------------------------------------

/// Traduce stream SSE de Chat Completions a NDJSON de Ollama `/api/generate`.
#[derive(Debug)]
pub(crate) struct AdaptadorOllamaGenerateStream {
    modelo: String,
    uso: Option<Map<String, Value>>,
    finish: Option<String>,
    fallido: bool,
}

impl AdaptadorOllamaGenerateStream {
    pub(crate) fn nuevo(peticion: &Map<String, Value>) -> Self {
        let modelo = peticion
            .get("model")
            .and_then(Value::as_str)
            .unwrap_or("")
            .to_owned();
        Self {
            modelo,
            uso: None,
            finish: None,
            fallido: false,
        }
    }

    fn emit(escribir: &mut dyn FnMut(&[u8]) -> io::Result<()>, linea: &Value) -> io::Result<()> {
        let texto = format!("{}\n", volcar(linea));
        escribir(texto.as_bytes())
    }
}

impl AdaptadorStream for AdaptadorOllamaGenerateStream {
    fn content_type(&self) -> &'static str {
        "application/x-ndjson"
    }

    fn iniciar(&mut self, _escribir: &mut dyn FnMut(&[u8]) -> io::Result<()>) -> io::Result<()> {
        Ok(())
    }

    fn procesar(
        &mut self,
        evento: &Map<String, Value>,
        escribir: &mut dyn FnMut(&[u8]) -> io::Result<()>,
    ) -> io::Result<(bool, bool)> {
        if verdadero(evento.get("error")) {
            self.fallido = true;
            Self::emit(
                escribir,
                &json!({ "error": texto_error(evento.get("error")) }),
            )?;
            return Ok((false, true));
        }
        let mut primer_tok = false;
        if let Some(choices) = evento.get("choices").and_then(Value::as_array) {
            for r in choices {
                if let Some(contenido) = r
                    .get("delta")
                    .and_then(Value::as_object)
                    .and_then(|d| d.get("content"))
                    .and_then(Value::as_str)
                    && !contenido.is_empty()
                {
                    primer_tok = true;
                    Self::emit(
                        escribir,
                        &json!({
                            "model": self.modelo,
                            "created_at": iso_utc_ahora(),
                            "response": contenido,
                            "done": false,
                        }),
                    )?;
                }
                if let Some(fin) = r.get("finish_reason").and_then(Value::as_str)
                    && !fin.is_empty()
                {
                    self.finish = Some(fin.to_owned());
                }
            }
        }
        if let Some(u) = evento.get("usage").and_then(Value::as_object)
            && !u.is_empty()
        {
            self.uso = Some(u.clone());
        }
        Ok((primer_tok, false))
    }

    fn finalizar(&mut self, escribir: &mut dyn FnMut(&[u8]) -> io::Result<()>) -> io::Result<()> {
        if self.fallido {
            return Ok(());
        }
        let prompt_tok = entero_uso(self.uso.as_ref().and_then(|u| u.get("prompt_tokens")));
        let eval_tok = entero_uso(self.uso.as_ref().and_then(|u| u.get("completion_tokens")));
        Self::emit(
            escribir,
            &json!({
                "model": self.modelo,
                "created_at": iso_utc_ahora(),
                "response": "",
                "done": true,
                "done_reason": done_reason_ollama(self.finish.as_deref()),
                "prompt_eval_count": prompt_tok,
                "eval_count": eval_tok,
            }),
        )
    }

    fn uso(&self) -> Option<&Map<String, Value>> {
        self.uso.as_ref()
    }

    fn fallido(&self) -> bool {
        self.fallido
    }
}

// ---------------------------------------------------------------------------
// Motor de stream genérico
// ---------------------------------------------------------------------------

/// Indica si el cierre de `ejecutar_stream` ya registró la métrica (error previo del gateway).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum EstadoRegistro {
    YaRegistrada,
    Pendiente,
}

/// Resultado de un stream traducido para registrar métricas en el servidor.
#[derive(Debug)]
pub(crate) struct ResultadoStream {
    pub(crate) codigo: u16,
    pub(crate) ttft: Option<f64>,
    pub(crate) prompt: Option<u64>,
    pub(crate) completion: Option<u64>,
    pub(crate) registro: EstadoRegistro,
}

fn bombear_eventos<A: AdaptadorStream>(
    resp: &mut RespuestaGateway,
    conexion: &mut ConexionHttp,
    adaptador: &mut A,
    t0: Instant,
    ttft: &mut Option<f64>,
) -> io::Result<()> {
    let ultima_escritura = Cell::new(Instant::now());
    let mut escribir = |datos: &[u8]| {
        conexion.chunked_write(datos)?;
        ultima_escritura.set(Instant::now());
        Ok(())
    };
    adaptador.iniciar(&mut escribir)?;
    let mut buffer = Vec::new();
    let mut trozo = vec![0_u8; 65_536];
    let mut detenido = false;
    loop {
        let leidos = resp.leer_trozo(&mut trozo)?;
        if leidos == 0 {
            break;
        }
        buffer.extend_from_slice(&trozo[..leidos]);
        while let Some(pos) = buscar_doble_salto(&buffer) {
            let bloque = buffer[..pos].to_vec();
            buffer.drain(..pos + 2);
            if let Some(evento) = parsear_bloque_sse(&bloque) {
                let (primer_tok, detener) = adaptador.procesar(&evento, &mut escribir)?;
                if primer_tok && ttft.is_none() {
                    *ttft = Some(t0.elapsed().as_secs_f64());
                }
                if detener {
                    detenido = true;
                    break;
                }
            }
            if ultima_escritura.get().elapsed() >= LATIDO {
                adaptador.latido(&mut escribir)?;
            }
        }
        if detenido {
            break;
        }
    }
    if !detenido
        && !buffer.trim_ascii().is_empty()
        && let Some(evento) = parsear_bloque_sse(&buffer)
    {
        let (primer_tok, _) = adaptador.procesar(&evento, &mut escribir)?;
        if primer_tok && ttft.is_none() {
            *ttft = Some(t0.elapsed().as_secs_f64());
        }
    }
    adaptador.finalizar(&mut escribir)?;
    conexion.chunked_fin()
}

/// Ejecuta cualquier stream traducido contra `/v1/chat/completions` del gateway.
#[expect(
    clippy::too_many_arguments,
    reason = "paridad directa con ejecutar_stream de sse.py manteniendo préstamo explícito de conexión y gateway"
)]
pub(crate) fn ejecutar_stream<A, F, E>(
    conexion: &mut ConexionHttp,
    gateway: &Gateway,
    cuerpo_chat: &[u8],
    ruta_http: &str,
    adaptador: &mut A,
    fallback_json: F,
    t0: Instant,
    extra_headers: &[(&str, &str)],
    on_error_gateway: E,
) -> Result<ResultadoStream, String>
where
    A: AdaptadorStream,
    F: FnOnce(&Value) -> Value,
    E: FnOnce(u16, &[u8], &mut ConexionHttp) -> u16,
{
    let mut resp: RespuestaGateway = gateway
        .abrir("POST", "/v1/chat/completions", Some(cuerpo_chat))
        .map_err(|e| e.to_string())?;
    let estatus = resp.status();
    let ct = resp.header("content-type").unwrap_or("").to_owned();
    if estatus != 200 {
        let cuerpo = resp.leer_todo().unwrap_or_default();
        let cod = on_error_gateway(estatus, &cuerpo, conexion);
        return Ok(ResultadoStream {
            codigo: cod,
            ttft: None,
            prompt: None,
            completion: None,
            registro: EstadoRegistro::YaRegistrada,
        });
    }
    if !ct.contains("text/event-stream") {
        let cuerpo = resp.leer_todo().unwrap_or_default();
        let Ok(chat_resp) = serde_json::from_slice::<Value>(&cuerpo) else {
            let cuerpo_err = crate::unificada::servidor::cuerpo_error_protocolo(
                502,
                ruta_http,
                "el servicio local devolvió una respuesta que Brida no entiende",
            );
            conexion.escribir_json(502, &cuerpo_err, &[], CierreConexion::Mantener);
            return Ok(ResultadoStream {
                codigo: 502,
                ttft: None,
                prompt: None,
                completion: None,
                registro: EstadoRegistro::Pendiente,
            });
        };
        let uso = chat_resp.get("usage").and_then(Value::as_object);
        let prompt = entero_uso_positivo(uso.and_then(|u| u.get("prompt_tokens")));
        let completion = entero_uso_positivo(uso.and_then(|u| u.get("completion_tokens")));
        let respuesta = fallback_json(&chat_resp);
        conexion.escribir_json(200, &respuesta, extra_headers, CierreConexion::Mantener);
        return Ok(ResultadoStream {
            codigo: 200,
            ttft: None,
            prompt,
            completion,
            registro: EstadoRegistro::Pendiente,
        });
    }

    conexion.iniciar_chunked(adaptador.content_type(), extra_headers);
    let mut ttft: Option<f64> = None;
    if let Err(err) = bombear_eventos(&mut resp, conexion, adaptador, t0, &mut ttft) {
        if !adaptador.fallido() {
            let mut ev_err = Map::new();
            ev_err.insert(
                "error".to_owned(),
                json!({ "message": format!("conexión con el servicio local interrumpida: {err}") }),
            );
            let _ = adaptador.procesar(&ev_err, &mut |datos| conexion.chunked_write(datos));
        }
        let _ = conexion.chunked_fin();
        let uso = adaptador.uso();
        return Ok(ResultadoStream {
            codigo: 502,
            ttft,
            prompt: entero_uso_positivo(uso.and_then(|u| u.get("prompt_tokens"))),
            completion: entero_uso_positivo(uso.and_then(|u| u.get("completion_tokens"))),
            registro: EstadoRegistro::Pendiente,
        });
    }

    let uso = adaptador.uso();
    let codigo_final = if adaptador.fallido() { 502 } else { 200 };
    Ok(ResultadoStream {
        codigo: codigo_final,
        ttft,
        prompt: entero_uso_positivo(uso.and_then(|u| u.get("prompt_tokens"))),
        completion: entero_uso_positivo(uso.and_then(|u| u.get("completion_tokens"))),
        registro: EstadoRegistro::Pendiente,
    })
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn parsear_bloque_sse_ignora_comentarios_y_done() {
        assert!(
            parsear_bloque_sse(b": comentario\n\n").is_none(),
            "comentario SSE se ignora"
        );
        assert!(
            parsear_bloque_sse(b"data: [DONE]").is_none(),
            "[DONE] devuelve None"
        );
        let ev = parsear_bloque_sse(b"event: delta\ndata: {\"a\": 1}");
        assert!(ev.is_some(), "bloque JSON válido");
        if let Some(m) = ev {
            assert_eq!(m.get("_event"), Some(&json!("delta")), "conserva _event");
            assert_eq!(m.get("a"), Some(&json!(1)), "conserva payload");
        }
    }
}
