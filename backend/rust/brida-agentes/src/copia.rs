//! Las copias: crearlas, guardarlas, volver atrás, descartarlas y recuperarlas.

use std::collections::HashSet;
use std::fs;
use std::os::unix::fs::MetadataExt as _;
use std::path::{Path, PathBuf};

use brida_nucleo::RutasBrida;
use serde_json::{Value, json};

use crate::almacen::{self, Almacen, Lugar, nuevo_id};
use crate::cambios;
use crate::carpeta::Carpeta;
use crate::disco::{self, MARGEN};
use crate::fallo::{EnDisco as _, Fallo, Hecho};
use crate::foto::{self, Camara, Desde, Foto};
use crate::git::Git;
use crate::ignorados;
use crate::llevar;
use crate::poner::doblar;
use crate::recinto;
use crate::registro::{Copia, Estado, Guardado, Motivo};

/// Lo que hace falta para todo: dónde guarda Brida sus cosas y un git que sirva.
#[derive(Debug)]
pub(crate) struct Taller {
    pub(crate) rutas: RutasBrida,
    pub(crate) git: Git,
}

/// Una copia abierta, con el cerrojo de su proyecto tomado.
#[derive(Debug)]
pub(crate) struct Abierta<'t> {
    pub(crate) taller: &'t Taller,
    pub(crate) almacen: Almacen,
    pub(crate) lugar: Lugar,
    pub(crate) indice: PathBuf,
    pub(crate) copia: Copia,
}

/// Lo que se hace con lo que se perdería al descartar.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Perdida {
    /// Se dice y no se descarta.
    Preguntar,
    /// La persona ya lo sabe.
    Aceptada,
}

pub(crate) fn ahora() -> i64 {
    jiff::Timestamp::now().as_second()
}

/// El nombre de la referencia de una copia en el almacén.
pub(crate) fn referencia(id: &str, que: &str) -> String {
    format!("copias/{id}/{que}")
}

impl Taller {
    pub(crate) fn nuevo(rutas: RutasBrida) -> Hecho<Self> {
        // Las claves de la persona se niegan por su ruta: tiene que ser la de verdad.
        let git = Git::buscar(&disco::de_verdad(Path::new(rutas.home())))?;
        Ok(Self { rutas, git })
    }

    /// Mira la carpeta y dice si se puede trabajar en copias suyas.
    pub(crate) fn carpeta(&self, ruta: &Path) -> Hecho<Carpeta> {
        let carpeta = Carpeta::mirar(&self.rutas, &self.git, ruta)?;
        carpeta.que_se_pueda_copiar(&self.git)?;
        if carpeta.repo.is_none() {
            foto::que_no_sea_enorme(&carpeta.raiz)?;
        }
        Ok(carpeta)
    }

    /// Crea una copia de `ruta` como está ahora.
    pub(crate) fn crear(&self, ruta: &Path, titulo: &str, copiar: &[String]) -> Hecho<Value> {
        self.crear_con(&nuevo_id(), ruta, titulo, copiar)
    }

    /// [`Self::crear`] con un identificador ya elegido: quien lo apuntó antes sabe después si llegó a existir.
    pub(crate) fn crear_con(
        &self,
        id: &str,
        ruta: &Path,
        titulo: &str,
        copiar: &[String],
    ) -> Hecho<Value> {
        let carpeta = self.carpeta(ruta)?;
        let mut almacen = Almacen::de(&self.rutas, &self.git, &carpeta)?;
        for nuevo in copiar {
            if !almacen.datos.copiar.contains(nuevo) {
                almacen.datos.copiar.push(nuevo.clone());
            }
        }
        if !copiar.is_empty() {
            almacen.recordar()?;
        }
        let inicio = referencia(id, "0");
        let (foto, commit) = self.fotografiar_carpeta(&almacen, &carpeta, &inicio)?;
        foto::que_no_se_junten(&self.git, &almacen, &carpeta.raiz, &commit)?;
        let indice = almacen.indice_carpeta();
        let origen = Camara {
            git: &self.git,
            almacen: &almacen,
            carpeta: &carpeta.raiz,
            indice: &indice,
        };
        let rama = carpeta
            .repo
            .as_ref()
            .and_then(|r| r.rama.as_deref()?.strip_prefix("refs/heads/"));
        self.estrenar(&almacen, &origen, id, &commit, |copia| {
            titulo.clone_into(&mut copia.titulo);
            copia.subcarpeta.clone_from(&carpeta.subcarpeta);
            copia.rama = rama.map(str::to_owned);
            for inicio in &mut copia.guardados {
                inicio.arbol.clone_from(&foto.arbol);
                inicio.con_repositorio.clone_from(&foto.con_repositorio);
                inicio.sin_guardar.clone_from(&foto.sin_guardar);
            }
        })
    }

