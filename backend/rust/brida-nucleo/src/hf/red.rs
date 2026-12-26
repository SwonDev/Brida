//! El cliente HTTP de `hf.py` (`abrir`, `json_get`, `leer_limitado`) para lo que lee el cálculo de
//! recomendaciones: la clave solo en la cabecera y solo hacia el Hub, redirecciones a mano (solo a
//! hosts públicos y sin la clave si cambia el host) y reintentos acotados de 429, 5xx y red.
//!
//! Un fallo de red agotados los reintentos es `ErrorRed` ([`ErrorHf::Red`]), cuyo texto lleva el
//! motivo del sistema que solo el original reproduce: se deriva salvo que el llamante lo capture. También se deriva con un proxy configurado y con un
//! espejo de Hugging Face distinto del Hub.
//!
//! **Direcciones comprobadas al conectar.** Un nombre que no resuelve no es público (falla cerrado), y la conexión usa las direcciones que ya se han
//! comprobado: [`ResolvedorPublico`] resuelve cada nombre, rechaza la conexión si alguna dirección no es global y entrega a `ureq` solo esas. Sin él,
//! entre la comprobación de una redirección y la conexión el DNS podría cambiar la respuesta a 127.0.0.1 o 10.x (DNS rebinding). El original mira la
//! dirección del par al conectar (`hf._comprobar_par`); los dos lo tratan como un fallo de red.
//!
//! **Doble de las pruebas.** Con una prueba aislada (`GESTOR_PRUEBA` válido), la variable
//! [`VARIABLE_DOBLE`] sustituye el Hub por un servidor local, igual que las pruebas del original
//! parchean `hf.HOST`. Solo se acepta `http(s)://127.0.0.1[:puerto]` o `http(s)://[::1][:puerto]`;
//! cualquier otro valor, o la variable fuera de una prueba, se ignora.

use std::io::Read as _;
use std::net::{IpAddr, SocketAddr, ToSocketAddrs as _};
use std::sync::LazyLock;
use std::time::{Duration, Instant};

use regex::Regex;
use serde_json::Value;

use super::{EXCESIVA, ErrorHf};
use crate::RutasBrida;
use crate::estado::Fallo;
use crate::json_py;

/// `HOST`.
pub const HOST: &str = "https://huggingface.co";
/// `USER_AGENT`.
pub const USER_AGENT: &str = "gestor-modelos/2";
/// La variable con la que una prueba aislada pone su servidor local en el lugar del Hub.
pub const VARIABLE_DOBLE: &str = "BRIDA_PRUEBA_HF_HOST";
/// `TOPE_RETRY_AFTER`.
const TOPE_RETRY_AFTER: f64 = 60.0;
/// `REINTENTOS`.
const REINTENTOS: u32 = 2;
/// `max_redirections` de `urllib`.
const MAX_REDIRECCIONES: usize = 10;
/// `max_repeats` de `urllib`.
const MAX_REPETICIONES: usize = 4;
/// `explorar.REINTENTOS`: intentos de más del cliente de la búsqueda, entre todas las causas.
const REINTENTOS_BUSQUEDA: u32 = 2;
/// `explorar.CODIGOS_REINTENTO`.
const CODIGOS_BUSQUEDA: [u16; 5] = [429, 500, 502, 503, 504];
/// `explorar.MAX_SALTOS`: redirecciones de una consulta, entre todos sus intentos.
const SALTOS_BUSQUEDA: usize = 5;
/// `explorar.TIEMPO_POR_LLAMADA_S`.
const POR_LLAMADA: Duration = Duration::from_secs(10);
/// Los hosts que reciben la clave (`_HOSTS_HF | _HOSTS_CIVITAI`).
const HOSTS_CLAVE: [&str; 5] = [
    "huggingface.co",
    "www.huggingface.co",
    "hf.co",
    "civitai.com",
    "www.civitai.com",
];

/// `host_doble(rutas)`: el servidor local de la prueba, normalizado sin `/` final, o `None`.
#[must_use]
pub fn host_doble(rutas: &RutasBrida) -> Option<String> {
    rutas.prueba()?;
    let valor = rutas.entorno().var(VARIABLE_DOBLE)?;
    let valor = valor.strip_suffix('/').unwrap_or(valor);
    let (esquema, resto) = valor.split_once("://")?;
    if esquema != "http" && esquema != "https" {
        return None;
    }
    let (host, puerto) = resto
        .strip_prefix("[::1]")
        .map(|p| ("[::1]", p))
        .or_else(|| resto.strip_prefix("127.0.0.1").map(|p| ("127.0.0.1", p)))?;
    if !puerto.is_empty() {
        let cifras = puerto.strip_prefix(':')?;
        let numero: u16 = cifras.parse().ok()?;
        if numero == 0 || !cifras.bytes().all(|b| b.is_ascii_digit()) || cifras.starts_with('0') {
            return None;
        }
    }
    Some(format!("{esquema}://{host}{puerto}"))
}

/// Si una dirección es global (`ipaddress.is_global`): `Some(false)` si seguro que no, `None` si
/// la versión de Python podría decidir distinto (multidifusión, prefijos especiales).
fn ip_global(ip: IpAddr) -> Option<bool> {
    match ip {
        IpAddr::V4(v4) => {
            let [a, b, c, _] = v4.octets();
            let privada = a == 0
                || a == 10
                || a == 127
                || (a == 100 && (64..128).contains(&b))
                || (a == 169 && b == 254)
                || (a == 172 && (16..32).contains(&b))
                || (a == 192 && b == 168)
                || (a == 198 && (18..20).contains(&b))
                || (a == 192 && b == 0 && c == 2)
                || (a == 198 && b == 51 && c == 100)
                || (a == 203 && b == 0 && c == 113)
                || a >= 240;
            if privada {
                Some(false)
            } else if (a == 192 && b == 0 && c == 0) || (224..240).contains(&a) {
                None
            } else {
                Some(true)
            }
        }
        IpAddr::V6(v6) => {
            let s = v6.segments();
            let primero = s.first().copied().unwrap_or_default();
            if v6.is_loopback()
                || v6.is_unspecified()
                || (primero & 0xfe00) == 0xfc00
                || (primero & 0xffc0) == 0xfe80
                || (primero == 0x2001 && s.get(1) == Some(&0x0db8))
            {
                Some(false)
            } else if (primero & 0xe000) == 0x2000 && primero != 0x2001 && primero != 0x2002 {
                Some(true)
            } else {
                None
            }
        }
    }
}

