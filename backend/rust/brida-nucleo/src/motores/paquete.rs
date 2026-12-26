//! Descarga y desempaquetado de los artefactos de un motor, y la comprobación de su procedencia
//! (`_descargar`, `_extraer_zip`, `_extraer_tar`, `_extraer_paquete`, `_uvx`,
//! `_verificar_atestacion_github` y `_verificar_attestacion_pypi` de `motores.py`).
//!
//! Todo falla cerrado: una descarga más grande de lo anunciado o con otro SHA-256, un paquete con
//! rutas que salen de su carpeta o una atestación que no se verifica son `SinMotor`.

use std::collections::BTreeMap;
use std::fs::{File, FileTimes};
use std::io::{Read, Write as _};
use std::os::unix::fs::{OpenOptionsExt as _, PermissionsExt as _};
use std::path::{Path, PathBuf};
use std::time::{Duration, SystemTime};

use serde_json::{Map, Value};
use sha2::{Digest as _, Sha256};

use super::compilar_regex;
use super::deteccion::entorno_instalacion;
use super::error::ErrorMotor;
use super::externo::{Ejecutor, OrdenExterna, en_path};
use super::instalar::Contexto;
use super::red::Red;
use super::resolucion;
use super::versiones::attestacion_pep740_esperada;
use crate::RutasBrida;

const BLOQUE: usize = 1 << 20;

/// `hashlib.sha256(datos).hexdigest()`.
pub fn sha256_hex(datos: &[u8]) -> String {
    hex(&Sha256::digest(datos))
}

/// Los bytes en hexadecimal en minúsculas (`hexdigest()`).
pub(crate) fn hex(bytes: &[u8]) -> String {
    bytes.iter().fold(String::with_capacity(64), |mut s, b| {
        use std::fmt::Write as _;
        let _ = write!(s, "{b:02x}");
        s
    })
}

/// Un fallo de E/S que en el original no es de dominio (`OSError`, `BadZipFile`, `ReadError`).
fn so(e: &std::io::Error) -> ErrorMotor {
    ErrorMotor::red(format!("[Errno] {e}"))
}

/// `tam * 1.05 + 1 MiB`, el máximo que se acepta de una descarga que anuncia `tam` bytes.
fn tope_descarga(tam: u64) -> u128 {
    u128::from(tam) * 105 / 100 + u128::from(1_u64 << 20)
}

/// Plazo para leer una descarga entera: una hora más lo que tardaría a 100 KB/s. El original solo
/// limita cada lectura a 60 s; esto evita cortar un runtime grande con una conexión lenta.
fn plazo_descarga(tam: u64) -> Duration {
    Duration::from_secs(3600_u64.saturating_add(tam / 100_000))
}

/// `_descargar(url, destino, sha256, tam)`: descarga `url` en `destino` calculando su SHA-256.
/// Con `sha256` lo exige igual; con `tam > 0` corta si llega más de lo anunciado. Devuelve la suma.
///
/// # Errors
///
/// `SinMotor` si la descarga crece de más o su suma no es la publicada; `Red` si falla la red o
/// la escritura.
pub fn descargar(
    red: &dyn Red,
    url: &str,
    destino: &Path,
    sha256: Option<&str>,
    tam: u64,
) -> Result<String, ErrorMotor> {
    let mut lector = red.abrir(url, plazo_descarga(tam))?;
    let mut archivo = File::create(destino).map_err(|e| so(&e))?;
    let mut h = Sha256::new();
    let mut n: u128 = 0;
    let mut bloque = vec![0_u8; BLOQUE];
    loop {
        let leidos = lector.read(&mut bloque).map_err(|e| so(&e))?;
        let Some(trozo) = bloque.get(..leidos) else {
            break;
        };
        if trozo.is_empty() {
            break;
        }
        h.update(trozo);
        archivo.write_all(trozo).map_err(|e| so(&e))?;
        n += u128::try_from(trozo.len()).unwrap_or(u128::MAX);
        if tam > 0 && n > tope_descarga(tam) {
            return Err(ErrorMotor::sin_motor(
                "la descarga es más grande de lo anunciado; se descarta",
            ));
        }
    }
    let suma = hex(&h.finalize());
    if let Some(esperada) = sha256
        && suma != esperada
    {
        return Err(ErrorMotor::sin_motor(format!(
            "la huella no es la publicada ({}… frente a {}…); no se instala",
            suma.get(..12).unwrap_or(&suma),
            esperada.get(..12).unwrap_or(esperada)
        )));
    }
    Ok(suma)
}

