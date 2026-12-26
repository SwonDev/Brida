//! Fotos de una carpeta: su contenido, byte a byte, guardado en el almacén.
//!
//! El git que mira los archivos es siempre el del almacén, con su índice. De una carpeta solo se leen los archivos.
//! Un repositorio que haya dentro se guarda archivo a archivo: git, por su cuenta, guardaría un puntero sin nada
//! detrás o se negaría a guardar el resto.

use std::collections::{HashMap, HashSet};
use std::fs;
use std::path::{Path, PathBuf};
use std::time::Duration;

use crate::almacen::{Almacen, nuevo_id};
use crate::disco;
use crate::fallo::{EnDisco as _, Fallo, Hecho};
use crate::git::{Git, Orden, con_ceros, rutas};
use crate::ignorados;
use crate::poner::{self, doblar};

/// Lo más que se guarda de una vez de lo que no estaba ya guardado.
pub(crate) const TOPE_BYTES: u64 = 2 << 30;
/// Los más archivos nuevos que se guardan de una vez.
pub(crate) const TOPE_ARCHIVOS: usize = 50_000;
/// Repositorios dentro de repositorios que se siguen.
const TOPE_HONDO: usize = 8;
/// Las veces que se vuelve a mirar si los archivos cambian mientras se leen.
const INTENTOS: u32 = 4;

/// Una foto hecha.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub(crate) struct Foto {
    /// El objeto de git con todos los archivos.
    pub(crate) arbol: String,
    /// Los repositorios que había dentro.
    pub(crate) con_repositorio: Vec<String>,
    /// Lo que git no admite por su nombre, como `.GIT`: no está en la foto.
    pub(crate) sin_guardar: Vec<String>,
}

impl Foto {
    /// La que no sale de mirar una carpeta, sino de juntar otras.
    pub(crate) fn de(arbol: String) -> Self {
        Self {
            arbol,
            ..Self::default()
        }
    }
}

/// De qué se parte para saber qué es de git y qué está ignorado.
#[derive(Debug, Clone, Copy)]
pub(crate) enum Desde<'a> {
    /// El último commit de la persona: lo que está en él se guarda aunque ahora se ignore.
    Commit(&'a str),
    /// El primer guardado de una copia. Igual, pero conserva lo que ya se sabe de los archivos.
    Inicio(&'a str),
    /// Una carpeta sin git, o sin commits.
    Nada,
}

/// Quien hace las fotos de una carpeta.
#[derive(Debug, Clone, Copy)]
pub(crate) struct Camara<'a> {
    pub(crate) git: &'a Git,
    pub(crate) almacen: &'a Almacen,
    pub(crate) carpeta: &'a Path,
    pub(crate) indice: &'a Path,
}

