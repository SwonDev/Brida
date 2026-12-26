//! Copias de usar y tirar: donde se pasan las pruebas de una tarea y donde otro modelo lee sus cambios.
//!
//! Salen de un guardado y no de la copia de la tarea, que puede seguir cambiando, y nada de lo que pase en ellas llega a ninguna
//! parte. Quien hace una la quita al acabar; si muere antes, la quita la próxima orden que abra ese proyecto.

use std::collections::{BTreeMap, BTreeSet};
use std::path::Path;

use brida_nucleo::{Cerrojo, RutasBrida};

use crate::almacen::{Almacen, Lugar, nuevo_id};
use crate::cambios::{self, Cambio, Version};
use crate::copia::{Abierta, Perdida, Taller, referencia};
use crate::disco::{self, MARGEN};
use crate::fallo::{EnDisco as _, Fallo, Hecho};
use crate::foto::{self, Foto};
use crate::git::Git;
use crate::ignorados;
use crate::registro::Motivo;

/// Lo más que se enseña de unos cambios, en bytes.
const TOPE_CAMBIOS: usize = 2 << 20;
/// Lo más largo que se lee para saber qué ejecuta un archivo, en bytes.
const TOPE_TEXTO: u64 = 1 << 20;

/// De cuándo son los archivos que se quieren.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[non_exhaustive]
pub enum Momento {
    /// Como estaba la carpeta de la persona: sin nada de lo que haya hecho ningún agente y aún no se haya llevado.
    Carpeta,
    /// Como estaba al empezar esta tarea.
    Inicio,
    /// Uno de sus guardados.
    Guardado(u32),
}

/// Un archivo que en una copia de usar y tirar no va como lo tiene la tarea. Las rutas van desde la raíz del repositorio.
#[derive(Debug, Clone, PartialEq, Eq)]
#[expect(
    clippy::exhaustive_enums,
    reason = "son las dos maneras de ponerlo; lo construye quien prueba"
)]
pub enum Puesto {
    /// Como estaba en la carpeta de la persona. Si no estaba, se quita.
    DeLaCarpeta(String),
    /// Con ese contenido.
    Asi(String, Vec<u8>),
}

/// Una copia de usar y tirar. Se borra al soltarla.
#[derive(Debug)]
pub struct Desechable {
    lugar: Lugar,
    _viva: Cerrojo,
}

impl Desechable {
    /// Dónde está.
    #[must_use]
    pub fn lugar(&self) -> &Lugar {
        &self.lugar
    }
}

impl Drop for Desechable {
    fn drop(&mut self) {
        // Lo que no se pueda quitar ahora lo quita la próxima orden.
        let _ = disco::borrar(&self.lugar.copia);
    }
}

/// Un identificador para una que se va a hacer: se apunta antes, y así quien mira sabe de quién es.
#[must_use]
pub fn nuevo() -> String {
    nuevo_id()
}

/// Hace una con los archivos que tenía la copia `de` en ese `momento`, salvo los `puestos`, y las dependencias que tiene ahora
/// instaladas. Los archivos los pone git: el árbol es del agente, y escribir en él desde aquí seguiría sus enlaces.
///
/// # Errors
///
/// `no_hay_copia` si `de` no existe, `sin_sitio` si no cabe en el disco, y los de git.
pub fn crear(
    rutas: &RutasBrida,
    de: &str,
    id: &str,
    momento: Momento,
    puestos: &[Puesto],
) -> Result<Desechable, Fallo> {
    let taller = Taller::nuevo(rutas.clone())?;
    // Con el turno del proyecto tomado solo se hace: las pruebas pueden durar mucho y las demás tareas tienen que poder guardar.
    let abierta = taller.abrir_sin_acabar(de)?;
    let mut commit = abierta.commit_de(momento)?;
    let almacen = &abierta.almacen;
    disco::que_quepa(&almacen.raiz, taller.pesa(almacen, &commit)?, MARGEN)?;
    let lugar = Lugar::de_repaso(&almacen.raiz, id);
    std::fs::create_dir_all(&lugar.casa).en_disco("al preparar el repaso", &lugar.casa)?;
    let viva = Cerrojo::intentar(&lugar.viva())?;
    let hecha = Desechable {
        lugar: lugar.clone(),
        _viva: viva,
    };
    let nombre = format!("repasos/{id}");
    if puestos.is_empty() {
        foto::nombrar(&taller.git, almacen, &nombre, &commit)?;
    } else {
        let foto = Foto::de(abierta.con_lo_puesto(&commit, puestos)?);
        commit = foto::guardar(&taller.git, almacen, &foto, Some(&commit), &nombre)?;
    }
    let puesta = std::fs::create_dir_all(&lugar.arbol)
        .en_disco("al preparar el repaso", &lugar.arbol)
        .and_then(|()| taller.montar(almacen, &lugar.arbol, &commit, &nombre))
        // Las que tenga la tarea y no las de la persona: ha podido instalar otras.
        .and_then(|()| {
            ignorados::para_probar(&abierta.camara(), &lugar.arbol, &almacen.datos.copiar)
        });
    abierta.olvidar(&nombre)?;
    puesta?;
    Ok(hecha)
}

