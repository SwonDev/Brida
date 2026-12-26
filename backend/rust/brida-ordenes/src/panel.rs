//! `modelos-panel [origen]`: avisa al panel de la barra de que el estado del gestor cambió.

use std::io::Write as _;
use std::process::ExitCode;

use brida_nucleo::argumentos::atender;
use brida_nucleo::panel::avisar;

use crate::{Fila, paquete};

const AYUDA: &str = include_str!("ayudas/modelos-panel.txt");

/// Filas de la tabla de órdenes de este grupo.
pub(crate) const FILAS: &[Fila] = &[("modelos-panel", None, ejecutar)];

fn ejecutar(argumentos: &[String]) -> ExitCode {
    if let Some(codigo) = atender("modelos-panel", argumentos, AYUDA, (&[], &[])) {
        return ExitCode::from(codigo);
    }
    let mut stderr = std::io::stderr().lock();
    if argumentos.len() > 1 {
        let _ = writeln!(stderr, "uso: modelos-panel [origen]");
        return ExitCode::from(2);
    }
    let Some(rutas) = paquete::rutas("modelos-panel") else {
        return ExitCode::FAILURE;
    };
    let origen = argumentos.first().map_or("", String::as_str);
    if avisar(&rutas, origen).is_none() {
        let _ = writeln!(
            stderr,
            "no se pudo avisar al panel; se actualizará en la próxima pasada"
        );
        return ExitCode::FAILURE;
    }
    ExitCode::SUCCESS
}
