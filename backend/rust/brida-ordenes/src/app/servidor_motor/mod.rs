//! `modelos-control servidor-motor …` (`servidor_motor_control.despachar`): arrancar, parar, reiniciar y ajustar los servidores de motor por instancia.
//!
//! Se responde aquí todo lo que se decide antes de mirar un servidor: la forma de la orden, la entrada de los verbos `--json-stdin`, el contrato y los campos de cada confirmación,
//! el puerto mal fijado del motor de prueba, la instancia que no existe en una prueba aislada y el registro de una instancia (`logs`). Con el motor de prueba parado, también lo
//! que solo lee: `estado`, `preparar`, `ficha`, `ajustes`, la preparación de `conmutar` y `vigilar` sin nada que relanzar ([`lectura`]), `ajustes-guardar` y `auto-guardar` sin
//! aplicar nada ([`mod@guardar`]) y las confirmaciones que no arrancan el motor ([`mod@confirmar`]). Lo que pregunta a un servidor vivo por HTTP, toma el cerrojo de la instancia,
//! lanza el motor de prueba o habla con launchd lo resuelve el original, igual que toda instancia real fuera de una prueba aislada.

mod ajustes;
mod confirmar;
mod guardar;
mod lectura;
mod puerto;

use std::process::ExitCode;

use brida_nucleo::estado::Fallo;
use brida_nucleo::logs::{MARCA_REDACCION, MAX_BYTES, MAX_LINEAS, redactable, redactar};
use brida_nucleo::{RutasBrida, json_py};
use serde_json::{Map, Value, json};

use self::lectura::Datos;
pub(super) use self::puerto::{Entero, int_py};
use self::puerto::{Puerto, puerto_simulado};
use super::logs::{cola, recortar};
use super::{arrancar, cabecera, error, responder};
use crate::py;

type Campos = Map<String, Value>;
type Respuesta = Result<Campos, Fallo>;

/// El error de uso del despachador.
const USO: &str = "servidor-motor admite estado --json, preparar <acción> <instancia> --json, \
                   confirmar --json-stdin, ficha <instancia> --json, conmutar <instancia> <versión> --json, \
                   conmutar-confirmar --json-stdin, ajustes <instancia> --json, ajustes-guardar --json-stdin, \
                   auto-guardar --json-stdin, vigilar --json y logs <instancia> --lineas N --json";
/// `ACCIONES` e `INSTANCIA_SIMULADA`.
const ACCIONES: [&str; 3] = ["arrancar", "parar", "reiniciar"];
pub(super) const SIMULADA: &str = "simulado";
/// El original lee la entrada entera, sin tope; una más grande que esto se la deja a él.
const MAX_ENTRADA: usize = 4 * 1024 * 1024;
/// Responde `servidor-motor …` o declina (`None`) antes de imprimir nada.
pub(super) fn ejecutar(argumentos: &[String]) -> Option<ExitCode> {
    let rutas = arrancar(argumentos)?;
    let argv: Vec<&str> = argumentos.iter().map(String::as_str).collect();
    responder(&rutas, despachar(&rutas, &argv))
}

