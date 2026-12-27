//! Cerrojo de archivo como `util.cerrojo`: `flock` entre procesos y un turno por ruta dentro
//! del proceso, para no abrir dos descriptores de una ruta a la vez (lo que `flock` no
//! garantiza en un volumen SMB).

use std::collections::HashSet;
use std::fmt;
use std::fs::{self, File, OpenOptions};
use std::io;
use std::os::unix::fs::OpenOptionsExt as _;
use std::path::{Path, PathBuf};
use std::sync::{Condvar, LazyLock, Mutex};
use std::thread;
use std::time::Duration;

use crate::Error;

// Errno de macOS que indican «flock no soportado», como en un volumen SMB:
// 45 (ENOTSUP) y 102 (EOPNOTSUPP), de <sys/errno.h>.
const ENOTSUP: i32 = 45;
const EOPNOTSUPP: i32 = 102;

/// Espera mínima antes de reintentar un `try_lock` que devolvió `WouldBlock`. Cubre la
/// ventana de `fork`: un hijo recién lanzado puede heredar el descriptor del cerrojo y
/// mantener el `flock` hasta ejecutar y terminar.
const REINTENTO_MS: u64 = 10;

/// Rutas con un descriptor de cerrojo abierto dentro del proceso: el turno por ruta que
/// `util.cerrojo` toma antes de abrir y suelta después de cerrar.
static REGISTRO: LazyLock<Mutex<HashSet<PathBuf>>> = LazyLock::new(|| Mutex::new(HashSet::new()));

/// Avisa a los hilos que esperan un turno cuando este se suelta.
static AVISO: Condvar = Condvar::new();

/// Cerrojo tomado sobre un archivo de cerrojo: se suelta al soltar el valor, que cierra el
/// descriptor (libera el `flock`) y libera el turno de la ruta.
pub struct Cerrojo {
    // `Option` para cerrarlo en `Drop` antes de soltar el turno, como hace Python.
    archivo: Option<File>,
    ruta: PathBuf,
    clave: PathBuf,
}

/// Cómo se adquiere el cerrojo: esperando a que quede libre, o de inmediato.
#[derive(Clone, Copy, PartialEq, Eq)]
enum Modo {
    Esperar,
    Inmediato,
}

impl fmt::Debug for Cerrojo {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("Cerrojo")
            .field("archivo", &self.archivo)
            .field("ruta", &self.ruta)
            .field("clave", &self.clave)
            .finish()
    }
}

impl Drop for Cerrojo {
    fn drop(&mut self) {
        // Primero el descriptor (libera el flock); después el turno de la ruta.
        drop(self.archivo.take());
        soltar_turno(&self.clave);
    }
}

/// Guarda RAII del turno de la ruta: lo suelta al salir si el cerrojo no se transfirió, de
/// modo que todo camino de error posterior a tomar el turno libera la ruta.
struct Turno {
    clave: PathBuf,
    vivo: bool,
}

impl Drop for Turno {
    fn drop(&mut self) {
        if self.vivo {
            soltar_turno(&self.clave);
        }
    }
}

impl Cerrojo {
    /// Toma el cerrojo de `ruta` (lo crea si falta), esperando a que quede libre.
    ///
    /// El turno de la ruta se toma antes de abrir el archivo y se suelta después de
    /// cerrarlo: el proceso nunca tiene dos descriptores de una ruta a la vez, que es lo
    /// que `flock` no garantiza en un volumen SMB. No admite reentrada: tomar dos veces la
    /// misma ruta desde el mismo hilo espera a sí mismo, como el `cerrojo` de Python.
    ///
    /// # Errors
    ///
    /// `Io` si el archivo de cerrojo no se pudo abrir o crear, o si el registro de turnos
    /// está envenenado; `FlockNoSoportado` si el sistema de archivos no concede `flock`
    /// (típico de SMB).
    ///
    /// # Panics
    ///
    /// No panics: un registro envenenado se convierte en `Error::Io`, no en un pánico; el
    /// veneno no se recupera (solo `soltar_turno` lo recupera, dentro de su `Drop`).
    pub fn tomar(ruta: &Path) -> Result<Self, Error> {
        Self::adquirir(ruta, Modo::Esperar)
    }

