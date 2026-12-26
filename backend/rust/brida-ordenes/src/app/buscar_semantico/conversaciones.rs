//! El ámbito `conversaciones`: `_doc_conversaciones` (un documento por mensaje visible del historial
//! local), `_directorio_conversaciones` y el índice privado de cada conversación, que se guarda junto
//! a su JSON bajo el mismo bloqueo que usa la App al borrarla (`_bloquear_indice_conversacion`).

use std::ffi::CString;
use std::fs::File;
use std::io::Read as _;
use std::os::fd::{AsRawFd as _, FromRawFd as _, OwnedFd};
use std::os::unix::ffi::OsStrExt as _;
use std::path::Path;

use brida_nucleo::estado::Fallo;
use brida_nucleo::json_py;
use serde_json::Value;

use super::super::manifiesto::normpath;
use super::documentos::{Corte, Documento, MAX_CHARS_DOC, ficha};

/// `MAX_DOCUMENTOS_POR_AMBITO["conversaciones"]`.
const MAX_DOCUMENTOS: usize = 1500;
/// El tamaño máximo de una conversación que se lee.
const MAX_CONVERSACION: i64 = 10 * 1024 * 1024;
/// El tope del título de cada conversación.
const MAX_TITULO: usize = 120;
/// El archivo de bloqueo que comparten la búsqueda y el borrado de la App.
const BLOQUEO: &str = ".busqueda-conversaciones.lock";
/// Prefijo y sufijo del índice privado de cada conversación.
const PREFIJO_INDICE: &str = ".busqueda-conversaciones-";

/// `_doc_conversaciones(ruta)`. `Corte::Excepcion` si no se puede listar la carpeta.
pub(super) fn leer(ruta: &str) -> Result<Vec<Documento>, Corte> {
    let Some(directorio) = directorio(ruta) else {
        return Ok(Vec::new());
    };
    let Ok(entradas) = std::fs::read_dir(&directorio) else {
        return Ok(Vec::new());
    };
    // Python lista y ordena todo; los nombres que valen son ASCII, así que basta con ordenar esos.
    let mut nombres = Vec::new();
    for entrada in entradas {
        let entrada = entrada.map_err(|_| Corte::Excepcion)?;
        if let Some(nombre) = entrada.file_name().to_str() {
            nombres.push(nombre.to_owned());
        }
    }
    nombres.sort();
    let mut docs = Vec::new();
    for nombre in nombres {
        if docs.len() >= MAX_DOCUMENTOS {
            break;
        }
        let Some(ident) = nombre.strip_suffix(".json").and_then(ident) else {
            continue;
        };
        let Some(conversacion) = leer_conversacion(&format!("{directorio}/{nombre}"))? else {
            continue;
        };
        mensajes(&directorio, &ident, &conversacion, &mut docs)?;
    }
    Ok(docs)
}

/// Los documentos de una conversación cuyo `id` es el de su archivo.
fn mensajes(
    directorio: &str,
    ident: &str,
    documento: &Value,
    docs: &mut Vec<Documento>,
) -> Result<(), Fallo> {
    let Some(conversacion) = documento.get("conversacion").and_then(Value::as_object) else {
        return Ok(());
    };
    // `str(id).lower()`: solo un texto puede escribir un UUID.
    let id = conversacion.get("id").map_or(Some(""), Value::as_str);
    if id.map(str::to_lowercase).as_deref() != Some(ident) {
        return Ok(());
    }
    let titulo = ficha(conversacion.get("titulo"), MAX_TITULO)?;
    let titulo = if titulo.is_empty() {
        "Conversación".to_owned()
    } else {
        titulo
    };
    let Some(mensajes) = conversacion.get("mensajes").and_then(Value::as_array) else {
        return Ok(());
    };
    let indice = format!("{directorio}/{}", archivo_indice(ident));
    for mensaje in mensajes {
        if docs.len() >= MAX_DOCUMENTOS {
            break;
        }
        let Some(mensaje) = mensaje.as_object() else {
            continue;
        };
        let rol = mensaje.get("rol").and_then(Value::as_str);
        if mensaje.get("interno") == Some(&Value::Bool(true))
            || !matches!(rol, Some("usuario" | "modelo"))
        {
            continue;
        }
        let texto = ficha(mensaje.get("texto"), MAX_CHARS_DOC)?;
        if texto.is_empty() {
            continue;
        }
        docs.push(Documento {
            id: ident.to_owned(),
            ambito: "conversaciones",
            titulo: titulo.clone(),
            texto,
            procedencia: "Historial local".to_owned(),
            // Python da `{}`; sin facetas, ningún filtro ni recuento los distingue de `None`.
            facetas: None,
            indice: Some(indice.clone()),
        });
    }
    Ok(())
}

