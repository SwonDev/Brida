//! Lo que `ajuste.py` lee de un `config.json`: la parte de texto, las capas y su atención, el KV por
//! token, el contexto declarado y los parámetros totales y activos.
//!
//! Los enteros de Python no tienen tope: aquí se calcula en `i64` y cualquier cuenta que se salga, o
//! que pase de 2^53 antes de mezclarse con flotantes, devuelve [`Fallo::Original`] (solo el original
//! la reproduce igual).

use std::collections::HashSet;
use std::fmt::Write as _;

use serde_json::{Map, Value};

use crate::estado::Fallo;
use crate::json_py;
use crate::memoria::exacto;

/// Prefijo de la fuente cuando el config no basta para calcular el KV (`SIN_DATOS`).
pub const SIN_DATOS: &str = "sin datos";

/// Tipos de capa que no guardan KV proporcional al contexto: ventana deslizante o estado recurrente.
const NO_GLOBAL: [&str; 8] = [
    "sliding",
    "local",
    "linear",
    "mamba",
    "ssm",
    "conv",
    "recurrent",
    "chunk",
];

/// Más capas de las que tiene ningún modelo: el original tardaría lo mismo en recorrerlas.
const TOPE_CAPAS: i64 = 1_000_000;

/// `CLAVES_CONTEXTO`.
const CLAVES_CONTEXTO: [&str; 6] = [
    "max_position_embeddings",
    "model_max_length",
    "max_seq_len",
    "max_sequence_length",
    "seq_length",
    "n_positions",
];

/// Un config.json (o el objeto vacío de `config or {}`).
pub type Config = Map<String, Value>;

/// El entero como flotante, si la conversión es exacta.
pub(crate) fn flotante(n: i64) -> Result<f64, Fallo> {
    exacto(n).ok_or(Fallo::Original)
}

/// `int(x)` de un flotante finito: trunca hacia cero. `None` fuera de ±2^53.
pub(crate) fn truncar(x: f64) -> Option<i64> {
    if !x.is_finite() || x.abs() >= 9.0e15 {
        return None;
    }
    format!("{:.0}", x.trunc()).parse().ok()
}

fn mult(a: i64, b: i64) -> Result<i64, Fallo> {
    a.checked_mul(b).ok_or(Fallo::Original)
}

fn suma(a: i64, b: i64) -> Result<i64, Fallo> {
    a.checked_add(b).ok_or(Fallo::Original)
}

/// `_texto(config)`: `text_config` si es un objeto (modelos de visión); si no, el config entero.
pub fn texto(config: &Config) -> &Config {
    match config.get("text_config") {
        Some(Value::Object(sub)) => sub,
        _ => config,
    }
}

/// `int(valor)` de un número de JSON positivo: los enteros tal cual y los flotantes truncados.
fn entero_positivo(valor: &Value) -> Result<Option<i64>, Fallo> {
    let Value::Number(numero) = valor else {
        return Ok(None);
    };
    if let Some(n) = numero.as_i64() {
        return Ok((n > 0).then_some(n));
    }
    if numero.as_u64().is_some() {
        return Err(Fallo::Original);
    }
    let x = numero.as_f64().unwrap_or_default();
    if x <= 0.0 {
        return Ok(None);
    }
    truncar(x).map(Some).ok_or(Fallo::Original)
}

/// `_entero(tc, *claves)`: el primer valor numérico positivo de las claves, como entero. Los
/// booleanos y lo que no es número no cuentan.
///
/// # Errors
///
/// [`Fallo::Original`] con un número que no cabe en un entero exacto.
pub fn entero(tc: &Config, claves: &[&str]) -> Result<Option<i64>, Fallo> {
    for clave in claves {
        if let Some(valor) = tc.get(*clave)
            && let Some(n) = entero_positivo(valor)?
        {
            // `int(0.5)` es 0: el original se queda con ese 0 (falso) sin mirar las demás claves.
            return Ok((n != 0).then_some(n));
        }
    }
    Ok(None)
}

/// `_capas(tc)`.
fn capas(tc: &Config) -> Result<Option<i64>, Fallo> {
    entero(
        tc,
        &["num_hidden_layers", "n_layer", "num_layers", "n_layers"],
    )
}

