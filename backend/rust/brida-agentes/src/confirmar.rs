//! Confirmar en la rama de la persona lo que se acaba de poner en su carpeta.
//!
//! Solo se hace si no se mezcla con nada suyo. Si hay algo a medias, los archivos se quedan cambiados y sin confirmar.

use std::collections::HashMap;
use std::path::Path;
use std::time::Duration;

use serde_json::{Value, json};

use crate::almacen::Almacen;
use crate::cambios::Cambio;
use crate::carpeta::{Carpeta, Repositorio};
use crate::fallo::{Fallo, Hecho};
use crate::git::{Git, Orden, con_ceros, rutas};
use crate::registro::Como;

/// Lo que git deja en su carpeta mientras hay algo a medias.
const A_MEDIAS: [&str; 7] = [
    "MERGE_HEAD",
    "CHERRY_PICK_HEAD",
    "REVERT_HEAD",
    "BISECT_LOG",
    "rebase-merge",
    "rebase-apply",
    "sequencer",
];
/// Los ganchos que la persona esperaría que corrieran al confirmar.
const GANCHOS: [&str; 4] = [
    "pre-commit",
    "commit-msg",
    "prepare-commit-msg",
    "post-commit",
];
/// Lo que se espera a que otro git suelte el índice de la persona.
const TURNOS: u32 = 25;

/// Cómo va a quedar lo que se lleve, y por qué.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct Decision {
    pub(crate) como: Como,
    /// Por qué no se confirma.
    pub(crate) motivo: Option<&'static str>,
    /// Los ganchos que hay y no se ejecutan.
    ganchos: Vec<&'static str>,
}

impl Decision {
    pub(crate) fn json(&self) -> Value {
        json!({ "como": self.como, "motivo": self.motivo, "ganchos_sin_ejecutar": self.ganchos })
    }
}

/// Quien confirma en el repositorio de la persona.
#[derive(Debug, Clone, Copy)]
pub(crate) struct Notario<'a> {
    pub(crate) git: &'a Git,
    pub(crate) almacen: &'a Almacen,
    pub(crate) carpeta: &'a Carpeta,
}

