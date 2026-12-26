//! `brida_mcp/auditoria.py`: una línea JSON por evento, con argumentos y detalles redactados, en un
//! registro `0600` que rota a los 5 MiB y conserva cinco copias.

use std::fs::{self, OpenOptions};
use std::io::{self, Write as _};
use std::os::unix::fs::{DirBuilderExt as _, OpenOptionsExt as _};
use std::path::{Path, PathBuf};

use brida_nucleo::json_py::{self, verdadero};
use serde_json::{Map, Value};

use super::Reloj;
use super::nucleo::Causa;
use super::redaccion::redactar;

/// `LIMITE_ROTACION_BYTES`.
const LIMITE_ROTACION_BYTES: u64 = 5 * 1024 * 1024;
/// `COPIAS_ROTACION`.
const COPIAS_ROTACION: u32 = 5;

/// Un evento: lo que recibe `Auditoria.registrar`.
#[derive(Debug, Default)]
pub(super) struct Evento<'a> {
    pub(super) herramienta: Value,
    pub(super) nivel: Value,
    pub(super) argumentos: Value,
    pub(super) estado: &'a str,
    /// Por qué no se hizo.
    pub(super) causa: Option<Causa>,
    pub(super) detalle: Option<Value>,
    pub(super) resumen: Option<Value>,
    pub(super) confirmado_por: Option<&'a str>,
    pub(super) confirmacion_id: Option<String>,
}

/// `Auditoria`.
pub(super) struct Auditoria {
    ruta: PathBuf,
    ahora: Reloj,
}

impl std::fmt::Debug for Auditoria {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Auditoria")
            .field("ruta", &self.ruta)
            .finish_non_exhaustive()
    }
}

impl Auditoria {
    pub(super) fn new(ruta: PathBuf, ahora: Reloj) -> Self {
        Self { ruta, ahora }
    }

    /// `registrar(...)`.
    ///
    /// # Errors
    ///
    /// Los de crear la carpeta, rotar o escribir (el `OSError` del original).
    pub(super) fn registrar(&self, evento: Evento<'_>) -> io::Result<()> {
        let opcional = |valor: Option<Value>| match valor {
            Some(v) if verdadero(Some(&v)) => redactar(&v),
            _ => Value::Null,
        };
        let argumentos = if verdadero(Some(&evento.argumentos)) {
            redactar(&evento.argumentos)
        } else {
            Value::Object(Map::new())
        };
        let mut linea = Map::new();
        linea.insert("ts".to_owned(), Value::from(marca_utc((self.ahora)())));
        linea.insert("herramienta".to_owned(), evento.herramienta);
        linea.insert("nivel".to_owned(), evento.nivel);
        linea.insert("argumentos".to_owned(), argumentos);
        linea.insert("estado".to_owned(), Value::from(evento.estado));
        linea.insert(
            "causa".to_owned(),
            evento
                .causa
                .map_or(Value::Null, |causa| Value::from(causa.valor())),
        );
        linea.insert("detalle".to_owned(), opcional(evento.detalle));
        linea.insert("resumen".to_owned(), opcional(evento.resumen));
        linea.insert(
            "confirmado_por".to_owned(),
            evento.confirmado_por.map_or(Value::Null, Value::from),
        );
        linea.insert(
            "confirmacion_id".to_owned(),
            evento.confirmacion_id.map_or(Value::Null, Value::from),
        );
        if let Some(carpeta) = self.ruta.parent() {
            crear_carpeta_privada(carpeta)?;
        }
        self.rotar_si_hace_falta()?;
        let mut archivo = OpenOptions::new()
            .append(true)
            .create(true)
            .mode(0o600)
            .open(&self.ruta)?;
        archivo.write_all(format!("{}\n", json_py::volcar(&Value::Object(linea))).as_bytes())
    }

    /// `_rotar_si_hace_falta()`: al llegar al límite, `.4`→`.5`, …, `.1`→`.2` y el actual a `.1`.
    fn rotar_si_hace_falta(&self) -> io::Result<()> {
        match fs::metadata(&self.ruta) {
            Ok(m) if m.len() >= LIMITE_ROTACION_BYTES => {}
            Err(e) if e.kind() != io::ErrorKind::NotFound => return Err(e),
            _ => return Ok(()),
        }
        let copia = |n: u32| {
            let mut nombre = self.ruta.as_os_str().to_owned();
            nombre.push(format!(".{n}"));
            PathBuf::from(nombre)
        };
        for numero in (2..=COPIAS_ROTACION).rev() {
            let anterior = copia(numero - 1);
            if anterior.exists() {
                fs::rename(&anterior, copia(numero))?;
            }
        }
        fs::rename(&self.ruta, copia(1))
    }
}

/// `Path.mkdir(mode=0o700, parents=True, exist_ok=True)`: las carpetas de encima con los permisos
/// por defecto y la última con `0700` (menos la máscara), como en Python.
pub(super) fn crear_carpeta_privada(carpeta: &Path) -> io::Result<()> {
    if carpeta.is_dir() {
        return Ok(());
    }
    if let Some(padre) = carpeta.parent().filter(|p| !p.as_os_str().is_empty()) {
        fs::create_dir_all(padre)?;
    }
    match fs::DirBuilder::new().mode(0o700).create(carpeta) {
        Err(e) if e.kind() == io::ErrorKind::AlreadyExists && carpeta.is_dir() => Ok(()),
        otro => otro,
    }
}

/// `datetime.fromtimestamp(t, timezone.utc).isoformat(timespec="seconds")`: el instante redondeado
/// al microsegundo (empates al par) y truncado al segundo.
pub(super) fn marca_utc(segundos: f64) -> String {
    let micro = (segundos * 1e6).round_ties_even();
    format!("{:.0}", (micro / 1e6).floor())
        .parse::<i64>()
        .ok()
        .and_then(|s| jiff::Timestamp::from_second(s).ok())
        .map_or_else(String::new, |t| {
            t.strftime("%Y-%m-%dT%H:%M:%S+00:00").to_string()
        })
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn marca_en_utc_al_segundo() {
        assert_eq!(marca_utc(1_765_800_000.25), "2025-12-15T12:00:00+00:00");
        assert_eq!(
            marca_utc(1_765_800_000.999_999_7),
            "2025-12-15T12:00:01+00:00"
        );
    }
}