    /// Intenta tomar el cerrojo de `ruta` sin esperar: si el turno o el `flock` están
    /// tomados, falla de inmediato sin abrir descriptor (la exclusión se mantiene).
    ///
    /// Tras un `WouldBlock` del `flock` reintenta una vez, previa espera mínima: un hijo
    /// recién lanzado puede heredar el descriptor del cerrojo y mantener el `flock` hasta
    /// ejecutar (ventana de `fork`). Si el cerrojo sigue tomado, el motivo visible es el
    /// mismo (`CerrojoOcupado`).
    ///
    /// # Errors
    ///
    /// `CerrojoOcupado` si otro proceso o hilo lo tiene; `FlockNoSoportado` y `Io` como
    /// [`tomar`](Self::tomar).
    ///
    /// # Panics
    ///
    /// No panics: igual que [`tomar`](Self::tomar).
    pub fn intentar(ruta: &Path) -> Result<Self, Error> {
        Self::adquirir(ruta, Modo::Inmediato)
    }

    /// El descriptor del archivo de cerrojo, para quien guarda sus datos en el propio archivo
    /// (como `with cerrojo(ruta) as c: os.fdopen(c.descriptor, "r+")`).
    pub fn archivo(&self) -> Option<&File> {
        self.archivo.as_ref()
    }

    fn adquirir(ruta: &Path, modo: Modo) -> Result<Self, Error> {
        Self::adquirir_con(ruta, modo, |_| {})
    }

    // El callback reproduce la retirada de la carpeta entre crearla y canonicalizarla.
    fn adquirir_con(
        ruta: &Path,
        modo: Modo,
        antes_de_canonicalizar: impl FnOnce(&Path),
    ) -> Result<Self, Error> {
        let carpeta = ruta
            .parent()
            .filter(|padre| !padre.as_os_str().is_empty())
            .ok_or_else(|| {
                Error::io(
                    "la ruta del cerrojo no tiene directorio",
                    io::Error::other("ruta sin directorio"),
                )
            })?;
        fs::create_dir_all(carpeta)
            .map_err(|causa| Error::io("al crear el directorio del cerrojo", causa))?;
        antes_de_canonicalizar(carpeta);
        // La clave del turno es la ruta canónica del directorio: dos escrituras de la misma
        // ruta comparten turno, y con ello el turno único por descriptor que pide SMB.
        // Como `os.path.realpath` sin `strict`: si no se puede resolver (un sandbox que niega
        // leer los metadatos de un ancestro, o la carpeta que acaba de desaparecer), vale la
        // ruta absoluta tal cual; el fallo real, si lo hay, llega al abrir el archivo.
        let carpeta_real = fs::canonicalize(carpeta)
            .or_else(|_| std::path::absolute(carpeta))
            .map_err(|causa| Error::io("al resolver la ruta del cerrojo", causa))?;
        let clave = carpeta_real.join(ruta.file_name().ok_or_else(|| {
            Error::io(
                "la ruta del cerrojo no tiene nombre",
                io::Error::other("ruta sin nombre"),
            )
        })?);
        // El turno se toma antes de abrir: el proceso nunca abre un segundo descriptor de la
        // ruta ni siquiera esperando el flock de otro proceso.
        let mut registro = REGISTRO.lock().map_err(|_| {
            Error::io(
                "al tomar el registro de turnos",
                io::Error::other("registro de turnos envenenado"),
            )
        })?;
        loop {
            if !registro.contains(clave.as_path()) {
                registro.insert(clave.clone());
                break;
            }
            if modo == Modo::Inmediato {
                return Err(Error::CerrojoOcupado {
                    ruta: ruta.to_path_buf(),
                });
            }
            registro = AVISO.wait(registro).map_err(|_| {
                Error::io(
                    "al esperar un turno",
                    io::Error::other("aviso de turnos envenenado"),
                )
            })?;
        }
        drop(registro);
        // La guarda RAII suelta el turno en todo camino de error posterior; al éxito se
        // desactiva porque el `Cerrojo` libera el turno al soltarse.
        let mut turno = Turno {
            clave: clave.clone(),
            vivo: true,
        };
        // El contenido del cerrojo no importa: se abre sin truncar y, si hay que crearlo, solo
        // para su dueño, como el `os.open(ruta, O_CREAT, 0o600)` del original.
        let archivo = OpenOptions::new()
            .read(true)
            .write(true)
            .create(true)
            .truncate(false)
            .mode(0o600)
            .open(ruta)
            .map_err(|causa| Error::io("al abrir el archivo de cerrojo", causa))?;
        let flockado: io::Result<()> = if modo == Modo::Inmediato {
            intentar_dos_veces(&archivo, || {
                thread::sleep(Duration::from_millis(REINTENTO_MS));
            })
        } else {
            archivo.lock()
        };
        match flockado {
            Ok(()) => {
                turno.vivo = false;
                Ok(Self {
                    archivo: Some(archivo),
                    ruta: ruta.to_path_buf(),
                    clave,
                })
            }
            Err(causa) => Err(error_de_bloqueo(ruta, causa, modo)),
        }
    }
}