/// Cómo se resuelve un nombre: `None` si no resuelve. Las pruebas inyectan uno propio.
pub type Buscar = fn(&str) -> Option<Vec<IpAddr>>;

/// Las direcciones de `host` según el sistema, o `None` si no resuelve.
fn buscar_sistema(host: &str) -> Option<Vec<IpAddr>> {
    (host, 0)
        .to_socket_addrs()
        .ok()
        .map(|d| d.map(|a| a.ip()).collect())
}

/// `host_publico(host)`: una IP global o un nombre que resuelve y cuyas direcciones son todas
/// globales. Un nombre que no resuelve, o sin direcciones, no es público (falla cerrado).
fn host_publico(host: &str, buscar: Option<Buscar>) -> Result<bool, ErrorHf> {
    let host = host.to_lowercase();
    let host = host.trim_end_matches('.');
    if host.is_empty() {
        return Ok(false);
    }
    if let Ok(ip) = host.parse::<IpAddr>() {
        return ip_global(ip).ok_or(ErrorHf::Original);
    }
    if !host.is_ascii() || host.contains('%') {
        return Err(ErrorHf::Original);
    }
    let Some(direcciones) = buscar.unwrap_or(buscar_sistema)(host) else {
        return Ok(false);
    };
    for ip in &direcciones {
        match ip_global(*ip) {
            Some(true) => {}
            Some(false) => return Ok(false),
            None => return Err(ErrorHf::Original),
        }
    }
    Ok(!direcciones.is_empty())
}

/// El resolvedor de `ureq` del cliente: un literal IP pasa tal cual (no se vuelve a resolver y ya
/// lo decidió quien lo admitió); un nombre se resuelve una sola vez y, si alguna de sus
/// direcciones no es claramente global, la conexión se rechaza con un error de red. `ureq` conecta
/// exactamente a las direcciones devueltas, así que no hay una segunda resolución que pueda cambiar.
#[derive(Debug)]
pub struct ResolvedorPublico {
    buscar: Option<Buscar>,
}

impl ureq::unversioned::resolver::Resolver for ResolvedorPublico {
    fn resolve(
        &self,
        uri: &ureq::http::Uri,
        config: &ureq::config::Config,
        timeout: ureq::unversioned::transport::NextTimeout,
    ) -> Result<ureq::unversioned::resolver::ResolvedSocketAddrs, ureq::Error> {
        let sistema = ureq::unversioned::resolver::DefaultResolver::default();
        let host = uri.host().unwrap_or_default();
        let host = host
            .strip_prefix('[')
            .and_then(|h| h.strip_suffix(']'))
            .unwrap_or(host);
        if host.parse::<IpAddr>().is_ok() {
            return sistema.resolve(uri, config, timeout);
        }
        let resueltas = match self.buscar {
            None => sistema.resolve(uri, config, timeout)?,
            Some(buscar) => {
                let puerto = uri
                    .port_u16()
                    .or_else(|| match uri.scheme_str() {
                        Some("http") => Some(80),
                        Some("https") => Some(443),
                        _ => None,
                    })
                    .ok_or(ureq::Error::HostNotFound)?;
                let mut lista = self.empty();
                for ip in buscar(host).unwrap_or_default().into_iter().take(16) {
                    lista.push(SocketAddr::new(ip, puerto));
                }
                lista
            }
        };
        if resueltas.is_empty() {
            return Err(ureq::Error::HostNotFound);
        }
        if resueltas.iter().any(|d| ip_global(d.ip()) != Some(true)) {
            return Err(ureq::Error::Io(std::io::Error::other(
                "el nombre resolvió a una dirección no pública al conectar",
            )));
        }
        Ok(resueltas)
    }
}

/// Las partes de una URL que usa el cliente: esquema, host (sin corchetes), puerto y el resto.
struct Partes<'a> {
    esquema: String,
    autoridad: &'a str,
    host: String,
    puerto: Option<u16>,
    ruta: &'a str,
}

/// `urlsplit(url)` para las URL que construye el cliente o que llegan en `Location`.
fn partir(url: &str) -> Option<Partes<'_>> {
    let (esquema, resto) = url.split_once("://")?;
    let fin = resto.find(['/', '?', '#']).unwrap_or(resto.len());
    let autoridad = resto.get(..fin)?;
    let ruta = resto.get(fin..)?;
    let sin_usuario = autoridad.rsplit_once('@').map_or(autoridad, |(_, h)| h);
    let (host, puerto) = if let Some(v6) = sin_usuario.strip_prefix('[') {
        let (h, p) = v6.split_once(']')?;
        (h.to_owned(), p.strip_prefix(':'))
    } else {
        match sin_usuario.rsplit_once(':') {
            Some((h, p)) => (h.to_owned(), Some(p)),
            None => (sin_usuario.to_owned(), None),
        }
    };
    let puerto = match puerto {
        None | Some("") => None,
        Some(p) => Some(p.parse().ok()?),
    };
    Some(Partes {
        esquema: esquema.to_ascii_lowercase(),
        autoridad,
        host: host.to_lowercase(),
        puerto,
        ruta,
    })
}

/// `_clave_host(url)`: (esquema, host, puerto) con el puerto por defecto del esquema.
fn clave_host(url: &str) -> Option<(String, String, Option<u16>)> {
    let p = partir(url)?;
    let defecto = match p.esquema.as_str() {
        "http" => Some(80),
        "https" => Some(443),
        _ => None,
    };
    Some((p.esquema, p.host, p.puerto.or(defecto)))
}

/// Si un salto de `actual` a `nueva` conserva la clave: solo con el mismo esquema, host y puerto
/// (`RedireccionSegura` la quita en cualquier otro caso).
fn conserva_clave(actual: &str, nueva: &str) -> bool {
    clave_host(actual) == clave_host(nueva)
}

static USUARIO_URL: LazyLock<Option<Regex>> =
    LazyLock::new(|| Regex::new(r"(?i)(https?://)[^/@\s\x1c-\x1f]+@").ok());

