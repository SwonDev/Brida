//! Dónde vive cada cosa, y el almacén de cada proyecto.
//!
//! ```text
//! <estado>/agentes/proyectos/<proyecto>/
//!     proyecto.json   cerrojo   indice-carpeta
//!     base.git        el historial de la persona, por enlaces duros
//!     guardados.git   lo que guarda Brida; se apoya en `base.git`
//!     copias/<id>/    copia.json   indice   ocupada   arbol/   casa/
//!     repasos/<id>/   viva   ocupada   arbol/   casa/     de usar y tirar
//! ```
//!
//! El agente solo llega a `arbol` y `casa`.

use std::fmt::Write as _;
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU32, Ordering};

use brida_nucleo::{Cerrojo, RutasBrida};
use sha2::{Digest as _, Sha256};

use crate::carpeta::{Carpeta, Repositorio};
use crate::disco::{self, MARGEN};
use crate::encerrados;
use crate::fallo::{EnDisco as _, Fallo, Hecho};
use crate::familia;
use crate::git::Git;
use crate::registro;

/// Los archivos se guardan tal cual son: sin cambiar finales de línea ni pasar por programas de nadie.
const ATRIBUTOS: &str = "* -text -eol -ident -filter -working-tree-encoding\n";

/// Un identificador que no se repite: 12 cifras hexadecimales.
pub(crate) fn nuevo_id() -> String {
    static SIGUIENTE: AtomicU32 = AtomicU32::new(0);
    let semilla = format!(
        "{}-{}-{}",
        jiff::Timestamp::now().as_nanosecond(),
        std::process::id(),
        SIGUIENTE.fetch_add(1, Ordering::Relaxed)
    );
    huella(&semilla)
}

fn huella(texto: &str) -> String {
    let resumen = Sha256::digest(texto.as_bytes());
    resumen.iter().take(6).fold(String::new(), |mut texto, b| {
        let _ = write!(texto, "{b:02x}");
        texto
    })
}

fn es_id(texto: &str) -> bool {
    texto.len() == 12
        && texto
            .bytes()
            .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
}

/// Dónde está una copia.
#[derive(Debug, Clone, PartialEq, Eq)]
#[non_exhaustive]
pub struct Lugar {
    /// La carpeta del proyecto, con el almacén. El agente no puede leerla ni escribirla.
    pub proyecto: PathBuf,
    /// La carpeta de la copia, con lo que Brida recuerda de ella.
    pub copia: PathBuf,
    /// Donde trabaja el agente.
    pub arbol: PathBuf,
    /// La carpeta personal del agente: su configuración y sus temporales.
    pub casa: PathBuf,
}

impl Lugar {
    pub(crate) fn en(proyecto: &Path, id: &str) -> Self {
        Self::con(proyecto, proyecto.join("copias").join(id))
    }

    pub(crate) fn de_repaso(proyecto: &Path, id: &str) -> Self {
        Self::con(proyecto, proyecto.join("repasos").join(id))
    }

    /// Lo tiene tomado quien la ha hecho, mientras la use.
    pub(crate) fn viva(&self) -> PathBuf {
        self.copia.join("viva")
    }

    fn con(proyecto: &Path, copia: PathBuf) -> Self {
        Self {
            proyecto: proyecto.to_path_buf(),
            arbol: copia.join("arbol"),
            casa: copia.join("casa"),
            copia,
        }
    }

    pub(crate) fn registro(&self) -> PathBuf {
        self.copia.join("copia.json")
    }

    /// El índice con el que Brida mira la copia. No es el de su `.git`.
    pub(crate) fn indice(&self) -> PathBuf {
        self.copia.join("indice")
    }

