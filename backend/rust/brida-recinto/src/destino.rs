//! A dónde quiere salir una tarea: un nombre y un puerto, y qué direcciones no se alcanzan nunca.

use std::fmt;
use std::io;
use std::net::{IpAddr, Ipv4Addr, Ipv6Addr, SocketAddr, ToSocketAddrs as _};
use std::str::FromStr;

/// Un servidor de internet, tal como lo pide el programa y lo ve la persona.
#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub struct Destino {
    nombre: String,
    puerto: u16,
}

/// El texto no nombra un servidor.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct DestinoInvalido;

impl fmt::Display for DestinoInvalido {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str("invalid destination")
    }
}

impl std::error::Error for DestinoInvalido {}

impl Destino {
    /// Un destino con el nombre en su forma única: minúsculas, sin el punto final y solo con letras de dominio. Un nombre con
    /// otras letras llega ya escrito como `xn--…`, y así se enseña: dos que se parecen no se confunden.
    ///
    /// # Errors
    ///
    /// [`DestinoInvalido`] si no es un nombre de dominio ni una dirección.
    pub fn nuevo(nombre: &str, puerto: u16) -> Result<Self, DestinoInvalido> {
        let sin_corchetes = nombre
            .strip_prefix('[')
            .and_then(|n| n.strip_suffix(']'))
            .unwrap_or(nombre);
        if let Ok(ip) = sin_corchetes.parse::<IpAddr>() {
            return Self::con(ip.to_string(), puerto);
        }
        let limpio = nombre
            .strip_suffix('.')
            .unwrap_or(nombre)
            .to_ascii_lowercase();
        let etiqueta_valida = |e: &str| {
            !e.is_empty()
                && e.len() <= 63
                && !e.starts_with('-')
                && e.bytes()
                    .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_'))
        };
        // `0x7f.1` y `2130706433` también son direcciones para el sistema: un dominio no acaba en una etiqueta numérica.
        let ultima_es_numero = limpio
            .rsplit('.')
            .next()
            .is_some_and(|e| e.starts_with(|c: char| c.is_ascii_digit()));
        if limpio.len() > 253 || ultima_es_numero || !limpio.split('.').all(etiqueta_valida) {
            return Err(DestinoInvalido);
        }
        Self::con(limpio, puerto)
    }

    fn con(nombre: String, puerto: u16) -> Result<Self, DestinoInvalido> {
        if puerto == 0 {
            return Err(DestinoInvalido);
        }
        Ok(Self { nombre, puerto })
    }

    /// El dominio o la dirección.
    #[must_use]
    pub fn nombre(&self) -> &str {
        &self.nombre
    }

    /// El puerto.
    #[must_use]
    pub fn puerto(&self) -> u16 {
        self.puerto
    }

    /// Lo que espera un servidor sin cifrar en su cabecera `Host`.
    pub(crate) fn anfitrion(&self) -> String {
        match (self.nombre.contains(':'), self.puerto) {
            (false, 80) => self.nombre.clone(),
            (true, 80) => format!("[{}]", self.nombre),
            (false, puerto) => format!("{}:{puerto}", self.nombre),
            (true, puerto) => format!("[{}]:{puerto}", self.nombre),
        }
    }

    /// Las direcciones a las que se puede conectar. Se resuelve una sola vez y se conecta a lo que sale de aquí: si se
    /// volviera a preguntar, el dominio podría contestar otra cosa.
    ///
    /// # Errors
    ///
    /// `PermissionDenied` si solo lleva a este Mac o a la red de la persona; si no, lo que diga la resolución.
    pub(crate) fn direcciones(&self) -> io::Result<Vec<SocketAddr>> {
        let todas: Vec<SocketAddr> = (self.nombre.as_str(), self.puerto)
            .to_socket_addrs()
            // La biblioteca no dice de qué clase es este fallo: el nombre no existe o no hay red.
            .map_err(|causa| io::Error::new(io::ErrorKind::AddrNotAvailable, causa))?
            .collect();
        let propias = propias()?;
        let publicas: Vec<SocketAddr> = todas
            .into_iter()
            .filter(|d| se_alcanza(d.ip(), &propias))
            .collect();
        if publicas.is_empty() {
            return Err(io::Error::from(io::ErrorKind::PermissionDenied));
        }
        Ok(publicas)
    }
}