/// Qué hace cada verbo con el `ValueError` de un puerto de prueba mal fijado.
#[derive(Clone, Copy)]
enum PuertoMalo {
    /// Lo responde con este código y el mensaje del error.
    Codigo(&'static str),
    /// No lo captura: sube al despachador como error interno.
    Excepcion,
}

/// `despachar(argv, stdin)`; `argv[0]` es `servidor-motor`.
fn despachar(rutas: &RutasBrida, argv: &[&str]) -> Respuesta {
    use PuertoMalo::Codigo;
    match argv.get(1..).unwrap_or_default() {
        ["estado", "--json"] => {
            let datos = instancia(rutas, None, Codigo("puerto"))?;
            datos.map_or_else(Ok, |d| lectura::estado(rutas, d))
        }
        ["preparar", accion, nombre, "--json"] => {
            if !ACCIONES.contains(accion) {
                return Ok(error(
                    "orden",
                    "acción no válida: arrancar, parar o reiniciar",
                    None,
                ));
            }
            let datos = instancia(rutas, Some(nombre), Codigo("puerto"))?;
            datos.map_or_else(Ok, |d| lectura::preparar(rutas, d, accion))
        }
        ["confirmar", "--json-stdin"] => con_entrada("confirmar", |e| confirmar(rutas, e)),
        ["ficha" | "ajustes", nombre, "--json"] => {
            let datos = instancia(rutas, Some(nombre), Codigo("estado"))?;
            datos.map_or_else(Ok, |d| lectura::ficha(rutas, d))
        }
        ["conmutar", nombre, destino, "--json"] => {
            let datos = instancia(rutas, Some(nombre), Codigo("estado"))?;
            datos.map_or_else(Ok, |d| lectura::conmutar(rutas, d, destino))
        }
        ["conmutar-confirmar", "--json-stdin"] => {
            con_entrada("conmutar", |e| confirmar_conmutar(rutas, e))
        }
        ["ajustes-guardar", "--json-stdin"] => {
            con_entrada("ajustes", |e| guardar(rutas, e, guardar::guardar_ajustes))
        }
        ["auto-guardar", "--json-stdin"] => {
            con_entrada("autoarranque", |e| guardar(rutas, e, guardar::guardar_auto))
        }
        ["vigilar", "--json"] => {
            let datos = instancia(rutas, None, Codigo("estado"))?;
            datos.map_or_else(Ok, |d| lectura::vigilar(rutas, d))
        }
        ["logs", nombre, "--lineas", numero, "--json"] => {
            // `str.isdigit()` acepta cifras que no son ASCII: esas las lee el original.
            if !numero.is_ascii() {
                return Err(Fallo::Original);
            }
            if numero.is_empty() || !numero.bytes().all(|b| b.is_ascii_digit()) {
                return Ok(error("orden", USO, None));
            }
            // Solo hay cifras: lo que no cabe en `usize` se queda en el tope, como `min()`.
            let lineas = numero
                .parse::<usize>()
                .unwrap_or(MAX_LINEAS)
                .clamp(1, MAX_LINEAS);
            logs(rutas, nombre, lineas)
        }
        _ => Ok(error("orden", USO, None)),
    }
}

/// `_leer_stdin(stdin)` y el rechazo de lo que no es un objeto, o la respuesta de `seguir`.
fn con_entrada(verbo: &str, seguir: impl FnOnce(&Campos) -> Respuesta) -> Respuesta {
    let bytes = crate::entrada::leer(MAX_ENTRADA + 1);
    if bytes.len() > MAX_ENTRADA {
        return Err(Fallo::Original);
    }
    // Un flujo de texto que no es UTF-8 depende del manejador de errores de Python: el original.
    let texto = std::str::from_utf8(bytes).map_err(|_| Fallo::Original)?;
    match json_py::cargar(if texto.is_empty() { "{}" } else { texto })? {
        Some(Value::Object(entrada)) => seguir(&entrada),
        _ => Ok(error(
            "orden",
            &format!("la entrada de {verbo} no es un objeto JSON"),
            None,
        )),
    }
}

/// El campo de la entrada si es un texto.
fn texto<'a>(entrada: &'a Campos, campo: &str) -> Option<&'a str> {
    entrada.get(campo).and_then(Value::as_str)
}

/// `confirmar(entrada)` hasta buscar la instancia.
fn confirmar(rutas: &RutasBrida, entrada: &Campos) -> Respuesta {
    if !json_py::igual_a_uno(entrada.get("version_contrato")) {
        return Ok(error(
            "contrato",
            "la confirmación no trae version_contrato: 1",
            None,
        ));
    }
    let accion = texto(entrada, "accion").is_some_and(|a| ACCIONES.contains(&a));
    match texto(entrada, "instancia") {
        Some(nombre) if accion => {
            match instancia(rutas, Some(nombre), PuertoMalo::Codigo("puerto"))? {
                Ok(datos) => confirmar::confirmar(rutas, entrada, datos),
                Err(respuesta) => Ok(respuesta),
            }
        }
        _ => Ok(error("orden", "faltan la acción o la instancia", None)),
    }
}

/// `confirmar_conmutar(entrada)` hasta buscar la instancia.
fn confirmar_conmutar(rutas: &RutasBrida, entrada: &Campos) -> Respuesta {
    if !json_py::igual_a_uno(entrada.get("version_contrato")) {
        return Ok(error(
            "contrato",
            "la confirmación no trae version_contrato: 1",
            None,
        ));
    }
    match (texto(entrada, "instancia"), texto(entrada, "destino")) {
        (Some(nombre), Some(_)) => {
            match instancia(rutas, Some(nombre), PuertoMalo::Codigo("estado"))? {
                Ok(datos) => confirmar::confirmar_conmutar(rutas, entrada, datos),
                Err(respuesta) => Ok(respuesta),
            }
        }
        _ => Ok(error(
            "orden",
            "faltan la instancia o la versión de destino",
            None,
        )),
    }
}

/// `guardar_ajustes(entrada)` y `guardar_auto(entrada)` hasta buscar la instancia (ninguno captura
/// el `ValueError` del puerto); con el motor de prueba, `seguir`.
fn guardar(
    rutas: &RutasBrida,
    entrada: &Campos,
    seguir: fn(&RutasBrida, &Campos, Datos) -> Respuesta,
) -> Respuesta {
    if !json_py::igual_a_uno(entrada.get("version_contrato")) {
        return Ok(error(
            "contrato",
            "la orden no trae version_contrato: 1",
            None,
        ));
    }
    match texto(entrada, "instancia") {
        Some(nombre) => match instancia(rutas, Some(nombre), PuertoMalo::Excepcion)? {
            Ok(datos) => seguir(rutas, entrada, datos),
            Err(respuesta) => Ok(respuesta),
        },
        None => Ok(error("orden", "falta la instancia", None)),
    }
}

