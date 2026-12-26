//! Capa HTTP/1.1 síncrona endurecida (servidor y cliente de gateway loopback).
//!
//! Sin dependencias externas ni `unsafe`: controla directamente timeouts de socket, plazo global de
//! lectura, rechazo de `Transfer-Encoding` en peticiones, presupuesto global de memoria para cuerpos
//! en vuelo, cierre limpio en errores 4xx/5xx sin desincronizar keep-alive y streaming `chunked`
//! incremental con detección estricta de cortes del backend.

use std::fmt::{self, Write as _};
use std::io::{self, BufRead as _, BufReader, Read as _, Write as _};
use std::net::{IpAddr, Ipv4Addr, SocketAddr, TcpStream, ToSocketAddrs as _};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use brida_nucleo::json_py::volcar;
use brida_nucleo::puertos_gestores;
use serde_json::Value;

use crate::acceso_local;

/// Límite de tamaño acumulado para la línea de petición y las cabeceras HTTP.
const MAX_CABECERAS_BYTES: usize = 64 * 1024;
/// Máximo número de cabeceras admitidas en una petición.
const MAX_CABECERAS_CANTIDAD: usize = 128;

/// Errores de configuración del servidor o del cliente de gateway.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct ErrorConfig(pub(crate) String);

impl fmt::Display for ErrorConfig {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(&self.0)
    }
}

impl std::error::Error for ErrorConfig {}

/// Error de conexión con el gateway `mcode-servidor`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct ErrorGateway(pub(crate) String);

impl fmt::Display for ErrorGateway {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(&self.0)
    }
}

impl std::error::Error for ErrorGateway {}

/// Política de cierre HTTP tras escribir una respuesta JSON.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum CierreConexion {
    Mantener,
    Cerrar,
}

/// Respuesta completa del gateway: estado HTTP, cabeceras en minúscula y cuerpo.
pub(crate) type RespuestaCompleta = (u16, Vec<(String, String)>, Vec<u8>);

/// Error al leer el cuerpo de una petición HTTP entrante.
#[derive(Debug)]
pub(crate) enum ErrorCuerpo {
    TransferEncodingNoSoportado(String),
    CabeceraInvalida(String),
    CuerpoGrande(String),
    MemoriaAgotada(String),
    TiempoAgotado(String),
}

// ---------------------------------------------------------------------------
// Presupuesto global de memoria para cuerpos en vuelo
// ---------------------------------------------------------------------------

/// Limita la memoria total ocupada simultáneamente por cuerpos en vuelo.
#[derive(Debug)]
pub(crate) struct PresupuestoMemoria {
    limite: usize,
    en_uso: Mutex<usize>,
}

/// Guardia RAII que libera la reserva al salir de ámbito.
#[derive(Debug)]
pub(crate) struct ReservaMemoria {
    presupuesto: Arc<PresupuestoMemoria>,
    bytes: usize,
}

impl Drop for ReservaMemoria {
    fn drop(&mut self) {
        self.presupuesto.liberar(self.bytes);
    }
}

impl PresupuestoMemoria {
    pub(crate) fn nuevo(limite_bytes: usize) -> Arc<Self> {
        Arc::new(Self {
            limite: limite_bytes.max(1),
            en_uso: Mutex::new(0),
        })
    }

    pub(crate) fn reservar(self: &Arc<Self>, n: usize) -> Option<ReservaMemoria> {
        if n == 0 {
            return Some(ReservaMemoria {
                presupuesto: Arc::clone(self),
                bytes: 0,
            });
        }
        let mut en_uso = self.en_uso.lock().ok()?;
        if en_uso
            .checked_add(n)
            .is_none_or(|total| total > self.limite)
        {
            return None;
        }
        *en_uso += n;
        Some(ReservaMemoria {
            presupuesto: Arc::clone(self),
            bytes: n,
        })
    }

    fn liberar(&self, n: usize) {
        if n == 0 {
            return;
        }
        if let Ok(mut en_uso) = self.en_uso.lock() {
            *en_uso = en_uso.saturating_sub(n);
        }
    }
}

// ---------------------------------------------------------------------------
// Petición y conexión HTTP/1.1 entrante
// ---------------------------------------------------------------------------

