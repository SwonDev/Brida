//! Enseñar los cambios: la lista de archivos y, de cada uno, sus líneas.
//!
//! Sirve igual para una copia y para lo que la persona tenga sin confirmar en su carpeta.

use std::collections::{HashMap, HashSet};
use std::fs;
use std::path::{Path, PathBuf};
use std::time::{Duration, SystemTime};

use serde_json::{Value, json};

use crate::almacen::{self, nuevo_id};
use crate::cambios::ENLACE;
use crate::carpeta::Carpeta;
use crate::copia::{Abierta, Taller};
use crate::disco;
use crate::fallo::{EnDisco as _, Fallo, Hecho};
use crate::foto;
use crate::git::{Git, Orden, campo, con_ceros};
use crate::poner;
use crate::riesgo::{self, Aviso};

/// Las líneas que se dan de un archivo si no se piden todas.
const TOPE_LINEAS: usize = 4_000;
/// Las líneas añadidas que se leen buscando qué avisar.
const TOPE_MIRAR: u64 = 400_000;
/// Lo que puede ocupar una respuesta con las líneas de todos los archivos: en líneas, en bytes y en bytes de uno solo.
/// Las de los que no quepan se piden aparte.
const TOPE_JUNTAS: usize = 40_000;
const TOPE_JUNTAS_BYTES: usize = 8 << 20;
const TOPE_JUNTAS_CADA: usize = 1 << 20;
/// Lo que puede ocupar una imagen para enseñarla.
const TOPE_VISTA: u64 = 64 << 20;
/// Las líneas iguales que se dan alrededor de las que cambian. Entre dos trozos se rellenan huecos de hasta dos: decir
/// que faltan ocuparía lo mismo que enseñarlas.
const ALREDEDOR: [&str; 2] = ["-U3", "--inter-hunk-context=2"];
/// El archivo entero: más líneas de las que puede tener uno.
const TODO_ALREDEDOR: [&str; 1] = ["-U100000000"];
/// Lo que guarda git de un repositorio de dentro: solo en qué punto de su historial está.
const REPOSITORIO: &str = "160000";

/// Desde dónde se cuentan los cambios de una copia.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Punto {
    /// Lo que falta por llevar.
    Base,
    Guardado(u32),
}

/// Cuánto se quiere ver de un archivo.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Cuanto {
    LoPrimero,
    /// Todo lo que cambia.
    Todo,
    /// También lo que sigue igual, de la primera línea a la última.
    Entero,
}

/// Qué se quiere ver de los cambios.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Que<'a> {
    /// Los archivos, sin sus líneas.
    Archivos,
    /// Los archivos, y las líneas de los que quepan.
    ConLineas,
    Uno(&'a str, Cuanto),
}

/// Dos fotos, y el repositorio en el que están.
#[derive(Debug)]
struct Pareja<'a> {
    git: &'a Git,
    repo: &'a Path,
    /// Donde están los objetos que no están en `repo`.
    objetos: Option<&'a Path>,
    vistas: PathBuf,
    antes: String,
    despues: String,
}

/// Un archivo que cambia.
#[derive(Debug, Clone, PartialEq, Eq)]
struct Archivo {
    ruta: String,
    antes: Option<String>,
    tipo: &'static str,
    clase: &'static str,
    /// Los objetos de antes y de ahora.
    objetos: (Option<String>, Option<String>),
    ejecutable: bool,
    /// Si es un archivo, un programa, un enlace o un repositorio, como lo escribe git.
    modo: String,
    /// Las cabeceras con las que sale en un parche: si pasa de archivo a enlace, se borra uno y se crea otro.
    secciones: usize,
    mas: u64,
    menos: u64,
    avisos: Vec<Aviso>,
}

impl Archivo {
    /// Cambia si cambia lo que tiene dentro cualquiera de las dos versiones, aunque las cuentas sean las mismas, o si pasa
    /// a ser un programa.
    fn huella(&self) -> String {
        let (antes, ahora) = &self.objetos;
        let objeto = |o: &Option<String>| o.as_deref().unwrap_or("-").to_owned();
        format!("{}:{}:{}", objeto(antes), objeto(ahora), self.modo)
    }

