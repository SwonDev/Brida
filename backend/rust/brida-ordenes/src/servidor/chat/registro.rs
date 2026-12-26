//! `registrar_peticion` y `anotar_peticion`: el registro por petición del chat en
//! `peticiones.jsonl` del estado, solo con cifras (los tokens, los tiempos y el prefill) y la
//! configuración con la que se cargó el modelo, en 0600 y
//! recortado a sus últimos 16 MiB cuando pasa de 32. Un fallo nunca afecta a la respuesta.

use std::collections::HashMap;
use std::fmt::Write as _;
use std::fs::OpenOptions;
use std::io::{Read as _, Seek as _, SeekFrom, Write as _};
use std::os::unix::fs::OpenOptionsExt as _;
use std::path::Path;
use std::sync::Mutex;
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{Instant, SystemTime, UNIX_EPOCH};

use brida_nucleo::{json_py, registro_uso};
use serde_json::{Map, Value};

use crate::servidor::gestor::Gestor;

/// Las métricas de `_RE_METRICA`, en su orden.
const METRICAS: [&str; 9] = [
    "prompt_tokens",
    "completion_tokens",
    "cached_tokens",
    "prompt_n",
    "cache_n",
    "prompt_ms",
    "prompt_per_second",
    "predicted_n",
    "predicted_ms",
];
/// A partir de este tamaño, el registro se recorta.
const TOPE: u64 = 32 * 1024 * 1024;
/// Lo que se conserva al recortar.
const CONSERVA: i64 = 16 * 1024 * 1024;

/// `_cerrojo_peticiones`.
static CERROJO: Mutex<()> = Mutex::new(());

/// Lo que se sabe de una petición servida.
pub(super) struct Registro<'a> {
    /// El id de la petición, el mismo que en `/actividad`.
    pub(super) id: &'a str,
    pub(super) ident: &'a str,
    pub(super) stream: bool,
    pub(super) t0: Instant,
    /// Cuándo llegó el primer trozo con texto.
    pub(super) primer: Option<Instant>,
    /// El final de la respuesta.
    pub(super) cola: &'a [u8],
}

/// `registrar_peticion(ident, streaming, t0, primer, cola, pid)`.
pub(super) fn registrar_peticion(gestor: &Gestor, registro: &Registro<'_>) {
    let Some(datos) = datos(gestor, registro) else {
        return;
    };
    let ruta = gestor.rutas().estado("peticiones.jsonl");
    let _cerrojo = CERROJO
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner);
    let _ = anotar(Path::new(&ruta), &datos);
}

/// La línea del registro, o `None` si el original lanzaría al componerla.
fn datos(gestor: &Gestor, registro: &Registro<'_>) -> Option<Value> {
    let metricas = metricas_respuesta(registro.cola);
    let m = |clave: &str| metricas.get(clave).copied();
    let total = registro.t0.elapsed().as_secs_f64();
    let ttft = registro
        .primer
        .filter(|_| registro.stream)
        .map(|p| p.duration_since(registro.t0).as_secs_f64());
    let motor = match gestor.catalogo().get(registro.ident) {
        Some(Value::Object(spec)) => spec.get("motor").cloned().unwrap_or(Value::Null),
        Some(valor) if json_py::verdadero(Some(valor)) => return None,
        _ => Value::Null,
    };
    let ahora = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0.0, |d| d.as_secs_f64());
    let prompt = tokens_de_entrada(&metricas);
    let completion = m("completion_tokens")
        .filter(|v| *v != 0.0)
        .or_else(|| m("predicted_n"))
        .unwrap_or(0.0);
    let (prompt, completion) = (entero(prompt)?, entero(completion)?);
    let no_cero = |n: i64| if n == 0 { Value::Null } else { n.into() };
    let mut datos = Map::new();
    datos.insert("ts".into(), json_py::redondear(ahora, 1).into());
    let fecha = jiff::ZonedDateTime::now().strftime("%F %T").to_string();
    datos.insert("fecha".into(), fecha.into());
    datos.insert("instancia".into(), gestor.instancia().into());
    datos.insert("id".into(), registro.id.into());
    datos.insert("modelo".into(), registro.ident.into());
    datos.insert("motor".into(), motor);
    datos.insert("stream".into(), registro.stream.into());
    datos.insert("prompt_tokens".into(), no_cero(prompt));
    datos.insert("completion_tokens".into(), no_cero(completion));
    datos.insert("total_s".into(), json_py::redondear(total, 3).into());
    let ttft_s = ttft.map(|t| json_py::redondear(t, 3));
    datos.insert("ttft_s".into(), ttft_s.map_or(Value::Null, Value::from));
    if let Some(cached) = m("cached_tokens").or_else(|| m("cache_n")) {
        datos.insert("cached_tokens".into(), entero(cached)?.into());
    }
    if let Some(ms) = m("prompt_ms").filter(|v| *v != 0.0) {
        datos.insert(
            "prefill_s".into(),
            json_py::redondear(ms / 1000.0, 3).into(),
        );
        datos.insert("fuente_prefill".into(), "motor".into());
    } else if let Some(t) = ttft.filter(|t| *t != 0.0) {
        datos.insert("prefill_s".into(), json_py::redondear(t, 3).into());
        datos.insert("fuente_prefill".into(), "proxy".into());
    }
    let decode = match (m("predicted_ms"), m("predicted_n")) {
        (Some(ms), Some(n)) if ms != 0.0 && n != 0.0 => Some(n / (ms / 1000.0)),
        _ => match ttft {
            Some(t) if t != 0.0 && completion != 0 && total > t => {
                Some(f64::from(i32::try_from(completion).ok()?) / (total - t))
            }
            _ => None,
        },
    };
    if let Some(decode) = decode {
        datos.insert("decode_tok_s".into(), json_py::redondear(decode, 2).into());
    }
    let simultaneas = gestor.activas().simultaneas(registro.id);
    datos.insert("simultaneas".into(), simultaneas.into());
    datos.extend(registro_uso::de_peticion(gestor.rutas(), registro.ident));
    Some(Value::Object(datos))
}

