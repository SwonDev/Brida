//! El historial de uso agregado por hora, modelo, motor, versión e instancia
//! (`gestor_modelos/historial.py`). Resume en SQLite (`historial.sqlite3`, 0600) las peticiones de
//! `peticiones.jsonl` que escribe el proxy de cada gestor, sin texto: sumas y cuentas por hora.
//!
//! Cada hora se guarda como el instante UTC en que empezó en este Mac, con su «Z»; las de antes, en
//! hora local y sin «Z», las pasa [`migrar`] al abrir la base.
//!
//! Aquí está lo que usa `modelos-control uso`: [`Historial::ingerir`], [`Historial::consultar`],
//! [`Historial::cache`] y [`Historial::regresiones`]. `prometheus()` sigue en Python.
//!
//! Los errores: [`Fallo::Original`] cuando el original debe responder y aún no se ha escrito nada
//! que el original vaya a repetir; [`Fallo::Excepcion`] si algo falla después de guardar en SQLite
//! (el cursor), donde ya no se puede devolver la orden.

use std::collections::{BTreeMap, HashMap};
use std::fs::{self, OpenOptions};
use std::io::{BufReader, Seek as _, SeekFrom};
use std::os::unix::fs::{MetadataExt as _, OpenOptionsExt as _};
use std::path::Path;
use std::time::Duration;

use rusqlite::Connection;
use serde_json::{Map, Value};

use crate::estado::Fallo;
use crate::memoria::exacto;
use crate::{Cerrojo, RutasBrida, json_py, util};

/// Líneas que lee cada pasada, como mucho.
const MAX_LINEAS: usize = 200_000;
/// Puntos de tasa de aciertos que tiene que perder la caché al cambiar de versión para avisar.
const CAIDA_CACHE: f64 = 0.20;
/// Cuánto tiene que subir además la espera hasta la primera palabra: es lo que nota la persona.
const MAS_ESPERA: f64 = 1.3;
/// Peticiones que necesita una versión para poder compararla.
const MIN_PETICIONES: i64 = 20;
/// El último segundo de 9999: más allá, `time.localtime` y `strftime` del original no coinciden.
const ULTIMO_SEGUNDO: i64 = 253_402_300_799;
/// Cómo se guarda una hora: el instante UTC en que empezó la hora local.
const UTC: &str = "%Y-%m-%dT%H:%MZ";

/// El esquema del original, tal cual.
const ESQUEMA: &str = "
CREATE TABLE IF NOT EXISTS horas (
  hora TEXT NOT NULL, modelo TEXT NOT NULL, motor TEXT NOT NULL, version TEXT NOT NULL, instancia TEXT NOT NULL,
  peticiones INTEGER NOT NULL DEFAULT 0, stream INTEGER NOT NULL DEFAULT 0,
  prompt_tokens INTEGER NOT NULL DEFAULT 0, completion_tokens INTEGER NOT NULL DEFAULT 0,
  con_cache INTEGER NOT NULL DEFAULT 0, prompt_tokens_con_cache INTEGER NOT NULL DEFAULT 0,
  cached_tokens INTEGER NOT NULL DEFAULT 0,
  ttft_n INTEGER NOT NULL DEFAULT 0, ttft_s REAL NOT NULL DEFAULT 0, ttft_max_s REAL NOT NULL DEFAULT 0,
  prefill_n INTEGER NOT NULL DEFAULT 0, prefill_s REAL NOT NULL DEFAULT 0, prefill_tokens INTEGER NOT NULL DEFAULT 0,
  decode_n INTEGER NOT NULL DEFAULT 0, decode_tokens INTEGER NOT NULL DEFAULT 0, decode_s REAL NOT NULL DEFAULT 0,
  total_s REAL NOT NULL DEFAULT 0,
  PRIMARY KEY (hora, modelo, motor, version, instancia)
);
";

const INSERTAR: &str =
    "INSERT OR IGNORE INTO horas (hora, modelo, motor, version, instancia) VALUES (?,?,?,?,?)";
/// Las filas que siguen en hora local, en el orden en que se apuntaron.
const LEER_LOCALES: &str = "SELECT hora, modelo, motor, version, instancia, peticiones, stream, prompt_tokens,
    completion_tokens, con_cache, prompt_tokens_con_cache, cached_tokens, ttft_n, ttft_s, ttft_max_s, prefill_n,
    prefill_s, prefill_tokens, decode_n, decode_tokens, decode_s, total_s
    FROM horas WHERE hora NOT LIKE '%Z' ORDER BY rowid";
const SUMAR: &str = "UPDATE horas SET peticiones=peticiones+?, stream=stream+?, prompt_tokens=prompt_tokens+?,
                             completion_tokens=completion_tokens+?, con_cache=con_cache+?,
                             prompt_tokens_con_cache=prompt_tokens_con_cache+?, cached_tokens=cached_tokens+?,
                             ttft_n=ttft_n+?, ttft_s=ttft_s+?, ttft_max_s=MAX(ttft_max_s, ?), prefill_n=prefill_n+?,
                             prefill_s=prefill_s+?, prefill_tokens=prefill_tokens+?, decode_n=decode_n+?,
                             decode_tokens=decode_tokens+?, decode_s=decode_s+?, total_s=total_s+?
                             WHERE hora=? AND modelo=? AND motor=? AND version=? AND instancia=?";

/// Hora, modelo, motor, versión e instancia de una fila agregada.
type Clave = (String, String, String, String, String);

/// Las sumas de una hora en el orden de las columnas del `UPDATE`.
#[derive(Default)]
struct Sumas {
    peticiones: i64,
    stream: i64,
    prompt_tokens: i64,
    completion_tokens: i64,
    con_cache: i64,
    prompt_tokens_con_cache: i64,
    cached_tokens: i64,
    ttft_n: i64,
    ttft_s: f64,
    ttft_max_s: f64,
    prefill_n: i64,
    prefill_s: f64,
    prefill_tokens: i64,
    decode_n: i64,
    decode_tokens: i64,
    decode_s: f64,
    total_s: f64,
}

/// Un número de SQLite como lo recibe Python: `int` o `float`.
#[derive(Clone, Copy)]
enum Num {
    Entero(i64),
    Real(f64),
}

impl Num {
    fn json(self) -> Value {
        match self {
            Self::Entero(n) => Value::from(n),
            Self::Real(x) => real(x),
        }
    }

    fn es_cero(self) -> bool {
        match self {
            Self::Entero(n) => n == 0,
            Self::Real(x) => x == 0.0,
        }
    }

    /// El flotante que usa la división de Python; `Err(Original)` si el entero no es exacto en `f64`.
    fn flotante(self) -> Result<f64, Fallo> {
        match self {
            Self::Entero(n) => exacto(n).ok_or(Fallo::Original),
            Self::Real(x) => Ok(x),
        }
    }
}

/// Un flotante como valor JSON; uno no finito solo lo escribe el original.
fn real(x: f64) -> Value {
    serde_json::Number::from_f64(x).map_or(Value::Null, Value::Number)
}

