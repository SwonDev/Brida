//! Servidor HTTP endurecido para la API local unificada (`OpenAI` / Anthropic / Ollama).
//!
//! Replica con fidelidad `gestor_modelos/unificada/servidor.py`: solo loopback salvo con `--red` (la
//! puerta a la red local, que no arranca sin clave), solo programas de este Mac ([`acceso_local`]), `OPTIONS` sin CORS abierto, mitigación Slowloris (timeouts, tope de conexiones y presupuesto global de
//! memoria), cierre limpio en 413/chunked/408/503, autenticación opcional en tiempo constante y
//! cierre automático por inactividad sin renovarse con sondeos (`X-Unificada-Sondeo: 1`).

use std::io::{self, Write as _};
use std::net::{Ipv4Addr, Ipv6Addr, SocketAddr, TcpListener, TcpStream, ToSocketAddrs as _};
use std::process::{Command, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Condvar, Mutex};
use std::thread;
use std::time::{Duration, Instant};

use brida_nucleo::Entorno;
use brida_nucleo::json_py::{verdadero, volcar};
use serde_json::{Map, Value, json};

use crate::acceso_local::{self, EnLaRed};
use crate::unificada::http::{
    CierreConexion, ConexionHttp, ErrorConfig, ErrorCuerpo, ErrorGateway, Gateway, PeticionHttp,
    PresupuestoMemoria, analizar_host,
};
use crate::unificada::metricas::{Metricas, MuestraMetrica};
use crate::unificada::sse::{
    AdaptadorAnthropicStream, AdaptadorOllamaChatStream, AdaptadorOllamaGenerateStream,
    AdaptadorResponsesStream, AdaptadorStream, EstadoRegistro, buscar_doble_salto, ejecutar_stream,
    parsear_bloque_sse,
};
use crate::unificada::traduccion::{
    entero_uso, entero_uso_positivo, peticion_anthropic_a_chat, peticion_ollama_chat_a_chat,
    peticion_ollama_generate_a_chat, peticion_responses_a_chat, respuesta_anthropic_desde_chat,
    respuesta_ollama_chat_desde_chat, respuesta_ollama_generate_desde_chat,
    respuesta_responses_desde_chat,
};

pub(crate) const DEFAULT_PUERTO: u16 = 8920;
pub(crate) const MAX_CUERPO_BYTES: usize = 16 * 1024 * 1024;
pub(crate) const DEFAULT_MAX_MEMORIA_CUERPOS: usize = 64 * 1024 * 1024;
pub(crate) const DEFAULT_TIMEOUT: f64 = 30.0;
pub(crate) const DEFAULT_MAX_CONEXIONES: usize = 64;
pub(crate) const DEFAULT_INACTIVIDAD_MIN: f64 = 10.0;

/// `SIN_CLAVE_EN_RED`.
pub(crate) const SIN_CLAVE_EN_RED: &str = "la red local exige una clave en UNIFICADA_TOKEN";

const CABECERA_SONDEO: &str = "X-Unificada-Sondeo";
const CUERPO_503_CONEXIONES: &[u8] =
    br#"{"error":{"message":"demasiadas conexiones concurrentes","type":"rate_limit_error"}}"#;

/// Valida que un token suministrado no esté vacío ni compuesto solo por espacios.
pub(crate) fn validar_token(token: Option<&str>) -> Result<Option<String>, ErrorConfig> {
    let Some(raw) = token else {
        return Ok(None);
    };
    if raw.trim().is_empty() {
        return Err(ErrorConfig(
            "el token de autenticación no puede estar vacío".to_owned(),
        ));
    }
    Ok(Some(raw.to_owned()))
}

/// Lee un token desde el llavero de macOS mediante `security` (con plazo de 5 s) sin exponerlo en argv.
pub(crate) fn leer_token_keychain(servicio: &str) -> Result<String, ErrorConfig> {
    let limpio = servicio.trim();
    if limpio.is_empty() {
        return Err(ErrorConfig(
            "el nombre de servicio del Keychain no puede estar vacío".to_owned(),
        ));
    }
    let mut hijo = Command::new("security")
        .args(["find-generic-password", "-s", limpio, "-w"])
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .map_err(|e| ErrorConfig(format!("no se pudo consultar el Keychain ({limpio}): {e}")))?;

    let limite = Instant::now() + Duration::from_secs(5);
    loop {
        match hijo.try_wait() {
            Ok(Some(_)) => break,
            Ok(None) => {
                if Instant::now() >= limite {
                    let _ = hijo.kill();
                    let _ = hijo.wait();
                    return Err(ErrorConfig(format!(
                        "no se pudo consultar el Keychain ({limpio}): tiempo agotado"
                    )));
                }
                thread::sleep(Duration::from_millis(10));
            }
            Err(e) => {
                let _ = hijo.kill();
                let _ = hijo.wait();
                return Err(ErrorConfig(format!(
                    "no se pudo consultar el Keychain ({limpio}): {e}"
                )));
            }
        }
    }
    let salida = hijo
        .wait_with_output()
        .map_err(|e| ErrorConfig(format!("no se pudo consultar el Keychain ({limpio}): {e}")))?;
    if !salida.status.success() {
        return Err(ErrorConfig(format!(
            "no se encontró el token en Keychain para «{limpio}»"
        )));
    }
    let texto = String::from_utf8_lossy(&salida.stdout);
    let sin_fin = texto.trim_end_matches(['\r', '\n']);
    Ok(validar_token(Some(sin_fin))?.unwrap_or_default())
}

/// Comparación en tiempo constante (equivalente a `secrets.compare_digest`).
fn comparar_constante(a: &[u8], b: &[u8]) -> bool {
    if a.len() != b.len() {
        return false;
    }
    let mut diff: u8 = 0;
    for (x, y) in a.iter().zip(b.iter()) {
        diff |= std::hint::black_box(*x ^ *y);
    }
    std::hint::black_box(diff) == 0
}

fn normalizar_ruta_metrica(ruta: &str) -> &'static str {
    match ruta {
        "/health" => "health",
        "/metrics" => "metrics",
        "/v1/models" | "/models" => "openai.models",
        "/v1/chat/completions" => "openai.chat",
        "/v1/completions" => "openai.completions",
        "/v1/embeddings" => "openai.embeddings",
        "/v1/responses" => "openai.responses",
        "/v1/messages" => "anthropic.messages",
        "/api/version" => "ollama.version",
        "/api/tags" => "ollama.tags",
        "/api/show" => "ollama.show",
        "/api/chat" => "ollama.chat",
        "/api/generate" => "ollama.generate",
        "/api/embeddings" => "ollama.embeddings",
        "/api/embed" => "ollama.embed",
        _ if ruta.starts_with("/v1/models/") => "openai.models",
        _ => "desconocida",
    }
}

/// Cuerpo JSON de error adaptado al protocolo de la ruta (Ollama, Anthropic u `OpenAI`).
pub(crate) fn cuerpo_error_protocolo(codigo: u16, ruta: &str, mensaje: &str) -> Value {
    if ruta.starts_with("/api/") {
        return json!({ "error": mensaje });
    }
    let tipo_err = if (400..500).contains(&codigo) {
        "invalid_request_error"
    } else {
        "server_error"
    };
    if ruta.starts_with("/v1/messages") {
        return json!({
            "type": "error",
            "error": { "type": tipo_err, "message": mensaje },
        });
    }
    json!({
        "error": {
            "message": mensaje,
            "type": tipo_err,
            "param": Value::Null,
            "code": Value::Null,
        },
    })
}