/// `ocultar_credenciales(texto)`.
fn ocultar_credenciales(texto: &str) -> String {
    USUARIO_URL.as_ref().map_or_else(
        || texto.to_owned(),
        |re| re.replace_all(texto, "${1}***@").into_owned(),
    )
}

/// `url_corta(url)`: sin credenciales, consulta ni fragmento.
#[must_use]
pub fn url_corta(url: &str) -> String {
    let sin_consulta = url.split(['?', '#']).next().unwrap_or_default();
    ocultar_credenciales(sin_consulta)
}

/// `limpiar_secreto(texto, token)` sin proxy (con proxy se deriva antes).
fn limpiar_secreto(texto: &str, token: Option<&str>) -> String {
    let texto = match token.filter(|t| !t.is_empty()) {
        Some(t) => texto.replace(t, "***"),
        None => texto.to_owned(),
    };
    ocultar_credenciales(&texto)
}

/// Un error remoto con su clase de Python, su texto y su código HTTP.
fn remoto(clase: &'static str, mensaje: String, codigo: Option<u16>) -> ErrorHf {
    ErrorHf::Remoto {
        clase,
        mensaje,
        codigo,
    }
}

/// `_mensaje_http(codigo, "Hugging Face", cuerpo, token)`.
fn mensaje_http(codigo: u16, cuerpo: &[u8], token: Option<&str>) -> Result<ErrorHf, ErrorHf> {
    let servicio = "Hugging Face";
    let texto = String::from_utf8_lossy(cuerpo);
    let mut detalle = String::new();
    if let Some(Value::Object(datos)) = json_py::cargar(&texto)? {
        let valor = [datos.get("error"), datos.get("message")]
            .into_iter()
            .find(|v| json_py::verdadero(*v))
            .flatten();
        let bruto = match valor {
            Some(v) => json_py::str_py(Some(v)).ok_or(ErrorHf::Original)?,
            None => String::new(),
        };
        detalle = limpiar_secreto(&bruto, token).chars().take(160).collect();
    }
    let sufijo = if detalle.is_empty() {
        String::new()
    } else {
        format!(" ({detalle})")
    };
    Ok(match codigo {
        401 => remoto(
            "AccesoDenegado",
            format!("{servicio} rechazó la credencial o exige una (401){sufijo}"),
            Some(401),
        ),
        403 => remoto(
            "AccesoDenegado",
            format!(
                "{servicio} deniega el acceso (403): puede ser un modelo restringido que exige aceptar sus condiciones con la cuenta vinculada{sufijo}"
            ),
            Some(403),
        ),
        404 => remoto(
            "NoEncontrado",
            format!("{servicio} no encuentra lo pedido (404){sufijo}"),
            Some(404),
        ),
        429 => remoto(
            "ErrorRemoto",
            format!("{servicio} limita las peticiones (429) y sigue limitando tras reintentar"),
            Some(429),
        ),
        c if c >= 500 => remoto(
            "ErrorRemoto",
            format!("{servicio} falla por su parte ({c}) tras reintentar{sufijo}"),
            Some(c),
        ),
        c => remoto(
            "ErrorRemoto",
            format!("{servicio} respondió {c}{sufijo}"),
            Some(c),
        ),
    })
}

/// `_segundos_retry(cabeceras)`: `Retry-After` en segundos o en fecha HTTP, o la `t=` de
/// `RateLimit`. Una fecha la resuelve el original (depende del reloj al leerla).
fn segundos_retry(retry_after: Option<&str>, limite: Option<&str>) -> Result<Option<f64>, ErrorHf> {
    if let Some(valor) = retry_after.map(str::trim).filter(|v| !v.is_empty()) {
        let numero = valor.bytes().all(|b| b.is_ascii_digit() || b == b'.');
        return match valor.parse::<f64>() {
            Ok(x) if numero && x.is_finite() => Ok(Some(x.max(0.0))),
            _ => Err(ErrorHf::Original),
        };
    }
    if let Some(limite) = limite {
        if !limite.is_ascii() {
            return Err(ErrorHf::Original);
        }
        let mut resto = limite;
        while let Some(k) = resto.find("t=") {
            let antes = limite.len() - resto.len() + k;
            let borde = antes == 0
                || limite
                    .as_bytes()
                    .get(antes - 1)
                    .is_none_or(|b| !(b.is_ascii_alphanumeric() || *b == b'_'));
            let cifras: String = resto
                .get(k + 2..)
                .unwrap_or_default()
                .chars()
                .take_while(char::is_ascii_digit)
                .collect();
            if borde && !cifras.is_empty() {
                return cifras.parse().map(Some).map_err(|_| ErrorHf::Original);
            }
            resto = resto.get(k + 2..).unwrap_or_default();
        }
    }
    Ok(None)
}

/// `explorar._espera(cabeceras)`: los segundos de `Retry-After` entre 0 y 60. Una fecha HTTP
/// (depende del reloj) o un número con exponente, guiones bajos o `inf` los resuelve el
/// original.
fn espera_busqueda(valor: Option<&str>) -> Result<f64, ErrorHf> {
    let Some(valor) = valor.map(|v| v.trim_matches(|c: char| c.is_ascii_whitespace())) else {
        return Ok(0.0);
    };
    if valor.is_empty() {
        return Ok(0.0);
    }
    let cifras = valor.strip_prefix(['+', '-']).unwrap_or(valor);
    let (entera, decimal) = cifras.split_once('.').unwrap_or((cifras, ""));
    let digitos = |t: &str| t.bytes().all(|b| b.is_ascii_digit());
    if (entera.is_empty() && decimal.is_empty()) || !digitos(entera) || !digitos(decimal) {
        return Err(ErrorHf::Original);
    }
    let segundos: f64 = valor.parse().map_err(|_| ErrorHf::Original)?;
    Ok(segundos.clamp(0.0, TOPE_RETRY_AFTER))
}

