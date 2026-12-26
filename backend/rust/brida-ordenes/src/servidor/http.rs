//! El `BaseHTTPRequestHandler` de Python que comparten el motor simulado (`HTTP/1.0`) y el
//! `Handler` del gestor (`HTTP/1.1`): `handle` con sus conexiones persistentes, `parse_request`,
//! la lectura de cabeceras de `http.client` y `send_error`.
//!
//! Se respeta lo que el cliente ve: la línea de estado con el `protocol_version` del servidor, los
//! errores de análisis (`400`, `414`, `431`, `501` y `505`, siempre con línea de estado), las
//! peticiones `HTTP/0.9` (sin cabeceras), el `100 Continue` y cuándo se cierra la conexión. Las cabeceras `Server` y `Date`
//! no se comparan: `Server` nombra a Brida y no a Python.

use std::io::{BufRead, BufReader, ErrorKind, Read, Write as _};
use std::net::{Shutdown, SocketAddr, TcpListener, TcpStream};
use std::process::ExitCode;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::SystemTime;

use super::simulado::espacio_ascii;
use crate::py;

/// La línea más larga que lee `readline(65537)` sin dar el error.
pub(super) const LINEA_MAXIMA: usize = 65536;
/// `http.client._MAXHEADERS`.
const CABECERAS_MAXIMAS: usize = 100;
/// `default_request_version`: la de una petición sin versión.
const HTTP_09: &str = "HTTP/0.9";
/// `DEFAULT_ERROR_MESSAGE` de `http.server`, con `{codigo}`, `{mensaje}` y `{explicacion}`.
const PLANTILLA_ERROR: &str = "<!DOCTYPE HTML>\n<html lang=\"en\">\n    <head>\n        <meta charset=\"utf-8\">\n        <style type=\"text/css\">\n            :root {\n                color-scheme: light dark;\n            }\n        </style>\n        <title>Error response</title>\n    </head>\n    <body>\n        <h1>Error response</h1>\n        <p>Error code: {codigo}</p>\n        <p>Message: {mensaje}.</p>\n        <p>Error code explanation: {codigo} - {explicacion}.</p>\n    </body>\n</html>\n";

/// El `protocol_version` del servidor: con `HTTP/1.1` las conexiones pueden seguir abiertas.
#[derive(Clone, Copy, PartialEq, Eq)]
pub(super) enum Protocolo {
    Http10,
    Http11,
}

impl Protocolo {
    fn texto(self) -> &'static str {
        match self {
            Self::Http10 => "HTTP/1.0",
            Self::Http11 => "HTTP/1.1",
        }
    }
}

/// Una petición ya analizada: el comando, la ruta (con `//` reducido a `/`) y las cabeceras.
pub(super) struct Peticion {
    pub(super) comando: String,
    pub(super) ruta: String,
    cabeceras: Vec<(String, String)>,
}

impl Peticion {
    /// Todas las cabeceras, en su orden.
    pub(super) fn cabeceras(&self) -> &[(String, String)] {
        &self.cabeceras
    }

    /// `headers.get(nombre)`: el valor de la primera cabecera con ese nombre, sin distinguir
    /// mayúsculas.
    pub(super) fn cabecera(&self, nombre: &str) -> Option<&str> {
        self.cabeceras
            .iter()
            .find(|(n, _)| n.eq_ignore_ascii_case(nombre))
            .map(|(_, v)| v.as_str())
    }
}

/// El manejador lanzó: el original lo anota en stderr y cierra la conexión sin responder.
pub(super) struct Excepcion(pub(super) String);

/// Lo que el manejador responde a una petición.
pub(super) struct Respuesta<'a> {
    flujo: &'a TcpStream,
    protocolo: Protocolo,
    /// `request_version`: sin cabeceras si es `HTTP/0.9`.
    version: String,
    /// `command`: un `HEAD` no lleva cuerpo de error.
    comando: String,
    /// `close_connection`.
    cerrar: bool,
    /// Si ya salió algún byte de la respuesta: un fallo después ya no puede responder otra cosa.
    enviada: AtomicBool,
    /// `client_address`: la dirección del cliente al aceptar la conexión. Si se pidiera después, un
    /// cliente que ya colgó no la tendría.
    direccion: Option<SocketAddr>,
}

