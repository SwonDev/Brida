//! Lo que git ignora en una carpeta: qué se vuelve a crear solo, qué se clona para no instalarlo otra vez y qué
//! echaría de menos la persona.

use std::fs;
use std::os::unix::fs::MetadataExt as _;
use std::path::Path;

use serde_json::{Value, json};

use crate::disco;
use crate::fallo::{EnDisco as _, Hecho};
use crate::foto::Camara;
use crate::git::rutas;

/// Carpetas que se vuelven a crear al instalar, compilar o probar.
const REGENERABLES: [&str; 34] = [
    ".build",
    ".cache",
    ".dart_tool",
    ".eggs",
    ".expo",
    ".gradle",
    ".mypy_cache",
    ".next",
    ".nox",
    ".nuxt",
    ".nyc_output",
    ".output",
    ".parcel-cache",
    ".pnpm-store",
    ".pytest_cache",
    ".ruff_cache",
    ".svelte-kit",
    ".swiftpm",
    ".terraform",
    ".tox",
    ".turbo",
    ".venv",
    ".vite",
    "__pycache__",
    "Carthage",
    "DerivedData",
    "Pods",
    "build",
    "coverage",
    "dist",
    "node_modules",
    "target",
    "vendor",
    "venv",
];
/// De esas, las que sirven igual en otra carpeta. Un entorno de Python o lo compilado guardan la ruta en la que nacieron.
const DEPENDENCIAS: [&str; 3] = ["node_modules", "Pods", "vendor"];
/// Y las que además valen para pasar unas pruebas: a un entorno de Python que se llama por su programa le da igual la ruta.
const ENTORNOS: [&str; 2] = [".venv", "venv"];
/// Archivos que nadie echa de menos.
const SIN_VALOR: [&str; 4] = [".DS_Store", "Thumbs.db", ".eslintcache", ".localized"];
const TERMINACIONES_SIN_VALOR: [&str; 4] = [".log", ".pyc", ".tsbuildinfo", ".tmp"];
/// Carpetas dentro de carpetas en las que se buscan dependencias.
const HONDO: u32 = 5;
/// Las que se enseñan como mucho.
const TOPE: usize = 200;

/// Si una carpeta con este nombre se vuelve a crear sola.
pub(crate) fn regenerable(nombre: &str) -> bool {
    REGENERABLES.contains(&nombre)
}

fn sin_valor(ruta: &str) -> bool {
    let ruta = ruta.trim_end_matches('/');
    let nombre = ruta.rsplit('/').next().unwrap_or(ruta);
    ruta.split('/').any(regenerable)
        || SIN_VALOR.contains(&nombre)
        || TERMINACIONES_SIN_VALOR.iter().any(|t| nombre.ends_with(t))
}

/// Lo que se ignora en la carpeta que mira `camara`. Una carpeta entera sale una vez, acabada en `/`.
pub(crate) fn listar(camara: &Camara<'_>) -> Hecho<Vec<String>> {
    let halladas = rutas(
        &camara
            .orden([
                "ls-files",
                "-z",
                "--others",
                "--ignored",
                "--exclude-standard",
            ])
            .y("--directory")
            .y("--no-empty-directory")
            .bytes()?,
    )?;
    let mut lista = Vec::new();
    for ruta in halladas {
        desplegar(camara.carpeta, ruta, HONDO, &mut lista);
    }
    Ok(lista)
}

/// Git da una sola carpeta si todo lo de dentro se ignora, y ahí puede haber dependencias junto a otra cosa: entonces
/// se da lo de dentro.
fn desplegar(raiz: &Path, ruta: String, hondo: u32, lista: &mut Vec<String>) {
    let limpia = ruta.trim_end_matches('/');
    let entera = !ruta.ends_with('/')
        || regenerable(limpia.rsplit('/').next().unwrap_or(limpia))
        || !guarda_regenerables(&raiz.join(limpia), hondo);
    if entera {
        lista.push(ruta);
        return;
    }
    let mut dentro: Vec<String> = fs::read_dir(raiz.join(limpia))
        .into_iter()
        .flatten()
        .flatten()
        .map(|e| {
            let barra = if e.file_type().is_ok_and(|t| t.is_dir()) {
                "/"
            } else {
                ""
            };
            format!("{limpia}/{}{barra}", e.file_name().to_string_lossy())
        })
        .collect();
    dentro.sort();
    for una in dentro {
        desplegar(raiz, una, hondo.saturating_sub(1), lista);
    }
}