fn cuerpo_error_auth(ruta: &str) -> Value {
    if ruta.starts_with("/api/") {
        return json!({ "error": "token inválido" });
    }
    if ruta.starts_with("/v1/messages") {
        return json!({
            "type": "error",
            "error": { "type": "authentication_error", "message": "token inválido" },
        });
    }
    json!({
        "error": {
            "message": "token inválido",
            "type": "authentication_error",
            "param": Value::Null,
            "code": Value::Null,
        },
    })
}

// ---------------------------------------------------------------------------
// Estado compartido, control de conexiones e inactividad
// ---------------------------------------------------------------------------

#[derive(Debug)]
struct EstadoActividad {
    ultimo_uso: Instant,
    en_vuelo: usize,
    conexiones_activas: usize,
    parar_vigia: bool,
}

#[derive(Debug)]
struct EstadoServidor {
    puerto: u16,
    /// Con `--red`, el nombre de este Mac en la red (vacío si no tiene).
    nombre_en_red: Option<String>,
    gateway: Gateway,
    token: Option<String>,
    metricas: Arc<Metricas>,
    max_cuerpo: usize,
    timeout: Duration,
    max_conexiones: usize,
    presupuesto: Arc<PresupuestoMemoria>,
    inactividad: Option<Duration>,
    actividad: Mutex<EstadoActividad>,
    cv_vigia: Condvar,
    parar: AtomicBool,
    cerrado_por_inactividad: AtomicBool,
}

struct GuardiaConexion {
    estado: Arc<EstadoServidor>,
}

impl Drop for GuardiaConexion {
    fn drop(&mut self) {
        if let Ok(mut act) = self.estado.actividad.lock() {
            act.en_vuelo = act.en_vuelo.saturating_sub(1);
            act.conexiones_activas = act.conexiones_activas.saturating_sub(1);
        }
    }
}

impl EstadoServidor {
    fn intentar_adquirir(self: &Arc<Self>) -> Option<GuardiaConexion> {
        let mut act = self.actividad.lock().ok()?;
        if act.conexiones_activas >= self.max_conexiones {
            return None;
        }
        act.conexiones_activas += 1;
        act.en_vuelo += 1;
        Some(GuardiaConexion {
            estado: Arc::clone(self),
        })
    }

    fn marcar_uso(&self) {
        if let Ok(mut act) = self.actividad.lock() {
            act.ultimo_uso = Instant::now();
        }
    }

    fn registrar_metricas(
        &self,
        ruta: &str,
        t0: Instant,
        ttft: Option<f64>,
        prompt: Option<u64>,
        completion: Option<u64>,
        codigo: u16,
    ) {
        let duracion = t0.elapsed().as_secs_f64();
        let toks = completion.and_then(|c| {
            if c > 0 && duracion > 0.05 {
                #[expect(
                    clippy::as_conversions,
                    clippy::cast_precision_loss,
                    reason = "tasa aproximada tok/s redondeada a 3 decimales como en Python"
                )]
                let tasa = ((c as f64) / duracion * 1000.0).round() / 1000.0;
                Some(tasa)
            } else {
                None
            }
        });
        self.metricas.registrar(MuestraMetrica {
            ruta,
            codigo,
            duracion,
            ttft,
            prompt,
            completion,
            toks_por_s: toks,
        });
    }
}

/// Configuración para construir [`ServidorUnificada`].
#[derive(Debug, Clone)]
pub(crate) struct ConfigServidor {
    pub(crate) host: String,
    pub(crate) puerto: u16,
    pub(crate) gestor_url: String,
    pub(crate) token: Option<String>,
    pub(crate) max_cuerpo: usize,
    pub(crate) timeout: f64,
    pub(crate) max_conexiones: usize,
    pub(crate) max_memoria_cuerpos: usize,
    pub(crate) inactividad_min: f64,
    /// Con `--red`: escucha en la red local, y entonces la clave es obligatoria.
    pub(crate) nombre_en_red: Option<String>,
}

impl Default for ConfigServidor {
    fn default() -> Self {
        Self {
            host: "127.0.0.1".to_owned(),
            puerto: DEFAULT_PUERTO,
            gestor_url: String::new(),
            token: None,
            max_cuerpo: MAX_CUERPO_BYTES,
            timeout: DEFAULT_TIMEOUT,
            max_conexiones: DEFAULT_MAX_CONEXIONES,
            max_memoria_cuerpos: DEFAULT_MAX_MEMORIA_CUERPOS,
            inactividad_min: DEFAULT_INACTIVIDAD_MIN,
            nombre_en_red: None,
        }
    }
}

/// Servidor HTTP local unificado listo para servir peticiones.
#[derive(Debug)]
pub(crate) struct ServidorUnificada {
    listener: TcpListener,
    estado: Arc<EstadoServidor>,
    host: String,
}

impl ServidorUnificada {
    /// Crea y enlaza el servidor (sin arrancarlo todavía).
    pub(crate) fn crear(cfg: &ConfigServidor) -> Result<Self, ErrorConfig> {
        if cfg.gestor_url.trim().is_empty() {
            return Err(ErrorConfig(
                "falta gestor_url (--gestor es obligatorio)".to_owned(),
            ));
        }
        let token = validar_token(cfg.token.as_deref())?;
        let host = match (&cfg.nombre_en_red, &token) {
            (None, _) => analizar_host(&cfg.host)?,
            (Some(_), None) => return Err(ErrorConfig(SIN_CLAVE_EN_RED.to_owned())),
            (Some(_), Some(_)) => Ipv4Addr::UNSPECIFIED.to_string(),
        };
        let gateway = Gateway::nuevo(&cfg.gestor_url, 600.0)?;
        if cfg.timeout.is_nan() || cfg.timeout.is_infinite() {
            return Err(ErrorConfig("timeout debe ser finito".to_owned()));
        }
        if cfg.timeout <= 0.0 {
            return Err(ErrorConfig("timeout debe ser positivo".to_owned()));
        }
        let timeout = Duration::try_from_secs_f64(cfg.timeout)
            .map_err(|_| ErrorConfig("timeout fuera de rango".to_owned()))?;
        if cfg.max_conexiones == 0 {
            return Err(ErrorConfig("max_conexiones debe ser positivo".to_owned()));
        }
        if cfg.inactividad_min.is_nan() || cfg.inactividad_min.is_infinite() {
            return Err(ErrorConfig("inactividad debe ser finita".to_owned()));
        }
        if cfg.inactividad_min < 0.0 {
            return Err(ErrorConfig("inactividad no puede ser negativa".to_owned()));
        }
        let inactividad = if cfg.inactividad_min > 0.0 {
            let seg = cfg.inactividad_min * 60.0;
            let dur = Duration::try_from_secs_f64(seg)
                .map_err(|_| ErrorConfig("inactividad fuera de rango".to_owned()))?;
            Some(dur)
        } else {
            None
        };

        let listener = if cfg.nombre_en_red.is_some() {
            TcpListener::bind((Ipv4Addr::UNSPECIFIED, cfg.puerto)).map_err(|e| {
                ErrorConfig(format!(
                    "no se puede escuchar en {host}:{}: {e}",
                    cfg.puerto
                ))
            })?
        } else {
            enlazar_loopback(&host, cfg.puerto)?
        };
        let puerto_real = listener
            .local_addr()
            .map_err(|e| {
                ErrorConfig(format!(
                    "no se puede escuchar en {host}:{}: {e}",
                    cfg.puerto
                ))
            })?
            .port();
        listener.set_nonblocking(true).map_err(|e| {
            ErrorConfig(format!(
                "no se puede configurar el socket en {host}:{puerto_real}: {e}"
            ))
        })?;

        let estado = Arc::new(EstadoServidor {
            puerto: puerto_real,
            nombre_en_red: cfg.nombre_en_red.as_deref().map(str::to_lowercase),
            gateway,
            token,
            metricas: Arc::new(Metricas::nueva()),
            max_cuerpo: cfg.max_cuerpo,
            timeout,
            max_conexiones: cfg.max_conexiones,
            presupuesto: PresupuestoMemoria::nuevo(cfg.max_memoria_cuerpos),
            inactividad,
            actividad: Mutex::new(EstadoActividad {
                ultimo_uso: Instant::now(),
                en_vuelo: 0,
                conexiones_activas: 0,
                parar_vigia: false,
            }),
            cv_vigia: Condvar::new(),
            parar: AtomicBool::new(false),
            cerrado_por_inactividad: AtomicBool::new(false),
        });

        Ok(Self {
            listener,
            estado,
            host,
        })
    }

