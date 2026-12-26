//! `modelos-control motores-integrados --json | automatica si|no --json`, errores de uso y los
//! rechazos de `activar` y `retirar` (`gestor_modelos/motores_integrados.py`).

use std::path::Path;
use std::process::ExitCode;
use std::sync::OnceLock;

use brida_nucleo::estado::Fallo;
use brida_nucleo::motores::{ARCHIVO_INTEGRADOS, leer_motores_integrados, ruta_instalados};
use brida_nucleo::{Cerrojo, RutasBrida, frases, json_py, util};
use regex::Regex;
use serde_json::{Map, Value};

use crate::modelos_control::{linea, preparar};
use crate::motores::ocultar_credenciales;

const VERSION_CONTRATO: i64 = 1;
const MENSAJE_USO: &str = "motores-integrados --json | activar <id> --json-stdin | \
    retirar <id> --json | automatica si|no --json | red <id> loopback|lan --json";

fn re_id_motor() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| match Regex::new(r"\A[a-z0-9][a-z0-9-]{0,63}\z") {
        Ok(re) => re,
        // INFALLIBLE: patrón literal verificado por pruebas.
        Err(error) => panic!("regex inválida en re_id_motor: {error}"),
    })
}

/// Responde las subórdenes de `motores-integrados` o declina (`None`) antes de tocar nada.
pub(crate) fn ejecutar(argumentos: &[String]) -> Option<ExitCode> {
    let rutas = preparar(argumentos)?;
    // Si existe una transacción de firmas pendiente, `_arrancar_backend()` debe reconciliarla en Python.
    if std::fs::symlink_metadata(rutas.transaccion_firmas_pendiente()).is_ok() {
        return None;
    }
    let resto: Vec<&str> = argumentos
        .get(1..)
        .unwrap_or_default()
        .iter()
        .map(String::as_str)
        .collect();
    if resto.last().copied() == Some("--json-stdin") {
        // `_leer_json_limitado(stdin)` antes de mirar la forma; después, `activar` o el uso.
        let respuesta = match crate::app::entrada_objeto(MAX_ENTRADA) {
            Ok(datos) => match resto.as_slice() {
                ["activar", ident, "--json-stdin"] => activar(&rutas, ident, &datos),
                _ => Ok(error_contrato("motores_integrados", MENSAJE_USO)),
            },
            Err(respuesta) => respuesta,
        };
        return crate::app::responder(&rutas, respuesta);
    }
    if let ["retirar", ident, "--json"] = resto.as_slice() {
        return crate::app::responder(&rutas, retirar(&rutas, ident));
    }
    let mut salida_stdout = std::io::stdout().lock();
    let mut salida_stderr = std::io::stderr().lock();
    let respuesta = match resto.as_slice() {
        ["--json"] => contrato(&rutas, &mut salida_stderr),
        ["automatica", valor @ ("si" | "no"), "--json"] => {
            cambiar_automatica(&rutas, valor)?;
            contrato(&rutas, &mut salida_stderr)
        }
        ["red", _, _, "--json"] => return None,
        _ => error_contrato("motores_integrados", MENSAJE_USO),
    };
    let es_ok = respuesta.get("error").is_none_or(Value::is_null);
    let texto = ocultar_credenciales(&frases::volcar(rutas.entorno(), Value::Object(respuesta)));
    linea(&mut salida_stdout, &texto);
    rutas.limpiar_scratch_aislado();
    Some(if es_ok {
        ExitCode::SUCCESS
    } else {
        ExitCode::from(1)
    })
}

/// `MAX_ENTRADA_B7`, el tope de `_leer_json_limitado`.
const MAX_ENTRADA: usize = 32 * 1024;

/// `activar(ident, datos)` hasta verificar la firma: los rechazos de la ficha y de la confirmación.
/// Una confirmación que casa pasa por `firmas.verificar` y lanza la integración: el original.
fn activar(
    rutas: &RutasBrida,
    ident: &str,
    datos: &Map<String, Value>,
) -> Result<Map<String, Value>, Fallo> {
    let fichas = fichas_integradas(rutas)?;
    veredicto_activar(fichas.get(ident).and_then(Value::as_object), datos)
}

