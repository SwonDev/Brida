//! `modelos-control recomendaciones [--json]` (`recomendaciones.leer_con_senales`): las recomendaciones
//! del último refresco con sus señales, el catálogo de motores y el radar de `LoRA`, todo desde las cachés
//! y sin consultar nada. `--refrescar` lanza `modelos-recomendar` en segundo plano ([`recomendar`]).

pub(crate) mod calcular;
mod catalogo_motores;
pub(crate) mod fechas;
mod mtplx;
mod origen;
pub(crate) mod por_perfil;
pub(crate) mod recomendar;
mod senales;

use std::process::ExitCode;
use std::sync::LazyLock;

use brida_nucleo::estado::Fallo;
use brida_nucleo::json_py::verdadero;
use brida_nucleo::motores::catalogo as registro_motores;
use brida_nucleo::{RutasBrida, frases};
use regex::Regex;
use serde_json::{Map, Value};

use super::{linea, preparar};
use crate::py;

/// `recomendaciones._SUFIJOS`: las marcas de cuantización, formato y variante del final de un
/// nombre.
static SUFIJOS: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(
        r"(-(mlx|gguf|mtp|mtplx|\d+(\.\d+)?bit|bf16|fp16|fp8|q\d\w*|iq\d\w*|oq\d\w*|awq|gptq|optimized|quality|instruct|it|chat|preview|uncensored|abliterated|[\d.]+bpw|ud|dwq|\d+bpw))+$",
    )
    .unwrap_or_else(|e| unreachable!("patrón fijo: {e}"))
});

/// Responde `recomendaciones …` o declina (`None`).
pub(crate) fn ejecutar(argumentos: &[String]) -> Option<ExitCode> {
    if argumentos.iter().any(|a| a == "--refrescar") {
        return recomendar::refrescar(argumentos);
    }
    let rutas = preparar(argumentos)?;
    let datos = leer_con_senales(&rutas).ok()?;
    linea(
        &mut std::io::stdout().lock(),
        &frases::volcar(rutas.entorno(), Value::Object(datos)),
    );
    rutas.limpiar_scratch_aislado();
    Some(ExitCode::SUCCESS)
}

/// `util.leer_json(ruta, {}) or {}` de algo que se usa como objeto: lo falso es un objeto vacío y
/// lo demás que no sea un objeto lanzaría en el original.
fn objeto(ruta: &str) -> Result<Map<String, Value>, Fallo> {
    match py::leer_json(ruta)? {
        Some(Value::Object(m)) => Ok(m),
        v if !verdadero(v.as_ref()) => Ok(Map::new()),
        _ => Err(Fallo::Original),
    }
}

/// `leer_con_senales()`.
fn leer_con_senales(rutas: &RutasBrida) -> Result<Map<String, Value>, Fallo> {
    // Lo instalado puede haber cambiado desde que se hizo la lista.
    let datos = origen::al_dia(rutas, objeto(&rutas.estado("recomendaciones.json"))?)?;
    let motores = objeto(&rutas.estado("novedades-motores.json"))?;
    let x = objeto(&rutas.estado("novedades-x.json"))?;
    let registro = registro_motores::registro(rutas).map_err(|_| Fallo::Original)?;
    let caches = senales::Caches {
        motores: &motores,
        x: &x,
        registro: &registro,
    };
    let mut resultado = senales::adjuntar(datos, &caches, jiff::Timestamp::now())?;
    // `novedades.leer_cache_motores()`: los objetos de su lista `novedades`.
    let novedades: Vec<Value> = match motores.get("novedades") {
        Some(Value::Array(l)) => l.iter().filter(|n| n.is_object()).cloned().collect(),
        _ => Vec::new(),
    };
    resultado.insert(
        "catalogo_motores".to_owned(),
        Value::Array(catalogo_motores::listar(&novedades)?),
    );
    resultado.insert(
        "catalogo_version".to_owned(),
        Value::from(catalogo_motores::VERSION_CATALOGO),
    );
    match radar(rutas)? {
        Some(radar) => {
            resultado.insert("radar_loras".to_owned(), radar);
        }
        None => {
            resultado.shift_remove("radar_loras");
        }
    }
    Ok(resultado)
}

/// `leer_radar_loras_cache()`: la última consulta manual, si tiene la forma que se enseña.
fn radar(rutas: &RutasBrida) -> Result<Option<Value>, Fallo> {
    Ok(match py::leer_json(&rutas.estado("radar-loras.json"))? {
        Some(radar @ Value::Object(_)) if radar.get("estado").is_some_and(Value::is_string) => {
            Some(radar)
        }
        _ => None,
    })
}

/// `novedades.leer_cache_motores()`: los objetos de la lista `novedades` de la caché; cualquier
/// otra forma es una lista vacía.
fn novedades_motores(rutas: &RutasBrida) -> Result<Vec<Value>, Fallo> {
    Ok(
        match py::leer_json(&rutas.estado("novedades-motores.json"))? {
            Some(Value::Object(cache)) => match cache.get("novedades") {
                Some(Value::Array(l)) => l.iter().filter(|n| n.is_object()).cloned().collect(),
                _ => Vec::new(),
            },
            _ => Vec::new(),
        },
    )
}

/// `familia(nombre)`: «mlx-community/Inkling-2-Mini-oQ4e-mtp» → «inkling-2-mini».
pub(crate) fn familia(nombre: &str) -> String {
    let ultimo = nombre.rsplit('/').next().unwrap_or_default().to_lowercase();
    let mut n = String::with_capacity(ultimo.len());
    let mut corte = false;
    for c in ultimo.chars() {
        if c.is_ascii_lowercase() || c.is_ascii_digit() || c == '.' {
            if corte {
                n.push('-');
                corte = false;
            }
            n.push(c);
        } else {
            corte = true;
        }
    }
    let mut n = n.trim_matches('-').to_owned();
    loop {
        let siguiente = SUFIJOS.replace(&n, "").into_owned();
        if siguiente == n {
            return n;
        }
        n = siguiente;
    }
}

/// `texto.casefold()` de Python para los textos en que coincide con pasar a minúsculas: ASCII y
/// las letras latinas acentuadas salvo las que se pliegan a otra cosa (`ß`, `İ`, `ŉ`, `ſ`, `ǰ`).
/// Lo demás lo resuelve el original.
fn casefold(texto: &str) -> Result<String, Fallo> {
    let mut salida = String::with_capacity(texto.len());
    for c in texto.chars() {
        let seguro = c.is_ascii()
            || (('\u{c0}'..='\u{24f}').contains(&c)
                && !matches!(c, '\u{df}' | '\u{130}' | '\u{149}' | '\u{17f}' | '\u{1f0}'));
        if !seguro {
            return Err(Fallo::Original);
        }
        salida.extend(c.to_lowercase());
    }
    Ok(salida)
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn la_familia_quita_las_marcas_del_final() {
        assert_eq!(
            familia("mlx-community/Inkling-2-Mini-oQ4e-mtp"),
            "inkling-2-mini"
        );
        assert_eq!(
            familia("unsloth/Qwen3.8-30B-A3B-Instruct-GGUF"),
            "qwen3.8-30b-a3b"
        );
        assert_eq!(familia("x/Modelo-8bit-mlx-4.5bpw"), "modelo");
        assert_eq!(familia("Solo"), "solo");
    }

    #[test]
    fn el_plegado_deriva_lo_que_no_sabe() {
        assert_eq!(casefold("VÍDEO"), Ok("vídeo".to_owned()));
        assert_eq!(casefold("Straße"), Err(Fallo::Original));
    }
}