impl Respuesta<'_> {
    /// `send_response(codigo)`, `Content-Type` y `Content-Length`, y el cuerpo (`Handler._json`).
    pub(super) fn json(&mut self, codigo: u16, cuerpo: &[u8]) {
        let mut salida = self.cabeceras_base(codigo, None);
        if self.con_cabeceras() {
            let _ = write!(
                salida,
                "Content-Type: application/json\r\nContent-Length: {}\r\n\r\n",
                cuerpo.len()
            );
        }
        salida.extend_from_slice(cuerpo);
        self.enviada.store(true, Ordering::Relaxed);
        let _ = self.flujo.write_all(&salida);
    }

    /// `send_response(codigo)`, el `Content-Type` dado (en latin-1, tal cual), `Content-Length` y el
    /// cuerpo: lo que el proxy devuelve del backend.
    pub(super) fn enviar(&mut self, codigo: u16, tipo: &[u8], cuerpo: &[u8]) {
        let mut salida = self.cabeceras_base(codigo, None);
        if self.con_cabeceras() {
            salida.extend_from_slice(b"Content-Type: ");
            salida.extend_from_slice(tipo);
            let _ = write!(salida, "\r\nContent-Length: {}\r\n\r\n", cuerpo.len());
        }
        salida.extend_from_slice(cuerpo);
        self.enviada.store(true, Ordering::Relaxed);
        let _ = self.flujo.write_all(&salida);
    }

    /// `send_response(codigo)`, las cabeceras dadas (nombre y valor en latin-1, tal cual) y
    /// `end_headers`: el cuerpo va después, con [`Respuesta::escribir`].
    pub(super) fn comenzar(
        &mut self,
        codigo: u16,
        cabeceras: &[(Vec<u8>, Vec<u8>)],
    ) -> std::io::Result<()> {
        let mut salida = self.cabeceras_base(codigo, None);
        if self.con_cabeceras() {
            for (nombre, valor) in cabeceras {
                salida.extend_from_slice(nombre);
                salida.extend_from_slice(b": ");
                salida.extend_from_slice(valor);
                salida.extend_from_slice(b"\r\n");
            }
            salida.extend_from_slice(b"\r\n");
        }
        self.escribir(&salida)
    }

    /// `wfile.write(datos)` y `flush()`.
    pub(super) fn escribir(&self, datos: &[u8]) -> std::io::Result<()> {
        self.enviada.store(true, Ordering::Relaxed);
        let mut flujo = self.flujo;
        flujo.write_all(datos)?;
        flujo.flush()
    }

    /// Si ya se escribió algo de la respuesta (la cabecera o parte del cuerpo).
    pub(super) fn enviada(&self) -> bool {
        self.enviada.load(Ordering::Relaxed)
    }

    /// Cierra la conexión al acabar esta respuesta, aunque el cliente pidiera mantenerla: lo
    /// que no se haya leído del cuerpo no debe tomarse por la petición siguiente.
    pub(super) const fn cerrar_al_acabar(&mut self) {
        self.cerrar = true;
    }

    /// La conexión del cliente, para mirar si se fue sin leer de ella.
    pub(super) const fn cliente(&self) -> &TcpStream {
        self.flujo
    }

    /// `client_address`, tomada al aceptar la conexión.
    pub(super) const fn direccion(&self) -> Option<SocketAddr> {
        self.direccion
    }

    fn con_cabeceras(&self) -> bool {
        self.version != HTTP_09
    }

    /// `send_error(código, mensaje, explicación)`: siempre cierra la conexión.
    fn error(&mut self, codigo: u16, mensaje: Option<String>, explicacion: Option<&str>) {
        let (corto, largo) = textos(codigo);
        let mensaje = mensaje.unwrap_or_else(|| corto.to_owned());
        let html = PLANTILLA_ERROR
            .replace("{codigo}", &codigo.to_string())
            .replace("{explicacion}", &escapar_html(explicacion.unwrap_or(largo)))
            .replace("{mensaje}", &escapar_html(&mensaje));
        let mut salida = self.cabeceras_base(codigo, Some(&mensaje));
        if self.con_cabeceras() {
            let _ = write!(
                salida,
                "Connection: close\r\nContent-Type: text/html;charset=utf-8\r\nContent-Length: {}\r\n\r\n",
                html.len()
            );
        }
        self.cerrar = true;
        if self.comando != "HEAD" {
            salida.extend_from_slice(html.as_bytes());
        }
        self.enviada.store(true, Ordering::Relaxed);
        let _ = self.flujo.write_all(&salida);
    }

    /// La línea de estado (en latin-1, como el original) con `Server` y `Date`; nada en `HTTP/0.9`.
    fn cabeceras_base(&self, codigo: u16, mensaje: Option<&str>) -> Vec<u8> {
        if !self.con_cabeceras() {
            return Vec::new();
        }
        let mensaje = mensaje.unwrap_or_else(|| textos(codigo).0);
        let mut salida: Vec<u8> = format!("{} {codigo} ", self.protocolo.texto()).into_bytes();
        salida.extend(
            mensaje
                .chars()
                .filter_map(|c| u8::try_from(u32::from(c)).ok()),
        );
        let _ = write!(
            salida,
            "\r\nServer: brida-ordenes\r\nDate: {}\r\n",
            fecha_http(SystemTime::now())
        );
        salida
    }
}