/// Petición HTTP/1.1 analizada (línea de petición y cabeceras).
#[derive(Debug)]
pub(crate) struct PeticionHttp {
    pub(crate) metodo: String,
    pub(crate) ruta_cruda: String,
    pub(crate) version: String,
    pub(crate) cabeceras: Vec<(String, String)>,
}

impl PeticionHttp {
    /// Obtiene el valor de la primera cabecera cuyo nombre coincida sin distinguir mayúsculas.
    pub(crate) fn cabecera(&self, nombre: &str) -> Option<&str> {
        self.cabeceras
            .iter()
            .find(|(k, _)| k.eq_ignore_ascii_case(nombre))
            .map(|(_, v)| v.as_str())
    }

    /// Indica si la petición solicitó cerrar la conexión tras la respuesta.
    pub(crate) fn pide_cerrar(&self) -> bool {
        if let Some(conn) = self.cabecera("Connection") {
            let baja = conn.to_ascii_lowercase();
            if baja.split(',').any(|t| t.trim() == "close") {
                return true;
            }
            if self.version.eq_ignore_ascii_case("HTTP/1.0") {
                return !baja.split(',').any(|t| t.trim() == "keep-alive");
            }
            return false;
        }
        !self.version.eq_ignore_ascii_case("HTTP/1.1")
    }
}

/// Conexión TCP con búfer de lectura y estado de keep-alive.
#[derive(Debug)]
pub(crate) struct ConexionHttp {
    lector: BufReader<TcpStream>,
    timeout: Duration,
    cerrar: bool,
}

impl ConexionHttp {
    pub(crate) fn nueva(stream: TcpStream, timeout: Duration) -> Self {
        let _ = stream.set_read_timeout(Some(timeout));
        let _ = stream.set_write_timeout(Some(timeout));
        Self {
            lector: BufReader::with_capacity(8192, stream),
            timeout,
            cerrar: false,
        }
    }

    pub(crate) fn marcar_cerrar(&mut self) {
        self.cerrar = true;
    }

    /// Tira el cuerpo de una petición que se va a rechazar.
    pub(crate) fn descartar_cuerpo(&mut self, peticion: &PeticionHttp) {
        let Ok(flujo) = self.lector.get_ref().try_clone() else {
            return;
        };
        acceso_local::descartar_cuerpo(&flujo, &peticion.cabeceras, &mut self.lector);
    }

    /// La dirección de quien llama y la de este Mac por la que ha entrado. Si el sistema no las da, una
    /// que no es de ninguna red local, y no se le atiende.
    pub(crate) fn extremos(&self) -> (IpAddr, IpAddr) {
        let ip = |extremo: io::Result<SocketAddr>| {
            extremo.map_or(IpAddr::V4(Ipv4Addr::UNSPECIFIED), |d| d.ip())
        };
        let flujo = self.lector.get_ref();
        (ip(flujo.peer_addr()), ip(flujo.local_addr()))
    }

    pub(crate) fn debe_cerrar(&self) -> bool {
        self.cerrar
    }

    /// Lee la siguiente petición HTTP/1.1 o devuelve `Ok(None)` si el cliente cerró limpiamente.
    pub(crate) fn leer_peticion(&mut self) -> io::Result<Option<PeticionHttp>> {
        let deadline = Instant::now() + self.timeout;
        let Some(primera) = self.leer_linea_con_plazo(deadline, MAX_CABECERAS_BYTES)? else {
            return Ok(None);
        };
        let linea = primera.trim_end_matches(['\r', '\n']);
        if linea.is_empty() {
            return Ok(None);
        }
        let mut partes = linea.split_whitespace();
        let Some(metodo) = partes.next() else {
            return Err(io::Error::new(
                io::ErrorKind::InvalidData,
                "línea de petición vacía",
            ));
        };
        let Some(ruta_cruda) = partes.next() else {
            return Err(io::Error::new(
                io::ErrorKind::InvalidData,
                "falta ruta en línea de petición",
            ));
        };
        let version = partes.next().unwrap_or("HTTP/1.0");
        let mut bytes_totales = primera.len();
        let mut cabeceras = Vec::new();
        loop {
            let limite = MAX_CABECERAS_BYTES.saturating_sub(bytes_totales);
            if limite == 0 || cabeceras.len() >= MAX_CABECERAS_CANTIDAD {
                return Err(io::Error::new(
                    io::ErrorKind::InvalidData,
                    "cabeceras HTTP demasiado grandes",
                ));
            }
            let Some(raw) = self.leer_linea_con_plazo(deadline, limite)? else {
                return Err(io::Error::new(
                    io::ErrorKind::UnexpectedEof,
                    "conexión cerrada leyendo cabeceras",
                ));
            };
            bytes_totales += raw.len();
            let limpia = raw.trim_end_matches(['\r', '\n']);
            if limpia.is_empty() {
                break;
            }
            if let Some((k, v)) = limpia.split_once(':') {
                cabeceras.push((k.trim().to_owned(), v.trim().to_owned()));
            }
        }
        let pet = PeticionHttp {
            metodo: metodo.to_owned(),
            ruta_cruda: ruta_cruda.to_owned(),
            version: version.to_owned(),
            cabeceras,
        };
        if pet.pide_cerrar() {
            self.cerrar = true;
        }
        Ok(Some(pet))
    }

