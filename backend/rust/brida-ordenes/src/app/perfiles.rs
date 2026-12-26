//! `modelos-control perfiles …` (`_despachar_perfiles` de `app_api`): listado, parámetros
//! efectivos, guardar, preset, activar y restablecer el perfil de inferencia de un modelo.

use std::process::ExitCode;

use brida_nucleo::RutasBrida;
use brida_nucleo::estado::{Fallo, catalogo};
use brida_nucleo::perfiles::{self, PresetDesconocido};
use serde_json::{Map, Value};

use super::{Respuesta, arrancar, entrada_objeto, error, ok, responder};

/// Tope de la entrada de los perfiles (`MAX_ENTRADA_PERFILES`).
const MAX_ENTRADA: usize = 64 * 1024;

/// Responde `perfiles …` o declina (`None`) antes de tocar nada.
pub(super) fn ejecutar(argumentos: &[String]) -> Option<ExitCode> {
    let rutas = arrancar(argumentos)?;
    let forma: Vec<&str> = argumentos.iter().map(String::as_str).collect();
    let respuesta = match forma.as_slice() {
        ["perfiles", "--json"] => listado(&rutas),
        // Solo las formas del contrato leen la entrada; otra es el error genérico sin leerla.
        [
            "perfiles",
            orden @ ("parametros" | "guardar" | "preset" | "activar" | "restablecer"),
            "--json-stdin",
        ] => match entrada_objeto(MAX_ENTRADA) {
            Ok(datos) => con_entrada(&rutas, orden, &datos),
            Err(respuesta) => respuesta,
        },
        // `perfiles: forma no admitida` es un ValueError: el error genérico.
        _ => Err(Fallo::excepcion()),
    };
    responder(&rutas, respuesta)
}

fn con_entrada(rutas: &RutasBrida, orden: &str, datos: &Map<String, Value>) -> Respuesta {
    match orden {
        "parametros" => parametros(rutas, datos),
        "guardar" => guardar(rutas, datos.get("id"), datos.get("perfil")),
        "preset" => preset(rutas, datos),
        "activar" => activar(rutas, datos.get("id")),
        "restablecer" => restablecer(rutas, datos.get("id")),
        _ => Err(Fallo::excepcion()),
    }
}

fn listado(rutas: &RutasBrida) -> Respuesta {
    let ordenes = perfiles::listado(rutas, &catalogo(rutas)?)?;
    let campo = |c: &str| ordenes.get(c).cloned().unwrap_or(Value::Null);
    // Los de otra versión de Brida, que van en `aviso`, los responde el original.
    if let Some(Value::String(motivo)) = ordenes.get("error") {
        return Ok(error("lectura", motivo, Some("archivo")));
    }
    let mut respuesta = ok([
        ("perfiles", campo("perfiles")),
        ("presets", campo("presets")),
        ("limites", campo("limites")),
        (
            "descartados",
            ordenes
                .get("descartados")
                .cloned()
                .unwrap_or(Value::Array(Vec::new())),
        ),
    ]);
    if let Some(sin_modelo) = ordenes.get("sin_modelo") {
        respuesta.insert("sin_modelo".to_owned(), sin_modelo.clone());
    }
    Ok(respuesta)
}

/// El modelo del catálogo con ese `id`, si es texto y existe.
/// Un modelo del catálogo: su identificador y su ficha.
type Modelo = (String, Map<String, Value>);

fn modelo(rutas: &RutasBrida, ident: Option<&Value>) -> Result<Option<Modelo>, Fallo> {
    let Some(Value::String(ident)) = ident else {
        return Ok(None);
    };
    Ok(match catalogo(rutas)?.get(ident) {
        Some(Value::Object(spec)) => Some((ident.clone(), spec.clone())),
        _ => None,
    })
}

fn modelo_desconocido() -> Map<String, Value> {
    error("modelo", "Modelo desconocido.", Some("id"))
}

fn parametros(rutas: &RutasBrida, datos: &Map<String, Value>) -> Respuesta {
    let Some((ident, spec)) = modelo(rutas, datos.get("id"))? else {
        return Ok(modelo_desconocido());
    };
    let parametros = perfiles::parametros_para(rutas, &ident, &spec)?;
    Ok(ok([("parametros", Value::Object(parametros))]))
}

/// El error de un perfil como lo responde el despachador, con `"perfil": null`.
fn fallo_perfil(fallo: &perfiles::Error) -> Map<String, Value> {
    let mut m = error(fallo.codigo, &fallo.mensaje, Some(&fallo.campo));
    m.insert("perfil".to_owned(), Value::Null);
    m
}

fn guardar(rutas: &RutasBrida, ident: Option<&Value>, perfil: Option<&Value>) -> Respuesta {
    Ok(match perfiles::guardar(rutas, ident, perfil)? {
        Ok(valido) => ok([("perfil", Value::Object(valido))]),
        Err(fallo) => fallo_perfil(&fallo),
    })
}

fn preset(rutas: &RutasBrida, datos: &Map<String, Value>) -> Respuesta {
    let ident = datos.get("id");
    let texto = match ident {
        Some(Value::Array(_) | Value::Object(_)) => return Err(Fallo::excepcion()),
        Some(Value::String(i)) => Some(i.as_str()),
        _ => None,
    };
    let estado = perfiles::leer(rutas)?;
    let guardado = texto.and_then(|i| estado.get("perfiles")?.get(i)?.as_object().cloned());
    let actual = if let Some(actual) = guardado {
        actual
    } else {
        // `catalogo().get(ident) or {}`: sin modelo, los valores por defecto del motor «omlx».
        let cat = catalogo(rutas)?;
        let spec = texto
            .and_then(|i| cat.get(i)?.as_object().cloned())
            .unwrap_or_default();
        perfiles::defectos(&spec, spec.get("motor"))?
    };
    match perfiles::aplicar_preset(&actual, datos.get("preset"))? {
        Ok(nuevo) => guardar(rutas, ident, Some(&Value::Object(nuevo))),
        Err(PresetDesconocido) => Ok(error("preset", "Ese preajuste no existe.", Some("preset"))),
    }
}

fn activar(rutas: &RutasBrida, ident: Option<&Value>) -> Respuesta {
    Ok(match perfiles::activar(rutas, ident)? {
        Ok(()) => ok([("activo", ident.cloned().unwrap_or(Value::Null))]),
        Err(fallo) => error(fallo.codigo, &fallo.mensaje, Some(&fallo.campo)),
    })
}

fn restablecer(rutas: &RutasBrida, ident: Option<&Value>) -> Respuesta {
    // `catalogo().get(ident)`: el catálogo se lee siempre, y una lista u objeto no admite `hash`.
    let cat = catalogo(rutas)?;
    let spec = match ident {
        Some(Value::Array(_) | Value::Object(_)) => return Err(Fallo::excepcion()),
        Some(Value::String(i)) => cat
            .get(i)
            .and_then(Value::as_object)
            .map(|s| (i.clone(), s.clone())),
        _ => None,
    };
    let Some((ident, spec)) = spec else {
        return Ok(modelo_desconocido());
    };
    if let Err(fallo) = perfiles::restablecer(rutas, &ident)? {
        return Ok(error(fallo.codigo, &fallo.mensaje, Some(&fallo.campo)));
    }
    let base = perfiles::defectos(&spec, spec.get("motor"))?;
    Ok(ok([("perfil", Value::Object(base))]))
}