/// Una fila de `consultar()`, con las claves del original en su orden.
pub type FilaUso = Map<String, Value>;

/// Cómo agrupa `consultar()`: por hora o por día.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[non_exhaustive]
pub enum Por {
    /// Una fila por hora (`--por hora`, por defecto).
    Hora,
    /// Una fila por día (`--por dia`).
    Dia,
}

/// Las rutas del historial dentro de la carpeta de estado.
#[derive(Debug)]
pub struct Historial {
    db: String,
    peticiones: String,
    cursor: String,
    versiones: String,
}

impl Historial {
    /// El historial de la carpeta de estado de `rutas` (`rutas.estado(…)`, como el original).
    #[must_use]
    pub fn de(rutas: &RutasBrida) -> Self {
        Self {
            db: rutas.estado("historial.sqlite3"),
            peticiones: rutas.estado("peticiones.jsonl"),
            cursor: rutas.estado("historial.cursor.json"),
            versiones: rutas.estado("versiones.json"),
        }
    }

    /// `ingerir()`: resume en SQLite las peticiones nuevas de `peticiones.jsonl` y guarda el cursor. El registro se recorta
    /// quedándose con su final: entonces se sigue detrás de la última petición contada ([`donde_seguir`]). De uno en uno: dos
    /// a la vez contarían lo mismo.
    ///
    /// # Errors
    ///
    /// [`Fallo::Original`] antes de escribir nada si una línea, el cursor o las versiones solo los trata igual el original, si
    /// falta corregir lo contado de más (`_corregir` y `_sin_la_entrada_doble`, que solo se hacen una vez) o si SQLite falla. [`Fallo::Excepcion`] si
    /// falla el cursor después de guardar en SQLite.
    pub fn ingerir(&self, ahora: f64) -> Result<(), Fallo> {
        if !Path::new(&self.peticiones).exists() {
            return Ok(());
        }
        let _turno = Cerrojo::tomar(Path::new(&format!("{}.lock", self.cursor)))
            .map_err(|_| Fallo::Original)?;
        let mut cur = leer_cursor(&self.cursor)?;
        if !cur.contains_key("entrada_revisada") {
            return Err(Fallo::Original);
        }
        let exacto = match cur.shift_remove("exacto_desde") {
            None => return Err(Fallo::Original),
            // El de antes, en hora local.
            Some(Value::String(hora)) if !hora.is_empty() && !hora.ends_with('Z') => {
                Value::from(hora_local_a_utc(&hora)?)
            }
            Some(otro) => otro,
        };
        let versiones = versiones(&self.versiones)?;
        let archivo = fs::File::open(&self.peticiones).map_err(|_| Fallo::Original)?;
        let st = archivo.metadata().map_err(|_| Fallo::Original)?;
        let mut lector = BufReader::new(archivo);
        let pos = donde_seguir(&cur, &mut lector, st.ino(), st.len())?;
        lector
            .seek(SeekFrom::Start(pos))
            .map_err(|_| Fallo::Original)?;
        let leido = resumir(&mut lector, pos, &versiones, ahora)?;
        if !leido.filas.is_empty() {
            self.guardar(&leido.filas)?;
        }
        let mut nuevo = Map::new();
        nuevo.insert("inodo".to_owned(), Value::from(st.ino()));
        nuevo.insert("pos".to_owned(), Value::from(leido.pos));
        let ultima = leido.ultima.or_else(|| cur.shift_remove("ultima"));
        nuevo.insert("ultima".to_owned(), ultima.unwrap_or(Value::Null));
        nuevo.insert("exacto_desde".to_owned(), exacto);
        nuevo.insert("entrada_revisada".to_owned(), Value::Bool(true));
        util::guardar_json(Path::new(&self.cursor), &Value::Object(nuevo), Some(0o600))
            .map_err(|_| Fallo::excepcion())
    }

    /// `exacto_desde()`: la primera hora local con las cifras seguras; `None` si lo son todas. Antes puede haber peticiones contadas
    /// dos veces.
    ///
    /// # Errors
    ///
    /// [`Fallo::Original`] si el cursor solo lo lee el original.
    pub fn exacto_desde(&self) -> Result<Option<String>, Fallo> {
        let cursor = leer_cursor(&self.cursor)?;
        match cursor.get("exacto_desde").and_then(Value::as_str) {
            None | Some("") => Ok(None),
            Some(hora) if hora.ends_with('Z') => hora_guardada_a_local(hora).map(Some),
            Some(hora) => Ok(Some(hora.to_owned())),
        }
    }

    /// `_conexion()` y la transacción de `ingerir()`.
    fn guardar(&self, filas: &[(Clave, Sumas)]) -> Result<(), Fallo> {
        let mut conexion = self.conexion()?;
        let transaccion = conexion.transaction().map_err(|_| Fallo::Original)?;
        for (clave, sumas) in filas {
            acumular_fila(&transaccion, clave, sumas).map_err(|_| Fallo::Original)?;
        }
        transaccion.commit().map_err(|_| Fallo::Original)
    }

    /// `_conexion()`: crea la base con 0600 si no existe, el esquema si falta y pasa a UTC las horas locales.
    fn conexion(&self) -> Result<Connection, Fallo> {
        let ruta = Path::new(&self.db);
        if !ruta.exists() {
            if let Some(carpeta) = ruta.parent() {
                let _ = fs::create_dir_all(carpeta);
            }
            let _ = OpenOptions::new()
                .write(true)
                .create(true)
                .truncate(false)
                .mode(0o600)
                .open(ruta);
        }
        let mut conexion = Connection::open(ruta).map_err(|_| Fallo::Original)?;
        conexion
            .busy_timeout(Duration::from_secs(10))
            .map_err(|_| Fallo::Original)?;
        conexion
            .execute_batch(ESQUEMA)
            .map_err(|_| Fallo::Original)?;
        migrar(&mut conexion, &self.db)?;
        Ok(conexion)
    }