    fn leer_linea_con_plazo(
        &mut self,
        deadline: Instant,
        max_bytes: usize,
    ) -> io::Result<Option<String>> {
        let mut buf = Vec::new();
        loop {
            let queda = deadline.saturating_duration_since(Instant::now());
            if queda.is_zero() {
                return Err(io::Error::new(
                    io::ErrorKind::TimedOut,
                    "tiempo agotado leyendo cabeceras",
                ));
            }
            let _ = self
                .lector
                .get_ref()
                .set_read_timeout(Some(queda.min(self.timeout).max(Duration::from_millis(1))));
            let disponible = self.lector.fill_buf()?;
            if disponible.is_empty() {
                if buf.is_empty() {
                    return Ok(None);
                }
                return Ok(Some(String::from_utf8_lossy(&buf).into_owned()));
            }
            if let Some(pos) = disponible.iter().position(|b| *b == b'\n') {
                let tomar = pos + 1;
                if buf.len() + tomar > max_bytes {
                    return Err(io::Error::new(
                        io::ErrorKind::InvalidData,
                        "cabecera HTTP excede el límite",
                    ));
                }
                buf.extend_from_slice(&disponible[..tomar]);
                self.lector.consume(tomar);
                return Ok(Some(String::from_utf8_lossy(&buf).into_owned()));
            }
            let tomar = disponible.len();
            if buf.len() + tomar > max_bytes {
                return Err(io::Error::new(
                    io::ErrorKind::InvalidData,
                    "cabecera HTTP excede el límite",
                ));
            }
            buf.extend_from_slice(disponible);
            self.lector.consume(tomar);
        }
    }

    fn validar_longitud_cuerpo(
        &mut self,
        peticion: &PeticionHttp,
        max_cuerpo: usize,
    ) -> Result<usize, ErrorCuerpo> {
        let entera = |nombre| acceso_local::cabecera_entera(&peticion.cabeceras, nombre);
        if entera("Transfer-Encoding").is_some_and(|te| !te.is_empty()) {
            self.cerrar = true;
            return Err(ErrorCuerpo::TransferEncodingNoSoportado(
                "Transfer-Encoding en la petición no está soportado; envía Content-Length"
                    .to_owned(),
            ));
        }
        let Some(limpia) = entera("Content-Length").filter(|largo| !largo.is_empty()) else {
            return Ok(0);
        };
        let Ok(n_i64) = limpia.parse::<i64>() else {
            self.cerrar = true;
            return Err(ErrorCuerpo::CabeceraInvalida(
                "Content-Length inválido".to_owned(),
            ));
        };
        if n_i64 < 0 {
            self.cerrar = true;
            return Err(ErrorCuerpo::CabeceraInvalida(
                "Content-Length negativo".to_owned(),
            ));
        }
        let Ok(n) = usize::try_from(n_i64) else {
            self.cerrar = true;
            return Err(ErrorCuerpo::CuerpoGrande(format!(
                "cuerpo de {n_i64} bytes excede el límite de {max_cuerpo}"
            )));
        };
        if n > max_cuerpo {
            self.cerrar = true;
            return Err(ErrorCuerpo::CuerpoGrande(format!(
                "cuerpo de {n} bytes excede el límite de {max_cuerpo}"
            )));
        }
        Ok(n)
    }

