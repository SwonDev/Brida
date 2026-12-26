//! `modelos-control uso [--dias N] [--modelo M] [--motor X] [--por hora|dia]`: el historial de uso
//! agregado (`brida_nucleo::historial`) tras resumir las peticiones nuevas, con la tasa de caché
//! de prompts por versión y sus regresiones.

use std::collections::HashMap;
use std::process::ExitCode;

use brida_nucleo::estado::Fallo;
use brida_nucleo::frases;
use brida_nucleo::historial::{Historial, Por};
use serde_json::{Map, Value};

use super::medidas::ahora;
use super::{linea, preparar};

/// Responde `uso …` o declina (`None`) mientras no haya escrito nada.
pub(crate) fn ejecutar(argumentos: &[String]) -> Option<ExitCode> {
    let rutas = preparar(argumentos)?;
    let opciones = opciones(argumentos.get(1..).unwrap_or_default());
    let dias = dias(opciones.get("--dias").copied())?;
    let historial = Historial::de(&rutas);
    match historial.ingerir(ahora()) {
        Ok(()) => {}
        Err(Fallo::Excepcion) => {
            // Ya guardó en SQLite: devolver la orden sumaría dos veces las mismas peticiones.
            linea(
                &mut std::io::stderr().lock(),
                "modelos-control uso: no se pudo guardar el cursor del historial",
            );
            return Some(ExitCode::FAILURE);
        }
        Err(_) => return None,
    }
    // Tras `ingerir()` se puede devolver la orden: el cursor avanzó y el original no repite nada.
    let sobre = sobre(&historial, &opciones, dias).ok()?;
    linea(
        &mut std::io::stdout().lock(),
        &frases::volcar(rutas.entorno(), Value::Object(sobre)),
    );
    rutas.limpiar_scratch_aislado();
    Some(ExitCode::SUCCESS)
}

/// `{a[i]: a[i + 1] for i in range(1, len(a) - 1) if a[i].startswith("--")}`: la última gana.
fn opciones(resto: &[String]) -> HashMap<&str, &str> {
    resto
        .windows(2)
        .filter_map(|par| match par {
            [clave, valor] if clave.starts_with("--") => Some((clave.as_str(), valor.as_str())),
            _ => None,
        })
        .collect()
}

/// `min(3650.0, max(0.01, float(op.get("--dias", 7))))`, con 7 si no es un número. `None` si el
/// texto tiene una forma que solo `float()` de Python lee igual (espacios, guiones bajos, `inf`…).
fn dias(texto: Option<&str>) -> Option<f64> {
    let Some(texto) = texto else {
        return Some(7.0);
    };
    if !es_decimal(texto) {
        return None;
    }
    let x: f64 = texto.parse().ok()?;
    let x = if x > 0.01 { x } else { 0.01 };
    Some(if 3650.0 < x { 3650.0 } else { x })
}

/// `[+-]?(\d+(\.\d*)?|\.\d+)([eE][+-]?\d+)?` en ASCII.
fn es_decimal(texto: &str) -> bool {
    let sin_signo = texto.strip_prefix(['+', '-']).unwrap_or(texto);
    let (mantisa, exponente) = match sin_signo.split_once(['e', 'E']) {
        Some((m, e)) => (m, Some(e)),
        None => (sin_signo, None),
    };
    let digitos = |t: &str| !t.is_empty() && t.bytes().all(|b| b.is_ascii_digit());
    let mantisa_valida = match mantisa.split_once('.') {
        Some((entera, fraccion)) => {
            (digitos(entera) && (fraccion.is_empty() || digitos(fraccion)))
                || (entera.is_empty() && digitos(fraccion))
        }
        None => digitos(mantisa),
    };
    let exponente_valido =
        exponente.is_none_or(|e| digitos(e.strip_prefix(['+', '-']).unwrap_or(e)));
    mantisa_valida && exponente_valido
}

fn sobre(
    historial: &Historial,
    opciones: &HashMap<&str, &str>,
    dias: f64,
) -> Result<Map<String, Value>, Fallo> {
    // `if modelo`: un texto vacío no filtra.
    let filtro = |clave: &str| opciones.get(clave).copied().filter(|v| !v.is_empty());
    let por = if opciones.get("--por") == Some(&"dia") {
        Por::Dia
    } else {
        Por::Hora
    };
    let filas = historial.consultar(dias, filtro("--modelo"), filtro("--motor"), por, ahora())?;
    let cache = historial.cache(dias.max(30.0), ahora())?;
    let regresiones = historial.regresiones(ahora())?;
    let mut sobre = Map::new();
    sobre.insert("version_contrato".to_owned(), Value::from(1));
    sobre.insert("error".to_owned(), Value::Null);
    sobre.insert(
        "dias".to_owned(),
        serde_json::Number::from_f64(dias).map_or(Value::Null, Value::Number),
    );
    // Antes de esta hora puede haber peticiones contadas dos veces.
    sobre.insert(
        "exacto_desde".to_owned(),
        historial.exacto_desde()?.map_or(Value::Null, Value::from),
    );
    sobre.insert(
        "filas".to_owned(),
        Value::Array(filas.into_iter().map(Value::Object).collect()),
    );
    sobre.insert(
        "cache".to_owned(),
        Value::Array(cache.into_iter().map(Value::Object).collect()),
    );
    sobre.insert(
        "regresiones".to_owned(),
        Value::Array(regresiones.into_iter().map(Value::String).collect()),
    );
    Ok(sobre)
}

#[cfg(test)]
mod pruebas {
    use super::{dias, es_decimal};

    #[test]
    fn dias_como_float_de_python() {
        assert_eq!(dias(None), Some(7.0));
        assert_eq!(dias(Some("0")), Some(0.01));
        assert_eq!(dias(Some("1e9")), Some(3650.0));
        assert_eq!(dias(Some("2.5")), Some(2.5));
        assert_eq!(dias(Some(" 2")), None);
        assert_eq!(dias(Some("1_0")), None);
        assert_eq!(dias(Some("nan")), None);
        for bueno in ["5", "+5", "-5", "5.", ".5", "5e3", "5E-3", "1.5e+2"] {
            assert!(es_decimal(bueno), "{bueno}");
        }
        for malo in ["", ".", "e5", "5e", "5..", "--5", "٣"] {
            assert!(!es_decimal(malo), "{malo}");
        }
    }
}
