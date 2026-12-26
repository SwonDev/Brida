//! `ajuste.calibracion()`: la eficiencia por motor medida en este Mac, desde las pruebas `ok` de
//! `pruebas.jsonl` y los `tok_s_medido` del catálogo, con los bytes activos de cada `config.json`.

use std::collections::{BTreeMap, BTreeSet};
use std::path::Path;

use serde_json::{Map, Value};

use super::config::{parametros_activos, parametros_totales};
use super::{GB_POR_GIB, flotante};
use crate::estado::Fallo;
use crate::{RutasBrida, hardware, json_py, util};

/// `LIMITES_EFICIENCIA`: la mediana por motor se recorta a este rango.
const LIMITES_EFICIENCIA: (f64, f64) = (0.15, 1.5);
/// `FRACCION_ATIPICA`: por debajo de esta fracción de la mejor del motor, la prueba es un fallo.
const FRACCION_ATIPICA: f64 = 0.25;

/// `float(texto)` de Python: `Ok(None)` donde lanza `ValueError`. Los guiones bajos y lo que no
/// es ASCII los resuelve el original.
fn float_de_texto(texto: &str) -> Result<Option<f64>, Fallo> {
    if !texto.is_ascii() || texto.contains('_') {
        return Err(Fallo::Original);
    }
    let limpio = texto.trim_matches(|c: char| c.is_ascii_whitespace() || c == '\x0b');
    Ok(limpio.parse().ok())
}

/// `float(valor)` de un valor JSON: `Ok(None)` donde lanza `TypeError` o `ValueError`.
fn float_de(valor: Option<&Value>) -> Result<Option<f64>, Fallo> {
    match valor {
        None | Some(Value::Null | Value::Array(_) | Value::Object(_)) => Ok(None),
        Some(Value::Bool(b)) => Ok(Some(if *b { 1.0 } else { 0.0 })),
        Some(Value::Number(n)) => match n.as_i64() {
            Some(entero) => flotante(entero).map(Some),
            None if n.is_f64() => Ok(n.as_f64()),
            None => Err(Fallo::Original),
        },
        Some(Value::String(s)) => float_de_texto(s),
    }
}

/// `util.leer_json(ruta, None)` con la lectura de `json` de Python: `None` si no se puede leer o
/// no es JSON.
fn leer_json(ruta: &Path) -> Result<Option<Value>, Fallo> {
    match std::fs::read(ruta).map(String::from_utf8) {
        Ok(Ok(texto)) => json_py::cargar(&texto),
        _ => Ok(None),
    }
}

/// `max(a, b)` de Python con flotantes: `b` solo si es mayor.
fn mayor(a: f64, b: f64) -> f64 {
    if b > a { b } else { a }
}

/// `_leer_registro(ruta)`: los objetos de cada línea JSON; las líneas que no lo son se saltan.
fn leer_registro(ruta: &str) -> Result<Vec<Map<String, Value>>, Fallo> {
    let Ok(bytes) = std::fs::read(ruta) else {
        return Ok(Vec::new());
    };
    // Un `UnicodeDecodeError` al iterar no es `OSError`: el original lanza.
    let texto = String::from_utf8(bytes).map_err(|_| Fallo::Original)?;
    let mut filas = Vec::new();
    for linea in texto.split_inclusive(['\n', '\r']) {
        if let Some(Value::Object(fila)) = json_py::cargar(linea)? {
            filas.push(fila);
        }
    }
    Ok(filas)
}

/// Un texto verdadero de la fila (`motor` o `modelo`); `None` si es falso. Otro tipo verdadero lo
/// resuelve el original (puede no ser hashable o no casar con las claves del catálogo).
fn texto_verdadero(valor: Option<&Value>) -> Result<Option<String>, Fallo> {
    match valor {
        Some(Value::String(s)) if !s.is_empty() => Ok(Some(s.clone())),
        otro if !json_py::verdadero(otro) => Ok(None),
        _ => Err(Fallo::Original),
    }
}

/// `x.get(clave) or {}` sobre un objeto, o el original si `x` es otra cosa verdadera.
fn objeto<'a>(
    valor: Option<&'a Value>,
    vacio: &'a Map<String, Value>,
) -> Result<&'a Map<String, Value>, Fallo> {
    match valor {
        Some(Value::Object(m)) => Ok(m),
        otro if !json_py::verdadero(otro) => Ok(vacio),
        _ => Err(Fallo::Original),
    }
}

/// `os.path.expanduser(ruta)` con el `HOME` del proceso; `~usuario` lo resuelve el original.
fn expandir(ruta: &str, home: &str) -> Result<String, Fallo> {
    if ruta == "~" {
        return Ok(home.to_owned());
    }
    if let Some(resto) = ruta.strip_prefix("~/") {
        let base = home.trim_end_matches('/');
        return Ok(format!("{base}/{resto}"));
    }
    if ruta.starts_with('~') {
        return Err(Fallo::Original);
    }
    Ok(ruta.to_owned())
}

/// `_config_de(spec, motor_spec)`: el `config.json` de las rutas del motor o del catálogo.
fn config_de(
    spec: &Map<String, Value>,
    motor_spec: &Map<String, Value>,
    home: &str,
) -> Result<Option<Map<String, Value>>, Fallo> {
    for ruta in [
        motor_spec.get("pesos"),
        motor_spec.get("ruta"),
        spec.get("ruta"),
    ] {
        if !json_py::verdadero(ruta) {
            continue;
        }
        let Some(Value::String(ruta)) = ruta else {
            return Err(Fallo::Original);
        };
        if ruta.contains('\0') {
            return Err(Fallo::Original);
        }
        let real = util::realpath(&expandir(ruta, home)?);
        let carpeta = if Path::new(&real).is_dir() {
            real
        } else {
            util::directorio(&real)
        };
        if let Some(Value::Object(config)) = leer_json(&Path::new(&carpeta).join("config.json"))? {
            return Ok(Some(config));
        }
    }
    Ok(None)
}

