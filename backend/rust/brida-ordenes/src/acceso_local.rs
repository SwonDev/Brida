//! Quién puede hablar con los servidores HTTP de Brida: solo programas de este Mac. Es el gemelo de
//! `gestor_modelos/acceso_local.py`, que explica la regla, y lo usan el gestor y la API local. La
//! puerta a la red local atiende además a los equipos de la red ([`EnLaRed`]).

use std::io::{BufRead, ErrorKind};
use std::net::{IpAddr, TcpStream};
use std::sync::LazyLock;
use std::time::{Duration, Instant};

use brida_nucleo::{Entorno, idioma};
use regex::Regex;

/// Una dirección de este Mac, con cualquier puerto.
const AQUI: &str = r"(?:127(?:\.[0-9]{1,3}){3}|localhost|\[::1\])(?::[0-9]{1,5})?";
static HOST: LazyLock<Option<Regex>> = LazyLock::new(|| Regex::new(&format!("(?i)^{AQUI}$")).ok());
static ORIGEN_LOCAL: LazyLock<Option<Regex>> =
    LazyLock::new(|| Regex::new(&format!("(?i)^https?://{AQUI}$")).ok());
static ORIGEN_APP: LazyLock<Option<Regex>> =
    LazyLock::new(|| Regex::new(r"(?i)^([a-z][a-z0-9+.-]*)://[^\s/?#@]*$").ok());
/// Los esquemas que puede llevar una web o un archivo descargado; cualquier otro lo registra una app
/// instalada.
const ESQUEMAS_WEB: [&str; 11] = [
    "http",
    "https",
    "ws",
    "wss",
    "ftp",
    "file",
    "filesystem",
    "blob",
    "data",
    "about",
    "javascript",
];
const CON_FORMULARIO: [&str; 4] = [
    "/audio/transcriptions",
    "/audio/translations",
    "/images/edits",
    "/images/variations",
];
/// Lo que se lee de una petición rechazada para que el programa llegue a ver el motivo.
const MAX_DESCARTE: usize = 1 << 20;
/// Lo que se espera a que siga llegando un cuerpo rechazado del que se sabe el largo, y el tope de
/// todo el descarte: enviar de byte en byte no lo alarga.
const PLAZO_DESCARTE: Duration = Duration::from_secs(5);
/// Lo mismo si no se sabe el largo: solo acaba al dejar de llegar datos.
const PLAZO_DESCARTE_SIN_LARGO: Duration = Duration::from_millis(50);

/// Por qué no se atiende una petición.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) struct Rechazo {
    pub(crate) codigo: u16,
    clave: &'static str,
}

impl Rechazo {
    /// Un rechazo con ese código HTTP y la clave de su texto en [`idioma`].
    pub(crate) const fn nuevo(codigo: u16, clave: &'static str) -> Self {
        Self { codigo, clave }
    }

    /// El motivo, en el idioma de la app.
    pub(crate) fn mensaje(self, entorno: &Entorno) -> String {
        idioma::texto(self.clave, idioma::resolver(entorno), &[])
    }
}

const HOST_AJENO: Rechazo = Rechazo {
    codigo: 403,
    clave: "acceso_host",
};
const HOST_AJENO_EN_RED: Rechazo = Rechazo {
    codigo: 403,
    clave: "acceso_host_red",
};
const RED_AJENA: Rechazo = Rechazo {
    codigo: 403,
    clave: "acceso_red_ajena",
};
const ORIGEN_AJENO: Rechazo = Rechazo {
    codigo: 403,
    clave: "acceso_origen",
};
const TIPO_NO_ADMITIDO: Rechazo = Rechazo {
    codigo: 415,
    clave: "acceso_tipo",
};

/// Una conexión a la puerta de la red local: quién llama y los nombres con los que se puede llamar a
/// este Mac.
#[derive(Debug, Clone)]
pub(crate) struct EnLaRed {
    pub(crate) cliente: IpAddr,
    pub(crate) nombres: Vec<String>,
}

