//! `_candidatas`, `_firma` y `_es_imagen`: las imágenes que se indexan y cuándo han cambiado.

use std::fs;
use std::io::Read as _;
use std::os::unix::fs::MetadataExt as _;
use std::path::Path;

use brida_nucleo::RutasBrida;
use brida_nucleo::estado::Fallo;

use super::{EXTENSIONES, MAX_BYTES_IMAGEN, MAX_IMAGENES, hexadecimal, raiz_cache, unir};

/// Una imagen que se puede indexar, con lo que se guarda de ella.
pub(super) struct Candidata {
    pub(super) ambito: &'static str,
    pub(super) ruta: String,
    pub(super) job_id: Option<String>,
    pub(super) tipo: Option<String>,
    pub(super) clave: Option<String>,
}

/// `_candidatas(ambitos)`: las salidas de las generaciones y las miniaturas del catálogo, con el tope
/// de `MAX_IMAGENES` entre las dos.
pub(super) fn candidatas(rutas: &RutasBrida, ambitos: &[&str]) -> Result<Vec<Candidata>, Fallo> {
    let mut lista = Vec::new();
    if ambitos.contains(&"generaciones") && generaciones(rutas.generaciones(), &mut lista)? {
        return Ok(lista);
    }
    if ambitos.contains(&"catalogo") {
        catalogo(&raiz_cache(rutas), &mut lista)?;
    }
    Ok(lista)
}

/// Las salidas de las generaciones en el orden de `os.walk`: carpetas ordenadas sin las ocultas ni
/// `previas`, los enlaces a carpetas sin recorrer y, en cada carpeta, los archivos antes que las
/// subcarpetas. `true` si se llegó al tope.
pub(super) fn generaciones(raiz: &str, lista: &mut Vec<Candidata>) -> Result<bool, Fallo> {
    if !Path::new(raiz).is_dir() {
        return Ok(false);
    }
    let mut pendientes = vec![(raiz.to_owned(), Vec::<String>::new())];
    while let Some((carpeta, partes)) = pendientes.pop() {
        let Ok(entradas) = fs::read_dir(&carpeta) else {
            continue;
        };
        let mut carpetas = Vec::new();
        let mut nombres = Vec::new();
        for entrada in entradas {
            let Ok(entrada) = entrada else {
                continue;
            };
            // Un nombre que no es UTF-8 lo trata `os.walk` con sustitutos: lo resuelve el original.
            let nombre = entrada
                .file_name()
                .into_string()
                .map_err(|_| Fallo::Original)?;
            let ruta = unir(&carpeta, &nombre);
            // `scandir().is_dir()` sigue los enlaces, pero `os.walk` no baja por ellos.
            let es_carpeta = Path::new(&ruta).is_dir();
            let es_enlace = entrada.file_type().is_ok_and(|t| t.is_symlink());
            if es_carpeta {
                if !es_enlace && !nombre.starts_with('.') && nombre != "previas" {
                    carpetas.push(nombre);
                }
            } else {
                nombres.push(nombre);
            }
        }
        nombres.sort_unstable();
        for nombre in nombres {
            let minusculas = nombre.to_lowercase();
            if EXTENSIONES.iter().any(|e| minusculas.ends_with(e))
                && !nombre.starts_with('.')
                && !nombre.starts_with("entrada")
            {
                // `relpath(ruta, GENERACIONES).split(os.sep)`.
                let tipo = partes.first().cloned();
                let job_id = partes
                    .get(2)
                    .filter(|p| partes.len() >= 3 && hexadecimal(p, 6, 32))
                    .cloned();
                lista.push(Candidata {
                    ambito: "generaciones",
                    ruta: unir(&carpeta, &nombre),
                    job_id,
                    tipo,
                    clave: None,
                });
            }
            if lista.len() >= MAX_IMAGENES {
                return Ok(true);
            }
        }
        carpetas.sort_unstable();
        // Pila: la primera carpeta en orden sale la primera.
        for nombre in carpetas.into_iter().rev() {
            let mut hijas = partes.clone();
            hijas.push(nombre.clone());
            pendientes.push((unir(&carpeta, &nombre), hijas));
        }
    }
    Ok(false)
}