    /// Lee el cuerpo con el mismo contrato endurecido que `_Handler._leer_cuerpo` en `servidor.py`.
    pub(crate) fn leer_cuerpo(
        &mut self,
        peticion: &PeticionHttp,
        max_cuerpo: usize,
        presupuesto: &Arc<PresupuestoMemoria>,
    ) -> Result<Vec<u8>, ErrorCuerpo> {
        let n = self.validar_longitud_cuerpo(peticion, max_cuerpo)?;
        if n == 0 {
            return Ok(Vec::new());
        }
        let Some(_reserva) = presupuesto.reservar(n) else {
            self.cerrar = true;
            return Err(ErrorCuerpo::MemoriaAgotada(
                "presupuesto de memoria de cuerpos agotado".to_owned(),
            ));
        };

        let deadline = Instant::now() + self.timeout;
        let mut cuerpo = Vec::with_capacity(n.min(65_536));
        let mut restante = n;

        // Vacía primero lo que BufReader ya preleyó junto con las cabeceras.
        let buffered = self.lector.buffer();
        if !buffered.is_empty() {
            let tomar = buffered.len().min(restante);
            cuerpo.extend_from_slice(&buffered[..tomar]);
            self.lector.consume(tomar);
            restante -= tomar;
        }

        let mut trozo = vec![0_u8; 65_536];
        let resultado = loop {
            if restante == 0 {
                break Ok(cuerpo);
            }
            let queda = deadline.saturating_duration_since(Instant::now());
            if queda.is_zero() {
                self.cerrar = true;
                break Err(ErrorCuerpo::TiempoAgotado(
                    "tiempo agotado leyendo el cuerpo de la petición".to_owned(),
                ));
            }
            let plazo = queda.min(self.timeout).max(Duration::from_millis(1));
            let _ = self.lector.get_ref().set_read_timeout(Some(plazo));
            let max_leer = restante.min(trozo.len());
            match self.lector.get_mut().read(&mut trozo[..max_leer]) {
                Ok(0) => {
                    self.cerrar = true;
                    break Err(ErrorCuerpo::TiempoAgotado(
                        "conexión cerrada antes de completar el cuerpo".to_owned(),
                    ));
                }
                Ok(leidos) => {
                    cuerpo.extend_from_slice(&trozo[..leidos]);
                    restante -= leidos;
                }
                Err(e)
                    if matches!(
                        e.kind(),
                        io::ErrorKind::TimedOut | io::ErrorKind::WouldBlock
                    ) =>
                {
                    self.cerrar = true;
                    break Err(ErrorCuerpo::TiempoAgotado(
                        "tiempo agotado leyendo el cuerpo de la petición".to_owned(),
                    ));
                }
                Err(_) => {
                    self.cerrar = true;
                    break Err(ErrorCuerpo::TiempoAgotado(
                        "conexión interrumpida leyendo el cuerpo".to_owned(),
                    ));
                }
            }
        };
        let _ = self.lector.get_ref().set_read_timeout(Some(self.timeout));
        resultado
    }

    // --- Escritura de respuestas ---

    pub(crate) fn escribir_json(
        &mut self,
        estatus: u16,
        cuerpo: &Value,
        extra_headers: &[(&str, &str)],
        cierre: CierreConexion,
    ) {
        let datos = volcar(cuerpo);
        let cerrar = cierre == CierreConexion::Cerrar;
        if cerrar {
            self.cerrar = true;
        }
        let mut cabecera = format!(
            "HTTP/1.1 {estatus} {}\r\n\
             Server: api-unificada\r\n\
             Content-Type: application/json; charset=utf-8\r\n\
             Content-Length: {}\r\n",
            texto_estatus(estatus),
            datos.len(),
        );
        if cerrar {
            cabecera.push_str("Connection: close\r\n");
        }
        for (k, v) in extra_headers {
            cabecera.push_str(k);
            cabecera.push_str(": ");
            cabecera.push_str(v);
            cabecera.push_str("\r\n");
        }
        cabecera.push_str("\r\n");
        let stream = self.lector.get_mut();
        let _ = stream.write_all(cabecera.as_bytes());
        let _ = stream.write_all(datos.as_bytes());
        let _ = stream.flush();
    }