impl Camara<'_> {
    /// Guarda lo que hay ahora. Si algo cambia mientras se lee, vuelve a mirar.
    pub(crate) fn foto(&self, desde: Desde<'_>) -> Hecho<Foto> {
        let mut intento = 1;
        loop {
            match self.intentar(desde) {
                Err(fallo) if fallo.codigo() == "interno" && intento < INTENTOS => {
                    std::thread::sleep(Duration::from_millis(150) * intento);
                    intento += 1;
                }
                otro => return otro,
            }
        }
    }

    pub(crate) fn orden<const N: usize>(&self, argumentos: [&str; N]) -> Orden<'_> {
        self.git
            .orden(argumentos)
            .repo(&self.almacen.guardados())
            .fecha(&self.almacen.base())
            .arbol(self.carpeta)
            .indice(self.indice)
            .solo_lee(&[
                self.carpeta,
                &self.almacen.base(),
                &self.almacen.guardados(),
            ])
            .ajuste(format!(
                "core.fileMode={}",
                !disco::sin_permisos(self.carpeta)
            ))
            // Para un disco de Apple, `LEEME` y `leeme` son el mismo archivo. Aquí no: así se ve que ha cambiado de nombre.
            .ajuste("core.ignoreCase=false")
    }

    fn intentar(&self, desde: Desde<'_>) -> Hecho<Foto> {
        self.preparar_indice(desde)?;
        let sueltos = self.sueltos()?;
        let (repositorios, normales): (Vec<String>, Vec<String>) =
            sueltos.into_iter().partition(|r| r.ends_with('/'));
        let mut de_dentro = Vec::new();
        for repositorio in &repositorios {
            self.archivos_de(repositorio, TOPE_HONDO, &mut de_dentro)?;
        }
        let (sin_guardar, normales): (Vec<String>, Vec<String>) =
            normales.into_iter().partition(|r| self.no_se_admite(r));
        let (de_dentro_no, de_dentro): (Vec<String>, Vec<String>) =
            de_dentro.into_iter().partition(|r| self.no_se_admite(r));
        que_no_pase(self.carpeta, normales.iter().chain(&de_dentro))?;
        self.soltar_nombres_viejos(normales.iter().chain(&de_dentro))?;
        // Una tubería o un socket no es un archivo que se pueda guardar: para la foto, ahí ya no hay nada.
        let especiales: Vec<&String> = normales.iter().filter(|r| self.es_especial(r)).collect();
        self.soltar(especiales.iter().map(|r| r.as_str()))?;

        let mut que = vec![".".to_owned()];
        que.extend(
            repositorios
                .iter()
                .chain(especiales)
                .chain(&sin_guardar)
                .map(|r| format!(":(exclude,literal){r}")),
        );
        self.orden(["add", "-A", "--pathspec-from-file=-", "--pathspec-file-nul"])
            .entrada(con_ceros(que.iter().map(String::as_str)))
            .hacer()?;
        let arbol = self.anadir(&de_dentro)?;
        self.sin_punteros(&arbol)?;
        Ok(Foto {
            arbol,
            con_repositorio: repositorios_dentro(self.carpeta),
            sin_guardar: [sin_guardar, de_dentro_no].concat(),
        })
    }

    /// Lo que hay en el índice, y además `rutas`, aunque se ignoren.
    pub(crate) fn anadir(&self, rutas: &[String]) -> Hecho<String> {
        if !rutas.is_empty() {
            self.orden(["update-index", "--add", "--remove", "-z", "--stdin"])
                .entrada(con_ceros(rutas.iter().map(String::as_str)))
                .hacer()?;
        }
        self.orden(["write-tree"]).texto()
    }

    /// Los nombres con los que git no guarda nada, para que un repositorio no traiga un `.git` disfrazado.
    fn no_se_admite(&self, ruta: &str) -> bool {
        ruta.split('/').any(poner::es_git)
            || ruta
                .rsplit('/')
                .next()
                .is_some_and(|n| n.eq_ignore_ascii_case(".gitmodules"))
                && self.carpeta.join(ruta).is_symlink()
    }

    /// Deja en el índice lo que cuenta como «de git» antes de mirar.
    fn preparar_indice(&self, desde: Desde<'_>) -> Hecho<()> {
        if let Some(carpeta) = self.indice.parent() {
            fs::create_dir_all(carpeta).en_disco("al preparar la foto", carpeta)?;
            // Solo queda si se cortó una orden: el cerrojo del proyecto dice que ahora no hay otra.
            let _ = fs::remove_file(self.indice.with_extension("lock"));
        }
        match desde {
            // Así conserva lo que ya sabe de cada archivo y no tiene que volver a leerlos todos.
            Desde::Commit(commit) => self.orden(["read-tree", "--reset"]).y(commit).hacer(),
            Desde::Inicio(commit) if !self.indice.exists() => {
                self.orden(["read-tree"]).y(commit).hacer()
            }
            Desde::Inicio(commit) => self.soltar_ignorados(Some(commit)),
            Desde::Nada => self.soltar_ignorados(None),
        }
    }

    /// Lo que se guardó en una foto anterior y ahora se ignora deja de guardarse, salvo lo que ya estaba al empezar.
    fn soltar_ignorados(&self, inicio: Option<&str>) -> Hecho<()> {
        if !self.indice.exists() {
            return Ok(());
        }
        let ignorados = rutas(
            &self
                .orden([
                    "ls-files",
                    "-z",
                    "--cached",
                    "--ignored",
                    "--exclude-standard",
                ])
                .bytes()?,
        )?;
        if ignorados.is_empty() {
            return Ok(());
        }
        let de_siempre: HashSet<String> = match inicio {
            Some(commit) => nombres_de(self.git, self.almacen, commit)?
                .into_iter()
                .collect(),
            None => HashSet::new(),
        };
        let fuera = ignorados.iter().filter(|r| !de_siempre.contains(*r));
        self.soltar(fuera.map(String::as_str))
    }

    /// Uno que solo ha cambiado de mayúsculas o de forma de escribir una tilde sigue contestando por su nombre viejo:
    /// si no se quitara a mano, estaría dos veces.
    fn soltar_nombres_viejos<'r>(&self, sueltos: impl Iterator<Item = &'r String>) -> Hecho<()> {
        let conocidos = rutas(&self.orden(["ls-files", "-z", "--cached"]).bytes()?)?;
        let conocidos: HashMap<String, &String> =
            conocidos.iter().map(|r| (doblar(r), r)).collect();
        let viejos: Vec<&str> = sueltos
            .filter_map(|nuevo| {
                let viejo = conocidos.get(&doblar(nuevo))?;
                (*viejo != nuevo).then_some(viejo.as_str())
            })
            .collect();
        self.soltar(viejos.into_iter())
    }

    /// Quita rutas del índice, estén o no en el disco.
    fn soltar<'r>(&self, rutas: impl Iterator<Item = &'r str>) -> Hecho<()> {
        let entrada = con_ceros(rutas);
        if entrada.is_empty() {
            return Ok(());
        }
        self.orden(["update-index", "--force-remove", "-z", "--stdin"])
            .entrada(entrada)
            .hacer()
    }

    fn es_especial(&self, ruta: &str) -> bool {
        fs::symlink_metadata(self.carpeta.join(ruta))
            .is_ok_and(|d| !d.is_file() && !d.is_dir() && !d.is_symlink())
    }

    /// Lo nuevo y lo cambiado. Un repositorio de dentro sale como una carpeta acabada en `/`.
    fn sueltos(&self) -> Hecho<Vec<String>> {
        listar(self.orden([
            "ls-files",
            "-z",
            "--others",
            "--modified",
            "--exclude-standard",
        ]))
    }

    /// Los archivos de un repositorio de dentro, con sus propias reglas de qué se ignora.
    fn archivos_de(&self, dentro: &str, hondo: usize, hallados: &mut Vec<String>) -> Hecho<()> {
        let Some(hondo) = hondo.checked_sub(1) else {
            return Err(Fallo::nuevo("demasiados_dentro").con("ruta", dentro));
        };
        let vacio = self.indice.with_extension(nuevo_id());
        let suyos = listar(
            self.git
                .orden(["ls-files", "-z", "--others", "--exclude-standard"])
                .leyendo(&self.almacen.guardados())
                .solo_lee(&[self.carpeta, &self.almacen.guardados()])
                .arbol(&self.carpeta.join(dentro))
                .indice(&vacio),
        )?;
        for suyo in suyos {
            let ruta = format!("{dentro}{suyo}");
            if ruta.ends_with('/') {
                self.archivos_de(&ruta, hondo, hallados)?;
            } else {
                hallados.push(ruta);
            }
        }
        Ok(())
    }

    /// Un puntero a otro repositorio no guarda sus archivos: una foto con uno no vale.
    fn sin_punteros(&self, arbol: &str) -> Hecho<()> {
        let lista = self
            .orden(["ls-tree", "-r", "-z", "--full-tree"])
            .y(arbol)
            .bytes()?;
        match lista.split(|&b| b == 0).find(|l| l.starts_with(b"160000 ")) {
            None => Ok(()),
            Some(linea) => Err(Fallo::nuevo("repositorio_sin_guardar").con(
                "ruta",
                String::from_utf8_lossy(linea)
                    .split_once('\t')
                    .map_or("", |(_, ruta)| ruta),
            )),
        }
    }
}