/// `[str(t).lower() for t in tc["layer_types"]]` si es una lista. Un elemento que es lista u objeto
/// (su `str` es el `repr` de Python) lo resuelve el original.
fn tipos_capa(tc: &Config) -> Result<Vec<String>, Fallo> {
    let Some(Value::Array(tipos)) = tc.get("layer_types") else {
        return Ok(Vec::new());
    };
    tipos
        .iter()
        .map(|t| {
            json_py::str_py(Some(t))
                .map(|s| s.to_lowercase())
                .ok_or(Fallo::Original)
        })
        .collect()
}

fn cuantos(n: usize) -> Result<i64, Fallo> {
    i64::try_from(n).map_err(|_| Fallo::Original)
}

/// `_capas_atencion(tc, n)`: (capas de atención global, capas con ventana, regla usada).
fn capas_atencion(tc: &Config, n: i64) -> Result<(i64, i64, String), Fallo> {
    let tipos = tipos_capa(tc)?;
    if !tipos.is_empty() {
        let completas = tipos.iter().filter(|t| t.contains("full")).count();
        let globales = if completas > 0 {
            completas
        } else {
            tipos
                .iter()
                .filter(|t| !NO_GLOBAL.iter().any(|p| t.contains(p)))
                .count()
        };
        let ventana = tipos
            .iter()
            .filter(|t| t.contains("sliding") || t.contains("local"))
            .count();
        let regla = format!("layer_types ({globales} globales de {})", tipos.len());
        return Ok((cuantos(globales)?, cuantos(ventana)?, regla));
    }
    if let Some(intervalo) = entero(tc, &["full_attention_interval"])? {
        return Ok((
            n / intervalo,
            0,
            format!("una de cada {intervalo} capas es de atención completa"),
        ));
    }
    Ok((n, 0, "todas las capas".to_owned()))
}

/// `int(valor)` de Python para `loop_config`: `None` donde lanza `KeyError`, `TypeError` o
/// `ValueError` (que el original captura). Un texto que no es un entero ASCII simple, o un número
/// enorme, lo resuelve el original.
fn entero_int(valor: Option<&Value>) -> Result<Option<i64>, Fallo> {
    match valor {
        None | Some(Value::Null | Value::Array(_) | Value::Object(_)) => Ok(None),
        Some(Value::Bool(b)) => Ok(Some(i64::from(*b))),
        Some(Value::Number(numero)) => {
            if let Some(n) = numero.as_i64() {
                Ok(Some(n))
            } else if numero.is_f64() {
                truncar(numero.as_f64().unwrap_or_default())
                    .map(Some)
                    .ok_or(Fallo::Original)
            } else {
                Err(Fallo::Original)
            }
        }
        Some(Value::String(s)) => {
            let limpio = s.trim_matches([' ', '\t', '\n', '\r', '\x0b', '\x0c']);
            let cifras = limpio.strip_prefix(['+', '-']).unwrap_or(limpio);
            if !s.is_ascii() || cifras.contains('_') {
                return Err(Fallo::Original);
            }
            if cifras.is_empty() || !cifras.bytes().all(|b| b.is_ascii_digit()) {
                return Ok(None);
            }
            limpio.parse().map(Some).map_err(|_| Fallo::Original)
        }
    }
}

/// `_pasadas_bucle(tc, n)`: el factor de los modelos «en bucle» (Inkling) y su nota.
fn pasadas_bucle(tc: &Config, n: i64) -> Result<(f64, String), Fallo> {
    let Some(Value::Object(bucle)) = tc.get("loop_config") else {
        return Ok((1.0, String::new()));
    };
    if n == 0 {
        return Ok((1.0, String::new()));
    }
    let (Some(inicio), Some(fin), Some(pasadas)) = (
        entero_int(bucle.get("core_start"))?,
        entero_int(bucle.get("core_end"))?,
        entero_int(bucle.get("num_passes"))?,
    ) else {
        return Ok((1.0, String::new()));
    };
    if pasadas <= 1 || !(0 <= inicio && inicio < fin && fin <= n) {
        return Ok((1.0, String::new()));
    }
    let nucleo = fin - inicio;
    let total = suma(n - nucleo, mult(nucleo, pasadas)?)?;
    Ok((
        flotante(total)? / flotante(n)?,
        format!("bucle {inicio}..{fin} × {pasadas} pasadas = {total} pasadas de {n} capas"),
    ))
}