    /// Dice que hay un programa trabajando en la copia, mientras se conserve lo que devuelve. Con ella ocupada no se
    /// puede descartar, volver a un guardado ni pasarle lo que ha cambiado en la carpeta.
    ///
    /// # Errors
    ///
    /// `en_uso` si ya hay otro, o si quien lo cuidaba murió y el programa sigue vivo.
    pub fn ocupar(&self) -> Result<Cerrojo, Fallo> {
        let cerrojo = self.cuidar()?;
        if encerrados::vacio(&self.arbol, &self.casa) && familia::vacia(&self.copia, &self.arbol) {
            Ok(cerrojo)
        } else {
            Err(Fallo::nuevo("en_uso"))
        }
    }

    /// Como [`Self::ocupar`], para quien va a cuidar del programa: si otro cuidador murió, lo que dejó vivo lo cierra él.
    ///
    /// # Errors
    ///
    /// `en_uso` si ya hay otro cuidador.
    pub fn cuidar(&self) -> Result<Cerrojo, Fallo> {
        Ok(Cerrojo::intentar(&self.copia.join("ocupada"))?)
    }
}

/// Busca una copia por su identificador.
///
/// # Errors
///
/// `no_hay_copia` si no existe o el identificador no tiene su forma.
pub fn lugar(rutas: &RutasBrida, id: &str) -> Result<Lugar, Fallo> {
    if es_id(id) {
        for proyecto in carpetas(&proyectos(rutas)) {
            let lugar = Lugar::en(&proyecto, id);
            if lugar.registro().is_file() {
                return Ok(lugar);
            }
        }
    }
    Err(Fallo::nuevo("no_hay_copia").con("id", id))
}

/// Donde Brida guarda todo lo de las tareas. El recinto compara rutas de verdad: si la carpeta de estado es un enlace, o
/// está dentro de uno, con la escrita no dejaría tocar nada.
pub(crate) fn raiz(rutas: &RutasBrida) -> PathBuf {
    disco::de_verdad(Path::new(&rutas.estado("agentes")))
}

/// Busca una copia de usar y tirar: las que se hacen para pasar pruebas o para que alguien lea los cambios.
///
/// # Errors
///
/// `no_hay_copia` si ya no existe o el identificador no tiene su forma.
pub fn lugar_de_repaso(rutas: &RutasBrida, id: &str) -> Result<Lugar, Fallo> {
    if es_id(id) {
        for proyecto in carpetas(&proyectos(rutas)) {
            let lugar = Lugar::de_repaso(&proyecto, id);
            if lugar.arbol.is_dir() {
                return Ok(lugar);
            }
        }
    }
    Err(Fallo::nuevo("no_hay_copia").con("id", id))
}

pub(crate) fn proyectos(rutas: &RutasBrida) -> PathBuf {
    raiz(rutas).join("proyectos")
}

/// Las carpetas con forma de identificador que hay en `raiz`, en orden.
pub(crate) fn carpetas(raiz: &Path) -> Vec<PathBuf> {
    let mut halladas: Vec<PathBuf> = fs::read_dir(raiz)
        .into_iter()
        .flatten()
        .flatten()
        .filter(|e| e.file_name().to_str().is_some_and(es_id))
        .map(|e| e.path())
        .collect();
    halladas.sort();
    halladas
}

/// El almacén de una carpeta, con su cerrojo tomado: solo una orden a la vez cambia un proyecto.
#[derive(Debug)]
pub(crate) struct Almacen {
    pub(crate) raiz: PathBuf,
    pub(crate) datos: registro::Proyecto,
    _cerrojo: Cerrojo,
}

impl Almacen {
    /// Dónde está, o estaría, el de esta carpeta.
    pub(crate) fn raiz_de(rutas: &RutasBrida, carpeta: &Path) -> PathBuf {
        proyectos(rutas).join(huella(&carpeta.to_string_lossy()))
    }

    /// Abre el que ya existe.
    pub(crate) fn abrir(raiz: &Path) -> Hecho<Self> {
        let cerrojo = Cerrojo::tomar(&raiz.join("cerrojo"))?;
        let datos = registro::Proyecto::leer(&raiz.join("proyecto.json"))?;
        let almacen = Self {
            raiz: raiz.to_path_buf(),
            datos,
            _cerrojo: cerrojo,
        };
        almacen.barrer();
        Ok(almacen)
    }

