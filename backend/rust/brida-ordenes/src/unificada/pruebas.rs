//! Pruebas unitarias y de integración del servidor HTTP unificado (paridad con `test_api_unificada.py`
//! y `test_unificada_sondeo.py`). Corren 100 % en loopback local con un simulador de gateway en
//! proceso; nunca tocan el HOME real, el llavero ni la red externa.

use std::fmt::Write as _;
use std::io::{BufRead as _, BufReader, Read as _, Write as _};
use std::net::{Ipv4Addr, Ipv6Addr, SocketAddr, TcpListener, TcpStream};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant};

use brida_nucleo::json_py::volcar;
use serde_json::{Value, json};

use crate::unificada::ANALIZADOR;
use crate::unificada::http::analizar_host;
use crate::unificada::servidor::{ConfigServidor, ParadorServidor, ServidorUnificada};

const MODELO_TEXTO: &str = "modelo-texto";
const MODELO_TOOL: &str = "modelo-herramienta";
const MODELO_TEXTO_Y_TOOL: &str = "modelo-texto-y-herramienta";
const MODELO_ERROR_STREAM: &str = "modelo-error-stream";
const MODELO_CAIDA_STREAM: &str = "modelo-caida-stream";
const MODELO_CON_BARRA: &str = "org/modelo";
const MODELO_DESCONOCIDO: &str = "modelo-inexistente";

// ---------------------------------------------------------------------------
// Simulador de gateway mcode-servidor en proceso
// ---------------------------------------------------------------------------

type CapturaSimulador = Arc<Mutex<Vec<(String, String, Vec<u8>)>>>;

struct SimuladorGestor {
    puerto: u16,
    captura: CapturaSimulador,
    parar: Arc<AtomicBool>,
    hilo: Option<JoinHandle<()>>,
}

impl SimuladorGestor {
    fn iniciar() -> Self {
        let Ok(listener) = TcpListener::bind(SocketAddr::from((Ipv4Addr::LOCALHOST, 0))) else {
            panic!("no se pudo enlazar simulador de gateway");
        };
        let Ok(addr) = listener.local_addr() else {
            panic!("sin dirección local en simulador");
        };
        let _ = listener.set_nonblocking(true);
        let captura = Arc::new(Mutex::new(Vec::new()));
        let parar = Arc::new(AtomicBool::new(false));
        let cap_h = Arc::clone(&captura);
        let par_h = Arc::clone(&parar);
        let hilo = thread::spawn(move || {
            while !par_h.load(Ordering::Acquire) {
                match listener.accept() {
                    Ok((stream, _)) => {
                        let _ = stream.set_nonblocking(false);
                        let cap_c = Arc::clone(&cap_h);
                        thread::spawn(move || atender_simulador(stream, &cap_c));
                    }
                    Err(_) => thread::sleep(Duration::from_millis(5)),
                }
            }
        });
        Self {
            puerto: addr.port(),
            captura,
            parar,
            hilo: Some(hilo),
        }
    }

    fn url(&self) -> String {
        format!("http://127.0.0.1:{}", self.puerto)
    }

    fn ultima_peticion_json(&self) -> Value {
        let Ok(guard) = self.captura.lock() else {
            panic!("mutex de captura envenenado");
        };
        let Some((_, _, cuerpo)) = guard.last() else {
            panic!("sin peticiones capturadas en el simulador");
        };
        match serde_json::from_slice(cuerpo) {
            Ok(v) => v,
            Err(e) => panic!("cuerpo capturado no es JSON: {e}"),
        }
    }
}

impl Drop for SimuladorGestor {
    fn drop(&mut self) {
        self.parar.store(true, Ordering::Release);
        if let Some(h) = self.hilo.take() {
            let _ = h.join();
        }
    }
}

fn ssr_sse(eventos: &[Value]) -> Vec<u8> {
    let mut out = Vec::new();
    for e in eventos {
        out.extend_from_slice(format!("data: {}\n\n", volcar(e)).as_bytes());
    }
    out.extend_from_slice(b"data: [DONE]\n\n");
    out
}

fn chunk_chat(ident: &str, contenido: Option<&str>, tool_calls: Option<Value>) -> Value {
    let mut delta = serde_json::Map::new();
    if let Some(c) = contenido {
        delta.insert("content".to_owned(), Value::String(c.to_owned()));
    }
    if let Some(tcs) = tool_calls {
        delta.insert("tool_calls".to_owned(), tcs);
    }
    json!({
        "id": "chatcmpl-simulado",
        "object": "chat.completion.chunk",
        "created": 1_700_000_000,
        "model": ident,
        "choices": [{ "index": 0, "delta": Value::Object(delta), "finish_reason": Value::Null }],
    })
}

fn escribir_json_sim(stream: &mut TcpStream, codigo: u16, datos: &Value) {
    let cuerpo = volcar(datos);
    let resp = format!(
        "HTTP/1.1 {codigo} OK\r\n\
         Content-Type: application/json\r\n\
         Content-Length: {}\r\n\
         Connection: close\r\n\r\n{cuerpo}",
        cuerpo.len()
    );
    let _ = stream.write_all(resp.as_bytes());
    let _ = stream.flush();
}

fn escribir_chunked_sim(stream: &mut TcpStream, datos: &[u8], tipo: &str) {
    let cab = format!(
        "HTTP/1.1 200 OK\r\n\
         Content-Type: {tipo}\r\n\
         Transfer-Encoding: chunked\r\n\
         Connection: close\r\n\r\n"
    );
    let _ = stream.write_all(cab.as_bytes());
    for trozo in datos.chunks(4096) {
        let _ = write!(stream, "{:X}\r\n", trozo.len());
        let _ = stream.write_all(trozo);
        let _ = stream.write_all(b"\r\n");
    }
    let _ = stream.write_all(b"0\r\n\r\n");
    let _ = stream.flush();
}

fn atender_simulador_get(stream: &mut TcpStream, ruta: &str) {
    match ruta {
        "/health" => {
            escribir_json_sim(
                stream,
                200,
                &json!({ "status": "ok", "instancia": "simulado" }),
            );
        }
        "/v1/models" | "/models" => {
            escribir_json_sim(
                stream,
                200,
                &json!({
                    "object": "list",
                    "data": [
                        { "id": MODELO_TEXTO, "object": "model", "owned_by": "simulado" },
                        { "id": MODELO_TOOL, "object": "model", "owned_by": "simulado" },
                        { "id": MODELO_TEXTO_Y_TOOL, "object": "model", "owned_by": "simulado" },
                        { "id": MODELO_CON_BARRA, "object": "model", "owned_by": "simulado" },
                    ],
                }),
            );
        }
        _ => {
            escribir_json_sim(
                stream,
                404,
                &json!({ "error": { "message": format!("ruta desconocida: {ruta}") } }),
            );
        }
    }
}