    /// Hace la copia `id` con los archivos de `commit`, que ya tiene su referencia de inicio, y las dependencias que haya en
    /// `origen`. `completar` pone lo demás que se sabe de ella.
    pub(crate) fn estrenar(
        &self,
        almacen: &Almacen,
        origen: &Camara<'_>,
        id: &str,
        commit: &str,
        completar: impl FnOnce(&mut Copia),
    ) -> Hecho<Value> {
        disco::que_quepa(&almacen.raiz, self.pesa(almacen, commit)?, MARGEN)?;
        // Todo se hace aparte y se pone en su sitio al final: una copia existe entera o no existe.
        let provisional = almacen.raiz.join("copias").join(format!("nueva-{id}"));
        let hecha = self.poner(almacen, origen, &provisional, commit, &referencia(id, "0"));
        let puesto = match hecha {
            Ok(puesto) => puesto,
            Err(fallo) => {
                disco::borrar(&provisional)?;
                self.olvidar_referencias(almacen, id)?;
                return Err(fallo);
            }
        };
        let mut copia = Copia::nueva(
            id.to_owned(),
            String::new(),
            String::new(),
            Guardado {
                n: 0,
                base: commit.to_owned(),
                commit: commit.to_owned(),
                arbol: String::new(),
                cuando: ahora(),
                motivo: Motivo::Inicio,
                titulo: None,
                con_repositorio: Vec::new(),
                sin_guardar: Vec::new(),
            },
        );
        completar(&mut copia);
        copia.escribir(&provisional.join("copia.json"))?;
        let lugar = Lugar::en(&almacen.raiz, id);
        fs::rename(&provisional, &lugar.copia).en_disco("al crear la copia", &lugar.copia)?;
        let mut respuesta = descripcion(almacen, &lugar, &copia);
        respuesta["puesto"] = puesto.json();
        Ok(respuesta)
    }

    /// Guarda en el almacén la carpeta de la persona como está. Si es igual que su último commit, vale ese.
    pub(crate) fn fotografiar_carpeta(
        &self,
        almacen: &Almacen,
        carpeta: &Carpeta,
        nombre: &str,
    ) -> Hecho<(Foto, String)> {
        let indice = almacen.indice_carpeta();
        let camara = Camara {
            git: &self.git,
            almacen,
            carpeta: &carpeta.raiz,
            indice: &indice,
        };
        let cabeza = carpeta.cabeza();
        let foto = camara.foto(cabeza.map_or(Desde::Nada, Desde::Commit))?;
        if let Some(cabeza) = cabeza
            && foto::arbol_de(&self.git, almacen, cabeza)? == foto.arbol
        {
            foto::nombrar(&self.git, almacen, nombre, cabeza)?;
            return Ok((foto, cabeza.to_owned()));
        }
        let commit = foto::guardar(&self.git, almacen, &foto, cabeza, nombre)?;
        Ok((foto, commit))
    }

    /// Los bytes de los archivos de un commit.
    pub(crate) fn pesa(&self, almacen: &Almacen, commit: &str) -> Hecho<u64> {
        let lista = self
            .git
            .orden(["ls-tree", "-r", "-l", "-z", "--full-tree"])
            .y(commit)
            .leyendo(&almacen.guardados())
            .bytes()?;
        Ok(lista
            .split(|&b| b == 0)
            .filter_map(|l| {
                let datos = l.split(|&b| b == b'\t').next()?;
                std::str::from_utf8(datos)
                    .ok()?
                    .split_whitespace()
                    .nth(3)?
                    .parse::<u64>()
                    .ok()
            })
            .fold(0, u64::saturating_add))
    }

