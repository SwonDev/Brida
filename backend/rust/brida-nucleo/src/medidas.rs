//! `medidas.py`: lo que el cálculo de recomendaciones usa del registro de medidas, la lectura
//! (`leer`) y la recomendación de embeddings por modalidad (`recomendacion_embeddings`). Medir
//! sigue en el original.

use std::cmp::Ordering;

use serde_json::{Map, Value, json};

use crate::RutasBrida;
use crate::estado::Fallo;
use crate::json_py;

/// `BASELINE_EMBEDDINGS`: el modelo que Brida sirve hoy por modalidad.
const BASELINE: [(&str, &str, &str); 4] = [
    ("texto_codigo", "embeddinggemma-2", "egemma"),
    ("imagen", "embeddinggemma-2", "egemma"),
    ("audio", "embeddinggemma-2", "egemma"),
    ("video", "embeddinggemma-2", "egemma"),
];

/// `TITULOS_MODALIDADES`: el nombre visible de cada modalidad.
fn titulo(modalidad: &str) -> &'static str {
    match modalidad {
        "texto_codigo" => "Texto y código",
        "imagen" => "Imagen",
        "audio" => "Audio",
        _ => "Vídeo",
    }
}

/// `l.strip()` vacío: solo espacio en blanco de Python, que añade `\x1c`–`\x1f` al de Rust.
fn en_blanco(linea: &str) -> bool {
    linea
        .chars()
        .all(|c| c.is_whitespace() || ('\u{1c}'..='\u{1f}').contains(&c))
}

/// Las líneas de un archivo abierto en modo texto: `\n`, `\r\n` y `\r` sueltos las terminan.
fn lineas(texto: &str) -> Vec<&str> {
    let mut salida = Vec::new();
    let bytes = texto.as_bytes();
    let mut inicio = 0;
    let mut i = 0;
    while i < bytes.len() {
        match bytes.get(i) {
            Some(b'\n') => {
                salida.push(texto.get(inicio..=i).unwrap_or_default());
                inicio = i + 1;
            }
            Some(b'\r') => {
                let fin = if bytes.get(i + 1) == Some(&b'\n') {
                    i + 1
                } else {
                    i
                };
                salida.push(texto.get(inicio..=fin).unwrap_or_default());
                inicio = fin + 1;
                i = fin;
            }
            _ => {}
        }
        i += 1;
    }
    if inicio < bytes.len() {
        salida.push(texto.get(inicio..).unwrap_or_default());
    }
    salida
}

/// `leer()`: las filas del registro (`estado/medidas.jsonl`). Una línea a medias o de otra forma se
/// salta; un archivo que no se abre no da ninguna.
///
/// # Errors
///
/// [`Fallo::Original`] con una línea que `json` lee distinto (NaN, infinitos, enteros enormes).
pub fn leer(rutas: &RutasBrida) -> Result<Vec<Value>, Fallo> {
    let Ok(bruto) = std::fs::read(rutas.estado("medidas.jsonl")) else {
        return Ok(Vec::new());
    };
    let texto = String::from_utf8_lossy(&bruto);
    let mut filas = Vec::new();
    for linea in lineas(&texto) {
        if en_blanco(linea) {
            continue;
        }
        // `json.loads` rechaza el BOM; `cargar` también lo trata como texto que no es JSON.
        if let Some(fila @ Value::Object(_)) = json_py::cargar(linea)? {
            filas.push(fila);
        }
    }
    Ok(filas)
}

/// Un número de JSON que no es booleano, con su valor exacto como flotante; los enteros que
/// `float` no representa exactos los compara el original.
fn numero(valor: Option<&Value>) -> Result<Option<f64>, Fallo> {
    let Some(Value::Number(n)) = valor else {
        return Ok(None);
    };
    if let Some(entero) = n.as_i64() {
        // 2^53: hasta ahí el entero y su flotante son el mismo número.
        if entero.unsigned_abs() > 1 << 53 {
            return Err(Fallo::Original);
        }
    } else if n.as_u64().is_some() {
        return Err(Fallo::Original);
    }
    Ok(n.as_f64())
}

/// La última fila vigente de un par `(modelo, motor)`.
type Ultima<'a> = ((String, String), &'a Map<String, Value>);