fn atender_simulador_chat_stream(stream: &mut TcpStream, modelo: &str) {
    if modelo == MODELO_CAIDA_STREAM {
        let cab = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n";
        let parcial = format!(
            "data: {}\n\n",
            volcar(&chunk_chat(modelo, Some("parcial "), None))
        );
        let _ = stream.write_all(cab.as_bytes());
        let _ = write!(stream, "{:X}\r\n{parcial}\r\n", parcial.len());
        let _ = stream.flush();
        return;
    }
    let datos = match modelo {
        MODELO_ERROR_STREAM => ssr_sse(&[
            chunk_chat(modelo, Some("parcial "), None),
            json!({ "error": { "message": "fallo del backend a mitad", "type": "server_error" } }),
        ]),
        MODELO_TEXTO_Y_TOOL => ssr_sse(&[
            chunk_chat(modelo, Some("voy a buscar"), None),
            chunk_chat(
                modelo,
                None,
                Some(
                    json!([{ "index": 0, "id": "call_simulado_2", "type": "function", "function": { "name": "buscar", "arguments": "" } }]),
                ),
            ),
            chunk_chat(
                modelo,
                None,
                Some(
                    json!([{ "index": 0, "id": Value::Null, "type": Value::Null, "function": { "arguments": "{\"q\":\"hola\"}" } }]),
                ),
            ),
            json!({
                "id": "chatcmpl-simulado", "object": "chat.completion.chunk", "created": 1_700_000_000, "model": modelo,
                "choices": [{ "index": 0, "delta": {}, "finish_reason": "tool_calls" }],
                "usage": { "prompt_tokens": 9, "completion_tokens": 6, "total_tokens": 15 },
            }),
        ]),
        MODELO_TOOL => ssr_sse(&[
            chunk_chat(
                modelo,
                None,
                Some(
                    json!([{ "index": 0, "id": "call_simulado_1", "type": "function", "function": { "name": "buscar", "arguments": "" } }]),
                ),
            ),
            chunk_chat(
                modelo,
                None,
                Some(
                    json!([{ "index": 0, "id": Value::Null, "type": Value::Null, "function": { "arguments": "{\"q\":\"hola\"}" } }]),
                ),
            ),
            json!({
                "id": "chatcmpl-simulado", "object": "chat.completion.chunk", "created": 1_700_000_000, "model": modelo,
                "choices": [{ "index": 0, "delta": {}, "finish_reason": "tool_calls" }],
                "usage": { "prompt_tokens": 7, "completion_tokens": 4, "total_tokens": 11 },
            }),
        ]),
        _ => ssr_sse(&[
            chunk_chat(modelo, Some("hola "), None),
            chunk_chat(modelo, Some("mundo"), None),
            json!({
                "id": "chatcmpl-simulado", "object": "chat.completion.chunk", "created": 1_700_000_000, "model": modelo,
                "choices": [{ "index": 0, "delta": {}, "finish_reason": "stop" }],
                "usage": { "prompt_tokens": 7, "completion_tokens": 2, "total_tokens": 9 },
            }),
        ]),
    };
    escribir_chunked_sim(stream, &datos, "text/event-stream");
}

fn atender_simulador_post(stream: &mut TcpStream, ruta: &str, pet: &Value) {
    let modelo = pet.get("model").and_then(Value::as_str).unwrap_or("");
    if modelo == MODELO_DESCONOCIDO {
        escribir_json_sim(
            stream,
            400,
            &json!({ "error": { "message": format!("falta «model» o no está en el catálogo: {modelo}") } }),
        );
        return;
    }
    match ruta {
        "/v1/chat/completions" => {
            if pet.get("stream") == Some(&Value::Bool(true)) {
                atender_simulador_chat_stream(stream, modelo);
            } else if modelo == MODELO_TOOL {
                escribir_json_sim(
                    stream,
                    200,
                    &json!({
                        "id": "chatcmpl-simulado", "object": "chat.completion", "created": 1_700_000_000, "model": modelo,
                        "choices": [{
                            "index": 0,
                            "message": {
                                "role": "assistant", "content": Value::Null,
                                "tool_calls": [{ "id": "call_simulado_1", "type": "function", "function": { "name": "buscar", "arguments": "{\"q\":\"hola\"}" } }],
                            },
                            "finish_reason": "tool_calls",
                        }],
                        "usage": { "prompt_tokens": 7, "completion_tokens": 4, "total_tokens": 11 },
                    }),
                );
            } else {
                escribir_json_sim(
                    stream,
                    200,
                    &json!({
                        "id": "chatcmpl-simulado", "object": "chat.completion", "created": 1_700_000_000, "model": modelo,
                        "choices": [{ "index": 0, "message": { "role": "assistant", "content": "hola mundo" }, "finish_reason": "stop" }],
                        "usage": { "prompt_tokens": 7, "completion_tokens": 2, "total_tokens": 9 },
                    }),
                );
            }
        }
        "/v1/completions" => {
            escribir_json_sim(
                stream,
                200,
                &json!({
                    "id": "cmpl-simulado", "object": "text_completion", "created": 1_700_000_000, "model": modelo,
                    "choices": [{ "index": 0, "text": "hola mundo", "finish_reason": "stop", "logprobs": Value::Null }],
                    "usage": { "prompt_tokens": 5, "completion_tokens": 2, "total_tokens": 7 },
                }),
            );
        }
        "/v1/embeddings" => {
            let n = pet
                .get("input")
                .and_then(Value::as_array)
                .map_or(1, |a| a.len().max(1));
            let data: Vec<Value> = (0..n)
                .map(|i| {
                    let primero = match i {
                        0 => 0.1,
                        1 => 0.2,
                        _ => 0.3,
                    };
                    json!({ "object": "embedding", "index": i, "embedding": [primero, 0.2, 0.3] })
                })
                .collect();
            escribir_json_sim(
                stream,
                200,
                &json!({ "object": "list", "data": data, "model": modelo, "usage": { "prompt_tokens": 3, "total_tokens": 3 } }),
            );
        }
        _ => {
            escribir_json_sim(
                stream,
                404,
                &json!({ "error": { "message": format!("ruta desconocida: {ruta}") } }),
            );
        }
    }
}

fn atender_simulador(stream: TcpStream, captura: &CapturaSimulador) {
    let _ = stream.set_read_timeout(Some(Duration::from_secs(5)));
    let mut lector = BufReader::new(stream);
    let mut linea = String::new();
    if lector.read_line(&mut linea).unwrap_or(0) == 0 {
        return;
    }
    let mut partes = linea.split_whitespace();
    let metodo = partes.next().unwrap_or("").to_owned();
    let ruta_raw = partes.next().unwrap_or("/");
    let ruta = ruta_raw
        .split('?')
        .next()
        .unwrap_or("")
        .trim_end_matches('/')
        .to_owned();
    let mut cl: usize = 0;
    loop {
        let mut h = String::new();
        if lector.read_line(&mut h).unwrap_or(0) == 0 {
            break;
        }
        let limpia = h.trim_end_matches(['\r', '\n']);
        if limpia.is_empty() {
            break;
        }
        if let Some((k, v)) = limpia.split_once(':')
            && k.trim().eq_ignore_ascii_case("content-length")
        {
            cl = v.trim().parse().unwrap_or(0);
        }
    }
    let mut cuerpo = vec![0_u8; cl];
    if cl > 0 && lector.read_exact(&mut cuerpo).is_err() {
        return;
    }
    let mut stream = lector.into_inner();
    if metodo == "GET" {
        atender_simulador_get(&mut stream, &ruta);
        return;
    }
    if let Ok(mut g) = captura.lock() {
        g.push((metodo, ruta.clone(), cuerpo.clone()));
    }
    let bytes = if cuerpo.is_empty() {
        b"{}".as_slice()
    } else {
        cuerpo.as_slice()
    };
    let Ok(pet) = serde_json::from_slice::<Value>(bytes) else {
        escribir_json_sim(
            &mut stream,
            400,
            &json!({ "error": { "message": "cuerpo JSON inválido" } }),
        );
        return;
    };
    atender_simulador_post(&mut stream, &ruta, &pet);
}

// ---------------------------------------------------------------------------
// Arnés de pruebas HTTP contra ServidorUnificada
// ---------------------------------------------------------------------------

struct EntornoPrueba {
    sim: SimuladorGestor,
    puerto: u16,
    token: Option<String>,
    parador: ParadorServidor,
    hilo: Option<JoinHandle<()>>,
}

