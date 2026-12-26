//! `modelos-control documentos …` (`_despachar_documentos` de `app_api` y `documentos`): las
//! colecciones de documentos locales con que conversa el Asistente.
//!
//! Se responden aquí el despachador, `listar`, `estado` y `borrar`, y `consultar` cuando el reindexado
//! previo no cambia nada (`consultar.rs`). Lo demás lo resuelve el original:
//! - `crear` y `vigilar`, que registran y lanzan el trabajo de indexado de Python;
//! - la consulta que reindexa de verdad (extrae PDF, DOCX y URL, trocea y pide los embeddings), la que
//!   tiene que arrancar el servicio de Mistral y la de una colección sin nada indexado, cuyo modelo
//!   depende de cuáles tiene este Mac;
//! - cualquier trabajo `indexar_documentos` en el registro, cuya vida mide el original con la tabla de
//!   procesos;
//! - los valores del índice que Python convierte, compara o recorre de otro modo.

use std::fs;
use std::path::Path;
use std::process::ExitCode;

use brida_nucleo::estado::Fallo;
use brida_nucleo::{Cerrojo, RutasBrida, json_py};
use serde_json::{Map, Value};

use super::artefactos::{crear_privada, hay_trabajo, leer_json, minusculas, recortar, unir};
use super::{arrancar, entrada_de_familia, error, ok, responder};

mod consultar;

pub(super) use consultar::{Sumando, suma_python};

type Campos = Map<String, Value>;

/// `MAX_STDIN`.
const MAX_ENTRADA: usize = 32 * 1024;
/// `TIPO_TRABAJO`.
const TIPO_TRABAJO: &str = "indexar_documentos";
/// `MAX_CONSULTA`.
const MAX_CONSULTA: usize = 500;
/// `VIGILANCIA_INTERVALO_DEFECTO`.
const INTERVALO_DEFECTO: i64 = 300;
/// `MODELO_DEFECTO` y `MODELO_MISTRAL` con su dimensión (`DIMENSIONES_POR_MODELO`).
const MODELO_DEFECTO: (&str, i64) = ("embeddinggemma-2", 256);
const MODELO_MISTRAL: (&str, i64) = ("mistral-multimodal-embed-1b", 1024);
/// `URL_DEFAULT`.
const URL_DEFECTO: &str = "http://127.0.0.1:8737";

/// Responde `documentos …` o declina (`None`) antes de imprimir nada.
pub(super) fn ejecutar(argumentos: &[String]) -> Option<ExitCode> {
    let rutas = arrancar(argumentos)?;
    let respuesta = despachar(&rutas, argumentos);
    responder(&rutas, respuesta)
}

fn despachar(rutas: &RutasBrida, argv: &[String]) -> Result<Campos, Fallo> {
    let resto: Vec<&str> = argv.iter().skip(1).map(String::as_str).collect();
    match resto.as_slice() {
        ["listar", "--json"] => listar(rutas),
        // Registran y lanzan el trabajo de indexado de Python.
        ["crear", "--json-stdin"] | ["vigilar", _, "--json"] => Err(Fallo::Original),
        ["estado", id, "--json"] => estado(rutas, id),
        ["consultar", id, "--json-stdin"] => match entrada_de_familia(MAX_ENTRADA)? {
            Ok(datos) => consultar::consultar(rutas, id, &datos),
            Err(respuesta) => Ok(respuesta),
        },
        ["borrar", id, "--json"] => borrar(rutas, id),
        _ => Ok(error("entrada", "documentos: forma no admitida", None)),
    }
}

/// `[A-Za-z0-9_-]{1,64}`, el identificador de una colección.
fn id_valido(id: &str) -> bool {
    (1..=64).contains(&id.len())
        && id
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b == b'_' || b == b'-')
}

/// `_dir_colecciones()`.
fn carpeta(rutas: &RutasBrida) -> String {
    rutas.estado("documentos")
}

/// `_cerrojo_coleccion(id)`: la carpeta privada de las colecciones y el cerrojo de esta.
fn cerrojo(rutas: &RutasBrida, id: &str) -> Result<Cerrojo, Fallo> {
    let carpeta = carpeta(rutas);
    crear_privada(&carpeta)?;
    Cerrojo::tomar(&Path::new(&carpeta).join(format!(".cerrojo-{id}")))
        .map_err(|_| Fallo::excepcion())
}

/// `_leer_indice(id)`: el objeto, o `None` si no se lee o no es un objeto.
fn leer_indice(rutas: &RutasBrida, id: &str) -> Result<Option<Campos>, Fallo> {
    let ruta = unir(&unir(&carpeta(rutas), id), "indice.json");
    Ok(match leer_json(&ruta)? {
        Some(Value::Object(indice)) => Some(indice),
        _ => None,
    })
}

