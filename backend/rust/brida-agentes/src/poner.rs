//! Poner archivos en la carpeta de la persona. Es lo único de todo esto que escribe en ella.
//!
//! Primero se mira si se puede con todo; después se escribe archivo a archivo, cada uno de una vez. Repetirlo tras un
//! corte acaba lo que faltaba, y nunca pisa un archivo que haya cambiado desde que se miró.

use std::collections::{HashMap, HashSet};
use std::fs;
use std::io;
use std::os::unix::ffi::OsStrExt as _;
use std::os::unix::fs::PermissionsExt as _;
use std::path::{Component, Path, PathBuf};

use serde_json::{Value, json};

use crate::almacen::Almacen;
use crate::cambios::{self, Cambio, ENLACE, Version};
use crate::disco::{self, Firma};
use crate::fallo::{EnDisco as _, Fallo, Hecho};
use crate::foto::{self, TOPE_ARCHIVOS, TOPE_BYTES};
use crate::git::{Git, con_ceros};

/// Por qué un archivo no se puede poner en la carpeta.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct Rechazo {
    pub(crate) ruta: String,
    pub(crate) motivo: &'static str,
}

impl Rechazo {
    pub(crate) fn json(&self) -> Value {
        json!({ "ruta": self.ruta, "motivo": self.motivo })
    }
}

/// El modo que se le da a una carpeta que está donde iba un archivo.
const CARPETA: &str = "carpeta";

/// Quien pone los archivos.
#[derive(Debug, Clone, Copy)]
pub(crate) struct Ponedor<'a> {
    pub(crate) git: &'a Git,
    pub(crate) almacen: &'a Almacen,
    pub(crate) carpeta: &'a Path,
    /// Si el disco de la carpeta se inventa los permisos.
    pub(crate) sin_permisos: bool,
}

/// Lo que hay ahora en una ruta.
#[derive(Debug)]
struct Actual {
    /// Como lo vería una foto. `None` si no hay nada.
    version: Option<Version>,
    firma: Option<Firma>,
}

/// Lo que dice mirar antes de poner nada.
#[derive(Debug, Default, PartialEq, Eq)]
pub(crate) struct Mirada {
    /// Lo que no se pone nunca.
    pub(crate) rechazados: Vec<Rechazo>,
    /// Lo que taparía algo de la persona que no estaba en la foto, como un archivo ignorado.
    pub(crate) taparia: Vec<String>,
}