/// Lo que responde `activar` con esta ficha y esta entrada.
fn veredicto_activar(
    ficha: Option<&Map<String, Value>>,
    datos: &Map<String, Value>,
) -> Result<Map<String, Value>, Fallo> {
    let campo = |clave: &str| ficha.and_then(|f| f.get(clave));
    let esperada = campo("huella");
    if campo("estado").and_then(Value::as_str) != Some("propuesto") || !json_py::verdadero(esperada)
    {
        return Ok(error_contrato(
            "motores_integrados",
            "ese motor no está esperando confirmación",
        ));
    }
    let conf = datos.get("confirmacion").and_then(Value::as_object);
    let confirmado = conf.and_then(|c| c.get("confirmado")) == Some(&Value::Bool(true));
    // `conf.get("huella") != esperada`: solo una huella de texto se compara aquí como en Python.
    let Some(Value::String(esperada)) = esperada else {
        return Err(Fallo::Original);
    };
    let casa =
        conf.and_then(|c| c.get("huella")).and_then(Value::as_str) == Some(esperada.as_str());
    if !confirmado || !casa {
        return Ok(error_contrato(
            "motores_integrados",
            "la confirmación no corresponde a lo que se propuso; revísalo de nuevo",
        ));
    }
    Err(Fallo::Original)
}

/// `retirar` bajo `_turno()`: el turno ocupado y el motor que no se integró. Lo demás (procesos en uso,
/// modelos enlazados y borrado de la instalación) lo hace el original, que vuelve a tomar el turno.
fn retirar(rutas: &RutasBrida, ident: &str) -> Result<Map<String, Value>, Fallo> {
    let archivo = rutas.estado(ARCHIVO_INTEGRADOS);
    // `os.makedirs(dirname(ARCHIVO), exist_ok=True)` y `open(ARCHIVO + ".turno", "a")`, con sus modos.
    if let Some(carpeta) = Path::new(&archivo).parent() {
        std::fs::create_dir_all(carpeta).map_err(|_| Fallo::excepcion())?;
    }
    let turno = std::fs::OpenOptions::new()
        .append(true)
        .create(true)
        .open(format!("{archivo}.turno"))
        .map_err(|_| Fallo::excepcion())?;
    if turno.try_lock().is_err() {
        return Ok(error_contrato(
            "motores_integrados",
            "hay una integración en marcha; inténtalo en unos minutos",
        ));
    }
    if !integrado(&fichas_integradas(rutas)?, ident) {
        return Ok(error_contrato(
            "motores_integrados",
            "ese motor no se integró automáticamente",
        ));
    }
    // El descriptor se cierra aquí y suelta el turno antes de que el original lo pida.
    drop(turno);
    Err(Fallo::Original)
}

/// `if not ficha` de `motores_genericos.retirar`: la ficha existe y no está vacía.
fn integrado(fichas: &Map<String, Value>, ident: &str) -> bool {
    fichas
        .get(ident)
        .and_then(Value::as_object)
        .is_some_and(|f| !f.is_empty())
}

/// Las fichas de `motores_genericos.leer()`: lo que no se lee o no es un objeto vale `{}`. Lo que solo
/// lee Python, el original.
fn fichas_integradas(rutas: &RutasBrida) -> Result<Map<String, Value>, Fallo> {
    let Ok(bytes) = std::fs::read(rutas.estado(ARCHIVO_INTEGRADOS)) else {
        return Ok(Map::new());
    };
    let Ok(texto) = std::str::from_utf8(&bytes) else {
        return Ok(Map::new());
    };
    let Some(Value::Object(datos)) = json_py::cargar(texto)? else {
        return Ok(Map::new());
    };
    match datos.get("motores") {
        Some(Value::Object(fichas)) => Ok(fichas.clone()),
        _ => Ok(Map::new()),
    }
}

fn error_contrato(codigo: &str, mensaje: &str) -> Map<String, Value> {
    let mut err = Map::new();
    err.insert("codigo".to_owned(), Value::from(codigo));
    err.insert("mensaje".to_owned(), Value::from(mensaje));
    let mut res = Map::new();
    res.insert("version_contrato".to_owned(), Value::from(VERSION_CONTRATO));
    res.insert("estado".to_owned(), Value::from("error"));
    res.insert("error".to_owned(), Value::Object(err));
    res
}

fn cambiar_automatica(rutas: &RutasBrida, valor: &str) -> Option<()> {
    let archivo = rutas.estado(ARCHIVO_INTEGRADOS);
    let ruta_lock = format!("{archivo}.lock");
    let _cerrojo = Cerrojo::tomar(Path::new(&ruta_lock)).ok()?;
    let estado = leer_motores_integrados(rutas);
    let mut datos = Map::new();
    datos.insert("automatica".to_owned(), Value::Bool(valor == "si"));
    datos.insert("motores".to_owned(), Value::Object(estado.motores));
    util::guardar_json(Path::new(&archivo), &Value::Object(datos), None).ok()
}

fn confirmado(ficha: &Map<String, Value>) -> bool {
    let autorizado = ficha.get("autorizado");
    json_py::verdadero(autorizado) && autorizado == ficha.get("huella")
}