impl EnLaRed {
    fn host_admitido(&self, host: &str) -> bool {
        let host = host.trim().to_lowercase();
        let (nombre, puerto) = host.split_once(':').unwrap_or((&host, ""));
        self.nombres.iter().any(|propio| propio == nombre)
            && puerto.len() <= 5
            && puerto.bytes().all(|b| b.is_ascii_digit())
    }
}

/// `es_privada(direccion)`: una dirección IPv4 de una red local.
fn es_privada(direccion: IpAddr) -> bool {
    let IpAddr::V4(ip) = direccion else {
        return false;
    };
    ip.is_private() || ip.is_link_local() || ip.is_loopback()
}

fn casa(patron: &LazyLock<Option<Regex>>, texto: &str) -> bool {
    patron.as_ref().is_some_and(|p| p.is_match(texto))
}

fn origen_admitido(origen: &str) -> bool {
    let origen = origen.trim();
    casa(&ORIGEN_LOCAL, origen)
        || ORIGEN_APP
            .as_ref()
            .and_then(|p| p.captures(origen))
            .is_some_and(|c| !ESQUEMAS_WEB.contains(&c[1].to_ascii_lowercase().as_str()))
}

/// `origenes` son los `Origin` de la petición: sin tipo solo vale la que no lleva ninguno.
fn tipo_admitido(ruta: &str, tipo: &str, origenes: &[&str]) -> bool {
    let tipo = tipo.split(';').next().unwrap_or_default();
    let tipo = tipo.trim().to_ascii_lowercase();
    match tipo.as_str() {
        "" => origenes.is_empty(),
        "multipart/form-data" => {
            let ruta = ruta.split('?').next().unwrap_or_default();
            let ruta = ruta.trim_end_matches('/');
            CON_FORMULARIO.iter().any(|sufijo| ruta.ends_with(sufijo))
        }
        tipo => {
            tipo == "application/json"
                || (tipo.starts_with("application/") && tipo.ends_with("+json"))
        }
    }
}

/// Por qué no se atiende la petición, o `None` si se atiende.
pub(crate) fn revisar(
    metodo: &str,
    ruta: &str,
    cabeceras: &[(String, String)],
    en_la_red: Option<&EnLaRed>,
) -> Option<Rechazo> {
    if en_la_red.is_some_and(|red| !es_privada(red.cliente)) {
        return Some(RED_AJENA);
    }
    let host_ajeno = en_la_red.map_or(HOST_AJENO, |_| HOST_AJENO_EN_RED);
    let todas = |nombre: &'static str| {
        cabeceras
            .iter()
            .filter(move |(n, _)| n.eq_ignore_ascii_case(nombre))
            .map(|(_, v)| v.as_str())
    };
    let hosts: Vec<&str> = todas("Host").collect();
    let [host] = hosts.as_slice() else {
        return Some(host_ajeno);
    };
    if !casa(&HOST, host.trim()) && !en_la_red.is_some_and(|red| red.host_admitido(host)) {
        return Some(host_ajeno);
    }
    let origenes: Vec<&str> = todas("Origin").collect();
    if origenes.len() > 1 || !origenes.iter().all(|o| origen_admitido(o)) {
        return Some(ORIGEN_AJENO);
    }
    let de_otra_web =
        || todas("Sec-Fetch-Site").any(|v| v.trim().eq_ignore_ascii_case("cross-site"));
    if origenes.is_empty() && de_otra_web() {
        return Some(ORIGEN_AJENO);
    }
    if matches!(metodo, "POST" | "PUT" | "PATCH") {
        let tipos: Vec<&str> = todas("Content-Type").collect();
        let tipo = tipos.first().copied().unwrap_or_default();
        if tipos.len() > 1 || !tipo_admitido(ruta, tipo, &origenes) {
            return Some(TIPO_NO_ADMITIDO);
        }
    }
    None
}

/// Todos los valores de una cabecera, separados por comas. Al decidir dónde acaba un cuerpo, una
/// repetida cuenta entera: quedarse con la primera dejaría parte del cuerpo sin leer.
pub(crate) fn cabecera_entera(cabeceras: &[(String, String)], nombre: &str) -> Option<String> {
    let valores: Vec<&str> = cabeceras
        .iter()
        .filter(|(n, _)| n.eq_ignore_ascii_case(nombre))
        .map(|(_, v)| v.as_str())
        .collect();
    let entera = || valores.join(", ").trim_matches([' ', '\t']).to_owned();
    (!valores.is_empty()).then(entera)
}