/// Las métricas de una fila y sus valores para comparar.
struct Metricas {
    valor: Map<String, Value>,
    recall: f64,
    ndcg: f64,
}

/// `_fila_recall(f, mod)`: las métricas de recall/nDCG de una fila para una modalidad, o `None`.
fn fila_recall(fila: &Map<String, Value>, modalidad: &str) -> Result<Option<Metricas>, Fallo> {
    let Some(Value::Object(col)) = fila
        .get("colecciones")
        .and_then(Value::as_object)
        .and_then(|c| c.get(modalidad))
    else {
        return Ok(None);
    };
    let (Some(recall), Some(ndcg)) = (numero(col.get("recall10"))?, numero(col.get("ndcg10"))?)
    else {
        return Ok(None);
    };
    let tomar = |m: &Map<String, Value>, clave: &str| m.get(clave).cloned().unwrap_or(Value::Null);
    let mut valor = Map::new();
    valor.insert("recall10".into(), tomar(col, "recall10"));
    valor.insert("ndcg10".into(), tomar(col, "ndcg10"));
    valor.insert("latencia_p50_ms".into(), tomar(col, "latencia_p50_ms"));
    valor.insert("memoria_pico_gib".into(), tomar(fila, "memoria_pico_gib"));
    valor.insert("revision".into(), tomar(fila, "revision"));
    valor.insert("cuantizacion".into(), tomar(fila, "cuantizacion"));
    Ok(Some(Metricas {
        valor,
        recall,
        ndcg,
    }))
}

/// `str(f.get(clave) or "")`.
fn texto_o_vacio(fila: &Map<String, Value>, clave: &str) -> Result<String, Fallo> {
    let valor = fila.get(clave);
    if !json_py::verdadero(valor) {
        return Ok(String::new());
    }
    json_py::str_py(valor).ok_or(Fallo::Original)
}

/// `str(f.get(clave))`.
fn texto(fila: &Map<String, Value>, clave: &str) -> Result<String, Fallo> {
    json_py::str_py(fila.get(clave)).ok_or(Fallo::Original)
}

/// `{"modelo", "motor", "revision", "cuantizacion"}` de la recomendación.
fn recomendado(modelo: &str, motor: &str, fila: Option<&Map<String, Value>>) -> Value {
    let campo = |clave: &str| {
        fila.and_then(|f| f.get(clave))
            .cloned()
            .unwrap_or(Value::Null)
    };
    json!({"modelo": modelo, "motor": motor, "revision": campo("revision"),
           "cuantizacion": campo("cuantizacion")})
}

/// `str(número)` de Python, para el motivo.
fn cifra(metricas: &Metricas) -> String {
    json_py::str_py(metricas.valor.get("recall10")).unwrap_or_default()
}