/// Las miniaturas de la caché: los nombres de 64 hexadecimales, en orden.
fn catalogo(raiz: &str, lista: &mut Vec<Candidata>) -> Result<(), Fallo> {
    if !Path::new(raiz).is_dir() {
        return Ok(());
    }
    // `os.listdir` que falla lanza en el original.
    let mut nombres = Vec::new();
    for entrada in fs::read_dir(raiz).map_err(|_| Fallo::Original)? {
        let entrada = entrada.map_err(|_| Fallo::Original)?;
        // Un nombre que no es UTF-8 nunca es una clave.
        if let Ok(nombre) = entrada.file_name().into_string() {
            nombres.push(nombre);
        }
    }
    nombres.sort_unstable();
    for nombre in nombres {
        if hexadecimal(&nombre, 64, 64) {
            lista.push(Candidata {
                ambito: "catalogo",
                ruta: unir(raiz, &nombre),
                job_id: None,
                tipo: None,
                clave: Some(nombre),
            });
        }
        if lista.len() >= MAX_IMAGENES {
            break;
        }
    }
    Ok(())
}

/// `_firma(ruta)`: `tamaño:inodo:int(st_mtime)` de un archivo regular, no enlace, de 1 byte a 8 MiB.
pub(super) fn firma(ruta: &str) -> Option<String> {
    let datos = fs::symlink_metadata(ruta).ok()?;
    if !datos.file_type().is_file() || !(1..=MAX_BYTES_IMAGEN).contains(&datos.len()) {
        return None;
    }
    Some(format!(
        "{}:{}:{}",
        datos.len(),
        datos.ino(),
        segundos(datos.mtime(), datos.mtime_nsec())
    ))
}

/// `int(st_mtime)`: Python suma los segundos y los nanosegundos en un `double` y trunca.
#[expect(
    clippy::as_conversions,
    clippy::cast_precision_loss,
    clippy::cast_possible_truncation,
    reason = "`sec + nsec * 1e-9` en `double` e `int()`, como CPython"
)]
fn segundos(segundos: i64, nanosegundos: i64) -> i64 {
    (segundos as f64 + nanosegundos as f64 * 1e-9).trunc() as i64
}

/// `_es_imagen(ruta)`: la firma de PNG, JPEG o WebP en la cabecera.
pub(super) fn es_imagen(ruta: &str) -> bool {
    let mut cabeza = Vec::with_capacity(12);
    let Ok(archivo) = fs::File::open(ruta) else {
        return false;
    };
    if archivo.take(12).read_to_end(&mut cabeza).is_err() {
        return false;
    }
    cabeza.starts_with(b"\x89PNG\r\n\x1a\n")
        || cabeza.starts_with(b"\xff\xd8\xff")
        || (cabeza.starts_with(b"RIFF") && cabeza.get(8..12) == Some(b"WEBP"))
}

/// `next(c["ruta"] for c in _candidatas(("generaciones",)) if c["job_id"] == job)`.
pub(super) fn imagen_de_generacion(raiz: &str, job: &str) -> Result<Option<String>, Fallo> {
    let mut lista = Vec::new();
    generaciones(raiz, &mut lista)?;
    Ok(lista
        .into_iter()
        .find(|c| c.job_id.as_deref() == Some(job))
        .map(|c| c.ruta))
}

#[cfg(test)]
mod pruebas {
    use super::segundos;

    #[test]
    fn la_firma_trunca_el_mtime_en_double_como_cpython() {
        assert_eq!(segundos(10, 600_000_000), 10);
        // `1700000000.999999999` no cabe en un `double`: se queda en `1700000001.0` antes de truncar.
        assert_eq!(segundos(1_700_000_000, 999_999_999), 1_700_000_001);
    }
}