/// `_instancias()` y `_datos_de(nombre)`: en una prueba aislada la única instancia es la simulada.
/// `Ok(Err(respuesta))` es el error que la orden responde ya (el puerto mal fijado o la instancia
/// desconocida); `Ok(Ok(datos))`, la instancia simulada. Fuera de una prueba aislada, el original.
fn instancia(
    rutas: &RutasBrida,
    nombre: Option<&str>,
    malo: PuertoMalo,
) -> Result<Result<Datos, Campos>, Fallo> {
    if !rutas.aislado() {
        return Err(Fallo::Original);
    }
    de_instancia(puerto_simulado(), nombre, malo)
}

/// Lo que responde [`instancia`] en una prueba aislada con este puerto.
fn de_instancia(
    puerto: Puerto,
    nombre: Option<&str>,
    malo: PuertoMalo,
) -> Result<Result<Datos, Campos>, Fallo> {
    match (puerto, nombre) {
        (Puerto::Malo(mensaje), _) => match malo {
            PuertoMalo::Codigo(codigo) => Ok(Err(error(codigo, &mensaje, None))),
            PuertoMalo::Excepcion => Err(Fallo::excepcion()),
        },
        (Puerto::Bueno { .. }, Some(nombre)) if nombre != SIMULADA => Ok(Err(error(
            "instancia",
            &format!("instancia desconocida o sin servicio: {nombre}"),
            None,
        ))),
        (Puerto::Bueno { puerto, bloque }, _) => Ok(Ok(Datos { puerto, bloque })),
        (Puerto::Deriva, _) => Err(Fallo::Original),
    }
}

/// `logs_de(nombre, lineas)`: las últimas líneas del registro de la instancia, redactadas.
fn logs(rutas: &RutasBrida, nombre: &str, lineas: usize) -> Respuesta {
    let Some(ruta) = ruta_log(rutas, nombre)? else {
        return Ok(error(
            "registro",
            &format!("«{nombre}» no tiene un registro de motor que leer"),
            None,
        ));
    };
    // `os.path.getsize` lanza `ValueError` con un NUL, y `logs_de` solo captura `OSError`.
    if ruta.contains('\0') {
        return Err(Fallo::excepcion());
    }
    let comun = [
        ("servidor", json!(nombre)),
        ("ruta", json!(ruta)),
        ("origen", json!("instancia")),
        ("lineas_solicitadas", json!(lineas)),
        ("limite_bytes", json!(MAX_BYTES)),
        (
            "redaccion",
            json!({"aplicada": true, "marca": MARCA_REDACCION}),
        ),
    ];
    let Some((tamano, datos)) = cola(&ruta) else {
        return Ok(con(
            "vacio",
            comun,
            [
                ("lineas", json!([])),
                ("lineas_devueltas", json!(0)),
                ("bytes_leidos", json!(0)),
                ("por_tamano", json!(false)),
                ("lineas_omitidas", json!(0)),
                ("truncado", json!(false)),
            ],
        ));
    };
    let por_tamano = tamano > MAX_BYTES;
    let texto = String::from_utf8_lossy(&datos);
    let mut encontradas = py::lineas(&texto);
    if por_tamano && !encontradas.is_empty() {
        // El primer trozo puede estar a medias.
        encontradas.remove(0);
    }
    let omitidas = encontradas.len().saturating_sub(lineas);
    let mut visibles = Vec::new();
    for linea in &encontradas[omitidas..] {
        let linea = recortar(linea);
        if !redactable(&linea) {
            return Err(Fallo::Original);
        }
        visibles.push(Value::from(redactar(&linea)));
    }
    let devueltas = visibles.len();
    Ok(con(
        "ok",
        comun,
        [
            ("lineas", Value::Array(visibles)),
            ("lineas_devueltas", json!(devueltas)),
            ("bytes_leidos", json!(datos.len())),
            ("por_tamano", json!(por_tamano)),
            ("lineas_omitidas", json!(omitidas)),
            ("truncado", json!(por_tamano || omitidas > 0)),
        ],
    ))
}

/// `_salida(estado, **comun, **campos)`.
fn con<const N: usize>(
    estado: &str,
    comun: [(&str, Value); 6],
    campos: [(&str, Value); N],
) -> Campos {
    let mut mapa = cabecera(estado, Value::Null);
    for (clave, valor) in comun.into_iter().chain(campos) {
        mapa.insert(clave.to_owned(), valor);
    }
    mapa
}