/// Hace una con la carpeta de la persona como está ahora, para que alguien la lea.
///
/// # Errors
///
/// Los de hacer una copia de esa carpeta.
pub fn de_carpeta(rutas: &RutasBrida, carpeta: &Path) -> Result<Desechable, Fallo> {
    let taller = Taller::nuevo(rutas.clone())?;
    let paso = nuevo_id();
    taller.crear_con(&paso, carpeta, "", &[])?;
    let hecha = crear(rutas, &paso, &nuevo_id(), Momento::Inicio, &[]);
    // La de en medio se quita del todo: no es de ninguna tarea ni tiene nada que guardar.
    let mut abierta = taller.abrir_sin_acabar(&paso)?;
    abierta.descartar(Perdida::Aceptada)?;
    abierta.borrar()?;
    hecha
}

/// Lo que ha cambiado una tarea, para que lo lea alguien.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
#[non_exhaustive]
pub struct Cambios {
    /// Como los escribe git, con algunas líneas alrededor.
    pub texto: String,
    /// No están todos: son demasiados.
    pub recortado: bool,
    /// Los archivos que cambian.
    pub archivos: Vec<String>,
}

/// Guarda la copia como está, porque el agente dice que ha acabado, y dice qué guardado es.
///
/// # Errors
///
/// Los de guardar una copia.
pub fn guardar(rutas: &RutasBrida, copia: &str) -> Result<u32, Fallo> {
    let taller = Taller::nuevo(rutas.clone())?;
    let mut abierta = taller.abrir_sin_acabar(copia)?;
    abierta.guardar(Motivo::Terminado, None)?;
    Ok(abierta.copia.ultimo()?.n)
}

/// Lo que ha cambiado la tarea hasta el guardado `n`, sin lo que hiciera la anterior de su cadena.
///
/// # Errors
///
/// `no_hay_copia`, `no_hay_guardado` y los de git.
pub fn cambios(rutas: &RutasBrida, copia: &str, n: u32) -> Result<Cambios, Fallo> {
    let taller = Taller::nuevo(rutas.clone())?;
    let abierta = taller.abrir_sin_acabar(copia)?;
    let (de, a) = (
        abierta.commit_de(Momento::Inicio)?,
        abierta.commit_de(Momento::Guardado(n))?,
    );
    let archivos = cambios::entre(&taller.git, &abierta.almacen, &de, &a)?;
    let texto = taller
        .git
        .orden([
            "diff",
            "--no-color",
            "--no-ext-diff",
            "--no-textconv",
            "-U5",
        ])
        .y("--find-renames")
        .y(de)
        .y(a)
        .leyendo(&abierta.almacen.guardados())
        .bytes()?;
    let recortado = texto.len() > TOPE_CAMBIOS;
    let texto = String::from_utf8_lossy(&texto[..texto.len().min(TOPE_CAMBIOS)]).into_owned();
    Ok(Cambios {
        texto,
        recortado,
        archivos: archivos.into_iter().map(|c| c.ruta).collect(),
    })
}

