//! Abre un programa en el terminal de quien lo pide, sin los permisos de macOS de Brida y sin heredar nada más.

use std::ffi::{CString, c_char, c_int};
use std::io;
use std::os::unix::ffi::OsStrExt as _;
use std::path::Path;
use std::ptr;

/// Señales que el cuidador trata a su manera y el programa tiene que recibir como siempre.
const DE_FABRICA: [c_int; 8] = [
    libc::SIGHUP,
    libc::SIGINT,
    libc::SIGQUIT,
    libc::SIGTERM,
    libc::SIGPIPE,
    libc::SIGTSTP,
    libc::SIGTTIN,
    libc::SIGTTOU,
];

unsafe extern "C" {
    /// macOS atribuye los permisos de una app a todo lo que lanza; con esto, el programa responde por sí mismo.
    fn responsibility_spawnattrs_setdisclaim(
        atributos: *mut libc::posix_spawnattr_t,
        renuncia: c_int,
    ) -> c_int;
    fn posix_spawn_file_actions_addinherit_np(
        acciones: *mut libc::posix_spawn_file_actions_t,
        descriptor: c_int,
    ) -> c_int;
    fn posix_spawn_file_actions_addchdir_np(
        acciones: *mut libc::posix_spawn_file_actions_t,
        carpeta: *const c_char,
    ) -> c_int;
}

/// Atributos de `posix_spawn`, que se liberan solos.
struct Atributos(libc::posix_spawnattr_t);

impl Drop for Atributos {
    fn drop(&mut self) {
        // SAFETY: se inició en `Atributos::nuevos` y no se usa después.
        unsafe { libc::posix_spawnattr_destroy(&raw mut self.0) };
    }
}

/// Acciones de `posix_spawn`, que se liberan solas.
struct Acciones(libc::posix_spawn_file_actions_t);

impl Drop for Acciones {
    fn drop(&mut self) {
        // SAFETY: se iniciaron en `Acciones::nuevas` y no se usan después.
        unsafe { libc::posix_spawn_file_actions_destroy(&raw mut self.0) };
    }
}

/// Lo que cede el programa, y todo lo que lance, a lo que haga la persona en su Mac (`nice`).
const CEDE: c_int = 10;

/// Lanza `orden`, con su primera palabra como ruta absoluta, en `carpeta` y con ese `entorno` y ningún otro. Hereda la entrada,
/// la salida y los errores, y sigue en el grupo de quien lo lanza: el terminal es el mismo y ⌃C le llega.
///
/// # Errors
///
/// La causa del sistema si no se puede preparar o lanzar.
pub(crate) fn lanzar(
    orden: &[String],
    entorno: &[(String, String)],
    carpeta: &Path,
) -> io::Result<libc::pid_t> {
    let argumentos = cadenas(orden.iter().cloned())?;
    let variables = cadenas(entorno.iter().map(|(n, v)| format!("{n}={v}")))?;
    let carpeta = CString::new(carpeta.as_os_str().as_bytes())?;
    let programa = argumentos
        .first()
        .ok_or_else(|| io::Error::from(io::ErrorKind::InvalidInput))?;

    let atributos = atributos()?;
    let acciones = acciones(&carpeta)?;
    let mut pid = 0;
    let (argv, envp) = (punteros(&argumentos), punteros(&variables));
    // SAFETY: las cadenas y las dos listas, acabadas en nulo, viven hasta que vuelve la llamada, y los atributos y las
    // acciones están iniciados.
    comprobar(unsafe {
        libc::posix_spawn(
            &raw mut pid,
            programa.as_ptr(),
            &raw const acciones.0,
            &raw const atributos.0,
            argv.as_ptr(),
            envp.as_ptr(),
        )
    })?;
    if let Ok(suyo) = libc::id_t::try_from(pid) {
        // Si no se puede, va con la prioridad de siempre.
        // SAFETY: no toma punteros.
        unsafe { libc::setpriority(libc::PRIO_PROCESS, suyo, CEDE) };
    }
    Ok(pid)
}

