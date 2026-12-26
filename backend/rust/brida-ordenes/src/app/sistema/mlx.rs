//! `_resumen_mlx()`: MLX por entorno y las mejoras seguidas, tal como lo dejó la última
//! pasada de `mlx_entornos` en `~/.minimax/mlx-entornos/estado.json`. Solo lectura.

use brida_nucleo::estado::Fallo;
use brida_nucleo::{RutasBrida, json_py};
use serde_json::{Map, Value, json};

use crate::py;

/// `_resumen_mlx()`: `estado`, `generado`, `motivo`, `entornos` y `mejoras`. Sin estado legible
/// (falta, no es UTF-8, no es JSON o no es un objeto), «sin datos».
///
/// # Errors
///
/// `Excepcion` si `entornos` o `mejoras` no se pueden recorrer (el original lanza fuera de su
/// `try`); `Original` si el JSON solo lo lee Python.
pub(super) fn resumen(rutas: &RutasBrida) -> Result<Value, Fallo> {
    let ruta = format!(
        "{}/.minimax/mlx-entornos/estado.json",
        rutas.entorno().home_para_expandir().trim_end_matches('/')
    );
    // `mlx_entornos.leer_estado()`: lo que no se lee ni se decodifica es el valor por defecto.
    let estado = match py::leer_json(&ruta)? {
        Some(Value::Object(estado)) => estado,
        Some(_) => Map::new(),
        None => {
            let mut defecto = Map::new();
            defecto.insert("estado".to_owned(), json!("sin datos"));
            defecto
        }
    };
    Ok(json!({
        // `.get("estado", "sin datos")`: un `null` explícito se queda.
        "estado": estado.get("estado").cloned().unwrap_or_else(|| json!("sin datos")),
        "generado": estado.get("generado").cloned().unwrap_or(Value::Null),
        "motivo": estado.get("motivo").cloned().unwrap_or(Value::Null),
        "entornos": entornos(estado.get("entornos"))?,
        "mejoras": entornos(estado.get("mejoras"))?,
    }))
}

/// `_entornos_mlx(lista)`: copia de los entornos con `razones` como cadenas legibles. Recorre
/// `lista or []`: de un objeto salen sus claves y de un texto sus caracteres, que no son entornos.
fn entornos(lista: Option<&Value>) -> Result<Value, Fallo> {
    let elementos = match lista {
        _ if !json_py::verdadero(lista) => return Ok(json!([])),
        Some(Value::Array(elementos)) => elementos,
        Some(Value::Object(_) | Value::String(_)) => return Ok(json!([])),
        // Un número o `true` no son iterables: `TypeError`.
        _ => return Err(Fallo::excepcion()),
    };
    let salida = elementos
        .iter()
        .filter_map(Value::as_object)
        .map(|e| {
            let mut copia = e.clone();
            match e.get("razones") {
                Some(Value::Array(razones)) => {
                    let legibles = razones.iter().map(razon_legible).collect();
                    copia.insert("razones".to_owned(), Value::Array(legibles));
                }
                None | Some(Value::Null) => {}
                Some(otra) => {
                    copia.insert("razones".to_owned(), json!([razon_legible(otra)]));
                }
            }
            Value::Object(copia)
        })
        .collect();
    Ok(Value::Array(salida))
}

/// `_razon_legible(r)`: el formato nuevo (`{codigo, detalle}`) como `codigo: detalle` y el viejo
/// (una cadena suelta) recortado.
fn razon_legible(r: &Value) -> Value {
    let texto = match r {
        Value::Null => String::new(),
        Value::Object(o) => {
            let campo = |clave: &str| {
                let valor = o.get(clave).filter(|v| json_py::verdadero(Some(v)));
                valor.map_or_else(String::new, |v| recortar(&py::texto_de(Some(v))))
            };
            let (codigo, detalle) = (campo("codigo"), campo("detalle"));
            match (codigo.is_empty(), detalle.is_empty()) {
                (false, false) => format!("{codigo}: {detalle}"),
                (_, false) => detalle,
                _ => codigo,
            }
        }
        otro => recortar(&py::texto_de(Some(otro))),
    };
    Value::from(texto)
}

/// `str.strip()` de Python.
fn recortar(texto: &str) -> String {
    texto.trim_matches(py::espacio).to_owned()
}

#[cfg(test)]
mod pruebas {
    use serde_json::json;

    use super::{entornos, razon_legible};

    #[test]
    fn razones_legibles_en_los_dos_formatos() {
        assert_eq!(
            razon_legible(&json!({"codigo": " c ", "detalle": "d\u{1f}"})),
            json!("c: d")
        );
        assert_eq!(
            razon_legible(&json!({"codigo": "c", "detalle": 0})),
            json!("c")
        );
        assert_eq!(razon_legible(&json!({"detalle": "d"})), json!("d"));
        assert_eq!(razon_legible(&json!(null)), json!(""));
        assert_eq!(razon_legible(&json!(1.5)), json!("1.5"));
        assert_eq!(razon_legible(&json!([1, "a"])), json!("[1, 'a']"));
    }

    #[test]
    fn entornos_copia_y_convierte_razones() {
        let lista =
            json!([{"id": "a", "razones": "x"}, 3, {"id": "b", "razones": ["y", {"codigo": "z"}]}]);
        assert_eq!(
            entornos(Some(&lista)).ok(),
            Some(json!([{"id": "a", "razones": ["x"]}, {"id": "b", "razones": ["y", "z"]}]))
        );
        assert_eq!(entornos(Some(&json!({"a": 1}))).ok(), Some(json!([])));
        assert_eq!(entornos(Some(&json!(0))).ok(), Some(json!([])));
        assert!(entornos(Some(&json!(2))).is_err());
    }
}