/// Lee y tira el cuerpo de una petición rechazada, hasta un tope: cerrar con datos sin leer borraría
/// la respuesta antes de que el programa la vea. `lector` lee de `flujo`, y su plazo se repone al
/// acabar.
pub(crate) fn descartar_cuerpo(
    flujo: &TcpStream,
    cabeceras: &[(String, String)],
    lector: &mut dyn BufRead,
) {
    let entera = |nombre| cabecera_entera(cabeceras, nombre).filter(|valor| !valor.is_empty());
    let largo = entera("Content-Length").unwrap_or_else(|| "0".to_owned());
    let con_largo =
        entera("Transfer-Encoding").is_none() && largo.bytes().all(|b| b.is_ascii_digit());
    let (mut pendiente, plazo) = if con_largo {
        let largo = largo.parse().unwrap_or(MAX_DESCARTE);
        (largo.min(MAX_DESCARTE), PLAZO_DESCARTE)
    } else {
        (MAX_DESCARTE, PLAZO_DESCARTE_SIN_LARGO)
    };
    let anterior = flujo.read_timeout().ok().flatten();
    let limite = Instant::now() + PLAZO_DESCARTE;
    while pendiente > 0 {
        let queda = limite.saturating_duration_since(Instant::now());
        // Con el tiempo agotado el plazo sería cero, que el sistema no admite.
        if flujo.set_read_timeout(Some(queda.min(plazo))).is_err() {
            break;
        }
        let leidos = match lector.fill_buf() {
            Ok(datos) => datos.len().min(pendiente),
            Err(error) if error.kind() == ErrorKind::Interrupted => continue,
            Err(_) => break,
        };
        if leidos == 0 {
            break;
        }
        lector.consume(leidos);
        pendiente -= leidos;
    }
    let _ = flujo.set_read_timeout(anterior);
}

#[cfg(test)]
mod pruebas {
    use std::io::{BufReader, Read as _, Write as _};
    use std::net::{TcpListener, TcpStream};
    use std::time::{Duration, Instant};

    use super::{
        EnLaRed, HOST_AJENO, HOST_AJENO_EN_RED, MAX_DESCARTE, ORIGEN_AJENO, PLAZO_DESCARTE,
        RED_AJENA, Rechazo, TIPO_NO_ADMITIDO, descartar_cuerpo, revisar,
    };

