//! Dónde ven el paquete `gestor_modelos` y las demás órdenes los ejecutables de `backend/bin`: junto a su
//! propio archivo, en la app o en el repositorio. `GESTOR_LIB` manda sobre el paquete y `GESTOR_BIN` sobre
//! las órdenes; si no hay paquete en ninguna parte, lo encuentra `PYTHONPATH`.

use std::io::Write as _;
use std::path::{Path, PathBuf};

use brida_nucleo::{Entorno, RutasBrida};

/// Las rutas como al importar `gestor_modelos` desde el ejecutable `nombre`. Si fallan, el aviso en
/// stderr y `None`.
pub(crate) fn rutas(nombre: &str) -> Option<RutasBrida> {
    resolver()
        .map_err(|e| {
            let _ = writeln!(std::io::stderr().lock(), "{nombre}: {e}");
        })
        .ok()
}

/// Como [`rutas`], sin aviso: para las órdenes que, si fallan, derivan al original.
pub(crate) fn resolver() -> Result<RutasBrida, brida_nucleo::Error> {
    Entorno::del_proceso().and_then(|entorno| {
        let primera = biblioteca(&entorno);
        // Un paquete normal (con `__init__.py`): una carpeta sin él es una porción de espacio de
        // nombres, y Python sigue buscando por si hay un paquete normal más adelante.
        let con_paquete = |dir: &&str| Path::new(dir).join("gestor_modelos/__init__.py").is_file();
        let lib = std::iter::once(primera.as_str())
            .chain(entorno.var("PYTHONPATH").unwrap_or_default().split(':'))
            .find(con_paquete)
            .unwrap_or(&primera)
            .to_owned();
        RutasBrida::resolver(&entorno.con_backend(lib))
    })
}

/// `_biblioteca()` de las órdenes: `GESTOR_LIB` manda aunque no contenga el paquete; si no, la carpeta
/// `backend` del original si trae `gestor_modelos`; si no, `~/.local/lib`.
pub(crate) fn biblioteca(entorno: &Entorno) -> String {
    biblioteca_con(
        entorno.var_no_vacia("GESTOR_LIB"),
        backend_del_original().as_deref(),
        &entorno.expandir("~"),
    )
}

fn biblioteca_con(gestor_lib: Option<&str>, backend: Option<&Path>, home: &str) -> String {
    if let Some(lib) = gestor_lib {
        return lib.to_owned();
    }
    backend
        .map(|b| b.canonicalize().unwrap_or_else(|_| b.to_path_buf()))
        .filter(|b| b.join("gestor_modelos").is_dir())
        .and_then(|b| b.to_str().map(str::to_owned))
        .unwrap_or_else(|| format!("{home}/.local/lib"))
}

/// Otra orden de Brida, junto a la del original, para las que no resuelven las rutas (las demás usan
/// `orden_propia` del núcleo). Si no se sabe dónde está, la ruta vacía, que no es ningún archivo.
pub(crate) fn orden_vecina(nombre: &str) -> PathBuf {
    std::env::var_os("GESTOR_BIN")
        .filter(|v| !v.is_empty())
        .map(PathBuf::from)
        .or_else(|| backend_del_original().map(|b| b.join("bin")))
        .map_or_else(PathBuf::new, |carpeta| carpeta.join(nombre))
}

/// Las rutas como `_brida_lib()` de los mantenedores de motores dedicados: la primera carpeta con
/// `gestor_modelos` entre `GESTOR_LIB`, la del propio original (`backend`), su `lib`, el
/// `PYTHONPATH` (lo que encontraría `find_spec`) y, al final, `~/.local/lib`. Si fallan, el aviso
/// en stderr y `None`.
pub(crate) fn rutas_brida_lib(nombre: &str) -> Option<RutasBrida> {
    let resultado = Entorno::del_proceso().and_then(|entorno| {
        let lib = lib_brida(&entorno);
        RutasBrida::resolver(&entorno.con_backend(lib))
    });
    resultado
        .map_err(|e| {
            let _ = writeln!(std::io::stderr().lock(), "{nombre}: {e}");
        })
        .ok()
}

/// La carpeta que elige `_brida_lib()`: la primera con `gestor_modelos` entre `GESTOR_LIB`, la del
/// propio original (`backend`), su `lib` y el `PYTHONPATH`; si no hay ninguna, `~/.local/lib`, que
/// el original devuelve aunque no tenga el paquete (y entonces su `import` falla).
pub(crate) fn lib_brida(entorno: &Entorno) -> String {
    let backend = backend_del_original().map(|b| b.to_string_lossy().into_owned());
    let lib_backend = backend.as_deref().map(|b| format!("{b}/lib"));
    let carpeta = |dir: &str| Path::new(dir).join("gestor_modelos").is_dir();
    let paquete = |dir: &str| Path::new(dir).join("gestor_modelos/__init__.py").is_file();
    let legado = format!("{}/.local/lib", entorno.expandir("~"));
    let directas = [
        entorno.var_no_vacia("GESTOR_LIB"),
        backend.as_deref(),
        lib_backend.as_deref(),
    ];
    directas
        .into_iter()
        .flatten()
        .find(|d| carpeta(d))
        .map(str::to_owned)
        .or_else(|| {
            entorno
                .var("PYTHONPATH")
                .unwrap_or_default()
                .split(':')
                .find(|d| !d.is_empty() && paquete(d))
                .map(str::to_owned)
        })
        .unwrap_or(legado)
}

/// La carpeta `backend` del original, como la busca la puerta (`BRIDA_BACKEND` o el bundle), o
/// `None` si no se sabe dónde está: entonces la puerta lo dirá al derivar.
pub(crate) fn backend_del_original() -> Option<PathBuf> {
    let con_bin = |b: &PathBuf| b.join("bin").is_dir();
    std::env::var_os("BRIDA_BACKEND")
        .map(PathBuf::from)
        .filter(con_bin)
        .or_else(|| {
            let exe = std::env::current_exe()
                .and_then(|e| e.canonicalize())
                .ok()?;
            Some(exe.parent()?.parent()?.join("Resources").join("backend")).filter(con_bin)
        })
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn la_biblioteca_es_la_de_la_variable_la_vecina_o_la_del_usuario() {
        let base = std::env::temp_dir().join(format!("brida-biblioteca-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&base);
        let con_paquete = base.join("Mi Brida.app/backend");
        let sin_paquete = base.join("vacio");
        std::fs::create_dir_all(con_paquete.join("gestor_modelos")).unwrap();
        std::fs::create_dir_all(&sin_paquete).unwrap();
        let real = con_paquete.canonicalize().unwrap();

        // La variable manda incluso si su carpeta no contiene el paquete.
        assert_eq!(
            biblioteca_con(Some("/otra"), Some(&con_paquete), "/h"),
            "/otra"
        );
        assert_eq!(
            biblioteca_con(None, Some(&con_paquete), "/h"),
            real.to_str().unwrap()
        );
        assert_eq!(
            biblioteca_con(None, Some(&sin_paquete), "/h"),
            "/h/.local/lib"
        );
        assert_eq!(biblioteca_con(None, None, "/h"), "/h/.local/lib");
        std::fs::remove_dir_all(&base).unwrap();
    }
}