    /// `consultar(dias, modelo, motor, por)`: filas por hora o por día desde hace `dias`.
    ///
    /// # Errors
    ///
    /// [`Fallo::Original`] si SQLite falla o devuelve algo que solo el original escribiría igual.
    /// Devolver la orden aquí es seguro aunque `ingerir()` ya haya guardado: el cursor avanzó y el
    /// original no vuelve a sumar lo mismo.
    pub fn consultar(
        &self,
        dias: f64,
        modelo: Option<&str>,
        motor: Option<&str>,
        por: Por,
        ahora: f64,
    ) -> Result<Vec<FilaUso>, Fallo> {
        if !Path::new(&self.db).exists() {
            return Ok(Vec::new());
        }
        let desde = primera_hora(dias, ahora)?;
        let consulta = format!(
            "SELECT hora, modelo, motor, version, SUM(peticiones) peticiones, SUM(prompt_tokens) prompt_tokens,
            SUM(completion_tokens) completion_tokens, SUM(cached_tokens) cached_tokens, SUM(con_cache) con_cache,
            SUM(prompt_tokens_con_cache) prompt_tokens_con_cache, SUM(ttft_n) ttft_n, SUM(ttft_s) ttft_s,
            MAX(ttft_max_s) ttft_max_s, SUM(prefill_n) prefill_n, SUM(prefill_s) prefill_s,
            SUM(prefill_tokens) prefill_tokens, SUM(decode_tokens) decode_tokens, SUM(decode_s) decode_s
            FROM horas WHERE hora >= ? AND hora LIKE '%Z' {} {}
            GROUP BY hora, modelo, motor, version ORDER BY hora, modelo, motor, version",
            if modelo.is_some() { "AND modelo = ?" } else { "" },
            if motor.is_some() { "AND motor = ?" } else { "" },
        );
        let argumentos: Vec<&str> = std::iter::once(desde.as_str())
            .chain(modelo)
            .chain(motor)
            .collect();
        let conexion = self.conexion()?;
        let mut sentencia = conexion.prepare(&consulta).map_err(|_| Fallo::Original)?;
        let mut filas = sentencia
            .query(rusqlite::params_from_iter(argumentos))
            .map_err(|_| Fallo::Original)?;
        let mut acumuladas: BTreeMap<(String, String, String, String), Periodo> = BTreeMap::new();
        while let Some(fila) = filas.next().map_err(|_| Fallo::Original)? {
            let hora: String = fila.get(0).map_err(|_| Fallo::Original)?;
            let modelo_fila: String = fila.get(1).map_err(|_| Fallo::Original)?;
            let motor_fila: String = fila.get(2).map_err(|_| Fallo::Original)?;
            let version: String = fila.get(3).map_err(|_| Fallo::Original)?;
            let nueva = Periodo {
                peticiones: entero_celda(fila, 4)?,
                prompt_tokens: entero_celda(fila, 5)?,
                completion_tokens: entero_celda(fila, 6)?,
                cached_tokens: entero_celda(fila, 7)?,
                con_cache: entero_celda(fila, 8)?,
                prompt_tokens_con_cache: entero_celda(fila, 9)?,
                ttft_n: entero_celda(fila, 10)?,
                ttft_s: real_celda(fila, 11)?,
                ttft_max_s: real_celda(fila, 12)?,
                prefill_n: entero_celda(fila, 13)?,
                prefill_s: real_celda(fila, 14)?,
                prefill_tokens: entero_celda(fila, 15)?,
                decode_tokens: entero_celda(fila, 16)?,
                decode_s: real_celda(fila, 17)?,
            };
            let mut periodo = hora_guardada_a_local(&hora)?;
            periodo.truncate(if por == Por::Dia { 10 } else { 13 });
            let clave = (periodo, modelo_fila, motor_fila, version);
            match acumuladas.entry(clave) {
                std::collections::btree_map::Entry::Vacant(v) => {
                    v.insert(nueva);
                }
                std::collections::btree_map::Entry::Occupied(mut o) => {
                    acumular(o.get_mut(), &nueva)?;
                }
            }
        }
        let mut resultado = Vec::with_capacity(acumuladas.len());
        for ((periodo, modelo, motor, version), p) in &acumuladas {
            resultado.push(derivar(p, periodo, modelo, motor, version)?);
        }
        Ok(resultado)
    }

    /// `cache(dias)`: la tasa de aciertos de la caché de prompts por modelo, motor y versión.
    ///
    /// # Errors
    ///
    /// Los de [`Historial::consultar`].
    pub fn cache(&self, dias: f64, ahora: f64) -> Result<Vec<Map<String, Value>>, Fallo> {
        let mut grupos: Vec<((String, String, String), Vec<FilaUso>)> = Vec::new();
        for fila in self.consultar(dias, None, None, Por::Dia, ahora)? {
            let clave = (
                texto(&fila, "modelo"),
                texto(&fila, "motor"),
                texto(&fila, "version"),
            );
            match grupos.iter_mut().find(|(k, _)| *k == clave) {
                Some((_, fs)) => fs.push(fila),
                None => grupos.push((clave, vec![fila])),
            }
        }
        let mut resultado = Vec::new();
        for ((modelo, motor, version), fs) in grupos {
            let (mut peticiones, mut informadas, mut cached, mut base) =
                (0_i64, 0_i64, 0_i64, 0_i64);
            for f in &fs {
                let pet = entero(f.get("peticiones"))?;
                peticiones = peticiones.checked_add(pet).ok_or(Fallo::Original)?;
                let informa = f
                    .get("informa_cache")
                    .and_then(Value::as_f64)
                    .unwrap_or(0.0);
                let producto = informa * exacto(pet).ok_or(Fallo::Original)?;
                informadas = informadas
                    .checked_add(a_entero(producto.round_ties_even())?)
                    .ok_or(Fallo::Original)?;
                cached = cached
                    .checked_add(entero(f.get("cached_tokens"))?)
                    .ok_or(Fallo::Original)?;
                base = base
                    .checked_add(entero(f.get("prompt_tokens_con_cache"))?)
                    .ok_or(Fallo::Original)?;
            }
            let tasa = if base == 0 {
                Value::Null
            } else {
                cociente(Num::Entero(cached), Num::Entero(base))?
            };
            let periodos = fs.iter().map(|f| texto(f, "periodo"));
            let desde = periodos.clone().min().unwrap_or_default();
            let hasta = periodos.max().unwrap_or_default();
            let mut fila = Map::new();
            fila.insert("modelo".to_owned(), Value::String(modelo));
            fila.insert("motor".to_owned(), Value::String(motor));
            fila.insert("version".to_owned(), Value::String(version));
            fila.insert("peticiones".to_owned(), Value::from(peticiones));
            fila.insert("informa_cache".to_owned(), Value::Bool(informadas > 0));
            fila.insert("tasa_cache".to_owned(), tasa);
            fila.insert("ttft_medio_s".to_owned(), espera(&fs)?);
            fila.insert("mas_lento".to_owned(), Value::Bool(false));
            fila.insert("desde".to_owned(), Value::String(desde));
            fila.insert("hasta".to_owned(), Value::String(hasta));
            resultado.push(fila);
        }
        for (_, despues) in caidas(&resultado)? {
            if let Some(fila) = resultado.get_mut(despues) {
                fila.insert("mas_lento".to_owned(), Value::Bool(true));
            }
        }
        Ok(resultado)
    }

    /// `regresiones()`: avisos, sin acciones, de los modelos que tardan más en contestar desde la
    /// última versión de su motor (en los últimos 30 días).
    ///
    /// # Errors
    ///
    /// Los de [`Historial::consultar`].
    pub fn regresiones(&self, ahora: f64) -> Result<Vec<String>, Fallo> {
        let filas = self.cache(30.0, ahora)?;
        caidas(&filas)?
            .into_iter()
            .map(|(antes, despues)| {
                let (a, d) = (&filas[antes], &filas[despues]);
                Ok(format!(
                    "{} tarda más en empezar a contestar con {} {}: {:.1} s de media, antes {:.1} s con la {}",
                    texto(d, "modelo"),
                    texto(d, "motor"),
                    texto(d, "version"),
                    decimal(d, "ttft_medio_s").ok_or(Fallo::Original)?,
                    decimal(a, "ttft_medio_s").ok_or(Fallo::Original)?,
                    texto(a, "version"),
                ))
            })
            .collect()
    }
}

