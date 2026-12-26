//! Funciones puras de traducción entre `OpenAI` (Chat/Responses), Anthropic y Ollama.
//!
//! Conserva el orden de claves y las reglas de veracidad de Python (`json_py::volcar` y
//! `json_py::verdadero`) para mantener paridad byte a byte con `gestor_modelos/unificada/traduccion.py`.

use std::fmt::Write as _;
use std::fs::File;
use std::io::Read as _;
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{SystemTime, UNIX_EPOCH};

use brida_nucleo::json_py::{verdadero, volcar};
use jiff::Timestamp;
use serde_json::{Map, Value, json};

static CONTADOR_RESERVA: AtomicU64 = AtomicU64::new(1);

/// Marca temporal ISO 8601 UTC con sufijo `Z` y microsegundos (`%Y-%m-%dT%H:%M:%S.%fZ`).
pub(crate) fn iso_utc_ahora() -> String {
    let ahora = Timestamp::now();
    ahora.strftime("%Y-%m-%dT%H:%M:%S.%6fZ").to_string()
}

/// Epoch Unix actual en segundos enteros (`int(time.time())`).
pub(crate) fn epoch_segundos() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |d| i64::try_from(d.as_secs()).unwrap_or(i64::MAX))
}

/// Genera `longitud` caracteres hexadecimales minúsculos desde `/dev/urandom`.
pub(crate) fn hex_aleatorio(longitud: usize) -> String {
    let bytes_necesarios = longitud.div_ceil(2);
    let mut buf = vec![0_u8; bytes_necesarios];
    let ok = File::open("/dev/urandom")
        .and_then(|mut f| f.read_exact(&mut buf))
        .is_ok();
    if !ok {
        let semilla = u64::try_from(
            SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .map_or(0, |d| d.as_nanos()),
        )
        .unwrap_or(0)
            ^ CONTADOR_RESERVA.fetch_add(1, Ordering::Relaxed);
        for (i, b) in buf.iter_mut().enumerate() {
            let turno = u32::try_from((i % 8) * 8).unwrap_or(0);
            *b = u8::try_from((semilla.rotate_left(turno)) & 0xff).unwrap_or(0);
        }
    }
    let mut hex = String::with_capacity(bytes_necesarios * 2);
    for b in buf {
        let _ = write!(hex, "{b:02x}");
    }
    hex.truncate(longitud);
    hex
}

pub(crate) fn id_respuesta() -> String {
    format!("resp_{}", hex_aleatorio(24))
}

pub(crate) fn id_mensaje() -> String {
    format!("msg_{}", hex_aleatorio(24))
}

pub(crate) fn id_item_msg() -> String {
    format!("msg_{}", hex_aleatorio(24))
}

pub(crate) fn id_item_fc() -> String {
    format!("fc_{}", hex_aleatorio(24))
}

pub(crate) fn id_llamada(longitud: usize) -> String {
    format!("call_{}", hex_aleatorio(longitud))
}

pub(crate) fn id_toolu() -> String {
    format!("toolu_{}", hex_aleatorio(16))
}

/// Convierte un campo de uso (`prompt_tokens`, `completion_tokens`, `total_tokens`) como `int(v or 0)`.
pub(crate) fn entero_uso(valor: Option<&Value>) -> i64 {
    match valor {
        Some(Value::Bool(b)) => i64::from(*b),
        Some(Value::Number(n)) => {
            if let Some(i) = n.as_i64() {
                i
            } else if let Some(u) = n.as_u64() {
                i64::try_from(u).unwrap_or(i64::MAX)
            } else if let Some(f) = n.as_f64() {
                // Trunca hacia cero como `int(float)` en Python.
                #[expect(
                    clippy::as_conversions,
                    clippy::cast_possible_truncation,
                    reason = "truncamiento de float finito a i64 acotado tras comprobar is_finite"
                )]
                if f.is_finite()
                    && (-9_007_199_254_740_992.0..=9_007_199_254_740_992.0).contains(&f)
                {
                    f as i64
                } else {
                    0
                }
            } else {
                0
            }
        }
        Some(Value::String(s)) => s.trim().parse::<i64>().unwrap_or(0),
        _ => 0,
    }
}

/// Convierte un entero de uso en `Option<u64>` para métricas (equivale a `v or None`).
pub(crate) fn entero_uso_positivo(valor: Option<&Value>) -> Option<u64> {
    let n = entero_uso(valor);
    u64::try_from(n).ok().filter(|v| *v > 0)
}

/// Equivalente a `_argumentos_a_dict` de Python.
pub(crate) fn argumentos_a_dict(argumentos: Option<&Value>) -> Value {
    match argumentos {
        Some(Value::String(s)) if s.trim().is_empty() => Value::Object(Map::new()),
        Some(Value::String(s)) => match serde_json::from_str::<Value>(s) {
            Ok(Value::Object(mapa)) => Value::Object(mapa),
            Ok(otro) => json!({ "_raw": otro }),
            Err(_) => json!({ "_raw": s }),
        },
        Some(Value::Object(mapa)) => Value::Object(mapa.clone()),
        Some(Value::Null) | None => Value::Object(Map::new()),
        Some(otro) => json!({ "_raw": otro }),
    }
}

/// Equivalente a `_argumentos_a_string` de Python.
pub(crate) fn argumentos_a_string(args: Option<&Value>) -> String {
    match args {
        Some(Value::String(s)) if s.trim().is_empty() => "{}".to_owned(),
        Some(Value::String(s)) => s.clone(),
        Some(Value::Null) | None => "{}".to_owned(),
        Some(v) => volcar(v),
    }
}

// ---------------------------------------------------------------------------
// Orden de los mensajes
// ---------------------------------------------------------------------------

fn partes_de(contenido: &Value) -> Vec<Value> {
    match contenido {
        Value::Array(partes) => partes.clone(),
        otro if verdadero(Some(otro)) => vec![json!({ "type": "text", "text": otro })],
        _ => Vec::new(),
    }
}

fn unir_contenidos(previo: &Value, siguiente: &Value) -> Value {
    if previo.is_array() || siguiente.is_array() {
        let mut partes = partes_de(previo);
        partes.extend(partes_de(siguiente));
        return Value::Array(partes);
    }
    let textos: Vec<&str> = [previo, siguiente]
        .into_iter()
        .filter_map(Value::as_str)
        .filter(|texto| !texto.is_empty())
        .collect();
    Value::String(textos.join("\n\n"))
}