/// La mediana de `statistics.median`; `None` con la lista vacía, donde el original lanza
/// `StatisticsError` (pasa si todas las eficiencias del motor son negativas).
#[expect(
    clippy::manual_midpoint,
    reason = "statistics.median suma y divide: el mismo redondeo que el original"
)]
fn mediana(valores: &mut [f64]) -> Option<f64> {
    valores.sort_by(f64::total_cmp);
    let n = valores.len();
    let alto = valores.get(n / 2).copied()?;
    if n % 2 == 1 {
        Some(alto)
    } else {
        let bajo = valores.get(n.checked_sub(2)? / 2).copied()?;
        Some((bajo + alto) / 2.0)
    }
}

/// `calibracion()`: la eficiencia por motor, recortada a `LIMITES_EFICIENCIA` y redondeada a
/// cuatro decimales, en el orden de los motores. Vacía sin ancho de banda o sin medidas.
///
/// # Errors
///
/// [`Fallo::Original`] con un perfil, un registro o un catálogo que solo el original recorre igual.
pub fn calibracion(rutas: &RutasBrida) -> Result<Map<String, Value>, Fallo> {
    let perfil = hardware::perfil(rutas).ok_or(Fallo::Original)?;
    let catalogo = match leer_json(Path::new(rutas.catalogo()))? {
        Some(Value::Object(m)) => m,
        // Uno que no es un objeto cuenta como que falta.
        _ => Map::new(),
    };
    let ancho_valor = perfil.get("ancho_banda_gbs");
    if !json_py::verdadero(ancho_valor) {
        return Ok(Map::new());
    }
    let ancho = float_de(ancho_valor)?.ok_or(Fallo::Original)?;
    let mut mejores: BTreeMap<(String, String), f64> = BTreeMap::new();
    for fila in leer_registro(&rutas.estado("pruebas.jsonl"))? {
        if fila.get("estado").and_then(Value::as_str) != Some("ok") {
            continue;
        }
        let (Some(motor), Some(modelo)) = (
            texto_verdadero(fila.get("motor"))?,
            texto_verdadero(fila.get("modelo"))?,
        ) else {
            continue;
        };
        let Some(medida) = float_de(fila.get("tok_s"))? else {
            continue;
        };
        if medida > 0.0 {
            let anterior = mejores.get(&(motor.clone(), modelo.clone())).copied();
            mejores.insert((motor, modelo), mayor(anterior.unwrap_or(0.0), medida));
        }
    }
    let mut parejas: BTreeSet<(String, String)> = mejores.keys().cloned().collect();
    let vacio = Map::new();
    for (ident, spec) in &catalogo {
        let Value::Object(spec) = spec else {
            continue;
        };
        for (motor, ms) in objeto(spec.get("motores"), &vacio)? {
            if let Value::Object(ms) = ms
                && json_py::verdadero(ms.get("tok_s_medido"))
            {
                parejas.insert((motor.clone(), ident.clone()));
            }
        }
    }
    let mut por_motor: BTreeMap<String, Vec<f64>> = BTreeMap::new();
    for (motor, modelo) in parejas {
        let spec = objeto(catalogo.get(&modelo), &vacio)?;
        let motor_spec = objeto(objeto(spec.get("motores"), &vacio)?.get(&motor), &vacio)?;
        let medido = float_de(
            motor_spec
                .get("tok_s_medido")
                .filter(|v| json_py::verdadero(Some(v))),
        )?;
        let mejor_medida = mayor(
            mejores
                .get(&(motor.clone(), modelo.clone()))
                .copied()
                .unwrap_or(0.0),
            medido.unwrap_or(0.0),
        );
        let pesos_valor = Some(motor_spec.get("pesos_gib"))
            .flatten()
            .filter(|v| json_py::verdadero(Some(v)))
            .or_else(|| spec.get("pesos_gib"));
        let config = config_de(spec, motor_spec, rutas.home())?;
        let (total, activos) = match config.as_ref().filter(|c| !c.is_empty()) {
            Some(c) => (parametros_totales(c)?, parametros_activos(c, None)?),
            None => (None, None),
        };
        let (Some(total), Some(activos)) = (total.filter(|t| *t != 0), activos.filter(|a| *a != 0))
        else {
            continue;
        };
        if !json_py::verdadero(pesos_valor) || mejor_medida == 0.0 {
            continue;
        }
        let pesos = float_de(pesos_valor)?
            .filter(|_| !matches!(pesos_valor, Some(Value::String(_))))
            .ok_or(Fallo::Original)?;
        let activos_gib = pesos * (flotante(activos)? / flotante(total)?).min(1.0);
        let eficiencia = json_py::redondear(mejor_medida * activos_gib * GB_POR_GIB / ancho, 4);
        por_motor.entry(motor).or_default().push(eficiencia);
    }
    let (bajo, alto) = LIMITES_EFICIENCIA;
    let mut calibrado = Map::new();
    for (motor, valores) in por_motor {
        let mejor = valores.iter().copied().fold(f64::NEG_INFINITY, f64::max);
        let mut validos: Vec<f64> = valores
            .into_iter()
            .filter(|v| *v >= FRACCION_ATIPICA * mejor)
            .collect();
        let m = mediana(&mut validos).ok_or(Fallo::Original)?;
        let recortada = if bajo > m { bajo } else { m };
        let recortada = if recortada < alto { recortada } else { alto };
        calibrado.insert(motor, Value::from(json_py::redondear(recortada, 4)));
    }
    Ok(calibrado)
}
