//! `qwegn-actualizar`: Rust atiende `--estado`. La pasada (la prueba pendiente, la release de GitHub,
//! la compilación y la prueba con un modelo real) sigue en Python.

use std::process::ExitCode;

use super::{Candado, Salida, enlace, o_raya, raiz_home};

const NOMBRE: &str = "qwegn-actualizar";
const AYUDA: &str = include_str!("../../ayudas/qwegn-actualizar.txt");
const OPCIONES: &[&str] = &["--estado", "--manual"];

/// Punto de entrada (`TABLA_DERIVABLE`).
pub(crate) fn ejecutar(argumentos: &[String]) -> Option<ExitCode> {
    if !argumentos.iter().any(|a| a == "--estado") {
        return super::declinar(NOMBRE, argumentos, AYUDA, OPCIONES);
    }
    super::ejecutar(NOMBRE, argumentos, AYUDA, OPCIONES, Candado::Con, |rutas| {
        let raiz = raiz_home(rutas, "qwegn");
        let actual = enlace(&raiz.join("actual"));
        let anterior = enlace(&raiz.join("anterior"));
        let mut salida = Salida::default();
        salida.linea(&format!(
            "qwegn actual={} anterior={}",
            o_raya(actual.as_deref()),
            o_raya(anterior.as_deref())
        ));
        Some(salida)
    })
}