/// Toma el `flock` sin esperar a que lo suelten. Ventana de fork: un hijo lanzado con el descriptor abierto lo hereda y mantiene
/// el `flock` hasta ejecutar y terminar. Por eso, si está tomado, hace la `pausa` y lo intenta una vez más; si sigue tomado, el
/// motivo visible (`CerrojoOcupado`) se mantiene.
fn intentar_dos_veces(archivo: &File, pausa: impl FnOnce()) -> io::Result<()> {
    match archivo.try_lock().map_err(io::Error::from) {
        Err(causa) if causa.kind() == io::ErrorKind::WouldBlock => {
            pausa();
            archivo.try_lock().map_err(io::Error::from)
        }
        otro => otro,
    }
}

/// Libera el turno de una ruta y avisa a quien esperara por ella.
fn soltar_turno(clave: &Path) {
    // El registro es un `HashSet` cuyas operaciones no pueden dejarlo a medias sin pánico;
    // un `Drop` no debe propagar un error, así que se recupera el candado envenenado.
    let mut registro = match REGISTRO.lock() {
        Ok(candado) => candado,
        Err(veneno) => veneno.into_inner(),
    };
    registro.remove(clave);
    AVISO.notify_all();
}

/// ¿Es la causa de E/S un «flock no soportado» (errno de SMB)?
fn es_flock_no_soportado(causa: &io::Error) -> bool {
    matches!(causa.raw_os_error(), Some(ENOTSUP | EOPNOTSUPP))
}

/// Traduce un fallo de `flock` al error de dominio: `FlockNoSoportado` si el sistema de
/// archivos no concede `flock` (errno de SMB), `CerrojoOcupado` si el cerrojo está tomado en
/// modo inmediato, y `Io` para cualquier otra causa.
fn error_de_bloqueo(ruta: &Path, causa: io::Error, modo: Modo) -> Error {
    if es_flock_no_soportado(&causa) {
        Error::FlockNoSoportado {
            ruta: ruta.to_path_buf(),
        }
    } else if modo == Modo::Inmediato && causa.kind() == io::ErrorKind::WouldBlock {
        Error::CerrojoOcupado {
            ruta: ruta.to_path_buf(),
        }
    } else {
        Error::io("al tomar el cerrojo", causa)
    }
}

#[cfg(test)]
mod pruebas {
    use super::*;
    use std::sync::mpsc;
    use std::thread;
    use std::time::{SystemTime, UNIX_EPOCH};

