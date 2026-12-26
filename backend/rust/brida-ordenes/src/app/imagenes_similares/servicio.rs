//! El servicio de embeddings de las imágenes: `_pedir`, `_puede_cargar` con el motor cargado,
//! `_vectores` y `_normal`. Siempre en loopback, sin proxy ni redirecciones.

use std::io::Read as _;
use std::time::Duration;

use brida_nucleo::estado::Fallo;
use brida_nucleo::json_py;
use serde_json::{Map, Value};

use super::super::buscar_semantico::leer_respuesta;
use super::super::documentos::{Sumando, suma_python};
use super::DIMENSIONES;

/// El `timeout` de `/health` y el de `/embed` (`TIMEOUT_S`).
const PLAZO_SALUD: Duration = Duration::from_secs(3);
const PLAZO_EMBED: Duration = Duration::from_secs(60);

/// Lo que se sabe del servicio antes de pedirle trabajo.
pub(super) enum Salud {
    /// El motor ya está cargado: se le puede pedir trabajo.
    Cargado,
    /// `/health` no responde (o no con un JSON): la consulta se aplaza.
    NoResponde,
}

/// El servicio en su dirección (la fija o la de la prueba).
pub(super) struct Servicio<'a> {
    pub(super) url: &'a str,
}

/// El cliente de `_pedir`: sin proxy, sin seguir un 3xx y con el plazo de la petición.
fn agente(plazo: Duration) -> ureq::Agent {
    ureq::Agent::config_builder()
        .timeout_global(Some(plazo))
        .http_status_as_error(false)
        .max_redirects(0)
        .proxy(None)
        .build()
        .into()
}

/// Lee el cuerpo de una respuesta que no se usa, como hace `urllib` al lanzar `HTTPError`: cerrar
/// la conexión con datos sin leer la corta con un RST.
fn descartar(respuesta: ureq::http::Response<ureq::Body>) {
    let _ = respuesta.into_body().read_to_vec();
}

impl Servicio<'_> {
    /// `_puede_cargar()`. Con el motor sin cargar, la memoria libre la mira el original; un `/health`
    /// con otra forma también es suyo.
    pub(super) fn salud(&self) -> Result<Salud, Fallo> {
        let Ok(respuesta) = agente(PLAZO_SALUD)
            .get(&format!("{}/health", self.url))
            .header("Content-Type", "application/json")
            .header("Accept", "application/json")
            .call()
        else {
            return Ok(Salud::NoResponde);
        };
        // Cualquier excepción de `_pedir` (un 3xx o un error HTTP, un cuerpo que no se lee o que no
        // es JSON) aplaza la consulta.
        if !respuesta.status().is_success() {
            descartar(respuesta);
            return Ok(Salud::NoResponde);
        }
        let mut bytes = Vec::new();
        if respuesta
            .into_body()
            .into_reader()
            .read_to_end(&mut bytes)
            .is_err()
        {
            return Ok(Salud::NoResponde);
        }
        let Some(salud) = leer_respuesta(&bytes)? else {
            return Ok(Salud::NoResponde);
        };
        let cargado = salud
            .as_object()
            .and_then(|s| s.get("engine"))
            .and_then(Value::as_object)
            .is_some_and(|motor| json_py::verdadero(motor.get("loaded")));
        if cargado {
            Ok(Salud::Cargado)
        } else {
            Err(Fallo::Original)
        }
    }

    /// `_pedir("/embed", {"inputs": …, "dimensions": 256}, TIMEOUT_S)`: el JSON de un 2xx, o `None`
    /// si falla como lo captura `_vectores` (`URLError`, `OSError`, `ValueError`).
    fn embed(&self, entradas: &[Value]) -> Result<Option<Value>, Fallo> {
        let cuerpo: Map<String, Value> = [
            ("inputs".to_owned(), Value::Array(entradas.to_vec())),
            ("dimensions".to_owned(), Value::from(DIMENSIONES)),
        ]
        .into_iter()
        .collect();
        // `json.dumps(cuerpo)`: con `ensure_ascii`.
        let texto = json_py::a_ascii(&json_py::volcar(&Value::Object(cuerpo)));
        let Ok(respuesta) = agente(PLAZO_EMBED)
            .post(&format!("{}/embed", self.url))
            .header("Content-Type", "application/json")
            .header("Accept", "application/json")
            .send(texto.as_bytes())
        else {
            return Ok(None);
        };
        if !respuesta.status().is_success() {
            descartar(respuesta);
            return Ok(None);
        }
        // Un cuerpo cortado lanza `IncompleteRead`, que `_vectores` no captura: el original.
        let mut bytes = Vec::new();
        respuesta
            .into_body()
            .into_reader()
            .read_to_end(&mut bytes)
            .map_err(|_| Fallo::Original)?;
        leer_respuesta(&bytes)
    }

    /// `_vectores(entradas)`: un vector por entrada, `None` en las que el servicio rechaza. Un lote
    /// que no da tantos vectores como entradas se repite de una en una.
    pub(super) fn vectores(&self, entradas: &[Value]) -> Result<Vec<Option<Vec<f32>>>, Fallo> {
        if let Some(Value::Object(datos)) = self.embed(entradas)?
            && let Some(Value::Array(lista)) = datos.get("embeddings")
            && lista.len() == entradas.len()
        {
            return lista.iter().map(normal).collect();
        }
        if entradas.len() == 1 {
            return Ok(vec![None]);
        }
        entradas
            .iter()
            .map(|entrada| {
                Ok(self
                    .vectores(std::slice::from_ref(entrada))?
                    .into_iter()
                    .next()
                    .flatten())
            })
            .collect()
    }
}

