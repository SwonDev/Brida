//! Clonar, medir y borrar carpetas.

use std::ffi::CString;
use std::fs;
use std::io;
use std::os::fd::AsRawFd as _;
use std::os::unix::ffi::OsStrExt as _;
use std::os::unix::fs::{MetadataExt as _, OpenOptionsExt as _, PermissionsExt as _};
use std::path::{Path, PathBuf};

use crate::fallo::{EnDisco as _, Fallo, Hecho};

/// Lo que tiene que quedar libre después de crear una copia, que además va a crecer.
pub(crate) const MARGEN: u64 = 5 << 30;
/// Lo que tiene que quedar al llevar cambios: son archivos que ya existen y no se puede dejar a nadie sin ellos.
pub(crate) const MARGEN_AL_LLEVAR: u64 = 256 << 20;

/// De `sys/clonefile.h`; `libc` no las trae.
const CLONE_NOFOLLOW: u32 = 0x0001;
const CLONE_NOOWNERCOPY: u32 = 0x0002;

/// Clona `origen` en `destino`, que no existe, sin ocupar más: APFS comparte los datos hasta que uno de los dos cambia.
/// En un disco que no sabe hacerlo, copia. Los enlaces se copian como enlaces, no lo que señalan.
pub(crate) fn clonar(origen: &Path, destino: &Path) -> io::Result<()> {
    match clonefile(origen, destino) {
        Err(causa) if matches!(causa.raw_os_error(), Some(libc::ENOTSUP | libc::EXDEV)) => {
            copiar(origen, destino)
        }
        otro => otro,
    }
}

/// Clona `raiz/ruta` sin pasar por ningún enlace, tampoco por uno que se ponga mientras tanto: la carpeta puede ser la de un agente
/// que sigue abierto, y un enlace suyo traería a la copia lo que él quisiera de la persona. Donde el disco no sabe clonar, falla:
/// copiar archivo a archivo no se puede hacer sin ese hueco.
pub(crate) fn clonar_de(raiz: &Path, ruta: &str, destino: &Path) -> io::Result<()> {
    let origen = raiz.join(ruta);
    let (Some(padre), Some(nombre)) = (origen.parent(), origen.file_name()) else {
        return Err(io::Error::from(io::ErrorKind::InvalidInput));
    };
    let carpeta = fs::OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_DIRECTORY | libc::O_NOFOLLOW_ANY)
        .open(padre)?;
    let (nombre, hasta) = (cadena(Path::new(nombre))?, cadena(destino)?);
    // SAFETY: el descriptor está abierto y las dos rutas son cadenas C vivas durante la llamada.
    let codigo = unsafe {
        libc::clonefileat(
            carpeta.as_raw_fd(),
            nombre.as_ptr(),
            libc::AT_FDCWD,
            hasta.as_ptr(),
            CLONE_NOFOLLOW | CLONE_NOOWNERCOPY,
        )
    };
    contesta(codigo)
}

fn cadena(ruta: &Path) -> io::Result<CString> {
    Ok(CString::new(ruta.as_os_str().as_bytes())?)
}

/// Lo que contestó una llamada al sistema.
fn contesta(codigo: libc::c_int) -> io::Result<()> {
    if codigo == 0 {
        Ok(())
    } else {
        Err(io::Error::last_os_error())
    }
}

fn clonefile(origen: &Path, destino: &Path) -> io::Result<()> {
    let (origen, destino) = (cadena(origen)?, cadena(destino)?);
    // SAFETY: las dos rutas son cadenas C vivas durante la llamada.
    let codigo = unsafe {
        libc::clonefile(
            origen.as_ptr(),
            destino.as_ptr(),
            CLONE_NOFOLLOW | CLONE_NOOWNERCOPY,
        )
    };
    contesta(codigo)
}

fn renombrar(de: &Path, a: &Path, como: libc::c_uint) -> io::Result<()> {
    let (de, a) = (cadena(de)?, cadena(a)?);
    // SAFETY: las dos rutas son cadenas C vivas durante la llamada.
    contesta(unsafe { libc::renamex_np(de.as_ptr(), a.as_ptr(), como) })
}

