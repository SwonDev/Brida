//! Etiquetas, versiones, canales, congelaciones, identidad compuesta, notas de release, pines de
//! dependencias y comprobación de locks (`gestor_modelos/motores.py`).

use std::collections::BTreeMap;
use std::path::Path;
use std::sync::OnceLock;

use regex::Regex;
use serde_json::{Map, Value};
use unicode_normalization::UnicodeNormalization as _;

use super::compilar_regex;
use crate::motores::ErrorMotor;
use crate::posix;

/// Orígenes que `motor instalar` sabe instalar con integridad verificable.
pub const TIPOS_ORIGEN: [&str; 4] = ["github-release", "github-tag", "github-commit", "pypi"];

/// Motores que son un proyecto Python con su propio entorno.
pub const ENTORNO_PYTHON: [&str; 3] = ["github-tag", "github-commit", "pypi"];

/// Motor versionado por compilaciones `bNNN` publicadas como pre-release.
pub const VERSIONADO_COMPILACIONES: &str = "compilaciones";

/// Valores admitidos de la clave `versionado` del registro.
pub const VERSIONADOS_PERMITIDOS: [&str; 1] = [VERSIONADO_COMPILACIONES];

/// Canal estable (última versión estable publicada).
pub const CANAL_ESTABLE: &str = "estable";
/// Canal fijado a una versión exacta o commit.
pub const CANAL_FIJADA: &str = "fijada";
/// Canal móvil con suelo en la última versión verificada.
pub const CANAL_VERIFICADA: &str = "ultima-estable-verificada";
/// Canal congelado con motivo técnico documentado.
pub const CANAL_CONGELADA: &str = "congelada";
/// Lista cerrada de canales admitidos en `origen.canal`.
pub const CANALES: [&str; 4] = [
    CANAL_ESTABLE,
    CANAL_FIJADA,
    CANAL_VERIFICADA,
    CANAL_CONGELADA,
];

/// Mínimo de caracteres del motivo técnico de una congelación o descarte.
pub const MOTIVO_MINIMO: usize = 20;
/// Mínimo de caracteres de la condición de descongelación.
pub const CONDICION_MINIMA: usize = 10;
/// Límite de caracteres de las notas de una release de GitHub.
pub const MAX_NOTAS: usize = 8000;

fn re_nombre_seguro() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| compilar_regex(r"\A[A-Za-z0-9][A-Za-z0-9._+-]{0,127}\z"))
}

fn re_commit() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| compilar_regex(r"\A[0-9a-f]{40}\z"))
}

/// «-rN» es una revisión publicada de la misma versión.
fn re_version_estable() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| compilar_regex(r"\Av?[0-9]+(\.[0-9]+){1,3}(-r[0-9]{1,4})?\z"))
}

fn re_version_aceptable() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| {
        compilar_regex(r"\Av?[0-9]+(?:\.[0-9]+){1,3}(?:[-+.]?[A-Za-z][0-9A-Za-z.-]{0,20})?\z")
    })
}

fn re_pre_release() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| {
        compilar_regex(
            r"(?i)(?:[0-9](?:a|b|rc|alpha|beta|pre|preview|dev|nightly|canary)[0-9]*\z|[-+](?:a|b|rc|alpha|beta|pre|preview|dev|nightly|canary))",
        )
    })
}

fn re_prefijo_version_ci() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| compilar_regex(r"\A(?i)v?[0-9]+\."))
}

fn re_prefijo_digito() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| compilar_regex(r"\Av?[0-9]"))
}

fn re_numeros_version() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| compilar_regex(r"\Av?([0-9]+(?:\.[0-9]+)*)(?:-r([0-9]{1,4})\z)?"))
}

fn re_compilacion() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| {
        compilar_regex(r"\A(?:b|master-|[a-z]{2,20}-b)([0-9]{1,9})(?:-[0-9a-f]{7,40})?\z")
    })
}

fn re_sufijo_commit() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| compilar_regex(r"\A(v?[0-9][0-9.]*)-[0-9a-f]{7,40}\z"))
}

fn re_fecha() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| compilar_regex(r"\A([0-9]{4})-([0-9]{2})-([0-9]{2})\z"))
}

fn re_identidad_compuesta() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| {
        compilar_regex(
            r"\A(?P<base>[A-Za-z0-9][A-Za-z0-9._-]{0,80})(?P<sufijo>\+[A-Za-z0-9](?:[A-Za-z0-9.-]{0,20})?)\z",
        )
    })
}

fn re_sufijo_version() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| compilar_regex(r"\A[A-Za-z0-9][A-Za-z0-9.-]{0,20}\z"))
}

fn re_pin_dependencia() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| compilar_regex(r"\A([A-Za-z0-9][A-Za-z0-9._-]*)==([0-9][A-Za-z0-9.+!-]*)\z"))
}

fn re_sep_pep503() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| compilar_regex(r"[-_.]+"))
}

fn re_sha256() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| compilar_regex(r"\A[0-9a-f]{64}\z"))
}

fn re_repo_github_https() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| compilar_regex(r"\Ahttps://github\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+\z"))
}

fn re_requisito_lista() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| {
        compilar_regex(
            r"\A[A-Za-z0-9][A-Za-z0-9_.\-\[\],]{0,80}(==|>=|~=)[0-9][A-Za-z0-9.+!-]{0,40}(,<[0-9][A-Za-z0-9.+!-]{0,40})?\z",
        )
    })
}

fn re_requisito_version() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| {
        compilar_regex(
            r"\A([A-Za-z0-9][A-Za-z0-9_.\-\[\]]*)(==|>=|~=)([0-9][A-Za-z0-9.+!-]{0,40})(?:,<([0-9][A-Za-z0-9.+!-]{0,40}))?\z",
        )
    })
}

fn re_requisito_nombre() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| compilar_regex(r"\A([A-Za-z0-9][A-Za-z0-9_.\-\[\]]*)(==|>=|~=).*"))
}

fn re_lock_registro() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| {
        compilar_regex(
            r"\A(?:[A-Za-z0-9][A-Za-z0-9._-]{0,40}/)*[A-Za-z0-9][A-Za-z0-9._-]{0,80}\.lock\z",
        )
    })
}

fn re_lock_linea() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| {
        compilar_regex(r"\A([A-Za-z0-9][A-Za-z0-9._-]*)==([0-9][A-Za-z0-9.+!-]*)\s*\\?\z")
    })
}

fn re_extra() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| compilar_regex(r"\A[a-z0-9][a-z0-9_-]{0,40}\z"))
}

fn re_fijado() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| {
        compilar_regex(r"\A[A-Za-z0-9][A-Za-z0-9_.-]{0,80}==[0-9][A-Za-z0-9.+!-]{0,40}\z")
    })
}

fn re_paquete() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| compilar_regex(r"\A[A-Za-z0-9][A-Za-z0-9_.-]{0,80}\z"))
}

fn re_vcs() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| {
        compilar_regex(
            r"\A[A-Za-z0-9][A-Za-z0-9_.-]{0,80} @ git\+https://github\.com/[A-Za-z0-9_.-]{1,80}/[A-Za-z0-9_.-]{1,80}@[0-9a-f]{40}\z",
        )
    })
}

fn re_saltos_triples() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| compilar_regex(r"\n{3,}"))
}

fn re_markdown_notas() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| compilar_regex(r"(?m)^\s*#.*$|[#*`>_|\[\]]+|\([a-z]+://[^)]*\)"))
}

/// Comprueba si `valor` es un nombre seguro para formar parte de una ruta (`NOMBRE_SEGURO` y sin `..`).
pub fn es_nombre_seguro(valor: &str) -> bool {
    re_nombre_seguro().is_match(valor) && !valor.contains("..")
}

