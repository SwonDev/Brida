//! La procedencia de cada instalación (`estado_sistema`, aditivo): el `ORIGEN.txt` que dejan los
//! mantenedores junto a la versión, la última comprobación que anotó `runtimes-locales` en su
//! registro, el canal del motor y si hay una actualización pendiente.

use std::io::{Read as _, Seek as _, SeekFrom};
use std::sync::OnceLock;

use brida_nucleo::estado::Fallo;
use brida_nucleo::motores::versiones::es_posterior;
use brida_nucleo::{RutasBrida, montajes, util};
use regex::Regex;
use serde_json::{Map, Value};

use crate::py;

/// Lo que se lee de un `ORIGEN.txt`, en caracteres (`f.read(2000)`).
const ORIGEN_CARACTERES: usize = 2000;
/// Bytes que bastan para esos caracteres: cuatro por carácter como mucho.
const ORIGEN_BYTES: u64 = 4 * 2000 + 4;
/// Lo que se lee del final del registro de `runtimes-locales`.
const COLA_REGISTRO: u64 = 512 * 1024;
/// Los caracteres de `verificacion`.
const VERIFICACION_CARACTERES: usize = 400;

/// La última comprobación de `runtimes-locales` para un motor (`_comprobacion_runtimes`).
#[derive(Debug, Default, PartialEq, Eq)]
pub(super) struct Comprobacion {
    pub(super) comprobado: Option<String>,
    pub(super) publicada: Option<String>,
    pub(super) resultado: Option<String>,
    pub(super) verificada: bool,
}

/// `_leer_registro_runtimes()`: las líneas de los últimos 512 KiB del registro (en una prueba, el
/// de su espacio), decodificadas con sustitución; vacío si no se puede abrir.
pub(super) fn leer_registro_runtimes(rutas: &RutasBrida) -> Vec<String> {
    let ruta = rutas.prueba().map_or_else(
        || format!("{}/.gestor-modelos-app/runtimes-locales.log", rutas.home()),
        |prueba| format!("{prueba}/runtimes-locales.log"),
    );
    let leer = || -> std::io::Result<Vec<u8>> {
        let mut archivo = std::fs::File::open(&ruta)?;
        let largo = std::fs::metadata(&ruta)?.len();
        archivo.seek(SeekFrom::Start(largo.saturating_sub(COLA_REGISTRO)))?;
        let mut datos = Vec::new();
        archivo.read_to_end(&mut datos)?;
        Ok(datos)
    };
    leer().map_or_else(
        |_| Vec::new(),
        |datos| {
            py::lineas(&String::from_utf8_lossy(&datos))
                .into_iter()
                .map(str::to_owned)
                .collect()
        },
    )
}

/// `_comprobacion_runtimes(lineas, ident, instalada)`: la última línea `[fecha] ident: texto`.
/// `al día (v)` da la versión publicada y `a → b` la nueva; `verificada` mira todas las líneas.
pub(super) fn comprobacion_runtimes(
    lineas: &[String],
    ident: &str,
    instalada: Option<&str>,
) -> Result<Comprobacion, Fallo> {
    static RES: OnceLock<Option<[Regex; 3]>> = OnceLock::new();
    let [linea_re, al_dia, cambio] = RES
        .get_or_init(|| {
            Some([
                Regex::new(
                    r"^\[(?P<fecha>\d{4}-\d\d-\d\d \d\d:\d\d:\d\d)\] (?P<id>[\w.-]+): (?P<texto>.+)$",
                )
                .ok()?,
                Regex::new(r"^al día \((?P<v>[^)]+)\)$").ok()?,
                Regex::new(r"^\S+ → (?P<v>\S+)").ok()?,
            ])
        })
        .as_ref()
        .ok_or(Fallo::Original)?;
    for linea in lineas.iter().rev() {
        let Some(m) = linea_re.captures(linea) else {
            continue;
        };
        // Un `id` con letras que `\w` de Rust y de Python no comparten nunca es el del registro.
        if m.name("id").map(|i| i.as_str()) != Some(ident) {
            continue;
        }
        let texto = m
            .name("texto")
            .map_or("", |t| t.as_str())
            .trim_matches(py::espacio);
        // `\s` de Python también es `\x1c`–`\x1f`; el de Rust no.
        if texto.contains(|c: char| ('\u{1c}'..='\u{1f}').contains(&c)) {
            return Err(Fallo::Original);
        }
        let (publicada, texto) = if let Some(v) = al_dia.captures(texto) {
            (v.name("v").map(|v| v.as_str().to_owned()), "al día")
        } else {
            let v = cambio.captures(texto).and_then(|v| v.name("v"));
            (v.map(|v| v.as_str().to_owned()), texto)
        };
        let verificada = instalada.is_some_and(|i| {
            !i.is_empty() && {
                let con = format!("✔ {i} verificada");
                let con_v = format!("✔ v{i} verificada");
                lineas
                    .iter()
                    .any(|l| l.contains(&con) || l.contains(&con_v))
            }
        });
        return Ok(Comprobacion {
            comprobado: m.name("fecha").map(|f| f.as_str().to_owned()),
            publicada,
            resultado: Some(texto.to_owned()),
            verificada,
        });
    }
    Ok(Comprobacion::default())
}