    pub(crate) fn puerto(&self) -> u16 {
        self.estado.puerto
    }

    pub(crate) fn host(&self) -> &str {
        &self.host
    }

    pub(crate) fn cerrado_por_inactividad(&self) -> bool {
        self.estado.cerrado_por_inactividad.load(Ordering::Acquire)
    }

    #[cfg(test)]
    pub(crate) fn disparador_parada(&self) -> ParadorServidor {
        ParadorServidor {
            estado: Arc::clone(&self.estado),
        }
    }

    /// Bucle principal del servidor: acepta conexiones hasta parada explícita o inactividad.
    pub(crate) fn servir(&self) {
        let hilo_vigia = if let Some(limite) = self.estado.inactividad {
            if let Ok(mut act) = self.estado.actividad.lock() {
                act.ultimo_uso = Instant::now();
                act.parar_vigia = false;
            }
            let est = Arc::clone(&self.estado);
            Some(thread::spawn(move || vigilar_inactividad(&est, limite)))
        } else {
            None
        };

        while !self.estado.parar.load(Ordering::Acquire) {
            match self.listener.accept() {
                Ok((stream, addr)) => {
                    let _ = stream.set_nonblocking(false);
                    atender_entrante(&self.estado, stream, addr);
                }
                Err(e) if e.kind() == io::ErrorKind::WouldBlock => {
                    thread::sleep(Duration::from_millis(15));
                }
                Err(_) => {
                    thread::sleep(Duration::from_millis(15));
                }
            }
        }

        if let Ok(mut act) = self.estado.actividad.lock() {
            act.parar_vigia = true;
            self.estado.cv_vigia.notify_all();
        }
        if let Some(h) = hilo_vigia {
            let _ = h.join();
        }
    }
}

#[cfg(test)]
#[derive(Clone)]
pub(crate) struct ParadorServidor {
    estado: Arc<EstadoServidor>,
}

#[cfg(test)]
impl ParadorServidor {
    pub(crate) fn detener(&self) {
        self.estado.parar.store(true, Ordering::Release);
        if let Ok(mut act) = self.estado.actividad.lock() {
            act.parar_vigia = true;
            self.estado.cv_vigia.notify_all();
        }
    }

    pub(crate) fn cerrado_por_inactividad(&self) -> bool {
        self.estado.cerrado_por_inactividad.load(Ordering::Acquire)
    }
}

fn enlazar_loopback(host: &str, puerto: u16) -> Result<TcpListener, ErrorConfig> {
    let dir: SocketAddr = match host {
        "::1" => SocketAddr::from((Ipv6Addr::LOCALHOST, puerto)),
        "127.0.0.1" => SocketAddr::from((Ipv4Addr::LOCALHOST, puerto)),
        "localhost" => ("localhost", puerto)
            .to_socket_addrs()
            .ok()
            .and_then(|mut it| {
                let lista: Vec<SocketAddr> = it.by_ref().collect();
                lista
                    .iter()
                    .find(|a| a.is_ipv4())
                    .or_else(|| lista.first())
                    .copied()
            })
            .unwrap_or_else(|| SocketAddr::from((Ipv4Addr::LOCALHOST, puerto))),
        otro => {
            return Err(ErrorConfig(format!(
                "solo se admite loopback (127.0.0.1, localhost, ::1); recibido: «{otro}»"
            )));
        }
    };
    TcpListener::bind(dir)
        .map_err(|e| ErrorConfig(format!("no se puede escuchar en {host}:{puerto}: {e}")))
}

fn vigilar_inactividad(estado: &EstadoServidor, limite: Duration) {
    let paso = (limite / 4).clamp(Duration::from_millis(50), Duration::from_secs(1));
    let Ok(mut act) = estado.actividad.lock() else {
        return;
    };
    while !act.parar_vigia {
        let Ok((guardia, _)) = estado.cv_vigia.wait_timeout(act, paso) else {
            return;
        };
        act = guardia;
        if act.parar_vigia {
            return;
        }
        if act.en_vuelo == 0 && act.ultimo_uso.elapsed() >= limite {
            estado
                .cerrado_por_inactividad
                .store(true, Ordering::Release);
            estado.parar.store(true, Ordering::Release);
            return;
        }
    }
}

fn atender_entrante(estado: &Arc<EstadoServidor>, mut stream: TcpStream, addr: SocketAddr) {
    let Some(guardia) = estado.intentar_adquirir() else {
        let _ = stream.set_write_timeout(Some(Duration::from_secs(1)));
        let resp = format!(
            "HTTP/1.1 503 Service Unavailable\r\n\
             Content-Type: application/json; charset=utf-8\r\n\
             Content-Length: {}\r\n\
             Connection: close\r\n\r\n",
            CUERPO_503_CONEXIONES.len()
        );
        let _ = stream.write_all(resp.as_bytes());
        let _ = stream.write_all(CUERPO_503_CONEXIONES);
        let _ = stream.flush();
        return;
    };

    let est = Arc::clone(estado);
    thread::spawn(move || {
        let _guardia = guardia;
        atender_conexion(&est, stream, addr);
    });
}

fn atender_conexion(estado: &EstadoServidor, stream: TcpStream, addr: SocketAddr) {
    let mut conexion = ConexionHttp::nueva(stream, estado.timeout);
    loop {
        let peticion = match conexion.leer_peticion() {
            Ok(Some(p)) => p,
            Ok(None) => break,
            Err(e) => {
                if !matches!(
                    e.kind(),
                    io::ErrorKind::TimedOut
                        | io::ErrorKind::WouldBlock
                        | io::ErrorKind::UnexpectedEof
                        | io::ErrorKind::ConnectionReset
                        | io::ErrorKind::BrokenPipe
                ) {
                    let _ = writeln!(
                        std::io::stderr(),
                        "[unificada] error en conexión {addr}: IOError: {e}"
                    );
                }
                break;
            }
        };

        despachar_peticion(estado, &mut conexion, &peticion);
        if conexion.debe_cerrar() || estado.parar.load(Ordering::Acquire) {
            break;
        }
    }
}

// ---------------------------------------------------------------------------
// Despacho de rutas HTTP
// ---------------------------------------------------------------------------

fn normalizar_ruta_http(ruta_cruda: &str) -> String {
    let sin_query = ruta_cruda.split('?').next().unwrap_or("");
    let sin_barra = sin_query.trim_end_matches('/');
    if sin_barra.is_empty() {
        "/".to_owned()
    } else {
        sin_barra.to_owned()
    }
}

