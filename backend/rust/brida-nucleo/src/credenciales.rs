//! `credenciales.py` en lo que se lee sin diálogos: la clave de Hugging Face o de Civitai del
//! llavero de inicio de sesión o, si no está, del archivo local de respaldo (`HF_TOKEN`,
//! `HUGGINGFACEHUB_API_TOKEN` o `CIVITAI_API_KEY`, en un archivo del usuario con modo 0600), y de
//! dónde sale cada una (`origen`) sin devolver su valor.
//!
//! En una prueba aislada nunca se ejecuta `/usr/bin/security`: el original solo lo permite contra
//! el llavero temporal de `GESTOR_TMP_PRUEBAS`, que no tiene la clave (y que el aislamiento de las
//! pruebas no deja abrir), así que el llavero no da nada y se lee la copia local. Donde el original
//! lanza (`RuntimeError` por un llavero no permitido) se deriva.

use std::io::BufReader;
use std::os::unix::fs::{MetadataExt as _, OpenOptionsExt as _, PermissionsExt as _};
use std::path::Path;
use std::process::{Command, Stdio};
use std::time::{Duration, Instant};

use crate::RutasBrida;
use crate::declaraciones;
use crate::estado::Fallo;
use crate::identidad;
use crate::primera_ejecucion::strip_py;
use crate::util;

/// `SECURITY`.
const SECURITY: &str = "/usr/bin/security";
/// `TIMEOUT`.
const TIMEOUT: &str = "/usr/bin/timeout";
/// `NO_EXISTE`: con lo que sale `security` cuando el elemento no está.
const NO_EXISTE: i32 = 44;
/// Un proveedor con clave propia (`VARIABLES_RESPALDO`).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[non_exhaustive]
pub enum Proveedor {
    /// Hugging Face.
    Hf,
    /// Civitai.
    Civitai,
}

impl Proveedor {
    /// `PROVEEDORES` de `estado_sistema`, en su orden.
    pub const TODOS: [Self; 2] = [Self::Hf, Self::Civitai];

    /// La clave con que lo nombra el original (`"hf"`, `"civitai"`).
    #[must_use]
    pub const fn clave(self) -> &'static str {
        match self {
            Self::Hf => "hf",
            Self::Civitai => "civitai",
        }
    }

    /// `SERVICIOS[cual]`: el sufijo del servicio en el llavero.
    const fn servicio(self) -> &'static str {
        match self {
            Self::Hf => "huggingface",
            Self::Civitai => "civitai",
        }
    }

    /// `VARIABLES_RESPALDO[cual]`.
    const fn variables(self) -> &'static [&'static str] {
        match self {
            Self::Hf => &["HF_TOKEN", "HUGGINGFACEHUB_API_TOKEN"],
            Self::Civitai => &["CIVITAI_API_KEY"],
        }
    }
}

/// `origen(cual)`: de dónde puede leer Brida la clave.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[non_exhaustive]
pub enum Origen {
    /// En el llavero.
    Llavero,
    /// Solo en el archivo de respaldo.
    Archivo,
    /// En ningún sitio.
    SinClave,
}

impl Origen {
    /// El texto del original (`llavero`, `archivo`, `sin_clave`).
    #[must_use]
    pub const fn texto(self) -> &'static str {
        match self {
            Self::Llavero => "llavero",
            Self::Archivo => "archivo",
            Self::SinClave => "sin_clave",
        }
    }
}

/// `realpath(a).startswith(realpath(b) + "/")`.
fn dentro(ruta: &str, base: &str) -> bool {
    ruta.starts_with(&format!("{}/", util::realpath(base)))
}

/// `_validar_llavero()`: `Ok(true)` si el original consultaría `security`, `Ok(false)` si es el
/// llavero temporal de una prueba (que no tiene la clave).
fn validar_llavero(rutas: &RutasBrida, llavero: &str) -> Result<bool, Fallo> {
    let ruta = util::realpath(llavero);
    let cuenta = rutas.home_canonico().trim_end_matches('/');
    let inicio = util::realpath(&format!("{cuenta}/Library/Keychains/login.keychain-db"));
    let firma = util::realpath(&format!(
        "{cuenta}/Library/Keychains/brida-firma.keychain-db"
    ));
    if rutas.aislado() {
        if ruta == inicio || ruta == firma {
            return Err(Fallo::Original);
        }
        let raiz = rutas
            .entorno()
            .var("GESTOR_TMP_PRUEBAS")
            .unwrap_or_default();
        let base = format!("{}/pruebas-gestor", rutas.tmp().trim_end_matches('/'));
        if raiz.is_empty() || !dentro(&util::realpath(raiz), &base) || !dentro(&ruta, raiz) {
            return Err(Fallo::Original);
        }
        return Ok(false);
    }
    let enlace = std::fs::symlink_metadata(llavero).is_ok_and(|m| m.file_type().is_symlink());
    if ruta != inicio || enlace {
        return Err(Fallo::Original);
    }
    Ok(true)
}

