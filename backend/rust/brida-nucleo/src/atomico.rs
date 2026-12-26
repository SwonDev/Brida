//! Escritura atómica de archivos: temporal en el mismo directorio, `fsync` y `rename`.

use std::fs;
use std::io::{self, Write as _};
use std::path::{Path, PathBuf};
use std::time::{SystemTime, UNIX_EPOCH};

use crate::Error;

/// Reintentos para crear un temporal con nombre único (colisión de nanosegundos).
const MAX_INTENTOS_TEMPORAL: usize = 16;

/// Escribe `contenido` en `destino` de forma atómica: un temporal en el mismo directorio,
/// `fsync` sobre el temporal y `rename` final. Si algo falla, el destino queda como estaba
/// y el temporal se retira. Crea el directorio padre si falta.
///
/// # Errors
///
/// `Io` si no se pudo crear el directorio, el temporal, la escritura, el `fsync` o el
/// `rename`; un nombre de destino no UTF-8 cuenta como causa de E/S inválida.
pub fn escribir(destino: &Path, contenido: &[u8]) -> Result<(), Error> {
    escribir_con_modo(destino, contenido, None)
}

/// Como [`escribir`], pero el temporal nace con permisos `0600`: el destino nunca es legible por
/// otros usuarios, ni siquiera entre la creación y el `rename` (`tempfile.mkstemp` de Python).
///
/// # Errors
///
/// Los mismos que [`escribir`].
pub fn escribir_privado(destino: &Path, contenido: &[u8]) -> Result<(), Error> {
    escribir_con_modo(destino, contenido, Some(0o600))
}

fn escribir_con_modo(destino: &Path, contenido: &[u8], modo: Option<u32>) -> Result<(), Error> {
    let carpeta = destino
        .parent()
        .filter(|padre| !padre.as_os_str().is_empty())
        .map(Path::to_path_buf)
        .ok_or_else(|| {
            Error::io(
                "la ruta destino no tiene directorio",
                io::Error::other("ruta sin directorio"),
            )
        })?;
    fs::create_dir_all(&carpeta)
        .map_err(|causa| Error::io("al crear el directorio del destino", causa))?;
    let nombre = destino
        .file_name()
        .and_then(|nombre| nombre.to_str())
        .ok_or_else(|| {
            Error::io(
                "el nombre del destino no es UTF-8",
                io::Error::other("nombre no UTF-8"),
            )
        })?;
    let nanos = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |duracion| duracion.as_nanos());
    let (ruta_temporal, mut archivo) = crear_temporal(&carpeta, nombre, nanos, modo)?;
    let sincronizado = volcar_y_sincronizar(&mut archivo, contenido);
    drop(archivo);
    if let Err(causa) = sincronizado {
        retirar(&ruta_temporal);
        return Err(Error::io("al escribir o sincronizar el temporal", causa));
    }
    if let Err(causa) = fs::rename(&ruta_temporal, destino) {
        retirar(&ruta_temporal);
        return Err(Error::io("al renombrar el temporal al destino", causa));
    }
    Ok(())
}

/// Crea el temporal del destino en su propio directorio, con nombre único por nanosegundos
/// y un contador de intentos.
fn crear_temporal(
    carpeta: &Path,
    nombre: &str,
    nanos: u128,
    modo: Option<u32>,
) -> Result<(PathBuf, fs::File), Error> {
    use std::os::unix::fs::OpenOptionsExt as _;
    for intento in 0..MAX_INTENTOS_TEMPORAL {
        let ruta = carpeta.join(format!(".{nombre}.tmp.{nanos}.{intento}"));
        let mut opciones = fs::OpenOptions::new();
        opciones.write(true).create_new(true);
        if let Some(modo) = modo {
            opciones.mode(modo);
        }
        match opciones.open(&ruta) {
            Ok(archivo) => return Ok((ruta, archivo)),
            Err(causa) if causa.kind() == io::ErrorKind::AlreadyExists => {}
            Err(causa) => return Err(Error::io("al crear el temporal", causa)),
        }
    }
    Err(Error::io(
        "no se pudo crear un temporal con nombre único",
        io::Error::other("demasiados intentos"),
    ))
}

