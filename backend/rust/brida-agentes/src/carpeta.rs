//! La carpeta de la persona: cuál es, si tiene git y si se puede trabajar en copias suyas. Aquí solo se lee.

use std::cell::{OnceCell, RefCell};
use std::collections::HashMap;
use std::fs;
use std::io;
use std::path::{Path, PathBuf};

use brida_nucleo::RutasBrida;

use crate::almacen;
use crate::disco;
use crate::fallo::{Fallo, Hecho};
use crate::git::{self, Git, Orden};

/// Carpetas de macOS en las que no se trabaja.
const DEL_SISTEMA: [&str; 11] = [
    "/System",
    "/Library",
    "/Applications",
    "/usr",
    "/bin",
    "/sbin",
    "/etc",
    "/private/etc",
    "/private/var/db",
    "/opt",
    "/cores",
];

/// Una carpeta que vale para trabajar.
#[derive(Debug, Clone)]
pub(crate) struct Carpeta {
    /// La que se copia: con git, la raíz del repositorio.
    pub(crate) raiz: PathBuf,
    /// La que se pidió, dentro de `raiz`. Vacía si es la misma.
    pub(crate) subcarpeta: String,
    pub(crate) repo: Option<Repositorio>,
    casa: PathBuf,
    /// Lo que ya se ha preguntado: cada pregunta es un proceso, y se repiten.
    ajustes: RefCell<HashMap<String, Option<String>>>,
    filtros: OnceCell<Vec<String>>,
}

/// El repositorio de la persona.
#[derive(Debug, Clone)]
pub(crate) struct Repositorio {
    /// El de esta carpeta. En un `worktree`, no es el mismo que [`Self::comun`].
    pub(crate) dir: PathBuf,
    /// Donde están los objetos y las ramas.
    pub(crate) comun: PathBuf,
    /// El último commit; `None` si aún no hay ninguno.
    pub(crate) cabeza: Option<String>,
    /// La rama; `None` si está en un commit suelto.
    pub(crate) rama: Option<String>,
    pub(crate) formato: String,
}

impl Carpeta {
    /// Mira `ruta`, que tiene que ser absoluta.
    pub(crate) fn mirar(rutas: &RutasBrida, git: &Git, ruta: &Path) -> Hecho<Self> {
        if !ruta.is_absolute() {
            return Err(Fallo::nuevo("ruta_no_absoluta").en(ruta));
        }
        let pedida = fs::canonicalize(ruta).map_err(|causa| {
            Fallo::nuevo(match causa.kind() {
                io::ErrorKind::PermissionDenied => "sin_permiso",
                _ => "no_esta",
            })
            .en(ruta)
        })?;
        vetar(rutas, &pedida)?;
        fs::read_dir(&pedida).map_err(|causa| {
            Fallo::nuevo(match causa.kind() {
                io::ErrorKind::NotADirectory => "no_es_carpeta",
                _ => "sin_permiso",
            })
            .en(&pedida)
        })?;
        let casa = PathBuf::from(rutas.home());
        let suelta = |raiz: PathBuf| Self {
            raiz,
            subcarpeta: String::new(),
            repo: None,
            casa: casa.clone(),
            ajustes: RefCell::default(),
            filtros: OnceCell::new(),
        };
        let Some((raiz, repo)) = repositorio(git, &pedida)? else {
            return Ok(suelta(pedida));
        };
        // Quien tiene su carpeta personal en git no quiere que se copie entera por trabajar en una de dentro. Y el
        // repositorio puede decir que su raíz es cualquier otra: solo se le cree si contiene la que se pidió.
        let Ok(subcarpeta) = pedida.strip_prefix(&raiz) else {
            return Ok(suelta(pedida));
        };
        if vetar(rutas, &raiz).is_err() || !es_el_suyo(&raiz, &repo.dir, &repo.comun) {
            return Ok(suelta(pedida));
        }
        Ok(Self {
            subcarpeta: subcarpeta.to_string_lossy().into_owned(),
            raiz,
            repo: Some(repo),
            casa,
            ajustes: RefCell::default(),
            filtros: OnceCell::new(),
        })
    }

    /// El último commit de la persona.
    pub(crate) fn cabeza(&self) -> Option<&str> {
        self.repo.as_ref()?.cabeza.as_deref()
    }

    /// Su rama y su último commit.
    pub(crate) fn punto(&self) -> (Option<String>, Option<String>) {
        let repo = self.repo.as_ref();
        repo.map_or((None, None), |r| (r.rama.clone(), r.cabeza.clone()))
    }