    fn tomar_con_plazo(ruta: PathBuf) -> Result<Cerrojo, Error> {
        let (emisor, receptor) = mpsc::channel();
        thread::spawn(move || {
            let _ = emisor.send(Cerrojo::tomar(&ruta));
        });
        receptor
            .recv_timeout(Duration::from_secs(5))
            .map_err(|causa| {
                Error::io(
                    "al esperar que termine Cerrojo::tomar en 5 s",
                    io::Error::other(causa),
                )
            })?
    }

    fn base(nombre: &str) -> PathBuf {
        let nanos = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let ruta = std::env::temp_dir().join(format!(
            "brida-base-01-cerrojo-{nombre}-{}-{nanos}",
            std::process::id()
        ));
        fs::create_dir_all(&ruta).unwrap();
        ruta
    }

    #[test]
    fn toma_y_libera_el_cerrojo_de_una_ruta() {
        let base = base("toma");
        let cerrojo_ruta = base.join("pasada.lock");
        let cerrojo = tomar_con_plazo(cerrojo_ruta.clone()).unwrap();
        assert!(
            cerrojo_ruta.exists(),
            "el archivo de cerrojo se crea al tomarlo"
        );
        // Mismo proceso: el segundo intento encuentra la ruta tomada.
        let ocupado = Cerrojo::intentar(&cerrojo_ruta);
        assert!(matches!(ocupado, Err(Error::CerrojoOcupado { .. })));
        drop(cerrojo);
        // Al soltar, la ruta vuelve a estar libre y el archivo de cerrojo sigue existiendo.
        let libre = Cerrojo::intentar(&cerrojo_ruta).unwrap();
        assert!(cerrojo_ruta.exists());
        drop(libre);
        fs::remove_dir_all(base).unwrap();
    }

    #[test]
    fn un_fallo_al_abrir_suelta_el_turno() {
        // Un directorio en la ruta del cerrojo hace fallar el `open`; el turno debe quedar
        // libre para que el intento siguiente no se cuelga ni devuelva «tomado».
        let base = base("abrir");
        let ruta = base.join("cerrojo.lock");
        fs::create_dir(&ruta).unwrap();
        assert!(matches!(Cerrojo::intentar(&ruta), Err(Error::Io { .. })));
        fs::remove_dir(&ruta).unwrap();
        let cerrojo = tomar_con_plazo(ruta).unwrap();
        drop(cerrojo);
        fs::remove_dir_all(base).unwrap();
    }

    #[test]
    fn si_la_carpeta_desaparece_antes_de_resolverla_falla_al_abrir() {
        // `os.path.realpath` no falla con una carpeta que falta: el original llega a `os.open`
        // y es ahí donde da el error.
        let base = base("carpeta-retirada");
        let carpeta = base.join("cerrojos");
        let ruta = carpeta.join("pasada.lock");
        let resultado = Cerrojo::adquirir_con(&ruta, Modo::Esperar, |carpeta| {
            fs::remove_dir(carpeta).unwrap();
        });
        let fallo_al_abrir = matches!(
            &resultado,
            Err(Error::Io { contexto, causa })
                if contexto == "al abrir el archivo de cerrojo"
                    && causa.kind() == io::ErrorKind::NotFound
        );
        assert!(
            fallo_al_abrir,
            "se esperaba NotFound al abrir; resultado: {resultado:?}"
        );
        fs::remove_dir_all(base).unwrap();
    }

