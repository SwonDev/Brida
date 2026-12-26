//! Copias de trabajo para las tareas de Trabajar.
//!
//! Cada tarea cambia los archivos en su copia. La carpeta de la persona no se toca hasta que ella pide llevar el
//! resultado, y eso se puede deshacer. Todo lo que la copia ha sido se queda en un almacén que el agente no alcanza.

mod almacen;
mod cambios;
pub mod canal;
mod carpeta;
mod confirmar;
mod copia;
mod disco;
pub mod encerrados;
mod fallo;
pub mod familia;
mod foto;
mod git;
mod ignorados;
mod llevar;
mod orden;
mod poner;
pub mod programa;
pub mod pulso;
mod recinto;
mod registro;
pub mod repasos;
mod resumen;
mod riesgo;
pub mod senales;
mod sucesos;
pub mod tareas;
mod textos;
mod ver;

pub use almacen::{Lugar, lugar, lugar_de_repaso};
pub use copia::guardar_en_reposo;
pub use fallo::Fallo;
pub use orden::ejecutar;
pub use poner::doblar;
