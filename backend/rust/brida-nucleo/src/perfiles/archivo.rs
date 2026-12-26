//! El archivo de perfiles en el estado: lectura tolerante (un perfil corrupto se descarta sin
//! afectar a los demás) y escritura atómica con permisos 0600 y claves ordenadas.

use std::io::ErrorKind;
use std::path::Path;

use serde_json::{Map, Value};

use super::{Error, MAX_PERFILES, VERSION, defectos, validar};
use crate::estado::{Fallo, catalogo};
use crate::json_py::{self, igual_a_uno};
use crate::{RutasBrida, atomico};

/// Nombre del archivo en el estado.
const ARCHIVO: &str = "perfiles-inferencia.json";

fn documento_vacio(error: Option<String>) -> Map<String, Value> {
    let mut d = Map::new();
    d.insert("version_contrato".to_owned(), Value::from(VERSION));
    d.insert("perfiles".to_owned(), Value::Object(Map::new()));
    d.insert("activo".to_owned(), Value::Null);
    if let Some(error) = error {
        d.insert("error".to_owned(), Value::from(error));
    }
    d
}

/// `_leer_documento()`: el archivo tal cual si se entiende; si falta, uno vacío; si el disco no deja
/// leerlo, uno vacío con el motivo, y entonces no se escribe encima ([`error_archivo`]).
///
/// # Errors
///
/// [`Fallo::Original`] si el archivo se lee pero no se entiende (dañado o de otra versión): el
/// original lo guarda aparte y lo dice. También si no se puede abrir por un motivo que el original
/// nombra con su propio tipo de excepción.
pub fn leer_documento(rutas: &RutasBrida) -> Result<Map<String, Value>, Fallo> {
    let bytes = match std::fs::read(rutas.estado(ARCHIVO)) {
        Ok(bytes) => bytes,
        Err(e) if e.kind() == ErrorKind::NotFound => return Ok(documento_vacio(None)),
        Err(e) => {
            let tipo = match e.kind() {
                ErrorKind::IsADirectory => "IsADirectoryError",
                ErrorKind::PermissionDenied => "PermissionError",
                _ => return Err(Fallo::Original),
            };
            return Ok(documento_vacio(Some(motivo(tipo))));
        }
    };
    match serde_json::from_slice(&bytes) {
        Ok(Value::Object(d)) if igual_a_uno(d.get("version_contrato")) => {
            perfiles_de(&d)?;
            Ok(d)
        }
        _ => Err(Fallo::Original),
    }
}

/// `_error_archivo()`: el error que impide escribir con el disco sin dejar leer el archivo.
fn error_archivo(documento: &Map<String, Value>) -> Option<Error> {
    let motivo = documento
        .get("error")
        .filter(|e| json_py::verdadero(Some(e)))?;
    let mensaje = motivo
        .as_str()
        .map_or_else(|| motivo.to_string(), str::to_owned);
    Some(Error::nuevo("lectura", "archivo", mensaje))
}

fn motivo(tipo: &str) -> String {
    format!("No se pudo leer el archivo de perfiles: {tipo}")
}

/// Un identificador de modelo admitido: `[A-Za-z0-9_./:@-]{1,200}`.
fn ident_valido(ident: &str) -> bool {
    let admitido = |c: char| c.is_ascii_alphanumeric() || "_./:@-".contains(c);
    (1..=200).contains(&ident.chars().count()) && ident.chars().all(admitido)
}

/// `leer()`: los perfiles válidos, el activo si está entre ellos y los descartados.
///
/// # Errors
///
/// [`Fallo`] si el original lanzaría al validar o si solo él resuelve la forma del archivo.
pub fn leer(rutas: &RutasBrida) -> Result<Map<String, Value>, Fallo> {
    let documento = leer_documento(rutas)?;
    let vacio = Map::new();
    let crudos = documento
        .get("perfiles")
        .and_then(Value::as_object)
        .unwrap_or(&vacio);
    let mut buenos = Map::new();
    let mut descartados = Vec::new();
    for (ident, perfil) in crudos {
        if !ident_valido(ident) {
            descartados.push(Value::from(ident.clone()));
            continue;
        }
        let (motor, contexto) = match perfil {
            Value::Object(p) => (p.get("motor"), p.get("contexto_modelo")),
            _ => (None, None),
        };
        match validar(perfil, motor, contexto)? {
            Ok(valido) => {
                buenos.insert(ident.clone(), Value::Object(valido));
            }
            Err(_) => descartados.push(Value::from(ident.clone())),
        }
    }
    let activo = match documento.get("activo") {
        Some(Value::Array(_) | Value::Object(_)) => return Err(Fallo::excepcion()),
        Some(Value::String(a)) if buenos.contains_key(a) => Value::from(a.clone()),
        _ => Value::Null,
    };
    let mut resultado = Map::new();
    resultado.insert("version_contrato".to_owned(), Value::from(VERSION));
    resultado.insert("perfiles".to_owned(), Value::Object(buenos));
    resultado.insert("activo".to_owned(), activo);
    if !descartados.is_empty() {
        resultado.insert("descartados".to_owned(), Value::Array(descartados));
    }
    if let Some(error) = documento
        .get("error")
        .filter(|e| json_py::verdadero(Some(e)))
    {
        resultado.insert("error".to_owned(), error.clone());
    }
    Ok(resultado)
}

