//! `modelo_omision.py`: qué modelo se usa cuando la persona no ha elegido ninguno. Sale del catálogo
//! de lo instalado, nunca de un nombre fijo.
//!
//! Gana el de más peso, que es el más capaz de los que se instalaron porque caben en este Mac; a
//! igual peso, el primero por id. Sin modelos no hay ninguno: quien pregunta no debe inventarlo.

use std::path::Path;

use serde_json::{Map, Value};

use crate::{RutasBrida, json_py, util};

/// Para qué se quiere el modelo.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[expect(
    clippy::exhaustive_enums,
    reason = "son las dos preguntas del original; una nueva debe hacer fallar la compilación"
)]
pub enum Uso {
    /// Conversar: vale cualquiera.
    Chat,
    /// Mirar imágenes: solo los que las ven.
    Vision,
}

/// `elegir()`: el id del modelo por omisión entre las fichas `(id, ficha)` de un catálogo.
pub fn elegir<'a>(
    fichas: impl IntoIterator<Item = (&'a String, &'a Map<String, Value>)>,
    uso: Uso,
) -> Option<&'a str> {
    fichas
        .into_iter()
        .filter(|(_, ficha)| !json_py::verdadero(ficha.get("ambiguo")))
        .filter(|(_, ficha)| uso == Uso::Chat || json_py::verdadero(ficha.get("vision")))
        .map(|(ident, ficha)| (peso(ficha), ident.as_str()))
        .min_by(|a, b| b.0.total_cmp(&a.0).then_with(|| a.1.cmp(b.1)))
        .map(|(_, ident)| ident)
}

/// Las fichas de un catálogo en JSON; lo que no es una ficha no cuenta.
pub fn fichas(
    catalogo: &Map<String, Value>,
) -> impl Iterator<Item = (&String, &Map<String, Value>)> {
    catalogo
        .iter()
        .filter_map(|(ident, ficha)| Some((ident, ficha.as_object()?)))
}

/// `instalado()`: lo mismo sobre el catálogo publicado en este Mac.
#[must_use]
pub fn instalado(rutas: &RutasBrida, uso: Uso) -> Option<String> {
    let datos = util::leer_json(Path::new(rutas.catalogo()))?;
    let modelos = datos.get("modelos").unwrap_or(&datos).as_object()?;
    elegir(fichas(modelos), uso).map(str::to_owned)
}

/// Los demás modelos instalados con un peso parecido o mayor que el de `modelo`, el de más peso delante: los que pueden juzgar lo que
/// ha hecho. Uno mucho más pequeño pondría pegas que no lo son.
#[must_use]
pub fn parecidos(rutas: &RutasBrida, modelo: &str) -> Vec<String> {
    /// Lo que puede pesar menos y seguir valiendo.
    const PARTE: f64 = 3.0;
    let Some(datos) = util::leer_json(Path::new(rutas.catalogo())) else {
        return Vec::new();
    };
    let Some(modelos) = datos.get("modelos").unwrap_or(&datos).as_object() else {
        return Vec::new();
    };
    let suyo = modelos
        .get(modelo)
        .and_then(Value::as_object)
        .map_or(0.0, peso);
    let mut otros: Vec<(f64, &String)> = fichas(modelos)
        .filter(|(ident, ficha)| {
            ident.as_str() != modelo && !json_py::verdadero(ficha.get("ambiguo"))
        })
        .map(|(ident, ficha)| (peso(ficha), ident))
        .filter(|(peso, _)| *peso * PARTE >= suyo)
        .collect();
    otros.sort_by(|a, b| b.0.total_cmp(&a.0).then_with(|| a.1.cmp(b.1)));
    otros.into_iter().map(|(_, ident)| ident.clone()).collect()
}

/// Un cero negativo del catálogo pesa lo mismo que cero, como en Python.
fn peso(ficha: &Map<String, Value>) -> f64 {
    ficha
        .get("pesos_gib")
        .and_then(Value::as_f64)
        .map_or(0.0, |peso| peso + 0.0)
}

#[cfg(test)]
mod pruebas {
    use super::*;
    use crate::apoyo_pruebas::{TempDir, rutas_prueba};
    use serde_json::json;

    fn de(catalogo: &Value, uso: Uso) -> Option<String> {
        elegir(fichas(catalogo.as_object()?), uso).map(str::to_owned)
    }

    #[test]
    fn gana_el_de_mas_peso_y_a_igual_peso_el_primero_por_id() {
        let catalogo = json!({
            "pequeno": {"pesos_gib": 2.5, "vision": true},
            "grande-b": {"pesos_gib": 20},
            "grande-a": {"pesos_gib": 20.0},
            "repetido": {"pesos_gib": 90.0, "ambiguo": true},
            "sin-peso": {"vision": true},
            "roto": 3
        });
        assert_eq!(de(&catalogo, Uso::Chat).as_deref(), Some("grande-a"));
        assert_eq!(de(&catalogo, Uso::Vision).as_deref(), Some("pequeno"));
    }

    #[test]
    fn sin_modelos_no_se_inventa_ninguno() {
        assert_eq!(de(&json!({}), Uso::Chat), None);
        assert_eq!(
            de(&json!({"solo-texto": {"pesos_gib": 4}}), Uso::Vision),
            None
        );
        let tmp = TempDir::nuevo("omision");
        let rutas = rutas_prueba(&tmp.ruta);
        assert_eq!(instalado(&rutas, Uso::Chat), None);
        let catalogo = Path::new(rutas.catalogo());
        std::fs::create_dir_all(catalogo.parent().expect("tiene carpeta")).expect("crear carpeta");
        std::fs::write(
            catalogo,
            r#"{"modelos": {"inventado-3b": {"pesos_gib": 2}}}"#,
        )
        .expect("escribir catálogo");
        assert_eq!(
            instalado(&rutas, Uso::Chat).as_deref(),
            Some("inventado-3b")
        );
    }
}