fn guarda_regenerables(carpeta: &Path, hondo: u32) -> bool {
    hondo > 0
        && fs::read_dir(carpeta).is_ok_and(|mut entradas| {
            entradas.any(|e| {
                e.is_ok_and(|e| {
                    e.file_type().is_ok_and(|t| t.is_dir())
                        && (regenerable(&e.file_name().to_string_lossy())
                            || guarda_regenerables(&e.path(), hondo - 1))
                })
            })
        })
}

/// Lo que se puso en una copia recién hecha, y lo que no.
#[derive(Debug, Default)]
pub(crate) struct Puesto {
    /// Dependencias clonadas.
    dependencias: Vec<String>,
    /// Lo que la persona pidió copiar.
    copiados: Vec<String>,
    /// Lo que está en su carpeta y no en la copia: `(ruta, si el proyecto propone copiarlo)`.
    faltan: Vec<(String, Propuesto)>,
}

/// Si el proyecto lo nombra en su `.worktreeinclude`. Es una propuesta: decide la persona.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Propuesto {
    Si,
    No,
}

impl Puesto {
    pub(crate) fn json(&self) -> Value {
        json!({
            "dependencias": self.dependencias,
            "copiados": self.copiados,
            "faltan": self.faltan.iter().take(TOPE).map(|(ruta, propuesto)| json!({
                "ruta": ruta,
                "propuesto": *propuesto == Propuesto::Si,
            })).collect::<Vec<_>>(),
        })
    }
}

/// Clona en `arbol` las dependencias instaladas en la carpeta de la persona y lo que haya pedido copiar.
pub(crate) fn completar(camara: &Camara<'_>, arbol: &Path, copiar: &[String]) -> Hecho<Puesto> {
    clonar(camara, arbol, copiar, &DEPENDENCIAS)
}

/// Lo mismo desde la copia de una tarea, para pasar sus pruebas.
pub(crate) fn para_probar(camara: &Camara<'_>, arbol: &Path, copiar: &[String]) -> Hecho<()> {
    let todas = [DEPENDENCIAS.as_slice(), &ENTORNOS].concat();
    let puesto = clonar(camara, arbol, copiar, &todas)?;
    // Las cachés las rehacen solas, y con ellas se ejecutaría algo que nadie ha mirado.
    for dependencia in puesto.dependencias.iter().chain(&puesto.copiados) {
        for cache in CACHES {
            let suya = format!("{dependencia}/{cache}");
            if disco::sin_enlaces(arbol, &suya) {
                disco::borrar(&arbol.join(suya))?;
            }
        }
    }
    Ok(())
}

/// De las que valen para pasar unas pruebas, las que han cambiado desde `cuando`, en segundos desde 1970. `None` si son demasiadas
/// para mirarlas.
///
/// Git no las ve, y ahí está el programa que las pasa. Se mira cuándo cambió cada archivo según el disco, que nadie puede atrasar.
/// Lo que apuntan solos los gestores de paquetes y los programas de pruebas no cuenta.
pub(crate) fn dependencias_tocadas(
    camara: &Camara<'_>,
    copiar: &[String],
    cuando: i64,
) -> Hecho<Option<Vec<String>>> {
    let todas = [DEPENDENCIAS.as_slice(), &ENTORNOS].concat();
    let mut quedan = TOPE_ARCHIVOS;
    let mut tocadas = Vec::new();
    for ruta in listar(camara)? {
        let limpia = ruta.trim_end_matches('/');
        let nombre = limpia.rsplit('/').next().unwrap_or(limpia);
        let copiada = copiar.iter().any(|c| c.trim_end_matches('/') == limpia);
        let instalada = ruta.ends_with('/') && todas.contains(&nombre);
        if !copiada && !instalada {
            continue;
        }
        match suelta_o_carpeta(&camara.carpeta.join(limpia), cuando, &mut quedan) {
            Some(true) => tocadas.push(limpia.to_owned()),
            Some(false) => {}
            None => return Ok(None),
        }
    }
    Ok(Some(tocadas))
}

