//! El índice de `imagenes-similares` (`_abrir` y las sentencias de `indexar` y `buscar`): la misma
//! base SQLite que el original, con las mismas sentencias en el mismo orden. Antes de pedir nada al
//! servicio se comprueba que la tabla y cada fila tienen la forma que escribe el original; si no, la
//! consulta la resuelve él.

use std::collections::HashMap;
use std::fs;
use std::os::unix::fs::PermissionsExt as _;
use std::time::Duration;

use brida_nucleo::estado::Fallo;
use brida_nucleo::{RutasBrida, util};
use rusqlite::types::ValueRef;
use rusqlite::{Connection, params, params_from_iter};

/// La sentencia de `_abrir`, tal cual (SQLite guarda su texto en `sqlite_master`).
const CREAR: &str = "CREATE TABLE IF NOT EXISTS imagenes (ruta TEXT PRIMARY KEY, ambito TEXT NOT NULL, \
                     firma TEXT NOT NULL, job_id TEXT, tipo TEXT, clave TEXT, vector BLOB, \
                     error INTEGER NOT NULL DEFAULT 0)";
/// `sqlite3.connect(ruta, timeout=10)`.
const ESPERA: Duration = Duration::from_secs(10);

/// Una fila con vector, como la lee `buscar`.
pub(super) struct Fila {
    pub(super) ruta: String,
    pub(super) ambito: String,
    pub(super) job_id: Option<String>,
    pub(super) tipo: Option<String>,
    pub(super) clave: Option<String>,
    pub(super) vector: Vec<f32>,
}

/// Una imagen ya preguntada al servicio, lista para `INSERT OR REPLACE`.
pub(super) struct Nueva<'a> {
    pub(super) ruta: &'a str,
    pub(super) ambito: &'a str,
    pub(super) firma: &'a str,
    pub(super) job_id: Option<&'a str>,
    pub(super) tipo: Option<&'a str>,
    pub(super) clave: Option<&'a str>,
    pub(super) vector: Option<Vec<f32>>,
}

pub(super) struct Indice {
    conexion: Connection,
}

/// `",".join("?" * len(ambitos))`.
fn huecos(ambitos: &[&str]) -> String {
    vec!["?"; ambitos.len()].join(",")
}

/// Un fallo de SQLite: lo que pasaría en el original lo decide él.
fn sql(_: rusqlite::Error) -> Fallo {
    Fallo::Original
}

impl Indice {
    /// `_abrir()`: crea la carpeta y la base (0600 si es nueva) y la tabla si falta. Luego comprueba
    /// la forma de lo que ya había.
    pub(super) fn abrir(rutas: &RutasBrida) -> Result<Self, Fallo> {
        let ruta = rutas.estado("imagenes-similares.sqlite");
        fs::create_dir_all(util::directorio(&ruta)).map_err(|_| Fallo::Original)?;
        // Un enlace (roto o no) lo resuelve el original: `os.path.exists` y SQLite lo siguen.
        let existente = fs::symlink_metadata(&ruta).ok();
        if existente.as_ref().is_some_and(|m| !m.file_type().is_file()) {
            return Err(Fallo::Original);
        }
        let conexion = Connection::open(&ruta).map_err(sql)?;
        conexion.busy_timeout(ESPERA).map_err(sql)?;
        if existente.is_none() {
            fs::set_permissions(&ruta, fs::Permissions::from_mode(0o600))
                .map_err(|_| Fallo::Original)?;
        }
        conexion.execute(CREAR, []).map_err(sql)?;
        let indice = Self { conexion };
        indice.comprobar()?;
        Ok(indice)
    }

    /// La tabla es la de `_abrir` (sin índices ni disparadores propios) y cada fila tiene los tipos
    /// que escribe el original, con vectores de `float` finitos.
    fn comprobar(&self) -> Result<(), Fallo> {
        let esperada = CREAR.replacen("IF NOT EXISTS ", "", 1);
        let mut objetos: Vec<(String, String, Option<String>)> = self
            .conexion
            .prepare("SELECT type, name, sql FROM sqlite_master WHERE tbl_name = 'imagenes'")
            .and_then(|mut s| {
                s.query_map([], |f| Ok((f.get(0)?, f.get(1)?, f.get(2)?)))?
                    .collect()
            })
            .map_err(sql)?;
        objetos.sort();
        let previstos = vec![
            (
                "index".to_owned(),
                "sqlite_autoindex_imagenes_1".to_owned(),
                None,
            ),
            ("table".to_owned(), "imagenes".to_owned(), Some(esperada)),
        ];
        if objetos != previstos {
            return Err(Fallo::Original);
        }
        let mut sentencia = self
            .conexion
            .prepare("SELECT ruta, ambito, firma, job_id, tipo, clave, vector, error FROM imagenes")
            .map_err(sql)?;
        let mut filas = sentencia.query([]).map_err(sql)?;
        while let Some(fila) = filas.next().map_err(sql)? {
            let mut buena = true;
            for i in 0..3 {
                buena &= matches!(fila.get_ref(i), Ok(ValueRef::Text(t)) if std::str::from_utf8(t).is_ok());
            }
            for i in 3..6 {
                buena &= matches!(fila.get_ref(i), Ok(ValueRef::Null))
                    || matches!(fila.get_ref(i), Ok(ValueRef::Text(t)) if std::str::from_utf8(t).is_ok());
            }
            buena &= match fila.get_ref(6) {
                Ok(ValueRef::Null) => true,
                Ok(ValueRef::Blob(b)) => vector(b).is_some(),
                _ => false,
            };
            buena &= matches!(fila.get_ref(7), Ok(ValueRef::Integer(_)));
            if !buena {
                return Err(Fallo::Original);
            }
        }
        Ok(())
    }

