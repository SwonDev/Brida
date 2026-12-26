//! `magnitude-actualizar`: Rust atiende `--estado` (también la orden sin argumentos), que no escribe
//! ni usa la red. `--instalar` (descarga verificada, firma notarizada y humo real) y `--volver`
//! siguen en Python.

use std::path::Path;
use std::process::ExitCode;

use brida_nucleo::motores::ruta_malos;
use brida_nucleo::{RutasBrida, json_py, montajes, util};
use serde_json::Value;

use super::{Candado, Salida};

const NOMBRE: &str = "magnitude-actualizar";
const AYUDA: &str = include_str!("../../ayudas/magnitude-actualizar.txt");
const ACCIONES: &[&str] = &["--estado", "--instalar", "--volver"];

/// Punto de entrada (`TABLA_DERIVABLE`).
pub(crate) fn ejecutar(argumentos: &[String]) -> Option<ExitCode> {
    let valida = argumentos.len() <= 1 && argumentos.iter().all(|a| ACCIONES.contains(&a.as_str()));
    if valida && argumentos.first().is_some_and(|a| a != "--estado") {
        return super::declinar(NOMBRE, argumentos, AYUDA, ACCIONES);
    }
    super::ejecutar(NOMBRE, argumentos, AYUDA, ACCIONES, Candado::Sin, |rutas| {
        let mut salida = Salida::default();
        if !valida {
            // Un argumento posicional o más de una acción: la ayuda en stderr y código 2.
            salida.stderr = format!("{AYUDA}\n");
            salida.codigo = 2;
            return Some(salida);
        }
        match estado(rutas) {
            Ok(texto) => salida.linea(&texto?),
            Err(base) => {
                salida.stderr = format!(
                    "magnitude: error «destino»: el almacenamiento de {base} no responde\n"
                );
                salida.codigo = 75;
            }
        }
        Some(salida)
    })
}

/// `estado()`: `Err(base)` si el almacenamiento no responde (código 75); `Ok(None)` si los vetos
/// tienen una forma con la que el original falla.
fn estado(rutas: &RutasBrida) -> Result<Option<String>, String> {
    let entorno = rutas.entorno();
    let base = entorno.var_no_vacia("MAGNITUDE_RAIZ").map_or_else(
        || {
            Path::new(rutas.runtimes_dedicados())
                .join("magnitude")
                .to_string_lossy()
                .into_owned()
        },
        str::to_owned,
    );
    if montajes::inaccesible(&base, entorno.home_para_expandir(), entorno.cwd()) {
        return Err(base);
    }
    let cli = Path::new(&base).join("cli");
    let version = |nombre: &str| {
        let enlace = super::enlace(&cli.join(nombre))?;
        let recortado = enlace.trim_end_matches('/');
        let nombre = recortado.rsplit('/').next().unwrap_or(recortado).to_owned();
        (!nombre.is_empty() && util::es_ejecutable(&cli.join(&nombre).join("magnitude")))
            .then_some(nombre)
    };
    let Some(vetadas) = vetadas(rutas) else {
        return Ok(None);
    };
    Ok(Some(format!(
        "activa: {}\nanterior: {}\nvetadas: {}\nraíz: {base}",
        version("actual").unwrap_or_else(|| "ninguna".to_owned()),
        version("anterior").unwrap_or_else(|| "ninguna".to_owned()),
        if vetadas.is_empty() {
            "ninguna".to_owned()
        } else {
            vetadas.join(", ")
        },
    )))
}

/// `_vetadas()`: las versiones vetadas de Magnitude en `motores-malos.json`, como objetos con
/// `version` o como textos. `None` donde el original falla (`AttributeError`, `TypeError`).
fn vetadas(rutas: &RutasBrida) -> Option<Vec<String>> {
    let documento = util::leer_json(Path::new(&ruta_malos(rutas)))
        .filter(|d| json_py::verdadero(Some(d)))
        .unwrap_or_else(|| Value::Object(serde_json::Map::new()));
    let entradas = match documento.as_object()?.get("magnitude") {
        None => return Some(Vec::new()),
        Some(Value::Array(lista)) => lista.clone(),
        Some(Value::Object(datos)) => datos.keys().map(|k| Value::from(k.as_str())).collect(),
        Some(Value::String(texto)) => texto.chars().map(|c| Value::from(c.to_string())).collect(),
        Some(_) => return None,
    };
    Some(
        entradas
            .iter()
            .filter_map(|e| match e {
                Value::Object(datos) => datos.get("version").and_then(Value::as_str),
                otro => otro.as_str(),
            })
            .filter(|v| !v.is_empty())
            .map(str::to_owned)
            .collect(),
    )
}