/// Retira el temporal tras un fallo: limpieza a prueba de fallos; el fallo ya se reporta.
fn retirar(ruta: &Path) {
    let _ = fs::remove_file(ruta);
}

/// Operaciones de archivo que la escritura atómica necesita; en pruebas se sustituye por un
/// contador para comprobar que el temporal se sincroniza antes del `rename`.
trait Sincronizable {
    fn volcar(&mut self, contenido: &[u8]) -> io::Result<()>;
    fn sincronizar(&mut self) -> io::Result<()>;
}

impl Sincronizable for fs::File {
    fn volcar(&mut self, contenido: &[u8]) -> io::Result<()> {
        self.write_all(contenido)
    }

    fn sincronizar(&mut self) -> io::Result<()> {
        self.sync_all()
    }
}

/// Vuelca el contenido y sincroniza el archivo de forma durable antes del `rename`.
fn volcar_y_sincronizar<A: Sincronizable>(archivo: &mut A, contenido: &[u8]) -> io::Result<()> {
    archivo
        .volcar(contenido)
        .and_then(|()| archivo.sincronizar())
}

#[cfg(test)]
mod pruebas {
    use super::*;
    use std::cell::Cell;

    fn base(nombre: &str) -> PathBuf {
        let nanos = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let ruta = std::env::temp_dir().join(format!(
            "brida-base-01-atomico-{nombre}-{}-{nanos}",
            std::process::id()
        ));
        fs::create_dir_all(&ruta).unwrap();
        ruta
    }

    #[test]
    fn escribe_de_forma_atomica_y_sobrescribe() {
        let base = base("exito");
        let destino = base.join("sub").join("estado.json");
        escribir(&destino, b"primero\n").unwrap();
        assert_eq!(fs::read(&destino).unwrap().as_slice(), b"primero\n");
        escribir(&destino, b"segundo\n").unwrap();
        assert_eq!(fs::read(&destino).unwrap().as_slice(), b"segundo\n");
        // Solo queda el archivo publicado: ningún temporal.
        assert_eq!(fs::read_dir(base.join("sub")).unwrap().count(), 1);
        fs::remove_dir_all(base).unwrap();
    }

    #[test]
    fn si_falla_no_deja_temporales_y_respeta_al_vecino() {
        let base = base("fallo");
        let destino = base.join("estado.json");
        // Un directorio en la ruta destino: el rename fallará y nada se publica.
        fs::create_dir(&destino).unwrap();
        let vecino = base.join("vecino.txt");
        fs::write(&vecino, b"debe sobrevivir\n").unwrap();
        let resultado = escribir(&destino, b"contenido\n");
        assert!(matches!(resultado, Err(Error::Io { .. })));
        assert!(destino.is_dir());
        assert_eq!(fs::read(&vecino).unwrap().as_slice(), b"debe sobrevivir\n");
        // El directorio destino y el vecino; ningún temporal.
        assert_eq!(fs::read_dir(&base).unwrap().count(), 2);
        fs::remove_dir_all(base).unwrap();
    }

    struct Contador {
        archivo: fs::File,
        sincronizaciones: Cell<usize>,
    }

    impl Sincronizable for Contador {
        fn volcar(&mut self, contenido: &[u8]) -> io::Result<()> {
            self.archivo.volcar(contenido)
        }

        fn sincronizar(&mut self) -> io::Result<()> {
            self.sincronizaciones.set(self.sincronizaciones.get() + 1);
            self.archivo.sincronizar()
        }
    }

    #[test]
    fn sincroniza_el_temporal_una_sola_vez() {
        // El fsync del temporal se verifica contando cuántas veces se sincroniza.
        let base = base("sync");
        let ruta = base.join("t");
        let archivo = fs::OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(&ruta)
            .unwrap();
        let mut contador = Contador {
            archivo,
            sincronizaciones: Cell::new(0),
        };
        volcar_y_sincronizar(&mut contador, b"datos\n").unwrap();
        assert_eq!(contador.sincronizaciones.get(), 1);
        assert_eq!(fs::read(&ruta).unwrap().as_slice(), b"datos\n");
        fs::remove_dir_all(base).unwrap();
    }
}