/// `_leer_origen(spec, instalada)`: el `ORIGEN.txt` de la versión instalada, desde la carpeta del
/// binario hacia arriba sin salir de `~/AI/runtimes` y, si no está ahí, en la carpeta de la versión.
/// El último candidato no pasa por `realpath`, como en el original. `Ok(None)` si no hay ninguno
/// o el primero que existe no se puede abrir.
pub(super) fn leer_origen(
    rutas: &RutasBrida,
    spec: &Map<String, Value>,
    instalada: &str,
) -> Option<String> {
    let Some(Value::String(binario)) = spec.get("binario") else {
        return None;
    };
    if !binario.contains('/') {
        return None;
    }
    let entorno = rutas.entorno();
    let (home, cwd) = (entorno.home_para_expandir(), entorno.cwd());
    let raiz_runtimes = entorno.expandir("~/AI/runtimes");
    let binario = entorno.expandir(binario);
    let carpeta = util::directorio(&binario);
    if montajes::inaccesible(&raiz_runtimes, home, cwd)
        || montajes::inaccesible(&carpeta, home, cwd)
    {
        return None;
    }
    let raiz = util::realpath(&raiz_runtimes);
    let mut d = util::realpath(&carpeta);
    let mut candidatas = Vec::new();
    for _ in 0..5 {
        if !d.starts_with(&format!("{raiz}/")) {
            break;
        }
        candidatas.push(format!("{d}/ORIGEN.txt"));
        d = util::directorio(&d);
    }
    let rel = relpath(
        &entorno.absoluta(&binario),
        &entorno.absoluta(&raiz_runtimes),
    );
    if !instalada.is_empty()
        && !rel.starts_with("..")
        && !instalada.contains('/')
        && !instalada.contains("..")
    {
        let primero = rel.split('/').next().unwrap_or_default();
        candidatas.push(format!("{raiz}/{primero}/{instalada}/ORIGEN.txt"));
    }
    let ruta = candidatas
        .into_iter()
        .find(|r| std::fs::metadata(r).is_ok_and(|m| m.is_file()))?;
    leer_caracteres(&ruta)
}

/// `open(ruta, encoding="utf-8", errors="replace").read(2000)`: los primeros caracteres en modo
/// texto, con los saltos universales (`\r\n` y `\r` pasan a `\n`).
fn leer_caracteres(ruta: &str) -> Option<String> {
    let mut datos = Vec::new();
    std::fs::File::open(ruta)
        .ok()?
        .take(ORIGEN_BYTES)
        .read_to_end(&mut datos)
        .ok()?;
    let texto = String::from_utf8_lossy(&datos)
        .replace("\r\n", "\n")
        .replace('\r', "\n");
    Some(texto.chars().take(ORIGEN_CARACTERES).collect())
}

/// `os.path.relpath(ruta, inicio)` de dos rutas ya absolutas y normalizadas.
fn relpath(ruta: &str, inicio: &str) -> String {
    let partes = |r: &'_ str| -> Vec<String> {
        r.split('/')
            .filter(|p| !p.is_empty())
            .map(str::to_owned)
            .collect()
    };
    let (ruta, inicio) = (partes(ruta), partes(inicio));
    let comunes = ruta.iter().zip(&inicio).take_while(|(a, b)| a == b).count();
    let mut salida: Vec<String> = vec!["..".to_owned(); inicio.len() - comunes];
    salida.extend_from_slice(&ruta[comunes..]);
    if salida.is_empty() {
        ".".to_owned()
    } else {
        salida.join("/")
    }
}

