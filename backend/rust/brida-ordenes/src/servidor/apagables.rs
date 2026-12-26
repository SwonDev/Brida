//! Los modelos encendidos que se podrían apagar para que entre otro (`Apagable` y `_apagables`) y cuáles se eligen.

use brida_nucleo::memoria_sistema;
use serde_json::{Map, Value};

use super::gestor::Hermana;
use super::liberar::{Compartido, Imagen};
use super::prever;
use crate::app::reserva_chats::pesos_fuera_de_la_huella;

/// Cómo se apaga.
#[derive(Clone, Copy)]
pub(super) enum Que<'s> {
    Servicio(&'s Compartido),
    Imagen(&'s Imagen),
    /// Lo cargó un programa en su propio backend: se le pide que lo suelte.
    Programa(&'s Hermana),
}

/// Un modelo encendido que se podría apagar para hacer sitio.
#[derive(Clone, Copy)]
pub(super) struct Apagable<'s> {
    pub(super) ident: &'s str,
    /// Los GiB que dejará libres.
    pub(super) gib: f64,
    /// Lo que habrá que volver a leer si se pide otra vez.
    pub(super) pesos: f64,
    /// Cuándo se usó por última vez, en segundos desde 1970.
    pub(super) uso: i64,
    pub(super) que: Que<'s>,
}

/// Un modelo y, si lo cargó un programa en su motor, cuál: dos programas pueden tener el mismo.
pub(super) type Cual = (String, Option<String>);

impl Apagable<'_> {
    /// Cuál es ([`Cual`]).
    pub(super) fn cual(&self) -> (&str, Option<&str>) {
        let programa = match self.que {
            Que::Programa(programa) => Some(programa.nombre.as_str()),
            Que::Servicio(_) | Que::Imagen(_) => None,
        };
        (self.ident, programa)
    }
}

impl PartialEq for Apagable<'_> {
    fn eq(&self, otro: &Self) -> bool {
        self.cual() == otro.cual()
    }
}

/// `_gib_que_libera(spec, carga, puerto)`: lo que ocupa su proceso, el `pid`, y, como poco, sus pesos.
pub(super) fn gib_que_libera(spec: &Map<String, Value>, pid: Option<i64>) -> f64 {
    let motor = spec.get("motor").and_then(Value::as_str);
    let huella = pid.and_then(|pid| memoria_sistema::huella_motor_gib(pid, motor).ok().flatten());
    let fuera = pesos_fuera_de_la_huella(spec).unwrap_or_default();
    huella.map_or(0.0, |gib| gib + fuera).max(pesos(spec))
}

/// `float(spec.get("pesos_gib") or 0)`.
pub(super) fn pesos(spec: &Map<String, Value>) -> f64 {
    let pesos = spec.get("pesos_gib").and_then(prever::flotante);
    pesos.unwrap_or_default()
}

/// `los_menos_posibles(candidatos, basta)`: los menos con los que `basta`, en su orden de preferencia; `None` si no
/// basta ni con todos.
pub(super) fn los_menos_posibles<T: Copy + PartialEq>(
    candidatos: &[T],
    mut basta: impl FnMut(&[T]) -> bool,
) -> Option<Vec<T>> {
    let cuantos = (0..=candidatos.len()).find(|n| basta(&candidatos[..*n]))?;
    let mut elegidos = candidatos[..cuantos].to_vec();
    // Uno grande puede bastar solo.
    for candidato in &candidatos[..cuantos] {
        let otros: Vec<T> = elegidos
            .iter()
            .copied()
            .filter(|e| e != candidato)
            .collect();
        if basta(&otros) {
            elegidos = otros;
        }
    }
    Some(elegidos)
}

#[cfg(test)]
mod pruebas {
    use super::*;

    /// Los mismos casos que `test_se_apagan_los_menos_posibles_empezando_por_los_que_nadie_usa`.
    #[test]
    fn los_menos_y_en_su_orden() {
        let casos: [(i32, Option<&[i32]>); 6] = [
            (0, Some(&[])),
            (5, Some(&[10])),
            (25, Some(&[30])),
            (40, Some(&[10, 30])),
            (75, Some(&[10, 30, 40])),
            (90, None),
        ];
        for (falta, esperado) in casos {
            let elegidos = los_menos_posibles(&[10, 30, 40], |e| e.iter().sum::<i32>() >= falta);
            assert_eq!(elegidos.as_deref(), esperado, "faltan {falta}");
        }
    }
}