/// Si el disco no sabe hacer lo que se le pide.
fn no_sabe(causa: &io::Error) -> bool {
    matches!(causa.raw_os_error(), Some(libc::ENOTSUP | libc::EINVAL))
}

/// Cambia de nombre `de` sin pisar lo que haya en `a`: si hay algo, falla con `AlreadyExists`.
pub(crate) fn mover_sin_pisar(de: &Path, a: &Path) -> io::Result<()> {
    match renombrar(de, a, libc::RENAME_EXCL) {
        Err(causa) if no_sabe(&causa) => {
            if fs::symlink_metadata(a).is_ok() {
                return Err(io::ErrorKind::AlreadyExists.into());
            }
            fs::rename(de, a)
        }
        otro => otro,
    }
}

/// Intercambia dos archivos de una vez: nunca falta ninguno de los dos. `false` si ese disco no sabe hacerlo.
pub(crate) fn intercambiar(uno: &Path, otro: &Path) -> io::Result<bool> {
    match renombrar(uno, otro, libc::RENAME_SWAP) {
        Ok(()) => Ok(true),
        Err(causa) if no_sabe(&causa) => Ok(false),
        Err(causa) => Err(causa),
    }
}

/// Cómo está un archivo sin leerlo. Si cambia, alguien ha escrito en él o ha puesto otro.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) struct Firma {
    archivo: (u64, u64),
    modo: u32,
    tamano: u64,
    cambiado: (i64, i64),
}

pub(crate) fn firma(ruta: &Path) -> Option<Firma> {
    let datos = fs::symlink_metadata(ruta).ok()?;
    Some(Firma {
        archivo: (datos.dev(), datos.ino()),
        modo: datos.mode(),
        tamano: datos.len(),
        cambiado: (datos.mtime(), datos.mtime_nsec()),
    })
}

fn copyfile(de: &Path, a: &Path, que: libc::copyfile_flags_t) -> io::Result<()> {
    let (de, a) = (cadena(de)?, cadena(a)?);
    // SAFETY: las dos rutas son cadenas C vivas y se admite que no haya un estado.
    contesta(unsafe { libc::copyfile(de.as_ptr(), a.as_ptr(), std::ptr::null_mut(), que) })
}

/// Le pone a `nuevo` las etiquetas y los comentarios del Finder de `viejo`, que git no guarda.
pub(crate) fn conservar_etiquetas(viejo: &Path, nuevo: &Path) {
    // Hay discos que no los admiten. Mejor el archivo sin ellos que sin poner.
    let _ = copyfile(viejo, nuevo, libc::COPYFILE_XATTR);
}

/// Le pone a `nuevo` los permisos por persona de `viejo`. Va lo último: pueden prohibir cambiarlo de sitio o borrarlo.
pub(crate) fn conservar_permisos_por_persona(viejo: &Path, nuevo: &Path) {
    let _ = copyfile(viejo, nuevo, libc::COPYFILE_ACL);
}

/// Que lo escrito esté en el disco antes de ponerlo en el sitio de otro: si se va la luz, no puede quedar vacío.
pub(crate) fn asegurar(ruta: &Path) -> io::Result<()> {
    use std::os::fd::AsRawFd as _;
    if fs::symlink_metadata(ruta)?.is_symlink() {
        return Ok(());
    }
    let archivo = fs::File::open(ruta)?;
    // SAFETY: el descriptor es de `archivo`, que sigue abierto.
    contesta(unsafe { libc::fsync(archivo.as_raw_fd()) })
}

/// Si se puede cambiar lo que hay en `ruta`, o crearlo. Se pregunta a la primera carpeta que exista. No escribe.
pub(crate) fn se_puede_cambiar(ruta: &Path) -> bool {
    use std::os::macos::fs::MetadataExt as _;
    const BLOQUEADO: u32 =
        libc::UF_IMMUTABLE | libc::SF_IMMUTABLE | libc::UF_APPEND | libc::SF_APPEND;
    if fs::symlink_metadata(ruta).is_ok_and(|d| d.st_flags() & BLOQUEADO != 0) {
        return false;
    }
    ruta.ancestors()
        .skip(1)
        .find(|c| fs::symlink_metadata(c).is_ok_and(|d| d.is_dir()))
        .and_then(|carpeta| cadena(carpeta).ok())
        // SAFETY: la ruta es una cadena C viva durante la llamada.
        .is_some_and(|c| unsafe { libc::access(c.as_ptr(), libc::W_OK | libc::X_OK) } == 0)
}

