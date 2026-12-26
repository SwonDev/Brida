//! `hf.py`: lo que `recomendaciones.calcular` usa del cliente de Hugging Face. La información
//! reducida de un repo ([`Info`]), su clasificación, la elección de archivos y cuantizaciones y,
//! en [`red`], las consultas a la API con la política de claves, redirecciones y reintentos.
//!
//! Un valor de la API con un tipo que el original no espera (una etiqueta que no es texto, un
//! tamaño que no es un entero…) hace lanzar al original una excepción cuyo texto solo él
//! reproduce: aquí devuelve [`Fallo::Original`] y el cálculo deriva.

mod clasificar;
mod elegir;
mod evaluaciones;
mod modelo;
pub mod red;
mod tareas;

use serde_json::{Map, Value};

pub use clasificar::{Clasificacion, clasificar};
pub use elegir::{
    Grupo, PERMITIDOS, PROHIBIDOS, Plan, clave_preferencia, coincide, cuantizacion,
    elegir_archivos, elegir_mmproj, familia, grupos_gguf, patron_literal,
};
pub use evaluaciones::{evaluaciones, repo_valido, resultados};
pub use modelo::{
    citar, completar_config, info_modelo, listar, validar_repo, validar_revision, validar_ruta,
};

use crate::estado::Fallo;

/// `hf_tareas.clasificar(info)`: la taxonomía que usa [`clasificar`], para las pruebas.
///
/// # Errors
///
/// `ErrorHf::Original` si una expresión regular fija no compila.
pub fn clasificar_tarea(info: &Info) -> Result<Value, ErrorHf> {
    Ok(tareas::clasificar(info)?.valor())
}

/// La clase de Python de una respuesta que pasa del tope: falla ese contenido, no el servicio.
pub const EXCESIVA: &str = "RespuestaExcesiva";

/// Un error de `hf` que el llamante ve: el de una excepción del original con texto propio, o la
/// derivación.
#[derive(Debug, Clone, PartialEq, Eq)]
#[non_exhaustive]
pub enum ErrorHf {
    /// `ValueError(mensaje)`.
    Valor(String),
    /// `NoCabe(mensaje)`, subclase de `ValueError`.
    NoCabe(String),
    /// `ErrorHf(mensaje)`, sin código HTTP.
    Hf(String),
    /// Un error HTTP o de tamaño: `AccesoDenegado`, `NoEncontrado` o `ErrorRemoto`.
    Remoto {
        /// La clase de Python.
        clase: &'static str,
        /// `str(e)`.
        mensaje: String,
        /// `e.codigo`.
        codigo: Option<u16>,
    },
    /// `ErrorRed`: no se pudo conectar agotados los reintentos. Su texto lleva el motivo del
    /// sistema, que solo el original reproduce: quien no lo captura deriva, y quien captura
    /// `ErrorRemoto` (como `gguf_cabecera.leer`) responde sin él.
    Red,
    /// Solo el original reproduce lo que pasa.
    Original,
}

impl ErrorHf {
    /// La clase de Python de la excepción, o `None` si se deriva.
    #[must_use]
    pub fn clase(&self) -> Option<&'static str> {
        match self {
            Self::Valor(_) => Some("ValueError"),
            Self::NoCabe(_) => Some("NoCabe"),
            Self::Hf(_) => Some("ErrorHf"),
            Self::Remoto { clase, .. } => Some(clase),
            Self::Red | Self::Original => None,
        }
    }

    /// `str(e)`.
    #[must_use]
    pub fn mensaje(&self) -> &str {
        match self {
            Self::Valor(m) | Self::NoCabe(m) | Self::Hf(m) | Self::Remoto { mensaje: m, .. } => m,
            Self::Red | Self::Original => "",
        }
    }
}

impl From<Fallo> for ErrorHf {
    fn from(_: Fallo) -> Self {
        Self::Original
    }
}

/// Un archivo del repo: `{ruta, tam, sha256}`.
#[derive(Debug, Clone, PartialEq)]
pub struct Archivo {
    /// `ruta`.
    pub ruta: String,
    /// `tam`, en bytes.
    pub tam: i64,
    /// `sha256` (`None` si no es LFS), tal como lo publica el Hub.
    pub sha256: Option<Value>,
}