/// Valida que `valor` sea un nombre seguro para rutas; si no, [`ErrorMotor::SinMotor`].
///
/// # Errors
///
/// `SinMotor` si el valor no cumple `NOMBRE_SEGURO` o contiene `..`.
pub fn nombre_seguro<'a>(valor: &'a str, que: &str) -> Result<&'a str, ErrorMotor> {
    if !es_nombre_seguro(valor) {
        return Err(ErrorMotor::sin_motor(format!(
            "la release trae un {que} no válido para una ruta ('{valor}'); no se instala"
        )));
    }
    Ok(valor)
}

/// `NOMBRE_SEGURO.fullmatch(valor)` tal cual, sin la regla de `..` de [`es_nombre_seguro`].
pub(crate) fn casa_nombre_seguro(valor: &str) -> bool {
    re_nombre_seguro().is_match(valor)
}

/// `VERSION_ESTABLE.fullmatch(valor)` tal cual, sin [`etiqueta_estable`].
pub(crate) fn casa_version_estable(valor: &str) -> bool {
    re_version_estable().is_match(valor)
}

/// Si `valor` es un hash de commit Git de exactamente 40 hexadecimales en minúscula.
pub fn es_commit(valor: &str) -> bool {
    re_commit().is_match(valor)
}

/// Si `valor` es un SHA-256 de 64 hexadecimales en minúscula.
pub fn es_sha256(valor: &str) -> bool {
    re_sha256().is_match(valor)
}

/// Normaliza un nombre de paquete Python según PEP 503 (`[-_.]+` → `-`, minúsculas).
pub fn normalizar_paquete(nombre: &str) -> String {
    re_sep_pep503().replace_all(nombre, "-").to_lowercase()
}

/// `_es_pre_release(valor)`: marcador de pre-release solo si la etiqueta empieza por `v?\d`.
pub fn es_pre_release(valor: &str) -> bool {
    if !re_prefijo_digito().is_match(valor) {
        return false;
    }
    re_pre_release().is_match(valor)
}

/// `MARCA_NO_ESTABLE.search(etiqueta)` sin lookahead: busca un marcador `rc|alpha|beta|…` acotado
/// por inicio/fin o separadores `-`, `_`, `.`, `+`.
fn tiene_marca_no_estable(etiqueta: &str) -> bool {
    const PALABRAS_SEP: [&str; 9] = [
        "rc", "alpha", "beta", "pre", "preview", "dev", "nightly", "canary", "post",
    ];
    const PALABRAS_DIG: [&str; 4] = ["rc", "alpha", "beta", "dev"];
    let min = etiqueta.to_ascii_lowercase();
    let bytes = min.as_bytes();
    let es_sep = |b: u8| matches!(b, b'-' | b'_' | b'.' | b'+');
    for i in 0..bytes.len() {
        let tras_sep = i == 0 || es_sep(bytes[i - 1]);
        if tras_sep {
            for palabra in PALABRAS_SEP {
                if min[i..].starts_with(palabra) {
                    let mut fin = i + palabra.len();
                    while bytes.get(fin).is_some_and(u8::is_ascii_digit) {
                        fin += 1;
                    }
                    if fin == bytes.len() || es_sep(bytes[fin]) {
                        return true;
                    }
                }
            }
        }
        if bytes[i].is_ascii_digit() {
            let inicio = i + 1;
            for palabra in PALABRAS_DIG {
                if min.get(inicio..).is_some_and(|s| s.starts_with(palabra)) {
                    let mut fin = inicio + palabra.len();
                    while bytes.get(fin).is_some_and(u8::is_ascii_digit) {
                        fin += 1;
                    }
                    if fin == bytes.len() || es_sep(bytes[fin]) {
                        return true;
                    }
                }
            }
        }
    }
    false
}

/// `etiqueta_estable(etiqueta)` de `motores.py`.
pub fn etiqueta_estable(etiqueta: &str) -> bool {
    if re_prefijo_version_ci().is_match(etiqueta) {
        return re_version_estable().is_match(etiqueta);
    }
    !tiene_marca_no_estable(etiqueta)
}

/// `es_version_estable(version)`: formato numérico estable sin sufijos de pre-release.
pub fn es_version_estable(version: &str) -> bool {
    re_version_estable().is_match(version) && etiqueta_estable(version)
}

/// Si [`release_es_estable`] acepta releases marcadas como pre-release en GitHub.
#[non_exhaustive]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum AdmitePrerelease {
    /// Rechaza releases con `prerelease: true` (valor por defecto en Python).
    No,
    /// Admite releases con `prerelease: true` si la etiqueta es estable.
    Si,
}

/// Si [`version_del_canal`] admite versiones beta/pre-release.
#[non_exhaustive]
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum ModoCanal {
    /// Solo versiones estables (`VERSION_ESTABLE`).
    Estable,
    /// También pre-releases aceptables (`VERSION_ACEPTABLE`).
    ConBeta,
}

/// `release_es_estable(release, admite_prerelease)` de `motores.py`.
pub fn release_es_estable(release: &Value, admite: AdmitePrerelease) -> bool {
    let Some(obj) = release.as_object() else {
        return false;
    };
    let etiqueta = obj.get("tag_name").and_then(Value::as_str).unwrap_or("");
    let draft = crate::json_py::verdadero(obj.get("draft"));
    let prerelease = crate::json_py::verdadero(obj.get("prerelease"));
    let prerelease_ok = !prerelease || admite == AdmitePrerelease::Si;
    !draft && prerelease_ok && es_version_estable(etiqueta)
}

/// Clave de orden de versiones equivalente a `_clave_version(version)` de `motores.py`.
#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub struct ClaveVersion {
    /// Los hasta cuatro componentes numéricos principales, rellenados con ceros.
    pub numeros: [u64; 4],
    /// `0` si lleva marcador de pre-release, `1` si es estable.
    pub estabilidad: u8,
    /// Cadena original para desempate determinista.
    pub texto: String,
}

/// Número de una compilación numerada (`b12681`, `master-1221-9e2415c`, `prism-b12178-03ec600`).
fn numero_compilacion(version: &str) -> Option<u64> {
    re_compilacion().captures(version)?[1].parse().ok()
}

/// `COMPILACION.fullmatch(version)`: si `version` es una compilación numerada.
pub fn es_compilacion(version: &str) -> bool {
    numero_compilacion(version).is_some()
}

/// `_estable_o_compilacion(version)`: lo que puede ser la última verificada de un motor.
pub fn estable_o_compilacion(version: &str) -> bool {
    re_version_estable().is_match(version) || es_compilacion(version)
}

/// `_clave_version(version)` de `motores.py`. Una compilación va por su número.
pub fn clave_version(version: &str) -> ClaveVersion {
    if let Some(n) = numero_compilacion(version) {
        return ClaveVersion {
            numeros: [n, 0, 0, 0],
            estabilidad: 1,
            texto: version.to_owned(),
        };
    }
    let mut numeros = [0_u64; 4];
    if let Some(cap) = re_numeros_version().captures(version)
        && let Some(m) = cap.get(1)
    {
        for (i, parte) in m.as_str().split('.').take(4).enumerate() {
            if let Ok(n) = parte.parse::<u64>() {
                numeros[i] = n;
            }
        }
        // Una revisión «-rN» va detrás de su versión.
        if let Some(n) = cap.get(2).and_then(|r| r.as_str().parse().ok()) {
            numeros[3] = n;
        }
    }
    let estabilidad = u8::from(!re_pre_release().is_match(version));
    ClaveVersion {
        numeros,
        estabilidad,
        texto: version.to_owned(),
    }
}

