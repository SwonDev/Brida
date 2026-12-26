//! El servicio local de embeddings (`/v1/embeddings` de EmbeddingGemma): `_post_embeddings`,
//! `_extraer_vectores` y `_embeddings`, siempre en loopback, sin proxy ni redirecciones y dentro del
//! presupuesto de 5 s de la búsqueda.

use std::io::Read as _;
use std::time::{Duration, Instant};

use brida_nucleo::estado::Fallo;
use brida_nucleo::json_py;
use serde_json::{Map, Value};

/// `CARGA_BATCH`.
const LOTE: usize = 16;
/// El margen por debajo del cual ya no se pide nada.
const MARGEN: Duration = Duration::from_millis(50);

/// Un elemento de un vector, como lo opera Python: un entero exacto o un real.
#[derive(Debug, Clone, Copy, PartialEq)]
pub(super) enum Num {
    Entero(i64),
    Real(f64),
}

impl Num {
    /// `x * y`: entre enteros, el producto exacto y un solo redondeo; si no, el real del entero.
    #[expect(
        clippy::as_conversions,
        clippy::cast_precision_loss,
        reason = "`float(int)` de Python redondea al par más cercano, igual que `as`"
    )]
    fn por(self, otro: Self) -> f64 {
        match (self, otro) {
            (Self::Entero(a), Self::Entero(b)) => (i128::from(a) * i128::from(b)) as f64,
            (Self::Entero(a), Self::Real(b)) => a as f64 * b,
            (Self::Real(a), Self::Entero(b)) => a * b as f64,
            (Self::Real(a), Self::Real(b)) => a * b,
        }
    }
}

/// Los elementos de un vector del índice o del servicio. `Err(Original)` si alguno no es un número
/// (`bool` incluido) o se sale de lo que mantiene el coseno finito: con todos entre 1e-100 y 1e100
/// (o cero) ningún producto ni suma desborda y el orden nunca ve un `NaN`.
pub(super) fn vector(valores: &[Value]) -> Result<Vec<Num>, Fallo> {
    valores
        .iter()
        .map(|v| {
            let Value::Number(n) = v else {
                return Err(Fallo::Original);
            };
            // Un entero de 64 bits no pasa de 1e19: siempre está acotado.
            match (n.as_i64(), n.as_f64()) {
                (Some(e), _) => Ok(Num::Entero(e)),
                (None, Some(f))
                    if n.is_f64() && (f == 0.0 || (1e-100..=1e100).contains(&f.abs())) =>
                {
                    Ok(Num::Real(f))
                }
                _ => Err(Fallo::Original),
            }
        })
        .collect()
}

/// `_cosine(a, b)`: la suma en orden, como el bucle del original.
pub(super) fn coseno(a: &[Num], b: &[Num]) -> f64 {
    let (mut dot, mut na, mut nb) = (0.0_f64, 0.0_f64, 0.0_f64);
    for (x, y) in a.iter().zip(b) {
        dot += x.por(*y);
        na += x.por(*x);
        nb += y.por(*y);
    }
    if na == 0.0 || nb == 0.0 {
        return 0.0;
    }
    dot / (na.sqrt() * nb.sqrt())
}

/// `_extraer_vectores(datos, n)`: los `n` vectores en el orden de la entrada, o `None` si la forma
/// no es la esperada (longitud, índices fuera de rango o repetidos, elementos que no son números o
/// dimensiones distintas).
pub(in crate::app) fn extraer_vectores(datos: &Value, n: usize) -> Option<Vec<Vec<Value>>> {
    let data = datos.get("data")?.as_array().filter(|d| d.len() == n)?;
    let mut por_indice: Vec<Option<Vec<Value>>> = vec![None; n];
    for x in data {
        let x = x.as_object()?;
        let indice = x.get("index").and_then(Value::as_u64)?;
        // Con `n` entradas, un índice repetido deja otro sin vector: no hace falta mirarlo aparte.
        let hueco = por_indice.get_mut(usize::try_from(indice).ok()?)?;
        let emb = x
            .get("embedding")
            .and_then(Value::as_array)
            .filter(|e| !e.is_empty() && e.iter().all(Value::is_number))?;
        *hueco = Some(emb.clone());
    }
    let vectores: Vec<Vec<Value>> = por_indice.into_iter().collect::<Option<_>>()?;
    let dims = vectores.first().map(Vec::len);
    vectores
        .iter()
        .all(|v| Some(v.len()) == dims)
        .then_some(vectores)
}