impl Ponedor<'_> {
    /// Mira si `cambios`, que llevan a `arbol`, se pueden poner. No escribe.
    pub(crate) fn mirar(&self, cambios: &[Cambio], arbol: &str) -> Hecho<Mirada> {
        let mut mirada = Mirada::default();
        let nuevos: Vec<(&Cambio, &Version)> = cambios
            .iter()
            .filter_map(|c| Some((c, c.despues.as_ref()?)))
            .collect();
        self.que_no_pase(&nuevos)?;
        let quitados: HashSet<&str> = cambios
            .iter()
            .filter(|c| c.despues.is_none())
            .map(|c| c.ruta.as_str())
            .collect();
        let quitados_doblados: HashSet<String> = quitados.iter().map(|r| doblar(r)).collect();
        let repetidos = self.repetidos(&nuevos, arbol)?;
        // Un archivo bloqueado o una carpeta en la que no se puede escribir dejarían la tarea a medio llevar.
        let bloqueados = cambios
            .iter()
            .filter(|c| !disco::se_puede_cambiar(&self.carpeta.join(&c.ruta)));
        mirada.rechazados.extend(bloqueados.map(|c| Rechazo {
            ruta: c.ruta.clone(),
            motivo: "bloqueado",
        }));
        for (cambio, version) in nuevos {
            let ruta = cambio.ruta.as_str();
            if let Some(motivo) = self.motivo_de_rechazo(ruta, version, &repetidos)? {
                mirada.rechazados.push(Rechazo {
                    ruta: ruta.to_owned(),
                    motivo,
                });
                continue;
            }
            match self.camino(ruta, &quitados) {
                Camino::Libre => {}
                Camino::PorUnEnlace => mirada.rechazados.push(Rechazo {
                    ruta: ruta.to_owned(),
                    motivo: "por_un_enlace",
                }),
                Camino::Tapado => mirada.taparia.push(ruta.to_owned()),
            }
            let destino = self.carpeta.join(ruta);
            let Ok(datos) = fs::symlink_metadata(&destino) else {
                continue;
            };
            let tapa = if datos.is_dir() {
                !se_queda_vacia(&destino, ruta, &quitados)
            } else {
                cambio.antes.is_none()
                    && !quitados_doblados.contains(&doblar(ruta))
                    && !self
                        .actuales(&[ruta])?
                        .get(ruta)
                        .is_some_and(|a| self.iguales(a.version.as_ref(), Some(version)))
            };
            if tapa {
                mirada.taparia.push(ruta.to_owned());
            }
        }
        mirada.taparia.dedup();
        Ok(mirada)
    }

    fn que_no_pase(&self, nuevos: &[(&Cambio, &Version)]) -> Hecho<()> {
        let objetos = por_lineas(nuevos.iter().map(|(_, v)| v.objeto.as_str()));
        let respuesta = self
            .git
            .orden(["cat-file", "--batch-check=%(objectsize)"])
            .entrada(objetos)
            .leyendo(&self.almacen.guardados())
            .texto()?;
        let bytes = respuesta
            .lines()
            .filter_map(|l| l.parse::<u64>().ok())
            .fold(0, u64::saturating_add);
        if bytes > TOPE_BYTES || nuevos.len() > TOPE_ARCHIVOS {
            return Err(Fallo::nuevo("demasiado_grande")
                .en(self.carpeta)
                .con("archivos", nuevos.len())
                .con("bytes", bytes));
        }
        disco::que_quepa(self.carpeta, bytes, disco::MARGEN_AL_LLEVAR)
    }

    /// Los nombres que en un disco de Apple son el mismo archivo que otro de `arbol`.
    fn repetidos(&self, nuevos: &[(&Cambio, &Version)], arbol: &str) -> Hecho<HashSet<String>> {
        if nuevos.iter().all(|(c, _)| c.antes.is_some()) {
            return Ok(HashSet::new());
        }
        let todos = foto::nombres_de(self.git, self.almacen, arbol)?;
        let mut veces: HashMap<String, u32> = HashMap::new();
        for ruta in &todos {
            *veces.entry(doblar(ruta)).or_default() += 1;
        }
        Ok(veces
            .into_iter()
            .filter_map(|(ruta, n)| (n > 1).then_some(ruta))
            .collect())
    }

    fn motivo_de_rechazo(
        &self,
        ruta: &str,
        version: &Version,
        repetidos: &HashSet<String>,
    ) -> Hecho<Option<&'static str>> {
        let raro = Path::new(ruta)
            .components()
            .any(|c| !matches!(c, Component::Normal(_)));
        if raro || ruta.split('/').any(str::is_empty) {
            return Ok(Some("fuera"));
        }
        if ruta.split('/').any(es_git) {
            return Ok(Some("dentro_de_git"));
        }
        // Así se llaman los que Brida está poniendo.
        if ruta
            .split('/')
            .any(|p| p.starts_with(&self.almacen.provisional()))
        {
            return Ok(Some("reservado"));
        }
        if repetidos.contains(&doblar(ruta)) {
            return Ok(Some("mismo_nombre"));
        }
        if version.modo == ENLACE {
            let destino = cambios::contenido(self.git, self.almacen, &version.objeto)?;
            let destino = String::from_utf8_lossy(&destino);
            if sale(ruta, &destino) {
                return Ok(Some("enlace_fuera"));
            }
        } else if !matches!(version.modo.as_str(), "100644" | "100755") {
            return Ok(Some("no_es_archivo"));
        }
        Ok(None)
    }

    /// Si se puede llegar a `ruta` por carpetas de verdad.
    fn camino(&self, ruta: &str, quitados: &HashSet<&str>) -> Camino {
        let mut hasta = String::new();
        for parte in ruta
            .split('/')
            .rev()
            .skip(1)
            .collect::<Vec<_>>()
            .iter()
            .rev()
        {
            if !hasta.is_empty() {
                hasta.push('/');
            }
            hasta.push_str(parte);
            match fs::symlink_metadata(self.carpeta.join(&hasta)) {
                Ok(datos) if datos.is_dir() => {}
                // Aquí había un archivo que se quita, y en su sitio va una carpeta.
                Ok(_) if quitados.contains(hasta.as_str()) => return Camino::Libre,
                Ok(datos) if datos.is_symlink() => return Camino::PorUnEnlace,
                Ok(_) => return Camino::Tapado,
                Err(_) => return Camino::Libre,
            }
        }
        Camino::Libre
    }

    /// Si son el mismo archivo. En un disco que se inventa los permisos, el de ejecutar no cuenta.
    fn iguales(&self, una: Option<&Version>, otra: Option<&Version>) -> bool {
        let normal = |v: &Version| v.modo.starts_with("100");
        match (una, otra) {
            (Some(una), Some(otra)) => {
                una.objeto == otra.objeto
                    && (una.modo == otra.modo || self.sin_permisos && normal(una) && normal(otra))
            }
            (None, None) => true,
            _ => false,
        }
    }

    /// Los archivos que hay ahora, vistos como los vería una foto.
    fn actuales<'r>(&self, rutas: &[&'r str]) -> Hecho<HashMap<&'r str, Actual>> {
        let mut actuales: HashMap<&str, Actual> = HashMap::new();
        let mut normales = Vec::new();
        for &ruta in rutas {
            let destino = self.carpeta.join(ruta);
            // Se toma antes de leerlo: si alguien escribe mientras se lee, ya no será la misma.
            let firma = disco::firma(&destino);
            let version = |modo: &str, objeto| Version {
                modo: modo.to_owned(),
                objeto,
            };
            let version = match fs::symlink_metadata(&destino) {
                Ok(datos) if datos.is_symlink() => {
                    let hacia = fs::read_link(&destino).en_disco("al mirar", &destino)?;
                    Some(version(
                        ENLACE,
                        self.objeto_de(hacia.as_os_str().as_bytes())?,
                    ))
                }
                Ok(datos) if datos.is_file() => {
                    normales.push(ruta);
                    let ejecutable = datos.permissions().mode() & 0o100 != 0;
                    let modo = if ejecutable { "100755" } else { "100644" };
                    Some(version(modo, String::new()))
                }
                Ok(_) => Some(version(CARPETA, String::new())),
                Err(_) => None,
            };
            actuales.insert(ruta, Actual { version, firma });
        }
        // Git lee una ruta por línea, y se confunde con las que tienen saltos o empiezan por comillas (`Icon\r` es el
        // archivo con el que el Finder guarda el icono de una carpeta).
        let (sueltos, juntos): (Vec<&str>, Vec<&str>) = normales
            .into_iter()
            .partition(|r| r.contains(['\n', '\r']) || r.starts_with('"'));
        let respuesta = self
            .git
            .orden(["hash-object", "--no-filters", "--stdin-paths"])
            .leyendo(&self.almacen.guardados())
            .arbol(self.carpeta)
            .entrada(por_lineas(juntos.iter().copied()))
            .correr()?;
        let mut objetos: HashMap<&str, String> = HashMap::new();
        let mut de_uno_en_uno = sueltos;
        if respuesta.codigo == 0 {
            let salida = String::from_utf8_lossy(&respuesta.salida);
            objetos.extend(juntos.into_iter().zip(salida.lines().map(str::to_owned)));
        } else {
            // Alguno ha desaparecido o no se deja leer.
            de_uno_en_uno.extend(juntos);
        }
        for ruta in de_uno_en_uno {
            // Uno que no se puede leer no es igual que ninguno: se queda como está.
            if let Ok(bytes) = fs::read(self.carpeta.join(ruta)) {
                objetos.insert(ruta, self.objeto_de(&bytes)?);
            }
        }
        for (ruta, objeto) in objetos {
            if let Some(version) = actuales.get_mut(ruta).and_then(|a| a.version.as_mut()) {
                version.objeto = objeto;
            }
        }
        Ok(actuales)
    }

    fn objeto_de(&self, bytes: &[u8]) -> Hecho<String> {
        self.git
            .orden(["hash-object", "--stdin"])
            .leyendo(&self.almacen.guardados())
            .entrada(bytes.to_vec())
            .texto()
    }

    /// Si los archivos siguen como se han puesto.
    pub(crate) fn siguen(&self, cambios: &[Cambio]) -> Hecho<bool> {
        let puestos: Vec<&Cambio> = cambios.iter().filter(|c| c.despues.is_some()).collect();
        let rutas: Vec<&str> = puestos.iter().map(|c| c.ruta.as_str()).collect();
        let actuales = self.actuales(&rutas)?;
        Ok(puestos.iter().all(|c| {
            let actual = actuales.get(c.ruta.as_str());
            self.iguales(actual.and_then(|a| a.version.as_ref()), c.despues.as_ref())
        }))
    }

    /// Pone los cambios. Devuelve los archivos que se han dejado como están: los que ya no estaban como en la foto y los
    /// que no se dejan cambiar.
    pub(crate) fn poner(&self, cambios: &[Cambio], arbol: &str) -> Hecho<Vec<String>> {
        let salida = self.preparar(cambios, arbol)?;
        let mut saltados = Vec::new();
        for se_quita in [true, false] {
            let estos: Vec<(usize, &Cambio)> = cambios
                .iter()
                .enumerate()
                .filter(|(_, c)| c.despues.is_none() == se_quita)
                .collect();
            // Se miran otra vez justo antes: quitar uno puede dejar sitio a otro.
            let rutas: Vec<&str> = estos.iter().map(|(_, c)| c.ruta.as_str()).collect();
            let actuales = self.actuales(&rutas)?;
            for (n, cambio) in estos {
                let Some(actual) = actuales.get(cambio.ruta.as_str()) else {
                    continue;
                };
                let version = actual.version.as_ref();
                if self.iguales(version, cambio.despues.as_ref()) {
                    continue;
                }
                let carpeta_vacia = version.is_some_and(|v| v.modo == CARPETA);
                let como_en_la_foto = self.iguales(version, cambio.antes.as_ref())
                    || carpeta_vacia && cambio.antes.is_none();
                let nombres = self.nombres(n, &cambio.ruta);
                let puesto = if !como_en_la_foto
                    || self.camino(&cambio.ruta, &HashSet::new()) != Camino::Libre
                {
                    Ok(false)
                } else if se_quita {
                    nombres.quitar(self.carpeta, actual.firma)
                } else {
                    let habia = actual.firma.filter(|_| cambio.antes.is_some());
                    nombres.escribir(&salida.join(&cambio.ruta), habia)
                };
                match puesto {
                    Ok(true) => {}
                    Ok(false) => saltados.push(cambio.ruta.clone()),
                    // Si no se deja, se queda como estaba. Fallar aquí dejaría la copia sin poder ni descartarse.
                    Err(causa) if causa.kind() == io::ErrorKind::PermissionDenied => {
                        saltados.push(cambio.ruta.clone());
                    }
                    Err(causa) => return Err(causa).en_disco("al escribir", &nombres.destino),
                }
            }
        }
        disco::borrar(&salida)?;
        Ok(saltados)
    }

    /// Los dos nombres que usa el cambio `n` junto a su sitio. Siempre iguales, para encontrarlos si se cortó.
    fn nombres(&self, n: usize, ruta: &str) -> Nombres {
        let destino = self.carpeta.join(ruta);
        let nombre = format!("{}{n}", self.almacen.provisional());
        Nombres {
            apartado: destino.with_file_name(format!("{nombre}-suyo")),
            provisional: destino.with_file_name(nombre),
            destino,
        }
    }

    /// Recoge lo que se estaba poniendo si se cortó justo entonces.
    pub(crate) fn recoger(&self, cambios: &[Cambio]) {
        for (n, cambio) in cambios.iter().enumerate() {
            if !disco::sin_enlaces(self.carpeta, &cambio.ruta) {
                continue;
            }
            let nombres = self.nombres(n, &cambio.ruta);
            let _ = fs::remove_file(&nombres.provisional);
            let Nombres {
                destino, apartado, ..
            } = &nombres;
            if fs::symlink_metadata(apartado).is_err() {
                continue;
            }
            let nombre = apartado.strip_prefix(self.carpeta).unwrap_or(apartado);
            let nombre = nombre.to_string_lossy();
            let Ok(actuales) = self.actuales(&[&nombre, &cambio.ruta]) else {
                continue;
            };
            let version = |ruta: &str| actuales.get(ruta).and_then(|a| a.version.as_ref());
            let (suyo, puesto) = (version(&nombre), version(&cambio.ruta));
            let despues = cambio.despues.as_ref();
            let _ = if self.iguales(suyo, cambio.antes.as_ref()) || self.iguales(suyo, despues) {
                // Está en el almacén.
                fs::remove_file(apartado)
            } else if puesto.is_none() {
                // Es lo que la persona escribió en el último momento, que no se había comprobado: vuelve a su sitio.
                disco::mover_sin_pisar(apartado, destino)
            } else if self.iguales(puesto, despues) {
                disco::intercambiar(apartado, destino).and_then(|_| fs::remove_file(apartado))
            } else {
                // Ha escrito otra cosa después. Las dos son suyas.
                disco::mover_sin_pisar(apartado, &recuperado(destino))
            };
        }
    }

    /// Deja en una carpeta del almacén los archivos nuevos, con su modo.
    fn preparar(&self, cambios: &[Cambio], arbol: &str) -> Hecho<PathBuf> {
        let salida = self.almacen.salida();
        disco::borrar(&salida)?;
        fs::create_dir_all(&salida).en_disco("al preparar los archivos", &salida)?;
        let indice = self.almacen.raiz.join("indices").join("salida");
        let nuevas = cambios
            .iter()
            .filter(|c| c.despues.is_some())
            .map(|c| c.ruta.as_str());
        self.git
            .orden(["read-tree"])
            .y(arbol)
            .repo(&self.almacen.guardados())
            .indice(&indice)
            .hacer()?;
        self.git
            .orden(["checkout-index", "--quiet", "--force", "-z", "--stdin"])
            .leyendo(&self.almacen.guardados())
            .indice(&indice)
            .arbol(&salida)
            .escribe(&salida)
            .entrada(con_ceros(nuevas))
            .hacer()?;
        Ok(salida)
    }
}

