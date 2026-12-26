//! `modelos-control motores-descubrir --json [--refrescar]` (`novedades.motores_descubrir`): los motores
//! nuevos que se publicaron en GitHub, sin instalar nada.
//!
//! Se responde aquí la respuesta de la caché vigente (de menos de un día, o de menos de una hora si se pide
//! refrescar, con su aviso). Una caché que falta o caducó pregunta a la API de GitHub y la reescribe: eso lo
//! resuelve el original.

use std::process::ExitCode;
use std::time::{SystemTime, UNIX_EPOCH};

use brida_nucleo::estado::Fallo;
use brida_nucleo::{RutasBrida, json_py, util};
use serde_json::{Map, Value, json};

use super::{Respuesta, arrancar, responder};

/// `VIGENCIA_MOTORES_S` y `LIMITE_DEMANDA_S`.
const VIGENCIA_S: f64 = 24.0 * 3600.0;
const LIMITE_DEMANDA_S: f64 = 3600.0;
/// `len(CONSULTAS_GITHUB)`.
const CONSULTAS_GITHUB: usize = 8;
/// Las categorías de `_por_categoria`, en su orden.
const CATEGORIAS: [&str; 6] = [
    "motor_texto",
    "motor_imagen",
    "motor_audio",
    "motor_video",
    "cliente",
    "otro",
];
/// El último segundo que `datetime.fromtimestamp` representa (31-12-9999 23:59:59 UTC).
const MAX_SEGUNDO: i64 = 253_402_300_799;

/// Responde `motores-descubrir` o declina (`None`) antes de imprimir nada.
pub(super) fn ejecutar(argumentos: &[String]) -> Option<ExitCode> {
    let rutas = arrancar(argumentos)?;
    let resto = argumentos.get(1..)?;
    // `set(argv[1:]) <= {"--json", "--refrescar"} and "--json" in argv[1:]`; otra forma sigue en el original.
    let forma = resto.iter().all(|a| a == "--json" || a == "--refrescar")
        && resto.iter().any(|a| a == "--json");
    if !forma {
        return None;
    }
    let pedido = if resto.iter().any(|a| a == "--refrescar") {
        Pedido::Refrescar
    } else {
        Pedido::Leer
    };
    responder(&rutas, descubrir(&rutas, pedido, ahora()))
}

fn ahora() -> f64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0.0, |d| d.as_secs_f64())
}

/// Con `--refrescar` o sin él.
#[derive(Clone, Copy, PartialEq, Eq)]
enum Pedido {
    Leer,
    Refrescar,
}

/// `motores_descubrir(refrescar)` mientras la caché vale.
fn descubrir(rutas: &RutasBrida, pedido: Pedido, ahora: f64) -> Respuesta {
    let refrescar = pedido == Pedido::Refrescar;
    let cache = leer_cache(&rutas.estado("novedades-motores.json"))?;
    // Sin una caché entera se pregunta a GitHub.
    let entera = cache.get("novedades").is_some_and(Value::is_array)
        && cache
            .get("ts")
            .is_some_and(|ts| ts.is_number() || ts.is_boolean());
    if !entera {
        return Err(Fallo::Original);
    }
    let ts = marca(cache.get("ts"))?;
    if !vigente(ts, pedido, ahora) {
        return Err(Fallo::Original);
    }
    let campo = |clave: &str| match cache.get(clave) {
        Some(valor) if json_py::verdadero(Some(valor)) => valor.clone(),
        _ => json!([]),
    };
    let mut salida = Map::new();
    for (clave, valor) in [
        ("version_contrato", json!(1)),
        ("capturado", Value::from(iso(ts)?)),
        ("estado", json!("ok")),
        ("error", Value::Null),
        ("fuentes", campo("fuentes")),
        ("novedades", campo("novedades")),
        ("errores", campo("errores")),
        ("desde_cache", json!(true)),
        ("por_categoria", por_categoria(cache.get("novedades"))?),
    ] {
        salida.insert(clave.to_owned(), valor);
    }
    if refrescar {
        salida.insert(
            "aviso".to_owned(),
            json!("solo se puede actualizar una vez por hora"),
        );
        salida.insert(
            "proximo_permitido".to_owned(),
            Value::from(iso(ts + LIMITE_DEMANDA_S)?),
        );
    }
    salida.insert(
        "red".to_owned(),
        json!({
            "usa": true,
            "proveedores": ["GitHub"],
            "peticiones_estimadas": CONSULTAS_GITHUB,
            "coste_conocido": "API pública de GitHub sin token (cupo de búsqueda: 10 por minuto)",
        }),
    );
    salida.insert("instala".to_owned(), json!(false));
    Ok(salida)
}