    fn json(&self) -> Value {
        json!({
            "huella": self.huella(),
            "ruta": self.ruta,
            "antes": self.antes,
            "tipo": self.tipo,
            "clase": self.clase,
            "mas": self.mas,
            "menos": self.menos,
            "avisos": self.avisos.iter().map(Aviso::json).collect::<Vec<_>>(),
        })
    }
}

impl Abierta<'_> {
    /// Los cambios de la copia desde `punto`.
    pub(crate) fn ver(&self, punto: Punto, que: Que<'_>) -> Hecho<Value> {
        let antes = match punto {
            Punto::Base => self.base()?,
            Punto::Guardado(n) => self.copia.guardado(n)?.commit.clone(),
        };
        let despues = match self.activa() {
            Ok(()) => self.foto()?.arbol,
            Err(_) => self.copia.ultimo()?.arbol.clone(),
        };
        let guardados = self.almacen.guardados();
        let pareja = Pareja {
            git: &self.taller.git,
            repo: &guardados,
            objetos: None,
            vistas: self.almacen.vistas(),
            antes,
            despues,
        };
        pareja.contar(que)
    }
}

impl Taller {
    /// Lo que la persona tiene sin confirmar en su carpeta. No escribe nada en ella ni en su repositorio.
    pub(crate) fn ver_carpeta(&self, ruta: &Path, que: Que<'_>) -> Hecho<Value> {
        let carpeta = Carpeta::mirar(&self.rutas, &self.git, ruta)?;
        let Some(repo) = &carpeta.repo else {
            return Ok(json!({
                "carpeta": carpeta.raiz.to_string_lossy(),
                "con_git": false,
                "archivos": [],
            }));
        };
        let miradas = almacen::raiz(&self.rutas).join("miradas");
        quitar_viejas(&miradas);
        let mesa = miradas.join(nuevo_id());
        let objetos = mesa.join("objetos");
        fs::create_dir_all(&objetos).en_disco("al mirar la carpeta", &objetos)?;
        let hecho = self
            .fotografiar_sin_tocar(&carpeta, &mesa, &objetos)
            .and_then(|foto| {
                let antes = match &repo.cabeza {
                    Some(cabeza) => cabeza.clone(),
                    // El árbol vacío: todo es nuevo.
                    None => self
                        .git
                        .orden(["hash-object", "-t", "tree", "--stdin"])
                        .entrada(Vec::new())
                        .leyendo(&repo.dir)
                        .texto()?,
                };
                let pareja = Pareja {
                    git: &self.git,
                    repo: &repo.dir,
                    objetos: Some(&objetos),
                    vistas: miradas.join("vistas"),
                    antes,
                    despues: foto.arbol,
                };
                let mut respuesta = pareja.contar(que)?;
                respuesta["carpeta"] = json!(carpeta.raiz.to_string_lossy());
                respuesta["con_git"] = json!(true);
                respuesta["repositorios_dentro"] = json!(foto.dentro);
                respuesta["sin_unir"] = json!(foto.sin_unir);
                Ok(respuesta)
            });
        disco::borrar(&mesa)?;
        hecho
    }