    /// Que el repositorio no señale archivos de fuera: acabarían en la copia, a la vista del agente. Se mira cada vez que
    /// se lee la carpeta, no solo al crear.
    pub(crate) fn que_no_traiga_lo_de_otro(&self, git: &Git) -> Hecho<()> {
        let Some(repo) = &self.repo else {
            return Ok(());
        };
        if !objetos_propios(&repo.comun) {
            return Err(Fallo::nuevo("historial_prestado").en(&self.raiz));
        }
        // Tampoco vale pasar por alto su lista de ignorados: se copiaría lo que la persona no quiere que salga.
        match self.lista_del_repositorio(git)? {
            Some(lista) => Err(Fallo::nuevo("ignorados_fuera")
                .en(&self.raiz)
                .con("archivo", lista)),
            None => Ok(()),
        }
    }

    /// Por qué no se puede copiar bien, si pasa: lo que git guarda fuera de los archivos no estaría en la copia.
    pub(crate) fn que_se_pueda_copiar(&self, git: &Git) -> Hecho<()> {
        if self.raiz.join(".gitmodules").exists() {
            return Err(Fallo::nuevo("con_submodulos").en(&self.raiz));
        }
        if pide_filtro(&disco::leer_normal(&self.raiz.join(".gitattributes")).unwrap_or_default()) {
            return Err(Fallo::nuevo("con_filtros").en(&self.raiz));
        }
        self.que_no_traiga_lo_de_otro(git)?;
        let (Some(repo), Some(cabeza)) = (&self.repo, self.cabeza()) else {
            return Ok(());
        };
        let sin_bajar = fs::read_dir(repo.comun.join("objects/pack"))
            .into_iter()
            .flatten()
            .flatten()
            .any(|e| e.path().extension().is_some_and(|x| x == "promisor"));
        if sin_bajar {
            return Err(Fallo::nuevo("historial_sin_bajar").en(&self.raiz));
        }
        let lista = git
            .orden(["ls-tree", "-r", "-z", "--full-tree"])
            .y(cabeza)
            .leyendo(&repo.dir)
            .bytes()?;
        for linea in lista.split(|&b| b == 0) {
            if linea.starts_with(b"160000 ") {
                return Err(Fallo::nuevo("con_submodulos").en(&self.raiz));
            }
            let Some(tabulador) = linea.iter().position(|&b| b == b'\t') else {
                continue;
            };
            let (datos, ruta) = linea.split_at(tabulador);
            if !ruta.ends_with(b".gitattributes") {
                continue;
            }
            let objeto = String::from_utf8_lossy(datos);
            let Some(objeto) = objeto.split(' ').nth(2) else {
                continue;
            };
            let texto = git
                .orden(["cat-file", "blob"])
                .y(objeto)
                .leyendo(&repo.dir)
                .bytes()?;
            if pide_filtro(&texto) {
                return Err(Fallo::nuevo("con_filtros").en(&self.raiz));
            }
        }
        Ok(())
    }

    /// Lo que ignora la persona fuera de los `.gitignore`.
    pub(crate) fn excluidos(&self, git: &Git) -> Vec<u8> {
        let mut lista = b".DS_Store\n".to_vec();
        let suya = self.repo.iter().map(|r| r.comun.join("info/exclude"));
        for ruta in suya.chain(self.lista_general(git)) {
            if let Some(bytes) = disco::leer_normal(&ruta) {
                lista.extend_from_slice(&bytes);
                lista.push(b'\n');
            }
        }
        lista
    }

    /// La lista de ignorados que vale para todos los repositorios de la persona.
    fn lista_general(&self, git: &Git) -> Option<PathBuf> {
        let suya = self.generales().find_map(|general| {
            self.preguntar(git, "--path", "core.excludesFile", Some(&general), None)
        });
        let ruta = suya.map_or_else(|| self.casa.join(".config/git/ignore"), PathBuf::from);
        // La suya sí puede ser un enlace: mucha gente guarda así sus ajustes.
        fs::canonicalize(ruta).ok().filter(|r| r.is_file())
    }

    /// La lista de ignorados que nombran los ajustes del repositorio, si la hay.
    fn lista_del_repositorio(&self, git: &Git) -> Hecho<Option<String>> {
        let Some(repo) = &self.repo else {
            return Ok(None);
        };
        let respuesta = git
            .orden(["config", "--includes", "--get", "core.excludesFile"])
            .sin_apagar()
            .leyendo(&repo.dir)
            .correr()?;
        Ok((respuesta.codigo == 0)
            .then(|| String::from_utf8_lossy(&respuesta.salida).trim().to_owned()))
    }

    /// Los filtros que define el repositorio: programas que cambian los archivos al guardarlos.
    pub(crate) fn filtros(&self, git: &Git) -> Hecho<&[String]> {
        if let Some(sabidos) = self.filtros.get() {
            return Ok(sabidos);
        }
        let hallados = self.buscar_filtros(git)?;
        Ok(self.filtros.get_or_init(|| hallados))
    }

