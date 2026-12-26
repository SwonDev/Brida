//! `modelo_metadatos.py`: lo que el cálculo de recomendaciones usa (`extraer_config`). El resto
//! del módulo sigue en el original.

use serde_json::{Map, Value, json};

use crate::ajuste::{self, Config};
use crate::estado::Fallo;
use crate::json_py;

/// `_FAMILIAS_MOE_CONOCIDAS`.
const FAMILIAS_MOE: [&str; 4] = ["mixtral", "deepseek_v2", "deepseek_v3", "gpt_oss"];

/// `_moe_de_config(config)`: `Some(true)` si declara una mezcla de expertos, `Some(false)` si es densa con
/// parámetros calculables y `None` sin señal.
fn moe_de_config(config: &Config) -> Result<Option<bool>, Fallo> {
    if config.is_empty() {
        return Ok(None);
    }
    let tc = ajuste::texto(config);
    let expertos = ajuste::entero(
        tc,
        &[
            "num_experts",
            "num_local_experts",
            "n_routed_experts",
            "moe_num_experts",
        ],
    )?;
    if expertos.is_some_and(|e| e > 1) {
        return Ok(Some(true));
    }
    if config.keys().any(|k| k.to_lowercase().starts_with("moe_")) {
        return Ok(Some(true));
    }
    let tipo = match config.get("model_type") {
        v if !json_py::verdadero(v) => String::new(),
        Some(Value::String(s)) => s.to_lowercase(),
        otro => json_py::str_py(otro).ok_or(Fallo::Original)?.to_lowercase(),
    };
    if FAMILIAS_MOE.contains(&tipo.as_str()) || tipo.ends_with("_moe") {
        return Ok(Some(true));
    }
    if ajuste::parametros_totales(config)?.is_some_and(|t| t != 0) {
        return Ok(Some(false));
    }
    Ok(None)
}

/// `FACTOR_EMPACADO`: de un repositorio cuantizado (MLX, 4/8 bits), Hugging Face puede dar como parámetros los pesos
/// ya comprimidos. Solo se corrige si está comprimido y la diferencia es clara.
const FACTOR_EMPACADO: f64 = 1.5;
/// `BYTES_SIN_COMPRIMIR`: en 16 bits, cada parámetro ocupa 2 bytes.
const BYTES_SIN_COMPRIMIR: f64 = 1.5;
/// `CLAVES_CUANTIZACION`.
const CLAVES_CUANTIZACION: [&str; 3] =
    ["quantization", "quantization_config", "quantization_scheme"];

/// `_comprimido(info, config, parametros)`: lo dice el config o, si calla, que los pesos ocupen menos que en 16 bits.
fn comprimido(crudo: &Map<String, Value>, config: &Config, parametros: f64) -> Result<bool, Fallo> {
    if CLAVES_CUANTIZACION
        .iter()
        .any(|clave| json_py::verdadero(config.get(*clave)))
    {
        return Ok(true);
    }
    let pesos: i64 = crudo
        .get("archivos")
        .and_then(Value::as_array)
        .into_iter()
        .flatten()
        .filter(|a| {
            a.get("ruta")
                .and_then(Value::as_str)
                .is_some_and(|ruta| ruta.ends_with(".safetensors"))
        })
        .filter_map(|a| a.get("tam").and_then(Value::as_i64))
        .try_fold(0_i64, i64::checked_add)
        .ok_or(Fallo::Original)?;
    Ok(pesos > 0 && ajuste::flotante(pesos)? < parametros * BYTES_SIN_COMPRIMIR)
}

/// `parametros_del_config(info, config)`: el total de parámetros del config cuando Hugging Face se queda
/// muy por debajo porque cuenta los pesos ya comprimidos; `None` si no está comprimido, no da total o no
/// supera claramente al de HF.
///
/// # Errors
///
/// [`Fallo::Original`] con un total o una estimación que solo el original reproduce.
pub fn parametros_del_config(
    crudo: &Map<String, Value>,
    config: Option<&Config>,
) -> Result<Option<i64>, Fallo> {
    let Some(config) = config.filter(|c| !c.is_empty()) else {
        return Ok(None);
    };
    let dado = match crudo.get("safetensors_total") {
        Some(Value::Number(numero)) if !numero.is_f64() => {
            let n = numero.as_i64().ok_or(Fallo::Original)?;
            if n <= 0 {
                return Ok(None);
            }
            ajuste::flotante(n)?
        }
        Some(Value::Number(numero)) => {
            let x = numero.as_f64().unwrap_or_default();
            if x.is_nan() || x <= 0.0 {
                return Ok(None);
            }
            x
        }
        _ => return Ok(None),
    };
    if !comprimido(crudo, config, dado)? {
        return Ok(None);
    }
    let estimado = match ajuste::parametros_totales(config)? {
        Some(t) if t != 0 => t,
        _ => return Ok(None),
    };
    if ajuste::flotante(estimado)? > dado * FACTOR_EMPACADO {
        Ok(Some(estimado))
    } else {
        Ok(None)
    }
}

