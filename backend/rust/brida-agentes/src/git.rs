//! El git que lanza Brida: siempre encerrado, sin los ajustes de nadie y sin preguntar.
//!
//! El almacén y la carpeta de la persona se miran con `--git-dir` y `--work-tree` explícitos. Lo que haya en el
//! `.git` de una copia no se usa nunca: lo ha podido escribir el agente.

use std::fs::File;
use std::io::{Seek as _, SeekFrom, Write as _};
use std::path::{Path, PathBuf};
use std::process::Stdio;
use std::time::Duration;

use brida_nucleo::Plazo;

use crate::fallo::{Fallo, Hecho};
use crate::recinto::{self, Permiso};

/// Dónde puede estar git, por orden. `/usr/bin/git` no está: sin las herramientas de Apple abre un diálogo.
const SITIOS: [&str; 4] = [
    "/opt/homebrew/bin/git",
    "/usr/local/bin/git",
    "/Library/Developer/CommandLineTools/usr/bin/git",
    "/Applications/Xcode.app/Contents/Developer/usr/bin/git",
];
/// La primera versión con `merge-tree --merge-base`.
const MINIMA: (u32, u32) = (2, 40);
/// Lo que puede tardar una orden. Un disco colgado no puede dejar esperando para siempre.
const ESPERA: Duration = Duration::from_secs(600);

/// Lo que se apaga en todas las órdenes: lo que ejecuta programas y lo que cambia los archivos al guardarlos.
const AJUSTES: [&str; 17] = [
    "core.fsmonitor=false",
    "core.hooksPath=/dev/null",
    "core.untrackedCache=false",
    "core.attributesFile=/dev/null",
    "core.alternateRefsCommand=true",
    "core.autocrlf=false",
    "core.quotePath=false",
    "core.protectHFS=true",
    "core.fsync=objects,reference,index",
    "core.fsyncMethod=batch",
    "safe.directory=*",
    "gc.auto=0",
    "maintenance.auto=false",
    "commit.gpgSign=false",
    "submodule.recurse=false",
    "advice.addEmbeddedRepo=false",
    // Con él, las líneas en blanco de un parche llegan sin su signo y los números de las siguientes no cuadran.
    "diff.suppressBlankEmpty=false",
];

/// Un git que sirve, y la carpeta personal, que solo se usa para vetar sus claves.
#[derive(Debug, Clone)]
pub(crate) struct Git {
    programa: PathBuf,
    casa: PathBuf,
}

impl Git {
    /// El primero de [`SITIOS`] con una versión suficiente.
    pub(crate) fn buscar(casa: &Path) -> Hecho<Self> {
        let mut vieja = None;
        for sitio in SITIOS {
            let git = Self {
                programa: PathBuf::from(sitio),
                casa: casa.to_path_buf(),
            };
            if !git.programa.is_file() {
                continue;
            }
            let Ok(texto) = git.orden(["version"]).texto() else {
                continue;
            };
            match version(&texto) {
                Some(v) if v >= MINIMA => return Ok(git),
                Some((mayor, menor)) => vieja = Some(format!("{mayor}.{menor}")),
                None => {}
            }
        }
        Err(match vieja {
            Some(version) => Fallo::nuevo("git_antiguo").con("version", version),
            None => Fallo::nuevo("sin_git"),
        })
    }

    /// Una orden de git, todavía sin repositorio.
    pub(crate) fn orden<const N: usize>(&self, argumentos: [&str; N]) -> Orden<'_> {
        Orden {
            git: self,
            repo: None,
            arbol: None,
            indice: None,
            permiso: Permiso::default(),
            entorno: Vec::new(),
            exactos: Vec::new(),
            ajustes: AJUSTES.iter().map(|&a| a.to_owned()).collect(),
            argumentos: argumentos.iter().map(|&a| a.to_owned()).collect(),
            entrada: None,
        }
    }
}

