//! Los programas con un modelo dentro que no son modelos de Brida, con lo que ella tiene en marcha en este Mac
//! (`programas_ajenos.ahora()` y `_lo_de_brida()`).

use std::collections::{BTreeSet, HashSet};
use std::path::Path;

use brida_nucleo::estado::{self, Fallo};
use brida_nucleo::motores::catalogo::registro;
use brida_nucleo::programas_ajenos::{Brida, Programa, detectar};
use brida_nucleo::{RutasBrida, convivencia, json_py, memoria_sistema, util};
use serde_json::{Map, Value};

use crate::modelos_control::servidores::{instancias, modelos_imagen, puerto_de_imagen};

/// `ahora()`.
pub(crate) fn ahora(rutas: &RutasBrida) -> Result<Vec<Programa>, Fallo> {
    detectar(|| lo_de_brida(rutas))
}

fn lo_de_brida(rutas: &RutasBrida) -> Result<Brida, Fallo> {
    let mut puertos: HashSet<i64> = estado::catalogo(rutas)?
        .values()
        .filter_map(|spec| puerto(spec.as_object()?))
        .collect();
    for instancia in instancias(rutas).ok_or(Fallo::Original)? {
        puertos.extend([instancia.puerto, instancia.backend]);
    }
    let imagenes = modelos_imagen(rutas).ok_or(Fallo::Original)?;
    puertos.extend(imagenes.values().filter_map(puerto_de_imagen));
    let mut sockets = BTreeSet::new();
    for servicio in registro(rutas)
        .map_err(|_| Fallo::Original)?
        .values()
        .filter_map(|spec| spec.get("servicio")?.as_object())
    {
        let texto = |clave: &str| servicio.get(clave).and_then(Value::as_str);
        if let Some(puerto) = texto("url").and_then(|url| url.rsplit_once(':')?.1.parse().ok()) {
            puertos.insert(puerto);
        } else if let Some(socket) = texto("socket") {
            sockets.insert(rutas.entorno().expandir(socket));
        }
    }
    Ok(Brida {
        puertos: puertos
            .into_iter()
            .filter_map(|p| u16::try_from(p).ok().filter(|p| *p > 0))
            .collect(),
        sockets,
        modelos: convivencia::en_memoria(rutas)
            .values()
            .filter_map(|carga| pid(carga.as_object()?))
            .collect(),
        trabajos: trabajos_vivos(rutas),
    })
}

/// El puerto de un modelo del catálogo: el de su servidor compartido o el suyo.
fn puerto(spec: &Map<String, Value>) -> Option<i64> {
    let compartido = spec.get("compartido").and_then(|c| c.get("puerto"));
    [compartido, spec.get("puerto")]
        .into_iter()
        .find(|v| json_py::verdadero(*v))
        .flatten()
        .and_then(Value::as_i64)
}

fn pid(datos: &Map<String, Value>) -> Option<i32> {
    i32::try_from(datos.get("pid")?.as_i64()?).ok()
}

/// Los procesos de `trabajos.listar()` que siguen siendo los mismos.
fn trabajos_vivos(rutas: &RutasBrida) -> HashSet<i32> {
    let Ok(entradas) = std::fs::read_dir(rutas.estado("trabajos")) else {
        return HashSet::new();
    };
    entradas
        .filter_map(Result::ok)
        .map(|entrada| entrada.path())
        .filter(|ruta| ruta.extension().is_some_and(|e| e == "json"))
        .filter_map(|ruta| trabajo_vivo(&ruta))
        .collect()
}

fn trabajo_vivo(ruta: &Path) -> Option<i32> {
    let trabajo = util::leer_json(ruta)?;
    let trabajo = trabajo.as_object()?;
    let pid = pid(trabajo)?;
    let inicio = memoria_sistema::inicio(i64::from(pid)).ok().flatten()?;
    (trabajo.get("inicio").and_then(Value::as_u64) == Some(inicio)).then_some(pid)
}