/// `kv_kib_por_token(config, bits=16, contexto)`: KiB de KV por token y de dónde sale la cifra.
/// Con un config que no basta devuelve `(0.0, "sin datos: …")`.
///
/// # Errors
///
/// [`Fallo::Original`] con números que solo el original cuenta igual.
pub fn kv_kib_por_token(config: &Config, contexto: Option<i64>) -> Result<(f64, String), Fallo> {
    let tc = texto(config);
    let Some(n) = capas(tc)? else {
        return Ok((0.0, format!("{SIN_DATOS}: falta num_hidden_layers")));
    };
    let (globales, ventana, regla) = capas_atencion(tc, n)?;
    let bytes_elem = 16.0 / 8.0;
    let rank = entero(tc, &["kv_lora_rank"])?;
    let rope = entero(tc, &["qk_rope_head_dim"])?;
    let (por_capa, forma) = if let (Some(rank), Some(rope)) = (rank, rope) {
        (
            flotante(suma(rank, rope)?)? * bytes_elem,
            format!("MLA ({rank}+{rope})"),
        )
    } else {
        let cabezas = entero(
            tc,
            &["num_key_value_heads", "num_attention_heads", "n_head"],
        )?;
        let atencion = entero(tc, &["num_attention_heads", "n_head"])?;
        let mut dim = entero(tc, &["head_dim"])?;
        if dim.is_none()
            && let Some(atencion) = atencion
            && let Some(oculto) = entero(tc, &["hidden_size", "n_embd"])?
        {
            dim = Some(oculto / atencion);
        }
        let (Some(cabezas), Some(dim)) = (cabezas, dim.filter(|d| *d != 0)) else {
            return Ok((0.0, format!("{SIN_DATOS}: faltan cabezas KV o head_dim")));
        };
        (
            flotante(mult(mult(2, cabezas)?, dim)?)? * bytes_elem,
            format!("{cabezas} cabezas KV × head_dim {dim}"),
        )
    };
    let (factor, nota_bucle) = pasadas_bucle(tc, n)?;
    let mut kib = flotante(globales)? * factor * por_capa / 1024.0;
    let mut fuente = format!("{forma}; {regla}");
    if !nota_bucle.is_empty() {
        fuente.push_str("; ");
        fuente.push_str(&nota_bucle);
    }
    let ventana_tokens = entero(tc, &["sliding_window", "sliding_window_size"])?;
    if ventana != 0
        && let Some(ventana_tokens) = ventana_tokens
    {
        match contexto.filter(|c| *c > 0) {
            Some(contexto) => {
                let tramo = mult(ventana, ventana_tokens.min(contexto))?;
                kib += flotante(tramo)? * por_capa / 1024.0 / flotante(contexto)?;
                let _ = write!(
                    fuente,
                    "; {ventana} capas con ventana de {ventana_tokens} contadas a {contexto} tokens"
                );
            }
            None => {
                let _ = write!(
                    fuente,
                    "; {ventana} capas con ventana de {ventana_tokens} (constante, sin KB/token)"
                );
            }
        }
    }
    Ok((kib, fuente))
}

/// `contexto_del_config(config, defecto)`: el contexto máximo que declara el config, en
/// `text_config` o en la raíz.
///
/// # Errors
///
/// [`Fallo::Original`] si `text_config` es un valor verdadero que no es un objeto (el original
/// lanza `AttributeError`).
pub fn contexto_del_config(config: &Config, defecto: Option<i64>) -> Result<Option<i64>, Fallo> {
    let vacio = Map::new();
    let primero = match config.get("text_config") {
        Some(Value::Object(sub)) => sub,
        otro if !json_py::verdadero(otro) => &vacio,
        _ => return Err(Fallo::Original),
    };
    for bloque in [primero, config] {
        for clave in CLAVES_CONTEXTO {
            let Some(Value::Number(numero)) = bloque.get(clave) else {
                continue;
            };
            let x = numero.as_f64().unwrap_or_default();
            if x > 0.0 && x < 1e8 {
                return Ok(numero.as_i64().or_else(|| truncar(x)));
            }
        }
    }
    Ok(defecto)
}

/// Si el contexto que declara el config no es un número (`encaje._contexto`): no se sabe cuál es y
/// suponer otro daría una memoria que no es.
#[must_use]
pub fn contexto_mal_escrito(config: &Config) -> bool {
    let texto = config.get("text_config").and_then(Value::as_object);
    [texto, Some(config)].into_iter().flatten().any(|bloque| {
        CLAVES_CONTEXTO.iter().any(|clave| {
            matches!(
                bloque.get(*clave),
                Some(Value::String(_) | Value::Array(_) | Value::Object(_))
            )
        })
    })
}