/// Un archivo que no está como en la carpeta de la persona.
#[derive(Debug, Clone, PartialEq, Eq)]
#[expect(
    clippy::exhaustive_structs,
    reason = "es un archivo y si está antes y después"
)]
pub struct Tocado {
    /// Desde la raíz del repositorio.
    pub ruta: String,
    /// Estaba en la carpeta.
    pub antes: bool,
    /// Está en el guardado.
    pub despues: bool,
}

/// Los archivos que en el guardado `n` no están como en la carpeta de la persona.
///
/// # Errors
///
/// `no_hay_copia`, `no_hay_guardado` y los de git.
pub fn tocados(rutas: &RutasBrida, copia: &str, n: u32) -> Result<Vec<Tocado>, Fallo> {
    let taller = Taller::nuevo(rutas.clone())?;
    let abierta = taller.abrir_sin_acabar(copia)?;
    let (de, a) = (
        abierta.commit_de(Momento::Carpeta)?,
        abierta.commit_de(Momento::Guardado(n))?,
    );
    let cambios = cambios::entre(&taller.git, &abierta.almacen, &de, &a)?;
    let tocados = cambios.into_iter().map(|c| Tocado {
        ruta: c.ruta,
        antes: c.antes.is_some(),
        despues: c.despues.is_some(),
    });
    Ok(tocados.collect())
}

/// Las dependencias instaladas que la tarea ha cambiado: son las que se usan al probar, y git no las guarda. `None` si no se puede
/// saber.
///
/// # Errors
///
/// `no_hay_copia` y los de git.
pub fn dependencias_tocadas(rutas: &RutasBrida, copia: &str) -> Result<Option<Vec<String>>, Fallo> {
    let taller = Taller::nuevo(rutas.clone())?;
    taller.abrir_sin_acabar(copia)?.dependencias_tocadas()
}

/// Los archivos de una copia en un momento, para leer los que hagan falta.
#[derive(Debug)]
pub struct Archivos<'a> {
    git: &'a Git,
    almacen: &'a Almacen,
    commit: String,
    /// La carpeta de la tarea dentro del repositorio. Vacía si es la misma.
    pub subcarpeta: String,
    /// Los nombres de todos, desde la raíz del repositorio.
    pub nombres: BTreeSet<String>,
}

/// Mira los archivos de `copia` en ese `momento`. Mientras, nadie más cambia ese proyecto.
///
/// # Errors
///
/// `no_hay_copia`, `no_hay_guardado` y los de git.
pub fn con_los_archivos<R>(
    rutas: &RutasBrida,
    copia: &str,
    momento: Momento,
    ver: impl FnOnce(&Archivos<'_>) -> R,
) -> Result<R, Fallo> {
    let taller = Taller::nuevo(rutas.clone())?;
    let abierta = taller.abrir_sin_acabar(copia)?;
    let commit = abierta.commit_de(momento)?;
    let nombres = foto::nombres_de(&taller.git, &abierta.almacen, &commit)?;
    Ok(ver(&Archivos {
        git: &taller.git,
        almacen: &abierta.almacen,
        commit,
        subcarpeta: abierta.copia.subcarpeta.trim_matches('/').to_owned(),
        nombres: nombres.into_iter().collect(),
    }))
}

impl Archivos<'_> {
    /// Lo que dice uno. `None` si no está o no es un texto que quepa leer.
    #[must_use]
    pub fn leer(&self, ruta: &str) -> Option<String> {
        if !self.nombres.contains(ruta) {
            return None;
        }
        let objeto = format!("{}:{ruta}", self.commit);
        if cambios::largo(self.git, self.almacen, &objeto).ok()? > TOPE_TEXTO {
            return None;
        }
        String::from_utf8(cambios::contenido(self.git, self.almacen, &objeto).ok()?).ok()
    }
}

/// Los archivos de una copia en un momento, desde la carpeta que se pidió.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
#[non_exhaustive]
pub struct Vista {
    /// La carpeta de la tarea dentro del proyecto. Vacía si es la misma.
    pub subcarpeta: String,
    /// Los nombres de todos.
    pub nombres: Vec<String>,
    /// Lo que dicen los que se pidieron y existen.
    pub textos: BTreeMap<String, String>,
}