/// `str(uuid.UUID(nombre))` de un nombre de 36 caracteres hexadecimales o guiones
/// (`[0-9a-fA-F-]{36}`): con exactamente 32 cifras, la forma canónica en minúsculas.
fn ident(nombre: &str) -> Option<String> {
    if nombre.len() != 36 || !nombre.bytes().all(|b| b.is_ascii_hexdigit() || b == b'-') {
        return None;
    }
    let cifras: String = nombre
        .chars()
        .filter(char::is_ascii_hexdigit)
        .map(|c| c.to_ascii_lowercase())
        .collect();
    (cifras.len() == 32).then(|| {
        format!(
            "{}-{}-{}-{}-{}",
            &cifras[..8],
            &cifras[8..12],
            &cifras[12..16],
            &cifras[16..20],
            &cifras[20..]
        )
    })
}

/// `_archivo_indice_conversacion(ident)`.
pub(super) fn archivo_indice(ident: &str) -> String {
    format!("{PREFIJO_INDICE}{ident}.json")
}

/// `_directorio_conversaciones(ruta)`: la carpeta si es normal, sin enlaces en el camino, de esta
/// cuenta y queda en 0700.
fn directorio(ruta: &str) -> Option<String> {
    let normal = normpath(ruta);
    if normal != ruta.trim_end_matches('/') || con_enlace(&normal) {
        return None;
    }
    let fd = abrir_en(libc::AT_FDCWD, &normal, libc::O_RDONLY | libc::O_DIRECTORY)?;
    let estado = estado(&fd)?;
    if !es(&estado, libc::S_IFDIR) || estado.st_uid != uid() {
        return None;
    }
    // SAFETY: `fd` es un descriptor abierto y válido mientras dura la llamada.
    (unsafe { libc::fchmod(fd.as_raw_fd(), 0o700) } == 0).then_some(normal)
}

/// `os.path.realpath(normal) != normal` para una ruta absoluta y normalizada: algún componente que
/// existe es un enlace simbólico.
fn con_enlace(normal: &str) -> bool {
    Path::new(normal)
        .ancestors()
        .filter_map(|p| std::fs::symlink_metadata(p).ok())
        .any(|m| m.file_type().is_symlink())
}

/// Una conversación: un archivo normal de hasta 10 MiB, UTF-8 y JSON; `None` si no se lee.
fn leer_conversacion(ruta: &str) -> Result<Option<Value>, Fallo> {
    // Python abre sin `O_NONBLOCK`: con él, una tubería con ese nombre se descarta sin colgarse.
    let Some(fd) = abrir_en(libc::AT_FDCWD, ruta, libc::O_RDONLY | libc::O_NONBLOCK) else {
        return Ok(None);
    };
    let normal =
        estado(&fd).is_some_and(|e| es(&e, libc::S_IFREG) && e.st_size <= MAX_CONVERSACION);
    let mut bytes = Vec::new();
    if !normal || File::from(fd).read_to_end(&mut bytes).is_err() {
        return Ok(None);
    }
    let Ok(texto) = String::from_utf8(bytes) else {
        return Ok(None);
    };
    json_py::cargar(&texto)
}

/// `with _bloquear_indice_conversacion(ruta_indice)`: `hacer` corre con el cerrojo de la carpeta
/// tomado (`lockf`, el mismo que usa la App). `Err` si la carpeta o el cerrojo no son de fiar.
pub(super) fn con_bloqueo<T>(
    ruta_indice: &str,
    hacer: impl FnOnce(&OwnedFd) -> Result<T, ()>,
) -> Result<T, ()> {
    let carpeta = Path::new(ruta_indice).parent().ok_or(())?;
    let carpeta = carpeta.to_str().ok_or(())?;
    let fd_carpeta =
        abrir_en(libc::AT_FDCWD, carpeta, libc::O_RDONLY | libc::O_DIRECTORY).ok_or(())?;
    let propia = estado(&fd_carpeta).is_some_and(|e| es(&e, libc::S_IFDIR) && e.st_uid == uid());
    if !propia {
        return Err(());
    }
    let cerrojo = abrir_en(
        fd_carpeta.as_raw_fd(),
        BLOQUEO,
        libc::O_RDWR | libc::O_CREAT,
    )
    .ok_or(())?;
    let valido = estado(&cerrojo).is_some_and(|e| es(&e, libc::S_IFREG) && e.st_uid == uid());
    if !valido {
        return Err(());
    }
    // SAFETY: `cerrojo` es un descriptor abierto y válido mientras dura la llamada.
    if unsafe { libc::fchmod(cerrojo.as_raw_fd(), 0o600) } != 0 {
        return Err(());
    }
    // SAFETY: como arriba; `lockf` espera a que la App suelte el cerrojo, si lo tiene.
    if unsafe { libc::lockf(cerrojo.as_raw_fd(), libc::F_LOCK, 0) } != 0 {
        return Err(());
    }
    let resultado = hacer(&fd_carpeta);
    // SAFETY: como arriba; cerrar el descriptor también suelta el cerrojo.
    unsafe { libc::lockf(cerrojo.as_raw_fd(), libc::F_ULOCK, 0) };
    resultado
}

