//! Operaciones de ruta con la semántica exacta de `posixpath` de Python (`join`, `normpath`,
//! `abspath`, `dirname`, `basename`, `expanduser`, `realpath`, `ismount`), sobre texto. El backend
//! de Python trabaja con rutas como `str`; reproducirlas igual es lo que hace que una ruta
//! calculada en Rust coincida byte a byte con la del original.

use std::collections::HashMap;
use std::os::unix::fs::MetadataExt as _;
use std::path::Path;

/// `str(PurePosixPath(ruta))`: `pathlib` junta las barras repetidas, quita los `.` y la barra final,
/// y conserva exactamente dos barras iniciales (POSIX deja su significado a la implementación); a
/// diferencia de `normpath`, no resuelve `..`.
pub(crate) fn normalizar_pathlib(ruta: &str) -> String {
    if ruta.is_empty() {
        return ".".to_owned();
    }
    let raiz = if ruta.starts_with("//") && !ruta.starts_with("///") {
        "//"
    } else if ruta.starts_with('/') {
        "/"
    } else {
        ""
    };
    let partes: Vec<&str> = ruta
        .split('/')
        .filter(|parte| !parte.is_empty() && *parte != ".")
        .collect();
    let cuerpo = partes.join("/");
    if raiz.is_empty() && cuerpo.is_empty() {
        ".".to_owned()
    } else {
        format!("{raiz}{cuerpo}")
    }
}

/// `os.path.join(a, *partes)`: una parte absoluta reinicia la ruta.
pub(crate) fn unir(base: &str, partes: &[&str]) -> String {
    let mut ruta = base.to_owned();
    for parte in partes {
        if parte.starts_with('/') {
            (*parte).clone_into(&mut ruta);
        } else if ruta.is_empty() || ruta.ends_with('/') {
            ruta.push_str(parte);
        } else {
            ruta.push('/');
            ruta.push_str(parte);
        }
    }
    ruta
}

/// `os.path.normpath`: quita `.`, barras repetidas y resuelve `..` por texto. Conserva dos barras
/// iniciales exactas, como POSIX.
pub(crate) fn normalizar(ruta: &str) -> String {
    if ruta.is_empty() {
        return ".".to_owned();
    }
    let barras = if ruta.starts_with("//") && !ruta.starts_with("///") {
        2
    } else {
        usize::from(ruta.starts_with('/'))
    };
    let mut nuevas: Vec<&str> = Vec::new();
    for pieza in ruta.split('/') {
        if pieza.is_empty() || pieza == "." {
            continue;
        }
        if pieza != ".." || (barras == 0 && nuevas.is_empty()) || nuevas.last() == Some(&"..") {
            nuevas.push(pieza);
        } else if !nuevas.is_empty() {
            nuevas.pop();
        }
    }
    let cuerpo = nuevas.join("/");
    let resultado = format!("{}{cuerpo}", "/".repeat(barras));
    if resultado.is_empty() {
        ".".to_owned()
    } else {
        resultado
    }
}

/// `os.path.abspath` con el directorio de trabajo `cwd`.
pub(crate) fn absoluta(ruta: &str, cwd: &str) -> String {
    if ruta.starts_with('/') {
        normalizar(ruta)
    } else {
        normalizar(&unir(cwd, &[ruta]))
    }
}

/// `os.path.dirname`.
pub(crate) fn directorio(ruta: &str) -> String {
    let corte = ruta.rfind('/').map_or(0, |i| i + 1);
    let cabeza = ruta.get(..corte).unwrap_or_default();
    if !cabeza.is_empty() && cabeza.chars().any(|c| c != '/') {
        cabeza.trim_end_matches('/').to_owned()
    } else {
        cabeza.to_owned()
    }
}

/// `os.path.basename`.
pub(crate) fn nombre(ruta: &str) -> &str {
    let corte = ruta.rfind('/').map_or(0, |i| i + 1);
    ruta.get(corte..).unwrap_or_default()
}

/// `os.path.split`: `(directorio, nombre)`.
fn partir(ruta: &str) -> (String, String) {
    (directorio(ruta), nombre(ruta).to_owned())
}

