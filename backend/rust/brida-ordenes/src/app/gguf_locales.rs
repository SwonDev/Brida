//! `modelos-control gguf-locales --json` (`gguf_locales.explorar`, inventario de los GGUF que ya
//! hay en disco): nativo solo en una prueba aislada. Ahí la única raíz es la caché de Hugging Face
//! del propio proceso (`aislados/<pid>/hub`), que esta orden no crea, y la respuesta es el
//! inventario vacío. Fuera de las pruebas responde el original: las raíces salen de
//! `almacenamiento_config.rutas_entorno`, de LM Studio y del volumen detectado, y recorrerlas no se
//! puede probar sin mirar los volúmenes reales.

use std::path::Path;
use std::process::ExitCode;

use brida_nucleo::RutasBrida;
use brida_nucleo::estado::Fallo;
use serde_json::{Map, Value, json};

use super::{Respuesta, arrancar, responder};

/// `len(origen) > 4096`: la raíz se salta sin recorrerla.
const MAX_ORIGEN: usize = 4096;

/// Responde `gguf-locales --json`; otra forma es el `ValueError` del despacho.
pub(super) fn ejecutar(argumentos: &[String]) -> Option<ExitCode> {
    let rutas = arrancar(argumentos)?;
    // `_despachar_sistema` importa antes `estado_sistema`, que solo hereda el registro de runtimes
    // fuera de una prueba; ahí esta orden ya responde con el original.
    let respuesta = if argumentos.get(1..) == Some(&["--json".to_owned()][..]) {
        explorar(&rutas)
    } else {
        Err(Fallo::excepcion())
    };
    responder(&rutas, respuesta)
}

/// `explorar()` con las raíces de `_rutas_configuradas()` en una prueba aislada: `[("pruebas",
/// HF_HUB)]`. Si esa carpeta existe, el recorrido lo hace el original.
fn explorar(rutas: &RutasBrida) -> Respuesta {
    if !rutas.aislado() {
        return Err(Fallo::Original);
    }
    let origen = rutas.hf_hub();
    if origen.len() <= MAX_ORIGEN {
        let entorno = rutas.entorno();
        let raiz = entorno.real(&entorno.absoluta(&entorno.expandir(origen)));
        if Path::new(&raiz).is_dir() {
            return Err(Fallo::Original);
        }
    }
    let mut m = Map::new();
    m.insert("version_contrato".to_owned(), json!(1));
    m.insert("estado".to_owned(), json!("ok"));
    m.insert("solo_lectura".to_owned(), json!(true));
    m.insert("modelos".to_owned(), Value::Array(Vec::new()));
    m.insert("raices".to_owned(), json!(1));
    m.insert("entradas_revisadas".to_owned(), json!(0));
    m.insert("truncado".to_owned(), json!(false));
    m.insert("avisos".to_owned(), Value::Array(Vec::new()));
    Ok(m)
}