    /// La orden, con esos programas apagados: los ha podido poner quien hizo el repositorio.
    pub(crate) fn sin_filtros<'o>(&self, git: &Git, orden: Orden<'o>) -> Hecho<Orden<'o>> {
        Ok(self.filtros(git)?.iter().fold(orden, |orden, filtro| {
            ["clean", "smudge", "process"]
                .iter()
                .fold(orden, |o, que| {
                    o.exacto(format!("filter.{filtro}.{que}"), "")
                })
                .exacto(format!("filter.{filtro}.required"), "false")
        }))
    }

    fn buscar_filtros(&self, git: &Git) -> Hecho<Vec<String>> {
        let Some(repo) = &self.repo else {
            return Ok(Vec::new());
        };
        let respuesta = git
            .orden(["config", "--includes", "-z", "--name-only", "--get-regexp"])
            .y(r"^filter\.")
            .leyendo(&repo.dir)
            .correr()?;
        let mut filtros = Vec::new();
        for clave in respuesta
            .salida
            .split(|&b| b == 0)
            .filter(|c| !c.is_empty())
        {
            // Uno con un nombre que no se pueda repetir igual no se podría apagar.
            let clave = std::str::from_utf8(clave).map_err(|_| {
                Fallo::nuevo("nombre_imposible")
                    .con("ruta", String::from_utf8_lossy(clave).into_owned())
            })?;
            let nombre = clave
                .strip_prefix("filter.")
                .and_then(|r| r.rsplit_once('.'));
            if let Some((nombre, _)) = nombre {
                filtros.push(nombre.to_owned());
            }
        }
        filtros.sort();
        filtros.dedup();
        Ok(filtros)
    }

    /// Los archivos con los ajustes de git de la persona.
    fn generales(&self) -> impl Iterator<Item = PathBuf> {
        [".gitconfig", ".config/git/config"]
            .into_iter()
            .map(|r| self.casa.join(r))
            .filter(|r| r.is_file())
    }

    /// Los finales de línea y los ignorados como los quiere la persona, para mirar su repositorio con sus ojos.
    pub(crate) fn con_lo_suyo<'o>(&self, git: &Git, mut orden: Orden<'o>) -> Orden<'o> {
        if let Some(valor) = self.ajuste(git, "--no-type", "core.autocrlf") {
            orden = orden.ajuste(format!("core.autocrlf={valor}"));
        }
        // Si el repositorio nombra otra, manda la suya, que git lee sin enseñársela a nadie.
        if let Some(lista) = self.lista_general(git)
            && matches!(self.lista_del_repositorio(git), Ok(None))
        {
            orden = orden.ajuste(format!("core.excludesFile={}", lista.to_string_lossy()));
        }
        orden
    }

    /// Un ajuste de git como lo vería la persona en esta carpeta: los suyos generales y los del repositorio.
    pub(crate) fn ajuste(&self, git: &Git, tipo: &str, clave: &str) -> Option<String> {
        if let Some(sabido) = self.ajustes.borrow().get(clave) {
            return sabido.clone();
        }
        let repo = self.repo.as_ref().map(|r| r.dir.as_path());
        let valor = self
            .generales()
            .map(Some)
            .chain([None])
            .find_map(|general| self.preguntar(git, tipo, clave, general.as_deref(), repo));
        self.ajustes
            .borrow_mut()
            .insert(clave.to_owned(), valor.clone());
        valor
    }

    fn preguntar(
        &self,
        git: &Git,
        tipo: &str,
        clave: &str,
        general: Option<&Path>,
        repo: Option<&Path>,
    ) -> Option<String> {
        let mut orden = git
            .orden(["config", "--includes", tipo, "--get", clave])
            .sin_apagar()
            .var("HOME", self.casa.to_string_lossy());
        if let Some(general) = general {
            orden = orden.var("GIT_CONFIG_GLOBAL", general.to_string_lossy());
        }
        if let Some(repo) = repo {
            orden = orden.leyendo(repo);
        }
        let respuesta = orden.correr().ok().filter(|r| r.codigo == 0)?;
        let texto = String::from_utf8(respuesta.salida).ok()?;
        Some(texto.trim_end_matches('\n').to_owned()).filter(|t| !t.is_empty())
    }
}

/// Si `.git` lleva de verdad al repositorio de `raiz`.
///
/// Puede ser un archivo que señala otra carpeta, y quien hizo el repositorio puede señalar uno privado de la persona:
/// su historial acabaría en la copia. En un `worktree` de verdad, es el otro repositorio el que tiene apuntado a este.
fn es_el_suyo(raiz: &Path, dir: &Path, comun: &Path) -> bool {
    let puerta = raiz.join(".git");
    let real = |r: &Path| fs::canonicalize(r).ok();
    let (Some(dir), Some(comun), Some(raiz)) = (real(dir), real(comun), real(raiz)) else {
        return false;
    };
    match fs::symlink_metadata(&puerta) {
        Ok(datos) if datos.is_dir() => Some(&dir) == real(&puerta).as_ref() && comun == dir,
        Ok(datos) if datos.is_file() => {
            dir.parent() == Some(&comun.join("worktrees"))
                && !comun.starts_with(&raiz)
                && disco::leer_normal(&dir.join("gitdir"))
                    .and_then(|b| String::from_utf8(b).ok())
                    .is_some_and(|suyo| real(Path::new(suyo.trim())) == real(&puerta))
        }
        _ => false,
    }
}

