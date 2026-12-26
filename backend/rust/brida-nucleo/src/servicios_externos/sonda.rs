//! Las sondas reales de `servicios_externos.py`: `_http` (GET a loopback sin proxy ni redirecciones,
//! con `http.client`) y `_unix` (conectar de verdad a un socket). Cada error se clasifica como su
//! `_fallo`: transporte caído, permiso o plazo agotado son `inaccesible`; lo demás, `sin_respuesta`.

use std::io::{self, BufRead as _, BufReader, Read as _, Write as _};
use std::net::{Ipv6Addr, TcpStream, ToSocketAddrs as _};
use std::os::unix::net::UnixStream;
use std::time::Duration;

use serde_json::{Map, Value};

use super::Salud;
use crate::json_py;
use crate::montajes::es_transporte;

/// `MAX_BYTES`: lo más que se lee del cuerpo.
const MAX_BYTES: usize = 4096;
/// Tope de una línea de la respuesta (`http.client._MAXLINE`).
const MAX_LINEA: usize = 65536;
/// Tope de cabeceras (`http.client._MAXHEADERS`).
const MAX_CABECERAS: usize = 100;
/// `LOOPBACK`.
const LOOPBACK: [&str; 3] = ["127.0.0.1", "localhost", "::1"];

/// El `_fallo` de un error de E/S.
fn fallo(error: &io::Error) -> Salud {
    let plazo = matches!(
        error.kind(),
        io::ErrorKind::PermissionDenied | io::ErrorKind::TimedOut | io::ErrorKind::WouldBlock
    );
    if plazo || es_transporte(error) {
        Salud::Inaccesible
    } else {
        Salud::SinRespuesta
    }
}

/// Las partes de `urllib.parse.urlsplit` que usa la sonda.
#[derive(Debug, PartialEq, Eq)]
pub(super) struct Url {
    esquema: String,
    /// `hostname`: sin corchetes y en minúsculas; `None` si está vacío.
    anfitrion: Option<String>,
    /// El texto del puerto, aún sin validar (`port` lo valida al leerlo).
    puerto: String,
    /// `(path or "/") + ("?" + query si hay query)`.
    destino: String,
}

/// `urlsplit(url)`, o `Err` donde el original lanza `ValueError`.
pub(super) fn partir(url: &str) -> Result<Url, ()> {
    let limpia: String = url
        .trim_start_matches(|c: char| c <= ' ')
        .chars()
        .filter(|c| !matches!(c, '\t' | '\r' | '\n'))
        .collect();
    let mut resto = limpia.as_str();
    let mut esquema = String::new();
    if let Some(i) = resto.find(':')
        && i > 0
        && resto.starts_with(|c: char| c.is_ascii_alphabetic())
        && resto[..i]
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || matches!(c, '+' | '-' | '.'))
    {
        esquema = resto[..i].to_ascii_lowercase();
        resto = &resto[i + 1..];
    }
    let mut red = "";
    if let Some(sin_barras) = resto.strip_prefix("//") {
        let fin = sin_barras.find(['/', '?', '#']).unwrap_or(sin_barras.len());
        red = &sin_barras[..fin];
        resto = &sin_barras[fin..];
        if red.contains('[') != red.contains(']') {
            return Err(());
        }
        if red.contains('[') {
            let entre = red
                .split_once('[')
                .map_or("", |(_, d)| d.split_once(']').map_or(d, |(h, _)| h));
            let futuro = entre.starts_with('v');
            if !futuro && entre.parse::<Ipv6Addr>().is_err() {
                return Err(());
            }
            if futuro && !ipv_futuro(entre) {
                return Err(());
            }
        }
    }
    let resto = resto.split_once('#').map_or(resto, |(r, _)| r);
    let (ruta, consulta) = resto.split_once('?').unwrap_or((resto, ""));
    let mut destino = if ruta.is_empty() { "/" } else { ruta }.to_owned();
    if !consulta.is_empty() {
        destino.push('?');
        destino.push_str(consulta);
    }
    let info = red.rsplit_once('@').map_or(red, |(_, h)| h);
    let (anfitrion, puerto) = if info.contains('[') {
        let tras = info.split_once('[').map_or("", |(_, d)| d);
        let (h, cola) = tras.split_once(']').unwrap_or((tras, ""));
        (h, cola.split_once(':').map_or("", |(_, p)| p))
    } else {
        info.split_once(':').unwrap_or((info, ""))
    };
    Ok(Url {
        esquema,
        anfitrion: (!anfitrion.is_empty()).then(|| anfitrion.to_lowercase()),
        puerto: puerto.to_owned(),
        destino,
    })
}

