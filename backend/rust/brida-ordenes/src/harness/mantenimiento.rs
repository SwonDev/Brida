//! Guardas compartidas de los actualizadores de harness (antes `harness_mantenimiento.py`): la
//! política de actualizaciones del usuario, si un harness está abierto y el candado por harness.
//! Nunca cierran ni reinician procesos.

use std::fs::{File, OpenOptions};
use std::os::unix::fs::{DirBuilderExt, PermissionsExt};
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::LazyLock;
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use regex::Regex;
use serde_json::{Map, Value};

use crate::casa::home;

/// Política explícita del usuario (`~/.config/harnesses/actualizaciones.json`). Si falta o no es
/// un objeto JSON, rige la política por defecto.
pub(crate) fn politica() -> Map<String, Value> {
    let Some(home) = home() else {
        return Map::new();
    };
    std::fs::read(home.join(".config/harnesses/actualizaciones.json"))
        .ok()
        .and_then(|d| serde_json::from_slice::<Value>(&d).ok())
        .and_then(|v| match v {
            Value::Object(m) => Some(m),
            _ => None,
        })
        .unwrap_or_default()
}

/// Cuánto se aplaza como mucho una actualización porque su harness sigue abierto (6 h por defecto).
fn espera_maxima_s() -> f64 {
    let horas = match politica().get("espera_maxima_con_harness_abierto_h") {
        Some(Value::Number(n)) => n.as_f64(),
        // En Python `True` también es un número (1).
        Some(Value::Bool(b)) => Some(if *b { 1.0 } else { 0.0 }),
        _ => None,
    };
    match horas {
        // `int(horas * 3600)` trunca hacia cero, como Python.
        Some(h) if h >= 0.0 => (h * 3600.0).trunc(),
        _ => 6.0 * 3600.0,
    }
}

fn ahora() -> f64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0.0, |d| d.as_secs_f64())
}

/// Lleva la cuenta de cuánto tiempo seguido está abierto cada harness y dice si ya se agotó la
/// espera máxima: pasada esa espera se actualiza igual, sin cerrar ninguna sesión (cada sesión
/// abierta conserva lo que ya cargó y las nuevas arrancan con lo nuevo).
fn espera_agotada(nombre: &str, abiertos: &[u32]) -> bool {
    let Some(home) = home() else {
        return false;
    };
    let ruta = home.join(".local/state/harness-mantenimiento/aplazamientos.json");
    let mut datos: Map<String, Value> = std::fs::read(&ruta)
        .ok()
        .and_then(|d| serde_json::from_slice(&d).ok())
        .unwrap_or_default();
    let escribe = |datos: &Map<String, Value>| {
        if let Ok(texto) = serde_json::to_string_pretty(datos) {
            let _ = std::fs::write(&ruta, texto);
        }
    };
    if abiertos.is_empty() {
        // shift_remove conserva el orden de las demás claves, como `del` en un dict de Python.
        if datos.shift_remove(nombre).is_some() {
            escribe(&datos);
        }
        return false;
    }
    let ahora = ahora();
    let desde = if let Some(desde) = datos.get(nombre).and_then(Value::as_f64) {
        desde
    } else {
        datos.insert(nombre.to_owned(), Value::from(ahora));
        if let Some(carpeta) = ruta.parent() {
            let _ = std::fs::create_dir_all(carpeta);
        }
        escribe(&datos);
        ahora
    };
    // reloj: adelantarse cortaría una sesión abierta
    ahora - desde >= espera_maxima_s()
}

/// Ejecutables por los que se reconoce cada harness (se inspeccionan ejecutables y rutas de
/// scripts, nunca texto arbitrario de argumentos).
fn nombres(harness: &str) -> Option<&'static [&'static str]> {
    Some(match harness {
        "mflux" => &["mflux-generate", "mflux-train", "mflux-info"],
        "@openai/codex" => &["codex"],
        "opencode-ai" => &["opencode", "opencode.exe"],
        "@anthropic-ai/claude-code" => &["claude", "claude.exe"],
        "@qwen-code/qwen-code" => &["qwen"],
        "@moonshot-ai/kimi-code" => &["kimi"],
        "gentle-pi" | "@earendil-works/pi-coding-agent" => &["gentle-shell"],
        "omp" => &["omp"],
        "mcode" => &["mcode"],
        "dsh" => &["dsh"],
        "hermes" => &["hermes", "programar"],
        _ => return None,
    })
}