impl EntornoPrueba {
    fn iniciar(mut cfg: ConfigServidor) -> Self {
        let sim = SimuladorGestor::iniciar();
        cfg.gestor_url = sim.url();
        cfg.puerto = 0;
        let token = cfg.token.clone();
        let Ok(srv) = ServidorUnificada::crear(&cfg) else {
            panic!("no se pudo crear ServidorUnificada");
        };
        let puerto = srv.puerto();
        let parador = srv.disparador_parada();
        let hilo = thread::spawn(move || srv.servir());
        Self {
            sim,
            puerto,
            token,
            parador,
            hilo: Some(hilo),
        }
    }

    fn base() -> Self {
        Self::iniciar(ConfigServidor {
            inactividad_min: 0.0,
            ..ConfigServidor::default()
        })
    }

    fn pedir_raw(&self, req_bytes: &[u8]) -> (u16, Vec<(String, String)>, Vec<u8>) {
        let Ok(mut s) = TcpStream::connect(SocketAddr::from((Ipv4Addr::LOCALHOST, self.puerto)))
        else {
            panic!("no se pudo conectar al servidor de pruebas");
        };
        let _ = s.set_read_timeout(Some(Duration::from_secs(5)));
        let _ = s.write_all(req_bytes);
        let _ = s.flush();
        let mut raw = Vec::new();
        let _ = s.read_to_end(&mut raw);
        parsear_respuesta_raw(&raw)
    }

    fn pedir(
        &self,
        metodo: &str,
        ruta: &str,
        cuerpo: Option<&Value>,
        extra: &[(&str, &str)],
    ) -> (u16, Vec<(String, String)>, Vec<u8>) {
        let body_str = cuerpo.map(volcar);
        let body_bytes = body_str.as_deref().unwrap_or("").as_bytes();
        let mut req = format!(
            "{metodo} {ruta} HTTP/1.1\r\nHost: 127.0.0.1:{}\r\nConnection: close\r\n",
            self.puerto
        );
        if let Some(ref tok) = self.token
            && !extra
                .iter()
                .any(|(k, _)| k.eq_ignore_ascii_case("authorization"))
        {
            let _ = write!(req, "Authorization: Bearer {tok}\r\n");
        }
        let tiene_ct = extra
            .iter()
            .any(|(k, _)| k.eq_ignore_ascii_case("content-type"));
        if !tiene_ct && (cuerpo.is_some() || metodo == "POST") {
            req.push_str("Content-Type: application/json\r\n");
        }
        if cuerpo.is_some() {
            let _ = write!(req, "Content-Length: {}\r\n", body_bytes.len());
        }
        for (k, v) in extra {
            let _ = write!(req, "{k}: {v}\r\n");
        }
        req.push_str("\r\n");
        let mut todo = req.into_bytes();
        todo.extend_from_slice(body_bytes);
        self.pedir_raw(&todo)
    }

    fn pedir_json(
        &self,
        metodo: &str,
        ruta: &str,
        cuerpo: Option<&Value>,
        extra: &[(&str, &str)],
    ) -> (u16, Value, Vec<(String, String)>) {
        let (st, hdrs, raw) = self.pedir(metodo, ruta, cuerpo, extra);
        let val = match serde_json::from_slice(&raw) {
            Ok(v) => v,
            Err(e) => panic!(
                "respuesta no es JSON (status={st}): {e}; raw={}",
                String::from_utf8_lossy(&raw)
            ),
        };
        (st, val, hdrs)
    }
}

impl Drop for EntornoPrueba {
    fn drop(&mut self) {
        self.parador.detener();
        if let Some(h) = self.hilo.take() {
            let _ = h.join();
        }
    }
}

fn decodificar_chunked(raw: &[u8]) -> Vec<u8> {
    let mut out = Vec::new();
    let mut i = 0;
    while i < raw.len() {
        let Some(fin_linea) = raw[i..].windows(2).position(|w| w == b"\r\n") else {
            break;
        };
        let hex = String::from_utf8_lossy(&raw[i..i + fin_linea]);
        let Ok(tam) = usize::from_str_radix(hex.trim(), 16) else {
            break;
        };
        i += fin_linea + 2;
        if tam == 0 {
            break;
        }
        let fin = (i + tam).min(raw.len());
        out.extend_from_slice(&raw[i..fin]);
        i = (fin + 2).min(raw.len());
    }
    out
}

fn parsear_respuesta_raw(raw: &[u8]) -> (u16, Vec<(String, String)>, Vec<u8>) {
    let sep = raw.windows(4).position(|w| w == b"\r\n\r\n");
    let (head, body_raw) = match sep {
        Some(p) => (&raw[..p], &raw[p + 4..]),
        None => (raw, &[][..]),
    };
    let head_txt = String::from_utf8_lossy(head);
    let mut lineas = head_txt.split("\r\n");
    let primera = lineas.next().unwrap_or("");
    let status = primera
        .split_whitespace()
        .nth(1)
        .and_then(|s| s.parse::<u16>().ok())
        .unwrap_or(0);
    let mut hdrs = Vec::new();
    for l in lineas {
        if let Some((k, v)) = l.split_once(':') {
            hdrs.push((k.trim().to_ascii_lowercase(), v.trim().to_owned()));
        }
    }
    let es_chunked = hdrs
        .iter()
        .any(|(k, v)| k == "transfer-encoding" && v.to_ascii_lowercase().contains("chunked"));
    let body = if es_chunked {
        decodificar_chunked(body_raw)
    } else {
        body_raw.to_vec()
    };
    (status, hdrs, body)
}

fn hdr<'a>(hdrs: &'a [(String, String)], nombre: &str) -> Option<&'a str> {
    hdrs.iter()
        .find(|(k, _)| k == nombre)
        .map(|(_, v)| v.as_str())
}

fn eventos_sse(cuerpo: &str) -> Vec<(Option<String>, Value)> {
    let mut out = Vec::new();
    for bloque in cuerpo.split("\n\n") {
        let mut ev = None;
        let mut data = Vec::new();
        for l in bloque.lines() {
            let t = l.trim();
            if let Some(r) = t.strip_prefix("event:") {
                ev = Some(r.trim().to_owned());
            } else if let Some(r) = t.strip_prefix("data:") {
                data.push(r.trim());
            }
        }
        if data.is_empty() {
            continue;
        }
        let unido = data.join("\n");
        if unido == "[DONE]" {
            continue;
        }
        if let Ok(v) = serde_json::from_str::<Value>(&unido) {
            out.push((ev, v));
        }
    }
    out
}

fn lineas_ndjson(cuerpo: &str) -> Vec<Value> {
    cuerpo
        .lines()
        .filter(|l| !l.trim().is_empty())
        .filter_map(|l| serde_json::from_str(l).ok())
        .collect()
}

// ---------------------------------------------------------------------------
// Pruebas de contrato
// ---------------------------------------------------------------------------

#[test]
fn ayuda_cli_coincide_byte_a_byte_con_python() {
    let esperado = include_str!("../../../app-cases/ayuda-unificada.stdout");
    assert_eq!(
        ANALIZADOR.ayuda(),
        esperado,
        "la ayuda de unificada debe coincidir byte a byte con app-cases/ayuda-unificada.stdout"
    );
}