    /// Deja en `copia` la carpeta de trabajo de `commit`, con su `.git` propio, y lo ignorado que haga falta.
    fn poner(
        &self,
        almacen: &Almacen,
        origen: &Camara<'_>,
        copia: &Path,
        commit: &str,
        nombre: &str,
    ) -> Hecho<ignorados::Puesto> {
        let (arbol, casa) = (copia.join("arbol"), copia.join("casa"));
        for nueva in [&arbol, &casa] {
            fs::create_dir_all(nueva).en_disco("al crear la copia", nueva)?;
        }
        self.montar(almacen, &arbol, commit, nombre)?;
        let indice = copia.join("indice");
        fs::copy(arbol.join(".git/index"), &indice).en_disco("al crear la copia", &indice)?;
        ignorados::completar(origen, &arbol, &almacen.datos.copiar)
    }

    fn completar(
        &self,
        almacen: &Almacen,
        carpeta: &Carpeta,
        arbol: &Path,
    ) -> Hecho<ignorados::Puesto> {
        let camara = Camara {
            git: &self.git,
            almacen,
            carpeta: &carpeta.raiz,
            indice: &almacen.indice_carpeta(),
        };
        ignorados::completar(&camara, arbol, &almacen.datos.copiar)
    }

    /// Un repositorio propio en `arbol`, con el historial de la persona, y los archivos de `commit`.
    ///
    /// Los objetos se clonan: compartirlos obligaría a que el agente pudiera leer el almacén, y enlazarlos, a que
    /// pudiera escribir en los de la persona.
    pub(crate) fn montar(
        &self,
        almacen: &Almacen,
        arbol: &Path,
        commit: &str,
        nombre: &str,
    ) -> Hecho<()> {
        let git = &self.git;
        git.orden(["init", "--quiet", "--template="])
            .y(arbol.to_string_lossy())
            .var("GIT_DEFAULT_HASH", almacen.datos.formato.as_str())
            .var("GIT_DEFAULT_REF_FORMAT", "files")
            .escribe(arbol)
            .hacer()?;
        let suyo = arbol.join(".git");
        let objetos = suyo.join("objects");
        disco::borrar(&objetos)?;
        disco::clonar(&almacen.base().join("objects"), &objetos)
            .en_disco("al crear la copia", &objetos)?;
        let corte = almacen.base().join("shallow");
        if corte.is_file() {
            fs::copy(&corte, suyo.join("shallow")).en_disco("al crear la copia", &suyo)?;
        }
        git.orden(["fetch", "--quiet", "--no-tags", "--no-write-fetch-head"])
            .y("--no-auto-maintenance")
            .y("--update-shallow")
            .y(almacen.guardados().to_string_lossy())
            .y(format!("+refs/brida/{nombre}:refs/heads/tarea"))
            .repo(&suyo)
            .hacer()?;
        git.orden(["symbolic-ref", "HEAD", "refs/heads/tarea"])
            .repo(&suyo)
            .hacer()?;
        let info = suyo.join("info");
        fs::create_dir_all(&info).en_disco("al crear la copia", &info)?;
        // Solo mientras se ponen los archivos: han de quedar byte a byte como estaban.
        let atributos = info.join("attributes");
        fs::copy(almacen.guardados().join("info/attributes"), &atributos)
            .en_disco("al crear la copia", &atributos)?;
        git.orden(["read-tree", "-u", "--reset"])
            .y(commit)
            .repo(&suyo)
            .arbol(arbol)
            .escribe(arbol)
            .hacer()?;
        fs::remove_file(&atributos).en_disco("al crear la copia", &atributos)?;
        let excluidos = info.join("exclude");
        fs::copy(almacen.guardados().join("info/exclude"), &excluidos)
            .en_disco("al crear la copia", &excluidos)?;
        for (clave, valor) in [("user.name", "Tarea"), ("user.email", "tarea@localhost")] {
            git.orden(["config", clave, valor]).repo(&suyo).hacer()?;
        }
        Ok(())
    }

