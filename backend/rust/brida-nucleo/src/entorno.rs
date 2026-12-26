//! El mundo del que se resuelven las rutas: variables de entorno, la cuenta, el directorio de
//! trabajo, la carpeta del backend y la raíz de volúmenes. Todo inyectable: una prueba lo construye
//! entero y ninguna pieza del núcleo lee `std::env` por su cuenta.

use std::collections::BTreeMap;

use crate::Error;
use crate::posix;
use crate::sistema;

/// Variables y datos de la cuenta con los que se resuelven las rutas.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Entorno {
    variables: BTreeMap<String, String>,
    home_canonico: String,
    cwd: String,
    backend: Option<String>,
    raiz_volumenes: String,
}

impl Entorno {
    /// Un entorno con estas variables y la carpeta de la cuenta según la base de cuentas
    /// (`pwd.getpwuid(os.getuid()).pw_dir`, que no depende de `$HOME`). Directorio de trabajo `/`,
    /// sin backend conocido y con los volúmenes en `/Volumes`.
    pub fn nuevo(variables: BTreeMap<String, String>, home_canonico: impl Into<String>) -> Self {
        Self {
            variables,
            home_canonico: home_canonico.into(),
            cwd: "/".to_owned(),
            backend: None,
            raiz_volumenes: "/Volumes".to_owned(),
        }
    }

    /// El entorno del proceso: sus variables, su directorio de trabajo y la cuenta de su `uid`.
    ///
    /// # Errors
    ///
    /// `EntornoFaltante` si la cuenta del proceso no tiene carpeta en la base de cuentas.
    pub fn del_proceso() -> Result<Self, Error> {
        let variables = std::env::vars().collect();
        let home = sistema::home_de_uid(sistema::uid()).ok_or_else(|| Error::EntornoFaltante {
            variable: "carpeta de la cuenta (getpwuid)".to_owned(),
        })?;
        let cwd = std::env::current_dir()
            .map_or_else(|_| "/".to_owned(), |d| d.to_string_lossy().into_owned());
        Ok(Self::nuevo(variables, home).con_cwd(cwd))
    }

    /// Sustituye el directorio de trabajo (para `abspath`).
    #[must_use]
    pub fn con_cwd(mut self, cwd: impl Into<String>) -> Self {
        self.cwd = cwd.into();
        self
    }

    /// La carpeta `backend` del original: de ella se deduce el checkout para los temporales de
    /// desarrollo, como `rutas.py` lo deduce de `__file__`.
    #[must_use]
    pub fn con_backend(mut self, backend: impl Into<String>) -> Self {
        self.backend = Some(backend.into());
        self
    }

    /// Sustituye la raíz de volúmenes (`/Volumes`); solo para pruebas.
    #[must_use]
    pub fn con_raiz_volumenes(mut self, raiz: impl Into<String>) -> Self {
        self.raiz_volumenes = raiz.into();
        self
    }

    /// Valor de una variable, como `os.environ.get`.
    pub fn var(&self, nombre: &str) -> Option<&str> {
        self.variables.get(nombre).map(String::as_str)
    }

    /// Valor de una variable si no está vacía (`os.environ.get(x) or …`).
    pub fn var_no_vacia(&self, nombre: &str) -> Option<&str> {
        self.var(nombre).filter(|v| !v.is_empty())
    }

    /// Todas las variables.
    pub fn variables(&self) -> &BTreeMap<String, String> {
        &self.variables
    }

    /// Carpeta de la cuenta según la base de cuentas.
    pub fn home_canonico(&self) -> &str {
        &self.home_canonico
    }

    /// Directorio de trabajo.
    pub fn cwd(&self) -> &str {
        &self.cwd
    }

    /// La carpeta `backend`, si se conoce.
    pub fn backend(&self) -> Option<&str> {
        self.backend.as_deref()
    }

    /// Raíz de volúmenes.
    pub fn raiz_volumenes(&self) -> &str {
        &self.raiz_volumenes
    }

    /// `os.path.expanduser("~")`: `HOME` si existe (aunque esté vacía); si no, la cuenta.
    pub fn home_para_expandir(&self) -> &str {
        self.var("HOME").unwrap_or(&self.home_canonico)
    }

    /// `os.path.expanduser(ruta)`.
    pub fn expandir(&self, ruta: &str) -> String {
        posix::expandir_usuario(ruta, self.home_para_expandir())
    }

    /// `os.path.abspath(ruta)`.
    pub fn absoluta(&self, ruta: &str) -> String {
        posix::absoluta(ruta, &self.cwd)
    }

    /// `os.path.realpath(ruta)`.
    pub fn real(&self, ruta: &str) -> String {
        posix::real(ruta, &self.cwd)
    }
}