    #[test]
    fn el_flock_no_soportado_y_el_wouldblock_se_traducen() {
        // Ventana de fork: el WouldBlock (hijo que aún no ejecutó y mantiene el descriptor
        // heredado) se reporta como CerrojoOcupado; el flock de SMB, como FlockNoSoportado.
        let ruta = Path::new("/volumen/cerrojo.lock");
        let no_soportado =
            error_de_bloqueo(ruta, io::Error::from_raw_os_error(ENOTSUP), Modo::Esperar);
        assert!(matches!(no_soportado, Error::FlockNoSoportado { .. }));
        let ocupado = error_de_bloqueo(
            ruta,
            io::Error::from(io::ErrorKind::WouldBlock),
            Modo::Inmediato,
        );
        assert!(matches!(ocupado, Error::CerrojoOcupado { .. }));
        let otro = error_de_bloqueo(ruta, io::Error::from_raw_os_error(2), Modo::Esperar);
        assert!(matches!(otro, Error::Io { .. }));
    }

    /// Quien lo tiene lo suelta justo en la pausa: con un reloj, un Mac cargado lo soltaría tarde y la prueba fallaría sin motivo.
    #[test]
    fn si_lo_sueltan_en_la_pausa_el_segundo_intento_lo_toma() {
        let base = base("reintento");
        let ruta = base.join("pasada.lock");
        let externo = File::create(&ruta).unwrap();
        externo.try_lock().unwrap();
        let archivo = File::open(&ruta).unwrap();
        let sigue_tomado = intentar_dos_veces(&archivo, || {}).unwrap_err();
        assert_eq!(sigue_tomado.kind(), io::ErrorKind::WouldBlock);
        intentar_dos_veces(&archivo, || drop(externo)).unwrap();
        fs::remove_dir_all(base).unwrap();
    }

    #[test]
    fn falla_si_el_padre_es_un_archivo_o_el_flock_no_se_concede() {
        let base = base("fallo");
        fs::write(base.join("no-carpeta"), b"soy un archivo\n").unwrap();
        let resultado = tomar_con_plazo(base.join("no-carpeta").join("hijo.lock"));
        assert!(matches!(resultado, Err(Error::Io { .. })));
        // El mapeo del flock no soportado: los errnos de SMB y nada más.
        assert!(es_flock_no_soportado(&io::Error::from_raw_os_error(
            ENOTSUP
        )));
        assert!(es_flock_no_soportado(&io::Error::from_raw_os_error(
            EOPNOTSUPP
        )));
        assert!(!es_flock_no_soportado(&io::Error::from_raw_os_error(2)));
        fs::remove_dir_all(base).unwrap();
    }

    #[test]
    fn una_ruta_con_enlace_simbolico_comparte_el_turno() {
        // La ruta vía un enlace simbólico y la directa resuelven a la misma carpeta
        // canónica, así que comparten turno.
        let base_real = base("enlace");
        let base = base_real.join("directa");
        let enlace = base_real.join("enlace");
        std::os::unix::fs::symlink(&base_real, &base).unwrap();
        std::os::unix::fs::symlink(&base_real, &enlace).unwrap();
        let directa = tomar_con_plazo(base.join("pasada.lock")).unwrap();
        let canonica = fs::canonicalize(&base).unwrap();
        assert!(
            REGISTRO
                .lock()
                .unwrap()
                .contains(&canonica.join("pasada.lock"))
        );
        let via_enlace = Cerrojo::intentar(&enlace.join("pasada.lock"));
        assert!(
            matches!(via_enlace, Err(Error::CerrojoOcupado { .. })),
            "la ruta vía el enlace debe compartir turno con la directa"
        );
        drop(directa);
        fs::remove_dir_all(base_real).unwrap();
    }

    #[test]
    fn un_turno_tomado_no_abre_el_archivo_de_nuevo() {
        let base = base("sin-segundo-descriptor");
        let ruta = base.join("pasada.lock");
        let cerrojo = tomar_con_plazo(ruta.clone()).unwrap();
        fs::remove_file(&ruta).unwrap();
        assert!(matches!(
            Cerrojo::intentar(&ruta),
            Err(Error::CerrojoOcupado { .. })
        ));
        assert!(
            !ruta.exists(),
            "con el turno tomado no se debe abrir el archivo"
        );
        drop(cerrojo);
        fs::remove_dir_all(base).unwrap();
    }
}