/// Como se escribe y se guarda: el puerto solo sale si no es uno de los de la web.
impl fmt::Display for Destino {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        let v6 = self.nombre.contains(':');
        match (v6, matches!(self.puerto, 80 | 443)) {
            (false, true) => f.write_str(&self.nombre),
            (true, true) => write!(f, "[{}]", self.nombre),
            (false, false) => write!(f, "{}:{}", self.nombre, self.puerto),
            (true, false) => write!(f, "[{}]:{}", self.nombre, self.puerto),
        }
    }
}

/// `dominio` o `dominio:puerto`; sin puerto, el de la web segura.
impl FromStr for Destino {
    type Err = DestinoInvalido;

    fn from_str(texto: &str) -> Result<Self, Self::Err> {
        if let Some((nombre, puerto)) = texto.rsplit_once(':')
            && !puerto.ends_with(']')
            && (!nombre.contains(':') || nombre.ends_with(']'))
        {
            return Self::nuevo(nombre, puerto.parse().map_err(|_| DestinoInvalido)?);
        }
        Self::nuevo(texto, 443)
    }
}

/// ¿Se puede ir a `ip` desde una tarea? Solo si es de internet y no de este Mac ni de su red, se escriba como se escriba.
fn se_alcanza(ip: IpAddr, propias: &[Propia]) -> bool {
    let es_de_casa = |ip: IpAddr| propias.iter().any(|propia| propia.alcanza(ip));
    es_publica(ip) && !es_de_casa(ip) && !v4_dentro(ip).is_some_and(|v4| es_de_casa(v4.into()))
}

/// ¿Es una dirección de internet? Todo lo demás es este Mac, la red de la persona o algo reservado (RFC 6890).
fn es_publica(ip: IpAddr) -> bool {
    match ip {
        IpAddr::V4(v4) => es_publica_v4(v4),
        IpAddr::V6(v6) => es_publica_v6(v6),
    }
}

fn es_publica_v4(ip: Ipv4Addr) -> bool {
    let [a, b, c, _] = ip.octets();
    !(ip.is_private()
        || ip.is_loopback()
        || ip.is_link_local()
        || ip.is_documentation()
        || a == 0
        || a >= 224
        || (a == 100 && (64..128).contains(&b))
        || (a == 192 && b == 0 && c == 0)
        || (a == 192 && b == 88 && c == 99)
        || (a == 198 && (18..20).contains(&b)))
}

fn es_publica_v6(ip: Ipv6Addr) -> bool {
    let partes = ip.segments();
    if let Some(v4) = v4_dentro(ip.into()) {
        return es_publica_v4(v4);
    }
    match (partes[0], partes[1]) {
        // NAT64 de uso local, Teredo, documentación y pruebas.
        (0x64, 0xff9b) | (0x2001, 0..=0x1ff | 0xdb8) => false,
        // Solo `2000::/3` es internet: fuera quedan loopback, IPv4 metida en IPv6, enlace local, privadas y multidifusión.
        (alto, _) => alto & 0xe000 == 0x2000,
    }
}

/// La dirección IPv4 que llevan dentro las de NAT64 (`64:ff9b::/96`) y 6to4 (`2002::/16`): es a la que se llega.
fn v4_dentro(ip: IpAddr) -> Option<Ipv4Addr> {
    let IpAddr::V6(v6) = ip else {
        return None;
    };
    let desde = match v6.segments() {
        [0x64, 0xff9b, 0, 0, 0, 0, ..] => 12,
        [0x2002, ..] => 2,
        _ => return None,
    };
    let bytes = v6.octets();
    bytes[desde..]
        .first_chunk::<4>()
        .copied()
        .map(Ipv4Addr::from)
}