/// `_conversacion_presente_en_directorio`: el JSON de la conversación sigue en la carpeta.
pub(super) fn presente(fd_carpeta: &OwnedFd, ruta_indice: &str) -> bool {
    let nombre = Path::new(ruta_indice)
        .file_name()
        .and_then(|n| n.to_str())
        .unwrap_or_default();
    let Some(ident) = nombre
        .strip_prefix(PREFIJO_INDICE)
        .and_then(|n| n.strip_suffix(".json"))
        .and_then(ident)
    else {
        return false;
    };
    // Python abre sin `O_NONBLOCK`; con él, una tubería con ese nombre cuenta como ausente.
    abrir_en(
        fd_carpeta.as_raw_fd(),
        &format!("{ident}.json"),
        libc::O_RDONLY | libc::O_NONBLOCK,
    )
    .and_then(|fd| estado(&fd))
    .is_some_and(|e| es(&e, libc::S_IFREG) && e.st_size <= MAX_CONVERSACION)
}

/// `os.open(nombre, banderas | O_NOFOLLOW | O_CLOEXEC, 0o600, dir_fd=carpeta)`.
fn abrir_en(carpeta: libc::c_int, nombre: &str, banderas: libc::c_int) -> Option<OwnedFd> {
    let nombre = CString::new(Path::new(nombre).as_os_str().as_bytes()).ok()?;
    let banderas = banderas | libc::O_NOFOLLOW | libc::O_CLOEXEC;
    // SAFETY: `nombre` es una cadena C válida y `carpeta` un descriptor abierto o `AT_FDCWD`.
    let modo: libc::c_uint = 0o600;
    // SAFETY: como arriba.
    let fd = unsafe { libc::openat(carpeta, nombre.as_ptr(), banderas, modo) };
    // SAFETY: un descriptor recién abierto que nadie más posee.
    (fd >= 0).then(|| unsafe { OwnedFd::from_raw_fd(fd) })
}

/// `os.fstat(fd)`.
fn estado(fd: &OwnedFd) -> Option<libc::stat> {
    let mut estado = std::mem::MaybeUninit::<libc::stat>::uninit();
    // SAFETY: `fd` es válido y `estado` tiene el tamaño de `struct stat`.
    let rc = unsafe { libc::fstat(fd.as_raw_fd(), estado.as_mut_ptr()) };
    // SAFETY: `fstat` lo ha rellenado al devolver 0.
    (rc == 0).then(|| unsafe { estado.assume_init() })
}

/// `stat.S_IS…(st_mode)`.
fn es(estado: &libc::stat, tipo: libc::mode_t) -> bool {
    estado.st_mode & libc::S_IFMT == tipo
}

/// `os.getuid()`.
fn uid() -> libc::uid_t {
    // SAFETY: `getuid` no falla ni toca memoria.
    unsafe { libc::getuid() }
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn el_ident_es_el_uuid_canonico() {
        assert_eq!(
            ident("0123456789ABCDEF0123456789abcdef----").as_deref(),
            Some("01234567-89ab-cdef-0123-456789abcdef")
        );
        assert_eq!(
            ident("01234567-89ab-cdef-0123-456789abcdef").as_deref(),
            Some("01234567-89ab-cdef-0123-456789abcdef")
        );
        assert_eq!(ident("01234567-89ab-cdef-0123-456789abcde-"), None);
        assert_eq!(ident("01234567-89ab-cdef-0123-456789abcdeg"), None);
        assert_eq!(ident("01234567-89ab-cdef-0123-456789abcdef0"), None);
    }
    #[test]
    fn el_enlace_simbolico_hacia_fuera_no_se_indexa() {
        // `O_NOFOLLOW`: una conversación enlazada a un archivo de fuera no se indexa ni se
        // comprueba como presente; solo en un directorio temporal propio con PID.
        let raiz =
            std::env::temp_dir().join(format!("brida-conversaciones-{}", std::process::id()));
        let carpeta = raiz.join("conversaciones");
        let _ = std::fs::remove_dir_all(&raiz);
        std::fs::create_dir_all(&carpeta).unwrap();
        let fuera = raiz.join("fuera.json");
        std::fs::write(
            &fuera,
            r#"{"conversacion": {"id": "01234567-89ab-cdef-0123-456789abcdef", "titulo": "x", "mensajes": [{"rol": "usuario", "texto": "hola"}]}}"#,
        )
        .unwrap();
        std::os::unix::fs::symlink(
            &fuera,
            carpeta.join("01234567-89ab-cdef-0123-456789abcdef.json"),
        )
        .unwrap();
        let indice = format!(
            "{}/.busqueda-conversaciones-01234567-89ab-cdef-0123-456789abcdef.json",
            carpeta.display()
        );
        let fd = abrir_en(
            libc::AT_FDCWD,
            carpeta.to_str().unwrap(),
            libc::O_RDONLY | libc::O_DIRECTORY,
        )
        .unwrap();
        assert!(!presente(&fd, &indice));
        assert!(
            leer(carpeta.to_str().unwrap())
                .unwrap_or_default()
                .is_empty()
        );
        let _ = std::fs::remove_dir_all(&raiz);
    }
}