    /// Abre una copia para trabajar con ella. Si se cortó algo que estaba escribiendo en la carpeta, lo acaba.
    pub(crate) fn abrir(&self, id: &str) -> Hecho<Abierta<'_>> {
        let mut abierta = self.abrir_sin_acabar(id)?;
        llevar::acabar_pendiente(&mut abierta)?;
        Ok(abierta)
    }

    /// Para mirarla o guardarla, que no tocan la carpeta de la persona: no dependen de que se pueda escribir en ella.
    pub(crate) fn abrir_sin_acabar(&self, id: &str) -> Hecho<Abierta<'_>> {
        let lugar = almacen::lugar(&self.rutas, id)?;
        let almacen = Almacen::abrir(&lugar.proyecto)?;
        let copia = Copia::leer(&lugar.registro())?;
        Ok(Abierta {
            taller: self,
            almacen,
            indice: lugar.indice(),
            lugar,
            copia,
        })
    }

    /// Todas las copias, o las de una carpeta.
    pub(crate) fn listar(&self, carpeta: Option<&Path>) -> Hecho<Value> {
        let raices = match carpeta {
            Some(ruta) => {
                let carpeta = Carpeta::mirar(&self.rutas, &self.git, ruta)?;
                vec![Almacen::raiz_de(&self.rutas, &carpeta.raiz)]
            }
            None => almacen::carpetas(&almacen::proyectos(&self.rutas)),
        };
        let mut lista = Vec::new();
        for raiz in raices {
            if !raiz.join("proyecto.json").is_file() {
                continue;
            }
            let almacen = Almacen::abrir(&raiz)?;
            for lugar in almacen.copias() {
                let copia = Copia::leer(&lugar.registro())?;
                let mut una = descripcion(&almacen, &lugar, &copia);
                una["ocupa"] = json!(disco::ocupa(&lugar.copia));
                una["en_uso"] = json!(lugar.ocupar().is_err());
                lista.push(una);
            }
            lista.push(json!({
                "almacen": raiz.to_string_lossy(),
                "carpeta": almacen.datos.carpeta,
                "ocupa": disco::ocupa(&almacen.base()) + disco::ocupa(&almacen.guardados()),
            }));
        }
        let (almacenes, copias): (Vec<Value>, Vec<Value>) =
            lista.into_iter().partition(|v| v.get("almacen").is_some());
        Ok(json!({ "copias": copias, "almacenes": almacenes }))
    }

    /// Borra del todo las copias descartadas hace más de `dias` y lo que ya no usa nadie. De las que llevan ese tiempo en la
    /// carpeta de la persona quita sus archivos: quedan los guardados, y se puede seguir deshaciendo.
    pub(crate) fn limpiar(&self, dias: u32) -> Hecho<Value> {
        let limite = ahora() - i64::from(dias) * 86_400;
        let (mut borradas, mut retiradas) = (Vec::new(), Vec::new());
        for raiz in almacen::carpetas(&almacen::proyectos(&self.rutas)) {
            let almacen = Almacen::abrir(&raiz)?;
            let viejas: Vec<Lugar> = almacen
                .copias()
                .into_iter()
                .filter(|l| {
                    Copia::leer(&l.registro()).is_ok_and(|c| {
                        c.estado == Estado::Descartada && c.descartada.is_some_and(|d| d <= limite)
                    })
                })
                .collect();
            for lugar in &viejas {
                borradas.push(self.borrar_del_todo(&almacen, lugar)?);
            }
            if !viejas.is_empty() {
                self.git
                    .orden(["gc", "--quiet", "--prune=now"])
                    .repo(&almacen.guardados())
                    .hacer()?;
            }
            let quedan = almacen.copias();
            // Cada copia que se abre toma el almacén para ella.
            drop(almacen);
            retiradas.extend(
                quedan
                    .iter()
                    .filter_map(|l| self.retirar_llevada(l, limite)),
            );
            self.retirar_si_vacio(&raiz)?;
        }
        Ok(json!({ "borradas": borradas, "retiradas": retiradas }))
    }

    /// Quita los archivos de una copia que se llevó antes de `limite`. Si tiene algo que no está guardado, o alguien la usa,
    /// se queda como está: eso lo decide la persona.
    fn retirar_llevada(&self, lugar: &Lugar, limite: i64) -> Option<String> {
        let copia = Copia::leer(&lugar.registro()).ok()?;
        let ultima = copia.llevadas.last().filter(|l| !l.deshecha)?;
        if copia.estado != Estado::Activa || ultima.cuando > limite {
            return None;
        }
        let hecho = self
            .abrir_sin_acabar(&copia.id)
            .and_then(|mut abierta| abierta.descartar(Perdida::Preguntar))
            .ok()?;
        (hecho["resultado"] == "descartada").then_some(copia.id)
    }

    /// Un proyecto sin copias no guarda nada de nadie.
    fn retirar_si_vacio(&self, raiz: &Path) -> Hecho<()> {
        let todos = almacen::proyectos(&self.rutas);
        // El mismo turno que se toma para crear uno: nadie puede estar estrenando este.
        let _turno = brida_nucleo::Cerrojo::tomar(&todos.join("cerrojo"))?;
        let Ok(_suyo) = brida_nucleo::Cerrojo::intentar(&raiz.join("cerrojo")) else {
            return Ok(());
        };
        if !almacen::carpetas(&raiz.join("copias")).is_empty() {
            return Ok(());
        }
        let fuera = todos.join(format!("nuevo-{}", nuevo_id()));
        fs::rename(raiz, &fuera).en_disco("al limpiar", raiz)?;
        disco::borrar(&fuera)
    }

    /// Borra una copia y sus guardados. Devuelve su identificador.
    fn borrar_del_todo(&self, almacen: &Almacen, lugar: &Lugar) -> Hecho<String> {
        let _ocupada = lugar.ocupar()?;
        let id = lugar
            .copia
            .file_name()
            .map_or_else(String::new, |n| n.to_string_lossy().into_owned());
        self.olvidar_referencias(almacen, &id)?;
        let fuera = almacen.raiz.join("copias").join(format!("nueva-{id}"));
        fs::rename(&lugar.copia, &fuera).en_disco("al borrar la copia", &lugar.copia)?;
        disco::borrar(&fuera)?;
        Ok(id)
    }

    fn olvidar_referencias(&self, almacen: &Almacen, id: &str) -> Hecho<()> {
        let guardados = almacen.guardados();
        let suyas = self
            .git
            .orden(["for-each-ref", "--format=delete %(refname)"])
            .y(format!("refs/brida/copias/{id}/"))
            .leyendo(&guardados)
            .bytes()?;
        self.git
            .orden(["update-ref", "--stdin"])
            .entrada(suyas)
            .repo(&guardados)
            .hacer()
    }
}