/// La caché vale: menos de un día, o menos de una hora si se pide refrescar.
fn vigente(ts: f64, pedido: Pedido, ahora: f64) -> bool {
    let tope = match pedido {
        Pedido::Leer => VIGENCIA_S,
        Pedido::Refrescar => LIMITE_DEMANDA_S,
    };
    util::reciente(ts, tope, ahora)
}

/// `util.leer_json(CACHE_MOTORES, {}) or {}`: lo que no se lee o no es un objeto vale `{}`.
fn leer_cache(ruta: &str) -> Result<Map<String, Value>, Fallo> {
    let Ok(bytes) = std::fs::read(ruta) else {
        return Ok(Map::new());
    };
    let Ok(texto) = std::str::from_utf8(&bytes) else {
        return Ok(Map::new());
    };
    match json_py::cargar(texto)? {
        Some(Value::Object(cache)) => Ok(cache),
        _ => Ok(Map::new()),
    }
}

/// `float(cache.get("ts") or 0)`. Un texto lo convierte `float()` a su manera: el original.
fn marca(ts: Option<&Value>) -> Result<f64, Fallo> {
    match ts {
        None | Some(Value::Null | Value::Bool(false)) => Ok(0.0),
        Some(Value::Bool(true)) => Ok(1.0),
        Some(Value::Number(n)) => n.as_f64().filter(|f| f.is_finite()).ok_or(Fallo::Original),
        Some(_) => Err(Fallo::Original),
    }
}

/// `_por_categoria(cache.get("novedades") or [])`.
fn por_categoria(novedades: Option<&Value>) -> Result<Value, Fallo> {
    let mut cuentas = [0_u64; CATEGORIAS.len()];
    match novedades {
        Some(Value::Array(lista)) => {
            for n in lista {
                let Value::Object(n) = n else { continue };
                match n.get("categoria") {
                    Some(Value::String(c)) => {
                        if let Some(i) = CATEGORIAS.iter().position(|k| k == c) {
                            cuentas[i] += 1;
                        }
                    }
                    // Una lista o un objeto no se pueden buscar en un dict (`TypeError`).
                    Some(Value::Array(_) | Value::Object(_)) => return Err(Fallo::excepcion()),
                    _ => {}
                }
            }
        }
        // Un objeto o un texto se recorren por claves o caracteres: ninguno es un dict.
        None | Some(Value::Null | Value::Object(_) | Value::String(_) | Value::Bool(false)) => {}
        Some(Value::Number(n)) if n.as_f64() == Some(0.0) => {}
        // Un número o `true` no se recorren (`TypeError`).
        Some(_) => return Err(Fallo::excepcion()),
    }
    Ok(Value::Object(
        CATEGORIAS
            .iter()
            .zip(cuentas)
            .map(|(k, n)| ((*k).to_owned(), Value::from(n)))
            .collect(),
    ))
}