/// Escribe el documento de forma atómica, 0600 y con claves ordenadas (`json.dump(…, indent=2,
/// sort_keys=True)`, sin salto final). Un fallo de E/S es el error `escritura` del contrato.
fn escribir(rutas: &RutasBrida, documento: Map<String, Value>) -> Result<(), Error> {
    let contenido =
        json_py::volcar_con_sangria(&json_py::ordenar_claves(&Value::Object(documento)), 2);
    atomico::escribir_privado(Path::new(&rutas.estado(ARCHIVO)), contenido.as_bytes()).map_err(
        |_| {
            Error::nuevo(
                "escritura",
                "archivo",
                "No se pudo guardar el archivo de perfiles.".to_owned(),
            )
        },
    )
}

fn nuevo_documento(perfiles: Map<String, Value>, activo: Value) -> Map<String, Value> {
    let mut d = Map::new();
    d.insert("version_contrato".to_owned(), Value::from(VERSION));
    d.insert("perfiles".to_owned(), Value::Object(perfiles));
    d.insert("activo".to_owned(), activo);
    d
}

/// Los perfiles del documento como diccionario: `dict(x or {})`. Otra forma la resuelve el original.
fn perfiles_de(documento: &Map<String, Value>) -> Result<Map<String, Value>, Fallo> {
    match documento.get("perfiles") {
        Some(Value::Object(p)) => Ok(p.clone()),
        p if !json_py::verdadero(p) => Ok(Map::new()),
        _ => Err(Fallo::Original),
    }
}

/// `guardar(ident, perfil)`: guarda el perfil de un modelo del catálogo. `motor` y
/// `contexto_modelo` salen del catálogo, nunca de la interfaz.
///
/// # Errors
///
/// [`Fallo`] donde el original lanzaría o donde solo él resuelve la forma del archivo.
pub fn guardar(
    rutas: &RutasBrida,
    ident: Option<&Value>,
    perfil: Option<&Value>,
) -> Result<Result<Map<String, Value>, Error>, Fallo> {
    let Some(Value::String(ident)) = ident.filter(|i| i.as_str().is_some_and(ident_valido)) else {
        return Ok(Err(Error::nuevo(
            "ident",
            "id",
            "Identificador de modelo no válido.".to_owned(),
        )));
    };
    let Some(Value::Object(spec)) = catalogo(rutas)?.get(ident).cloned() else {
        let mensaje = "Ese modelo no está en el catálogo local.".to_owned();
        return Ok(Err(Error::nuevo("modelo", "id", mensaje)));
    };
    let motor = super::motor_de(&spec)?;
    let base = defectos(&spec, Some(&motor))?;
    let documento = leer_documento(rutas)?;
    if let Some(error) = error_archivo(&documento) {
        return Ok(Err(error));
    }
    let mut perfiles = perfiles_de(&documento)?;
    if !perfiles.contains_key(ident) && perfiles.len() >= MAX_PERFILES {
        let mensaje = format!("El gestor ya tiene {MAX_PERFILES} perfiles guardados.");
        return Ok(Err(Error::nuevo("limite", "id", mensaje)));
    }
    let entregado = match perfil {
        Some(Value::Object(p)) => {
            let mut p = p.clone();
            p.shift_remove("motor");
            p.shift_remove("contexto_modelo");
            Value::Object(p)
        }
        otro => otro.cloned().unwrap_or(Value::Null),
    };
    let valido = match validar(&entregado, Some(&motor), base.get("contexto_modelo"))? {
        Ok(v) => v,
        Err(error) => return Ok(Err(error)),
    };
    perfiles.insert(ident.clone(), Value::Object(valido.clone()));
    let activo = match documento.get("activo") {
        Some(Value::Array(_) | Value::Object(_)) => return Err(Fallo::excepcion()),
        Some(Value::String(a)) if perfiles.contains_key(a) => Value::from(a.clone()),
        _ => Value::Null,
    };
    Ok(escribir(rutas, nuevo_documento(perfiles, activo)).map(|()| valido))
}

/// `activar(ident)`: marca como activo un modelo con perfil guardado.
///
/// # Errors
///
/// [`Fallo`] donde el original lanzaría o donde solo él resuelve la forma del archivo.
pub fn activar(rutas: &RutasBrida, ident: Option<&Value>) -> Result<Result<(), Error>, Fallo> {
    let documento = leer_documento(rutas)?;
    if let Some(error) = error_archivo(&documento) {
        return Ok(Err(error));
    }
    let perfiles = perfiles_de(&documento)?;
    let encontrado = match ident {
        Some(Value::Array(_) | Value::Object(_)) => return Err(Fallo::excepcion()),
        Some(Value::String(i)) => perfiles.contains_key(i),
        _ => false,
    };
    if !encontrado {
        let mensaje = "Ese modelo no tiene un perfil guardado.".to_owned();
        return Ok(Err(Error::nuevo("no_encontrado", "id", mensaje)));
    }
    let activo = ident.cloned().unwrap_or(Value::Null);
    Ok(escribir(rutas, nuevo_documento(perfiles, activo)))
}

/// `restablecer(ident)`: quita el perfil guardado y, si era el activo, deja el estado sin activo.
///
/// # Errors
///
/// [`Fallo`] si solo el original resuelve la forma del archivo.
pub fn restablecer(rutas: &RutasBrida, ident: &str) -> Result<Result<(), Error>, Fallo> {
    let documento = leer_documento(rutas)?;
    if let Some(error) = error_archivo(&documento) {
        return Ok(Err(error));
    }
    let mut perfiles = perfiles_de(&documento)?;
    perfiles.shift_remove(ident);
    let activo = match documento.get("activo") {
        Some(Value::String(a)) if a == ident => Value::Null,
        otro => otro.cloned().unwrap_or(Value::Null),
    };
    Ok(escribir(rutas, nuevo_documento(perfiles, activo)))
}
