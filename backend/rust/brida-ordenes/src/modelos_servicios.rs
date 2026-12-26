//! `modelos-servicios`, primer paso: la ayuda y los errores de argumentos.
//!
//! La pasada sigue en Python y se declina entera, también con `--ver`. Fuera del modo aislado, la pasada
//! que escribe empieza y acaba con `acceso_almacenamiento` (compila, firma y carga el auxiliar «Acceso
//! almacenamiento»), que no está en Rust. Las dos usan `registro_puertos.planificar`, que sondea puertos
//! y pregunta a launchd y a `lsof`, y que comparte con `mcode-servidor`. Portarla a medias dejaría en
//! Rust justo el camino que no se usa en producción.

use std::path::Path;
use std::process::ExitCode;

use brida_nucleo::Entorno;
use brida_nucleo::argumentos::atender;

use crate::{FilaDerivable, paquete};

const NOMBRE: &str = "modelos-servicios";
const AYUDA: &str = include_str!("ayudas/modelos-servicios.txt");
const OPCIONES: &[&str] = &["--ver"];

/// La fila de la tabla derivable.
pub(crate) const FILAS: &[FilaDerivable] = &[(NOMBRE, None, ejecutar)];

/// Punto de entrada: responde la ayuda y los errores de argumentos; lo demás es del original.
pub(crate) fn ejecutar(argumentos: &[String]) -> Option<ExitCode> {
    let entorno = Entorno::del_proceso().ok()?;
    // El original importa `gestor_modelos` antes de mirar los argumentos: sin el paquete, su error.
    let lib = paquete::lib_brida(&entorno);
    if !Path::new(&lib)
        .join("gestor_modelos/argumentos.py")
        .is_file()
    {
        return None;
    }
    atender(NOMBRE, argumentos, AYUDA, (OPCIONES, &[])).map(ExitCode::from)
}
