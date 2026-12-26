//! Los puertos de cada tarea: 16 para sus servidores de prueba y uno para su paso a internet.
//!
//! Seatbelt no admite intervalos y macOS no deja saber de quién es un puerto antes de conectarse, así que cada tarea tiene
//! los suyos, en un tramo que Brida se reserva entero. El turno es un cerrojo: se suelta solo si el cuidador muere.

use std::io;
use std::net::{Ipv4Addr, TcpListener};
use std::path::Path;

use brida_nucleo::{Cerrojo, Error, puertos::ocupado};

/// El primer puerto del tramo, lejos de los de los gestores (8790 a 8949) y de los que reparte macOS (desde 49152).
const PRIMERO: u16 = 23_000;
/// Los que recibe el programa.
const POR_TAREA: u16 = 16;
/// Tareas abiertas a la vez, muchas más de las que caben en memoria.
const TAREAS: u16 = 64;
/// Donde empiezan los pasos a internet: detrás de todos los de los programas.
const PRIMER_PASO: u16 = PRIMERO + TAREAS * POR_TAREA;

/// Los puertos de una tarea.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Puertos {
    turno: u16,
}

impl Puertos {
    /// Los que puede abrir el programa. El primero es su `PORT`.
    pub fn del_programa(self) -> impl Iterator<Item = u16> {
        (0..POR_TAREA).map(move |n| self.primero() + n)
    }

    /// El que recibe el programa en `PORT`.
    #[must_use]
    pub fn primero(self) -> u16 {
        PRIMERO + self.turno * POR_TAREA
    }

    /// El de su paso a internet, que abre el cuidador.
    #[must_use]
    pub fn paso(self) -> u16 {
        PRIMER_PASO + self.turno
    }
}

/// Unos puertos tomados: nadie más los recibe mientras viva este valor.
#[derive(Debug)]
pub struct Turno {
    /// Los puertos.
    pub puertos: Puertos,
    /// El paso, ya abierto: así no se cuela otro programa entre elegirlo y usarlo.
    pub(crate) oyente: TcpListener,
    _cerrojo: Cerrojo,
}

/// Todos los puertos que Brida reserva para tareas.
pub fn de_brida() -> impl Iterator<Item = u16> {
    PRIMERO..PRIMER_PASO + TAREAS
}

/// Toma el primer turno con sus 17 puertos libres. `carpeta` guarda los cerrojos.
///
/// # Errors
///
/// `Io` si no se puede escribir en `carpeta` o si no queda ningún turno.
pub fn tomar(carpeta: &Path) -> Result<Turno, Error> {
    std::fs::create_dir_all(carpeta)
        .map_err(|causa| Error::io(format!("crear {}", carpeta.display()), causa))?;
    for turno in 0..TAREAS {
        let cerrojo = match Cerrojo::intentar(&carpeta.join(format!("{turno}.lock"))) {
            Ok(cerrojo) => cerrojo,
            Err(Error::CerrojoOcupado { .. }) => continue,
            Err(otro) => return Err(otro),
        };
        let puertos = Puertos { turno };
        if puertos.del_programa().any(ocupado) {
            continue;
        }
        if let Ok(oyente) = TcpListener::bind((Ipv4Addr::LOCALHOST, puertos.paso())) {
            return Ok(Turno {
                puertos,
                oyente,
                _cerrojo: cerrojo,
            });
        }
    }
    Err(Error::io(
        "buscar puertos para la tarea",
        io::Error::from(io::ErrorKind::AddrInUse),
    ))
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::BTreeSet;

    #[test]
    fn dos_turnos_no_comparten_ningun_puerto_y_todos_son_del_tramo_de_brida() {
        let todos: Vec<u16> = (0..TAREAS)
            .flat_map(|turno| {
                let p = Puertos { turno };
                p.del_programa().chain([p.paso()])
            })
            .collect();
        let distintos: BTreeSet<u16> = todos.iter().copied().collect();
        assert_eq!(distintos.len(), todos.len(), "hay puertos repetidos");
        assert_eq!(distintos, de_brida().collect(), "el tramo no coincide");
    }
}
