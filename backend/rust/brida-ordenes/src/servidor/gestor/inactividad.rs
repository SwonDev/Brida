//! La descarga por inactividad del gestor: las sesiones que cuenta el socket de `mcode`, el
//! temporizador que suelta el modelo cuando nadie lo usa y `parar_todo` al `SIGTERM`.
//!
//! El `threading.Timer` del original es aquí un hilo que espera en el `Condvar` del estado hasta
//! que vence o lo cancelan: cancelar sube la generación, y un hilo de otra generación sale sin hacer
//! nada.

use std::io::Read as _;
use std::os::unix::fs::PermissionsExt as _;
use std::os::unix::net::UnixListener;
use std::path::Path;
use std::sync::atomic::Ordering;
use std::sync::{Arc, MutexGuard};
use std::time::{Duration, Instant, SystemTime};

use serde_json::Value;

use super::{Gestor, segundos};
use crate::modelos_control::retencion::{self, ttl_valido};

/// `threading.TIMEOUT_MAX`: un plazo mayor hace fallar el hilo del `Timer` del original, así que
/// el servidor de Rust deriva al arrancar con una gracia así.
pub(in crate::servidor) const ESPERA_MAXIMA: f64 = 9_223_372_036.0;

/// `self.temporizador` y `self._vence`.
#[derive(Default)]
pub(super) struct Temporizador {
    /// Sube al cancelar o reprogramar: el hilo de una generación anterior ya no descarga.
    generacion: u64,
    /// `temporizador.is_alive()`: esperando o descargando, sin cancelar.
    vivo: bool,
    /// `_vence`: cuándo vence, en segundos desde la época.
    vence: f64,
}

impl Gestor {
    /// `sesion_abierta()`: una conexión más al socket de sesión, que cancela la descarga.
    pub(in crate::servidor) fn sesion_abierta(&self) {
        let _operacion = self.operar();
        let sesiones = {
            let mut estado = self.bloquear();
            estado.sesiones += 1;
            estado.sesiones
        };
        self.cancelar();
        self.log(&format!("sesión abierta ({sesiones} activas)"));
    }

    /// `sesion_cerrada()`: al cerrarse la última sesión programa la descarga con la gracia, o con
    /// el plazo que el usuario fijó para el modelo.
    pub(in crate::servidor) fn sesion_cerrada(self: &Arc<Self>) {
        let _operacion = self.operar();
        let sesiones = {
            let mut estado = self.bloquear();
            estado.sesiones = estado.sesiones.saturating_sub(1);
            estado.sesiones
        };
        self.log(&format!("sesión cerrada ({sesiones} activas)"));
        if sesiones > 0 {
            return;
        }
        self.cancelar();
        let Some(plazo) = self.plazo(self.gracia.segundos) else {
            let modelo = self.modelo().unwrap_or_else(|| "None".to_owned());
            self.log(&format!(
                "{modelo}: «mantener cargado» activo; no programo la descarga"
            ));
            return;
        };
        self.programar(plazo, ahora() + plazo);
    }

    /// `programar_descarga_si_sin_envoltorio()`, al acabar cada `POST`: la descarga de los clientes
    /// que no abren sesión. Nunca alarga un plazo en marcha. Si alguien está cargando un modelo, se programa cuando
    /// acabe, en otro hilo: esta petición ya está servida y su conexión puede traer otra. Uno solo vale por todas las que
    /// acaben mientras tanto.
    pub(in crate::servidor) fn programar_sin_envoltorio(self: &Arc<Self>) {
        if let Some(operacion) = self.operar_si_nadie() {
            self.programar_ya(&operacion);
            return;
        }
        if self.por_programar.swap(true, Ordering::SeqCst) {
            return;
        }
        let gestor = Arc::clone(self);
        let esperando = std::thread::Builder::new().spawn(move || {
            let operacion = gestor.operar();
            // Con el cerrojo ya tomado: la que acabe desde ahora necesita su propio aviso.
            gestor.por_programar.store(false, Ordering::SeqCst);
            gestor.programar_ya(&operacion);
        });
        if esperando.is_err() {
            // Sin hilo no se programa ahora: lo hará la siguiente petición.
            self.por_programar.store(false, Ordering::SeqCst);
        }
    }

    fn programar_ya(self: &Arc<Self>, _operacion: &MutexGuard<'_, ()>) {
        if self.ocupado() {
            return;
        }
        let Some(plazo) = self.plazo(self.gracia.sin_envoltorio) else {
            return;
        };
        let vence = ahora() + plazo;
        {
            let estado = self.bloquear();
            if estado.temporizador.vivo && estado.temporizador.vence <= vence {
                return;
            }
        }
        self.programar(plazo, vence);
    }

    /// `parar_todo()`, al `SIGTERM`: nada se descarga ya por inactividad y el backend se para.
    pub(in crate::servidor) fn parar_todo(&self) {
        self.bloquear().parando = true;
        let _operacion = self.operar();
        self.cancelar();
        self.parar_backend();
    }

