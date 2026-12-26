//! Órdenes del contrato de la App (`modelos-control <familia> …`, `gestor_modelos/app_api.py`).
//!
//! Cada familia responde como el despachador de `app_api`: un objeto JSON con `version_contrato`,
//! `estado` y `error`, saneado de credenciales, y código 0 si `error` es nulo o 1 si no. Una
//! excepción del original es su error genérico `orden`; lo que solo el original resuelve igual (un
//! JSON que `serde_json` no lee, la reconciliación de firmas pendiente) se le deriva, también
//! después de haber leído la entrada ([`crate::entrada`]).

mod almacenamiento;
mod artefactos;
mod benchmark;
mod buscar_semantico;
mod calibrar;
mod capacidad;
mod comfyui;
mod describir_imagen;
mod documentos;
pub(crate) mod estado_app;
mod facetas;
mod gguf_locales;

pub(crate) use facetas::de_prueba as facetas_de_prueba;
mod grafo;
mod imagenes_similares;
mod logs;
mod magnitude;
mod manifiesto;
mod mejora_prompt;
mod motor_instalar;
mod motores_descubrir;
mod perfiles;
mod playground;
mod prever;
mod primera_ejecucion;
mod recursos;
mod recursos_locales;
pub(crate) mod reserva_chats;
mod servicios;
mod servidor_motor;
mod sistema;
mod sondas;
mod sondear;

use std::process::ExitCode;

use brida_nucleo::estado::Fallo;
use brida_nucleo::{RutasBrida, errores_internos, frases, json_py};
use serde_json::{Map, Value};

use crate::FilaDerivable;
use crate::modelos_control::{linea, preparar};
use crate::motores::ocultar_credenciales;

/// `procesos.memoria_disponible()["disponible_gib"]`: libres, inactivas, especulativas y
/// purgables de `vm_stat` (por el PATH, como el original), en GiB con un decimal. `None` si no
/// se puede medir; [`Fallo::Original`] si el original lanzaría al decodificar la salida.
pub(crate) fn memoria_disponible_gib() -> Result<Option<f64>, Fallo> {
    match recursos::memoria_generar::memoria_disponible() {
        Ok(recursos::memoria_generar::VmStat::Medida(valor)) => Ok(valor),
        Ok(recursos::memoria_generar::VmStat::Lanza) | Err(_) => Err(Fallo::Original),
    }
}

/// `eleccion_generacion.RE_ENTRADA`: el id de algo generado o añadido en el Estudio, no una ruta.
fn es_id_de_generacion(texto: &str) -> bool {
    (6..=64).contains(&texto.len()) && texto.chars().all(|c| c.is_ascii_alphanumeric() || c == '-')
}

/// Filas de las familias.
pub(crate) const FILAS: &[FilaDerivable] = &[
    ("modelos-control", Some("perfiles"), perfiles::ejecutar),
    ("modelos-control", Some("logs"), logs::ejecutar),
    (
        "modelos-control",
        Some("catalogo-recomendados"),
        magnitude::ejecutar,
    ),
    (
        "modelos-control",
        Some("magnitude-preflight"),
        magnitude::ejecutar,
    ),
    (
        "modelos-control",
        Some("inventario-manifiesto"),
        manifiesto::ejecutar,
    ),
    ("modelos-control", Some("grafo"), grafo::ejecutar),
    ("modelos-control", Some("artefactos"), artefactos::ejecutar),
    ("modelos-control", Some("documentos"), documentos::ejecutar),
    (
        "modelos-control",
        Some("imagenes-similares"),
        imagenes_similares::ejecutar,
    ),
    (
        "modelos-control",
        Some("buscar-semantico"),
        buscar_semantico::ejecutar,
    ),
    (
        "modelos-control",
        Some("mejora-prompt"),
        mejora_prompt::ejecutar,
    ),
    (
        "modelos-control",
        Some("describir-imagen"),
        describir_imagen::ejecutar,
    ),
    (
        "modelos-control",
        Some("servidor-motor"),
        servidor_motor::ejecutar,
    ),
    (
        "modelos-control",
        Some("motores-descubrir"),
        motores_descubrir::ejecutar,
    ),
    (
        "modelos-control",
        Some("motor-instalar"),
        motor_instalar::ejecutar,
    ),
    (
        "modelos-control",
        Some("comfyui-lista-curada"),
        comfyui::ejecutar,
    ),
    (
        "modelos-control",
        Some("comfyui-guardar-plantilla"),
        comfyui::ejecutar,
    ),
    ("modelos-control", Some("voz-servicio"), servicios::ejecutar),
    (
        "modelos-control",
        Some("haru-servicio"),
        servicios::ejecutar,
    ),
    ("modelos-control", Some("vlm-servicio"), servicios::ejecutar),
    (
        "modelos-control",
        Some("benchmark-multimedia"),
        benchmark::ejecutar,
    ),
    (
        "modelos-control",
        Some("benchmark-historial"),
        benchmark::ejecutar,
    ),
    (
        "modelos-control",
        Some("modelo-probar"),
        benchmark::ejecutar,
    ),
    ("modelos-control", Some("prever-memoria"), prever::ejecutar),
    ("modelos-control", Some("playground"), playground::ejecutar),
    ("modelos-control", Some("sondear"), sondear::ejecutar),
    ("modelos-control", Some("memoria"), calibrar::ejecutar),
    ("modelos-control", Some("estado-app"), estado_app::ejecutar),
    (
        "modelos-control",
        Some("generar-recursos"),
        recursos::ejecutar,
    ),
    ("modelos-control", Some("capacidad"), capacidad::ejecutar),
    (
        "modelos-control",
        Some("primera-ejecucion"),
        primera_ejecucion::ejecutar,
    ),
    ("modelos-control", Some("sistema"), sistema::ejecutar),
    ("modelos-control", Some("cuentas"), sistema::heredada),
    ("modelos-control", Some("motores"), sistema::motores_directo),
    (
        "modelos-control",
        Some("harnesses"),
        sistema::harnesses_directo,
    ),
    (
        "modelos-control",
        Some("actividad"),
        sistema::actividad_directa,
    ),
    (
        "modelos-control",
        Some("almacenamiento"),
        almacenamiento::ejecutar,
    ),
    (
        "modelos-control",
        Some("gguf-locales"),
        gguf_locales::ejecutar,
    ),
];

