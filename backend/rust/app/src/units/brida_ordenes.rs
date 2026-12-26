//! Pegamento de la puerta a `brida-ordenes`. La tabla de `brida-ordenes` decide con la línea de
//! órdenes tal cual llegó (no con lo que analizó clap, que solo enruta), y lo que no se resuelve
//! aquí o desvía `BRIDA_ORIGINAL` vuelve al original con los mismos argumentos y la misma
//! entrada.

use std::ffi::OsString;
use std::process::ExitCode;

use clap::ArgMatches;

pub fn run(_command: &str, _matches: &ArgMatches) -> ExitCode {
    let argv: Vec<OsString> = std::env::args_os().collect();
    let argumentos = argv.get(1..).unwrap_or_default();
    // Una orden que declina después de leer la entrada se la deja entera al original.
    brida_ordenes::ejecutar(argumentos).unwrap_or_else(|| {
        // El gestor de `mcode-servidor` que cede al arrancar sustituye a la puerta.
        if brida_ordenes::sustituye(argumentos) {
            return crate::original::replace(argumentos);
        }
        crate::original::run_with(argumentos, brida_ordenes::entrada_consumida().as_deref())
    })
}
