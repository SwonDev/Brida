//! Peticiones HTTP a los servicios de Brida en 127.0.0.1 (gestores y motores), sin proxy y con
//! un plazo total: lo que el backend hace con `urllib.request.urlopen`.
//!
//! Toda petición a un puerto con clave ([`crate::claves_motor`]) la lleva en
//! `Authorization: Bearer <clave>`.

use std::io::Read as _;
use std::time::Duration;

use serde_json::Value;

use crate::claves_motor;

/// Una petición a `http://127.0.0.1:<puerto><ruta>`.
pub(crate) struct Peticion<'a> {
    /// `GET` o `POST`.
    pub metodo: &'a str,
    /// La ruta con su barra inicial.
    pub ruta: &'a str,
    /// El plazo total de la petición.
    pub plazo: Duration,
    /// Cabeceras de más, como `Content-Type`. Con token del puente, su `Authorization` manda sobre
    /// la que vaya aquí.
    pub cabeceras: &'a [(&'a str, &'a str)],
    /// El cuerpo de un `POST` (vacío si no lleva).
    pub cuerpo: &'a [u8],
}

impl<'a> Peticion<'a> {
    /// Un `GET` sin cabeceras.
    pub(crate) const fn get(ruta: &'a str, plazo: Duration) -> Self {
        Self {
            metodo: "GET",
            ruta,
            plazo,
            cabeceras: &[],
            cuerpo: b"",
        }
    }

    /// Un `POST` con el cuerpo vacío, con el tipo que exigen los servidores de Brida
    /// ([`crate::acceso_local`]).
    pub(crate) const fn post(ruta: &'a str, plazo: Duration) -> Self {
        Self {
            metodo: "POST",
            ruta,
            plazo,
            cabeceras: &[("Content-Type", "application/json")],
            cuerpo: b"",
        }
    }
}

/// La respuesta de `urlopen`, con cualquier código: quien la pide lee el cuerpo entero antes de
/// cerrar y decide (para `urlopen`, lo que no es 2xx lanza `HTTPError`). Cerrar sin leer el cuerpo
/// de un error dejaba al servidor escribiendo en una conexión cerrada. `None` si no responde o vence
/// el plazo; el error dice cuál de las dos. El token, si lo hay, no viaja en una redirección: `ureq`
/// quita `Authorization` al seguirla, como `add_unredirected_header`.
fn enviar(
    puerto: u16,
    peticion: &Peticion<'_>,
    token: Option<&str>,
) -> Result<ureq::http::Response<ureq::Body>, ureq::Error> {
    let agente: ureq::Agent = ureq::Agent::config_builder()
        .timeout_global(Some(peticion.plazo))
        .http_status_as_error(false)
        .proxy(None)
        .build()
        .into();
    let url = format!("http://127.0.0.1:{puerto}{}", peticion.ruta);
    let autorizacion = token.map(|t| format!("Bearer {t}"));
    let cabeceras = peticion
        .cabeceras
        .iter()
        .filter(|(nombre, _)| {
            autorizacion.is_none() || !nombre.eq_ignore_ascii_case("authorization")
        })
        .copied()
        .chain(autorizacion.as_deref().map(|a| ("Authorization", a)));
    if peticion.metodo == "POST" {
        let mut p = agente.post(&url);
        for (nombre, valor) in cabeceras {
            p = p.header(nombre, valor);
        }
        p.send(peticion.cuerpo)
    } else {
        let mut p = agente.get(&url);
        for (nombre, valor) in cabeceras {
            p = p.header(nombre, valor);
        }
        p.call()
    }
}

/// El cuerpo de la respuesta si es 2xx; `None` si no responde, responde otra cosa o vence el plazo.
pub(crate) fn pedir(puerto: u16, peticion: &Peticion<'_>) -> Option<Vec<u8>> {
    let respuesta = enviar(puerto, peticion, claves_motor::leer(puerto).as_deref()).ok()?;
    let exito = respuesta.status().is_success();
    let mut cuerpo = Vec::new();
    respuesta
        .into_body()
        .into_reader()
        .read_to_end(&mut cuerpo)
        .ok()?;
    exito.then_some(cuerpo)
}