/// Una sola instrucción de sistema, al principio, y ningún autor dos veces seguidas.
///
/// Claude Code intercala mensajes `system` y Codex reparte en varios sus instrucciones, su
/// contexto y sus llamadas. Muchas plantillas de modelos locales rechazan ese orden. Una
/// instrucción que llega a media conversación se queda en su sitio, marcada, como turno de
/// la persona: moverla al principio obligaría a releer toda la conversación en cada petición.
pub(crate) fn ordenar_mensajes(mensajes: Vec<Value>) -> Vec<Value> {
    let mut salida: Vec<Value> = Vec::new();
    for mut mensaje in mensajes {
        let rol_previo = salida
            .last()
            .and_then(|previo| previo["role"].as_str())
            .map(str::to_owned);
        if matches!(mensaje["role"].as_str(), Some("system" | "developer")) {
            if !verdadero(mensaje.get("content")) {
                continue;
            }
            if rol_previo.as_deref().is_some_and(|rol| rol != "system") {
                let abierto = unir_contenidos(&json!("<system>"), &mensaje["content"]);
                mensaje["content"] = unir_contenidos(&abierto, &json!("</system>"));
                mensaje["role"] = json!("user");
            } else {
                mensaje["role"] = json!("system");
            }
        }
        let mismo_autor =
            rol_previo.as_deref() == mensaje["role"].as_str() && mensaje["role"] != "tool";
        let Some(previo) = salida.last_mut().filter(|_| mismo_autor) else {
            salida.push(mensaje);
            continue;
        };
        let unido = unir_contenidos(&previo["content"], &mensaje["content"]);
        previo["content"] = if mensaje["role"] == "assistant" && !verdadero(Some(&unido)) {
            Value::Null
        } else {
            unido
        };
        if let Some(Value::Array(llamadas)) = mensaje.get("tool_calls") {
            let mut todas = previo
                .get("tool_calls")
                .and_then(Value::as_array)
                .cloned()
                .unwrap_or_default();
            todas.extend(llamadas.iter().cloned());
            previo["tool_calls"] = Value::Array(todas);
        }
    }
    salida
}

// ---------------------------------------------------------------------------
// Herramientas comunes
// ---------------------------------------------------------------------------

/// Herramientas de un `namespace` de Responses, con el nombre plano que ve el modelo.
fn herramientas_del_espacio(herramienta: &Value) -> Vec<(String, &Value)> {
    let espacio = crate::py::texto_de(herramienta.get("name"));
    herramienta
        .get("tools")
        .and_then(Value::as_array)
        .into_iter()
        .flatten()
        .filter(|interna| verdadero(interna.get("name")))
        .map(|interna| {
            let nombre = crate::py::texto_de(interna.get("name"));
            (format!("{espacio}__{nombre}"), interna)
        })
        .collect()
}

/// Devuelve `name` y, si la herramienta vive en un `namespace`, también `namespace`.
pub(crate) fn identidad_llamada(nombre: &Value, herramientas: &Value) -> Map<String, Value> {
    let mut identidad = Map::new();
    for herramienta in herramientas.as_array().into_iter().flatten() {
        if herramienta.get("type").and_then(Value::as_str) != Some("namespace") {
            continue;
        }
        if let Some((_, interna)) = herramientas_del_espacio(herramienta)
            .into_iter()
            .find(|(plano, _)| nombre.as_str() == Some(plano))
        {
            identidad.insert("name".to_owned(), interna["name"].clone());
            identidad.insert("namespace".to_owned(), herramienta["name"].clone());
            return identidad;
        }
    }
    identidad.insert("name".to_owned(), nombre.clone());
    identidad
}

/// Ítem `function_call` de Responses.
pub(crate) fn item_llamada(
    item_id: &str,
    call_id: &Value,
    identidad: Map<String, Value>,
    argumentos: &str,
    estado: &str,
) -> Value {
    let mut item = Map::new();
    item.insert("id".to_owned(), json!(item_id));
    item.insert("type".to_owned(), json!("function_call"));
    item.insert("call_id".to_owned(), call_id.clone());
    item.extend(identidad);
    item.insert("arguments".to_owned(), json!(argumentos));
    item.insert("status".to_owned(), json!(estado));
    Value::Object(item)
}

/// Traduce definiciones de tool (Responses, Anthropic u Ollama) a `OpenAI` chat.
pub(crate) fn herramientas_chat(herramientas: Option<&Value>) -> Option<Vec<Value>> {
    let lista = herramientas?.as_array()?;
    if lista.is_empty() {
        return None;
    }
    let mut salida = Vec::new();
    for h in lista {
        let Some(obj) = h.as_object() else {
            continue;
        };
        if obj.get("function").is_some_and(Value::is_object) {
            salida.push(h.clone());
            continue;
        }
        if obj.get("type").and_then(Value::as_str) == Some("web_search_preview") {
            salida.push(json!({ "type": "web_search_preview" }));
            continue;
        }
        if obj.get("type").and_then(Value::as_str) == Some("namespace") {
            let internas: Vec<Value> = herramientas_del_espacio(h)
                .into_iter()
                .map(|(plano, interna)| {
                    let mut interna = interna.clone();
                    interna["name"] = Value::String(plano);
                    interna
                })
                .collect();
            salida.extend(herramientas_chat(Some(&Value::Array(internas))).unwrap_or_default());
            continue;
        }
        let nombre = obj.get("name");
        if !verdadero(nombre) {
            continue;
        }
        let descripcion = obj
            .get("description")
            .cloned()
            .unwrap_or_else(|| Value::String(String::new()));
        let parametros = if verdadero(obj.get("parameters")) {
            obj.get("parameters").cloned()
        } else if verdadero(obj.get("input_schema")) {
            obj.get("input_schema").cloned()
        } else {
            None
        }
        .unwrap_or_else(|| json!({ "type": "object", "properties": {} }));

        let mut fn_obj = Map::new();
        if let Some(n) = nombre {
            fn_obj.insert("name".to_owned(), n.clone());
        }
        fn_obj.insert("description".to_owned(), descripcion);
        fn_obj.insert("parameters".to_owned(), parametros);

        let mut tool = Map::new();
        tool.insert("type".to_owned(), Value::String("function".to_owned()));
        tool.insert("function".to_owned(), Value::Object(fn_obj));
        salida.push(Value::Object(tool));
    }
    if salida.is_empty() {
        None
    } else {
        Some(salida)
    }
}

// ---------------------------------------------------------------------------
// OpenAI Responses API
// ---------------------------------------------------------------------------

fn contenido_responses_a_chat(contenido: Option<&Value>) -> Value {
    match contenido {
        Some(Value::String(s)) => Value::String(s.clone()),
        Some(Value::Array(lista)) => {
            let mut partes: Vec<Value> = Vec::new();
            let mut tiene_imagen = false;
            for bloque in lista {
                if let Some(s) = bloque.as_str() {
                    if !s.is_empty() {
                        partes.push(json!({ "type": "text", "text": s }));
                    }
                    continue;
                }
                let Some(obj) = bloque.as_object() else {
                    continue;
                };
                let tipo = obj.get("type").and_then(Value::as_str).unwrap_or("text");
                if matches!(tipo, "input_text" | "output_text" | "text") {
                    if let Some(texto) = obj.get("text")
                        && verdadero(Some(texto))
                    {
                        partes.push(json!({ "type": "text", "text": texto }));
                    }
                } else if tipo == "input_image" {
                    let mut url_val = if verdadero(obj.get("image_url")) {
                        obj.get("image_url")
                    } else if verdadero(obj.get("url")) {
                        obj.get("url")
                    } else {
                        None
                    };
                    if let Some(Value::Object(m)) = url_val {
                        url_val = m.get("url").filter(|v| verdadero(Some(v)));
                    }
                    if let Some(url) = url_val
                        && verdadero(Some(url))
                    {
                        tiene_imagen = true;
                        let mut img_obj = Map::new();
                        img_obj.insert("url".to_owned(), url.clone());
                        if let Some(det) = obj.get("detail")
                            && verdadero(Some(det))
                        {
                            img_obj.insert("detail".to_owned(), det.clone());
                        }
                        partes.push(json!({
                            "type": "image_url",
                            "image_url": Value::Object(img_obj),
                        }));
                    }
                }
            }
            if !tiene_imagen {
                let mut concatenado = String::new();
                for p in &partes {
                    if p.get("type").and_then(Value::as_str) == Some("text")
                        && let Some(t) = p.get("text").and_then(Value::as_str)
                    {
                        concatenado.push_str(t);
                    }
                }
                return Value::String(concatenado);
            }
            Value::Array(partes)
        }
        other => {
            if verdadero(other) {
                Value::String(crate::py::texto_de(other))
            } else {
                Value::String(String::new())
            }
        }
    }
}

