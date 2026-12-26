//! El repaso visto por quien lo hace: qué paso toca, con qué, y qué ha salido.
//!
//! Lo que sale va atado al guardado que se miró. Si entretanto la tarea ha seguido, porque la persona ha pedido otra cosa, se tira.

use brida_nucleo::{Cerrojo, RutasBrida};

use super::guardar::{Abierto, Libro, REPASANDO};
use super::ordenes::ahora;
use super::repaso::{Lectura, PasoRepaso, Pruebas, Quien, TOPE_INTENTOS};
use super::{Causa, Fase, Recado, Tarea};
use crate::almacen::lugar;
use crate::canal::Terminado;
use crate::fallo::{Fallo, Hecho};
use crate::pulso::{Pulso, hoy};
use crate::repasos;

/// Un paso del repaso de una tarea, con lo que hace falta para darlo. Mientras exista, nadie más lo da.
#[derive(Debug)]
#[non_exhaustive]
pub struct PorRepasar {
    /// La tarea.
    pub id: String,
    /// La copia de la tarea.
    pub copia: String,
    /// La de usar y tirar que se puede hacer para esto.
    pub aparte: String,
    /// El guardado que se mira.
    pub guardado: u32,
    /// Lo que pidió la persona.
    pub encargo: String,
    /// Lo que la persona ha contestado o pedido después.
    pub hasta_ahora: Vec<Recado>,
    /// Lo que dijo el agente al acabar.
    pub terminado: Option<Terminado>,
    /// Qué toca.
    pub que: QueToca,
    _turno: Cerrojo,
}

/// El paso.
#[derive(Debug, Clone, PartialEq, Eq)]
#[non_exhaustive]
pub enum QueToca {
    /// Pasar las pruebas. Con la orden que haya escrito la persona para esa carpeta.
    Probar(Option<String>),
    /// Leer los cambios.
    Leer {
        /// Con qué modelo.
        quien: Quien,
        /// Lo que han dado las pruebas.
        pruebas: Option<Pruebas>,
    },
}

fn que_toca(tarea: &Tarea, libro: &Libro) -> Option<QueToca> {
    match &tarea.fase {
        Fase::Repasando {
            paso: PasoRepaso::Probando,
        } => Some(QueToca::Probar(
            libro
                .carpetas
                .get(&tarea.carpeta)
                .and_then(|c| c.pruebas.clone()),
        )),
        Fase::Repasando {
            paso: PasoRepaso::Leyendo(quien),
        } => Some(QueToca::Leer {
            quien: quien.clone(),
            pruebas: tarea.repaso.pruebas.clone(),
        }),
        _ => None,
    }
}

/// Toma el paso que toca. `None` si no hay ninguno, si ya lo está dando alguien, si no se ha podido guardar la copia o si se ha
/// intentado demasiadas veces, y entonces queda dicho con `rendirse`. A la que ha acabado sin repaso solo la guarda.
///
/// # Errors
///
/// `no_hay_tarea`, y los de guardar las tareas.
pub fn empezar_paso(
    rutas: &RutasBrida,
    id: &str,
    rendirse: &str,
    idioma: &str,
) -> Result<Option<PorRepasar>, Fallo> {
    let libro = Libro::leer(rutas)?;
    let tarea = libro.tarea(id)?;
    if que_toca(tarea, &libro).is_none() && !tarea.toca_guardar() {
        return Ok(None);
    }
    let copia = tarea.copia.clone();
    let sitio = match lugar(rutas, &copia) {
        Ok(sitio) => sitio,
        Err(fallo) => return no_se_guarda(rutas, id, &fallo, idioma, TOPE_INTENTOS),
    };
    let Ok(turno) = Cerrojo::intentar(&sitio.copia.join(REPASANDO)) else {
        return Ok(None);
    };
    // El intento cuenta antes de hacer nada: lo que falle siempre también tiene que acabarse.
    let mut abierto = Abierto::tomar(rutas)?;
    let que = que_toca(abierto.libro.tarea(id)?, &abierto.libro);
    let tarea = abierto.libro.tarea_mut(id)?;
    if que.is_none() && !tarea.toca_guardar() {
        return Ok(None);
    }
    tarea.repaso.intentos += 1;
    let intentos = tarea.repaso.intentos;
    if intentos > TOPE_INTENTOS {
        if let Some(que) = que {
            rendir(rutas, tarea, que, rendirse);
        } else {
            let causa = Causa::Copia {
                fallo: "guardado_sin_acabar".to_owned(),
                frase: Fallo::nuevo("guardado_sin_acabar").mensaje(idioma),
            };
            tarea.sin_guardar(causa, ahora());
        }
        abierto.guardar()?;
        return Ok(None);
    }
    let ya = tarea.repaso.guardado;
    abierto.guardar()?;
    drop(abierto);
    // Lo que se mira es lo que hay al empezar el repaso, también en el segundo paso.
    let guardado = match ya.filter(|_| que.is_some()) {
        Some(n) => n,
        None => match repasos::guardar(rutas, &copia) {
            Ok(n) => n,
            Err(fallo) => return no_se_guarda(rutas, id, &fallo, idioma, intentos),
        },
    };
    let mut abierto = Abierto::tomar(rutas)?;
    let que = que_toca(abierto.libro.tarea(id)?, &abierto.libro);
    let tarea = abierto.libro.tarea_mut(id)?;
    let Some(que) = que else {
        if tarea.toca_guardar() {
            tarea.repaso.por_guardar = false;
            if tarea.repaso.dice_algo() {
                tarea.repaso.guardado = Some(guardado);
            }
            abierto.guardar()?;
        }
        return Ok(None);
    };
    tarea.repaso.guardado = Some(guardado);
    let aparte = repasos::nuevo();
    tarea.repaso.copia = Some(aparte.clone());
    let paso = PorRepasar {
        id: id.to_owned(),
        copia,
        aparte,
        guardado,
        encargo: tarea.encargo.clone(),
        hasta_ahora: tarea.hasta_ahora.clone(),
        terminado: tarea.hablado.terminado.clone(),
        que,
        _turno: turno,
    };
    abierto.guardar()?;
    Ok(Some(paso))
}