/// `retrocede_de_previa(instalada, candidata)`.
pub fn retrocede_de_previa(instalada: &str, candidata: &str) -> bool {
    es_pre_release(instalada) && clave_version(candidata) < clave_version(instalada)
}

/// `_version_del_canal(version, modo)`.
pub fn version_del_canal(version: &str, modo: ModoCanal) -> bool {
    match modo {
        ModoCanal::ConBeta => re_version_aceptable().is_match(version),
        ModoCanal::Estable => re_version_estable().is_match(version),
    }
}

/// `_sin_v(version)`: quita una `v`/`V` inicial solo si va seguida de un dígito.
pub fn sin_v(version: &str) -> String {
    let bytes = version.as_bytes();
    if matches!(bytes.first(), Some(b'v' | b'V')) && bytes.get(1).is_some_and(u8::is_ascii_digit) {
        version[1..].to_owned()
    } else {
        version.to_owned()
    }
}

/// `nombre_version(etiqueta)`: `versiones/v0.3.4-b5f30899` → `0.3.4`.
pub fn nombre_version(etiqueta: &str) -> String {
    let recortada = etiqueta.trim_end_matches('/');
    let nombre = recortada.rsplit('/').next().unwrap_or("");
    let base = match re_sufijo_commit().captures(nombre) {
        Some(cap) => cap.get(1).map_or(nombre, |m| m.as_str()),
        None => nombre,
    };
    sin_v(base)
}

/// Número comparable de una etiqueta: compilación numerada o semver de 4 componentes.
#[non_exhaustive]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum NumeroVersion {
    /// Compilación numerada (llama.cpp, stable-diffusion.cpp).
    Compilacion(u64),
    /// Versión estable de hasta 4 componentes numéricos.
    Version([u64; 4]),
}

/// `_numero(etiqueta)` de `motores.py`.
pub fn numero_version(etiqueta: &str) -> Option<NumeroVersion> {
    let nombre = nombre_version(etiqueta);
    if let Some(n) = numero_compilacion(&nombre) {
        return Some(NumeroVersion::Compilacion(n));
    }
    if re_version_estable().is_match(&nombre) {
        return Some(NumeroVersion::Version(clave_version(&nombre).numeros));
    }
    None
}

/// `es_posterior(nueva, instalada)`: `None` si las etiquetas no son comparables.
pub fn es_posterior(nueva: &str, instalada: &str) -> Option<bool> {
    match (numero_version(nueva)?, numero_version(instalada)?) {
        (NumeroVersion::Compilacion(a), NumeroVersion::Compilacion(b)) => Some(a > b),
        (NumeroVersion::Version(a), NumeroVersion::Version(b)) => Some(a > b),
        _ => None,
    }
}

/// El `prefijo_etiqueta` del origen, o la cadena vacía.
pub(crate) fn prefijo_etiqueta(origen: &Map<String, Value>) -> &str {
    origen
        .get("prefijo_etiqueta")
        .and_then(Value::as_str)
        .unwrap_or("")
}

/// `_nombre_etiqueta(origen, version)`: con su prefijo y con `v` si es una estable sin ella.
pub(crate) fn nombre_etiqueta(origen: &Map<String, Value>, version: &str) -> String {
    let v = if version.starts_with('v') || !casa_version_estable(version) {
        ""
    } else {
        "v"
    };
    format!("{}{v}{version}", prefijo_etiqueta(origen))
}

/// `_version_de_etiqueta(origen, etiqueta)`: retira `origen.prefijo_etiqueta` si existe.
pub fn version_de_etiqueta(origen: Option<&Map<String, Value>>, etiqueta: &str) -> String {
    let prefijo = origen.map_or("", prefijo_etiqueta);
    etiqueta
        .strip_prefix(prefijo)
        .unwrap_or(etiqueta)
        .to_owned()
}

/// `_fecha_iso(valor, que)`: valida una fecha real del calendario `AAAA-MM-DD`.
///
/// # Errors
///
/// `SinMotor` si el valor no es texto con formato `AAAA-MM-DD` o no es una fecha real.
pub fn fecha_iso(valor: Option<&Value>, que: &str) -> Result<Option<String>, ErrorMotor> {
    let Some(valor) = valor else {
        return Ok(None);
    };
    if valor.is_null() {
        return Ok(None);
    }
    let Some(texto) = valor.as_str() else {
        return Err(ErrorMotor::sin_motor(format!(
            "{que} es una fecha AAAA-MM-DD"
        )));
    };
    let Some(cap) = re_fecha().captures(texto) else {
        return Err(ErrorMotor::sin_motor(format!(
            "{que} es una fecha AAAA-MM-DD"
        )));
    };
    let anio: i16 = cap[1].parse().unwrap_or(0);
    let mes: i8 = cap[2].parse().unwrap_or(0);
    let dia: i8 = cap[3].parse().unwrap_or(0);
    if jiff::civil::Date::new(anio, mes, dia).is_err() {
        return Err(ErrorMotor::sin_motor(format!(
            "{que} no es una fecha real del calendario: '{texto}'"
        )));
    }
    Ok(Some(texto.to_owned()))
}

/// `canal(origen)`: canal efectivo del origen, con migración en memoria de entradas antiguas.
///
/// # Errors
///
/// `SinMotor` si `origen.canal` contiene un valor desconocido.
pub fn canal(origen: Option<&Map<String, Value>>) -> Result<&'static str, ErrorMotor> {
    let Some(origen) = origen else {
        return Ok(CANAL_ESTABLE);
    };
    if let Some(valor) = origen.get("canal")
        && !valor.is_null()
    {
        if let Some(texto) = valor.as_str()
            && let Some(&encontrado) = CANALES.iter().find(|&&c| c == texto)
        {
            return Ok(encontrado);
        }
        return Err(ErrorMotor::sin_motor(format!(
            "origen.canal desconocido: {}; admitidos: {}",
            repr_valor(valor),
            CANALES.join(", ")
        )));
    }
    if let Some(cong) = origen.get("congelada")
        && !cong.is_null()
        && cong != &Value::Bool(false)
    {
        return Ok(CANAL_CONGELADA);
    }
    if origen.get("version_fijada").is_some_and(|v| !v.is_null()) {
        let tipo = origen.get("tipo").and_then(Value::as_str);
        return Ok(if matches!(tipo, Some("github-release" | "github-tag")) {
            CANAL_VERIFICADA
        } else {
            CANAL_FIJADA
        });
    }
    Ok(CANAL_ESTABLE)
}

/// Representación textual breve de un `Value` para mensajes de error estilo Python.
pub(crate) fn repr_valor(valor: &Value) -> String {
    match valor {
        Value::String(s) => format!("'{s}'"),
        Value::Null => "None".to_owned(),
        Value::Bool(true) => "True".to_owned(),
        Value::Bool(false) => "False".to_owned(),
        otro => otro.to_string(),
    }
}

/// `_motivo_localizado(valor)`: el motivo en `codigo` y, para medirlo, el texto en español.
/// `{es, en, zh}` exige los tres idiomas; un texto suelto vale tal cual.
fn motivo_localizado<'a>(valor: Option<&'a Value>, codigo: &str) -> Option<(&'a str, &'a str)> {
    match valor? {
        Value::String(t) => Some((t, t)),
        Value::Object(m) => {
            let en = |clave: &str| {
                m.get(clave)
                    .and_then(Value::as_str)
                    .filter(|t| !t.trim().is_empty())
            };
            let (espanol, ingles, chino) = (en("es")?, en("en")?, en("zh")?);
            let elegido = match codigo {
                "en" => ingles,
                "zh-Hans" => chino,
                _ => espanol,
            };
            Some((elegido, espanol))
        }
        _ => None,
    }
}