    /// `temporizador.cancel()`. Quien llama tiene el cerrojo de operación.
    pub(in crate::servidor) fn cancelar(&self) {
        {
            let mut estado = self.bloquear();
            estado.temporizador.generacion += 1;
            estado.temporizador.vivo = false;
        }
        self.cambio.notify_all();
    }

    /// Si hay sesiones o se está parando.
    fn ocupado(&self) -> bool {
        let estado = self.bloquear();
        estado.sesiones > 0 || estado.parando
    }

    /// `_plazo(defecto)`: el plazo del modelo cargado según `retencion.json`; `None` con «mantener
    /// cargado». Lo que Python no leería como `serde_json` (el archivo cambió con el servidor ya en
    /// marcha) cuenta como vacío.
    fn plazo(&self, defecto: f64) -> Option<f64> {
        let modelo = self.modelo().unwrap_or_default();
        let datos = retencion::leer(&self.rutas).unwrap_or_default();
        // Una ficha que no es un objeto lanza en `retencion.de`, y el original usa el defecto.
        let Some(Value::Object(ficha)) = datos.get(&modelo) else {
            return Some(defecto);
        };
        if ficha.get("mantener") == Some(&Value::Bool(true)) {
            return None;
        }
        Some(ttl_valido(ficha).map_or(defecto, f64::from))
    }

    /// Un `threading.Timer(plazo, descargar_si_ocioso)` nuevo, que deja sin efecto el anterior.
    fn programar(self: &Arc<Self>, plazo: f64, vence: f64) {
        let generacion = {
            let mut estado = self.bloquear();
            let temporizador = &mut estado.temporizador;
            temporizador.generacion += 1;
            temporizador.vivo = true;
            temporizador.vence = vence;
            temporizador.generacion
        };
        self.cambio.notify_all();
        let limite = Duration::try_from_secs_f64(plazo)
            .ok()
            .and_then(|espera| Instant::now().checked_add(espera));
        let gestor = Arc::clone(self);
        std::thread::spawn(move || gestor.esperar_plazo(generacion, limite));
    }

    /// El hilo del temporizador: espera a `limite` (sin límite, para siempre) y descarga, salvo que
    /// lo cancelen antes.
    fn esperar_plazo(&self, generacion: u64, limite: Option<Instant>) {
        let mut estado = self.bloquear();
        loop {
            if estado.temporizador.generacion != generacion {
                return;
            }
            let Some(limite) = limite else {
                estado = self
                    .cambio
                    .wait(estado)
                    .unwrap_or_else(std::sync::PoisonError::into_inner);
                continue;
            };
            let espera = limite.saturating_duration_since(Instant::now());
            if espera.is_zero() {
                break;
            }
            estado = self
                .cambio
                .wait_timeout(estado, espera)
                .unwrap_or_else(std::sync::PoisonError::into_inner)
                .0;
        }
        drop(estado);
        self.descargar_si_ocioso();
        let mut estado = self.bloquear();
        if estado.temporizador.generacion == generacion {
            estado.temporizador.vivo = false;
        }
    }

    /// `descargar_si_ocioso()`: para el backend si nadie lo usa ni el usuario pidió mantenerlo.
    fn descargar_si_ocioso(&self) {
        let _operacion = self.operar();
        let en_vuelo = self.bloquear().en_vuelo;
        if self.ocupado() || en_vuelo > 0 || self.plazo(self.gracia.segundos).is_none() {
            return;
        }
        if self.backend_vivo() {
            self.log("sin sesiones ni actividad: descargo");
            self.parar_backend();
        }
    }
}

/// `servir_socket()`: el socket de sesión de `mcode` en `ruta`, que cuenta una sesión por conexión
/// hasta que se cierra. Escucha en otro hilo, así que se llama con el `SIGTERM` ya bloqueado.
pub(in crate::servidor) fn servir_sesiones(
    gestor: &Arc<Gestor>,
    ruta: &Path,
) -> std::io::Result<()> {
    match std::fs::remove_file(ruta) {
        Err(error) if error.kind() != std::io::ErrorKind::NotFound => return Err(error),
        _ => {}
    }
    let oyente = UnixListener::bind(ruta)?;
    std::fs::set_permissions(ruta, std::fs::Permissions::from_mode(0o600))?;
    let gestor = Arc::clone(gestor);
    std::thread::spawn(move || {
        for conexion in oyente.incoming() {
            let Ok(mut conexion) = conexion else {
                return;
            };
            gestor.sesion_abierta();
            let gestor = Arc::clone(&gestor);
            std::thread::spawn(move || {
                let mut trozo = [0; 64];
                while matches!(conexion.read(&mut trozo), Ok(leidos) if leidos > 0) {}
                gestor.sesion_cerrada();
            });
        }
    });
    Ok(())
}

/// `time.time()`.
fn ahora() -> f64 {
    segundos(SystemTime::now())
}