/// `os.path.expanduser`: `~` con `home` (el `HOME` del entorno, o la cuenta si falta) y `~nombre`
/// con la base de cuentas. Sin cuenta, la ruta se devuelve tal cual.
pub(crate) fn expandir_usuario(ruta: &str, home: &str) -> String {
    if !ruta.starts_with('~') {
        return ruta.to_owned();
    }
    let fin = ruta
        .get(1..)
        .and_then(|r| r.find('/'))
        .map_or(ruta.len(), |i| i + 1);
    let casa = if fin == 1 {
        home.to_owned()
    } else {
        match ruta.get(1..fin).and_then(crate::sistema::home_de_usuario) {
            Some(casa) => casa,
            None => return ruta.to_owned(),
        }
    };
    let resultado = format!(
        "{}{}",
        casa.trim_end_matches('/'),
        ruta.get(fin..).unwrap_or_default()
    );
    if resultado.is_empty() {
        "/".to_owned()
    } else {
        resultado
    }
}

/// `os.path.realpath` (no estricta): resuelve enlaces simbólicos tramo a tramo y deja tal cual lo
/// que no existe.
pub(crate) fn real(ruta: &str, cwd: &str) -> String {
    let mut vistos = HashMap::new();
    let (resultado, _) = unir_real("", ruta, &mut vistos);
    absoluta(&resultado, cwd)
}

/// `_joinrealpath` de `posixpath` en su forma no estricta.
fn unir_real(
    base: &str,
    resto: &str,
    vistos: &mut HashMap<String, Option<String>>,
) -> (String, bool) {
    let mut ruta = base.to_owned();
    let mut resto = resto.to_owned();
    if resto.starts_with('/') {
        resto.remove(0);
        "/".clone_into(&mut ruta);
    }
    while !resto.is_empty() {
        let (pieza, siguiente) = resto.split_once('/').map_or_else(
            || (resto.clone(), String::new()),
            |(a, b)| (a.to_owned(), b.to_owned()),
        );
        resto = siguiente;
        if pieza.is_empty() || pieza == "." {
            continue;
        }
        if pieza == ".." {
            if ruta.is_empty() {
                "..".clone_into(&mut ruta);
            } else {
                let (cabeza, cola) = partir(&ruta);
                ruta = if cola == ".." {
                    unir(&cabeza, &["..", ".."])
                } else {
                    cabeza
                };
            }
            continue;
        }
        let nueva = unir(&ruta, &[&pieza]);
        let es_enlace = std::fs::symlink_metadata(&nueva).is_ok_and(|m| m.file_type().is_symlink());
        if !es_enlace {
            ruta = nueva;
            continue;
        }
        if let Some(previo) = vistos.get(&nueva) {
            if let Some(resuelto) = previo {
                ruta.clone_from(resuelto);
                continue;
            }
            return (unir(&nueva, &[&resto]), false);
        }
        vistos.insert(nueva.clone(), None);
        let Ok(destino) = std::fs::read_link(&nueva) else {
            ruta = nueva;
            continue;
        };
        let destino = destino.to_string_lossy().into_owned();
        let (resuelto, bien) = unir_real(&ruta, &destino, vistos);
        if !bien {
            return (unir(&resuelto, &[&resto]), false);
        }
        vistos.insert(nueva, Some(resuelto.clone()));
        ruta = resuelto;
    }
    (ruta, true)
}

/// `os.path.ismount`: la ruta existe, no es un enlace y su dispositivo o su inodo difieren de los
/// de su padre.
pub(crate) fn es_montaje(ruta: &str) -> bool {
    let Ok(datos) = std::fs::symlink_metadata(ruta) else {
        return false;
    };
    if datos.file_type().is_symlink() {
        return false;
    }
    let padre = format!("{}/..", ruta.trim_end_matches('/'));
    let padre = if padre == "/.." {
        "/".to_owned()
    } else {
        padre
    };
    let Ok(datos_padre) = std::fs::symlink_metadata(&padre) else {
        return false;
    };
    datos.dev() != datos_padre.dev() || datos.ino() == datos_padre.ino()
}

/// `os.path.exists` (sigue enlaces).
pub(crate) fn existe(ruta: &str) -> bool {
    Path::new(ruta).exists()
}

/// `os.makedirs(ruta, mode=modo, exist_ok=True)`: las carpetas intermedias que falten se crean con
/// el modo por defecto (sujeto a la `umask`) y solo la última con `modo`; si ya existe como
/// carpeta no se toca.
///
/// # Errors
///
/// El de E/S si no se puede crear o si `ruta` existe y no es una carpeta.
pub(crate) fn makedirs(ruta: &str, modo: u32) -> std::io::Result<()> {
    use std::os::unix::fs::DirBuilderExt as _;
    if let Some(padre) = Path::new(ruta)
        .parent()
        .filter(|p| !p.as_os_str().is_empty())
    {
        std::fs::create_dir_all(padre)?;
    }
    match std::fs::DirBuilder::new().mode(modo).create(ruta) {
        Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists && Path::new(ruta).is_dir() => {
            Ok(())
        }
        otro => otro,
    }
}