    /// Una foto de la carpeta con los ojos del git de la persona. Los objetos nuevos van a `objetos`, no a su `.git`.
    fn fotografiar_sin_tocar(&self, carpeta: &Carpeta, mesa: &Path, objetos: &Path) -> Hecho<Foto> {
        let Some(repo) = &carpeta.repo else {
            return Err(Fallo::nuevo("no_esta").en(&carpeta.raiz));
        };
        let indice = mesa.join("indice");
        let suyo = repo.dir.join("index");
        if suyo.exists() {
            fs::copy(&suyo, &indice).en_disco("al mirar la carpeta", &suyo)?;
        }
        // Se buscan antes: dentro ya solo se apagan.
        carpeta.filtros(&self.git)?;
        let orden = |argumentos: Vec<&str>| -> Hecho<Orden<'_>> {
            let sin_filtros = carpeta.sin_filtros(&self.git, self.git.orden([]))?;
            Ok(con_objetos(
                carpeta
                    .con_lo_suyo(&self.git, sin_filtros)
                    .mas(argumentos.into_iter().map(str::to_owned))
                    .leyendo(&repo.dir)
                    .arbol(&carpeta.raiz)
                    .indice(&indice),
                Some(objetos),
                &repo.comun,
            ))
        };
        // Al añadir los archivos se pierde cuáles estaban a medio unir. Puede haberlos que no salgan entre los cambios:
        // una imagen que choca se queda con la versión de la persona.
        let sin_unir = sin_unir(orden(vec!["ls-files", "-z", "--unmerged"])?)?;
        let sueltos = foto::listar(orden(vec![
            "ls-files",
            "-z",
            "--others",
            "--modified",
            "--exclude-standard",
        ])?)?;
        let (dentro, normales): (Vec<String>, Vec<String>) =
            sueltos.into_iter().partition(|r| r.ends_with('/'));
        foto::que_no_pase(&carpeta.raiz, normales.iter())?;
        let mut que = vec![".".to_owned()];
        que.extend(dentro.iter().map(|r| format!(":(exclude,literal){r}")));
        orden(vec![
            "add",
            "-A",
            "--pathspec-from-file=-",
            "--pathspec-file-nul",
        ])?
        .entrada(con_ceros(que.iter().map(String::as_str)))
        .hacer()?;
        Ok(Foto {
            arbol: orden(vec!["write-tree"])?.texto()?,
            dentro,
            sin_unir,
        })
    }
}

/// La carpeta de la persona en un momento.
#[derive(Debug)]
struct Foto {
    arbol: String,
    /// Los repositorios de dentro, que no entran en ella.
    dentro: Vec<String>,
    /// Los archivos que una unión a medias ha dejado sin resolver.
    sin_unir: Vec<String>,
}

/// Lee `ls-files --unmerged`: una línea por versión, con la ruta detrás del tabulador.
fn sin_unir(orden: Orden<'_>) -> Hecho<Vec<String>> {
    let mut lista: Vec<String> = foto::listar(orden)?
        .iter()
        .filter_map(|l| Some(l.split_once('\t')?.1.to_owned()))
        .collect();
    lista.sort();
    lista.dedup();
    Ok(lista)
}

/// Con dónde escribir y dónde buscar los objetos.
fn con_objetos<'g>(orden: Orden<'g>, objetos: Option<&Path>, comun: &Path) -> Orden<'g> {
    match objetos {
        None => orden,
        Some(objetos) => orden
            .var("GIT_OBJECT_DIRECTORY", objetos.to_string_lossy())
            .var(
                "GIT_ALTERNATE_OBJECT_DIRECTORIES",
                comun.join("objects").to_string_lossy(),
            )
            .escribe(objetos),
    }
}

