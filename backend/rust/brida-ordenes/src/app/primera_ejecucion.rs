//! `modelos-control primera-ejecucion detectar|guardar --json-stdin`
//! (`app_api._despachar_primera_ejecucion`). La lógica vive en `brida_nucleo::primera_ejecucion`;
//! aquí solo el despacho, con sus propios errores de entrada: cualquier `ValueError` del original
//! sale con el código `entrada` y su texto.

use std::process::ExitCode;

use brida_nucleo::estado::Fallo;
use brida_nucleo::primera_ejecucion::{self as asistente, MAX_STDIN};
use serde_json::{Map, Value};

use super::{Respuesta, arrancar, responder};

/// Responde las dos formas o el error de forma; declina donde solo responde el original.
pub(super) fn ejecutar(argumentos: &[String]) -> Option<ExitCode> {
    let rutas = arrancar(argumentos)?;
    let resto: Vec<&str> = argumentos.iter().skip(1).map(String::as_str).collect();
    let respuesta = match resto.as_slice() {
        ["detectar", "--json-stdin"] => {
            entrada().map_or_else(|r| r, |e| asistente::detectar(&rutas, &e))
        }
        ["guardar", "--json-stdin"] => {
            entrada().map_or_else(|r| r, |e| asistente::guardar(&rutas, &e))
        }
        _ => Ok(asistente::error(
            "entrada",
            "primera-ejecucion: forma no admitida",
        )),
    };
    responder(&rutas, respuesta)
}

/// `_leer_json_limitado(stdin, limite=MAX_STDIN)`: el objeto, o en `Err` la respuesta ya hecha
/// (el error de entrada o la derivación). Un JSON que `serde_json` no lee (o no UTF-8) lo responde
/// el original: el texto de `JSONDecodeError` es suyo.
fn entrada() -> Result<Map<String, Value>, Respuesta> {
    let Ok(texto) = crate::entrada::texto_limitado(MAX_STDIN) else {
        return Err(Err(Fallo::Original));
    };
    let Some(texto) = texto else {
        return Err(Ok(asistente::error("entrada", "entrada demasiado grande")));
    };
    match serde_json::from_str::<Value>(texto) {
        Ok(Value::Object(datos)) => Ok(datos),
        Ok(_) => Err(Ok(asistente::error(
            "entrada",
            "la entrada debe ser un objeto JSON",
        ))),
        Err(_) => Err(Err(Fallo::Original)),
    }
}
