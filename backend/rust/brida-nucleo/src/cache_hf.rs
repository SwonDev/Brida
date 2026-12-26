//! `cache_hf.py`: qué hay detrás de cada archivo de la caché de Hugging Face, para lo que ya lee Rust.
//! Lo que borra y libera sigue en el original.
//!
//! ```text
//! models--org--repo/snapshots/<revisión>/<archivo>  →  models--org--repo/blobs/<etag>
//! models--org--repo/blobs/<etag>                    →  blobs/<xx>/<hash de Xet>   (almacén común)
//! ```
//!
//! El nombre del blob del repositorio es, si es LFS, el sha256 del archivo; el del almacén común se calcula de otra
//! forma y nunca lo es.

use std::io::{Error, ErrorKind};

use crate::posix;
use crate::util;

const MAX_SALTOS: usize = 8;

/// El archivo de un repositorio y dónde está su contenido.
struct Blob {
    ruta: String,
    real: String,
}

fn es_repo(nombre: &str) -> bool {
    ["models--", "datasets--", "spaces--", "kernels--"]
        .iter()
        .any(|p| nombre.strip_prefix(p).is_some_and(|r| !r.is_empty()))
}

fn es_sha256(nombre: &str) -> bool {
    nombre.len() == 64
        && nombre
            .bytes()
            .all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f'))
}

fn base(ruta: &str) -> &str {
    ruta.rsplit_once('/').map_or(ruta, |(_, n)| n)
}

/// `(caché, carpeta del repositorio)` si la ruta es `<caché>/<repositorio>/blobs/<etag>`.
fn de_repo(ruta: &str) -> Option<(&str, &str)> {
    let (carpeta, etag) = ruta.rsplit_once('/')?;
    let repo = carpeta.strip_suffix("/blobs")?;
    let (hub, nombre) = repo.rsplit_once('/')?;
    (!etag.is_empty() && !hub.is_empty() && es_repo(nombre)).then_some((hub, repo))
}

/// La caché, si la ruta es `<caché>/blobs/<xx>/<hash>`: un blob común, y no su cerrojo ni sus referencias.
fn de_comun(ruta: &str) -> Option<&str> {
    let (carpeta, nombre) = ruta.rsplit_once('/')?;
    let (blobs, prefijo) = carpeta.rsplit_once('/')?;
    let hub = blobs.strip_suffix("/blobs")?;
    (es_sha256(nombre)
        && prefijo.len() == 2
        && nombre.starts_with(prefijo)
        && !hub.is_empty()
        && !es_repo(base(hub)))
    .then_some(hub)
}

fn es_enlace(ruta: &str) -> bool {
    std::fs::symlink_metadata(ruta).is_ok_and(|m| m.file_type().is_symlink())
}

/// La carpeta, resuelta; el último tramo, tal cual: es el que puede ser un enlace que interesa.
fn lexica(ruta: &str) -> String {
    let cwd = std::env::current_dir().map_or_default(|c| c.to_string_lossy().into_owned());
    let absoluta = util::abspath(ruta, &cwd);
    posix::unir(
        &util::realpath(&util::directorio(&absoluta)),
        &[base(&absoluta)],
    )
}

fn salto(enlace: &str) -> Result<String, Error> {
    let destino = std::fs::read_link(enlace)?
        .into_os_string()
        .into_string()
        .map_err(|_| Error::from(ErrorKind::InvalidData))?;
    Ok(lexica(&posix::unir(&util::directorio(enlace), &[&destino])))
}

/// El blob de un repositorio, si su contenido está en él o en el almacén común de su misma caché.
fn blob(ruta: &str) -> Result<Option<Blob>, Error> {
    let Some((hub, _)) = de_repo(ruta) else {
        return Ok(None);
    };
    let real = if es_enlace(ruta) {
        let destino = salto(ruta)?;
        if de_comun(&destino) != Some(hub) || es_enlace(&destino) {
            return Ok(None);
        }
        destino
    } else {
        ruta.to_owned()
    };
    Ok(Some(Blob {
        ruta: ruta.to_owned(),
        real,
    }))
}

/// El blob de un repositorio o el blob común en el que acaba una ruta.
fn seguir(ruta: &str) -> Result<Option<String>, Error> {
    let mut actual = lexica(ruta);
    for _ in 0..MAX_SALTOS {
        if de_repo(&actual).is_some() || de_comun(&actual).is_some() {
            return Ok(Some(actual));
        }
        if !es_enlace(&actual) {
            break;
        }
        actual = salto(&actual)?;
    }
    Ok(None)
}