impl Abierta<'_> {
    pub(crate) fn camara(&self) -> Camara<'_> {
        Camara {
            git: &self.taller.git,
            almacen: &self.almacen,
            carpeta: &self.lugar.arbol,
            indice: &self.indice,
        }
    }

    /// La carpeta de la persona, con el almacén al día de lo que haya confirmado.
    pub(crate) fn carpeta(&self) -> Hecho<Carpeta> {
        let ruta = PathBuf::from(&self.almacen.datos.carpeta);
        let carpeta = Carpeta::mirar(&self.taller.rutas, &self.taller.git, &ruta)?;
        if carpeta.raiz != ruta {
            return Err(Fallo::nuevo("carpeta_cambiada").en(&ruta));
        }
        self.almacen.al_dia(&self.taller.git, &carpeta)?;
        Ok(carpeta)
    }

    pub(crate) fn activa(&self) -> Hecho<()> {
        if self.copia.estado == Estado::Activa {
            Ok(())
        } else {
            Err(Fallo::nuevo("descartada").con("id", self.copia.id.as_str()))
        }
    }

    pub(crate) fn recordar(&self) -> Hecho<()> {
        self.copia.escribir(&self.lugar.registro())
    }

    pub(crate) fn json(&self) -> Value {
        descripcion(&self.almacen, &self.lugar, &self.copia)
    }

    /// Que la carpeta de la copia sea una carpeta, y cuál. Si el agente la cambiara por un enlace, se guardaría lo que hay
    /// en otra parte del Mac.
    fn en_su_sitio(&self) -> Hecho<(u64, u64)> {
        fs::symlink_metadata(&self.lugar.arbol)
            .ok()
            .filter(fs::Metadata::is_dir)
            .map(|d| (d.dev(), d.ino()))
            .ok_or_else(|| Fallo::nuevo("copia_cambiada").en(&self.lugar.arbol))
    }

    /// Lo que hay ahora en la copia.
    pub(crate) fn foto(&self) -> Hecho<Foto> {
        let cual = self.en_su_sitio()?;
        let inicio = self.copia.guardados.first();
        let inicio = inicio
            .ok_or_else(|| Fallo::nuevo("registro_danado").con("id", self.copia.id.as_str()))?;
        let mirar = || self.camara().foto(Desde::Inicio(&inicio.commit));
        let foto = match mirar() {
            // La copia es de Brida: lo que el agente ha cerrado se abre, y se guarda entero.
            Err(fallo) if fallo.codigo() == "no_se_puede_leer" => {
                recinto::dejar_leer(Path::new(self.taller.rutas.home()), &self.lugar.arbol);
                mirar()
            }
            otra => otra,
        };
        // Lo que se ha mirado no vale si por medio ha sido otra.
        if self.en_su_sitio()? == cual {
            foto
        } else {
            Err(Fallo::nuevo("copia_cambiada").en(&self.lugar.arbol))
        }
    }

    /// Guarda lo que hay. Si no ha cambiado nada desde el último, no hace otro.
    pub(crate) fn guardar(&mut self, motivo: Motivo, titulo: Option<&str>) -> Hecho<bool> {
        self.activa()?;
        let foto = self.foto()?;
        self.apuntar_si_cambia(foto, motivo, titulo)
    }

    fn apuntar_si_cambia(
        &mut self,
        foto: Foto,
        motivo: Motivo,
        titulo: Option<&str>,
    ) -> Hecho<bool> {
        let cambia = foto.arbol != self.copia.ultimo()?.arbol;
        if cambia {
            self.apuntar(foto, motivo, titulo)?;
        }
        Ok(cambia)
    }

    /// Guarda también lo ignorado que `a` taparía: aún no está en ningún guardado, y se perdería al pasar a él.
    pub(crate) fn guardar_lo_que_taparia(&mut self, a: &str, motivo: Motivo) -> Hecho<()> {
        let ultimo = self.copia.ultimo()?.clone();
        let cambios = cambios::entre(&self.taller.git, &self.almacen, &ultimo.arbol, a)?;
        let (nuevos, sabidos): (Vec<_>, Vec<_>) =
            cambios.into_iter().partition(|c| c.antes.is_none());
        // Uno que solo cambia de mayúsculas ya está guardado con el otro nombre.
        let sabidos: HashSet<String> = sabidos.iter().map(|c| doblar(&c.ruta)).collect();
        let mut tapados: Vec<String> = nuevos
            .iter()
            .filter(|c| !sabidos.contains(&doblar(&c.ruta)))
            .flat_map(|c| foto::ocupantes(&self.lugar.arbol, &c.ruta))
            .collect();
        if tapados.is_empty() {
            return Ok(());
        }
        tapados.sort();
        tapados.dedup();
        foto::que_no_pase(&self.lugar.arbol, tapados.iter())?;
        let foto = Foto {
            con_repositorio: ultimo.con_repositorio,
            ..Foto::de(self.camara().anadir(&tapados)?)
        };
        self.apuntar_si_cambia(foto, motivo, None).map(drop)
    }

    /// Apunta una foto ya hecha como el guardado siguiente.
    pub(crate) fn apuntar(
        &mut self,
        foto: Foto,
        motivo: Motivo,
        titulo: Option<&str>,
    ) -> Hecho<()> {
        let ultimo = self.copia.ultimo()?;
        let n = ultimo.n + 1;
        let commit = foto::guardar(
            &self.taller.git,
            &self.almacen,
            &foto,
            Some(&ultimo.commit),
            &referencia(&self.copia.id, &n.to_string()),
        )?;
        self.copia.guardados.push(Guardado {
            n,
            commit,
            arbol: foto.arbol,
            cuando: ahora(),
            motivo,
            base: self.copia.base.clone(),
            titulo: titulo.map(str::to_owned),
            con_repositorio: foto.con_repositorio,
            sin_guardar: foto.sin_guardar,
        });
        self.recordar()
    }

    /// Deja la copia como en el guardado `n`. Antes guarda lo que hay, y volver es otro guardado: nada se pierde.
    pub(crate) fn volver(&mut self, n: u32) -> Hecho<()> {
        let _ocupada = self.lugar.ocupar()?;
        self.activa()?;
        let destino = self.copia.guardado(n)?.clone();
        self.guardar(Motivo::AntesDeVolver, None)?;
        self.guardar_lo_que_taparia(&destino.arbol, Motivo::AntesDeVolver)?;
        let ahora = self.copia.ultimo()?.arbol.clone();
        if ahora == destino.arbol {
            return Ok(());
        }
        self.pasar(&ahora, &destino.arbol)?;
        // Si después de aquel guardado se le pasaron cambios de la carpeta, ya no los tiene: contarlos desde entonces
        // haría que, al llevar la copia, se deshicieran en la carpeta.
        if self
            .copia
            .guardados
            .iter()
            .any(|g| g.n > n && g.motivo == Motivo::Actualizar)
        {
            self.copia.base.clone_from(&destino.base);
        }
        self.copia.por_unir.clear();
        self.copia.de_la_carpeta.clear();
        let foto = Foto {
            con_repositorio: destino.con_repositorio,
            ..Foto::de(destino.arbol)
        };
        self.apuntar(foto, Motivo::Volver, destino.titulo.as_deref())
    }

    /// Cambia los archivos de la copia de una foto a otra. Lo ignorado no se toca.
    pub(crate) fn pasar(&self, de: &str, a: &str) -> Hecho<()> {
        self.en_su_sitio()?;
        self.taller
            .git
            .orden(["read-tree", "-m", "-u"])
            .y(de)
            .y(a)
            .repo(&self.almacen.guardados())
            .arbol(&self.lugar.arbol)
            .escribe(&self.lugar.arbol)
            .indice(&self.indice)
            .hacer()
    }

    /// Guarda y borra la copia. Los guardados quedan. Si algo no se puede guardar, primero pregunta.
    pub(crate) fn descartar(&mut self, perdida: Perdida) -> Hecho<Value> {
        let _ocupada = self.lugar.ocupar()?;
        self.activa()?;
        let mut perdidas = Vec::new();
        // Si su carpeta ya no está, no hay nada que guardar: quedan los guardados.
        if self.en_su_sitio().is_ok() || perdida == Perdida::Preguntar {
            let foto = self.foto()?;
            perdidas.clone_from(&foto.sin_guardar);
            self.apuntar_si_cambia(foto, Motivo::AntesDeDescartar, None)?;
        }
        if perdida == Perdida::Preguntar {
            perdidas.extend(self.sin_foto()?);
            if !perdidas.is_empty() {
                return Ok(json!({ "resultado": "pregunta", "se_perderia": perdidas }));
            }
        }
        // El registro manda: si se corta aquí, la próxima orden acaba de borrar.
        self.copia.estado = Estado::Descartada;
        self.copia.descartada = Some(ahora());
        self.recordar()?;
        let fuera = self.lugar.copia.join("arbol.fuera");
        if fs::symlink_metadata(&self.lugar.arbol).is_ok() {
            fs::rename(&self.lugar.arbol, &fuera).en_disco("al descartar", &self.lugar.arbol)?;
        }
        // La rehace quien abre el programa.
        disco::borrar(&self.lugar.copia.join("herramientas"))?;
        disco::borrar(&fuera)?;
        Ok(json!({ "resultado": "descartada", "copia": self.json() }))
    }

    /// Lo que se perdería si se descartara ahora. No espera a que quede libre: vale con su programa abierto.
    pub(crate) fn se_perderia(&self) -> Hecho<Vec<String>> {
        self.activa()?;
        let mut perdidas = self.foto()?.sin_guardar;
        perdidas.extend(self.sin_foto()?);
        Ok(perdidas)
    }

    /// Lo que no entra en un guardado y no está en ningún otro sitio.
    fn sin_foto(&self) -> Hecho<Vec<String>> {
        let carpeta = PathBuf::from(&self.almacen.datos.carpeta);
        let mut perdidas = ignorados::se_perderia(&self.camara(), &carpeta)?;
        // De un repositorio de dentro se guardan los archivos, no lo que se haya confirmado en él.
        perdidas.extend(
            foto::repositorios_dentro(&self.lugar.arbol)
                .into_iter()
                .map(|r| format!("{r}/.git"))
                .filter(|r| ignorados::con_historial(&self.lugar.arbol.join(r))),
        );
        Ok(perdidas)
    }

    /// Vuelve a poner la carpeta de una copia descartada, como en su último guardado.
    pub(crate) fn recuperar(&mut self) -> Hecho<Value> {
        if self.copia.estado == Estado::Activa {
            return Ok(self.json());
        }
        let _ocupada = self.lugar.ocupar()?;
        let ultimo = self.copia.ultimo()?.clone();
        // Si su carpeta ya no está, o ya no es la misma, los guardados siguen valiendo: solo faltarán las dependencias.
        let carpeta = self.carpeta().ok();
        let taller = self.taller;
        disco::que_quepa(
            &self.almacen.raiz,
            taller.pesa(&self.almacen, &ultimo.commit)?,
            MARGEN,
        )?;
        let nuevo = self.lugar.copia.join("arbol.nuevo");
        disco::borrar(&nuevo)?;
        fs::create_dir_all(&nuevo).en_disco("al recuperar", &nuevo)?;
        taller.montar(
            &self.almacen,
            &nuevo,
            &ultimo.commit,
            &referencia(&self.copia.id, &ultimo.n.to_string()),
        )?;
        fs::copy(nuevo.join(".git/index"), &self.indice).en_disco("al recuperar", &self.indice)?;
        let puesto = match &carpeta {
            Some(carpeta) => taller.completar(&self.almacen, carpeta, &nuevo)?,
            None => ignorados::Puesto::default(),
        };
        disco::borrar(&self.lugar.arbol)?;
        fs::rename(&nuevo, &self.lugar.arbol).en_disco("al recuperar", &self.lugar.arbol)?;
        self.copia.estado = Estado::Activa;
        self.copia.descartada = None;
        self.copia.con_dependencias = Some(ahora());
        self.copia.heredadas = Some(Vec::new());
        self.recordar()?;
        let mut respuesta = self.json();
        respuesta["puesto"] = puesto.json();
        Ok(respuesta)
    }

    /// Borra una copia descartada y sus guardados, sin vuelta atrás.
    pub(crate) fn borrar(self) -> Hecho<Value> {
        if self.copia.estado == Estado::Activa {
            return Err(Fallo::nuevo("sin_descartar").con("id", self.copia.id.as_str()));
        }
        let id = self.taller.borrar_del_todo(&self.almacen, &self.lugar)?;
        Ok(json!({ "resultado": "borrada", "id": id }))
    }
}