/// `extraer_config(config)` de un `config` (vacío incluido): parámetros, mezcla de expertos y
/// contexto.
///
/// # Errors
///
/// [`Fallo::Original`] donde `ajuste` deriva.
pub fn extraer_config(config: &Config) -> Result<Map<String, Value>, Fallo> {
    let total = ajuste::parametros_totales(config)?.filter(|t| *t != 0);
    let activos = match total {
        Some(t) => ajuste::parametros_activos(config, Some(t))?.filter(|a| *a != 0),
        None => None,
    };
    let mut m = Map::new();
    m.insert("parametros_totales".to_owned(), json!(total));
    m.insert("parametros_activos".to_owned(), json!(activos));
    m.insert("moe".to_owned(), json!(moe_de_config(config)?));
    m.insert(
        "contexto".to_owned(),
        json!(ajuste::contexto_del_config(config, None)?),
    );
    Ok(m)
}

#[cfg(test)]
mod pruebas {
    use super::*;
    use serde_json::json;

    fn objeto(valor: &Value) -> Map<String, Value> {
        valor.as_object().cloned().expect("objeto")
    }

    fn config_qwen4() -> Config {
        objeto(&json!({
            "num_hidden_layers": 48, "hidden_size": 2048, "num_attention_heads": 32, "num_key_value_heads": 4,
            "head_dim": 128, "num_experts": 128, "num_experts_per_tok": 8, "moe_intermediate_size": 768,
            "vocab_size": 151_936, "max_position_embeddings": 40960, "decoder_sparse_step": 1,
            "mlp_only_layers": [], "tie_word_embeddings": false, "model_type": "qwen3_moe",
            "quantization": {"group_size": 64, "bits": 4}
        }))
    }

    #[test]
    fn el_total_sale_del_config_si_hf_cuenta_los_pesos_comprimidos() {
        let config = config_qwen4();
        let total = ajuste::parametros_totales(&config)
            .expect("total")
            .expect("total calculable");
        assert!(total > 30_000_000_000, "{total}");
        for dado in [6_500_000_000_i64, 12_600_000_000_i64] {
            let crudo = objeto(&json!({"safetensors_total": dado}));
            assert_eq!(
                parametros_del_config(&crudo, Some(&config)).expect("config"),
                Some(total)
            );
        }
    }

    #[test]
    fn un_denso_coherente_conserva_el_total_de_hf() {
        let config = objeto(&json!({
            "num_hidden_layers": 32, "hidden_size": 4096, "num_attention_heads": 32, "num_key_value_heads": 8,
            "intermediate_size": 14336, "vocab_size": 128_256, "quantization": {"bits": 8}
        }));
        let total = ajuste::parametros_totales(&config)
            .expect("total")
            .expect("total");
        assert!(total < 7_000_000_000 * 3 / 2);
        let crudo = objeto(&json!({"safetensors_total": 7_000_000_000_i64}));
        assert_eq!(
            parametros_del_config(&crudo, Some(&config)).expect("config"),
            None
        );
    }

    #[test]
    fn sin_declarar_la_cuantizacion_lo_dice_lo_que_ocupan_los_pesos() {
        let mut config = config_qwen4();
        config.remove("quantization");
        let total = ajuste::parametros_totales(&config).expect("total");
        // En 16 bits es un modelo auxiliar con las medidas del grande; en menos, pesos comprimidos.
        for (dado, bytes, esperado) in [
            (2_770_000_000_i64, 5_540_000_000_i64, None),
            (6_916_315_016, 6_997_632_491, total),
        ] {
            let crudo = objeto(&json!({"safetensors_total": dado,
                "archivos": [{"ruta": "model.safetensors", "tam": bytes}]}));
            assert_eq!(
                parametros_del_config(&crudo, Some(&config)).expect("config"),
                esperado
            );
        }
    }

    #[test]
    fn sin_config_o_sin_total_valido_no_cambia_nada() {
        let config = config_qwen4();
        let crudo = objeto(&json!({"safetensors_total": 6_500_000_000_i64}));
        assert_eq!(parametros_del_config(&crudo, None).expect("config"), None);
        assert_eq!(
            parametros_del_config(&crudo, Some(&Config::new())).expect("config"),
            None
        );
        assert_eq!(
            parametros_del_config(&Map::new(), Some(&config)).expect("config"),
            None
        );
        for raro in [
            json!(true),
            Value::Null,
            json!("6500000000"),
            json!(0),
            json!(-1),
        ] {
            let crudo = objeto(&json!({"safetensors_total": raro}));
            assert_eq!(
                parametros_del_config(&crudo, Some(&config)).expect("config"),
                None
            );
        }
    }
}