/// `congelacion(origen)`: motivo estructurado de una congelación en el idioma `codigo`, o `None`.
///
/// # Errors
///
/// `SinMotor` si falta motivo técnico o algún campo auxiliar (`desde`, `condicion`, `responsable`)
/// no cumple el esquema.
pub fn congelacion(
    origen: Option<&Map<String, Value>>,
    codigo: &str,
) -> Result<Option<Map<String, Value>>, ErrorMotor> {
    motivo_estructurado(origen, "congelada", codigo)
}

/// `congelacion(origen, "fijacion")`: por qué un motor sigue un pin exacto, o `None`.
///
/// # Errors
///
/// Los de [`congelacion`].
pub fn fijacion(
    origen: Option<&Map<String, Value>>,
    codigo: &str,
) -> Result<Option<Map<String, Value>>, ErrorMotor> {
    motivo_estructurado(origen, "fijacion", codigo)
}

fn motivo_estructurado(
    origen: Option<&Map<String, Value>>,
    clave: &str,
    codigo: &str,
) -> Result<Option<Map<String, Value>>, ErrorMotor> {
    let Some(valor) = origen.and_then(|o| o.get(clave)) else {
        return Ok(None);
    };
    if valor.is_null() || valor == &Value::Bool(false) {
        return Ok(None);
    }
    let datos_obj;
    let datos = match valor {
        Value::Object(mapa) => Some(mapa),
        Value::String(texto) => {
            let mut m = Map::new();
            m.insert("motivo".to_owned(), Value::String(texto.clone()));
            datos_obj = m;
            Some(&datos_obj)
        }
        _ => None,
    };
    let motivo = motivo_localizado(datos.and_then(|d| d.get("motivo")), codigo)
        .map(|(motivo, espanol)| (motivo.trim(), espanol.trim()))
        .filter(|(_, espanol)| espanol.chars().count() >= MOTIVO_MINIMO);
    let Some((motivo, _)) = motivo else {
        return Err(ErrorMotor::sin_motor(format!(
            "origen.{clave} exige un motivo técnico documentado ({{\"motivo\": «…»}}); \
             no se mueve este motor"
        )));
    };
    let desde = fecha_iso(
        datos.and_then(|d| d.get("desde")),
        &format!("origen.{clave}.desde"),
    )?;
    let condicion = match datos.and_then(|d| d.get("condicion")) {
        None | Some(Value::Null) => None,
        Some(Value::String(c)) if c.trim().chars().count() >= CONDICION_MINIMA => {
            Some(c.trim().to_owned())
        }
        _ => {
            return Err(ErrorMotor::sin_motor(format!(
                "origen.{clave}.condicion, si está, explica cómo se descongela \
                 (mínimo {CONDICION_MINIMA} caracteres)"
            )));
        }
    };
    let responsable = match datos.and_then(|d| d.get("responsable")) {
        None | Some(Value::Null) => None,
        Some(Value::String(r)) if !r.trim().is_empty() => Some(r.trim().to_owned()),
        _ => {
            return Err(ErrorMotor::sin_motor(format!(
                "origen.{clave}.responsable, si está, no puede estar vacío"
            )));
        }
    };
    let mut salida = Map::new();
    salida.insert("motivo".to_owned(), Value::from(motivo));
    salida.insert("desde".to_owned(), desde.map_or(Value::Null, Value::String));
    salida.insert(
        "condicion".to_owned(),
        condicion.map_or(Value::Null, Value::String),
    );
    salida.insert(
        "responsable".to_owned(),
        responsable.map_or(Value::Null, Value::String),
    );
    Ok(Some(salida))
}

/// `congelada(origen)`: el motivo documentado de la congelación, o `None`.
///
/// # Errors
///
/// Los de [`congelacion`].
pub fn congelada(
    origen: Option<&Map<String, Value>>,
    codigo: &str,
) -> Result<Option<String>, ErrorMotor> {
    Ok(congelacion(origen, codigo)?.as_ref().and_then(texto_motivo))
}

fn texto_motivo(datos: &Map<String, Value>) -> Option<String> {
    datos
        .get("motivo")
        .and_then(Value::as_str)
        .map(str::to_owned)
}

/// `esta_fijado(m)`: si el motor se queda en una versión exacta en vez de seguir la última estable.
///
/// # Errors
///
/// `SinMotor` si el origen no declara un canal válido.
pub fn esta_fijado(m: &Map<String, Value>) -> Result<bool, ErrorMotor> {
    let origen = m.get("origen").and_then(Value::as_object);
    if matches!(canal(origen)?, CANAL_FIJADA | CANAL_CONGELADA) {
        return Ok(true);
    }
    let exacta = m
        .get("mantenimiento")
        .and_then(|x| x.get("version"))
        .filter(|v| !v.is_null());
    Ok(
        m.get("gestion").and_then(Value::as_str) == Some("actualizador")
            && exacta.is_some_and(|v| v.as_str() != Some("ultima_estable")),
    )
}

/// `motivo_fijacion(m)`: por qué el motor no sigue la última versión, en el idioma `codigo`.
///
/// # Errors
///
/// Los de [`congelacion`].
pub fn motivo_fijacion(m: &Map<String, Value>, codigo: &str) -> Result<Option<String>, ErrorMotor> {
    let origen = m.get("origen").and_then(Value::as_object);
    let datos = match congelacion(origen, codigo)? {
        Some(datos) => Some(datos),
        None => fijacion(origen, codigo)?,
    };
    Ok(datos.as_ref().and_then(texto_motivo))
}

/// `sin_servidor(m)`: por qué el motor se puede instalar pero todavía no sirve para conversar, en el
/// idioma `codigo`; `None` si sirve.
pub fn sin_servidor(m: &Map<String, Value>, codigo: &str) -> Option<String> {
    let motivo = m.get("sin_servidor")?.get("motivo");
    motivo_localizado(motivo, codigo).map(|(elegido, _)| elegido.to_owned())
}

/// `base_identidad(version)`: `c-8db7003+t2.15` → `c-8db7003`; lo demás, igual.
pub fn base_identidad(version: &str) -> &str {
    match re_identidad_compuesta().captures(version) {
        Some(cap) => cap.name("base").map_or(version, |m| m.as_str()),
        None => version,
    }
}

/// `identidad_version(m, base)`: añade `+sufijo_version` si el registro lo declara.
///
/// # Errors
///
/// `SinMotor` si `origen.sufijo_version` está presente y mal formado.
pub fn identidad_version(m: &Map<String, Value>, base: &str) -> Result<String, ErrorMotor> {
    let sufijo = m
        .get("origen")
        .and_then(Value::as_object)
        .and_then(|o| o.get("sufijo_version"));
    match sufijo {
        None | Some(Value::Null) => Ok(base.to_owned()),
        Some(Value::String(s)) if s.is_empty() => Ok(base.to_owned()),
        Some(Value::String(s)) if re_sufijo_version().is_match(s) => Ok(format!("{base}+{s}")),
        _ => {
            let nombre = m.get("nombre").and_then(Value::as_str).unwrap_or(base);
            Err(ErrorMotor::sin_motor(format!(
                "{nombre}: origen.sufijo_version no es un sufijo de versión válido"
            )))
        }
    }
}

/// `pines_dependencias(m)`: paquetes con versión exacta (`==`) en `origen.requisitos_lista`.
pub fn pines_dependencias(m: &Map<String, Value>) -> BTreeMap<String, String> {
    let mut res = BTreeMap::new();
    let Some(lista) = m
        .get("origen")
        .and_then(Value::as_object)
        .and_then(|o| o.get("requisitos_lista"))
        .and_then(Value::as_array)
    else {
        return res;
    };
    for item in lista {
        let linea = valor_como_texto(item);
        if let Some(cap) = re_pin_dependencia().captures(linea.trim()) {
            res.insert(normalizar_paquete(&cap[1]), cap[2].to_owned());
        }
    }
    res
}

