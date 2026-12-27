//! Volver a la versión anterior de un motor que siempre va con la última (`sin_frenos`): la parte de
//! `gestor_modelos/splash_automatico.py` que hace falta al encender un modelo. Volver es reparar,
//! no retener: la nueva no se veta y la pasada siguiente la intenta otra vez.

use std::io;
use std::os::unix::fs::symlink;
use std::path::{Path, PathBuf};

use serde_json::{Map, Value, json};

use super::{barra, procedencia, sin_frenos};
use crate::RutasBrida;

const AL_ENCENDER: &str = "no arrancó al encender un modelo";

/// `anotar_vuelta(mala, buena, motivo)`: la ficha del motor dice qué falló y con qué sigue.
///
/// # Errors
///
/// Los de [`barra::anotar`].
pub fn anotar_vuelta(rutas: &RutasBrida, motor: &str, mala: &str, buena: &str) -> io::Result<()> {
    let ahora = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs();
    let campos = Map::from_iter([
        ("instalada".to_owned(), Value::from(buena)),
        (
            "resultado".to_owned(),
            Value::from(format!("vuelta de {mala} a {buena}: {AL_ENCENDER}")),
        ),
        (
            "fallo".to_owned(),
            json!({"version": mala, "en": ahora, "motivo": AL_ENCENDER}),
        ),
    ]);
    barra::anotar(rutas, motor, campos)
}

/// `recuperar(motor, encender)`: el servicio de un modelo no arranca con la versión activa y se
/// intenta con la anterior. Si con ella sí, se queda y la ficha lo dice; si tampoco, no es culpa de
/// la versión y todo sigue como estaba. `encender` lo reinicia y dice si funciona. Un enlace que no
/// se puede cambiar deja las cosas como están.
pub fn recuperar(rutas: &RutasBrida, motor: &str, encender: impl FnOnce() -> bool) -> bool {
    if !sin_frenos(motor) {
        return false;
    }
    let raiz = Path::new(rutas.runtimes_dedicados()).join(motor);
    let (Some(mala), Some(buena)) = (enlace(&raiz, "actual"), enlace(&raiz, "anterior")) else {
        return false;
    };
    if mala == buena
        || !raiz.join(&buena).join("ORIGEN.txt").is_file()
        || procedencia::es_suya(&raiz, &[])
        || apuntar(&raiz, &buena).is_err()
    {
        return false;
    }
    if encender() {
        // La ficha es un aviso: sin ella el modelo funciona igual.
        let _ = anotar_vuelta(rutas, motor, &mala, &buena);
        return true;
    }
    let _ = apuntar(&raiz, &mala);
    false
}

fn enlace(raiz: &Path, cual: &str) -> Option<String> {
    std::fs::read_link(raiz.join(cual))
        .ok()?
        .into_os_string()
        .into_string()
        .ok()
}

/// `apuntar("actual", version)`: un enlace nuevo que sustituye al que hay de una vez.
fn apuntar(raiz: &Path, version: &str) -> io::Result<()> {
    let temporal: PathBuf = raiz.join(".actual.tmp");
    if std::fs::symlink_metadata(&temporal).is_ok() {
        std::fs::remove_file(&temporal)?;
    }
    symlink(version, &temporal)?;
    std::fs::rename(&temporal, raiz.join("actual"))
}

#[cfg(test)]
mod tests {
    use std::path::Path;

    use super::{enlace, recuperar};
    use crate::apoyo_pruebas::{TempDir, rutas_prueba};
    use crate::motores::barra;

    fn con_splash(tmp: &TempDir) -> crate::RutasBrida {
        let rutas = rutas_prueba(&tmp.ruta);
        let raiz = Path::new(rutas.runtimes_dedicados()).join("splash");
        for version in ["1.9.1", "1.9.2"] {
            std::fs::create_dir_all(raiz.join(version)).expect("carpeta de la versión");
            let origen = format!(
                "Splash {version} (incoai/splash), asset splash-{version}-arm64-macos26.tar.gz sha256 {} \
                 (digest de la API de GitHub). Descargado el 2026-12-26.\n",
                "a".repeat(64)
            );
            std::fs::write(raiz.join(version).join("ORIGEN.txt"), origen).expect("ORIGEN.txt");
        }
        std::os::unix::fs::symlink("1.9.2", raiz.join("actual")).expect("actual");
        std::os::unix::fs::symlink("1.9.1", raiz.join("anterior")).expect("anterior");
        rutas
    }

    fn activa(rutas: &crate::RutasBrida) -> Option<String> {
        enlace(
            &Path::new(rutas.runtimes_dedicados()).join("splash"),
            "actual",
        )
    }

    #[test]
    fn si_con_la_anterior_funciona_se_queda_y_la_ficha_lo_dice() {
        let tmp = TempDir::nuevo("siempre-ultima");
        let rutas = con_splash(&tmp);
        assert!(recuperar(&rutas, "splash", || activa(&rutas).as_deref()
            == Some("1.9.1")));
        assert_eq!(activa(&rutas).as_deref(), Some("1.9.1"));
        let estado = barra::leer(&rutas).expect("estado de los motores");
        let ficha = estado.get("splash").expect("ficha de Splash");
        assert_eq!(ficha["fallo"]["version"], "1.9.2");
        assert_eq!(ficha["fallo"]["motivo"], "no arrancó al encender un modelo");
        assert_eq!(
            ficha["resultado"],
            "vuelta de 1.9.2 a 1.9.1: no arrancó al encender un modelo"
        );
    }

    #[test]
    fn si_tampoco_funciona_con_la_anterior_no_es_culpa_de_la_version() {
        let tmp = TempDir::nuevo("siempre-ultima-fallo");
        let rutas = con_splash(&tmp);
        assert!(!recuperar(&rutas, "splash", || false));
        assert_eq!(activa(&rutas).as_deref(), Some("1.9.2"));
        assert!(!recuperar(&rutas, "omlx", || unreachable!("otro motor")));
    }
}