#[test]
fn seguridad_web_host_origin_content_type_y_options() {
    let e = EntornoPrueba::base();

    let (st, _, _) =
        e.pedir_raw(b"GET /health HTTP/1.1\r\nHost: evil.example\r\nConnection: close\r\n\r\n");
    assert_eq!(st, 403, "Host ajeno rechazado con 403");

    let (st, _, _) =
        e.pedir_raw(b"GET /health HTTP/1.1\r\nHost: 127.0.0.1:9999\r\nConnection: close\r\n\r\n");
    assert_eq!(st, 200, "por un túnel, el puerto es otro");

    let (st, _, _) = e.pedir("GET", "/health", None, &[("Origin", "http://evil.example")]);
    assert_eq!(st, 403, "Origin ajeno rechazado con 403");

    let origen_ok = format!("http://127.0.0.1:{}", e.puerto);
    let (st, _, _) = e.pedir("GET", "/health", None, &[("Origin", &origen_ok)]);
    assert_eq!(st, 200, "Origin loopback mismo puerto aceptado");

    let cuerpo =
        json!({ "model": MODELO_TEXTO, "messages": [{ "role": "user", "content": "hola" }] });
    let (st, _, _) = e.pedir(
        "POST",
        "/v1/chat/completions",
        Some(&cuerpo),
        &[("Content-Type", "text/plain")],
    );
    assert_eq!(st, 415, "POST text/plain rechazado con 415");

    let (st, _, _) = e.pedir(
        "POST",
        "/v1/chat/completions",
        Some(&cuerpo),
        &[("Content-Type", "application/json; charset=utf-8")],
    );
    assert_eq!(st, 200, "POST application/json con charset aceptado");

    let (st, hdrs, _) = e.pedir("OPTIONS", "/v1/chat/completions", None, &[]);
    assert_eq!(st, 204, "OPTIONS responde 204");
    assert!(hdr(&hdrs, "allow").is_some(), "OPTIONS incluye Allow");
    assert_ne!(
        hdr(&hdrs, "access-control-allow-origin"),
        Some("*"),
        "OPTIONS nunca expone CORS abierto"
    );

    let (st, hdrs, _) = e.pedir(
        "OPTIONS",
        "/v1/chat/completions",
        None,
        &[("Origin", "http://evil.example")],
    );
    assert_eq!(st, 403, "OPTIONS con Origin ajeno da 403");
    assert!(
        hdr(&hdrs, "access-control-allow-origin").is_none(),
        "OPTIONS 403 sin ACAO"
    );
}

#[test]
fn slowloris_timeout_conexiones_memoria_y_goteo() {
    let e = EntornoPrueba::iniciar(ConfigServidor {
        timeout: 0.35,
        max_conexiones: 2,
        max_memoria_cuerpos: 256,
        inactividad_min: 0.0,
        ..ConfigServidor::default()
    });

    // 1. Timeout leyendo cuerpo lento -> 408
    let t0 = Instant::now();
    let Ok(mut s) = TcpStream::connect(SocketAddr::from((Ipv4Addr::LOCALHOST, e.puerto))) else {
        panic!("conexión fallida");
    };
    let _ = s.set_read_timeout(Some(Duration::from_secs(3)));
    let req = format!(
        "POST /v1/chat/completions HTTP/1.1\r\nHost: 127.0.0.1:{}\r\nContent-Type: application/json\r\nContent-Length: 100\r\n\r\n{{}} ",
        e.puerto
    );
    let _ = s.write_all(req.as_bytes());
    let mut buf = [0_u8; 4096];
    let n = s.read(&mut buf).unwrap_or(0);
    drop(s);
    assert!(
        t0.elapsed() < Duration::from_secs(2),
        "timeout cuerpo lento a tiempo"
    );
    let prim = String::from_utf8_lossy(&buf[..n]);
    assert!(prim.contains("408"), "debe devolver 408, recibido: {prim}");

    // 2. Tope de conexiones concurrentes -> 503 inmediato
    let mut retenidas = Vec::new();
    for _ in 0..2 {
        let Ok(mut c) = TcpStream::connect(SocketAddr::from((Ipv4Addr::LOCALHOST, e.puerto)))
        else {
            panic!("conexión retenida fallida");
        };
        let _ = write!(
            c,
            "POST /v1/chat/completions HTTP/1.1\r\nHost: 127.0.0.1:{}\r\n",
            e.puerto
        );
        retenidas.push(c);
    }
    thread::sleep(Duration::from_millis(50));
    let (st3, _, _) = e.pedir("GET", "/health", None, &[]);
    assert_eq!(st3, 503, "tercera conexión concurrente recibe 503");
    drop(retenidas);
    thread::sleep(Duration::from_millis(400));

    // 3. Límite de memoria para cuerpos -> 503
    let grande = json!({ "model": MODELO_TEXTO, "messages": [{ "role": "user", "content": "a".repeat(400) }] });
    let (st_mem, _, _) = e.pedir("POST", "/v1/chat/completions", Some(&grande), &[]);
    assert_eq!(
        st_mem, 503,
        "cuerpo mayor que presupuesto de memoria da 503"
    );

    // 4. Goteo lento corta al vencer el plazo total
    let t1 = Instant::now();
    let Ok(mut g) = TcpStream::connect(SocketAddr::from((Ipv4Addr::LOCALHOST, e.puerto))) else {
        panic!("conexión goteo fallida");
    };
    let _ = g.set_read_timeout(Some(Duration::from_millis(300)));
    let _ = write!(
        g,
        "POST /v1/chat/completions HTTP/1.1\r\nHost: 127.0.0.1:{}\r\nContent-Type: application/json\r\nContent-Length: 40\r\n\r\n",
        e.puerto
    );
    let mut cortado = false;
    for _ in 0..20 {
        if g.write_all(b" ").is_err() {
            cortado = true;
            break;
        }
        thread::sleep(Duration::from_millis(120));
        if t1.elapsed() > Duration::from_secs(2) {
            break;
        }
    }
    let mut resp_g = [0_u8; 4096];
    let ng = g.read(&mut resp_g).unwrap_or(0);
    let texto_g = String::from_utf8_lossy(&resp_g[..ng]);
    assert!(
        t1.elapsed() < Duration::from_millis(1800),
        "goteo cortado a tiempo"
    );
    assert!(
        cortado || texto_g.contains("408"),
        "esperado corte o 408; texto={texto_g}"
    );
}

#[test]
fn cuerpo_excesivo_413_sin_desincronizar_y_chunked_501() {
    let e = EntornoPrueba::iniciar(ConfigServidor {
        max_cuerpo: 256,
        inactividad_min: 0.0,
        ..ConfigServidor::default()
    });
    let payload = volcar(
        &json!({ "model": MODELO_TEXTO, "messages": [{ "role": "user", "content": "x".repeat(512) }] }),
    );
    let req = format!(
        "POST /v1/chat/completions HTTP/1.1\r\n\
         Host: 127.0.0.1:{}\r\n\
         Content-Type: application/json\r\n\
         Content-Length: {}\r\n\
         Connection: keep-alive\r\n\r\n{payload}",
        e.puerto,
        payload.len()
    );
    let Ok(mut s) = TcpStream::connect(SocketAddr::from((Ipv4Addr::LOCALHOST, e.puerto))) else {
        panic!("conexión fallida");
    };
    let _ = s.set_read_timeout(Some(Duration::from_secs(1)));
    let _ = s.write_all(req.as_bytes());
    let mut raw = Vec::new();
    let _ = s.read_to_end(&mut raw);
    let texto = String::from_utf8_lossy(&raw);
    assert_eq!(
        texto.matches("HTTP/1.1 ").count(),
        1,
        "solo una respuesta 413 sin desincronizar keep-alive: {texto}"
    );
    assert!(texto.contains("413"), "código 413: {texto}");
    assert!(
        texto.to_ascii_lowercase().contains("connection: close"),
        "413 cierra conexión: {texto}"
    );

    let req_chunked = format!(
        "POST /v1/chat/completions HTTP/1.1\r\n\
         Host: 127.0.0.1:{}\r\n\
         Content-Type: application/json\r\n\
         Transfer-Encoding: chunked\r\n\
         Connection: close\r\n\r\n2\r\n{{}}\r\n0\r\n\r\n",
        e.puerto
    );
    let (st_te, _, _) = e.pedir_raw(req_chunked.as_bytes());
    assert_eq!(
        st_te, 501,
        "Transfer-Encoding en petición rechazado con 501"
    );

    // Repetida, no vale quedarse con la primera: el cuerpo se tomaría por la petición siguiente.
    for (cabeceras, estado) in [
        ("Content-Length: 0\r\nContent-Length: 2", "400"),
        ("Transfer-Encoding:\r\nTransfer-Encoding: chunked", "501"),
    ] {
        let repetida = format!(
            "POST /v1/chat/completions HTTP/1.1\r\nHost: 127.0.0.1:{}\r\nContent-Type: application/json\r\n{cabeceras}\r\n\r\n{{}}",
            e.puerto
        );
        let mut s = TcpStream::connect(("127.0.0.1", e.puerto)).unwrap();
        s.set_read_timeout(Some(Duration::from_secs(5))).unwrap();
        s.write_all(repetida.as_bytes()).unwrap();
        let mut raw = Vec::new();
        s.read_to_end(&mut raw).unwrap();
        let texto = String::from_utf8_lossy(&raw);
        let estados: Vec<&str> = texto.split("HTTP/1.1 ").skip(1).map(|r| &r[..3]).collect();
        assert_eq!(estados, [estado], "{cabeceras}: {texto}");
    }

    // Quien ya ha enviado sus trozos ve el motivo sin esperar a que venza el plazo de la conexión.
    let ajena = req_chunked.replace("Connection: close", "Origin: https://web.example");
    let (st_ajena, _, _) = e.pedir_raw(ajena.as_bytes());
    assert_eq!(st_ajena, 403, "Origin ajeno con cuerpo por trozos");
}