/// Si la petición no viene de quien puede hacerla, responde el motivo y devuelve `true`.
fn acceso_fallo(
    estado: &EstadoServidor,
    conexion: &mut ConexionHttp,
    peticion: &PeticionHttp,
    ruta: &str,
    ruta_metrica: &str,
    t0: Instant,
) -> bool {
    let en_la_red = estado.nombre_en_red.as_ref().map(|nombre| {
        let (cliente, propia) = conexion.extremos();
        EnLaRed {
            cliente,
            nombres: [propia.to_string(), nombre.clone()]
                .into_iter()
                .filter(|nombre| !nombre.is_empty())
                .collect(),
        }
    });
    let rechazo = acceso_local::revisar(
        &peticion.metodo,
        &peticion.ruta_cruda,
        &peticion.cabeceras,
        en_la_red.as_ref(),
    );
    let Some(rechazo) = rechazo else {
        return false;
    };
    let Ok(entorno) = Entorno::del_proceso() else {
        conexion.marcar_cerrar();
        return true;
    };
    conexion.descartar_cuerpo(peticion);
    conexion.marcar_cerrar();
    enviar_error_protocolo(
        estado,
        conexion,
        rechazo.codigo,
        ruta,
        &rechazo.mensaje(&entorno),
        ruta_metrica,
        t0,
        CierreConexion::Cerrar,
    );
    true
}

fn auth_fallo(
    estado: &EstadoServidor,
    conexion: &mut ConexionHttp,
    peticion: &PeticionHttp,
    ruta: &str,
    ruta_metrica: &str,
    t0: Instant,
) -> bool {
    let Some(ref token) = estado.token else {
        return false;
    };
    let auth = peticion.cabecera("Authorization").unwrap_or("");
    let api_key = peticion.cabecera("x-api-key").unwrap_or("");
    // Con un `Bearer`, manda; si no, la clave que traiga. Sin ninguna, no entra.
    let dada = auth
        .strip_prefix("Bearer ")
        .or(Some(api_key).filter(|clave| !clave.is_empty()));
    let ok = dada.is_some_and(|clave| comparar_constante(clave.as_bytes(), token.as_bytes()));
    if ok {
        return false;
    }
    let cuerpo = cuerpo_error_auth(ruta);
    conexion.escribir_json(401, &cuerpo, &[], CierreConexion::Mantener);
    estado.registrar_metricas(ruta_metrica, t0, None, None, None, 401);
    true
}

#[expect(
    clippy::too_many_arguments,
    reason = "coincide con _error_protocolo de servidor.py para registrar métricas y formato en un solo punto"
)]
fn enviar_error_protocolo(
    estado: &EstadoServidor,
    conexion: &mut ConexionHttp,
    codigo: u16,
    ruta: &str,
    mensaje: &str,
    ruta_metrica: &str,
    t0: Instant,
    cierre: CierreConexion,
) {
    let cuerpo = cuerpo_error_protocolo(codigo, ruta, mensaje);
    conexion.escribir_json(codigo, &cuerpo, &[], cierre);
    estado.registrar_metricas(ruta_metrica, t0, None, None, None, codigo);
}

fn texto_error_gateway(cuerpo_resp: &[u8]) -> String {
    let datos: Value = if cuerpo_resp.is_empty() {
        Value::Object(Map::new())
    } else {
        serde_json::from_slice(cuerpo_resp).unwrap_or_else(|_| Value::Object(Map::new()))
    };
    let mensaje = datos.get("error").filter(|v| verdadero(Some(v)));
    match mensaje {
        Some(Value::Object(m)) => {
            if let Some(msg) = m.get("message")
                && verdadero(Some(msg))
            {
                crate::py::texto_de(Some(msg))
            } else {
                crate::py::texto_de(mensaje)
            }
        }
        Some(Value::String(s)) => s.clone(),
        _ => "el servicio local devolvió un error".to_owned(),
    }
}

fn error_desde_gateway(
    estado: &EstadoServidor,
    conexion: &mut ConexionHttp,
    status: u16,
    cuerpo_resp: &[u8],
    ruta: &str,
    ruta_metrica: &str,
    t0: Instant,
) -> u16 {
    let texto = texto_error_gateway(cuerpo_resp);
    let cod = if status >= 500 { 502 } else { status };
    enviar_error_protocolo(
        estado,
        conexion,
        cod,
        ruta,
        &texto,
        ruta_metrica,
        t0,
        CierreConexion::Mantener,
    );
    cod
}

fn despachar_peticion(
    estado: &EstadoServidor,
    conexion: &mut ConexionHttp,
    peticion: &PeticionHttp,
) {
    let metodo = peticion.metodo.as_str();
    let ruta = normalizar_ruta_http(&peticion.ruta_cruda);
    let ruta_metrica = normalizar_ruta_metrica(&ruta);
    let t0 = Instant::now();

    if metodo == "OPTIONS" {
        if acceso_fallo(estado, conexion, peticion, &ruta, ruta_metrica, t0) {
            return;
        }
        conexion.escribir_204_options();
        estado.registrar_metricas(ruta_metrica, t0, None, None, None, 204);
        return;
    }

    if metodo != "GET" && metodo != "POST" {
        enviar_error_protocolo(
            estado,
            conexion,
            501,
            &ruta,
            &format!("método no soportado: {metodo}"),
            ruta_metrica,
            t0,
            CierreConexion::Cerrar,
        );
        return;
    }

    let sondeo = metodo == "GET"
        && matches!(ruta.as_str(), "/metrics" | "/v1/models" | "/health")
        && peticion.cabecera(CABECERA_SONDEO) == Some("1");

    if !sondeo {
        estado.marcar_uso();
    }

    despachar_ruta(estado, conexion, peticion, metodo, &ruta, ruta_metrica, t0);

    if !sondeo {
        estado.marcar_uso();
    }
}

fn responder_error_ruta(
    estado: &EstadoServidor,
    conexion: &mut ConexionHttp,
    err: ErrorRuta,
    ruta: &str,
    ruta_metrica: &str,
    t0: Instant,
) {
    match err {
        ErrorRuta::Cuerpo(ErrorCuerpo::CuerpoGrande(m)) => {
            enviar_error_protocolo(
                estado,
                conexion,
                413,
                ruta,
                &m,
                ruta_metrica,
                t0,
                CierreConexion::Cerrar,
            );
        }
        ErrorRuta::Cuerpo(ErrorCuerpo::TransferEncodingNoSoportado(m)) => {
            enviar_error_protocolo(
                estado,
                conexion,
                501,
                ruta,
                &m,
                ruta_metrica,
                t0,
                CierreConexion::Cerrar,
            );
        }
        ErrorRuta::Cuerpo(ErrorCuerpo::CabeceraInvalida(m)) => {
            enviar_error_protocolo(
                estado,
                conexion,
                400,
                ruta,
                &m,
                ruta_metrica,
                t0,
                CierreConexion::Cerrar,
            );
        }
        ErrorRuta::Cuerpo(ErrorCuerpo::TiempoAgotado(m)) => {
            enviar_error_protocolo(
                estado,
                conexion,
                408,
                ruta,
                &m,
                ruta_metrica,
                t0,
                CierreConexion::Cerrar,
            );
        }
        ErrorRuta::Cuerpo(ErrorCuerpo::MemoriaAgotada(m)) => {
            enviar_error_protocolo(
                estado,
                conexion,
                503,
                ruta,
                &m,
                ruta_metrica,
                t0,
                CierreConexion::Cerrar,
            );
        }
        ErrorRuta::Gateway(ErrorGateway(m)) => {
            enviar_error_protocolo(
                estado,
                conexion,
                502,
                ruta,
                &m,
                ruta_metrica,
                t0,
                CierreConexion::Mantener,
            );
        }
    }
}