/// `_pin_coincide(a, b)`: dos pines de la misma serie (`2.8` y `2.8.0` coinciden).
pub fn pin_coincide(a: &str, b: &str) -> bool {
    let serie = |s: &str| s.split('.').take(2).collect::<Vec<_>>().join(".");
    serie(a) == serie(b)
}

/// `version_fijada_de(origen, nombre)`.
///
/// # Errors
///
/// `SinMotor` si el canal o la versión fijada incumplen las reglas del esquema.
pub fn version_fijada_de(
    origen: Option<&Map<String, Value>>,
    nombre: &str,
) -> Result<Option<String>, ErrorMotor> {
    let canal_m = canal(origen)?;
    if !matches!(canal_m, CANAL_FIJADA | CANAL_CONGELADA) {
        return Ok(None);
    }
    let Some(origen) = origen else {
        return Ok(None);
    };
    let valor = origen.get("version_fijada");
    let tipo = origen.get("tipo").and_then(Value::as_str);
    if valor.is_none_or(Value::is_null) && tipo == Some("github-commit") {
        return Ok(None);
    }
    let Some(texto) = valor.and_then(Value::as_str) else {
        return Err(ErrorMotor::sin_motor(format!(
            "{nombre}: version_fijada no es una versión estable"
        )));
    };
    if canal_m == CANAL_FIJADA {
        if !re_version_estable().is_match(texto) {
            return Err(ErrorMotor::sin_motor(format!(
                "{nombre}: el canal fijado solo admite una versión estable (semver); '{texto}' no lo es"
            )));
        }
        return Ok(Some(texto.to_owned()));
    }
    if re_version_estable().is_match(texto)
        || (re_nombre_seguro().is_match(texto) && !es_pre_release(texto))
    {
        return Ok(Some(texto.to_owned()));
    }
    Err(ErrorMotor::sin_motor(format!(
        "{nombre}: version_fijada no es una versión estable ni un pin exacto sin pre-release"
    )))
}

/// `ultima_verificada_de(origen, nombre)`.
///
/// # Errors
///
/// `SinMotor` si el valor no es una etiqueta segura, no es estable en el canal verificada o es
/// una pre-release.
pub fn ultima_verificada_de(
    origen: Option<&Map<String, Value>>,
    nombre: &str,
) -> Result<Option<String>, ErrorMotor> {
    let canal_m = canal(origen)?;
    let Some(origen) = origen else {
        return Ok(None);
    };
    let mut valor = origen.get("ultima_verificada").filter(|v| !v.is_null());
    if valor.is_none() && matches!(canal_m, CANAL_VERIFICADA | CANAL_FIJADA | CANAL_CONGELADA) {
        valor = origen.get("version_fijada").filter(|v| !v.is_null());
    }
    let Some(valor) = valor else {
        return Ok(None);
    };
    let Some(texto) = valor.as_str() else {
        return Err(ErrorMotor::sin_motor(format!(
            "{nombre}: ultima_verificada no es una etiqueta segura"
        )));
    };
    if !re_nombre_seguro().is_match(texto) {
        return Err(ErrorMotor::sin_motor(format!(
            "{nombre}: ultima_verificada no es una etiqueta segura"
        )));
    }
    if canal_m == CANAL_VERIFICADA && !estable_o_compilacion(texto) {
        return Err(ErrorMotor::sin_motor(format!(
            "{nombre}: ultima_verificada no es una versión estable para el canal «{CANAL_VERIFICADA}»"
        )));
    }
    if es_pre_release(texto) {
        return Err(ErrorMotor::sin_motor(format!(
            "{nombre}: ultima_verificada no puede ser una pre-release"
        )));
    }
    Ok(Some(sin_v(texto)))
}

/// `_canal_movil(m)`: si el motor sigue el canal `ultima-estable-verificada` sin congelación.
pub fn canal_movil(m: &Map<String, Value>) -> bool {
    let origen = m.get("origen").and_then(Value::as_object);
    canal(origen).is_ok_and(|c| c == CANAL_VERIFICADA)
        && congelada(origen, "es").is_ok_and(|motivo| motivo.is_none())
}

/// `descarte(entrada)`: descarte estructurado de una entrada del registro.
///
/// # Errors
///
/// `SinMotor` si el descarte carece de motivo técnico o tiene campos mal formados.
pub fn descarte(entrada: &Map<String, Value>) -> Result<Option<Map<String, Value>>, ErrorMotor> {
    let Some(valor) = entrada.get("descartado") else {
        return Ok(None);
    };
    if valor.is_null() || valor == &Value::Bool(false) {
        return Ok(None);
    }
    if valor == &Value::Bool(true) {
        let motivo = entrada
            .get("nota")
            .and_then(Value::as_str)
            .unwrap_or("")
            .trim();
        if motivo.chars().count() < MOTIVO_MINIMO {
            return Err(ErrorMotor::sin_motor(
                "descartado: un descarte antiguo necesita su nota como motivo (mínimo técnico)",
            ));
        }
        let mut salida = Map::new();
        salida.insert("motivo".to_owned(), Value::from(motivo));
        salida.insert("desde".to_owned(), Value::Null);
        salida.insert("responsable".to_owned(), Value::Null);
        return Ok(Some(salida));
    }
    let Some(obj) = valor.as_object() else {
        return Err(ErrorMotor::sin_motor(
            "descartado: objeto {motivo, desde, responsable} o true con nota",
        ));
    };
    let Some(motivo) = obj
        .get("motivo")
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|m| m.chars().count() >= MOTIVO_MINIMO)
    else {
        return Err(ErrorMotor::sin_motor(format!(
            "descartado.motivo: mínimo {MOTIVO_MINIMO} caracteres"
        )));
    };
    let desde = fecha_iso(obj.get("desde"), "descartado.desde")?;
    let responsable = match obj.get("responsable") {
        None | Some(Value::Null) => None,
        Some(Value::String(r)) if !r.trim().is_empty() => Some(r.trim().to_owned()),
        _ => {
            return Err(ErrorMotor::sin_motor(
                "descartado.responsable, si está, no puede estar vacío",
            ));
        }
    };
    let mut salida = Map::new();
    salida.insert("motivo".to_owned(), Value::from(motivo));
    salida.insert("desde".to_owned(), desde.map_or(Value::Null, Value::String));
    salida.insert(
        "responsable".to_owned(),
        responsable.map_or(Value::Null, Value::String),
    );
    Ok(Some(salida))
}

/// `notas_release(rel)`: notas de una release de GitHub como texto plano acotado y seguro.
pub fn notas_release(rel: &Value) -> Option<Map<String, Value>> {
    let obj = rel.as_object()?;
    let cuerpo = obj.get("body").and_then(Value::as_str).unwrap_or("");
    let limpio: String = cuerpo
        .replace("\r\n", "\n")
        .chars()
        .filter(|&c| c == '\n' || c == '\t' || c >= ' ')
        .collect();
    let colapsado = re_saltos_triples().replace_all(limpio.trim(), "\n\n");
    let texto: Option<String> = {
        let recortado: String = colapsado.chars().take(MAX_NOTAS).collect();
        (!recortado.is_empty()).then_some(recortado)
    };
    let url = obj
        .get("html_url")
        .and_then(Value::as_str)
        .filter(|u| u.starts_with("https://github.com/") && u.chars().count() <= 500)
        .map(str::to_owned);
    if texto.is_none() && url.is_none() {
        return None;
    }
    let titulo_crudo = obj
        .get("name")
        .filter(|v| crate::json_py::verdadero(Some(v)))
        .or_else(|| {
            obj.get("tag_name")
                .filter(|v| crate::json_py::verdadero(Some(v)))
        })
        .map_or_default(valor_como_texto);
    let titulo: Option<String> = {
        let recortado: String = titulo_crudo.chars().take(200).collect();
        (!recortado.is_empty()).then_some(recortado)
    };
    let fecha = obj
        .get("published_at")
        .and_then(Value::as_str)
        .map(str::to_owned);
    let mut mapa = Map::new();
    mapa.insert("fuente".to_owned(), Value::from("github"));
    mapa.insert(
        "titulo".to_owned(),
        titulo.map_or(Value::Null, Value::String),
    );
    mapa.insert("texto".to_owned(), texto.map_or(Value::Null, Value::String));
    mapa.insert("url".to_owned(), url.map_or(Value::Null, Value::String));
    mapa.insert("fecha".to_owned(), fecha.map_or(Value::Null, Value::String));
    Some(mapa)
}