/// Las rutas que lista una orden. Una carpeta que no se pudo abrir es un fallo: git solo avisa y sigue sin ella.
pub(crate) fn listar(orden: Orden<'_>) -> Hecho<Vec<String>> {
    let respuesta = orden.correr()?;
    if respuesta.codigo != 0 {
        return Err(respuesta.fallo("git ls-files"));
    }
    if let Some(ruta) = respuesta.errores.lines().find_map(|l| {
        l.split_once("could not open directory '")?
            .1
            .split_once('\'')
    }) {
        return Err(Fallo::nuevo("no_se_puede_leer").con("ruta", ruta.0));
    }
    let mut lista = rutas(&respuesta.salida)?;
    lista.sort();
    lista.dedup();
    Ok(lista)
}

/// Que lo que hay que guardar no pase de los topes.
pub(crate) fn que_no_pase<'r>(
    carpeta: &Path,
    rutas: impl Iterator<Item = &'r String>,
) -> Hecho<()> {
    let (mut archivos, mut bytes) = (0_usize, 0_u64);
    let mut mayor: Option<(u64, &String)> = None;
    for ruta in rutas {
        // Uno que ya no está se guarda como borrado: no ocupa.
        let Ok(datos) = fs::symlink_metadata(carpeta.join(ruta)) else {
            continue;
        };
        archivos += 1;
        bytes = bytes.saturating_add(datos.len());
        if mayor.is_none_or(|(tamano, _)| datos.len() > tamano) {
            mayor = Some((datos.len(), ruta));
        }
    }
    if bytes <= TOPE_BYTES && archivos <= TOPE_ARCHIVOS {
        return Ok(());
    }
    Err(Fallo::nuevo("demasiado_grande")
        .en(carpeta)
        .con("archivos", archivos)
        .con("bytes", bytes)
        .con("mayor", mayor.map_or("", |(_, ruta)| ruta.as_str())))
}