/// `responses[código]`: el texto corto y la explicación (esta, solo en los errores que responde el
/// propio servidor). Los códigos que `http.HTTPStatus` no conoce van sin texto.
fn textos(codigo: u16) -> (&'static str, &'static str) {
    match codigo {
        200 => ("OK", "Request fulfilled, document follows"),
        400 => ("Bad Request", "Bad request syntax or unsupported method"),
        404 => ("Not Found", "Nothing matches the given URI"),
        414 => ("URI Too Long", "URI is too long"),
        431 => (
            "Request Header Fields Too Large",
            "The server is unwilling to process the request because its header fields are too large",
        ),
        501 => ("Not Implemented", "Server does not support this operation"),
        505 => ("HTTP Version Not Supported", "Cannot fulfill request"),
        _ => (frase(codigo), ""),
    }
}

/// La frase de `http.HTTPStatus` (Python 3.15) de los códigos que no tienen explicación propia.
fn frase(codigo: u16) -> &'static str {
    match codigo {
        100 => "Continue",
        101 => "Switching Protocols",
        102 => "Processing",
        103 => "Early Hints",
        201 => "Created",
        202 => "Accepted",
        203 => "Non-Authoritative Information",
        204 => "No Content",
        205 => "Reset Content",
        206 => "Partial Content",
        207 => "Multi-Status",
        208 => "Already Reported",
        226 => "IM Used",
        300 => "Multiple Choices",
        301 => "Moved Permanently",
        302 => "Found",
        303 => "See Other",
        304 => "Not Modified",
        305 => "Use Proxy",
        307 => "Temporary Redirect",
        308 => "Permanent Redirect",
        401 => "Unauthorized",
        402 => "Payment Required",
        403 => "Forbidden",
        405 => "Method Not Allowed",
        406 => "Not Acceptable",
        407 => "Proxy Authentication Required",
        408 => "Request Timeout",
        409 => "Conflict",
        410 => "Gone",
        411 => "Length Required",
        412 => "Precondition Failed",
        413 => "Content Too Large",
        415 => "Unsupported Media Type",
        416 => "Range Not Satisfiable",
        417 => "Expectation Failed",
        418 => "I'm a Teapot",
        421 => "Misdirected Request",
        422 => "Unprocessable Content",
        423 => "Locked",
        424 => "Failed Dependency",
        425 => "Too Early",
        426 => "Upgrade Required",
        428 => "Precondition Required",
        429 => "Too Many Requests",
        451 => "Unavailable For Legal Reasons",
        500 => "Internal Server Error",
        502 => "Bad Gateway",
        503 => "Service Unavailable",
        504 => "Gateway Timeout",
        506 => "Variant Also Negotiates",
        507 => "Insufficient Storage",
        508 => "Loop Detected",
        510 => "Not Extended",
        511 => "Network Authentication Required",
        _ => "",
    }
}

/// Lo que responde un manejador por cada petición bien formada de un método que conoce. Recibe la
/// conexión para leer el cuerpo (`rfile`): lo que no lea se lee como la petición siguiente.
pub(super) type Manejador<'m> =
    dyn Fn(&Peticion, &mut dyn BufRead, &mut Respuesta<'_>) -> Result<(), Excepcion> + 'm;

/// La conexión del cliente como `rfile`: recuerda si una lectura falló (venció el plazo o se rompió
/// la conexión), lo que el original no responde: cierra la conexión.
struct Entrada<'a> {
    flujo: &'a TcpStream,
    fallo: Option<ErrorKind>,
}