/// Limpia las notas de una release en una sola línea de hasta 280 caracteres (usado en `release_estable`).
pub fn resumen_notas_release(rel: &Value) -> Option<String> {
    let texto = notas_release(rel)
        .and_then(|n| n.get("texto").and_then(Value::as_str).map(str::to_owned))
        .unwrap_or_default();
    let sin_md = re_markdown_notas().replace_all(&texto, " ");
    let nfc: String = sin_md
        .nfc()
        .filter(|&c| !es_caracter_descartado_notas(c))
        .collect();
    let colapsado = nfc.split_whitespace().collect::<Vec<_>>().join(" ");
    let recortado: String = colapsado.chars().take(280).collect();
    (!recortado.is_empty()).then_some(recortado)
}

/// Caracteres que `release_estable` filtra (categorías Unicode `So`, `Cf` y `Mn` tras NFC).
fn es_caracter_descartado_notas(c: char) -> bool {
    let cp = u32::from(c);
    matches!(
        cp,
        // Cf: controles de formato (soft hyphen, ZWJ, ZWNJ, marcas direccionales, BOM)
        0x00AD
            | 0x061C
            | 0x200B..=0x200F
            | 0x202A..=0x202E
            | 0x2060..=0x206F
            | 0xFEFF
            // Mn: marcas combinantes comunes y selectores de variación
            | 0x0300..=0x036F
            | 0x1AB0..=0x1AFF
            | 0x1DC0..=0x1DFF
            | 0x20D0..=0x20FF
            | 0xFE00..=0xFE0F
            | 0xFE20..=0xFE2F
            // So: símbolos varios, dingbats, emojis
            | 0x2190..=0x2BFF
            | 0x1F000..=0x1FAFF
    )
}

/// `sha256_rueda_fijada(origen, nombre, version)`. En el canal de la última estable el SHA-256 es el
/// de `ultima_verificada`: a otra `version` no le corresponde ninguno.
///
/// # Errors
///
/// `SinMotor` si `origen.sha256_rueda` existe y no es un SHA-256 de 64 hexadecimales.
pub fn sha256_rueda_fijada(
    origen: &Map<String, Value>,
    nombre: &str,
    version: Option<&str>,
) -> Result<Option<String>, ErrorMotor> {
    let Some(fijada) = origen.get("sha256_rueda") else {
        return Ok(None);
    };
    if fijada.is_null() {
        return Ok(None);
    }
    let Some(texto) = fijada.as_str() else {
        return Err(ErrorMotor::sin_motor(format!(
            "{nombre}: origen.sha256_rueda no es un sha256 de 64 hexadecimales"
        )));
    };
    let min = texto.to_lowercase();
    if !es_sha256(&min) {
        return Err(ErrorMotor::sin_motor(format!(
            "{nombre}: origen.sha256_rueda no es un sha256 de 64 hexadecimales"
        )));
    }
    if let Some(v) = version
        && canal(Some(origen))? == CANAL_VERIFICADA
        && ultima_verificada_de(Some(origen), nombre)? != Some(sin_v(v))
    {
        return Ok(None);
    }
    Ok(Some(min))
}

/// `attestacion_pep740_esperada(origen, nombre)`.
///
/// # Errors
///
/// `SinMotor` si `origen.attestacion_pep740` no es un objeto con `repositorio` HTTPS de GitHub.
pub fn attestacion_pep740_esperada(
    origen: &Map<String, Value>,
    nombre: &str,
) -> Result<Option<Map<String, Value>>, ErrorMotor> {
    let Some(att) = origen.get("attestacion_pep740") else {
        return Ok(None);
    };
    if att.is_null() {
        return Ok(None);
    }
    let Some(obj) = att.as_object() else {
        return Err(ErrorMotor::sin_motor(format!(
            "{nombre}: origen.attestacion_pep740 no es un objeto"
        )));
    };
    let repo = obj.get("repositorio").and_then(Value::as_str).unwrap_or("");
    if !re_repo_github_https().is_match(repo) {
        return Err(ErrorMotor::sin_motor(format!(
            "{nombre}: origen.attestacion_pep740.repositorio no es una URL de GitHub válida"
        )));
    }
    let mut salida = Map::new();
    salida.insert("repositorio".to_owned(), Value::from(repo));
    Ok(Some(salida))
}

/// `exigir_pin_release(m, info)`: comprueba `origen.sha256_fijado` para la versión dada.
///
/// # Errors
///
/// `SinMotor` si el digest publicado difiere del fijado en el registro.
pub fn exigir_pin_release(
    m: &Map<String, Value>,
    info: &Map<String, Value>,
) -> Result<(), ErrorMotor> {
    let version = info.get("version").and_then(Value::as_str).unwrap_or("");
    let clave = sin_v(version);
    let fijada = m
        .get("origen")
        .and_then(Value::as_object)
        .and_then(|o| o.get("sha256_fijado"))
        .and_then(Value::as_object)
        .and_then(|mapa| mapa.get(&clave))
        .and_then(Value::as_str)
        .filter(|s| !s.is_empty());
    if let Some(fijada) = fijada {
        let publicado = info
            .get("sha256")
            .and_then(Value::as_str)
            .unwrap_or("")
            .to_lowercase();
        if publicado != fijada {
            let nombre = m.get("nombre").and_then(Value::as_str).unwrap_or("");
            return Err(ErrorMotor::sin_motor(format!(
                "{nombre} {version}: el SHA-256 publicado no coincide con el fijado en el \
                 registro; no se instala"
            )));
        }
    }
    Ok(())
}

/// `requisitos_lista(m)`: valida y devuelve `origen.requisitos_lista`.
///
/// # Errors
///
/// `SinMotor` si la lista está vacía o alguna línea no tiene versión fijada/acotada.
pub fn requisitos_lista(m: &Map<String, Value>) -> Result<Vec<String>, ErrorMotor> {
    let lista = m
        .get("origen")
        .and_then(Value::as_object)
        .and_then(|o| o.get("requisitos_lista"))
        .and_then(Value::as_array);
    let Some(lista) = lista.filter(|l| !l.is_empty()) else {
        return Err(ErrorMotor::sin_motor(
            "requisitos_lista: cada línea, un paquete con ==, >= o ~= y su versión",
        ));
    };
    let mut salida = Vec::with_capacity(lista.len());
    for item in lista {
        let Some(texto) = item.as_str() else {
            return Err(ErrorMotor::sin_motor(
                "requisitos_lista: cada línea, un paquete con ==, >= o ~= y su versión",
            ));
        };
        if !re_requisito_lista().is_match(texto) {
            return Err(ErrorMotor::sin_motor(
                "requisitos_lista: cada línea, un paquete con ==, >= o ~= y su versión",
            ));
        }
        salida.push(texto.to_owned());
    }
    Ok(salida)
}

