//! El gestor de modelos de OMP en marcha antes de abrir uno. La configuración de OMP de la persona no se toca: de eso se ocupa
//! `base preparar omp`, que es para el suyo.

use std::os::unix::process::CommandExt as _;
use std::path::Path;
use std::process::{Command, Stdio};
use std::thread;
use std::time::{Duration, Instant};

use brida_nucleo::motores::catalogo::orden_propia;
use brida_nucleo::{RutasBrida, puertos_gestores};

use crate::http_local;

const INSTANCIA: &str = "omp";
/// Lo que tarda en abrir su puerto, con margen.
const ESPERA: Duration = Duration::from_secs(8);

/// Lo pone en marcha si no contesta y espera a que lo haga. Queda abierto, como el que abre la app: sin ningún modelo ocupa poco.
#[must_use]
pub fn asegurar_gestor_de_omp(rutas: &RutasBrida) -> bool {
    if responde(rutas) {
        return true;
    }
    let abierto = Command::new(orden_propia(rutas, "mcode-servidor"))
        .args(["--instancia", INSTANCIA])
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .process_group(0)
        .spawn();
    if abierto.is_err() {
        return false;
    }
    let limite = Instant::now() + ESPERA;
    while Instant::now() < limite {
        thread::sleep(Duration::from_millis(200));
        // El puerto se lee cada vez: si otro programa tiene el suyo, se muda.
        if responde(rutas) {
            return true;
        }
    }
    false
}

fn responde(rutas: &RutasBrida) -> bool {
    let puerto = puertos_gestores::puerto(Path::new(rutas.home()), INSTANCIA);
    http_local::responde_200(puerto, "/health", Duration::from_secs(2))
}
