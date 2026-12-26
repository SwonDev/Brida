//! `modelos-control prometheus [estado] | prometheus archivo|http on|off` (`orden_prometheus`):
//! métricas Prometheus, desactivadas por defecto; `/metrics` solo en loopback.

use std::fs::OpenOptions;
use std::io::Write as _;
use std::os::unix::fs::OpenOptionsExt as _;
use std::path::Path;
use std::process::ExitCode;

use brida_nucleo::{RutasBrida, frases, json_py, util};
use serde_json::{Map, Value};

use super::{linea, preparar};

/// Aviso de `rutas.ajuste` cuando `gestor.json` no es un objeto (lo escribe `logging`).
const AVISO_NO_OBJETO: &str = "gestor.json no es un objeto: ignoro sus ajustes";

/// Responde `prometheus` o declina (`None`) antes de tocar nada.
pub(crate) fn ejecutar(argumentos: &[String]) -> Option<ExitCode> {
    let rutas = preparar(argumentos)?;
    if !ajustes_representables(Path::new(rutas.ajustes())) {
        return None;
    }
    let resto = argumentos.get(1..).unwrap_or_default();
    let palabras: Vec<&str> = resto.iter().map(String::as_str).collect();
    let mut salida = std::io::stdout().lock();
    let mut errores = std::io::stderr().lock();
    let respuesta = match palabras.as_slice() {
        [que @ ("archivo" | "http"), valor @ ("on" | "off")] => {
            cambiar(&rutas, que, valor)?;
            estado(&rutas, &mut errores)
        }
        [] | ["estado"] => estado(&rutas, &mut errores),
        _ => error_de_uso(),
    };
    linea(&mut salida, &frases::volcar(rutas.entorno(), respuesta));
    rutas.limpiar_scratch_aislado();
    Some(ExitCode::SUCCESS)
}

/// Si `gestor.json` se lee aquí igual que con `json.load`. Un archivo que no se puede abrir lo tratan
/// igual los dos lados (valores por defecto); uno que sí se abre pero `serde_json` no entiende puede
/// ser válido para Python (`NaN`, `Infinity`) y uno con enteros fuera de 64 bits perdería precisión al
/// reescribirlo: en esos casos responde el original.
fn ajustes_representables(ruta: &Path) -> bool {
    let Ok(bytes) = std::fs::read(ruta) else {
        return true;
    };
    let Ok(texto) = std::str::from_utf8(&bytes) else {
        return false;
    };
    serde_json::from_str::<Value>(texto).is_ok_and(|valor| json_py::fiel(&valor))
}

/// Guarda `prometheus_<que>` en `gestor.json` como `orden_prometheus`: lee con
/// `util.leer_json(…) or {}`, conserva el orden de las demás claves y escribe con un temporal fijo
/// `gestor.json.tmp` (0600 al crearlo), `indent=1` y sin salto final. `http on` enciende también
/// `archivo`, porque `/metrics` sirve el archivo que escribe el vigilante.
///
/// `None` si `gestor.json` es un valor verdadero que no es un objeto o si falla el disco: ahí el
/// original termina con su propio error y se le deja responder.
fn cambiar(rutas: &RutasBrida, que: &str, valor: &str) -> Option<()> {
    let encender = valor == "on";
    let ajustes = Path::new(rutas.ajustes());
    let mut actual = match util::leer_json(ajustes) {
        Some(Value::Object(mapa)) => mapa,
        Some(valor) if json_py::verdadero(Some(&valor)) => return None,
        _ => Map::new(),
    };
    actual.insert(format!("prometheus_{que}"), Value::Bool(encender));
    if que == "http" && encender {
        actual.insert("prometheus_archivo".to_owned(), Value::Bool(true));
    }
    let carpeta = ajustes.parent().filter(|c| !c.as_os_str().is_empty())?;
    std::fs::create_dir_all(carpeta).ok()?;
    let temporal = format!("{}.tmp", rutas.ajustes());
    let mut archivo = OpenOptions::new()
        .write(true)
        .create(true)
        .truncate(true)
        .mode(0o600)
        .open(&temporal)
        .ok()?;
    archivo
        .write_all(json_py::volcar_con_sangria(&Value::Object(actual), 1).as_bytes())
        .ok()?;
    drop(archivo);
    std::fs::rename(&temporal, ajustes).ok()
}

/// El estado de las métricas: `archivo` y `http` con la veracidad de `bool()`.
fn estado(rutas: &RutasBrida, errores: &mut dyn std::io::Write) -> Value {
    let mut leer = |clave: &str| {
        let lectura = rutas.ajuste(clave);
        if lectura.no_es_objeto {
            linea(errores, AVISO_NO_OBJETO);
        }
        Value::Bool(json_py::verdadero(lectura.valor.as_ref()))
    };
    let archivo = leer("prometheus_archivo");
    let http = leer("prometheus_http");
    let mut respuesta = Map::new();
    respuesta.insert("version_contrato".to_owned(), Value::from(1));
    respuesta.insert("error".to_owned(), Value::Null);
    respuesta.insert("archivo".to_owned(), archivo);
    respuesta.insert("http".to_owned(), http);
    respuesta.insert(
        "ruta".to_owned(),
        Value::from(rutas.estado("metricas.prom")),
    );
    respuesta.insert(
        "endpoint".to_owned(),
        Value::from("http://127.0.0.1:<puerto del gestor>/metrics (solo con http on)"),
    );
    Value::Object(respuesta)
}

/// El error de uso del contrato: código `orden` (la salida sigue siendo 0).
fn error_de_uso() -> Value {
    let mut error = Map::new();
    error.insert("codigo".to_owned(), Value::from("orden"));
    error.insert(
        "mensaje".to_owned(),
        Value::from("uso: prometheus [archivo|http on|off]"),
    );
    let mut respuesta = Map::new();
    respuesta.insert("version_contrato".to_owned(), Value::from(1));
    respuesta.insert("error".to_owned(), Value::Object(error));
    Value::Object(respuesta)
}