/// Los tokens de toda la conversación, también los que el motor ya tenía guardados. Sin `usage`, salen de sus tiempos, y ahí
/// cada motor cuenta a su manera: `prompt_n` son en unos los que ha leído ahora y en otros el total, con los guardados
/// dentro. Lo distingue su propia velocidad, que siempre es la de los que ha leído.
fn tokens_de_entrada(metricas: &HashMap<&'static str, f64>) -> f64 {
    let m = |clave: &str| metricas.get(clave).copied().unwrap_or(0.0);
    if m("prompt_tokens") != 0.0 {
        return m("prompt_tokens");
    }
    let (dichos, guardados) = (m("prompt_n"), m("cache_n"));
    let leidos = m("prompt_per_second") * m("prompt_ms") / 1000.0;
    let es_el_total = guardados != 0.0
        && leidos != 0.0
        && (leidos - (dichos - guardados)).abs() < (leidos - dichos).abs();
    if es_el_total {
        dichos
    } else {
        dichos + guardados
    }
}

/// `int(x)` de un flotante: `None` si Python lanzaría (infinito o `nan`).
fn entero(valor: f64) -> Option<i64> {
    let truncado = valor.trunc();
    if !truncado.is_finite() || truncado.abs() >= 9.2e18 {
        return None;
    }
    format!("{truncado:.0}").parse().ok()
}

/// `uuid.uuid4().hex[:12]`: el id de la petición, doce cifras hexadecimales al azar. Si
/// `/dev/urandom` no se lee, salen de la hora, el proceso y un contador.
pub(super) fn id_peticion() -> String {
    static CONTADOR: AtomicU64 = AtomicU64::new(0);
    let mut azar = [0; 6];
    let leido = std::fs::File::open("/dev/urandom").and_then(|mut f| f.read_exact(&mut azar));
    if leido.is_err() {
        let nanos = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map_or(0, |d| d.subsec_nanos());
        let mezcla = u64::from(nanos)
            ^ (u64::from(std::process::id()) << 24)
            ^ CONTADOR.fetch_add(1, Ordering::Relaxed).rotate_left(40);
        azar.copy_from_slice(&mezcla.to_be_bytes()[2..]);
    }
    azar.iter().fold(String::new(), |mut texto, b| {
        let _ = write!(texto, "{b:02x}");
        texto
    })
}