/// `_espera()`: los segundos hasta la primera palabra, de media por petición.
fn espera(filas: &[FilaUso]) -> Result<Value, Fallo> {
    let (mut suma, mut peticiones) = (0.0, 0_i64);
    for f in filas {
        let Some(media) = decimal(f, "ttft_medio_s") else {
            continue;
        };
        let pet = entero(f.get("peticiones"))?;
        suma += media * exacto(pet).ok_or(Fallo::Original)?;
        peticiones = peticiones.checked_add(pet).ok_or(Fallo::Original)?;
    }
    if peticiones == 0 {
        return Ok(Value::Null);
    }
    cociente(Num::Real(suma), Num::Entero(peticiones))
}

/// `_caidas()`: (versión anterior, versión de ahora), por su posición, de los modelos que de verdad
/// van más lentos desde que cambió su motor. Un cambio de modelos o de tareas mueve la caché de un
/// día para otro: se exige que la espera también suba, que dure más de un día y que el modelo siga
/// usando ese motor.
fn caidas(filas: &[FilaUso]) -> Result<Vec<(usize, usize)>, Fallo> {
    let mut por: Vec<((String, String), Vec<usize>)> = Vec::new();
    for (i, f) in filas.iter().enumerate() {
        if decimal(f, "tasa_cache").is_none()
            || decimal(f, "ttft_medio_s").is_none()
            || entero(f.get("peticiones"))? < MIN_PETICIONES
        {
            continue;
        }
        let clave = (texto(f, "modelo"), texto(f, "motor"));
        match por.iter_mut().find(|(k, _)| *k == clave) {
            Some((_, indices)) => indices.push(i),
            None => por.push((clave, vec![i])),
        }
    }
    let mut resultado = Vec::new();
    for ((modelo, _), mut indices) in por {
        indices.sort_by_key(|&i| texto(&filas[i], "hasta"));
        let [.., antes, despues] = indices[..] else {
            continue;
        };
        let (a, d) = (&filas[antes], &filas[despues]);
        let ultimo = filas
            .iter()
            .filter(|f| texto(f, "modelo") == modelo)
            .map(|f| texto(f, "hasta"))
            .max()
            .unwrap_or_default();
        let (Some(tasa_a), Some(tasa_d), Some(espera_a), Some(espera_d)) = (
            decimal(a, "tasa_cache"),
            decimal(d, "tasa_cache"),
            decimal(a, "ttft_medio_s"),
            decimal(d, "ttft_medio_s"),
        ) else {
            continue;
        };
        if tasa_a - tasa_d >= CAIDA_CACHE
            && texto(d, "desde") < texto(d, "hasta")
            && texto(d, "hasta") == ultimo
            && espera_d >= espera_a * MAS_ESPERA
        {
            resultado.push((antes, despues));
        }
    }
    Ok(resultado)
}

/// Un número de una fila, si lo tiene.
fn decimal(fila: &FilaUso, clave: &str) -> Option<f64> {
    fila.get(clave).and_then(Value::as_f64)
}

/// El texto de una clave de una fila (siempre un texto: sale de una columna `TEXT`).
fn texto(fila: &Map<String, Value>, clave: &str) -> String {
    fila.get(clave)
        .and_then(Value::as_str)
        .unwrap_or_default()
        .to_owned()
}

/// Un entero de una fila, o 0 si es `None` (`valor or 0`); un flotante solo lo suma el original.
fn entero(valor: Option<&Value>) -> Result<i64, Fallo> {
    match valor {
        None | Some(Value::Null) => Ok(0),
        Some(Value::Number(n)) => n.as_i64().ok_or(Fallo::Original),
        Some(_) => Err(Fallo::Original),
    }
}

/// Un flotante ya entero como `i64`, si cabe.
fn a_entero(x: f64) -> Result<i64, Fallo> {
    let texto = format!("{x:.0}");
    texto.parse().map_err(|_| Fallo::Original)
}

/// `round(a / b, 3)` de `_derivar` con `b` distinto de cero.
fn cociente(a: Num, b: Num) -> Result<Value, Fallo> {
    let x = a.flotante()? / b.flotante()?;
    if !x.is_finite() {
        return Err(Fallo::Original);
    }
    Ok(real(json_py::redondear(x, 3)))
}

/// `d(a, b)` de `_derivar`: `None` si `b` es cero.
fn dividir(a: Num, b: Num) -> Result<Value, Fallo> {
    if b.es_cero() {
        Ok(Value::Null)
    } else {
        cociente(a, b)
    }
}

/// `_local_a_utc()`: la marca UTC de una hora local sin zona (`AAAA-MM-DDTHH`) del huso de este Mac. Como `mktime`
/// con `tm_isdst = -1`, una hora repetida o que no existe toma el desfase anterior al cambio.
fn hora_local_a_utc(hora: &str) -> Result<String, Fallo> {
    let (dia, horas) = hora
        .split_once('T')
        .filter(|_| hora.len() == 13)
        .ok_or(Fallo::Original)?;
    let dia: jiff::civil::Date = dia.parse().map_err(|_| Fallo::Original)?;
    let horas: i8 = horas.parse().map_err(|_| Fallo::Original)?;
    if !(0..=23).contains(&horas) {
        return Err(Fallo::Original);
    }
    civil_a_utc(dia.at(horas, 0, 0, 0))
}

/// La marca UTC de una fecha y hora civiles de este Mac.
fn civil_a_utc(civil: jiff::civil::DateTime) -> Result<String, Fallo> {
    let instante = jiff::tz::TimeZone::system()
        .to_ambiguous_timestamp(civil)
        .compatible()
        .map_err(|_| Fallo::Original)?;
    Ok(instante.strftime(UTC).to_string())
}

/// `_hora_local()`: la hora local (`AAAA-MM-DDTHH`) de una hora guardada, que es como se enseña.
fn hora_guardada_a_local(hora: &str) -> Result<String, Fallo> {
    let instante: jiff::Timestamp = hora.parse().map_err(|_| Fallo::Original)?;
    Ok(instante
        .to_zoned_datetime(jiff::tz::TimeZone::system())
        .strftime("%Y-%m-%dT%H")
        .to_string())
}