/// `_iso(ts)`: `datetime.fromtimestamp(ts, timezone.utc).isoformat(timespec="seconds")`. Lo que
/// `datetime` o `jiff` no representan lo resuelve el original.
fn iso(ts: f64) -> Result<String, Fallo> {
    if !ts.is_finite() || ts < 0.0 {
        return Err(Fallo::Original);
    }
    // CPython separa la fracción, redondea los microsegundos al par y, si llegan a un millón, suma
    // un segundo antes de cortar a segundos.
    let mut segundos = ts.trunc();
    if ((ts - segundos) * 1e6).round_ties_even() >= 1e6 {
        segundos += 1.0;
    }
    // Ya es entero, finito y no negativo: su texto sin decimales es el entero.
    let segundos = format!("{segundos:.0}").parse::<i64>().ok();
    let instante = segundos
        .filter(|s| *s <= MAX_SEGUNDO)
        .and_then(|s| jiff::Timestamp::from_second(s).ok())
        .ok_or(Fallo::Original)?;
    Ok(instante.strftime("%Y-%m-%dT%H:%M:%S+00:00").to_string())
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn iso_redondea_los_microsegundos_como_cpython() {
        assert_eq!(iso(0.0).ok().as_deref(), Some("1970-01-01T00:00:00+00:00"));
        assert_eq!(
            iso(4_102_444_800.0).ok().as_deref(),
            Some("2100-01-01T00:00:00+00:00")
        );
        assert_eq!(
            iso(1.999_999_6).ok().as_deref(),
            Some("1970-01-01T00:00:02+00:00"),
            "los microsegundos redondean al segundo siguiente"
        );
        assert_eq!(
            iso(1.999_999_4).ok().as_deref(),
            Some("1970-01-01T00:00:01+00:00")
        );
        assert_eq!(
            iso(4_102_444_800.999_999_5).ok().as_deref(),
            Some("2100-01-01T00:00:01+00:00")
        );
        assert_eq!(
            iso(253_402_200_000.0).ok().as_deref(),
            Some("9999-12-30T20:00:00+00:00")
        );
        // El último día del año 9999 lo representa `datetime` pero no `jiff`: deriva.
        assert!(iso(253_402_300_799.0).is_err());
        assert!(iso(253_402_300_800.0).is_err());
        assert!(iso(-1.0).is_err());
    }

    #[test]
    fn cuenta_las_categorias_conocidas() {
        let cuentas = por_categoria(Some(&json!([
            {"categoria": "motor_texto"}, {"categoria": "motor_texto"}, {"categoria": "cliente"},
            {"categoria": "rara"}, {"categoria": 5}, "motor_texto", {}
        ])))
        .ok();
        assert_eq!(
            cuentas,
            Some(
                json!({"motor_texto": 2, "motor_imagen": 0, "motor_audio": 0, "motor_video": 0,
                        "cliente": 1, "otro": 0})
            )
        );
        assert!(por_categoria(Some(&json!([{"categoria": ["x"]}]))).is_err());
        assert!(por_categoria(Some(&json!(5))).is_err());
        assert!(por_categoria(Some(&json!(true))).is_err());
        assert!(por_categoria(Some(&json!("abc"))).is_ok());
        assert!(por_categoria(Some(&json!(0))).is_ok());
    }

    #[test]
    fn refrescar_solo_acepta_la_cache_de_la_ultima_hora() {
        let vale = |edad: f64, pedido| vigente(1_000_000.0 - edad, pedido, 1_000_000.0);
        assert!(vale(7200.0, Pedido::Leer));
        assert!(!vale(7200.0, Pedido::Refrescar));
        assert!(vale(3599.0, Pedido::Refrescar));
        assert!(!vale(3600.0, Pedido::Refrescar));
        assert!(!vale(86400.0, Pedido::Leer));
        assert!(vale(0.0, Pedido::Refrescar));
        assert!(
            !vale(-60.0, Pedido::Refrescar) && !vale(-60.0, Pedido::Leer),
            "una marca en el futuro no bloquea la actualización"
        );
    }

    #[test]
    fn la_marca_es_la_de_float() {
        assert_eq!(marca(None).ok(), Some(0.0));
        assert_eq!(marca(Some(&json!(true))).ok(), Some(1.0));
        assert_eq!(marca(Some(&json!(12.5))).ok(), Some(12.5));
        assert!(matches!(marca(Some(&json!("12"))), Err(Fallo::Original)));
        assert!(matches!(marca(Some(&json!([1]))), Err(Fallo::Original)));
    }
}