/// `os.path.lexists` (no sigue el último enlace).
pub(crate) fn existe_sin_seguir(ruta: &str) -> bool {
    std::fs::symlink_metadata(ruta).is_ok()
}

/// `os.path.isdir` (sigue enlaces).
pub(crate) fn es_directorio(ruta: &str) -> bool {
    Path::new(ruta).is_dir()
}

/// `os.path.isfile` (sigue enlaces).
pub(crate) fn es_archivo(ruta: &str) -> bool {
    Path::new(ruta).is_file()
}

/// `os.path.commonpath((a, b)) == b` para rutas absolutas ya normalizadas: `a` es `b` o cuelga de
/// ella. Con una relativa y otra absoluta, Python lanza `ValueError`: aquí, `None`.
pub(crate) fn cuelga_de(ruta: &str, base: &str) -> Option<bool> {
    if ruta.starts_with('/') != base.starts_with('/') {
        return None;
    }
    let piezas = |texto: &str| -> Vec<String> {
        texto
            .split('/')
            .filter(|p| !p.is_empty() && *p != ".")
            .map(str::to_owned)
            .collect()
    };
    let (ruta, base) = (piezas(ruta), piezas(base));
    Some(ruta.len() >= base.len() && ruta.get(..base.len()) == Some(base.as_slice()))
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn normaliza_como_pathlib() {
        assert_eq!(normalizar_pathlib("/a//b/./c/"), "/a/b/c");
        assert_eq!(normalizar_pathlib("//a/b"), "//a/b");
        assert_eq!(normalizar_pathlib("///a/../b"), "/a/../b");
        assert_eq!(normalizar_pathlib("./"), ".");
        assert_eq!(normalizar_pathlib(""), ".");
    }

    #[test]
    fn normaliza_y_une_como_posixpath() {
        assert_eq!(normalizar("/a//b/./c/../d/"), "/a/b/d", "normpath");
        assert_eq!(
            normalizar("//a"),
            "//a",
            "dos barras iniciales se conservan"
        );
        assert_eq!(normalizar("///a"), "/a", "tres barras se reducen a una");
        assert_eq!(
            normalizar("../x"),
            "../x",
            "un .. inicial relativo se conserva"
        );
        assert_eq!(normalizar("/.."), "/", "un .. sobre la raíz se pierde");
        assert_eq!(normalizar(""), ".", "vacía es «.»");
        assert_eq!(
            unir("/a", &["b", "/c", "d"]),
            "/c/d",
            "join reinicia con absolutas"
        );
        assert_eq!(unir("", &["b"]), "b", "join con base vacía");
        assert_eq!(directorio("/a/b//"), "/a/b", "dirname");
        assert_eq!(directorio("//"), "//", "dirname de solo barras");
        assert_eq!(nombre("/a/b"), "b", "basename");
        assert_eq!(absoluta("x/../y", "/base"), "/base/y", "abspath");
    }

    #[test]
    fn expande_el_usuario_como_expanduser() {
        assert_eq!(
            expandir_usuario("~/x", "/casa/"),
            "/casa/x",
            "~ con barra final"
        );
        assert_eq!(expandir_usuario("~", "/"), "/", "HOME=/ da /");
        assert_eq!(expandir_usuario("~", ""), "/", "HOME vacío da /");
        assert_eq!(expandir_usuario("a/~", "/casa"), "a/~", "solo al principio");
        assert_eq!(
            expandir_usuario("~nadie-en-brida/x", "/casa"),
            "~nadie-en-brida/x",
            "cuenta inexistente: tal cual"
        );
    }

    #[test]
    fn decide_si_una_ruta_cuelga_de_otra() {
        assert_eq!(cuelga_de("/a/b", "/a"), Some(true), "hija");
        assert_eq!(
            cuelga_de("/ab", "/a"),
            Some(false),
            "prefijo de texto no basta"
        );
        assert_eq!(cuelga_de("a", "/a"), None, "mezcla de relativa y absoluta");
        assert!(es_montaje("/"), "la raíz es un punto de montaje");
    }
}