/// `_reconciliar_trabajo` y `_job_de`: con un trabajo de indexado en el registro, el original.
fn sin_trabajo(rutas: &RutasBrida) -> Result<(), Fallo> {
    if hay_trabajo(rutas, TIPO_TRABAJO)? {
        return Err(Fallo::Original);
    }
    Ok(())
}

/// `list(valor or [])`: un texto da sus caracteres y un objeto sus claves. Lo que `list()` no
/// recorre lanza `TypeError`: lo responde el original.
fn lista_py(valor: Option<&Value>) -> Result<Value, Fallo> {
    if !json_py::verdadero(valor) {
        return Ok(Value::Array(Vec::new()));
    }
    match valor {
        Some(Value::Array(lista)) => Ok(Value::Array(lista.clone())),
        Some(Value::String(texto)) => Ok(Value::Array(
            texto.chars().map(|c| Value::from(c.to_string())).collect(),
        )),
        Some(Value::Object(mapa)) => Ok(Value::Array(
            mapa.keys().map(|k| Value::from(k.as_str())).collect(),
        )),
        _ => Err(Fallo::Original),
    }
}

/// `len(valor or [])`.
fn largo_py(valor: Option<&Value>) -> Result<usize, Fallo> {
    if !json_py::verdadero(valor) {
        return Ok(0);
    }
    match valor {
        Some(Value::Array(lista)) => Ok(lista.len()),
        Some(Value::String(texto)) => Ok(texto.chars().count()),
        Some(Value::Object(mapa)) => Ok(mapa.len()),
        _ => Err(Fallo::Original),
    }
}

/// `int(valor or defecto)`: un entero tal cual, un flotante truncado, `True` como 1. Un texto, que
/// `int()` lee a su manera, o lo que no convierte, los resuelve el original.
fn entero_py(valor: Option<&Value>, defecto: i64) -> Result<Value, Fallo> {
    if !json_py::verdadero(valor) {
        return Ok(Value::from(defecto));
    }
    match valor {
        Some(Value::Bool(_)) => Ok(Value::from(1)),
        Some(Value::Number(n)) if n.is_f64() => {
            let truncado = n.as_f64().map(f64::trunc).ok_or(Fallo::Original)?;
            // Fuera de `i64` el entero de Python no cabe en el JSON de `serde_json`.
            format!("{truncado}")
                .parse::<i64>()
                .map(Value::from)
                .map_err(|_| Fallo::Original)
        }
        Some(Value::Number(n)) => Ok(Value::Number(n.clone())),
        _ => Err(Fallo::Original),
    }
}

/// `_normalizar_modelo_embed(valor)`: el modelo conocido, o la clave en minúsculas tal cual.
fn modelo_embed(valor: Option<&Value>) -> Result<String, Fallo> {
    if !json_py::verdadero(valor) {
        return Ok(MODELO_DEFECTO.0.to_owned());
    }
    // `str()` de una lista o un objeto es su `repr`: lo da el original.
    let texto = json_py::str_py(valor).ok_or(Fallo::Original)?;
    let clave = minusculas(recortar(&texto))?;
    Ok(match clave.as_str() {
        "" | "egemma" | "embeddinggemma" => MODELO_DEFECTO.0.to_owned(),
        "mistral" | "mistral-embed" | "mistral-multimodal-embed" => MODELO_MISTRAL.0.to_owned(),
        _ => clave,
    })
}

/// `idx.get("dimension") or _dimension_de(modelo)`.
fn dimension(indice: &Campos, modelo: &str) -> Value {
    match indice.get("dimension") {
        Some(d) if json_py::verdadero(Some(d)) => d.clone(),
        _ if modelo == MODELO_MISTRAL.0 => Value::from(MODELO_MISTRAL.1),
        _ => Value::from(MODELO_DEFECTO.1),
    }
}

/// `{"total", "indexados", "con_error", "fragmentos"}` de `archivos` y `fragmentos`.
fn resumen_archivos(indice: &Campos) -> Result<Value, Fallo> {
    let archivos = match indice.get("archivos") {
        Some(a) if !json_py::verdadero(Some(a)) => Vec::new(),
        None => Vec::new(),
        // `.values()` de algo que no es un diccionario lanza `AttributeError`.
        Some(Value::Object(a)) => a.values().collect(),
        Some(_) => return Err(Fallo::Original),
    };
    let mut con_error = 0_usize;
    for archivo in &archivos {
        let Value::Object(archivo) = archivo else {
            return Err(Fallo::Original);
        };
        if json_py::verdadero(archivo.get("error")) {
            con_error += 1;
        }
    }
    Ok(Value::Object(
        [
            ("total", Value::from(archivos.len())),
            ("indexados", Value::from(archivos.len() - con_error)),
            ("con_error", Value::from(con_error)),
            (
                "fragmentos",
                Value::from(largo_py(indice.get("fragmentos"))?),
            ),
        ]
        .into_iter()
        .map(|(k, v)| (k.to_owned(), v))
        .collect(),
    ))
}

