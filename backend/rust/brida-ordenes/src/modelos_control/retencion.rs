//! Retención por modelo (`gestor_modelos/retencion.py` y `orden_retencion` de `modelos-control`):
//! el plazo de descarga (`ttl_s`), «mantener cargado» y la hora de precarga que el usuario fija
//! por modelo en `retencion.json`. Sin entrada para un modelo, valen los plazos de siempre.
//!
//! `modelos-control retencion [--json]` lista todos los modelos que conoce el gestor y
//! `retencion <id> ttl <s|off> | mantener on|off | precarga HH:MM|off` cambia uno. La lectura la
//! comparten `reposo` y el gestor de `mcode-servidor` (la descarga por inactividad).

use std::fs::OpenOptions;
use std::io::Write as _;
use std::os::unix::fs::OpenOptionsExt as _;
use std::process::ExitCode;
use std::sync::OnceLock;

use brida_nucleo::{RutasBrida, estado, frases, json_py, memoria_sistema};
use regex::Regex;
use serde_json::{Map, Value, json};

use super::{linea, preparar};
use crate::py;

/// `TTL_MIN` y `TTL_MAX`: un plazo fuera de ellos no cuenta.
pub(super) const TTL_MIN: u64 = 30;
pub(super) const TTL_MAX: u64 = 7 * 86400;

/// El uso de la orden, que también es su error.
const USO: &str = "uso: retencion <id> ttl <s|off> | mantener on|off | precarga HH:MM|off";

/// Un cambio de un campo; `None` lo quita.
enum Cambio {
    Ttl(Option<u64>),
    Mantener(bool),
    Precarga(Option<String>),
}

/// Por qué no se guarda un cambio.
enum Rechazo {
    /// `ValueError` del original, con su mensaje: el error `valor` del contrato.
    Valor(String),
    /// Una forma que solo el original resuelve igual.
    Original,
}

/// Responde `retencion …` o declina (`None`) antes de tocar nada.
pub(crate) fn ejecutar(argumentos: &[String]) -> Option<ExitCode> {
    let rutas = preparar(argumentos)?;
    let retencion = leer(&rutas)?;
    let a: Vec<&str> = argumentos[1..].iter().map(String::as_str).collect();
    let catalogo = estado::catalogo(&rutas).ok()?;
    let respuesta = if matches!(a.as_slice(), [] | ["--json"]) {
        listado(&catalogo, &retencion)?
    } else {
        cambiar_orden(&rutas, &catalogo, &retencion, &a)?
    };
    linea(
        &mut std::io::stdout().lock(),
        &frases::volcar(rutas.entorno(), respuesta),
    );
    rutas.limpiar_scratch_aislado();
    Some(ExitCode::SUCCESS)
}

/// Todos los modelos del catálogo y de `retencion.json`, en orden, con lo que se les aplica.
fn listado(catalogo: &Map<String, Value>, retencion: &Map<String, Value>) -> Option<Value> {
    let mut ids: Vec<&String> = catalogo.keys().chain(retencion.keys()).collect();
    ids.sort();
    ids.dedup();
    let mut modelos = Map::new();
    for ident in ids {
        modelos.insert(ident.clone(), efectivo(retencion.get(ident))?);
    }
    Some(json!({
        "version_contrato": 1,
        "error": null,
        "por_defecto": {"gracia_s": 30, "gracia_sin_envoltorio_s": 300, "reposo_servicio_min": 30},
        "modelos": modelos,
    }))
}

fn cambiar_orden(
    rutas: &RutasBrida,
    catalogo: &Map<String, Value>,
    retencion: &Map<String, Value>,
    a: &[&str],
) -> Option<Value> {
    let [ident, campo, valor] = a else {
        return Some(error("orden", USO));
    };
    let conocido = catalogo.contains_key(*ident) || retencion.contains_key(*ident);
    let cambio = match *campo {
        _ if !conocido => return Some(error("orden", USO)),
        "ttl" if *valor == "off" => Cambio::Ttl(None),
        "ttl" => match entero(valor)? {
            Ok(n) => Cambio::Ttl(Some(n)),
            Err(mensaje) => return Some(error("valor", &mensaje)),
        },
        "mantener" => Cambio::Mantener(*valor == "on"),
        "precarga" if *valor == "off" => Cambio::Precarga(None),
        "precarga" => Cambio::Precarga(Some((*valor).to_owned())),
        _ => return Some(error("orden", USO)),
    };
    match cambiar(rutas, ident, cambio) {
        Ok(()) => {}
        Err(Rechazo::Valor(mensaje)) => return Some(error("valor", &mensaje)),
        Err(Rechazo::Original) => return None,
    }
    let ahora = leer(rutas)?;
    Some(json!({
        "version_contrato": 1,
        "error": null,
        "modelo": ident,
        "retencion": efectivo(ahora.get(*ident))?,
    }))
}