/// No se ha podido guardar cómo ha quedado una tarea. Puede ser cosa del momento, como un disco lleno: se vuelve a intentar y, si
/// sigue sin poderse, se para y se dice por qué. Sin guardarla no se ha comprobado nada.
fn no_se_guarda(
    rutas: &RutasBrida,
    id: &str,
    fallo: &Fallo,
    idioma: &str,
    intentos: u32,
) -> Hecho<Option<PorRepasar>> {
    if intentos < TOPE_INTENTOS {
        return Ok(None);
    }
    let mut abierto = Abierto::tomar(rutas)?;
    let tarea = abierto.libro.tarea_mut(id)?;
    if matches!(tarea.fase, Fase::Repasando { .. }) || tarea.toca_guardar() {
        let causa = Causa::Copia {
            fallo: fallo.codigo().to_owned(),
            frase: fallo.mensaje(idioma),
        };
        tarea.sin_guardar(causa, ahora());
        abierto.guardar()?;
    }
    Ok(None)
}

/// Da por imposible el paso, y se sigue con lo demás.
fn rendir(rutas: &RutasBrida, tarea: &mut Tarea, que: QueToca, frase: &str) {
    match que {
        QueToca::Probar(_) => {
            tarea.tras_las_pruebas(Pruebas::a_medias(frase.to_owned()), ahora());
        }
        QueToca::Leer { quien, .. } => {
            let lectura = Lectura::imposible(quien, frase.to_owned());
            cerrar_repaso(rutas, tarea, Some(lectura));
        }
    }
}

/// Apunta cómo han ido las pruebas.
///
/// # Errors
///
/// Si no se pueden guardar las tareas.
pub fn acabar_pruebas(
    rutas: &RutasBrida,
    id: &str,
    guardado: u32,
    pruebas: Pruebas,
) -> Result<(), Fallo> {
    con_la_misma(rutas, id, guardado, |tarea| {
        let probando = Fase::Repasando {
            paso: PasoRepaso::Probando,
        };
        if tarea.fase == probando {
            tarea.tras_las_pruebas(pruebas, ahora());
        }
    })
}

/// Apunta lo que dice quien ha leído los cambios. Sin lectura, no había ningún cambio que leer.
///
/// # Errors
///
/// Si no se pueden guardar las tareas.
pub fn acabar_lectura(
    rutas: &RutasBrida,
    id: &str,
    guardado: u32,
    lectura: Option<Lectura>,
) -> Result<(), Fallo> {
    con_la_misma(rutas, id, guardado, |tarea| {
        cerrar_repaso(rutas, tarea, lectura);
    })
}