/// `git version 2.54.0 (Apple Git-157)` da `(2, 54)`.
fn version(texto: &str) -> Option<(u32, u32)> {
    let mut partes = texto.split_whitespace().nth(2)?.split('.');
    Some((partes.next()?.parse().ok()?, partes.next()?.parse().ok()?))
}

/// Una orden de git a medio escribir.
#[derive(Debug)]
#[must_use = "no hace nada hasta `correr`"]
pub(crate) struct Orden<'g> {
    git: &'g Git,
    repo: Option<PathBuf>,
    arbol: Option<PathBuf>,
    indice: Option<PathBuf>,
    permiso: Permiso,
    entorno: Vec<(&'static str, String)>,
    /// Ajustes cuyo nombre lo ha puesto un repositorio: con `-c`, uno con un `=` se leería mal.
    exactos: Vec<(String, String)>,
    ajustes: Vec<String>,
    argumentos: Vec<String>,
    entrada: Option<Vec<u8>>,
}

/// Lo que contestó git.
#[derive(Debug)]
pub(crate) struct Respuesta {
    pub(crate) codigo: i32,
    pub(crate) salida: Vec<u8>,
    pub(crate) errores: String,
}

impl Orden<'_> {
    /// El repositorio, sin permiso para escribir en él.
    pub(crate) fn leyendo(mut self, repo: &Path) -> Self {
        self.repo = Some(repo.to_path_buf());
        self
    }

    /// El repositorio, y se puede escribir en él.
    pub(crate) fn repo(self, repo: &Path) -> Self {
        self.leyendo(repo).escribe(repo)
    }

    /// Los archivos que se miran; cambiarlos pide además [`Self::escribe`].
    pub(crate) fn arbol(mut self, arbol: &Path) -> Self {
        self.arbol = Some(arbol.to_path_buf());
        self
    }

    /// El índice que se usa en lugar del que tenga el repositorio. Se puede escribir en su carpeta.
    pub(crate) fn indice(mut self, indice: &Path) -> Self {
        if let Some(carpeta) = indice.parent() {
            self.permiso.escribe.push(carpeta.to_path_buf());
        }
        self.indice = Some(indice.to_path_buf());
        self
    }

    /// Una carpeta más en la que puede escribir.
    pub(crate) fn escribe(mut self, carpeta: &Path) -> Self {
        self.permiso.escribe.push(carpeta.to_path_buf());
        self
    }

    /// Una carpeta en la que solo puede cambiar fechas.
    pub(crate) fn fecha(mut self, carpeta: &Path) -> Self {
        self.permiso.fecha.push(carpeta.to_path_buf());
        self
    }

    /// De lo de la persona, solo puede leer estas carpetas y aquellas en las que escribe.
    pub(crate) fn solo_lee(mut self, carpetas: &[&Path]) -> Self {
        let carpetas = carpetas.iter().map(|c| c.to_path_buf());
        self.permiso.solo_lee.extend(carpetas);
        self
    }

    pub(crate) fn var(mut self, nombre: &'static str, valor: impl Into<String>) -> Self {
        self.entorno.push((nombre, valor.into()));
        self
    }

    pub(crate) fn exacto(mut self, clave: String, valor: &str) -> Self {
        self.exactos.push((clave, valor.to_owned()));
        self
    }

    pub(crate) fn ajuste(mut self, ajuste: impl Into<String>) -> Self {
        self.ajustes.push(ajuste.into());
        self
    }

    /// Para preguntar por los ajustes de la persona: los que apaga Brida taparían los suyos. Consultarlos no ejecuta nada.
    pub(crate) fn sin_apagar(mut self) -> Self {
        self.ajustes.retain(|a| a.starts_with("safe."));
        self
    }

    pub(crate) fn y(mut self, argumento: impl Into<String>) -> Self {
        self.argumentos.push(argumento.into());
        self
    }

    pub(crate) fn mas(mut self, argumentos: impl IntoIterator<Item = String>) -> Self {
        self.argumentos.extend(argumentos);
        self
    }

    /// Lo que recibe por la entrada estándar.
    pub(crate) fn entrada(mut self, bytes: Vec<u8>) -> Self {
        self.entrada = Some(bytes);
        self
    }

    /// La lanza y espera. Que git diga que no es una respuesta; solo falla si no se pudo lanzar o no acabó.
    pub(crate) fn correr(self) -> Hecho<Respuesta> {
        let que = format!("git {}", self.argumentos.first().map_or("", String::as_str));
        let mut orden = recinto::orden(&self.git.programa, &self.git.casa, &self.permiso);
        orden.env_clear().envs([
            ("PATH", "/usr/bin:/bin"),
            // Una carpeta personal vacía: ni sus ajustes ni sus credenciales.
            ("HOME", "/var/empty"),
            ("LC_ALL", "C"),
            ("GIT_CONFIG_NOSYSTEM", "1"),
            ("GIT_CONFIG_GLOBAL", "/dev/null"),
            ("GIT_ATTR_NOSYSTEM", "1"),
            ("GIT_TERMINAL_PROMPT", "0"),
            ("GIT_OPTIONAL_LOCKS", "0"),
            ("GIT_NO_LAZY_FETCH", "1"),
            ("GIT_NO_REPLACE_OBJECTS", "1"),
            ("GIT_AUTHOR_NAME", "Brida"),
            ("GIT_AUTHOR_EMAIL", "brida@localhost"),
            ("GIT_COMMITTER_NAME", "Brida"),
            ("GIT_COMMITTER_EMAIL", "brida@localhost"),
        ]);
        orden.envs(self.entorno.iter().map(|(nombre, valor)| (nombre, valor)));
        if !self.exactos.is_empty() {
            orden.env("GIT_CONFIG_COUNT", self.exactos.len().to_string());
            for (i, (clave, valor)) in self.exactos.iter().enumerate() {
                orden.env(format!("GIT_CONFIG_KEY_{i}"), clave);
                orden.env(format!("GIT_CONFIG_VALUE_{i}"), valor);
            }
        }
        if let Some(indice) = &self.indice {
            orden.env("GIT_INDEX_FILE", indice);
        }
        for ajuste in &self.ajustes {
            orden.arg("-c").arg(ajuste);
        }
        if let Some(repo) = &self.repo {
            orden.arg("--git-dir").arg(repo);
        }
        if let Some(arbol) = &self.arbol {
            // Un almacén no tiene carpeta propia: sin esto, git se niega a mirar otra.
            orden.arg("-c").arg("core.bare=false");
            orden.arg("--work-tree").arg(arbol).current_dir(arbol);
        } else {
            orden.current_dir("/");
        }
        orden.args(&self.argumentos);
        orden.stdin(match self.entrada {
            Some(bytes) => archivo_de_entrada(&bytes).map_err(|c| Fallo::interno(&que, c))?,
            None => Stdio::null(),
        });
        match brida_nucleo::con_plazo(&mut orden, ESPERA) {
            Ok(Some(fin)) => Ok(Respuesta {
                codigo: fin.codigo,
                salida: fin.stdout,
                errores: String::from_utf8_lossy(&fin.stderr).trim().to_owned(),
            }),
            Ok(None) => Err(Fallo::nuevo("tarda_demasiado")),
            Err(Plazo::Lanzar(causa) | Plazo::Esperar(causa)) => Err(Fallo::interno(&que, causa)),
            Err(_) => Err(Fallo::interno(&que, "no se pudo lanzar")),
        }
    }

    /// Lo que escribió, si acabó bien.
    pub(crate) fn bytes(self) -> Hecho<Vec<u8>> {
        let que = format!("git {}", self.argumentos.first().map_or("", String::as_str));
        let respuesta = self.correr()?;
        if respuesta.codigo == 0 {
            Ok(respuesta.salida)
        } else {
            Err(respuesta.fallo(&que))
        }
    }

    /// Lo que escribió, como una línea.
    pub(crate) fn texto(self) -> Hecho<String> {
        let bytes = self.bytes()?;
        Ok(String::from_utf8_lossy(&bytes).trim().to_owned())
    }

    /// Solo importa que acabe bien.
    pub(crate) fn hacer(self) -> Hecho<()> {
        self.bytes().map(drop)
    }
}

