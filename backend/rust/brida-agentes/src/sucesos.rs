//! Qué ha pasado con las copias, para Actividad: lo que se llevó, lo que se descartó y a qué sitios de internet se dejó salir.
//!
//! Sale de lo que cada copia ya recuerda, así que dura lo que ella. Lleva el título de la tarea, que sale de la primera línea
//! del encargo (hasta 60 caracteres) y no enseña lo que parece una clave o una contraseña; de la conversación no guarda nada.

use std::path::Path;

use brida_nucleo::util;
use serde_json::{Value, json};

use crate::almacen::{self, Almacen};
use crate::copia::Taller;
use crate::registro::{Copia, Estado};

/// Los más nuevos que se cuentan.
const TOPE: usize = 300;

impl Taller {
    /// Los sucesos de todas las copias, el más nuevo delante.
    pub(crate) fn sucesos(&self) -> Value {
        let mut todos: Vec<(i64, Value)> = Vec::new();
        for raiz in almacen::carpetas(&almacen::proyectos(&self.rutas)) {
            let Ok(almacen) = Almacen::abrir(&raiz) else {
                continue;
            };
            for lugar in almacen.copias() {
                // Una que no se entiende no deja a la persona sin ver las demás.
                let Ok(copia) = Copia::leer(&lugar.registro()) else {
                    continue;
                };
                let suyos = de_la_copia(&copia)
                    .into_iter()
                    .chain(de_internet(&lugar.copia));
                todos.extend(suyos.map(|(cuando, mut suceso)| {
                    suceso["cuando"] = json!(cuando);
                    suceso["copia"] = json!(copia.id);
                    suceso["titulo"] = json!(copia.titulo);
                    suceso["carpeta"] = json!(almacen.datos.carpeta);
                    (cuando, suceso)
                }));
            }
        }
        todos.sort_by_key(|(cuando, _)| std::cmp::Reverse(*cuando));
        let sucesos: Vec<Value> = todos.into_iter().take(TOPE).map(|(_, s)| s).collect();
        json!({ "sucesos": sucesos })
    }
}

fn de_la_copia(copia: &Copia) -> Vec<(i64, Value)> {
    let mut sucesos: Vec<(i64, Value)> = copia
        .llevadas
        .iter()
        .map(|l| {
            (
                l.cuando,
                json!({ "que": "llevada", "deshecha": l.deshecha }),
            )
        })
        .collect();
    // La carpeta de una copia que ya está en su sitio se quita sola al cabo de un tiempo: eso no es descartarla.
    let en_su_sitio = copia.llevadas.last().is_some_and(|l| !l.deshecha);
    if let Some(cuando) = copia.descartada
        && copia.estado == Estado::Descartada
        && !en_su_sitio
    {
        sucesos.push((cuando, json!({ "que": "descartada" })));
    }
    sucesos
}

/// Lo que se contestó, o no, a las preguntas de internet de la tarea que vive en `copia`.
fn de_internet(copia: &Path) -> Vec<(i64, Value)> {
    let Some(datos) = util::leer_json(&copia.join("internet.json")) else {
        return Vec::new();
    };
    let registro = datos["registro"].as_array().map_or(&[][..], Vec::as_slice);
    registro
        .iter()
        .filter_map(|apunte| {
            let suceso = json!({
                "que": "internet",
                "destino": apunte["destino"].as_str()?,
                "respuesta": apunte["que"].as_str()?,
                "ambito": apunte["ambito"],
            });
            Some((apunte["cuando"].as_i64()?, suceso))
        })
        .collect()
}
