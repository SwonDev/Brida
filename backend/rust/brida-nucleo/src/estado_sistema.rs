//! `estado_sistema.py`: el estado del sistema para la App, sin secretos y sin efectos. Por ahora,
//! `cuentas()`: una fila por proveedor con la presencia, el usuario, la fecha y el origen de la
//! clave, nunca su valor.

use std::path::Path;

use serde_json::{Map, Value};

use crate::RutasBrida;
use crate::credenciales::{self, Origen, Proveedor};
use crate::estado::Fallo;
use crate::json_py;

/// `_texto_o_none(valor)`: el `str()` de un texto o un número (un booleano también lo es en
/// Python) que no quede vacío al recortarlo; `None` para lo demás.
#[must_use]
pub fn texto_o_none(valor: Option<&Value>) -> Option<String> {
    let valor =
        valor.filter(|v| matches!(v, Value::String(_) | Value::Number(_) | Value::Bool(_)))?;
    let texto = json_py::str_py(Some(valor))?;
    let recortado =
        texto.trim_matches(|c: char| c.is_whitespace() || ('\x1c'..='\x1f').contains(&c));
    (!recortado.is_empty()).then_some(texto)
}

/// `cuentas()`: `{"error": None, "hf": {…}, "civitai": {…}}`. Cada fila lleva `vinculada`
/// (la clave está en el llavero), `usuario` y `fecha` de `cuentas.json` y `origen`; con
/// `respaldo_activo` y `archivo_secretos` si el archivo de secretos aún entrega una clave. Un
/// `cuentas.json` que no es un objeto cuenta como vacío.
///
/// # Errors
///
/// [`Fallo::Original`] si `cuentas.json` o el respaldo tienen algo que solo el original lee igual.
pub fn cuentas(rutas: &RutasBrida) -> Result<Map<String, Value>, Fallo> {
    let mut salida = Map::new();
    salida.insert("error".to_owned(), Value::Null);
    // `util.leer_json(CUENTAS_JSON, {}) or {}`.
    let datos = match json_py::leer_archivo(Path::new(&rutas.estado("cuentas.json")))? {
        Some(Value::Object(datos)) => datos,
        _ => Map::new(),
    };
    let archivo = credenciales::ruta_respaldo(rutas).unwrap_or_default();
    for proveedor in Proveedor::TODOS {
        let entrada = datos.get(proveedor.clave()).and_then(Value::as_object);
        let campo = |nombre: &str| {
            texto_o_none(entrada.and_then(|e| e.get(nombre))).map_or(Value::Null, Value::from)
        };
        let origen = credenciales::origen(rutas, proveedor)?;
        let mut fila = Map::new();
        fila.insert(
            "vinculada".to_owned(),
            Value::from(origen == Origen::Llavero),
        );
        fila.insert("usuario".to_owned(), campo("usuario"));
        fila.insert("fecha".to_owned(), campo("fecha"));
        fila.insert("origen".to_owned(), Value::from(origen.texto()));
        if credenciales::respaldo_activo(rutas, proveedor)? || origen == Origen::Archivo {
            fila.insert("respaldo_activo".to_owned(), Value::Bool(true));
            if !archivo.is_empty() {
                fila.insert("archivo_secretos".to_owned(), Value::from(archivo.as_str()));
            }
        }
        salida.insert(proveedor.clave().to_owned(), Value::Object(fila));
    }
    Ok(salida)
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn texto_o_none_como_python() {
        let caso = |v: Value| texto_o_none(Some(&v));
        assert_eq!(caso(Value::from("ana")).as_deref(), Some("ana"));
        assert_eq!(
            caso(Value::from(" ana ")).as_deref(),
            Some(" ana "),
            "no recorta"
        );
        assert_eq!(caso(Value::from(" \x1c")), None, "solo espacio de Python");
        assert_eq!(caso(Value::from(3)).as_deref(), Some("3"));
        assert_eq!(caso(Value::from(1.5)).as_deref(), Some("1.5"));
        assert_eq!(caso(Value::Bool(true)).as_deref(), Some("True"));
        assert_eq!(caso(Value::Null), None);
        assert_eq!(caso(serde_json::json!(["a"])), None);
        assert_eq!(texto_o_none(None), None);
    }
}