impl Read for Entrada<'_> {
    fn read(&mut self, datos: &mut [u8]) -> std::io::Result<usize> {
        // Como el `SocketIO` de Python: tras vencer un plazo, esta conexión ya no se lee más.
        if let Some(plazo @ (ErrorKind::TimedOut | ErrorKind::WouldBlock)) = self.fallo {
            return Err(plazo.into());
        }
        let mut flujo = self.flujo;
        flujo.read(datos).inspect_err(|error| {
            if error.kind() != ErrorKind::Interrupted {
                self.fallo = Some(error.kind());
            }
        })
    }
}

/// Las excepciones que el servidor del gestor no anota (`handle_error`): el plazo vencido y los
/// cierres del cliente.
fn callada(fallo: Option<ErrorKind>) -> bool {
    fallo.is_some_and(|tipo| {
        matches!(
            tipo,
            ErrorKind::TimedOut
                | ErrorKind::WouldBlock
                | ErrorKind::BrokenPipe
                | ErrorKind::ConnectionReset
                | ErrorKind::ConnectionAborted
        )
    })
}

/// `handle`: atiende peticiones por la misma conexión mientras no haya que cerrarla, y al final
/// cierra la escritura (`shutdown_request`). `metodos` son los `do_<MÉTODO>` del manejador; los
/// demás responden `501`. Si una lectura falla, la conexión se cierra sin responder.
pub(super) fn conexion(
    flujo: &TcpStream,
    protocolo: Protocolo,
    metodos: &[&str],
    manejar: &Manejador<'_>,
) {
    let mut lector = BufReader::new(Entrada { flujo, fallo: None });
    let direccion = flujo.peer_addr().ok();
    loop {
        let mut respuesta = Respuesta {
            flujo,
            protocolo,
            version: HTTP_09.to_owned(),
            comando: String::new(),
            cerrar: true,
            enviada: AtomicBool::new(false),
            direccion,
        };
        let Some(peticion) = una_peticion(&mut lector, &mut respuesta) else {
            if respuesta.cerrar {
                break;
            }
            continue;
        };
        if !metodos.contains(&peticion.comando.as_str()) {
            let mensaje = format!("Unsupported method ({})", py::repr(&peticion.comando));
            respuesta.error(501, Some(mensaje), None);
        } else if let Err(Excepcion(motivo)) = manejar(&peticion, &mut lector, &mut respuesta) {
            if !callada(lector.get_ref().fallo) {
                let _ = writeln!(
                    std::io::stderr().lock(),
                    "mcode-servidor: excepción al atender {} {}: {motivo}",
                    peticion.comando,
                    peticion.ruta
                );
            }
            break;
        }
        if respuesta.cerrar {
            break;
        }
    }
    let _ = flujo.shutdown(Shutdown::Write);
}

/// `handle_one_request` hasta el manejador: la petición, o `None` si no la hay o ya se respondió
/// con un error.
fn una_peticion(
    lector: &mut BufReader<Entrada<'_>>,
    respuesta: &mut Respuesta<'_>,
) -> Option<Peticion> {
    let linea = leer_linea(lector);
    if lector.get_ref().fallo.is_some() {
        return None;
    }
    if linea.len() > LINEA_MAXIMA {
        respuesta.version.clear();
        respuesta.error(414, None, None);
        return None;
    }
    if linea.is_empty() {
        return None;
    }
    analizar(&linea, lector, respuesta)
}