    /// Abre el de `carpeta`; la primera vez, lo crea.
    pub(crate) fn de(rutas: &RutasBrida, git: &Git, carpeta: &Carpeta) -> Hecho<Self> {
        let raiz = Self::raiz_de(rutas, &carpeta.raiz);
        let todos = proyectos(rutas);
        fs::create_dir_all(&todos).en_disco("al crear el almacén", &todos)?;
        {
            // Dos primeras veces a la vez crearían dos.
            let _turno = Cerrojo::tomar(&todos.join("cerrojo"))?;
            if !raiz.join("proyecto.json").is_file() {
                disco::borrar(&raiz)?;
                let nuevo = todos.join(format!("nuevo-{}", nuevo_id()));
                let creado = crear(git, &nuevo, carpeta).and_then(|()| {
                    fs::rename(&nuevo, &raiz).en_disco("al crear el almacén", &raiz)
                });
                if let Err(fallo) = creado {
                    disco::borrar(&nuevo)?;
                    return Err(fallo);
                }
            }
        }
        let almacen = Self::abrir(&raiz)?;
        almacen.al_dia(git, carpeta)?;
        Ok(almacen)
    }

    /// Recoge lo que la persona ha cambiado en su repositorio: commits nuevos y qué ignora.
    pub(crate) fn al_dia(&self, git: &Git, carpeta: &Carpeta) -> Hecho<()> {
        carpeta.que_no_traiga_lo_de_otro(git)?;
        self.poner_excluidos(git, carpeta)?;
        match &carpeta.repo {
            Some(repo) if repo.formato != self.datos.formato => {
                Err(Fallo::nuevo("carpeta_cambiada").en(&carpeta.raiz))
            }
            Some(repo) if repo.cabeza.is_some() => {
                // Un historial cortado (`clone --depth`) dice en este archivo por dónde.
                let corte = repo.comun.join("shallow");
                if let Some(corte) = disco::leer_normal(&corte) {
                    for suyo in [self.base(), self.guardados()] {
                        fs::write(suyo.join("shallow"), &corte)
                            .en_disco("al preparar el almacén", &suyo)?;
                    }
                }
                self.traer_historial(git, repo)
            }
            _ => Ok(()),
        }
    }

    pub(crate) fn base(&self) -> PathBuf {
        self.raiz.join("base.git")
    }

    pub(crate) fn guardados(&self) -> PathBuf {
        self.raiz.join("guardados.git")
    }

    pub(crate) fn indice_carpeta(&self) -> PathBuf {
        self.raiz.join("indices").join("carpeta")
    }

    /// Donde se preparan los archivos que se van a poner en la carpeta de la persona.
    pub(crate) fn salida(&self) -> PathBuf {
        self.raiz.join("salida")
    }

    /// Cómo empieza el nombre de un archivo mientras se pone en la carpeta de la persona. Siempre igual en un proyecto,
    /// para poder recogerlo si se cortó.
    pub(crate) fn provisional(&self) -> String {
        format!(".brida-{}-", self.datos.marca)
    }

    /// Donde se dejan las versiones que hay que enseñar y no están en ninguna carpeta.
    pub(crate) fn vistas(&self) -> PathBuf {
        self.raiz.join("vistas")
    }

    pub(crate) fn recordar(&self) -> Hecho<()> {
        self.datos.escribir(&self.raiz.join("proyecto.json"))
    }

    /// Los identificadores de sus copias, también las descartadas.
    pub(crate) fn copias(&self) -> Vec<Lugar> {
        carpetas(&self.raiz.join("copias"))
            .iter()
            .filter_map(|c| c.file_name()?.to_str())
            .map(|id| Lugar::en(&self.raiz, id))
            .collect()
    }