/// Qué archivos había y qué decían los `cuales`.
///
/// # Errors
///
/// `no_hay_copia`, `no_hay_guardado` y los de git.
pub fn mirar(
    rutas: &RutasBrida,
    copia: &str,
    momento: Momento,
    cuales: &[&str],
) -> Result<Vista, Fallo> {
    let taller = Taller::nuevo(rutas.clone())?;
    let abierta = taller.abrir_sin_acabar(copia)?;
    let commit = abierta.commit_de(momento)?;
    let subcarpeta = abierta.copia.subcarpeta.trim_matches('/').to_owned();
    let delante = if subcarpeta.is_empty() {
        String::new()
    } else {
        format!("{subcarpeta}/")
    };
    let nombres: Vec<String> = foto::nombres_de(&taller.git, &abierta.almacen, &commit)?
        .into_iter()
        .filter_map(|n| Some(n.strip_prefix(&delante)?.to_owned()))
        .collect();
    let mut textos = BTreeMap::new();
    for cual in cuales {
        if nombres.iter().any(|n| n == cual) {
            let objeto = format!("{commit}:{delante}{cual}");
            let dentro = cambios::contenido(&taller.git, &abierta.almacen, &objeto)?;
            textos.insert(
                (*cual).to_owned(),
                String::from_utf8_lossy(&dentro).into_owned(),
            );
        }
    }
    Ok(Vista {
        subcarpeta,
        nombres,
        textos,
    })
}

impl Abierta<'_> {
    fn commit_de(&self, momento: Momento) -> Hecho<String> {
        Ok(match momento {
            Momento::Carpeta => self.base()?,
            Momento::Guardado(n) => self.copia.guardado(n)?.commit.clone(),
            Momento::Inicio => self
                .copia
                .inicio()
                .ok_or_else(|| Fallo::nuevo("registro_danado").con("id", self.copia.id.as_str()))?
                .to_owned(),
        })
    }

    /// Las dependencias que han cambiado esta tarea o las anteriores de su cadena.
    fn dependencias_tocadas(&self) -> Hecho<Option<Vec<String>>> {
        let copiar = &self.almacen.datos.copiar;
        let cuando = self.copia.con_dependencias.unwrap_or(self.copia.creada);
        let suyas = ignorados::dependencias_tocadas(&self.camara(), copiar, cuando)?;
        let (Some(suyas), Some(heredadas)) = (suyas, &self.copia.heredadas) else {
            return Ok(None);
        };
        let todas: BTreeSet<String> = suyas.into_iter().chain(heredadas.iter().cloned()).collect();
        Ok(Some(todas.into_iter().collect()))
    }

    /// El árbol de `commit` con los `puestos` en su sitio.
    fn con_lo_puesto(&self, commit: &str, puestos: &[Puesto]) -> Hecho<String> {
        let git = &self.taller.git;
        let carpeta = self.base()?;
        let distintos = cambios::entre(git, &self.almacen, commit, &carpeta)?;
        let mut cambios = Vec::new();
        for puesto in puestos {
            match puesto {
                Puesto::DeLaCarpeta(ruta) => {
                    // Si donde había un archivo hay ahora una carpeta, sobra lo que tenga dentro.
                    let dentro = format!("{ruta}/");
                    let suyos = distintos
                        .iter()
                        .filter(|c| c.ruta == *ruta || c.ruta.starts_with(&dentro));
                    cambios.extend(suyos.cloned());
                }
                Puesto::Asi(ruta, contenido) => cambios.push(Cambio {
                    ruta: ruta.clone(),
                    antes: None,
                    despues: Some(Version {
                        modo: "100644".to_owned(),
                        objeto: cambios::apuntar(git, &self.almacen, contenido)?,
                    }),
                }),
            }
        }
        cambios::aplicar(git, &self.almacen, commit, &cambios)
    }

    fn olvidar(&self, nombre: &str) -> Hecho<()> {
        self.taller
            .git
            .orden(["update-ref", "-d"])
            .y(format!("refs/brida/{nombre}"))
            .repo(&self.almacen.guardados())
            .hacer()
    }

    /// Desde qué commit se cuentan los cambios que faltan por llevar.
    ///
    /// Una copia que salió de otra lleva también lo de aquella. Si entretanto lo de aquella ha llegado a la carpeta por su cuenta,
    /// ya no hay que contarlo: se cuenta desde donde se separaron. Se mira cada vez, porque la persona puede deshacerlo.
    pub(crate) fn base(&self) -> Hecho<String> {
        let mut copia = self.copia.clone();
        loop {
            let Some(madre) = copia.madre.clone().filter(|m| m.base == copia.base) else {
                return Ok(copia.base);
            };
            let lugar = Lugar::en(&self.almacen.raiz, &madre.copia);
            let Ok(suya) = crate::registro::Copia::leer(&lugar.registro()) else {
                return Ok(copia.base);
            };
            if self.contiene(&suya.base, &madre.commit)? {
                return Ok(madre.commit);
            }
            copia = suya;
        }
    }

    /// Si `commit` es `otro` o sale de él.
    fn contiene(&self, commit: &str, otro: &str) -> Hecho<bool> {
        let respuesta = self
            .taller
            .git
            .orden(["merge-base", "--is-ancestor"])
            .y(otro)
            .y(commit)
            .leyendo(&self.almacen.guardados())
            .correr()?;
        match respuesta.codigo {
            0 => Ok(true),
            1 => Ok(false),
            _ => Err(respuesta.fallo("git merge-base")),
        }
    }

    /// ¿Sigue esta copia como cuando otra salió de su guardado `commit`?
    pub(crate) fn sigue_en(&self, commit: &str) -> Hecho<bool> {
        let arbol = foto::arbol_de(&self.taller.git, &self.almacen, commit)?;
        Ok(self.foto()?.arbol == arbol)
    }
}