/// `parse_request`: la petición, o `None` si ya respondió con un error (o no hay petición).
fn analizar(
    linea: &[u8],
    lector: &mut BufReader<Entrada<'_>>,
    respuesta: &mut Respuesta<'_>,
) -> Option<Peticion> {
    let texto: String = linea.iter().map(|&b| char::from(b)).collect();
    let texto = texto.trim_end_matches(['\r', '\n']);
    let palabras: Vec<&str> = texto
        .split(|c| espacio_ascii(c) || c == '\u{85}' || c == '\u{a0}')
        .filter(|p| !p.is_empty())
        .collect();
    let ultima = *palabras.last()?;
    if palabras.len() >= 3 {
        let Some((numero, base)) = version_http(ultima) else {
            let mensaje = format!("Bad request version ({})", py::repr(ultima));
            respuesta.version.clear();
            respuesta.error(400, Some(mensaje), None);
            return None;
        };
        ultima.clone_into(&mut respuesta.version);
        if numero >= (1, 1) && respuesta.protocolo == Protocolo::Http11 {
            respuesta.cerrar = false;
        }
        if numero.0 >= 2 {
            let mensaje = format!("Invalid HTTP version ({base})");
            respuesta.error(505, Some(mensaje), None);
            return None;
        }
    }
    if !(2..=3).contains(&palabras.len()) {
        let mensaje = format!("Bad request syntax ({})", py::repr(texto));
        respuesta.version.clear();
        respuesta.error(400, Some(mensaje), None);
        return None;
    }
    let comando = palabras[0];
    if palabras.len() == 2 {
        respuesta.cerrar = true;
        if comando != "GET" {
            let mensaje = format!("Bad HTTP/0.9 request type ({})", py::repr(comando));
            respuesta.version.clear();
            respuesta.error(400, Some(mensaje), None);
            return None;
        }
    }
    comando.clone_into(&mut respuesta.comando);
    let ruta = match palabras[1] {
        r if r.starts_with("//") => format!("/{}", r.trim_start_matches('/')),
        r => r.to_owned(),
    };
    // Una petición sin versión (`HTTP/0.9`) no lleva cabeceras: no se espera a leerlas.
    let cabeceras = if palabras.len() == 2 {
        Ok(Vec::new())
    } else {
        leer_cabeceras(lector)
    };
    if lector.get_ref().fallo.is_some() {
        respuesta.cerrar = true;
        return None;
    }
    let cabeceras = match cabeceras {
        Ok(cabeceras) => cabeceras,
        Err((mensaje, explicacion)) => {
            respuesta.error(431, Some(mensaje.into()), Some(explicacion));
            return None;
        }
    };
    let peticion = Peticion {
        comando: comando.to_owned(),
        ruta,
        cabeceras,
    };
    conexion_y_expect(&peticion, respuesta);
    Some(peticion)
}

/// Lo que `parse_request` hace con `Connection` y `Expect`.
fn conexion_y_expect(peticion: &Peticion, respuesta: &mut Respuesta<'_>) {
    let es_11 = respuesta.protocolo == Protocolo::Http11;
    let conexion = peticion.cabecera("Connection").unwrap_or("");
    if conexion.eq_ignore_ascii_case("close") {
        respuesta.cerrar = true;
    } else if conexion.eq_ignore_ascii_case("keep-alive") && es_11 {
        respuesta.cerrar = false;
    }
    let espera = peticion.cabecera("Expect").unwrap_or("");
    if espera.eq_ignore_ascii_case("100-continue")
        && es_11
        && respuesta.version.as_str() >= "HTTP/1.1"
    {
        // `send_response_only(100)` y `end_headers`: sin `Server` ni `Date`.
        let _ = respuesta.flujo.write_all(b"HTTP/1.1 100 Continue\r\n\r\n");
    }
}

/// La versión de `HTTP/<mayor>.<menor>` y el texto tras la barra, o `None` si no se lee.
fn version_http(version: &str) -> Option<((u64, u64), &str)> {
    let base = version.strip_prefix("HTTP/")?;
    let partes: Vec<&str> = base.split('.').collect();
    let [mayor, menor] = partes.as_slice() else {
        return None;
    };
    let cifras = |p: &str| !p.is_empty() && p.len() <= 10 && p.bytes().all(|b| b.is_ascii_digit());
    (cifras(mayor) && cifras(menor)).then_some(())?;
    Some(((mayor.parse().ok()?, menor.parse().ok()?), base))
}

/// `readline(65537)`: hasta el salto de línea incluido, el final o un byte más del máximo.
pub(super) fn leer_linea(lector: &mut impl BufRead) -> Vec<u8> {
    let mut linea = Vec::new();
    let _ = std::io::Read::take(&mut *lector, 65537).read_until(b'\n', &mut linea);
    linea
}

/// `http.client.parse_headers`: las líneas hasta la vacía (`_read_headers`) y lo que lee de ellas
/// el analizador de `email`. El mensaje y la explicación del `431` si no se leen.
pub(super) fn leer_cabeceras(
    lector: &mut impl BufRead,
) -> Result<Vec<(String, String)>, (&'static str, &'static str)> {
    let mut bloque = String::new();
    let mut leidas = 0;
    loop {
        let linea = leer_linea(lector);
        if linea.len() > LINEA_MAXIMA {
            return Err((
                "Line too long",
                "got more than 65536 bytes when reading header line",
            ));
        }
        leidas += 1;
        if leidas > CABECERAS_MAXIMAS {
            return Err(("Too many headers", "got more than 100 headers"));
        }
        bloque.extend(linea.iter().map(|&b| char::from(b)));
        if matches!(linea.as_slice(), b"\r\n" | b"\n" | b"") {
            return Ok(cabeceras_email(&bloque));
        }
    }
}

