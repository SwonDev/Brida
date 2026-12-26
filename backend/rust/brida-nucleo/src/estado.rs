//! El catálogo del menú (`gestor_modelos/estado.py`, `catalogo()`): el catálogo local con cada
//! servidor compartido resuelto a `puerto` y `servicio`.

use serde_json::{Map, Value};

use crate::json_py::verdadero;
use crate::{RutasBrida, puertos};

/// Por qué una lectura no da un valor: el original lanzaría una excepción (la orden responde su
/// error genérico) o la forma es de las que solo el original resuelve igual (se le deriva).
#[non_exhaustive]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Fallo {
    /// El original lanzaría: `AttributeError`, `TypeError`…
    Excepcion,
    /// Un JSON que `serde_json` no lee y Python quizá sí (`NaN`, `Infinity`…): responde el original.
    Original,
}

impl Fallo {
    /// Una [`Fallo::Excepcion`] que recuerda dónde nació, para [`crate::errores_internos`].
    #[track_caller]
    pub fn excepcion() -> Self {
        crate::errores_internos::recordar(std::panic::Location::caller());
        Self::Excepcion
    }
}

/// `estado.catalogo()`: los modelos del catálogo sin los ambiguos, con `puerto`, `servicio`,
/// `puerto_fijo` y `propio`. Un catálogo que falta o no se puede leer es un catálogo vacío.
///
/// # Errors
///
/// [`Fallo::Original`] si es un JSON que solo Python sabría leer.
pub fn catalogo(rutas: &RutasBrida) -> Result<Map<String, Value>, Fallo> {
    let Ok(bytes) = std::fs::read(rutas.catalogo()) else {
        return Ok(Map::new());
    };
    let Ok(texto) = String::from_utf8(bytes) else {
        return Ok(Map::new());
    };
    let datos: Value = serde_json::from_str(&texto).map_err(|_| Fallo::Original)?;
    let Value::Object(mut raiz) = datos else {
        return Ok(Map::new());
    };
    let mut modelos = match raiz.get_mut("modelos").map(Value::take) {
        Some(Value::Object(modelos)) => modelos,
        Some(_) => return Ok(Map::new()),
        None => raiz,
    };
    puertos::poner_vigentes(rutas, &mut modelos);
    let mut res = Map::new();
    for (ident, spec) in modelos {
        // Una ficha a medias no deja sin los demás modelos.
        let Value::Object(spec) = &spec else {
            continue;
        };
        if verdadero(spec.get("ambiguo")) {
            continue;
        }
        let resuelta = Value::Object(resolver(spec));
        res.insert(ident, resuelta);
    }
    Ok(res)
}

/// El `puerto` y el `servicio` del servidor compartido, si lo hay, y si el modelo tiene uno propio.
fn resolver(spec: &Map<String, Value>) -> Map<String, Value> {
    let vacio = Map::new();
    let compartido = match spec.get("compartido") {
        Some(Value::Object(srv)) => srv,
        _ => &vacio,
    };
    let o = |clave: &str| {
        let propio = compartido.get(clave);
        if verdadero(propio) {
            propio.cloned()
        } else {
            spec.get(clave).cloned()
        }
        .unwrap_or(Value::Null)
    };
    let mut v = spec.clone();
    // Lo mismo con la ficha de uno de sus motores.
    if let Some(motores) = v.get_mut("motores") {
        match motores {
            Value::Object(suyos) => suyos.retain(|_, s| s.is_object()),
            otro => *otro = Value::Object(Map::new()),
        }
    }
    let (puerto, servicio) = (o("puerto"), o("servicio"));
    v.insert("puerto".to_owned(), puerto);
    v.insert("servicio".to_owned(), servicio);
    v.insert(
        "puerto_fijo".to_owned(),
        Value::Bool(compartido.get("puerto_fijo") == Some(&Value::Bool(true))),
    );
    let propio = verdadero(v.get("servicio")) && verdadero(v.get("puerto"));
    v.insert("propio".to_owned(), Value::Bool(propio));
    v
}

#[cfg(test)]
mod pruebas {
    use serde_json::json;

    use super::*;

    fn mapa(valor: &Value) -> &Map<String, Value> {
        valor.as_object().expect("objeto")
    }

    #[test]
    fn el_servidor_compartido_manda_sobre_el_puerto_propio() {
        let spec = json!({"motor": "omlx", "puerto": 1, "compartido": {"puerto": 8, "servicio": "s", "puerto_fijo": true}});
        let v = resolver(mapa(&spec));
        assert_eq!(v["puerto"], json!(8));
        assert_eq!(v["servicio"], json!("s"));
        assert_eq!(v["puerto_fijo"], json!(true));
        assert_eq!(v["propio"], json!(true));
        let claves: Vec<&str> = v.keys().map(String::as_str).collect();
        assert_eq!(
            claves,
            [
                "motor",
                "puerto",
                "compartido",
                "servicio",
                "puerto_fijo",
                "propio"
            ]
        );
    }

    #[test]
    fn sin_servicio_no_es_propio_y_un_compartido_que_no_es_objeto_no_cuenta() {
        let v = resolver(mapa(&json!({"puerto": 5, "compartido": {}})));
        assert_eq!(v["servicio"], Value::Null);
        assert_eq!(v["propio"], json!(false));
        assert_eq!(v["puerto_fijo"], json!(false));
        let v = resolver(mapa(&json!({"puerto": 5, "compartido": [1]})));
        assert_eq!(v["puerto"], json!(5), "manda el suyo");
    }
}