/// Si los objetos del repositorio son archivos suyos, y no enlaces a los de otro.
fn objetos_propios(comun: &Path) -> bool {
    let objetos = comun.join("objects");
    let sin_enlaces = |carpeta: &Path| {
        fs::read_dir(carpeta).map_or(true, |mut entradas| {
            entradas.all(|e| e.is_ok_and(|e| e.file_type().is_ok_and(|t| !t.is_symlink())))
        })
    };
    fs::symlink_metadata(&objetos).is_ok_and(|d| d.is_dir())
        && sin_enlaces(&objetos)
        && sin_enlaces(&objetos.join("pack"))
        && fs::symlink_metadata(objetos.join("info/alternates")).is_err()
}

/// `filter=…`: LFS, cifrado y otros programas que cambian los archivos al guardarlos.
fn pide_filtro(atributos: &[u8]) -> bool {
    String::from_utf8_lossy(atributos)
        .lines()
        .filter(|l| !l.trim_start().starts_with('#'))
        .flat_map(str::split_whitespace)
        .any(|a| a.starts_with("filter="))
}

/// Las carpetas en las que no se trabaja: la personal entera, un disco entero, las de macOS y las de estas copias.
fn vetar(rutas: &RutasBrida, ruta: &Path) -> Hecho<()> {
    let casa = disco::de_verdad(Path::new(rutas.home()));
    let volumenes = Path::new("/Volumes");
    if casa.starts_with(ruta) || ruta == volumenes || ruta.parent() == Some(volumenes) {
        return Err(Fallo::nuevo("demasiado").en(ruta));
    }
    let propias = almacen::proyectos(rutas);
    if DEL_SISTEMA.iter().any(|s| ruta.starts_with(s))
        || ruta == casa.join("Library")
        || ruta.starts_with(&propias)
        || propias.starts_with(ruta)
    {
        return Err(Fallo::nuevo("del_sistema").en(ruta));
    }
    Ok(())
}

/// La raíz y los datos del repositorio al que pertenece `ruta`, o `None` si no hay.
fn repositorio(git: &Git, ruta: &Path) -> Hecho<Option<(PathBuf, Repositorio)>> {
    let respuesta = git
        .orden(["-C"])
        .y(ruta.to_string_lossy())
        .mas(
            [
                "rev-parse",
                "--path-format=absolute",
                "--show-toplevel",
                "--absolute-git-dir",
                "--git-common-dir",
                "--show-object-format",
            ]
            .map(str::to_owned),
        )
        .correr()?;
    // Ni hay repositorio, ni es la carpeta de trabajo de uno: se trata como una carpeta cualquiera.
    if respuesta.codigo != 0 {
        return Ok(None);
    }
    let texto = String::from_utf8_lossy(&respuesta.salida).into_owned();
    let mut lineas = texto.lines();
    let (Some(raiz), Some(dir), Some(comun), Some(formato)) =
        (lineas.next(), lineas.next(), lineas.next(), lineas.next())
    else {
        return Ok(None);
    };
    let dir = PathBuf::from(dir);
    let cabeza = git
        .orden(["rev-parse", "--verify", "--quiet", "HEAD^{commit}"])
        .leyendo(&dir)
        .correr()?;
    let rama = git
        .orden(["symbolic-ref", "--quiet", "HEAD"])
        .leyendo(&dir)
        .correr()?;
    let linea = |r: git::Respuesta| {
        (r.codigo == 0).then(|| String::from_utf8_lossy(&r.salida).trim().to_owned())
    };
    Ok(Some((
        fs::canonicalize(raiz).unwrap_or_else(|_| PathBuf::from(raiz)),
        Repositorio {
            dir,
            comun: PathBuf::from(comun),
            cabeza: linea(cabeza),
            rama: linea(rama),
            formato: formato.to_owned(),
        },
    )))
}

#[cfg(test)]
mod pruebas {
    use super::pide_filtro;

    #[test]
    fn reconoce_los_filtros() {
        assert!(pide_filtro(b"*.psd filter=lfs diff=lfs -text\n"));
        assert!(pide_filtro(b"secreto.txt\tfilter=git-crypt"));
        assert!(!pide_filtro(
            b"# *.psd filter=lfs\n* text=auto\n*.sh eol=lf\n"
        ));
    }
}
