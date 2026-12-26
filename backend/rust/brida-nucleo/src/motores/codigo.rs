//! El código de un repositorio sin usar git (`descargar_codigo` y `_arbol_git` de `motores.py`).
//!
//! En un Mac sin las herramientas de Apple no hay git. El archivo que sirve GitHub solo se acepta si su contenido da el
//! mismo árbol que el commit: es lo que git comprueba al clonar.

use std::os::unix::ffi::OsStrExt as _;
use std::os::unix::fs::PermissionsExt as _;
use std::path::Path;

use serde_json::Value;
use sha1::{Digest as _, Sha1};

use super::error::ErrorMotor;
use super::paquete::{descargar, extraer_tar, hex};
use super::red::Red;

/// Tope del archivo de código de un repositorio: GitHub no dice antes cuánto ocupa.
const TOPE_CODIGO: u64 = 1 << 30;

fn sistema(e: &std::io::Error) -> ErrorMotor {
    ErrorMotor::sistema(format!("[Errno] {e}"))
}

fn objeto(clase: &str, tam: u64) -> Sha1 {
    Sha1::new_with_prefix(format!("{clase} {tam}\0"))
}

/// `util.blob_git(ruta)`: el identificador que git da al contenido de un archivo; de un enlace, al de su destino.
fn blob_git(ruta: &Path) -> std::io::Result<[u8; 20]> {
    if ruta.is_symlink() {
        let destino = std::fs::read_link(ruta)?;
        let bytes = destino.as_os_str().as_bytes();
        let tam = u64::try_from(bytes.len()).unwrap_or(u64::MAX);
        return Ok(objeto("blob", tam).chain_update(bytes).finalize().into());
    }
    let mut archivo = std::fs::File::open(ruta)?;
    let mut suma = objeto("blob", archivo.metadata()?.len());
    let mut bloque = vec![0_u8; 1 << 20];
    loop {
        let leidos = std::io::Read::read(&mut archivo, &mut bloque)?;
        match bloque.get(..leidos) {
            Some(trozo) if !trozo.is_empty() => suma.update(trozo),
            _ => return Ok(suma.finalize().into()),
        }
    }
}

/// `_arbol_git(carpeta)`: el identificador que git da a su contenido (su objeto «tree»), o `None` si está vacía.
fn arbol_git(carpeta: &Path) -> std::io::Result<Option<[u8; 20]>> {
    let mut entradas: Vec<(Vec<u8>, Vec<u8>)> = Vec::new();
    for entrada in std::fs::read_dir(carpeta)? {
        let entrada = entrada?;
        let ruta = entrada.path();
        let nombre = entrada.file_name().as_bytes().to_vec();
        let tipo = entrada.file_type()?;
        let (modo, suma): (&[u8], _) = if tipo.is_dir() {
            // git no guarda carpetas vacías.
            let Some(suma) = arbol_git(&ruta)? else {
                continue;
            };
            (b"40000 ", suma)
        } else if tipo.is_symlink() {
            (b"120000 ", blob_git(&ruta)?)
        } else if entrada.metadata()?.permissions().mode() & 0o100 != 0 {
            (b"100755 ", blob_git(&ruta)?)
        } else {
            (b"100644 ", blob_git(&ruta)?)
        };
        let linea = [modo, &nombre, b"\0", &suma].concat();
        // git ordena las carpetas como si su nombre acabara en «/».
        let mut clave = nombre;
        if tipo.is_dir() {
            clave.push(b'/');
        }
        entradas.push((clave, linea));
    }
    if entradas.is_empty() {
        return Ok(None);
    }
    entradas.sort();
    let cuerpo: Vec<u8> = entradas.into_iter().flat_map(|(_, linea)| linea).collect();
    let tam = u64::try_from(cuerpo.len()).unwrap_or(u64::MAX);
    Ok(Some(
        objeto("tree", tam).chain_update(&cuerpo).finalize().into(),
    ))
}

