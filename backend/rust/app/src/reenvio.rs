//! Las señales de parada que recibe la puerta llegan al original derivado.
//!
//! La puerta espera al original como hijo para anotar su código en el diario de derivaciones. Sin
//! esto, un `SIGTERM` de launchd mataría la puerta y dejaría huérfano al original (y al motor que
//! este hubiera arrancado). `SIGTERM` y `SIGHUP` se bloquean antes de lanzar el hijo, que las
//! desbloquea antes del `exec` (`std::process` no limpia la máscara heredada), y un hilo con
//! `sigwait` se las reenvía.
//! `SIGINT` y `SIGQUIT` no se reenvían: el terminal ya los manda a todo el grupo.
//!
//! Si el original muere por una señal, la puerta, después de anotar el diario, muere por esa misma
//! señal: quien la lanzó ve lo mismo que si hubiera lanzado el original.

/// Las señales que se reenvían.
const REENVIADAS: [libc::c_int; 2] = [libc::SIGTERM, libc::SIGHUP];

/// Un conjunto de señales: en macOS, `sigset_t` es una máscara de bits y 0 es el vacío.
fn conjunto(senales: &[libc::c_int]) -> libc::sigset_t {
    let mut conjunto: libc::sigset_t = 0;
    for senal in senales {
        // SAFETY: `conjunto` es un `sigset_t` válido y `senal` una señal del sistema.
        unsafe {
            libc::sigaddset(&raw mut conjunto, *senal);
        }
    }
    conjunto
}

/// Bloquea las señales reenviadas en este hilo y en los que se creen después.
pub(crate) fn bloquear() {
    let senales = conjunto(&REENVIADAS);
    // SAFETY: `senales` es un conjunto válido y no se pide la máscara anterior.
    unsafe {
        libc::pthread_sigmask(libc::SIG_BLOCK, &raw const senales, std::ptr::null_mut());
    }
}

/// Hace que el hijo nazca sin las señales reenviadas bloqueadas: `std::process` no siempre le limpia
/// la máscara que hereda de la puerta.
pub(crate) fn desbloquear_en_el_hijo(orden: &mut std::process::Command) {
    use std::os::unix::process::CommandExt as _;
    let senales = conjunto(&REENVIADAS);
    let desbloquear = move || {
        // SAFETY: `pthread_sigmask` es async-signal-safe y `senales` vive en el cierre.
        unsafe {
            libc::pthread_sigmask(libc::SIG_UNBLOCK, &raw const senales, std::ptr::null_mut());
        }
        Ok(())
    };
    // SAFETY: el cierre solo llama a `pthread_sigmask`, que es async-signal-safe tras el `fork`.
    unsafe {
        orden.pre_exec(desbloquear);
    }
}

/// Reenvía al proceso `pid` cada señal bloqueada que llegue, mientras viva la puerta.
pub(crate) fn reenviar(pid: u32) {
    let Ok(pid) = libc::pid_t::try_from(pid) else {
        return;
    };
    let senales = conjunto(&REENVIADAS);
    std::thread::spawn(move || {
        loop {
            let mut senal: libc::c_int = 0;
            // SAFETY: `senales` y `senal` son válidos durante la llamada.
            if unsafe { libc::sigwait(&raw const senales, &raw mut senal) } != 0 {
                return;
            }
            // SAFETY: `kill` no tiene precondiciones de memoria.
            unsafe {
                libc::kill(pid, senal);
            }
        }
    });
}

/// Termina la puerta con `senal`, como murió el original.
pub(crate) fn morir_por(senal: libc::c_int) {
    // SAFETY: restaurar el comportamiento por defecto de una señal no toca memoria.
    unsafe {
        libc::signal(senal, libc::SIG_DFL);
    }
    let sola = conjunto(&[senal]);
    // SAFETY: `sola` es un conjunto válido y no se pide la máscara anterior.
    unsafe {
        libc::pthread_sigmask(libc::SIG_UNBLOCK, &raw const sola, std::ptr::null_mut());
    }
    // SAFETY: `raise` no tiene precondiciones de memoria.
    unsafe {
        libc::raise(senal);
    }
}