fn copiar(origen: &Path, destino: &Path) -> io::Result<()> {
    let tipo = fs::symlink_metadata(origen)?.file_type();
    if tipo.is_file() || tipo.is_symlink() {
        // Ni sigue un enlace que haya en `destino` ni pisa lo que hubiera.
        return copyfile(
            origen,
            destino,
            libc::COPYFILE_METADATA
                | libc::COPYFILE_DATA
                | libc::COPYFILE_EXCL
                | libc::COPYFILE_NOFOLLOW,
        );
    }
    if !tipo.is_dir() {
        // Una tubería o un socket no se puede copiar ni hace falta.
        return Ok(());
    }
    fs::create_dir(destino)?;
    for entrada in fs::read_dir(origen)? {
        let entrada = entrada?;
        copiar(&entrada.path(), &destino.join(entrada.file_name()))?;
    }
    Ok(())
}

/// Lee un archivo que puede haber puesto cualquiera: solo si es un archivo normal, sin seguir un enlace ni quedarse
/// esperando en una tubería.
pub(crate) fn leer_normal(ruta: &Path) -> Option<Vec<u8>> {
    use std::io::Read as _;
    use std::os::unix::fs::OpenOptionsExt as _;
    let mut archivo = fs::File::options()
        .read(true)
        .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK)
        .open(ruta)
        .ok()?;
    if !archivo.metadata().ok()?.is_file() {
        return None;
    }
    let mut bytes = Vec::new();
    archivo.read_to_end(&mut bytes).ok()?;
    Some(bytes)
}

/// Si las carpetas que llevan a `ruta` desde `raiz`, las que ya existan, son carpetas de verdad y no enlaces.
pub(crate) fn sin_enlaces(raiz: &Path, ruta: &str) -> bool {
    let mut hasta = raiz.to_path_buf();
    let partes: Vec<&str> = ruta.split('/').collect();
    let carpetas = partes.len().saturating_sub(1);
    partes.iter().take(carpetas).all(|parte| {
        hasta.push(parte);
        fs::symlink_metadata(&hasta).map_or(true, |d| d.is_dir())
    })
}

/// Si las dos rutas están en el mismo disco: solo ahí se puede clonar.
pub(crate) fn mismo_disco(una: &Path, otra: &Path) -> bool {
    match (fs::metadata(una), fs::metadata(otra)) {
        (Ok(una), Ok(otra)) => una.dev() == otra.dev(),
        _ => false,
    }
}

/// Falla si al escribir `bytes` en el disco de `ruta` quedaría menos de `margen`.
pub(crate) fn que_quepa(ruta: &Path, bytes: u64, margen: u64) -> Hecho<()> {
    let libre = libre(ruta).en_disco("al mirar el disco", ruta)?;
    if libre < bytes.saturating_add(margen) {
        return Err(Fallo::nuevo("sin_sitio")
            .en(ruta)
            .con("necesita", bytes.saturating_add(margen))
            .con("libre", libre));
    }
    Ok(())
}

fn libre(ruta: &Path) -> io::Result<u64> {
    let datos = volumen(ruta)?;
    Ok(datos.f_bavail.saturating_mul(u64::from(datos.f_bsize)))
}

/// Si el disco de `ruta` se inventa los permisos: dice que todo se puede ejecutar, y no guarda lo que se le pida.
pub(crate) fn sin_permisos(ruta: &Path) -> bool {
    volumen(ruta).is_ok_and(|datos| {
        let tipo: Vec<u8> = datos
            .f_fstypename
            .iter()
            .map(|c| c.to_ne_bytes()[0])
            .take_while(|&b| b != 0)
            .collect();
        matches!(tipo.as_slice(), b"exfat" | b"msdos" | b"smbfs")
    })
}