/// `urljoin(actual, location)` para lo que mandan los servidores: absoluta, sin esquema o
/// desde la raíz. Lo demás lo resuelve el original.
fn unir(actual: &str, location: &str) -> Result<String, ErrorHf> {
    let base = partir(actual).ok_or(ErrorHf::Original)?;
    let tiene_esquema = location.split_once(':').is_some_and(|(e, _)| {
        !e.is_empty()
            && e.bytes().next().is_some_and(|b| b.is_ascii_alphabetic())
            && e.bytes()
                .all(|b| b.is_ascii_alphanumeric() || b"+.-".contains(&b))
    });
    let unida = if tiene_esquema {
        location.to_owned()
    } else if location.starts_with("//") {
        format!("{}:{location}", base.esquema)
    } else if location.starts_with('/') {
        format!("{}://{}{location}", base.esquema, base.autoridad)
    } else {
        return Err(ErrorHf::Original);
    };
    let ruta = partir(&unida).map(|p| {
        p.ruta
            .split(['?', '#'])
            .next()
            .unwrap_or_default()
            .to_owned()
    });
    if ruta.is_some_and(|r| r.split('/').any(|s| s == "." || s == "..")) {
        return Err(ErrorHf::Original);
    }
    Ok(unida)
}

/// Una respuesta abierta: el código, dos cabeceras y el cuerpo por leer.
#[derive(Debug)]
pub struct Respuesta {
    /// El código HTTP.
    pub codigo: u16,
    /// `Content-Range`.
    pub content_range: Option<String>,
    cuerpo: ureq::Body,
}

impl Respuesta {
    /// `respuesta.read(n)`: como mucho `n` bytes.
    ///
    /// # Errors
    ///
    /// [`ErrorHf::Original`] si la conexión se corta (el original lanza una excepción de
    /// `http.client`).
    pub fn leer(self, n: usize) -> Result<Vec<u8>, ErrorHf> {
        let mut datos = Vec::new();
        self.cuerpo
            .into_reader()
            .take(u64::try_from(n).unwrap_or(u64::MAX))
            .read_to_end(&mut datos)
            .map_err(|_| ErrorHf::Original)?;
        Ok(datos)
    }
}

/// Lo que da un intento: `Ok(Ok(respuesta))` con un 2xx, `Ok(Err((codigo, respuesta)))` con un
/// error HTTP, `Err(None)` con un fallo de red y `Err(Some(error))` con un error ya decidido.
type Intento = Result<Result<Respuesta, (u16, ureq::http::Response<ureq::Body>)>, Option<ErrorHf>>;

/// El cliente de una ejecución: el Hub (o el doble), la clave y si ya se comprobó el entorno.
#[derive(Debug)]
pub struct Cliente {
    base: String,
    doble: Option<String>,
    token: Option<String>,
    buscar: Option<Buscar>,
}

/// `validar_token(token)`: un formato imposible lo resuelve el original (lanza `ValueError`).
fn token_valido(token: Option<String>) -> Result<Option<String>, ErrorHf> {
    match token {
        None => Ok(None),
        Some(t) if t.is_empty() => Ok(None),
        Some(t)
            if (8..=512).contains(&t.len())
                && t.bytes()
                    .all(|b| b.is_ascii_alphanumeric() || b"._~+/=-".contains(&b)) =>
        {
            Ok(Some(t))
        }
        Some(_) => Err(ErrorHf::Original),
    }
}

/// ¿Se agotó el plazo al leer el cuerpo? `ureq` lo envuelve en un `io::Error` de clase `Other`.
fn plazo_agotado(error: &std::io::Error) -> bool {
    error.kind() == std::io::ErrorKind::TimedOut
        || error
            .get_ref()
            .and_then(|e| e.downcast_ref::<ureq::Error>())
            .is_some_and(|e| matches!(e, ureq::Error::Timeout(_)))
}

impl Cliente {
    /// El cliente con el Hub de `endpoint()`, sin proxy y con la clave `token`.
    ///
    /// # Errors
    ///
    /// [`ErrorHf::Original`] con un espejo o un proxy configurados o una clave con formato
    /// imposible. El Hub no se resuelve aquí: sus direcciones se comprueban al conectar.
    pub fn nuevo(rutas: &RutasBrida, token: Option<String>) -> Result<Self, ErrorHf> {
        let token = token_valido(token)?;
        // `opciones_proxy()` lee la credencial del proxy del llavero en cada petición: si el
        // llavero no está permitido, el original lanza.
        crate::credenciales::llavero_permitido(rutas)?;
        for (ajuste, variables) in [
            ("proxy_http", ["http_proxy", "HTTP_PROXY"]),
            ("proxy_https", ["https_proxy", "HTTPS_PROXY"]),
        ] {
            let leido = rutas.ajuste(ajuste);
            if leido.no_es_objeto
                || json_py::verdadero(leido.valor.as_ref())
                || variables
                    .iter()
                    .any(|v| rutas.entorno().var_no_vacia(v).is_some())
            {
                return Err(ErrorHf::Original);
            }
        }
        if let Some(doble) = host_doble(rutas) {
            return Ok(Self {
                base: doble.clone(),
                doble: Some(doble),
                token,
                buscar: None,
            });
        }
        let leido = rutas.ajuste("hf_endpoint");
        let espejo = leido
            .valor
            .filter(|v| json_py::verdadero(Some(v)))
            .map(|v| v.as_str().map(str::to_owned));
        let valor = match espejo {
            Some(Some(v)) => v,
            Some(None) => return Err(ErrorHf::Original),
            None => rutas
                .entorno()
                .var_no_vacia("HF_ENDPOINT")
                .unwrap_or(HOST)
                .to_owned(),
        };
        if valor != HOST {
            return Err(ErrorHf::Original);
        }
        // `endpoint()` no resuelve el Hub oficial (sin red daría «espejo no válido»): un Hub en
        // una dirección privada lo rechaza `ResolvedorPublico` al conectar, como fallo de red.
        Ok(Self {
            base: HOST.to_owned(),
            doble: None,
            token,
            buscar: None,
        })
    }

    /// `endpoint()`.
    #[must_use]
    pub fn base(&self) -> &str {
        &self.base
    }

    /// `bool(token)`.
    #[must_use]
    pub fn con_token(&self) -> bool {
        self.token.is_some()
    }

    /// `url(ruta)`.
    #[must_use]
    pub fn url(&self, ruta: &str) -> String {
        format!("{}/{}", self.base, ruta.trim_start_matches('/'))
    }

    /// `_destino_clave_permitido(url)`.
    fn clave_permitida(&self, url: &str) -> bool {
        let Some(p) = partir(url) else {
            return false;
        };
        if let Some(doble) = &self.doble
            && partir(doble).is_some_and(|d| d.host == p.host)
        {
            return true;
        }
        HOSTS_CLAVE.contains(&p.host.as_str())
    }

