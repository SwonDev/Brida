//! Por qué no se pudo hacer algo: un código fijo para quien lo lee por programa y los datos de su frase.

use std::fmt;
use std::io;
use std::path::Path;

use serde_json::{Map, Value};

/// Un fallo con su código y sus datos. La frase la pone [`crate::textos`] en el idioma de la persona.
#[derive(Debug, Clone, PartialEq)]
pub struct Fallo {
    codigo: &'static str,
    datos: Map<String, Value>,
}

/// Lo que devuelve todo lo que puede fallar en este crate.
pub(crate) type Hecho<T> = Result<T, Fallo>;

impl Fallo {
    /// Un fallo de los que tienen frase propia.
    #[must_use]
    pub fn nuevo(codigo: &'static str) -> Self {
        Self {
            codigo,
            datos: Map::new(),
        }
    }

    /// Algo que no debería pasar: `que` dice qué se estaba haciendo y `causa`, lo que contestó el sistema.
    pub(crate) fn interno(que: &str, causa: impl fmt::Display) -> Self {
        Self::nuevo("interno").con("que", format!("{que}: {causa}"))
    }

    /// Añade un dato.
    pub(crate) fn con(mut self, clave: &str, valor: impl Into<Value>) -> Self {
        self.datos.insert(clave.to_owned(), valor.into());
        self
    }

    /// Añade una ruta.
    pub(crate) fn en(self, ruta: &Path) -> Self {
        self.con("ruta", ruta.to_string_lossy().into_owned())
    }

    /// El código, estable entre versiones.
    pub fn codigo(&self) -> &'static str {
        self.codigo
    }

    /// Lo que se le dice a la persona, en `idioma`.
    #[must_use]
    pub fn mensaje(&self, idioma: &str) -> String {
        crate::textos::frase(self, idioma)
    }

    /// Los datos de la frase.
    pub fn datos(&self) -> &Map<String, Value> {
        &self.datos
    }
}

impl fmt::Display for Fallo {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(&crate::textos::frase(self, "es"))
    }
}

impl std::error::Error for Fallo {}

/// Traduce un fallo de disco, con lo que se estaba haciendo y dónde. Sin sitio tiene frase propia.
pub(crate) trait EnDisco<T> {
    fn en_disco(self, que: &str, ruta: &Path) -> Hecho<T>;
}

impl<T> EnDisco<T> for io::Result<T> {
    fn en_disco(self, que: &str, ruta: &Path) -> Hecho<T> {
        self.map_err(|causa| match causa.kind() {
            io::ErrorKind::StorageFull => Fallo::nuevo("sin_sitio").en(ruta),
            io::ErrorKind::PermissionDenied => Fallo::nuevo("sin_permiso").en(ruta),
            _ => Fallo::interno(que, causa).en(ruta),
        })
    }
}

impl From<brida_nucleo::Error> for Fallo {
    fn from(error: brida_nucleo::Error) -> Self {
        match error {
            brida_nucleo::Error::CerrojoOcupado { .. } => Self::nuevo("en_uso"),
            brida_nucleo::Error::Io { causa, .. } if causa.kind() == io::ErrorKind::StorageFull => {
                Self::nuevo("sin_sitio")
            }
            otro => Self::interno("al preparar las copias", otro),
        }
    }
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn el_disco_lleno_se_dice_con_palabras_tambien_al_guardar_las_tareas() {
        let lleno = io::Error::from(io::ErrorKind::StorageFull);
        let fallo = Fallo::from(brida_nucleo::Error::io("guardar", lleno));
        assert_eq!(fallo.codigo(), "sin_sitio");
        assert!(fallo.mensaje("zh-Hans").contains("磁盘"));
    }
}