/// `_copiar_antes_de_migrar()`: guarda la base tal como está. La primera copia es la buena: una posterior no la pisa.
fn copiar_antes_de_migrar(db: &str) -> Result<(), Fallo> {
    let destino = format!("{db}.antes-de-utc");
    if Path::new(&destino).exists() {
        return Ok(());
    }
    let tmp = format!("{destino}.tmp");
    OpenOptions::new()
        .write(true)
        .create(true)
        .truncate(true)
        .mode(0o600)
        .open(&tmp)
        .map_err(|_| Fallo::Original)?;
    // Otra conexión: la que migra ya tiene su transacción abierta.
    let lectura = Connection::open(db).map_err(|_| Fallo::Original)?;
    lectura
        .busy_timeout(Duration::from_secs(10))
        .and_then(|()| lectura.execute("VACUUM INTO ?", [&tmp]))
        .map_err(|_| Fallo::Original)?;
    fs::rename(&tmp, &destino).map_err(|_| Fallo::Original)
}

/// `_migrar()`: pasa a UTC las horas guardadas en hora local, en una sola transacción y con copia previa. La «Z» dice
/// cuáles faltan: si una Brida anterior vuelve a apuntar en hora local, se pasan solo esas.
fn migrar(conexion: &mut Connection, db: &str) -> Result<(), Fallo> {
    let faltan: bool = conexion
        .query_row(
            "SELECT EXISTS (SELECT 1 FROM horas WHERE hora NOT LIKE '%Z')",
            [],
            |fila| fila.get(0),
        )
        .map_err(|_| Fallo::Original)?;
    if !faltan {
        return Ok(());
    }
    let transaccion = conexion
        .transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)
        .map_err(|_| Fallo::Original)?;
    let filas = filas_locales(&transaccion).map_err(|_| Fallo::Original)?;
    // Otro proceso pudo pasarlas mientras se esperaba el turno.
    if !filas.is_empty() {
        copiar_antes_de_migrar(db)?;
    }
    for (mut clave, sumas) in filas {
        clave.0 = hora_local_a_utc(&clave.0)?;
        acumular_fila(&transaccion, &clave, &sumas).map_err(|_| Fallo::Original)?;
    }
    transaccion
        .execute("DELETE FROM horas WHERE hora NOT LIKE '%Z'", [])
        .map_err(|_| Fallo::Original)?;
    transaccion.commit().map_err(|_| Fallo::Original)
}

fn filas_locales(conexion: &Connection) -> rusqlite::Result<Vec<(Clave, Sumas)>> {
    conexion
        .prepare(LEER_LOCALES)?
        .query_map([], |fila| {
            Ok((
                (
                    fila.get(0)?,
                    fila.get(1)?,
                    fila.get(2)?,
                    fila.get(3)?,
                    fila.get(4)?,
                ),
                Sumas {
                    peticiones: fila.get(5)?,
                    stream: fila.get(6)?,
                    prompt_tokens: fila.get(7)?,
                    completion_tokens: fila.get(8)?,
                    con_cache: fila.get(9)?,
                    prompt_tokens_con_cache: fila.get(10)?,
                    cached_tokens: fila.get(11)?,
                    ttft_n: fila.get(12)?,
                    ttft_s: fila.get(13)?,
                    ttft_max_s: fila.get(14)?,
                    prefill_n: fila.get(15)?,
                    prefill_s: fila.get(16)?,
                    prefill_tokens: fila.get(17)?,
                    decode_n: fila.get(18)?,
                    decode_tokens: fila.get(19)?,
                    decode_s: fila.get(20)?,
                    total_s: fila.get(21)?,
                },
            ))
        })?
        .collect()
}

/// `_acumular()`: suma a la fila de `clave`, que se crea si falta; `ttft_max_s` es el máximo.
fn acumular_fila(conexion: &Connection, clave: &Clave, a: &Sumas) -> rusqlite::Result<()> {
    let (hora, modelo, motor, version, instancia) = clave;
    conexion.execute(INSERTAR, (hora, modelo, motor, version, instancia))?;
    conexion.execute(
        SUMAR,
        rusqlite::params![
            a.peticiones,
            a.stream,
            a.prompt_tokens,
            a.completion_tokens,
            a.con_cache,
            a.prompt_tokens_con_cache,
            a.cached_tokens,
            a.ttft_n,
            a.ttft_s,
            a.ttft_max_s,
            a.prefill_n,
            a.prefill_s,
            a.prefill_tokens,
            a.decode_n,
            a.decode_tokens,
            a.decode_s,
            a.total_s,
            hora,
            modelo,
            motor,
            version,
            instancia
        ],
    )?;
    Ok(())
}

/// Los números agregados de un periodo local.
struct Periodo {
    peticiones: i64,
    prompt_tokens: i64,
    completion_tokens: i64,
    cached_tokens: i64,
    con_cache: i64,
    prompt_tokens_con_cache: i64,
    ttft_n: i64,
    ttft_s: f64,
    ttft_max_s: f64,
    prefill_n: i64,
    prefill_s: f64,
    prefill_tokens: i64,
    decode_tokens: i64,
    decode_s: f64,
}

/// Suma al periodo acumulado una hora UTC más; `ttft_max_s` es el máximo.
fn acumular(a: &mut Periodo, b: &Periodo) -> Result<(), Fallo> {
    a.peticiones = a
        .peticiones
        .checked_add(b.peticiones)
        .ok_or(Fallo::Original)?;
    a.prompt_tokens = a
        .prompt_tokens
        .checked_add(b.prompt_tokens)
        .ok_or(Fallo::Original)?;
    a.completion_tokens = a
        .completion_tokens
        .checked_add(b.completion_tokens)
        .ok_or(Fallo::Original)?;
    a.cached_tokens = a
        .cached_tokens
        .checked_add(b.cached_tokens)
        .ok_or(Fallo::Original)?;
    a.con_cache = a
        .con_cache
        .checked_add(b.con_cache)
        .ok_or(Fallo::Original)?;
    a.prompt_tokens_con_cache = a
        .prompt_tokens_con_cache
        .checked_add(b.prompt_tokens_con_cache)
        .ok_or(Fallo::Original)?;
    a.ttft_n = a.ttft_n.checked_add(b.ttft_n).ok_or(Fallo::Original)?;
    a.ttft_s += b.ttft_s;
    a.ttft_max_s = a.ttft_max_s.max(b.ttft_max_s);
    a.prefill_n = a
        .prefill_n
        .checked_add(b.prefill_n)
        .ok_or(Fallo::Original)?;
    a.prefill_s += b.prefill_s;
    a.prefill_tokens = a
        .prefill_tokens
        .checked_add(b.prefill_tokens)
        .ok_or(Fallo::Original)?;
    a.decode_tokens = a
        .decode_tokens
        .checked_add(b.decode_tokens)
        .ok_or(Fallo::Original)?;
    a.decode_s += b.decode_s;
    Ok(())
}

fn entero_celda(fila: &rusqlite::Row<'_>, i: usize) -> Result<i64, Fallo> {
    fila.get::<_, i64>(i).map_err(|_| Fallo::Original)
}

fn real_celda(fila: &rusqlite::Row<'_>, i: usize) -> Result<f64, Fallo> {
    fila.get::<_, f64>(i).map_err(|_| Fallo::Original)
}