    fn agente(&self, espera: Duration) -> ureq::Agent {
        let tls = ureq::tls::TlsConfig::builder()
            .provider(ureq::tls::TlsProvider::NativeTls)
            .root_certs(ureq::tls::RootCerts::PlatformVerifier)
            .build();
        let config = ureq::Agent::config_builder()
            .timeout_connect(Some(espera))
            .timeout_per_read(Some(espera))
            .timeout_recv_response(Some(espera))
            .http_status_as_error(false)
            .max_redirects(0)
            .proxy(None)
            .tls_config(tls)
            .build();
        ureq::Agent::with_parts(
            config,
            ureq::unversioned::transport::DefaultConnector::default(),
            ResolvedorPublico {
                buscar: self.buscar,
            },
        )
    }

    /// Un intento de `opener.open(peticion)`: sigue las redirecciones como `RedireccionSegura`.
    /// `Ok(Ok(respuesta))` con un 2xx, `Ok(Err((codigo, cabeceras, respuesta)))` con un error
    /// HTTP y `Err(())` con un fallo de red. Con `saltos`, la cuenta de redirecciones del
    /// cliente de la búsqueda (`explorar._RedireccionSegura`), que corta en la sexta.
    fn intento(
        &self,
        agente: &ureq::Agent,
        url: &str,
        extra: &[(&str, &str)],
        mut saltos: Option<&mut usize>,
    ) -> Intento {
        let mut actual = url.to_owned();
        let mut con_clave = self.token.is_some() && self.clave_permitida(url);
        let mut visitadas: Vec<(String, usize)> = Vec::new();
        loop {
            let mut peticion = agente
                .get(&actual)
                .header("User-Agent", USER_AGENT)
                .header("Accept", "application/json, */*;q=0.5")
                .header("Accept-Encoding", "identity");
            for (nombre, valor) in extra {
                peticion = peticion.header(*nombre, *valor);
            }
            if con_clave && let Some(token) = &self.token {
                peticion = peticion.header("Authorization", format!("Bearer {token}"));
            }
            let respuesta = peticion.call().map_err(|_| None)?;
            let codigo = respuesta.status().as_u16();
            if (200..300).contains(&codigo) {
                let content_range = respuesta
                    .headers()
                    .get("Content-Range")
                    .map(|v| {
                        v.to_str()
                            .map(str::to_owned)
                            .map_err(|_| Some(ErrorHf::Original))
                    })
                    .transpose()?;
                return Ok(Ok(Respuesta {
                    codigo,
                    content_range,
                    cuerpo: respuesta.into_body(),
                }));
            }
            let destino = respuesta
                .headers()
                .get("Location")
                .or_else(|| respuesta.headers().get("URI"));
            if !matches!(codigo, 301 | 302 | 303 | 307 | 308) || destino.is_none() {
                return Ok(Err((codigo, respuesta)));
            }
            let location = destino
                .and_then(|v| v.to_str().ok())
                .ok_or(Some(ErrorHf::Original))?;
            let mut nueva = unir(&actual, location).map_err(Some)?.replace(' ', "%20");
            let (esquema, host, sin_ruta) = {
                let partes = partir(&nueva).ok_or(Some(ErrorHf::Original))?;
                (partes.esquema, partes.host, partes.ruta.is_empty())
            };
            if !matches!(esquema.as_str(), "http" | "https") {
                // `urllib` o `RedireccionSegura` la rechazan con un `HTTPError` de ese código.
                return Ok(Err((codigo, respuesta)));
            }
            if let Some(cuenta) = saltos.as_deref_mut() {
                *cuenta += 1;
                if *cuenta > SALTOS_BUSQUEDA {
                    return Ok(Err((codigo, respuesta)));
                }
            }
            if sin_ruta {
                nueva.push('/');
            }
            if !host_publico(&host, self.buscar).map_err(Some)? {
                return Ok(Err((codigo, respuesta)));
            }
            let repetida = visitadas
                .iter()
                .find(|(u, _)| *u == nueva)
                .map_or(0, |(_, n)| *n);
            if repetida >= MAX_REPETICIONES || visitadas.len() >= MAX_REDIRECCIONES {
                return Ok(Err((codigo, respuesta)));
            }
            match visitadas.iter_mut().find(|(u, _)| *u == nueva) {
                Some(v) => v.1 += 1,
                None => visitadas.push((nueva.clone(), 1)),
            }
            // `explorar._RedireccionSegura` compara el puerto escrito, sin el de por defecto.
            let conserva = if saltos.is_some() {
                let clave = |u: &str| partir(u).map(|p| (p.esquema, p.host, p.puerto));
                clave(&actual) == clave(&nueva)
            } else {
                conserva_clave(&actual, &nueva)
            };
            if !conserva {
                con_clave = false;
            }
            actual = nueva;
        }
    }

    /// `abrir(url, token=…, cabeceras=…, timeout=…)`: la respuesta 2xx, con los reintentos del
    /// original.
    ///
    /// # Errors
    ///
    /// El error remoto del original con su texto, o [`ErrorHf::Red`] con un fallo de red
    /// agotados los reintentos.
    pub fn abrir(
        &self,
        url: &str,
        extra: &[(&str, &str)],
        espera: Duration,
    ) -> Result<Respuesta, ErrorHf> {
        let agente = self.agente(espera);
        let (mut r429, mut r5xx, mut red) = (0_u32, 0_u32, 0_u32);
        loop {
            match self.intento(&agente, url, extra, None) {
                Ok(Ok(respuesta)) => return Ok(respuesta),
                Ok(Err((codigo, respuesta))) => {
                    if codigo == 429 && r429 < REINTENTOS {
                        let cabecera = |n: &str| {
                            respuesta
                                .headers()
                                .get(n)
                                .map(|v| v.to_str().map_err(|_| ErrorHf::Original))
                                .transpose()
                        };
                        let espera_s =
                            segundos_retry(cabecera("Retry-After")?, cabecera("RateLimit")?)?;
                        r429 += 1;
                        let s = espera_s
                            .unwrap_or(2.0 * f64::from(r429))
                            .min(TOPE_RETRY_AFTER);
                        std::thread::sleep(Duration::from_secs_f64(s.max(0.0)));
                        continue;
                    }
                    if (500..600).contains(&codigo) && r5xx < REINTENTOS {
                        r5xx += 1;
                        std::thread::sleep(Duration::from_secs_f64(0.5 * f64::from(r5xx)));
                        continue;
                    }
                    let cuerpo = Respuesta {
                        codigo,
                        content_range: None,
                        cuerpo: respuesta.into_body(),
                    }
                    .leer(2048)
                    .unwrap_or_default();
                    return Err(mensaje_http(codigo, &cuerpo, self.token.as_deref())?);
                }
                Err(Some(error)) => return Err(error),
                Err(None) => {
                    if red < REINTENTOS {
                        red += 1;
                        std::thread::sleep(Duration::from_secs_f64(0.5 * f64::from(red)));
                        continue;
                    }
                    return Err(ErrorHf::Red);
                }
            }
        }
    }

