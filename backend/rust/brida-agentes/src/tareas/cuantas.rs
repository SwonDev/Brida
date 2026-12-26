//! Cuántas tareas más caben con un modelo: se prueba con tareas supuestas en la misma cola que reparte las de verdad, y así lo que
//! se dice es lo que pasará.

use std::cell::RefCell;
use std::collections::BTreeMap;
use std::path::Path;

use super::conciliar::Visto;
use super::{Ayuda, Cabida, Fase, Motivo, Tarea, cola};

/// Hasta dónde se cuenta.
const TOPE: usize = 16;

/// Lo que da de sí un modelo ahora.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(super) struct Cuantas {
    /// Las que trabajan con él.
    pub(super) trabajan: usize,
    /// Las que podrían empezar además. `None` si no se sabe.
    pub(super) mas: Option<usize>,
    /// Lo que pararía a la siguiente.
    pub(super) motivo: Option<Motivo>,
}

/// Cuántas más podrían empezar con `modelo`, sin contar las que ya esperan.
pub(super) fn cuantas(tareas: &[Tarea], modelo: &str, visto: &Visto, ayuda: &dyn Ayuda) -> Cuantas {
    let ayuda = UnaVez {
        ayuda,
        sabido: RefCell::default(),
    };
    let mut tareas: Vec<Tarea> = tareas.iter().filter(|t| t.fase.gasta()).cloned().collect();
    let trabajan = tareas
        .iter()
        .filter(|t| t.atiende(visto).is_some_and(|(suyo, _)| suyo == modelo))
        .count();
    let ya = tareas.len();
    for _ in 0..TOPE {
        let id = format!("prevision-{}", tareas.len());
        tareas.push(Tarea::nueva(
            id,
            String::new(),
            modelo.to_owned(),
            visto.ahora,
        ));
        cola::repartir(&mut tareas, visto, &ayuda);
        if let Some(Fase::EnEspera { motivo }) = tareas.last().map(|t| t.fase.clone()) {
            let caben = tareas.len() - ya - 1;
            return Cuantas {
                trabajan,
                mas: (motivo != Motivo::SinSaber).then_some(caben),
                motivo: Some(motivo),
            };
        }
    }
    Cuantas {
        trabajan,
        mas: Some(TOPE),
        motivo: None,
    }
}

/// Calcula el sitio de cada modelo una sola vez: el del Mac no cambia por tareas que no existen.
struct UnaVez<'a> {
    ayuda: &'a dyn Ayuda,
    sabido: RefCell<BTreeMap<String, Cabida>>,
}

impl Ayuda for UnaVez<'_> {
    fn caben(&self, modelo: &str, en_uso: &[&str]) -> Cabida {
        self.sabido
            .borrow_mut()
            .entry(modelo.to_owned())
            .or_insert_with(|| self.ayuda.caben(modelo, en_uso))
            .clone()
    }

    fn limites(&self, casa: &Path, idioma: &str) -> Vec<(&'static str, String)> {
        self.ayuda.limites(casa, idioma)
    }

    fn repasadores(&self, modelo: &str) -> Vec<String> {
        self.ayuda.repasadores(modelo)
    }
}
