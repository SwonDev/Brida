//! Lo que la persona decidió usar pese a un veto (`gestor_modelos/decisiones_motores.py`) y quién
//! frena a cada motor (`bloqueo_vigente`, `veto_vigente` y `frenos` de `motores.py`).
//!
//! El veto se conserva con su causa y sigue frenando lo automático; la decisión solo lo suspende al
//! ejecutar esa versión de ese motor. Un archivo de decisiones ilegible equivale a no haber
//! decidido nada.

use std::path::Path;

use serde_json::{Map, Value, json};

use super::ErrorMotor;
use super::catalogo::{admite_instalacion, resolver};
use super::deteccion::{version_instalada, version_legada};
use super::estado::{sin_frenos, versiones_malas, vetada, veto_alcanza, vetos};
use super::versiones::{es_posterior, sin_v};
use crate::json_py::verdadero;
use crate::{RutasBrida, util};

/// Nombre del archivo de decisiones.
pub const ARCHIVO_DECISIONES: &str = "motores-decisiones.json";

fn ruta(rutas: &RutasBrida) -> String {
    rutas.estado(ARCHIVO_DECISIONES)
}

/// `de(ident)`: las decisiones vigentes de un motor, por versión.
pub fn de(rutas: &RutasBrida, ident: &str) -> Map<String, Value> {
    let Some(Value::Object(mut datos)) = util::leer_json(Path::new(&ruta(rutas))) else {
        return Map::new();
    };
    let Some(Value::Object(mut fila)) = datos.remove(ident) else {
        return Map::new();
    };
    fila.retain(|_, decision| decision.is_object());
    fila
}

/// `vigente(ident, version)`: ¿se decidió usar esa versión? Con o sin la «v».
pub fn vigente(rutas: &RutasBrida, ident: &str, version: &str) -> bool {
    !version.is_empty() && de(rutas, ident).contains_key(&sin_v(version))
}

/// `bloqueo_vigente(ident, m)`: el bloqueo del registro para ese motor.
pub fn bloqueo_vigente(reg: &Map<String, Value>, ident: &str) -> Option<Map<String, Value>> {
    let clave = resolver(reg, ident);
    let bloqueo = reg
        .get(&clave)?
        .get("bloqueo")
        .filter(|b| verdadero(Some(b)) && !sin_frenos(&clave))?;
    Some(match bloqueo {
        Value::Object(bloqueo) => bloqueo.clone(),
        otro => Map::from_iter([("motivo".to_owned(), otro.clone())]),
    })
}

/// Lo que frena a una versión: `{causa, motivo, cves}`.
fn veto(causa: Value, motivo: Option<&Value>, cves: Option<&Value>) -> Map<String, Value> {
    let cves = match cves {
        Some(Value::Array(lista)) => lista.clone(),
        _ => Vec::new(),
    };
    Map::from_iter([
        ("causa".to_owned(), causa),
        ("motivo".to_owned(), motivo.cloned().unwrap_or(Value::Null)),
        ("cves".to_owned(), Value::Array(cves)),
    ])
}

/// La causa anotada o «desconocida».
fn causa_de(meta: &Map<String, Value>) -> Value {
    meta.get("causa")
        .filter(|c| verdadero(Some(c)))
        .cloned()
        .unwrap_or_else(|| json!("desconocida"))
}