/// El cliente: la URL base ya comprobada y el plazo global de la búsqueda.
pub(in crate::app) struct Servicio<'a> {
    pub(in crate::app) url: &'a str,
    pub(in crate::app) plazo: Instant,
}

impl Servicio<'_> {
    /// Lo que queda del plazo, o `None` si ya no da para otra petición.
    fn restante(&self) -> Option<Duration> {
        self.plazo
            .checked_duration_since(Instant::now())
            .filter(|r| *r > MARGEN)
    }

    /// `_post_embeddings(url, cuerpo, restante)`: el JSON de la respuesta, o `None` si no llega a
    /// tiempo, no es un 2xx o no se lee. `Err(Original)` si la respuesta solo la lee el original.
    fn pedir(&self, modelo: &str, textos: &[&str], tarea: &str) -> Result<Option<Value>, Fallo> {
        let cuerpo: Map<String, Value> = [
            ("model", Value::from(modelo)),
            (
                "input",
                Value::Array(textos.iter().map(|t| Value::from(*t)).collect()),
            ),
            ("task", Value::from(tarea)),
        ]
        .into_iter()
        .map(|(k, v)| (k.to_owned(), v))
        .collect();
        self.enviar(&cuerpo)
    }

    /// `_post_embeddings(url, cuerpo, restante)` con el cuerpo ya hecho.
    pub(in crate::app) fn enviar(
        &self,
        cuerpo: &Map<String, Value>,
    ) -> Result<Option<Value>, Fallo> {
        let Some(restante) = self.restante() else {
            return Ok(None);
        };
        // `json.dumps(cuerpo)`: con `ensure_ascii`.
        let texto = json_py::a_ascii(&json_py::volcar(&Value::Object(cuerpo.clone())));
        let agente: ureq::Agent = ureq::Agent::config_builder()
            .timeout_global(Some(restante))
            .http_status_as_error(false)
            .max_redirects(0)
            .proxy(None)
            .build()
            .into();
        let Ok(respuesta) = agente
            .post(&format!("{}/v1/embeddings", self.url))
            .header("Content-Type", "application/json")
            .header("Accept", "application/json")
            .send(texto.as_bytes())
        else {
            return Ok(None);
        };
        // Un 3xx tampoco se sigue: `_SinRedirects` lo convierte en error.
        let exito = respuesta.status().is_success();
        let mut bytes = Vec::new();
        let leido = respuesta
            .into_body()
            .into_reader()
            .read_to_end(&mut bytes)
            .is_ok();
        if !exito || !leido {
            return Ok(None);
        }
        leer_respuesta(&bytes)
    }

    /// El vector de la consulta (`task: query`), o `None` si el servicio no da uno válido.
    pub(super) fn consulta(&self, texto: &str) -> Result<Option<Vec<Value>>, Fallo> {
        let Some(datos) = self.pedir("embeddinggemma-2:query", &[texto], "query")? else {
            return Ok(None);
        };
        Ok(extraer_vectores(&datos, 1).and_then(|v| v.into_iter().next()))
    }

    /// `_embeddings(url, textos, deadline, modelo)`: los vectores de los lotes que llegan válidos,
    /// por posición; el primer lote que falla corta la ronda y se conserva lo anterior.
    pub(super) fn documentos(&self, textos: &[&str]) -> Result<Vec<Vec<Value>>, Fallo> {
        let mut vectores = Vec::new();
        for lote in textos.chunks(LOTE) {
            let Some(datos) = self.pedir("embeddinggemma-2:document", lote, "document")? else {
                break;
            };
            let Some(lote_vectores) = extraer_vectores(&datos, lote.len()) else {
                break;
            };
            vectores.extend(lote_vectores);
        }
        Ok(vectores)
    }
}