impl Pareja<'_> {
    fn orden<const N: usize>(&self, argumentos: [&str; N]) -> Hecho<Orden<'_>> {
        let orden = self.git.orden(argumentos).leyendo(self.repo);
        let Some(objetos) = self.objetos else {
            return Ok(orden);
        };
        let comun = self
            .git
            .orden(["rev-parse", "--path-format=absolute", "--git-common-dir"])
            .leyendo(self.repo)
            .texto()?;
        Ok(con_objetos(orden, Some(objetos), Path::new(&comun)))
    }

    fn contar(&self, que: Que<'_>) -> Hecho<Value> {
        let mut archivos = self.archivos()?;
        let Que::Uno(ruta, cuanto) = que else {
            let sin_mirar = self.avisar(&mut archivos)?;
            let mut lista: Vec<Value> = archivos.iter().map(Archivo::json).collect();
            if que == Que::ConLineas && !sin_mirar {
                self.poner_lineas(&archivos, &mut lista)?;
            }
            return Ok(json!({
                "archivos": lista,
                "mas": archivos.iter().map(|a| a.mas).sum::<u64>(),
                "menos": archivos.iter().map(|a| a.menos).sum::<u64>(),
                "sin_mirar": sin_mirar,
                "foto": self.despues,
            }));
        };
        let elegido = archivos
            .iter()
            .find(|a| a.ruta == ruta)
            .ok_or_else(|| Fallo::nuevo("no_ha_cambiado").con("ruta", ruta))?;
        let mut respuesta = elegido.json();
        if elegido.clase == "binario" {
            let (antes, ahora) = &elegido.objetos;
            for (cual, objeto) in [("antes", antes), ("ahora", ahora)] {
                let (vista, tamano) = self.vista(objeto.as_deref(), ruta)?;
                respuesta[format!("{cual}_en")] = json!(vista);
                respuesta[format!("{cual}_tamano")] = json!(tamano);
            }
        } else {
            let (trozos, recortado) = self.trozos(elegido, cuanto)?;
            respuesta["trozos"] = json!(trozos);
            respuesta["recortado"] = json!(recortado);
        }
        Ok(respuesta)
    }

    fn archivos(&self) -> Hecho<Vec<Archivo>> {
        let salida = self
            .orden(["diff-tree", "-r", "-z", "-M", "--raw", "--numstat"])?
            .y("--full-index")
            .y("--no-ext-diff")
            .y("--no-textconv")
            .y(self.antes.as_str())
            .y(self.despues.as_str())
            .bytes()?;
        // También los campos vacíos, que en `--numstat` significan algo. Detrás del último cero no hay ninguno.
        let salida = salida.strip_suffix(b"\0").unwrap_or(&salida);
        let campos: Vec<String> = salida.split(|&b| b == 0).map(campo).collect::<Hecho<_>>()?;
        if campos == [""] {
            return Ok(Vec::new());
        }
        archivos_de(&campos).ok_or_else(|| Fallo::interno("git diff-tree", "respuesta desconocida"))
    }

    /// Lo que hay que mirar de cada archivo. Devuelve si había tanto que no se ha leído.
    fn avisar(&self, archivos: &mut [Archivo]) -> Hecho<bool> {
        for archivo in archivos.iter_mut() {
            let por_la_ruta = (archivo.tipo != "borrado")
                .then(|| riesgo::por_la_ruta(&archivo.ruta))
                .flatten();
            archivo.avisos.extend(por_la_ruta);
            if archivo.tipo != "borrado" {
                archivo.avisos.extend(riesgo::por_el_nombre(&archivo.ruta));
            }
            archivo.avisos.extend(self.del_paquete(archivo)?);
            let sin_leer = archivo.clase == "binario" && archivo.tipo != "borrado";
            if sin_leer && !riesgo::se_espera_binario(&archivo.ruta) {
                archivo.avisos.push(Aviso {
                    codigo: "sin_leer",
                    linea: None,
                });
            }
            if archivo.ejecutable {
                archivo.avisos.push(Aviso {
                    codigo: "ejecutable",
                    linea: None,
                });
            }
        }
        let demasiado = archivos.iter().map(|a| a.mas).sum::<u64>() > TOPE_MIRAR;
        if demasiado || archivos.is_empty() {
            return Ok(demasiado);
        }
        let salida = self
            .parche(&["-U0"])?
            .y(self.antes.as_str())
            .y(self.despues.as_str())
            .bytes()?;
        let texto = String::from_utf8_lossy(&salida);
        let secciones = por_archivo(&texto);
        // Los archivos salen en el mismo orden que en la lista. Si no cuadran, se dice que no se ha mirado: un aviso
        // puesto en otro archivo sería peor que ninguno.
        if secciones.len() != archivos.iter().map(|a| a.secciones).sum::<usize>() {
            return Ok(true);
        }
        let mut secciones = secciones.into_iter();
        for archivo in archivos.iter_mut() {
            // Cada sección se lee aparte: la cabecera de la segunda parecería una línea de la primera.
            let trozos = secciones
                .by_ref()
                .take(archivo.secciones)
                .flat_map(|s| leer(&s, usize::MAX).0);
            let nuevas: Vec<(u64, &str)> = trozos
                .flat_map(|t| t.lineas)
                .filter(|l| l.tipo == "mas")
                .filter_map(|l| Some((l.despues?, l.texto)))
                .collect();
            if archivo.clase == "enlace" {
                let destino = match &archivo.objetos.1 {
                    Some(objeto) => self
                        .orden(["cat-file", "blob"])?
                        .y(objeto.as_str())
                        .bytes()?,
                    None => continue,
                };
                if poner::sale(&archivo.ruta, &String::from_utf8_lossy(&destino)) {
                    archivo.avisos.push(Aviso {
                        codigo: "enlace_fuera",
                        linea: None,
                    });
                }
                continue;
            }
            archivo
                .avisos
                .extend(riesgo::por_las_lineas(nuevas.into_iter()));
        }
        Ok(false)
    }

    /// Pone en `lista` las líneas de los archivos que quepan. Con una sola foto, pasar de uno a otro no espera y todos
    /// son del mismo momento.
    fn poner_lineas(&self, archivos: &[Archivo], lista: &mut [Value]) -> Hecho<()> {
        if archivos.is_empty() {
            return Ok(());
        }
        let salida = self
            .parche(&ALREDEDOR)?
            .y(self.antes.as_str())
            .y(self.despues.as_str())
            .bytes()?;
        let texto = String::from_utf8_lossy(&salida);
        let secciones = por_archivo(&texto);
        if secciones.len() != archivos.iter().map(|a| a.secciones).sum::<usize>() {
            return Ok(());
        }
        let mut secciones = secciones.into_iter();
        let (mut lineas, mut bytes) = (0, 0);
        for (archivo, respuesta) in archivos.iter().zip(lista) {
            let suyas: Vec<Vec<&str>> = secciones.by_ref().take(archivo.secciones).collect();
            let largo = suyas.iter().map(Vec::len).sum::<usize>();
            let ocupa = suyas.iter().flatten().map(|l| l.len()).sum::<usize>();
            let cabe = largo <= TOPE_LINEAS
                && ocupa <= TOPE_JUNTAS_CADA
                && lineas + largo <= TOPE_JUNTAS
                && bytes + ocupa <= TOPE_JUNTAS_BYTES;
            if archivo.clase == "binario" || !cabe {
                continue;
            }
            lineas += largo;
            bytes += ocupa;
            let trozos: Vec<Value> = suyas
                .iter()
                .flat_map(|s| leer(s, usize::MAX).0)
                .map(|t| t.json())
                .collect();
            respuesta["trozos"] = json!(trozos);
            respuesta["recortado"] = json!(false);
        }
        Ok(())
    }

    /// Lo que corre solo al instalar un `package.json`. Se lee entero: una línea suelta puede esconderlo.
    fn del_paquete(&self, archivo: &Archivo) -> Hecho<Vec<Aviso>> {
        let (antes, ahora) = &archivo.objetos;
        let Some(ahora) = ahora.as_ref().filter(|_| riesgo::es_paquete(&archivo.ruta)) else {
            return Ok(Vec::new());
        };
        let leer = |objeto: &String| self.orden(["cat-file", "blob"])?.y(objeto.as_str()).bytes();
        // Con otro nombre no lo leía nadie: lo que traiga es nuevo.
        let era_paquete = riesgo::es_paquete(archivo.antes.as_ref().unwrap_or(&archivo.ruta));
        let antes = antes.as_ref().filter(|_| era_paquete);
        let antes = antes.map(leer).transpose()?;
        Ok(riesgo::al_instalar(antes.as_deref(), &leer(ahora)?))
    }

    fn parche(&self, alrededor: &[&str]) -> Hecho<Orden<'_>> {
        Ok(self
            .orden(["diff-tree", "-r", "-M", "-p", "--no-color", "--full-index"])?
            .y("--no-ext-diff")
            .y("--no-textconv")
            .mas(alrededor.iter().map(|&a| a.to_owned())))
    }

    /// Las líneas de un archivo, en trozos, y si faltan.
    fn trozos(&self, archivo: &Archivo, cuanto: Cuanto) -> Hecho<(Vec<Value>, bool)> {
        let alrededor = match cuanto {
            Cuanto::LoPrimero | Cuanto::Todo => &ALREDEDOR[..],
            Cuanto::Entero => &TODO_ALREDEDOR[..],
        };
        let mut orden = self
            .parche(alrededor)?
            .y(self.antes.as_str())
            .y(self.despues.as_str())
            .y("--");
        // Con las dos rutas, git sabe que es el mismo archivo con otro nombre.
        for ruta in archivo.antes.iter().chain([&archivo.ruta]) {
            orden = orden.y(format!(":(literal){ruta}"));
        }
        let salida = orden.bytes()?;
        let texto = String::from_utf8_lossy(&salida);
        let tope = match cuanto {
            Cuanto::LoPrimero => TOPE_LINEAS,
            Cuanto::Todo | Cuanto::Entero => usize::MAX,
        };
        let (mut trozos, mut recortado) = (Vec::new(), false);
        for seccion in por_archivo(&texto) {
            let (suyos, faltan) = leer(&seccion, tope);
            trozos.extend(suyos.iter().map(Trozo::json));
            recortado |= faltan;
        }
        Ok((trozos, recortado))
    }

    /// Deja una versión en un archivo suelto para enseñarla, y dice lo que ocupa. Sin archivo si es demasiado grande.
    fn vista(&self, objeto: Option<&str>, ruta: &str) -> Hecho<(Option<String>, Option<u64>)> {
        let Some(objeto) = objeto else {
            return Ok((None, None));
        };
        let tamano = self.orden(["cat-file", "-s"])?.y(objeto).texto()?;
        let tamano = tamano
            .parse::<u64>()
            .map_err(|_| Fallo::interno("git cat-file", "respuesta desconocida"))?;
        if tamano > TOPE_VISTA {
            return Ok((None, Some(tamano)));
        }
        // Solo la terminación, y solo si es de letras y cifras: el nombre lo ha elegido el agente.
        let terminacion = Path::new(ruta)
            .extension()
            .and_then(|e| e.to_str())
            .filter(|e| e.len() <= 8 && e.bytes().all(|b| b.is_ascii_alphanumeric()))
            .map_or(String::new(), |e| format!(".{}", e.to_lowercase()));
        let destino = self.vistas.join(format!("{objeto}{terminacion}"));
        if !destino.is_file() {
            let bytes = self.orden(["cat-file", "blob"])?.y(objeto).bytes()?;
            brida_nucleo::escribir_privado(&destino, &bytes)?;
        }
        Ok((Some(destino.to_string_lossy().into_owned()), Some(tamano)))
    }
}

