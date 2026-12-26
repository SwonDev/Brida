//! `strata-actualizar`: toda la pasada pasa por el actualizador oficial de Strata (un binario
//! externo con su feed firmado), la memoria libre y la prueba de humo con el servicio real, así que
//! sigue en Python. Rust solo atiende la ayuda y los argumentos.

use std::process::ExitCode;

const NOMBRE: &str = "strata-actualizar";
const AYUDA: &str = include_str!("../../ayudas/strata-actualizar.txt");
const OPCIONES: &[&str] = &["--comprobar", "--manual"];

/// Punto de entrada (`TABLA_DERIVABLE`).
pub(crate) fn ejecutar(argumentos: &[String]) -> Option<ExitCode> {
    super::declinar(NOMBRE, argumentos, AYUDA, OPCIONES)
}
