//! Qué cambia de una foto a otra.

use crate::almacen::Almacen;
use crate::fallo::{Fallo, Hecho};
use crate::git::Git;

/// El modo de un enlace simbólico en git.
pub(crate) const ENLACE: &str = "120000";

/// Un archivo en una foto: su modo y su objeto.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct Version {
    pub(crate) modo: String,
    pub(crate) objeto: String,
}

/// Un archivo que no es igual en las dos.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct Cambio {
    pub(crate) ruta: String,
    pub(crate) antes: Option<Version>,
    pub(crate) despues: Option<Version>,
}

/// Lo que cambia de `de` a `a`, archivo a archivo. Uno que cambia de sitio sale como borrado y como nuevo.
pub(crate) fn entre(git: &Git, almacen: &Almacen, de: &str, a: &str) -> Hecho<Vec<Cambio>> {
    let salida = git
        .orden([
            "diff-tree",
            "-r",
            "-z",
            "--raw",
            "--no-renames",
            "--full-index",
        ])
        .y(de)
        .y(a)
        .leyendo(&almacen.guardados())
        .bytes()?;
    let mut campos = salida.split(|&b| b == 0).filter(|c| !c.is_empty());
    let mut cambios = Vec::new();
    while let (Some(datos), Some(ruta)) = (campos.next(), campos.next()) {
        cambios.push(
            cambio(datos, ruta)
                .ok_or_else(|| Fallo::interno("git diff-tree", "respuesta desconocida"))?,
        );
    }
    Ok(cambios)
}

/// `:100644 100755 <objeto> <objeto> M` y la ruta. Un modo todo ceros es que no estaba.
fn cambio(datos: &[u8], ruta: &[u8]) -> Option<Cambio> {
    let datos = std::str::from_utf8(datos).ok()?.strip_prefix(':')?;
    let mut partes = datos.split(' ');
    let (modo_antes, modo_despues) = (partes.next()?, partes.next()?);
    let (antes, despues) = (partes.next()?, partes.next()?);
    let version = |modo: &str, objeto: &str| {
        (modo != "000000").then(|| Version {
            modo: modo.to_owned(),
            objeto: objeto.to_owned(),
        })
    };
    Some(Cambio {
        ruta: String::from_utf8(ruta.to_vec()).ok()?,
        antes: version(modo_antes, antes),
        despues: version(modo_despues, despues),
    })
}

/// Lo que sale de juntar dos versiones de una misma carpeta.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct Union {
    /// Los archivos ya unidos. Donde chocan, con las dos versiones dentro o con una de ellas.
    pub(crate) arbol: String,
    /// Los archivos que chocan.
    pub(crate) choca: Vec<String>,
}

/// Junta `una` y `otra`, que salieron las dos de `base`, sin tocar ninguna carpeta.
pub(crate) fn unir(
    git: &Git,
    almacen: &Almacen,
    base: &str,
    una: &str,
    otra: &str,
) -> Hecho<Union> {
    let respuesta = git
        .orden([
            "merge-tree",
            "--write-tree",
            "-z",
            "--name-only",
            "--no-messages",
        ])
        .y("--allow-unrelated-histories")
        .y(format!("--merge-base={base}"))
        .y(una)
        .y(otra)
        .repo(&almacen.guardados())
        .correr()?;
    // 0 es que se ha unido y 1, que algo choca. Lo demás es un fallo.
    if !matches!(respuesta.codigo, 0 | 1) {
        return Err(respuesta.fallo("git merge-tree"));
    }
    let mut partes = crate::git::rutas(&respuesta.salida)?.into_iter();
    let arbol = partes
        .next()
        .ok_or_else(|| Fallo::interno("git merge-tree", "respuesta vacía"))?;
    let mut choca: Vec<String> = partes.collect();
    choca.sort();
    choca.dedup();
    if respuesta.codigo == 1 && choca.is_empty() {
        return Err(Fallo::interno("git merge-tree", "choca y no dice dónde"));
    }
    Ok(Union { arbol, choca })
}

/// El árbol `de` con las versiones de `otro` en `rutas`.
pub(crate) fn con_las_de(
    git: &Git,
    almacen: &Almacen,
    de: &str,
    otro: &str,
    rutas: &[String],
) -> Hecho<String> {
    if rutas.is_empty() {
        return Ok(de.to_owned());
    }
    let mut cambios = entre(git, almacen, de, otro)?;
    cambios.retain(|c| rutas.contains(&c.ruta));
    aplicar(git, almacen, de, &cambios)
}

