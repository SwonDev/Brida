//! En qué puertos de este Mac ya escucha alguien, también los servicios del sistema.
//!
//! `netstat` no sirve: desde macOS 27 sale vacío, y con código 0, si lo lanza un programa que no es de Apple. Aquí se prueba
//! a reservar cada puerto, que falla si lo tiene cualquiera, y a los que fallan se les llama: solo contesta quien escucha.

use std::io;
use std::net::{SocketAddr, TcpStream};
use std::time::Duration;

use crate::destino::{self, Propia};

/// De sobra para que conteste un servidor de este mismo Mac.
const PLAZO: Duration = Duration::from_millis(250);

/// Los puertos en los que escucha alguien, de menor a mayor.
///
/// # Errors
///
/// La causa del sistema si no se pueden abrir sockets: sin saberlo no se abre nada.
pub(crate) fn que_escuchan() -> io::Result<Vec<u16>> {
    let propias = destino::propias()?;
    let mut salida = Vec::new();
    for puerto in 1..=u16::MAX {
        let libre = se_reserva(libc::AF_INET, puerto)? && se_reserva(libc::AF_INET6, puerto)?;
        if !libre && escucha(&propias, puerto) {
            salida.push(puerto);
        }
    }
    Ok(salida)
}

/// Un puerto ocupado puede ser solo el lado local de una conexión que sale: a esos no se les puede llamar.
fn escucha(propias: &[Propia], puerto: u16) -> bool {
    propias.iter().any(|propia| {
        match TcpStream::connect_timeout(&SocketAddr::new(propia.ip, puerto), PLAZO) {
            Ok(_) => true,
            // Un servidor con la cola llena no contesta: cuenta como que escucha.
            Err(causa) => causa.kind() == io::ErrorKind::TimedOut,
        }
    })
}

/// ¿Se puede reservar el puerto en todas las direcciones de una familia? Se suelta al momento y no se llega a escuchar.
fn se_reserva(familia: libc::c_int, puerto: u16) -> io::Result<bool> {
    // SAFETY: `socket` no toma punteros; el descriptor se cierra abajo.
    let fd = unsafe { libc::socket(familia, libc::SOCK_STREAM, 0) };
    if fd < 0 {
        return Err(io::Error::last_os_error());
    }
    let reservado = if familia == libc::AF_INET {
        // SAFETY: `sockaddr_in` son enteros: en ceros es válido y significa «todas las direcciones».
        let mut donde: libc::sockaddr_in = unsafe { std::mem::zeroed() };
        donde.sin_family = familia_corta(familia);
        donde.sin_port = puerto.to_be();
        reservar(fd, &donde)
    } else {
        let solo_v6: libc::c_int = 1;
        // SAFETY: el valor es un entero vivo y se dice su tamaño.
        unsafe {
            libc::setsockopt(
                fd,
                libc::IPPROTO_IPV6,
                libc::IPV6_V6ONLY,
                (&raw const solo_v6).cast(),
                largo_de(&solo_v6),
            )
        };
        // SAFETY: `sockaddr_in6` son enteros: en ceros es válido y significa «todas las direcciones».
        let mut donde: libc::sockaddr_in6 = unsafe { std::mem::zeroed() };
        donde.sin6_family = familia_corta(familia);
        donde.sin6_port = puerto.to_be();
        reservar(fd, &donde)
    };
    // SAFETY: es el descriptor abierto arriba y no se usa después.
    unsafe { libc::close(fd) };
    Ok(reservado)
}

fn reservar<T>(fd: libc::c_int, donde: &T) -> bool {
    // SAFETY: `donde` es una dirección de la familia del socket, viva durante la llamada, y se dice su tamaño.
    unsafe { libc::bind(fd, std::ptr::from_ref(donde).cast(), largo_de(donde)) == 0 }
}

fn largo_de<T>(valor: &T) -> libc::socklen_t {
    libc::socklen_t::try_from(size_of_val(valor)).unwrap_or(0)
}

fn familia_corta(familia: libc::c_int) -> libc::sa_family_t {
    libc::sa_family_t::try_from(familia).unwrap_or(0)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::net::TcpListener;

    #[test]
    fn ve_a_quien_escucha_y_no_a_quien_sale() {
        let cuatro = TcpListener::bind("127.0.0.1:0").expect("IPv4");
        let seis = TcpListener::bind("[::1]:0").expect("IPv6");
        let puerto = |o: &TcpListener| o.local_addr().expect("puerto").port();
        let sale = TcpStream::connect(cuatro.local_addr().expect("puerto")).expect("conexión");
        let vistos = que_escuchan().expect("probar los puertos");
        assert!(vistos.contains(&puerto(&cuatro)), "IPv4: {vistos:?}");
        assert!(vistos.contains(&puerto(&seis)), "IPv6: {vistos:?}");
        let local = sale.local_addr().expect("puerto").port();
        assert!(
            !vistos.contains(&local),
            "{local} solo es el lado local de una conexión"
        );
    }
}