/// `int(texto)`: `Ok` con el número (los que no caben en 64 bits quedan fuera de rango igual),
/// `Err` con el mensaje de `ValueError`, o `None` para lo que `int()` lee con reglas que aquí no
/// se reproducen (espacios, `_`, dígitos que no son ASCII).
pub(super) fn entero(texto: &str) -> Option<Result<u64, String>> {
    // Los espacios que `str.isspace()` reconoce en ASCII, `\v` y `\x1c`-`\x1f` incluidos.
    let raro =
        |c: char| !c.is_ascii() || c == '_' || matches!(c, '\t'..='\r' | ' ' | '\x1c'..='\x1f');
    if texto.chars().any(raro) {
        return None;
    }
    let digitos = texto.strip_prefix(['+', '-']).unwrap_or(texto);
    if digitos.is_empty() || !digitos.bytes().all(|b| b.is_ascii_digit()) {
        return Some(Err(format!(
            "invalid literal for int() with base 10: {}",
            py::repr(texto)
        )));
    }
    let negativo = texto.starts_with('-') && digitos.bytes().any(|b| b != b'0');
    // Fuera de rango, el valor exacto no importa: el mensaje es el mismo.
    Some(Ok(if negativo {
        0
    } else {
        digitos.parse().unwrap_or(u64::MAX)
    }))
}

/// `retencion.cambiar(ident, …)`: valida, cambia un campo y reescribe `retencion.json` con un
/// temporal fijo (`.tmp`, 0600 al crearlo) e `indent=1`, sin salto final.
fn cambiar(rutas: &RutasBrida, ident: &str, cambio: Cambio) -> Result<(), Rechazo> {
    if !id_valido(ident) {
        return Err(Rechazo::Valor("id de modelo no válido".to_owned()));
    }
    let mut datos = leer(rutas).ok_or(Rechazo::Original)?;
    let mut ficha = match datos.get(ident) {
        Some(Value::Object(ficha)) => ficha.clone(),
        otro if json_py::verdadero(otro) => return Err(Rechazo::Original),
        _ => Map::new(),
    };
    match cambio {
        Cambio::Ttl(None) => {
            ficha.shift_remove("ttl_s");
        }
        Cambio::Ttl(Some(ttl)) if (TTL_MIN..=TTL_MAX).contains(&ttl) => {
            ficha.insert("ttl_s".to_owned(), json!(ttl));
        }
        Cambio::Ttl(Some(_)) => {
            let dias = TTL_MAX / 86400;
            return Err(Rechazo::Valor(format!(
                "el TTL va de {TTL_MIN} s a {dias} días"
            )));
        }
        Cambio::Mantener(true) => {
            ficha.insert("mantener".to_owned(), Value::Bool(true));
        }
        Cambio::Mantener(false) => {
            ficha.shift_remove("mantener");
        }
        Cambio::Precarga(None) => {
            ficha.shift_remove("precarga");
        }
        Cambio::Precarga(Some(hora)) if hora_valida(&hora) => {
            ficha.insert("precarga".to_owned(), Value::from(hora));
        }
        Cambio::Precarga(Some(_)) => {
            return Err(Rechazo::Valor(
                "la precarga va con la hora en formato HH:MM".to_owned(),
            ));
        }
    }
    if ficha.is_empty() {
        datos.shift_remove(ident);
    } else {
        datos.insert(ident.to_owned(), Value::Object(ficha));
    }
    guardar(&rutas.retencion(), &Value::Object(datos)).ok_or(Rechazo::Original)
}

fn guardar(ruta: &str, datos: &Value) -> Option<()> {
    let carpeta = brida_nucleo::util::directorio(ruta);
    if !carpeta.is_empty() {
        std::fs::create_dir_all(&carpeta).ok()?;
    }
    let temporal = format!("{ruta}.tmp");
    let mut archivo = OpenOptions::new()
        .write(true)
        .create(true)
        .truncate(true)
        .mode(0o600)
        .open(&temporal)
        .ok()?;
    archivo
        .write_all(json_py::volcar_con_sangria(datos, 1).as_bytes())
        .ok()?;
    drop(archivo);
    std::fs::rename(&temporal, ruta).ok()
}

/// `efectivo(ident)`: lo que se aplica al modelo y de dónde sale. `None` si su entrada es un valor
/// verdadero que no es un objeto (el original lanza al leerla).
fn efectivo(ficha: Option<&Value>) -> Option<Value> {
    let vacia = Map::new();
    let ficha = match ficha {
        Some(Value::Object(ficha)) => ficha,
        otro if json_py::verdadero(otro) => return None,
        _ => &vacia,
    };
    let ttl = ttl_valido(ficha);
    let mantener = ficha.get("mantener") == Some(&Value::Bool(true));
    let precarga = ficha
        .get("precarga")
        .and_then(Value::as_str)
        .filter(|h| hora_valida(h));
    let propio = ttl.is_some() || mantener || precarga.is_some();
    Some(json!({
        "ttl_s": ttl,
        "mantener": mantener,
        "precarga": precarga,
        "origen": if propio { "usuario" } else { "defecto" },
    }))
}