/// `metricas_respuesta(cola)`: el último valor de cada métrica (`"clave"\s*:\s*[0-9][0-9.]*`)
/// que `float()` lee.
fn metricas_respuesta(cola: &[u8]) -> HashMap<&'static str, f64> {
    let mut res = HashMap::new();
    for clave in METRICAS {
        let patron = format!("\"{clave}\"");
        let mut ultimo = None;
        let mut desde = 0;
        while let Some(pos) = cola[desde..]
            .windows(patron.len())
            .position(|v| v == patron.as_bytes())
        {
            let inicio = desde + pos;
            if let Some(numero) = numero_tras(&cola[inicio + patron.len()..]) {
                ultimo = Some(numero);
            }
            desde = inicio + 1;
        }
        if let Some(texto) = ultimo
            && let Ok(valor) = texto.parse::<f64>()
        {
            res.insert(clave, valor);
        }
    }
    res
}

/// `\s*:\s*([0-9][0-9.]*)` al principio de `resto`.
fn numero_tras(resto: &[u8]) -> Option<String> {
    let espacio = |b: &u8| matches!(b, b' ' | b'\t' | b'\n' | b'\r' | 0x0b | 0x0c);
    let resto = &resto[resto.iter().take_while(|b| espacio(b)).count()..];
    let resto = resto.strip_prefix(b":")?;
    let resto = &resto[resto.iter().take_while(|b| espacio(b)).count()..];
    if !resto.first().is_some_and(u8::is_ascii_digit) {
        return None;
    }
    let largo = resto
        .iter()
        .take_while(|b| b.is_ascii_digit() || **b == b'.')
        .count();
    String::from_utf8(resto[..largo].to_vec()).ok()
}

/// `anotar_peticion(datos)`: añade la línea, tras recortar el registro si pasa del tope.
fn anotar(ruta: &Path, datos: &Value) -> std::io::Result<()> {
    if let Some(carpeta) = ruta.parent() {
        std::fs::create_dir_all(carpeta)?;
    }
    if std::fs::metadata(ruta).is_ok_and(|m| m.len() > TOPE) {
        let mut archivo = std::fs::File::open(ruta)?;
        archivo.seek(SeekFrom::End(-CONSERVA))?;
        let mut cola = Vec::new();
        archivo.read_to_end(&mut cola)?;
        let corte = cola.iter().position(|b| *b == b'\n').map_or(0, |i| i + 1);
        let temporal = format!("{}.tmp", ruta.display());
        let mut nuevo = OpenOptions::new()
            .write(true)
            .create(true)
            .truncate(true)
            .mode(0o600)
            .open(&temporal)?;
        nuevo.write_all(&cola[corte..])?;
        std::fs::rename(&temporal, ruta)?;
    }
    let mut archivo = OpenOptions::new()
        .append(true)
        .create(true)
        .mode(0o600)
        .open(ruta)?;
    let linea = format!("{}\n", json_py::volcar(datos));
    archivo.write_all(linea.as_bytes())
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn las_metricas_son_las_ultimas_que_se_leen() {
        let cola = br#"{"usage": {"prompt_tokens": 7, "completion_tokens" : 3}} "prompt_tokens":12 "cache_n": 1.2.3 "prompt_ms": 250.5"#;
        let m = metricas_respuesta(cola);
        assert_eq!(m.get("prompt_tokens"), Some(&12.0));
        assert_eq!(m.get("completion_tokens"), Some(&3.0));
        assert_eq!(m.get("cache_n"), None);
        assert_eq!(m.get("prompt_ms"), Some(&250.5));
    }

    #[test]
    fn los_tokens_guardados_se_cuentan_una_vez_aunque_cada_motor_los_diga_a_su_manera() {
        let casos: [(&[u8], f64); 5] = [
            // Los dos dicen 4.576 guardados y 28 leídos en 49 ms: uno da en `prompt_n` el total y el otro, los leídos.
            (br#"{"timings":{"prompt_n":4604,"prompt_ms":49.5,"prompt_per_second":565.6,"cache_n":4576}}"#, 4604.0),
            (br#"{"timings":{"prompt_n":28,"prompt_ms":49.5,"prompt_per_second":565.6,"cache_n":4576}}"#, 4604.0),
            (br#"{"timings":{"prompt_n":300,"prompt_ms":100.0,"prompt_per_second":3000.0,"cache_n":0}}"#, 300.0),
            (br#"{"timings":{"prompt_n":28,"prompt_ms":49.5,"cache_n":4576}}"#, 4604.0),
            (br#"{"usage":{"prompt_tokens":4604},"timings":{"prompt_n":28,"cache_n":4576}}"#, 4604.0),
        ];
        for (cola, total) in casos {
            let leido = tokens_de_entrada(&metricas_respuesta(cola));
            assert!((leido - total).abs() < 0.5, "{leido} en vez de {total}");
        }
    }
}