    /// `{ruta: firma}` de las filas de esos ámbitos.
    pub(super) fn vistas(&self, ambitos: &[&str]) -> Result<HashMap<String, String>, Fallo> {
        let consulta = format!(
            "SELECT ruta, firma FROM imagenes WHERE ambito IN ({})",
            huecos(ambitos)
        );
        self.conexion
            .prepare(&consulta)
            .and_then(|mut s| {
                s.query_map(params_from_iter(ambitos), |f| Ok((f.get(0)?, f.get(1)?)))?
                    .collect()
            })
            .map_err(sql)
    }

    /// Lo que escribe `indexar`, con las transacciones del original: los borrados van con el primer
    /// lote (o solos, si no hay lotes) y cada lote se confirma por separado.
    pub(super) fn escribir(
        &mut self,
        borrar: &[String],
        lotes: &[Vec<Nueva<'_>>],
    ) -> Result<(), Fallo> {
        let mut borrados = !borrar.is_empty();
        let mut pendientes: Vec<&[Nueva<'_>]> = lotes.iter().map(Vec::as_slice).collect();
        if pendientes.is_empty() {
            pendientes.push(&[]);
        }
        for lote in pendientes {
            if !borrados && lote.is_empty() {
                continue;
            }
            let transaccion = self.conexion.transaction().map_err(sql)?;
            if borrados {
                for ruta in borrar {
                    transaccion
                        .execute("DELETE FROM imagenes WHERE ruta = ?", [ruta])
                        .map_err(sql)?;
                }
                borrados = false;
            }
            for nueva in lote {
                let bytes = nueva
                    .vector
                    .as_ref()
                    .map(|v| v.iter().flat_map(|x| x.to_le_bytes()).collect::<Vec<u8>>());
                let error = i64::from(nueva.vector.is_none());
                transaccion
                    .execute(
                        "INSERT OR REPLACE INTO imagenes VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
                        params![
                            nueva.ruta,
                            nueva.ambito,
                            nueva.firma,
                            nueva.job_id,
                            nueva.tipo,
                            nueva.clave,
                            bytes,
                            error
                        ],
                    )
                    .map_err(sql)?;
            }
            transaccion.commit().map_err(sql)?;
        }
        Ok(())
    }

    /// `SELECT COUNT(*) FROM imagenes WHERE vector IS NOT NULL`.
    pub(super) fn contar(&self) -> Result<i64, Fallo> {
        self.conexion
            .query_row(
                "SELECT COUNT(*) FROM imagenes WHERE vector IS NOT NULL",
                [],
                |f| f.get(0),
            )
            .map_err(sql)
    }

    /// Las filas con vector de esos ámbitos, en el orden en que las da SQLite.
    pub(super) fn filas(&self, ambitos: &[&str]) -> Result<Vec<Fila>, Fallo> {
        let consulta = format!(
            "SELECT ruta, ambito, job_id, tipo, clave, vector FROM imagenes WHERE vector IS NOT NULL \
             AND ambito IN ({})",
            huecos(ambitos)
        );
        let mut sentencia = self.conexion.prepare(&consulta).map_err(sql)?;
        let filas = sentencia
            .query_map(params_from_iter(ambitos), |f| {
                Ok((
                    f.get::<_, String>(0)?,
                    f.get::<_, String>(1)?,
                    f.get::<_, Option<String>>(2)?,
                    f.get::<_, Option<String>>(3)?,
                    f.get::<_, Option<String>>(4)?,
                    f.get::<_, Vec<u8>>(5)?,
                ))
            })
            .and_then(Iterator::collect::<Result<Vec<_>, _>>)
            .map_err(sql)?;
        filas
            .into_iter()
            .map(|(ruta, ambito, job_id, tipo, clave, blob)| {
                // INFALLIBLE: `comprobar` ya vio cada vector y los nuevos los escribe este port.
                let vector = vector(&blob).ok_or(Fallo::Original)?;
                Ok(Fila {
                    ruta,
                    ambito,
                    job_id,
                    tipo,
                    clave,
                    vector,
                })
            })
            .collect()
    }
}

/// `array("f").frombytes(blob)`: `float` en el orden de bytes del equipo. `None` si el tamaño no es
/// múltiplo de 4 (el original lanza), si está vacío (su similitud sería el entero 0) o si algún
/// valor no es finito.
fn vector(blob: &[u8]) -> Option<Vec<f32>> {
    let (trozos, resto) = blob.as_chunks::<4>();
    if trozos.is_empty() || !resto.is_empty() {
        return None;
    }
    let valores: Vec<f32> = trozos.iter().map(|t| f32::from_le_bytes(*t)).collect();
    valores.iter().all(|x| x.is_finite()).then_some(valores)
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn la_tabla_guardada_es_la_del_original() {
        let conexion = Connection::open_in_memory().expect("memoria");
        conexion.execute(CREAR, []).expect("tabla");
        let guardada: String = conexion
            .query_row(
                "SELECT sql FROM sqlite_master WHERE name = 'imagenes'",
                [],
                |f| f.get(0),
            )
            .expect("sql");
        assert_eq!(guardada, CREAR.replacen("IF NOT EXISTS ", "", 1));
        assert_eq!(huecos(&["a", "a"]), "?,?");
    }

    #[test]
    fn un_vector_guardado_se_lee_como_array_f() {
        assert_eq!(vector(&1.5_f32.to_le_bytes()), Some(vec![1.5]));
        assert_eq!(vector(&[]), None);
        assert_eq!(vector(&[0, 0, 0]), None);
        assert_eq!(vector(&f32::NAN.to_le_bytes()), None);
    }
}