/// Por qué no hay respuesta.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum SinRespuesta {
    /// Nadie escucha, o lo que contesta no se entiende.
    Nadie,
    /// Alguien escucha y no contestó a tiempo, o la conexión se cortó a medias (`_tarda`). No dice que esté libre: con el
    /// Mac cargado, un servidor que está respondiendo pasa de su plazo.
    Tarda,
}

impl From<ureq::Error> for SinRespuesta {
    fn from(error: ureq::Error) -> Self {
        match error {
            ureq::Error::Timeout(_) => Self::Tarda,
            ureq::Error::Io(e) if e.kind() != std::io::ErrorKind::ConnectionRefused => Self::Tarda,
            _ => Self::Nadie,
        }
    }
}

/// `urlopen(…)` con su `HTTPError`: el código y el cuerpo entero, sea cual sea el código, o por qué no hay respuesta.
pub(crate) fn contestar(
    puerto: u16,
    peticion: &Peticion<'_>,
) -> Result<(u16, Vec<u8>), SinRespuesta> {
    let respuesta = enviar(puerto, peticion, claves_motor::leer(puerto).as_deref())?;
    let codigo = respuesta.status().as_u16();
    Ok((codigo, respuesta.into_body().read_to_vec()?))
}

/// `urlopen(…)` sin leer el cuerpo: el código y el cuerpo por leer, para quien lo procesa a trozos
/// (un stream SSE). Quien recibe un código que no es 2xx lee el cuerpo antes de soltarlo. `None` si
/// no responde o vence el plazo, que cuenta para la petición entera.
pub(crate) fn abrir(puerto: u16, peticion: &Peticion<'_>) -> Option<(u16, impl std::io::Read)> {
    let respuesta = enviar(puerto, peticion, claves_motor::leer(puerto).as_deref()).ok()?;
    let codigo = respuesta.status().as_u16();
    Some((codigo, respuesta.into_body().into_reader()))
}

/// `urlopen(url, timeout=…).status == 200`: si el `GET` responde exactamente 200, sin leer el cuerpo.
pub(crate) fn responde_200(puerto: u16, ruta: &str, plazo: Duration) -> bool {
    codigo(puerto, &Peticion::get(ruta, plazo)) == Some(200)
}

/// `urlopen(…).status`: `None` si no responde, vence el plazo o no es 2xx. El cuerpo se lee y se
/// descarta antes de cerrar, para que el servidor no encuentre la conexión cerrada a mitad de la
/// respuesta (con `urllib` también lo escribe entero antes de que se cierre).
pub(crate) fn codigo(puerto: u16, peticion: &Peticion<'_>) -> Option<u16> {
    let respuesta = enviar(puerto, peticion, claves_motor::leer(puerto).as_deref()).ok()?;
    let codigo = respuesta.status();
    let _ = respuesta.into_body().read_to_vec();
    codigo.is_success().then_some(codigo.as_u16())
}

/// Lo que se sabe de un servidor tras preguntarle ([`preguntar`]).
pub(crate) enum Contacto {
    /// Contestó 200, con su cuerpo.
    Atiende(Vec<u8>),
    /// Nadie escucha, o lo que contesta no es un 200.
    Nadie,
    /// Alguien escucha y no contestó ([`SinRespuesta::Tarda`]).
    Tarda,
}

/// Un `GET` que distingue al que no está del que tarda.
pub(crate) fn preguntar(puerto: u16, ruta: &str, plazo: Duration) -> Contacto {
    match contestar(puerto, &Peticion::get(ruta, plazo)) {
        Ok((200, cuerpo)) => Contacto::Atiende(cuerpo),
        Ok(_) | Err(SinRespuesta::Nadie) => Contacto::Nadie,
        Err(SinRespuesta::Tarda) => Contacto::Tarda,
    }
}

/// `get(url)` del backend: el JSON de la respuesta, o `None` si no responde, no es JSON o es
/// `null` (que el original tampoco distingue de «no responde»).
pub(crate) fn json(puerto: u16, peticion: &Peticion<'_>) -> Option<Value> {
    let cuerpo = pedir(puerto, peticion)?;
    serde_json::from_slice::<Value>(&cuerpo)
        .ok()
        .filter(|valor| !valor.is_null())
}

