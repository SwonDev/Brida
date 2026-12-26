//! `modelos-control catalogo-recomendados --json` y `magnitude-preflight <id> --json`
//! (`catalogo_magnitude.listar` y `preflight`): el catálogo curado de Magnitude y la evaluación
//! de sus variantes en este Mac con `magnitude-aislado models show`, sin iniciar Magnitude ni
//! cargar pesos.

use std::process::{Command, ExitCode};
use std::time::Duration;

use brida_nucleo::catalogo_magnitude::{self, coincide_version};
use brida_nucleo::estado::Fallo;
use brida_nucleo::json_py;
use serde_json::{Map, Value, json};

use super::{Respuesta, arrancar, responder};
use crate::harness::proceso::{FalloHijo, corre};
use crate::modelos_control::carpeta_paquete;
use crate::paquete;

/// Plazo de `models show`.
const PLAZO: Duration = Duration::from_secs(20);
/// El único entorno que ve `magnitude-aislado`.
const PATH_AISLADO: &str = "/usr/bin:/bin:/usr/sbin:/sbin";

/// Responde `catalogo-recomendados` o `magnitude-preflight`, o declina (`None`).
pub(super) fn ejecutar(argumentos: &[String]) -> Option<ExitCode> {
    let rutas = arrancar(argumentos)?;
    let archivo = format!("{}/catalogo_magnitude.json", carpeta_paquete()?);
    let forma: Vec<&str> = argumentos.iter().map(String::as_str).collect();
    let respuesta = match forma.as_slice() {
        ["catalogo-recomendados", "--json"] => listado(&archivo),
        ["magnitude-preflight", ident, "--json"] => preflight(&archivo, ident),
        // `ValueError` del despacho: el error genérico.
        _ => Err(Fallo::excepcion()),
    };
    responder(&rutas, respuesta)
}

fn listado(archivo: &str) -> Respuesta {
    let modelos = catalogo_magnitude::leer(archivo)?;
    let mut m = Map::new();
    m.insert("version_contrato".to_owned(), json!(1));
    m.insert("estado".to_owned(), json!("ok"));
    m.insert("modelos".to_owned(), Value::Array(modelos));
    Ok(m)
}

fn preflight(archivo: &str, ident: &str) -> Respuesta {
    let modelos = catalogo_magnitude::leer(archivo)?;
    let modelo = catalogo_magnitude::modelo(&modelos, ident)
        .filter(|m| m.get("motor").and_then(Value::as_str) == Some("magnitude"))
        .ok_or(Fallo::excepcion())?;
    let mut base = Map::new();
    for (clave, valor) in [
        ("version_contrato", json!(1)),
        (
            "modelo_id",
            modelo.get("id").cloned().unwrap_or(Value::Null),
        ),
        (
            "repositorio",
            modelo.get("repositorio").cloned().unwrap_or(Value::Null),
        ),
        ("cuantizaciones", json!([])),
        ("variante_elegida", Value::Null),
    ] {
        base.insert(clave.to_owned(), valor);
    }
    let repositorio = modelo
        .get("repositorio")
        .and_then(Value::as_str)
        .unwrap_or_default();
    let datos = match consultar(repositorio)? {
        Ok(datos) => datos,
        Err((estado, detalle)) => return Ok(con(base, estado, detalle)),
    };
    let Some(Value::Array(versiones)) = datos.get("inspection").and_then(|i| i.get("versions"))
    else {
        return Ok(con(
            base,
            "error",
            "Magnitude no publicó las variantes evaluadas.",
        ));
    };
    let vacia = Vec::new();
    let cuantizaciones = match modelo.get("cuantizaciones") {
        Some(Value::Array(q)) => q,
        _ => &vacia,
    };
    let mut evaluaciones = Vec::new();
    for q in cuantizaciones.iter().filter_map(Value::as_object) {
        if q.get("estado").and_then(Value::as_str) != Some("supported") {
            continue;
        }
        let mut coincidencias = Vec::new();
        for v in versiones.iter().filter_map(Value::as_object) {
            if coincide_version(v, q).ok_or(Fallo::Original)? {
                coincidencias.push(v);
            }
        }
        if let [version] = coincidencias.as_slice() {
            evaluaciones.push(evaluar(version, q));
        }
    }
    let cabe = |e: &Map<String, Value>| e.get("cabe") == Some(&Value::Bool(true));
    let recomendada = |e: &Map<String, Value>| e.get("recomendada") == Some(&Value::Bool(true));
    let aptas: Vec<usize> = (0..evaluaciones.len())
        .filter(|&i| cabe(&evaluaciones[i]))
        .collect();
    let recomendadas: Vec<usize> = aptas
        .iter()
        .copied()
        .filter(|&i| recomendada(&evaluaciones[i]))
        .collect();
    let elegida = match (recomendadas.as_slice(), aptas.as_slice()) {
        ([i], _) | (_, [i]) => Some(*i),
        _ => None,
    };
    let mut variante = Value::Null;
    if let Some(i) = elegida {
        evaluaciones[i].insert("seleccionada".to_owned(), Value::Bool(true));
        variante = evaluaciones[i]
            .get("formato")
            .cloned()
            .unwrap_or(Value::Null);
    }
    let detalle = if elegida.is_some() {
        Value::Null
    } else {
        json!("No hay una única variante con evaluación Fits para seleccionar.")
    };
    base.insert(
        "cuantizaciones".to_owned(),
        Value::Array(evaluaciones.into_iter().map(Value::Object).collect()),
    );
    base.insert("variante_elegida".to_owned(), variante);
    base.insert("estado".to_owned(), json!("ok"));
    base.insert("detalle".to_owned(), detalle);
    Ok(base)
}

