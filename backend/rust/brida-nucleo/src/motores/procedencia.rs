//! De quién es la versión activa de un motor o de una pieza (`gestor_modelos/procedencia.py`).
//!
//! Cada mantenedor deja un `ORIGEN.txt` en la carpeta de la versión que instala, dentro de la del
//! motor, y enlaza `actual` a ella. Cuenta su texto exacto (`procedencia_textos.json`), no el nombre
//! del archivo. Lo que no encaja en eso es de la persona: nada automático lo cambia.

use std::fs::File;
use std::io::Read as _;
use std::path::Path;
use std::sync::OnceLock;

use regex::Regex;
use serde_json::{Map, Value};

use super::desinstalados::pedido;
use super::{ErrorMotor, carpeta, compilar_regex, ruta_registro, versiones_propias};
use crate::{RutasBrida, idioma};

/// Lo que deja un mantenedor en la carpeta de cada versión que instala.
const ORIGEN: &str = "ORIGEN.txt";
/// Uno más que el tope del original: un archivo mayor no encaja con ningún texto.
const MAX_BYTES: u64 = 8193;

fn existe(ruta: &Path) -> bool {
    ruta.symlink_metadata().is_ok()
}

/// Los textos de todos los mantenedores, los mismos que usa el original.
fn textos() -> &'static [Regex] {
    static TEXTOS: OnceLock<Vec<Regex>> = OnceLock::new();
    TEXTOS.get_or_init(|| {
        let datos: Value = serde_json::from_str(include_str!(
            "../../../../gestor_modelos/procedencia_textos.json"
        ))
        .unwrap_or_default();
        datos["textos"]
            .as_array()
            .into_iter()
            .flatten()
            .filter_map(Value::as_str)
            .map(|patron| compilar_regex(&format!(r"\A(?:{patron})\z")))
            .collect()
    })
}

/// `_es_su_carpeta(version, carpeta)`: la carpeta lleva la etiqueta tal cual o solo su número, con o
/// sin «v»: `bun-v1.5.0` se instala en `v1.5.0`.
fn es_su_carpeta(version: &str, carpeta: &str) -> bool {
    let numero = version.trim_start_matches(|c: char| !c.is_ascii_digit());
    carpeta == version || carpeta.strip_prefix('v').unwrap_or(carpeta) == numero
}

fn leer_origen(ruta: &Path) -> Option<String> {
    if ruta.is_symlink() {
        return None;
    }
    let mut contenido = Vec::new();
    File::open(ruta)
        .ok()?
        .take(MAX_BYTES)
        .read_to_end(&mut contenido)
        .ok()?;
    String::from_utf8(contenido).ok()
}

/// `puesta_por_brida(carpeta)`: la instaló un mantenedor de Brida. Su texto tiene que ser de uno de
/// ellos y hablar de esta misma carpeta: una copia modificada con otro nombre conserva el de la
/// original.
pub fn puesta_por_brida(carpeta: &Path) -> bool {
    if carpeta.is_symlink() {
        return false;
    }
    let Some(texto) = leer_origen(&carpeta.join(ORIGEN)) else {
        return false;
    };
    let texto = texto.strip_suffix('\n').unwrap_or(&texto);
    let Some(partes) = textos().iter().find_map(|t| t.captures(texto)) else {
        return false;
    };
    let parte = |clave| partes.name(clave).map(|m| m.as_str());
    let de = |ruta: Option<&Path>| Some(ruta?.file_name()?.to_str()?.to_owned());
    let Some(version) = de(Some(carpeta)) else {
        return false;
    };
    if parte("nombre").is_some_and(|n| de(carpeta.parent()).as_deref() != Some(n)) {
        return false;
    }
    match parte("version") {
        Some(suya) => es_su_carpeta(suya, &version),
        None => parte("corto")
            .is_some_and(|c| version == format!("{}-{c}", parte("etiqueta").unwrap_or("c"))),
    }
}

/// `motivo_carpeta(nombre, carpeta)`: por qué no se instala una versión si su carpeta ya existe y es
/// de la persona.
pub fn motivo_carpeta(rutas: &RutasBrida, nombre: &str, carpeta: &Path) -> Option<String> {
    if !existe(carpeta) || puesta_por_brida(carpeta) {
        return None;
    }
    let version = carpeta.file_name()?.to_string_lossy();
    Some(idioma::texto(
        "motor_carpeta_suya",
        idioma::resolver(rutas.entorno()),
        &[("nombre", nombre), ("version", &version)],
    ))
}

/// `es_suya(raiz, propias)`: la versión activa de esta carpeta es de la persona. `propias` son las
/// que Brida tiene anotadas en su registro. Con el enlace roto manda su forma: fuera de la carpeta
/// puede ser un disco desconectado; dentro, ya no hay nada.
pub fn es_suya(raiz: &Path, propias: &[String]) -> bool {
    let actual = raiz.join("actual");
    if !existe(&actual) {
        return false;
    }
    let Ok(destino) = actual.read_link() else {
        return true;
    };
    // Con la ruta entera es la misma carpeta.
    let Some(texto) = destino.strip_prefix(raiz).unwrap_or(&destino).to_str() else {
        return true;
    };
    let nombre = texto.strip_prefix("versiones/").unwrap_or(texto);
    if nombre.is_empty() || nombre.contains('/') || nombre == "." || nombre == ".." {
        return true;
    }
    let version = raiz.join(texto);
    existe(&version) && !propias.iter().any(|p| p == nombre) && !puesta_por_brida(&version)
}