#[test]
fn la_puerta_a_la_red_no_abre_sin_clave_y_la_pide_siempre() {
    let sin_clave = ConfigServidor {
        gestor_url: "http://127.0.0.1:1".to_owned(),
        puerto: 0,
        nombre_en_red: Some(String::new()),
        ..ConfigServidor::default()
    };
    let Err(error) = ServidorUnificada::crear(&sin_clave) else {
        panic!("abrió la red sin clave");
    };
    assert!(error.to_string().contains("exige una clave"), "{error}");

    let e = EntornoPrueba::iniciar(ConfigServidor {
        token: Some("clave-de-prueba".to_owned()),
        nombre_en_red: Some("Mi-Mac.local".to_owned()),
        inactividad_min: 0.0,
        ..ConfigServidor::default()
    });
    let pedir = |host: &str, clave: &str| {
        let peticion = format!(
            "GET /v1/models HTTP/1.1\r\nHost: {host}\r\nAuthorization: Bearer {clave}\r\nConnection: close\r\n\r\n"
        );
        e.pedir_raw(peticion.as_bytes()).0
    };
    assert_eq!(pedir("mi-mac.local:8929", "clave-de-prueba"), 200);
    assert_eq!(pedir("127.0.0.1", "clave-de-prueba"), 200);
    assert_eq!(pedir("mi-mac.local", "otra"), 401, "sin la clave no entra");
    assert_eq!(pedir("otro.example", "clave-de-prueba"), 403);
}

#[test]
fn validacion_config_y_autenticacion() {
    assert!(analizar_host("0.0.0.0").is_err(), "rechaza 0.0.0.0");
    for h in ["127.0.0.1", "localhost", "::1"] {
        assert_eq!(analizar_host(h).ok().as_deref(), Some(h), "acepta {h}");
    }
    assert!(
        ServidorUnificada::crear(&ConfigServidor {
            gestor_url: "http://192.168.1.1:8792".to_owned(),
            ..ConfigServidor::default()
        })
        .is_err(),
        "rechaza gestor no loopback"
    );
    assert!(
        ServidorUnificada::crear(&ConfigServidor {
            gestor_url: "http://127.0.0.1:1".to_owned(),
            token: Some("   ".to_owned()),
            ..ConfigServidor::default()
        })
        .is_err(),
        "rechaza token vacío"
    );
    for (timeout, inactividad_min, esperado, etiqueta) in [
        (1e300, 0.0, "rango", "timeout 1e300 fuera de rango"),
        (f64::NAN, 0.0, "finito", "timeout NaN"),
        (f64::INFINITY, 0.0, "finito", "timeout infinito"),
        (30.0, 1e300, "rango", "inactividad 1e300 fuera de rango"),
        (30.0, 1e18, "rango", "inactividad 1e18 fuera de rango"),
        (30.0, f64::NAN, "finita", "inactividad NaN"),
        (30.0, f64::INFINITY, "finita", "inactividad infinita"),
    ] {
        let cfg_mal = ConfigServidor {
            gestor_url: "http://127.0.0.1:1".to_owned(),
            puerto: 0,
            timeout,
            inactividad_min,
            ..ConfigServidor::default()
        };
        let Err(err) = ServidorUnificada::crear(&cfg_mal) else {
            panic!("debió rechazar {etiqueta}");
        };
        assert!(
            err.to_string().contains(esperado),
            "mensaje inesperado para {etiqueta}: {err}"
        );
    }

    let e = EntornoPrueba::iniciar(ConfigServidor {
        token: Some("secreto-largo-de-prueba".to_owned()),
        inactividad_min: 0.0,
        ..ConfigServidor::default()
    });
    let cuerpo =
        json!({ "model": MODELO_TEXTO, "messages": [{ "role": "user", "content": "hola" }] });
    let (st_sin, _, _) = e.pedir(
        "POST",
        "/v1/chat/completions",
        Some(&cuerpo),
        &[("Authorization", "")],
    );
    assert_eq!(st_sin, 401, "sin token devuelve 401");
    let (st_mal, _, _) = e.pedir(
        "POST",
        "/v1/chat/completions",
        Some(&cuerpo),
        &[("Authorization", "Bearer otro")],
    );
    assert_eq!(st_mal, 401, "token incorrecto devuelve 401");
    let (st_ok, _, _) = e.pedir("POST", "/v1/chat/completions", Some(&cuerpo), &[]);
    assert_eq!(st_ok, 200, "token Bearer correcto devuelve 200");
    let (st_key, _, _) = e.pedir(
        "POST",
        "/v1/chat/completions",
        Some(&cuerpo),
        &[
            ("Authorization", ""),
            ("x-api-key", "secreto-largo-de-prueba"),
        ],
    );
    assert_eq!(st_key, 200, "x-api-key correcto devuelve 200");
    let (st_m, _, raw_m) = e.pedir("GET", "/metrics", None, &[]);
    assert_eq!(st_m, 200, "métricas con token");
    assert!(
        String::from_utf8_lossy(&raw_m).contains("codigo=\"401\""),
        "401 queda contado en /metrics"
    );
}