fn ruta_no_permitida(nombre: &str) -> ErrorMotor {
    ErrorMotor::sin_motor(format!(
        "el paquete trae una ruta no permitida ({nombre}); no se instala"
    ))
}

/// `".." in nombre.split("/")` o ruta absoluta.
fn nombre_inseguro(nombre: &str) -> bool {
    nombre.starts_with('/') || nombre.split('/').any(|p| p == "..")
}

/// La ruta relativa con la que `zipfile` extrae un miembro: sin partes vacías, «.» ni «..».
fn relativa_zip(nombre: &str) -> PathBuf {
    nombre
        .split('/')
        .filter(|p| !matches!(*p, "" | "." | ".."))
        .collect()
}

/// `_extraer_zip(archivo, destino)`: desempaqueta sin rutas absolutas, sin «..» y sin enlaces
/// simbólicos, y deja a cada archivo los permisos que trae.
///
/// # Errors
///
/// `SinMotor` con una ruta o un enlace no permitidos; `Red` si el zip no se puede leer o escribir.
pub fn extraer_zip(archivo: &Path, destino: &Path) -> Result<(), ErrorMotor> {
    let zip_mal = |e: zip::result::ZipError| ErrorMotor::red(format!("BadZipFile: {e}"));
    let mut z = zip::ZipArchive::new(File::open(archivo).map_err(|e| so(&e))?).map_err(zip_mal)?;
    let mut miembros = Vec::with_capacity(z.len());
    for i in 0..z.len() {
        let m = z.by_index_raw(i).map_err(zip_mal)?;
        let nombre = m.name().map_err(zip_mal)?.into_owned();
        let modo = m.unix_mode().unwrap_or(0);
        if nombre_inseguro(&nombre) || modo & 0o170_000 == 0o120_000 {
            return Err(ruta_no_permitida(&nombre));
        }
        miembros.push((nombre, modo));
    }
    for (i, (nombre, modo)) in miembros.iter().enumerate() {
        let ruta = destino.join(relativa_zip(nombre));
        if nombre.ends_with('/') {
            if !ruta.is_dir() {
                std::fs::create_dir_all(&ruta).map_err(|e| so(&e))?;
            }
            continue;
        }
        if let Some(padre) = ruta.parent() {
            std::fs::create_dir_all(padre).map_err(|e| so(&e))?;
        }
        let mut entrada = z.by_index(i).map_err(zip_mal)?;
        let mut salida = File::create(&ruta).map_err(|e| so(&e))?;
        std::io::copy(&mut entrada, &mut salida).map_err(|e| so(&e))?;
        let permisos = modo & 0o777;
        if permisos != 0 {
            std::fs::set_permissions(&ruta, std::fs::Permissions::from_mode(permisos))
                .map_err(|e| so(&e))?;
        }
    }
    Ok(())
}

/// Qué admite el tar de un motor: archivos, carpetas y enlaces simbólicos relativos.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Clase {
    Archivo,
    Carpeta,
    Enlace,
    Cabecera,
}

fn clase(tipo: tar::EntryType) -> Option<Clase> {
    match tipo {
        tar::EntryType::Regular | tar::EntryType::Continuous => Some(Clase::Archivo),
        tar::EntryType::Directory => Some(Clase::Carpeta),
        tar::EntryType::Symlink => Some(Clase::Enlace),
        tar::EntryType::XGlobalHeader
        | tar::EntryType::XHeader
        | tar::EntryType::GNULongName
        | tar::EntryType::GNULongLink => Some(Clase::Cabecera),
        _ => None,
    }
}

/// `os.path.normpath` de una ruta relativa: quita «.» y resuelve «..» sin tocar el disco.
fn normpath(ruta: &str) -> String {
    let mut partes: Vec<&str> = Vec::new();
    for p in ruta.split('/') {
        match p {
            "" | "." => {}
            ".." => {
                if partes.last().is_some_and(|u| *u != "..") {
                    partes.pop();
                } else {
                    partes.push("..");
                }
            }
            otro => partes.push(otro),
        }
    }
    if partes.is_empty() {
        ".".to_owned()
    } else {
        partes.join("/")
    }
}

