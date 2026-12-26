//! La vuelta atrás de un motor a la versión anterior que conservó el registro, solo la parte que
//! prepara (`reversibles.motor_preparar`): dice si hay a dónde volver y con qué huella se
//! confirma. Ejecutarla (`motor_revertir`) sigue en Python con el trabajo.

use serde_json::{Map, Value};
use sha2::{Digest as _, Sha256};

use super::paquete::hex;
use super::{ErrorMotor, carpeta, resolver, versiones_propias};
use crate::{RutasBrida, json_py, posix};

/// Versión del contrato de las salidas de vuelta atrás.
pub const VERSION_CONTRATO: i64 = 1;

/// `_huella(obj)`: `sha256:` y el hash del JSON con las claves ordenadas.
fn huella(obj: &Map<String, Value>) -> String {
    let mut claves: Vec<&String> = obj.keys().collect();
    claves.sort();
    let ordenado: Map<String, Value> = claves
        .into_iter()
        .map(|c| (c.clone(), obj.get(c).cloned().unwrap_or(Value::Null)))
        .collect();
    // `json.dumps` sin separadores propios: «, » y «: », como `json_py::volcar`.
    let texto = json_py::volcar(&Value::Object(ordenado));
    format!("sha256:{}", hex(&Sha256::digest(texto.as_bytes())))
}

/// `_salida(estado, **c)`: la forma común de las respuestas, con `c` encima.
fn salida(estado: &str, extra: Map<String, Value>) -> Map<String, Value> {
    let mut base = Map::new();
    base.insert("version_contrato".into(), VERSION_CONTRATO.into());
    base.insert("estado".into(), estado.into());
    for clave in ["job_id", "de", "a"] {
        base.insert(clave.into(), Value::Null);
    }
    base.insert("efectos".into(), Value::Array(Vec::new()));
    base.insert("confirmacion".into(), Value::Null);
    base.insert("error".into(), Value::Null);
    base.extend(extra);
    base
}

fn error(codigo: &str, mensaje: &str) -> Value {
    let mut e = Map::new();
    e.insert("codigo".into(), codigo.into());
    e.insert("mensaje".into(), mensaje.into());
    Value::Object(e)
}

fn opcional(texto: Option<&str>) -> Value {
    texto.map_or(Value::Null, Value::from)
}

/// El destino de un enlace de `base`, si es un enlace con destino UTF-8.
fn enlace(base: &str, nombre: &str) -> Option<String> {
    std::fs::read_link(posix::unir(base, &[nombre]))
        .ok()
        .and_then(|d| d.to_str().map(str::to_owned))
}

/// `motor_preparar(ident)`: si el motor tiene una versión anterior conservada a la que volver, la
/// salida `preparado` con sus efectos y la huella que hay que confirmar; si no, `no_disponible`
/// o `error`. No cambia nada.
///
/// # Errors
///
/// `SinMotor` si la `carpeta` del registro no es un nombre seguro.
pub fn motor_preparar(
    rutas: &RutasBrida,
    reg: &Map<String, Value>,
    ident: &str,
) -> Result<Map<String, Value>, ErrorMotor> {
    let ident = resolver(reg, ident);
    let m = reg
        .get(&ident)
        .and_then(Value::as_object)
        .cloned()
        .unwrap_or_default();
    if m.get("gestion").and_then(Value::as_str) != Some("registro") {
        let mut c = Map::new();
        c.insert(
            "error".into(),
            error("entrada", "solo motores que instala Brida"),
        );
        return Ok(salida("error", c));
    }
    let base = carpeta(rutas, reg, &ident)?;
    let actual = enlace(&base, "actual");
    let anterior = enlace(&base, "anterior");
    let validas = versiones_propias(rutas, &ident);
    let sin_conservar = "no se conserva una versión anterior de este motor";
    let (Some(actual), Some(anterior)) = (actual.clone(), anterior) else {
        return Ok(sin_anterior(actual.as_deref(), sin_conservar));
    };
    if anterior == actual
        || !posix::es_directorio(&posix::unir(&base, &[&anterior]))
        || anterior.contains('/')
        || anterior.starts_with('.')
    {
        return Ok(sin_anterior(Some(&actual), sin_conservar));
    }
    if !validas.is_empty() && !validas.contains(&anterior) {
        return Ok(sin_anterior(
            Some(&actual),
            "la versión anterior no la instaló este registro",
        ));
    }
    let mut objeto = Map::new();
    objeto.insert("accion".into(), "motor.revertir".into());
    objeto.insert("motor".into(), ident.as_str().into());
    objeto.insert("de".into(), actual.as_str().into());
    objeto.insert("a".into(), anterior.as_str().into());
    let h = huella(&objeto);
    let nombre = m.get("nombre").and_then(Value::as_str).unwrap_or(&ident);
    let mut confirmacion = Map::new();
    confirmacion.insert("requerida".into(), true.into());
    confirmacion.insert("huella".into(), h.into());
    confirmacion.insert("confirmado".into(), false.into());
    let mut c = Map::new();
    c.insert("de".into(), actual.as_str().into());
    c.insert("a".into(), anterior.as_str().into());
    c.insert("motor".into(), ident.as_str().into());
    c.insert(
        "efectos".into(),
        Value::from(vec![
            format!("prueba {nombre} {anterior} (la versión anterior) sin desplazar a nadie"),
            format!("si pasa: {anterior} pasa a ser la activa y {actual} queda como anterior (no se borra)"),
        ]),
    );
    c.insert("confirmacion".into(), Value::Object(confirmacion));
    Ok(salida("preparado", c))
}

/// `no_disponible` con su motivo (`a` queda en `None`, como lo deja `_salida`).
fn sin_anterior(actual: Option<&str>, mensaje: &str) -> Map<String, Value> {
    let mut c = Map::new();
    c.insert("de".into(), opcional(actual));
    c.insert("error".into(), error("sin_anterior", mensaje));
    salida("no_disponible", c)
}