/// ¿Es una imagen incrustada? El resultado de una herramienta puede venir de una web o de un
/// archivo ajenos: una dirección ahí haría que el motor abriera lo que otro eligió.
fn imagen_incrustada(parte: &Value) -> bool {
    parte["image_url"]["url"].as_str().is_some_and(|url| {
        ["png", "jpeg", "gif", "webp"]
            .iter()
            .any(|tipo| url.starts_with(&format!("data:image/{tipo};base64,")))
    })
}

fn identificador_de_llamada(item: &Map<String, Value>) -> Value {
    let clave = if verdadero(item.get("call_id")) {
        "call_id"
    } else {
        "id"
    };
    item.get(clave).cloned().unwrap_or(Value::Null)
}

/// Mensaje de herramienta de un `function_call_output`; sus imágenes se apartan en `imagenes`.
fn resultado_de_llamada(item: &Map<String, Value>, imagenes: &mut Vec<Value>) -> Value {
    let texto: String = match item.get("output") {
        Some(lista @ Value::Array(_)) => {
            let (fotos, textos): (Vec<Value>, Vec<Value>) =
                partes_de(&contenido_responses_a_chat(Some(lista)))
                    .into_iter()
                    .partition(|parte| parte["type"] == "image_url");
            imagenes.extend(fotos.into_iter().filter(imagen_incrustada));
            textos
                .iter()
                .filter_map(|parte| parte["text"].as_str())
                .collect()
        }
        Some(otro) => crate::py::texto_de(Some(otro)),
        None => String::new(),
    };
    json!({
        "role": "tool",
        "tool_call_id": identificador_de_llamada(item),
        "content": texto,
    })
}

/// Turno del asistente de un `function_call`, con el nombre plano si viene de un `namespace`.
fn llamada_del_asistente(item: &Map<String, Value>) -> Value {
    let nombre = item.get("name").cloned().unwrap_or_else(|| json!(""));
    let nombre = match item.get("namespace") {
        Some(espacio) if verdadero(Some(espacio)) => json!(format!(
            "{}__{}",
            crate::py::texto_de(Some(espacio)),
            crate::py::texto_de(Some(&nombre))
        )),
        _ => nombre,
    };
    json!({
        "role": "assistant",
        "content": Value::Null,
        "tool_calls": [{
            "id": identificador_de_llamada(item),
            "type": "function",
            "function": {
                "name": nombre,
                "arguments": argumentos_a_string(item.get("arguments")),
            },
        }],
    })
}

/// Convierte el `input` de Responses API en mensajes de `OpenAI` chat.
pub(crate) fn mensajes_de_input(input: Option<&Value>) -> Vec<Value> {
    match input {
        Some(Value::String(s)) => {
            if s.is_empty() {
                Vec::new()
            } else {
                vec![json!({ "role": "user", "content": s })]
            }
        }
        Some(Value::Array(lista)) => {
            let mut mensajes = Vec::new();
            // Un mensaje de herramienta solo admite texto; sus imágenes van detrás del último
            // resultado.
            let mut imagenes: Vec<Value> = Vec::new();
            for item in lista {
                if !imagenes.is_empty()
                    && item.get("type").and_then(Value::as_str) != Some("function_call_output")
                {
                    mensajes
                        .push(json!({ "role": "user", "content": std::mem::take(&mut imagenes) }));
                }
                let Some(obj) = item.as_object() else {
                    mensajes.push(json!({
                        "role": "user",
                        "content": crate::py::texto_de(Some(item)),
                    }));
                    continue;
                };
                let tipo = obj.get("type").and_then(Value::as_str);
                if tipo == Some("message")
                    || (obj.get("type").is_none_or(Value::is_null) && obj.contains_key("role"))
                {
                    let role = obj
                        .get("role")
                        .cloned()
                        .unwrap_or_else(|| Value::String("user".to_owned()));
                    mensajes.push(json!({
                        "role": role,
                        "content": contenido_responses_a_chat(obj.get("content")),
                    }));
                } else if tipo == Some("function_call_output") {
                    mensajes.push(resultado_de_llamada(obj, &mut imagenes));
                } else if tipo == Some("reasoning") {
                    // Razonamiento cifrado por otro proveedor: un modelo local no puede leerlo.
                } else if tipo == Some("function_call") {
                    mensajes.push(llamada_del_asistente(obj));
                } else if tipo == Some("input_image") {
                    let arreglo = Value::Array(vec![item.clone()]);
                    let part = contenido_responses_a_chat(Some(&arreglo));
                    mensajes.push(json!({ "role": "user", "content": part }));
                } else {
                    mensajes.push(json!({
                        "role": "user",
                        "content": volcar(item),
                    }));
                }
            }
            if !imagenes.is_empty() {
                mensajes.push(json!({ "role": "user", "content": imagenes }));
            }
            mensajes
        }
        other => {
            if verdadero(other) {
                vec![json!({
                    "role": "user",
                    "content": crate::py::texto_de(other),
                })]
            } else {
                Vec::new()
            }
        }
    }
}

/// Traduce `tool_choice` de Responses API al formato `OpenAI` chat.
pub(crate) fn tool_choice_responses(choice: &Value) -> Value {
    if let Some(obj) = choice.as_object()
        && obj.get("type").and_then(Value::as_str) == Some("function")
        && let Some(nombre) = obj.get("name")
        && !obj.contains_key("function")
    {
        return json!({
            "type": "function",
            "function": { "name": nombre },
        });
    }
    choice.clone()
}

