//! Lo que el original hace al importarse antes de mirar la orden (`ajustes_de_instancia()` y el
//! `Gestor()` que lee el catálogo), sin efectos: las órdenes nativas de `mcode-servidor` que lo
//! importan derivan si el original avisaría, escribiría en su registro o lanzaría.

use std::path::Path;

use brida_nucleo::{RutasBrida, json_py, puertos};

use super::error_json;
use super::expandir::Expansor;
use crate::py;
use serde_json::{Map, Value};

/// `ajustes_de_instancia()` sin aviso: si los ajustes guardados harían que el original escribiera
/// su aviso (en stderr y en un registro), `None`.
pub(super) fn ajustes_validos(rutas: &RutasBrida, instancia: &str) -> Option<()> {
    let bytes = match std::fs::read(rutas.estado("ajustes-motores.json")) {
        Ok(bytes) => bytes,
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Some(()),
        Err(_) => return None,
    };
    let datos: Value = serde_json::from_slice(&bytes).ok()?;
    let instancias = datos.as_object()?.get("instancias");
    let Some(Value::Object(instancias)) = instancias else {
        return Some(());
    };
    match instancias
        .get(instancia)
        .filter(|e| json_py::verdadero(Some(e)))
    {
        None => Some(()),
        Some(Value::Object(entrada)) => {
            let ajustes = entrada
                .get("ajustes")
                .filter(|a| json_py::verdadero(Some(a)));
            ajustes.is_none_or(Value::is_object).then_some(())
        }
        Some(_) => None,
    }
}