/// Lo que devuelve `info_modelo`, con los tipos que usan `clasificar` y `elegir_archivos`.
#[derive(Debug, Clone, PartialEq)]
pub struct Info {
    /// `repo`.
    pub repo: String,
    /// `sha`, el commit de 40 hexadecimales.
    pub sha: String,
    /// `archivos`.
    pub archivos: Vec<Archivo>,
    /// `tags`.
    pub tags: Vec<String>,
    /// `pipeline_tag`.
    pub pipeline_tag: Option<String>,
    /// `(library_name or "").lower()`.
    pub biblioteca: String,
    /// `library_name` tal cual viene, para los mensajes del original.
    pub library_name: String,
    /// `config` (el resumen de la API o, tras `completar_config`, el `config.json` real).
    pub config: Map<String, Value>,
    /// `base_models` tal como viene en el diccionario.
    pub base_models: Value,
    /// `str(model_card_markdown or card or description or "")`.
    pub model_card_markdown: String,
    /// `base_pipeline_tag` tal como viene en el diccionario.
    pub base_pipeline_tag: Value,
    /// `architectures` del propio diccionario (no las de `config`).
    pub architectures: Value,
    /// `str(model_type or "")` del propio diccionario (no el de `config`).
    pub model_type: String,
    /// El diccionario entero, con sus claves en el orden del original.
    pub crudo: Map<String, Value>,
}

impl Info {
    /// El diccionario de `info_modelo` (o uno con su forma) con los tipos que el original recorre
    /// sin lanzar; con otros, [`Fallo::Original`].
    ///
    /// # Errors
    ///
    /// [`Fallo::Original`] con un valor de tipo inesperado.
    pub fn desde(mapa: &Map<String, Value>) -> Result<Self, Fallo> {
        let texto = |clave: &str| match mapa.get(clave) {
            Some(Value::String(s)) => Ok(s.clone()),
            _ => Err(Fallo::Original),
        };
        let mut archivos = Vec::new();
        for a in mapa
            .get("archivos")
            .and_then(Value::as_array)
            .ok_or(Fallo::Original)?
        {
            // Como `hf_tareas.clasificar`: `ruta` y, si falta o está vacía, `rfilename` de la API.
            let ruta = match a.get("ruta") {
                Some(Value::String(r)) if !r.is_empty() => r.clone(),
                _ => match a.get("rfilename") {
                    Some(Value::String(r)) if !r.is_empty() => r.clone(),
                    _ => return Err(Fallo::Original),
                },
            };
            let Some(Value::Number(tam)) = a.get("tam") else {
                return Err(Fallo::Original);
            };
            archivos.push(Archivo {
                ruta,
                tam: tam.as_i64().ok_or(Fallo::Original)?,
                sha256: a.get("sha256").filter(|v| !v.is_null()).cloned(),
            });
        }
        let tags = match mapa.get("tags") {
            Some(Value::Array(lista)) => lista
                .iter()
                .map(|t| t.as_str().map(str::to_owned).ok_or(Fallo::Original))
                .collect::<Result<Vec<_>, _>>()?,
            otro if !crate::json_py::verdadero(otro) => Vec::new(),
            _ => return Err(Fallo::Original),
        };
        let pipeline_tag = match mapa.get("pipeline_tag") {
            None | Some(Value::Null) => None,
            Some(Value::String(s)) => Some(s.clone()),
            _ => return Err(Fallo::Original),
        };
        let library_name = match mapa.get("library_name") {
            Some(Value::String(s)) => s.clone(),
            otro if !crate::json_py::verdadero(otro) => String::new(),
            _ => return Err(Fallo::Original),
        };
        let biblioteca = library_name.to_lowercase();
        let config = match mapa.get("config") {
            Some(Value::Object(c)) => c.clone(),
            otro if !crate::json_py::verdadero(otro) => Map::new(),
            _ => return Err(Fallo::Original),
        };
        let model_card_markdown = ["model_card_markdown", "card", "description"]
            .iter()
            .find_map(|clave| {
                mapa.get(*clave)
                    .filter(|v| crate::json_py::verdadero(Some(*v)))
            })
            .map_or_default(crate::json_py::texto_py);
        let model_type = mapa
            .get("model_type")
            .filter(|v| crate::json_py::verdadero(Some(*v)))
            .map_or_default(crate::json_py::texto_py);
        Ok(Self {
            repo: texto("repo")?,
            sha: texto("sha")?,
            archivos,
            tags,
            pipeline_tag,
            biblioteca,
            library_name,
            config,
            base_models: mapa.get("base_models").cloned().unwrap_or(Value::Null),
            model_card_markdown,
            base_pipeline_tag: mapa
                .get("base_pipeline_tag")
                .cloned()
                .unwrap_or(Value::Null),
            architectures: mapa.get("architectures").cloned().unwrap_or(Value::Null),
            model_type,
            crudo: mapa.clone(),
        })
    }

    /// El diccionario del original, con el `config` en uso.
    #[must_use]
    pub fn valor(&self) -> Value {
        let mut m = self.crudo.clone();
        m.insert("config".to_owned(), Value::Object(self.config.clone()));
        Value::Object(m)
    }
}