/// Equivale a `ajustes_motores.red_motor(ident)` (solo lectura bajo cerrojo de ajustes).
fn red_motor(
    rutas: &RutasBrida,
    ident: &str,
    errores: &mut dyn std::io::Write,
) -> Result<&'static str, &'static str> {
    if !re_id_motor().is_match(ident) {
        return Err("el identificador del motor no es válido");
    }
    let ruta = rutas.estado("ajustes-motores.json");
    let ruta_lock = format!("{ruta}.lock");
    let _cerrojo = Cerrojo::tomar(Path::new(&ruta_lock));
    let texto = match std::fs::read_to_string(&ruta) {
        Ok(t) => t,
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok("loopback"),
        Err(e) => {
            linea(
                errores,
                &format!(
                    "ajustes de red del motor no aplicados: no se pudo leer el estado de ajustes: {e}; se usa loopback"
                ),
            );
            return Ok("loopback");
        }
    };
    let Ok(valor) = serde_json::from_str::<Value>(&texto) else {
        linea(
            errores,
            "ajustes de red del motor no aplicados: el estado de ajustes no es JSON válido; se usa loopback",
        );
        return Ok("loopback");
    };
    let Some(mapa) = valor.as_object() else {
        linea(
            errores,
            "ajustes de red del motor no aplicados: el estado de ajustes no es un objeto; se usa loopback",
        );
        return Ok("loopback");
    };
    let red = mapa
        .get("motores")
        .and_then(Value::as_object)
        .and_then(|m| m.get(ident))
        .and_then(Value::as_object)
        .and_then(|e| e.get("red"))
        .and_then(Value::as_str);
    Ok(match red {
        Some("lan") => "lan",
        _ => "loopback",
    })
}

fn campo_anidado(f: &Map<String, Value>, objeto: &str, campo: &str) -> Value {
    f.get(objeto)
        .and_then(Value::as_object)
        .and_then(|p| p.get(campo))
        .cloned()
        .unwrap_or(Value::Null)
}

fn sha256_integrado(
    actual: Option<&Map<String, Value>>,
    verificacion: Option<&Map<String, Value>>,
) -> Value {
    if verificacion.is_none_or(Map::is_empty) {
        return Value::Null;
    }
    actual
        .and_then(|a| a.get("sha256"))
        .filter(|v| json_py::verdadero(Some(v)))
        .or_else(|| {
            verificacion
                .and_then(|v| v.get("sha256"))
                .filter(|v| json_py::verdadero(Some(v)))
        })
        .cloned()
        .unwrap_or(Value::Null)
}

fn fila_integrado(
    ident: &str,
    f: &Map<String, Value>,
    instalados: &Map<String, Value>,
    red: &str,
) -> Value {
    let d = f.get("descriptor").and_then(Value::as_object);
    let situacion = f.get("estado").cloned().unwrap_or(Value::Null);
    let situacion_str = situacion.as_str().unwrap_or("").to_owned();
    let actual = instalados.get(ident).and_then(Value::as_object);
    let revertido = actual.is_some_and(|a| json_py::verdadero(a.get("revertido_desde")));
    let verificacion = (!revertido)
        .then(|| f.get("verificacion").and_then(Value::as_object))
        .flatten();
    let por_confirmar =
        situacion_str == "propuesto" && json_py::verdadero(f.get("huella")) && !confirmado(f);
    let nombre = d
        .and_then(|o| o.get("nombre"))
        .filter(|v| json_py::verdadero(Some(v)))
        .cloned()
        .unwrap_or_else(|| {
            let base = f
                .get("repo")
                .and_then(Value::as_str)
                .filter(|s| !s.is_empty())
                .unwrap_or(ident);
            Value::from(base.rsplit('/').next().unwrap_or(base))
        });
    let version = actual
        .and_then(|a| a.get("version"))
        .filter(|v| json_py::verdadero(Some(v)))
        .or_else(|| f.get("version"))
        .cloned()
        .unwrap_or(Value::Null);
    let confirmacion = if por_confirmar {
        let mut c = Map::new();
        c.insert("requerida".to_owned(), Value::Bool(true));
        c.insert(
            "huella".to_owned(),
            f.get("huella").cloned().unwrap_or(Value::Null),
        );
        Value::Object(c)
    } else {
        Value::Null
    };
    let mut fila = Map::new();
    fila.insert("id".to_owned(), Value::from(ident));
    fila.insert("nombre".to_owned(), nombre);
    fila.insert(
        "repo".to_owned(),
        f.get("repo").cloned().unwrap_or(Value::Null),
    );
    fila.insert("enlace".to_owned(), campo_anidado(f, "procedencia", "url"));
    fila.insert("estado".to_owned(), situacion);
    fila.insert(
        "causa".to_owned(),
        f.get("causa").cloned().unwrap_or(Value::Null),
    );
    fila.insert("version".to_owned(), version);
    fila.insert(
        "licencia".to_owned(),
        campo_anidado(f, "procedencia", "licencia"),
    );
    fila.insert(
        "verificacion".to_owned(),
        verificacion
            .and_then(|v| v.get("tipo"))
            .cloned()
            .unwrap_or(Value::Null),
    );
    fila.insert("sha256".to_owned(), sha256_integrado(actual, verificacion));
    fila.insert("prueba".to_owned(), campo_anidado(f, "prueba", "detalle"));
    fila.insert("red".to_owned(), Value::from(red));
    fila.insert("confirmacion".to_owned(), confirmacion);
    fila.insert(
        "retirable".to_owned(),
        Value::Bool(matches!(
            situacion_str.as_str(),
            "integrado" | "propuesto" | "cuarentena"
        )),
    );
    Value::Object(fila)
}