/// El nombre de un miembro como lo ve `tarfile` (sin la «/» final de las carpetas).
fn nombre_tar(entrada: &tar::Entry<'_, impl Read>) -> String {
    let crudo = String::from_utf8_lossy(&entrada.path_bytes()).into_owned();
    crudo.trim_end_matches('/').to_owned()
}

fn abre_tar(archivo: &Path) -> Result<tar::Archive<flate2::read::GzDecoder<File>>, ErrorMotor> {
    Ok(tar::Archive::new(flate2::read::GzDecoder::new(
        File::open(archivo).map_err(|e| so(&e))?,
    )))
}

/// Un miembro ya comprobado del tar.
#[derive(Debug)]
struct Miembro {
    nombre: String,
    clase: Clase,
    enlace: String,
    modo: u32,
    fecha: u64,
}

/// Recorre el tar entero (como `getmembers()`) y aplica las reglas antes de extraer nada.
fn miembros_tar(archivo: &Path) -> Result<Vec<Miembro>, ErrorMotor> {
    let ilegible = |e: std::io::Error| ErrorMotor::red(format!("ReadError: {e}"));
    let mut tar = abre_tar(archivo)?;
    let mut lista = Vec::new();
    for entrada in tar.entries().map_err(ilegible)? {
        let mut entrada = entrada.map_err(ilegible)?;
        let tipo = clase(entrada.header().entry_type());
        if tipo == Some(Clase::Cabecera) {
            continue;
        }
        let nombre = nombre_tar(&entrada);
        let Some(c) = tipo.filter(|_| !nombre_inseguro(&nombre)) else {
            return Err(ruta_no_permitida(&nombre));
        };
        let enlace = entrada
            .link_name_bytes()
            .map_or_else(String::new, |b| String::from_utf8_lossy(&b).into_owned());
        if c == Clase::Enlace {
            let carpeta = nombre.rsplit_once('/').map_or("", |(c, _)| c);
            let objetivo = normpath(&format!("{carpeta}/{enlace}"));
            if enlace.starts_with('/') || objetivo.starts_with("..") {
                return Err(ErrorMotor::sin_motor(format!(
                    "el paquete trae un enlace que sale de él ({nombre}); no se instala"
                )));
            }
        }
        // Leer el contenido detecta un gzip truncado, como hace Python al recorrer los miembros.
        std::io::copy(&mut entrada, &mut std::io::sink()).map_err(ilegible)?;
        lista.push(Miembro {
            nombre,
            clase: c,
            enlace,
            modo: entrada.header().mode().unwrap_or(0o644),
            fecha: entrada.header().mtime().unwrap_or(0),
        });
    }
    Ok(lista)
}

/// Los permisos que deja el filtro `data` en un archivo: sin bits altos ni escritura de grupo u
/// otros; sin ejecución si el dueño no la tiene, y siempre lectura y escritura para el dueño.
pub(crate) fn modo_data(modo: u32) -> u32 {
    let mut modo = modo & 0o755;
    if modo & 0o100 == 0 {
        modo &= !0o111;
    }
    modo | 0o600
}

/// Pone la fecha de modificación (y acceso), como `os.utime`; sin error si no se puede, igual que
/// `tarfile` con `errorlevel=1`.
fn pon_fecha(ruta: &Path, segundos: u64) {
    let fecha = SystemTime::UNIX_EPOCH + Duration::from_secs(segundos);
    if let Ok(f) = File::open(ruta) {
        let _ = f.set_times(FileTimes::new().set_accessed(fecha).set_modified(fecha));
    }
}

/// ¿`ruta` (ya resuelta) queda dentro de `raiz`? El filtro `data` lo exige a cada miembro.
fn dentro(raiz: &Path, ruta: &Path) -> bool {
    let mut ancestro = ruta.to_path_buf();
    let mut resto = Vec::new();
    // Resuelve la parte que ya existe; lo que aún no existe no puede pasar por un enlace. Un enlace
    // roto cuenta como existente: no se resuelve y la comprobación falla cerrada.
    while ancestro.symlink_metadata().is_err() {
        let Some(nombre) = ancestro.file_name().map(std::ffi::OsStr::to_os_string) else {
            break;
        };
        resto.push(nombre);
        if !ancestro.pop() {
            break;
        }
    }
    let Ok(mut real) = ancestro.canonicalize() else {
        return false;
    };
    for n in resto.into_iter().rev() {
        real.push(n);
    }
    real.starts_with(raiz)
}