/// `_expertos(tc)`: (expertos por capa, activos por token); `(0, 0)` si el modelo es denso.
fn expertos(tc: &Config) -> Result<(i64, i64), Fallo> {
    let total = entero(
        tc,
        &[
            "num_experts",
            "num_local_experts",
            "n_routed_experts",
            "moe_num_experts",
        ],
    )?;
    let activos = entero(
        tc,
        &[
            "num_experts_per_tok",
            "num_experts_per_token",
            "moe_top_k",
            "top_k_experts",
        ],
    )?;
    match (total, activos) {
        (Some(total), Some(activos)) if total > 1 => Ok((total, activos.min(total))),
        _ => Ok((0, 0)),
    }
}

/// `int(i)` de un elemento de `mlp_only_layers`.
fn indice(valor: &Value) -> Result<i64, Fallo> {
    entero_int(Some(valor))?.ok_or(Fallo::Original)
}

/// `_capas_moe(tc, n)`: las capas cuyo MLP es de expertos.
fn capas_moe(tc: &Config, n: i64) -> Result<i64, Fallo> {
    if let Some(Value::Array(tipos)) = tc.get("mlp_layer_types")
        && !tipos.is_empty()
    {
        let mut cuenta = 0;
        for t in tipos {
            let t = json_py::str_py(Some(t))
                .ok_or(Fallo::Original)?
                .to_lowercase();
            if t == "sparse" || t == "moe" {
                cuenta += 1;
            }
        }
        return Ok(cuenta);
    }
    let primeras = match tc.get("first_k_dense_replace") {
        None | Some(Value::Null) => 0,
        otro if !json_py::verdadero(otro) => 0,
        Some(otro) => entero_int(Some(otro))?.ok_or(Fallo::Original)?,
    };
    if primeras > TOPE_CAPAS || n > TOPE_CAPAS {
        return Err(Fallo::Original);
    }
    let mut densas: HashSet<i64> = (0..primeras.max(0)).collect();
    if let Some(Value::Array(solo)) = tc.get("mlp_only_layers") {
        for i in solo {
            densas.insert(indice(i)?);
        }
    }
    let paso = entero(tc, &["decoder_sparse_step", "moe_layer_freq"])?;
    let mut cuenta = 0;
    for i in 0..n {
        let por_paso = match paso {
            None | Some(1) => true,
            Some(p) => (i + 1) % p == 0,
        };
        if !densas.contains(&i) && por_paso {
            cuenta += 1;
        }
    }
    Ok(cuenta)
}

/// `parametros_totales(config)`: la estimación desde las dimensiones del config.
///
/// # Errors
///
/// [`Fallo::Original`] con cuentas que solo el original reproduce.
pub fn parametros_totales(config: &Config) -> Result<Option<i64>, Fallo> {
    let tc = texto(config);
    let (Some(capas_n), Some(oculto)) = (capas(tc)?, entero(tc, &["hidden_size", "n_embd"])?)
    else {
        return Ok(None);
    };
    let vocab = entero(tc, &["vocab_size"])?.unwrap_or(0);
    let atadas = json_py::verdadero(tc.get("tie_word_embeddings"));
    let embeddings = mult(mult(vocab, oculto)?, if atadas { 1 } else { 2 })?;
    let cabezas = entero(tc, &["num_attention_heads", "n_head"])?.unwrap_or((oculto / 128).max(1));
    let dim = match entero(tc, &["head_dim"])? {
        Some(d) => d,
        None => oculto / cabezas,
    };
    let kv = entero(tc, &["num_key_value_heads"])?.unwrap_or(cabezas);
    let consultas = mult(mult(oculto, cabezas)?, dim)?;
    let kv_total = mult(mult(mult(2, oculto)?, kv)?, dim)?;
    let salida = mult(mult(cabezas, dim)?, oculto)?;
    let atencion = mult(capas_n, suma(suma(consultas, kv_total)?, salida)?)?;
    let (expertos, _) = expertos(tc)?;
    let intermedio = match entero(tc, &["intermediate_size", "ffn_hidden_size"])? {
        Some(i) => i,
        None => mult(4, oculto)?,
    };
    let tres_h = mult(3, oculto)?;
    if expertos == 0 {
        let mlp = mult(mult(capas_n, tres_h)?, intermedio)?;
        return Ok(Some(suma(suma(embeddings, atencion)?, mlp)?));
    }
    let i_exp =
        entero(tc, &["moe_intermediate_size", "expert_intermediate_size"])?.unwrap_or(intermedio);
    let moe = capas_moe(tc, capas_n)?;
    let compartidos = entero(tc, &["n_shared_experts", "num_shared_experts"])?.unwrap_or(0);
    let i_comp = match entero(tc, &["shared_expert_intermediate_size"])? {
        Some(i) => i,
        None => mult(i_exp, compartidos)?,
    };
    let densas = mult(mult(capas_n - moe, tres_h)?, intermedio)?;
    let por_capa = suma(mult(mult(expertos, tres_h)?, i_exp)?, mult(tres_h, i_comp)?)?;
    let mlp = suma(densas, mult(moe, por_capa)?)?;
    Ok(Some(suma(suma(embeddings, atencion)?, mlp)?))
}

