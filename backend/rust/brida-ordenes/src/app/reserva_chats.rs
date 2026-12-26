//! `memoria.reserva_chats(vivo)`: lo que la guardia de generación deja a los chats cargados. Un
//! chat cargado puede crecer hasta su contexto, así que se reserva lo que le falta según su modelo
//! de memoria (lo previsto a su contexto menos lo que ocupa ahora, con los pesos mapeados). Un
//! prefill largo en curso (llama.cpp, por `/slots`) aplaza la generación.

use brida_nucleo::estado::Fallo;
use brida_nucleo::{RutasBrida, json_py, memoria};
use serde_json::{Map, Value, json};

use super::calibrar::{EnVivo, catalogo_memoria};

/// `PREFILL_LARGO`: desde cuántos tokens de prompt en lectura se espera a que termine.
const PREFILL_LARGO: i64 = 16_384;

/// La reserva de los chats cargados.
pub(super) struct Reserva {
    /// `reserva_gib`, con un decimal.
    pub(super) gib: f64,
    /// El primer chat con un prefill largo en curso.
    pub(super) prefill_largo: Option<String>,
    /// Por chat: `id`, `nombre`, `ocupa_gib`, `previsto_gib`, `crecimiento_gib`, `contexto`,
    /// `trabajando`, `prefill_tokens` y `motivo`.
    pub(super) detalle: Vec<Map<String, Value>>,
}

impl Reserva {
    pub(super) fn a_json(&self) -> Value {
        json!({"reserva_gib": self.gib, "prefill_largo": self.prefill_largo,
               "detalle": self.detalle})
    }
}

/// `reserva_chats(vivo)`.
///
/// # Errors
///
/// `Excepcion` donde el original lanza fuera de su `try`; `Original` si el modelo de memoria de un
/// chat lanza (el motivo cita la clase de la excepción) o con datos que solo él convierte igual.
pub(super) fn reserva_chats(rutas: &RutasBrida, vivo: &EnVivo) -> Result<Reserva, Fallo> {
    let catalogo = catalogo_memoria(rutas)?;
    let vacio = Map::new();
    let (mut total, mut detalle, mut prefill) = (0.0_f64, Vec::new(), None);
    for chat in &vivo.modelos {
        let spec = catalogo
            .get(&chat.id)
            .and_then(Value::as_object)
            .unwrap_or(&vacio);
        let medido = match memoria::ficha(rutas, &chat.id, spec) {
            Ok(ficha) => ficha.medido,
            Err(Fallo::Excepcion) => return Err(Fallo::Original),
            Err(otro) => return Err(otro),
        };
        // Sin base, la estimación por pesos tampoco la da: el modelo no tiene pesos.
        let motivo = if medido.is_none() {
            json!(
                "sin pesos ni medida: no se puede reservar de los pesos; queda a 0 y se registra el motivo"
            )
        } else {
            Value::Null
        };
        let actual = if json_py::verdadero(Some(&chat.huella)) {
            lo_que_ocupa(
                flotante(&chat.huella)? + pesos_fuera_de_la_huella(spec)?,
                &chat.ocupa,
            )
        } else {
            medido.map_or(0.0, |m| m.base_gib)
        };
        let n_ctx = chat.kv.and_then(|kv| kv.n_ctx).map(Value::from);
        let contexto = memoria::entero_o(&[n_ctx.as_ref(), spec.get("contexto")], 0)?;
        let previsto = match medido {
            Some(m) if contexto != 0 => {
                Some(m.gib(memoria::exacto(contexto).ok_or(Fallo::Original)?))
            }
            _ => None,
        };
        let crecimiento = crecimiento(previsto, actual);
        total += crecimiento;
        let prefill_tokens = chat.kv.and_then(|kv| kv.prefill_tokens);
        // `prefill = prefill or ident`.
        if prefill_tokens.unwrap_or(0) >= PREFILL_LARGO
            && prefill.as_deref().is_none_or(str::is_empty)
        {
            prefill = Some(chat.id.clone());
        }
        let nombre = [Some(&chat.nombre), spec.get("nombre")]
            .into_iter()
            .flatten()
            .find(|n| json_py::verdadero(Some(n)))
            .cloned()
            .unwrap_or_else(|| json!(chat.id));
        let mut fila = Map::new();
        for (clave, valor) in [
            ("id", json!(chat.id)),
            ("nombre", nombre),
            ("ocupa_gib", json!(json_py::redondear(actual, 1))),
            ("previsto_gib", json!(previsto)),
            ("crecimiento_gib", json!(json_py::redondear(crecimiento, 1))),
            ("contexto", json!((contexto != 0).then_some(contexto))),
            ("trabajando", json!(chat.trabajando)),
            ("prefill_tokens", json!(prefill_tokens)),
            ("motivo", motivo),
        ] {
            fila.insert(clave.to_owned(), valor);
        }
        detalle.push(fila);
    }
    Ok(Reserva {
        gib: json_py::redondear(total, 1),
        prefill_largo: prefill,
        detalle,
    })
}