/// Un archivo que se cambia, y los dos nombres que usa mientras tanto.
#[derive(Debug)]
struct Nombres {
    destino: PathBuf,
    /// El nuevo, a medio copiar. Siempre es de Brida.
    provisional: PathBuf,
    /// El que había, ya fuera de su sitio y sin comprobar. Puede ser algo que la persona acaba de guardar.
    apartado: PathBuf,
}

impl Nombres {
    /// Quita el archivo si sigue siendo el que se miró. Se aparta antes de borrarlo: así se comprueba el que había, y no
    /// uno que llegue entre medias.
    fn quitar(&self, raiz: &Path, habia: Option<Firma>) -> io::Result<bool> {
        disco::mover_sin_pisar(&self.destino, &self.apartado)?;
        if disco::firma(&self.apartado) != habia || fs::remove_file(&self.apartado).is_err() {
            return match disco::mover_sin_pisar(&self.apartado, &self.destino) {
                // Ha guardado otro en su sitio: vale lo último.
                Err(causa) if causa.kind() == io::ErrorKind::AlreadyExists => {
                    fs::remove_file(&self.apartado).map(|()| false)
                }
                otro => otro.map(|()| false),
            };
        }
        // Una carpeta que se queda vacía se va con su último archivo, como hace git.
        let mut padre = self.destino.parent();
        while let Some(carpeta) = padre.filter(|p| *p != raiz) {
            if fs::remove_dir(carpeta).is_err() {
                break;
            }
            padre = carpeta.parent();
        }
        Ok(true)
    }