/// Traduce una petición `/v1/responses` a `/v1/chat/completions` y devuelve avisos.
pub(crate) fn peticion_responses_a_chat(peticion: &Map<String, Value>) -> (Value, Vec<String>) {
    let mut avisos = Vec::new();
    if verdadero(peticion.get("previous_response_id")) {
        avisos.push("previous_response_id no soportado; ignorado".to_owned());
    }
    let mut mensajes = mensajes_de_input(peticion.get("input"));
    if let Some(instrucciones) = peticion.get("instructions")
        && verdadero(Some(instrucciones))
    {
        let contenido_sys = if let Some(s) = instrucciones.as_str() {
            s.to_owned()
        } else {
            volcar(instrucciones)
        };
        mensajes.insert(0, json!({ "role": "system", "content": contenido_sys }));
    }
    let mensajes = ordenar_mensajes(mensajes);
    let es_stream = peticion.get("stream") == Some(&Value::Bool(true));
    let mut chat = Map::new();
    if let Some(modelo) = peticion.get("model") {
        chat.insert("model".to_owned(), modelo.clone());
    }
    chat.insert("messages".to_owned(), Value::Array(mensajes));
    chat.insert("stream".to_owned(), Value::Bool(es_stream));
    if es_stream {
        chat.insert(
            "stream_options".to_owned(),
            json!({ "include_usage": true }),
        );
    }
    if let Some(herramientas) = herramientas_chat(peticion.get("tools")) {
        chat.insert("tools".to_owned(), Value::Array(herramientas));
    }
    if let Some(tc) = peticion.get("tool_choice")
        && !tc.is_null()
    {
        chat.insert("tool_choice".to_owned(), tool_choice_responses(tc));
    }
    let max_out = if verdadero(peticion.get("max_output_tokens")) {
        peticion.get("max_output_tokens")
    } else if verdadero(peticion.get("max_tokens")) {
        peticion.get("max_tokens")
    } else {
        None
    };
    if let Some(m) = max_out {
        chat.insert("max_tokens".to_owned(), m.clone());
    }
    if let Some(temp) = peticion.get("temperature")
        && !temp.is_null()
    {
        chat.insert("temperature".to_owned(), temp.clone());
    }
    if let Some(top_p) = peticion.get("top_p")
        && !top_p.is_null()
    {
        chat.insert("top_p".to_owned(), top_p.clone());
    }
    (Value::Object(chat), avisos)
}

/// Parámetros para [`construir_objeto_response`].
#[derive(Debug)]
pub(crate) struct ParamsResponse<'a> {
    pub(crate) sid: &'a str,
    pub(crate) modelo: &'a str,
    pub(crate) status: &'a str,
    pub(crate) output: Vec<Value>,
    pub(crate) texto: &'a str,
    pub(crate) uso: Option<&'a Map<String, Value>>,
    pub(crate) tools: Value,
    pub(crate) tool_choice: Value,
    pub(crate) error: Option<Value>,
    pub(crate) created_at: i64,
}

/// Construye un objeto `response` conforme al esquema oficial de Responses API.
pub(crate) fn construir_objeto_response(p: ParamsResponse<'_>) -> Value {
    let in_tok = entero_uso(p.uso.and_then(|u| u.get("prompt_tokens")));
    let out_tok = entero_uso(p.uso.and_then(|u| u.get("completion_tokens")));
    let tot_raw = entero_uso(p.uso.and_then(|u| u.get("total_tokens")));
    let tot_tok = if tot_raw != 0 {
        tot_raw
    } else {
        in_tok + out_tok
    };

    let mut obj = Map::new();
    obj.insert("id".to_owned(), Value::String(p.sid.to_owned()));
    obj.insert("object".to_owned(), Value::String("response".to_owned()));
    obj.insert("created_at".to_owned(), Value::from(p.created_at));
    obj.insert("status".to_owned(), Value::String(p.status.to_owned()));
    obj.insert("error".to_owned(), p.error.unwrap_or(Value::Null));
    obj.insert("incomplete_details".to_owned(), Value::Null);
    obj.insert("instructions".to_owned(), Value::Null);
    obj.insert("max_output_tokens".to_owned(), Value::Null);
    obj.insert("model".to_owned(), Value::String(p.modelo.to_owned()));
    obj.insert("output".to_owned(), Value::Array(p.output));
    obj.insert("output_text".to_owned(), Value::String(p.texto.to_owned()));
    obj.insert("parallel_tool_calls".to_owned(), Value::Bool(true));
    obj.insert("temperature".to_owned(), json!(1.0));
    obj.insert(
        "tool_choice".to_owned(),
        if p.tool_choice.is_null() {
            Value::String("auto".to_owned())
        } else {
            p.tool_choice
        },
    );
    obj.insert(
        "tools".to_owned(),
        if p.tools.is_null() {
            Value::Array(Vec::new())
        } else {
            p.tools
        },
    );
    obj.insert("top_p".to_owned(), json!(1.0));
    obj.insert("metadata".to_owned(), Value::Object(Map::new()));
    if p.status == "completed" || p.uso.is_some() {
        obj.insert(
            "usage".to_owned(),
            json!({
                "input_tokens": in_tok,
                "input_tokens_details": { "cached_tokens": 0 },
                "output_tokens": out_tok,
                "output_tokens_details": { "reasoning_tokens": 0 },
                "total_tokens": tot_tok,
            }),
        );
    } else {
        obj.insert("usage".to_owned(), Value::Null);
    }
    Value::Object(obj)
}

/// Convierte una respuesta no-stream de `/v1/chat/completions` al formato `/v1/responses`.
pub(crate) fn respuesta_responses_desde_chat(
    peticion: &Map<String, Value>,
    chat_resp: &Value,
    sid: Option<&str>,
) -> Value {
    let choice_wrap = chat_resp
        .get("choices")
        .and_then(Value::as_array)
        .and_then(|a| a.first());
    let message = choice_wrap.and_then(|c| c.get("message"));
    let uso = chat_resp.get("usage").and_then(Value::as_object);
    let texto = message
        .and_then(|m| m.get("content"))
        .and_then(Value::as_str)
        .unwrap_or("");
    let tool_calls = message
        .and_then(|m| m.get("tool_calls"))
        .and_then(Value::as_array);

    let mut salidas = Vec::new();
    if !texto.is_empty() {
        salidas.push(json!({
            "id": id_item_msg(),
            "type": "message",
            "status": "completed",
            "role": "assistant",
            "content": [{ "type": "output_text", "text": texto, "annotations": [] }],
        }));
    }
    if let Some(tcs) = tool_calls {
        for tc in tcs {
            let fn_obj = tc.get("function").and_then(Value::as_object);
            let call_id = tc
                .get("id")
                .filter(|v| verdadero(Some(v)))
                .cloned()
                .unwrap_or_else(|| Value::String(id_llamada(16)));
            let nombre = fn_obj
                .and_then(|f| f.get("name"))
                .cloned()
                .unwrap_or_else(|| Value::String(String::new()));
            let args = argumentos_a_string(fn_obj.and_then(|f| f.get("arguments")));
            let identidad =
                identidad_llamada(&nombre, peticion.get("tools").unwrap_or(&Value::Null));
            salidas.push(item_llamada(
                &id_item_fc(),
                &call_id,
                identidad,
                &args,
                "completed",
            ));
        }
    }
    let sid_final = sid.map_or_else(id_respuesta, str::to_owned);
    let modelo = peticion.get("model").and_then(Value::as_str).unwrap_or("");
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

    construir_objeto_response(ParamsResponse {
        sid: &sid_final,
        modelo,
        status: "completed",
        output: salidas,
        texto,
        uso,
        tools,
        tool_choice,
        error: None,
        created_at: epoch_segundos(),
    })
}

// ---------------------------------------------------------------------------
// Anthropic Messages API
// ---------------------------------------------------------------------------

