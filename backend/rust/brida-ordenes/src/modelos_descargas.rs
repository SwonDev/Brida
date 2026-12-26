//! `modelos-descargas`: el trabajador de la cola de descargas del gestor.
//!
//! Rust atiende lo que no descarga ni prueba nada: la ayuda y los argumentos, `--concurrente` con un id
//! que no vale, `--pendientes` sin altas pendientes y la pasada del trabajador cuando otro ya tiene el
//! cerrojo de la cola o no queda ningún trabajo «en cola» en una cola que se entiende entera. Procesar
//! un trabajo (metadatos, clasificación, descarga verificada y alta) y reintentar las altas pendientes
//! siguen en Python (`descargas.py` y `alta.py`, que tienen además otros consumidores): se declina
//! antes de tocar nada, con el cerrojo ya soltado, para que el original lo tome.

use std::io::{ErrorKind, Write as _};
use std::path::Path;
use std::process::ExitCode;

use brida_nucleo::argumentos::atender;
use brida_nucleo::json_py::verdadero;
use brida_nucleo::{Cerrojo, Error};
use regex::Regex;
use serde_json::Value;

use crate::{FilaDerivable, paquete, py};

const NOMBRE: &str = "modelos-descargas";
const AYUDA: &str = include_str!("ayudas/modelos-descargas.txt");
const OPCIONES: &[&str] = &["--pendientes", "--concurrente"];
const CON_VALOR: &[&str] = &["--concurrente"];

/// La fila de la tabla derivable.
pub(crate) const FILAS: &[FilaDerivable] = &[(NOMBRE, None, ejecutar)];

/// Punto de entrada.
pub(crate) fn ejecutar(argumentos: &[String]) -> Option<ExitCode> {
    // El original importa `gestor_modelos` antes de mirar los argumentos.
    let Some(rutas) = paquete::rutas(NOMBRE) else {
        return Some(ExitCode::FAILURE);
    };
    if let Some(codigo) = atender(NOMBRE, argumentos, AYUDA, (OPCIONES, CON_VALOR)) {
        return Some(ExitCode::from(codigo));
    }
    if argumentos.iter().any(|a| a == "--pendientes") {
        return pendientes(argumentos, &rutas.estado("pendientes.json"));
    }
    let cola = rutas.estado("descargas.json");
    if !rutas.volumen_disponible(&cola) {
        return None; // sin el disco de la cola no se toca nada: el original anota la causa y termina
    }
    trabajar(&cola)
}

/// `--pendientes`: valida `--concurrente` y, sin altas pendientes, no hay nada que reintentar.
fn pendientes(argumentos: &[String], ruta: &str) -> Option<ExitCode> {
    if let Some(i) = argumentos.iter().position(|a| a == "--concurrente") {
        let valor = argumentos.get(i + 1).map_or("", String::as_str);
        let valido = Regex::new(r"^[a-z0-9][a-z0-9._-]{0,99}$")
            .ok()?
            .is_match(valor);
        if !valido {
            let _ = writeln!(
                std::io::stderr().lock(),
                "--concurrente necesita el id del modelo pendiente"
            );
            return Some(ExitCode::FAILURE);
        }
    }
    // `util.leer_json(PENDIENTES, {}) or {}` y luego `.items()`: un valor falso es «nada pendiente»; un
    // objeto con altas, el trabajo del original; cualquier otra cosa, su error.
    match py::leer_json(ruta).ok()? {
        Some(v) if verdadero(Some(&v)) => None,
        _ => Some(ExitCode::SUCCESS),
    }
}

/// `descargas.trabajar()` hasta el primer trabajo «en cola», que es del original.
fn trabajar(cola: &str) -> Option<ExitCode> {
    let candado = format!("{cola}.lock");
    // `os.makedirs(dirname(COLA))` y el cerrojo no bloqueante: si otro trabajador lo tiene, se acaba.
    let _cerrojo = match Cerrojo::intentar(Path::new(&candado)) {
        Ok(cerrojo) => cerrojo,
        Err(Error::CerrojoOcupado { .. }) => return Some(ExitCode::SUCCESS),
        Err(_) => return None,
    };
    // Una cola que el disco no deja leer o que está dañada, entera o en alguna fila, es del original:
    // dice la causa o la guarda aparte y sigue con lo que se entiende.
    let texto = match std::fs::read(cola) {
        Ok(bytes) => String::from_utf8(bytes).ok()?,
        Err(error) if error.kind() == ErrorKind::NotFound => return Some(ExitCode::SUCCESS),
        Err(_) => return None,
    };
    let trabajos = match py::cargar_json(&texto).ok()?? {
        v if !verdadero(Some(&v)) => return Some(ExitCode::SUCCESS),
        Value::Array(trabajos) => trabajos,
        _ => return None,
    };
    for trabajo in &trabajos {
        let fila = trabajo.as_object()?;
        fila.get("id")?;
        if fila.get("estado")?.as_str()? == "en cola" {
            return None;
        }
    }
    Some(ExitCode::SUCCESS)
}