fn fuera(nombre: &str) -> ErrorMotor {
    ErrorMotor::red(format!("OutsideDestinationError: {nombre}"))
}

/// `_extraer_tar(archivo, destino)`: un `.tar.gz` de binarios sin rutas absolutas ni «..», solo con
/// archivos, carpetas y enlaces relativos que no salen del paquete; se extrae con las reglas del
/// filtro `data` de `tarfile`.
///
/// # Errors
///
/// `SinMotor` con una ruta o un enlace no permitidos; `Red` si el tar no se lee o no se escribe.
pub fn extraer_tar(archivo: &Path, destino: &Path) -> Result<(), ErrorMotor> {
    let miembros = miembros_tar(archivo)?;
    std::fs::create_dir_all(destino).map_err(|e| so(&e))?;
    let raiz = destino.canonicalize().map_err(|e| so(&e))?;
    let mut tar = abre_tar(archivo)?;
    let mut entradas = tar
        .entries()
        .map_err(|e| ErrorMotor::red(format!("ReadError: {e}")))?
        .filter_map(Result::ok)
        .filter(|e| clase(e.header().entry_type()) != Some(Clase::Cabecera));
    let mut carpetas = Vec::new();
    for m in &miembros {
        let mut entrada = entradas
            .next()
            .ok_or_else(|| ErrorMotor::red("ReadError: tar truncado"))?;
        let ruta = raiz.join(m.nombre.trim_start_matches('/'));
        if !dentro(&raiz, &ruta) {
            return Err(fuera(&m.nombre));
        }
        if let Some(padre) = ruta.parent() {
            std::fs::create_dir_all(padre).map_err(|e| so(&e))?;
        }
        match m.clase {
            Clase::Carpeta => {
                if let Err(e) = std::fs::create_dir(&ruta)
                    && !ruta.is_dir()
                {
                    return Err(so(&e));
                }
                carpetas.push(m);
            }
            Clase::Archivo => {
                // Sin seguir enlaces: un miembro que repite el nombre de un enlace ya extraído no
                // escribe a través de él.
                let mut salida = std::fs::OpenOptions::new()
                    .write(true)
                    .create(true)
                    .truncate(true)
                    .custom_flags(libc::O_NOFOLLOW)
                    .open(&ruta)
                    .map_err(|e| so(&e))?;
                std::io::copy(&mut entrada, &mut salida).map_err(|e| so(&e))?;
                drop(salida);
                std::fs::set_permissions(&ruta, std::fs::Permissions::from_mode(modo_data(m.modo)))
                    .map_err(|e| so(&e))?;
                pon_fecha(&ruta, m.fecha);
            }
            Clase::Enlace => {
                let carpeta = ruta.parent().unwrap_or(&raiz);
                if !dentro(&raiz, &carpeta.join(&m.enlace)) {
                    return Err(fuera(&m.nombre));
                }
                if ruta.symlink_metadata().is_ok() {
                    std::fs::remove_file(&ruta).map_err(|e| so(&e))?;
                }
                // Sin fecha: `tarfile` no la cambia a través del enlace.
                std::os::unix::fs::symlink(&m.enlace, &ruta).map_err(|e| so(&e))?;
            }
            Clase::Cabecera => {}
        }
    }
    // Las carpetas, al final y de la más profunda a la más alta, como `extractall`.
    carpetas.sort_by(|a, b| b.nombre.cmp(&a.nombre));
    for m in carpetas {
        pon_fecha(&raiz.join(&m.nombre), m.fecha);
    }
    Ok(())
}

/// `_extraer_paquete(archivo, destino)`: tar si acaba en `.tar.gz` o `.tgz`; si no, zip.
///
/// # Errors
///
/// Los de [`extraer_tar`] y [`extraer_zip`].
pub fn extraer_paquete(archivo: &Path, destino: &Path) -> Result<(), ErrorMotor> {
    let nombre = archivo.to_string_lossy();
    if nombre.ends_with(".tar.gz") || nombre.ends_with(".tgz") {
        extraer_tar(archivo, destino)
    } else {
        extraer_zip(archivo, destino)
    }
}

