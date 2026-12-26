//! La clave con la que una tarea demuestra a Brida que es ella.
//!
//! La puerta de cada tarea está en un puerto de este Mac, y a un puerto llega cualquier programa. Se hace una cada vez que se abre, solo
//! la recibe su programa y nunca va en sus argumentos, que ve cualquier cuenta con `ps`. Al cerrarse deja de valer.

use std::fmt::Write as _;
use std::fs::File;
use std::hint::black_box;
use std::io::{self, Read as _};

use base64::Engine as _;
use base64::engine::general_purpose::STANDARD;

/// El nombre con el que se presenta ante el paso a internet. Es lo mismo cuál sea: lo que cuenta es la clave.
const NOMBRE: &str = "brida";

/// Una clave de 256 bits. No se puede escribir por descuido en un mensaje: `Debug` no la enseña y no tiene `Display`.
#[derive(Clone)]
pub(crate) struct Secreto(String);

impl std::fmt::Debug for Secreto {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("Secreto")
    }
}

impl Secreto {
    pub(crate) fn nuevo() -> io::Result<Self> {
        let mut azar = [0_u8; 32];
        File::open("/dev/urandom")?.read_exact(&mut azar)?;
        Ok(Self(azar.iter().fold(String::new(), |mut clave, byte| {
            let _ = write!(clave, "{byte:02x}");
            clave
        })))
    }

    /// Para dárselo a su programa.
    pub(crate) fn valor(&self) -> &str {
        &self.0
    }

    /// La dirección de su puerta para quien solo admite una dirección: la clave va al principio de la ruta.
    pub(crate) fn direccion(&self, puerto: u16) -> String {
        format!("http://127.0.0.1:{puerto}/{}", self.0)
    }

    /// La del paso a internet, con la clave como la de cualquier proxy.
    pub(crate) fn proxy(&self, puerto: u16) -> String {
        format!("http://{NOMBRE}:{}@127.0.0.1:{puerto}", self.0)
    }

    /// Lo que queda de `ruta` tras la clave, si empieza por ella.
    pub(crate) fn tras_la_clave<'a>(&self, ruta: &'a str) -> Option<&'a str> {
        let (dicha, _) = ruta.strip_prefix('/')?.split_once('/')?;
        iguales(dicha, &self.0).then(|| &ruta[1 + dicha.len()..])
    }

    /// Si la cabecera `Authorization` la trae.
    pub(crate) fn autoriza(&self, cabecera: &str) -> bool {
        credencial(cabecera, "bearer").is_some_and(|dicha| iguales(dicha, &self.0))
    }

    /// Si la trae la cabecera `Proxy-Authorization`.
    pub(crate) fn autoriza_al_proxy(&self, cabecera: &str) -> bool {
        let buena = STANDARD.encode(format!("{NOMBRE}:{}", self.0));
        credencial(cabecera, "basic").is_some_and(|dicha| iguales(dicha, &buena))
    }
}

/// Lo que va detrás del tipo de credencial, si es de ese tipo.
fn credencial<'a>(cabecera: &'a str, tipo: &str) -> Option<&'a str> {
    let (suyo, dicha) = cabecera.split_once(' ')?;
    suyo.eq_ignore_ascii_case(tipo).then(|| dicha.trim())
}

/// Tarda lo mismo acierte los caracteres que acierte: así no se puede ir adivinando de uno en uno.
fn iguales(dicha: &str, buena: &str) -> bool {
    let distintos = dicha
        .bytes()
        .zip(buena.bytes())
        .fold(0_u8, |distintos, (a, b)| black_box(distintos | (a ^ b)));
    dicha.len() == buena.len() && black_box(distintos) == 0
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn cada_una_es_distinta_y_no_se_escribe_por_descuido() {
        let (una, otra) = (
            Secreto::nuevo().expect("azar"),
            Secreto::nuevo().expect("azar"),
        );
        assert_eq!(una.valor().len(), 64);
        assert_ne!(una.valor(), otra.valor());
        assert_eq!(format!("{una:?}"), "Secreto");
    }

    #[test]
    fn solo_vale_la_suya_y_entera() {
        let (suya, otra) = (Secreto("abc1".to_owned()), Secreto("abc2".to_owned()));
        assert_eq!(suya.tras_la_clave("/abc1/brida/mcp"), Some("/brida/mcp"));
        for ruta in [
            "/abc2/brida/mcp",
            "/abc/brida/mcp",
            "/abc11/x",
            "//brida/mcp",
            "/brida/mcp",
            "/abc1",
            "abc1/x",
            "",
        ] {
            assert_eq!(suya.tras_la_clave(ruta), None, "{ruta}");
        }
        assert!(suya.autoriza("Bearer abc1") && suya.autoriza("bearer  abc1"));
        for cabecera in ["Bearer abc2", "Bearer abc", "Bearer ", "abc1", "Basic abc1"] {
            assert!(!suya.autoriza(cabecera), "{cabecera}");
        }
        let como_proxy =
            |s: &Secreto| format!("Basic {}", STANDARD.encode(format!("brida:{}", s.0)));
        assert!(suya.autoriza_al_proxy(&como_proxy(&suya)));
        assert!(!suya.autoriza_al_proxy(&como_proxy(&otra)));
        assert!(!suya.autoriza_al_proxy("Basic abc1") && !suya.autoriza_al_proxy("Bearer abc1"));
    }
}
