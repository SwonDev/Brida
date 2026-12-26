//! `recomendaciones.evaluaciones`: los resultados de evaluación que el repo declara en el Hub o,
//! si no tiene (un repo cuantizado), los de su modelo base. La consulta va por el cliente de la
//! búsqueda (`explorar._abrir_plazo`), no por `hf.abrir`: ver [`Cliente::leer_con_plazo`].

use std::time::Duration;

use serde_json::{Map, Value, json};

use super::red::Cliente;
use crate::estado::Fallo;
use crate::json_py;

/// `explorar.PLAZO_TOTAL_S`: el plazo de cada consulta, con todos sus intentos.
const PLAZO: Duration = Duration::from_secs(25);
/// `explorar.MAX_RESPUESTA`.
const MAX_RESPUESTA: usize = 4 * 1024 * 1024;
/// `MAX_RESULTADOS_EVAL`.
const MAX_RESULTADOS: usize = 20;

/// `RE_REPO.fullmatch(texto)` (y `RE_DATASET`, que es igual): `org/nombre` en ASCII.
#[must_use]
pub fn repo_valido(texto: &str) -> bool {
    let parte = |s: &str| {
        s.bytes()
            .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'_' | b'.' | b'-'))
    };
    let Some((org, nombre)) = texto.split_once('/') else {
        return false;
    };
    org.as_bytes()
        .first()
        .is_some_and(u8::is_ascii_alphanumeric)
        && org.len() <= 96
        && parte(org)
        && (1..=95).contains(&nombre.len())
        && parte(nombre)
}

/// `texto[:n]`, por puntos de código.
fn cortar(texto: &str, n: usize) -> String {
    texto.chars().take(n).collect()
}

/// `str(valor or "")[:n] or None`.
fn texto_corto(valor: Option<&Value>, n: usize) -> Result<Value, Fallo> {
    if !json_py::verdadero(valor) {
        return Ok(Value::Null);
    }
    let texto = cortar(&json_py::str_py(valor).ok_or(Fallo::Original)?, n);
    Ok(if texto.is_empty() {
        Value::Null
    } else {
        Value::String(texto)
    })
}

/// El objeto `valor` si lo es, o uno vacío (`x if isinstance(x, dict) else {}`).
fn objeto(valor: Option<&Value>) -> Map<String, Value> {
    valor
        .and_then(Value::as_object)
        .cloned()
        .unwrap_or_default()
}

/// `_resultados(lista)`: los resultados de `evalResults` validados (benchmark, tarea, valor, si
/// está verificado y su fuente), como mucho [`MAX_RESULTADOS`].
///
/// # Errors
///
/// [`Fallo::Original`] con valores que solo el original convierte en texto (listas, objetos).
pub fn resultados(lista: Option<&Value>) -> Result<Vec<Value>, Fallo> {
    let mut salida = Vec::new();
    let Some(Value::Array(lista)) = lista else {
        return Ok(salida);
    };
    for item in lista {
        let Some(d) = item.get("data").and_then(Value::as_object) else {
            continue;
        };
        let ds = objeto(d.get("dataset"));
        let id = match ds.get("id") {
            // `str(x)` de algo que no es texto nunca tiene la forma `org/nombre`.
            Some(Value::String(s)) if repo_valido(s) => s.clone(),
            _ => continue,
        };
        let valor = match d.get("value") {
            Some(Value::Number(n)) => match n.as_f64() {
                Some(v) if v.is_finite() => v,
                _ => continue,
            },
            _ => continue,
        };
        let fuente = objeto(d.get("source"));
        let url = match fuente.get("url") {
            Some(Value::String(u)) if u.starts_with("https://") && u.chars().count() <= 500 => {
                Value::String(u.clone())
            }
            _ => Value::Null,
        };
        let fecha = match d.get("date") {
            Some(Value::String(f)) if f.chars().count() <= 40 => Value::String(f.clone()),
            _ => Value::Null,
        };
        salida.push(json!({
            "dataset": id,
            "tarea": texto_corto(ds.get("task_id"), 80)?,
            "valor": valor,
            "verificado": item.get("verified") == Some(&Value::Bool(true)),
            "fecha": fecha,
            "fuente_url": url,
            "fuente_nombre": texto_corto(fuente.get("name"), 120)?,
            "notas": texto_corto(d.get("notes"), 200)?,
        }));
        if salida.len() >= MAX_RESULTADOS {
            break;
        }
    }
    Ok(salida)
}