/// `recomendacion_embeddings()`: por modalidad, el mejor modelo de embeddings medido frente al
/// que se sirve hoy. Solo lee `filas` (lo que da [`leer`]); nunca mide.
///
/// # Errors
///
/// [`Fallo::Original`] con valores que solo el original convierte en texto (listas, objetos) o
/// compara exactos (enteros enormes).
pub fn recomendacion_embeddings(filas: &[Value]) -> Result<Value, Fallo> {
    let recall: Vec<&Map<String, Value>> = filas
        .iter()
        .filter_map(Value::as_object)
        .filter(|f| f.get("modalidad_benchmark").and_then(Value::as_str) == Some("recall-ndcg"))
        .collect();
    let mut modalidades = Map::new();
    if recall.is_empty() {
        for (modalidad, modelo, motor) in BASELINE {
            modalidades.insert(
                modalidad.into(),
                json!({"recomendado": recomendado(modelo, motor, None), "cambio": false,
                       "motivo": "sin medidas de recall ni nDCG todavía; se mantiene el modelo existente",
                       "metricas": null, "baseline_metricas": null}),
            );
        }
        return Ok(json!({"version": 1, "fixture_version": null, "modalidades": modalidades}));
    }
    let mut version = String::new();
    for fila in &recall {
        version = version.max(texto_o_vacio(fila, "fixture_version")?);
    }
    let mut vigentes = Vec::new();
    for fila in &recall {
        if texto_o_vacio(fila, "fixture_version")? == version {
            vigentes.push((texto_o_vacio(fila, "fecha")?, *fila));
        }
    }
    vigentes.sort_by(|a, b| a.0.cmp(&b.0));
    // `ultimas[(modelo, motor)] = f`: la última fila de cada par, en el orden de su primera
    // aparición.
    let mut ultimas: Vec<Ultima<'_>> = Vec::new();
    for (_, fila) in vigentes {
        let clave = (texto(fila, "modelo")?, texto(fila, "motor")?);
        match ultimas.iter_mut().find(|(c, _)| *c == clave) {
            Some(entrada) => entrada.1 = fila,
            None => ultimas.push((clave, fila)),
        }
    }
    for (modalidad, base_modelo, base_motor) in BASELINE {
        let fila_base = ultimas
            .iter()
            .find(|((m, mo), _)| m == base_modelo && mo == base_motor)
            .map(|(_, f)| *f);
        let metricas_base = match fila_base {
            Some(f) => fila_recall(f, modalidad)?,
            None => None,
        };
        let Some(metricas_base) = metricas_base else {
            modalidades.insert(
                modalidad.into(),
                json!({"recomendado": recomendado(base_modelo, base_motor, None), "cambio": false,
                       "motivo": "el baseline de esta modalidad no tiene medida; sin comparación no se \
                                  recomienda un cambio y se mantiene el modelo existente",
                       "metricas": null, "baseline_metricas": null}),
            );
            continue;
        };
        let mut candidatos = Vec::new();
        for ((modelo, motor), fila) in &ultimas {
            if let Some(m) = fila_recall(fila, modalidad)? {
                candidatos.push((modelo, motor, m, *fila));
            }
        }
        // `sort(key=(recall10, ndcg10), reverse=True)`: estable, con los empates en su orden.
        candidatos.sort_by(|a, b| {
            (b.2.recall, b.2.ndcg)
                .partial_cmp(&(a.2.recall, a.2.ndcg))
                .unwrap_or(Ordering::Equal)
        });
        let Some((modelo, motor, metricas, fila)) = candidatos.into_iter().next() else {
            return Err(Fallo::Original);
        };
        let mismo = modelo == base_modelo && motor == base_motor;
        let gana = match metricas.recall.partial_cmp(&metricas_base.recall) {
            Some(Ordering::Greater) => true,
            Some(Ordering::Equal) => metricas.ndcg > metricas_base.ndcg,
            _ => false,
        };
        let entrada = if gana && !mismo {
            json!({"recomendado": recomendado(modelo, motor, Some(fila)), "cambio": true,
                   "motivo": format!("gana al baseline medido de {} (recall@10 {} frente a {})",
                                     titulo(modalidad), cifra(&metricas), cifra(&metricas_base)),
                   "metricas": metricas.valor, "baseline_metricas": metricas_base.valor})
        } else if mismo {
            json!({"recomendado": recomendado(base_modelo, base_motor, fila_base), "cambio": false,
                   "motivo": "el modelo existente es el candidato medido de esta modalidad; sus \
                              métricas lo confirman",
                   "metricas": metricas_base.valor, "baseline_metricas": metricas_base.valor})
        } else {
            json!({"recomendado": recomendado(base_modelo, base_motor, fila_base), "cambio": false,
                   "motivo": format!("ningún candidato supera al baseline medido de {} (recall@10 {} \
                                      frente a {}); se mantiene el modelo existente",
                                     titulo(modalidad), cifra(&metricas), cifra(&metricas_base)),
                   "metricas": metricas_base.valor, "baseline_metricas": metricas_base.valor})
        };
        modalidades.insert(modalidad.into(), entrada);
    }
    Ok(json!({"version": 1, "fixture_version": version, "modalidades": modalidades}))
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn las_lineas_siguen_los_saltos_universales() {
        assert_eq!(lineas("a\nb\r\nc\rd"), vec!["a\n", "b\r\n", "c\r", "d"]);
        assert_eq!(lineas(""), Vec::<&str>::new());
        assert!(en_blanco(" \x1c\t\n"));
        assert!(!en_blanco(" x "));
    }

    #[test]
    fn sin_medidas_se_mantiene_el_existente() {
        let r = recomendacion_embeddings(&[json!({"modalidad_benchmark": "otra"})]).unwrap();
        assert_eq!(r["fixture_version"], Value::Null);
        assert_eq!(r["modalidades"]["video"]["cambio"], false);
    }
}