/// Versión del contrato de las respuestas.
const VERSION: i64 = 1;
/// Tope de la entrada por defecto del contrato (`MAX_ENTRADA_B7`).
const MAX_ENTRADA_B7: usize = 32 * 1024;

/// Lo común a todas las familias: la línea pasa `revisar`, las rutas se resuelven y no hay una
/// transacción de firmas que `_arrancar_backend()` deba reconciliar antes.
fn arrancar(argumentos: &[String]) -> Option<RutasBrida> {
    let rutas = preparar(argumentos)?;
    if std::fs::symlink_metadata(rutas.transaccion_firmas_pendiente()).is_ok() {
        return None;
    }
    Some(rutas)
}

/// Una respuesta del contrato: el objeto ya completo, o una excepción del original.
pub(crate) type Respuesta = Result<Map<String, Value>, Fallo>;

/// Lecturas sin efectos: ante un dato que esta versión no sabe leer las repite el original, que
/// salta la ficha mala y sigue con las demás o, si no puede, apunta el tipo y la línea. Lo que
/// cambia algo no se repite: podría hacerlo dos veces.
fn es_lectura(orden: &str, suborden: &str) -> bool {
    match orden {
        "estado-app"
        | "motores"
        | "harnesses"
        | "actividad"
        | "sistema"
        | "almacenamiento"
        | "gguf-locales"
        | "capacidad"
        | "prever-memoria"
        | "generar-recursos"
        | "logs"
        | "catalogo-recomendados"
        | "inventario-manifiesto"
        | "grafo"
        | "imagenes-similares"
        | "buscar-semantico"
        | "motores-descubrir"
        | "comfyui-lista-curada" => true,
        "benchmark-multimedia" => suborden == "--json",
        "artefactos" => matches!(suborden, "estado" | "consultar"),
        "documentos" => matches!(suborden, "listar" | "estado" | "consultar"),
        "servidor-motor" => matches!(suborden, "estado" | "ficha" | "logs"),
        "perfiles" => matches!(suborden, "--json" | "parametros"),
        "voz-servicio" => matches!(suborden, "estado" | "opciones"),
        "haru-servicio" | "vlm-servicio" | "motor-instalar" => suborden == "estado",
        "primera-ejecucion" => suborden == "detectar",
        _ => false,
    }
}

