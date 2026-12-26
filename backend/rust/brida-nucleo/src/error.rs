//! Error de dominio del núcleo: cada causa de fallo del producto es una variante tipada.

use std::fmt;
use std::io;
use std::path::PathBuf;

/// Fallos del núcleo de Brida: una variante por causa, con su contexto y su causa raíz.
///
/// No es exhaustiva a propósito: las unidades que porten órdenes pueden añadir variantes
/// sin romper a quien ya maneja las de antes.
#[non_exhaustive]
#[derive(Debug)]
pub enum Error {
    /// Una operación de disco o de entorno falló.
    Io {
        /// La operación que falló, en español.
        contexto: String,
        /// La causa de E/S envuelta.
        causa: io::Error,
    },
    /// El sistema de archivos no concede `flock`: típico de un volumen SMB.
    FlockNoSoportado {
        /// La ruta del archivo de cerrojo.
        ruta: PathBuf,
    },
    /// El cerrojo de la ruta lo tiene tomado otro proceso o hilo.
    CerrojoOcupado {
        /// La ruta del archivo de cerrojo.
        ruta: PathBuf,
    },
    /// La salida de un proceso superó el límite acordado.
    SalidaExcedida {
        /// El límite de bytes por flujo que se superó.
        limite: usize,
    },
    /// Falta una variable de entorno obligatoria.
    EntornoFaltante {
        /// El nombre de la variable que falta.
        variable: String,
    },
    /// La configuración del entorno no es válida: donde el import de Python lanza `RuntimeError`.
    Configuracion {
        /// El mensaje, el mismo que da el original.
        mensaje: String,
    },
    /// La operación necesita algo que aún solo existe en Python: quien llama deriva al original.
    NoPortado {
        /// Qué no se resuelve aquí.
        que: String,
    },
}

impl Error {
    /// Envuelve una causa de E/S con el contexto de la operación que falló.
    pub fn io(contexto: impl Into<String>, causa: io::Error) -> Self {
        Self::Io {
            contexto: contexto.into(),
            causa,
        }
    }

    /// La causa de E/S envuelta, si la hay.
    pub fn causa(&self) -> Option<&io::Error> {
        match self {
            Error::Io { causa, .. } => Some(causa),
            _ => None,
        }
    }
}

impl fmt::Display for Error {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Io { contexto, causa } => write!(f, "{contexto}: {causa}"),
            Self::FlockNoSoportado { ruta } => {
                write!(
                    f,
                    "el sistema de archivos no concede flock en {}",
                    ruta.display()
                )
            }
            Self::CerrojoOcupado { ruta } => {
                write!(f, "el cerrojo de {} está tomado", ruta.display())
            }
            Self::SalidaExcedida { limite } => {
                write!(f, "la salida del proceso superó {limite} bytes")
            }
            Self::EntornoFaltante { variable } => {
                write!(f, "falta la variable de entorno {variable}")
            }
            Self::Configuracion { mensaje } => f.write_str(mensaje),
            Self::NoPortado { que } => write!(f, "aún no está portado a Rust: {que}"),
        }
    }
}

impl std::error::Error for Error {
    fn source(&self) -> Option<&(dyn std::error::Error + 'static)> {
        match self {
            Self::Io { causa, .. } => Some(causa),
            _ => None,
        }
    }
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn el_display_muestra_el_contexto_y_la_causa() {
        let error = Error::io("al abrir el archivo", io::Error::other("no existe"));
        assert_eq!(error.to_string(), "al abrir el archivo: no existe");
        assert!(matches!(error, Error::Io { .. }));
    }

    #[test]
    fn la_source_devuelve_la_causa_envuelta() {
        let error = Error::io("al abrir", io::Error::other("fallo"));
        let fuente: Option<&(dyn std::error::Error + 'static)> = std::error::Error::source(&error);
        assert!(
            fuente.is_some(),
            "la causa envuelta debe quedar como source"
        );
    }
}