    pub(crate) fn responder_texto(&mut self, estatus: u16, texto: &[u8], content_type: &str) {
        let cabecera = format!(
            "HTTP/1.1 {estatus} {}\r\n\
             Server: api-unificada\r\n\
             Content-Type: {content_type}\r\n\
             Content-Length: {}\r\n\r\n",
            texto_estatus(estatus),
            texto.len(),
        );
        let stream = self.lector.get_mut();
        let _ = stream.write_all(cabecera.as_bytes());
        let _ = stream.write_all(texto);
        let _ = stream.flush();
    }

    pub(crate) fn escribir_204_options(&mut self) {
        let resp = "HTTP/1.1 204 No Content\r\n\
                    Server: api-unificada\r\n\
                    Allow: GET, POST, OPTIONS\r\n\
                    Vary: Origin\r\n\
                    Content-Length: 0\r\n\r\n";
        let stream = self.lector.get_mut();
        let _ = stream.write_all(resp.as_bytes());
        let _ = stream.flush();
    }

    pub(crate) fn iniciar_chunked(&mut self, content_type: &str, extra_headers: &[(&str, &str)]) {
        let mut cabecera = format!(
            "HTTP/1.1 200 OK\r\n\
             Server: api-unificada\r\n\
             Content-Type: {content_type}\r\n\
             Cache-Control: no-cache\r\n\
             Transfer-Encoding: chunked\r\n"
        );
        for (k, v) in extra_headers {
            cabecera.push_str(k);
            cabecera.push_str(": ");
            cabecera.push_str(v);
            cabecera.push_str("\r\n");
        }
        cabecera.push_str("\r\n");
        let stream = self.lector.get_mut();
        let _ = stream.write_all(cabecera.as_bytes());
        let _ = stream.flush();
    }

    pub(crate) fn chunked_write(&mut self, datos: &[u8]) -> io::Result<()> {
        if datos.is_empty() {
            return Ok(());
        }
        let stream = self.lector.get_mut();
        write!(stream, "{:X}\r\n", datos.len())?;
        stream.write_all(datos)?;
        stream.write_all(b"\r\n")?;
        stream.flush()
    }

    pub(crate) fn chunked_fin(&mut self) -> io::Result<()> {
        let stream = self.lector.get_mut();
        stream.write_all(b"0\r\n\r\n")?;
        stream.flush()
    }
}

pub(crate) fn texto_estatus(codigo: u16) -> &'static str {
    match codigo {
        200 => "OK",
        204 => "No Content",
        400 => "Bad Request",
        401 => "Unauthorized",
        403 => "Forbidden",
        404 => "Not Found",
        408 => "Request Timeout",
        413 => "Payload Too Large",
        415 => "Unsupported Media Type",
        500 => "Internal Server Error",
        501 => "Not Implemented",
        502 => "Bad Gateway",
        503 => "Service Unavailable",
        _ => "Unknown",
    }
}

// ---------------------------------------------------------------------------
// Cliente HTTP/1.1 hacia el gateway loopback
// ---------------------------------------------------------------------------

const HOSTES_LOOPBACK: [&str; 3] = ["127.0.0.1", "localhost", "::1"];

/// Analiza y restringe un host a loopback (`127.0.0.1`, `localhost`, `::1`).
pub(crate) fn analizar_host(host: &str) -> Result<String, ErrorConfig> {
    let limpio = host.trim().to_ascii_lowercase();
    if HOSTES_LOOPBACK.contains(&limpio.as_str()) {
        Ok(limpio)
    } else {
        Err(ErrorConfig(format!(
            "solo se admite loopback ({}); recibido: «{limpio}»",
            HOSTES_LOOPBACK.join(", ")
        )))
    }
}

/// Cliente HTTP/1.1 restringido a loopback hacia `mcode-servidor`.
#[derive(Debug, Clone)]
pub(crate) struct Gateway {
    host: String,
    puerto: u16,
    timeout: Duration,
    /// El gestor por su nombre: se le sigue si cambia de puerto.
    instancia: Option<String>,
}