    /// `explorar._abrir_plazo(url, token, plazo, servicio)` y `_leer_plazo(respuesta, plazo,
    /// max_bytes)`: el cliente de la búsqueda. Un plazo total para todos los intentos, tres como
    /// mucho entre todas las causas (429, 500, 502, 503, 504 y la red), sin esperas salvo el
    /// `Retry-After` de un 429 y nada de más de `max_bytes`. Un cuerpo cortado se pide otra vez
    /// mientras no se hayan gastado tres peticiones. `Ok(None)` donde el original lanza:
    /// quien lo usa captura la excepción entera.
    ///
    /// # Errors
    ///
    /// [`ErrorHf::Original`] con un `Retry-After` que no es un número de segundos o una
    /// redirección que solo el original resuelve.
    pub fn leer_con_plazo(
        &self,
        url: &str,
        plazo: Duration,
        max_bytes: usize,
    ) -> Result<Option<Vec<u8>>, ErrorHf> {
        let fin = Instant::now() + plazo;
        let mut saltos = 0;
        // `_reintentar_si_cortada`: las peticiones que costaron las respuestas cortadas.
        let mut gastados = 0;
        let mut intento = 0;
        while intento <= REINTENTOS_BUSQUEDA {
            let restante = fin.saturating_duration_since(Instant::now());
            if restante < Duration::from_millis(200) {
                return Ok(None);
            }
            let agente = self.agente(restante.min(POR_LLAMADA));
            match self.intento(&agente, url, &[], Some(&mut saltos)) {
                Ok(Ok(respuesta)) => {
                    let mut datos = Vec::new();
                    let leidos = respuesta
                        .cuerpo
                        .into_reader()
                        .take(
                            u64::try_from(max_bytes)
                                .unwrap_or(u64::MAX)
                                .saturating_add(1),
                        )
                        .read_to_end(&mut datos);
                    match leidos {
                        Ok(_) => return Ok((datos.len() <= max_bytes).then_some(datos)),
                        // Se agotó el plazo de lectura: pedirlo otra vez no lo devuelve.
                        Err(e) if plazo_agotado(&e) => return Ok(None),
                        Err(_) => {}
                    }
                    gastados += intento + 1;
                    let espera = Duration::from_millis(500).saturating_mul(gastados);
                    if gastados > REINTENTOS_BUSQUEDA
                        || fin.saturating_duration_since(Instant::now()) <= espera
                    {
                        return Ok(None);
                    }
                    std::thread::sleep(espera);
                    // La repetición abre su propia conexión, con sus intentos y sus saltos.
                    (intento, saltos) = (0, 0);
                    continue;
                }
                Ok(Err((codigo, respuesta))) => {
                    if !CODIGOS_BUSQUEDA.contains(&codigo) || intento >= REINTENTOS_BUSQUEDA {
                        return Ok(None);
                    }
                    if codigo == 429 {
                        let valor = respuesta
                            .headers()
                            .get("Retry-After")
                            .map(|v| v.to_str().map_err(|_| ErrorHf::Original))
                            .transpose()?;
                        let espera = espera_busqueda(valor)?;
                        if espera > 0.0 {
                            if fin.saturating_duration_since(Instant::now()).as_secs_f64() <= espera
                            {
                                return Ok(None);
                            }
                            std::thread::sleep(Duration::from_secs_f64(espera));
                        }
                    }
                }
                Err(Some(error)) => return Err(error),
                Err(None) if intento >= REINTENTOS_BUSQUEDA => return Ok(None),
                Err(None) => {}
            }
            intento += 1;
        }
        Ok(None)
    }

    /// `leer_limitado(abrir(url), max_bytes)`.
    ///
    /// # Errors
    ///
    /// Los de [`Cliente::abrir`] y `ErrorRemoto` si la respuesta pasa del tope.
    pub fn leer(&self, url: &str, max_bytes: usize) -> Result<Vec<u8>, ErrorHf> {
        let datos = self
            .abrir(url, &[], Duration::from_secs(30))?
            .leer(max_bytes.saturating_add(1))?;
        if datos.len() > max_bytes {
            return Err(remoto(
                EXCESIVA,
                format!("la respuesta supera el máximo permitido de {max_bytes} bytes"),
                None,
            ));
        }
        Ok(datos)
    }

    /// `_json(url, token)`: la respuesta JSON (hasta 64 MiB).
    ///
    /// # Errors
    ///
    /// Los de [`Cliente::leer`] y `ErrorRemoto` si no es JSON.
    pub fn json(&self, url: &str) -> Result<Value, ErrorHf> {
        let datos = self.leer(url, 64 * 1024 * 1024)?;
        let no_es_json = || {
            remoto(
                "ErrorRemoto",
                format!(
                    "Hugging Face devolvió algo que no es JSON ({})",
                    url_corta(url)
                ),
                None,
            )
        };
        let texto = String::from_utf8(datos).map_err(|_| no_es_json())?;
        json_py::cargar(&texto)
            .map_err(|_: Fallo| ErrorHf::Original)?
            .ok_or_else(no_es_json)
    }
}

#[cfg(test)]
mod pruebas {
    use super::*;
    use crate::apoyo_pruebas::{TempDir, rutas_prueba};
    use crate::{Entorno, RutasBrida};