/// La ficha común de `listar` y `estado`, con el `estado` que corresponda.
fn coleccion(indice: &Campos, estado: Value) -> Result<Campos, Fallo> {
    let campo = |k: &str| indice.get(k).cloned().unwrap_or(Value::Null);
    let modelo = modelo_embed(indice.get("modelo_embed"))?;
    let dimension = dimension(indice, &modelo);
    Ok([
        ("id", campo("id")),
        ("nombre", campo("nombre")),
        ("estado", estado),
        ("modelo_embed", Value::from(modelo)),
        ("dimension", dimension),
        ("creado", campo("creado")),
        ("actualizado", campo("actualizado")),
        ("rutas", lista_py(indice.get("rutas"))?),
        ("urls", lista_py(indice.get("urls"))?),
    ]
    .into_iter()
    .map(|(k, v)| (k.to_owned(), v))
    .collect())
}

/// `_vigilancia_publica(idx)` sin trabajo vivo (con trabajo, deriva antes).
fn vigilancia_publica(indice: &Campos) -> Result<Option<Value>, Fallo> {
    let Some(Value::Object(vigilancia)) = indice.get("vigilancia") else {
        return Ok(None);
    };
    let vacio = Campos::new();
    let cambios = match vigilancia.get("cambios") {
        Some(Value::Object(c)) => c,
        _ => &vacio,
    };
    let estado = match vigilancia.get("estado") {
        // Un «indexando» sin trabajo vivo es lo que dejó el último barrido.
        Some(Value::String(e)) if e == "indexando" => {
            if indice.get("estado").and_then(Value::as_str) == Some("fallido") {
                Value::from("error")
            } else {
                Value::from("ok")
            }
        }
        Some(e) if json_py::verdadero(Some(e)) => e.clone(),
        _ => Value::from("pendiente"),
    };
    let mut numeros = Campos::new();
    for clave in ["altas", "cambios", "bajas"] {
        numeros.insert(clave.to_owned(), entero_py(cambios.get(clave), 0)?);
    }
    let vista: Campos = [
        (
            "activa",
            Value::Bool(json_py::verdadero(vigilancia.get("activa"))),
        ),
        (
            "intervalo_s",
            entero_py(vigilancia.get("intervalo_s"), INTERVALO_DEFECTO)?,
        ),
        (
            "ultima",
            vigilancia.get("ultima").cloned().unwrap_or(Value::Null),
        ),
        ("estado", estado),
        ("cambios", Value::Object(numeros)),
        ("sin_respuesta", lista_py(vigilancia.get("sin_respuesta"))?),
        ("faltan", lista_py(vigilancia.get("faltan"))?),
    ]
    .into_iter()
    .map(|(k, v)| (k.to_owned(), v))
    .collect();
    Ok(Some(Value::Object(vista)))
}

/// `listar()`: las colecciones con un índice legible, por orden de identificador.
fn listar(rutas: &RutasBrida) -> Result<Campos, Fallo> {
    let carpeta = carpeta(rutas);
    let mut ids: Vec<String> = Vec::new();
    if Path::new(&carpeta).is_dir() {
        for entrada in fs::read_dir(&carpeta).map_err(|_| Fallo::Original)? {
            let entrada = entrada.map_err(|_| Fallo::Original)?;
            if let Some(nombre) = entrada.file_name().to_str()
                && id_valido(nombre)
            {
                ids.push(nombre.to_owned());
            }
        }
    }
    ids.sort_unstable();
    let mut colecciones = Vec::new();
    let mut trabajo_visto = false;
    for id in ids {
        let Some(indice) = leer_indice(rutas, &id)? else {
            continue;
        };
        let archivos = resumen_archivos(&indice)?;
        let mut ficha = coleccion(
            &indice,
            indice.get("estado").cloned().unwrap_or(Value::Null),
        )?;
        ficha.insert("archivos".to_owned(), archivos);
        if !trabajo_visto {
            sin_trabajo(rutas)?;
            trabajo_visto = true;
        }
        if let Some(vigilancia) = vigilancia_publica(&indice)? {
            ficha.insert("vigilancia".to_owned(), vigilancia);
        }
        colecciones.push(Value::Object(ficha));
    }
    Ok(ok([("colecciones", Value::Array(colecciones))]))
}