/// Traduce `tool_choice` de Anthropic al formato `OpenAI` chat.
pub(crate) fn tool_choice_anthropic(choice: &Value) -> Value {
    if let Some(obj) = choice.as_object() {
        match obj.get("type").and_then(Value::as_str) {
            Some("auto") => return Value::String("auto".to_owned()),
            Some("any") => return Value::String("required".to_owned()),
            Some("none") => return Value::String("none".to_owned()),
            Some("tool") => {
                let nombre = obj.get("name").cloned().unwrap_or(Value::Null);
                return json!({ "type": "function", "function": { "name": nombre } });
            }
            _ => {}
        }
    }
    choice.clone()
}

fn imagen_anthropic_a_url(fuente: &Map<String, Value>) -> String {
    if fuente.get("type").and_then(Value::as_str) == Some("base64") || verdadero(fuente.get("data"))
    {
        let media = fuente
            .get("media_type")
            .and_then(Value::as_str)
            .filter(|s| !s.is_empty())
            .unwrap_or("image/png");
        let datos = fuente.get("data").and_then(Value::as_str).unwrap_or("");
        return format!("data:{media};base64,{datos}");
    }
    if let Some(u) = fuente.get("url").and_then(Value::as_str)
        && !u.is_empty()
    {
        return u.to_owned();
    }
    if let Some(s) = fuente.get("source").and_then(Value::as_str)
        && !s.is_empty()
    {
        return s.to_owned();
    }
    String::new()
}

fn contenido_tool_result(contenido: Option<&Value>) -> String {
    match contenido {
        Some(Value::String(s)) => s.clone(),
        Some(Value::Array(lista)) => {
            let mut out = String::new();
            for b in lista {
                if let Some(obj) = b.as_object()
                    && obj.get("type").and_then(Value::as_str) == Some("text")
                    && let Some(t) = obj.get("text").and_then(Value::as_str)
                {
                    out.push_str(t);
                }
            }
            out
        }
        Some(Value::Null) | None => String::new(),
        Some(otro) => volcar(otro),
    }
}

fn mensaje_anthropic_asistente(bloques: &[Value]) -> Value {
    let mut texto = String::new();
    let mut tool_calls = Vec::new();
    for bloque in bloques {
        let Some(b) = bloque.as_object() else {
            continue;
        };
        match b.get("type").and_then(Value::as_str) {
            Some("text") => {
                if let Some(t) = b.get("text").and_then(Value::as_str) {
                    texto.push_str(t);
                }
            }
            Some("tool_use") => {
                let args = match b.get("input") {
                    Some(v) if !v.is_null() => argumentos_a_string(Some(v)),
                    _ => "{}".to_owned(),
                };
                tool_calls.push(json!({
                    "id": b.get("id").cloned().unwrap_or(Value::Null),
                    "type": "function",
                    "function": {
                        "name": b.get("name").cloned().unwrap_or_else(|| Value::String(String::new())),
                        "arguments": args,
                    },
                }));
            }
            _ => {}
        }
    }
    let mut msg = Map::new();
    msg.insert("role".to_owned(), Value::String("assistant".to_owned()));
    msg.insert(
        "content".to_owned(),
        if texto.is_empty() {
            Value::Null
        } else {
            Value::String(texto)
        },
    );
    if !tool_calls.is_empty() {
        msg.insert("tool_calls".to_owned(), Value::Array(tool_calls));
    }
    Value::Object(msg)
}

fn emitir_mensaje_anthropic_usuario(bloques: &[Value], salida: &mut Vec<Value>) {
    let mut texto = String::new();
    let mut bloques_img = Vec::new();
    let mut tool_results = Vec::new();
    for bloque in bloques {
        let Some(b) = bloque.as_object() else {
            if let Some(s) = bloque.as_str()
                && !s.is_empty()
            {
                texto.push_str(s);
            }
            continue;
        };
        match b.get("type").and_then(Value::as_str) {
            Some("text") => {
                if let Some(t) = b.get("text").and_then(Value::as_str) {
                    texto.push_str(t);
                }
            }
            Some("image") => {
                let vacio = Map::new();
                let fuente = b.get("source").and_then(Value::as_object).unwrap_or(&vacio);
                let uri = imagen_anthropic_a_url(fuente);
                bloques_img.push(json!({
                    "type": "image_url",
                    "image_url": { "url": uri },
                }));
            }
            Some("tool_result") => {
                let tool_call_id = if verdadero(b.get("tool_use_id")) {
                    b.get("tool_use_id").cloned()
                } else {
                    b.get("id").cloned()
                }
                .unwrap_or(Value::Null);
                tool_results.push(json!({
                    "role": "tool",
                    "tool_call_id": tool_call_id,
                    "content": contenido_tool_result(b.get("content")),
                }));
                let resultado = b.get("content").and_then(Value::as_array);
                for imagen in resultado.into_iter().flatten() {
                    if imagen.get("type").and_then(Value::as_str) == Some("image") {
                        let vacio = Map::new();
                        let fuente = imagen
                            .get("source")
                            .and_then(Value::as_object)
                            .unwrap_or(&vacio);
                        let parte = json!({
                            "type": "image_url",
                            "image_url": { "url": imagen_anthropic_a_url(fuente) },
                        });
                        if imagen_incrustada(&parte) {
                            bloques_img.push(parte);
                        }
                    }
                }
            }
            _ => {}
        }
    }
    // Emitir tool_results primero para mantener adyacencia assistant -> tool(s) -> user.
    let tuvo_tool_results = !tool_results.is_empty();
    salida.extend(tool_results);
    if !bloques_img.is_empty() {
        let mut content_parts = Vec::new();
        if !texto.is_empty() {
            content_parts.push(json!({ "type": "text", "text": texto }));
        }
        content_parts.extend(bloques_img);
        salida.push(json!({ "role": "user", "content": content_parts }));
    } else if !texto.is_empty() {
        salida.push(json!({ "role": "user", "content": texto }));
    } else if !tuvo_tool_results {
        salida.push(json!({ "role": "user", "content": "" }));
    }
}

/// Convierte mensajes de Anthropic Messages a `OpenAI` chat preservando adyacencia de `tool_result`.
pub(crate) fn mensajes_anthropic(mensajes: Option<&[Value]>, system: Option<&str>) -> Vec<Value> {
    let mut salida = Vec::new();
    if let Some(sys) = system
        && !sys.is_empty()
    {
        salida.push(json!({ "role": "system", "content": sys }));
    }
    for mensaje in mensajes.unwrap_or(&[]) {
        let Some(obj) = mensaje.as_object() else {
            continue;
        };
        let rol = obj.get("role").and_then(Value::as_str).unwrap_or("user");
        let contenido = obj.get("content");
        if let Some(Value::String(s)) = contenido {
            salida.push(json!({ "role": rol, "content": s }));
            continue;
        }
        if contenido.is_none() {
            salida.push(json!({ "role": rol, "content": "" }));
            continue;
        }
        let Some(bloques) = contenido.and_then(Value::as_array) else {
            salida.push(json!({
                "role": rol,
                "content": crate::py::texto_de(contenido),
            }));
            continue;
        };
        if rol == "assistant" {
            salida.push(mensaje_anthropic_asistente(bloques));
            continue;
        }
        if rol == "user" {
            emitir_mensaje_anthropic_usuario(bloques, &mut salida);
            continue;
        }
        let mut texto = String::new();
        for b in bloques {
            if let Some(m) = b.as_object()
                && m.get("type").and_then(Value::as_str) == Some("text")
                && let Some(t) = m.get("text").and_then(Value::as_str)
            {
                texto.push_str(t);
            }
        }
        salida.push(json!({ "role": rol, "content": texto }));
    }
    salida
}