/// `_eval_hf(repo, token)`: `evalResults` y `baseModels` de un repo, o `None` donde el original
/// lanza (sin respuesta, más de 4 MiB, un cuerpo que no es JSON).
fn consultar(cliente: &Cliente, repo: &str) -> Result<Option<Value>, Fallo> {
    let url = format!(
        "{}/api/models/{repo}?expand[]=evalResults&expand[]=baseModels",
        cliente.base()
    );
    let Some(datos) = cliente
        .leer_con_plazo(&url, PLAZO, MAX_RESPUESTA)
        .map_err(|_| Fallo::Original)?
    else {
        return Ok(None);
    };
    // `json.loads(bytes)` reconoce el BOM y UTF-16/32, y decodifica con `surrogatepass`: eso
    // lo resuelve el original.
    if datos.starts_with(b"\xef\xbb\xbf") || datos.iter().take(4).any(|b| *b == 0) {
        return Err(Fallo::Original);
    }
    let texto = String::from_utf8(datos).map_err(|_| Fallo::Original)?;
    json_py::cargar(&texto)
}

/// Lo que se usa como diccionario de una respuesta (`get(...) or {}`). Lo demás acaba en `None`:
/// un falso se vuelve `{}`, que no trae resultados ni modelo base, y cualquier otro valor lanza
/// al pedirle una clave.
fn como_objeto(valor: Value) -> Option<Map<String, Value>> {
    match valor {
        Value::Object(m) => Some(m),
        _ => None,
    }
}

/// `evaluaciones(repo, token)`: `{repo, propio, resultados, verificados}` o `None`. Cualquier
/// excepción del original acaba en `None` (`calcular` la captura).
///
/// # Errors
///
/// [`Fallo::Original`] con respuestas que solo el original lee igual.
pub fn evaluaciones(cliente: &Cliente, repo: &str) -> Result<Option<Value>, Fallo> {
    if !repo_valido(repo) {
        return Ok(None);
    }
    let Some(d) = consultar(cliente, repo)?.and_then(como_objeto) else {
        return Ok(None);
    };
    let (mut lista, mut evaluado, mut propio) =
        (resultados(d.get("evalResults"))?, repo.to_owned(), true);
    if lista.is_empty() {
        let base = match d.get("baseModels") {
            Some(Value::Object(b)) => match b.get("models") {
                // `(modelos or [{}])[0]`: una lista con algo o un falso.
                Some(Value::Array(m)) if !m.is_empty() => m.first().and_then(|x| x.get("id")),
                m if !json_py::verdadero(m) => None,
                // Un objeto, un texto o un número: `[0]` lanza o no da un diccionario.
                Some(Value::Object(_) | Value::Number(_) | Value::Bool(_)) => return Ok(None),
                _ => None,
            },
            _ => None,
        };
        if let Some(Value::String(base)) = base
            && repo_valido(base)
            && base != repo
        {
            let Some(datos) = consultar(cliente, base)?.and_then(como_objeto) else {
                return Ok(None);
            };
            (lista, evaluado, propio) =
                (resultados(datos.get("evalResults"))?, base.clone(), false);
        }
    }
    if lista.is_empty() {
        return Ok(None);
    }
    let verificados = lista
        .iter()
        .filter(|r| r.get("verificado") == Some(&Value::Bool(true)))
        .count();
    Ok(Some(
        json!({"repo": evaluado, "propio": propio, "resultados": lista,
                   "verificados": verificados}),
    ))
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn el_repo_sigue_la_forma_org_nombre() {
        assert!(repo_valido("org/nombre.v2_x-y"));
        assert!(!repo_valido("_org/n"));
        assert!(!repo_valido("org/"));
        assert!(!repo_valido("a/b/c"));
        assert!(!repo_valido("o/ñ"));
        assert!(repo_valido(&format!(
            "{}/{}",
            "a".repeat(96),
            "b".repeat(95)
        )));
        assert!(!repo_valido(&format!("{}/b", "a".repeat(97))));
        assert!(!repo_valido(&format!("a/{}", "b".repeat(96))));
    }

    #[test]
    fn los_resultados_se_validan() {
        let lista = json!([
            {"data": {"dataset": {"id": "cais/mmlu", "task_id": 5}, "value": 71}, "verified": true},
            {"data": {"dataset": {"id": "x"}, "value": 1}},
            {"data": {"dataset": {"id": "a/b"}, "value": true}},
            {"data": {"dataset": {"id": "a/b"}, "value": 2.5, "source": {"url": "http://x"},
                      "notes": ""}}
        ]);
        let r = resultados(Some(&lista)).unwrap();
        assert_eq!(r.len(), 2);
        assert_eq!(r[0]["tarea"], "5");
        assert_eq!(r[0]["valor"], 71.0);
        assert_eq!(r[1]["fuente_url"], Value::Null);
        assert_eq!(r[1]["notas"], Value::Null);
    }
}