/// `estado(id)`.
fn estado(rutas: &RutasBrida, id: &str) -> Result<Campos, Fallo> {
    if !id_valido(id) {
        return Ok(error(
            "coleccion",
            "identificador de colección inválido",
            None,
        ));
    }
    let _cerrojo = cerrojo(rutas, id)?;
    sin_trabajo(rutas)?;
    let Some(indice) = leer_indice(rutas, id)? else {
        return Ok(error("coleccion", "la colección no existe", None));
    };
    let errores = lista_py(indice.get("errores"))?;
    let archivos = resumen_archivos(&indice)?;
    let estado = indice
        .get("estado")
        .cloned()
        .unwrap_or_else(|| Value::from("listo"));
    let mut ficha = coleccion(&indice, estado)?;
    if let Some(vigilancia) = vigilancia_publica(&indice)? {
        ficha.insert("vigilancia".to_owned(), vigilancia);
    }
    let progreso: Campos = [("hechos", Value::from(0)), ("total", Value::from(0))]
        .into_iter()
        .map(|(k, v)| (k.to_owned(), v))
        .collect();
    Ok(ok([
        ("coleccion", Value::Object(ficha)),
        ("trabajo", Value::Null),
        ("progreso", Value::Object(progreso)),
        ("archivos", archivos),
        ("errores", errores),
    ]))
}

/// `{"id", "nombre"}` de la colección.
fn identidad(indice: &Campos) -> Value {
    let campo = |k: &str| indice.get(k).cloned().unwrap_or(Value::Null);
    Value::Object(
        [("id", campo("id")), ("nombre", campo("nombre"))]
            .into_iter()
            .map(|(k, v)| (k.to_owned(), v))
            .collect(),
    )
}

/// `shutil.rmtree(ruta, ignore_errors=True)`: borra lo que pueda, sin seguir enlaces. Un enlace
/// en lugar de la carpeta no se borra (`rmtree` lo rechaza y el error se ignora).
fn borrar_arbol(ruta: &Path) {
    if fs::symlink_metadata(ruta).is_ok_and(|m| m.file_type().is_symlink()) {
        return;
    }
    if let Ok(entradas) = fs::read_dir(ruta) {
        for entrada in entradas.flatten() {
            let hija = entrada.path();
            if entrada.file_type().is_ok_and(|t| t.is_dir()) {
                borrar_arbol(&hija);
            } else {
                let _ = fs::remove_file(&hija);
            }
        }
    }
    let _ = fs::remove_dir(ruta);
}

/// `borrar(id)`.
fn borrar(rutas: &RutasBrida, id: &str) -> Result<Campos, Fallo> {
    if !id_valido(id) {
        return Ok(error(
            "coleccion",
            "identificador de colección inválido",
            None,
        ));
    }
    let _cerrojo = cerrojo(rutas, id)?;
    sin_trabajo(rutas)?;
    let Some(indice) = leer_indice(rutas, id)? else {
        return Ok(error("coleccion", "la colección no existe", None));
    };
    borrar_arbol(Path::new(&unir(&carpeta(rutas), id)));
    Ok(ok([
        ("coleccion", identidad(&indice)),
        ("eliminado", Value::Bool(true)),
    ]))
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn list_y_len_recorren_como_python() {
        let texto = Value::from("añ");
        assert_eq!(
            lista_py(Some(&texto)).ok(),
            Some(Value::from(vec!["a", "ñ"]))
        );
        assert_eq!(largo_py(Some(&texto)).ok(), Some(2));
        assert_eq!(
            lista_py(Some(&Value::from(0))).ok(),
            Some(Value::Array(vec![]))
        );
        assert!(lista_py(Some(&Value::from(3))).is_err());
    }

    #[test]
    fn int_trunca_los_flotantes_y_lee_true_como_uno() {
        assert_eq!(
            entero_py(Some(&Value::from(2.9)), 0).ok(),
            Some(Value::from(2))
        );
        assert_eq!(
            entero_py(Some(&Value::from(-2.9)), 0).ok(),
            Some(Value::from(-2))
        );
        assert_eq!(
            entero_py(Some(&Value::Bool(true)), 0).ok(),
            Some(Value::from(1))
        );
        assert_eq!(
            entero_py(Some(&Value::Null), 300).ok(),
            Some(Value::from(300))
        );
        assert!(entero_py(Some(&Value::from("5")), 0).is_err());
        assert!(entero_py(Some(&Value::from(1e300)), 0).is_err());
    }
}
