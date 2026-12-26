//! Lo que el agente le dice a Brida: que ha acabado, o una pregunta para la persona.
//!
//! Lo apunta el cuidador en un archivo junto al registro de la copia, donde el agente no llega, y vale también con Brida cerrada.
//! Nada de esto cambia el estado de la tarea por sí solo: lo mira [`crate::tareas`] cuando el turno acaba de verdad.

use std::path::{Path, PathBuf};

use brida_nucleo::{Error, util};
use serde::{Deserialize, Serialize};

/// Lo largo que puede ser cada texto, en letras.
const TOPE_TEXTO: usize = 4_000;
/// Lo largo que puede ser una opción y cuántas hay como mucho.
const TOPE_OPCION: usize = 200;
const TOPE_OPCIONES: usize = 6;
/// Las preguntas que se conservan. Un agente que pregunta sin parar no llena el disco.
const TOPE_PREGUNTAS: usize = 20;
/// Los mensajes que puede mandar una tarea a las demás. Dos que se contesten sin parar acaban aquí.
pub const TOPE_MENSAJES: usize = 20;

/// Una pregunta para la persona.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Pregunta {
    /// Su número en esta tarea, desde 1.
    pub id: u64,
    /// Lo que pregunta el agente.
    pub texto: String,
    /// Las respuestas que propone, si propone alguna.
    #[serde(default)]
    pub opciones: Vec<String>,
}

/// Lo que ha dicho el agente al acabar.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Terminado {
    /// Qué ha hecho, según él.
    pub resumen: String,
    /// Lo que no ha hecho o la persona tiene que saber.
    #[serde(default)]
    pub falta: Option<String>,
    /// Segundos desde 1970.
    pub cuando: u64,
}

/// Lo que quiere que sepa otra tarea de su proyecto.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[expect(
    clippy::exhaustive_structs,
    reason = "es un número, para quién es y lo que dice"
)]
pub struct Enviado {
    /// Su número en esta tarea, desde 1.
    pub n: u64,
    /// El título de la otra.
    pub para: String,
    /// Lo que dice.
    pub texto: String,
}

/// Todo lo que ha dicho.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default)]
pub struct Canal {
    /// Las veces que ha dicho que ha acabado.
    pub veces: u64,
    /// Lo que dijo la última.
    pub terminado: Option<Terminado>,
    /// Las que ha hecho, con las más viejas primero.
    pub preguntas: Vec<Pregunta>,
    /// El número de la última.
    pub ultima: u64,
    /// Lo último que ha dicho es que ha acabado, y no una pregunta.
    pub acabo_despues: bool,
    /// Lo que ha mandado a otras tareas.
    pub enviados: Vec<Enviado>,
    /// El número del último mensaje que ha leído por su cuenta.
    pub leidos: u64,
}

impl Canal {
    fn archivo(copia: &Path) -> PathBuf {
        copia.join("canal.json")
    }

    /// Lo dicho en la copia que vive en `copia`; vacío si aún nada.
    #[must_use]
    pub fn leer(copia: &Path) -> Self {
        util::leer_json(&Self::archivo(copia))
            .and_then(|datos| serde_json::from_value(datos).ok())
            .unwrap_or_default()
    }

    /// Lo guarda. Solo lo llama el cuidador de esa copia, que es uno.
    ///
    /// # Errors
    ///
    /// `Io` si no se puede escribir junto a la copia.
    pub fn escribir(&self, copia: &Path) -> Result<(), Error> {
        let datos = serde_json::to_value(self)
            .map_err(|causa| Error::io("escribir lo que dice el agente", causa.into()))?;
        util::guardar_json(&Self::archivo(copia), &datos, None)
    }

    /// Apunta que dice que ha acabado.
    pub fn terminar(&mut self, resumen: &str, falta: Option<&str>, cuando: u64) {
        self.veces += 1;
        self.acabo_despues = true;
        self.terminado = Some(Terminado {
            resumen: limpio(resumen, TOPE_TEXTO),
            falta: falta
                .map(|f| limpio(f, TOPE_TEXTO))
                .filter(|f| !f.is_empty()),
            cuando,
        });
    }

    /// Apunta un mensaje para otra tarea. Devuelve si cabía.
    pub fn enviar(&mut self, para: &str, texto: &str) -> bool {
        if self.enviados.len() >= TOPE_MENSAJES {
            return false;
        }
        self.enviados.push(Enviado {
            n: self.enviados.last().map_or(1, |e| e.n + 1),
            para: para.to_owned(),
            texto: limpio(texto, TOPE_TEXTO),
        });
        true
    }

    /// Apunta una pregunta.
    pub fn preguntar<'t>(&mut self, texto: &str, opciones: impl IntoIterator<Item = &'t str>) {
        self.ultima += 1;
        self.acabo_despues = false;
        self.preguntas.push(Pregunta {
            id: self.ultima,
            texto: limpio(texto, TOPE_TEXTO),
            opciones: opciones
                .into_iter()
                .map(|o| limpio(o, TOPE_OPCION))
                .filter(|o| !o.is_empty())
                .take(TOPE_OPCIONES)
                .collect(),
        });
        let sobran = self.preguntas.len().saturating_sub(TOPE_PREGUNTAS);
        self.preguntas.drain(..sobran);
    }
}

/// Sin caracteres de control, que en un terminal harían otra cosa, y no más largo de la cuenta.
pub(crate) fn limpio(texto: &str, tope: usize) -> String {
    let limpio: String = texto
        .chars()
        .filter(|c| !c.is_control() || matches!(c, '\n' | '\t'))
        .take(tope)
        .collect();
    limpio.trim().to_owned()
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn lo_que_dice_no_llena_el_disco_ni_escribe_en_el_terminal() {
        let mut canal = Canal::default();
        for n in 0..50 {
            canal.preguntar(&format!("¿{n}?\u{1b}[2J"), ["sí", " ", "no"]);
        }
        assert_eq!(canal.preguntas.len(), TOPE_PREGUNTAS);
        let ultima = canal.preguntas.last().expect("hay");
        assert_eq!((ultima.id, ultima.texto.as_str()), (50, "¿49?[2J"));
        assert_eq!(ultima.opciones, ["sí", "no"]);
        canal.terminar(&"a".repeat(9_000), Some("  "), 7);
        let dicho = canal.terminado.expect("lo ha dicho");
        assert_eq!((dicho.resumen.len(), dicho.falta), (TOPE_TEXTO, None));
    }
}