/// `lock_del_registro(m)`: resuelve `origen.lock_referencia` relativo a `raiz_backend`.
///
/// # Errors
///
/// `SinMotor` si la ruta es inválida o el archivo no existe en el árbol.
pub fn lock_del_registro(
    m: &Map<String, Value>,
    raiz_backend: &str,
) -> Result<Option<String>, ErrorMotor> {
    let Some(valor) = m
        .get("origen")
        .and_then(Value::as_object)
        .and_then(|o| o.get("lock_referencia"))
    else {
        return Ok(None);
    };
    if valor.is_null() {
        return Ok(None);
    }
    let nombre = m.get("nombre").and_then(Value::as_str).unwrap_or("?");
    let Some(texto) = valor.as_str() else {
        return Err(ErrorMotor::sin_motor(format!(
            "{nombre}: origen.lock_referencia no es una ruta relativa de lock válida"
        )));
    };
    if !re_lock_registro().is_match(texto) || texto.split('/').any(|p| p == "..") {
        return Err(ErrorMotor::sin_motor(format!(
            "{nombre}: origen.lock_referencia no es una ruta relativa de lock válida"
        )));
    }
    let ruta = posix::unir(raiz_backend, &[texto]);
    if !posix::es_archivo(&ruta) {
        return Err(ErrorMotor::sin_motor(format!(
            "{nombre}: el lock del registro no está en el árbol ({texto})"
        )));
    }
    Ok(Some(ruta))
}

/// Junto al `requisitos.lock` de una versión: con ese entorno, el motor hizo su trabajo.
pub const OFICIO: &str = "oficio.json";

/// `paquete==versión` de una línea del lock, con su salto.
fn fijado(linea: &str) -> Option<String> {
    let requisito = linea.split([' ', '\t', ';', '\\']).next()?;
    let (nombre, version) = requisito.split_once("==")?;
    let valido = nombre.starts_with(|c: char| c.is_ascii_alphanumeric())
        && nombre
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || "._-".contains(c));
    (valido && !version.is_empty()).then(|| format!("{requisito}\n"))
}

/// `conjunto_probado(m, etapa)`: las versiones de dependencias con las que el motor ya hizo su
/// trabajo, las de la versión activa o las que trae Brida (`origen.conjunto`); vacío sin ninguna.
/// Al resolver son una preferencia, no un límite.
///
/// # Errors
///
/// `SinMotor` si `origen.conjunto` no es una ruta relativa de lock.
pub fn conjunto_probado(
    m: &Map<String, Value>,
    etapa: &str,
    raiz_backend: &str,
) -> Result<String, ErrorMotor> {
    let base = Path::new(etapa).parent().unwrap_or(Path::new(""));
    let activa = base.join("actual").to_string_lossy().into_owned();
    let mut rutas = Vec::new();
    if posix::es_archivo(&posix::unir(&activa, &[OFICIO])) {
        rutas.push(posix::unir(&activa, &["requisitos.lock"]));
    }
    let valor = m.get("origen").and_then(|o| o.get("conjunto"));
    if let Some(valor) = valor.filter(|v| !v.is_null()) {
        let Some(relativa) = valor.as_str().filter(|t| re_lock_registro().is_match(t)) else {
            let nombre = m.get("nombre").and_then(Value::as_str).unwrap_or("?");
            return Err(ErrorMotor::sin_motor(format!(
                "{nombre}: origen.conjunto no es una ruta relativa de lock válida"
            )));
        };
        rutas.push(posix::unir(raiz_backend, &[relativa]));
    }
    let texto = rutas
        .iter()
        .find_map(|ruta| std::fs::read_to_string(ruta).ok())
        .unwrap_or_default();
    // Solo los paquetes de PyPI: la rueda del propio motor (oMLX) y lo que viene por git no son
    // de otra versión.
    Ok(texto.lines().filter_map(fijado).collect())
}

/// `leer_lock(texto)`: parsea un lock de requisitos con `--hash=sha256:`.
///
/// # Errors
///
/// `SinMotor` si alguna línea no fija versión exacta o algún paquete carece de hash.
pub fn leer_lock(texto: &str) -> Result<BTreeMap<String, (String, Vec<String>)>, ErrorMotor> {
    let mut res: BTreeMap<String, (String, Vec<String>)> = BTreeMap::new();
    let mut actual: Option<String> = None;
    for linea in texto.lines() {
        let limpia = linea.trim();
        if limpia.is_empty() || limpia.starts_with('#') {
            continue;
        }
        let empieza_espacio = linea.chars().next().is_some_and(char::is_whitespace);
        if !empieza_espacio {
            let Some(cap) = re_lock_linea().captures(limpia) else {
                let muestra: String = limpia.chars().take(80).collect();
                return Err(ErrorMotor::sin_motor(format!(
                    "el lock tiene una línea que no fija una versión exacta: {muestra}"
                )));
            };
            let nombre = normalizar_paquete(&cap[1]);
            res.insert(nombre.clone(), (cap[2].to_owned(), Vec::new()));
            actual = Some(nombre);
        } else if let Some(ref nombre) = actual
            && let Some(hash) = limpia.strip_prefix("--hash=sha256:")
            && let Some((_, hashes)) = res.get_mut(nombre)
        {
            hashes.push(hash.to_owned());
        }
    }
    let sin_hash: Vec<&str> = res
        .iter()
        .filter(|(_, (_, hashes))| hashes.is_empty())
        .map(|(n, _)| n.as_str())
        .collect();
    if res.is_empty() || !sin_hash.is_empty() {
        let detalle = if sin_hash.is_empty() {
            "ningún paquete".to_owned()
        } else {
            sin_hash.join(", ")
        };
        return Err(ErrorMotor::sin_motor(format!(
            "el lock no sirve para --require-hashes (sin hash: {detalle})"
        )));
    }
    Ok(res)
}

/// `_version_cumple(version, requisito)`.
pub fn version_cumple(version: &str, requisito: &str) -> bool {
    let Some(cap) = re_requisito_version().captures(requisito) else {
        return false;
    };
    let op = &cap[2];
    let pedida = &cap[3];
    let tope = cap.get(4).map(|m| m.as_str());
    let clave = clave_version(version);
    match op {
        "==" => clave == clave_version(pedida),
        ">=" => clave >= clave_version(pedida) && tope.is_none_or(|t| clave < clave_version(t)),
        _ => {
            let cp = clave_version(pedida);
            clave.numeros[0..2] == cp.numeros[0..2] && tope.is_none_or(|t| clave < clave_version(t))
        }
    }
}

/// `lock_cumple_requisitos(lock, requisitos)`.
///
/// # Errors
///
/// `SinMotor` si algún requisito falta en el lock o su versión no lo cumple.
pub fn lock_cumple_requisitos(
    lock: &BTreeMap<String, (String, Vec<String>)>,
    requisitos: &[String],
) -> Result<(), ErrorMotor> {
    for requisito in requisitos {
        let Some(cap) = re_requisito_nombre().captures(requisito) else {
            let muestra: String = requisito.chars().take(80).collect();
            return Err(ErrorMotor::sin_motor(format!(
                "requisitos_lista trae una línea que no sé contrastar con el lock: «{muestra}»"
            )));
        };
        let base = cap[1].split('[').next().unwrap_or("");
        let nombre = normalizar_paquete(base);
        let Some((ver, _)) = lock.get(&nombre) else {
            return Err(ErrorMotor::sin_motor(format!(
                "el lock del registro no fija «{nombre}», que pide requisitos_lista"
            )));
        };
        if !version_cumple(ver, requisito) {
            return Err(ErrorMotor::sin_motor(format!(
                "el lock fija {nombre}=={ver} y requisitos_lista pide «{requisito}»; \
                 el registro se contradice y no se instala"
            )));
        }
    }
    Ok(())
}