#[cfg(test)]
mod pruebas {
    use std::io::{BufRead as _, BufReader, Write as _};
    use std::net::TcpListener;
    use std::time::Duration;

    use super::{Contacto, Peticion, enviar};

    /// Un servidor de una sola petición que devuelve las cabeceras recibidas y responde 200.
    fn servidor() -> (u16, std::thread::JoinHandle<Vec<String>>) {
        let escucha = TcpListener::bind("127.0.0.1:0").expect("puerto efímero");
        let puerto = escucha.local_addr().expect("dirección").port();
        let hilo = std::thread::spawn(move || {
            let (mut conexion, _) = escucha.accept().expect("conexión");
            let mut lector = BufReader::new(conexion.try_clone().expect("clon"));
            let mut lineas = Vec::new();
            loop {
                let mut linea = String::new();
                lector.read_line(&mut linea).expect("línea");
                if linea.trim_end().is_empty() {
                    break;
                }
                lineas.push(linea.trim_end().to_owned());
            }
            conexion
                .write_all(b"HTTP/1.1 200 OK\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
                .expect("respuesta");
            lineas
        });
        (puerto, hilo)
    }

    /// Un corte no es «no hay nadie»: tomarlo por eso apagaba un modelo que podía estar contestando.
    #[test]
    fn solo_no_hay_nadie_si_el_puerto_rechaza_la_conexion() {
        let escucha = TcpListener::bind("127.0.0.1:0").expect("puerto efímero");
        let puerto = escucha.local_addr().expect("dirección").port();
        let preguntar = || super::preguntar(puerto, "/health", Duration::from_secs(5));
        for a_medias in ["", "HTTP/1.1 200 OK\r\nContent-Length: 9\r\n\r\n{"] {
            std::thread::scope(|hilos| {
                hilos.spawn(|| {
                    let (mut conexion, _) = escucha.accept().expect("conexión");
                    let mut lector = BufReader::new(conexion.try_clone().expect("clon"));
                    let mut linea = String::new();
                    while lector.read_line(&mut linea).expect("línea") > 2 {
                        linea.clear();
                    }
                    conexion.write_all(a_medias.as_bytes()).expect("a medias");
                });
                assert!(matches!(preguntar(), Contacto::Tarda), "{a_medias:?}");
            });
        }
        drop(escucha);
        // Un programa que otra prueba esté lanzando tiene, hasta su `exec`, una copia de `escucha`: se espera a que la suelte.
        let limite = std::time::Instant::now() + Duration::from_secs(20);
        while !matches!(preguntar(), Contacto::Nadie) {
            assert!(
                std::time::Instant::now() < limite,
                "nadie escucha ya en {puerto}"
            );
        }
    }

    fn autorizaciones(lineas: &[String]) -> Vec<String> {
        lineas
            .iter()
            .filter(|l| l.to_ascii_lowercase().starts_with("authorization:"))
            .cloned()
            .collect()
    }

    #[test]
    fn el_token_manda_sobre_la_autorizacion_de_la_peticion() {
        let (puerto, hilo) = servidor();
        let cabeceras = [("authorization", "Bearer otro"), ("X-Prueba", "1")];
        let peticion = Peticion {
            cabeceras: &cabeceras,
            ..Peticion::get("/health", Duration::from_secs(5))
        };
        assert!(enviar(puerto, &peticion, Some("secreto")).is_ok());
        let lineas = hilo.join().expect("hilo");
        assert_eq!(autorizaciones(&lineas), ["authorization: Bearer secreto"]);
        assert!(lineas.iter().any(|l| l == "x-prueba: 1"));
    }

    #[test]
    fn sin_token_la_peticion_va_tal_cual() {
        let (puerto, hilo) = servidor();
        assert!(enviar(puerto, &Peticion::get("/", Duration::from_secs(5)), None).is_ok());
        assert_eq!(
            autorizaciones(&hilo.join().expect("hilo")),
            Vec::<String>::new()
        );
    }
}