/// `veto_vigente(ident, version)`: el bloqueo del motor entero, el veto que alcanza a esa versión o
/// «ilegible» si no se puede leer qué está vetado. No mira la decisión de la persona.
///
/// # Errors
///
/// Los de [`version_instalada`].
pub fn veto_vigente(
    rutas: &RutasBrida,
    reg: &Map<String, Value>,
    ident: &str,
    version: Option<&str>,
) -> Result<Option<Map<String, Value>>, ErrorMotor> {
    let clave = resolver(reg, ident);
    let version = version.filter(|v| !v.is_empty());
    let bloqueo = bloqueo_vigente(reg, &clave);
    let anotados = match vetos(rutas, &clave) {
        Ok(anotados) => Some(anotados),
        Err(ErrorMotor::VetosIlegibles(_)) => None,
        Err(error) => return Err(error),
    };
    let alcanzan: Vec<&Map<String, Value>> = anotados
        .iter()
        .flat_map(Map::values)
        .filter_map(Value::as_object)
        .filter(|meta| version.is_some_and(|v| veto_alcanza(reg, meta, v, &clave)))
        .collect();
    if let Some(bloqueo) = bloqueo {
        // Manda sobre los vetos de la versión, pero sus avisos de seguridad se suman.
        let mut cves: Vec<Value> = Vec::new();
        let propios = bloqueo.get("cves");
        for cve in propios
            .into_iter()
            .chain(alcanzan.iter().filter_map(|meta| meta.get("cve")))
            .filter_map(Value::as_array)
            .flatten()
        {
            if !cves.contains(cve) {
                cves.push(cve.clone());
            }
        }
        let cves = Value::Array(cves);
        return Ok(Some(veto(
            json!("bloqueo"),
            bloqueo.get("motivo"),
            Some(&cves),
        )));
    }
    if anotados.is_none() {
        return Ok(Some(veto(json!("ilegible"), None, None)));
    }
    let elegido = alcanzan
        .iter()
        .find(|meta| texto(meta, "causa") == "cve")
        .or_else(|| alcanzan.first());
    Ok(elegido.map(|meta| veto(causa_de(meta), meta.get("motivo"), meta.get("cve"))))
}

/// `activa_autorizada(ident)`: ¿la persona decidió usar la versión activa pese a su veto? Mientras
/// nada la frene, la decisión queda guardada sin efecto.
///
/// # Errors
///
/// Los de [`version_instalada`].
pub fn activa_autorizada(
    rutas: &RutasBrida,
    reg: &Map<String, Value>,
    ident: &str,
) -> Result<bool, ErrorMotor> {
    let clave = resolver(reg, ident);
    let decididas = de(rutas, &clave);
    if decididas.is_empty() {
        return Ok(false);
    }
    match version_instalada(rutas, reg, &clave)? {
        Some(activa) if decididas.contains_key(&sin_v(&activa)) => {
            Ok(veto_vigente(rutas, reg, &clave, Some(&activa))?.is_some())
        }
        _ => Ok(false),
    }
}

/// `bloqueo_vigente(ident) and not activa_autorizada(ident)`: el registro impide ejecutarlo.
pub(super) fn bloqueado(
    rutas: &RutasBrida,
    reg: &Map<String, Value>,
    ident: &str,
) -> Result<bool, ErrorMotor> {
    Ok(bloqueo_vigente(reg, ident).is_some() && !activa_autorizada(rutas, reg, ident)?)
}

/// `_activa_frenada(ident)`: ¿un veto impide entregar la versión activa? Ni la decisión de la
/// persona ni un archivo ilegible la frenan.
pub(super) fn activa_frenada(
    rutas: &RutasBrida,
    reg: &Map<String, Value>,
    ident: &str,
) -> Result<bool, ErrorMotor> {
    if activa_autorizada(rutas, reg, ident)? {
        return Ok(false);
    }
    let malos = match versiones_malas(rutas, ident) {
        Ok(malos) if malos.is_empty() => return Ok(false),
        Ok(malos) => malos,
        Err(ErrorMotor::VetosIlegibles(_)) => return Ok(false),
        Err(error) => return Err(error),
    };
    match version_instalada(rutas, reg, ident)? {
        Some(activa) if !activa.is_empty() => vetada(rutas, reg, &activa, &malos, Some(ident)),
        _ => Ok(false),
    }
}

