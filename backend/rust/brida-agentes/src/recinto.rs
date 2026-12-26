//! El recinto en el que corre todo el git de Brida.
//!
//! Un repositorio puede traer ajustes que ejecutan órdenes: `core.fsmonitor`, ganchos, filtros. [`crate::git`] los
//! apaga uno a uno, y esto es lo que queda si se escapa alguno: sin red, sin escribir fuera de lo que esa orden
//! necesita, sin las claves de la persona y sin abrir programas ni pedir permisos en nombre de Brida.

use std::ffi::OsString;
use std::fmt::Write as _;
use std::path::{Path, PathBuf};
use std::process::Command;

const SANDBOX: &str = "/usr/bin/sandbox-exec";

/// Lo que nunca hace falta para git y delataría a la persona, dentro de su carpeta.
const CLAVES: [&str; 6] = [
    ".ssh",
    ".aws",
    ".gnupg",
    ".config/gh",
    "Library/Keychains",
    "Library/Cookies",
];

/// Dónde puede cambiar algo una orden. Las carpetas ya tienen que existir.
#[derive(Debug, Default)]
pub(crate) struct Permiso {
    /// Donde escribe.
    pub(crate) escribe: Vec<PathBuf>,
    /// Donde solo cambia fechas. Git pone al día la de un objeto que ya existe y, si no puede, lo escribe otra vez.
    pub(crate) fecha: Vec<PathBuf>,
    /// Si dice alguna, de lo de la persona solo lee esas y donde escribe. Una carpeta que se cambia por un enlace
    /// mientras se mira no enseña lo que hay al otro lado.
    pub(crate) solo_lee: Vec<PathBuf>,
}

/// La orden `programa` dentro del recinto.
pub(crate) fn orden(programa: &Path, casa: &Path, permiso: &Permiso) -> Command {
    let mut orden = Command::new(SANDBOX);
    let mut perfil = String::from(
        "(version 1)\n(allow default)\n(deny network*)\n(deny file-write*)\n\
         (allow file-write* (literal \"/dev/null\"))\n",
    );
    // Las rutas viajan como parámetros, nunca dentro del perfil: un nombre con comillas no puede cambiar las reglas.
    let parametro = |orden: &mut Command, nombre: &str, ruta: &Path| {
        let mut valor = OsString::from(format!("{nombre}="));
        valor.push(ruta);
        orden.arg("-D").arg(valor);
    };
    for (i, ruta) in permiso.fecha.iter().enumerate() {
        let nombre = format!("F{i}");
        parametro(&mut orden, &nombre, ruta);
        let _ = writeln!(
            perfil,
            "(allow file-write-times (subpath (param \"{nombre}\")))"
        );
    }
    for (i, ruta) in permiso.escribe.iter().enumerate() {
        let nombre = format!("E{i}");
        parametro(&mut orden, &nombre, ruta);
        let _ = writeln!(perfil, "(allow file-write* (subpath (param \"{nombre}\")))");
    }
    if !permiso.solo_lee.is_empty() {
        for (i, ruta) in [casa, Path::new("/Volumes")].into_iter().enumerate() {
            let nombre = format!("P{i}");
            parametro(&mut orden, &nombre, ruta);
            let _ = writeln!(
                perfil,
                "(deny file-read-data (subpath (param \"{nombre}\")))"
            );
        }
        for (i, ruta) in permiso.solo_lee.iter().chain(&permiso.escribe).enumerate() {
            let nombre = format!("L{i}");
            parametro(&mut orden, &nombre, ruta);
            let _ = writeln!(
                perfil,
                "(allow file-read-data (subpath (param \"{nombre}\")))"
            );
        }
    }
    for (i, clave) in CLAVES.iter().enumerate() {
        let nombre = format!("C{i}");
        parametro(&mut orden, &nombre, &casa.join(clave));
        let _ = writeln!(perfil, "(deny file-read* (subpath (param \"{nombre}\")))");
    }
    perfil.push_str(
        "(deny mach-lookup)\n\
         (allow mach-lookup (global-name \"com.apple.system.opendirectoryd.libinfo\"))\n\
         (deny mach-register)\n(deny appleevent-send)\n(deny lsopen)\n(deny job-creation)\n\
         (deny signal)\n(allow signal (target same-sandbox))\n",
    );
    orden.arg("-p").arg(perfil).arg(programa);
    orden
}