/// Patrón de rutas de cada harness conocido.
fn ruta_conocida(harness: &str) -> Option<&'static str> {
    Some(match harness {
        "mflux" => r"/uv/tools/mflux/|/mflux/|/\.local/bin/mflux-[\w.-]+$",
        "@openai/codex" => r"@openai[+/]codex(?:@|/)|codex-cli/.*/codex$",
        "opencode-ai" => r"/opencode-ai/|/opencode-(?:darwin|linux|windows)",
        "@anthropic-ai/claude-code" => r"@anthropic-ai[+/]claude-code(?:@|/)|/claude-code-darwin",
        "@qwen-code/qwen-code" => r"@qwen-code[+/]qwen-code(?:@|/)|/qwen-code/(?:bundle|dist)",
        "@moonshot-ai/kimi-code" => r"@moonshot-ai[+/]kimi-code(?:@|/)",
        "gentle-pi" | "@earendil-works/pi-coding-agent" => {
            r"/gentle-pi/bin/gentle-shell\.mjs$|/pi-coding-agent/dist/bundle/cli\.js$"
        }
        "omp" => r"/\.bun/bin/omp$|@oh-my-pi[+/]pi-coding-agent|/pi-coding-agent/dist/cli\.js$",
        "mcode" => r"@minimax-ai[+/]code(?:@|/)",
        "dsh" => r"/deepseek-harness(?:-versiones/[^/]+)?/apps/cli/(?:lib|src)/bin\.[jt]s$",
        "hermes" => r"/hermes-agent/|/hermes_cli/|/(?:\.local|\.venv|venv)/bin/hermes$",
        _ => return None,
    })
}

/// `shlex.split` de Python (modo POSIX, sin comentarios): `None` si las comillas no cierran.
fn trocea(comando: &str) -> Option<Vec<String>> {
    let mut palabras = Vec::new();
    let mut actual = String::new();
    let mut hay_palabra = false;
    let mut letras = comando.chars();
    while let Some(c) = letras.next() {
        match c {
            '\'' => {
                hay_palabra = true;
                loop {
                    match letras.next()? {
                        '\'' => break,
                        otra => actual.push(otra),
                    }
                }
            }
            '"' => {
                hay_palabra = true;
                loop {
                    match letras.next()? {
                        '"' => break,
                        '\\' => match letras.next()? {
                            escapada @ ('"' | '\\') => actual.push(escapada),
                            otra => {
                                actual.push('\\');
                                actual.push(otra);
                            }
                        },
                        otra => actual.push(otra),
                    }
                }
            }
            '\\' => {
                hay_palabra = true;
                actual.push(letras.next()?);
            }
            c if c.is_whitespace() => {
                if hay_palabra {
                    palabras.push(std::mem::take(&mut actual));
                    hay_palabra = false;
                }
            }
            otra => {
                hay_palabra = true;
                actual.push(otra);
            }
        }
    }
    if hay_palabra {
        palabras.push(actual);
    }
    Some(palabras)
}

fn nombre_de(ruta: &str) -> &str {
    Path::new(ruta)
        .file_name()
        .and_then(|n| n.to_str())
        .unwrap_or_default()
}

static INTERPRETE: LazyLock<Option<Regex>> =
    LazyLock::new(|| Regex::new(r"^(?:node|bun|python(?:\d+(?:\.\d+)?)?|zsh|bash|sh)$").ok());

/// Si la línea de órdenes `comando` (de `ps`) es una sesión del harness `harness`.
pub(crate) fn coincide(harness: &str, comando: &str) -> bool {
    let Some(mut args) = trocea(comando).filter(|a| !a.is_empty()) else {
        return false;
    };
    let ultimo = harness.rsplit('/').next().unwrap_or(harness);
    let propios: Vec<&str> = nombres(harness).map_or_else(|| vec![ultimo], <[&str]>::to_vec);
    let patron = ruta_conocida(harness).map_or_else(
        || format!("{}(?:@|/)", regex::escape(harness).replace('/', "[+/]")),
        str::to_owned,
    );
    let Ok(patron) = Regex::new(&patron) else {
        return false;
    };
    let mut ejecutable = nombre_de(&args[0]).to_owned();
    if harness == "mflux" && ejecutable.starts_with("mflux-") {
        return true;
    }
    if propios.contains(&ejecutable.as_str()) {
        return true;
    }
    if ejecutable == "env" {
        args.remove(0);
        let Some(primero) = args.first() else {
            return false;
        };
        nombre_de(primero).clone_into(&mut ejecutable);
    }
    if !INTERPRETE.as_ref().is_some_and(|r| r.is_match(&ejecutable)) {
        return patron.is_match(&args[0]);
    }
    if args[1..]
        .iter()
        .any(|a| matches!(a.as_str(), "-c" | "-e" | "--eval" | "-"))
    {
        return false;
    }
    // Los envoltorios del usuario llaman al actualizador antes de abrir la sesión: la sesión de
    // verdad se reconoce por su proceso de origen, no por ese envoltorio padre.
    args.iter()
        .skip(1)
        .take(7)
        .filter(|a| a.starts_with('/') || a.starts_with("./"))
        .any(|a| patron.is_match(a))
}