/// Los archivos que se miran como mucho en todas ellas.
const TOPE_ARCHIVOS: usize = 400_000;
fn suelta_o_carpeta(ruta: &Path, cuando: i64, quedan: &mut usize) -> Option<bool> {
    let datos = fs::symlink_metadata(ruta).ok()?;
    if datos.is_dir() {
        return cambio_desde(ruta, cuando, quedan);
    }
    Some(datos.ctime() > cuando)
}

/// Lo que se escribe solo dentro de unas dependencias, aunque nadie las cambie: cachés, que no llegan a la copia en la que se prueba, y
/// lo que apuntan los gestores de paquetes.
const CACHES: [&str; 5] = [".cache", ".tmp", ".vite", ".vite-temp", ".vitest"];
const APUNTES: [&str; 5] = [
    ".modules.yaml",
    ".package-lock.json",
    ".pnpm-workspace-state-v1.json",
    ".pnpm-workspace-state.json",
    ".yarn-state.yml",
];

/// Si ha cambiado algo de unas dependencias después de `cuando`. `None` si no se puede leer o se acaban los que se pueden mirar.
fn cambio_desde(raiz: &Path, cuando: i64, quedan: &mut usize) -> Option<bool> {
    let mut carpetas = vec![raiz.to_owned()];
    while let Some(carpeta) = carpetas.pop() {
        for entrada in fs::read_dir(&carpeta).ok()? {
            let entrada = entrada.ok()?;
            let suyo = entrada.file_name();
            let conocido = CACHES.iter().chain(&APUNTES).any(|s| suyo == *s);
            if conocido && carpeta == raiz {
                continue;
            }
            *quedan = quedan.checked_sub(1)?;
            let datos = entrada.metadata().ok()?;
            // Una carpeta cambia al quitarle algo o al ponerle otra cosa con el mismo nombre.
            if datos.ctime() > cuando {
                return Some(true);
            }
            if datos.is_dir() {
                carpetas.push(entrada.path());
            }
        }
    }
    Some(false)
}

fn clonar(
    camara: &Camara<'_>,
    arbol: &Path,
    copiar: &[String],
    dependencias: &[&str],
) -> Hecho<Puesto> {
    let mut puesto = Puesto::default();
    let ignorados = listar(camara)?;
    if ignorados.is_empty() {
        return Ok(puesto);
    }
    let propuestos = propuestos(camara)?;
    for ruta in ignorados {
        let limpia = ruta.trim_end_matches('/');
        let origen = camara.carpeta.join(limpia);
        let nombre = limpia.rsplit('/').next().unwrap_or(limpia);
        // Al recuperar una copia, sus carpetas son como las dejó el agente: una puede llevar a otro sitio.
        if !disco::sin_enlaces(arbol, limpia) || !disco::sin_enlaces(camara.carpeta, limpia) {
            continue;
        }
        let pedido = copiar.iter().any(|c| c.trim_end_matches('/') == limpia);
        let dependencia = ruta.ends_with('/')
            && dependencias.contains(&nombre)
            && disco::mismo_disco(&origen, arbol);
        if pedido || dependencia {
            let destino = arbol.join(limpia);
            if let Some(padre) = destino.parent() {
                fs::create_dir_all(padre).en_disco("al preparar la copia", padre)?;
            }
            if fs::symlink_metadata(&destino).is_err() {
                // La copia de un agente, que puede cambiarla mientras tanto. Si no se puede clonar sin riesgo, se queda sin ella.
                if camara.carpeta.starts_with(&camara.almacen.raiz) {
                    if disco::clonar_de(camara.carpeta, limpia, &destino).is_err() {
                        continue;
                    }
                } else {
                    disco::clonar(&origen, &destino).en_disco("al clonar", &origen)?;
                }
            }
            if pedido {
                puesto.copiados.push(limpia.to_owned());
            } else {
                puesto.dependencias.push(limpia.to_owned());
            }
        } else if !sin_valor(&ruta) {
            let propuesto = if propuestos.iter().any(|p| p.starts_with(limpia)) {
                Propuesto::Si
            } else {
                Propuesto::No
            };
            puesto.faltan.push((limpia.to_owned(), propuesto));
        }
    }
    Ok(puesto)
}