/// Lee `--raw --numstat -z`: primero qué ha cambiado y después cuántas líneas.
fn archivos_de(campos: &[String]) -> Option<Vec<Archivo>> {
    let mut campos = campos.iter();
    let mut archivos = Vec::new();
    let mut lineas: HashMap<String, Option<(u64, u64)>> = HashMap::new();
    while let Some(campo) = campos.next() {
        if let Some(datos) = campo.strip_prefix(':') {
            let partes: Vec<&str> = datos.split(' ').collect();
            let [modo_antes, modo_despues, antes, despues, letra] = partes.as_slice() else {
                return None;
            };
            let primera = campos.next()?.clone();
            let (ruta, vieja) = if letra.starts_with('R') || letra.starts_with('C') {
                (campos.next()?.clone(), Some(primera))
            } else {
                (primera, None)
            };
            let hay = |modo: &str, objeto: &str| (modo != "000000").then(|| objeto.to_owned());
            archivos.push(Archivo {
                ruta,
                antes: vieja,
                tipo: match letra.chars().next()? {
                    'A' | 'C' => "nuevo",
                    'D' => "borrado",
                    'R' => "renombrado",
                    _ => "cambiado",
                },
                clase: if *modo_despues == ENLACE || (letra == &"D" && *modo_antes == ENLACE) {
                    "enlace"
                } else if *modo_despues == REPOSITORIO
                    || (letra == &"D" && *modo_antes == REPOSITORIO)
                {
                    "repositorio"
                } else {
                    "texto"
                },
                objetos: (hay(modo_antes, antes), hay(modo_despues, despues)),
                secciones: if letra.starts_with('T') { 2 } else { 1 },
                modo: (*modo_despues).to_owned(),
                ejecutable: *modo_despues == "100755" && *modo_antes != "100755",
                mas: 0,
                menos: 0,
                avisos: Vec::new(),
            });
            continue;
        }
        let mut partes = campo.splitn(3, '\t');
        let (mas, menos, ruta) = (partes.next()?, partes.next()?, partes.next()?);
        let ruta = if ruta.is_empty() {
            campos.next()?;
            campos.next()?.clone()
        } else {
            ruta.to_owned()
        };
        // Un guion es que no son líneas de texto.
        lineas.insert(ruta, mas.parse().ok().zip(menos.parse().ok()));
    }
    for archivo in &mut archivos {
        match lineas.get(&archivo.ruta) {
            Some(Some((mas, menos))) => {
                archivo.mas = *mas;
                archivo.menos = *menos;
            }
            Some(None) if archivo.clase == "texto" => archivo.clase = "binario",
            _ => {}
        }
    }
    Some(archivos)
}