    /// Los mismos casos que `test_acceso_local.py`: los dos lados los leen del mismo archivo.
    const CASOS: &str = include_str!(concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../../gestor_modelos/pruebas/datos_acceso_local.json"
    ));

    #[test]
    fn decide_como_el_original() {
        let casos: serde_json::Value = serde_json::from_str(CASOS).unwrap();
        for caso in casos.as_array().unwrap() {
            let cabeceras: Vec<(String, String)> = caso["cabeceras"]
                .as_array()
                .unwrap()
                .iter()
                .map(|c| (c[0].as_str().unwrap().into(), c[1].as_str().unwrap().into()))
                .collect();
            let esperado: Option<Rechazo> = match caso["rechazo"].as_str() {
                None => None,
                Some("acceso_host") => Some(HOST_AJENO),
                Some("acceso_host_red") => Some(HOST_AJENO_EN_RED),
                Some("acceso_red_ajena") => Some(RED_AJENA),
                Some("acceso_origen") => Some(ORIGEN_AJENO),
                Some("acceso_tipo") => Some(TIPO_NO_ADMITIDO),
                Some(otro) => panic!("rechazo desconocido: {otro}"),
            };
            let (metodo, ruta) = (
                caso["metodo"].as_str().unwrap(),
                caso["ruta"].as_str().unwrap(),
            );
            let red = caso.get("red").map(|red| EnLaRed {
                cliente: red["cliente"].as_str().unwrap().parse().unwrap(),
                nombres: serde_json::from_value(red["nombres"].clone()).unwrap(),
            });
            assert_eq!(
                revisar(metodo, ruta, &cabeceras, red.as_ref()),
                esperado,
                "{caso}"
            );
        }
    }

    /// Una conexión de verdad: el extremo del cliente y el del servidor.
    fn conexion() -> (TcpStream, TcpStream) {
        let oyente = TcpListener::bind(("127.0.0.1", 0)).unwrap();
        let cliente = TcpStream::connect(oyente.local_addr().unwrap()).unwrap();
        let (servidor, _) = oyente.accept().unwrap();
        servidor.set_read_timeout(Some(PLAZO_CONEXION)).unwrap();
        (cliente, servidor)
    }

    const PLAZO_CONEXION: Duration = Duration::from_secs(20);

    /// Lo que tarda en descartar lo que llegue con esas cabeceras.
    fn descarta(servidor: &TcpStream, cabeceras: &[(&str, &str)]) -> Duration {
        let cabeceras: Vec<(String, String)> = cabeceras
            .iter()
            .map(|(n, v)| ((*n).to_owned(), (*v).to_owned()))
            .collect();
        let inicio = Instant::now();
        let mut lector = BufReader::new(servidor);
        descartar_cuerpo(servidor, &cabeceras, &mut lector);
        assert_eq!(
            servidor.read_timeout().unwrap(),
            Some(PLAZO_CONEXION),
            "el plazo de la conexión se repone"
        );
        inicio.elapsed()
    }

    #[test]
    fn descarta_hasta_el_largo_y_no_mas() {
        let (mut cliente, servidor) = conexion();
        cliente.write_all(b"abcd").unwrap();
        assert!(descarta(&servidor, &[("Content-Length", "4")]) < Duration::from_secs(1));
        assert!(descarta(&servidor, &[]) < Duration::from_secs(1));
    }

    #[test]
    fn sin_largo_no_espera_a_quien_ya_no_envia() {
        for transferencia in ["chunked", "gzip"] {
            let (mut cliente, servidor) = conexion();
            cliente.write_all(b"3\r\nabc\r\n0\r\n\r\n").unwrap();
            assert!(
                descarta(&servidor, &[("Transfer-Encoding", transferencia)])
                    < Duration::from_secs(1)
            );
        }
    }

    #[test]
    fn con_cabeceras_repetidas_no_se_fia_de_la_primera() {
        for cabeceras in [
            [("Content-Length", "0"), ("Content-Length", "4")],
            [("Transfer-Encoding", ""), ("Transfer-Encoding", "chunked")],
        ] {
            let (mut cliente, mut servidor) = conexion();
            cliente.write_all(b"abcd").unwrap();
            descarta(&servidor, &cabeceras);
            drop(cliente);
            let mut resto = Vec::new();
            servidor.read_to_end(&mut resto).unwrap();
            assert!(resto.is_empty(), "{cabeceras:?}: queda {resto:?}");
        }
    }

    #[test]
    fn un_cuerpo_sin_fin_se_deja_al_llegar_al_tope() {
        let (mut cliente, servidor) = conexion();
        let envio = std::thread::spawn(move || {
            let trozo = [b'x'; 8192];
            let mut enviado = 0;
            while cliente.write_all(&trozo).is_ok() {
                enviado += trozo.len();
            }
            enviado
        });
        assert!(descarta(&servidor, &[("Transfer-Encoding", "chunked")]) < PLAZO_DESCARTE);
        drop(servidor);
        assert!(envio.join().unwrap() >= MAX_DESCARTE);
    }

    #[test]
    fn enviar_de_byte_en_byte_no_alarga_el_descarte() {
        let (mut cliente, servidor) = conexion();
        let envio = std::thread::spawn(move || {
            // Más de lo que puede durar el descarte, pero no para siempre.
            for _ in 0..120 {
                if cliente.write_all(b"x").is_err() {
                    break;
                }
                std::thread::sleep(Duration::from_millis(100));
            }
        });
        let tardado = descarta(&servidor, &[("Content-Length", "1000000")]);
        drop(servidor);
        envio.join().unwrap();
        assert!(
            (PLAZO_DESCARTE..PLAZO_DESCARTE + Duration::from_secs(3)).contains(&tardado),
            "{tardado:?}"
        );
    }
}