/// `{"periodo", "modelo", "motor", "version", **_derivar(fila)}` con las sumas de un periodo local.
fn derivar(
    p: &Periodo,
    periodo: &str,
    modelo: &str,
    motor: &str,
    version: &str,
) -> Result<FilaUso, Fallo> {
    let numero = |clave: &str| -> Result<Num, Fallo> {
        Ok(match clave {
            "peticiones" => Num::Entero(p.peticiones),
            "prompt_tokens" => Num::Entero(p.prompt_tokens),
            "completion_tokens" => Num::Entero(p.completion_tokens),
            "cached_tokens" => Num::Entero(p.cached_tokens),
            "con_cache" => Num::Entero(p.con_cache),
            "prompt_tokens_con_cache" => Num::Entero(p.prompt_tokens_con_cache),
            "ttft_n" => Num::Entero(p.ttft_n),
            "ttft_s" => Num::Real(p.ttft_s),
            "ttft_max_s" => Num::Real(p.ttft_max_s),
            "prefill_n" => Num::Entero(p.prefill_n),
            "prefill_s" => Num::Real(p.prefill_s),
            "prefill_tokens" => Num::Entero(p.prefill_tokens),
            "decode_tokens" => Num::Entero(p.decode_tokens),
            "decode_s" => Num::Real(p.decode_s),
            _ => return Err(Fallo::Original),
        })
    };
    let mut f = Map::new();
    for (clave, valor) in [
        ("periodo", periodo),
        ("modelo", modelo),
        ("motor", motor),
        ("version", version),
    ] {
        f.insert(clave.to_owned(), Value::String(valor.to_owned()));
    }
    for clave in [
        "peticiones",
        "prompt_tokens",
        "completion_tokens",
        "cached_tokens",
        "prompt_tokens_con_cache",
    ] {
        f.insert(clave.to_owned(), numero(clave)?.json());
    }
    // Las sumas, para que un total sea lo hecho entre lo que se tardó y no una media de medias.
    let mut tiempos = Map::new();
    for clave in ["ttft_n", "prefill_tokens", "decode_tokens"] {
        tiempos.insert(clave.to_owned(), numero(clave)?.json());
    }
    for clave in ["ttft_s", "prefill_s", "decode_s"] {
        let suma = match numero(clave)? {
            Num::Entero(n) => Value::from(n),
            Num::Real(x) => real(json_py::redondear(x, 3)),
        };
        tiempos.insert(clave.to_owned(), suma);
    }
    f.insert("tiempos".to_owned(), Value::Object(tiempos));
    f.insert(
        "ttft_medio_s".to_owned(),
        dividir(numero("ttft_s")?, numero("ttft_n")?)?,
    );
    // `round(ttft_max_s, 3) or None`: las sumas de una columna REAL son REAL.
    let maximo = match numero("ttft_max_s")? {
        Num::Entero(0) => Value::Null,
        Num::Entero(n) => Value::from(n),
        Num::Real(x) => {
            let redondeado = json_py::redondear(x, 3);
            if redondeado == 0.0 {
                Value::Null
            } else {
                real(redondeado)
            }
        }
    };
    f.insert("ttft_max_s".to_owned(), maximo);
    let pares = [
        ("prefill_medio_s", "prefill_s", "prefill_n"),
        ("prefill_tok_s", "prefill_tokens", "prefill_s"),
        ("decode_tok_s", "decode_tokens", "decode_s"),
        ("tasa_cache", "cached_tokens", "prompt_tokens_con_cache"),
        ("informa_cache", "con_cache", "peticiones"),
    ];
    for (clave, a, b) in pares {
        f.insert(clave.to_owned(), dividir(numero(a)?, numero(b)?)?);
    }
    Ok(f)
}

/// `_desde_utc(dias)`: la primera hora UTC de los últimos `dias`. Con días enteros son los del calendario local, que es
/// como se enseñan: «hoy» empieza a medianoche y siete días, a la de hace seis.
fn primera_hora(dias: f64, ahora: f64) -> Result<String, Fallo> {
    if dias.fract() != 0.0 || dias < 1.0 {
        return hora_utc(ahora - dias * 86_400.0);
    }
    let hoy = hora_local(ahora)?;
    let hoy: jiff::civil::Date = hoy
        .get(..10)
        .and_then(|dia| dia.parse().ok())
        .ok_or(Fallo::Original)?;
    let primero = hoy
        .checked_sub(jiff::Span::new().days(a_entero(dias)? - 1))
        .map_err(|_| Fallo::Original)?;
    civil_a_utc(primero.at(0, 0, 0, 0))
}

/// `_hora_utc()`: el instante UTC en que empezó la hora local de este Mac a la que pertenece `segundos`.
fn hora_utc(segundos: f64) -> Result<String, Fallo> {
    let entero = a_entero(segundos.floor())?;
    if !(0..=ULTIMO_SEGUNDO).contains(&entero) {
        return Err(Fallo::Original);
    }
    let instante = jiff::Timestamp::from_second(entero).map_err(|_| Fallo::Original)?;
    let local = instante.to_zoned_datetime(jiff::tz::TimeZone::system());
    let dentro = i64::from(local.minute()) * 60 + i64::from(local.second());
    let inicio = jiff::Timestamp::from_second(entero - dentro).map_err(|_| Fallo::Original)?;
    Ok(inicio.strftime(UTC).to_string())
}

/// `time.strftime("%Y-%m-%dT%H", time.localtime(segundos))`.
fn hora_local(segundos: f64) -> Result<String, Fallo> {
    let entero = a_entero(segundos.floor())?;
    if !(0..=ULTIMO_SEGUNDO).contains(&entero) {
        return Err(Fallo::Original);
    }
    let instante = jiff::Timestamp::from_second(entero).map_err(|_| Fallo::Original)?;
    Ok(instante
        .to_zoned_datetime(jiff::tz::TimeZone::system())
        .strftime("%Y-%m-%dT%H")
        .to_string())
}

/// `_leer_cursor()`: vacío si no está, está roto o no es un objeto.
fn leer_cursor(cursor: &str) -> Result<Map<String, Value>, Fallo> {
    let cur = match fs::read(cursor).map(String::from_utf8) {
        Ok(Ok(texto)) => json_py::cargar(&texto)?,
        _ => None,
    };
    Ok(match cur {
        Some(Value::Object(cur)) => cur,
        _ => Map::new(),
    })
}

/// `_donde_seguir(cur, f, st)`: desde dónde queda por contar. Con el archivo recortado, detrás de la última petición contada;
/// si ya no está, todo lo que hay es nuevo.
fn donde_seguir(
    cur: &Map<String, Value>,
    lector: &mut impl std::io::BufRead,
    inodo: u64,
    tamano: u64,
) -> Result<u64, Fallo> {
    let pos = match cur.get("pos") {
        None => 0,
        Some(valor) => valor.as_u64().ok_or(Fallo::Original)?,
    };
    if cur.get("inodo").and_then(Value::as_u64) == Some(inodo) && pos <= tamano {
        return Ok(pos);
    }
    let Some(ultima) = cur.get("ultima").filter(|id| json_py::verdadero(Some(id))) else {
        return Ok(0);
    };
    let (mut leidos, mut linea) = (0, Vec::new());
    while siguiente(lector, &mut linea, &mut leidos)? {
        if entrada(&linea)?.is_some_and(|e| e.get("id") == Some(ultima)) {
            return Ok(leidos);
        }
    }
    Ok(0)
}