impl Gateway {
    pub(crate) fn nuevo(url: &str, timeout_seg: f64) -> Result<Self, ErrorConfig> {
        if puertos_gestores::FABRICA.iter().any(|fila| fila.0 == url) {
            let mut por_nombre = Self::nuevo("http://127.0.0.1", timeout_seg)?;
            por_nombre.instancia = Some(url.to_owned());
            return Ok(por_nombre);
        }
        let Some((esquema_raw, resto)) = url.split_once("://") else {
            return Err(ErrorConfig(format!(
                "gestor_url inválida: {url} (se espera http/https)"
            )));
        };
        let esquema = esquema_raw.trim().to_ascii_lowercase();
        if esquema != "http" && esquema != "https" {
            return Err(ErrorConfig(format!(
                "gestor_url inválida: {url} (se espera http/https)"
            )));
        }
        let autoridad = resto.split(['/', '?', '#']).next().unwrap_or("");
        let host_puerto = autoridad.rsplit_once('@').map_or(autoridad, |(_, hp)| hp);
        let (host_raw, puerto_opt) = if let Some(sin_corchete) = host_puerto.strip_prefix('[') {
            let Some((h, despues)) = sin_corchete.split_once(']') else {
                return Err(ErrorConfig(format!(
                    "gestor_url inválida: {url} (IPv6 mal formado)"
                )));
            };
            let p = if let Some(p_txt) = despues.strip_prefix(':') {
                if p_txt.is_empty() {
                    None
                } else {
                    Some(p_txt.parse::<u16>().map_err(|_| {
                        ErrorConfig(format!("gestor_url inválida: {url} (puerto inválido)"))
                    })?)
                }
            } else {
                None
            };
            (h, p)
        } else if let Some((h, p_txt)) = host_puerto.rsplit_once(':') {
            let p = if p_txt.is_empty() {
                None
            } else {
                Some(p_txt.parse::<u16>().map_err(|_| {
                    ErrorConfig(format!("gestor_url inválida: {url} (puerto inválido)"))
                })?)
            };
            (h, p)
        } else {
            (host_puerto, None)
        };

        let host = host_raw.trim().to_ascii_lowercase();
        if !HOSTES_LOOPBACK.contains(&host.as_str()) {
            return Err(ErrorConfig(format!(
                "solo se admite loopback como gestor ({}); recibido: «{host}»",
                HOSTES_LOOPBACK.join(", ")
            )));
        }
        let puerto = puerto_opt.unwrap_or(if esquema == "https" { 443 } else { 80 });
        let timeout = Duration::try_from_secs_f64(timeout_seg.max(0.1))
            .map_err(|_| ErrorConfig("timeout de gateway fuera de rango".to_owned()))?;
        Ok(Self {
            host,
            puerto,
            timeout,
            instancia: None,
        })
    }

    /// El puerto del gestor ahora mismo.
    fn puerto(&self) -> u16 {
        self.instancia.as_ref().map_or(self.puerto, |instancia| {
            puertos_gestores::puerto(&crate::casa::home().unwrap_or_default(), instancia)
        })
    }