    /// Lo que dejó a medias una orden que se cortó. Con el cerrojo tomado, nadie más lo está usando.
    fn barrer(&self) {
        let restos = fs::read_dir(self.raiz.join("copias"))
            .into_iter()
            .flatten()
            .flatten();
        for resto in restos {
            if resto.file_name().to_string_lossy().starts_with("nueva-") {
                let _ = disco::borrar(&resto.path());
            }
        }
        for id in carpetas(&self.raiz.join("repasos")) {
            let nombre = id.file_name().unwrap_or_default().to_string_lossy();
            let lugar = Lugar::de_repaso(&self.raiz, &nombre);
            // Si quien la hizo murió, lo que lanzó puede seguir dentro hasta su plazo: entonces se quita la vez siguiente.
            if let Ok(_suya) = Cerrojo::intentar(&lugar.viva())
                && lugar.ocupar().is_ok()
            {
                let _ = disco::borrar(&lugar.copia);
            }
        }
        let _ = disco::borrar(&self.salida());
        for con_cerrojos in [self.base(), self.guardados(), self.raiz.join("indices")] {
            quitar_cerrojos(&con_cerrojos);
        }
        for lugar in self.copias() {
            let _ = fs::remove_file(lugar.indice().with_extension("lock"));
            let _ = disco::borrar(&lugar.copia.join("arbol.fuera"));
            let _ = disco::borrar(&lugar.copia.join("arbol.nuevo"));
            // Se decidió descartarla y se cortó antes de quitar la carpeta. Lo que tenía está guardado.
            if lugar.arbol.exists()
                && registro::Copia::leer(&lugar.registro())
                    .is_ok_and(|c| c.estado == registro::Estado::Descartada)
            {
                let _ = disco::borrar(&lugar.arbol);
            }
        }
    }

    /// Lo que ignora la persona fuera de los `.gitignore`: su lista general y la de este repositorio.
    fn poner_excluidos(&self, git: &Git, carpeta: &Carpeta) -> Hecho<()> {
        let info = self.guardados().join("info");
        fs::create_dir_all(&info).en_disco("al preparar el almacén", &info)?;
        fs::write(info.join("attributes"), ATRIBUTOS).en_disco("al preparar el almacén", &info)?;
        let mut excluidos = carpeta.excluidos(git);
        // Los que esta Brida, u otra, esté poniendo ahora.
        excluidos.extend(format!(".brida-{}-*\n", "[0-9a-f]".repeat(12)).bytes());
        if disco::sin_permisos(&carpeta.raiz) {
            // Donde macOS deja aparte lo que esos discos no saben guardar.
            excluidos.extend_from_slice(b"._*\n");
        }
        fs::write(info.join("exclude"), excluidos).en_disco("al preparar el almacén", &info)
    }

    /// Los commits que la persona ha hecho desde la última vez.
    fn traer_historial(&self, git: &Git, repo: &Repositorio) -> Hecho<()> {
        git.orden(["fetch", "--quiet", "--no-tags", "--no-write-fetch-head"])
            .y("--no-auto-maintenance")
            .y("--update-shallow")
            .y(repo.dir.to_string_lossy())
            .y("+HEAD:refs/brida/persona")
            .repo(&self.base())
            .hacer()
    }
}

/// Un git al que se mata a mitad deja su `.lock`, y con él ninguno vuelve a escribir ahí. Están en la raíz del
/// repositorio y entre sus referencias.
fn quitar_cerrojos(carpeta: &Path) {
    for entrada in fs::read_dir(carpeta).into_iter().flatten().flatten() {
        let ruta = entrada.path();
        let de_referencias = ruta.components().any(|c| c.as_os_str() == "refs");
        if ruta.extension().is_some_and(|e| e == "lock") {
            let _ = fs::remove_file(&ruta);
        } else if de_referencias && entrada.file_type().is_ok_and(|t| t.is_dir()) {
            quitar_cerrojos(&ruta);
        }
    }
}

