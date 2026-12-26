//! Registro local de los errores internos (`gestor_modelos/errores_internos.py`): qué orden falló y en qué línea.
//!
//! La respuesta a la app no dice más que «error interno de preparación». Aquí queda el resto, sin
//! argumentos, rutas de la persona ni contenido: la orden, el archivo del programa y su línea. El
//! archivo y su formato son los mismos que escribe Python.

use std::panic::Location;
use std::path::Path;
use std::sync::Mutex;

use serde_json::{Map, Value, json};

use crate::{Cerrojo, RutasBrida, util};

/// `errores_internos.NOMBRE`.
const NOMBRE: &str = "errores-internos.json";
/// `errores_internos.MAX_ERRORES`.
const MAX_ERRORES: usize = 40;
/// Lo que ocupa la columna `tipo`: en Rust el fallo no tiene clase, solo sitio.
const TIPO: &str = "Excepcion";

/// Dónde nació el último [`crate::estado::Fallo::Excepcion`]. Una orden responde un solo fallo y se
/// propaga nada más nacer, así que el último es el suyo.
static ULTIMO: Mutex<Option<&'static Location<'static>>> = Mutex::new(None);

/// Recuerda el sitio de un fallo recién nacido.
pub(crate) fn recordar(sitio: &'static Location<'static>) {
    if let Ok(mut ultimo) = ULTIMO.lock() {
        *ultimo = Some(sitio);
    }
}

/// El archivo relativo al espacio de trabajo (`brida-ordenes/src/…`), nunca la carpeta donde se compiló.
fn relativo(archivo: &str) -> &str {
    archivo
        .find("/brida-")
        .map_or(archivo, |i| archivo.get(i + 1..).unwrap_or(archivo))
}

fn es_orden(orden: &str) -> bool {
    orden.len() <= 40
        && orden.starts_with(|c: char| c.is_ascii_lowercase())
        && orden
            .chars()
            .all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || c == '-')
}

/// Apunta el último fallo como el de `orden`. Nunca falla ni espera: quien lo llama ya está
/// respondiendo por un error.
pub fn anotar(rutas: &RutasBrida, orden: &str) {
    let sitio = ULTIMO.lock().ok().and_then(|ultimo| *ultimo);
    let (archivo, linea) = sitio.map_or(("desconocido", 0), |s| (relativo(s.file()), s.line()));
    let orden = if es_orden(orden) { orden } else { "otra" };
    let ruta = rutas.estado(NOMBRE);
    let Ok(_turno) = Cerrojo::intentar(Path::new(&format!("{ruta}.lock"))) else {
        return;
    };
    let ahora = jiff::Timestamp::now()
        .strftime("%Y-%m-%dT%H:%M:%SZ")
        .to_string();
    let previas = std::fs::read(&ruta)
        .ok()
        .and_then(|b| serde_json::from_slice::<Value>(&b).ok())
        .and_then(|mut d| d.get_mut("errores").map(Value::take));
    let mut filas: Vec<Map<String, Value>> = match previas {
        Some(Value::Array(filas)) => filas
            .into_iter()
            .filter_map(|f| match f {
                Value::Object(fila) => Some(fila),
                _ => None,
            })
            .collect(),
        _ => Vec::new(),
    };
    let clave = [
        ("orden", json!(orden)),
        ("tipo", json!(TIPO)),
        ("archivo", json!(archivo)),
        ("linea", json!(linea)),
    ];
    let previa = filas
        .iter()
        .position(|f| clave.iter().all(|(k, v)| f.get(*k) == Some(v)))
        .map(|i| filas.remove(i));
    let dato = |campo: &str| previa.as_ref().and_then(|p| p.get(campo)).cloned();
    let mut fila: Map<String, Value> = clave.into_iter().map(|(k, v)| (k.to_owned(), v)).collect();
    let veces = dato("veces").and_then(|v| v.as_i64()).unwrap_or(0);
    fila.insert("veces".to_owned(), json!(veces.saturating_add(1)));
    let primera = dato("primera").filter(Value::is_string);
    fila.insert(
        "primera".to_owned(),
        primera.unwrap_or_else(|| json!(ahora)),
    );
    fila.insert("ultima".to_owned(), json!(ahora));
    filas.push(fila);
    let sobran = filas.len().saturating_sub(MAX_ERRORES);
    filas.drain(..sobran);
    let _ = util::guardar_json(
        Path::new(&ruta),
        &json!({"version": 1, "errores": filas}),
        None,
    );
}

#[cfg(test)]
mod pruebas {
    use super::{es_orden, relativo};

    #[test]
    fn ni_carpeta_de_compilacion_ni_argumentos() {
        assert_eq!(
            relativo("/Users/alguien/brida/backend/rust/brida-ordenes/src/app/mod.rs"),
            "brida-ordenes/src/app/mod.rs",
            "sobra la carpeta donde se compiló"
        );
        assert_eq!(
            relativo("brida-nucleo/src/estado.rs"),
            "brida-nucleo/src/estado.rs",
            "ya era relativo"
        );
        assert!(es_orden("generar-recursos"), "una orden de Brida");
        assert!(!es_orden("/Users/alguien/foto.png"), "un argumento no");
    }
}