/// Lo que nombra el `.worktreeinclude` del proyecto, que ya usan otras herramientas.
fn propuestos(camara: &Camara<'_>) -> Hecho<Vec<String>> {
    let lista = camara.carpeta.join(".worktreeinclude");
    if !fs::symlink_metadata(&lista).is_ok_and(|d| d.is_file()) {
        return Ok(Vec::new());
    }
    rutas(
        &camara
            .orden(["ls-files", "-z", "--others", "--ignored"])
            .y(format!("--exclude-from={}", lista.to_string_lossy()))
            .bytes()?,
    )
}

/// Lo ignorado de la copia que se perdería al borrarla: ni se vuelve a crear solo ni está igual en la carpeta.
pub(crate) fn se_perderia(copia: &Camara<'_>, carpeta: &Path) -> Hecho<Vec<String>> {
    let mut perdidas = Vec::new();
    for ruta in listar(copia)? {
        if !sin_valor(&ruta) && !iguales(&copia.carpeta.join(&ruta), &carpeta.join(&ruta)) {
            perdidas.push(ruta.trim_end_matches('/').to_owned());
            if perdidas.len() == TOPE {
                break;
            }
        }
    }
    Ok(perdidas)
}

/// Si en un `.git` se ha confirmado algo. Uno recién creado no guarda nada que se pierda.
pub(crate) fn con_historial(git: &Path) -> bool {
    let con_algo = |r: &str| fs::read_dir(git.join(r)).is_ok_and(|mut e| e.next().is_some());
    git.join("packed-refs").exists() || con_algo("refs/heads") || con_algo("reftable")
}

/// Si lo de `una` está igual en `otra`. Ante la duda, no.
fn iguales(una: &Path, otra: &Path) -> bool {
    let (Ok(suya), Ok(mia)) = (fs::symlink_metadata(una), fs::symlink_metadata(otra)) else {
        return false;
    };
    if suya.file_type() != mia.file_type() {
        return false;
    }
    if suya.is_symlink() {
        return fs::read_link(una).ok() == fs::read_link(otra).ok();
    }
    if suya.is_dir() {
        return fs::read_dir(una).is_ok_and(|mut entradas| {
            entradas.all(|e| e.is_ok_and(|e| iguales(&e.path(), &otra.join(e.file_name()))))
        });
    }
    suya.is_file() && suya.len() == mia.len() && mismos_bytes(una, otra).unwrap_or(false)
}

fn mismos_bytes(una: &Path, otra: &Path) -> std::io::Result<bool> {
    use std::io::{BufRead as _, BufReader};
    let mut una = BufReader::with_capacity(1 << 16, fs::File::open(una)?);
    let mut otra = BufReader::with_capacity(1 << 16, fs::File::open(otra)?);
    loop {
        let (a, b) = (una.fill_buf()?, otra.fill_buf()?);
        let n = a.len().min(b.len());
        if n == 0 {
            return Ok(a.len() == b.len());
        }
        if a.get(..n) != b.get(..n) {
            return Ok(false);
        }
        una.consume(n);
        otra.consume(n);
    }
}

#[cfg(test)]
mod pruebas {
    use super::sin_valor;

    #[test]
    fn distingue_lo_que_importa() {
        for ruta in ["node_modules/", "web/dist/", "a/x.log", ".DS_Store"] {
            assert!(sin_valor(ruta), "{ruta}");
        }
        for ruta in [".env", "datos.sqlite", "notas/", "distinto/"] {
            assert!(!sin_valor(ruta), "{ruta}");
        }
    }
}
