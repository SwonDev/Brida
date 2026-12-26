//! La carpeta de las sesiones: un socket por cada una, solo para esta cuenta.

use std::{
    fs,
    io::{self, Read, Write},
    os::unix::{
        fs::{DirBuilderExt, MetadataExt, PermissionsExt},
        net::{UnixListener, UnixStream},
    },
    path::{Path, PathBuf},
};

use brida_terminal_protocolo::{
    self as protocolo, Aviso, Informe, PLAZO, Peticion, VERSION, conectar, presentarse,
};
use serde_json::{Value, json};

use crate::{
    procesos,
    vida::{DESPEDIDA, RONDA},
};

/// Otros podrían entrar en la carpeta de las sesiones.
#[derive(Debug)]
pub(crate) struct CarpetaAjena;

impl std::fmt::Display for CarpetaAjena {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("la carpeta de las sesiones no es solo de esta cuenta")
    }
}

impl std::error::Error for CarpetaAjena {}

/// Una carpeta que otro hubiera puesto antes, o un enlace a otra parte, dejaría los sockets a su alcance: no se arregla, se rechaza.
fn solo_mia(carpeta: &Path) -> io::Result<()> {
    let datos = fs::symlink_metadata(carpeta)?;
    // SAFETY: `getuid` no tiene condiciones.
    let yo = unsafe { libc::getuid() };
    if datos.is_dir() && datos.uid() == yo && datos.mode() & 0o077 == 0 {
        return Ok(());
    }
    Err(io::Error::new(
        io::ErrorKind::PermissionDenied,
        CarpetaAjena,
    ))
}

/// El archivo que una sesión tiene cogido mientras vive, con su número de proceso dentro. Una sesión parada deja de aceptar
/// conexiones, y con la cola llena macOS contesta lo mismo que si no hubiera nadie: sin esto se abriría otra con su nombre.
fn testigo(socket: &Path) -> PathBuf {
    socket.with_extension("viva")
}

/// La sesión que tiene cogido ese nombre, si alguna.
fn quien_lo_tiene(socket: &Path) -> Option<libc::pid_t> {
    let mut archivo = fs::File::open(testigo(socket)).ok()?;
    // Compartido: dos que miren a la vez no se confunden entre sí con la sesión.
    if !matches!(
        archivo.try_lock_shared(),
        Err(fs::TryLockError::WouldBlock)
    ) {
        return None;
    }
    let mut pid = String::new();
    archivo.read_to_string(&mut pid).ok()?;
    pid.trim().parse().ok()
}

/// Lo que deja en la carpeta una sesión que ya ha acabado.
pub(crate) fn recoger(socket: &Path) -> io::Result<()> {
    let _ = fs::remove_file(testigo(socket));
    fs::remove_file(socket)
}

/// Escucha en `socket` y coge su nombre hasta que se suelte el archivo que devuelve.
pub(crate) fn escuchar(socket: &Path) -> io::Result<(UnixListener, fs::File)> {
    if let Some(carpeta) = socket.parent() {
        fs::DirBuilder::new()
            .recursive(true)
            .mode(0o700)
            .create(carpeta)?;
        solo_mia(carpeta)?;
    }
    // Dos arranques a la vez con el mismo nombre: sin turno, cada uno borraría el socket del otro y quedaría un programa perdido.
    let turno = fs::File::open(socket.parent().unwrap_or(Path::new("/")))?;
    turno.lock()?;
    if conectar(socket).is_ok() || quien_lo_tiene(socket).is_some() {
        return Err(io::Error::new(
            io::ErrorKind::AddrInUse,
            "ya hay una sesión con ese nombre",
        ));
    }
    let _ = recoger(socket);
    let mut cogido = fs::File::create(testigo(socket))?;
    cogido.lock()?;
    write!(cogido, "{}", std::process::id())?;
    let escucha = protocolo::escuchar(socket)?;
    fs::set_permissions(socket, fs::Permissions::from_mode(0o600))?;
    Ok((escucha, cogido))
}

/// El archivo del socket, para saber si sigue siendo el de esta sesión; nada si ya no existe.
pub(crate) fn identidad(socket: &Path) -> io::Result<Option<(u64, u64)>> {
    match fs::symlink_metadata(socket) {
        Ok(datos) => Ok(Some((datos.dev(), datos.ino()))),
        Err(e) if e.kind() == io::ErrorKind::NotFound => Ok(None),
        Err(e) => Err(e),
    }
}

fn preguntar(mut conexion: UnixStream) -> io::Result<Informe> {
    presentarse(&mut conexion)?;
    conexion.set_read_timeout(Some(PLAZO))?;
    Peticion::Quien.enviar(&mut conexion)?;
    match Aviso::recibir(&mut conexion)? {
        Aviso::Informe(informe) => Ok(informe),
        _ => Err(io::ErrorKind::InvalidData.into()),
    }
}

