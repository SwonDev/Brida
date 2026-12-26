//! Lo que se dicen entre sí las tareas de un mismo proyecto.
//!
//! El agente lo deja en su canal y aquí se reparte: solo entre tareas de la misma carpeta, con un tope por tarea y marcado como texto de
//! otra. Quien lo recibe lo lee al empezar su turno siguiente. A una que ya ha acabado le queda anotado y no la vuelve a abrir.

use std::path::Path;

use brida_nucleo::{Error, RutasBrida, util};
use serde::{Deserialize, Serialize};

use super::conciliar::Visto;
use super::guardar::Libro;
use super::{Recado, Tarea};
use crate::almacen::lugar;
use crate::canal::Enviado;

/// Los que se conservan de cada una, entre los que manda y los que recibe.
const TOPE_ANOTADOS: usize = 60;

/// Uno que ha mandado o ha recibido una tarea.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub(crate) struct Anotado {
    /// La otra tarea.
    pub(crate) tarea: String,
    /// Lo mandó ella; si no, lo recibió.
    pub(crate) suyo: bool,
    pub(crate) texto: String,
    pub(crate) cuando: u64,
}

/// Lo que puede ver una tarea de las demás de su proyecto. Lo escribe Brida junto a su copia y se lo enseña su puerta.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default)]
#[non_exhaustive]
pub struct Buzon {
    /// Los títulos de las que hay sin acabar, que es como se les escribe.
    pub otras: Vec<String>,
    /// Los que ha recibido, con los más viejos primero.
    pub mensajes: Vec<Recibido>,
}

/// Un mensaje que ha llegado.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[expect(
    clippy::exhaustive_structs,
    reason = "es un número, de quién es y lo que dice"
)]
pub struct Recibido {
    /// Su número en esta tarea, desde 1.
    pub n: u64,
    /// El título de la que lo manda.
    pub de: String,
    /// Lo que dice.
    pub texto: String,
}

impl Buzon {
    fn archivo(copia: &Path) -> std::path::PathBuf {
        copia.join("buzon.json")
    }

    /// El de la copia que vive en `copia`; vacío si no hay.
    #[must_use]
    pub fn leer(copia: &Path) -> Self {
        util::leer_json(&Self::archivo(copia))
            .and_then(|datos| serde_json::from_value(datos).ok())
            .unwrap_or_default()
    }

    fn escribir(&self, copia: &Path) -> Result<(), Error> {
        let datos = serde_json::to_value(self)
            .map_err(|causa| Error::io("escribir los mensajes", causa.into()))?;
        util::guardar_json(&Self::archivo(copia), &datos, None)
    }
}

/// Reparte lo que hayan dejado y pone al día lo que ve cada una de las demás.
pub(super) fn repartir(rutas: &RutasBrida, libro: &mut Libro, visto: &Visto) {
    entregar(&mut libro.tareas, visto);
    for n in 0..libro.tareas.len() {
        let tarea = &libro.tareas[n];
        if tarea.fase.acabada() {
            continue;
        }
        let Ok(sitio) = lugar(rutas, &tarea.copia) else {
            continue;
        };
        let suyo = buzon(tarea, &libro.tareas);
        if Buzon::leer(&sitio.copia) != suyo {
            // Si no se puede escribir ahora, se repite en la vuelta siguiente.
            let _ = suyo.escribir(&sitio.copia);
        }
    }
}

fn buzon(tarea: &Tarea, todas: &[Tarea]) -> Buzon {
    let recibidos = tarea.mensajes.iter().filter(|m| !m.suyo);
    Buzon {
        otras: todas
            .iter()
            .filter(|t| se_ven(tarea, t) && !t.fase.acabada())
            .map(|t| t.titulo.clone())
            .collect(),
        mensajes: (1..)
            .zip(recibidos)
            .map(|(n, m)| Recibido {
                n,
                de: m.tarea.clone(),
                texto: m.texto.clone(),
            })
            .collect(),
    }
}

/// Son del mismo proyecto.
fn se_ven(una: &Tarea, otra: &Tarea) -> bool {
    una.id != otra.id && una.carpeta == otra.carpeta
}

/// Pasa cada mensaje nuevo a su destino. Es una función sin efectos fuera de las tareas.
pub(super) fn entregar(tareas: &mut [Tarea], visto: &Visto) {
    for de in 0..tareas.len() {
        let Some(canal) = visto.copia(&tareas[de]).map(|c| &c.canal) else {
            continue;
        };
        let ya = tareas[de].hablado.mandados;
        let nuevos: Vec<Enviado> = canal
            .enviados
            .iter()
            .filter(|e| e.n > ya)
            .cloned()
            .collect();
        for enviado in nuevos {
            tareas[de].hablado.mandados = enviado.n;
            let destino = (0..tareas.len()).find(|&n| {
                se_ven(&tareas[de], &tareas[n])
                    && !tareas[n].fase.acabada()
                    && tareas[n].titulo == enviado.para
            });
            // Se ha llevado o descartado entre que se escribió y ahora: queda en la que lo mandó.
            let quien = tareas[de].titulo.clone();
            let suyo = Anotado {
                tarea: enviado.para.clone(),
                suyo: true,
                texto: enviado.texto.clone(),
                cuando: visto.ahora,
            };
            anotar(&mut tareas[de], suyo.clone());
            let Some(destino) = destino else {
                continue;
            };
            let otra = &mut tareas[destino];
            let recibido = Anotado {
                tarea: quien.clone(),
                suyo: false,
                ..suyo
            };
            anotar(otra, recibido);
            otra.recados.poner(Recado::Mensaje {
                de: quien,
                texto: enviado.texto,
            });
        }
    }
}

fn anotar(tarea: &mut Tarea, uno: Anotado) {
    if tarea.mensajes.len() < TOPE_ANOTADOS {
        tarea.mensajes.push(uno);
    }
}