/// Las líneas `pid comando` de `ps`, o `None` si `ps` falla o tarda más de 15 s.
fn procesos() -> Option<Vec<(u32, String)>> {
    let mut hijo = Command::new("ps")
        .args(["-axo", "pid=,command="])
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .spawn()
        .ok()?;
    let mut salida = hijo.stdout.take()?;
    let lector = std::thread::spawn(move || {
        let mut texto = String::new();
        std::io::Read::read_to_string(&mut salida, &mut texto).map(|_| texto)
    });
    let limite = std::time::Instant::now() + Duration::from_secs(15);
    let estado = loop {
        if let Some(estado) = hijo.try_wait().ok()? {
            break estado;
        }
        if std::time::Instant::now() >= limite {
            let _ = hijo.kill();
            let _ = hijo.wait();
            return None;
        }
        std::thread::sleep(Duration::from_millis(20));
    };
    let texto = lector.join().ok()?.ok()?;
    if !estado.success() {
        return None;
    }
    let propio = std::process::id();
    Some(
        texto
            .lines()
            .filter_map(|l| {
                let (pid, comando) = l.trim().split_once(char::is_whitespace)?;
                let pid: u32 = pid.parse().ok()?;
                (pid != propio).then(|| (pid, comando.trim_start().to_owned()))
            })
            .collect(),
    )
}

/// Los procesos del harness abiertos, o `None` si no se pudo saber.
///
/// `HARNESS_IGNORAR_EN_USO="omp,…"` ignora esas sesiones en una ejecución manual.
pub(crate) fn procesos_uso(harness: &str, aplazamiento: Aplazamiento) -> Option<Vec<u32>> {
    let ignorados = std::env::var("HARNESS_IGNORAR_EN_USO").unwrap_or_default();
    if ignorados
        .split(',')
        .map(str::trim)
        .any(|n| !n.is_empty() && n == harness)
    {
        return Some(Vec::new());
    }
    let pids: Vec<u32> = procesos()?
        .into_iter()
        .filter(|(_, comando)| coincide(harness, comando))
        .map(|(pid, _)| pid)
        .collect();
    if aplazamiento == Aplazamiento::Nunca {
        return Some(pids);
    }
    Some(if espera_agotada(harness, &pids) {
        Vec::new()
    } else {
        pids
    })
}

/// Si una sesión abierta aplaza la actualización solo hasta la espera máxima o siempre.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Aplazamiento {
    /// Pasada la espera máxima con el harness abierto, se actualiza igual.
    HastaEsperaMaxima,
    /// Para decisiones que nunca deben pisar una sesión abierta: el proceso abierto cuenta siempre.
    Nunca,
}

/// Si el harness está abierto (o no se pudo saber, que cuenta como abierto).
pub(crate) fn en_uso(harness: &str, aplazamiento: Aplazamiento) -> bool {
    procesos_uso(harness, aplazamiento).is_none_or(|p| !p.is_empty())
}

/// Candado por harness en `~/.local/state/harness-mantenimiento/locks/<nombre>.lock` (`flock`).
/// Se suelta explícitamente con `LOCK_UN` al soltar el valor (como `finally: flock(LOCK_UN)` en
/// Python).
#[derive(Debug)]
pub(crate) struct Candado {
    pub(crate) archivo: File,
}

impl Drop for Candado {
    fn drop(&mut self) {
        let _ = self.archivo.unlock();
    }
}