/// `ajustes.ruta_log(nombre)`: el del motor de prueba en una prueba aislada, o el campo `log` de la
/// instancia en el registro si es un texto que acaba en `.log`. Lo que no se lee vale `None`.
fn ruta_log(rutas: &RutasBrida, nombre: &str) -> Result<Option<String>, Fallo> {
    if nombre == SIMULADA {
        return Ok(rutas
            .aislado()
            .then(|| rutas.estado("servidor-simulado.log")));
    }
    let Ok(bytes) = std::fs::read(rutas.instancias()) else {
        return Ok(None);
    };
    let Ok(texto) = std::str::from_utf8(&bytes) else {
        return Ok(None);
    };
    log_del_registro(texto, nombre)
}

/// El campo `log` de la instancia en el texto del registro de instancias.
fn log_del_registro(texto: &str, nombre: &str) -> Result<Option<String>, Fallo> {
    // `registro.get(nombre) or {}` y `.get("log")`: lo que no es un objeto lanza `AttributeError`.
    let Some(Value::Object(registro)) = json_py::cargar(texto)? else {
        return Ok(None);
    };
    let Some(Value::Object(datos)) = registro.get(nombre) else {
        return Ok(None);
    };
    Ok(match datos.get("log") {
        Some(Value::String(ruta)) if es_log(ruta) => Some(ruta.clone()),
        _ => None,
    })
}

/// `ruta.endswith(".log")`, que distingue mayúsculas y vale también para `.log` a secas.
#[expect(
    clippy::case_sensitive_file_extension_comparisons,
    reason = "`str.endswith` del original distingue mayúsculas: `X.LOG` no es un registro"
)]
fn es_log(ruta: &str) -> bool {
    ruta.ends_with(".log")
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn solo_la_instancia_simulada_con_un_puerto_bueno_pasa() {
        let codigo = |r: Result<Result<Datos, Campos>, Fallo>| match r {
            Ok(Ok(d)) => format!("datos {} {:?}", d.puerto, d.bloque),
            Ok(Err(m)) => format!("{}: {}", m["error"]["codigo"], m["error"]["mensaje"]),
            Err(Fallo::Original) => "original".to_owned(),
            Err(Fallo::Excepcion) => "excepción".to_owned(),
            Err(_) => "otro".to_owned(),
        };
        let puerto = PuertoMalo::Codigo("puerto");
        let bueno = || Puerto::Bueno {
            puerto: 8899,
            bloque: (8890, 8900),
        };
        assert_eq!(
            codigo(de_instancia(bueno(), Some("simulado"), puerto)),
            "datos 8899 (8890, 8900)"
        );
        assert_eq!(
            codigo(de_instancia(bueno(), None, puerto)),
            "datos 8899 (8890, 8900)"
        );
        assert_eq!(
            codigo(de_instancia(bueno(), Some("simulado "), puerto)),
            r#""instancia": "instancia desconocida o sin servicio: simulado ""#
        );
        assert_eq!(
            codigo(de_instancia(Puerto::Deriva, Some("otra"), puerto)),
            "original"
        );
        assert_eq!(
            codigo(de_instancia(
                Puerto::Malo("m".to_owned()),
                Some("simulado"),
                puerto
            )),
            r#""puerto": "m""#
        );
        assert_eq!(
            codigo(de_instancia(
                Puerto::Malo("m".to_owned()),
                None,
                PuertoMalo::Excepcion
            )),
            "excepción"
        );
    }

    #[test]
    fn el_log_del_registro_es_el_de_la_instancia() {
        let log = |texto: &str| log_del_registro(texto, "omp").ok().flatten();
        assert_eq!(
            log(r#"{"omp": {"log": "/a/omp.log"}}"#).as_deref(),
            Some("/a/omp.log")
        );
        assert_eq!(log(r#"{"omp": {"log": ".log"}}"#).as_deref(), Some(".log"));
        assert_eq!(log(r#"{"omp": {"log": "/a/omp.LOG"}}"#), None);
        assert_eq!(log(r#"{"omp": {"log": "/a/omp.txt"}}"#), None);
        assert_eq!(log(r#"{"omp": {"log": 5}}"#), None);
        assert_eq!(log(r#"{"omp": "x"}"#), None);
        assert_eq!(log(r#"{"omp": {}}"#), None);
        assert_eq!(log(r#"{"otro": {"log": "/a/x.log"}}"#), None);
        assert_eq!(log("[1]"), None);
        assert_eq!(log("{roto"), None);
        assert!(matches!(
            log_del_registro(r#"{"omp": {"log": NaN}}"#, "omp"),
            Err(Fallo::Original)
        ));
    }
}