/// Los blobs de repositorio que enlazan un blob común, en orden. Cuenta cualquier carpeta con `blobs`, también las de
/// un tipo de repositorio que aún no se conoce.
fn usos(comun: &str) -> Result<Vec<String>, Error> {
    let Some(hub) = de_comun(comun) else {
        return Ok(Vec::new());
    };
    let mut res = Vec::new();
    for repo in std::fs::read_dir(hub)? {
        let blobs = repo?.path().join("blobs");
        if std::fs::symlink_metadata(&blobs).is_err() {
            continue;
        }
        for entrada in std::fs::read_dir(&blobs)? {
            let entrada = entrada?;
            if !entrada.file_type()?.is_symlink() {
                continue;
            }
            let enlace = entrada
                .path()
                .into_os_string()
                .into_string()
                .map_err(|_| Error::from(ErrorKind::InvalidData))?;
            if salto(&enlace)? == comun {
                res.push(enlace);
            }
        }
    }
    res.sort();
    Ok(res)
}

/// `sha256_de(ruta)`: el sha256 publicado de un archivo LFS de la caché, venga la ruta de donde venga.
/// `None` si no consta: entonces solo vale calcularlo.
#[must_use]
pub fn sha256_de(ruta: &str) -> Option<String> {
    let destino = seguir(ruta).ok()??;
    let hallado = if de_repo(&destino).is_some() {
        blob(&destino).ok()??
    } else {
        // Un enlace directo al almacén común: vale cualquiera de los repositorios que lo usan.
        usos(&destino)
            .ok()?
            .iter()
            .find_map(|u| blob(u).ok().flatten())?
    };
    let nombre = base(&hallado.ruta);
    es_sha256(nombre).then(|| nombre.to_owned())
}

/// `repo_de(ruta)`: el `org/modelo` del que sale un archivo o una carpeta, o `None` si no es de la caché.
#[must_use]
pub fn repo_de(ruta: &str) -> Option<String> {
    let destino = seguir(ruta).ok()?;
    let carpetas = match destino {
        Some(d) if de_repo(&d).is_none() => usos(&d).ok()?,
        otro => vec![otro.unwrap_or_else(|| util::realpath(ruta))],
    };
    carpetas
        .iter()
        .filter_map(|c| c.split('/').skip(1).find(|p| es_repo(p)))
        .filter_map(|n| n.strip_prefix("models--"))
        .min()
        .map(|n| n.replacen("--", "/", 1))
}

/// `real_de_instantanea(ruta, repo_dir)`: el archivo que se abre al leer uno de la instantánea de ese repositorio.
/// Solo admite el propio archivo, su blob o, detrás de él, el blob común.
#[must_use]
pub fn real_de_instantanea(ruta: &str, repo_dir: &str) -> Option<String> {
    let repo = util::realpath(repo_dir);
    let actual = lexica(ruta);
    if !actual.starts_with(&format!("{repo}/snapshots/")) {
        return None;
    }
    if !es_enlace(&actual) {
        return Some(actual);
    }
    let destino = salto(&actual).ok()?;
    if de_repo(&destino)?.1 != repo {
        return None;
    }
    blob(&destino).ok()?.map(|b| b.real)
}

#[cfg(test)]
mod pruebas {
    use std::fs;
    use std::os::unix::fs::symlink;

    use super::*;

    const REV: &str = "cccccccccccccccccccccccccccccccccccccccc";

    /// Una caché con dos repositorios: comparten un blob común y el primero tiene además un archivo pequeño.
    fn cache(nombre: &str) -> (String, String, String) {
        let raiz = std::env::temp_dir().join(format!("cache-hf-{nombre}-{}", std::process::id()));
        let _ = fs::remove_dir_all(&raiz);
        let hub = raiz.join("hub");
        let (sha, xet) = ("a1".repeat(32), "b2".repeat(32));
        fs::create_dir_all(hub.join("blobs/b2")).unwrap();
        fs::write(hub.join("blobs/b2").join(&xet), b"pesos").unwrap();
        for repo in ["models--org--uno", "models--org--dos"] {
            let base = hub.join(repo);
            fs::create_dir_all(base.join("blobs")).unwrap();
            fs::create_dir_all(base.join("snapshots").join(REV)).unwrap();
            symlink(
                format!("../../blobs/b2/{xet}"),
                base.join("blobs").join(&sha),
            )
            .unwrap();
            symlink(
                format!("../../blobs/{sha}"),
                base.join("snapshots").join(REV).join("m.safetensors"),
            )
            .unwrap();
        }
        let hub = util::realpath(hub.to_str().unwrap());
        (hub, sha, xet)
    }

    fn borrar(hub: &str) {
        fs::remove_dir_all(util::directorio(hub)).unwrap();
    }