/// `_SHA256.search(texto)` (`\b[0-9a-f]{64}\b`): una tirada de exactamente 64 dígitos
/// hexadecimales en minúscula sin letras, cifras ni `_` a los lados. Un vecino fuera del ASCII
/// se deriva: `\w` de Python y de Rust no coinciden en todo Unicode.
pub(super) fn sha256(texto: &str) -> Result<Option<String>, Fallo> {
    let caracteres: Vec<char> = texto.chars().collect();
    let hex = |c: char| c.is_ascii_digit() || ('a'..='f').contains(&c);
    let palabra = |c: Option<&char>| -> Result<bool, Fallo> {
        match c {
            None => Ok(false),
            Some(c) if c.is_ascii() => Ok(c.is_ascii_alphanumeric() || *c == '_'),
            Some(_) => Err(Fallo::Original),
        }
    };
    let mut i = 0;
    while i < caracteres.len() {
        if !hex(caracteres[i]) {
            i += 1;
            continue;
        }
        let inicio = i;
        while i < caracteres.len() && hex(caracteres[i]) {
            i += 1;
        }
        if i - inicio == 64 {
            let antes = inicio.checked_sub(1).and_then(|j| caracteres.get(j));
            if !palabra(antes)? && !palabra(caracteres.get(i))? {
                return Ok(Some(caracteres[inicio..i].iter().collect()));
            }
        }
    }
    Ok(None)
}

/// `" ".join(texto.split())[:400]`.
pub(super) fn verificacion(texto: &str) -> String {
    texto
        .split(py::espacio)
        .filter(|t| !t.is_empty())
        .collect::<Vec<_>>()
        .join(" ")
        .chars()
        .take(VERIFICACION_CARACTERES)
        .collect()
}

/// `_canal(spec, bloqueo)`: estable, experimental o bloqueado, con el motivo. Un motor «sin
/// probar todavía» sigue siendo experimental.
pub(super) fn canal(spec: &Map<String, Value>, bloqueo: Option<&str>) -> (&'static str, Value) {
    let tal_cual = bloqueo.map_or(Value::Null, Value::from);
    let bloqueo = bloqueo.filter(|b| !b.is_empty());
    if let Some(b) = bloqueo
        && !b.contains("sin probar")
    {
        return ("bloqueado", Value::from(b));
    }
    if py_verdadero(spec.get("experimental")) {
        let origen = match spec.get("origen") {
            Some(Value::Object(o)) => Some(o),
            _ => None,
        };
        let campo = |k: &str| origen.and_then(|o| o.get(k));
        let commit = campo("commit")
            .filter(|c| py_verdadero(Some(c)))
            .map(|c| py::texto_de(Some(c)).chars().take(7).collect::<String>());
        let fijado = commit.map(|c| {
            let rama = campo("rama")
                .filter(|r| py_verdadero(Some(r)))
                .map_or_else(String::new, |r| {
                    format!(" de la rama {}", py::texto_de(Some(r)))
                });
            format!("commit fijado {c}{rama}")
        });
        let motivo = [bloqueo.map(str::to_owned), fijado]
            .into_iter()
            .flatten()
            .collect::<Vec<_>>()
            .join("; ");
        let motivo = if motivo.is_empty() {
            "experimental".to_owned()
        } else {
            motivo
        };
        return ("experimental", Value::from(motivo));
    }
    ("estable", tal_cual)
}

/// `_pendiente(instalada, disponible, resultado)`: dos versiones comparables deciden; si no, el veredicto
/// del mantenedor y, al final, si son distintas sin la `v` delante.
pub(super) fn pendiente(
    instalada: Option<&str>,
    disponible: Option<&str>,
    resultado: Option<&str>,
) -> Option<bool> {
    if let (Some(i), Some(d)) = (instalada, disponible)
        && let Some(posterior) = es_posterior(d, i)
    {
        return Some(posterior);
    }
    let r = resultado.unwrap_or_default().to_lowercase();
    if r.contains("disponible") && !r.starts_with("al día") {
        return Some(true);
    }
    if r.starts_with("al día") {
        return Some(false);
    }
    let sin_v = |v: &str| {
        let v = v.trim_matches(py::espacio).to_lowercase();
        v.strip_prefix('v').map_or_else(|| v.clone(), str::to_owned)
    };
    match (instalada, disponible) {
        (Some(i), Some(d)) if !i.is_empty() && !d.is_empty() => Some(sin_v(i) != sin_v(d)),
        _ => None,
    }
}