    /// Pone `nuevo` en su sitio de una vez, si allí sigue lo que se miró; si no, `false` y no cambia nada.
    fn escribir(&self, nuevo: &Path, habia: Option<Firma>) -> io::Result<bool> {
        let (destino, provisional) = (&self.destino, &self.provisional);
        if let Some(padre) = destino.parent() {
            fs::create_dir_all(padre)?;
        }
        let puesto = match disco::clonar(nuevo, provisional) {
            // Uno que ya tuviera ese nombre no es de Brida.
            Err(causa) if causa.kind() == io::ErrorKind::AlreadyExists => return Ok(false),
            Err(causa) => Err(causa),
            Ok(()) => {
                conservar_permisos(destino, provisional);
                disco::asegurar(provisional).and_then(|()| {
                    if let Some(habia) = habia {
                        return self.cambiar(habia);
                    }
                    // Si hay una carpeta, solo deja su sitio si está vacía.
                    let _ = fs::remove_dir(destino);
                    disco::mover_sin_pisar(provisional, destino).map(|()| true)
                })
            }
        };
        let _ = fs::remove_file(provisional);
        match puesto {
            Err(causa)
                if matches!(
                    causa.kind(),
                    io::ErrorKind::AlreadyExists | io::ErrorKind::NotFound
                ) =>
            {
                Ok(false)
            }
            otro => otro,
        }
    }

