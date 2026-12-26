//! `traducir_razonamiento(ident, peticion, crudo)`: el esfuerzo de razonamiento estándar de `OpenAI`
//! (`reasoning_effort` o `reasoning: {effort}`) pasa a la variable de la plantilla que el catálogo
//! indica con `razonamiento_plantilla` (`{"clave": …, "mapa": {…}}`). Los motores que lo leen de
//! `chat_template_kwargs` (Inkling 2 Mini, Hy4-Flash, `SenseNova`…) no aplican el estándar. El nivel
//! del menú (`razonamiento_defecto`) vale si el programa no pide ninguno, o siempre con
//! `razonamiento_forzar`.

use serde_json::{Map, Value};

use brida_nucleo::json_py;

use crate::servidor::gestor::Fallo;

/// Traduce el esfuerzo en `datos`, la petición que el original sigue usando después (la de
/// `_reapuntar_modelo`), y devuelve el cuerpo que va al motor: el mismo si no hay nada que
/// traducir, o el JSON compacto sin `ensure_ascii`.
pub(super) fn traducir(
    spec: &Map<String, Value>,
    datos: &mut Map<String, Value>,
    crudo: Vec<u8>,
) -> Result<Vec<u8>, Fallo> {
    let conf = spec.get("razonamiento_plantilla");
    if !json_py::verdadero(conf) {
        return Ok(crudo);
    }
    let presente = |valor: Option<Value>| valor.filter(|v| !v.is_null());
    // `pop` conserva el orden del resto de claves.
    let mut esfuerzo = presente(datos.shift_remove("reasoning_effort"));
    if esfuerzo.is_none()
        && let Some(Value::Object(razon)) = datos.get("reasoning")
    {
        esfuerzo = presente(razon.get("effort").cloned());
    }
    let defecto = spec.get("razonamiento_defecto");
    let forzar = json_py::verdadero(spec.get("razonamiento_forzar"));
    let con_defecto = json_py::verdadero(defecto);
    if con_defecto && (forzar || esfuerzo.is_none()) {
        esfuerzo = defecto.cloned();
    }
    let Some(esfuerzo) = esfuerzo else {
        return Ok(crudo);
    };
    let Some(Value::Object(conf)) = conf else {
        return Err(Fallo::Lanza(
            "TypeError: razonamiento_plantilla no es un objeto".into(),
        ));
    };
    let clave = match conf.get("clave") {
        Some(Value::String(clave)) => clave.clone(),
        None => return Err(Fallo::Lanza("KeyError: 'clave'".into())),
        Some(_) => {
            return Err(Fallo::NoPortado(
                "una clave de razonamiento que no es un texto",
            ));
        }
    };
    let mut kw = match datos.get("chat_template_kwargs") {
        Some(Value::Object(kw)) => kw.clone(),
        _ => Map::new(),
    };
    if !kw.contains_key(&clave) || (forzar && con_defecto) {
        let vacio = Map::new();
        let mapa = match conf.get("mapa") {
            Some(Value::Object(mapa)) => mapa,
            valor if json_py::verdadero(valor) => {
                return Err(Fallo::Lanza(
                    "AttributeError: el mapa de razonamiento no es un objeto".into(),
                ));
            }
            _ => &vacio,
        };
        let Some(nombre) = json_py::str_py(Some(&esfuerzo)) else {
            return Err(Fallo::NoPortado(
                "un esfuerzo de razonamiento que es una lista o un objeto",
            ));
        };
        match mapa.get(&nombre).cloned().unwrap_or(esfuerzo) {
            // Varias variables de la plantilla a la vez; un texto sigue siendo el valor de `clave`.
            Value::Object(varias) => kw.extend(varias),
            valor => {
                kw.insert(clave, valor);
            }
        }
    }
    datos.insert("chat_template_kwargs".into(), Value::Object(kw));
    if !json_py::fiel(&Value::Object(datos.clone())) {
        return Err(Fallo::NoPortado("un JSON que solo Python vuelca"));
    }
    Ok(json_py::volcar_compacto(&Value::Object(datos.clone())).into_bytes())
}

#[cfg(test)]
mod pruebas {
    use super::*;
    use serde_json::json;

    fn traducido(spec: Value, cuerpo: &str) -> String {
        let Value::Object(spec) = spec else { panic!() };
        let Value::Object(mut datos) = json_py::analizar(cuerpo).unwrap() else {
            panic!()
        };
        traducir(&spec, &mut datos, cuerpo.as_bytes().to_vec())
            .ok()
            .map(|b| String::from_utf8(b).unwrap())
            .expect("traduce")
    }

    /// Como `traducir_razonamiento`: el esfuerzo sale de su sitio sin mover las demás claves, pasa
    /// por el mapa y, si el mapa da un objeto, se copian todas sus variables.
    #[test]
    fn el_esfuerzo_pasa_a_la_plantilla() {
        let conf = json!({"razonamiento_plantilla": {"clave": "e", "mapa": {"high": "alto", "off": {"t": false}}}});
        assert_eq!(
            traducido(
                conf.clone(),
                r#"{"a": 1, "reasoning_effort": "high", "b": "ñ"}"#
            ),
            r#"{"a":1,"b":"ñ","chat_template_kwargs":{"e":"alto"}}"#
        );
        assert_eq!(
            traducido(
                conf.clone(),
                r#"{"chat_template_kwargs": {"e": "suyo"}, "reasoning": {"effort": "off"}}"#
            ),
            r#"{"chat_template_kwargs":{"e":"suyo"},"reasoning":{"effort":"off"}}"#
        );
        let forzado = json!({"razonamiento_plantilla": {"clave": "e", "mapa": {"off": {"t": false}}},
                             "razonamiento_defecto": "off", "razonamiento_forzar": true});
        assert_eq!(
            traducido(
                forzado,
                r#"{"reasoning_effort": "low", "chat_template_kwargs": {"e": 1}}"#
            ),
            r#"{"chat_template_kwargs":{"e":1,"t":false}}"#
        );
        // Sin esfuerzo, el cuerpo va tal cual.
        assert_eq!(
            traducido(conf, r#"{"reasoning_effort": null}"#),
            r#"{"reasoning_effort": null}"#
        );
    }
}