fn despachar_ruta(
    estado: &EstadoServidor,
    conexion: &mut ConexionHttp,
    peticion: &PeticionHttp,
    metodo: &str,
    ruta: &str,
    ruta_metrica: &str,
    t0: Instant,
) {
    if acceso_fallo(estado, conexion, peticion, ruta, ruta_metrica, t0) {
        return;
    }
    if auth_fallo(estado, conexion, peticion, ruta, ruta_metrica, t0) {
        return;
    }

    let res = match (metodo, ruta) {
        ("GET", "/health") => {
            manejar_salud(estado, conexion, t0);
            Ok(())
        }
        ("GET", "/metrics") => {
            let prom = estado.metricas.prometheus();
            conexion.responder_texto(
                200,
                prom.as_bytes(),
                "text/plain; version=0.0.4; charset=utf-8",
            );
            estado.registrar_metricas("metrics", t0, None, None, None, 200);
            Ok(())
        }
        ("GET", "/v1/models" | "/models") => manejar_models(estado, conexion, t0),
        ("GET", r) if r.starts_with("/v1/models/") => manejar_modelo_uno(estado, conexion, r, t0),
        ("POST", "/v1/chat/completions") => manejar_relay(
            estado,
            conexion,
            peticion,
            "/v1/chat/completions",
            "openai.chat",
            t0,
        ),
        ("POST", "/v1/completions") => manejar_relay(
            estado,
            conexion,
            peticion,
            "/v1/completions",
            "openai.completions",
            t0,
        ),
        ("POST", "/v1/embeddings") => manejar_relay(
            estado,
            conexion,
            peticion,
            "/v1/embeddings",
            "openai.embeddings",
            t0,
        ),
        ("POST", "/v1/responses") => manejar_responses(estado, conexion, peticion, t0),
        ("POST", "/v1/messages") => manejar_messages(estado, conexion, peticion, t0),
        ("GET" | "POST", "/api/version") => {
            conexion.escribir_json(
                200,
                &json!({ "version": "1.0.0" }),
                &[],
                CierreConexion::Mantener,
            );
            estado.registrar_metricas("ollama.version", t0, None, None, None, 200);
            Ok(())
        }
        ("GET", "/api/tags") => manejar_ollama_tags(estado, conexion, t0),
        ("POST", "/api/show") => manejar_ollama_show(estado, conexion, peticion, t0),
        ("POST", "/api/chat") => manejar_ollama_chat(estado, conexion, peticion, t0),
        ("POST", "/api/generate") => manejar_ollama_generate(estado, conexion, peticion, t0),
        ("POST", "/api/embeddings") => manejar_ollama_embeddings(estado, conexion, peticion, t0),
        ("POST", "/api/embed") => manejar_ollama_embed(estado, conexion, peticion, t0),
        _ => {
            enviar_error_protocolo(
                estado,
                conexion,
                404,
                ruta,
                &format!("ruta desconocida: {metodo} {ruta}"),
                ruta_metrica,
                t0,
                CierreConexion::Mantener,
            );
            Ok(())
        }
    };

    if let Err(err) = res {
        responder_error_ruta(estado, conexion, err, ruta, ruta_metrica, t0);
    }
}

enum ErrorRuta {
    Cuerpo(ErrorCuerpo),
    Gateway(ErrorGateway),
}

impl From<ErrorCuerpo> for ErrorRuta {
    fn from(e: ErrorCuerpo) -> Self {
        Self::Cuerpo(e)
    }
}

impl From<ErrorGateway> for ErrorRuta {
    fn from(e: ErrorGateway) -> Self {
        Self::Gateway(e)
    }
}

fn cabecera_de<'a>(cabeceras: &'a [(String, String)], nombre: &str) -> Option<&'a str> {
    cabeceras
        .iter()
        .find(|(k, _)| k == nombre)
        .map(|(_, v)| v.as_str())
}

fn leer_json_objeto(
    estado: &EstadoServidor,
    conexion: &mut ConexionHttp,
    peticion: &PeticionHttp,
    ruta: &str,
    ruta_metrica: &str,
    t0: Instant,
) -> Result<Option<Map<String, Value>>, ErrorRuta> {
    let crudo = conexion.leer_cuerpo(peticion, estado.max_cuerpo, &estado.presupuesto)?;
    let bytes = if crudo.is_empty() {
        b"{}".as_slice()
    } else {
        crudo.as_slice()
    };
    let Ok(Value::Object(mapa)) = serde_json::from_slice::<Value>(bytes) else {
        enviar_error_protocolo(
            estado,
            conexion,
            400,
            ruta,
            "cuerpo JSON inválido",
            ruta_metrica,
            t0,
            CierreConexion::Mantener,
        );
        return Ok(None);
    };
    Ok(Some(mapa))
}

// ---------------------------------------------------------------------------
// Endpoints básicos y passthrough OpenAI
// ---------------------------------------------------------------------------

fn manejar_salud(estado: &EstadoServidor, conexion: &mut ConexionHttp, t0: Instant) {
    match estado.gateway.get("/health") {
        Ok((estatus, headers, cuerpo)) => {
            let ct = cabecera_de(&headers, "content-type").unwrap_or("application/json");
            conexion.responder_texto(estatus, &cuerpo, ct);
            estado.registrar_metricas("health", t0, None, None, None, estatus);
        }
        Err(ErrorGateway(msg)) => {
            enviar_error_protocolo(
                estado,
                conexion,
                503,
                "/health",
                &msg,
                "health",
                t0,
                CierreConexion::Mantener,
            );
        }
    }
}

fn manejar_models(
    estado: &EstadoServidor,
    conexion: &mut ConexionHttp,
    t0: Instant,
) -> Result<(), ErrorRuta> {
    let (estatus, headers, cuerpo) = estado.gateway.get("/v1/models")?;
    let ct = cabecera_de(&headers, "content-type").unwrap_or("application/json");
    conexion.responder_texto(estatus, &cuerpo, ct);
    estado.registrar_metricas("openai.models", t0, None, None, None, estatus);
    Ok(())
}

/// Los modelos de `/v1/models`, o `None` con el fallo del gateway ya contestado: no es una lista vacía.
fn modelos_del_gateway(
    estado: &EstadoServidor,
    conexion: &mut ConexionHttp,
    ruta: &str,
    ruta_metrica: &str,
    t0: Instant,
) -> Result<Option<Vec<Value>>, ErrorRuta> {
    let (estatus, _, cuerpo) = estado.gateway.get("/v1/models")?;
    if estatus != 200 {
        error_desde_gateway(estado, conexion, estatus, &cuerpo, ruta, ruta_metrica, t0);
        return Ok(None);
    }
    let modelos = match serde_json::from_slice(&cuerpo) {
        Ok(Value::Object(mut datos)) => match datos.remove("data") {
            Some(Value::Array(modelos)) => Some(modelos),
            otro if !verdadero(otro.as_ref()) => Some(Vec::new()),
            _ => None,
        },
        _ => None,
    };
    let Some(mut modelos) = modelos else {
        enviar_error_protocolo(
            estado,
            conexion,
            502,
            ruta,
            "el servicio local devolvió una respuesta que Brida no entiende",
            ruta_metrica,
            t0,
            CierreConexion::Mantener,
        );
        return Ok(None);
    };
    modelos.retain(Value::is_object);
    Ok(Some(modelos))
}