    /// Pone el provisional donde hay otro archivo. Se intercambian y después se mira el que había: comprobarlo antes
    /// dejaría un momento en el que se perdería lo que la persona guardara.
    fn cambiar(&self, habia: Firma) -> io::Result<bool> {
        let (destino, apartado) = (&self.destino, &self.apartado);
        disco::mover_sin_pisar(&self.provisional, apartado)?;
        let mio = disco::firma(apartado);
        match disco::intercambiar(apartado, destino) {
            Ok(true) => {}
            // Un disco que no sabe intercambiarlos: entre mirarlo y ponerlo solo pasa una llamada.
            Ok(false) if disco::firma(destino) == Some(habia) => {
                return fs::rename(apartado, destino).map(|()| true);
            }
            otro => {
                fs::remove_file(apartado)?;
                return otro.map(|_| false);
            }
        }
        if disco::firma(apartado) == Some(habia) {
            disco::conservar_permisos_por_persona(apartado, destino);
            if fs::remove_file(apartado).is_ok() {
                return Ok(true);
            }
        }
        match disco::intercambiar(apartado, destino) {
            // Ha borrado el nuevo entre medias: el suyo vuelve igual.
            Err(causa) if causa.kind() == io::ErrorKind::NotFound => {
                disco::mover_sin_pisar(apartado, destino)?;
                return Ok(false);
            }
            otro => otro?,
        };
        if disco::firma(apartado) != mio {
            // Ha vuelto a guardar entre medias: vale lo último.
            disco::intercambiar(apartado, destino)?;
        }
        fs::remove_file(apartado)?;
        Ok(false)
    }
}