/// `_check_bracketed_host` para la forma `vX.algo` (`IPvFuture`).
fn ipv_futuro(texto: &str) -> bool {
    let Some((version, cola)) = texto.strip_prefix('v').and_then(|t| t.split_once('.')) else {
        return false;
    };
    !version.is_empty()
        && version.chars().all(|c| c.is_ascii_hexdigit())
        && !cola.is_empty()
        && cola
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || "-._~!$&'()*+,;=:".contains(c))
}

/// `partes.port`: `None` si no hay, `Err` si no es un entero ASCII en 0..=65535.
fn puerto(texto: &str) -> Result<Option<u16>, ()> {
    if texto.is_empty() {
        return Ok(None);
    }
    if !texto.chars().all(|c| c.is_ascii_digit()) {
        return Err(());
    }
    texto.parse::<u16>().map(Some).map_err(|_| ())
}

/// `_http(url, plazo)`; `Err` donde el original lanza algo que no captura (sale como `inaccesible`).
pub(super) fn http(url: &str, plazo: Duration) -> Result<Salud, ()> {
    let partes = partir(url)?;
    let Some(anfitrion) = partes
        .anfitrion
        .filter(|h| partes.esquema == "http" && LOOPBACK.contains(&h.as_str()))
    else {
        return Ok(Salud::SinRespuesta);
    };
    let numero = match puerto(&partes.puerto)? {
        Some(0) | None => 80,
        Some(p) => p,
    };
    // `http.client` rechaza el destino antes de conectar: con controles o espacios es `InvalidURL`
    // (una `HTTPException`, sin respuesta); fuera de ASCII, `UnicodeEncodeError`, que escapa.
    if partes.destino.chars().any(|c| c <= ' ' || c == '\x7f') {
        return Ok(Salud::SinRespuesta);
    }
    if !partes.destino.is_ascii() {
        return Err(());
    }
    Ok(
        match pedir(&anfitrion, numero, &partes.destino, plazo, MAX_BYTES) {
            Ok((estado, _)) if (200..300).contains(&estado) => Salud::Sano,
            Ok(_) | Err(Pedida::Protocolo) => Salud::SinRespuesta,
            Err(Pedida::Es(error)) => fallo(&error),
        },
    )
}

/// El objeto JSON de un GET a loopback con respuesta 2xx (`_get` de `comparativa_motores`), o
/// `None` si no lo hay: otro destino, otro estado, un error o un cuerpo que no es un objeto. Lee
/// como mucho `maximo` bytes; no sigue redirecciones ni sale de loopback.
pub(crate) fn objeto_json(url: &str, plazo: Duration, maximo: usize) -> Option<Map<String, Value>> {
    let partes = partir(url).ok()?;
    let anfitrion = partes
        .anfitrion
        .filter(|h| partes.esquema == "http" && LOOPBACK.contains(&h.as_str()))?;
    let numero = match puerto(&partes.puerto).ok()? {
        Some(0) | None => 80,
        Some(p) => p,
    };
    if !partes.destino.is_ascii() || partes.destino.chars().any(|c| c <= ' ' || c == '\x7f') {
        return None;
    }
    let (estado, cuerpo) = pedir(&anfitrion, numero, &partes.destino, plazo, maximo).ok()?;
    if !(200..300).contains(&estado) {
        return None;
    }
    let cuerpo = cuerpo.strip_prefix(b"\xef\xbb\xbf").unwrap_or(&cuerpo);
    match json_py::cargar(std::str::from_utf8(cuerpo).ok()?) {
        Ok(Some(Value::Object(objeto))) => Some(objeto),
        _ => None,
    }
}

/// Por qué no hubo respuesta: un error de E/S o una respuesta que no es HTTP (`HTTPException`).
enum Pedida {
    Es(io::Error),
    Protocolo,
}

impl From<io::Error> for Pedida {
    fn from(error: io::Error) -> Self {
        Self::Es(error)
    }
}