/// `requisitos_pypi(m, version)`: paquete con sus `extras` ordenados y `adicionales` fijados.
///
/// # Errors
///
/// `SinMotor` si algún extra o paquete adicional es inválido.
pub fn requisitos_pypi(m: &Map<String, Value>, version: &str) -> Result<Vec<String>, ErrorMotor> {
    let origen = m.get("origen").and_then(Value::as_object);
    let mut extras = Vec::new();
    if let Some(lista) = origen
        .and_then(|o| o.get("extras"))
        .and_then(Value::as_array)
    {
        for item in lista {
            let Some(e) = item.as_str().filter(|s| re_extra().is_match(s)) else {
                return Err(ErrorMotor::sin_motor("extras no válidos en el registro"));
            };
            extras.push(e.to_owned());
        }
    }
    extras.sort();
    let mut adicionales = Vec::new();
    if let Some(lista) = origen
        .and_then(|o| o.get("adicionales"))
        .and_then(Value::as_array)
    {
        for item in lista {
            let Some(a) = item.as_str().filter(|s| re_fijado().is_match(s)) else {
                return Err(ErrorMotor::sin_motor(
                    "los paquetes adicionales tienen que ir fijados con == a una versión",
                ));
            };
            adicionales.push(a.to_owned());
        }
    }
    let paquete = origen
        .and_then(|o| o.get("paquete"))
        .and_then(Value::as_str)
        .ok_or_else(|| ErrorMotor::sin_motor("el origen PyPI no declara paquete"))?;
    let principal = if extras.is_empty() {
        format!("{paquete}=={version}")
    } else {
        format!("{paquete}[{}]=={version}", extras.join(","))
    };
    let mut salida = Vec::with_capacity(1 + adicionales.len());
    salida.push(principal);
    salida.extend(adicionales);
    Ok(salida)
}

/// `sdist_permitidos(m)`: lista cerrada validada `[{paquete, version, sha256}]`.
///
/// # Errors
///
/// `SinMotor` si alguna entrada tiene claves no permitidas, versión no estable o sha256 inválido.
pub fn sdist_permitidos(m: &Map<String, Value>) -> Result<Vec<Map<String, Value>>, ErrorMotor> {
    let Some(lista) = m
        .get("origen")
        .and_then(Value::as_object)
        .and_then(|o| o.get("sdist_permitidos"))
        .and_then(Value::as_array)
    else {
        return Ok(Vec::new());
    };
    let mut res = Vec::with_capacity(lista.len());
    for item in lista {
        let Some(obj) = item.as_object() else {
            return Err(ErrorMotor::sin_motor(
                "sdist_permitidos: cada uno con paquete, versión estable y sha256 de 64 hexadecimales",
            ));
        };
        let claves_ok = obj
            .keys()
            .all(|k| matches!(k.as_str(), "paquete" | "version" | "sha256" | "motivo"));
        let paq = obj.get("paquete").and_then(Value::as_str).unwrap_or("");
        let ver = obj.get("version").and_then(Value::as_str).unwrap_or("");
        let sha = obj.get("sha256").and_then(Value::as_str).unwrap_or("");
        if !claves_ok
            || !re_paquete().is_match(paq)
            || !re_version_estable().is_match(ver)
            || !es_sha256(sha)
        {
            return Err(ErrorMotor::sin_motor(
                "sdist_permitidos: cada uno con paquete, versión estable y sha256 de 64 hexadecimales",
            ));
        }
        let mut fila = Map::new();
        fila.insert("paquete".to_owned(), Value::from(paq));
        fila.insert("version".to_owned(), Value::from(ver));
        fila.insert("sha256".to_owned(), Value::from(sha));
        res.push(fila);
    }
    Ok(res)
}

/// `comprobar_lock_rueda(texto, sha256_rueda)`.
///
/// # Errors
///
/// `SinMotor` si el lock omite la rueda verificada, trae VCS sin commit de 40 hex o un paquete sin
/// hash.
pub fn comprobar_lock_rueda(texto: &str, sha256_rueda: &str) -> Result<(), ErrorMotor> {
    let mut bloques: Vec<Vec<&str>> = Vec::new();
    for linea in texto.lines() {
        let trimmed = linea.trim();
        if trimmed.is_empty() || trimmed.starts_with('#') {
            continue;
        }
        let empieza_espacio = linea.chars().next().is_some_and(char::is_whitespace);
        if empieza_espacio {
            if let Some(actual) = bloques.last_mut() {
                actual.push(trimmed);
            }
        } else {
            bloques.push(vec![trimmed]);
        }
    }
    let aguja = format!("sha256:{sha256_rueda}");
    for bloque in bloques {
        let Some(&cabecera) = bloque.first() else {
            continue;
        };
        if cabecera.starts_with('/') || cabecera.as_bytes().ends_with(b".whl") {
            if !bloque.join(" ").contains(&aguja) {
                return Err(ErrorMotor::sin_motor(
                    "la rueda verificada no es la que fija el lock; no se instala",
                ));
            }
            continue;
        }
        if cabecera.contains(" @ ") {
            if !re_vcs().is_match(cabecera) {
                return Err(ErrorMotor::sin_motor(
                    "el lock trae una dependencia directa no permitida; no se instala",
                ));
            }
            continue;
        }
        if !cabecera.contains("==") {
            return Err(ErrorMotor::sin_motor(
                "el lock no fija una versión exacta; no se instala",
            ));
        }
        if !bloque[1..].iter().any(|h| h.starts_with("--hash=sha256:")) {
            return Err(ErrorMotor::sin_motor(
                "el lock tiene un paquete sin hash; no se instala",
            ));
        }
    }
    Ok(())
}

/// Convierte un `Value` JSON a texto como `str(x or "")` de Python.
pub(crate) fn valor_como_texto(v: &Value) -> String {
    match v {
        Value::Null => String::new(),
        Value::String(s) => s.clone(),
        Value::Bool(true) => "True".to_owned(),
        Value::Bool(false) => "False".to_owned(),
        otro => otro.to_string(),
    }
}

#[cfg(test)]
mod pruebas {
    use serde_json::json;

    use super::*;

    #[test]
    fn el_conjunto_de_la_version_activa_manda_si_hizo_su_trabajo() {
        let base = std::env::temp_dir().join(format!("brida-conjunto-{}", std::process::id()));
        let activa = base.join("motor/actual");
        // INFALLIBLE: la carpeta temporal del sistema admite escritura en las pruebas.
        std::fs::create_dir_all(&activa).expect("carpeta de la versión");
        let lock = "/tmp/x/eje.whl \\\n    --hash=sha256:aa\na==9 \\\n    --hash=sha256:bb\nc @ git+https://x@d\n";
        std::fs::write(activa.join("requisitos.lock"), lock).expect("escribir lock");
        std::fs::write(base.join("motor.lock"), "a==1\n").expect("escribir conjunto");
        let etapa = base.join("motor/2.0.incoming");
        let raiz = base.to_string_lossy();
        let conjunto = |valor: Value| {
            let m = Map::from_iter([("origen".to_owned(), json!({"conjunto": valor}))]);
            conjunto_probado(&m, &etapa.to_string_lossy(), &raiz)
        };
        assert_eq!(
            conjunto(json!("motor.lock")).ok().as_deref(),
            Some("a==1\n")
        );
        std::fs::write(activa.join(OFICIO), "{}").expect("escribir oficio");
        assert_eq!(
            conjunto(json!("motor.lock")).ok().as_deref(),
            Some("a==9\n")
        );
        assert!(conjunto(json!("../motor.lock")).is_err());
        let _ = std::fs::remove_dir_all(&base);
    }
}