/// Un nombre libre y a la vista para una versión de la persona que ya no tiene sitio: `notas (recuperado).txt`.
fn recuperado(destino: &Path) -> PathBuf {
    let trozo = |t: Option<&std::ffi::OsStr>| t.unwrap_or_default().to_string_lossy().into_owned();
    let (nombre, terminacion) = (trozo(destino.file_stem()), trozo(destino.extension()));
    let punto = if terminacion.is_empty() { "" } else { "." };
    (1..1000)
        .map(|n| {
            let cual = if n == 1 {
                String::new()
            } else {
                format!(" {n}")
            };
            destino.with_file_name(format!("{nombre} (recuperado{cual}){punto}{terminacion}"))
        })
        .find(|r| fs::symlink_metadata(r).is_err())
        .unwrap_or_else(|| destino.to_path_buf())
}

/// Si, quitando lo que se quita, en esa carpeta no queda nada.
fn se_queda_vacia(carpeta: &Path, ruta: &str, quitados: &HashSet<&str>) -> bool {
    fs::read_dir(carpeta).is_ok_and(|mut entradas| {
        entradas.all(|e| {
            e.is_ok_and(|e| {
                let suya = format!("{ruta}/{}", e.file_name().to_string_lossy());
                quitados.contains(suya.as_str())
                    || (e.file_type().is_ok_and(|t| t.is_dir())
                        && se_queda_vacia(&e.path(), &suya, quitados))
            })
        })
    })
}

