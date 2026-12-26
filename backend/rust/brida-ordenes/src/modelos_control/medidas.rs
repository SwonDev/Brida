//! Las medidas de rendimiento que enseñan la app y el menú (`gestor_modelos/medidas.py`):
//! la última medida representativa de cada modelo, motor y tipo (`medidas.jsonl`) y el perfil del
//! uso real de los últimos días, del registro por petición de `mcode-servidor`
//! (`peticiones.jsonl`).
//!
//! `modelos-control medidas` imprime las dos juntas: el perfil de uso real entra como el tipo
//! `uso-real` de su modelo y motor.

use std::collections::VecDeque;
use std::process::ExitCode;
use std::time::{SystemTime, UNIX_EPOCH};

use brida_nucleo::estado::Fallo;
use brida_nucleo::{frases, json_py};
use serde_json::{Map, Value, json};

use super::{linea, preparar};
use crate::py;

/// Los días de uso real que mira el original por defecto.
const DIAS: i32 = 7;
/// El mayor entero que un `f64` representa sin perder nada: más allá, la aritmética de Python con
/// enteros y la del `f64` pueden no coincidir.
const ENTERO_EXACTO: u64 = 1 << 53;

/// Responde `medidas …` (el original no mira el resto de argumentos) o declina (`None`).
pub(crate) fn ejecutar(argumentos: &[String]) -> Option<ExitCode> {
    let rutas = preparar(argumentos)?;
    let mut medidas = representativas(&rutas.estado("medidas.jsonl"), Modo::Estricto).ok()?;
    let uso = uso_real(&rutas.estado("peticiones.jsonl"), ahora()).ok()?;
    for (modelo, por_motor) in uso {
        let Value::Object(por_motor) = por_motor else {
            continue;
        };
        for (motor, perfil) in por_motor {
            let de_modelo = objeto(&mut medidas, modelo.clone());
            objeto(de_modelo, motor).insert("uso-real".to_owned(), perfil);
        }
    }
    linea(
        &mut std::io::stdout().lock(),
        &frases::volcar(rutas.entorno(), Value::Object(medidas)),
    );
    rutas.limpiar_scratch_aislado();
    Some(ExitCode::SUCCESS)
}

/// Cómo trata el recorrido una fila que la comparación no puede alcanzar.
#[derive(Clone, Copy)]
pub(crate) enum Modo {
    /// `representativas()` (menú y peticiones): una clave que no es texto solo el original la
    /// trata igual, así que se deriva a [`Fallo::Original`].
    Estricto,
    /// La comparación ciega: una clave que no es texto es invisible para las medidas de un
    /// modelo del catálogo (su clave es texto), así que se omite la fila; un motor que no es
    /// texto y un `tipo` que la comparación lee (`ciega` o `benchmark`) sí agrupa en Python
    /// bajo esa clave y se ve: [`Fallo::Original`], porque solo el original reproduce ese
    /// agrupamiento.
    Comparacion,
}

