//! `modelos-control grafo consultar --json-stdin` (`_despachar_grafo` de `app_api` y `grafo.consultar`):
//! relaciones salientes y entrantes de un identificador estable, de solo lectura.
//!
//! Se responden aquí el despachador, la validación entera de la consulta y los identificadores cuyo
//! conjunto de modelos candidatos sale vacío: `motor:` y `configuracion:` sin modelos en el catálogo,
//! `desconocido:` sin modelo y los tipos que el grafo no conoce. Para todo lo demás `fuentes_actuales`
//! necesita los archivos locales de Hugging Face, el inventario de almacenamientos, las generaciones, el
//! mapa de componentes y los hechos de cada modelo (`grafo_hechos`: uso, medidas, fallos, hallazgos y
//! mejoras), que aún viven solo en Python: se deriva al original antes de imprimir nada.

use std::process::ExitCode;

use brida_nucleo::estado::{Fallo, catalogo};
use brida_nucleo::json_py::igual_a_uno;
use brida_nucleo::{RutasBrida, motores};
use serde_json::{Map, Value};

use super::{arrancar, error, ok, responder};

/// `MAX_RELACIONES`.
const MAX_RELACIONES: i64 = 500;
/// Tope de la entrada del despachador de grafo.
const MAX_ENTRADA: usize = 16 * 1024;
/// Campos admitidos en la consulta.
const CAMPOS: [&str; 5] = [
    "version_contrato",
    "id",
    "limite",
    "cursor",
    "solo_conocidas",
];

/// Responde `grafo …` o declina (`None`) antes de imprimir nada.
pub(super) fn ejecutar(argumentos: &[String]) -> Option<ExitCode> {
    let rutas = arrancar(argumentos)?;
    let respuesta = despachar(&rutas, argumentos);
    responder(&rutas, respuesta)
}

fn despachar(rutas: &RutasBrida, argv: &[String]) -> Result<Map<String, Value>, Fallo> {
    if argv.get(1..) != Some(&["consultar".to_owned(), "--json-stdin".to_owned()][..]) {
        return Ok(error(
            "entrada",
            "grafo admite consultar --json-stdin",
            None,
        ));
    }
    let entrada_mala = || error("entrada", "entrada JSON no válida o demasiado grande", None);
    let texto = match crate::entrada::texto_limitado(MAX_ENTRADA) {
        Ok(Some(texto)) => texto,
        Ok(None) => return Ok(entrada_mala()),
        Err(()) => return Err(Fallo::Original),
    };
    match serde_json::from_str::<Value>(texto) {
        Ok(Value::Object(datos)) => consultar(rutas, &datos),
        Ok(_) => Ok(entrada_mala()),
        // Un JSON que `serde_json` no lee puede ser válido para Python (`NaN`): el original.
        Err(_) => Err(Fallo::Original),
    }
}

/// `_error(mensaje, codigo)`.
fn fallo_consulta(mensaje: &str, codigo: &str) -> Map<String, Value> {
    error(codigo, mensaje, None)
}

/// `str.isspace()` de Python carácter a carácter (separadores de información incluidos).
pub(super) fn espacio_py(c: char) -> bool {
    c.is_whitespace() || ('\x1c'..='\x1f').contains(&c)
}

/// Un entero de Python en el rango dado (`bool` no cuenta); `Err` si solo el original sabe si lo
/// es (un número que `serde_json` leyó como flotante sin parte decimal: `1e2` o un entero enorme).
fn entero(valor: Option<&Value>, defecto: i64) -> Result<Option<i64>, Fallo> {
    let Some(valor) = valor else {
        return Ok(Some(defecto));
    };
    let Value::Number(n) = valor else {
        return Ok(None);
    };
    if let Some(i) = n.as_i64() {
        return Ok(Some(i));
    }
    if n.as_u64().is_some() {
        // Mayor que `i64::MAX`: fuera de cualquier límite, pero un cursor válido.
        return Ok(Some(i64::MAX));
    }
    match n.as_f64() {
        Some(f) if f.is_finite() && f.fract().classify() == std::num::FpCategory::Zero => {
            Err(Fallo::Original)
        }
        _ => Ok(None),
    }
}