/// Lo que `models show` responde de `repositorio`: su JSON, o el estado y el detalle de por qué no
/// lo hay.
type Consulta = Result<Value, (&'static str, &'static str)>;

/// Ejecuta `magnitude-aislado models show --json <repositorio>` con el entorno mínimo y el plazo.
fn consultar(repositorio: &str) -> Result<Consulta, Fallo> {
    let mut orden = Command::new(paquete::orden_vecina("magnitude-aislado"));
    orden
        .args(["models", "show", "--json", repositorio])
        .env_clear()
        .env("PATH", PATH_AISLADO);
    let terminado = match corre(orden, PLAZO) {
        Ok(t) => t,
        Err(FalloHijo::NoArranca(e)) if e.kind() == std::io::ErrorKind::NotFound => {
            return Ok(Err(("pendiente", "Magnitude aislado no está disponible.")));
        }
        Err(FalloHijo::NoArranca(_)) => {
            return Ok(Err(("error", "No se pudo consultar Magnitude.")));
        }
        Err(FalloHijo::Tiempo) => {
            return Ok(Err((
                "pendiente",
                "La consulta de Magnitude agotó el tiempo de espera.",
            )));
        }
    };
    // `text=True` decodifica en estricto: una salida que no es UTF-8 hace lanzar al original.
    if terminado.stdout.contains('\u{fffd}') || terminado.stderr.contains('\u{fffd}') {
        return Err(Fallo::Original);
    }
    let (stdout, stderr) = (
        saltos_universales(&terminado.stdout),
        saltos_universales(&terminado.stderr),
    );
    if terminado.codigo != Some(0) {
        let salida = format!("{stdout}\n{stderr}").to_lowercase();
        if terminado.codigo == Some(75)
            || salida.contains("no_service_running")
            || salida.contains("no service running")
        {
            return Ok(Err((
                "pendiente",
                "El servicio local de Magnitude no está disponible.",
            )));
        }
        return Ok(Err(("error", "Magnitude no pudo evaluar las variantes.")));
    }
    match serde_json::from_str::<Value>(&stdout) {
        Ok(datos) if json_py::fiel(&datos) => Ok(Ok(datos)),
        Ok(_) => Err(Fallo::Original),
        // `json.loads` acepta `NaN`, `Infinity` y los sustitutos sueltos (`\ud800`), que
        // `serde_json` rechaza; lo demás tampoco lo lee el original.
        Err(_)
            if ["NaN", "Infinity", "\\u"]
                .iter()
                .any(|t| stdout.contains(t)) =>
        {
            Err(Fallo::Original)
        }
        Err(_) => Ok(Err(("error", "Magnitude devolvió un JSON no válido."))),
    }
}

/// Una variante evaluada por Magnitude, con la forma del contrato.
fn evaluar(version: &Map<String, Value>, q: &Map<String, Value>) -> Map<String, Value> {
    let evaluacion = version.get("assessment").and_then(Value::as_object);
    let etiqueta = evaluacion
        .and_then(|e| e.get("_tag"))
        .and_then(Value::as_str);
    let memoria = evaluacion
        .and_then(|e| e.get("memory"))
        .and_then(Value::as_object)
        .and_then(|m| m.get("totalRequiredBytes"));
    let mut e = Map::new();
    e.insert(
        "formato".to_owned(),
        q.get("formato").cloned().unwrap_or(Value::Null),
    );
    e.insert(
        "evaluacion".to_owned(),
        json!(
            etiqueta
                .filter(|t| ["Fits", "DoesNotFit", "Unsupported"].contains(t))
                .unwrap_or("sin_evaluacion")
        ),
    );
    e.insert("cabe".to_owned(), json!(etiqueta == Some("Fits")));
    e.insert(
        "recomendada".to_owned(),
        json!(version.get("recommended") == Some(&Value::Bool(true))),
    );
    e.insert("seleccionada".to_owned(), json!(false));
    let bytes = match version.get("sizeBytes") {
        Some(v) if es_int(v) => v.clone(),
        _ => q.get("bytes").cloned().unwrap_or(Value::Null),
    };
    e.insert("bytes".to_owned(), bytes);
    e.insert(
        "memoria_requerida_bytes".to_owned(),
        memoria
            .filter(|m| es_int(m))
            .cloned()
            .unwrap_or(Value::Null),
    );
    e
}

/// `isinstance(valor, int)`: los enteros y los booleanos de Python.
fn es_int(valor: &Value) -> bool {
    valor.is_boolean() || valor.is_i64() || valor.is_u64()
}

fn con(mut base: Map<String, Value>, estado: &str, detalle: &str) -> Map<String, Value> {
    base.insert("estado".to_owned(), json!(estado));
    base.insert("detalle".to_owned(), json!(detalle));
    base
}

/// Los saltos de línea universales de `text=True`: `\r\n` y `\r` pasan a ser `\n`.
fn saltos_universales(texto: &str) -> String {
    texto.replace("\r\n", "\n").replace('\r', "\n")
}
