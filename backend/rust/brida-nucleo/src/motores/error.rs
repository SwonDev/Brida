//! Errores de dominio del registro y ciclo de vida de motores (`SinMotor`, `Aplazada` y
//! `VetosIlegibles` de `gestor_modelos/motores.py`).

use std::fmt;

/// Error de las operaciones del núcleo de motores.
#[non_exhaustive]
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ErrorMotor {
    /// Equivale a `motores.SinMotor`: motor ausente, configuración inválida, integridad fallida o
    /// restricción de canal/destino.
    SinMotor(String),
    /// Equivale a `motores.Aplazada`: la prueba no pudo ejecutarse ahora (memoria u otro trabajo
    /// en curso); no es culpa del motor.
    Aplazada(String),
    /// Equivale a `motores.VetosIlegibles`: `motores-malos.json` falta habiéndolo tenido, no se
    /// puede leer o no valida contra su esquema (fallo cerrado).
    VetosIlegibles(String),
    /// La operación depende de una pieza que aún vive solo en Python.
    NoPortado(String),
    /// Un fallo de red o una respuesta con otra forma: en el original es una excepción que no es
    /// de dominio (`HTTPError`, `URLError`, `ValueError`, `AttributeError`…).
    Red(String),
    /// Un fallo del sistema que en el original tampoco es de dominio: no se pudo lanzar una
    /// orden, se agotó su plazo (`OSError`, `TimeoutExpired`) o falta un almacenamiento que el
    /// original exige con `RuntimeError`.
    Sistema(String),
}

impl ErrorMotor {
    /// Código estable del contrato cuando existe (`"vetos"` para [`Self::VetosIlegibles`]).
    pub const fn codigo(&self) -> Option<&'static str> {
        match self {
            Self::VetosIlegibles(_) => Some("vetos"),
            _ => None,
        }
    }

    /// Mensaje legible de la causa.
    pub fn mensaje(&self) -> &str {
        match self {
            Self::SinMotor(m) | Self::Aplazada(m) | Self::VetosIlegibles(m) => m,
            Self::NoPortado(q) | Self::Red(q) | Self::Sistema(q) => q,
        }
    }

    /// Constructor breve de [`Self::SinMotor`].
    pub fn sin_motor(mensaje: impl Into<String>) -> Self {
        Self::SinMotor(mensaje.into())
    }

    /// Constructor breve de [`Self::Aplazada`].
    pub fn aplazada(mensaje: impl Into<String>) -> Self {
        Self::Aplazada(mensaje.into())
    }

    /// Constructor breve de [`Self::VetosIlegibles`].
    pub fn vetos_ilegibles(mensaje: impl Into<String>) -> Self {
        Self::VetosIlegibles(mensaje.into())
    }

    /// Constructor breve de [`Self::Red`].
    pub fn red(mensaje: impl Into<String>) -> Self {
        Self::Red(mensaje.into())
    }

    /// Constructor breve de [`Self::Sistema`].
    pub fn sistema(mensaje: impl Into<String>) -> Self {
        Self::Sistema(mensaje.into())
    }

    /// Constructor breve de [`Self::NoPortado`].
    pub fn no_portado(que: impl Into<String>) -> Self {
        Self::NoPortado(que.into())
    }
}

impl fmt::Display for ErrorMotor {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::SinMotor(m) | Self::Aplazada(m) | Self::VetosIlegibles(m) => f.write_str(m),
            Self::NoPortado(q) => write!(f, "aún no está portado a Rust: {q}"),
            Self::Red(q) | Self::Sistema(q) => f.write_str(q),
        }
    }
}

impl std::error::Error for ErrorMotor {}