/// El árbol `de`, al que se llega con `cambios`, sin los permisos de ejecutar que traen: hay discos que no los guardan, y
/// ahí parecería que la persona ha tocado esos archivos.
pub(crate) fn sin_ejecutables(
    git: &Git,
    almacen: &Almacen,
    de: &str,
    mut cambios: Vec<Cambio>,
) -> Hecho<String> {
    cambios.retain_mut(|c| {
        let normal = |v: &Version| v.modo.starts_with("100");
        let Some(despues) = c.despues.as_mut().filter(|v| normal(v)) else {
            return false;
        };
        let antes = c.antes.as_ref().filter(|v| normal(v));
        let modo = antes.map_or("100644", |v| v.modo.as_str());
        let sobra = despues.modo != modo;
        modo.clone_into(&mut despues.modo);
        sobra
    });
    aplicar(git, almacen, de, &cambios)
}

pub(crate) fn aplicar(git: &Git, almacen: &Almacen, de: &str, cambios: &[Cambio]) -> Hecho<String> {
    let indice = almacen.raiz.join("indices").join("unir");
    let orden = |argumentos: Vec<&str>| {
        git.orden([])
            .mas(argumentos.into_iter().map(str::to_owned))
            .repo(&almacen.guardados())
            .indice(&indice)
    };
    orden(vec!["read-tree", de]).hacer()?;
    // Primero lo que se quita: una carpeta puede pasar a ser un archivo.
    let mut entrada = Vec::new();
    for se_quita in [true, false] {
        for cambio in cambios {
            let linea = match (&cambio.antes, &cambio.despues) {
                (Some(antes), None) if se_quita => {
                    format!("0 {} 0\t{}", antes.objeto, cambio.ruta)
                }
                (_, Some(despues)) if !se_quita => {
                    format!("{} {} 0\t{}", despues.modo, despues.objeto, cambio.ruta)
                }
                _ => continue,
            };
            entrada.extend_from_slice(linea.as_bytes());
            entrada.push(0);
        }
    }
    orden(vec!["update-index", "-z", "--index-info"])
        .entrada(entrada)
        .hacer()?;
    orden(vec!["write-tree"]).texto()
}

/// Lo que ocupa un archivo guardado, en bytes.
pub(crate) fn largo(git: &Git, almacen: &Almacen, objeto: &str) -> Hecho<u64> {
    let largo = git.orden(["cat-file", "-s"]).y(objeto);
    let largo = largo.leyendo(&almacen.guardados()).texto()?;
    largo
        .parse()
        .map_err(|_| Fallo::interno("git cat-file", "respuesta desconocida"))
}

/// Guarda un contenido y dice qué objeto es.
pub(crate) fn apuntar(git: &Git, almacen: &Almacen, contenido: &[u8]) -> Hecho<String> {
    git.orden(["hash-object", "-w", "--stdin"])
        .repo(&almacen.guardados())
        .entrada(contenido.to_vec())
        .texto()
}

/// El contenido de un archivo guardado.
pub(crate) fn contenido(git: &Git, almacen: &Almacen, objeto: &str) -> Hecho<Vec<u8>> {
    git.orden(["cat-file", "blob"])
        .y(objeto)
        .leyendo(&almacen.guardados())
        .bytes()
}

/// Si quedan marcas de dos versiones sin juntar, como las pone git.
pub(crate) fn con_marcas(contenido: &[u8]) -> bool {
    let empieza = |marca: &[u8]| {
        contenido
            .split(|&b| b == b'\n')
            .any(|l| l.starts_with(marca))
    };
    empieza(b"<<<<<<< ") && empieza(b">>>>>>> ")
}

#[cfg(test)]
mod pruebas {
    use super::{cambio, con_marcas};

    #[test]
    fn lee_un_cambio() {
        let c = cambio(b":000000 100644 0000 abcd A", "año.txt".as_bytes()).expect("se entiende");
        assert_eq!(c.ruta, "año.txt");
        assert_eq!(c.antes, None);
        assert_eq!(c.despues.map(|v| v.objeto).as_deref(), Some("abcd"));
        assert_eq!(cambio(b"otra cosa", b"x"), None);
    }

    #[test]
    fn reconoce_las_marcas() {
        assert!(con_marcas(b"a\n<<<<<<< una\nb\n=======\nc\n>>>>>>> otra\n"));
        assert!(!con_marcas(b"titulo\n=======\n"));
        assert!(!con_marcas(b"x <<<<<<< y >>>>>>> z\n"));
    }
}