/// `_normal(e) if isinstance(e, list) and e else None`. Solo números de JSON que caben en un `float`
/// de 32 bits: un texto, un booleano o lo que desborda lo resuelve el original.
fn normal(vector: &Value) -> Result<Option<Vec<f32>>, Fallo> {
    let Some(lista) = vector.as_array().filter(|l| !l.is_empty()) else {
        return Ok(None);
    };
    let valores = lista
        .iter()
        .take(usize::try_from(DIMENSIONES).unwrap_or(usize::MAX))
        .map(|x| {
            let Value::Number(numero) = x else {
                return Err(Fallo::Original);
            };
            numero
                .as_f64()
                .map(a_f32)
                .filter(|x| x.is_finite())
                .ok_or(Fallo::Original)
        })
        .collect::<Result<Vec<f32>, Fallo>>()?;
    Ok(Some(normalizar(&valores)))
}

/// `array("f", …)`: el `double` redondeado a `float`, como el `(float)` de C.
#[expect(
    clippy::as_conversions,
    clippy::cast_possible_truncation,
    reason = "la conversión de `double` a `float` de `array`"
)]
pub(super) fn a_f32(x: f64) -> f32 {
    x as f32
}

/// `_normal(v)`: `x / (sqrt(sum(x * x)) or 1.0)` con los `float` del vector, que Python opera en
/// `double` y vuelve a guardar en `float`.
pub(super) fn normalizar(vector: &[f32]) -> Vec<f32> {
    let norma = suma(vector.iter().map(|x| f64::from(*x) * f64::from(*x))).sqrt();
    let norma = if norma == 0.0 { 1.0 } else { norma };
    vector
        .iter()
        .map(|x| a_f32(f64::from(*x) / norma))
        .collect()
}

/// `sum()` de Python 3.12 sobre reales (suma compensada); `0.0` sin sumandos.
pub(super) fn suma(reales: impl IntoIterator<Item = f64>) -> f64 {
    match suma_python(reales.into_iter().map(Sumando::Real)) {
        Ok(Sumando::Real(total)) => total,
        // INFALLIBLE: sin enteros no hay desbordamiento ni total entero salvo la suma vacía.
        _ => 0.0,
    }
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn el_vector_se_normaliza_como_en_python() {
        // `_normal([3, 4, 1e-3])` en Python 3.12: `array('f', …).tobytes()` es
        // `9999193f cdcc4c3f 18b75139`, los bits de cada `float` en little-endian.
        let normal = normalizar(&[3.0, 4.0, a_f32(1e-3)]);
        let bits: Vec<u32> = normal.iter().map(|x| x.to_bits()).collect();
        assert_eq!(bits, vec![0x3f19_9999, 0x3f4c_cccd, 0x3951_b718]);
        assert_eq!(normalizar(&[0.0, 0.0]), vec![0.0, 0.0]);
    }
}