/// Guarda una copia mientras se trabaja en ella. Dice si había algo nuevo que guardar.
///
/// Es para quien la tiene ocupada: la llama cuando el agente deja de cambiar archivos y cuando acaba.
///
/// # Errors
///
/// `no_hay_copia` y `descartada` si no se puede trabajar en ella, y los de guardar: `sin_sitio`,
/// `no_se_puede_leer` o `demasiado_grande`.
pub fn guardar_en_reposo(rutas: &RutasBrida, id: &str) -> Result<bool, Fallo> {
    Taller::nuevo(rutas.clone())?
        .abrir_sin_acabar(id)?
        .guardar(Motivo::Reposo, None)
}

/// Lo que se cuenta de una copia.
pub(crate) fn descripcion(almacen: &Almacen, lugar: &Lugar, copia: &Copia) -> Value {
    json!({
        "id": copia.id,
        "titulo": copia.titulo,
        "estado": copia.estado,
        "carpeta": almacen.datos.carpeta,
        "subcarpeta": copia.subcarpeta,
        "rama": copia.rama,
        "arbol": lugar.arbol.to_string_lossy(),
        "casa": lugar.casa.to_string_lossy(),
        "creada": copia.creada,
        "descartada": copia.descartada,
        "guardados": copia.guardados.iter().map(|g| json!({
            "n": g.n,
            "foto": g.arbol,
            "cuando": g.cuando,
            "motivo": g.motivo,
            "titulo": g.titulo,
            "con_repositorio": g.con_repositorio,
            "sin_guardar": g.sin_guardar,
        })).collect::<Vec<_>>(),
        "llevadas": copia.llevadas.iter().map(|l| json!({
            "cuando": l.cuando,
            "como": l.como,
            "commit": l.commit,
            "motivo": l.motivo,
            "saltados": l.saltados,
            "deshecha": l.deshecha,
        })).collect::<Vec<_>>(),
        "por_unir": copia.por_unir,
        "interrumpida": copia.interrumpida || copia.pendiente.is_some(),
    })
}