impl Notario<'_> {
    /// Decide antes de escribir nada, con la carpeta como está.
    pub(crate) fn decidir(&self, cambios: &[Cambio]) -> Hecho<Decision> {
        let motivo = self.impedimento(cambios)?;
        Ok(Decision {
            como: if motivo.is_none() {
                Como::Confirmado
            } else {
                Como::SinConfirmar
            },
            motivo,
            ganchos: if motivo.is_none() {
                self.ganchos()
            } else {
                Vec::new()
            },
        })
    }

    /// Por qué no se puede confirmar en este repositorio, haya lo que haya en la carpeta.
    fn del_repositorio(&self) -> Hecho<Option<&'static str>> {
        let Some(repo) = &self.carpeta.repo else {
            return Ok(Some("sin_git"));
        };
        if repo.cabeza.is_none() {
            return Ok(Some("sin_commits"));
        }
        if repo.rama.is_none() {
            return Ok(Some("rama_suelta"));
        }
        if A_MEDIAS.iter().any(|m| repo.dir.join(m).exists()) {
            return Ok(Some("a_medias"));
        }
        if self.firma() {
            return Ok(Some("firma"));
        }
        if self.nombre().is_none() {
            return Ok(Some("sin_nombre"));
        }
        // Un programa que cambia los archivos al guardarlos: el del repositorio correría al confirmar, y sin el de la
        // persona se confirmarían como no son. Los submódulos y lo prestado tampoco se confirman bien.
        let filtros = !self.carpeta.filtros(self.git)?.is_empty();
        Ok((filtros || self.carpeta.que_se_pueda_copiar(self.git).is_err()).then_some("filtros"))
    }

    fn impedimento(&self, cambios: &[Cambio]) -> Hecho<Option<&'static str>> {
        let motivo = self.del_repositorio()?;
        let (None, Some(repo)) = (motivo, &self.carpeta.repo) else {
            return Ok(motivo);
        };
        if !self.estado(repo)?.is_empty() {
            return Ok(Some("con_cambios"));
        }
        // Entraría entero en el commit un archivo suyo que aún no está en git, o uno que está y ella ha pedido a git que
        // no mire (`--assume-unchanged`, `--skip-worktree`), que suele tener sus claves.
        let lista = self
            .git
            .orden(["ls-files", "-v", "-z"])
            .leyendo(&repo.dir)
            .arbol(&self.carpeta.raiz)
            .bytes()?;
        let lista = rutas(&lista)?;
        let en_git: HashMap<&str, &str> = lista
            .iter()
            .filter_map(|l| l.split_once(' '))
            .map(|(marca, ruta)| (ruta, marca))
            .collect();
        let suyo = |c: &Cambio| match en_git.get(c.ruta.as_str()) {
            Some(marca) => *marca != "H",
            None => c.antes.is_some(),
        };
        Ok(cambios.iter().any(suyo).then_some("con_cambios"))
    }

    fn ocupado(&self) -> Fallo {
        Fallo::nuevo("git_ocupado").en(&self.carpeta.raiz)
    }

    /// Que no haya otro git a medio escribir en el repositorio de la persona. Se mira antes de tocar nada.
    pub(crate) fn que_este_libre(&self) -> Hecho<()> {
        match &self.carpeta.repo {
            Some(repo) if repo.dir.join("index.lock").exists() => Err(self.ocupado()),
            _ => Ok(()),
        }
    }

    fn firma(&self) -> bool {
        self.carpeta
            .ajuste(self.git, "--bool", "commit.gpgSign")
            .is_some_and(|v| v == "true")
    }

    fn nombre(&self) -> Option<(String, String)> {
        Some((
            self.carpeta.ajuste(self.git, "--no-type", "user.name")?,
            self.carpeta.ajuste(self.git, "--no-type", "user.email")?,
        ))
    }

    fn ganchos(&self) -> Vec<&'static str> {
        let Some(repo) = &self.carpeta.repo else {
            return Vec::new();
        };
        let carpeta = self
            .carpeta
            .ajuste(self.git, "--path", "core.hooksPath")
            .map_or_else(|| repo.comun.join("hooks"), |r| self.carpeta.raiz.join(r));
        GANCHOS
            .into_iter()
            .filter(|g| es_ejecutable(&carpeta.join(g)))
            .collect()
    }

    /// Escribe un commit con `cambios`, y solo esos, encima del último de la persona. Ninguna rama lo señala todavía.
    pub(crate) fn escribir_commit(&self, cambios: &[Cambio], mensaje: &str) -> Hecho<String> {
        let (repo, cabeza) = self.punto()?;
        let (nombre, correo) = self.nombre().ok_or_else(|| self.sin_confirmar())?;
        let indice = self.almacen.raiz.join("indices").join("confirmar");
        self.suyo(repo, ["read-tree", "--reset", "HEAD"])?
            .indice(&indice)
            .hacer()?;
        for orden in self.poner_en_el_indice(repo, cambios)? {
            orden.indice(&indice).hacer()?;
        }
        let arbol = self.suyo(repo, ["write-tree"])?.indice(&indice).texto()?;
        self.suyo(repo, ["commit-tree", "-p"])?
            .y(cabeza)
            .y("-m")
            .y(mensaje)
            .y(arbol)
            .var("GIT_AUTHOR_NAME", nombre.as_str())
            .var("GIT_AUTHOR_EMAIL", correo.as_str())
            .var("GIT_COMMITTER_NAME", nombre)
            .var("GIT_COMMITTER_EMAIL", correo)
            .texto()
    }

    /// Lleva la rama y el índice de la persona a `commit`, solo si siguen donde estaban: un commit suyo hecho entre medias
    /// no se pierde, ni lo de la tarea se queda preparado para el siguiente.
    ///
    /// Primero va el índice. Si se corta entre los dos, la tarea se ve preparada; al revés, el siguiente commit de la
    /// persona la desharía.
    pub(crate) fn mover_la_rama(&self, commit: &str, cambios: &[Cambio]) -> Hecho<()> {
        let (repo, cabeza) = self.punto()?;
        let rama = repo.rama.as_deref().ok_or_else(|| self.sin_confirmar())?;
        let en_uso = || Fallo::nuevo("carpeta_en_uso").en(&self.carpeta.raiz);
        let ahora = self
            .git
            .orden(["rev-parse", "--verify", "--quiet", "HEAD"])
            .leyendo(&repo.dir)
            .texto()?;
        if ahora != cabeza {
            return Err(en_uso());
        }
        let puesto = self.al_dia(repo, cambios);
        let movida = puesto.and_then(|()| {
            self.suyo(repo, ["update-ref", "-m", "Brida: llevar una tarea"])?
                .y(rama)
                .y(commit)
                .y(cabeza)
                .correr()
        });
        match movida {
            Ok(respuesta) if respuesta.codigo == 0 => Ok(()),
            otro => {
                let rutas = con_ceros(cambios.iter().map(|c| c.ruta.as_str()));
                // Si no se puede, vale más decir lo primero que falló.
                let _ = self
                    .suyo(repo, ["reset", "--quiet"])?
                    .y("--pathspec-from-file=-")
                    .y("--pathspec-file-nul")
                    .var("GIT_LITERAL_PATHSPECS", "1")
                    .entrada(rutas)
                    .correr();
                Err(otro.err().unwrap_or_else(en_uso))
            }
        }
    }

    fn punto(&self) -> Hecho<(&Repositorio, &str)> {
        let repo = self.carpeta.repo.as_ref();
        let repo = repo.ok_or_else(|| self.sin_confirmar())?;
        let cabeza = repo.cabeza.as_deref().ok_or_else(|| self.sin_confirmar())?;
        Ok((repo, cabeza))
    }

    fn sin_confirmar(&self) -> Fallo {
        Fallo::nuevo("no_se_pudo_confirmar").en(&self.carpeta.raiz)
    }

    /// Después de un corte, si aún se puede confirmar: que no haya nada a medias ni más cambios que los de la tarea.
    pub(crate) fn sigue_limpio(&self, cambios: &[Cambio]) -> Hecho<bool> {
        let (repo, _) = self.punto()?;
        if self.del_repositorio()?.is_some() {
            return Ok(false);
        }
        let estado = self.estado(repo)?;
        Ok(rutas(&estado)?.iter().all(|linea| {
            // ` M ruta`, o `M  ruta` si se cortó con el índice ya puesto. Con las dos letras, lo preparado no es lo que
            // hay en la carpeta: es de la persona.
            (linea.starts_with(' ') || linea.get(1..2) == Some(" "))
                && linea
                    .get(3..)
                    .is_some_and(|ruta| cambios.iter().any(|c| c.ruta == ruta))
        }))
    }

    /// Lo que la persona tiene cambiado de lo que ya está en git.
    fn estado(&self, repo: &Repositorio) -> Hecho<Vec<u8>> {
        let orden = self
            .git
            .orden(["status", "--porcelain=v1", "-z", "--no-renames"]);
        self.carpeta
            .con_lo_suyo(self.git, self.carpeta.sin_filtros(self.git, orden)?)
            .y("--untracked-files=no")
            .leyendo(&repo.dir)
            .arbol(&self.carpeta.raiz)
            .bytes()
    }

    /// Pone al día el índice de la persona, para que lo confirmado no le salga como cambiado.
    fn al_dia(&self, repo: &Repositorio, cambios: &[Cambio]) -> Hecho<()> {
        let mut turnos = TURNOS;
        while let Some(respuesta) = self
            .poner_en_el_indice(repo, cambios)?
            .into_iter()
            .map(Orden::correr)
            .find(|r| r.as_ref().map_or(true, |r| r.codigo != 0))
        {
            let respuesta = respuesta?;
            turnos -= 1;
            if !respuesta.errores.contains("index.lock") {
                return Err(respuesta.fallo("git update-index"));
            }
            if turnos == 0 {
                return Err(self.ocupado());
            }
            std::thread::sleep(Duration::from_millis(200));
        }
        Ok(())
    }

    fn suyo<const N: usize>(&self, repo: &Repositorio, argumentos: [&str; N]) -> Hecho<Orden<'_>> {
        let orden = self
            .carpeta
            .sin_filtros(self.git, self.git.orden(argumentos))?;
        Ok(self
            .carpeta
            .con_lo_suyo(self.git, orden)
            .repo(&repo.dir)
            .escribe(&repo.comun)
            .arbol(&self.carpeta.raiz))
    }

    /// Las dos órdenes que ponen los cambios en un índice. Lo que se quita va aparte y a la fuerza: si solo cambia de
    /// mayúsculas, el disco sigue contestando por el nombre viejo y git no lo quitaría.
    fn poner_en_el_indice(&self, repo: &Repositorio, cambios: &[Cambio]) -> Hecho<[Orden<'_>; 2]> {
        let rutas = |quitar: bool| {
            con_ceros(
                cambios
                    .iter()
                    .filter(|c| c.despues.is_none() == quitar)
                    .map(|c| c.ruta.as_str()),
            )
        };
        Ok([
            self.suyo(repo, ["update-index", "--force-remove", "-z", "--stdin"])?
                .entrada(rutas(true)),
            self.suyo(repo, ["update-index", "--add", "-z", "--stdin"])?
                .entrada(rutas(false)),
        ])
    }
}

fn es_ejecutable(ruta: &Path) -> bool {
    use std::os::unix::fs::PermissionsExt as _;
    std::fs::metadata(ruta).is_ok_and(|d| d.is_file() && d.permissions().mode() & 0o111 != 0)
}

/// Que nadie haya cambiado de rama ni haya confirmado desde que se decidió.
pub(crate) fn que_siga_igual(antes: &Carpeta, ahora: &Carpeta) -> Hecho<()> {
    if antes.punto() == ahora.punto() {
        Ok(())
    } else {
        Err(Fallo::nuevo("carpeta_en_uso").en(&ahora.raiz))
    }
}