/// `representativas()`: `{modelo: {motor: {tipo: última medida}}}` de las medidas que salieron
/// bien, en el orden en que aparecen. `Err(Original)` si el original lanzaría o leería distinto.
/// Con [`Modo::Comparacion`] devuelve solo lo que la comparación puede alcanzar.
pub(crate) fn representativas(archivo: &str, modo: Modo) -> Result<Map<String, Value>, Fallo> {
    let mut resultado = Map::new();
    for fila in leer(archivo)? {
        let Value::Object(fila) = fila else {
            return Err(Fallo::Original);
        };
        // `fila.get("estado", "ok") != "ok"`: sin campo cuenta como «ok»; cualquier otro valor, no.
        let estado_ok = match fila.get("estado") {
            None => true,
            Some(valor) => valor.as_str() == Some("ok"),
        };
        if !estado_ok {
            continue;
        }
        let (modelo, motor, tipo) = match modo {
            Modo::Estricto => {
                // Un `None`, un número o una lista como clave: solo el original los trata igual.
                let clave = |campo: &str| match fila.get(campo) {
                    Some(Value::String(texto)) => Ok(texto.clone()),
                    _ => Err(Fallo::Original),
                };
                (clave("modelo")?, clave("motor")?, clave("tipo")?)
            }
            // Un `modelo` o un `tipo` que no son texto: ninguna clave de texto los alcanza.
            Modo::Comparacion => {
                let (Some(modelo), Some(tipo)) = (
                    fila.get("modelo").and_then(Value::as_str),
                    fila.get("tipo").and_then(Value::as_str),
                ) else {
                    continue;
                };
                // Un motor que no es texto agrupa en Python bajo esa clave: con un `tipo`
                // que la comparación lee se ve y se deriva; con otro tipo queda invisible.
                let motor = match fila.get("motor") {
                    Some(Value::String(motor)) => Some(motor.as_str()),
                    _ if tipo == "ciega" || tipo == "benchmark" => return Err(Fallo::Original),
                    _ => None,
                };
                let Some(motor) = motor else {
                    continue;
                };
                (modelo.to_owned(), motor.to_owned(), tipo.to_owned())
            }
        };
        let de_modelo = objeto(&mut resultado, modelo);
        objeto(de_modelo, motor).insert(tipo, Value::Object(fila));
    }
    Ok(resultado)
}

/// `leer()`: las filas de `medidas.jsonl`; una línea a medias o de otra forma se salta.
fn leer(archivo: &str) -> Result<Vec<Value>, Fallo> {
    let Ok(bytes) = std::fs::read(archivo) else {
        return Ok(Vec::new());
    };
    let texto = String::from_utf8_lossy(&bytes);
    let mut filas = Vec::new();
    for l in lineas_de_archivo(&texto) {
        if l.chars().all(py::espacio) {
            continue;
        }
        if let Some(fila @ Value::Object(_)) = py::cargar_json(l)? {
            filas.push(fila);
        }
    }
    Ok(filas)
}

/// El modelo y el motor de un grupo de peticiones.
type Grupo = (String, String);
/// Una petición del registro con su instante, en segundos.
type Peticion = (f64, Map<String, Value>);

/// `uso_real(dias=7)`: el perfil de uso por modelo y motor de las peticiones de los últimos días o,
/// si no se usa desde antes, de los días anteriores a su última petición.
pub(crate) fn uso_real(archivo: &str, ahora: f64) -> Result<Map<String, Value>, Fallo> {
    let Ok(bytes) = std::fs::read(archivo) else {
        return Ok(Map::new());
    };
    // El original decodifica al iterar, fuera de su `try`: un archivo que no es UTF-8 lo hace lanzar.
    let texto = String::from_utf8(bytes).map_err(|_| Fallo::Original)?;
    let ventana = f64::from(DIAS * 86_400);
    // reloj: solo elige qué peticiones se miden
    let limite = ahora - ventana;
    let mut grupos: Vec<(Grupo, VecDeque<Peticion>)> = Vec::new();
    for l in lineas_de_archivo(&texto) {
        let Some(entrada) = py::cargar_json(l)? else {
            continue;
        };
        let Value::Object(entrada) = entrada else {
            return Err(Fallo::Original);
        };
        let ts = match entrada.get("ts") {
            None => 0.0,
            Some(valor) => numero(valor)?.ok_or(Fallo::Original)?,
        };
        if ts <= 0.0 || !json_py::verdadero(entrada.get("prompt_tokens")) {
            continue;
        }
        let clave = |campo: &str| match entrada.get(campo) {
            Some(Value::String(texto)) => Ok(texto.clone()),
            _ => Err(Fallo::Original),
        };
        let clave = (clave("modelo")?, clave("motor")?);
        match grupos.iter_mut().find(|(k, _)| *k == clave) {
            Some((_, es)) => {
                // El registro va en orden: lo que ya queda fuera de la ventana no vuelve a entrar.
                while es.front().is_some_and(|(t, _)| *t < ts - ventana) {
                    es.pop_front();
                }
                es.push_back((ts, entrada));
            }
            None => grupos.push((clave, VecDeque::from([(ts, entrada)]))),
        }
    }
    let mut resultado = Map::new();
    for ((modelo, motor), todas) in grupos {
        // La última petición: la primera de las de mayor `ts`, como `max`.
        let (mut ultima, mut fecha) = (f64::NEG_INFINITY, Value::Null);
        for (ts, entrada) in &todas {
            if *ts > ultima {
                ultima = *ts;
                fecha = entrada
                    .get("fecha")
                    .filter(|f| f.is_string())
                    .cloned()
                    .unwrap_or_default();
            }
        }
        let desde = if ultima >= limite {
            limite
        } else {
            ultima - ventana
        };
        let es: Vec<_> = todas
            .into_iter()
            .filter_map(|(ts, entrada)| (ts >= desde).then_some(entrada))
            .collect();
        let perfil = perfil(&es, fecha)?;
        objeto(&mut resultado, modelo).insert(motor, Value::Object(perfil));
    }
    Ok(resultado)
}