/// `_leer_llavero(cual)` fuera de las pruebas: `security find-generic-password` acotado a 3 s.
fn leer_llavero(
    rutas: &RutasBrida,
    llavero: &str,
    proveedor: Proveedor,
) -> Result<Option<String>, Fallo> {
    for prefijo in prefijos_llavero(rutas) {
        let servicio = format!("{prefijo}.{}", proveedor.servicio());
        match leer_servicio(llavero, &servicio)? {
            // Solo se mira en el anterior si en el vigente no hay ninguna.
            Consulta::NoExiste => {}
            Consulta::Clave(valor) => return Ok(Some(valor)),
            Consulta::SinRespuesta => return Ok(None),
        }
    }
    Ok(None)
}

/// `rutas.LLAVERO` y `rutas.LLAVERO_ANTERIOR`: dónde se guardan las claves y dónde pudo dejarlas una instalación anterior.
fn prefijos_llavero(rutas: &RutasBrida) -> Vec<String> {
    let vigente = identidad::identificador(rutas.entorno());
    if rutas.aislado() {
        return vec![format!("{vigente}-prueba")];
    }
    let anterior =
        identidad::anterior(rutas.entorno(), "aplicacion").filter(|otro| *otro != vigente);
    std::iter::once(vigente).chain(anterior).collect()
}

/// Lo que responde `security` sobre un servicio.
enum Consulta {
    /// La clave guardada.
    Clave(String),
    /// Sale con 44: no hay ningún elemento.
    NoExiste,
    /// No contestó a tiempo, está bloqueado o el elemento está vacío.
    SinRespuesta,
}

/// Una consulta a `security`, acotada a 3 s.
fn leer_servicio(llavero: &str, servicio: &str) -> Result<Consulta, Fallo> {
    let Ok(mut hijo) = Command::new(TIMEOUT)
        .args(["3", SECURITY, "find-generic-password", "-a", "token", "-s"])
        .arg(servicio)
        .args(["-w", llavero])
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .spawn()
    else {
        return Ok(Consulta::SinRespuesta);
    };
    // `subprocess.run(timeout=4)`: pasado el plazo, `TimeoutExpired` y ninguna clave.
    let limite = Instant::now() + Duration::from_secs(4);
    loop {
        match hijo.try_wait() {
            Ok(Some(_)) => break,
            Ok(None) if Instant::now() < limite => std::thread::sleep(Duration::from_millis(20)),
            _ => {
                let _ = hijo.kill();
                let _ = hijo.wait();
                return Ok(Consulta::SinRespuesta);
            }
        }
    }
    let Ok(salida) = hijo.wait_with_output() else {
        return Ok(Consulta::SinRespuesta);
    };
    if salida.status.code() == Some(NO_EXISTE) {
        return Ok(Consulta::NoExiste);
    }
    let texto = String::from_utf8(salida.stdout).map_err(|_| Fallo::Original)?;
    let valor = strip_py(&texto);
    Ok(if salida.status.success() && !valor.is_empty() {
        Consulta::Clave(valor.to_owned())
    } else {
        Consulta::SinRespuesta
    })
}

/// `_ruta_respaldo()`: el archivo de claves de la persona ([`declaraciones::archivo_de_claves`]) o,
/// en una prueba, `GESTOR_SECRETS_ENV` si queda dentro del espacio de pruebas. `None` donde `ruta_respaldo()` da la cadena vacía.
#[must_use]
pub fn ruta_respaldo(rutas: &RutasBrida) -> Option<String> {
    if rutas.prueba().is_none() {
        return Some(declaraciones::archivo_de_claves(rutas));
    }
    let valor = rutas.entorno().var_no_vacia("GESTOR_SECRETS_ENV")?;
    let real = util::realpath(valor);
    let base = util::realpath(rutas.nvme_pruebas());
    (real == base || real.starts_with(&format!("{base}/"))).then_some(real)
}

/// `secreto_local(nombre)`: la asignación `NOMBRE=valor` de un archivo regular del usuario con
/// modo 0600, sin seguir enlaces ni ejecutarlo.
fn secreto_local(ruta: &str, nombre: &str) -> Result<Option<String>, Fallo> {
    let Ok(archivo) = std::fs::OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_NOFOLLOW)
        .open(Path::new(ruta))
    else {
        return Ok(None);
    };
    let Ok(datos) = archivo.metadata() else {
        return Ok(None);
    };
    // SAFETY: `getuid` no tiene precondiciones.
    let uid = unsafe { libc::getuid() };
    if !datos.is_file() || datos.uid() != uid || datos.permissions().mode() & 0o7777 != 0o600 {
        return Ok(None);
    }
    let mut bruto = Vec::new();
    if std::io::Read::read_to_end(&mut BufReader::new(archivo), &mut bruto).is_err() {
        return Ok(None);
    }
    // El original decodifica por bloques y puede leer la clave antes de tropezar: se deriva.
    let texto = String::from_utf8(bruto).map_err(|_| Fallo::Original)?;
    let prefijo = format!("{nombre}=");
    // El modo texto de Python parte las líneas en `\n`, `\r\n` y `\r`.
    for linea in texto.split_inclusive(['\n', '\r']) {
        let Some(resto) = linea.strip_prefix(&prefijo) else {
            continue;
        };
        let mut valor = strip_py(resto);
        if valor.len() >= 2
            && (valor.starts_with('"') && valor.ends_with('"')
                || valor.starts_with('\'') && valor.ends_with('\''))
        {
            valor = valor.get(1..valor.len() - 1).unwrap_or_default();
        }
        return Ok((!valor.is_empty()).then(|| valor.to_owned()));
    }
    Ok(None)
}