fn manejar_modelo_uno(
    estado: &EstadoServidor,
    conexion: &mut ConexionHttp,
    ruta: &str,
    t0: Instant,
) -> Result<(), ErrorRuta> {
    let ident = decodificar_por_ciento(ruta.rsplit('/').next().unwrap_or(""));
    let Some(modelos) = modelos_del_gateway(estado, conexion, ruta, "openai.models", t0)? else {
        return Ok(());
    };
    let encontrado = modelos
        .iter()
        .find(|m| m.get("id").and_then(Value::as_str) == Some(ident.as_str()));
    if let Some(modelo) = encontrado {
        conexion.escribir_json(200, modelo, &[], CierreConexion::Mantener);
        estado.registrar_metricas("openai.models", t0, None, None, None, 200);
    } else {
        enviar_error_protocolo(
            estado,
            conexion,
            404,
            ruta,
            &format!("modelo desconocido: {ident}"),
            "openai.models",
            t0,
            CierreConexion::Mantener,
        );
    }
    Ok(())
}

/// `urllib.parse.unquote(texto)`: `%XX` es un byte y el resto queda tal cual, con los bytes
/// decodificados como UTF-8 y sustitución de lo inválido.
fn decodificar_por_ciento(texto: &str) -> String {
    let bytes = texto.as_bytes();
    let mut salida = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while let Some(&b) = bytes.get(i) {
        let hexa = bytes
            .get(i + 1..i + 3)
            .filter(|par| par.iter().all(u8::is_ascii_hexdigit))
            .and_then(|par| std::str::from_utf8(par).ok())
            .and_then(|par| u8::from_str_radix(par, 16).ok());
        match (b, hexa) {
            (b'%', Some(byte)) => {
                salida.push(byte);
                i += 3;
            }
            (byte, _) => {
                salida.push(byte);
                i += 1;
            }
        }
    }
    String::from_utf8_lossy(&salida).into_owned()
}

fn manejar_relay_stream(
    estado: &EstadoServidor,
    conexion: &mut ConexionHttp,
    resp: &mut crate::unificada::http::RespuestaGateway,
    ruta_metrica: &str,
    t0: Instant,
) {
    conexion.iniciar_chunked("text/event-stream; charset=utf-8", &[]);
    let mut ttft: Option<f64> = None;
    let mut uso: Option<Map<String, Value>> = None;
    let mut buffer = Vec::new();
    let mut trozo = vec![0_u8; 65_536];
    let mut codigo_stream: u16 = 200;

    let mut procesar_metricas = |evento: Option<Map<String, Value>>| {
        let Some(ev) = evento else {
            return;
        };
        if let Some(choices) = ev.get("choices").and_then(Value::as_array) {
            for r in choices {
                if let Some(c) = r
                    .get("delta")
                    .and_then(Value::as_object)
                    .and_then(|d| d.get("content"))
                    .and_then(Value::as_str)
                    && !c.is_empty()
                {
                    if ttft.is_none() {
                        ttft = Some(t0.elapsed().as_secs_f64());
                    }
                    break;
                }
            }
        }
        if let Some(u) = ev.get("usage").and_then(Value::as_object)
            && !u.is_empty()
        {
            uso = Some(u.clone());
        }
    };

    let lectura: io::Result<()> = loop {
        match resp.leer_trozo(&mut trozo) {
            Ok(0) => break Ok(()),
            Ok(n) => {
                if let Err(e) = conexion.chunked_write(&trozo[..n]) {
                    break Err(e);
                }
                buffer.extend_from_slice(&trozo[..n]);
                while let Some(pos) = buscar_doble_salto(&buffer) {
                    let bloque = buffer[..pos].to_vec();
                    buffer.drain(..pos + 2);
                    procesar_metricas(parsear_bloque_sse(&bloque));
                }
            }
            Err(e) => break Err(e),
        }
    };
    if let Err(exc) = lectura {
        codigo_stream = 502;
        let err_json = json!({
            "error": {
                "message": format!("conexión con el servicio local interrumpida: {exc}"),
                "type": "server_error",
            },
        });
        let ev = format!("data: {}\n\n", volcar(&err_json));
        let _ = conexion.chunked_write(ev.as_bytes());
    }
    if !buffer.trim_ascii().is_empty() {
        procesar_metricas(parsear_bloque_sse(&buffer));
    }
    let _ = conexion.chunked_fin();
    estado.registrar_metricas(
        ruta_metrica,
        t0,
        ttft,
        entero_uso_positivo(uso.as_ref().and_then(|u| u.get("prompt_tokens"))),
        entero_uso_positivo(uso.as_ref().and_then(|u| u.get("completion_tokens"))),
        codigo_stream,
    );
}

fn manejar_relay(
    estado: &EstadoServidor,
    conexion: &mut ConexionHttp,
    peticion: &PeticionHttp,
    ruta: &str,
    ruta_metrica: &str,
    t0: Instant,
) -> Result<(), ErrorRuta> {
    let cuerpo = conexion.leer_cuerpo(peticion, estado.max_cuerpo, &estado.presupuesto)?;
    let mut resp = estado.gateway.abrir("POST", ruta, Some(&cuerpo))?;
    let estatus = resp.status();
    let ct = resp
        .header("content-type")
        .unwrap_or("application/json")
        .to_owned();
    if estatus != 200 {
        let cuerpo_resp = resp.leer_todo().unwrap_or_default();
        conexion.responder_texto(estatus, &cuerpo_resp, &ct);
        estado.registrar_metricas(ruta_metrica, t0, None, None, None, estatus);
        return Ok(());
    }
    if ct.contains("text/event-stream") {
        manejar_relay_stream(estado, conexion, &mut resp, ruta_metrica, t0);
        return Ok(());
    }

    let cuerpo_resp = resp
        .leer_todo()
        .map_err(|_| ErrorGateway("no se pudo conectar con el servicio local".to_owned()))?;
    conexion.responder_texto(estatus, &cuerpo_resp, &ct);
    let (prompt, completion) = serde_json::from_slice::<Value>(&cuerpo_resp)
        .ok()
        .and_then(|v| v.get("usage").and_then(Value::as_object).cloned())
        .map_or((None, None), |u| {
            (
                entero_uso_positivo(u.get("prompt_tokens")),
                entero_uso_positivo(u.get("completion_tokens")),
            )
        });
    estado.registrar_metricas(ruta_metrica, t0, None, prompt, completion, estatus);
    Ok(())
}

/// Modo de ejecución de una ruta traducida contra `/v1/chat/completions`.
enum ModoChat<A> {
    Stream(A),
    Sincrono,
}

#[expect(
    clippy::too_many_arguments,
    reason = "despacho común para Responses, Anthropic y Ollama chat/generate sin duplicar código"
)]
fn despachar_chat_traducido<A, F>(
    estado: &EstadoServidor,
    conexion: &mut ConexionHttp,
    cuerpo_chat: &[u8],
    ruta_http: &str,
    ruta_metrica: &str,
    modo: ModoChat<A>,
    convertir_respuesta: F,
    extra_headers: &[(&str, &str)],
    t0: Instant,
) -> Result<(), ErrorRuta>
where
    A: AdaptadorStream,
    F: FnOnce(&Value) -> Value,
{
    if let ModoChat::Stream(mut adaptador) = modo {
        let res = ejecutar_stream(
            conexion,
            &estado.gateway,
            cuerpo_chat,
            ruta_http,
            &mut adaptador,
            convertir_respuesta,
            t0,
            extra_headers,
            |st, body, conn| {
                error_desde_gateway(estado, conn, st, body, ruta_http, ruta_metrica, t0)
            },
        )
        .map_err(ErrorGateway)?;
        if res.registro == EstadoRegistro::Pendiente {
            estado.registrar_metricas(
                ruta_metrica,
                t0,
                res.ttft,
                res.prompt,
                res.completion,
                res.codigo,
            );
        }
        return Ok(());
    }

    let (status, _, cuerpo_resp) = estado.gateway.post("/v1/chat/completions", cuerpo_chat)?;
    if status != 200 {
        error_desde_gateway(
            estado,
            conexion,
            status,
            &cuerpo_resp,
            ruta_http,
            ruta_metrica,
            t0,
        );
        return Ok(());
    }
    let Ok(chat_resp) = serde_json::from_slice::<Value>(&cuerpo_resp) else {
        enviar_error_protocolo(
            estado,
            conexion,
            502,
            ruta_http,
            "el servicio local devolvió una respuesta que Brida no entiende",
            ruta_metrica,
            t0,
            CierreConexion::Mantener,
        );
        return Ok(());
    };
    let uso = chat_resp.get("usage").and_then(Value::as_object);
    estado.registrar_metricas(
        ruta_metrica,
        t0,
        None,
        entero_uso_positivo(uso.and_then(|u| u.get("prompt_tokens"))),
        entero_uso_positivo(uso.and_then(|u| u.get("completion_tokens"))),
        200,
    );
    let salida = convertir_respuesta(&chat_resp);
    conexion.escribir_json(200, &salida, extra_headers, CierreConexion::Mantener);
    Ok(())
}

