//! Lo que la persona declara a mano en la configuración de Brida (`~/.config/brida`). Solo se lee.
//! Es la misma pieza que `gestor_modelos/declaraciones.py`.
//!
//! - `claves-respaldo.json`, `{"archivo": "<ruta>"}`: el archivo con sus claves, si no es
//!   `claves.env`.
//! - `apps-que-liberan.json`, `[{"proceso": "<ruta>", "aviso": "<nombre>"}]`: aplicaciones con motor
//!   propio que saben soltar su modelo. `proceso` es el ejecutable que lanza el motor y `aviso`, la
//!   notificación distribuida de macOS que la aplicación atiende. Sin ese archivo no se avisa a
//!   ninguna.
//!
//! Un archivo que no es del usuario, que otros pueden escribir o que es un enlace no cuenta: vale lo
//! mismo que no tenerlo.

use std::io::Read as _;
use std::os::unix::fs::{MetadataExt as _, OpenOptionsExt as _};

use serde_json::Value;

use crate::RutasBrida;

const CLAVES: &str = "claves.env";
const CLAVES_RESPALDO: &str = "claves-respaldo.json";
const APPS_QUE_LIBERAN: &str = "apps-que-liberan.json";
const TOPE_BYTES: u64 = 64 * 1024;
const TOPE_APPS: usize = 16;

/// Una aplicación que suelta su modelo cuando se le pide.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct App {
    /// El ejecutable que lanza su motor.
    pub proceso: String,
    /// La notificación distribuida que atiende.
    pub aviso: String,
}

impl App {
    /// La aplicación que contiene el ejecutable, `/Applications/Ejemplo.app`, si está dentro de una.
    #[must_use]
    pub fn paquete(&self) -> Option<&str> {
        let antes = self.proceso.find(".app/")?;
        (!self.proceso.get(..antes)?.ends_with('/'))
            .then(|| self.proceso.get(..antes + 4))
            .flatten()
    }

    /// El nombre con el que se habla de ella.
    #[must_use]
    pub fn nombre(&self) -> &str {
        let ruta = self.paquete().unwrap_or(&self.proceso);
        let ultimo = ruta.rsplit('/').next().unwrap_or(ruta);
        ultimo.strip_suffix(".app").unwrap_or(ultimo)
    }
}

fn leer(rutas: &RutasBrida, nombre: &str) -> Option<Value> {
    let archivo = std::fs::OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK)
        .open(format!("{}/{nombre}", rutas.config_dir()))
        .ok()?;
    let datos = archivo.metadata().ok()?;
    // SAFETY: `getuid` no tiene precondiciones.
    let uid = unsafe { libc::getuid() };
    if !datos.is_file()
        || datos.uid() != uid
        || datos.mode() & 0o022 != 0
        || datos.len() > TOPE_BYTES
    {
        return None;
    }
    let mut bruto = Vec::new();
    archivo.take(TOPE_BYTES + 1).read_to_end(&mut bruto).ok()?;
    serde_json::from_slice(&bruto).ok()
}

/// Una ruta absoluta y sin rodeos; `~/` es la carpeta del usuario.
fn ruta(rutas: &RutasBrida, valor: Option<&Value>) -> Option<String> {
    let valor = valor?.as_str()?;
    if valor.chars().any(|c| c < ' ') {
        return None;
    }
    let valor = valor.strip_prefix("~/").map_or_else(
        || valor.to_owned(),
        |resto| format!("{}/{resto}", rutas.home().trim_end_matches('/')),
    );
    valor
        .strip_prefix('/')?
        .split('/')
        .all(|parte| !matches!(parte, "" | "." | ".."))
        .then_some(valor)
}

/// Un nombre como `com.ejemplo.app.liberar`: sin espacios ni rutas, y nunca uno del sistema.
fn aviso_valido(aviso: &str) -> bool {
    aviso.len() <= 128
        && aviso.split('.').count() >= 3
        && aviso.split('.').all(|parte| {
            !parte.is_empty()
                && parte
                    .bytes()
                    .all(|b| b.is_ascii_alphanumeric() || b == b'_' || b == b'-')
        })
        && !aviso.to_ascii_lowercase().starts_with("com.apple.")
}

/// El archivo de claves declarado o, si no hay uno válido, `claves.env`.
#[must_use]
pub fn archivo_de_claves(rutas: &RutasBrida) -> String {
    leer(rutas, CLAVES_RESPALDO)
        .and_then(|datos| ruta(rutas, datos.get("archivo")))
        .unwrap_or_else(|| format!("{}/{CLAVES}", rutas.config_dir()))
}

