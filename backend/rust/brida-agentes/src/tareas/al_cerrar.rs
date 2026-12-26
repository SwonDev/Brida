//! Lo que la persona pide de la copia de una tarea que tiene su programa abierto: volver a un guardado, o traerle lo que ha cambiado
//! en la carpeta para que el agente lo una. Se apunta, se cierra el programa y se hace cuando ya no queda nadie dentro.

use serde::{Deserialize, Serialize};
use serde_json::Value;

use super::conciliar::Visto;
use super::guardar::{Abierto, Libro};
use super::ordenes::Tareas;
use super::recado::Recado;
use super::{Causa, Fase, Motivo, Tarea};
use crate::fallo::Hecho;

/// Lo que queda por hacer.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "codigo", rename_all = "snake_case")]
pub(crate) enum AlCerrar {
    /// Volver a ese guardado.
    Volver { guardado: u32 },
    /// Pasarle lo que ha cambiado en la carpeta.
    Resolver,
}

impl Tareas<'_> {
    /// «Volver aquí». Queda parada: la persona mira cómo está antes de que siga.
    pub(super) fn volver(&self, id: &str, guardado: &str) -> Hecho<Value> {
        let guardado: u32 = guardado.parse().map_err(|_| super::ordenes::uso())?;
        let copia = Libro::leer(&self.rutas)?.tarea(id)?.copia.clone();
        self.taller()?
            .abrir_sin_acabar(&copia)?
            .copia
            .guardado(guardado)?;
        let causa = Causa::Pedida;
        self.al_cerrar(id, AlCerrar::Volver { guardado }, Fase::Parada { causa })
    }

    /// «Que lo resuelva»: el agente recibe la carpeta de ahora y une lo que choca.
    pub(super) fn resolver(&self, id: &str) -> Hecho<Value> {
        let copia = Libro::leer(&self.rutas)?.tarea(id)?.copia.clone();
        crate::almacen::lugar(&self.rutas, &copia)?;
        let motivo = Motivo::Turno;
        self.al_cerrar(id, AlCerrar::Resolver, Fase::EnEspera { motivo })
    }

    fn al_cerrar(&self, id: &str, que: AlCerrar, queda: Fase) -> Hecho<Value> {
        let mut abierto = Abierto::tomar(&self.rutas)?;
        let tarea = abierto.libro.tarea_mut(id)?;
        tarea.que_siga()?;
        tarea.al_cerrar = Some(que);
        tarea.pulsada = true;
        tarea.cerrando_desde = None;
        tarea.pasar(queda, self.ahora);
        if !self.vive(tarea) {
            self.rematar(tarea);
        }
        abierto.guardar()?;
        self.contestar(&abierto.libro, id)
    }

    /// Hace lo que quedaba de las que ya se han cerrado.
    pub(super) fn rematar_las_cerradas(&self, libro: &mut Libro, visto: &Visto) {
        for tarea in &mut libro.tareas {
            if !tarea.por_descartar && visto.viva(tarea) != Some(true) {
                self.rematar(tarea);
            }
        }
    }

    fn rematar(&self, tarea: &mut Tarea) {
        let Some(que) = tarea.al_cerrar else {
            return;
        };
        let hecho = self.taller().and_then(|taller| {
            let mut abierta = taller.abrir(&tarea.copia)?;
            Ok(match que {
                AlCerrar::Volver { guardado } => {
                    abierta.volver(guardado)?;
                    Recado::Vuelto
                }
                AlCerrar::Resolver => {
                    let hecho = abierta.actualizar()?;
                    let lista = |clave: &str| {
                        let rutas = hecho[clave].as_array().into_iter().flatten();
                        rutas.filter_map(|r| Some(r.as_str()?.to_owned())).collect()
                    };
                    Recado::PorUnir {
                        archivos: lista("por_unir"),
                        de_la_carpeta: lista("de_la_carpeta"),
                    }
                }
            })
        });
        match hecho {
            Ok(recado) => {
                tarea.recados.poner(recado);
                tarea.hablado.terminado = None;
                tarea.hablado.preguntado = false;
                tarea.repaso.olvidar();
                tarea.repaso.vueltas = 0;
            }
            // Aún queda algo dentro: se repite en la vuelta siguiente.
            Err(fallo) if fallo.codigo() == "en_uso" => return,
            Err(fallo) => {
                let causa = Causa::Copia {
                    fallo: fallo.codigo().to_owned(),
                    frase: fallo.mensaje(self.idioma),
                };
                tarea.pasar(Fase::Parada { causa }, self.ahora);
            }
        }
        tarea.al_cerrar = None;
    }
}