/// Lo que lee `cargar_catalogo()`.
pub(super) enum Lectura {
    /// El catálogo con las modalidades encima, ya expandidas, y los avisos que el original anota
    /// en su registro (en orden).
    Leido {
        catalogo: Map<String, Value>,
        avisos: Vec<String>,
    },
    /// El original lanza fuera de sus `except` (`AttributeError`): el motivo, para stderr.
    Lanza(String),
    /// Lo que el original anotaría con un texto que esta versión aún no reproduce (el de un
    /// error de JSON o de UTF-8) o leería distinto (`NaN`, sustitutos sueltos).
    NoPortado(&'static str),
}

/// `cargar_catalogo()`: `~/.minimax/modelos-locales.json` con `modalidades.leer_catalogo()` encima,
/// que expande los textos de cada entrada al leerla, y con el puerto vigente de cada servicio.
pub(super) fn leer_catalogo(rutas: &RutasBrida, home: &Path) -> Lectura {
    let ruta = home.join(".minimax/modelos-locales.json");
    let mut catalogo = match leer_json(&ruta) {
        Ok(Value::Object(catalogo)) => catalogo,
        Ok(otro) => {
            let tipo = tipo_py(&otro);
            return Lectura::Lanza(format!(
                "AttributeError: {tipo} object has no attribute 'update'"
            ));
        }
        Err(Fallo::Os { texto, .. } | Fallo::Utf8(texto) | Fallo::Json(texto)) => {
            return Lectura::Leido {
                catalogo: Map::new(),
                avisos: vec![format!(
                    "no puedo leer el catálogo ({texto}); arranco sin modelos"
                )],
            };
        }
        Err(Fallo::NoPortado(motivo)) => return Lectura::NoPortado(motivo),
    };
    let ruta = home.join(".config/modelos-locales/modalidades.json");
    let mut avisos = Vec::new();
    let aviso =
        |texto: &str| format!("no puedo leer el catálogo de modalidades ({texto}); sigo sin ellas");
    match leer_json(&ruta) {
        Err(Fallo::Os { numero, .. }) if numero == libc::ENOENT => {}
        Err(Fallo::Os { texto, .. } | Fallo::Utf8(texto)) => avisos.push(aviso(&texto)),
        // `leer_catalogo` lo relanza como `ValueError(f"{ruta} no es JSON válido: {e}")`.
        Err(Fallo::Json(texto)) => {
            avisos.push(aviso(&format!(
                "{} no es JSON válido: {texto}",
                ruta.display()
            )));
        }
        Err(Fallo::NoPortado(motivo)) => return Lectura::NoPortado(motivo),
        Ok(Value::Object(modalidades)) => {
            let expansor = Expansor::nuevo(rutas);
            let entradas = modalidades
                .into_iter()
                .filter(|(ident, _)| !ident.starts_with('_'));
            for (ident, entrada) in entradas {
                catalogo.insert(ident, expansor.valor(entrada));
            }
        }
        Ok(_) => {
            let texto = format!(
                "{} debe contener un objeto JSON con modelos",
                ruta.display()
            );
            avisos.push(aviso(&texto));
        }
    }
    puertos::poner_vigentes(rutas, &mut catalogo);
    Lectura::Leido { catalogo, avisos }
}

/// Por qué no se lee un JSON.
enum Fallo {
    /// Un `OSError`: su `errno` y su texto (`[Errno N] <strerror>: '<ruta>'`).
    Os {
        numero: i32,
        texto: String,
    },
    /// Un `UnicodeDecodeError` al leerlo, con su texto.
    Utf8(String),
    /// Un `JSONDecodeError`, con su texto.
    Json(String),
    NoPortado(&'static str),
}

/// `json.load(open(ruta, encoding="utf-8"))`. Lo que Python lee y `serde_json` no (`NaN`, números
/// fuera de rango) y los errores cuyo texto cambia con la versión de Python no se portan.
fn leer_json(ruta: &Path) -> Result<Value, Fallo> {
    let bytes = std::fs::read(ruta).map_err(|e| error_os(&e, ruta))?;
    let texto = match std::str::from_utf8(&bytes) {
        Ok(texto) => texto,
        Err(error) => return Err(Fallo::Utf8(error_json::error_utf8(&bytes, error))),
    };
    serde_json::from_str(texto).map_err(|_| {
        error_json::error_json(texto).map_or(
            Fallo::NoPortado("un JSON que solo Python lee o cuyo error cambia con la versión"),
            Fallo::Json,
        )
    })
}

/// `str(error)` de un `OSError` de Python con su ruta.
fn error_os(error: &std::io::Error, ruta: &Path) -> Fallo {
    let (Some(numero), Some(texto)) = (error.raw_os_error(), ruta.to_str()) else {
        return Fallo::NoPortado("un error del sistema sin número o una ruta que no es UTF-8");
    };
    let descripcion = std::io::Error::from_raw_os_error(numero).to_string();
    let descripcion = descripcion
        .strip_suffix(&format!(" (os error {numero})"))
        .unwrap_or(&descripcion)
        .to_owned();
    let texto = format!("[Errno {numero}] {descripcion}: {}", py::repr(texto));
    Fallo::Os { numero, texto }
}

/// El nombre del tipo de Python de un valor JSON.
pub(super) fn tipo_py(valor: &Value) -> &'static str {
    match valor {
        Value::Null => "'NoneType'",
        Value::Bool(_) => "'bool'",
        Value::Number(n) if n.is_f64() => "'float'",
        Value::Number(_) => "'int'",
        Value::String(_) => "'str'",
        Value::Array(_) => "'list'",
        Value::Object(_) => "'dict'",
    }
}

/// `GRACIA` y `GRACIA_SIN_ENVOLTORIO` de la instancia.
pub(super) struct Gracia {
    /// `GRACIA` tal cual, que `/health` enseña como `ttl_s`.
    pub(super) ttl: Value,
    /// `GRACIA` en segundos: el plazo de descarga al cerrarse la última sesión.
    pub(super) segundos: f64,
    /// `GRACIA_SIN_ENVOLTORIO`: el de los clientes que no abren sesión.
    pub(super) sin_envoltorio: f64,
}

/// `GRACIA` con los ajustes de la instancia ya validados ([`ajustes_validos`]): su `ttl_s` si es
/// un entero (no un booleano) de 30 o más, y entonces `GRACIA_SIN_ENVOLTORIO` es `max(GRACIA, 60)`;
/// si no, 30 y 300. `None` si es un entero que `serde_json` no lee como Python.
pub(super) fn gracia(rutas: &RutasBrida, instancia: &str) -> Option<Gracia> {
    let defecto = Gracia {
        ttl: Value::from(30),
        segundos: 30.0,
        sin_envoltorio: 300.0,
    };
    let Some(datos) =
        brida_nucleo::util::leer_json(Path::new(&rutas.estado("ajustes-motores.json")))
    else {
        return Some(defecto);
    };
    let ttl = datos
        .get("instancias")
        .and_then(|i| i.get(instancia))
        .and_then(|e| e.get("ajustes"))
        .and_then(|a| a.get("ttl_s"));
    match ttl {
        Some(Value::Number(n)) if n.is_f64() => {
            json_py::fiel(&Value::Number(n.clone())).then_some(defecto)
        }
        Some(Value::Number(n)) if n.as_i64().is_none_or(|x| x >= 30) => {
            // Un entero de `serde_json` cabe en `u64`: su `float()` es el de Python.
            let segundos = n.as_f64()?;
            Some(Gracia {
                ttl: Value::Number(n.clone()),
                segundos,
                sin_envoltorio: segundos.max(60.0),
            })
        }
        _ => Some(defecto),
    }
}

/// `cargar_catalogo()` para las órdenes que lo leen una vez al importarse. `None` donde el original
/// escribiría en su registro o lanzaría, o si el catálogo trae algo que `serde_json` no lee igual.
pub(super) fn catalogo_del_servidor(rutas: &RutasBrida, home: &Path) -> Option<Map<String, Value>> {
    let Lectura::Leido { catalogo, avisos } = leer_catalogo(rutas, home) else {
        return None;
    };
    let fiel = json_py::fiel(&Value::Object(catalogo.clone()));
    (avisos.is_empty() && fiel).then_some(catalogo)
}

/// Si la instancia tiene ajustes guardados que `ajustes_efectivos` podría aplicar. Las órdenes
/// que arrancan un motor derivan entonces: el original recalcula contexto y slots.
pub(super) fn hay_ajustes(rutas: &RutasBrida, instancia: &str) -> bool {
    let Some(datos) =
        brida_nucleo::util::leer_json(Path::new(&rutas.estado("ajustes-motores.json")))
    else {
        return false;
    };
    let Some(ajustes) = datos
        .get("instancias")
        .and_then(|i| i.get(instancia))
        .and_then(|e| e.get("ajustes"))
        .filter(|a| json_py::verdadero(Some(a)))
    else {
        return false;
    };
    match ajustes {
        Value::Object(campos) => campos.keys().any(|campo| campo != "mtplx_s_mode"),
        _ => true,
    }
}