/// `json.load(respuesta)`: los bytes con la detección de codificación de Python. La marca de UTF-8
/// se salta; UTF-16, UTF-32 y lo que no es UTF-8 (Python deja pasar sustitutos sueltos) los lee el
/// original.
pub(in crate::app) fn leer_respuesta(bytes: &[u8]) -> Result<Option<Value>, Fallo> {
    if bytes.starts_with(&[0xfe, 0xff])
        || bytes.starts_with(&[0xff, 0xfe])
        || bytes.iter().take(4).any(|b| *b == 0)
    {
        return Err(Fallo::Original);
    }
    let bytes = bytes.strip_prefix(&[0xef, 0xbb, 0xbf]).unwrap_or(bytes);
    let texto = std::str::from_utf8(bytes).map_err(|_| Fallo::Original)?;
    json_py::cargar(texto)
}

#[cfg(test)]
mod pruebas {
    use super::*;
    use serde_json::json;

    #[test]
    fn los_vectores_se_validan_como_en_python() {
        let datos = json!({"data": [
            {"index": 1, "embedding": [1, 2]},
            {"index": 0, "embedding": [0.5, 3]},
        ]});
        assert_eq!(
            extraer_vectores(&datos, 2),
            Some(vec![vec![json!(0.5), json!(3)], vec![json!(1), json!(2)]])
        );
        let malos = [
            json!({"data": [{"index": 0, "embedding": [1]}]}),
            json!({"data": [{"index": 0, "embedding": [1]}, {"index": 0, "embedding": [2]}]}),
            json!({"data": [{"index": 0, "embedding": [1]}, {"index": 2, "embedding": [2]}]}),
            json!({"data": [{"index": 0, "embedding": [1]}, {"index": 1, "embedding": [1, 2]}]}),
            json!({"data": [{"index": 0, "embedding": [true]}, {"index": 1, "embedding": [1]}]}),
            json!({"data": [{"index": 1.0, "embedding": [1]}, {"index": 0, "embedding": [1]}]}),
            json!({"data": [{"index": true, "embedding": [1]}, {"index": 0, "embedding": [1]}]}),
            json!({"data": [{"index": 0, "embedding": []}, {"index": 1, "embedding": []}]}),
            json!({"data": [{"index": -1, "embedding": [1]}, {"index": 0, "embedding": [1]}]}),
        ];
        for malo in &malos {
            assert_eq!(extraer_vectores(malo, 2), None, "{malo}");
        }
    }

    #[test]
    fn el_coseno_opera_como_python() {
        let v = |x: Value| vector(x.as_array().map_or(&[][..], Vec::as_slice)).expect("vale");
        assert_eq!(coseno(&v(json!([1, 0])), &v(json!([0, 0]))), 0.0);
        assert!((coseno(&v(json!([3, 4])), &v(json!([3.0, 4.0]))) - 1.0).abs() < 1e-15);
        // 2^53+1 al cuadrado: el producto exacto se redondea una sola vez.
        let grande = Num::Entero(9_007_199_254_740_993);
        assert_eq!(grande.por(grande), 8.112_963_841_460_67e31);
        assert!(vector(&[json!(true)]).is_err() && vector(&[json!("1")]).is_err());
        assert!(vector(&[json!(1e101)]).is_err() && vector(&[json!(1e-101)]).is_err());
        assert!(vector(&[json!(u64::MAX)]).is_err());
        assert!(vector(&[json!(0.0), json!(-1e100), json!(i64::MIN)]).is_ok());
    }

    #[test]
    fn la_respuesta_se_lee_como_json_load() {
        assert_eq!(
            leer_respuesta(b"\xef\xbb\xbf{\"a\": 1}").ok(),
            Some(Some(json!({"a": 1})))
        );
        assert!(leer_respuesta(b"\xff\xfe{\x00").is_err());
        assert!(leer_respuesta(b"{\"a\": \"\xed\xa0\x80\"}").is_err());
        assert_eq!(leer_respuesta(b"no").ok(), Some(None));
    }
}
