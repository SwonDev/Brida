//! Los vigías del cliente: cada segundo miran, sin leer, si cerró su conexión (`select` y
//! `recv(1, MSG_PEEK)` del original).

use std::net::TcpStream;
use std::os::fd::AsRawFd as _;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc::{self, RecvTimeoutError};
use std::time::Duration;

use crate::servidor::turno::Turno;

/// Cada cuánto mira el vigía.
pub(super) const VUELTA: Duration = Duration::from_secs(1);

/// `_esperar_turno(turno, abandonado)`: espera su sitio mientras un vigía mira cada segundo que
/// el cliente siga conectado.
pub(in crate::servidor) fn esperar_turno(
    turno: &mut Turno<'_>,
    cliente: &TcpStream,
    abandonado: &AtomicBool,
) -> bool {
    std::thread::scope(|hilos| {
        let (hecho, fin) = mpsc::channel::<()>();
        hilos.spawn(move || {
            while fin.recv_timeout(VUELTA) == Err(RecvTimeoutError::Timeout) {
                if se_fue(cliente) {
                    abandonado.store(true, Ordering::SeqCst);
                    return;
                }
            }
        });
        let admitido = turno.esperar(abandonado);
        drop(hecho);
        admitido
    })
}

/// Si el cliente se fue: su conexión se lee sin bloquear y da el final (o un error).
pub(super) fn se_fue(cliente: &TcpStream) -> bool {
    let mut sondeo = libc::pollfd {
        fd: cliente.as_raw_fd(),
        events: libc::POLLIN,
        revents: 0,
    };
    // SAFETY: un solo `pollfd` válido y propio, sin esperar.
    let listos = unsafe { libc::poll(&raw mut sondeo, 1, 0) };
    if listos < 0 {
        return true;
    }
    if listos == 0 {
        return false;
    }
    let mut byte = [0; 1];
    !matches!(cliente.peek(&mut byte), Ok(leidos) if leidos > 0)
}