/// Una dirección de este Mac y la red a la que está conectada.
#[derive(Debug, Clone, Copy)]
pub(crate) struct Propia {
    pub(crate) ip: IpAddr,
    mascara: Option<IpAddr>,
}

impl Propia {
    /// ¿Es `otra` este Mac o un equipo de su misma red? Con IPv6, la impresora de casa también tiene una dirección pública.
    fn alcanza(&self, otra: IpAddr) -> bool {
        if self.ip == otra {
            return true;
        }
        match (self.ip, self.mascara, otra) {
            (IpAddr::V4(mia), Some(IpAddr::V4(mascara)), IpAddr::V4(otra)) => {
                let red = u32::from(mascara);
                // Una red privada virtual que se queda con todo no es la red de casa.
                red.leading_ones() >= 8 && u32::from(mia) & red == u32::from(otra) & red
            }
            (IpAddr::V6(mia), Some(IpAddr::V6(mascara)), IpAddr::V6(otra)) => {
                let red = u128::from(mascara);
                red.leading_ones() >= 32 && u128::from(mia) & red == u128::from(otra) & red
            }
            _ => false,
        }
    }
}

/// Las direcciones de este Mac: una pública también lleva a sus servidores.
///
/// # Errors
///
/// La causa del sistema: sin saberlas no se sale.
pub(crate) fn propias() -> io::Result<Vec<Propia>> {
    let mut lista: *mut libc::ifaddrs = std::ptr::null_mut();
    // SAFETY: `lista` es un puntero válido donde la función deja la cabeza de la lista.
    if unsafe { libc::getifaddrs(&raw mut lista) } != 0 {
        return Err(io::Error::last_os_error());
    }
    let mut salida = Vec::new();
    let mut actual = lista;
    // SAFETY: cada nodo lo ha creado `getifaddrs` y sigue vivo hasta `freeifaddrs`.
    while let Some(nodo) = unsafe { actual.as_ref() } {
        // La máscara puede venir sin familia: es la de su dirección.
        if let Some((familia, ip)) = familia_de(nodo.ifa_addr)
            .and_then(|familia| Some((familia, direccion(nodo.ifa_addr, familia)?)))
        {
            salida.push(Propia {
                ip,
                mascara: direccion(nodo.ifa_netmask, familia),
            });
        }
        actual = nodo.ifa_next;
    }
    // SAFETY: es la misma lista que devolvió `getifaddrs`, y no se usa después.
    unsafe { libc::freeifaddrs(lista) };
    Ok(salida)
}

fn familia_de(ptr: *const libc::sockaddr) -> Option<i32> {
    // SAFETY: es nulo o apunta a un `sockaddr` de la lista de `getifaddrs`.
    Some(i32::from(unsafe { ptr.as_ref() }?.sa_family))
}