impl Taller {
    /// Crea la copia `id` con lo que hay ahora en la copia `otra`, que aún no está en la carpeta de la persona. No la toca.
    pub(crate) fn crear_desde(&self, id: &str, otra: &str, titulo: &str) -> Hecho<()> {
        let mut madre = self.abrir_sin_acabar(otra)?;
        madre.guardar(Motivo::Terminado, None)?;
        let ultimo = madre.copia.ultimo()?.clone();
        let base = madre.base()?;
        let git = &self.git;
        let inicio = referencia(id, "0");
        // Con nombre propio, para que no se borren si se borra aquella.
        foto::nombrar(git, &madre.almacen, &inicio, &ultimo.commit)?;
        foto::nombrar(git, &madre.almacen, &referencia(id, "base"), &base)?;
        self.estrenar(
            &madre.almacen,
            &madre.camara(),
            id,
            &ultimo.commit,
            |copia| {
                titulo.clone_into(&mut copia.titulo);
                copia.subcarpeta.clone_from(&madre.copia.subcarpeta);
                copia.rama.clone_from(&madre.copia.rama);
                copia.base.clone_from(&base);
                // Ya están clonadas: lo que haya cambiado antes de ahora es lo que se lleva esta.
                copia.heredadas = madre.dependencias_tocadas().ok().flatten();
                for guardado in &mut copia.guardados {
                    guardado.arbol.clone_from(&ultimo.arbol);
                    guardado.base.clone_from(&base);
                    guardado.con_repositorio.clone_from(&ultimo.con_repositorio);
                    guardado.sin_guardar.clone_from(&ultimo.sin_guardar);
                }
                copia.madre = Some(crate::registro::Madre {
                    copia: otra.to_owned(),
                    commit: ultimo.commit.clone(),
                    base: base.clone(),
                });
            },
        )
        .map(drop)
    }
}

/// Si una ruta es de un archivo que se puede leer como texto en una copia: con ella se comprueba que una pega habla de algo.
#[must_use]
pub fn lineas(arbol: &Path, ruta: &str) -> Option<u32> {
    if ruta.starts_with('/') || !disco::sin_enlaces(arbol, ruta) {
        return None;
    }
    let dentro = disco::leer_normal(&arbol.join(ruta))?;
    let saltos = dentro.split(|b| *b == b'\n').count();
    let vacia_al_final = usize::from(dentro.ends_with(b"\n"));
    u32::try_from(saltos - vacia_al_final).ok()
}