/// `_legado_frenado(ident, m)`: el veto del binario legado, por su versión si se conoce y, si no,
/// por cualquier veto del motor.
pub(super) fn legado_frenado(
    rutas: &RutasBrida,
    reg: &Map<String, Value>,
    ident: &str,
    m: &Map<String, Value>,
) -> Result<bool, ErrorMotor> {
    let version = version_legada(rutas, m);
    if version.as_deref().is_some_and(|v| vigente(rutas, ident, v)) {
        return Ok(false);
    }
    let malos = match versiones_malas(rutas, ident) {
        Ok(malos) => malos,
        Err(ErrorMotor::VetosIlegibles(_)) => return Ok(false),
        Err(error) => return Err(error),
    };
    match version {
        Some(version) => vetada(rutas, reg, &version, &malos, Some(ident)),
        None => Ok(!malos.is_empty()),
    }
}

/// `frenos(ident, reg)`: lo que la ficha del motor explica y deja decidir. Cada fila es `{version,
/// causa, motivo, cves, decidida, ofrecible}`; `version` nula es un freno del motor entero.
///
/// # Errors
///
/// Los de [`version_instalada`].
pub fn frenos(
    rutas: &RutasBrida,
    reg: &Map<String, Value>,
    ident: &str,
) -> Result<Vec<Value>, ErrorMotor> {
    let clave = resolver(reg, ident);
    let vacio = Map::new();
    let m = reg.get(&clave).and_then(Value::as_object).unwrap_or(&vacio);
    let decididas = de(rutas, &clave);
    let activa = version_instalada(rutas, reg, &clave)?;
    let pendiente = if admite_instalacion(m) {
        Situacion::Ofrecible
    } else {
        Situacion::SinSalida
    };
    let mut filas = Vec::new();
    let mut versiones: Vec<&String> = decididas.keys().collect();
    versiones.sort();
    for version in versiones {
        if let Some(Value::Object(decision)) = decididas.get(version) {
            // Manda lo que la frena hoy: puede haber aparecido un aviso de seguridad después de
            // decidirlo.
            let Some(vigente) = veto_vigente(rutas, reg, &clave, Some(version))? else {
                continue;
            };
            let freno = if texto(&vigente, "causa") == "ilegible" {
                veto(
                    causa_de(decision),
                    decision.get("motivo"),
                    decision.get("cves"),
                )
            } else {
                vigente
            };
            filas.push(fila(json!(version), freno, Situacion::Decidida));
        }
    }
    if let Some(general) = veto_vigente(rutas, reg, &clave, None)? {
        if !activa_autorizada(rutas, reg, &clave)? {
            filas.push(fila(Value::Null, general, pendiente));
        }
        return Ok(filas);
    }
    for version in vetos(rutas, &clave)?.keys() {
        let superada = activa.as_deref().is_some_and(|a| {
            a != version && !a.is_empty() && es_posterior(version, a) == Some(false)
        });
        if superada || decididas.contains_key(&sin_v(version)) {
            continue;
        }
        let freno = veto_vigente(rutas, reg, &clave, Some(version))?.unwrap_or_default();
        filas.push(fila(json!(version), freno, pendiente));
    }
    Ok(filas)
}

/// La fila de un freno; `ofrecible` solo es posible en lo que aún no se ha decidido.
fn fila(version: Value, freno: Map<String, Value>, situacion: Situacion) -> Value {
    let mut fila = Map::from_iter([("version".to_owned(), version)]);
    fila.extend(freno);
    fila.insert(
        "decidida".to_owned(),
        Value::Bool(matches!(situacion, Situacion::Decidida)),
    );
    fila.insert(
        "ofrecible".to_owned(),
        Value::Bool(matches!(situacion, Situacion::Ofrecible)),
    );
    Value::Object(fila)
}

/// Qué puede hacer la persona con un freno.
#[derive(Clone, Copy)]
enum Situacion {
    Decidida,
    Ofrecible,
    SinSalida,
}

fn texto<'m>(m: &'m Map<String, Value>, clave: &str) -> &'m str {
    m.get(clave).and_then(Value::as_str).unwrap_or_default()
}