#[test]
fn openai_passthrough_y_models() {
    let e = EntornoPrueba::base();

    let (st, datos, _) = e.pedir_json(
        "POST",
        "/v1/chat/completions",
        Some(
            &json!({ "model": MODELO_TEXTO, "messages": [{ "role": "user", "content": "hola" }] }),
        ),
        &[],
    );
    assert_eq!(st, 200, "chat relay 200");
    assert_eq!(
        datos["choices"][0]["message"]["content"], "hola mundo",
        "texto chat"
    );

    let (st, _, raw) = e.pedir(
        "POST",
        "/v1/chat/completions",
        Some(&json!({ "model": MODELO_TEXTO, "messages": [{ "role": "user", "content": "hola" }], "stream": true })),
        &[],
    );
    assert_eq!(st, 200, "chat stream 200");
    let evs = eventos_sse(&String::from_utf8_lossy(&raw));
    let txt: String = evs
        .iter()
        .filter_map(|(_, d)| d["choices"][0]["delta"]["content"].as_str())
        .collect();
    assert_eq!(txt, "hola mundo", "stream chat reconstruye texto");

    let (st, datos, _) = e.pedir_json(
        "POST",
        "/v1/completions",
        Some(&json!({ "model": MODELO_TEXTO, "prompt": "hola" })),
        &[],
    );
    assert_eq!(st, 200, "completions 200");
    assert_eq!(
        datos["choices"][0]["text"], "hola mundo",
        "completions texto"
    );

    let (st, datos, _) = e.pedir_json(
        "POST",
        "/v1/embeddings",
        Some(&json!({ "model": MODELO_TEXTO, "input": ["hola"] })),
        &[],
    );
    assert_eq!(st, 200, "embeddings 200");
    assert_eq!(
        datos["data"][0]["embedding"],
        json!([0.1, 0.2, 0.3]),
        "vector embeddings"
    );

    let (st, datos, _) = e.pedir_json("GET", &format!("/v1/models/{MODELO_TEXTO}"), None, &[]);
    assert_eq!(st, 200, "modelo individual 200");
    assert_eq!(datos["id"], MODELO_TEXTO, "id correcto");
    let (st404, _, _) = e.pedir_json("GET", "/v1/models/no-existe", None, &[]);
    assert_eq!(st404, 404, "modelo inexistente 404");
    let (st, datos, _) = e.pedir_json("GET", "/v1/models/org%2Fmodelo", None, &[]);
    assert_eq!(st, 200, "modelo individual con barra codificada 200");
    assert_eq!(datos["id"], MODELO_CON_BARRA, "id con barra decodificado");
}

#[test]
fn responses_api_stream_y_no_stream() {
    let e = EntornoPrueba::base();

    let (st, datos, hdrs) = e.pedir_json(
        "POST",
        "/v1/responses",
        Some(&json!({
            "model": MODELO_TEXTO,
            "input": [{
                "type": "message",
                "role": "user",
                "content": [
                    { "type": "input_text", "text": "describe" },
                    { "type": "input_image", "image_url": "data:image/png;base64,AAAA" },
                ],
            }],
            "instructions": "eres breve",
            "previous_response_id": "resp_anterior",
            "tool_choice": { "type": "function", "name": "buscar" },
        })),
        &[],
    );
    assert_eq!(st, 200, "responses 200");
    assert_eq!(datos["output_text"], "hola mundo", "output_text");
    assert!(
        hdr(&hdrs, "x-unificada-warning").is_some_and(|w| w.contains("previous_response_id")),
        "aviso previous_response_id presente"
    );
    let enviada = e.sim.ultima_peticion_json();
    assert_eq!(
        enviada["messages"][0]["role"], "system",
        "instructions -> system"
    );
    assert_eq!(
        enviada["tool_choice"],
        json!({ "type": "function", "function": { "name": "buscar" } }),
        "tool_choice traducido"
    );

    let (st, _, raw) = e.pedir(
        "POST",
        "/v1/responses",
        Some(&json!({ "model": MODELO_TEXTO, "input": "hola", "stream": true })),
        &[],
    );
    assert_eq!(st, 200, "responses stream texto 200");
    let evs = eventos_sse(&String::from_utf8_lossy(&raw));
    let tipos: Vec<&str> = evs.iter().filter_map(|(_, d)| d["type"].as_str()).collect();
    for req in [
        "response.created",
        "response.in_progress",
        "response.output_item.added",
        "response.content_part.added",
        "response.output_text.delta",
        "response.output_text.done",
        "response.content_part.done",
        "response.output_item.done",
        "response.completed",
    ] {
        assert!(tipos.contains(&req), "falta {req} en {tipos:?}");
    }
    let seqs: Vec<i64> = evs
        .iter()
        .filter_map(|(_, d)| d["sequence_number"].as_i64())
        .collect();
    let esperados: Vec<i64> = (0..i64::try_from(seqs.len()).unwrap_or(0)).collect();
    assert_eq!(seqs, esperados, "sequence_number estrictamente creciente");

    let (st, _, raw) = e.pedir(
        "POST",
        "/v1/responses",
        Some(&json!({ "model": MODELO_TOOL, "input": "busca", "stream": true })),
        &[],
    );
    assert_eq!(st, 200, "responses stream tool 200");
    let evs = eventos_sse(&String::from_utf8_lossy(&raw));
    let tipos: Vec<&str> = evs.iter().filter_map(|(_, d)| d["type"].as_str()).collect();
    assert!(
        tipos.contains(&"response.function_call_arguments.delta"),
        "nombre oficial del evento delta de tool: {tipos:?}"
    );
}

#[test]
fn anthropic_messages_stream_y_no_stream() {
    let e = EntornoPrueba::base();

    let (st400, _, _) = e.pedir_json(
        "POST",
        "/v1/messages",
        Some(
            &json!({ "model": MODELO_TEXTO, "messages": [{ "role": "user", "content": "hola" }] }),
        ),
        &[],
    );
    assert_eq!(st400, 400, "anthropic sin max_tokens -> 400");

    let (st, datos, _) = e.pedir_json(
        "POST",
        "/v1/messages",
        Some(&json!({
            "model": MODELO_TEXTO,
            "max_tokens": 64,
            "top_p": 0.85,
            "stop_sequences": ["FIN"],
            "tool_choice": { "type": "any" },
            "messages": [{ "role": "user", "content": "hola" }],
        })),
        &[],
    );
    assert_eq!(st, 200, "anthropic no-stream 200");
    assert_eq!(datos["content"][0]["text"], "hola mundo", "texto anthropic");
    assert_eq!(datos["stop_reason"], "end_turn", "stop_reason");
    let enviada = e.sim.ultima_peticion_json();
    assert_eq!(enviada["tool_choice"], "required", "any -> required");
    assert_eq!(enviada["stop"], json!(["FIN"]), "stop_sequences -> stop");

    let (st, _, raw) = e.pedir(
        "POST",
        "/v1/messages",
        Some(&json!({
            "model": MODELO_TEXTO_Y_TOOL,
            "max_tokens": 64,
            "stream": true,
            "messages": [{ "role": "user", "content": "busca" }],
        })),
        &[],
    );
    assert_eq!(st, 200, "anthropic stream texto+tool 200");
    let evs = eventos_sse(&String::from_utf8_lossy(&raw));
    let ciclo: Vec<(&str, i64)> = evs
        .iter()
        .filter_map(|(_, d)| {
            let t = d["type"].as_str()?;
            if matches!(t, "content_block_start" | "content_block_stop") {
                Some((t, d["index"].as_i64()?))
            } else {
                None
            }
        })
        .collect();
    assert_eq!(
        ciclo,
        vec![
            ("content_block_start", 0),
            ("content_block_stop", 0),
            ("content_block_start", 1),
            ("content_block_stop", 1),
        ],
        "índices secuenciales 0 -> 1 con cierre"
    );
}