/// Unas líneas seguidas que cambian, con las de alrededor.
#[derive(Debug, Clone, PartialEq, Eq)]
struct Trozo<'t> {
    /// Lo que git pone detrás de `@@`: la función en la que está.
    dentro_de: &'t str,
    lineas: Vec<Linea<'t>>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
struct Linea<'t> {
    tipo: &'static str,
    antes: Option<u64>,
    despues: Option<u64>,
    texto: &'t str,
    /// No acaba en salto de línea.
    sin_salto: bool,
}

impl Trozo<'_> {
    fn json(&self) -> Value {
        json!({
            "dentro_de": self.dentro_de,
            "lineas": self.lineas.iter().map(|l| {
                let mut linea = json!({
                    "tipo": l.tipo,
                    "antes": l.antes,
                    "despues": l.despues,
                    "texto": l.texto,
                });
                if l.sin_salto {
                    linea["sin_salto"] = json!(true);
                }
                linea
            }).collect::<Vec<_>>(),
        })
    }
}

/// Las líneas de cada archivo de un parche.
fn por_archivo(texto: &str) -> Vec<Vec<&str>> {
    let mut archivos: Vec<Vec<&str>> = Vec::new();
    // Dentro de un trozo, toda línea empieza por un signo: esto solo puede ser una cabecera.
    for linea in texto.split('\n') {
        if linea.starts_with("diff --git ") {
            archivos.push(Vec::new());
        }
        if let Some(ultimo) = archivos.last_mut() {
            ultimo.push(linea);
        }
    }
    archivos
}