impl Respuesta {
    /// El fallo que corresponde a una respuesta mala: los que la persona puede resolver tienen su código.
    pub(crate) fn fallo(&self, que: &str) -> Fallo {
        let dicho = self.errores.lines().last().unwrap_or("").to_owned();
        if self.errores.contains("No space left on device") {
            return Fallo::nuevo("sin_sitio");
        }
        if let Some(ruta) = ilegible(&self.errores) {
            return Fallo::nuevo("no_se_puede_leer").con("ruta", ruta);
        }
        Fallo::interno(que, format!("{} ({})", dicho, self.codigo))
    }
}

/// El archivo que git no pudo abrir: `error: open("a/b"): Permission denied`.
fn ilegible(errores: &str) -> Option<String> {
    let linea = errores.lines().find(|l| l.contains("Permission denied"))?;
    let resto = linea.split_once("open(\"")?.1;
    Some(resto.split_once("\")")?.0.to_owned())
}

/// Un archivo ya borrado con `bytes`: la entrada puede ser mayor de lo que cabe en una tubería sin un hilo aparte.
fn archivo_de_entrada(bytes: &[u8]) -> std::io::Result<Stdio> {
    let mut archivo: File = temporal_sin_nombre()?;
    archivo.write_all(bytes)?;
    archivo.seek(SeekFrom::Start(0))?;
    Ok(Stdio::from(archivo))
}