#[test]
fn ollama_api_contratos() {
    let e = EntornoPrueba::base();

    let (st, datos, _) = e.pedir_json("GET", "/api/version", None, &[]);
    assert_eq!(st, 200, "ollama version 200");
    assert_eq!(datos["version"], "1.0.0", "versión 1.0.0");

    let (st, datos, _) = e.pedir_json("GET", "/api/tags", None, &[]);
    assert_eq!(st, 200, "ollama tags 200");
    assert!(
        datos["models"]
            .as_array()
            .is_some_and(|a| a.iter().any(|m| m["name"] == MODELO_TEXTO)),
        "tags contiene modelo"
    );

    let (st, _, _) = e.pedir_json(
        "POST",
        "/api/show",
        Some(&json!({ "model": MODELO_TEXTO })),
        &[],
    );
    assert_eq!(st, 200, "ollama show existente 200");
    let (st404, _, _) = e.pedir_json(
        "POST",
        "/api/show",
        Some(&json!({ "model": MODELO_DESCONOCIDO })),
        &[],
    );
    assert_eq!(st404, 404, "ollama show inexistente 404");

    let (st, hdrs, raw) = e.pedir(
        "POST",
        "/api/chat",
        Some(
            &json!({ "model": MODELO_TEXTO, "messages": [{ "role": "user", "content": "hola" }] }),
        ),
        &[],
    );
    assert_eq!(st, 200, "ollama chat stream por defecto 200");
    assert!(
        hdr(&hdrs, "content-type").is_some_and(|c| c.contains("ndjson")),
        "ollama stream devuelve ndjson"
    );
    let lineas = lineas_ndjson(&String::from_utf8_lossy(&raw));
    assert!(lineas.len() >= 2, "al menos 2 líneas NDJSON");
    assert_eq!(
        lineas.last().and_then(|l| l["done"].as_bool()),
        Some(true),
        "última línea done=true"
    );

    let (st, datos, _) = e.pedir_json(
        "POST",
        "/api/chat",
        Some(&json!({ "model": MODELO_TOOL, "stream": false, "messages": [{ "role": "user", "content": "busca" }] })),
        &[],
    );
    assert_eq!(st, 200, "ollama chat tool no-stream");
    assert_eq!(
        datos["done_reason"], "stop",
        "ollama usa done_reason=stop para tools"
    );
    assert_eq!(
        datos["message"]["tool_calls"][0]["function"]["arguments"],
        json!({ "q": "hola" }),
        "args dict"
    );

    let (st, datos, _) = e.pedir_json(
        "POST",
        "/api/embed",
        Some(&json!({ "model": MODELO_TEXTO, "input": ["hola", "adiós"] })),
        &[],
    );
    assert_eq!(st, 200, "ollama embed 200");
    assert_eq!(
        datos["embeddings"].as_array().map(Vec::len),
        Some(2),
        "2 embeddings"
    );
}

#[test]
fn caidas_y_errores_mitad_stream_en_los_tres_protocolos() {
    let e = EntornoPrueba::base();

    let (st, _, raw_r) = e.pedir(
        "POST",
        "/v1/responses",
        Some(&json!({ "model": MODELO_CAIDA_STREAM, "input": "hola", "stream": true })),
        &[],
    );
    assert_eq!(st, 200, "stream responses abierto antes de caída");
    let nombres_r: Vec<String> = eventos_sse(&String::from_utf8_lossy(&raw_r))
        .into_iter()
        .filter_map(|(n, _)| n)
        .collect();
    assert!(
        nombres_r.iter().any(|n| n == "error"),
        "emite error en caída: {nombres_r:?}"
    );
    assert!(
        nombres_r.iter().any(|n| n == "response.failed"),
        "emite response.failed"
    );

    let (st, _, raw_a) = e.pedir(
        "POST",
        "/v1/messages",
        Some(&json!({ "model": MODELO_CAIDA_STREAM, "max_tokens": 64, "stream": true, "messages": [{ "role": "user", "content": "hola" }] })),
        &[],
    );
    assert_eq!(st, 200, "stream anthropic abierto antes de caída");
    let nombres_a: Vec<String> = eventos_sse(&String::from_utf8_lossy(&raw_a))
        .into_iter()
        .filter_map(|(n, _)| n)
        .collect();
    assert!(
        nombres_a.iter().any(|n| n == "error"),
        "anthropic emite error"
    );
    assert!(
        !nombres_a.iter().any(|n| n == "message_stop"),
        "anthropic no emite message_stop"
    );

    let (st, _, raw_o) = e.pedir(
        "POST",
        "/api/chat",
        Some(&json!({ "model": MODELO_CAIDA_STREAM, "stream": true, "messages": [{ "role": "user", "content": "hola" }] })),
        &[],
    );
    assert_eq!(st, 200, "stream ollama abierto antes de caída");
    let lineas_o = lineas_ndjson(&String::from_utf8_lossy(&raw_o));
    assert!(
        lineas_o.iter().any(|l| l.get("error").is_some()),
        "ollama emite error en NDJSON"
    );

    let (_, _, raw_m) = e.pedir("GET", "/metrics", None, &[]);
    let prom = String::from_utf8_lossy(&raw_m);
    assert!(
        prom.contains("ruta=\"openai.responses\",codigo=\"502\""),
        "métrica 502 responses: {prom}"
    );
    assert!(
        prom.contains("ruta=\"anthropic.messages\",codigo=\"502\""),
        "métrica 502 anthropic: {prom}"
    );
    assert!(
        prom.contains("ruta=\"ollama.chat\",codigo=\"502\""),
        "métrica 502 ollama: {prom}"
    );

    let (_, _, raw_e) = e.pedir(
        "POST",
        "/v1/responses",
        Some(&json!({ "model": MODELO_ERROR_STREAM, "input": "hola", "stream": true })),
        &[],
    );
    let evs_e = eventos_sse(&String::from_utf8_lossy(&raw_e));
    assert!(
        evs_e.iter().any(|(n, _)| n.as_deref() == Some("error")),
        "error SSE en mitad"
    );
    assert!(
        !evs_e.iter().any(|(_, d)| d["type"] == "response.completed"),
        "sin response.completed"
    );
}

#[test]
fn inactividad_cierra_y_sondeos_no_la_renuevan() {
    let sim = SimuladorGestor::iniciar();
    let cfg = ConfigServidor {
        gestor_url: sim.url(),
        puerto: 0,
        inactividad_min: 0.6 / 60.0,
        ..ConfigServidor::default()
    };
    let Ok(srv) = ServidorUnificada::crear(&cfg) else {
        panic!("no se pudo crear servidor de inactividad");
    };
    let puerto = srv.puerto();
    let cerrado = Arc::new(AtomicBool::new(false));
    let cerrado_h = Arc::clone(&cerrado);
    let inicio = Instant::now();
    let hilo = thread::spawn(move || {
        srv.servir();
        cerrado_h.store(srv.cerrado_por_inactividad(), Ordering::Release);
    });

    // Sondeos periódicos con X-Unificada-Sondeo: 1 y conexión TCP vacía NO deben renovar los 600 ms.
    let sondear = |p: u16| {
        if let Ok(mut s) = TcpStream::connect(SocketAddr::from((Ipv4Addr::LOCALHOST, p))) {
            let _ = write!(
                s,
                "GET /metrics HTTP/1.1\r\nHost: 127.0.0.1:{p}\r\nX-Unificada-Sondeo: 1\r\nConnection: close\r\n\r\n"
            );
            let mut out = Vec::new();
            let _ = s.read_to_end(&mut out);
            assert!(
                String::from_utf8_lossy(&out).contains("200 OK"),
                "sondeo /metrics responde 200"
            );
        }
    };
    thread::sleep(Duration::from_millis(180));
    sondear(puerto);
    thread::sleep(Duration::from_millis(180));
    let _ = TcpStream::connect(SocketAddr::from((Ipv4Addr::LOCALHOST, puerto)));
    thread::sleep(Duration::from_millis(160));
    sondear(puerto);

    // Si el último sondeo (~520 ms) hubiera renovado los 600 ms, el cierre no llegaría hasta ~1120 ms.
    while !hilo.is_finished() && inicio.elapsed() < Duration::from_millis(900) {
        thread::sleep(Duration::from_millis(20));
    }
    assert!(
        hilo.is_finished(),
        "los sondeos aplazaron el cierre por inactividad (transcurrido={:?})",
        inicio.elapsed()
    );
    let _ = hilo.join();
    assert!(
        cerrado.load(Ordering::Acquire),
        "marcado cerrado_por_inactividad"
    );
}