/// Los repositorios que hay dentro de una carpeta. Git solo los distingue la primera vez: cuando ya se han guardado sus
/// archivos, los trata como los demás.
pub(crate) fn repositorios_dentro(raiz: &Path) -> Vec<String> {
    let mut hallados = Vec::new();
    let mut pendientes = vec![String::new()];
    while let Some(carpeta) = pendientes.pop() {
        for entrada in fs::read_dir(raiz.join(&carpeta))
            .into_iter()
            .flatten()
            .flatten()
        {
            let nombre = entrada.file_name().to_string_lossy().into_owned();
            if nombre == ".git" {
                if !carpeta.is_empty() {
                    hallados.push(carpeta.clone());
                }
            } else if !ignorados::regenerable(&nombre)
                && entrada.file_type().is_ok_and(|t| t.is_dir())
            {
                pendientes.push(if carpeta.is_empty() {
                    nombre
                } else {
                    format!("{carpeta}/{nombre}")
                });
            }
        }
    }
    hallados.sort();
    hallados
}

/// Que en `carpeta` no haya dos archivos o carpetas de `commit` que en la copia serían el mismo. Pasa en un disco que
/// distingue mayúsculas: uno taparía al otro, y al llevar la copia se perdería.
pub(crate) fn que_no_se_junten(
    git: &Git,
    almacen: &Almacen,
    carpeta: &Path,
    commit: &str,
) -> Hecho<()> {
    use std::os::unix::fs::MetadataExt as _;
    let lista = nombres_de(git, almacen, commit)?;
    let cual = |ruta: &str| {
        fs::symlink_metadata(carpeta.join(ruta))
            .map(|d| d.ino())
            .ok()
    };
    let mut vistas: HashMap<String, &str> = HashMap::new();
    for ruta in &lista {
        let cortes = ruta.match_indices('/').map(|(en, _)| en);
        for hasta in cortes.chain([ruta.len()]) {
            let parte = ruta.get(..hasta).unwrap_or(ruta);
            let otra = *vistas.entry(doblar(parte)).or_insert(parte);
            if otra != parte && cual(otra) != cual(parte) {
                return Err(Fallo::nuevo("nombres_iguales")
                    .con("ruta", parte)
                    .con("otra", otra));
            }
        }
    }
    Ok(())
}