/// Una por línea, como las leen las órdenes de git que no admiten `-z`.
fn por_lineas<'t>(textos: impl Iterator<Item = &'t str>) -> Vec<u8> {
    let mut bytes = Vec::new();
    for texto in textos {
        bytes.extend_from_slice(texto.as_bytes());
        bytes.push(b'\n');
    }
    bytes
}

/// Git solo sabe si un archivo se ejecuta. Quién más puede leerlo se queda como estaba.
fn conservar_permisos(viejo: &Path, nuevo: &Path) {
    let (Ok(antes), Ok(ahora)) = (fs::symlink_metadata(viejo), fs::symlink_metadata(nuevo)) else {
        return;
    };
    if !antes.is_file() || !ahora.is_file() {
        return;
    }
    let lectura = antes.permissions().mode() & 0o666;
    let ejecutar = if ahora.permissions().mode() & 0o100 == 0 {
        0
    } else {
        // Lo puede ejecutar quien lo puede leer.
        (lectura & 0o444) >> 2
    };
    let _ = fs::set_permissions(nuevo, fs::Permissions::from_mode(lectura | ejecutar));
    disco::conservar_etiquetas(viejo, nuevo);
}

/// Cómo es el camino hasta un archivo.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Camino {
    Libre,
    PorUnEnlace,
    Tapado,
}

/// Un nombre como lo compara un disco de Apple, que no distingue mayúsculas ni formas de poner una tilde. Pasar antes por las
/// mayúsculas junta también las letras que solo coinciden ahí, como la «ſ» antigua con la «s».
#[must_use]
pub fn doblar(ruta: &str) -> String {
    use unicode_normalization::UnicodeNormalization as _;
    ruta.nfd().collect::<String>().to_uppercase().to_lowercase()
}

/// `.git` y todo lo que un disco puede entender como `.git`: otras mayúsculas, caracteres que no se ven, el nombre corto.
pub(crate) fn es_git(parte: &str) -> bool {
    let visible: String = parte
        .chars()
        .filter(|c| {
            !matches!(c, '\u{200c}'..='\u{200f}' | '\u{202a}'..='\u{202e}' | '\u{206a}'..='\u{206f}' | '\u{feff}')
        })
        .collect();
    let visible = visible.to_lowercase();
    let visible = visible
        .split([':', '\\'])
        .next()
        .unwrap_or("")
        .trim_end_matches([' ', '.']);
    visible == ".git" || visible == "git~1"
}

/// Si un enlace puesto en `ruta` lleva, o podría llevar, fuera de la carpeta.
///
/// Un `..` detrás de un nombre se rechaza siempre: si ese nombre es otro enlace, sube desde donde él lleve y no desde
/// donde parece.
pub(crate) fn sale(ruta: &str, destino: &str) -> bool {
    if destino.starts_with('/') || destino.is_empty() {
        return true;
    }
    let mut hondo = ruta.split('/').count() - 1;
    let mut bajando = false;
    for parte in destino.split('/') {
        match parte {
            "" | "." => {}
            ".." if bajando || hondo == 0 => return true,
            ".." => hondo -= 1,
            _ => bajando = true,
        }
    }
    false
}

/// Que la carpeta siga ahí y se pueda escribir, antes de empezar.
pub(crate) fn que_se_pueda_escribir(carpeta: &Path) -> Hecho<()> {
    if disco::se_puede_cambiar(&carpeta.join("x")) {
        Ok(())
    } else {
        Err(Fallo::nuevo("solo_lectura").en(carpeta))
    }
}

#[cfg(test)]
mod pruebas {
    use std::fs;
    use std::path::Path;

    use super::{Nombres, doblar, es_git, sale};
    use crate::almacen::nuevo_id;
    use crate::disco;

    /// Una carpeta de usar y tirar con un archivo de la persona y uno que se le quiere poner.
    fn con_carpeta(prueba: impl FnOnce(&Path, &Nombres, &Path)) {
        let raiz = std::env::temp_dir().join(format!("brida-poner-{}", nuevo_id()));
        fs::create_dir(&raiz).expect("carpeta");
        let nombres = Nombres {
            destino: raiz.join("a"),
            provisional: raiz.join("provisional"),
            apartado: raiz.join("apartado"),
        };
        let nuevo = raiz.join("nuevo");
        fs::write(&nombres.destino, "antes").expect("se escribe");
        fs::write(&nuevo, "de la tarea").expect("se escribe");
        prueba(&raiz, &nombres, &nuevo);
        assert!(!nombres.provisional.exists() && !nombres.apartado.exists());
        fs::remove_dir_all(&raiz).expect("se borra");
    }