#[test]
fn peticion_en_vuelo_impide_cierre_por_inactividad() {
    let Ok(gw_escucha) = TcpListener::bind(SocketAddr::from((Ipv4Addr::LOCALHOST, 0))) else {
        panic!("no se pudo enlazar el gateway lento");
    };
    let Ok(gw_addr) = gw_escucha.local_addr() else {
        panic!("sin dirección en gateway lento");
    };
    let hilo_gw = thread::spawn(move || {
        if let Ok((mut s, _)) = gw_escucha.accept() {
            let _ = s.set_read_timeout(Some(Duration::from_secs(2)));
            let mut buf = [0_u8; 2048];
            let _ = s.read(&mut buf);
            thread::sleep(Duration::from_millis(2500));
            let cuerpo = r#"{"status":"ok"}"#;
            let _ = write!(
                s,
                "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{cuerpo}",
                cuerpo.len()
            );
            let _ = s.flush();
        }
    });

    let cfg = ConfigServidor {
        gestor_url: format!("http://127.0.0.1:{}", gw_addr.port()),
        puerto: 0,
        inactividad_min: 0.02,
        timeout: 10.0,
        ..ConfigServidor::default()
    };
    let Ok(srv) = ServidorUnificada::crear(&cfg) else {
        panic!("no se pudo crear servidor para petición en vuelo");
    };
    let puerto = srv.puerto();
    let parador = srv.disparador_parada();
    let hilo_srv = thread::spawn(move || srv.servir());

    let hilo_cli = thread::spawn(move || {
        let Ok(mut s) = TcpStream::connect(SocketAddr::from((Ipv4Addr::LOCALHOST, puerto))) else {
            return 0_u16;
        };
        let _ = s.set_read_timeout(Some(Duration::from_secs(6)));
        let _ = write!(
            s,
            "GET /health HTTP/1.1\r\nHost: 127.0.0.1:{puerto}\r\nConnection: close\r\n\r\n"
        );
        let _ = s.flush();
        let mut raw = Vec::new();
        let _ = s.read_to_end(&mut raw);
        parsear_respuesta_raw(&raw).0
    });

    // Transcurridos 1,6 s (por encima del límite de 1,2 s) la petición sigue en vuelo.
    thread::sleep(Duration::from_millis(1600));
    let cerrado_durante = parador.cerrado_por_inactividad();
    let terminado_durante = hilo_srv.is_finished();

    let st = hilo_cli.join().unwrap_or(0);
    let cerrado_despues = parador.cerrado_por_inactividad();

    parador.detener();
    let _ = hilo_srv.join();
    let _ = hilo_gw.join();

    assert_eq!(st, 200, "la petición lenta debe completarse con 200");
    assert!(
        !cerrado_durante,
        "el servidor no debe marcarse cerrado por inactividad mientras hay una petición en vuelo"
    );
    assert!(
        !terminado_durante,
        "el bucle del servidor no debe salir mientras hay una petición en vuelo"
    );
    assert!(
        !cerrado_despues,
        "al completar la petición el servidor debe seguir activo sin cierre por inactividad"
    );
}

#[test]
fn peticion_normal_si_renueva_inactividad() {
    let sim = SimuladorGestor::iniciar();
    let cfg = ConfigServidor {
        gestor_url: sim.url(),
        puerto: 0,
        inactividad_min: 4.0 / 60.0,
        ..ConfigServidor::default()
    };
    let Ok(srv) = ServidorUnificada::crear(&cfg) else {
        panic!("no se pudo crear servidor de inactividad");
    };
    let puerto = srv.puerto();
    let hilo = thread::spawn(move || srv.servir());

    thread::sleep(Duration::from_millis(2500));
    if let Ok(mut s) = TcpStream::connect(SocketAddr::from((Ipv4Addr::LOCALHOST, puerto))) {
        let _ = write!(
            s,
            "GET /metrics HTTP/1.1\r\nHost: 127.0.0.1:{puerto}\r\nConnection: close\r\n\r\n"
        );
        let mut out = Vec::new();
        let _ = s.read_to_end(&mut out);
        assert!(
            String::from_utf8_lossy(&out).contains("200 OK"),
            "petición normal /metrics responde 200"
        );
    }
    thread::sleep(Duration::from_millis(2500));
    assert!(
        !hilo.is_finished(),
        "una petición real debe aplazar el cierre por inactividad"
    );
    let espera = Instant::now();
    while !hilo.is_finished() && espera.elapsed() < Duration::from_secs(15) {
        thread::sleep(Duration::from_millis(25));
    }
    assert!(
        hilo.is_finished(),
        "debe cerrarse tras quedar inactivo de nuevo"
    );
    let _ = hilo.join();
}

#[test]
fn host_ipv6_loopback_funciona() {
    let sim = SimuladorGestor::iniciar();
    let cfg = ConfigServidor {
        host: "::1".to_owned(),
        puerto: 0,
        gestor_url: sim.url(),
        inactividad_min: 0.0,
        ..ConfigServidor::default()
    };
    let Ok(srv) = ServidorUnificada::crear(&cfg) else {
        panic!("no se pudo enlazar en ::1");
    };
    let puerto = srv.puerto();
    let parador = srv.disparador_parada();
    let hilo = thread::spawn(move || srv.servir());

    let Ok(mut s) = TcpStream::connect(SocketAddr::from((Ipv6Addr::LOCALHOST, puerto))) else {
        parador.detener();
        let _ = hilo.join();
        panic!("no se pudo conectar a ::1:{puerto}");
    };
    let _ = s.set_read_timeout(Some(Duration::from_secs(3)));
    let _ = write!(
        s,
        "GET /health HTTP/1.1\r\nHost: [::1]:{puerto}\r\nConnection: close\r\n\r\n"
    );
    let mut raw = Vec::new();
    let _ = s.read_to_end(&mut raw);
    let (st, _, _) = parsear_respuesta_raw(&raw);
    parador.detener();
    let _ = hilo.join();
    assert_eq!(st, 200, "GET /health por IPv6 ::1 responde 200");
}

#[test]
fn espera_al_gestor_que_aun_no_escucha() {
    use super::http::Gateway;
    let reserva = TcpListener::bind("127.0.0.1:0").expect("reserva");
    let direccion = reserva.local_addr().expect("dirección");
    let cliente = Gateway::nuevo(&format!("http://{direccion}"), 2.0).expect("cliente");
    drop(reserva);
    let hilo = thread::spawn(move || {
        thread::sleep(Duration::from_millis(120));
        let servidor = TcpListener::bind(direccion).expect("gestor");
        servidor.set_nonblocking(true).expect("sin bloqueo");
        let inicio = Instant::now();
        while inicio.elapsed() < Duration::from_secs(3) {
            if let Ok((mut conexion, _)) = servidor.accept() {
                let mut linea = String::new();
                let mut lector = BufReader::new(&conexion);
                while lector.read_line(&mut linea).expect("cabeceras") > 0 {
                    if linea == "\r\n" {
                        break;
                    }
                    linea.clear();
                }
                conexion
                    .write_all(b"HTTP/1.1 200 OK\r\nContent-Length: 0\r\n\r\n")
                    .expect("respuesta");
                return;
            }
            thread::sleep(Duration::from_millis(10));
        }
        panic!("sin petición");
    });
    let respuesta = cliente.abrir("GET", "/health", None);
    hilo.join().expect("gestor");
    assert!(respuesta.is_ok());
}