/// Las sesiones de `carpeta` que siguen en marcha, por orden de apertura. No toca las que no contestan: una que está naciendo aún no
/// escucha, y las muertas las sustituye quien use su nombre. De la que escucha y no dice quién es solo se sabe el nombre.
pub(crate) fn vivas(carpeta: &Path) -> io::Result<Value> {
    match solo_mia(carpeta) {
        Err(e) if e.kind() == io::ErrorKind::NotFound => return Ok(json!([])),
        otro => otro?,
    }
    let mut halladas = Vec::new();
    for entrada in fs::read_dir(carpeta)?.flatten() {
        let ruta = entrada.path();
        if ruta.extension().is_some_and(|e| e == "sock")
            && let Some(nombre) = ruta.file_stem().and_then(|n| n.to_str())
            && let conexion = conectar(&ruta).ok()
            && (conexion.is_some() || quien_lo_tiene(&ruta).is_some())
            // Puede acabar justo ahora: entonces ya no está, y las demás siguen valiendo.
            && let Ok(abierta) = entrada.metadata().and_then(|d| d.created())
        {
            let informe = conexion.and_then(|c| preguntar(c).ok());
            halladas.push((abierta, nombre.to_owned(), informe));
        }
    }
    halladas.sort_by(|a, b| (a.0, &a.1).cmp(&(b.0, &b.1)));
    Ok(halladas
        .into_iter()
        .map(|(_, nombre, informe)| {
            json!({
                "nombre": nombre,
                "carpeta": informe.as_ref().map(|i| i.carpeta.to_string_lossy()),
                "estado": informe.as_ref().map_or("", |i| &i.estado),
                "seEntiende": informe.as_ref().is_some_and(|i| i.version == VERSION),
            })
        })
        .collect())
}

/// Acaba el programa de una sesión y vuelve cuando ya no está; si no la hay, no hace nada. No saluda: así también acaba la que dejó
/// abierta otra versión de Brida, a la que no se puede volver.
pub(crate) fn terminar(socket: &Path) -> io::Result<()> {
    let Some(mut conexion) = la_que_haya(socket)? else {
        return Ok(());
    };
    let sesion = procesos::del_otro_lado(&conexion)?;
    presentarse(&mut conexion)?;
    conexion.set_read_timeout(Some(DESPEDIDA + RONDA))?;
    Peticion::Terminar.enviar(&mut conexion)?;
    conexion.flush()?;
    io::copy(&mut conexion, &mut io::sink())?;
    // Que cuelgue no quiere decir que haya hecho caso: ha acabado cuando ya no hay proceso.
    if procesos::se_va(sesion, RONDA) {
        Ok(())
    } else {
        Err(io::ErrorKind::TimedOut.into())
    }
}

/// Acaba con una sesión que no contesta, con su programa y con todo lo que él tuviera en marcha. Vuelve cuando ya no queda nada.
pub(crate) fn matar(socket: &Path) -> io::Result<()> {
    solo_mia(socket.parent().unwrap_or(Path::new("/")))?;
    let suyo = identidad(socket)?;
    let sesion = match la_que_haya(socket) {
        Ok(None) => return Ok(()),
        Ok(Some(conexion)) => procesos::del_otro_lado(&conexion)?,
        Err(e) => quien_lo_tiene(socket).ok_or(e)?,
    };
    procesos::acabar_con_todo(sesion)?;
    // Quien use el nombre después ya lo habrá cambiado por el suyo.
    if suyo.is_some() && identidad(socket)? == suyo {
        recoger(socket)?;
    }
    Ok(())
}

/// La conexión con la sesión de ese socket, si la hay. Falla si está pero no se puede llegar a ella.
fn la_que_haya(socket: &Path) -> io::Result<Option<UnixStream>> {
    match conectar(socket) {
        Err(e)
            if matches!(
                e.kind(),
                io::ErrorKind::NotFound | io::ErrorKind::ConnectionRefused
            ) =>
        {
            if quien_lo_tiene(socket).is_some() {
                Err(io::ErrorKind::TimedOut.into())
            } else {
                Ok(None)
            }
        }
        otra => otra.map(Some),
    }
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn no_se_fia_de_una_carpeta_ajena() {
        let base =
            std::env::temp_dir().join(format!("brida-terminal-prueba-{}", std::process::id()));
        let (buena, abierta, enlace) = (
            base.join("buena"),
            base.join("abierta"),
            base.join("enlace"),
        );
        fs::DirBuilder::new()
            .recursive(true)
            .mode(0o700)
            .create(&buena)
            .expect("se crea");
        fs::create_dir(&abierta).expect("se crea");
        fs::set_permissions(&abierta, fs::Permissions::from_mode(0o755)).expect("se cambia");
        std::os::unix::fs::symlink(&buena, &enlace).expect("se enlaza");
        assert!(solo_mia(&buena).is_ok());
        assert!(solo_mia(&abierta).is_err(), "la pueden leer otros");
        assert!(vivas(&abierta).is_err(), "no es lo mismo que ninguna");
        assert!(solo_mia(&enlace).is_err(), "es un enlace");
        assert_eq!(
            vivas(&base.join("no está")).expect("sin carpeta no hay sesiones"),
            json!([])
        );
        fs::remove_dir_all(&base).expect("se borra");
    }
}