    /// Abre una petición HTTP/1.1 contra el gateway y devuelve la respuesta tras leer cabeceras.
    pub(crate) fn abrir(
        &self,
        metodo: &str,
        ruta: &str,
        cuerpo: Option<&[u8]>,
    ) -> Result<RespuestaGateway, ErrorGateway> {
        let (puerto, mut stream) = self.esperar_conexion()?;
        let _ = stream.set_read_timeout(Some(self.timeout));
        let _ = stream.set_write_timeout(Some(self.timeout));

        let host_hdr = if self.host.contains(':') {
            format!("[{}]:{puerto}", self.host)
        } else {
            format!("{}:{puerto}", self.host)
        };
        let mut req = format!(
            "{metodo} {ruta} HTTP/1.1\r\n\
             Host: {host_hdr}\r\n\
             Connection: close\r\n"
        );
        if let Some(datos) = cuerpo {
            req.push_str("Content-Type: application/json\r\n");
            let _ = write!(req, "Content-Length: {}\r\n", datos.len());
            req.push_str("Accept: application/json\r\n");
        }
        req.push_str("\r\n");

        let enviar = (|| -> io::Result<()> {
            stream.write_all(req.as_bytes())?;
            if let Some(datos) = cuerpo {
                stream.write_all(datos)?;
            }
            stream.flush()
        })();
        if enviar.is_err() {
            return Err(ErrorGateway(
                "no se pudo conectar con el servicio local".to_owned(),
            ));
        }

        let mut lector = BufReader::with_capacity(8192, stream);
        let mut linea_estado = String::new();
        if lector.read_line(&mut linea_estado).unwrap_or(0) == 0 {
            return Err(ErrorGateway(
                "no se pudo conectar con el servicio local".to_owned(),
            ));
        }
        let status = linea_estado
            .split_whitespace()
            .nth(1)
            .and_then(|s| s.parse::<u16>().ok())
            .ok_or_else(|| ErrorGateway("no se pudo conectar con el servicio local".to_owned()))?;

        let mut cabeceras: Vec<(String, String)> = Vec::new();
        loop {
            let mut linea = String::new();
            if lector.read_line(&mut linea).unwrap_or(0) == 0 {
                break;
            }
            let limpia = linea.trim_end_matches(['\r', '\n']);
            if limpia.is_empty() {
                break;
            }
            if let Some((k, v)) = limpia.split_once(':') {
                let valor = v.trim();
                if !valor.is_empty() {
                    cabeceras.push((k.trim().to_ascii_lowercase(), valor.to_owned()));
                }
            }
        }

        let modo = if cabeceras
            .iter()
            .any(|(k, v)| k == "transfer-encoding" && v.to_ascii_lowercase().contains("chunked"))
        {
            ModoCuerpo::Chunked {
                restante_bloque: 0,
                terminado: false,
            }
        } else if let Some(cl) = cabeceras
            .iter()
            .find(|(k, _)| k == "content-length")
            .and_then(|(_, v)| v.parse::<usize>().ok())
        {
            ModoCuerpo::LongitudFija { restante: cl }
        } else {
            ModoCuerpo::HastaEof
        };

        Ok(RespuestaGateway {
            status,
            cabeceras,
            lector,
            modo,
        })
    }

    pub(crate) fn get(&self, ruta: &str) -> Result<RespuestaCompleta, ErrorGateway> {
        let resp = self.abrir("GET", ruta, None)?;
        let status = resp.status;
        let cabeceras = resp.cabeceras.clone();
        let cuerpo = resp
            .leer_todo()
            .map_err(|_| ErrorGateway("no se pudo conectar con el servicio local".to_owned()))?;
        Ok((status, cabeceras, cuerpo))
    }

    pub(crate) fn post(
        &self,
        ruta: &str,
        cuerpo: &[u8],
    ) -> Result<RespuestaCompleta, ErrorGateway> {
        let resp = self.abrir("POST", ruta, Some(cuerpo))?;
        let status = resp.status;
        let cabeceras = resp.cabeceras.clone();
        let datos = resp
            .leer_todo()
            .map_err(|_| ErrorGateway("no se pudo conectar con el servicio local".to_owned()))?;
        Ok((status, cabeceras, datos))
    }

    fn esperar_conexion(&self) -> Result<(u16, TcpStream), ErrorGateway> {
        // El puerto puede cambiar durante el relevo. Jamás repetimos una petición ya enviada.
        let inicio = Instant::now();
        let plazo = self.timeout.min(Duration::from_secs(12));
        loop {
            let puerto = self.puerto();
            match self.conectar(puerto) {
                Ok(flujo) => return Ok((puerto, flujo)),
                Err(error)
                    if error.kind() == io::ErrorKind::ConnectionRefused
                        && inicio.elapsed() < plazo =>
                {
                    std::thread::sleep(Duration::from_millis(50));
                }
                Err(_) => {
                    return Err(ErrorGateway(
                        "no se pudo conectar con el servicio local".to_owned(),
                    ));
                }
            }
        }
    }

    fn conectar(&self, puerto: u16) -> io::Result<TcpStream> {
        let mut ultimo = io::ErrorKind::AddrNotAvailable.into();
        for direccion in (self.host.as_str(), puerto).to_socket_addrs()? {
            match TcpStream::connect_timeout(&direccion, self.timeout) {
                Ok(flujo) => return Ok(flujo),
                Err(error) => ultimo = error,
            }
        }
        Err(ultimo)
    }
}

