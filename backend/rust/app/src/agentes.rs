//! `brida agentes <orden>`: las tareas de Trabajar que van en su propia copia. Solo existe en Rust, así que no
//! pasa por la tabla de órdenes portadas ni tiene un original al que volver.

use std::ffi::OsString;
use std::path::Path;
use std::process::ExitCode;

use brida_agentes::tareas::{self, Ayuda, Cabida, Sitio};
use brida_nucleo::{RutasBrida, modelo_omision};

/// La primera palabra que trae aquí.
pub(crate) const ORDEN: &str = "agentes";

/// Reparte por la segunda palabra.
pub(crate) fn ejecutar(argumentos: &[OsString]) -> ExitCode {
    let palabra = |n: usize| argumentos.get(n).and_then(|a| a.to_str());
    ExitCode::from(match (palabra(0), palabra(1)) {
        (Some("ejecutar"), _) => brida_recinto::ordenes::ejecutar(&argumentos[1..]),
        (Some("recoger"), _) => brida_recinto::ordenes::recoger(&argumentos[1..]),
        (Some("internet"), _) => brida_recinto::ordenes::internet(&argumentos[1..]),
        (Some("cuentas"), _) => brida_recinto::cuentas::ejecutar(&argumentos[1..]),
        (Some("aviso"), _) => brida_recinto::cuentas::aviso(&argumentos[1..]),
        (Some("tareas"), Some("abrir")) => brida_recinto::ordenes::abrir_tarea(
            &argumentos[2..],
            brida_ordenes::asegurar_gestor_de_omp,
            |rutas, modelo| brida_ordenes::ficha_de_omp(rutas, modelo, brida_recinto::DIRECCION),
        ),
        (Some("tareas"), Some("repartir")) => brida_recinto::ordenes::repartir(&argumentos[2..]),
        (Some("tareas"), Some("repaso")) => brida_recinto::ordenes::repasar(&argumentos[2..]),
        (Some("tareas"), Some("leer")) => brida_recinto::ordenes::leer(
            &argumentos[2..],
            brida_ordenes::asegurar_gestor_de_omp,
            |rutas, modelo| brida_ordenes::ficha_de_omp(rutas, modelo, brida_recinto::DIRECCION),
        ),
        (Some("caben"), _) => tareas::ejecutar(argumentos, &DeBrida),
        (Some("tareas"), _) => tareas::ejecutar(&argumentos[1..], &DeBrida),
        _ => brida_agentes::ejecutar(argumentos),
    })
}

/// Lo que las tareas preguntan al resto de Brida.
struct DeBrida;

impl Ayuda for DeBrida {
    fn caben(&self, modelo: &str, en_uso: &[&str]) -> Cabida {
        let sitio = |peticiones, contexto| Sitio {
            peticiones,
            contexto,
        };
        let Ok(rutas) = RutasBrida::del_entorno() else {
            return Cabida::NoSeSabe;
        };
        match brida_ordenes::caben(&rutas, modelo, en_uso) {
            Some(brida_ordenes::Cabida::Encendido(p, c)) => Cabida::Encendido(sitio(p, c)),
            Some(brida_ordenes::Cabida::Cabe(p, c, gib)) => Cabida::Cabe(sitio(p, c), gib),
            Some(brida_ordenes::Cabida::Turno(otro)) => Cabida::Turno(otro),
            Some(brida_ordenes::Cabida::Espera(motivo)) => Cabida::Espera(motivo),
            Some(brida_ordenes::Cabida::SinMemoria(gib)) => Cabida::SinMemoria(gib),
            _ => Cabida::NoSeSabe,
        }
    }

    fn limites(&self, casa: &Path, idioma: &str) -> Vec<(&'static str, String)> {
        brida_recinto::herramientas::limites(casa, idioma)
    }

    fn repasadores(&self, modelo: &str) -> Vec<String> {
        RutasBrida::del_entorno().map_or_else(
            |_| Vec::new(),
            |rutas| modelo_omision::parecidos(&rutas, modelo),
        )
    }
}
