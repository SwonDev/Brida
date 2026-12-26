//! Sondas sin red y con plazo de `rutas.py`: un `stat` o una escritura de prueba en un hilo, con plazo,
//! para que un volumen colgado no bloquee la resolución de raíces. Un hilo colgado en el núcleo no se
//! puede matar: por eso hay caché, una sola sonda en vuelo por ruta y un tope por montaje.

use std::collections::{HashMap, HashSet};
use std::fs::OpenOptions;
use std::hash::{BuildHasher as _, RandomState};
use std::os::unix::fs::{MetadataExt as _, OpenOptionsExt as _};
use std::sync::{Mutex, OnceLock, mpsc};
use std::time::{Duration, Instant, SystemTime};

use crate::montajes;
use crate::posix;

const PLAZO_SONDA: Duration = Duration::from_secs(1);
const PLAZO_ESCRITURA: Duration = Duration::from_secs(2);
const VIDA_SONDA: Duration = Duration::from_secs(5);
const MAX_SONDAS_POR_MONTAJE: usize = 4;
const EDAD_RESTO_SONDA: Duration = Duration::from_secs(3600);

/// Respuesta de una sonda.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[non_exhaustive]
pub enum Sonda {
    /// Lo consiguió.
    Si,
    /// Contestó que no.
    No,
    /// No contestó a tiempo (lento o desconectado).
    Lento,
}

#[derive(Default)]
struct Registro {
    hechas: HashMap<(&'static str, String), (Instant, Sonda)>,
    en_vuelo: HashSet<(&'static str, String)>,
    por_montaje: HashMap<String, usize>,
    barridas: HashSet<String>,
}

fn registro() -> &'static Mutex<Registro> {
    static REGISTRO: OnceLock<Mutex<Registro>> = OnceLock::new();
    REGISTRO.get_or_init(|| Mutex::new(Registro::default()))
}

fn bloquear() -> std::sync::MutexGuard<'static, Registro> {
    registro()
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner)
}

/// `_sonda`: ejecuta `accion(ruta)` en un hilo con `plazo`; `Lento` si no termina a tiempo.
fn sonda(tipo: &'static str, ruta: &str, accion: fn(&str) -> Sonda, plazo: Duration) -> Sonda {
    let clave = (tipo, ruta.to_owned());
    let grupo = montajes::montaje_de(ruta).map_or_default(|m| m.punto);
    {
        let mut reg = bloquear();
        if let Some((instante, guardada)) = reg.hechas.get(&clave)
            && instante.elapsed() < VIDA_SONDA
        {
            return *guardada;
        }
        if reg.en_vuelo.contains(&clave)
            || reg.por_montaje.get(&grupo).copied().unwrap_or_default() >= MAX_SONDAS_POR_MONTAJE
        {
            return Sonda::Lento;
        }
        reg.en_vuelo.insert(clave.clone());
        *reg.por_montaje.entry(grupo.clone()).or_default() += 1;
    }
    let (envio, recibo) = mpsc::channel();
    let objetivo = ruta.to_owned();
    std::thread::spawn(move || {
        let resultado = accion(&objetivo);
        let mut reg = bloquear();
        reg.en_vuelo.remove(&clave);
        let restantes = reg
            .por_montaje
            .get(&grupo)
            .copied()
            .unwrap_or(1)
            .saturating_sub(1);
        if restantes > 0 {
            reg.por_montaje.insert(grupo, restantes);
        } else {
            reg.por_montaje.remove(&grupo);
        }
        reg.hechas.insert(clave, (Instant::now(), resultado));
        drop(reg);
        let _ = envio.send(resultado);
    });
    recibo.recv_timeout(plazo).unwrap_or(Sonda::Lento)
}

fn stat_responde(ruta: &str) -> Sonda {
    match std::fs::metadata(ruta) {
        Err(error) if montajes::es_transporte(&error) => Sonda::Lento,
        // Contestó (no está o no hay permiso): el almacenamiento responde.
        _ => Sonda::Si,
    }
}