/// Lee los trozos de un parche de un archivo, hasta `tope` líneas. Dice también si faltan.
fn leer<'t>(lineas: &[&'t str], tope: usize) -> (Vec<Trozo<'t>>, bool) {
    let mut trozos: Vec<Trozo<'t>> = Vec::new();
    let (mut antes, mut despues) = (0_u64, 0_u64);
    let mut leidas = 0;
    for &linea in lineas {
        if let Some((a, d, dentro_de)) = cabecera(linea) {
            (antes, despues) = (a, d);
            trozos.push(Trozo {
                dentro_de,
                lineas: Vec::new(),
            });
            continue;
        }
        let Some(trozo) = trozos.last_mut() else {
            continue;
        };
        if linea.starts_with('\\') {
            if let Some(ultima) = trozo.lineas.last_mut() {
                ultima.sin_salto = true;
            }
            continue;
        }
        if leidas == tope {
            return (trozos, true);
        }
        let Some(signo) = linea.chars().next() else {
            continue;
        };
        let (tipo, en_antes, en_despues) = match signo {
            '+' => ("mas", None, Some(despues)),
            '-' => ("menos", Some(antes), None),
            ' ' => ("igual", Some(antes), Some(despues)),
            _ => continue,
        };
        antes += u64::from(en_antes.is_some());
        despues += u64::from(en_despues.is_some());
        leidas += 1;
        trozo.lineas.push(Linea {
            tipo,
            antes: en_antes,
            despues: en_despues,
            texto: linea.get(1..).unwrap_or(""),
            sin_salto: false,
        });
    }
    (trozos, false)
}