/// Quita en la copia lo que no deja leerla. El agente puede estar cambiándola a la vez, y un enlace puesto a tiempo
/// llevaría a otro sitio: por eso lo hace alguien que solo puede escribir en ella.
pub(crate) fn dejar_leer(casa: &Path, arbol: &Path) {
    let permiso = Permiso {
        escribe: vec![arbol.to_path_buf()],
        ..Permiso::default()
    };
    for (programa, que) in [("/usr/bin/chflags", "nouchg"), ("/bin/chmod", "u+rX")] {
        // Si algo se queda cerrado, lo dirá la foto.
        let _ = orden(Path::new(programa), casa, &permiso)
            .args(["-R", "-P", que])
            .arg(arbol)
            .output();
    }
}

#[cfg(test)]
mod pruebas {
    use std::fs;
    use std::path::Path;

    use super::{Permiso, dejar_leer, orden};
    use crate::almacen::nuevo_id;

    #[test]
    fn dejar_leer_no_toca_lo_de_otro_sitio() {
        use std::os::unix::fs::PermissionsExt as _;
        let casa = std::env::temp_dir().join(format!("brida-recinto-{}", nuevo_id()));
        fs::create_dir_all(casa.join("arbol")).expect("carpeta");
        let casa = fs::canonicalize(&casa).expect("existe");
        let modo = |ruta: &str| {
            let datos = fs::metadata(casa.join(ruta)).expect("está");
            datos.permissions().mode() & 0o777
        };
        for ruta in ["privado", "arbol/suyo"] {
            fs::write(casa.join(ruta), "x").expect("se escribe");
            let nada = fs::Permissions::from_mode(0o000);
            fs::set_permissions(casa.join(ruta), nada).expect("modo");
        }
        std::os::unix::fs::symlink("../privado", casa.join("arbol/enlace")).expect("enlace");
        std::os::unix::fs::symlink(&casa, casa.join("cambiada")).expect("enlace");
        dejar_leer(&casa, &casa.join("cambiada"));
        assert_eq!((modo("privado"), modo("arbol/suyo")), (0, 0));
        dejar_leer(&casa, &casa.join("arbol"));
        assert_eq!((modo("privado"), modo("arbol/suyo")), (0, 0o400));
        fs::remove_dir_all(&casa).expect("se borra");
    }

    /// Lo que no se le ha dicho que lea no lo ve, aunque llegue por un enlace.
    #[test]
    fn de_lo_de_la_persona_solo_lee_lo_que_se_le_dice() {
        let casa = std::env::temp_dir().join(format!("brida-recinto-{}", nuevo_id()));
        let dentro = casa.join("dentro");
        fs::create_dir_all(&dentro).expect("carpeta");
        let casa = fs::canonicalize(&casa).expect("existe");
        fs::write(casa.join("privado"), "privado").expect("se escribe");
        fs::write(casa.join("dentro/suyo"), "suyo").expect("se escribe");
        std::os::unix::fs::symlink("../privado", casa.join("dentro/enlace")).expect("enlace");
        let permiso = Permiso {
            solo_lee: vec![casa.join("dentro")],
            ..Permiso::default()
        };
        let leer = |ruta: &str, permiso: &Permiso| {
            let mut orden = orden(Path::new("/bin/cat"), &casa, permiso);
            let salida = orden.arg(casa.join(ruta)).output().expect("se lanza");
            String::from_utf8_lossy(&salida.stdout).into_owned()
        };
        assert_eq!(leer("dentro/suyo", &permiso), "suyo");
        assert_eq!(leer("dentro/enlace", &permiso), "");
        assert_eq!(leer("dentro/enlace", &Permiso::default()), "privado");
        fs::remove_dir_all(&casa).expect("se borra");
    }
}