/// `_FUENTES_NATIVAS`: fuentes que se compilan (C, C++, Cython, Rust, Fortran, CUDA, Swift, Go,
/// Zig…) y archivos de sus sistemas de construcción.
fn re_fuentes_nativas() -> &'static regex::Regex {
    static RE: std::sync::OnceLock<regex::Regex> = std::sync::OnceLock::new();
    RE.get_or_init(|| {
        compilar_regex(concat!(
            r"(?i)\.(c|cc|cpp|cxx|c\+\+|h|hh|hpp|hxx|pyx|pxd|pxi|rs|f|for|f77|f90|f95|m|mm|cu|cuh|swift|go|zig)$",
            r"|(^|/)(Cargo\.toml|CMakeLists\.txt|meson\.build|configure|Makefile)$",
        ))
    })
}

/// Las entradas de un sdist con la marca de si son enlaces o dispositivos.
fn entradas_sdist(ruta: &Path) -> Result<Vec<(String, bool)>, ErrorMotor> {
    if ruta.to_string_lossy().ends_with(".zip") {
        let zip_mal = |e: zip::result::ZipError| ErrorMotor::red(format!("BadZipFile: {e}"));
        let mut z = zip::ZipArchive::new(File::open(ruta).map_err(|e| so(&e))?).map_err(zip_mal)?;
        return (0..z.len())
            .map(|i| {
                let m = z.by_index_raw(i).map_err(zip_mal)?;
                Ok((m.name().map_err(zip_mal)?.into_owned(), false))
            })
            .collect();
    }
    let ilegible = |e: std::io::Error| ErrorMotor::red(format!("ReadError: {e}"));
    let mut tar = abre_tar(ruta)?;
    let mut lista = Vec::new();
    for entrada in tar.entries().map_err(ilegible)? {
        let entrada = entrada.map_err(ilegible)?;
        let tipo = entrada.header().entry_type();
        if tipo.is_pax_global_extensions()
            || tipo.is_pax_local_extensions()
            || tipo.is_gnu_longname()
            || tipo.is_gnu_longlink()
        {
            continue;
        }
        let raro = tipo.is_symlink()
            || tipo.is_hard_link()
            || tipo.is_character_special()
            || tipo.is_block_special()
            || tipo.is_fifo();
        lista.push((nombre_tar(&entrada), raro));
    }
    Ok(lista)
}

/// `sdist_python_puro(ruta)`: un sdist (`.tar.gz` o `.zip`) sin rutas absolutas ni «..», sin
/// enlaces ni dispositivos y sin fuentes nativas. Solo se leen tar comprimidos con gzip, que es
/// como se publican los sdist; uno con bzip2 o xz no se lee (el original sí lo abriría).
///
/// # Errors
///
/// `SinMotor` con una entrada no permitida o una fuente nativa; `Red` si no se puede leer.
pub fn sdist_python_puro(ruta: &Path) -> Result<(), ErrorMotor> {
    for (nombre, raro) in entradas_sdist(ruta)? {
        if raro || nombre.starts_with('/') || nombre.split('/').any(|p| p == "..") {
            let corto: String = nombre.chars().take(120).collect();
            return Err(ErrorMotor::sin_motor(format!(
                "el sdist trae una entrada no permitida: {corto}"
            )));
        }
        if re_fuentes_nativas().is_match(&nombre) {
            let base: String = nombre
                .rsplit('/')
                .next()
                .unwrap_or("")
                .chars()
                .take(80)
                .collect();
            return Err(ErrorMotor::sin_motor(format!(
                "el sdist no es Python puro (trae {base}); no se compila"
            )));
        }
    }
    Ok(())
}

/// `_uvx()`: `uvx` sano del manifiesto de dependencias (`base.ejecutable("uvx")`), con el humo y la
/// versión mínima de su pieza, igual que en Python.
///
/// # Errors
///
/// `SinMotor` si no hay `uvx` sano; [`ErrorMotor::Sistema`] si el manifiesto no se puede leer.
pub fn ruta_uvx(rutas: &RutasBrida) -> Result<PathBuf, ErrorMotor> {
    resolucion::ejecutable_declarado(rutas, "uvx")?
        .map(PathBuf::from)
        .ok_or_else(|| {
            ErrorMotor::sin_motor(
                "no encuentro uvx para verificar la atestación PEP 740 de la rueda",
            )
        })
}