/// En un montaje de red, ¿contesta su punto de montaje? Fuera de la red, sí.
fn montaje_responde(ruta: &str) -> bool {
    if !montajes::en_volumen_de_red(ruta) {
        return true;
    }
    match montajes::montaje_de(ruta).map(|m| m.punto) {
        Some(punto) if !punto.is_empty() && punto != ruta => {
            sonda("stat", &punto, stat_responde, PLAZO_SONDA) == Sonda::Si
        }
        _ => true,
    }
}

/// `responde`: ¿se puede tocar `ruta` sin riesgo de colgar? `stat` con plazo en un hilo.
pub fn responde(ruta: &str, cwd: &str) -> bool {
    let texto = posix::absoluta(ruta, cwd);
    montaje_responde(&texto) && sonda("stat", &texto, stat_responde, PLAZO_SONDA) == Sonda::Si
}

fn nombre_aleatorio() -> String {
    let semilla = SystemTime::now()
        .duration_since(SystemTime::UNIX_EPOCH)
        .map_or(0, |d| d.as_nanos());
    let azar = RandomState::new().hash_one((semilla, std::process::id()));
    format!(".brida-sonda-{azar:016x}")
}

fn crear_y_borrar(carpeta: &str) -> Sonda {
    let temporal = posix::unir(carpeta, &[&nombre_aleatorio()]);
    let creado = OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o600)
        .custom_flags(libc::O_NOFOLLOW)
        .open(&temporal);
    match creado {
        Ok(archivo) => drop(archivo),
        Err(error) if montajes::es_transporte(&error) => return Sonda::Lento,
        Err(_) => return Sonda::No,
    }
    let _ = std::fs::remove_file(&temporal);
    let primera = bloquear().barridas.insert(carpeta.to_owned());
    if primera {
        barrer_restos(carpeta);
    }
    Sonda::Si
}

/// Borra temporales de sonda de más de una hora que dejó un proceso que salió a medias.
fn barrer_restos(carpeta: &str) {
    let Some(limite) = SystemTime::now().checked_sub(EDAD_RESTO_SONDA) else {
        return;
    };
    let limite = limite
        .duration_since(SystemTime::UNIX_EPOCH)
        .map_or(0, |d| d.as_secs());
    let Ok(entradas) = std::fs::read_dir(carpeta) else {
        return;
    };
    for entrada in entradas.flatten() {
        if !entrada
            .file_name()
            .to_string_lossy()
            .starts_with(".brida-sonda-")
        {
            continue;
        }
        let Ok(datos) = std::fs::symlink_metadata(entrada.path()) else {
            return;
        };
        let antiguo = u64::try_from(datos.mtime()).is_ok_and(|m| m < limite);
        if datos.file_type().is_file() && antiguo && std::fs::remove_file(entrada.path()).is_err() {
            return;
        }
    }
}

/// `sonda_escritura`: ¿se puede escribir en `carpeta`? Crea y borra un temporal propio con plazo.
pub fn sonda_escritura(carpeta: &str, cwd: &str) -> Sonda {
    let texto = posix::absoluta(carpeta, cwd);
    if !montaje_responde(&texto) {
        return Sonda::Lento;
    }
    sonda("escritura", &texto, crear_y_borrar, PLAZO_ESCRITURA)
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn la_raiz_responde_y_su_escritura_no() {
        assert!(responde("/", "/"), "la raíz responde");
        assert!(
            responde("/no-existe-en-brida", "/"),
            "una ausencia también contesta"
        );
        let carpeta = std::env::temp_dir().join(format!("brida-sondas-{}", std::process::id()));
        std::fs::create_dir_all(&carpeta).unwrap();
        let texto = carpeta.to_string_lossy().into_owned();
        assert_eq!(
            sonda_escritura(&texto, "/"),
            Sonda::Si,
            "carpeta propia escribible"
        );
        assert_eq!(
            std::fs::read_dir(&carpeta).unwrap().count(),
            0,
            "la sonda no deja su temporal"
        );
        std::fs::remove_dir_all(carpeta).unwrap();
    }
}
