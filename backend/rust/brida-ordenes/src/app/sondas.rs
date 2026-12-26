//! Lo común a las sondas de la App (`gestor_modelos/sondas.py`): la lectura y la validación de la
//! entrada, el backend que ya sirve un modelo en este Mac, si alguien lo está usando y la
//! traducción del razonamiento.

use std::process::Command;
use std::sync::LazyLock;
use std::time::Duration;

use brida_nucleo::estado::Fallo;
use brida_nucleo::motores::catalogo::orden_propia;
use brida_nucleo::{RutasBrida, json_py};
use regex::Regex;
use serde_json::{Map, Value};

use super::{Respuesta, error};
use crate::harness::proceso::corre;
use crate::modelos_control::servidores::{self, pedir_json};

/// Tope de la entrada, en caracteres (`sondas.MAX_ENTRADA`).
const MAX_ENTRADA: usize = 256 * 1024;

/// `sondas.RE_ID`, entero.
static RE_ID: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"\A[A-Za-z0-9][A-Za-z0-9._-]{0,127}\z")
        .unwrap_or_else(|e| unreachable!("patrón fijo inválido: {e}"))
});

/// `leer_entrada(stdin)`: el objeto de la entrada, o la respuesta (error de entrada o derivación).
pub(super) fn leer_entrada() -> Result<Map<String, Value>, Respuesta> {
    let texto = match crate::entrada::texto_limitado(MAX_ENTRADA) {
        Ok(Some(texto)) => texto,
        Ok(None) => return Err(Ok(error("entrada", "entrada demasiado grande", None))),
        Err(()) => return Err(Err(Fallo::Original)),
    };
    let texto = if texto.is_empty() { "{}" } else { texto };
    match json_py::cargar(texto) {
        Ok(Some(Value::Object(entrada))) => Ok(entrada),
        Ok(Some(_)) => Err(Ok(error(
            "entrada",
            "la entrada debe ser un objeto JSON",
            None,
        ))),
        Ok(None) => Err(Ok(error(
            "entrada",
            "la entrada no es un JSON válido",
            None,
        ))),
        Err(fallo) => Err(Err(fallo)),
    }
}

/// `_ident(entrada)`.
pub(super) fn ident(entrada: &Map<String, Value>) -> Result<String, &'static str> {
    match entrada.get("modelo") {
        Some(Value::String(s)) if RE_ID.is_match(s) => Ok(s.clone()),
        _ => Err("«modelo» no es un id válido"),
    }
}

/// `_motor(entrada)`.
pub(super) fn motor(entrada: &Map<String, Value>) -> Result<Option<String>, &'static str> {
    match entrada.get("motor") {
        None | Some(Value::Null) => Ok(None),
        Some(Value::String(s)) if RE_ID.is_match(s) => Ok(Some(s.clone())),
        Some(_) => Err("«motor» no es válido"),
    }
}

/// `cargado(ident)`: el backend que ya sirve el modelo.
#[derive(Debug, PartialEq)]
pub(super) struct Cargado {
    pub puerto: i64,
    /// El id con que lo sirve: el del catálogo si lo lista, si no el primero de `/v1/models`.
    pub modelo_servido: Value,
}

/// `cargado(ident)`: su servicio propio o una instancia que no sea el túnel `studio` lo sirve, y su
/// `/v1/models` lista algo. `Err` donde el original lanzaría o resolvería otra cosa.
pub(super) fn cargado(rutas: &RutasBrida, ident: &str) -> Result<Option<Cargado>, Fallo> {
    let catalogo = servidores::catalogo(rutas).ok_or(Fallo::Original)?;
    let spec = catalogo.get(ident).and_then(Value::as_object);
    let propio = spec
        .filter(|s| servidores::propio(s))
        .and_then(servidores::puerto)
        .filter(|p| json_py::verdadero(pedir_json(*p, "/health", Duration::from_secs(3)).as_ref()));
    let puerto = match propio {
        Some(puerto) => Some(puerto),
        None => por_instancia(rutas, ident)?,
    };
    let Some(puerto) = puerto.filter(|p| *p != 0) else {
        return Ok(None);
    };
    let modelos = pedir_json(puerto, "/v1/models", Duration::from_secs(5));
    let datos = match modelos.filter(|m| json_py::verdadero(Some(m))) {
        None => None,
        Some(Value::Object(m)) => m.get("data").cloned(),
        Some(_) => return Err(Fallo::excepcion()),
    };
    let ids: Vec<Value> = match datos.filter(|d| json_py::verdadero(Some(d))) {
        None => Vec::new(),
        // Cada elemento se consulta con `d.get("id")`.
        Some(Value::Array(lista)) => lista
            .iter()
            .map(|d| {
                d.as_object()
                    .map(|d| d.get("id").cloned().unwrap_or(Value::Null))
            })
            .collect::<Option<_>>()
            .ok_or(Fallo::excepcion())?,
        Some(_) => return Err(Fallo::excepcion()),
    };
    let Some(primero) = ids.first() else {
        return Ok(None);
    };
    let modelo_servido = if ids.iter().any(|i| i.as_str() == Some(ident)) {
        Value::from(ident)
    } else {
        primero.clone()
    };
    Ok(Some(Cargado {
        puerto,
        modelo_servido,
    }))
}

