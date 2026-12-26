//! `endpoints.descubrir(snapshot)`: los endpoints compatibles con `OpenAI` de los servidores
//! vivos. Un servicio propio sale cuando el menú lo da por activo; uno compartido, cuando su
//! gestor responde `/health` con un modelo. Los sondeos van en paralelo.
//!
//! Lo que en el original lanza deja la lista vacía (lo recoge `estado_app`).

use std::path::Path;
use std::time::Duration;

use brida_nucleo::estado::{Fallo, catalogo};
use brida_nucleo::{RutasBrida, json_py, puertos_gestores};
use serde_json::{Map, Value, json};

use crate::claves_motor;
use crate::modelos_control::menu::{ModeloMenu, http_json};
use crate::modelos_control::servidores;
use crate::py;

/// Plazo de cada sondeo de `/health`.
const ESPERA: Duration = Duration::from_millis(800);
/// Sondeos simultáneos (`max_workers`).
const SONDEOS_A_LA_VEZ: usize = 8;

/// Lo encontrado, en orden, con su `(puerto, id)`.
type Encontrados = Vec<((i64, String), Value)>;

/// `descubrir(snapshot)`.
///
/// # Errors
///
/// `Excepcion` donde el original lanza; `Original` donde solo él da el mismo resultado.
pub(super) fn descubrir(rutas: &RutasBrida, modelos: &[ModeloMenu]) -> Result<Vec<Value>, Fallo> {
    claves_motor::instalar(rutas);
    let cat = catalogo(rutas)?;
    let instancias = servidores::instancias(rutas).ok_or(Fallo::Original)?;
    let mut encontrados: Encontrados = Vec::new();
    let mut idents: Vec<&String> = cat.keys().collect();
    idents.sort();
    for ident in idents {
        if !modelos.iter().any(|m| m.activo && m.id == *ident) {
            continue;
        }
        let Some(Value::Object(spec)) = cat.get(ident) else {
            continue;
        };
        // El valor por omisión de `get` se evalúa siempre: un `compartido` raro lanza.
        let de_compartido = puerto_fijo_compartido(spec)?;
        let fijo = spec.get("puerto_fijo").cloned().unwrap_or(de_compartido);
        anadir(
            (rutas, &mut encontrados),
            spec.get("puerto"),
            ident,
            motor_de(spec),
            "propio",
            spec.get("servicio"),
            &fijo,
        )?;
    }
    let mut candidatos: Vec<(String, i64)> = instancias
        .iter()
        .map(|i| (i.nombre.clone(), i.puerto))
        .collect();
    candidatos.sort();
    // Como el `ThreadPoolExecutor` del original, como mucho 8 sondeos a la vez.
    let mut saludes: Vec<Result<Option<Value>, Fallo>> = Vec::with_capacity(candidatos.len());
    for tanda in candidatos.chunks(SONDEOS_A_LA_VEZ) {
        std::thread::scope(|hilos| {
            let tareas: Vec<_> = tanda
                .iter()
                .map(|(_, puerto)| {
                    let puerto = *puerto;
                    hilos.spawn(move || match u16::try_from(puerto) {
                        Ok(p) => http_json(p, "/health", ESPERA),
                        // `int(puerto)` fuera de rango lanza `OverflowError` dentro del futuro.
                        Err(_) => Ok(None),
                    })
                })
                .collect();
            saludes.extend(tareas.into_iter().map(|t| t.join().unwrap_or(Ok(None))));
        });
    }
    let mut respuestas: Vec<(String, i64, String)> = Vec::new();
    for ((nombre, puerto), salud) in candidatos.iter().zip(saludes) {
        let salud = match salud {
            Ok(salud) => salud,
            // Un sondeo que lanza cuenta como un puerto muerto.
            Err(Fallo::Excepcion) => None,
            Err(fallo) => return Err(fallo),
        };
        if let Some(Value::Object(salud)) = salud
            && json_py::verdadero(salud.get("modelo"))
        {
            respuestas.push((nombre.clone(), *puerto, py::texto_de(salud.get("modelo"))));
        }
    }
    respuestas.sort();
    let vacio = Map::new();
    for (nombre, puerto, ident) in respuestas {
        let spec = match cat.get(&ident) {
            Some(Value::Object(spec)) => spec,
            _ => &vacio,
        };
        let fijo = puerto_fijo_compartido(spec)?;
        anadir(
            (rutas, &mut encontrados),
            Some(&json!(puerto)),
            &ident,
            motor_de(spec),
            "compartido",
            Some(&json!(nombre)),
            &fijo,
        )?;
    }
    encontrados.sort_by(|a, b| a.0.cmp(&b.0));
    Ok(encontrados.into_iter().map(|(_, e)| e).collect())
}

/// `(spec.get("compartido") or {}).get("puerto_fijo", False)`.
fn puerto_fijo_compartido(spec: &Map<String, Value>) -> Result<Value, Fallo> {
    match spec.get("compartido") {
        Some(Value::Object(c)) => Ok(c.get("puerto_fijo").cloned().unwrap_or(json!(false))),
        v if !json_py::verdadero(v) => Ok(json!(false)),
        _ => Err(Fallo::excepcion()),
    }
}

/// `spec.get("motor_elegido") or spec.get("motor")`.
fn motor_de(spec: &Map<String, Value>) -> Value {
    [spec.get("motor_elegido"), spec.get("motor")]
        .into_iter()
        .find(|v| json_py::verdadero(*v))
        .flatten()
        .or_else(|| spec.get("motor"))
        .cloned()
        .unwrap_or(Value::Null)
}

/// `anadir(puerto, ident, motor, origen, instancia, puerto_fijo)`: la primera vez de cada
/// `(puerto, id)`. Un puerto que `int()` no convierte o fuera de rango no se publica.
fn anadir(
    (rutas, encontrados): (&RutasBrida, &mut Encontrados),
    puerto: Option<&Value>,
    ident: &str,
    motor: Value,
    origen: &str,
    instancia: Option<&Value>,
    fijo: &Value,
) -> Result<(), Fallo> {
    let puerto = match puerto {
        Some(Value::Number(n)) => match n.as_i64() {
            Some(p) => p,
            None if n.is_f64() => return Err(Fallo::Original),
            None => return Ok(()),
        },
        Some(Value::Bool(b)) => i64::from(*b),
        // Un texto lo convierte `int()` con sus reglas: solo el original.
        Some(Value::String(_)) => return Err(Fallo::Original),
        _ => return Ok(()),
    };
    if !(1..=65_535).contains(&puerto) || ident.is_empty() {
        return Ok(());
    }
    let clave = (puerto, ident.to_owned());
    if encontrados.iter().any(|(k, _)| *k == clave) {
        return Ok(());
    }
    let o_nada = |v: Value| {
        if json_py::verdadero(Some(&v)) {
            v
        } else {
            Value::Null
        }
    };
    let instancia = o_nada(instancia.cloned().unwrap_or(Value::Null));
    // Un motor con clave solo responde al gestor, que carga el modelo por su nombre.
    let con_clave = u16::try_from(puerto).is_ok_and(|p| claves_motor::leer(p).is_some());
    let base = if con_clave {
        puertos_gestores::url(Path::new(rutas.home()), "mcode")
    } else {
        format!("http://127.0.0.1:{puerto}/v1")
    };
    let entrada = json!({
        "id": ident,
        "puerto": puerto,
        "base_url": base,
        "motor": o_nada(motor),
        "origen": origen,
        "instancia": instancia,
        "puerto_fijo": *fijo == Value::Bool(true),
    });
    encontrados.push((clave, entrada));
    Ok(())
}
