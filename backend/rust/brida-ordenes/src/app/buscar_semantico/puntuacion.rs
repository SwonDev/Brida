//! La puntuación literal (`_score_literal`), el fragmento de cada resultado, la fila única por
//! modelo (`_unicos_por_modelo`) y los recuentos por faceta (`_recuentos`).

use brida_nucleo::estado::Fallo;
use brida_nucleo::json_py;
use serde_json::{Map, Value};

use super::super::artefactos::{aparece_como_palabra, minusculas};
use super::documentos::{Documento, unir_palabras};
use crate::py;

/// `MAX_CHARS_FRAGMENTO`.
const MAX_FRAGMENTO: usize = 400;
/// `_CLAVES_RECUENTO`.
const CLAVES_RECUENTO: [&str; 9] = [
    "fabricante",
    "formato",
    "cuantizacion",
    "moe",
    "modalidad",
    "motor",
    "licencia",
    "cabe",
    "cabe_fuente",
];

/// `_score_literal(consulta, texto, titulo)`: la parte de términos que aparecen como palabra en
/// `f"{titulo} {texto}"`, con medio punto más si aparece la consulta entera. Fuera de los caracteres
/// cuyas minúsculas y `\w` coinciden con los de Python, lo resuelve el original.
pub(super) fn literal(consulta: &str, doc: &Documento) -> Result<f64, Fallo> {
    let consulta = minusculas(consulta)?;
    let terminos: Vec<Vec<char>> = consulta
        .split(py::espacio)
        .filter(|t| !t.is_empty())
        .map(|t| t.chars().collect())
        .collect();
    if terminos.is_empty() {
        return Ok(0.0);
    }
    let cuerpo = minusculas(&format!("{} {}", doc.titulo, doc.texto))?;
    let letras: Vec<char> = cuerpo.chars().collect();
    let aciertos = terminos
        .iter()
        .filter(|t| aparece_como_palabra(t, &letras))
        .count();
    let cuenta = |n: usize| u32::try_from(n).map(f64::from).map_err(|_| Fallo::Original);
    let mut base = cuenta(aciertos)? / cuenta(terminos.len())?;
    if cuerpo.contains(&consulta) {
        base = (base + 0.5).min(1.0);
    }
    Ok(json_py::redondear(base, 4))
}

/// `_fragmento(texto)`.
pub(super) fn fragmento(texto: &str) -> String {
    unir_palabras(texto).chars().take(MAX_FRAGMENTO).collect()
}

/// `_unicos_por_modelo(docs)`: el primero de cada id (ya vienen ordenados) con los ámbitos donde
/// aparece, en el orden de la puntuación.
pub(super) fn unicos_por_modelo<'a, T>(
    docs: impl IntoIterator<Item = (&'a Documento, T)>,
) -> Vec<(&'a Documento, T, Vec<&'static str>)> {
    let mut mejores: Vec<(&Documento, T, Vec<&'static str>)> = Vec::new();
    for (doc, dato) in docs {
        match mejores.iter_mut().find(|(d, _, _)| d.id == doc.id) {
            Some((_, _, ambitos)) => {
                if !ambitos.contains(&doc.ambito) {
                    ambitos.push(doc.ambito);
                }
            }
            None => mejores.push((doc, dato, vec![doc.ambito])),
        }
    }
    mejores
}

/// El id y las facetas de un documento, para [`recuentos`].
pub(super) fn de_documento(doc: &Documento) -> (&str, Option<&Map<String, Value>>) {
    (doc.id.as_str(), doc.facetas.as_ref())
}

/// `_recuentos(docs)`: por faceta, cuántos modelos distintos tienen cada valor. Cada documento
/// llega como su id y sus facetas.
pub(super) fn recuentos<'a>(
    docs: impl IntoIterator<Item = (&'a str, Option<&'a Map<String, Value>>)>,
) -> Result<Map<String, Value>, Fallo> {
    let mut cuentas: Vec<Map<String, Value>> = vec![Map::new(); CLAVES_RECUENTO.len()];
    let mut vistos: Vec<&str> = Vec::new();
    for (id, facetas) in docs {
        if vistos.contains(&id) {
            continue;
        }
        vistos.push(id);
        let Some(facetas) = facetas else {
            continue;
        };
        for (clave, cuenta) in CLAVES_RECUENTO.iter().zip(cuentas.iter_mut()) {
            let texto = match facetas.get(*clave) {
                None | Some(Value::Null) => continue,
                Some(Value::Bool(b)) => (if *b { "true" } else { "false" }).to_owned(),
                Some(v) => json_py::str_py(Some(v)).ok_or(Fallo::Original)?,
            };
            let previa = cuenta.get(&texto).and_then(Value::as_i64).unwrap_or(0);
            cuenta.insert(texto, Value::from(previa + 1));
        }
    }
    Ok(CLAVES_RECUENTO
        .iter()
        .zip(cuentas)
        .filter(|(_, c)| !c.is_empty())
        .map(|(clave, c)| ((*clave).to_owned(), Value::Object(c)))
        .collect())
}