/// Lee la línea siguiente y suma lo que ocupa a `pos`; falso si no queda ninguna entera.
fn siguiente(
    lector: &mut impl std::io::BufRead,
    linea: &mut Vec<u8>,
    pos: &mut u64,
) -> Result<bool, Fallo> {
    linea.clear();
    lector
        .read_until(b'\n', linea)
        .map_err(|_| Fallo::Original)?;
    if linea.last() != Some(&b'\n') {
        return Ok(false); // una línea a medias se lee en la próxima pasada
    }
    *pos += u64::try_from(linea.len()).map_err(|_| Fallo::Original)?;
    Ok(true)
}

/// `_versiones()`: la versión de cada motor; `{}` si no se lee o es falso.
fn versiones(ruta: &str) -> Result<Map<String, Value>, Fallo> {
    let valor = match fs::read(ruta).map(String::from_utf8) {
        Ok(Ok(texto)) => json_py::cargar(&texto)?,
        _ => None,
    };
    match valor {
        Some(Value::Object(mapa)) => Ok(mapa),
        Some(otro) if json_py::verdadero(Some(&otro)) => Err(Fallo::Original),
        _ => Ok(Map::new()),
    }
}

/// Lo leído en una pasada: las sumas por clave, hasta dónde y la última petición contada.
struct Leido {
    filas: Vec<(Clave, Sumas)>,
    pos: u64,
    ultima: Option<Value>,
}

/// Las sumas por hora, modelo, motor, versión e instancia de las líneas que quedan, en orden de aparición.
fn resumir(
    lector: &mut impl std::io::BufRead,
    pos: u64,
    versiones: &Map<String, Value>,
    ahora: f64,
) -> Result<Leido, Fallo> {
    let mut leido = Leido {
        filas: Vec::new(),
        pos,
        ultima: None,
    };
    let mut indice: HashMap<Clave, usize> = HashMap::new();
    let (mut n, mut linea, mut pos) = (0, Vec::new(), pos);
    while n < MAX_LINEAS && siguiente(lector, &mut linea, &mut pos)? {
        let Some(e) = entrada(&linea)? else {
            continue;
        };
        n += 1;
        leido.pos = pos;
        if let Some(id) = e.get("id").filter(|id| json_py::verdadero(Some(id))) {
            leido.ultima = Some(id.clone());
        }
        let clave = clave(&e, versiones, ahora)?;
        let filas = &mut leido.filas;
        let posicion = *indice.entry(clave.clone()).or_insert_with(|| {
            filas.push((clave, Sumas::default()));
            filas.len() - 1
        });
        if let Some((_, a)) = filas.get_mut(posicion) {
            sumar(a, &e)?;
        }
    }
    Ok(leido)
}

/// `json.loads(linea)` sobre los bytes de una línea: `None` si no es JSON (se salta).
fn entrada(linea: &[u8]) -> Result<Option<Map<String, Value>>, Fallo> {
    // `json.loads` de bytes detecta BOM y UTF-16/32 y decodifica con `surrogatepass`: solo el
    // original lee igual esas líneas.
    if linea.starts_with(&[0xEF, 0xBB, 0xBF]) || linea.contains(&0) {
        return Err(Fallo::Original);
    }
    let texto = std::str::from_utf8(linea).map_err(|_| Fallo::Original)?;
    match json_py::cargar(texto)? {
        None => Ok(None),
        Some(Value::Object(e)) => Ok(Some(e)),
        // `e.get` sobre una lista, un número o un texto lanza.
        Some(_) => Err(Fallo::Original),
    }
}

/// `str(valor or "?")`.
fn nombre(valor: Option<&Value>) -> Result<String, Fallo> {
    if json_py::verdadero(valor) {
        json_py::str_py(valor).ok_or(Fallo::Original)
    } else {
        Ok("?".to_owned())
    }
}

fn clave(
    e: &Map<String, Value>,
    versiones: &Map<String, Value>,
    ahora: f64,
) -> Result<Clave, Fallo> {
    let ts = e.get("ts");
    let segundos = if json_py::verdadero(ts) {
        match ts {
            Some(Value::Number(n)) => n.as_f64().ok_or(Fallo::Original)?,
            _ => return Err(Fallo::Original),
        }
    } else {
        ahora
    };
    let hora = hora_utc(segundos)?;
    let motor = nombre(e.get("motor"))?;
    // La que dijo la propia petición; la del registro de motores es la instalada ahora, que puede ser ya otra.
    let suya = e.get("version").filter(|v| v.is_string());
    let version = nombre(suya.or_else(|| versiones.get(&motor)))?;
    Ok((
        hora,
        nombre(e.get("modelo"))?,
        motor,
        version,
        nombre(e.get("instancia"))?,
    ))
}

/// `int(valor or 0)` con un entero exacto; el resto (flotantes, textos, booleanos verdaderos) solo
/// lo convierte igual el original.
fn entero_o_cero(valor: Option<&Value>) -> Result<i64, Fallo> {
    if !json_py::verdadero(valor) {
        return Ok(0);
    }
    entero_exacto(valor)
}

fn entero_exacto(valor: Option<&Value>) -> Result<i64, Fallo> {
    match valor {
        Some(Value::Number(n)) if !n.is_f64() => {
            let n = n.as_i64().ok_or(Fallo::Original)?;
            exacto(n).map(|_| n).ok_or(Fallo::Original)
        }
        _ => Err(Fallo::Original),
    }
}

/// `float(valor)` de un número; un texto o un booleano solo los convierte igual el original.
fn flotante(valor: Option<&Value>) -> Result<f64, Fallo> {
    match valor {
        Some(Value::Number(n)) if n.is_f64() => n.as_f64().ok_or(Fallo::Original),
        Some(Value::Number(n)) => n.as_i64().and_then(exacto).ok_or(Fallo::Original),
        _ => Err(Fallo::Original),
    }
}

fn mas(a: &mut i64, b: i64) -> Result<(), Fallo> {
    *a = a.checked_add(b).ok_or(Fallo::Original)?;
    Ok(())
}

