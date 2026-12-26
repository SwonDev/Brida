//! `subprocess.run(..., capture_output=True, timeout=…)`: un hijo sin entrada, con su salida
//! capturada y un tiempo máximo.

use std::io::Read;
use std::process::{Command, Stdio};
use std::time::{Duration, Instant};

/// Cómo terminó un hijo con la salida capturada.
#[derive(Debug)]
pub(crate) struct Terminado {
    /// Código de salida; `None` si murió por una señal.
    pub(crate) codigo: Option<i32>,
    /// Lo que escribió en stdout.
    pub(crate) stdout: String,
    /// Lo que escribió en stderr.
    pub(crate) stderr: String,
}

/// Por qué no hay un [`Terminado`]: lo que en Python eran `OSError` y `TimeoutExpired`.
#[derive(Debug)]
pub(crate) enum FalloHijo {
    /// No se pudo lanzar (no existe, sin permiso…).
    NoArranca(std::io::Error),
    /// Se agotó el tiempo y se mató.
    Tiempo,
}

/// Ejecuta la orden ya preparada (entorno, carpeta…) sin entrada, con stdout y stderr capturados,
/// y espera hasta `espera`; si se agota, la mata.
pub(crate) fn corre(mut orden: Command, espera: Duration) -> Result<Terminado, FalloHijo> {
    orden
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped());
    let mut hijo = orden.spawn().map_err(FalloHijo::NoArranca)?;
    let lee = |flujo: Option<Box<dyn Read + Send>>| {
        std::thread::spawn(move || {
            let mut datos = Vec::new();
            if let Some(mut flujo) = flujo {
                let _ = flujo.read_to_end(&mut datos);
            }
            datos
        })
    };
    let salida = lee(hijo
        .stdout
        .take()
        .map(|s| -> Box<dyn Read + Send> { Box::new(s) }));
    let errores = lee(hijo
        .stderr
        .take()
        .map(|s| -> Box<dyn Read + Send> { Box::new(s) }));
    let limite = Instant::now() + espera;
    let estado = loop {
        match hijo.try_wait() {
            Ok(Some(estado)) => break estado,
            Ok(None) if Instant::now() < limite => std::thread::sleep(Duration::from_millis(20)),
            _ => {
                let _ = hijo.kill();
                let _ = hijo.wait();
                let _ = salida.join();
                let _ = errores.join();
                return Err(FalloHijo::Tiempo);
            }
        }
    };
    let stdout = salida.join().unwrap_or_default();
    let stderr = errores.join().unwrap_or_default();
    Ok(Terminado {
        codigo: estado.code(),
        stdout: String::from_utf8_lossy(&stdout).into_owned(),
        stderr: String::from_utf8_lossy(&stderr).into_owned(),
    })
}