/// `grafo.consultar(datos)`.
fn consultar(rutas: &RutasBrida, datos: &Map<String, Value>) -> Result<Map<String, Value>, Fallo> {
    if !igual_a_uno(datos.get("version_contrato"))
        || datos.keys().any(|k| !CAMPOS.contains(&k.as_str()))
    {
        return Ok(fallo_consulta(
            "se requiere version_contrato 1, id y campos admitidos",
            "entrada",
        ));
    }
    let ident = match datos.get("id") {
        Some(Value::String(id)) if !id.chars().all(espacio_py) && id.chars().count() <= 1024 => id,
        _ => return Ok(fallo_consulta("id no válido", "entrada")),
    };
    let limite = entero(datos.get("limite"), 200)?;
    let cursor = entero(datos.get("cursor"), 0)?;
    let limite_bueno = limite.is_some_and(|l| (1..=MAX_RELACIONES).contains(&l));
    if !limite_bueno || cursor.is_none_or(|c| c < 0) {
        return Ok(fallo_consulta(
            "limite debe estar entre 1 y 500, y cursor debe ser no negativo",
            "entrada",
        ));
    }
    let catalogo = catalogo(rutas)?;
    let registro = motores::registro(rutas).map_err(|_| Fallo::excepcion())?;
    if hay_candidatos(ident, &catalogo)? || de_un_motor(ident, &registro) {
        return Err(Fallo::Original);
    }
    // Sin modelos, el grafo solo puede tener el nodo del motor pedido, sin relaciones.
    let Some(motor) = ident
        .strip_prefix("motor:")
        .and_then(|m| registro.get(m).map(|spec| (m, spec)))
    else {
        return Ok(fallo_consulta(
            "no hay una entidad con ese identificador",
            "no_encontrado",
        ));
    };
    // `registro[m].get("nombre")`: una entrada que no es un objeto lanza `AttributeError`.
    let Value::Object(spec) = motor.1 else {
        return Err(Fallo::excepcion());
    };
    let etiqueta = spec
        .get("nombre")
        .filter(|v| brida_nucleo::json_py::verdadero(Some(v)))
        .cloned()
        .unwrap_or_else(|| Value::from(motor.0));
    let mut nodo = Map::new();
    nodo.insert("id".to_owned(), Value::from(ident.as_str()));
    nodo.insert("tipo".to_owned(), Value::from("motor"));
    nodo.insert("etiqueta".to_owned(), etiqueta);
    Ok(ok([
        ("id", Value::from(ident.as_str())),
        ("nodo", Value::Object(nodo)),
        ("relaciones", Value::Array(Vec::new())),
        ("sin_dato", Value::Array(Vec::new())),
        ("siguiente_cursor", Value::Null),
    ]))
}

/// ¿Habla de un modelo que trae un motor consigo (`con_los_de_cada_motor`)? Sus relaciones las da el original.
fn de_un_motor(ident: &str, registro: &Map<String, Value>) -> bool {
    let trae = |spec: &Value, modelo: Option<&str>| {
        let suyo =
            |m: &Value| modelo.is_none_or(|id| m.get("id").and_then(Value::as_str) == Some(id));
        let propio = spec.get("modelo").filter(|m| m.is_object());
        let conocidos = spec.get("modelos_conocidos").and_then(Value::as_array);
        propio.is_some_and(suyo) || conocidos.is_some_and(|l| l.iter().any(suyo))
    };
    match ident.split_once(':') {
        Some(("motor", motor)) => registro.get(motor).is_some_and(|spec| trae(spec, None)),
        Some(("configuracion", modelo)) => registro.values().any(|spec| trae(spec, Some(modelo))),
        _ => false,
    }
}

/// ¿`_candidatos` daría algún modelo, o necesitaría una fuente que aún no está en Rust? `Ok(false)`
/// solo cuando el conjunto sale vacío con el catálogo y nada más; `Err(Original)` si hace falta otra
/// fuente para saberlo.
fn hay_candidatos(ident: &str, catalogo: &Map<String, Value>) -> Result<bool, Fallo> {
    let (tipo, valor) = ident.split_once(':').unwrap_or((ident, ""));
    let fichas = || {
        catalogo
            .iter()
            .filter_map(|(k, s)| s.as_object().map(|s| (k, s)))
    };
    // `motores` es una lista de ids o un objeto {id: ajustes}.
    let declara_motor = |s: &Map<String, Value>| match s.get("motores") {
        Some(Value::Array(l)) => l.iter().any(|x| x.as_str() == Some(valor)),
        Some(Value::Object(o)) => o.contains_key(valor),
        _ => false,
    };
    match tipo {
        "motor" => Ok(fichas().any(|(_, s)| {
            s.get("motor").and_then(Value::as_str) == Some(valor) || declara_motor(s)
        })),
        "configuracion" => Ok(catalogo.contains_key(valor)),
        "desconocido" => {
            // `desconocido:<tipo>:modelo:<id>`: sin modelo no hay nada; con él, el original sabe si es
            // el repositorio de alguna ficha.
            let partes: Vec<&str> = ident.splitn(3, ':').collect();
            let modelo = partes
                .get(2)
                .and_then(|p| p.strip_prefix("modelo:"))
                .unwrap_or_default();
            if modelo.is_empty() {
                return Ok(false);
            }
            Err(Fallo::Original)
        }
        "modelo" | "variante" | "revision" | "archivo" | "almacenamiento" | "generacion"
        | "extra" | "harness" | "medida" | "ajuste" | "incidencia" | "reparacion" | "mejora"
        | "hallazgo" => Err(Fallo::Original),
        _ => Ok(false),
    }
}