/// Si el original puede consultar el llavero sin lanzar (`_validar_llavero`), como hace
/// `leer_proxy` en cada petición. Sin `GESTOR_TMP_PRUEBAS`, una prueba lee el proxy de un archivo:
/// lo resuelve el original.
///
/// # Errors
///
/// [`Fallo::Original`] donde el original lanza o lee la credencial de un archivo.
pub fn llavero_permitido(rutas: &RutasBrida) -> Result<(), Fallo> {
    if rutas.aislado() && rutas.entorno().var_no_vacia("GESTOR_TMP_PRUEBAS").is_none() {
        return Err(Fallo::Original);
    }
    validar_llavero(rutas, &llavero(rutas)).map(|_| ())
}

fn llavero(rutas: &RutasBrida) -> String {
    format!(
        "{}/Library/Keychains/login.keychain-db",
        rutas.home().trim_end_matches('/')
    )
}

/// `_clave_respaldo(cual)`: la primera variable de respaldo con valor.
fn clave_respaldo(rutas: &RutasBrida, proveedor: Proveedor) -> Result<Option<String>, Fallo> {
    let Some(ruta) = ruta_respaldo(rutas) else {
        return Ok(None);
    };
    for variable in proveedor.variables() {
        if let Some(valor) = secreto_local(&ruta, variable)? {
            return Ok(Some(valor));
        }
    }
    Ok(None)
}

/// `credenciales.leer("hf")`.
///
/// # Errors
///
/// [`Fallo::Original`] donde el original lanza (llavero no permitido) o lee algo que solo él
/// interpreta igual.
pub fn token(rutas: &RutasBrida) -> Result<Option<String>, Fallo> {
    let llavero = llavero(rutas);
    if validar_llavero(rutas, &llavero)?
        && let Some(valor) = leer_llavero(rutas, &llavero, Proveedor::Hf)?
    {
        return Ok(Some(valor));
    }
    clave_respaldo(rutas, Proveedor::Hf)
}

/// `origen(cual)`. El original ignora cualquier excepción del llavero (uno no permitido, una
/// salida que no se decodifica): esa consulta no da clave y se mira el respaldo.
///
/// # Errors
///
/// [`Fallo::Original`] si el respaldo no es UTF-8: el original puede leer la clave antes de
/// tropezar.
pub fn origen(rutas: &RutasBrida, proveedor: Proveedor) -> Result<Origen, Fallo> {
    let llavero = llavero(rutas);
    let en_llavero = matches!(validar_llavero(rutas, &llavero), Ok(true))
        && matches!(leer_llavero(rutas, &llavero, proveedor), Ok(Some(_)));
    if en_llavero {
        return Ok(Origen::Llavero);
    }
    Ok(if clave_respaldo(rutas, proveedor)?.is_some() {
        Origen::Archivo
    } else {
        Origen::SinClave
    })
}

/// `respaldo_activo(cual)`: si el archivo de secretos todavía entrega una clave.
///
/// # Errors
///
/// Los de [`origen`].
pub fn respaldo_activo(rutas: &RutasBrida, proveedor: Proveedor) -> Result<bool, Fallo> {
    Ok(clave_respaldo(rutas, proveedor)?.is_some())
}

#[cfg(test)]
mod pruebas {
    use super::*;

    fn escribir(ruta: &Path, texto: &str, modo: u32) {
        std::fs::write(ruta, texto).ok();
        std::fs::set_permissions(ruta, std::fs::Permissions::from_mode(modo)).ok();
    }

    #[test]
    fn el_respaldo_exige_0600_y_quita_comillas() {
        let dir = crate::apoyo_pruebas::TempDir::nuevo("credencial-hf");
        let ruta = dir.ruta.join("secrets.env");
        let texto = "OTRO=x\rHF_TOKEN=\"hf_abc\" \nHUGGINGFACEHUB_API_TOKEN=y\n";
        escribir(&ruta, texto, 0o600);
        let r = ruta.to_string_lossy().into_owned();
        assert_eq!(
            secreto_local(&r, "HF_TOKEN").ok().flatten().as_deref(),
            Some("hf_abc"),
            "el valor sin comillas"
        );
        escribir(&ruta, texto, 0o644);
        assert_eq!(
            secreto_local(&r, "HF_TOKEN").ok().flatten(),
            None,
            "un archivo legible por otros no se usa"
        );
        escribir(&ruta, "HF_TOKEN=\n", 0o600);
        assert_eq!(
            secreto_local(&r, "HF_TOKEN").ok().flatten(),
            None,
            "un valor vacío es ninguna clave"
        );
    }
}