/// `MIN_TOKENS_DECODE`: por debajo, la velocidad de escribir no se puede medir: una respuesta de cuatro tokens sale en un
/// suspiro que es casi todo de lo que tarda en empezar.
const MIN_TOKENS_DECODE: f64 = 32.0;

/// `_velocidades(peticiones)`: los tok/s de las respuestas con bastante texto para medirlos.
fn velocidades(es: &[Map<String, Value>]) -> Vec<Value> {
    es.iter()
        .filter(|e| {
            e.get("completion_tokens")
                .and_then(Value::as_f64)
                .is_some_and(|n| n >= MIN_TOKENS_DECODE)
        })
        .map(|e| e.get("decode_tok_s").cloned().unwrap_or(Value::Null))
        .collect()
}

/// El perfil de uso de las peticiones de un modelo y motor, con las claves del original.
fn perfil(es: &[Map<String, Value>], fecha: Value) -> Result<Map<String, Value>, Fallo> {
    let campo = |nombre: &str| -> Vec<Value> {
        es.iter()
            .map(|e| e.get(nombre).cloned().unwrap_or(Value::Null))
            .collect()
    };
    let hay_cache = es
        .iter()
        .any(|e| e.get("cached_tokens").is_some_and(|c| !c.is_null()));
    let fraccion = if hay_cache {
        let mut fracciones = Vec::new();
        for e in es {
            let Some(c) = e.get("cached_tokens").filter(|c| !c.is_null()) else {
                continue;
            };
            let (Some(c), Some(p)) = (numero(c)?, numero(&e["prompt_tokens"])?) else {
                // `c / e["prompt_tokens"]` con algo que no es un número lanza `TypeError`.
                return Err(Fallo::Original);
            };
            fracciones.push(json!(c / p));
        }
        cuantil(&fracciones, 0.5)?
    } else {
        Value::Null
    };
    let mut fuentes = Vec::new();
    for e in es {
        match e.get("fuente_prefill") {
            Some(Value::String(f)) if !f.is_empty() => fuentes.push(f.clone()),
            Some(f) if json_py::verdadero(Some(f)) => return Err(Fallo::Original),
            _ => {}
        }
    }
    fuentes.sort();
    fuentes.dedup();
    let mut perfil = Map::new();
    for (clave, valor) in [
        ("tipo", json!("uso-real")),
        ("peticiones", json!(es.len())),
        ("dias", json!(DIAS)),
        ("fecha", fecha),
        ("prompt_tokens_p50", cuantil(&campo("prompt_tokens"), 0.5)?),
        ("prompt_tokens_p90", cuantil(&campo("prompt_tokens"), 0.9)?),
        (
            "completion_tokens_p50",
            cuantil(&campo("completion_tokens"), 0.5)?,
        ),
        ("ttft_p50_s", cuantil(&campo("ttft_s"), 0.5)?),
        ("ttft_p90_s", cuantil(&campo("ttft_s"), 0.9)?),
        ("prefill_p50_s", cuantil(&campo("prefill_s"), 0.5)?),
        ("prefill_p90_s", cuantil(&campo("prefill_s"), 0.9)?),
        ("decode_tok_s_p50", cuantil(&velocidades(es), 0.5)?),
        ("fraccion_cache_p50", fraccion),
        ("fuente_prefill", json!(fuentes)),
    ] {
        perfil.insert(clave.to_owned(), valor);
    }
    Ok(perfil)
}