fn contrato(rutas: &RutasBrida, errores: &mut dyn std::io::Write) -> Map<String, Value> {
    let estado = leer_motores_integrados(rutas);
    let instalados = match util::leer_json(Path::new(&ruta_instalados(rutas))) {
        Some(Value::Object(m)) => m,
        _ => Map::new(),
    };
    let mut claves: Vec<&String> = estado.motores.keys().collect();
    claves.sort();
    let mut filas = Vec::with_capacity(claves.len());
    for ident in claves {
        let Some(f) = estado.motores.get(ident).and_then(Value::as_object) else {
            continue;
        };
        let red = match red_motor(rutas, ident, errores) {
            Ok(r) => r,
            Err(msg) => return error_contrato("ajustes_motores", msg),
        };
        filas.push(fila_integrado(ident, f, &instalados, red));
    }
    let mut salida = Map::new();
    salida.insert("version_contrato".to_owned(), Value::from(VERSION_CONTRATO));
    salida.insert("estado".to_owned(), Value::from("ok"));
    salida.insert("error".to_owned(), Value::Null);
    salida.insert("automatica".to_owned(), Value::Bool(estado.automatica));
    salida.insert("motores".to_owned(), Value::Array(filas));
    salida
}

#[cfg(test)]
mod pruebas {
    use super::*;
    use serde_json::json;

    fn mapa(valor: Value) -> Map<String, Value> {
        match valor {
            Value::Object(m) => m,
            _ => Map::new(),
        }
    }

    fn veredicto(ficha: Value, datos: Value) -> String {
        let ficha = mapa(ficha);
        match veredicto_activar(Some(&ficha), &mapa(datos)) {
            Ok(m) => m["error"]["mensaje"]
                .as_str()
                .unwrap_or_default()
                .to_owned(),
            Err(Fallo::Original) => "original".to_owned(),
            Err(_) => "otro".to_owned(),
        }
    }

    #[test]
    fn activar_solo_deriva_la_confirmacion_que_casa() {
        let propuesto = json!({"estado": "propuesto", "huella": "h"});
        let bien = json!({"confirmacion": {"confirmado": true, "huella": "h"}});
        assert_eq!(veredicto(propuesto.clone(), bien.clone()), "original");
        let otra = "la confirmación no corresponde a lo que se propuso; revísalo de nuevo";
        for datos in [
            json!({"confirmacion": {"confirmado": 1, "huella": "h"}}),
            json!({"confirmacion": {"confirmado": true, "huella": "g"}}),
            json!({"confirmacion": {"confirmado": true}}),
            json!({"confirmacion": {"huella": "h"}}),
            json!({"confirmacion": "h"}),
            json!({}),
        ] {
            assert_eq!(veredicto(propuesto.clone(), datos), otra);
        }
        let espera = "ese motor no está esperando confirmación";
        assert_eq!(
            veredicto(json!({"estado": "propuesto", "huella": ""}), bien.clone()),
            espera
        );
        assert_eq!(
            veredicto(json!({"estado": "integrado", "huella": "h"}), bien.clone()),
            espera
        );
        assert_eq!(veredicto(json!({}), bien.clone()), espera);
        assert_eq!(
            veredicto(json!({"estado": "propuesto", "huella": 5}), bien),
            "original"
        );
        assert!(veredicto_activar(None, &Map::new()).is_ok());
    }

    #[test]
    fn retirar_exige_una_ficha_con_algo() {
        let fichas = mapa(json!({"a": {"estado": "integrado"}, "vacia": {}}));
        assert!(integrado(&fichas, "a"));
        assert!(!integrado(&fichas, "vacia"));
        assert!(!integrado(&fichas, "nada"));
    }
}