fn volumen(ruta: &Path) -> io::Result<libc::statfs> {
    let ruta = cadena(ruta)?;
    let mut datos = std::mem::MaybeUninit::<libc::statfs>::uninit();
    // SAFETY: `ruta` es una cadena C viva y `datos` tiene sitio para la respuesta.
    contesta(unsafe { libc::statfs(ruta.as_ptr(), datos.as_mut_ptr()) })?;
    // SAFETY: `statfs` ha contestado bien, así que lo ha rellenado entero.
    Ok(unsafe { datos.assume_init() })
}

/// Lo que ocupa una carpeta en el disco. Lo que no se puede leer no cuenta.
pub(crate) fn ocupa(ruta: &Path) -> u64 {
    let Ok(datos) = fs::symlink_metadata(ruta) else {
        return 0;
    };
    let propio = datos.blocks().saturating_mul(512);
    if !datos.is_dir() {
        // Con más de un nombre, los datos son también de la persona.
        return if datos.nlink() > 1 { 0 } else { propio };
    }
    fs::read_dir(ruta).map_or(propio, |entradas| {
        entradas
            .flatten()
            .fold(propio, |suma, e| suma.saturating_add(ocupa(&e.path())))
    })
}

/// La ruta sin enlaces, aunque su final todavía no exista.
pub(crate) fn de_verdad(ruta: &Path) -> PathBuf {
    for existe in ruta.ancestors() {
        if let (Ok(real), Ok(falta)) = (fs::canonicalize(existe), ruta.strip_prefix(existe)) {
            return real.join(falta);
        }
    }
    ruta.to_path_buf()
}

/// Borra una carpeta entera aunque quien la escribió le quitara los permisos. No sigue enlaces.
pub(crate) fn borrar(ruta: &Path) -> Hecho<()> {
    if fs::symlink_metadata(ruta).is_err() {
        return Ok(());
    }
    if fs::remove_dir_all(ruta).is_ok() {
        return Ok(());
    }
    abrir_permisos(ruta);
    match fs::remove_dir_all(ruta) {
        Err(causa) if causa.kind() == io::ErrorKind::NotFound => Ok(()),
        otro => otro.en_disco("al borrar", ruta),
    }
}

fn abrir_permisos(ruta: &Path) {
    let Ok(datos) = fs::symlink_metadata(ruta) else {
        return;
    };
    if let Ok(cadena) = cadena(ruta) {
        // SAFETY: `cadena` es una cadena C viva. Quita la marca de «bloqueado», que impide borrar.
        unsafe {
            libc::lchflags(cadena.as_ptr(), 0);
        }
    }
    if datos.is_dir() {
        let _ = fs::set_permissions(ruta, fs::Permissions::from_mode(0o700));
        for entrada in fs::read_dir(ruta).into_iter().flatten().flatten() {
            abrir_permisos(&entrada.path());
        }
    }
}

#[cfg(test)]
mod pruebas {
    use super::*;

    /// El agente puede cambiar una carpeta suya por un enlace justo cuando se clona.
    #[test]
    fn clonar_no_pasa_por_un_enlace_que_lleve_fuera() {
        let base = std::env::temp_dir()
            .canonicalize()
            .expect("temporales")
            .join(format!("brida-clonar-{}", std::process::id()));
        let (dentro, fuera) = (base.join("dentro"), base.join("fuera"));
        fs::create_dir_all(fuera.join("node_modules")).expect("carpetas");
        fs::write(fuera.join("node_modules/a"), "de la persona").expect("archivo");
        fs::create_dir_all(dentro.join("app/node_modules")).expect("carpetas");
        std::os::unix::fs::symlink(&fuera, dentro.join("lib")).expect("enlace");
        let bien = clonar_de(&dentro, "app/node_modules", &base.join("una"));
        let mal = clonar_de(&dentro, "lib/node_modules", &base.join("otra"));
        let hay = base.join("otra").exists();
        fs::remove_dir_all(&base).expect("se quita");
        assert!(bien.is_ok(), "{bien:?}");
        assert!(mal.is_err() && !hay, "{mal:?}");
    }
}