/// El puerto del backend de la primera instancia cuyo `/health` dice servir `ident`.
fn por_instancia(rutas: &RutasBrida, ident: &str) -> Result<Option<i64>, Fallo> {
    for instancia in servidores::instancias(rutas).ok_or(Fallo::Original)? {
        if instancia.nombre == "studio" {
            continue;
        }
        match pedir_json(instancia.puerto, "/health", Duration::from_secs(3)) {
            Some(Value::Object(salud)) => {
                if salud.get("modelo").and_then(Value::as_str) == Some(ident) {
                    return Ok(Some(instancia.backend));
                }
            }
            otra if json_py::verdadero(otra.as_ref()) => return Err(Fallo::excepcion()),
            _ => {}
        }
    }
    Ok(None)
}

/// `trabajando(ident)`: si `modelos-control estado` dice que el modelo responde a alguien; `None`
/// si no se puede saber.
pub(super) fn trabajando(rutas: &RutasBrida, ident: &str) -> Result<Option<bool>, Fallo> {
    let mut orden = Command::new(orden_propia(rutas, "modelos-control"));
    orden.arg("estado");
    let Ok(salida) = corre(orden, Duration::from_secs(30)) else {
        return Ok(None);
    };
    // Lo que no es UTF-8 lanza un `ValueError` al decodificarlo, que se recoge.
    if salida.stdout.contains('\u{fffd}') || salida.stderr.contains('\u{fffd}') {
        return Ok(None);
    }
    let Some(estado) = json_py::cargar(&salida.stdout)? else {
        return Ok(None);
    };
    let Value::Object(estado) = estado else {
        return Err(Fallo::excepcion());
    };
    let modelos = match estado.get("modelos") {
        valor if !json_py::verdadero(valor) => return Ok(Some(false)),
        Some(Value::Array(lista)) => lista,
        _ => return Err(Fallo::excepcion()),
    };
    for m in modelos {
        let Value::Object(m) = m else {
            return Err(Fallo::excepcion());
        };
        if m.get("id").and_then(Value::as_str) == Some(ident)
            && json_py::verdadero(m.get("trabajando"))
        {
            return Ok(Some(true));
        }
    }
    Ok(Some(false))
}

/// `_con_razonamiento(cuerpo, spec, nivel)`: el nivel pedido, o el del menú si no se pide ninguno
/// (o siempre, si se impone), va a la variable de la plantilla en `chat_template_kwargs`; sin
/// plantilla, como `reasoning_effort`.
pub(super) fn con_razonamiento(
    cuerpo: &mut Map<String, Value>,
    spec: &Map<String, Value>,
    nivel: Option<Value>,
) -> Result<(), Fallo> {
    let defecto = spec
        .get("razonamiento_defecto")
        .filter(|d| json_py::verdadero(Some(d)));
    let forzar = json_py::verdadero(spec.get("razonamiento_forzar"));
    let nivel = match defecto {
        Some(defecto) if forzar || nivel.is_none() => defecto.clone(),
        _ => match nivel {
            Some(nivel) => nivel,
            None => return Ok(()),
        },
    };
    let plantilla = spec.get("razonamiento_plantilla");
    if !json_py::verdadero(plantilla) {
        cuerpo.insert("reasoning_effort".to_owned(), nivel);
        return Ok(());
    }
    let Some(Value::Object(plantilla)) = plantilla else {
        return Err(Fallo::excepcion());
    };
    let clave = match plantilla.get("clave") {
        Some(Value::String(clave)) => clave.clone(),
        // Sin clave, `conf["clave"]` lanza; otra clave que no es texto la escribe otro `json.dumps`.
        None => return Err(Fallo::excepcion()),
        Some(_) => return Err(Fallo::Original),
    };
    let mapa = match plantilla.get("mapa") {
        valor if !json_py::verdadero(valor) => None,
        Some(Value::Object(mapa)) => Some(mapa),
        _ => return Err(Fallo::excepcion()),
    };
    let texto = json_py::str_py(Some(&nivel)).ok_or(Fallo::Original)?;
    let valor = mapa.and_then(|m| m.get(&texto)).cloned().unwrap_or(nivel);
    let mut kw = Map::new();
    kw.insert(clave, valor);
    cuerpo.insert("chat_template_kwargs".to_owned(), Value::Object(kw));
    Ok(())
}
