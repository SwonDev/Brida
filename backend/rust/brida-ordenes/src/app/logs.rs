//! `modelos-control logs <servidor> [--lineas N] --json` (`_despachar_logs` de `app_api` y
//! `logs_servidor.leer`): las últimas líneas del registro de un servidor, de solo lectura, con tope
//! de tamaño, rutas confinadas a las carpetas de logs conocidas y redacción obligatoria.

use std::io::{Read as _, Seek as _, SeekFrom};
use std::path::Path;
use std::process::ExitCode;

use brida_nucleo::estado::Fallo;
use brida_nucleo::logs::{
    MARCA_REDACCION, MAX_BYTES, MAX_LINEAS, MAX_LONGITUD_LINEA, redactable, redactar,
};
use brida_nucleo::{RutasBrida, util};
use regex::Regex;
use serde_json::{Map, Value, json};

use super::{arrancar, commonpath, error, responder};
use crate::py;

/// Líneas por defecto.
const LINEAS_DEFECTO: usize = 80;

/// Por qué no hay registro que leer.
enum Problema {
    /// `ValueError` del original: su mensaje decide el código.
    Valor(String),
    /// Una forma que solo el original resuelve igual.
    Original,
}

/// Responde `logs …` o declina (`None`) antes de tocar nada.
pub(super) fn ejecutar(argumentos: &[String]) -> Option<ExitCode> {
    let rutas = arrancar(argumentos)?;
    let respuesta = match despachar(&rutas, argumentos) {
        Ok(mapa) => Ok(mapa),
        Err(Problema::Valor(mensaje)) => Ok(de_valor(&mensaje)),
        Err(Problema::Original) => Err(Fallo::Original),
    };
    responder(&rutas, respuesta)
}

fn despachar(rutas: &RutasBrida, argv: &[String]) -> Result<Map<String, Value>, Problema> {
    let valor = |m: &str| Problema::Valor(m.to_owned());
    if argv.len() < 3 || argv.last().map(String::as_str) != Some("--json") {
        return Err(valor("logs necesita <servidor> [--lineas N] --json"));
    }
    let servidor = &argv[1];
    let resto = &argv[2..argv.len() - 1];
    let mut lineas = LINEAS_DEFECTO;
    if !resto.is_empty() {
        let numero = resto.get(1).map_or("", String::as_str);
        // `str.isdigit()` acepta dígitos que no son ASCII y `int()` decide después: el original.
        if !numero.is_ascii() {
            return Err(Problema::Original);
        }
        if resto.len() != 2
            || resto[0] != "--lineas"
            || numero.is_empty()
            || !numero.bytes().all(|b| b.is_ascii_digit())
        {
            return Err(valor("logs solo admite --lineas con un número entero"));
        }
        lineas = numero
            .parse::<usize>()
            .ok()
            .filter(|n| (1..=MAX_LINEAS).contains(n))
            .ok_or_else(|| valor("fuera de rango"))?;
    }
    leer(rutas, servidor, lineas)
}

/// El error del contrato para un `ValueError`: `servidor` con su mensaje si habla del servidor o
/// del registro; si no, `entrada` con un mensaje fijo.
fn de_valor(mensaje: &str) -> Map<String, Value> {
    if mensaje.contains("servidor") || mensaje.contains("registro") {
        error("servidor", mensaje, None)
    } else {
        error("entrada", "los argumentos de logs no son válidos", None)
    }
}

