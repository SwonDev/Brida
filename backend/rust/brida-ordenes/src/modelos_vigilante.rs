//! `modelos-vigilante`: el vigilante de los modelos locales.
//!
//! Rust atiende la ayuda y los argumentos y la pasada que encuentra el candado `modelos-vigilante` ya
//! tomado por otra (sale sin hacer nada, como el original). La pasada que vigila y repara (servicios,
//! memoria, binarios, almacenamiento, salud, avisos, la caché de Hugging Face, los servicios externos),
//! y `--salud` siguen en Python: se declina con el candado ya soltado.
//!
//! El original carga al importarse la orden vecina `modelos-control` y `harness_mantenimiento`; sin ellos
//! falla incluso con `--help`, así que Rust declina para que falle a su manera.

use std::path::Path;
use std::process::ExitCode;

use brida_nucleo::argumentos::atender;
use brida_nucleo::motores::catalogo::orden_propia;

use crate::harness::intentar_candado;
use crate::{FilaDerivable, paquete};

const NOMBRE: &str = "modelos-vigilante";
const AYUDA: &str = include_str!("ayudas/modelos-vigilante.txt");
const OPCIONES: &[&str] = &["--ahora", "--ver", "--salud"];

/// La fila de la tabla derivable.
pub(crate) const FILAS: &[FilaDerivable] = &[(NOMBRE, None, ejecutar)];

/// Punto de entrada.
pub(crate) fn ejecutar(argumentos: &[String]) -> Option<ExitCode> {
    let Some(rutas) = paquete::rutas(NOMBRE) else {
        return Some(ExitCode::FAILURE);
    };
    if !Path::new(&orden_propia(&rutas, "modelos-control")).is_file() {
        return None;
    }
    if let Some(codigo) = atender(NOMBRE, argumentos, AYUDA, (OPCIONES, &[])) {
        return Some(ExitCode::from(codigo));
    }
    // `--salud` responde también con el candado tomado: lo espera y dice por qué no pudo.
    if argumentos.iter().any(|a| a == "--salud") {
        return None;
    }
    // `harness_mantenimiento` se importa después de los argumentos, de la carpeta del paquete, de la
    // del propio script o del PYTHONPATH.
    let entorno = rutas.entorno();
    let visible = entorno
        .backend()
        .into_iter()
        .flat_map(|b| [b.to_owned(), format!("{b}/bin")])
        .chain(
            entorno
                .var("PYTHONPATH")
                .unwrap_or_default()
                .split(':')
                .filter(|d| !d.is_empty())
                .map(str::to_owned),
        )
        .any(|d| Path::new(&d).join("harness_mantenimiento.py").is_file());
    if !visible {
        return None;
    }
    match intentar_candado(NOMBRE) {
        Ok(None) => Some(ExitCode::SUCCESS),
        // Libre (se suelta al salir de aquí) o sin poder crearlo: la pasada es del original.
        Ok(Some(_)) | Err(_) => None,
    }
}
