//! `gestor_modelos.registro_uso`, la parte que escribe: con qué configuración se sirvió cada
//! petición, qué memoria cableada había y qué cortes hubo (sin memoria, un arranque fallido o una
//! carga rechazada). Solo cifras, identificadores y configuración, nunca texto de una conversación.
//!
//! Quien lo lee y aprende de ello es el original, en la pasada del vigilante.

use std::fs::{self, OpenOptions};
use std::io::{Read as _, Seek as _, SeekFrom, Write as _};
use std::os::unix::fs::{OpenOptionsExt as _, PermissionsExt as _};
use std::path::{Path, PathBuf};
use std::sync::LazyLock;
use std::time::{SystemTime, UNIX_EPOCH};

use regex::Regex;
use serde_json::{Map, Value, json};

use crate::convivencia::vivas;
use crate::{Cerrojo, Error, RutasBrida, json_py, memoria_sistema, util};

/// A partir de este tamaño se recorta a lo último.
const TOPE: u64 = 1024 * 1024;
const CONSERVA: usize = 512 * 1024;
/// Un programa que insiste no son varios cortes.
const REPETIDO_S: f64 = 600.0;
/// Cuántas líneas del final se miran para no repetir.
const RECIENTES: usize = 50;
const COLA_REGISTRO: i64 = 8192;

static AGOTADA: LazyLock<Option<Regex>> = LazyLock::new(|| {
    Regex::new(
        r"(?i)out of memory|outofmemory|insufficient memory|failed to allocate|cannot allocate memory|requires ~?\d+ ?mb gpu memory|only ~?\d+ ?mb available",
    )
    .ok()
});

/// Por qué no se pudo servir un modelo.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[non_exhaustive]
pub enum Corte {
    /// El motor dijo que se quedó sin memoria.
    SinMemoria,
    /// El motor se lanzó y no llegó a servir.
    ArranqueFallido,
    /// No cabía junto a lo que ya estaba cargado.
    CargaRechazada,
}

impl Corte {
    /// El nombre con que se guarda.
    #[must_use]
    pub const fn nombre(self) -> &'static str {
        match self {
            Self::SinMemoria => "sin_memoria",
            Self::ArranqueFallido => "arranque_fallido",
            Self::CargaRechazada => "carga_rechazada",
        }
    }
}

/// `procesos.wired_gib()` como valor JSON.
fn wired() -> Value {
    memoria_sistema::wired_gib().map_or(Value::Null, Value::from)
}

/// Los ids de `cargas` que no son `ident`, en orden.
fn otros(cargas: &Map<String, Value>, ident: &str) -> Value {
    let mut ids: Vec<&str> = cargas.keys().map(String::as_str).collect();
    ids.retain(|i| *i != ident);
    ids.sort_unstable();
    ids.into()
}

/// `de_peticion(ident)`: lo que el proxy añade a la línea de una petición. Sin su carga apuntada, la
/// configuración no se sabe y no se inventa.
#[must_use]
pub fn de_peticion(rutas: &RutasBrida, ident: &str) -> Map<String, Value> {
    let cargas = vivas(rutas);
    let mut datos = Map::from_iter([("wired_gib".to_owned(), wired())]);
    if let Some(carga) = cargas.get(ident) {
        let configuracion = carga.get("configuracion").cloned().unwrap_or(Value::Null);
        datos.insert("configuracion".into(), configuracion);
        // La que está en marcha: la instalada puede ser ya otra, y este modelo sigue con la suya hasta que se vuelva a encender.
        let pid = carga.get("pid").and_then(Value::as_u64);
        let pid = pid.and_then(|p| u32::try_from(p).ok());
        if let Some(version) = pid.and_then(|p| version_en_marcha(rutas, p)) {
            datos.insert("version".into(), version.into());
        }
        if json_py::verdadero(carga.get("cambio")) {
            datos.insert("ajustada".into(), true.into());
        }
    }
    datos.insert("con".into(), otros(&cargas, ident));
    datos
}

/// `procesos.version_en_marcha(pid)`: la versión del motor que está corriendo.
#[must_use]
pub fn version_en_marcha(rutas: &RutasBrida, pid: u32) -> Option<String> {
    motor_en_marcha(rutas, pid).map(|(_, version)| version)
}

/// `(carpeta, versión)` del motor que está corriendo, por la carpeta de la que salió su programa: `<motores>/splash/1.9.1/…`.
/// `None` si no se abrió de una carpeta con versión.
#[must_use]
pub fn motor_en_marcha(rutas: &RutasBrida, pid: u32) -> Option<(String, String)> {
    let (_, programa) = crate::libproc::padre_y_ruta(pid)?;
    let raiz = util::realpath(rutas.runtimes());
    let partes: Vec<&str> = programa
        .strip_prefix(&raiz)?
        .strip_prefix('/')?
        .split('/')
        .filter(|p| *p != "versiones")
        .collect();
    let (motor, version) = (partes.first()?, partes.get(1)?);
    (partes.len() > 2 && version.bytes().any(|b| b.is_ascii_digit()))
        .then(|| ((*motor).to_owned(), (*version).to_owned()))
}

/// `agotada(texto)`: si un motor dice en `texto` que se quedó sin memoria.
#[must_use]
pub fn agotada(texto: &str) -> bool {
    AGOTADA.as_ref().is_some_and(|re| re.is_match(texto))
}

/// `tipo_de_fallo(registro)`: por qué no arrancó un motor, según el final de su registro.
#[must_use]
pub fn tipo_de_fallo(registro: &Path) -> Corte {
    if agotada(&cola(registro).unwrap_or_default()) {
        Corte::SinMemoria
    } else {
        Corte::ArranqueFallido
    }
}