fn py_verdadero(valor: Option<&Value>) -> bool {
    brida_nucleo::json_py::verdadero(valor)
}

#[cfg(test)]
mod pruebas {
    use serde_json::json;

    use super::*;

    #[test]
    fn el_sha_como_la_expresion_del_original() {
        let h = "0123456789abcdef".repeat(4);
        assert_eq!(sha256(&format!("sha {h}.")), Ok(Some(h.clone())));
        assert_eq!(sha256(&format!("{h}0")), Ok(None), "65 cifras no casan");
        assert_eq!(sha256(&format!("g{h}")), Ok(None), "una letra pegada");
        assert_eq!(sha256(&format!("_{h} {h}")), Ok(Some(h.clone())));
        assert_eq!(sha256(&format!("é{h}")), Err(Fallo::Original));
        assert_eq!(sha256(&h.to_uppercase()), Ok(None));
    }

    #[test]
    fn la_comprobacion_mas_reciente_del_registro() {
        let lineas: Vec<String> = [
            "[2026-12-01 10:00:00] llamacpp: b1 → b2",
            "✔ b1 verificada",
            "[2026-12-02 10:00:00] llamacpp:   al día (b3)  ",
            "[2026-12-03 10:00:00] otro: al día (x)",
        ]
        .map(str::to_owned)
        .to_vec();
        let c = comprobacion_runtimes(&lineas, "llamacpp", Some("b1")).expect("se lee");
        assert_eq!(c.comprobado.as_deref(), Some("2026-12-02 10:00:00"));
        assert_eq!(c.publicada.as_deref(), Some("b3"));
        assert_eq!(c.resultado.as_deref(), Some("al día"));
        assert!(c.verificada);
        let nada = comprobacion_runtimes(&lineas, "mlx", None).expect("se lee");
        assert_eq!(nada, Comprobacion::default());
    }

    #[test]
    fn el_canal_y_su_motivo() {
        let spec = json!({"experimental": true, "origen": {"commit": "abcdef0123", "rama": "dev"}});
        let spec = spec.as_object().expect("objeto");
        assert_eq!(
            canal(spec, Some("sin probar todavía")),
            (
                "experimental",
                json!("sin probar todavía; commit fijado abcdef0 de la rama dev")
            )
        );
        assert_eq!(canal(spec, Some("roto")), ("bloqueado", json!("roto")));
        let estable = json!({});
        assert_eq!(
            canal(estable.as_object().expect("objeto"), None),
            ("estable", Value::Null)
        );
    }

    #[test]
    fn pendiente_como_el_original() {
        assert_eq!(pendiente(Some("v1"), Some("1"), None), Some(false));
        assert_eq!(pendiente(Some("1"), Some("2"), None), Some(true));
        assert_eq!(pendiente(Some("1"), None, Some("Al día")), Some(false));
        assert_eq!(pendiente(None, None, Some("hay b9 disponible")), Some(true));
        assert_eq!(pendiente(Some("1"), None, None), None);
        // Un aviso atrasado no ofrece volver a una versión anterior.
        let atrasado = Some("b13056 disponible");
        assert_eq!(
            pendiente(Some("b13638"), Some("b13056"), atrasado),
            Some(false)
        );
        assert_eq!(
            pendiente(Some("26.12.6"), Some("v26.12.2"), None),
            Some(false)
        );
        assert_eq!(pendiente(Some("b13056"), Some("b13638"), None), Some(true));
        assert_eq!(
            pendiente(Some("rama x"), Some("rama y"), atrasado),
            Some(true)
        );
    }

    #[test]
    fn relpath_como_posixpath() {
        assert_eq!(relpath("/a/b/c", "/a"), "b/c");
        assert_eq!(relpath("/a", "/a"), ".");
        assert_eq!(relpath("/x/y", "/a/b"), "../../x/y");
    }
}