/// Conecta a la primera dirección que acepte, como `socket.create_connection`.
fn conectar(anfitrion: &str, puerto: u16, plazo: Duration) -> io::Result<TcpStream> {
    let mut ultimo = io::Error::new(io::ErrorKind::NotFound, "sin direcciones");
    for direccion in (anfitrion, puerto).to_socket_addrs()? {
        match TcpStream::connect_timeout(&direccion, plazo) {
            Ok(flujo) => return Ok(flujo),
            Err(error) => ultimo = error,
        }
    }
    Err(ultimo)
}

/// Una línea de la respuesta, con el tope de `http.client`.
fn linea(lector: &mut BufReader<TcpStream>) -> Result<String, Pedida> {
    let mut bytes = Vec::new();
    lector
        .by_ref()
        .take(u64::try_from(MAX_LINEA + 1).unwrap_or(u64::MAX))
        .read_until(b'\n', &mut bytes)?;
    if bytes.len() > MAX_LINEA {
        return Err(Pedida::Protocolo);
    }
    Ok(String::from_utf8_lossy(&bytes).into_owned())
}

/// El GET de `_http`: estado de la respuesta y hasta `maximo` bytes del cuerpo.
fn pedir(
    anfitrion: &str,
    puerto: u16,
    destino: &str,
    plazo: Duration,
    maximo: usize,
) -> Result<(u16, Vec<u8>), Pedida> {
    let flujo = conectar(anfitrion, puerto, plazo)?;
    flujo.set_read_timeout(Some(plazo))?;
    flujo.set_write_timeout(Some(plazo))?;
    let cabecera_host = match (anfitrion.contains(':'), puerto) {
        (true, 80) => format!("[{anfitrion}]"),
        (true, p) => format!("[{anfitrion}]:{p}"),
        (false, 80) => anfitrion.to_owned(),
        (false, p) => format!("{anfitrion}:{p}"),
    };
    (&flujo).write_all(
        format!(
            "GET {destino} HTTP/1.1\r\nHost: {cabecera_host}\r\nAccept-Encoding: identity\r\n\
             Connection: close\r\n\r\n"
        )
        .as_bytes(),
    )?;
    let mut lector = BufReader::new(flujo);
    loop {
        let (estado, cabeceras) = respuesta(&mut lector)?;
        if estado == 100 {
            continue;
        }
        let cuerpo = leer_cuerpo(&mut lector, estado, &cabeceras, maximo)?;
        return Ok((estado, cuerpo));
    }
}

/// Línea de estado y cabeceras (`HTTPResponse.begin`).
fn respuesta(lector: &mut BufReader<TcpStream>) -> Result<(u16, Vec<(String, String)>), Pedida> {
    let primera = linea(lector)?;
    let mut partes = primera.trim_end_matches(['\r', '\n']).splitn(3, ' ');
    let version = partes.next().unwrap_or_default();
    let codigo = partes.next().unwrap_or_default();
    if !version.starts_with("HTTP/") || codigo.len() != 3 {
        return Err(Pedida::Protocolo);
    }
    let estado: u16 = codigo.parse().map_err(|_| Pedida::Protocolo)?;
    if !(100..=999).contains(&estado) {
        return Err(Pedida::Protocolo);
    }
    let mut cabeceras = Vec::new();
    loop {
        let texto = linea(lector)?;
        if matches!(texto.as_str(), "\r\n" | "\n" | "") {
            break;
        }
        if cabeceras.len() >= MAX_CABECERAS {
            return Err(Pedida::Protocolo);
        }
        if let Some((nombre, valor)) = texto.split_once(':') {
            cabeceras.push((nombre.trim().to_ascii_lowercase(), valor.trim().to_owned()));
        }
    }
    Ok((estado, cabeceras))
}

/// `respuesta.read(maximo)`: con tamaño, lee lo que llegue (un cuerpo corto no es un error); solo
/// los errores de E/S cuentan.
fn leer_cuerpo(
    lector: &mut BufReader<TcpStream>,
    estado: u16,
    cabeceras: &[(String, String)],
    maximo: usize,
) -> Result<Vec<u8>, Pedida> {
    if matches!(estado, 204 | 304) || (100..200).contains(&estado) {
        return Ok(Vec::new());
    }
    let valor = |nombre: &str| {
        cabeceras
            .iter()
            .find(|(n, _)| n == nombre)
            .map(|(_, v)| v.as_str())
    };
    if valor("transfer-encoding").is_some_and(|v| v.eq_ignore_ascii_case("chunked")) {
        return leer_troceado(lector, maximo);
    }
    let esperado = valor("content-length").and_then(|v| v.parse::<usize>().ok());
    let quiero = esperado.map_or(maximo, |n| n.min(maximo));
    let mut cuerpo = Vec::with_capacity(quiero.min(MAX_BYTES));
    lector
        .by_ref()
        .take(u64::try_from(quiero).unwrap_or(u64::MAX))
        .read_to_end(&mut cuerpo)?;
    Ok(cuerpo)
}