/// Traduce una petición `/v1/messages` de Anthropic a `/v1/chat/completions`.
pub(crate) fn peticion_anthropic_a_chat(peticion: &Map<String, Value>) -> Value {
    let system_str: Option<String> = match peticion.get("system") {
        Some(Value::String(s)) => Some(s.clone()),
        Some(Value::Array(lista)) => {
            let partes: Vec<&str> = lista
                .iter()
                .filter_map(|b| {
                    b.as_object()
                        .map(|m| m.get("text").and_then(Value::as_str).unwrap_or(""))
                })
                .collect();
            Some(partes.join("\n"))
        }
        _ => None,
    };
    let mensajes = ordenar_mensajes(mensajes_anthropic(
        peticion
            .get("messages")
            .and_then(Value::as_array)
            .map(Vec::as_slice),
        system_str.as_deref(),
    ));
    let es_stream = peticion.get("stream") == Some(&Value::Bool(true));
    let mut chat = Map::new();
    if let Some(modelo) = peticion.get("model") {
        chat.insert("model".to_owned(), modelo.clone());
    }
    chat.insert("messages".to_owned(), Value::Array(mensajes));
    if let Some(mt) = peticion.get("max_tokens") {
        chat.insert("max_tokens".to_owned(), mt.clone());
    }
    chat.insert("stream".to_owned(), Value::Bool(es_stream));
    if es_stream {
        chat.insert(
            "stream_options".to_owned(),
            json!({ "include_usage": true }),
        );
    }
    if let Some(herramientas) = herramientas_chat(peticion.get("tools")) {
        chat.insert("tools".to_owned(), Value::Array(herramientas));
    }
    if let Some(tc) = peticion.get("tool_choice")
        && !tc.is_null()
    {
        chat.insert("tool_choice".to_owned(), tool_choice_anthropic(tc));
    }
    if let Some(temp) = peticion.get("temperature")
        && !temp.is_null()
    {
        chat.insert("temperature".to_owned(), temp.clone());
    }
    if let Some(top_p) = peticion.get("top_p")
        && !top_p.is_null()
    {
        chat.insert("top_p".to_owned(), top_p.clone());
    }
    if let Some(stop) = peticion.get("stop_sequences")
        && !stop.is_null()
    {
        chat.insert("stop".to_owned(), stop.clone());
    }
    Value::Object(chat)
}

/// Mapea `finish_reason` de `OpenAI` a `stop_reason` de Anthropic.
pub(crate) fn stop_reason_anthropic(finish: Option<&str>) -> &'static str {
    match finish {
        Some("tool_calls") => "tool_use",
        Some("length" | "max_tokens") => "max_tokens",
        _ => "end_turn",
    }
}

/// Convierte una respuesta no-stream de `/v1/chat/completions` al formato Anthropic Messages.
pub(crate) fn respuesta_anthropic_desde_chat(
    peticion: &Map<String, Value>,
    chat_resp: &Value,
    sid: Option<&str>,
) -> Value {
    let choice = chat_resp
        .get("choices")
        .and_then(Value::as_array)
        .and_then(|a| a.first());
    let fin = choice
        .and_then(|c| c.get("finish_reason"))
        .and_then(Value::as_str);
    let message = choice.and_then(|c| c.get("message"));
    let uso = chat_resp.get("usage").and_then(Value::as_object);

    let mut content_blocks = Vec::new();
    if let Some(contenido) = message
        .and_then(|m| m.get("content"))
        .and_then(Value::as_str)
        && !contenido.is_empty()
    {
        content_blocks.push(json!({ "type": "text", "text": contenido }));
    }
    if let Some(tcs) = message
        .and_then(|m| m.get("tool_calls"))
        .and_then(Value::as_array)
    {
        for tc in tcs {
            let fn_obj = tc.get("function").and_then(Value::as_object);
            let id = tc
                .get("id")
                .filter(|v| verdadero(Some(v)))
                .cloned()
                .unwrap_or_else(|| Value::String(id_toolu()));
            let nombre = fn_obj
                .and_then(|f| f.get("name"))
                .cloned()
                .unwrap_or_else(|| Value::String(String::new()));
            let input = argumentos_a_dict(fn_obj.and_then(|f| f.get("arguments")));
            content_blocks.push(json!({
                "type": "tool_use",
                "id": id,
                "name": nombre,
                "input": input,
            }));
        }
    }
    let sid_final = sid.map_or_else(id_mensaje, str::to_owned);
    let modelo = peticion
        .get("model")
        .cloned()
        .unwrap_or_else(|| Value::String(String::new()));

    let mut resp = Map::new();
    resp.insert("id".to_owned(), Value::String(sid_final));
    resp.insert("type".to_owned(), Value::String("message".to_owned()));
    resp.insert("role".to_owned(), Value::String("assistant".to_owned()));
    resp.insert("model".to_owned(), modelo);
    resp.insert("content".to_owned(), Value::Array(content_blocks));
    resp.insert(
        "stop_reason".to_owned(),
        Value::String(stop_reason_anthropic(fin).to_owned()),
    );
    resp.insert("stop_sequence".to_owned(), Value::Null);
    resp.insert(
        "usage".to_owned(),
        json!({
            "input_tokens": entero_uso(uso.and_then(|u| u.get("prompt_tokens"))),
            "output_tokens": entero_uso(uso.and_then(|u| u.get("completion_tokens"))),
        }),
    );
    Value::Object(resp)
}

// ---------------------------------------------------------------------------
// Ollama API
// ---------------------------------------------------------------------------

fn imagen_ollama_a_url(img: &str) -> String {
    let s = img.trim();
    if s.starts_with("data:") || s.starts_with("http://") || s.starts_with("https://") {
        return s.to_owned();
    }
    let mime = if s.starts_with("iVBOR") {
        "image/png"
    } else if s.starts_with("R0lGOD") {
        "image/gif"
    } else if s.starts_with("UklGR") {
        "image/webp"
    } else {
        "image/jpeg"
    };
    format!("data:{mime};base64,{s}")
}

fn contenido_con_imagenes_ollama(contenido: Option<&Value>, imagenes: Option<&Value>) -> Value {
    let Some(imgs) = imagenes.and_then(Value::as_array).filter(|a| !a.is_empty()) else {
        return match contenido {
            Some(Value::String(s)) => Value::String(s.clone()),
            Some(Value::Array(a)) => Value::Array(a.clone()),
            None => Value::String(String::new()),
            other => Value::String(crate::py::texto_de(other)),
        };
    };
    let mut partes = Vec::new();
    match contenido {
        Some(Value::Array(lista)) => partes.extend(lista.iter().cloned()),
        other if verdadero(other) => {
            partes.push(json!({
                "type": "text",
                "text": crate::py::texto_de(other),
            }));
        }
        _ => {}
    }
    for img in imgs {
        if let Some(s) = img.as_str()
            && !s.trim().is_empty()
        {
            partes.push(json!({
                "type": "image_url",
                "image_url": { "url": imagen_ollama_a_url(s) },
            }));
        }
    }
    Value::Array(partes)
}