    #[expect(
        clippy::fn_params_excessive_bools,
        reason = "prueba: con o sin GESTOR_PRUEBA"
    )]
    fn con_variable(tmp: &std::path::Path, valor: Option<&str>, prueba: bool) -> RutasBrida {
        let base = rutas_prueba(tmp);
        let mut vars = base.entorno().variables().clone();
        if !prueba {
            vars.remove("GESTOR_PRUEBA");
            vars.remove("GESTOR_PRUEBA_RAIZ");
        }
        if let Some(v) = valor {
            vars.insert(VARIABLE_DOBLE.to_owned(), v.to_owned());
        }
        let home = vars.get("HOME").cloned().unwrap_or_default();
        RutasBrida::resolver(&Entorno::nuevo(vars, home)).expect("rutas de la prueba")
    }

    #[test]
    fn el_doble_solo_vale_en_una_prueba_y_en_el_bucle_local() {
        let tmp = TempDir::nuevo("hf-doble");
        let local = "http://127.0.0.1:8123";
        assert_eq!(
            host_doble(&con_variable(&tmp.ruta, Some(local), false)),
            None,
            "sin GESTOR_PRUEBA la variable se ignora"
        );
        for ajeno in [
            "http://10.0.0.1:8123",
            "http://localhost:8123",
            "http://127.0.0.1.ejemplo.com",
            "ftp://127.0.0.1:21",
            "http://127.0.0.1:8123/ruta",
            "http://usuario@127.0.0.1:8123",
            "http://127.0.0.1:0",
        ] {
            assert_eq!(
                host_doble(&con_variable(&tmp.ruta, Some(ajeno), true)),
                None,
                "un host que no es el bucle local se rechaza: {ajeno}"
            );
        }
        assert_eq!(
            host_doble(&con_variable(&tmp.ruta, Some(local), true)).as_deref(),
            Some(local),
            "el bucle local en una prueba se usa"
        );
        assert_eq!(
            host_doble(&con_variable(&tmp.ruta, Some("http://[::1]:9/"), true)).as_deref(),
            Some("http://[::1]:9"),
            "también ::1, sin la barra final"
        );
    }

    #[test]
    fn la_clave_solo_va_al_hub_o_al_doble() {
        let cliente = |doble: Option<&str>| Cliente {
            base: HOST.to_owned(),
            doble: doble.map(str::to_owned),
            token: Some("hf_clave1234".to_owned()),
            buscar: None,
        };
        let hub = cliente(None);
        assert!(hub.clave_permitida("https://huggingface.co/api/models/o/r"));
        assert!(hub.clave_permitida("https://hf.co/x"));
        assert!(
            !hub.clave_permitida("https://cdn-lfs.huggingface.co/x"),
            "un CDN no la recibe"
        );
        assert!(
            !hub.clave_permitida("http://127.0.0.1:8123/x"),
            "sin doble, el bucle local tampoco"
        );
        let doble = cliente(Some("http://127.0.0.1:8123"));
        assert!(doble.clave_permitida("http://127.0.0.1:8123/api/models/o/r"));
        assert!(
            !doble.clave_permitida("https://ejemplo.com/x"),
            "un host ajeno nunca"
        );
    }

    #[test]
    fn la_clave_se_quita_si_cambia_esquema_host_o_puerto() {
        let hub = "https://huggingface.co/api/models/o/r";
        for (nueva, conserva) in [
            ("https://huggingface.co:443/y", true),
            ("https://HuggingFace.co/z", true),
            ("https://usuario@huggingface.co/x", true),
            ("https://cdn-lfs.huggingface.co/x", false),
            ("https://huggingface.co:8443/x", false),
            ("http://huggingface.co/x", false),
            ("http://huggingface.co:443/x", false),
        ] {
            assert_eq!(conserva_clave(hub, nueva), conserva, "{nueva}");
        }
    }

    #[test]
    fn las_ip_privadas_no_son_publicas() {
        for privada in [
            "127.0.0.1",
            "10.1.2.3",
            "192.168.1.1",
            "100.64.0.1",
            "::1",
            "fe80::1",
        ] {
            assert_eq!(
                host_publico(privada, None).ok(),
                Some(false),
                "{privada} no es pública"
            );
        }
        assert_eq!(
            host_publico("8.8.8.8", None).ok(),
            Some(true),
            "una IP global lo es"
        );
    }

    fn no_resuelve(_: &str) -> Option<Vec<IpAddr>> {
        None
    }

    #[expect(clippy::unnecessary_wraps, reason = "la firma de `Buscar`")]
    fn sin_direcciones(_: &str) -> Option<Vec<IpAddr>> {
        Some(Vec::new())
    }

    #[expect(clippy::unnecessary_wraps, reason = "la firma de `Buscar`")]
    fn publica(_: &str) -> Option<Vec<IpAddr>> {
        Some(vec![IpAddr::from([8, 8, 8, 8])])
    }

    #[expect(clippy::unnecessary_wraps, reason = "la firma de `Buscar`")]
    fn mixta(_: &str) -> Option<Vec<IpAddr>> {
        Some(vec![
            IpAddr::from([8, 8, 8, 8]),
            IpAddr::from([10, 0, 0, 1]),
        ])
    }

    #[test]
    fn un_nombre_que_no_resuelve_no_es_publico() {
        let nombre = "nombre.prueba";
        assert_eq!(host_publico(nombre, Some(no_resuelve)).ok(), Some(false));
        assert_eq!(
            host_publico(nombre, Some(sin_direcciones)).ok(),
            Some(false)
        );
        assert_eq!(host_publico(nombre, Some(mixta)).ok(), Some(false));
        assert_eq!(host_publico(nombre, Some(publica)).ok(), Some(true));
    }

    /// Un servidor HTTP mínimo en 127.0.0.1 que hace de doble: `/inicio` redirige a `destino` y
    /// cualquier otra ruta responde 200. Registra las rutas que recibe.
    fn servidor(
        destino: fn(u16) -> String,
    ) -> (u16, std::sync::Arc<std::sync::Mutex<Vec<String>>>) {
        use std::io::{BufRead as _, BufReader, Write as _};
        let escucha = std::net::TcpListener::bind("127.0.0.1:0").expect("puerto local");
        let puerto = escucha.local_addr().expect("dirección local").port();
        let vistas = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        let registro = std::sync::Arc::clone(&vistas);
        std::thread::spawn(move || {
            for conexion in escucha.incoming() {
                let Ok(mut conexion) = conexion else { continue };
                let mut linea = String::new();
                let mut lector = BufReader::new(conexion.try_clone().expect("socket"));
                if lector.read_line(&mut linea).is_err() {
                    continue;
                }
                let ruta = linea.split(' ').nth(1).unwrap_or_default().to_owned();
                let mut cabecera = String::new();
                while lector.read_line(&mut cabecera).is_ok_and(|n| n > 2) {
                    cabecera.clear();
                }
                registro.lock().expect("registro").push(ruta.clone());
                let respuesta = if ruta == "/inicio" {
                    format!(
                        "HTTP/1.1 302 Found\r\nLocation: {}\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",
                        destino(puerto)
                    )
                } else if ruta == "/cortada"
                    || ruta == "/lenta"
                    || ruta == "/corta-una" && registro.lock().expect("registro").len() == 1
                {
                    "HTTP/1.1 200 OK\r\nContent-Length: 50\r\nConnection: close\r\n\r\nok"
                        .to_owned()
                } else {
                    "HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok".to_owned()
                };
                let _ = conexion.write_all(respuesta.as_bytes());
                if ruta == "/lenta" {
                    std::thread::sleep(Duration::from_secs(2));
                }
            }
        });
        (puerto, vistas)
    }

    fn cliente_doble(puerto: u16, buscar: Buscar) -> Cliente {
        let base = format!("http://127.0.0.1:{puerto}");
        Cliente {
            base: base.clone(),
            doble: Some(base),
            token: None,
            buscar: Some(buscar),
        }
    }

    #[test]
    fn una_redireccion_a_un_nombre_que_no_resuelve_se_rechaza() {
        let (puerto, vistas) = servidor(|p| format!("http://no-resuelve.prueba:{p}/destino"));
        let cliente = cliente_doble(puerto, no_resuelve);
        let resultado = cliente.abrir(&cliente.url("/inicio"), &[], Duration::from_secs(5));
        assert!(
            matches!(
                resultado,
                Err(ErrorHf::Remoto {
                    codigo: Some(302),
                    ..
                })
            ),
            "se rechaza antes de conectar, con el 302 como error HTTP: {resultado:?}"
        );
        assert_eq!(*vistas.lock().expect("registro"), ["/inicio"]);
    }

    #[test]
    fn un_cuerpo_cortado_se_pide_otra_vez_y_nunca_pasa_por_entero() {
        let leer = |ruta: &str| {
            let (puerto, vistas) = servidor(|_| String::new());
            let cliente = cliente_doble(puerto, no_resuelve);
            let datos = cliente.leer_con_plazo(&cliente.url(ruta), Duration::from_secs(20), 1000);
            let peticiones = vistas.lock().expect("registro").len();
            (datos, peticiones)
        };
        assert_eq!(leer("/corta-una"), (Ok(Some(b"ok".to_vec())), 2));
        assert_eq!(leer("/cortada"), (Ok(None), 3), "tres peticiones y no más");
        let (puerto, _) = servidor(|_| String::new());
        let cliente = cliente_doble(puerto, no_resuelve);
        assert_eq!(
            cliente.leer(&cliente.url("/cortada"), 1000),
            Err(ErrorHf::Original),
            "el original lo reintenta y lo explica"
        );
    }

    #[test]
    fn un_cuerpo_que_se_para_es_un_plazo_y_no_un_corte() {
        let error_al_leer = |ruta: &str| {
            let (puerto, _) = servidor(|_| String::new());
            let cliente = cliente_doble(puerto, no_resuelve);
            let respuesta = cliente
                .abrir(&cliente.url(ruta), &[], Duration::from_millis(400))
                .expect("la cabecera llega");
            respuesta
                .cuerpo
                .into_reader()
                .read_to_end(&mut Vec::new())
                .expect_err("el cuerpo no llega entero")
        };
        assert!(plazo_agotado(&error_al_leer("/lenta")));
        assert!(!plazo_agotado(&error_al_leer("/cortada")));
    }

    thread_local! {
        static CONSULTAS: std::cell::Cell<u32> = const { std::cell::Cell::new(0) };
    }

    /// Un DNS hostil: la primera consulta (la comprobación) da una IP pública y la segunda (la
    /// conexión) el bucle local; y así sucesivamente en cada reintento.
    #[expect(clippy::unnecessary_wraps, reason = "la firma de `Buscar`")]
    fn rebinding(_: &str) -> Option<Vec<IpAddr>> {
        let n = CONSULTAS.with(|c| {
            c.set(c.get() + 1);
            c.get()
        });
        Some(vec![if n % 2 == 1 {
            IpAddr::from([8, 8, 8, 8])
        } else {
            IpAddr::from([127, 0, 0, 1])
        }])
    }

    #[test]
    fn la_espera_de_la_busqueda_solo_admite_segundos() {
        assert_eq!(espera_busqueda(None), Ok(0.0));
        assert_eq!(espera_busqueda(Some(" ")), Ok(0.0));
        assert_eq!(espera_busqueda(Some(" 2.5 ")), Ok(2.5));
        assert_eq!(espera_busqueda(Some("-3")), Ok(0.0));
        assert_eq!(espera_busqueda(Some("600")), Ok(60.0));
        assert_eq!(espera_busqueda(Some(".5")), Ok(0.5));
        for raro in ["1e3", "1_0", "inf", "Wed, 21 Oct 2026 07:28:00 GMT", "."] {
            assert_eq!(
                espera_busqueda(Some(raro)),
                Err(ErrorHf::Original),
                "{raro}"
            );
        }
    }

    #[test]
    fn la_conexion_no_sigue_un_cambio_de_dns_a_la_red_interna() {
        let (puerto, vistas) = servidor(|p| format!("http://rebinding.prueba:{p}/destino"));
        let cliente = cliente_doble(puerto, rebinding);
        let resultado = cliente.abrir(&cliente.url("/inicio"), &[], Duration::from_secs(5));
        assert!(
            matches!(resultado, Err(ErrorHf::Red)),
            "es un fallo de red agotados los reintentos: {resultado:?}"
        );
        assert_eq!(
            CONSULTAS.with(std::cell::Cell::get),
            6,
            "en cada uno de los tres intentos consultan el DNS la comprobación y la conexión"
        );
        assert!(
            vistas
                .lock()
                .expect("registro")
                .iter()
                .all(|r| r == "/inicio"),
            "la petición nunca llega a la dirección privada"
        );
    }
}