fn es_sha(texto: &str) -> bool {
    texto.len() == 40
        && texto
            .bytes()
            .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
}

/// `descargar_codigo(repo, commit, codigo, arbol)`: deja en `codigo` el código de `commit`. `arbol` es el fijado en el
/// registro; sin él se pregunta a GitHub, que es también quien dice a qué commit apunta una etiqueta.
///
/// # Errors
///
/// `SinMotor` si el commit o el árbol no son válidos o el contenido no es el del commit; los de la red y del disco.
pub fn descargar_codigo(
    red: &dyn Red,
    repo: &str,
    commit: &str,
    codigo: &Path,
    arbol: Option<&str>,
) -> Result<(), ErrorMotor> {
    if !es_sha(commit) {
        return Err(ErrorMotor::sin_motor("commit no válido; no se instala"));
    }
    let corto = commit.get(..12).unwrap_or(commit);
    let arbol = if let Some(fijado) = arbol {
        fijado.to_owned()
    } else {
        let url = format!("https://api.github.com/repos/{repo}/git/commits/{commit}");
        let datos = red.get_json(&url)?;
        let es_el_pedido = datos.get("sha").and_then(Value::as_str) == Some(commit);
        datos
            .pointer("/tree/sha")
            .and_then(Value::as_str)
            .filter(|_| es_el_pedido)
            .unwrap_or("")
            .to_owned()
    };
    if !es_sha(&arbol) {
        return Err(ErrorMotor::sin_motor(format!(
            "no se pudo comprobar el contenido del commit {corto}; no se instala"
        )));
    }
    let junto = |sufijo: &str| {
        let mut ruta = codigo.as_os_str().to_owned();
        ruta.push(sufijo);
        std::path::PathBuf::from(ruta)
    };
    let (archivo, extraido) = (junto(".tar.gz"), junto(".extraido"));
    let url = format!("https://codeload.github.com/{repo}/tar.gz/{commit}");
    let resultado = descargar(red, &url, &archivo, None, TOPE_CODIGO)
        .and_then(|_| extraer_tar(&archivo, &extraido))
        .and_then(|()| {
            let raices = std::fs::read_dir(&extraido)
                .and_then(Iterator::collect::<Result<Vec<_>, _>>)
                .map_err(|e| sistema(&e))?;
            let real = match raices.as_slice() {
                [raiz] => arbol_git(&raiz.path()).map_err(|e| sistema(&e))?,
                _ => None,
            };
            match raices.first() {
                Some(raiz) if real.is_some_and(|r| hex(&r) == arbol) => {
                    std::fs::rename(raiz.path(), codigo).map_err(|e| sistema(&e))
                }
                _ => Err(ErrorMotor::sin_motor(format!(
                    "el código descargado no es el del commit {corto}; no se instala"
                ))),
            }
        });
    let _ = std::fs::remove_file(&archivo);
    let _ = std::fs::remove_dir_all(&extraido);
    resultado
}

#[cfg(test)]
mod pruebas {
    use std::os::unix::fs::symlink;

    use serde_json::json;

    use super::*;
    use crate::apoyo_pruebas::TempDir;
    use crate::motores::red::RedFija;

    const COMMIT: &str = "cccccccccccccccccccccccccccccccccccccccc";
    /// `git write-tree` de lo que escribe [`escribir`].
    const ARBOL: &str = "4f0e4c2b10a574aa5d2a7b659f28f9ee4dffa2a8";

    /// «a.txt», «a/» y «a0»: git ordena una carpeta como si su nombre acabara en «/».
    fn escribir(raiz: &Path) {
        std::fs::create_dir_all(raiz.join("a")).expect("carpeta");
        for (ruta, contenido) in [
            ("a.txt", "uno\n"),
            ("a/b.py", "print('año')\n"),
            ("a0", ""),
            ("setup.sh", "#!/bin/sh\n"),
        ] {
            std::fs::write(raiz.join(ruta), contenido).expect("archivo");
        }
        std::fs::set_permissions(
            raiz.join("setup.sh"),
            std::fs::Permissions::from_mode(0o755),
        )
        .expect("permisos");
        symlink("a/b.py", raiz.join("enlace")).expect("enlace");
    }