/// Crea el almacén en `raiz`, que no existe.
fn crear(git: &Git, raiz: &Path, carpeta: &Carpeta) -> Hecho<()> {
    fs::create_dir_all(raiz.join("copias")).en_disco("al crear el almacén", raiz)?;
    fs::create_dir_all(raiz.join("indices")).en_disco("al crear el almacén", raiz)?;
    let base = raiz.join("base.git");
    let formato = carpeta.repo.as_ref().map_or("sha1", |r| &r.formato);
    iniciar(git, &base, formato, raiz)?;
    if let Some(repo) = &carpeta.repo {
        if !disco::mismo_disco(&repo.comun, raiz) {
            disco::que_quepa(raiz, disco::ocupa(&repo.comun.join("objects")), MARGEN)?;
        }
        enlazar_objetos(repo, &base)?;
    }
    let guardados = raiz.join("guardados.git");
    iniciar(git, &guardados, formato, raiz)?;
    let prestados = guardados.join("objects/info");
    fs::create_dir_all(&prestados).en_disco("al crear el almacén", &prestados)?;
    fs::write(prestados.join("alternates"), "../../base.git/objects\n")
        .en_disco("al crear el almacén", &prestados)?;
    registro::Proyecto::nuevo(
        carpeta.raiz.to_string_lossy().into_owned(),
        formato.to_owned(),
    )
    .escribir(&raiz.join("proyecto.json"))
}

/// `git init --bare`, con el formato pedido y sin plantillas.
fn iniciar(git: &Git, repo: &Path, formato: &str, escribe: &Path) -> Hecho<()> {
    git.orden(["init", "--quiet", "--bare", "--template="])
        .y(repo.to_string_lossy())
        .var("GIT_DEFAULT_HASH", formato)
        .var("GIT_DEFAULT_REF_FORMAT", "files")
        .escribe(escribe)
        .hacer()
}

/// Pone en `base` los objetos de la persona por enlaces duros: ni ocupan más ni dependen de que ella los conserve.
///
/// Lo hace Brida y no `git clone --local`, porque el recinto no deja enlazar lo que está fuera de él. Es solo un
/// adelanto: lo que falte, o lo que su repositorio tome prestado de otro, llega después con [`Almacen::al_dia`].
fn enlazar_objetos(repo: &Repositorio, base: &Path) -> Hecho<()> {
    let suyos = repo.comun.join("objects");
    for carpeta in fs::read_dir(&suyos)
        .en_disco("al leer el historial", &suyos)?
        .flatten()
    {
        let nombre = carpeta.file_name();
        let nombre = nombre.to_string_lossy();
        let de_objetos = nombre == "pack"
            || (nombre.len() == 2 && nombre.bytes().all(|b| b.is_ascii_hexdigit()));
        // Una carpeta que en realidad es un enlace puede llevar a cualquier sitio.
        if !de_objetos || !carpeta.file_type().is_ok_and(|t| t.is_dir()) {
            continue;
        }
        let destino = base.join("objects").join(nombre.as_ref());
        fs::create_dir_all(&destino).en_disco("al crear el almacén", &destino)?;
        for objeto in fs::read_dir(carpeta.path()).into_iter().flatten().flatten() {
            let provisional = objeto.file_name().to_string_lossy().starts_with("tmp_");
            if provisional || !objeto.file_type().is_ok_and(|t| t.is_file()) {
                continue;
            }
            let aqui = destino.join(objeto.file_name());
            match fs::hard_link(objeto.path(), &aqui) {
                // Git lo ha reorganizado mientras se leía: su contenido está en otro.
                Err(causa) if causa.kind() == std::io::ErrorKind::NotFound => {}
                Err(_) => {
                    fs::copy(objeto.path(), &aqui).en_disco("al crear el almacén", &aqui)?;
                }
                Ok(()) => {}
            }
        }
    }
    Ok(())
}