/// `int(total_params) if total_params else …`: el total que da el llamante (el `safetensors.total`
/// del Hub), con la veracidad de Python. `Ok(None)` si es falso; un texto o un contenedor
/// verdadero los resuelve el original.
///
/// # Errors
///
/// [`Fallo::Original`] con un valor que no es un número.
pub fn total_dado(total: Option<&Value>) -> Result<Option<i64>, Fallo> {
    match total {
        None | Some(Value::Null) => Ok(None),
        Some(Value::Bool(b)) => Ok(b.then_some(1)),
        Some(Value::Number(numero)) => {
            if let Some(n) = numero.as_i64() {
                Ok((n != 0).then_some(n))
            } else if numero.is_f64() {
                let x = numero.as_f64().unwrap_or_default();
                if x == 0.0 {
                    Ok(None)
                } else {
                    truncar(x).map(Some).ok_or(Fallo::Original)
                }
            } else {
                Err(Fallo::Original)
            }
        }
        Some(otro) if !json_py::verdadero(Some(otro)) => Ok(None),
        Some(_) => Err(Fallo::Original),
    }
}

/// `parametros_activos(config, total_params)`: los parámetros que se leen por token.
///
/// # Errors
///
/// [`Fallo::Original`] con cuentas que solo el original reproduce.
pub fn parametros_activos(config: &Config, total: Option<i64>) -> Result<Option<i64>, Fallo> {
    let tc = texto(config);
    let total = match total {
        Some(t) => Some(t),
        None => parametros_totales(config)?,
    };
    let Some(total) = total.filter(|t| *t != 0) else {
        return Ok(None);
    };
    let (expertos, por_token) = expertos(tc)?;
    let (Some(n), Some(h)) = (capas(tc)?, entero(tc, &["hidden_size", "n_embd"])?) else {
        return Ok(Some(total));
    };
    if expertos == 0 {
        return Ok(Some(total));
    }
    let Some(i_exp) = entero(
        tc,
        &[
            "moe_intermediate_size",
            "expert_intermediate_size",
            "intermediate_size",
        ],
    )?
    else {
        return Ok(Some(total));
    };
    let capas_moe = capas_moe(tc, n)?;
    let tres_h_i = mult(mult(3, h)?, i_exp)?;
    let inactivos = mult(mult(capas_moe, expertos - por_token)?, tres_h_i)?;
    let total_f = flotante(total)?;
    let inactivos_f = flotante(inactivos)?;
    if inactivos_f > 0.9 * total_f {
        let estimado = match parametros_totales(config)? {
            Some(e) if e != 0 => e,
            _ => total,
        };
        let pesan = flotante(mult(mult(capas_moe, expertos)?, tres_h_i)?)?;
        let parte_expertos = (pesan / flotante(estimado)?).min(1.0);
        let reparto = total_f
            * (1.0 - parte_expertos * flotante(expertos - por_token)? / flotante(expertos)?);
        return truncar(reparto).map(Some).ok_or(Fallo::Original);
    }
    let resto = total - inactivos;
    let minimo = flotante(mult(total, por_token)?)? / flotante(expertos)?;
    if flotante(resto)? >= minimo {
        Ok(Some(resto))
    } else {
        truncar(minimo).map(Some).ok_or(Fallo::Original)
    }
}