/// Convierte mensajes de Ollama `/api/chat` al formato `OpenAI` chat.
pub(crate) fn mensajes_ollama(mensajes: Option<&[Value]>) -> Vec<Value> {
    let mut salida = Vec::new();
    for mensaje in mensajes.unwrap_or(&[]) {
        let Some(obj) = mensaje.as_object() else {
            continue;
        };
        let rol = obj.get("role").and_then(Value::as_str).unwrap_or("user");
        let contenido = obj.get("content");
        let mut salida_mensaje = Map::new();
        salida_mensaje.insert("role".to_owned(), Value::String(rol.to_owned()));
        salida_mensaje.insert(
            "content".to_owned(),
            contenido_con_imagenes_ollama(contenido, obj.get("images")),
        );
        if let Some(tcid) = obj.get("tool_call_id")
            && verdadero(Some(tcid))
        {
            salida_mensaje.insert("tool_call_id".to_owned(), tcid.clone());
        }
        if rol == "tool" {
            let nombre_tool = if verdadero(obj.get("name")) {
                obj.get("name")
            } else if verdadero(obj.get("tool_name")) {
                obj.get("tool_name")
            } else {
                None
            };
            if let Some(nt) = nombre_tool {
                salida_mensaje.insert("name".to_owned(), nt.clone());
            }
        }
        if rol == "assistant"
            && let Some(tcs) = obj.get("tool_calls").and_then(Value::as_array)
            && !tcs.is_empty()
        {
            let mut lista_tc = Vec::new();
            for tc in tcs {
                let fn_obj = tc.get("function").and_then(Value::as_object);
                let raw_args = match fn_obj.and_then(|f| f.get("arguments")) {
                    Some(v) if !v.is_null() => v.clone(),
                    _ => match tc.get("arguments") {
                        Some(Value::String(s)) => Value::String(s.clone()),
                        _ => Value::Object(Map::new()),
                    },
                };
                let id = if verdadero(tc.get("id")) {
                    tc.get("id").cloned()
                } else if verdadero(tc.get("call_id")) {
                    tc.get("call_id").cloned()
                } else {
                    None
                }
                .unwrap_or_else(|| Value::String(id_llamada(12)));
                let nombre = if verdadero(fn_obj.and_then(|f| f.get("name"))) {
                    fn_obj.and_then(|f| f.get("name")).cloned()
                } else if verdadero(tc.get("name")) {
                    tc.get("name").cloned()
                } else {
                    None
                }
                .unwrap_or_else(|| Value::String(String::new()));
                lista_tc.push(json!({
                    "id": id,
                    "type": "function",
                    "function": {
                        "name": nombre,
                        "arguments": argumentos_a_string(Some(&raw_args)),
                    },
                }));
            }
            salida_mensaje.insert("tool_calls".to_owned(), Value::Array(lista_tc));
        }
        salida.push(Value::Object(salida_mensaje));
    }
    salida
}

/// Formatea `tool_calls` al esquema de salida de Ollama.
pub(crate) fn salida_tool_calls_ollama(tool_calls: Option<&[Value]>) -> Vec<Value> {
    let mut out = Vec::new();
    for tc in tool_calls.unwrap_or(&[]) {
        let fn_obj = tc.get("function").and_then(Value::as_object);
        let nombre = fn_obj
            .and_then(|f| f.get("name"))
            .filter(|v| verdadero(Some(v)))
            .cloned()
            .unwrap_or_else(|| Value::String(String::new()));
        let args = argumentos_a_dict(fn_obj.and_then(|f| f.get("arguments")));
        out.push(json!({
            "type": "function",
            "function": {
                "name": nombre,
                "arguments": args,
            },
        }));
    }
    out
}

/// Ollama solo usa `"stop"` o `"length"` (nunca `"tool_calls"`).
pub(crate) fn done_reason_ollama(finish: Option<&str>) -> &'static str {
    match finish {
        Some("length" | "max_tokens") => "length",
        _ => "stop",
    }
}

fn aplicar_opciones_ollama(chat: &mut Map<String, Value>, opciones: Option<&Value>) {
    let Some(opc) = opciones.and_then(Value::as_object) else {
        return;
    };
    if let Some(v) = opc.get("num_predict")
        && !v.is_null()
    {
        chat.insert("max_tokens".to_owned(), v.clone());
    }
    if let Some(v) = opc.get("temperature")
        && !v.is_null()
    {
        chat.insert("temperature".to_owned(), v.clone());
    }
    if let Some(v) = opc.get("top_p")
        && !v.is_null()
    {
        chat.insert("top_p".to_owned(), v.clone());
    }
    if let Some(v) = opc.get("stop")
        && !v.is_null()
    {
        chat.insert("stop".to_owned(), v.clone());
    }
}

/// Traduce `/api/chat` de Ollama a `/v1/chat/completions` (`stream` es `true` por defecto).
pub(crate) fn peticion_ollama_chat_a_chat(peticion: &Map<String, Value>) -> (Value, bool) {
    let es_stream = peticion.get("stream") != Some(&Value::Bool(false));
    let mut chat = Map::new();
    if let Some(modelo) = peticion.get("model") {
        chat.insert("model".to_owned(), modelo.clone());
    }
    chat.insert(
        "messages".to_owned(),
        Value::Array(mensajes_ollama(
            peticion
                .get("messages")
                .and_then(Value::as_array)
                .map(Vec::as_slice),
        )),
    );
    chat.insert("stream".to_owned(), Value::Bool(es_stream));
    if es_stream {
        chat.insert(
            "stream_options".to_owned(),
            json!({ "include_usage": true }),
        );
    }
    if let Some(herramientas) = herramientas_chat(peticion.get("tools")) {
        chat.insert("tools".to_owned(), Value::Array(herramientas));
    }
    aplicar_opciones_ollama(&mut chat, peticion.get("options"));
    (Value::Object(chat), es_stream)
}

/// Traduce `/api/generate` de Ollama a `/v1/chat/completions` (`stream` es `true` por defecto).
pub(crate) fn peticion_ollama_generate_a_chat(peticion: &Map<String, Value>) -> (Value, bool) {
    let es_stream = peticion.get("stream") != Some(&Value::Bool(false));
    let prompt_val = peticion
        .get("prompt")
        .filter(|v| verdadero(Some(v)))
        .map_or_else(String::new, |v| crate::py::texto_de(Some(v)));
    let mut mensajes = Vec::new();
    if let Some(sys) = peticion.get("system")
        && verdadero(Some(sys))
    {
        mensajes.push(json!({
            "role": "system",
            "content": crate::py::texto_de(Some(sys)),
        }));
    }
    let prompt_json = Value::String(prompt_val);
    let contenido_usr = contenido_con_imagenes_ollama(Some(&prompt_json), peticion.get("images"));
    mensajes.push(json!({ "role": "user", "content": contenido_usr }));

    let mut chat = Map::new();
    if let Some(modelo) = peticion.get("model") {
        chat.insert("model".to_owned(), modelo.clone());
    }
    chat.insert("messages".to_owned(), Value::Array(mensajes));
    chat.insert("stream".to_owned(), Value::Bool(es_stream));
    if es_stream {
        chat.insert(
            "stream_options".to_owned(),
            json!({ "include_usage": true }),
        );
    }
    aplicar_opciones_ollama(&mut chat, peticion.get("options"));
    (Value::Object(chat), es_stream)
}

