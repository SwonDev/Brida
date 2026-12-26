//! Lectura y escritura de JSON de estado (`gestor_modelos/util.py`): lectura tolerante y
//! escritura atómica con un temporal único, `indent=1`, salto final y permisos privados.

use std::fs::OpenOptions;
use std::io::Write as _;
use std::os::unix::fs::{OpenOptionsExt as _, PermissionsExt as _};
use std::path::Path;
use std::time::{SystemTime, UNIX_EPOCH};

use serde_json::Value;

use crate::Error;
use crate::json_py;

/// Lo que puede adelantarse una marca sin que el reloj esté mal: otra pasada la escribió después de leerse la hora.
pub const MARGEN_RELOJ_S: f64 = 5.0;

/// `reciente(marca, plazo, ahora)`: si `marca` (segundos desde 1970; 0, nunca) es de hace menos de `plazo` segundos.
///
/// Una marca en el futuro no es reciente: se escribió con el reloj adelantado, y esperar a alcanzarla dejaría parado lo
/// que depende de ella. Toda edad de algo guardado se mira aquí (`scripts/guarda-relojes.py`).
#[must_use]
pub fn reciente(marca: f64, plazo: f64, ahora: f64) -> bool {
    (-MARGEN_RELOJ_S..plazo).contains(&(ahora - marca))
}

/// Si `ruta` es un archivo (siguiendo enlaces) con algún permiso de ejecución: el `-x` de la
/// shell y el `os.access(X_OK)` de los originales sobre archivos.
pub fn es_ejecutable(ruta: &Path) -> bool {
    std::fs::metadata(ruta).is_ok_and(|m| m.is_file() && m.permissions().mode() & 0o111 != 0)
}

/// `os.makedirs(ruta, mode=modo, exist_ok=True)`: solo la última carpeta lleva `modo`; las
/// intermedias que falten, el modo por defecto. Ya existente como carpeta, no se toca.
///
/// # Errors
///
/// El de E/S si no se puede crear o si `ruta` existe y no es una carpeta.
pub fn makedirs(ruta: &str, modo: u32) -> std::io::Result<()> {
    crate::posix::makedirs(ruta, modo)
}

/// `os.path.realpath(ruta)` (no estricta) desde la carpeta de trabajo del proceso, como el original.
pub fn realpath(ruta: &str) -> String {
    let cwd = std::env::current_dir().map_or_default(|c| c.to_string_lossy().into_owned());
    crate::posix::real(ruta, &cwd)
}

/// `os.path.abspath(ruta)` con la carpeta de trabajo `cwd`: une y normaliza por texto.
pub fn abspath(ruta: &str, cwd: &str) -> String {
    crate::posix::absoluta(ruta, cwd)
}

/// `os.path.dirname(ruta)`.
pub fn directorio(ruta: &str) -> String {
    crate::posix::directorio(ruta)
}

/// `leer_json(ruta)`: el valor, o `None` si no se puede leer o no es JSON válido.
pub fn leer_json(ruta: &Path) -> Option<Value> {
    let texto = std::fs::read_to_string(ruta).ok()?;
    serde_json::from_str(&texto).ok()
}

/// `guardar_json(ruta, datos, modo)`: temporal único en la misma carpeta, `json.dump(indent=1)`
/// con salto final, permisos `modo` (0600 por defecto) y `os.replace`.
///
/// # Errors
///
/// `Io` si no se puede crear la carpeta, escribir el temporal o reemplazar el destino; el
/// temporal se retira.
pub fn guardar_json(ruta: &Path, datos: &Value, modo: Option<u32>) -> Result<(), Error> {
    let carpeta = ruta
        .parent()
        .filter(|p| !p.as_os_str().is_empty())
        .unwrap_or_else(|| Path::new("."));
    std::fs::create_dir_all(carpeta)
        .map_err(|causa| Error::io("al crear la carpeta del JSON", causa))?;
    let nombre = ruta
        .file_name()
        .map_or_default(|n| n.to_string_lossy().into_owned());
    let mut contenido = json_py::volcar_con_sangria(datos, 1);
    contenido.push('\n');
    let (temporal, mut archivo) = crear_temporal(carpeta, &nombre)?;
    let escrito = archivo
        .write_all(contenido.as_bytes())
        .and_then(|()| archivo.flush())
        .and_then(|()| {
            std::fs::set_permissions(
                &temporal,
                std::fs::Permissions::from_mode(modo.unwrap_or(0o600)),
            )
        })
        .and_then(|()| std::fs::rename(&temporal, ruta));
    drop(archivo);
    escrito.map_err(|causa| {
        let _ = std::fs::remove_file(&temporal);
        Error::io("al guardar el JSON", causa)
    })
}

fn crear_temporal(
    carpeta: &Path,
    nombre: &str,
) -> Result<(std::path::PathBuf, std::fs::File), Error> {
    let semilla = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |d| d.as_nanos());
    let mut ultimo = None;
    for intento in 0..16_u128 {
        let ruta = carpeta.join(format!(
            "{nombre}.{:x}{:x}.tmp",
            semilla.wrapping_add(intento),
            std::process::id()
        ));
        match OpenOptions::new()
            .write(true)
            .create_new(true)
            .mode(0o600)
            .open(&ruta)
        {
            Ok(archivo) => return Ok((ruta, archivo)),
            Err(causa) => ultimo = Some(causa),
        }
    }
    Err(Error::io(
        "al crear el temporal del JSON",
        ultimo.unwrap_or_else(|| std::io::Error::other("sin intentos")),
    ))
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn solo_es_reciente_lo_de_hace_menos_del_plazo() {
        let ahora = 1_800_000_000.0;
        for (edad, esperado) in [
            (0.0, true),
            (59.0, true),
            (60.0, false),
            (ahora, false),
            (-2.0, true),
            (-6.0, false),
            (-86_400.0, false),
        ] {
            assert_eq!(reciente(ahora - edad, 60.0, ahora), esperado, "{edad}");
        }
    }

    #[test]
    fn guarda_y_lee_como_util_py() {
        let carpeta = std::env::temp_dir().join(format!("brida-util-{}", std::process::id()));
        let ruta = carpeta.join("sub").join("estado.json");
        let datos = serde_json::json!({"b": 1, "a": "ñ"});
        guardar_json(&ruta, &datos, None).unwrap();
        assert_eq!(
            std::fs::read_to_string(&ruta).unwrap(),
            "{\n \"b\": 1,\n \"a\": \"ñ\"\n}\n",
            "indent=1, orden y salto final"
        );
        assert_eq!(
            std::fs::metadata(&ruta).unwrap().permissions().mode() & 0o777,
            0o600,
            "privado"
        );
        assert_eq!(leer_json(&ruta), Some(datos), "relectura");
        assert_eq!(leer_json(&carpeta.join("no")), None, "ausente");
        assert_eq!(
            std::fs::read_dir(carpeta.join("sub")).unwrap().count(),
            1,
            "sin temporales"
        );
        std::fs::remove_dir_all(carpeta).unwrap();
    }
}