/// `@@ -12,3 +14,5 @@ fn x()` da 12, 14 y `fn x()`.
fn cabecera(linea: &str) -> Option<(u64, u64, &str)> {
    let (numeros, dentro_de) = linea.strip_prefix("@@ -")?.split_once(" @@")?;
    let (antes, despues) = numeros.split_once(" +")?;
    let primera = |n: &str| n.split(',').next()?.parse::<u64>().ok();
    Some((primera(antes)?, primera(despues)?, dentro_de.trim_start()))
}

/// Quita lo que se dejó para enseñar hace más de un día, y la foto a medias de un proceso cortado. Si algo no se puede
/// quitar, ver los cambios no tiene por qué fallar: se intenta la próxima vez.
fn quitar_viejas(miradas: &Path) {
    let hace_un_dia = SystemTime::now() - Duration::from_hours(24);
    for carpeta in [miradas, &miradas.join("vistas")] {
        let Ok(entradas) = fs::read_dir(carpeta) else {
            continue;
        };
        for entrada in entradas.flatten().filter(|e| e.file_name() != "vistas") {
            let vieja = entrada
                .metadata()
                .and_then(|d| d.modified())
                .is_ok_and(|cuando| cuando < hace_un_dia);
            if vieja && fs::remove_file(entrada.path()).is_err() {
                let _ = disco::borrar(&entrada.path());
            }
        }
    }
}

/// Quita las versiones sueltas que se dejaron para enseñar.
pub(crate) fn recoger(taller: &Taller) -> Hecho<()> {
    disco::borrar(&almacen::raiz(&taller.rutas).join("miradas"))?;
    let vistas: HashSet<PathBuf> = almacen::carpetas(&almacen::proyectos(&taller.rutas))
        .into_iter()
        .map(|r| r.join("vistas"))
        .collect();
    vistas.iter().try_for_each(|v| disco::borrar(v))
}

#[cfg(test)]
mod pruebas {
    use super::{archivos_de, leer, por_archivo};

    #[test]
    fn numera_las_lineas_de_un_trozo() {
        let parche = "diff --git a/x b/x\n--- a/x\n+++ b/x\n@@ -2,3 +2,4 @@ fn a()\n uno\n-dos\n+DOS\n+y medio\n tres\n\\ No newline at end of file\n";
        let archivos = por_archivo(parche);
        assert_eq!(archivos.len(), 1);
        let (trozos, recortado) = leer(&archivos[0], 100);
        assert!(!recortado);
        assert_eq!(trozos[0].dentro_de, "fn a()");
        let vistas: Vec<_> = trozos[0]
            .lineas
            .iter()
            .map(|l| (l.tipo, l.antes, l.despues, l.texto, l.sin_salto))
            .collect();
        assert_eq!(
            vistas,
            [
                ("igual", Some(2), Some(2), "uno", false),
                ("menos", Some(3), None, "dos", false),
                ("mas", None, Some(3), "DOS", false),
                ("mas", None, Some(4), "y medio", false),
                ("igual", Some(4), Some(5), "tres", true),
            ]
        );
        assert!(leer(&archivos[0], 2).1, "faltan líneas");
    }

    #[test]
    fn lee_un_archivo_que_cambia_de_nombre() {
        let campos = [
            ":100644 100755 aa bb R090",
            "viejo",
            "nuevo",
            ":000000 100644 00 cc A",
            "foto.png",
            "3\t1\t",
            "viejo",
            "nuevo",
            "-\t-\tfoto.png",
        ]
        .map(str::to_owned);
        let archivos = archivos_de(&campos).expect("se entiende");
        assert_eq!(archivos[0].antes.as_deref(), Some("viejo"));
        assert_eq!((archivos[0].mas, archivos[0].menos), (3, 1));
        assert!(archivos[0].ejecutable);
        assert_eq!(archivos[1].clase, "binario");
        assert_eq!(archivos[1].tipo, "nuevo");
    }
}