/// `pesos_fuera_de_la_huella(spec)`: los GiB de pesos que la huella del proceso no cuenta.
/// llama.cpp mapea el GGUF y Metal fija esas páginas sin cargarlas al proceso; los demás motores
/// copian los pesos a su memoria.
pub(crate) fn pesos_fuera_de_la_huella(spec: &Map<String, Value>) -> Result<f64, Fallo> {
    if spec.get("motor") != Some(&json!("llamacpp")) {
        return Ok(0.0);
    }
    // `"--no-mmap" in (extra_args or [])`.
    let sin_mmap = match spec.get("extra_args") {
        extra if !json_py::verdadero(extra) => false,
        Some(Value::Array(lista)) => lista.iter().any(|a| a == "--no-mmap"),
        Some(Value::String(texto)) => texto.contains("--no-mmap"),
        Some(Value::Object(claves)) => claves.contains_key("--no-mmap"),
        _ => return Err(Fallo::excepcion()),
    };
    if sin_mmap {
        return Ok(0.0);
    }
    Ok(match spec.get("pesos_gib") {
        Some(Value::Number(n)) => numero(n)?,
        _ => 0.0,
    })
}

/// `float(valor)` de una huella verdadera.
fn flotante(valor: &Value) -> Result<f64, Fallo> {
    match valor {
        Value::Number(n) => numero(n),
        Value::Bool(_) => Ok(1.0),
        // `float()` de un texto: lo resuelve el original.
        Value::String(_) => Err(Fallo::Original),
        _ => Err(Fallo::excepcion()),
    }
}

/// Un número de JSON como flotante, si la conversión es exacta.
fn numero(n: &serde_json::Number) -> Result<f64, Fallo> {
    match n.as_i64() {
        Some(i) => memoria::exacto(i).ok_or(Fallo::Original),
        None => n.as_f64().ok_or(Fallo::Original),
    }
}

/// `max(huella + pesos, _f(ocupa_gib) or 0.0)`: los pesos que mapean Ollama y Magnitude no están en el
/// catálogo; vienen medidos en lo que ocupa el modelo.
fn lo_que_ocupa(segun_catalogo: f64, ocupa: &Value) -> f64 {
    match ocupa.as_f64() {
        Some(medido) if medido > segun_catalogo => medido,
        _ => segun_catalogo,
    }
}

/// `max(0.0, previsto - actual) if previsto is not None else 0.0`: un chat que ya ocupa más de lo
/// previsto (la huella real más los pesos mapeados) no resta reserva a los demás.
fn crecimiento(previsto: Option<f64>, actual: f64) -> f64 {
    previsto.map_or(0.0, |p| mayor_que_cero(p - actual))
}

/// `max(0.0, x)`.
fn mayor_que_cero(x: f64) -> f64 {
    if x > 0.0 { x } else { 0.0 }
}

#[cfg(test)]
mod pruebas {
    use super::*;

    fn spec(valor: Value) -> Map<String, Value> {
        match valor {
            Value::Object(m) => m,
            _ => Map::new(),
        }
    }

    #[test]
    fn los_pesos_que_la_huella_no_cuenta() {
        let con = |extra: Value| {
            pesos_fuera_de_la_huella(&spec(
                json!({"motor": "llamacpp", "pesos_gib": 5.5, "extra_args": extra}),
            ))
        };
        assert_eq!(con(Value::Null), Ok(5.5));
        assert_eq!(con(json!(["--no-mmap"])), Ok(0.0));
        assert_eq!(con(json!(["-c", "4096"])), Ok(5.5));
        assert_eq!(con(json!("a --no-mmap b")), Ok(0.0));
        assert_eq!(con(json!({"--no-mmap": 1})), Ok(0.0));
        assert_eq!(con(json!(3)), Err(Fallo::Excepcion));
        assert_eq!(
            pesos_fuera_de_la_huella(&spec(json!({"motor": "mlx", "pesos_gib": 5.5}))),
            Ok(0.0)
        );
        assert_eq!(
            pesos_fuera_de_la_huella(&spec(json!({"motor": "llamacpp", "pesos_gib": true}))),
            Ok(0.0)
        );
        assert_eq!(flotante(&json!(true)), Ok(1.0));
        assert_eq!(flotante(&json!("2.5")), Err(Fallo::Original));
        assert_eq!(flotante(&json!([1])), Err(Fallo::Excepcion));
    }

    #[test]
    fn los_pesos_que_mapea_ollama_ya_cuentan_en_lo_que_ocupa() {
        assert_eq!(lo_que_ocupa(2.0, &json!(12.0)), 12.0);
        assert_eq!(lo_que_ocupa(12.5, &json!(12.0)), 12.5);
        assert_eq!(lo_que_ocupa(2.0, &Value::Null), 2.0);
    }

    #[test]
    fn lo_que_falta_hasta_el_contexto_nunca_es_negativo() {
        assert!((crecimiento(Some(6.45), 5.7) - 0.75).abs() < 1e-9);
        assert_eq!(crecimiento(Some(2.6), 4.1), 0.0);
        assert_eq!(crecimiento(None, 1.0), 0.0);
    }
}