// ---------------------------------------------------------------------------
// OpenAI Responses API & Anthropic Messages
// ---------------------------------------------------------------------------

fn manejar_responses(
    estado: &EstadoServidor,
    conexion: &mut ConexionHttp,
    peticion_http: &PeticionHttp,
    t0: Instant,
) -> Result<(), ErrorRuta> {
    let Some(peticion) = leer_json_objeto(
        estado,
        conexion,
        peticion_http,
        "/v1/responses",
        "openai.responses",
        t0,
    )?
    else {
        return Ok(());
    };
    if !verdadero(peticion.get("model")) {
        enviar_error_protocolo(
            estado,
            conexion,
            400,
            "/v1/responses",
            "falta «model»",
            "openai.responses",
            t0,
            CierreConexion::Mantener,
        );
        return Ok(());
    }
    let (chat, avisos) = peticion_responses_a_chat(&peticion);
    let aviso_txt = avisos.join("; ");
    let extra_headers: Vec<(&str, &str)> = if avisos.is_empty() {
        Vec::new()
    } else {
        vec![("X-Unificada-Warning", aviso_txt.as_str())]
    };
    let cuerpo_chat = volcar(&chat);
    let modo = if verdadero(peticion.get("stream")) {
        ModoChat::Stream(AdaptadorResponsesStream::nuevo(&peticion))
    } else {
        ModoChat::Sincrono
    };
    despachar_chat_traducido(
        estado,
        conexion,
        cuerpo_chat.as_bytes(),
        "/v1/responses",
        "openai.responses",
        modo,
        |cr| respuesta_responses_desde_chat(&peticion, cr, None),
        &extra_headers,
        t0,
    )
}

fn manejar_messages(
    estado: &EstadoServidor,
    conexion: &mut ConexionHttp,
    peticion_http: &PeticionHttp,
    t0: Instant,
) -> Result<(), ErrorRuta> {
    let Some(peticion) = leer_json_objeto(
        estado,
        conexion,
        peticion_http,
        "/v1/messages",
        "anthropic.messages",
        t0,
    )?
    else {
        return Ok(());
    };
    if !verdadero(peticion.get("model")) {
        enviar_error_protocolo(
            estado,
            conexion,
            400,
            "/v1/messages",
            "falta «model»",
            "anthropic.messages",
            t0,
            CierreConexion::Mantener,
        );
        return Ok(());
    }
    if peticion.get("max_tokens").is_none_or(Value::is_null) {
        enviar_error_protocolo(
            estado,
            conexion,
            400,
            "/v1/messages",
            "falta «max_tokens»",
            "anthropic.messages",
            t0,
            CierreConexion::Mantener,
        );
        return Ok(());
    }
    let chat = peticion_anthropic_a_chat(&peticion);
    let cuerpo_chat = volcar(&chat);
    let modo = if verdadero(peticion.get("stream")) {
        ModoChat::Stream(AdaptadorAnthropicStream::nuevo(&peticion))
    } else {
        ModoChat::Sincrono
    };
    despachar_chat_traducido(
        estado,
        conexion,
        cuerpo_chat.as_bytes(),
        "/v1/messages",
        "anthropic.messages",
        modo,
        |cr| respuesta_anthropic_desde_chat(&peticion, cr, None),
        &[],
        t0,
    )
}

// ---------------------------------------------------------------------------
// Ollama API
// ---------------------------------------------------------------------------

fn manejar_ollama_tags(
    estado: &EstadoServidor,
    conexion: &mut ConexionHttp,
    t0: Instant,
) -> Result<(), ErrorRuta> {
    let Some(lista) = modelos_del_gateway(estado, conexion, "/api/tags", "ollama.tags", t0)? else {
        return Ok(());
    };
    let models: Vec<Value> = lista
        .iter()
        .map(|m| {
            let id = m.get("id").cloned().unwrap_or(Value::Null);
            json!({
                "name": id,
                "model": id,
                "modified_at": "",
                "size": 0,
                "digest": "",
                "details": {
                    "parent_model": "",
                    "format": "",
                    "family": "",
                    "families": [],
                    "parameter_size": "",
                    "quantization_level": "",
                },
            })
        })
        .collect();
    conexion.escribir_json(
        200,
        &json!({ "models": models }),
        &[],
        CierreConexion::Mantener,
    );
    estado.registrar_metricas("ollama.tags", t0, None, None, None, 200);
    Ok(())
}

fn manejar_ollama_show(
    estado: &EstadoServidor,
    conexion: &mut ConexionHttp,
    peticion_http: &PeticionHttp,
    t0: Instant,
) -> Result<(), ErrorRuta> {
    let Some(peticion) = leer_json_objeto(
        estado,
        conexion,
        peticion_http,
        "/api/show",
        "ollama.show",
        t0,
    )?
    else {
        return Ok(());
    };
    let modelo_val = if verdadero(peticion.get("model")) {
        peticion.get("model")
    } else if verdadero(peticion.get("name")) {
        peticion.get("name")
    } else {
        None
    };
    let Some(modelo_v) = modelo_val else {
        enviar_error_protocolo(
            estado,
            conexion,
            400,
            "/api/show",
            "falta «model»",
            "ollama.show",
            t0,
            CierreConexion::Mantener,
        );
        return Ok(());
    };
    let modelo_txt = crate::py::texto_de(Some(modelo_v));
    let Some(modelos) = modelos_del_gateway(estado, conexion, "/api/show", "ollama.show", t0)?
    else {
        return Ok(());
    };
    if !modelos.iter().any(|m| m.get("id") == Some(modelo_v)) {
        enviar_error_protocolo(
            estado,
            conexion,
            404,
            "/api/show",
            &format!("modelo «{modelo_txt}» no encontrado"),
            "ollama.show",
            t0,
            CierreConexion::Mantener,
        );
        return Ok(());
    }
    conexion.escribir_json(
        200,
        &json!({
            "license": "",
            "modelfile": "",
            "template": "",
            "parameters": "",
            "details": {
                "parent_model": "",
                "format": "",
                "family": "",
                "families": [],
                "parameter_size": "",
                "quantization_level": "",
            },
            "model": modelo_v,
        }),
        &[],
        CierreConexion::Mantener,
    );
    estado.registrar_metricas("ollama.show", t0, None, None, None, 200);
    Ok(())
}