/// Las líneas de `texto` con su fin, cortadas en `\r\n`, `\r` o `\n` (`NLCRE_crack`).
fn lineas_con_fin(texto: &str) -> Vec<&str> {
    let mut lineas = Vec::new();
    let mut inicio = 0;
    let bytes = texto.as_bytes();
    let mut i = 0;
    while i < bytes.len() {
        let fin = match bytes[i] {
            b'\r' if bytes.get(i + 1) == Some(&b'\n') => i + 2,
            b'\r' | b'\n' => i + 1,
            _ => {
                i += 1;
                continue;
            }
        };
        lineas.push(&texto[inicio..fin]);
        inicio = fin;
        i = fin;
    }
    if inicio < texto.len() {
        lineas.push(&texto[inicio..]);
    }
    lineas
}

/// `headerRE` de `email.feedparser`: `From `, un nombre de caracteres imprimibles sin `:` seguido
/// de `:`, o un espacio o tabulador al principio.
fn parece_cabecera(linea: &str) -> bool {
    if linea.starts_with("From ") || linea.starts_with([' ', '\t']) {
        return true;
    }
    let nombre = linea
        .find(|c: char| !matches!(c, '\x21'..='\x39' | '\x3b'..='\x7e'))
        .map_or(linea, |fin| &linea[..fin]);
    linea[nombre.len()..].starts_with(':')
}

/// `FeedParser` con la política `compat32` sobre el bloque de cabeceras: las líneas que parecen
/// cabeceras hasta la primera que no, con las continuaciones pegadas, sin la línea `From ` y sin
/// las de nombre vacío. El valor va sin los espacios ni saltos de delante ni el salto final.
fn cabeceras_email(texto: &str) -> Vec<(String, String)> {
    let lineas: Vec<&str> = lineas_con_fin(texto)
        .into_iter()
        .take_while(|l| parece_cabecera(l))
        .collect();
    let mut cabeceras: Vec<(String, String)> = Vec::new();
    let mut actual: Option<(String, String)> = None;
    for linea in lineas {
        if linea.starts_with([' ', '\t']) {
            if let Some((_, valor)) = actual.as_mut() {
                valor.push_str(linea);
            }
            continue;
        }
        cabeceras.extend(actual.take());
        if linea.starts_with("From ") {
            // La primera es el sobre (`set_unixfrom`), la última vuelve a la entrada y las demás
            // son un defecto: ninguna es una cabecera.
            continue;
        }
        match linea.split_once(':') {
            Some((nombre, valor)) if !nombre.is_empty() => {
                actual = Some((nombre.to_owned(), valor.to_owned()));
            }
            _ => {}
        }
    }
    cabeceras.extend(actual);
    for (_, valor) in &mut cabeceras {
        *valor = valor
            .trim_start_matches([' ', '\t', '\r', '\n'])
            .trim_end_matches(['\r', '\n'])
            .to_owned();
    }
    cabeceras
}

/// `serve_forever` con un hilo por conexión hasta el `SIGTERM`, que sale con 0.
pub(super) fn escuchar(
    oyente: TcpListener,
    atender: impl Fn(&TcpStream) + Send + Sync + 'static,
) -> ExitCode {
    let Some(senales) = Senales::bloquear(&[libc::SIGTERM]) else {
        return ExitCode::FAILURE;
    };
    servir(oyente, atender);
    senales.esperar();
    ExitCode::SUCCESS
}

/// Las señales de parada bloqueadas en el hilo que llama y en los que cree después, para esperarlas
/// con `sigwait`: los hilos se crean siempre tras [`Senales::bloquear`], o la señal los mataría.
pub(super) struct Senales(libc::sigset_t);