/// Convierte respuesta no-stream de `/v1/chat/completions` al formato Ollama `/api/chat`.
pub(crate) fn respuesta_ollama_chat_desde_chat(
    peticion: &Map<String, Value>,
    chat_resp: &Value,
) -> Value {
    let choice = chat_resp
        .get("choices")
        .and_then(Value::as_array)
        .and_then(|a| a.first());
    let fin = choice
        .and_then(|c| c.get("finish_reason"))
        .and_then(Value::as_str);
    let message = choice.and_then(|c| c.get("message"));
    let uso = chat_resp.get("usage").and_then(Value::as_object);
    let contenido = message
        .and_then(|m| m.get("content"))
        .and_then(Value::as_str)
        .unwrap_or("");
    let tool_calls = message
        .and_then(|m| m.get("tool_calls"))
        .and_then(Value::as_array)
        .filter(|a| !a.is_empty());

    let mut msg_out = Map::new();
    msg_out.insert("role".to_owned(), Value::String("assistant".to_owned()));
    msg_out.insert("content".to_owned(), Value::String(contenido.to_owned()));
    if let Some(tcs) = tool_calls {
        msg_out.insert(
            "tool_calls".to_owned(),
            Value::Array(salida_tool_calls_ollama(Some(tcs.as_slice()))),
        );
    }
    let modelo = peticion
        .get("model")
        .cloned()
        .unwrap_or_else(|| Value::String(String::new()));
    let mut resp = Map::new();
    resp.insert("model".to_owned(), modelo);
    resp.insert("created_at".to_owned(), Value::String(iso_utc_ahora()));
    resp.insert("message".to_owned(), Value::Object(msg_out));
    resp.insert("done".to_owned(), Value::Bool(true));
    resp.insert(
        "done_reason".to_owned(),
        Value::String(done_reason_ollama(fin).to_owned()),
    );
    resp.insert(
        "prompt_eval_count".to_owned(),
        Value::from(entero_uso(uso.and_then(|u| u.get("prompt_tokens")))),
    );
    resp.insert(
        "eval_count".to_owned(),
        Value::from(entero_uso(uso.and_then(|u| u.get("completion_tokens")))),
    );
    Value::Object(resp)
}

/// Convierte respuesta no-stream de `/v1/chat/completions` al formato Ollama `/api/generate`.
pub(crate) fn respuesta_ollama_generate_desde_chat(
    peticion: &Map<String, Value>,
    chat_resp: &Value,
) -> Value {
    let choice = chat_resp
        .get("choices")
        .and_then(Value::as_array)
        .and_then(|a| a.first());
    let fin = choice
        .and_then(|c| c.get("finish_reason"))
        .and_then(Value::as_str);
    let uso = chat_resp.get("usage").and_then(Value::as_object);
    let contenido = choice
        .and_then(|c| c.get("message"))
        .and_then(|m| m.get("content"))
        .and_then(Value::as_str)
        .unwrap_or("");
    let modelo = peticion
        .get("model")
        .cloned()
        .unwrap_or_else(|| Value::String(String::new()));
    let mut resp = Map::new();
    resp.insert("model".to_owned(), modelo);
    resp.insert("created_at".to_owned(), Value::String(iso_utc_ahora()));
    resp.insert("response".to_owned(), Value::String(contenido.to_owned()));
    resp.insert("done".to_owned(), Value::Bool(true));
    resp.insert(
        "done_reason".to_owned(),
        Value::String(done_reason_ollama(fin).to_owned()),
    );
    resp.insert(
        "prompt_eval_count".to_owned(),
        Value::from(entero_uso(uso.and_then(|u| u.get("prompt_tokens")))),
    );
    resp.insert(
        "eval_count".to_owned(),
        Value::from(entero_uso(uso.and_then(|u| u.get("completion_tokens")))),
    );
    Value::Object(resp)
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn argumentos_a_dict_lista_envuelve_en_raw() {
        let entrada = json!([1, 2, 3]);
        assert_eq!(
            argumentos_a_dict(Some(&entrada)),
            json!({ "_raw": [1, 2, 3] }),
            "una lista se envuelve en _raw"
        );
    }

    #[test]
    fn argumentos_vacios_son_json_objeto() {
        let vacio = json!("");
        let espacios = json!("   ");
        let nulo = Value::Null;
        for entrada in [Some(&vacio), Some(&espacios), Some(&nulo), None] {
            assert_eq!(
                argumentos_a_dict(entrada),
                json!({}),
                "los argumentos vacíos de una herramienta son un objeto"
            );
            assert_eq!(
                argumentos_a_string(entrada),
                "{}",
                "los argumentos vacíos de una herramienta viajan como JSON válido"
            );
        }
        let lleno = json!("{\"q\": \"hola\"}");
        assert_eq!(argumentos_a_dict(Some(&lleno)), json!({ "q": "hola" }));
        assert_eq!(argumentos_a_string(Some(&lleno)), "{\"q\": \"hola\"}");
    }

    #[test]
    fn mensajes_anthropic_coloca_tool_result_antes_que_texto_usuario() {
        let msgs = vec![
            json!({ "role": "user", "content": "busca" }),
            json!({
                "role": "assistant",
                "content": [{ "type": "tool_use", "id": "call_1", "name": "buscar", "input": { "q": "hola" } }]
            }),
            json!({
                "role": "user",
                "content": [
                    { "type": "text", "text": "y resume" },
                    { "type": "tool_result", "tool_use_id": "call_1", "content": "resultado" }
                ]
            }),
        ];
        let out = mensajes_anthropic(Some(&msgs), None);
        let roles: Vec<&str> = out
            .iter()
            .filter_map(|m| m.get("role").and_then(Value::as_str))
            .collect();
        assert_eq!(
            roles,
            vec!["user", "assistant", "tool", "user"],
            "tool_result precede al texto del usuario"
        );
        assert_eq!(
            out[2].get("tool_call_id"),
            Some(&json!("call_1")),
            "conserva tool_call_id"
        );
        assert_eq!(
            out[3].get("content"),
            Some(&json!("y resume")),
            "conserva texto tras tool_result"
        );
    }

    #[test]
    fn ollama_imagen_png_detecta_mime() {
        assert_eq!(
            imagen_ollama_a_url("iVBORw0KGgo="),
            "data:image/png;base64,iVBORw0KGgo=",
            "prefijo PNG detectado"
        );
        assert_eq!(
            imagen_ollama_a_url("/9j/AAAA"),
            "data:image/jpeg;base64,/9j/AAAA",
            "fallback JPEG"
        );
    }

    #[test]
    fn iso_utc_tiene_formato_ollama() {
        let ts = iso_utc_ahora();
        assert!(ts.ends_with('Z'), "termina en Z: {ts}");
        assert_eq!(ts.len(), 27, "YYYY-MM-DDTHH:MM:SS.ffffffZ: {ts}");
    }
}
