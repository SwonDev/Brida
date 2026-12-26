//! `modelos-control estado-app --json` (`app_api.estado_app`): el estado de los modelos que
//! enseña la App, con `estado_menu()`, los modelos de servicio del inventario y los endpoints
//! compatibles con `OpenAI` de los servidores vivos.
//!
//! Lo que lanza `estado_menu` es el error genérico de la orden; lo que lanzan los modelos de
//! servicio o los endpoints deja su lista vacía, como el original. Lo que solo él resuelve igual
//! (entre ello, el contrato de recursos con un modelo completo) se le deriva entero.

mod endpoints;
mod pesos;
pub(in crate::app) mod servicio;

use std::os::unix::fs::MetadataExt as _;
use std::process::ExitCode;

use brida_nucleo::estado::Fallo;
use brida_nucleo::programas_ajenos::Programa;
use brida_nucleo::recomendaciones::repo_de;
use brida_nucleo::{RutasBrida, memoria_sistema};
use serde_json::{Map, Value, json};

use super::{Respuesta, arrancar, responder};
use crate::modelos_control::menu::estado_menu;
use crate::otros_programas;

/// `app_api.VERSION`.
const VERSION_CONTRATO: i64 = 1;

/// Atiende `estado-app --json`; cualquier otra forma, el original.
pub(super) fn ejecutar(argumentos: &[String]) -> Option<ExitCode> {
    if argumentos.get(1..) != Some(&["--json".to_owned()][..]) {
        return None;
    }
    let rutas = arrancar(argumentos)?;
    let respuesta = estado_app(&rutas);
    responder(&rutas, respuesta)
}

/// `estado_app()`.
fn estado_app(rutas: &RutasBrida) -> Respuesta {
    let vigilante = rutas.estado("vigilante.json");
    // La marca y los sueltos deben venir de la misma versión del archivo.
    let antes = mtime(&vigilante);
    let menu = estado_menu(rutas)?;
    let otros = otros_programas::ahora(rutas)?
        .iter()
        .map(Programa::a_json)
        .collect();
    let wired = memoria_sistema::wired_gib();
    let usada = memoria_sistema::memoria_usada_gib();
    let presion = memoria_sistema::presion_memoria(rutas);
    let ram = memoria_sistema::ram_total_gib();
    let despues = mtime(&vigilante);
    let capturado = iso_utc(jiff::Timestamp::now());
    let sueltos_capturado = match (antes, despues) {
        (Some(a), Some(d)) if a.to_bits() == d.to_bits() => json!(iso_utc(marca(a)?)),
        _ => Value::Null,
    };
    let modelos_servicio = sin_excepcion(servicio::modelos_servicio(rutas))?;
    let endpoints = sin_excepcion(endpoints::descubrir(rutas, &menu.modelos))?;
    let modelos = con_repositorio(rutas, menu.modelos.into_iter().map(|m| m.ficha).collect())?;
    let mut salida = Map::new();
    for (clave, valor) in [
        ("version_contrato", json!(VERSION_CONTRATO)),
        ("capturado", json!(capturado)),
        ("sueltos_capturado", sueltos_capturado),
        ("fuente", json!("estado_menu")),
        ("wired_gib", json!(wired)),
        ("memoria_usada_gib", json!(usada)),
        ("ram_total_gib", json!(ram)),
        ("presion", json!(presion)),
        ("modelos", Value::Array(modelos)),
        ("sueltos", Value::Array(menu.sueltos)),
        ("otros_programas", Value::Array(otros)),
        ("modelos_servicio", Value::Array(modelos_servicio)),
        ("endpoints", Value::Array(endpoints)),
        ("error", Value::Null),
    ] {
        salida.insert(clave.to_owned(), valor);
    }
    Ok(salida)
}

/// `_con_repositorio(modelos)`: de dónde salió cada modelo. Con él, el Asistente entiende «Qwen4» donde hace
/// falta «autor/modelo». Va aquí y no en `estado_menu`, que lee la barra cada pocos segundos.
fn con_repositorio(
    rutas: &RutasBrida,
    modelos: Vec<Map<String, Value>>,
) -> Result<Vec<Value>, Fallo> {
    let catalogo = brida_nucleo::estado::catalogo(rutas)?;
    let entorno = rutas.entorno();
    Ok(modelos
        .into_iter()
        .map(|mut ficha| {
            let repo = ficha
                .get("id")
                .and_then(Value::as_str)
                .and_then(|id| catalogo.get(id)?.as_object())
                .and_then(|spec| repo_de(spec, entorno.home_para_expandir(), entorno.cwd()));
            ficha.insert("repo".to_owned(), json!(repo));
            Value::Object(ficha)
        })
        .collect())
}

/// `try: … except Exception: return []`.
fn sin_excepcion(resultado: Result<Vec<Value>, Fallo>) -> Result<Vec<Value>, Fallo> {
    match resultado {
        Err(Fallo::Excepcion) => Ok(Vec::new()),
        otro => otro,
    }
}

/// `os.path.getmtime(ruta)` como lo da `CPython`, o `None` si no se puede leer.
#[expect(
    clippy::as_conversions,
    clippy::cast_precision_loss,
    reason = "es la misma conversión a double que hace CPython"
)]
pub(in crate::app) fn mtime(ruta: &str) -> Option<f64> {
    let meta = std::fs::metadata(ruta).ok()?;
    Some(meta.mtime() as f64 + meta.mtime_nsec() as f64 * 1e-9)
}

/// `datetime.fromtimestamp(t, timezone.utc)` hasta el segundo: los microsegundos se redondean
/// al par más cercano y pueden llevar al segundo siguiente. Una marca anterior a 1970 se deriva.
#[expect(
    clippy::as_conversions,
    clippy::cast_possible_truncation,
    reason = "la marca es finita, positiva y cabe en un i64"
)]
pub(crate) fn marca(t: f64) -> Result<jiff::Timestamp, Fallo> {
    if !t.is_finite() || t < 0.0 || t > 1e15 {
        return Err(Fallo::Original);
    }
    let segundos = t.trunc();
    let micro = ((t - segundos) * 1e6).round_ties_even();
    let segundos = segundos as i64 + i64::from(micro >= 1e6);
    jiff::Timestamp::from_second(segundos).map_err(|_| Fallo::Original)
}

/// `isoformat(timespec="seconds")` de una hora en UTC.
pub(in crate::app) fn iso_utc(momento: jiff::Timestamp) -> String {
    momento.strftime("%Y-%m-%dT%H:%M:%S+00:00").to_string()
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn la_marca_del_vigilante_como_fromtimestamp() {
        let iso = |t: f64| marca(t).map(iso_utc);
        assert_eq!(iso(0.0), Ok("1970-01-01T00:00:00+00:00".to_owned()));
        assert_eq!(
            iso(1e9 + 0.999_999_4),
            Ok("2001-09-09T01:46:40+00:00".to_owned())
        );
        assert_eq!(
            iso(1e9 + 0.999_999_6),
            Ok("2001-09-09T01:46:41+00:00".to_owned())
        );
        assert_eq!(iso(-1.0), Err(Fallo::Original));
    }
}