#[derive(Debug)]
enum ModoCuerpo {
    Chunked {
        restante_bloque: usize,
        terminado: bool,
    },
    LongitudFija {
        restante: usize,
    },
    HastaEof,
}

/// Respuesta HTTP/1.1 del gateway con lectura incremental (compatible con SSE y chunked).
#[derive(Debug)]
pub(crate) struct RespuestaGateway {
    status: u16,
    cabeceras: Vec<(String, String)>,
    lector: BufReader<TcpStream>,
    modo: ModoCuerpo,
}

impl RespuestaGateway {
    pub(crate) fn status(&self) -> u16 {
        self.status
    }

    pub(crate) fn header(&self, nombre_min: &str) -> Option<&str> {
        self.cabeceras
            .iter()
            .find(|(k, _)| k == nombre_min)
            .map(|(_, v)| v.as_str())
    }

    /// Lee un trozo incremental (como `HTTPResponse.read1(65536)`), detectando cortes prematuros.
    pub(crate) fn leer_trozo(&mut self, destino: &mut [u8]) -> io::Result<usize> {
        match &mut self.modo {
            ModoCuerpo::HastaEof => self.lector.read(destino),
            ModoCuerpo::LongitudFija { restante } => {
                if *restante == 0 {
                    return Ok(0);
                }
                let max_leer = (*restante).min(destino.len());
                let n = self.lector.read(&mut destino[..max_leer])?;
                if n == 0 {
                    return Err(io::Error::new(
                        io::ErrorKind::UnexpectedEof,
                        "la respuesta del servicio local llegó cortada",
                    ));
                }
                *restante -= n;
                Ok(n)
            }
            ModoCuerpo::Chunked {
                restante_bloque,
                terminado,
            } => {
                if *terminado {
                    return Ok(0);
                }
                while *restante_bloque == 0 {
                    let mut linea = String::new();
                    let leidos = self.lector.read_line(&mut linea)?;
                    if leidos == 0 {
                        return Err(io::Error::new(
                            io::ErrorKind::UnexpectedEof,
                            "IncompleteRead: stream chunked cortado antes de 0",
                        ));
                    }
                    let limpia = linea.trim();
                    if limpia.is_empty() {
                        continue;
                    }
                    let hex = limpia.split(';').next().unwrap_or("").trim();
                    let tam = usize::from_str_radix(hex, 16).map_err(|_| {
                        io::Error::new(
                            io::ErrorKind::InvalidData,
                            format!("tamaño de chunk inválido: {hex}"),
                        )
                    })?;
                    if tam == 0 {
                        // Consumir posibles trailers hasta la línea vacía.
                        loop {
                            let mut trailer = String::new();
                            let n = self.lector.read_line(&mut trailer)?;
                            if n == 0 || trailer.trim_end_matches(['\r', '\n']).is_empty() {
                                break;
                            }
                        }
                        *terminado = true;
                        return Ok(0);
                    }
                    *restante_bloque = tam;
                }
                let max_leer = (*restante_bloque).min(destino.len());
                let n = self.lector.read(&mut destino[..max_leer])?;
                if n == 0 {
                    return Err(io::Error::new(
                        io::ErrorKind::UnexpectedEof,
                        "IncompleteRead: conexión cerrada dentro de un chunk",
                    ));
                }
                *restante_bloque -= n;
                if *restante_bloque == 0 {
                    // Consumir el \r\n que cierra el chunk.
                    let mut crlf = String::new();
                    let _ = self.lector.read_line(&mut crlf);
                }
                Ok(n)
            }
        }
    }

    /// Lee el cuerpo completo de la respuesta del gateway.
    pub(crate) fn leer_todo(mut self) -> io::Result<Vec<u8>> {
        let mut salida = Vec::new();
        let mut buf = [0_u8; 16_384];
        loop {
            let n = self.leer_trozo(&mut buf)?;
            if n == 0 {
                break;
            }
            salida.extend_from_slice(&buf[..n]);
        }
        Ok(salida)
    }
}