impl Senales {
    /// Bloquea `senales`; `None` si no pudo.
    pub(super) fn bloquear(senales: &[libc::c_int]) -> Option<Self> {
        // En macOS `sigset_t` es una máscara de bits: 0 es el conjunto vacío.
        let mut conjunto: libc::sigset_t = 0;
        for senal in senales {
            // SAFETY: `conjunto` es un `sigset_t` válido y propio, y `senal` una señal constante.
            unsafe { libc::sigaddset(&raw mut conjunto, *senal) };
        }
        // SAFETY: bloquea esas señales en este hilo (y en los que cree) con una máscara válida.
        let codigo = unsafe {
            libc::pthread_sigmask(libc::SIG_BLOCK, &raw const conjunto, std::ptr::null_mut())
        };
        if codigo != 0 {
            return None;
        }
        // Una señal ignorada se descarta al generarse y `sigwait` nunca la vería: un trabajo en
        // segundo plano de la shell hereda `SIGINT` ignorada. El original instala su manejador, que
        // también deja de ignorarla; ya bloqueada, la acción por defecto no llega a ejecutarse.
        for senal in senales {
            // SAFETY: restaura la acción por defecto de una señal válida que ya está bloqueada.
            if unsafe { libc::signal(*senal, libc::SIG_DFL) } == libc::SIG_ERR {
                return None;
            }
        }
        Some(Self(conjunto))
    }

    /// Espera hasta que llegue una de las señales y la devuelve.
    pub(super) fn esperar(&self) -> libc::c_int {
        let mut recibida = 0;
        // SAFETY: espera las señales bloqueadas con punteros a variables propias.
        while unsafe { libc::sigwait(&raw const self.0, &raw mut recibida) } != 0 {}
        recibida
    }
}

/// Acepta conexiones en otro hilo y atiende cada una en el suyo.
fn servir(oyente: TcpListener, atender: impl Fn(&TcpStream) + Send + Sync + 'static) {
    let atender = Arc::new(atender);
    std::thread::spawn(move || {
        loop {
            if let Ok((flujo, _)) = oyente.accept() {
                let atender = Arc::clone(&atender);
                std::thread::spawn(move || atender(&flujo));
            }
        }
    });
}

/// `html.escape(texto, quote=False)`.
fn escapar_html(texto: &str) -> String {
    texto
        .replace('&', "&amp;")
        .replace('<', "&lt;")
        .replace('>', "&gt;")
}

/// `email.utils.formatdate(usegmt=True)`.
fn fecha_http(ahora: SystemTime) -> String {
    jiff::Timestamp::try_from(ahora)
        .unwrap_or(jiff::Timestamp::UNIX_EPOCH)
        .strftime("%a, %d %b %Y %H:%M:%S GMT")
        .to_string()
}

#[cfg(test)]
mod pruebas {
    use super::*;
    use std::time::{Duration, UNIX_EPOCH};

    #[test]
    fn fecha_como_python() {
        let fecha = UNIX_EPOCH + Duration::from_mins(29_953_950);
        assert_eq!(fecha_http(fecha), "Mon, 14 Dec 2026 08:30:00 GMT");
        assert_eq!(fecha_http(UNIX_EPOCH), "Thu, 01 Jan 1970 00:00:00 GMT");
    }

    #[test]
    fn cabeceras_como_email() {
        let leidas = cabeceras_email(
            "From x\r\nHost: a\r\nConnection:  close \r\n\tdos\r\n: vacio\r\nX:y\rZ: w\r\nY:\r\n 2\r\n\r\n",
        );
        let esperadas = [
            ("Host", "a"),
            ("Connection", "close \r\n\tdos"),
            ("X", "y"),
            ("Z", "w"),
            ("Y", "2"),
        ];
        let leidas: Vec<(&str, &str)> = leidas
            .iter()
            .map(|(n, v)| (n.as_str(), v.as_str()))
            .collect();
        assert_eq!(leidas, esperadas, "cabeceras leídas");
        let cortadas = cabeceras_email("A: 1\r\nsin dos puntos\r\nB: 2\r\n\r\n");
        assert_eq!(
            cortadas.len(),
            1,
            "se para en la primera que no es cabecera"
        );
    }

    /// Quien se calla a mitad del cuerpo y vuelve después no retiene su hilo otra vez al descartarlo.
    #[test]
    fn tras_vencer_un_plazo_no_se_lee_mas() {
        let oyente = TcpListener::bind(("127.0.0.1", 0)).expect("enlazar");
        let direccion = oyente.local_addr().expect("dirección");
        let mut cliente = TcpStream::connect(direccion).expect("conectar");
        let (flujo, _) = oyente.accept().expect("aceptar");
        flujo
            .set_read_timeout(Some(Duration::from_millis(50)))
            .expect("plazo");
        let mut entrada = Entrada {
            flujo: &flujo,
            fallo: None,
        };
        let mut datos = [0; 4];
        assert!(entrada.read(&mut datos).is_err(), "vence el plazo");
        cliente.write_all(b"tarde").expect("escribir");
        assert!(entrada.read(&mut datos).is_err(), "ya no se lee");
    }

