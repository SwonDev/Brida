//! `modelos-control almacenamiento --json` (`almacenamiento.almacenamiento`, pantalla del
//! almacenamiento de datos): nativo solo cuando el almacén no está conectado. Con el almacén conectado
//! responde el original: la lectura en caché, `statvfs`, `/sbin/mount` y el recálculo de fondo
//! (registro de trabajos y `Popen`, familia D) siguen en Python.

use std::process::ExitCode;

use brida_nucleo::estado::Fallo;
use brida_nucleo::{RutasBrida, almacenamiento};

use super::sistema::heredar_registro_runtimes;
use super::{Respuesta, arrancar, error, responder};

/// Responde `almacenamiento --json`; otra forma es el `ValueError` del despacho.
pub(super) fn ejecutar(argumentos: &[String]) -> Option<ExitCode> {
    let rutas = arrancar(argumentos)?;
    // `_despachar_sistema` importa `estado_sistema` antes de llegar a esta orden.
    let respuesta = heredar_registro_runtimes(&rutas).and_then(|()| {
        if argumentos.get(1..) == Some(&["--json".to_owned()][..]) {
            responder_volumen(&rutas)
        } else {
            Err(Fallo::excepcion())
        }
    });
    responder(&rutas, respuesta)
}

/// `montado()` falso: el error `sin_elegir` o `no_montado`; montado: el original.
fn responder_volumen(rutas: &RutasBrida) -> Respuesta {
    let entorno = rutas.entorno();
    if almacenamiento::almacen_conectado(rutas.nvme(), entorno.home_para_expandir(), entorno.cwd())
    {
        return Err(Fallo::Original);
    }
    let codigo = if almacenamiento::sin_elegir(rutas.nvme(), entorno) {
        "sin_elegir"
    } else {
        "no_montado"
    };
    Ok(error(
        codigo,
        &almacenamiento::aviso_sin_almacen(rutas.nvme(), entorno),
        None,
    ))
}
