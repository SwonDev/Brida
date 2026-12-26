//! Los procesos de una sesión, para acabar con los que no hacen caso.

use std::{
    collections::HashSet,
    io,
    os::{fd::AsRawFd, unix::net::UnixStream},
    thread,
    time::{Duration, Instant},
};

use libc::pid_t;

/// Lo que se espera a que desaparezca lo que ya se ha matado: solo tarda si está dentro de una llamada al sistema.
const PLAZO_FINAL: Duration = Duration::from_secs(5);

/// Quién escucha al otro lado. Lo dice macOS, así que vale también con la sesión parada.
pub(crate) fn del_otro_lado(conexion: &UnixStream) -> io::Result<pid_t> {
    let mut pid: pid_t = 0;
    let mut largo = size_of::<pid_t>() as libc::socklen_t;
    // SAFETY: el descriptor está abierto y `pid` tiene el tamaño que se dice.
    let codigo = unsafe {
        libc::getsockopt(
            conexion.as_raw_fd(),
            libc::SOL_LOCAL,
            libc::LOCAL_PEERPID,
            (&raw mut pid).cast(),
            &raw mut largo,
        )
    };
    match (codigo, pid) {
        (0, 2..) => Ok(pid),
        (0, _) => Err(io::ErrorKind::NotFound.into()),
        _ => Err(io::Error::last_os_error()),
    }
}

pub(crate) fn mandar(pid: pid_t, senal: libc::c_int) -> bool {
    // SAFETY: `kill` no toca memoria. Con 0 o un número negativo iría a un grupo entero.
    pid > 1 && unsafe { libc::kill(pid, senal) } == 0
}

/// Espera a que ya no exista, y dice si se ha ido.
pub(crate) fn se_va(pid: pid_t, plazo: Duration) -> bool {
    let desde = Instant::now();
    while mandar(pid, 0) {
        if desde.elapsed() > plazo {
            return false;
        }
        thread::sleep(Duration::from_millis(10));
    }
    true
}

fn hijos(de: pid_t) -> Vec<pid_t> {
    let mut pids = vec![0; 1024];
    let largo = libc::c_int::try_from(size_of_val(pids.as_slice())).unwrap_or(0);
    // SAFETY: `pids` tiene los bytes que se dicen.
    let cuantos = unsafe { libc::proc_listchildpids(de, pids.as_mut_ptr().cast(), largo) };
    pids.truncate(usize::try_from(cuantos).unwrap_or(0));
    pids.retain(|p| *p > 1);
    pids
}

/// Mata la sesión y todo lo que cuelga de ella. Primero lo para, de arriba abajo, hasta que no aparece nadie nuevo: matando al padre
/// antes de mirar, sus hijos dejarían de ser suyos y seguirían trabajando.
pub(crate) fn acabar_con_todo(sesion: pid_t) -> io::Result<()> {
    let mut todos = vec![sesion];
    let mut vistos = HashSet::from([sesion]);
    loop {
        for pid in &todos {
            mandar(*pid, libc::SIGSTOP);
        }
        let nuevos: Vec<pid_t> = todos
            .iter()
            .flat_map(|p| hijos(*p))
            .filter(|p| vistos.insert(*p))
            .collect();
        if nuevos.is_empty() {
            break;
        }
        todos.extend(nuevos);
    }
    for pid in &todos {
        mandar(*pid, libc::SIGKILL);
    }
    if todos.iter().all(|p| se_va(*p, PLAZO_FINAL)) {
        Ok(())
    } else {
        Err(io::ErrorKind::TimedOut.into())
    }
}