/// Lo que hay en `raiz` donde iría el archivo `ruta`: él mismo, un archivo donde haría falta una carpeta, o todo lo de una
/// carpeta con ese nombre.
pub(crate) fn ocupantes(raiz: &Path, ruta: &str) -> Vec<String> {
    let cortes = ruta.match_indices('/').map(|(en, _)| en);
    for hasta in cortes.chain([ruta.len()]) {
        let parte = ruta.get(..hasta).unwrap_or(ruta);
        match fs::symlink_metadata(raiz.join(parte)) {
            Ok(datos) if datos.is_dir() => {}
            Ok(_) => return vec![parte.to_owned()],
            Err(_) => return Vec::new(),
        }
    }
    let (mut hallados, mut pendientes) = (Vec::new(), vec![ruta.to_owned()]);
    while let Some(carpeta) = pendientes.pop() {
        for entrada in fs::read_dir(raiz.join(&carpeta))
            .into_iter()
            .flatten()
            .flatten()
        {
            let suya = format!("{carpeta}/{}", entrada.file_name().to_string_lossy());
            if entrada.file_type().is_ok_and(|t| t.is_dir()) {
                pendientes.push(suya);
            } else {
                hallados.push(suya);
            }
        }
    }
    hallados
}

/// Si una carpeta sin git pasa de los topes, sin leerla entera: para de contar en cuanto lo sabe.
pub(crate) fn que_no_sea_enorme(raiz: &Path) -> Hecho<()> {
    let (mut archivos, mut bytes) = (0_usize, 0_u64);
    let mut pendientes: Vec<PathBuf> = vec![raiz.to_path_buf()];
    while let Some(carpeta) = pendientes.pop() {
        for entrada in fs::read_dir(&carpeta).into_iter().flatten().flatten() {
            let Ok(datos) = entrada.metadata() else {
                continue;
            };
            let nombre = entrada.file_name();
            if datos.is_dir() {
                // Casi siempre ignorados. Si no lo están, lo dirá la foto, que sí mira las reglas.
                if !ignorados::regenerable(&nombre.to_string_lossy()) && nombre != ".git" {
                    pendientes.push(entrada.path());
                }
                continue;
            }
            archivos += 1;
            bytes = bytes.saturating_add(datos.len());
            if bytes > TOPE_BYTES || archivos > TOPE_ARCHIVOS {
                return Err(Fallo::nuevo("demasiado_grande").en(raiz));
            }
        }
    }
    Ok(())
}

/// Convierte una foto en un commit del almacén, detrás de `padre`, y le pone nombre para que no se borre.
pub(crate) fn guardar(
    git: &Git,
    almacen: &Almacen,
    foto: &Foto,
    padre: Option<&str>,
    nombre: &str,
) -> Hecho<String> {
    let guardados = almacen.guardados();
    let mut orden = git
        .orden(["commit-tree", "-m", "Guardado de Brida"])
        .y(foto.arbol.as_str());
    if let Some(padre) = padre {
        orden = orden.y("-p").y(padre);
    }
    let commit = orden.repo(&guardados).texto()?;
    nombrar(git, almacen, nombre, &commit)?;
    Ok(commit)
}

/// Pone nombre a un commit del almacén, que así no se borra.
pub(crate) fn nombrar(git: &Git, almacen: &Almacen, nombre: &str, commit: &str) -> Hecho<()> {
    git.orden(["update-ref"])
        .y(format!("refs/brida/{nombre}"))
        .y(commit)
        .repo(&almacen.guardados())
        .hacer()
}

/// Las rutas de los archivos de un commit o de un árbol.
pub(crate) fn nombres_de(git: &Git, almacen: &Almacen, de: &str) -> Hecho<Vec<String>> {
    let lista = git
        .orden(["ls-tree", "-r", "-z", "--name-only", "--full-tree"])
        .y(de)
        .leyendo(&almacen.guardados())
        .bytes()?;
    rutas(&lista)
}

/// El objeto con los archivos de un commit.
pub(crate) fn arbol_de(git: &Git, almacen: &Almacen, commit: &str) -> Hecho<String> {
    git.orden(["rev-parse", "--verify"])
        .y(format!("{commit}^{{tree}}"))
        .leyendo(&almacen.guardados())
        .texto()
}