/// `leer(servidor, lineas)`.
fn leer(rutas: &RutasBrida, servidor: &str, lineas: usize) -> Result<Map<String, Value>, Problema> {
    let (ruta, origen) = resolver(rutas, servidor)?;
    let mut comun = Map::new();
    for (clave, valor) in [
        ("version_contrato", json!(1)),
        ("servidor", json!(servidor)),
        ("ruta", json!(ruta)),
        ("origen", json!(origen)),
        ("lineas_solicitadas", json!(lineas)),
        ("limite_bytes", json!(MAX_BYTES)),
        (
            "redaccion",
            json!({"aplicada": true, "marca": MARCA_REDACCION}),
        ),
    ] {
        comun.insert(clave.to_owned(), valor);
    }
    let Some((tamano, datos)) = cola(&ruta) else {
        return Ok(con(
            comun,
            [
                ("estado", json!("vacio")),
                ("lineas", json!([])),
                ("lineas_devueltas", json!(0)),
                ("bytes_leidos", json!(0)),
                ("por_tamano", json!(false)),
                ("lineas_omitidas", json!(0)),
                ("truncado", json!(false)),
                ("error", Value::Null),
            ],
        ));
    };
    let por_tamano = tamano > MAX_BYTES;
    let texto = String::from_utf8_lossy(&datos);
    let mut encontradas = py::lineas(&texto);
    if por_tamano && !encontradas.is_empty() {
        // El primer trozo puede estar a medias.
        encontradas.remove(0);
    }
    let omitidas = encontradas.len().saturating_sub(lineas);
    let mut visibles = Vec::new();
    for linea in &encontradas[omitidas..] {
        let linea = recortar(linea);
        if !redactable(&linea) {
            return Err(Problema::Original);
        }
        visibles.push(Value::from(redactar(&linea)));
    }
    let devueltas = visibles.len();
    Ok(con(
        comun,
        [
            ("estado", json!("ok")),
            ("lineas", Value::Array(visibles)),
            ("lineas_devueltas", json!(devueltas)),
            ("bytes_leidos", json!(datos.len())),
            ("por_tamano", json!(por_tamano)),
            ("lineas_omitidas", json!(omitidas)),
            ("truncado", json!(por_tamano || omitidas > 0)),
            ("error", Value::Null),
        ],
    ))
}

fn con<const N: usize>(
    mut mapa: Map<String, Value>,
    campos: [(&str, Value); N],
) -> Map<String, Value> {
    for (clave, valor) in campos {
        mapa.insert(clave.to_owned(), valor);
    }
    mapa
}

/// Una línea de más de `MAX_LONGITUD_LINEA` caracteres se corta y se marca.
pub(super) fn recortar(linea: &str) -> String {
    match linea.char_indices().nth(MAX_LONGITUD_LINEA) {
        Some((corte, _)) => format!("{} … [recortado]", &linea[..corte]),
        None => linea.to_owned(),
    }
}

/// El tamaño del archivo y sus últimos `MAX_BYTES`, o `None` si algo falla al leerlo (`OSError`).
pub(super) fn cola(ruta: &str) -> Option<(u64, Vec<u8>)> {
    let tamano = std::fs::metadata(ruta).ok()?.len();
    let mut archivo = std::fs::File::open(ruta).ok()?;
    archivo
        .seek(SeekFrom::Start(tamano.saturating_sub(MAX_BYTES)))
        .ok()?;
    let mut datos = Vec::new();
    archivo.read_to_end(&mut datos).ok()?;
    Some((tamano, datos))
}

/// `resolver(servidor)`: `(ruta, origen)` de un registro conocido, tras `realpath`.
fn resolver(rutas: &RutasBrida, servidor: &str) -> Result<(String, &'static str), Problema> {
    static NOMBRE: std::sync::OnceLock<Regex> = std::sync::OnceLock::new();
    let nombre = NOMBRE.get_or_init(|| {
        Regex::new(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,79}$")
            .unwrap_or_else(|e| unreachable!("patrón fijo válido: {e}"))
    });
    if !nombre.is_match(servidor) || servidor.contains("..") {
        return Err(Problema::Valor("nombre de servidor no válido".to_owned()));
    }
    let base = util::realpath(&rutas.logs_servicios());
    let permitidas = raices_conocidas(rutas, &base);
    if let Some(log) = log_de_instancia(rutas, servidor)? {
        let ruta = util::realpath(&log);
        if dentro(&ruta, &permitidas) {
            return Ok((ruta, "instancia"));
        }
    }
    let candidata = util::realpath(&format!("{base}/{servidor}.log"));
    if dentro(&candidata, &permitidas)
        && util::directorio(&candidata) == base
        && Path::new(&candidata).is_file()
    {
        return Ok((candidata, "servicio"));
    }
    Err(Problema::Valor(format!(
        "no hay registro de «{servidor}» en este equipo"
    )))
}