/// `motivo(ident, raiz, nombre, propias)`: por qué no se cambia la versión activa; `None` si es de
/// Brida o si la persona ha pedido este motor.
pub fn motivo(
    rutas: &RutasBrida,
    ident: &str,
    raiz: &Path,
    nombre: &str,
    propias: &[String],
) -> Option<String> {
    (!pedido(rutas, ident) && es_suya(raiz, propias)).then(|| {
        idioma::texto(
            "motor_version_suya",
            idioma::resolver(rutas.entorno()),
            &[("nombre", nombre)],
        )
    })
}

/// `motivo_de(ident)`: lo mismo con la carpeta y las versiones que el registro le conoce.
///
/// # Errors
///
/// `SinMotor` si el campo `carpeta` del registro no es un nombre seguro.
pub fn motivo_de(
    rutas: &RutasBrida,
    reg: &Map<String, Value>,
    ident: &str,
) -> Result<Option<String>, ErrorMotor> {
    let Some(m) = reg.get(ident).and_then(Value::as_object) else {
        return Ok(None);
    };
    let campo = |clave| {
        m.get(clave)
            .and_then(Value::as_str)
            .filter(|v| !v.is_empty())
    };
    let nombre = campo("nombre").unwrap_or(ident);
    if campo("gestion") == Some("registro") {
        let raiz = carpeta(rutas, reg, ident)?;
        let propias = versiones_propias(rutas, ident);
        return Ok(motivo(rutas, ident, Path::new(&raiz), nombre, &propias));
    }
    if ident == "magnitude" {
        // Los lleva un nivel más abajo y el registro no lo dice.
        let base = match rutas.entorno().var("MAGNITUDE_RAIZ") {
            Some(raiz) if !raiz.is_empty() => raiz.to_owned(),
            _ => format!("{}/magnitude", rutas.runtimes_dedicados()),
        };
        return Ok(motivo(
            rutas,
            ident,
            &Path::new(&base).join("cli"),
            nombre,
            &[],
        ));
    }
    let raiz = campo("raiz").or_else(|| {
        campo("binario").and_then(|b| b.split_once("/actual/").map(|(antes, _)| antes))
    });
    Ok(raiz.and_then(|r| {
        motivo(
            rutas,
            ident,
            Path::new(&ruta_registro(rutas, r)),
            nombre,
            &[],
        )
    }))
}

#[cfg(test)]
mod pruebas {
    use std::fs;
    use std::os::unix::fs::symlink;

    use super::es_suya;

    #[test]
    fn solo_es_de_brida_un_enlace_a_una_version_suya_con_su_origen() {
        let raiz = std::env::temp_dir().join(format!("brida-procedencia-{}", std::process::id()));
        let _ = fs::remove_dir_all(&raiz);
        let compilada = |version: &str| {
            format!(
                "Qwegn {version} compilado desde el código fuente (commit {}) el 2026-12-08 con Swift version 6.4.2.\n",
                "a".repeat(40)
            )
        };
        for (carpeta, texto) in [
            ("1.0", compilada("v1.0")),
            ("versiones/v1", compilada("v1")),
            ("mi-rama", compilada("v1.0")), // copiada de la de Brida y modificada
            (
                "2.0",
                "mlx-serve v2.0 (yo/mlx-serve, commit abc) con un parche propio.\n".to_owned(),
            ),
        ] {
            fs::create_dir_all(raiz.join(carpeta)).expect("carpeta");
            fs::write(raiz.join(carpeta).join("ORIGEN.txt"), texto).expect("origen");
        }
        symlink("1.0", raiz.join("enlazada")).expect("enlace");
        assert!(!es_suya(&raiz, &[]), "sin versión activa");
        let entera = raiz.join("1.0").display().to_string();
        for (destino, suya) in [
            ("1.0", false),
            (entera.as_str(), false),
            ("versiones/v1", false),
            ("borrada", false),
            ("mi-rama", true),
            ("2.0", true),
            ("enlazada", true),
            ("../fuera", true),
            ("/disco-desconectado/build", true),
        ] {
            symlink(destino, raiz.join("actual")).expect("enlace");
            assert_eq!(es_suya(&raiz, &[]), suya, "{destino}");
            fs::remove_file(raiz.join("actual")).expect("quitar");
        }
        symlink("mi-rama", raiz.join("actual")).expect("enlace");
        assert!(
            !es_suya(&raiz, &["mi-rama".to_owned()]),
            "anotada en el registro"
        );
        fs::remove_file(raiz.join("actual")).expect("quitar");
        fs::create_dir(raiz.join("actual")).expect("carpeta");
        assert!(es_suya(&raiz, &[]), "una carpeta de verdad");
        fs::remove_dir_all(&raiz).expect("limpiar");
    }
}