    #[test]
    fn el_sha256_y_el_repositorio_salen_del_blob_del_repositorio() {
        let (hub, sha, xet) = cache("nombres");
        let archivo = format!("{hub}/models--org--uno/snapshots/{REV}/m.safetensors");
        let comun = format!("{hub}/blobs/b2/{xet}");
        assert_eq!(sha256_de(&archivo).as_ref(), Some(&sha));
        assert_eq!(repo_de(&archivo).as_deref(), Some("org/uno"));
        assert_eq!(sha256_de(&comun).as_ref(), Some(&sha), "lo da quien lo usa");
        assert_eq!(repo_de(&comun).as_deref(), Some("org/dos"), "el primero");
        for repo in ["uno", "dos"] {
            fs::remove_file(format!("{hub}/models--org--{repo}/blobs/{sha}")).unwrap();
        }
        assert_eq!(sha256_de(&comun), None, "el nombre común no es un sha256");
        assert_eq!(repo_de(&comun), None);
        borrar(&hub);
    }

    #[test]
    fn un_repositorio_de_cualquier_tipo_usa_el_blob_comun() {
        let (hub, sha, xet) = cache("tipos");
        let comun = format!("{hub}/blobs/b2/{xet}");
        for repo in ["uno", "dos"] {
            fs::remove_dir_all(format!("{hub}/models--org--{repo}")).unwrap();
        }
        for (tipo, publicado) in [
            ("datasets", Some(&sha)),
            ("spaces", Some(&sha)),
            ("kernels", Some(&sha)),
            ("tipo-nuevo", None),
        ] {
            let repo = format!("{hub}/{tipo}--org--k");
            fs::create_dir_all(format!("{repo}/blobs")).unwrap();
            let enlace = format!("{repo}/blobs/{sha}");
            symlink(format!("../../blobs/b2/{xet}"), &enlace).unwrap();
            assert_eq!(usos(&comun).unwrap(), [enlace], "{tipo}");
            assert_eq!(sha256_de(&comun).as_ref(), publicado, "{tipo}");
            assert_eq!(repo_de(&comun), None, "{tipo} no es un modelo");
            fs::remove_dir_all(repo).unwrap();
        }
        borrar(&hub);
    }

    #[test]
    fn el_repositorio_de_una_carpeta_y_lo_que_no_es_de_la_cache() {
        let (hub, _, _) = cache("carpetas");
        let montaje = format!("{hub}/montaje");
        symlink(format!("{hub}/models--org--uno/snapshots/{REV}"), &montaje).unwrap();
        assert_eq!(repo_de(&montaje).as_deref(), Some("org/uno"));
        assert_eq!(
            repo_de("/x/hub/models--Org--Nombre--v2/blobs/abc").as_deref(),
            Some("Org/Nombre--v2"),
            "el primer `--` separa la organización"
        );
        assert_eq!(repo_de("/x/imagen/a.safetensors"), None);
        assert_eq!(sha256_de(&format!("/x/{}", "a1".repeat(32))), None);
        borrar(&hub);
    }

    #[test]
    fn solo_admite_la_cadena_de_siempre() {
        let (hub, sha, xet) = cache("cadena");
        let repo = format!("{hub}/models--org--uno");
        let archivo = |n: &str| format!("{repo}/snapshots/{REV}/{n}");
        let comun = format!("{hub}/blobs/b2/{xet}");
        assert_eq!(
            real_de_instantanea(&archivo("m.safetensors"), &repo).as_ref(),
            Some(&comun)
        );
        fs::write(archivo("propio"), b"{}").unwrap();
        assert_eq!(
            real_de_instantanea(&archivo("propio"), &repo),
            Some(archivo("propio"))
        );
        let fuera = format!("{hub}/fuera");
        fs::write(&fuera, b"x").unwrap();
        let salto_de_mas = format!("{hub}/blobs/cd/{}", "cd".repeat(32));
        fs::create_dir_all(format!("{hub}/blobs/cd")).unwrap();
        symlink(&comun, &salto_de_mas).unwrap();
        symlink(&fuera, format!("{repo}/blobs/fuera")).unwrap();
        symlink(&salto_de_mas, format!("{repo}/blobs/salto")).unwrap();
        for (nombre, destino) in [
            ("a", fuera),
            ("b", comun),
            ("c", format!("{hub}/models--org--dos/blobs/{sha}")),
            ("d", format!("{repo}/blobs/fuera")),
            ("e", format!("{repo}/blobs/salto")),
        ] {
            symlink(destino, archivo(nombre)).unwrap();
            assert_eq!(
                real_de_instantanea(&archivo(nombre), &repo),
                None,
                "{nombre}"
            );
        }
        borrar(&hub);
    }
}