fn texto(ruta: &Path) -> String {
    ruta.to_string_lossy().into_owned()
}

/// `_verificar_atestacion_github(repo, paquete)`: la atestación de procedencia del archivo ya
/// descargado, emitida para ese repositorio (`gh attestation verify`).
///
/// # Errors
///
/// `SinMotor` si no hay `gh`, si no responde en dos minutos o si la atestación no se verifica.
pub fn verificar_atestacion_github(
    ejecutor: &dyn Ejecutor,
    repo: &str,
    paquete: &Path,
) -> Result<(), ErrorMotor> {
    static VERSION: std::sync::OnceLock<regex::Regex> = std::sync::OnceLock::new();
    let gh = en_path("gh").unwrap_or_else(|| PathBuf::from("/opt/homebrew/bin/gh"));
    let carpeta = gh.parent().unwrap_or_else(|| Path::new("/"));
    let entorno = BTreeMap::from([
        (
            "PATH".to_owned(),
            format!("{}:/usr/bin:/bin", carpeta.to_string_lossy()),
        ),
        ("HOME".to_owned(), std::env::var("HOME").unwrap_or_default()),
    ]);
    let humo = OrdenExterna::new(
        vec![texto(&gh), "--version".to_owned()],
        Duration::from_secs(3),
    )
    .con_entorno(entorno);
    let humo = ejecutor.ejecutar(&humo).map_err(|f| {
        ErrorMotor::sin_motor(format!(
            "no se pudo comprobar GitHub CLI ({}); no se instala",
            f.clase
        ))
    })?;
    let texto_version = format!("{} {}", humo.stdout, humo.stderr);
    let reconocible = VERSION
        .get_or_init(|| {
            compilar_regex(
                r"(?:^|[^\d])(v?\d+(?:\.\d+){1,3}(?:[-+.]?[A-Za-z][0-9A-Za-z.-]{0,20})?)",
            )
        })
        .captures(&texto_version)
        .and_then(|capturas| capturas.get(1))
        .is_some_and(|coincidencia| {
            super::es_version_estable(coincidencia.as_str().trim_start_matches('v'))
        });
    if !humo.bien() || !reconocible {
        return Err(ErrorMotor::sin_motor(
            "GitHub CLI no confirmó una versión estable; no se instala",
        ));
    }
    let orden = OrdenExterna::new(
        vec![
            texto(&gh),
            "attestation".to_owned(),
            "verify".to_owned(),
            texto(paquete),
            "--repo".to_owned(),
            repo.to_owned(),
        ],
        Duration::from_secs(120),
    );
    let salida = ejecutor.ejecutar(&orden).map_err(|f| {
        ErrorMotor::sin_motor(format!(
            "no se pudo comprobar la atestación de GitHub ({}); no se instala",
            f.clase
        ))
    })?;
    if salida.bien() {
        Ok(())
    } else {
        Err(ErrorMotor::sin_motor(
            "la atestación de GitHub no se verificó; no se instala",
        ))
    }
}