fn atributos() -> io::Result<Atributos> {
    let mut crudos: libc::posix_spawnattr_t = ptr::null_mut();
    // SAFETY: `crudos` es un hueco válido para el valor que crea la función.
    comprobar(unsafe { libc::posix_spawnattr_init(&raw mut crudos) })?;
    let mut atributos = Atributos(crudos);
    // SAFETY: `sigset_t` es un entero: en ceros es válido, y `sigemptyset` lo deja vacío.
    let (mut fabrica, mut ninguna): (libc::sigset_t, libc::sigset_t) =
        unsafe { std::mem::zeroed() };
    // SAFETY: es un conjunto propio y vivo.
    unsafe { libc::sigemptyset(&raw mut fabrica) };
    // SAFETY: es un conjunto propio y vivo.
    unsafe { libc::sigemptyset(&raw mut ninguna) };
    for senal in DE_FABRICA {
        // SAFETY: el conjunto está iniciado y la señal existe.
        unsafe { libc::sigaddset(&raw mut fabrica, senal) };
    }
    // Sin `CLOEXEC_DEFAULT` el programa heredaría los cerrojos y el puerto del paso.
    let opciones = libc::POSIX_SPAWN_CLOEXEC_DEFAULT
        | libc::POSIX_SPAWN_SETSIGDEF
        | libc::POSIX_SPAWN_SETSIGMASK;
    let opciones = libc::c_short::try_from(opciones).map_err(io::Error::other)?;
    // SAFETY: los atributos están iniciados.
    comprobar(unsafe { libc::posix_spawnattr_setflags(&raw mut atributos.0, opciones) })?;
    // SAFETY: los atributos y el conjunto están iniciados.
    comprobar(unsafe {
        libc::posix_spawnattr_setsigdefault(&raw mut atributos.0, &raw const fabrica)
    })?;
    // SAFETY: los atributos y el conjunto están iniciados.
    comprobar(unsafe {
        libc::posix_spawnattr_setsigmask(&raw mut atributos.0, &raw const ninguna)
    })?;
    // SAFETY: los atributos están iniciados.
    comprobar(unsafe { responsibility_spawnattrs_setdisclaim(&raw mut atributos.0, 1) })?;
    Ok(atributos)
}

fn acciones(carpeta: &CString) -> io::Result<Acciones> {
    let mut crudas: libc::posix_spawn_file_actions_t = ptr::null_mut();
    // SAFETY: `crudas` es un hueco válido para el valor que crea la función.
    comprobar(unsafe { libc::posix_spawn_file_actions_init(&raw mut crudas) })?;
    let mut acciones = Acciones(crudas);
    for descriptor in 0..=2 {
        // SAFETY: las acciones están iniciadas.
        comprobar(unsafe {
            posix_spawn_file_actions_addinherit_np(&raw mut acciones.0, descriptor)
        })?;
    }
    // SAFETY: las acciones están iniciadas y la función copia la ruta.
    comprobar(unsafe {
        posix_spawn_file_actions_addchdir_np(&raw mut acciones.0, carpeta.as_ptr())
    })?;
    Ok(acciones)
}

/// Espera a que acabe `pid` y devuelve su código, o 128 más la señal que lo cerró, como hace un terminal.
pub(crate) fn esperar(pid: libc::pid_t) -> io::Result<u8> {
    let mut estado = 0;
    loop {
        // SAFETY: `estado` es un entero propio, y `pid`, un hijo que aún no se ha recogido.
        if unsafe { libc::waitpid(pid, &raw mut estado, 0) } == pid {
            break;
        }
        let causa = io::Error::last_os_error();
        if causa.kind() != io::ErrorKind::Interrupted {
            return Err(causa);
        }
    }
    let codigo = if libc::WIFSIGNALED(estado) {
        128 + libc::WTERMSIG(estado)
    } else {
        libc::WEXITSTATUS(estado)
    };
    Ok(u8::try_from(codigo).unwrap_or(1))
}

fn cadenas(textos: impl Iterator<Item = String>) -> io::Result<Vec<CString>> {
    textos
        .map(|t| CString::new(t).map_err(io::Error::from))
        .collect()
}

/// La lista que espera C: un puntero por cadena y un nulo al final.
fn punteros(cadenas: &[CString]) -> Vec<*mut c_char> {
    cadenas
        .iter()
        .map(|c| c.as_ptr().cast_mut())
        .chain([ptr::null_mut()])
        .collect()
}

/// `posix_spawn` y los suyos devuelven el error en vez de dejarlo en `errno`.
fn comprobar(codigo: c_int) -> io::Result<()> {
    if codigo == 0 {
        Ok(())
    } else {
        Err(io::Error::from_raw_os_error(codigo))
    }
}
