//! `confirmar` y `conmutar-confirmar` con el motor de prueba parado: el cerrojo de la instancia, la
//! huella y lo que no arranca nada. `parar` un motor parado no cambia nada, y conmutar un motor
//! parado solo guarda la versión activa y lo anota.
//!
//! `arrancar` y `reiniciar` lanzan el motor de prueba con el intérprete del original
//! (`sys.executable`): derivan con la huella ya comprobada, antes de mover nada. Si el cerrojo de la
//! instancia está tomado, también deriva: el original espera su turno dentro del plazo de la orden.

use std::path::Path;

use brida_nucleo::estado::Fallo;
use brida_nucleo::{Cerrojo, RutasBrida};
use serde_json::{Map, Value};

use super::ajustes::{self, Problema};
use super::guardar::{modificar, registrar};
use super::lectura::{self, Datos};
use super::{SIMULADA, error};

type Campos = Map<String, Value>;
type Respuesta = Result<Campos, Fallo>;

/// `confirmar(entrada)` del motor de prueba, ya validadas la acción y la instancia.
pub(super) fn confirmar(rutas: &RutasBrida, entrada: &Campos, datos: Datos) -> Respuesta {
    // `_datos_de` no captura `EstadoAjustesInvalido` aquí.
    let datos = lectura::con_ajustes(rutas, datos).map_err(Fallo::from)?;
    let _cerrojo = cerrojo(rutas)?;
    let accion = entrada
        .get("accion")
        .and_then(Value::as_str)
        .unwrap_or_default();
    // `_actuar`: bajo el cerrojo se vuelve a leer el estado.
    let datos = lectura::con_ajustes(rutas, datos).map_err(Fallo::from)?;
    let mut resumen = lectura::resumen(rutas, datos)?;
    let huella = lectura::huella_accion(accion, datos.puerto);
    if entrada.get("huella").and_then(Value::as_str) != Some(huella.as_str()) {
        return Ok(error(
            "huella",
            "el estado cambió desde que se preparó: vuelve a preparar la acción",
            None,
        ));
    }
    if accion != "parar" {
        return Err(Fallo::Original);
    }
    resumen.insert("accion".to_owned(), Value::from(accion));
    resumen.insert("cambio".to_owned(), Value::from(false));
    Ok(lectura::salida([("resultado", Value::Object(resumen))]))
}

/// `confirmar_conmutar(entrada)` del motor de prueba, ya validados la instancia y el destino.
pub(super) fn confirmar_conmutar(rutas: &RutasBrida, entrada: &Campos, datos: Datos) -> Respuesta {
    let datos = match lectura::con_ajustes(rutas, datos) {
        Ok(datos) => datos,
        Err(Problema::Estado(mensaje)) => return Ok(error("estado", &mensaje, None)),
        Err(otro) => return Err(otro.into()),
    };
    let _cerrojo = cerrojo(rutas)?;
    let destino = entrada
        .get("destino")
        .and_then(Value::as_str)
        .unwrap_or_default();
    // `_actuar_conmutar`: aquí un estado ilegible ya no lo captura nadie.
    let datos = lectura::con_ajustes(rutas, datos).map_err(Fallo::from)?;
    lectura::resumen(rutas, datos)?;
    if entrada.get("huella").and_then(Value::as_str)
        != Some(lectura::huella_conmutar(destino).as_str())
    {
        return Ok(error(
            "huella",
            "el estado cambió desde que se preparó: vuelve a preparar la conmutación",
            None,
        ));
    }
    let anterior = ajustes::versiones_simulada(rutas, SIMULADA)
        .map_err(Fallo::from)?
        .get("version_activa")
        .cloned()
        .unwrap_or(Value::Null);
    let cambio = anterior.as_str() != Some(destino);
    if cambio {
        // `ajustes.conmutar(…, simulada=True)`: una versión con otra forma o sin instalar.
        if !ajustes::es_version(destino) {
            return Ok(error("version", "la versión elegida no es válida", None));
        }
        if !ajustes::versiones_simuladas()?.iter().any(|v| v == destino) {
            return Ok(error(
                "version",
                "la versión elegida no está instalada",
                None,
            ));
        }
        modificar(rutas, |instancia| {
            instancia.insert("version_activa".to_owned(), Value::from(destino));
        })
        .map_err(Fallo::from)?;
        registrar(rutas, &format!("versión activa: {destino}"));
        let antes = anterior
            .as_str()
            .map_or_else(|| "None".to_owned(), str::to_owned);
        registrar(rutas, &format!("conmutada la versión {antes} → {destino}"));
    }
    let activa = if cambio {
        Value::from(destino)
    } else {
        anterior.clone()
    };
    let resultado: Campos = [
        ("instancia", Value::from(SIMULADA)),
        ("version_anterior", anterior),
        ("version_activa", activa),
        ("cambio", Value::from(cambio)),
        ("reiniciado", Value::from(false)),
    ]
    .into_iter()
    .map(|(clave, valor)| (clave.to_owned(), valor))
    .collect();
    Ok(lectura::salida([("resultado", Value::Object(resultado))]))
}

/// `_cerrojo("simulado", plazo)`: `servidor-motor-simulado.lock` junto al estado. Tomado por otro,
/// deriva.
fn cerrojo(rutas: &RutasBrida) -> Result<Cerrojo, Fallo> {
    let ruta = rutas.estado(&format!("servidor-motor-{SIMULADA}.lock"));
    if let Some(carpeta) = Path::new(&ruta).parent() {
        std::fs::create_dir_all(carpeta).map_err(|_| Fallo::Original)?;
    }
    Cerrojo::intentar(Path::new(&ruta)).map_err(|_| Fallo::Original)
}