/// `_verificar_attestacion_pypi(m, origen, ruta, al_progreso)`: la atestación PEP 740 de la rueda
/// ya descargada, con la identidad del repositorio oficial que declara el registro. Sin
/// `attestacion_pep740` no hay nada que comprobar. Las cachés de uv van a la carpeta de la fase en
/// curso (`_RAIZ_CACHE`) o, fuera de una fase, junto a la rueda.
///
/// # Errors
///
/// `SinMotor` si el registro la declara mal, si falta `uvx` o si la atestación no se verifica.
pub fn verificar_atestacion_pypi(
    ctx: &Contexto<'_>,
    m: &Map<String, Value>,
    origen: &Map<String, Value>,
    ruta: &Path,
) -> Result<(), ErrorMotor> {
    let nombre = m.get("nombre").and_then(Value::as_str).unwrap_or("");
    let Some(esperada) = attestacion_pep740_esperada(origen, nombre)? else {
        return Ok(());
    };
    ctx.progreso("verificando la atestación PEP 740 de la rueda (pypi-attestations)");
    let repositorio = esperada
        .get("repositorio")
        .and_then(Value::as_str)
        .unwrap_or("");
    let mut argv = vec![texto(&ruta_uvx(ctx.rutas)?)];
    argv.extend(
        [
            "--from",
            "pypi-attestations==0.0.32",
            "pypi-attestations",
            "verify",
            "pypi",
        ]
        .map(str::to_owned),
    );
    argv.extend([
        texto(ruta),
        "--repository".to_owned(),
        repositorio.to_owned(),
    ]);
    let raiz = ctx.raiz_cache.as_ref().map_or_else(
        || {
            ruta.parent()
                .and_then(Path::parent)
                .map_or_else(PathBuf::new, Path::to_path_buf)
        },
        PathBuf::from,
    );
    let mut entorno = entorno_instalacion(ctx.rutas, ctx.raiz_cache.as_deref())?;
    entorno.insert("UV_CACHE_DIR".to_owned(), texto(&raiz.join("uv")));
    let orden = OrdenExterna::new(argv, Duration::from_secs(600)).con_entorno(entorno);
    let salida = ctx.ejecutor.ejecutar(&orden).map_err(|f| f.como_error())?;
    if salida.bien() {
        return Ok(());
    }
    Err(ErrorMotor::sin_motor(format!(
        "{nombre}: la atestación PEP 740 no se verificó ({}); no se instala",
        salida.cola(300)
    )))
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn normpath_resuelve_como_python() {
        assert_eq!(normpath("lib/../x"), "x", "sube y baja");
        assert_eq!(normpath("lib/../../x"), "../x", "sale del paquete");
        assert_eq!(normpath("./a/./b/"), "a/b", "quita los puntos");
        assert_eq!(normpath("a/.."), ".", "vacío es «.»");
    }

    #[test]
    fn el_tope_de_descarga_es_un_cinco_por_ciento_mas_un_mib() {
        assert_eq!(
            tope_descarga(1000),
            1050 + (1 << 20),
            "redondea hacia abajo"
        );
    }

    fn tar_con(miembros: &[(&str, tar::EntryType, &str)], ruta: &Path) {
        let gz = flate2::write::GzEncoder::new(
            File::create(ruta).expect("crear el tar"),
            flate2::Compression::default(),
        );
        let mut t = tar::Builder::new(gz);
        for (nombre, tipo, dato) in miembros {
            let mut h = tar::Header::new_gnu();
            h.set_entry_type(*tipo);
            h.set_mode(0o644);
            if *tipo == tar::EntryType::Symlink {
                h.set_size(0);
                t.append_link(&mut h, nombre, dato).expect("enlace");
            } else {
                h.set_size(u64::try_from(dato.len()).expect("tamaño"));
                t.append_data(&mut h, nombre, dato.as_bytes())
                    .expect("archivo");
            }
        }
        t.into_inner().expect("cerrar").finish().expect("gzip");
    }

    #[test]
    fn un_archivo_no_se_escribe_a_traves_de_un_enlace_ya_extraido() {
        // Divergencia deliberada con `tarfile`, que sí escribiría en el destino del enlace roto.
        let base = std::env::temp_dir().join(format!("brida-paquete-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&base);
        std::fs::create_dir_all(&base).expect("carpeta");
        let tgz = base.join("p.tar.gz");
        tar_con(
            &[
                ("l", tar::EntryType::Symlink, "nada"),
                ("l", tar::EntryType::Regular, "x"),
            ],
            &tgz,
        );
        let destino = base.join("out");
        assert!(extraer_tar(&tgz, &destino).is_err(), "falla cerrado");
        assert!(
            !destino.join("nada").exists(),
            "no escribe a través del enlace"
        );
        let _ = std::fs::remove_dir_all(&base);
    }

    #[test]
    fn modo_data_quita_bits_peligrosos() {
        assert_eq!(modo_data(0o4777), 0o755, "sin setuid ni escritura ajena");
        assert_eq!(modo_data(0o644), 0o644, "sin cambios");
        assert_eq!(
            modo_data(0o055),
            0o644,
            "sin ejecución del dueño no hay ejecución"
        );
    }
}