/// Las aplicaciones declaradas, sin las filas que no valen.
#[must_use]
pub fn apps_que_liberan(rutas: &RutasBrida) -> Vec<App> {
    let Some(Value::Array(filas)) = leer(rutas, APPS_QUE_LIBERAN) else {
        return Vec::new();
    };
    filas
        .iter()
        .take(TOPE_APPS)
        .filter_map(|fila| {
            let aviso = fila.get("aviso")?.as_str()?;
            Some(App {
                proceso: ruta(rutas, fila.get("proceso"))?,
                aviso: aviso_valido(aviso).then(|| aviso.to_owned())?,
            })
        })
        .collect()
}

#[cfg(test)]
mod pruebas {
    use std::os::unix::fs::PermissionsExt as _;
    use std::path::Path;

    use super::*;
    use crate::apoyo_pruebas::{TempDir, rutas_prueba};

    fn escribir(rutas: &RutasBrida, nombre: &str, texto: &str, modo: u32) {
        std::fs::create_dir_all(rutas.config_dir()).expect("carpeta de configuración");
        let ruta = Path::new(rutas.config_dir()).join(nombre);
        std::fs::write(&ruta, texto).expect("escribir la declaración");
        std::fs::set_permissions(&ruta, std::fs::Permissions::from_mode(modo)).expect("permisos");
    }

    #[test]
    fn el_archivo_de_claves_es_el_declarado_o_el_de_brida() {
        let dir = TempDir::nuevo("declaraciones-claves");
        let rutas = rutas_prueba(&dir.ruta);
        let propio = format!("{}/claves.env", rutas.config_dir());
        assert_eq!(archivo_de_claves(&rutas), propio);
        escribir(
            &rutas,
            CLAVES_RESPALDO,
            r#"{"archivo": "~/mis claves/todas.env"}"#,
            0o600,
        );
        assert_eq!(
            archivo_de_claves(&rutas),
            format!(
                "{}/mis claves/todas.env",
                rutas.home().trim_end_matches('/')
            )
        );
        for malo in [
            r#"{"archivo": "relativa.env"}"#,
            r#"{"archivo": "/a/../b"}"#,
            r#"{"archivo": 3}"#,
            "[]",
            "{",
            r#"{"archivo": "/x/y.env", "n": NaN}"#,
            r#"{"archivo": "/x/y.env", "n": 1e999}"#,
            r#"{"archivo": "/x/\ud800.env"}"#,
        ] {
            escribir(&rutas, CLAVES_RESPALDO, malo, 0o600);
            assert_eq!(archivo_de_claves(&rutas), propio, "{malo}");
        }
        escribir(&rutas, CLAVES_RESPALDO, r#"{"archivo": "/x/y.env"}"#, 0o666);
        assert_eq!(archivo_de_claves(&rutas), propio, "otros pueden escribirlo");
        let ruta = Path::new(rutas.config_dir()).join(CLAVES_RESPALDO);
        let real = ruta.with_extension("real");
        std::fs::rename(&ruta, &real).expect("apartar la declaración");
        std::fs::set_permissions(&real, std::fs::Permissions::from_mode(0o600)).expect("permisos");
        std::os::unix::fs::symlink(&real, &ruta).expect("enlace");
        assert_eq!(archivo_de_claves(&rutas), propio, "es un enlace");
    }

    #[test]
    fn solo_se_avisa_a_las_apps_bien_declaradas() {
        let dir = TempDir::nuevo("declaraciones-apps");
        let rutas = rutas_prueba(&dir.ruta);
        assert!(apps_que_liberan(&rutas).is_empty(), "sin archivo, ninguna");
        let filas = r#"[{"proceso": "/Applications/Ejemplo.app/Contents/Resources/supervisor", "aviso": "com.ejemplo.app.liberar"},
            {"proceso": "supervisor", "aviso": "com.ejemplo.app.liberar"},
            {"proceso": "/x/y", "aviso": "com.apple.sistema.apagar"},
            {"proceso": "/x/y", "aviso": "con espacios.a.b"},
            {"proceso": "/x/y"}, 7]"#;
        escribir(&rutas, APPS_QUE_LIBERAN, filas, 0o600);
        let apps = apps_que_liberan(&rutas);
        assert_eq!(apps.len(), 1);
        let app = apps.first().expect("la bien declarada");
        assert_eq!(app.nombre(), "Ejemplo");
        assert_eq!(app.paquete(), Some("/Applications/Ejemplo.app"));
        escribir(&rutas, APPS_QUE_LIBERAN, filas, 0o622);
        assert!(
            apps_que_liberan(&rutas).is_empty(),
            "otros pueden escribirlo"
        );
    }
}