/// `~/.local/state/harness-mantenimiento/locks`; error si `HOME` no es válido.
pub(crate) fn carpeta_candados() -> std::io::Result<PathBuf> {
    home()
        .map(|h| h.join(".local/state/harness-mantenimiento/locks"))
        .ok_or_else(|| std::io::Error::other("HOME no está definido o no existe"))
}

pub(crate) fn abrir_candado_en(carpeta: &Path, nombre: &str) -> std::io::Result<File> {
    std::fs::DirBuilder::new()
        .recursive(true)
        .mode(0o700)
        .create(carpeta)?;
    let ruta = carpeta.join(format!("{nombre}.lock"));
    let archivo = OpenOptions::new().append(true).create(true).open(&ruta)?;
    let _ = std::fs::set_permissions(&ruta, std::fs::Permissions::from_mode(0o600));
    Ok(archivo)
}

fn intentar_en(carpeta: &Path, nombre: &str) -> std::io::Result<Option<Candado>> {
    let archivo = abrir_candado_en(carpeta, nombre)?;
    match archivo.try_lock() {
        Ok(()) => Ok(Some(Candado { archivo })),
        Err(std::fs::TryLockError::WouldBlock) => Ok(None),
        Err(std::fs::TryLockError::Error(error)) => Err(error),
    }
}

/// Intenta tomar el candado exclusivo `nombre` sin bloquear (`LOCK_NB`): `Ok(None)` si otro
/// proceso ya lo tiene.
pub(crate) fn intentar_candado(nombre: &str) -> std::io::Result<Option<Candado>> {
    intentar_en(&carpeta_candados()?, nombre)
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn trocea_como_shlex_posix() {
        let t = |s: &str| trocea(s);
        assert_eq!(
            t("a b  c"),
            Some(vec!["a".into(), "b".into(), "c".into()]),
            "espacios"
        );
        assert_eq!(
            t(r#"x 'a b' "c \"d\" \e""#),
            Some(vec!["x".into(), "a b".into(), r#"c "d" \e"#.into()]),
            "comillas"
        );
        assert_eq!(
            t(r"a\ b"),
            Some(vec!["a b".into()]),
            "escape fuera de comillas"
        );
        assert_eq!(t("''"), Some(vec![String::new()]), "palabra vacía");
        assert_eq!(t("'abierta"), None, "comilla sin cerrar");
        assert_eq!(t(""), Some(vec![]), "vacía");
    }

    #[test]
    fn reconoce_sesiones_de_harness_y_no_sus_envoltorios() {
        assert!(
            coincide("mcode", "/Users/u/Library/pnpm/bin/mcode"),
            "por nombre"
        );
        assert!(
            coincide(
                "mcode",
                "node /Users/u/Library/pnpm/global/5/.pnpm/@minimax-ai+code@1.2.3/node_modules/x.js"
            ),
            "script de node"
        );
        assert!(
            !coincide("mcode", "node -e 'require(\"@minimax-ai/code\")'"),
            "código en línea no cuenta"
        );
        assert!(coincide("omp", "bun /Users/u/.bun/bin/omp"), "omp por bun");
        assert!(
            coincide("omp", "env /Users/u/.bun/bin/omp"),
            "con env delante"
        );
        assert!(
            !coincide("omp", "zsh /Users/u/.local/bin/mcode-config"),
            "otro script"
        );
        assert!(
            coincide("mflux", "/x/mflux-whatever --y"),
            "mflux por prefijo"
        );
        assert!(
            coincide("paquete/raro", "/opt/x/paquete+raro@1/bin"),
            "patrón genérico"
        );
        assert!(!coincide("mcode", "'sin cerrar"), "línea rota");
    }

    #[test]
    fn intentar_candado_no_bloquea_si_otro_descriptor_lo_retiene() {
        let base = std::env::temp_dir().join(format!("brida-candado-nb-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&base);
        let primero = intentar_en(&base, "prueba");
        assert!(
            matches!(primero, Ok(Some(_))),
            "toma el candado libre: {primero:?}"
        );
        let segundo = intentar_en(&base, "prueba");
        assert!(
            matches!(segundo, Ok(None)),
            "otro intento sin esperar devuelve Ok(None): {segundo:?}"
        );
        drop(primero);
        let tercero = intentar_en(&base, "prueba");
        assert!(
            matches!(tercero, Ok(Some(_))),
            "al soltar se puede tomar de nuevo: {tercero:?}"
        );
        drop(tercero);
        let _ = std::fs::remove_dir_all(&base);
    }
}
