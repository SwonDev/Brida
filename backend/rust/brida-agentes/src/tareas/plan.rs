//! Repartir un encargo: el plan que propone un modelo, y las tareas que salen de él cuando la persona lo acepta.
//!
//! Lo que propone un modelo no lanza nada. Se comprueba antes de enseñarlo y otra vez al aceptarlo, porque la persona ha podido cambiarlo.

use std::collections::BTreeSet;

use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

use super::guardar::{Abierto, objeto};
use super::ordenes::{Pedido, Tareas};
use super::{Avance, Tarea};
use crate::canal::limpio;
use crate::fallo::{Fallo, Hecho};
use crate::orden::una_linea;
use crate::programa::Programa;

/// Las tareas que puede tener un plan. Más no caben a la vez en ningún Mac, y nadie las revisa.
pub const TOPE_PLAN: usize = 6;
/// Lo largo que puede ser cada parte de una tarea propuesta.
const TOPE_TITULO: usize = 80;
const TOPE_ENCARGO: usize = 8_000;
const TOPE_ARCHIVOS: usize = 20;

/// Una tarea propuesta.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[non_exhaustive]
pub struct DelPlan {
    /// Cómo se llama.
    pub titulo: String,
    /// Lo que se le pide.
    pub encargo: String,
    /// Las que van antes, por su sitio en el plan, desde 0.
    #[serde(default)]
    pub tras: Vec<usize>,
    /// Los archivos que se espera que toque.
    #[serde(default)]
    pub archivos: Vec<String>,
    /// Con qué programa. Sin decirlo, el del encargo.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub programa: Option<String>,
}

/// Un plan que se puede enseñar y lanzar.
///
/// # Errors
///
/// `plan_ilegible`, `plan_vacio`, `plan_muchas`, `plan_programa` o `plan_circulo`, con lo que haya que saber.
pub fn comprobar(plan: &Value) -> Result<Vec<DelPlan>, Fallo> {
    let mal = || Fallo::nuevo("plan_ilegible");
    let mut tareas: Vec<DelPlan> =
        serde_json::from_value(plan["tareas"].clone()).map_err(|_| mal())?;
    if tareas.len() > TOPE_PLAN {
        return Err(Fallo::nuevo("plan_muchas")
            .con("n", tareas.len())
            .con("tope", TOPE_PLAN));
    }
    for tarea in &mut tareas {
        let titulo: Vec<&str> = tarea.titulo.split_whitespace().collect();
        tarea.titulo = limpio(&titulo.join(" "), TOPE_TITULO);
        tarea.encargo = limpio(&tarea.encargo, TOPE_ENCARGO);
        if tarea.encargo.is_empty() || tarea.titulo.is_empty() {
            return Err(mal());
        }
        tarea.archivos.truncate(TOPE_ARCHIVOS);
        for archivo in &mut tarea.archivos {
            *archivo = limpio(&una_linea(archivo), TOPE_TITULO * 4);
        }
        tarea.archivos.retain(|a| !a.is_empty());
        if let Some(programa) = &tarea.programa
            && Programa::de(programa).is_none()
        {
            return Err(Fallo::nuevo("plan_programa").con("programa", programa.as_str()));
        }
    }
    if tareas.is_empty() {
        return Err(Fallo::nuevo("plan_vacio"));
    }
    sin_circulos(&tareas)?;
    Ok(tareas)
}

/// Cada una se puede empezar alguna vez.
fn sin_circulos(tareas: &[DelPlan]) -> Hecho<()> {
    let mut hechas = BTreeSet::new();
    loop {
        let antes = hechas.len();
        for (n, tarea) in tareas.iter().enumerate() {
            if tarea.tras.iter().any(|t| *t >= tareas.len()) {
                return Err(Fallo::nuevo("plan_ilegible"));
            }
            if tarea.tras.iter().all(|t| hechas.contains(t)) {
                hechas.insert(n);
            }
        }
        if hechas.len() == tareas.len() {
            return Ok(());
        }
        if hechas.len() == antes {
            return Err(Fallo::nuevo("plan_circulo"));
        }
    }
}

impl Tareas<'_> {
    /// La persona ha aceptado un plan: se crean todas o ninguna. Cada una sale como si la hubiera escrito ella.
    pub(super) fn crear_varias(&self, texto: &str) -> Hecho<Value> {
        let pide = objeto(texto)?;
        let plan = comprobar(&pide)?;
        let suelto = |n: usize| -> Hecho<Pedido> {
            let mut pedido = pide["comun"].clone();
            let Some(datos) = pedido.as_object_mut() else {
                return Err(Fallo::nuevo("entrada"));
            };
            datos.insert("titulo".to_owned(), json!(plan[n].titulo));
            datos.insert("encargo".to_owned(), json!(plan[n].encargo));
            if let Some(programa) = &plan[n].programa {
                datos.insert("programa".to_owned(), json!(programa));
            }
            serde_json::from_value(pedido).map_err(|_| Fallo::nuevo("entrada"))
        };
        let nuevas: Vec<Tarea> = (0..plan.len())
            .map(|n| self.por_crear(suelto(n)?))
            .collect::<Hecho<_>>()?;
        let ids: Vec<String> = nuevas.iter().map(|t| t.id.clone()).collect();
        let sigue_sola = pide["comun"]["seguir_sola"] == true;
        let mut abierto = Abierto::tomar(&self.rutas)?;
        for tarea in nuevas {
            super::ordenes::apuntar(&mut abierto.libro, tarea)?;
        }
        for (id, tarea) in ids.iter().zip(&plan) {
            let tras: Vec<String> = tarea.tras.iter().map(|n| ids[*n].clone()).collect();
            // Desde la copia de otra solo se puede salir si es una.
            let avance = if sigue_sola && tras.len() == 1 {
                Avance::Sola
            } else {
                Avance::EnLaCarpeta
            };
            self.poner_tras(&mut abierto.libro, id, &tras, avance)?;
        }
        abierto.guardar()?;
        Ok(json!({ "creadas": ids }))
    }
}

#[cfg(test)]
mod pruebas {
    use super::*;

    fn plan(tareas: &[Value]) -> Result<Vec<DelPlan>, String> {
        comprobar(&json!({ "tareas": tareas })).map_err(|f| f.codigo().to_owned())
    }

    fn una(tras: &[usize]) -> Value {
        json!({ "titulo": "Una\n cosa", "encargo": "Haz esto", "tras": tras, "archivos": ["a.rs", ""] })
    }

    #[test]
    fn un_plan_que_no_se_puede_lanzar_se_devuelve_con_su_motivo() {
        let bien = plan(&[una(&[]), una(&[0]), una(&[0, 1])]).expect("vale");
        assert_eq!(
            (bien[0].titulo.as_str(), bien[0].archivos.len()),
            ("Una cosa", 1)
        );
        let mut otro = una(&[]);
        otro["programa"] = json!("cursor");
        let muchas: Vec<Value> = (0..40).map(|_| una(&[])).collect();
        for (tareas, motivo) in [
            (vec![una(&[1]), una(&[0])], "plan_circulo"),
            (vec![una(&[0])], "plan_circulo"),
            (vec![una(&[7])], "plan_ilegible"),
            (vec![json!({ "titulo": "x" })], "plan_ilegible"),
            (
                vec![json!({ "titulo": "x", "encargo": " " })],
                "plan_ilegible",
            ),
            (Vec::new(), "plan_vacio"),
            (vec![otro], "plan_programa"),
            (muchas, "plan_muchas"),
        ] {
            assert_eq!(plan(&tareas).expect_err("no vale"), motivo);
        }
    }
}