/// La dirección IP de un `sockaddr` del sistema, leído como de `familia`.
fn direccion(ptr: *const libc::sockaddr, familia: i32) -> Option<IpAddr> {
    // SAFETY: es nulo o apunta a un `sockaddr` de la lista de `getifaddrs`.
    let ocupa = usize::from(unsafe { ptr.as_ref() }?.sa_len);
    // macOS recorta las máscaras: se copia lo que haya y el resto son ceros.
    let mut entera = [0_u8; size_of::<libc::sockaddr_in6>()];
    let ocupa = ocupa.min(entera.len());
    // SAFETY: el sistema dice que hay `sa_len` bytes, y en `entera` caben.
    unsafe { std::ptr::copy_nonoverlapping(ptr.cast(), entera.as_mut_ptr(), ocupa) };
    match familia {
        // `sin_addr` está en el byte 4 y `sin6_addr`, en el 8.
        libc::AF_INET => Some(Ipv4Addr::from(entera[4..8].first_chunk::<4>().copied()?).into()),
        libc::AF_INET6 => Some(Ipv6Addr::from(entera[8..24].first_chunk::<16>().copied()?).into()),
        _ => None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn un_nombre_tiene_una_sola_forma() {
        for (pedido, visto) in [
            ("Registry.NPMJS.org.", "registry.npmjs.org"),
            ("github.com:22", "github.com:22"),
            ("github.com:443", "github.com"),
            ("[2606:4700::1111]:853", "[2606:4700::1111]:853"),
            ("1.1.1.1", "1.1.1.1"),
        ] {
            let destino: Destino = pedido.parse().expect(pedido);
            assert_eq!(destino.to_string(), visto, "{pedido}");
            assert_eq!(
                visto.parse(),
                Ok(destino),
                "{visto} no se vuelve a leer igual"
            );
        }
        for malo in [
            "",
            ".",
            "a..b",
            "exa mple.com",
            "ejemplo.com/x",
            "usuario@ejemplo.com",
            "ñandú.es",
            "-a.com",
            "a.com:0",
            "a.com:99999",
            "0x7f.1",
            "2130706433",
            "127.1",
            "a\r\nb.com",
        ] {
            assert_eq!(malo.parse::<Destino>(), Err(DestinoInvalido), "{malo:?}");
        }
    }

    #[test]
    fn solo_internet_es_internet() {
        for ip in [
            "127.0.0.1",
            "0.0.0.0",
            "10.1.2.3",
            "172.16.0.1",
            "192.168.1.1",
            "169.254.169.254",
            "100.64.0.1",
            "224.0.0.1",
            "255.255.255.255",
            "198.18.0.1",
            "::",
            "::1",
            "::ffff:127.0.0.1",
            "::ffff:8.8.8.8",
            "fe80::1",
            "fd00::1",
            "ff02::1",
            "64:ff9b::7f00:1",
            "64:ff9b::c0a8:101",
            "2002:7f00:1::",
            "2001::1",
            "2001:db8::1",
        ] {
            assert!(!es_publica(ip.parse().expect(ip)), "{ip} no es de internet");
        }
        for ip in [
            "1.1.1.1",
            "104.16.0.35",
            "2606:4700::1111",
            "64:ff9b::101:101",
            "2001:4860:4860::8888",
        ] {
            assert!(es_publica(ip.parse().expect(ip)), "{ip} es de internet");
        }
    }

    #[test]
    fn un_nombre_que_lleva_a_este_mac_no_pasa() {
        let destino = Destino::nuevo("localhost", 443).expect("nombre válido");
        let error = destino.direcciones().expect_err("localhost es este Mac");
        assert_eq!(error.kind(), io::ErrorKind::PermissionDenied);
        assert!(
            propias()
                .expect("interfaces")
                .iter()
                .any(|p| p.ip == Ipv4Addr::LOCALHOST
                    && p.mascara == Some(Ipv4Addr::new(255, 0, 0, 0).into())),
            "no ve las direcciones de este Mac"
        );
    }

    #[test]
    fn un_equipo_de_la_misma_red_no_es_internet_aunque_su_direccion_sea_publica() {
        let ip = |texto: &str| texto.parse::<IpAddr>().expect(texto);
        let casa = Propia {
            ip: ip("2a0c:5a80:1:2::10"),
            mascara: Some(ip("ffff:ffff:ffff:ffff::")),
        };
        assert!(
            casa.alcanza(ip("2a0c:5a80:1:2::99")),
            "la impresora de casa"
        );
        assert!(!casa.alcanza(ip("2a0c:5a80:1:3::99")), "otra red");
        let oficina = Propia {
            ip: ip("88.1.2.3"),
            mascara: Some(ip("255.255.255.0")),
        };
        for forma in ["88.1.2.200", "64:ff9b::5801:2c8", "2002:5801:2c8::1"] {
            assert!(
                !se_alcanza(ip(forma), &[oficina]),
                "{forma} está en la oficina"
            );
            assert!(se_alcanza(ip(forma), &[casa]), "{forma} es de internet");
        }
        assert!(oficina.alcanza(ip("88.1.2.200")) && !oficina.alcanza(ip("88.1.3.1")));
        let tunel = Propia {
            ip: ip("88.1.2.3"),
            mascara: Some(ip("0.0.0.0")),
        };
        assert!(
            !tunel.alcanza(ip("1.1.1.1")),
            "un túnel cerraría internet entero"
        );
    }
}