/// Cuerpo troceado: lee trozos hasta `maximo`; un trozo mal formado es `IncompleteRead`.
fn leer_troceado(lector: &mut BufReader<TcpStream>, maximo: usize) -> Result<Vec<u8>, Pedida> {
    let mut cuerpo = Vec::new();
    while cuerpo.len() < maximo {
        let texto = linea(lector)?;
        let tamano = texto
            .split(';')
            .next()
            .map(str::trim)
            .and_then(|t| usize::from_str_radix(t, 16).ok())
            .ok_or(Pedida::Protocolo)?;
        if tamano == 0 {
            return Ok(cuerpo);
        }
        let quiero = tamano.min(maximo - cuerpo.len());
        let mut trozo = vec![0; quiero];
        lector.read_exact(&mut trozo).map_err(|error| {
            if error.kind() == io::ErrorKind::UnexpectedEof {
                Pedida::Protocolo
            } else {
                Pedida::Es(error)
            }
        })?;
        cuerpo.extend_from_slice(&trozo);
        if quiero == tamano {
            let mut fin = [0; 2];
            lector.read_exact(&mut fin).map_err(|_| Pedida::Protocolo)?;
        }
    }
    Ok(cuerpo)
}

/// `_unix(ruta, plazo)`: conectar de verdad; existir no es estar sano.
pub(super) fn unix(ruta: &str) -> Salud {
    match UnixStream::connect(ruta) {
        Ok(_) => Salud::Sano,
        Err(error) => fallo(&error),
    }
}

#[cfg(test)]
mod pruebas {
    use super::*;

    fn url(anfitrion: &str, puerto: &str, destino: &str) -> Url {
        Url {
            esquema: "http".to_owned(),
            anfitrion: Some(anfitrion.to_owned()),
            puerto: puerto.to_owned(),
            destino: destino.to_owned(),
        }
    }

    #[test]
    fn partir_como_urlsplit() {
        assert_eq!(
            partir("http://LOCALHOST:8/a?b#c"),
            Ok(url("localhost", "8", "/a?b"))
        );
        assert_eq!(partir("http://[::1]:8"), Ok(url("::1", "8", "/")));
        assert_eq!(
            partir("  http://u@127.0.0.1:/x"),
            Ok(url("127.0.0.1", "", "/x"))
        );
        assert_eq!(partir("http://[zz]/"), Err(()), "corchetes sin IPv6");
        assert_eq!(partir("http://[::1/"), Err(()), "corchete sin cerrar");
        assert_eq!(
            partir("http://[127.0.0.1]/"),
            Err(()),
            "IPv4 entre corchetes"
        );
        assert_eq!(puerto("x"), Err(()), "puerto no numérico");
        assert_eq!(puerto("99999"), Err(()), "puerto fuera de rango");
        assert_eq!(puerto(""), Ok(None), "sin puerto");
    }

    #[test]
    fn fuera_de_loopback_o_de_http_no_se_sondea() {
        let plazo = Duration::from_millis(200);
        assert_eq!(
            http("https://127.0.0.1:9/", plazo),
            Ok(Salud::SinRespuesta),
            "https"
        );
        assert_eq!(
            http("http://192.0.2.1:9/", plazo),
            Ok(Salud::SinRespuesta),
            "remoto"
        );
        assert_eq!(
            http("http://127.0.0.1:x/", plazo),
            Err(()),
            "puerto inválido"
        );
        assert_eq!(
            http("http://127.0.0.1:9/a b", plazo),
            Ok(Salud::SinRespuesta),
            "espacio en la ruta: InvalidURL"
        );
        assert_eq!(
            http("http://127.0.0.1:9/ñ", plazo),
            Err(()),
            "fuera de ASCII escapa"
        );
    }
}