    fn leer(ruta: &Path) -> String {
        fs::read_to_string(ruta).unwrap_or_default()
    }

    #[test]
    fn solo_cambia_el_archivo_que_se_miro() {
        con_carpeta(|_, nombres, nuevo| {
            let a = &nombres.destino;
            let firma = disco::firma(a);
            assert!(nombres.escribir(nuevo, firma).expect("se escribe"));
            assert_eq!(leer(a), "de la tarea");
            // La firma de antes ya no vale: es como si la persona hubiera guardado después de mirarlo.
            fs::write(a, "de la persona").expect("se escribe");
            assert!(!nombres.escribir(nuevo, firma).expect("se escribe"));
            assert_eq!(leer(a), "de la persona");
            fs::remove_file(a).expect("se borra");
            assert!(!nombres.escribir(nuevo, firma).expect("se escribe"));
            assert!(!a.exists(), "lo había borrado la persona");
        });
    }

    #[test]
    fn uno_nuevo_solo_ocupa_el_sitio_de_una_carpeta_vacia() {
        con_carpeta(|_, nombres, nuevo| {
            let a = &nombres.destino;
            assert!(!nombres.escribir(nuevo, None).expect("se escribe"));
            assert_eq!(leer(a), "antes");
            fs::remove_file(a).expect("se borra");
            fs::create_dir(a).expect("carpeta");
            assert!(nombres.escribir(nuevo, None).expect("se escribe"));
            assert_eq!(leer(a), "de la tarea");
        });
    }

    #[test]
    fn un_archivo_con_el_nombre_del_provisional_no_se_toca() {
        con_carpeta(|raiz, nombres, nuevo| {
            let fuera = raiz.join("fuera");
            fs::write(&fuera, "de fuera").expect("se escribe");
            std::os::unix::fs::symlink(&fuera, &nombres.provisional).expect("enlace");
            let firma = disco::firma(&nombres.destino);
            assert!(!nombres.escribir(nuevo, firma).expect("se escribe"));
            assert_eq!(leer(&nombres.destino), "antes");
            assert_eq!(leer(&fuera), "de fuera");
            fs::remove_file(&nombres.provisional).expect("sigue ahí");
        });
    }

    #[test]
    fn solo_quita_el_archivo_que_se_miro() {
        con_carpeta(|raiz, nombres, _| {
            let a = &nombres.destino;
            let firma = disco::firma(a);
            fs::write(a, "de la persona").expect("se escribe");
            assert!(!nombres.quitar(raiz, firma).expect("se mira"));
            assert_eq!(leer(a), "de la persona");
            assert!(nombres.quitar(raiz, disco::firma(a)).expect("se quita"));
            assert!(!a.exists());
        });
    }

    #[test]
    fn reconoce_git_disfrazado() {
        for nombre in [
            ".git",
            ".GIT",
            ".g\u{200c}it",
            ".git ",
            ".git.",
            "GIT~1",
            ".git::x",
        ] {
            assert!(es_git(nombre), "{nombre:?}");
        }
        for nombre in [".gitignore", ".github", "git", "x.git"] {
            assert!(!es_git(nombre), "{nombre:?}");
        }
    }

    #[test]
    fn sabe_adonde_lleva_un_enlace() {
        assert!(sale("a", "/etc/passwd"));
        assert!(sale("a", "../fuera"));
        assert!(sale("a/b", "../../fuera"));
        assert!(sale("a/b", "c/../../../x"));
        assert!(sale("a/b/c", "x/../../y"), "`x` puede ser otro enlace");
        assert!(!sale("a/b", "../c"));
        assert!(!sale("a", "b/c"));
    }

    #[test]
    fn dobla_como_el_disco() {
        assert_eq!(doblar("Año/README"), doblar("an\u{303}o/readme"));
    }
}