/// `cola(ruta)`: el final del registro de un motor, solo lo de su último arranque.
fn cola(ruta: &Path) -> std::io::Result<String> {
    let mut archivo = fs::File::open(ruta)?;
    let largo = i64::try_from(archivo.metadata()?.len()).unwrap_or(i64::MAX);
    archivo.seek(SeekFrom::End(-largo.min(COLA_REGISTRO)))?;
    let mut bytes = Vec::new();
    archivo.read_to_end(&mut bytes)?;
    let texto = String::from_utf8_lossy(&bytes);
    let desde = ["\n=== ", "] sirviendo "]
        .iter()
        .filter_map(|cabecera| texto.rfind(cabecera).map(|i| i + cabecera.len()))
        .max()
        .unwrap_or(0);
    Ok(texto[desde..].to_owned())
}

/// `anotar_corte(ident, tipo, configuracion)`: apunta el corte, o responde `false` si es el mismo de
/// hace menos de diez minutos.
///
/// # Errors
///
/// Si no se puede tomar el turno del registro o escribirlo.
pub fn anotar_corte(
    rutas: &RutasBrida,
    ident: &str,
    corte: Corte,
    configuracion: Option<&Map<String, Value>>,
) -> Result<bool, Error> {
    let ruta = PathBuf::from(rutas.estado("cortes.jsonl"));
    let _turno = Cerrojo::tomar(Path::new(&rutas.estado("cortes.jsonl.lock")))?;
    let ahora = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default();
    let configuracion = configuracion.map_or(Value::Null, |c| Value::Object(c.clone()));
    let previos = fs::read_to_string(&ruta).unwrap_or_default();
    let igual = |linea: &str| {
        let Ok(previo) = serde_json::from_str::<Value>(linea) else {
            return false;
        };
        let ts = previo.get("ts").and_then(Value::as_f64).unwrap_or(0.0);
        previo.get("modelo").and_then(Value::as_str) == Some(ident)
            && previo.get("tipo").and_then(Value::as_str) == Some(corte.nombre())
            && previo.get("configuracion").unwrap_or(&Value::Null) == &configuracion
            && util::reciente(ts, REPETIDO_S, ahora.as_secs_f64())
    };
    if previos.lines().rev().take(RECIENTES).any(igual) {
        return Ok(false);
    }
    let fecha = jiff::ZonedDateTime::now().strftime("%F %T").to_string();
    let entrada = json!({"fecha": fecha, "ts": ahora.as_secs(), "modelo": ident,
        "tipo": corte.nombre(), "configuracion": configuracion,
        "con": otros(&vivas(rutas), ident), "wired_gib": wired()});
    escribir(&ruta, &previos, &format!("{}\n", json_py::volcar(&entrada)))
        .map_err(|causa| Error::io(format!("escribir {}", ruta.display()), causa))?;
    Ok(true)
}

/// Añade `linea`, tras recortar el registro a lo último si pasa del tope. Siempre en 0600.
fn escribir(ruta: &Path, previos: &str, linea: &str) -> std::io::Result<()> {
    if let Some(carpeta) = ruta.parent() {
        fs::create_dir_all(carpeta)?;
    }
    if fs::metadata(ruta).is_ok_and(|m| m.len() > TOPE) {
        let sobra = previos.len().saturating_sub(CONSERVA);
        let corte = previos.as_bytes()[sobra..]
            .iter()
            .position(|b| *b == b'\n')
            .map_or(0, |i| sobra + i + 1);
        let temporal = PathBuf::from(format!("{}.tmp", ruta.display()));
        OpenOptions::new()
            .write(true)
            .create(true)
            .truncate(true)
            .mode(0o600)
            .open(&temporal)?
            .write_all(&previos.as_bytes()[corte..])?;
        fs::rename(&temporal, ruta)?;
    }
    let mut archivo = OpenOptions::new()
        .append(true)
        .create(true)
        .mode(0o600)
        .open(ruta)?;
    archivo.set_permissions(fs::Permissions::from_mode(0o600))?;
    archivo.write_all(linea.as_bytes())
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn el_motivo_sale_solo_del_ultimo_arranque() {
        let ruta = std::env::temp_dir().join(format!("brida-registro-{}.log", std::process::id()));
        let tipo = |texto: &str| {
            fs::write(&ruta, texto).expect("escribir");
            tipo_de_fallo(&ruta)
        };
        assert_eq!(
            tipo("failed to allocate buffer\n\n=== hoy · m · llamacpp ===\nunknown flag\n"),
            Corte::ArranqueFallido
        );
        assert_eq!(
            tipo("[ayer] sirviendo m\nok\n[hoy] sirviendo m\n[METAL] Insufficient Memory\n"),
            Corte::SinMemoria
        );
        fs::remove_file(&ruta).expect("borrar");
        assert_eq!(tipo_de_fallo(&ruta), Corte::ArranqueFallido);
    }

    #[test]
    fn el_registro_se_recorta_por_una_linea_entera_y_queda_privado() {
        let ruta = std::env::temp_dir().join(format!("brida-cortes-{}.jsonl", std::process::id()));
        let previos = "{\"a\": 1}\n".repeat(120_000);
        fs::write(&ruta, &previos).expect("escribir");
        escribir(&ruta, &previos, "{\"b\": 2}\n").expect("anotar");
        let texto = fs::read_to_string(&ruta).expect("leer");
        let modo = fs::metadata(&ruta).expect("metadatos").permissions().mode() & 0o777;
        fs::remove_file(&ruta).expect("borrar");
        assert!(texto.len() < 530_000 && texto.starts_with("{\"a\": 1}\n"));
        assert!(texto.ends_with("{\"b\": 2}\n"));
        assert_eq!(modo, 0o600);
    }
}
