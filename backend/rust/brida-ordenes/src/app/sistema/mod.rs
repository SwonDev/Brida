//! `modelos-control sistema cuentas|motores|harnesses|actividad` (`app_api._despachar_sistema`), las
//! formas desnudas `modelos-control motores|harnesses|actividad --json`, que el despachador atiende
//! igual, y la forma heredada `modelos-control cuentas` del menú y el humo, que da lo mismo sin
//! `error`, sin sanear y sin pasar por `_arrancar_backend()`. Las demás formas de `sistema` siguen
//! en el original.

mod actividad;
mod harnesses;
mod lmstudio;
mod mlx;
mod motores;
mod procedencia;
mod servicio;
mod situacion;
mod sucesos;

use std::process::ExitCode;

use brida_nucleo::estado::Fallo;
use brida_nucleo::estado_sistema;
use brida_nucleo::{RutasBrida, frases};
use serde_json::Value;

use super::{arrancar, responder};
use crate::modelos_control::{linea, preparar};

/// El registro de `runtimes-locales`, que `estado_sistema` resuelve al importarse.
const REGISTRO_RUNTIMES: &str = "runtimes-locales.log";

/// `sistema cuentas` y `sistema motores --json`, con el sobre del despachador (código 0, salida
/// saneada).
pub(super) fn ejecutar(argumentos: &[String]) -> Option<ExitCode> {
    match argumentos.get(1..)? {
        [orden] if orden == "cuentas" => {
            let rutas = arrancar(argumentos)?;
            let respuesta =
                heredar_registro_runtimes(&rutas).and_then(|()| estado_sistema::cuentas(&rutas));
            responder(&rutas, respuesta)
        }
        [orden, json] if orden == "motores" && json == "--json" => responder_motores(argumentos),
        [orden, json] if orden == "harnesses" && json == "--json" => {
            responder_harnesses(argumentos)
        }
        [orden, json] if orden == "actividad" && json == "--json" => {
            responder_actividad(argumentos)
        }
        _ => None,
    }
}

/// `motores --json`: el despachador la atiende como `sistema motores --json`.
pub(super) fn motores_directo(argumentos: &[String]) -> Option<ExitCode> {
    if argumentos.get(1..)? != ["--json"] {
        return None;
    }
    responder_motores(argumentos)
}

fn responder_motores(argumentos: &[String]) -> Option<ExitCode> {
    let rutas = arrancar(argumentos)?;
    let respuesta = heredar_registro_runtimes(&rutas).and_then(|()| motores::motores(&rutas));
    responder(&rutas, respuesta)
}

/// `harnesses --json`: el despachador la atiende como `sistema harnesses --json`.
pub(super) fn harnesses_directo(argumentos: &[String]) -> Option<ExitCode> {
    if argumentos.get(1..)? != ["--json"] {
        return None;
    }
    responder_harnesses(argumentos)
}

fn responder_harnesses(argumentos: &[String]) -> Option<ExitCode> {
    let rutas = arrancar(argumentos)?;
    let respuesta = heredar_registro_runtimes(&rutas).and_then(|()| harnesses::harnesses(&rutas));
    responder(&rutas, respuesta)
}

/// `actividad --json`: el despachador la atiende como `sistema actividad --json`.
pub(super) fn actividad_directa(argumentos: &[String]) -> Option<ExitCode> {
    if argumentos.get(1..)? != ["--json"] {
        return None;
    }
    responder_actividad(argumentos)
}

fn responder_actividad(argumentos: &[String]) -> Option<ExitCode> {
    let rutas = arrancar(argumentos)?;
    let respuesta = heredar_registro_runtimes(&rutas).and_then(|()| actividad::actividad(&rutas));
    responder(&rutas, respuesta)
}

/// `cuentas [lo que sea]`: el original ignora lo que sigue a la orden.
pub(super) fn heredada(argumentos: &[String]) -> Option<ExitCode> {
    let rutas = preparar(argumentos)?;
    heredar_registro_runtimes(&rutas).ok()?;
    let mut datos = estado_sistema::cuentas(&rutas).ok()?;
    // `datos.pop("error")`: las filas conservan su orden.
    datos.shift_remove("error");
    linea(
        &mut std::io::stdout().lock(),
        &frases::volcar(rutas.entorno(), Value::Object(datos)),
    );
    rutas.limpiar_scratch_aislado();
    Some(ExitCode::SUCCESS)
}

/// Importar `estado_sistema` resuelve `REGISTRO_RUNTIMES` con `rutas.ruta_propia_aislada`: fuera
/// de una prueba, la primera vez copia el registro de `~/.minimax` al almacén neutro. Si no se
/// puede crear el almacén, el `import` lanza.
pub(in crate::app) fn heredar_registro_runtimes(rutas: &RutasBrida) -> Result<(), Fallo> {
    rutas
        .heredar(REGISTRO_RUNTIMES)
        .map_err(|_| Fallo::excepcion())
}
