//! El índice global de embeddings (`busqueda/index.json`): `_cargar_indice` y `_guardar_indice`.
//! Cada entrada se guarda por el SHA-256 del texto del documento.

use std::cmp::Ordering;
use std::io::Read as _;
use std::os::unix::fs::{OpenOptionsExt as _, PermissionsExt as _};
use std::path::Path;

use brida_nucleo::estado::Fallo;
use brida_nucleo::{json_py, util};
use serde_json::{Map, Value};

/// `MAX_INDICE`: las entradas más recientes que se conservan.
const MAX_INDICE: usize = 1500;
/// El tamaño máximo del índice que se lee.
const MAX_BYTES: u64 = 128 * 1024 * 1024;

/// `_cargar_indice(ruta)["documentos"]`: las entradas saneadas (`embedding`, `texto` y `fecha`),
/// acotadas a las más recientes. Vacío si el archivo no se lee; `Err(Original)` si solo el original
/// lo lee igual.
pub(super) fn cargar(ruta: &str) -> Result<Map<String, Value>, Fallo> {
    let Some(datos) = leer(ruta)? else {
        return Ok(Map::new());
    };
    let Some(docs) = datos.get("documentos").and_then(Value::as_object) else {
        return Ok(Map::new());
    };
    let mut saneados = Map::new();
    for (h, v) in docs {
        let (Some(embedding), Some(texto)) = (
            v.get("embedding").filter(|e| e.is_array()),
            v.get("texto").filter(|t| t.is_string()),
        ) else {
            continue;
        };
        let fecha = v
            .get("fecha")
            .filter(|f| f.is_number() || f.is_boolean())
            .cloned()
            .unwrap_or(Value::Null);
        let entrada: Map<String, Value> = [
            ("embedding".to_owned(), embedding.clone()),
            ("texto".to_owned(), texto.clone()),
            ("fecha".to_owned(), fecha),
        ]
        .into_iter()
        .collect();
        saneados.insert(h.clone(), Value::Object(entrada));
    }
    recientes(saneados)
}

/// El JSON del índice, o `None` si no se abre sin seguir enlaces, no es un archivo normal, pasa de
/// 128 MiB, no es UTF-8 o no es un objeto.
fn leer(ruta: &str) -> Result<Option<Value>, Fallo> {
    // Python abre sin `O_NONBLOCK`; con él, una tubería con ese nombre no deja la búsqueda colgada
    // y se descarta igual que cualquier archivo que no es normal.
    let Ok(mut archivo) = std::fs::OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK)
        .open(ruta)
    else {
        return Ok(None);
    };
    let normal = archivo
        .metadata()
        .is_ok_and(|m| m.is_file() && m.len() <= MAX_BYTES);
    let mut bytes = Vec::new();
    if !normal || archivo.read_to_end(&mut bytes).is_err() {
        return Ok(None);
    }
    let Ok(texto) = String::from_utf8(bytes) else {
        return Ok(None);
    };
    Ok(json_py::cargar(&texto)?.filter(Value::is_object))
}

/// La clave de antigüedad de una entrada, `(fecha is not None, fecha or 0.0)`.
fn antiguedad(entrada: &Value) -> Result<(bool, f64), Fallo> {
    match entrada.get("fecha") {
        None | Some(Value::Null) => Ok((false, 0.0)),
        Some(Value::Bool(b)) => Ok((true, f64::from(u8::from(*b)))),
        Some(Value::Number(n)) => {
            // Python compara enteros y reales exactos: fuera de 2^53, el original.
            let exacto = n.is_f64() || n.as_i64().is_some_and(|i| i.unsigned_abs() <= 1 << 53);
            match n.as_f64() {
                Some(f) if exacto => Ok((true, f)),
                _ => Err(Fallo::Original),
            }
        }
        Some(_) => Err(Fallo::Original),
    }
}

/// Las `MAX_INDICE` entradas más recientes, en un orden estable (`sorted(…, reverse=True)`).
fn recientes(docs: Map<String, Value>) -> Result<Map<String, Value>, Fallo> {
    if docs.len() <= MAX_INDICE {
        return Ok(docs);
    }
    let mut con_clave = docs
        .into_iter()
        .map(|(h, v)| antiguedad(&v).map(|k| (k, h, v)))
        .collect::<Result<Vec<_>, Fallo>>()?;
    con_clave.sort_by(|(a, _, _), (b, _, _)| {
        b.0.cmp(&a.0)
            .then_with(|| b.1.partial_cmp(&a.1).unwrap_or(Ordering::Equal))
    });
    Ok(con_clave
        .into_iter()
        .take(MAX_INDICE)
        .map(|(_, h, v)| (h, v))
        .collect())
}

/// Si el índice, con hasta `nuevas` entradas más, puede pasar del tope y alguna fecha solo la
/// compara bien el original.
pub(super) fn comprobar_tope(docs: &Map<String, Value>, nuevas: usize) -> Result<(), Fallo> {
    if docs.len() + nuevas > MAX_INDICE {
        for v in docs.values() {
            antiguedad(v)?;
        }
    }
    Ok(())
}

/// `_guardar_indice(indice, ruta)`: la carpeta con 0700, sin escribir a través de un enlace y el
/// archivo con 0600. El original ignora cualquier error.
pub(super) fn guardar(ruta: &str, docs: Map<String, Value>) -> Result<(), ()> {
    let ruta = Path::new(ruta);
    let carpeta = ruta.parent().ok_or(())?;
    std::fs::create_dir_all(carpeta).map_err(|_| ())?;
    std::fs::set_permissions(carpeta, std::fs::Permissions::from_mode(0o700)).map_err(|_| ())?;
    if std::fs::symlink_metadata(ruta).is_ok_and(|m| m.file_type().is_symlink()) {
        return Err(());
    }
    // `comprobar_tope` ya vio que las fechas se comparan bien.
    let docs = recientes(docs).map_err(|_| ())?;
    let indice: Map<String, Value> = [
        ("version".to_owned(), Value::from(1)),
        ("documentos".to_owned(), Value::Object(docs)),
    ]
    .into_iter()
    .collect();
    util::guardar_json(ruta, &Value::Object(indice), Some(0o600)).map_err(|_| ())
}

#[cfg(test)]
mod pruebas {
    use super::*;
    use serde_json::json;

    #[test]
    fn el_tope_conserva_las_recientes_en_orden_estable() {
        let mut docs = Map::new();
        for i in 0..=MAX_INDICE {
            let fecha = match i {
                0 => Value::Null,
                1 => json!(true),
                _ => json!(5),
            };
            docs.insert(format!("h{i}"), json!({"fecha": fecha}));
        }
        let quedan = recientes(docs).expect("se ordena aquí");
        assert_eq!(quedan.len(), MAX_INDICE);
        assert!(!quedan.contains_key("h0"));
        assert_eq!(quedan.keys().next().map(String::as_str), Some("h2"));
        assert_eq!(quedan.keys().next_back().map(String::as_str), Some("h1"));
        let mut grandes = Map::new();
        for i in 0..=MAX_INDICE {
            grandes.insert(format!("h{i}"), json!({"fecha": 9_007_199_254_740_993_u64}));
        }
        assert!(comprobar_tope(&grandes, 0).is_err());
    }
}