/// `_cuantil(xs, q)`: el valor de la posición `int(q * n)` de los números ordenados (los booleanos
/// cuentan como 0 y 1, y se devuelven tal cual), o `null` si no hay ninguno.
fn cuantil(valores: &[Value], q: f64) -> Result<Value, Fallo> {
    let mut numeros = Vec::new();
    for valor in valores {
        if let Some(n) = numero(valor)? {
            numeros.push((n, valor));
        }
    }
    // Orden estable, como `sorted`: los empates conservan su orden.
    numeros.sort_by(|a, b| a.0.partial_cmp(&b.0).unwrap_or(std::cmp::Ordering::Equal));
    #[expect(
        clippy::as_conversions,
        clippy::cast_precision_loss,
        clippy::cast_possible_truncation,
        clippy::cast_sign_loss,
        reason = "`int(q * len(xs))` con q entre 0 y 1: la misma cuenta en coma flotante que Python"
    )]
    let posicion = (q * numeros.len() as f64) as usize;
    Ok(numeros
        .get(posicion.min(numeros.len().saturating_sub(1)))
        .map_or(Value::Null, |(_, v)| (*v).clone()))
}

/// Un `int`, `float` o `bool` de Python como `f64`; `None` si es otra cosa. `Err(Original)` si es
/// un entero que el `f64` no representa exacto, donde la aritmética de Python sería otra.
pub(super) fn numero(valor: &Value) -> Result<Option<f64>, Fallo> {
    match valor {
        Value::Bool(b) => Ok(Some(f64::from(u8::from(*b)))),
        Value::Number(n) => {
            let entero = n.as_i64().map(i64::unsigned_abs).or_else(|| n.as_u64());
            if entero.is_some_and(|e| e > ENTERO_EXACTO) {
                return Err(Fallo::Original);
            }
            Ok(n.as_f64())
        }
        _ => Ok(None),
    }
}

/// Las líneas de un archivo de texto como las itera Python con los saltos universales: cortan en
/// `\n`, `\r` y `\r\n`, y nada más.
fn lineas_de_archivo(texto: &str) -> impl Iterator<Item = &str> {
    let mut resto = texto;
    std::iter::from_fn(move || {
        if resto.is_empty() {
            return None;
        }
        let Some(fin) = resto.find(['\n', '\r']) else {
            return Some(std::mem::take(&mut resto));
        };
        let linea = &resto[..fin];
        let salto = if resto[fin..].starts_with("\r\n") {
            2
        } else {
            1
        };
        resto = &resto[fin + salto..];
        Some(linea)
    })
}

/// El objeto de `clave` en `mapa`, creado vacío si no está (`setdefault(clave, {})`).
fn objeto(mapa: &mut Map<String, Value>, clave: String) -> &mut Map<String, Value> {
    match mapa
        .entry(clave)
        .or_insert_with(|| Value::Object(Map::new()))
    {
        Value::Object(objeto) => objeto,
        _ => unreachable!("solo se guardan objetos"),
    }
}

/// `time.time()`.
pub(super) fn ahora() -> f64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0.0, |d| d.as_secs_f64())
}