/// El campo `log` de la instancia en el registro, si es un texto verdadero. Un registro que no se
/// lee o no es un objeto vale `{}`; lo que `serde_json` no lee, o un `log` que no es texto (el
/// original lo pasaría por `str()`), lo resuelve el original.
fn log_de_instancia(rutas: &RutasBrida, servidor: &str) -> Result<Option<String>, Problema> {
    let Ok(bytes) = std::fs::read(rutas.instancias()) else {
        return Ok(None);
    };
    let Ok(texto) = std::str::from_utf8(&bytes) else {
        return Ok(None);
    };
    let registro: Value = serde_json::from_str(texto).map_err(|_| Problema::Original)?;
    let Some(Value::Object(datos)) = registro.get(servidor) else {
        return Ok(None);
    };
    match datos.get("log") {
        Some(Value::String(log)) if log.contains('\0') => Err(Problema::Original),
        Some(Value::String(log)) if !log.is_empty() => Ok(Some(log.clone())),
        Some(otro) if brida_nucleo::json_py::verdadero(Some(otro)) => Err(Problema::Original),
        _ => Ok(None),
    }
}

/// `_raices_conocidas(servicios)`: las carpetas de logs que escribe el gestor, tras `realpath`.
fn raices_conocidas(rutas: &RutasBrida, servicios: &str) -> Vec<String> {
    let casa = util::realpath(rutas.home_canonico());
    [
        format!("{casa}/.minimax"),
        format!("{casa}/.omp"),
        format!("{casa}/.gentle-shell"),
        format!("{casa}/.config/modelos-locales"),
        rutas.logs_servicios(),
        servicios.to_owned(),
    ]
    .iter()
    .filter(|c| !c.is_empty())
    .map(|c| util::realpath(c))
    .collect()
}

/// `_dentro(ruta, raices)`: acaba en `.log` y `commonpath((ruta, raiz)) == raiz` para alguna raíz.
#[expect(
    clippy::case_sensitive_file_extension_comparisons,
    reason = "`str.endswith` del original distingue mayúsculas: `X.LOG` no es un log conocido"
)]
fn dentro(ruta: &str, raices: &[String]) -> bool {
    ruta.ends_with(".log") && raices.iter().any(|raiz| commonpath(ruta, raiz) == *raiz)
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn commonpath_de_rutas_absolutas() {
        assert_eq!(commonpath("/a/b/c.log", "/a/b"), "/a/b");
        assert_eq!(commonpath("/a/bc.log", "/a/b"), "/a");
        assert_eq!(commonpath("/x.log", "/"), "/");
        assert!(dentro("/a/b/c.log", &["/a/b".to_owned()]));
        assert!(!dentro("/a/b/c.txt", &["/a/b".to_owned()]), "sin .log");
        assert!(
            !dentro("/a/bc.log", &["/a/b".to_owned()]),
            "prefijo de texto"
        );
    }

    #[test]
    fn recorta_por_caracteres_y_no_por_bytes() {
        let larga = "ñ".repeat(MAX_LONGITUD_LINEA + 1);
        let recortada = recortar(&larga);
        assert_eq!(
            recortada,
            format!("{} … [recortado]", "ñ".repeat(MAX_LONGITUD_LINEA))
        );
        assert_eq!(recortar("corta"), "corta");
    }

    #[test]
    fn el_codigo_sale_del_mensaje() {
        let codigo = |m: &str| {
            de_valor(m)["error"]["codigo"]
                .as_str()
                .unwrap_or_default()
                .to_owned()
        };
        assert_eq!(
            codigo("logs necesita <servidor> [--lineas N] --json"),
            "servidor"
        );
        assert_eq!(codigo("no hay registro de «x» en este equipo"), "servidor");
        assert_eq!(codigo("fuera de rango"), "entrada");
    }
}
