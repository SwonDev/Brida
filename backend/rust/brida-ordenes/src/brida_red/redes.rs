//! Reconocer una red ya usada: la dirección física del anfitrión o del router por el que se llega a él,
//! o la dirección propia dentro del túnel. Se guardan en huellas.

use std::net::{IpAddr, SocketAddr, TcpStream, ToSocketAddrs as _};
use std::process::Command;
use std::sync::{LazyLock, mpsc};
use std::time::{Duration, Instant};

use regex::Regex;
use serde_json::{Map, Value};

use brida_nucleo::motores::paquete::sha256_hex;

use crate::harness::corre;

const MAX_REDES: usize = 12;
const PLAZO: Duration = Duration::from_secs(5);
/// Interfaces sin dirección física: cuenta la propia dentro del túnel.
const TUNELES: [&str; 4] = ["utun", "ipsec", "ppp", "lo"];

static RUTA: LazyLock<Option<Regex>> = LazyLock::new(|| {
    Regex::new(
        r"(?m)^\s*(?:gateway: (?P<salto>\d{1,3}(?:\.\d{1,3}){3})|interface: (?P<interfaz>[a-z0-9]+))$",
    )
    .ok()
});
static FISICA: LazyLock<Option<Regex>> =
    LazyLock::new(|| Regex::new(r" at ([0-9a-f]{1,2}(?::[0-9a-f]{1,2}){5}) on ").ok());

/// Las redes en las que un volumen ya se vio montado.
pub(super) fn conocidas(previo: &Map<String, Value>) -> Vec<String> {
    let redes = previo.get("redes").and_then(Value::as_array);
    redes
        .into_iter()
        .flatten()
        .filter_map(|red| red.as_str().map(str::to_owned))
        .collect()
}

/// Añade las huellas de la red en la que acaba de aparecer montado; se conservan las últimas.
pub(super) fn sumar(mut redes: Vec<String>, esta: Vec<String>) -> Vec<String> {
    redes.retain(|red| !esta.contains(red));
    redes.extend(esta);
    redes.split_off(redes.len().saturating_sub(MAX_REDES))
}

pub(super) fn huella(marca: &str) -> String {
    let mut texto = sha256_hex(marca.as_bytes());
    texto.truncate(16);
    texto
}

/// Las huellas de la red desde la que responde `host`, o `None` si no responde. El plazo incluye
/// resolver el nombre.
pub(super) fn alcanzar(host: &str, puerto: u16, plazo: Duration) -> Option<Vec<String>> {
    let limite = Instant::now() + plazo;
    let (envio, recibo) = mpsc::channel();
    let destino = (host.to_owned(), puerto);
    std::thread::spawn(move || {
        let _ = envio.send(conectar(&destino, limite));
    });
    let (remota, propia) = recibo
        .recv_timeout(limite.saturating_duration_since(Instant::now()))
        .ok()??;
    Some(hasta(remota.is_ipv4().then_some(remota), propia))
}

/// La primera dirección que responde, antes las de IPv4, y la propia desde la que se llega.
fn conectar(destino: &(String, u16), limite: Instant) -> Option<(IpAddr, IpAddr)> {
    let mut direcciones: Vec<SocketAddr> = destino.to_socket_addrs().ok()?.collect();
    direcciones.sort_by_key(SocketAddr::is_ipv6);
    direcciones.into_iter().find_map(|direccion| {
        let restante = limite.saturating_duration_since(Instant::now());
        if restante.is_zero() {
            return None;
        }
        let conexion = TcpStream::connect_timeout(&direccion, restante).ok()?;
        Some((direccion.ip(), conexion.local_addr().ok()?.ip()))
    })
}

fn salida(programa: &str, argumentos: &[&str]) -> String {
    let mut orden = Command::new(programa);
    orden.args(argumentos);
    corre(orden, PLAZO).map_or_else(|_| String::new(), |terminado| terminado.stdout)
}

/// El router por el que se llega a `destino` (ninguno si está en la misma red) y la interfaz.
fn camino(destino: &str) -> (Option<String>, String) {
    leer_camino(&salida("/sbin/route", &["-n", "get", destino]))
}

fn leer_camino(texto: &str) -> (Option<String>, String) {
    let (mut salto, mut interfaz) = (None, String::new());
    for captura in RUTA.iter().flat_map(|patron| patron.captures_iter(texto)) {
        if let Some(valor) = captura.name("salto") {
            salto = Some(valor.as_str().to_owned());
        }
        if let Some(valor) = captura.name("interfaz") {
            valor.as_str().clone_into(&mut interfaz);
        }
    }
    (salto, interfaz)
}

fn fisica(texto: &str) -> Option<String> {
    Some(FISICA.as_ref()?.captures(texto)?[1].to_owned())
}

/// `redes_hasta(remota, propia)`: con qué se reconoce la red desde la que se llega a `remota`
/// (`None` si no es IPv4).
fn hasta(remota: Option<IpAddr>, propia: IpAddr) -> Vec<String> {
    let remota = remota.map(|ip| ip.to_string());
    let (salto, interfaz) = remota.as_deref().map_or_default(camino);
    if TUNELES.iter().any(|tunel| interfaz.starts_with(tunel)) {
        return vec![huella(&format!("tunel {propia}"))];
    }
    let mut huellas = Vec::new();
    for equipo in [salto.or(remota), camino("default").0]
        .into_iter()
        .flatten()
    {
        if let Some(direccion) = fisica(&salida("/usr/sbin/arp", &["-n", &equipo])) {
            let esta = huella(&direccion);
            if !huellas.contains(&esta) {
                huellas.push(esta);
            }
        }
    }
    huellas
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn lee_el_camino_y_la_direccion_fisica() {
        let texto =
            "   route to: default\n    gateway: 192.0.2.1\n  interface: en0\n      flags: <UP>\n";
        assert_eq!(leer_camino(texto), (Some("192.0.2.1".into()), "en0".into()));
        let vecino = "   route to: 192.0.2.10\n  interface: bridge0\n";
        assert_eq!(leer_camino(vecino), (None, "bridge0".into()));
        assert_eq!(
            fisica("? (192.0.2.1) at 0:1a:2b:3c:4d:5e on en0 ifscope [ethernet]\n").as_deref(),
            Some("0:1a:2b:3c:4d:5e")
        );
        assert_eq!(fisica("? (192.0.2.1) at (incomplete) on en0\n"), None);
    }

    #[test]
    fn se_recuerdan_las_ultimas_redes_sin_repetir() {
        let redes = (0..MAX_REDES).map(|n| n.to_string()).collect();
        let suma = sumar(redes, vec!["1".into(), "nueva".into()]);
        assert_eq!(suma.len(), MAX_REDES);
        assert_eq!(suma[MAX_REDES - 2..], ["1", "nueva"]);
        assert_eq!(suma[0], "2");
    }

    #[test]
    fn un_servidor_de_este_mac_se_reconoce_y_uno_apagado_no_responde() {
        let oyente = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let puerto = oyente.local_addr().unwrap().port();
        assert_eq!(
            alcanzar("127.0.0.1", puerto, Duration::from_secs(1)),
            Some(vec![huella("tunel 127.0.0.1")])
        );
        // El que se acaba de soltar podría tomarlo otra prueba; en el 1 no escucha nadie.
        assert_eq!(alcanzar("127.0.0.1", 1, Duration::from_secs(1)), None);
    }
}