#[cfg(test)]
mod pruebas {
    use super::*;

    fn doc(id: &str, ambito: &'static str, titulo: &str, texto: &str) -> Documento {
        Documento {
            id: id.into(),
            ambito,
            titulo: titulo.into(),
            texto: texto.into(),
            procedencia: String::new(),
            facetas: None,
            indice: None,
        }
    }

    #[test]
    fn el_literal_usa_el_titulo_y_las_fronteras_de_python() {
        let d = doc("a", "fichas", "Qwen3", "modelo de prueba");
        assert_eq!(literal("modelo", &d).ok(), Some(1.0));
        // «qwen» no es palabra en «qwen3», pero sí aparece entera: medio punto.
        assert_eq!(literal("qwen", &d).ok(), Some(0.5));
        assert_eq!(literal("qwen3 nada", &d).ok(), Some(0.5));
        assert_eq!(literal("qwen3 modelo", &d).ok(), Some(1.0));
        assert_eq!(literal("de x y", &d).ok(), Some(0.3333));
        // El título y el texto se unen con un espacio aunque el título esté vacío.
        assert_eq!(
            literal(" modelo", &doc("a", "fichas", "", "modelo")).ok(),
            Some(1.0)
        );
        assert!(literal("→", &d).is_err());
    }

    #[test]
    fn unicos_y_recuentos() {
        let ficha = doc("x", "fichas", "", "");
        let mut detectado = doc("x", "detectados", "", "");
        detectado.facetas = Some(Map::from_iter([("formato".to_owned(), Value::from("mlx"))]));
        let mut otro = doc("y", "detectados", "", "");
        otro.facetas = detectado.facetas.clone();
        let filas = unicos_por_modelo([(&ficha, 1), (&detectado, 2), (&otro, 3)]);
        assert_eq!(filas.len(), 2);
        assert_eq!(filas[0].2, vec!["fichas", "detectados"]);
        let cuentas =
            recuentos([&detectado, &ficha, &otro].map(|d| (d.id.as_str(), d.facetas.as_ref())))
                .expect("se cuenta aquí");
        assert_eq!(
            Value::Object(cuentas),
            serde_json::json!({"formato": {"mlx": 2}})
        );
        assert_eq!(fragmento(" a \u{1c} b "), "a b");
        let mut sin_cabe = doc("z", "detectados", "", "");
        sin_cabe.facetas = Some(Map::from_iter([
            ("moe".to_owned(), Value::Bool(false)),
            ("cabe".to_owned(), Value::Null),
        ]));
        assert_eq!(
            Value::Object(
                recuentos([(sin_cabe.id.as_str(), sin_cabe.facetas.as_ref())])
                    .expect("se cuenta aquí")
            ),
            serde_json::json!({"moe": {"false": 1}})
        );
    }
}