/// `retencion.es_el_mismo(pid, uso)`: si el proceso `pid` es el que apuntó ese `uso`: tras reiniciar el Mac, su número
/// puede ser de otro. Los registros de una versión anterior no lo dicen, y se dan por buenos.
pub(crate) fn es_el_mismo(pid: i64, uso: &Value) -> bool {
    match uso.get("inicio") {
        None | Some(Value::Null) => true,
        Some(inicio) => {
            memoria_sistema::inicio(pid).is_ok_and(|de_ahora| de_ahora == inicio.as_u64())
        }
    }
}

/// `retencion.leer()`: el objeto de `retencion.json`, vacío si falta, no se lee o no es un objeto.
/// `None` si Python lo leería distinto (un JSON que solo él acepta o números que perdería).
pub(crate) fn leer(rutas: &RutasBrida) -> Option<Map<String, Value>> {
    let Ok(bytes) = std::fs::read(rutas.retencion()) else {
        return Some(Map::new());
    };
    let Ok(texto) = std::str::from_utf8(&bytes) else {
        return Some(Map::new());
    };
    if texto.starts_with('\u{feff}') {
        return Some(Map::new());
    }
    let datos: Value = serde_json::from_str(texto).ok()?;
    json_py::fiel(&datos).then_some(())?;
    Some(match datos {
        Value::Object(mapa) => mapa,
        _ => Map::new(),
    })
}

/// `retencion.de(ident)["ttl_s"]`: un entero (no un flotante) dentro de los límites.
pub(crate) fn ttl_valido(ficha: &Map<String, Value>) -> Option<u32> {
    let ttl = ficha.get("ttl_s")?.as_u64()?;
    (TTL_MIN..=TTL_MAX)
        .contains(&ttl)
        .then(|| u32::try_from(ttl).ok())
        .flatten()
}

fn hora_valida(hora: &str) -> bool {
    static HORA: OnceLock<Regex> = OnceLock::new();
    HORA.get_or_init(|| compilar(r"^(?:[01]\d|2[0-3]):[0-5]\d$"))
        .is_match(hora)
}

fn id_valido(ident: &str) -> bool {
    static ID: OnceLock<Regex> = OnceLock::new();
    ID.get_or_init(|| compilar(r"^[a-z0-9][a-z0-9._-]{0,63}$"))
        .is_match(ident)
        && !ident.contains("..")
}

fn compilar(patron: &str) -> Regex {
    Regex::new(patron).unwrap_or_else(|e| unreachable!("patrón fijo válido: {e}"))
}

fn error(codigo: &str, mensaje: &str) -> Value {
    json!({"version_contrato": 1, "error": {"codigo": codigo, "mensaje": mensaje}})
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn el_ttl_se_lee_como_int_de_python() {
        assert_eq!(entero("60"), Some(Ok(60)));
        assert_eq!(entero("+0060"), Some(Ok(60)));
        assert_eq!(entero("-5"), Some(Ok(0)), "negativo: fuera de rango");
        assert_eq!(entero("99999999999999999999999"), Some(Ok(u64::MAX)));
        assert_eq!(
            entero("1.5"),
            Some(Err(
                "invalid literal for int() with base 10: '1.5'".to_owned()
            ))
        );
        assert_eq!(
            entero(""),
            Some(Err("invalid literal for int() with base 10: ''".to_owned()))
        );
        assert_eq!(entero(" 60"), None, "espacios: el original");
        assert_eq!(entero("6_0"), None, "guion bajo: el original");
        assert_eq!(entero("٦٠"), None, "dígitos no ASCII: el original");
    }

    #[test]
    fn la_hora_y_el_id_siguen_a_re_fullmatch() {
        assert!(hora_valida("23:59"));
        assert!(!hora_valida("24:00"));
        assert!(!hora_valida("7:00"));
        assert!(
            !hora_valida("07:00\n"),
            "fullmatch no admite el salto final"
        );
        assert!(id_valido("qwen-3.5_mlx"));
        assert!(!id_valido("Qwen"));
        assert!(!id_valido("a..b"));
    }

    #[test]
    fn el_origen_es_usuario_solo_con_algun_ajuste_valido() {
        let ficha = json!({"ttl_s": 10, "mantener": 1, "precarga": "25:00"});
        assert_eq!(
            efectivo(Some(&ficha)).and_then(|v| v.get("origen").cloned()),
            Some(json!("defecto"))
        );
        assert_eq!(
            efectivo(Some(&json!([1]))),
            None,
            "una entrada que no es objeto"
        );
        assert_eq!(
            efectivo(Some(&json!({"ttl_s": 60.0, "mantener": true})))
                .map(|v| (v["ttl_s"].clone(), v["origen"].clone())),
            Some((Value::Null, json!("usuario")))
        );
    }
}