fn temporal_sin_nombre() -> std::io::Result<File> {
    use std::os::unix::fs::OpenOptionsExt as _;
    let ruta = std::env::temp_dir().join(format!("brida-agentes-{}", crate::almacen::nuevo_id()));
    let archivo = File::options()
        .read(true)
        .write(true)
        .create_new(true)
        .mode(0o600)
        .open(&ruta)?;
    std::fs::remove_file(&ruta)?;
    Ok(archivo)
}

/// Las rutas de una salida con `-z`.
pub(crate) fn rutas(salida: &[u8]) -> Hecho<Vec<String>> {
    let campos = salida.split(|&b| b == 0).filter(|r| !r.is_empty());
    campos.map(campo).collect()
}

/// Un campo de una salida con `-z`. Una ruta que no sea UTF-8 no puede existir en un disco de Apple.
pub(crate) fn campo(bytes: &[u8]) -> Hecho<String> {
    String::from_utf8(bytes.to_vec()).map_err(|_| {
        Fallo::nuevo("nombre_imposible").con("ruta", String::from_utf8_lossy(bytes).into_owned())
    })
}

/// Lo contrario de [`rutas`]: para las órdenes que las leen con `-z --stdin`.
pub(crate) fn con_ceros<'a>(rutas: impl IntoIterator<Item = &'a str>) -> Vec<u8> {
    let mut bytes = Vec::new();
    for ruta in rutas {
        bytes.extend_from_slice(ruta.as_bytes());
        bytes.push(0);
    }
    bytes
}

#[cfg(test)]
mod pruebas {
    use super::{ilegible, version};

    #[test]
    fn entiende_las_versiones() {
        assert_eq!(version("git version 2.54.0 (Apple Git-157)"), Some((2, 54)));
        assert_eq!(version("git version 2.98.0"), Some((2, 98)));
        assert_eq!(version("otra cosa"), None);
    }

    #[test]
    fn saca_el_archivo_que_no_se_puede_leer() {
        let dicho =
            "error: open(\"a/b c\"): Permission denied\nerror: unable to index file 'a/b c'";
        assert_eq!(ilegible(dicho).as_deref(), Some("a/b c"));
    }
}