/// Imprime la respuesta y devuelve el código, o `None` si la responde el original.
pub(crate) fn responder(rutas: &RutasBrida, respuesta: Respuesta) -> Option<ExitCode> {
    let respuesta = match respuesta {
        Ok(r) => r,
        Err(Fallo::Excepcion) => {
            // `brida <ejecutable> <orden> <suborden> …`.
            let mut argv = std::env::args().skip(2);
            let (orden, suborden) = (argv.next(), argv.next());
            let orden = orden.unwrap_or_default();
            if es_lectura(&orden, suborden.as_deref().unwrap_or_default()) {
                return None;
            }
            errores_internos::anotar(rutas, &orden);
            error_interno()
        }
        Err(_) => return None,
    };
    let es_ok = respuesta.get("error").is_none_or(Value::is_null);
    let texto = ocultar_credenciales(&frases::volcar(rutas.entorno(), Value::Object(respuesta)));
    linea(&mut std::io::stdout().lock(), &texto);
    rutas.limpiar_scratch_aislado();
    Some(if es_ok {
        ExitCode::SUCCESS
    } else {
        ExitCode::from(1)
    })
}

/// `{"version_contrato": 1, "estado": "ok", "error": None, …campos}`.
fn ok(campos: impl IntoIterator<Item = (&'static str, Value)>) -> Map<String, Value> {
    let mut m = cabecera("ok", Value::Null);
    for (k, v) in campos {
        m.insert(k.to_owned(), v);
    }
    m
}

fn cabecera(estado: &str, error: Value) -> Map<String, Value> {
    let mut m = Map::new();
    m.insert("version_contrato".to_owned(), Value::from(VERSION));
    m.insert("estado".to_owned(), Value::from(estado));
    m.insert("error".to_owned(), error);
    m
}

/// `{"version_contrato": 1, "estado": "error", "error": {"codigo", "mensaje"[, "campo"]}}`.
fn error(codigo: &str, mensaje: &str, campo: Option<&str>) -> Map<String, Value> {
    let mut e = Map::new();
    e.insert("codigo".to_owned(), Value::from(codigo));
    e.insert("mensaje".to_owned(), Value::from(mensaje));
    if let Some(campo) = campo {
        e.insert("campo".to_owned(), Value::from(campo));
    }
    cabecera("error", Value::Object(e))
}

/// El error genérico con que el despachador responde cualquier excepción.
fn error_interno() -> Map<String, Value> {
    error("orden", "error interno de preparación", None)
}

/// `os.path.commonpath((a, b))` de dos rutas absolutas.
fn commonpath(a: &str, b: &str) -> String {
    let partes = |r: &'_ str| -> Vec<String> {
        r.split('/')
            .filter(|p| !p.is_empty() && *p != ".")
            .map(str::to_owned)
            .collect()
    };
    let (pa, pb) = (partes(a), partes(b));
    let iguales: Vec<String> = pa
        .iter()
        .zip(&pb)
        .take_while(|(x, y)| x == y)
        .map(|(x, _)| x.clone())
        .collect();
    format!("/{}", iguales.join("/"))
}

/// `_leer_json_limitado(stdin, limite)`: el objeto JSON de la entrada. `Err` lleva la respuesta
/// (entrada demasiado grande o la excepción de una entrada que no es un objeto) o la derivación.
pub(crate) fn entrada_objeto(limite: usize) -> Result<Map<String, Value>, Respuesta> {
    let Ok(texto) = crate::entrada::texto_limitado(limite) else {
        return Err(Err(Fallo::Original));
    };
    let Some(texto) = texto else {
        let mensaje = format!("entrada demasiado grande (máximo {limite} bytes)");
        return Err(Ok(error("entrada", &mensaje, None)));
    };
    match serde_json::from_str::<Value>(texto) {
        Ok(Value::Object(datos)) => Ok(datos),
        Ok(_) => Err(Err(Fallo::excepcion())),
        Err(_) => Err(Err(Fallo::Original)),
    }
}

/// El objeto leído, o la respuesta que lo rechaza.
type EntradaDeFamilia = Result<Map<String, Value>, Map<String, Value>>;

/// `_leer_json_limitado(stdin, limite=…)` bajo el `except ValueError` de un despachador de familia
/// (`artefactos`, `documentos`): el objeto, o la respuesta de una entrada demasiado grande o que no
/// es un objeto. El texto de un JSON roto es el de Python: lo da el original.
fn entrada_de_familia(limite: usize) -> Result<EntradaDeFamilia, Fallo> {
    let Some(texto) = crate::entrada::texto_limitado(limite).map_err(|()| Fallo::Original)? else {
        return Ok(Err(error("entrada", "entrada demasiado grande", None)));
    };
    match json_py::cargar(texto)? {
        Some(Value::Object(datos)) => Ok(Ok(datos)),
        Some(_) => Ok(Err(error(
            "entrada",
            "la entrada debe ser un objeto JSON",
            None,
        ))),
        None => Err(Fallo::Original),
    }
}