fn manejar_ollama_chat(
    estado: &EstadoServidor,
    conexion: &mut ConexionHttp,
    peticion_http: &PeticionHttp,
    t0: Instant,
) -> Result<(), ErrorRuta> {
    let Some(peticion) = leer_json_objeto(
        estado,
        conexion,
        peticion_http,
        "/api/chat",
        "ollama.chat",
        t0,
    )?
    else {
        return Ok(());
    };
    if !verdadero(peticion.get("model")) {
        enviar_error_protocolo(
            estado,
            conexion,
            400,
            "/api/chat",
            "falta «model»",
            "ollama.chat",
            t0,
            CierreConexion::Mantener,
        );
        return Ok(());
    }
    let (chat, es_stream) = peticion_ollama_chat_a_chat(&peticion);
    let cuerpo_chat = volcar(&chat);
    let modo = if es_stream {
        ModoChat::Stream(AdaptadorOllamaChatStream::nuevo(&peticion))
    } else {
        ModoChat::Sincrono
    };
    despachar_chat_traducido(
        estado,
        conexion,
        cuerpo_chat.as_bytes(),
        "/api/chat",
        "ollama.chat",
        modo,
        |cr| respuesta_ollama_chat_desde_chat(&peticion, cr),
        &[],
        t0,
    )
}

fn manejar_ollama_generate(
    estado: &EstadoServidor,
    conexion: &mut ConexionHttp,
    peticion_http: &PeticionHttp,
    t0: Instant,
) -> Result<(), ErrorRuta> {
    let Some(peticion) = leer_json_objeto(
        estado,
        conexion,
        peticion_http,
        "/api/generate",
        "ollama.generate",
        t0,
    )?
    else {
        return Ok(());
    };
    if !verdadero(peticion.get("model")) {
        enviar_error_protocolo(
            estado,
            conexion,
            400,
            "/api/generate",
            "falta «model»",
            "ollama.generate",
            t0,
            CierreConexion::Mantener,
        );
        return Ok(());
    }
    let (chat, es_stream) = peticion_ollama_generate_a_chat(&peticion);
    let cuerpo_chat = volcar(&chat);
    let modo = if es_stream {
        ModoChat::Stream(AdaptadorOllamaGenerateStream::nuevo(&peticion))
    } else {
        ModoChat::Sincrono
    };
    despachar_chat_traducido(
        estado,
        conexion,
        cuerpo_chat.as_bytes(),
        "/api/generate",
        "ollama.generate",
        modo,
        |cr| respuesta_ollama_generate_desde_chat(&peticion, cr),
        &[],
        t0,
    )
}

fn consultar_embeddings_gateway(
    estado: &EstadoServidor,
    conexion: &mut ConexionHttp,
    modelo: &Value,
    entrada: &Value,
    ruta: &str,
    ruta_metrica: &str,
    t0: Instant,
) -> Result<Option<Value>, ErrorRuta> {
    let cuerpo_embed = volcar(&json!({ "model": modelo, "input": entrada }));
    let (status, _, cuerpo_resp) = estado
        .gateway
        .post("/v1/embeddings", cuerpo_embed.as_bytes())?;
    if status != 200 {
        error_desde_gateway(
            estado,
            conexion,
            status,
            &cuerpo_resp,
            ruta,
            ruta_metrica,
            t0,
        );
        return Ok(None);
    }
    let Ok(datos) = serde_json::from_slice::<Value>(&cuerpo_resp) else {
        enviar_error_protocolo(
            estado,
            conexion,
            502,
            ruta,
            "el servicio local devolvió una respuesta que Brida no entiende",
            ruta_metrica,
            t0,
            CierreConexion::Mantener,
        );
        return Ok(None);
    };
    Ok(Some(datos))
}

fn manejar_ollama_embeddings(
    estado: &EstadoServidor,
    conexion: &mut ConexionHttp,
    peticion_http: &PeticionHttp,
    t0: Instant,
) -> Result<(), ErrorRuta> {
    let Some(peticion) = leer_json_objeto(
        estado,
        conexion,
        peticion_http,
        "/api/embeddings",
        "ollama.embeddings",
        t0,
    )?
    else {
        return Ok(());
    };
    if !verdadero(peticion.get("model")) {
        enviar_error_protocolo(
            estado,
            conexion,
            400,
            "/api/embeddings",
            "falta «model»",
            "ollama.embeddings",
            t0,
            CierreConexion::Mantener,
        );
        return Ok(());
    }
    let prompt = if verdadero(peticion.get("prompt")) {
        peticion.get("prompt").cloned()
    } else if verdadero(peticion.get("input")) {
        peticion.get("input").cloned()
    } else {
        None
    }
    .unwrap_or_else(|| Value::String(String::new()));
    let entrada = if prompt.is_array() {
        prompt
    } else {
        Value::Array(vec![prompt])
    };
    let modelo = peticion.get("model").cloned().unwrap_or(Value::Null);
    let Some(datos) = consultar_embeddings_gateway(
        estado,
        conexion,
        &modelo,
        &entrada,
        "/api/embeddings",
        "ollama.embeddings",
        t0,
    )?
    else {
        return Ok(());
    };
    let embedding = datos
        .get("data")
        .and_then(Value::as_array)
        .and_then(|d| d.first())
        .and_then(|item| item.get("embedding"))
        .cloned()
        .unwrap_or(Value::Null);
    let uso = datos.get("usage").and_then(Value::as_object);
    estado.registrar_metricas(
        "ollama.embeddings",
        t0,
        None,
        entero_uso_positivo(uso.and_then(|u| u.get("prompt_tokens"))),
        None,
        200,
    );
    conexion.escribir_json(
        200,
        &json!({ "embedding": embedding }),
        &[],
        CierreConexion::Mantener,
    );
    Ok(())
}

fn manejar_ollama_embed(
    estado: &EstadoServidor,
    conexion: &mut ConexionHttp,
    peticion_http: &PeticionHttp,
    t0: Instant,
) -> Result<(), ErrorRuta> {
    let Some(peticion) = leer_json_objeto(
        estado,
        conexion,
        peticion_http,
        "/api/embed",
        "ollama.embed",
        t0,
    )?
    else {
        return Ok(());
    };
    if !verdadero(peticion.get("model")) {
        enviar_error_protocolo(
            estado,
            conexion,
            400,
            "/api/embed",
            "falta «model»",
            "ollama.embed",
            t0,
            CierreConexion::Mantener,
        );
        return Ok(());
    }
    let raw_input = match peticion.get("input") {
        Some(v) if !v.is_null() => v.clone(),
        _ => peticion
            .get("prompt")
            .filter(|v| verdadero(Some(v)))
            .cloned()
            .unwrap_or_else(|| Value::String(String::new())),
    };
    let entrada = if raw_input.is_array() {
        raw_input
    } else {
        Value::Array(vec![raw_input])
    };
    let modelo = peticion.get("model").cloned().unwrap_or(Value::Null);
    let Some(datos) = consultar_embeddings_gateway(
        estado,
        conexion,
        &modelo,
        &entrada,
        "/api/embed",
        "ollama.embed",
        t0,
    )?
    else {
        return Ok(());
    };
    let embeddings: Vec<Value> =
        datos
            .get("data")
            .and_then(Value::as_array)
            .map_or_default(|lista| {
                lista
                    .iter()
                    .filter_map(|item| item.as_object().and_then(|o| o.get("embedding")).cloned())
                    .collect()
            });
    let uso = datos.get("usage").and_then(Value::as_object);
    let prompt_tok = entero_uso(uso.and_then(|u| u.get("prompt_tokens")));
    estado.registrar_metricas(
        "ollama.embed",
        t0,
        None,
        u64::try_from(prompt_tok).ok().filter(|v| *v > 0),
        None,
        200,
    );
    conexion.escribir_json(
        200,
        &json!({
            "model": modelo,
            "embeddings": embeddings,
            "prompt_eval_count": prompt_tok,
        }),
        &[],
        CierreConexion::Mantener,
    );
    Ok(())
}