/// Suma una petición a su hora, como el bucle de `ingerir()`.
fn sumar(a: &mut Sumas, e: &Map<String, Value>) -> Result<(), Fallo> {
    let pt = entero_o_cero(e.get("prompt_tokens"))?;
    let ct = entero_o_cero(e.get("completion_tokens"))?;
    mas(&mut a.peticiones, 1)?;
    mas(
        &mut a.stream,
        i64::from(json_py::verdadero(e.get("stream"))),
    )?;
    mas(&mut a.prompt_tokens, pt)?;
    mas(&mut a.completion_tokens, ct)?;
    let cached = e.get("cached_tokens").filter(|v| !v.is_null());
    if cached.is_some() {
        mas(&mut a.con_cache, 1)?;
        mas(&mut a.prompt_tokens_con_cache, pt)?;
        mas(&mut a.cached_tokens, entero_exacto(cached)?)?;
    }
    if let Some(ttft) = e.get("ttft_s").filter(|v| !v.is_null()) {
        let ttft = flotante(Some(ttft))?;
        mas(&mut a.ttft_n, 1)?;
        a.ttft_s += ttft;
        a.ttft_max_s = a.ttft_max_s.max(ttft);
    }
    if json_py::verdadero(e.get("prefill_s")) {
        mas(&mut a.prefill_n, 1)?;
        a.prefill_s += flotante(e.get("prefill_s"))?;
        let sin_cache = pt
            .checked_sub(entero_o_cero(e.get("cached_tokens"))?)
            .ok_or(Fallo::Original)?;
        mas(&mut a.prefill_tokens, sin_cache.max(0))?;
    }
    if json_py::verdadero(e.get("decode_tok_s")) && ct != 0 {
        mas(&mut a.decode_n, 1)?;
        mas(&mut a.decode_tokens, ct)?;
        let ct = exacto(ct).ok_or(Fallo::Original)?;
        a.decode_s += ct / flotante(e.get("decode_tok_s"))?;
    }
    if json_py::verdadero(e.get("total_s")) {
        a.total_s += flotante(e.get("total_s"))?;
    }
    let reales = [a.ttft_s, a.ttft_max_s, a.prefill_s, a.decode_s, a.total_s];
    if reales.iter().any(|x| !x.is_finite()) {
        return Err(Fallo::Original);
    }
    Ok(())
}

#[cfg(test)]
mod pruebas {
    use super::{ESQUEMA, Historial, Por};
    use crate::apoyo_pruebas::{TempDir, rutas_prueba};
    use rusqlite::Connection;
    use serde_json::{Value, json};
    use std::fmt::Write as _;
    use std::os::unix::fs::PermissionsExt as _;

    const AHORA: f64 = 1_798_200_000.0;

    fn registro(desde: u32, hasta: u32) -> String {
        (desde..hasta).fold(String::new(), |mut texto, n| {
            let peticion = json!({"ts": AHORA - 60.0 + f64::from(n) / 100.0, "id": format!("p{n}"), "modelo": "m",
                "motor": "splash", "instancia": "omp", "prompt_tokens": 10, "completion_tokens": 2, "ttft_s": 0.5});
            let _ = writeln!(texto, "{peticion}");
            texto
        })
    }

    #[test]
    fn un_registro_recortado_no_se_cuenta_dos_veces() {
        let tmp = TempDir::nuevo("historial");
        let rutas = rutas_prueba(&tmp.ruta);
        let ruta = |nombre: &str| std::path::PathBuf::from(rutas.estado(nombre));
        std::fs::create_dir_all(ruta("x").parent().expect("carpeta")).expect("carpeta");
        std::fs::write(
            ruta("historial.cursor.json"),
            r#"{"exacto_desde": "", "entrada_revisada": true}"#,
        )
        .expect("cursor");
        std::fs::write(ruta("peticiones.jsonl"), registro(0, 100)).expect("registro");
        let historial = Historial::de(&rutas);
        let contadas = || -> i64 {
            historial.ingerir(AHORA).expect("se resume");
            let filas = historial
                .consultar(7.0, None, None, Por::Dia, AHORA)
                .expect("se lee");
            filas
                .iter()
                .filter_map(|f| f.get("peticiones").and_then(Value::as_i64))
                .sum()
        };
        assert_eq!((contadas(), contadas()), (100, 100));
        // Se queda con las 40 últimas y llegan 5 más.
        std::fs::remove_file(ruta("peticiones.jsonl")).expect("recorte");
        std::fs::write(ruta("peticiones.jsonl"), registro(60, 105)).expect("registro");
        assert_eq!((contadas(), contadas()), (105, 105));
        // Se recorta tanto que la última contada ya no está: todo es nuevo.
        std::fs::remove_file(ruta("peticiones.jsonl")).expect("recorte");
        std::fs::write(ruta("peticiones.jsonl"), registro(200, 210)).expect("registro");
        assert_eq!(contadas(), 115);
        assert_eq!(historial.exacto_desde(), Ok(None));
    }

    #[test]
    fn lo_guardado_en_hora_local_se_pasa_con_copia_y_solo_lo_que_falta() {
        let tmp = TempDir::nuevo("historial-local");
        let rutas = rutas_prueba(&tmp.ruta);
        let db = rutas.estado("historial.sqlite3");
        std::fs::create_dir_all(std::path::Path::new(&db).parent().expect("carpeta"))
            .expect("carpeta");
        let historial = Historial::de(&rutas);
        // Lo que apunta una Brida anterior: hora local y sin zona.
        let en_local = |hora: &str, peticiones: i64| {
            let base = Connection::open(&db).expect("base");
            base.execute_batch(ESQUEMA).expect("esquema");
            base.execute(
                "INSERT INTO horas (hora, modelo, motor, version, instancia, peticiones) VALUES (?, 'm', 'x', '1', 'i', ?)",
                rusqlite::params![hora, peticiones],
            )
            .expect("fila");
        };
        let contadas = || -> Vec<(String, i64)> {
            let filas = historial
                .consultar(3650.0, None, None, Por::Hora, AHORA)
                .expect("se lee");
            filas
                .iter()
                .map(|f| {
                    let peticiones = f.get("peticiones").and_then(Value::as_i64);
                    (super::texto(f, "periodo"), peticiones.expect("cuenta"))
                })
                .collect()
        };
        let espera = |filas: &[(&str, i64)]| -> Vec<(String, i64)> {
            filas.iter().map(|(h, n)| ((*h).to_owned(), *n)).collect()
        };
        en_local("2026-12-20T10", 1);
        assert_eq!(contadas(), espera(&[("2026-12-20T10", 1)]));
        en_local("2026-12-20T10", 5);
        en_local("2026-12-20T12", 2);
        let juntas = espera(&[("2026-12-20T10", 6), ("2026-12-20T12", 2)]);
        assert_eq!((contadas(), contadas()), (juntas.clone(), juntas));
        let copia = format!("{db}.antes-de-utc");
        let modo = std::fs::metadata(&copia)
            .expect("copia")
            .permissions()
            .mode();
        assert_eq!(modo & 0o777, 0o600);
        let guardado: (String, i64) = Connection::open(&copia)
            .and_then(|c| {
                c.query_row("SELECT hora, peticiones FROM horas", [], |f| {
                    Ok((f.get(0)?, f.get(1)?))
                })
            })
            .expect("copia");
        assert_eq!(guardado, ("2026-12-20T10".to_owned(), 1));
    }
}