    /// Lo que responde una conexión a `peticiones` (un `GET` que da `{}`), sin `Server` ni `Date`.
    fn respuesta(protocolo: Protocolo, peticiones: &[u8]) -> String {
        let oyente = TcpListener::bind(("127.0.0.1", 0)).expect("enlazar");
        let direccion = oyente.local_addr().expect("dirección");
        let hilo = std::thread::spawn(move || {
            let (flujo, _) = oyente.accept().expect("aceptar");
            conexion(&flujo, protocolo, &["GET"], &|_, _, r| {
                r.json(200, b"{}");
                Ok(())
            });
        });
        let mut cliente = TcpStream::connect(direccion).expect("conectar");
        cliente.write_all(peticiones).expect("escribir");
        let _ = cliente.shutdown(Shutdown::Write);
        let mut bytes = Vec::new();
        cliente.read_to_end(&mut bytes).expect("leer");
        hilo.join().expect("hilo");
        String::from_utf8_lossy(&bytes)
            .split("\r\n")
            .filter(|l| !l.starts_with("Server: ") && !l.starts_with("Date: "))
            .collect::<Vec<_>>()
            .join("\r\n")
    }

    #[test]
    fn get_y_errores_como_base_http() {
        let get = "Content-Type: application/json\r\nContent-Length: 2\r\n\r\n{}";
        assert_eq!(
            respuesta(
                Protocolo::Http10,
                b"GET /health HTTP/1.1\r\nHost: x\r\n\r\n"
            ),
            format!("HTTP/1.0 200 OK\r\n{get}")
        );
        assert_eq!(respuesta(Protocolo::Http10, b"GET /\r\n\r\n"), "{}");
        let post = respuesta(Protocolo::Http10, b"POST /v1 HTTP/1.0\r\n\r\n");
        assert!(
            post.starts_with("HTTP/1.0 501 Unsupported method ('POST')\r\nConnection: close\r\n"),
            "{post}"
        );
        let head = respuesta(Protocolo::Http10, b"HEAD / HTTP/1.0\r\n\r\n");
        assert!(head.ends_with("\r\n\r\n"), "{head}");
        let version = respuesta(Protocolo::Http10, b"GET / HTTP/x\r\n\r\n");
        assert!(
            version.starts_with("HTTP/1.0 400 Bad request version ('HTTP/x')\r\n"),
            "{version}"
        );
        let muchas = format!("GET / HTTP/1.0\r\n{}\r\n", "A: b\r\n".repeat(100));
        let muchas = respuesta(Protocolo::Http10, muchas.as_bytes());
        assert!(
            muchas.starts_with("HTTP/1.0 431 Too many headers"),
            "{muchas}"
        );
        assert_eq!(respuesta(Protocolo::Http10, b""), "");
    }

    #[test]
    fn http11_mantiene_la_conexion() {
        let dos = respuesta(
            Protocolo::Http11,
            b"GET /a HTTP/1.1\r\n\r\nGET /b HTTP/1.1\r\nConnection: close\r\n\r\nGET /c HTTP/1.1\r\n\r\n",
        );
        assert_eq!(dos.matches("HTTP/1.1 200 OK").count(), 2, "{dos}");
        let diez = respuesta(
            Protocolo::Http11,
            b"GET / HTTP/1.0\r\n\r\nGET / HTTP/1.0\r\n\r\n",
        );
        assert_eq!(diez.matches("200 OK").count(), 1, "HTTP/1.0 cierra: {diez}");
        let viva = respuesta(
            Protocolo::Http11,
            b"GET / HTTP/1.0\r\nConnection: keep-alive\r\n\r\nGET / HTTP/1.0\r\n\r\n",
        );
        assert_eq!(viva.matches("200 OK").count(), 2, "{viva}");
        let continua = respuesta(
            Protocolo::Http11,
            b"GET / HTTP/1.1\r\nExpect: 100-continue\r\nConnection: close\r\n\r\n",
        );
        assert!(
            continua.starts_with("HTTP/1.1 100 Continue\r\n\r\nHTTP/1.1 200 OK"),
            "{continua}"
        );
    }
}