    /// Lo que sirve GitHub: un `tar.gz` con todo dentro de una carpeta.
    fn red_con(raiz: &Path) -> RedFija {
        let salida = std::process::Command::new("/usr/bin/tar")
            .env("COPYFILE_DISABLE", "1")
            .args(["-czf", "-", "-C"])
            .arg(raiz.parent().expect("padre"))
            .arg(raiz.file_name().expect("nombre"))
            .output()
            .expect("tar");
        let mut red = RedFija::default();
        red.respuestas.insert(
            format!("https://codeload.github.com/o/motor/tar.gz/{COMMIT}"),
            json!({"__hex__": hex(&salida.stdout)}),
        );
        red
    }

    #[test]
    fn el_arbol_es_el_de_git_y_sin_carpetas_vacias() {
        let temporal = TempDir::nuevo("codigo");
        escribir(&temporal.ruta);
        std::fs::create_dir(temporal.ruta.join("vacia")).expect("vacía");
        let arbol = arbol_git(&temporal.ruta)
            .expect("lee")
            .expect("hay contenido");
        assert_eq!(hex(&arbol), ARBOL, "el que calcula git");
    }

    #[test]
    fn solo_se_queda_el_codigo_del_commit() {
        let temporal = TempDir::nuevo("codigo");
        let servido = temporal.ruta.join("servido/motor-c");
        escribir(&servido);
        let codigo = temporal.ruta.join("motor");
        descargar_codigo(&red_con(&servido), "o/motor", COMMIT, &codigo, Some(ARBOL))
            .expect("auténtico");
        assert!(
            codigo.join("a/b.py").is_file(),
            "sin la carpeta del archivo"
        );

        std::fs::write(servido.join("a.txt"), "dos\n").expect("cambio");
        let otro = temporal.ruta.join("otro");
        let error = descargar_codigo(&red_con(&servido), "o/motor", COMMIT, &otro, Some(ARBOL))
            .expect_err("manipulado");
        assert!(error.to_string().contains("no es el del commit"), "{error}");
        let mut quedan: Vec<_> = std::fs::read_dir(&temporal.ruta)
            .expect("lee")
            .map(|e| e.expect("entrada").file_name())
            .collect();
        quedan.sort();
        assert_eq!(quedan, ["motor", "servido"], "ni el archivo ni lo extraído");
    }

    #[test]
    fn el_arbol_de_una_etiqueta_lo_dice_github_y_el_de_un_commit_fijado_el_registro() {
        let temporal = TempDir::nuevo("codigo");
        let servido = temporal.ruta.join("servido/motor-c");
        escribir(&servido);
        let mut red = red_con(&servido);
        let api = format!("https://api.github.com/repos/o/motor/git/commits/{COMMIT}");
        red.respuestas
            .insert(api.clone(), json!({"sha": COMMIT, "tree": {"sha": ARBOL}}));
        let codigo = temporal.ruta.join("motor");
        descargar_codigo(&red, "o/motor", COMMIT, &codigo, None).expect("etiqueta");

        let otro = temporal.ruta.join("otro");
        let error = descargar_codigo(&red, "o/motor", COMMIT, &otro, Some(""))
            .expect_err("fijado sin árbol");
        assert!(
            error.to_string().contains("no se pudo comprobar"),
            "{error}"
        );
        red.respuestas
            .insert(api, json!({"sha": "d", "tree": {"sha": ARBOL}}));
        let error = descargar_codigo(&red, "o/motor", COMMIT, &otro, None)
            .expect_err("respuesta de otro commit");
        assert!(
            error.to_string().contains("no se pudo comprobar"),
            "{error}"
        );
    }
}