fn cerrar_repaso(rutas: &RutasBrida, tarea: &mut Tarea, lectura: Option<Lectura>) {
    let pulso = lugar(rutas, &tarea.copia)
        .ok()
        .and_then(|s| Pulso::leer(&s.copia));
    let pasado = pulso.and_then(|p| tarea.topes.pasados(&p, ahora()));
    tarea.tras_la_lectura(lectura, pasado.as_ref(), ahora());
}

/// Suma lo que ha gastado un paso del repaso, que cuenta como gasto de la tarea aunque lo que diera ya no interese.
///
/// # Errors
///
/// Si no se pueden guardar las tareas.
pub fn apuntar_gasto(rutas: &RutasBrida, id: &str, pulso: &Pulso) -> Result<(), Fallo> {
    let mut abierto = Abierto::tomar(rutas)?;
    let repaso = &mut abierto.libro.tarea_mut(id)?.repaso;
    repaso.diario.abrir(repaso.gastado, &hoy());
    repaso.gastado = repaso.gastado + pulso.gasto(ahora());
    abierto.guardar()
}

impl PorRepasar {
    /// Si aún interesa: la persona ha podido parar la tarea, descartarla o pedirle otra cosa, y también se ha podido dejar por
    /// llevar demasiado. Si no se puede saber, interesa.
    #[must_use]
    pub fn sigue(&self, rutas: &RutasBrida) -> bool {
        Libro::leer(rutas).map_or(true, |libro| {
            libro.tarea(&self.id).is_ok_and(|t| {
                let mismo = matches!(
                    (&self.que, que_toca(t, &libro)),
                    (QueToca::Probar(_), Some(QueToca::Probar(_)))
                        | (QueToca::Leer { .. }, Some(QueToca::Leer { .. }))
                );
                mismo && t.repaso.guardado == Some(self.guardado) && !t.por_descartar
            })
        })
    }
}

fn se_repasa(tarea: &Tarea, guardado: u32) -> bool {
    matches!(tarea.fase, Fase::Repasando { .. }) && tarea.repaso.guardado == Some(guardado)
}

/// Cambia la tarea si sigue repasándose lo mismo.
fn con_la_misma(
    rutas: &RutasBrida,
    id: &str,
    guardado: u32,
    cambio: impl FnOnce(&mut Tarea),
) -> Hecho<()> {
    let mut abierto = Abierto::tomar(rutas)?;
    let tarea = abierto.libro.tarea_mut(id)?;
    if !se_repasa(tarea, guardado) {
        return Ok(());
    }
    cambio(tarea);
    abierto.guardar()
}

#[cfg(test)]
mod pruebas_del_paso {
    use super::*;
    use brida_nucleo::Entorno;
    use std::collections::BTreeMap;

    /// Se ha parado, se ha cambiado y se está comprobando otra vez: lo que diga quien miraba lo de antes ya no vale.
    #[test]
    fn lo_que_sale_de_mirar_un_guardado_anterior_se_tira() {
        let base = std::env::temp_dir().join(format!("brida-paso-{}", std::process::id()));
        std::fs::create_dir_all(&base).expect("carpeta");
        let base = base.canonicalize().expect("existe");
        let en = |nombre: &str| base.join(nombre).to_string_lossy().into_owned();
        let variables = [("HOME", en("casa")), ("BRIDA_TMP", en("tmp"))];
        let variables = variables.map(|(n, v)| (n.to_owned(), v));
        let entorno = Entorno::nuevo(BTreeMap::from(variables), en("cuenta"));
        let rutas = RutasBrida::resolver(&entorno).expect("rutas");
        let mut abierto = Abierto::tomar(&rutas).expect("libro");
        let mut tarea = Tarea::nueva("a".to_owned(), "/web".to_owned(), "qwen".to_owned(), 1);
        tarea.repaso.guardado = Some(2);
        tarea.fase = Fase::Repasando {
            paso: PasoRepaso::Probando,
        };
        abierto.libro.tareas.push(tarea);
        abierto.guardar().expect("se guarda");
        drop(abierto);
        let fallan = Pruebas::nuevas(super::super::EstadoPruebas::Fallan);
        let ahora = || {
            let libro = Libro::leer(&rutas).expect("libro");
            libro.tarea("a").expect("está").repaso.pruebas.clone()
        };
        acabar_pruebas(&rutas, "a", 1, fallan.clone()).expect("se apunta");
        assert_eq!(ahora(), None);
        acabar_pruebas(&rutas, "a", 2, fallan.clone()).expect("se apunta");
        assert_eq!(ahora(), Some(fallan));
        std::fs::remove_dir_all(&base).expect("se quita");
    }
}
