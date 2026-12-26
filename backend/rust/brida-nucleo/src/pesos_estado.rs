//! `pesos_estado.py`: si un modelo está de verdad en este Mac. Es la única definición: quien quiera saberlo pregunta aquí.
//!
//! Se decide leyendo la cabecera de cada archivo, nunca los pesos. La definición completa está en `CONTRATOS.md`; sus
//! casos, en `pruebas/casos_deteccion.json`, son los mismos que comprueba el original.

use std::collections::{BTreeMap, BTreeSet};
use std::fs::File;
use std::io::{self, BufRead as _, BufReader, ErrorKind, Read as _, Seek as _};
use std::path::Path;
use std::sync::LazyLock;

use regex::Regex;
use serde_json::{Map, Value};

use crate::montajes::{EstadoRuta, UltimoTramo, estado_ruta};
use crate::{RutasBrida, json_py, posix, util};

/// El número de esta definición (`REGLA`), el mismo que en Python. Sube cuando cambia lo que se contesta de un mismo disco.
const REGLA: u64 = 3;

/// Si lo que se dejó apuntado en el disco (el índice de lo instalado, un modelo detectado) lo decidió esta misma
/// definición. Lo de otra versión de Brida no vale: se rehace.
pub fn de_esta_regla(apuntado: &Map<String, Value>) -> bool {
    apuntado.get("regla").and_then(Value::as_u64) == Some(REGLA)
}

/// Lo que se puede decir de un modelo.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
#[non_exhaustive]
pub enum Estado {
    /// Están todos sus trozos, enteros y se dejan leer.
    Instalado,
    /// No se ha podido mirar: su disco no está o no contesta, o no hay permiso. No es un «no».
    NoSeSabe,
    /// Está el archivo, pero no es lo que dice su cabecera o acaba antes de tiempo.
    Danado,
    /// Hay parte y falta parte.
    AMedias,
    /// No hay nada, o solo lo que acompaña a un modelo.
    NoInstalado,
}

impl Estado {
    /// La palabra con la que viaja.
    pub fn id(self) -> &'static str {
        match self {
            Self::Instalado => "instalado",
            Self::NoSeSabe => "no_se_sabe",
            Self::Danado => "danado",
            Self::AMedias => "a_medias",
            Self::NoInstalado => "no_instalado",
        }
    }
}

/// Qué es un grupo de archivos de pesos.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
#[non_exhaustive]
pub enum Papel {
    /// Un modelo que se puede cargar.
    Modelo,
    /// El borrador que acelera a otro.
    Borrador,
    /// El proyector que le da la visión a otro.
    Vision,
    /// Una `LoRA`.
    Adaptador,
    /// Cualquier otra cosa que no se carga sola.
    Pieza,
}

impl Papel {
    /// La palabra con la que viaja.
    pub fn id(self) -> &'static str {
        match self {
            Self::Modelo => "modelo",
            Self::Borrador => "borrador",
            Self::Vision => "vision",
            Self::Adaptador => "adaptador",
            Self::Pieza => "pieza",
        }
    }
}

/// De varias copias manda la primera de esta lista que haya: basta una buena, y la que no se ha podido mirar puede serlo.
const MEJOR: [Estado; 5] = [
    Estado::Instalado,
    Estado::NoSeSabe,
    Estado::Danado,
    Estado::AMedias,
    Estado::NoInstalado,
];
/// De los trozos de una sola, al revés: uno malo la estropea entera.
const PEOR: [Estado; 5] = [
    Estado::NoSeSabe,
    Estado::Danado,
    Estado::AMedias,
    Estado::NoInstalado,
    Estado::Instalado,
];

const EXTENSIONES: [&str; 11] = [
    ".gguf",
    ".safetensors",
    ".sft",
    ".bin",
    ".pt",
    ".pth",
    ".ckpt",
    ".npz",
    ".onnx",
    ".qwp",
    ".pte",
];
/// `Q4_K_M/modelo.gguf`, `transformer/…`, `split_files/vae/…`.
const HONDO: usize = 3;
const MAX_CABECERA: u64 = 256 << 20;
/// Las de `ComfyUI` que llevan un modelo suelto.
const CARPETAS_DE_MODELO: [&str; 3] = ["checkpoints", "diffusion_models", "unet"];
const RESGUARDO_GIT: &[u8] = b"version https://git-lfs";
const PIEZAS_GGUF: [&str; 6] = ["mmproj", "imatrix", "draft", "dspark", "dflash", "ngram"];

/// Las expresiones de los nombres, compiladas una vez.
struct Nombres {
    parte: Regex,
    principal: Regex,
    de_entrenar: Regex,
    borrador: Regex,
    vision: Regex,
    arquitectura_borrador: Regex,
    cabezal: Regex,
    adaptador: Regex,
    instantanea: Regex,
}

static NOMBRES: LazyLock<Option<Nombres>> = LazyLock::new(|| {
    let hacer = |patron: &str| Regex::new(patron).ok();
    Some(Nombres {
        parte: hacer(r"^(.+)-(\d{5})-of-(\d{5})(\.[A-Za-z0-9]+)$")?,
        principal: hacer(
            r"^(model|pytorch_model|weights|consolidated|diffusion_pytorch_model)([-_.]\d+.*)?\.\w+$",
        )?,
        de_entrenar: hacer(r"^(optimizer|scheduler|training_args|rng_state\w*|scaler)\.\w+$")?,
        borrador: hacer(
            r"(?i)(?:^|[-_./])(?:dspark|dflash\d*|draft|eagle\d*)(?:[-_.]|$)|(?:^|[-_/])mtp(?:[-_.]|$)",
        )?,
        vision: hacer(r"(?i)(?:^|[-_./])mmproj(?:[-_.]|$)")?,
        arquitectura_borrador: hacer(r"(?i)^(?:dflash\d*|dspark\d*|eagle\d*|medusa)$|-mtp$|^mtp$")?,
        cabezal: hacer(r"(?:^|/)mtp[-_./]|[-_.]mtp\.gguf$")?,
        adaptador: hacer(r"(?:^|[^a-z])(?:lora|adapter)(?:[^a-z]|$)")?,
        instantanea: hacer(r"^(.+/models--[^/]+)/snapshots/([^/]+)(?:/(.+))?$")?,
    })
});

/// Lo que dice un archivo de pesos de sí mismo.
#[derive(Debug, Clone)]
struct Archivo {
    estado: Estado,
    bytes: u64,
    arquitectura: String,
    clase: String,
    /// `(cuál es, cuántos son, tensores en total)` de un GGUF repartido.
    trozo: Option<(u64, u64, u64)>,
    tensores: u64,
    lora: bool,
    /// `general.name`, cuando la cabecera lo dice.
    nombre: String,
}

impl Archivo {
    fn de(estado: Estado, bytes: u64) -> Self {
        Self {
            estado,
            bytes,
            arquitectura: String::new(),
            clase: String::new(),
            trozo: None,
            tensores: 0,
            lora: false,
            nombre: String::new(),
        }
    }
}

/// Los archivos que juntos son una sola cosa: un modelo repartido, su visión, una `LoRA`…
#[derive(Debug)]
struct Conjunto {
    carpeta: String,
    nombre: String,
    papel: Papel,
    estado: Estado,
    archivos: Vec<String>,
    trozos: Vec<Archivo>,
    total: usize,
}

impl Conjunto {
    fn nuevo(carpeta: &str, nombre: &str, archivos: Vec<String>, total: usize) -> Self {
        Self {
            carpeta: carpeta.to_owned(),
            nombre: nombre.to_owned(),
            papel: Papel::Pieza,
            estado: Estado::Instalado,
            archivos,
            trozos: Vec::new(),
            total,
        }
    }
}

// ── Un archivo ──────────────────────────────────────────────────────────────────────────────────

/// `(elementos, bytes)` de un bloque de cada tipo de tensor de ggml. Uno que no esté aquí es más nuevo que Brida.
fn bloque(tipo: u32) -> Option<(u64, u64)> {
    Some(match tipo {
        0 | 26 => (1, 4),
        1 | 25 | 30 => (1, 2),
        2 | 20 => (32, 18),
        3 => (32, 20),
        6 => (32, 22),
        7 => (32, 24),
        8 => (32, 34),
        9 => (32, 36),
        10 => (256, 84),
        11 | 21 => (256, 110),
        12 => (256, 144),
        13 => (256, 176),
        14 => (256, 210),
        15 => (256, 292),
        16 | 35 => (256, 66),
        17 => (256, 74),
        18 => (256, 98),
        19 => (256, 50),
        22 => (256, 82),
        23 => (256, 136),
        24 => (1, 1),
        27 | 28 => (1, 8),
        29 => (256, 56),
        34 => (256, 54),
        39 => (32, 17),
        40 => (64, 36),
        41 => (128, 18),
        42 => (64, 18),
        _ => return None,
    })
}

/// Los bytes de un valor suelto de los metadatos.
fn fijo(tipo: u32) -> Option<u64> {
    Some(match tipo {
        0 | 1 | 7 => 1,
        2 | 3 => 2,
        4..=6 => 4,
        10..=12 => 8,
        _ => return None,
    })
}

fn mala() -> io::Error {
    io::Error::from(ErrorKind::InvalidData)
}

/// Un valor de los metadatos que sirve para algo.
enum Dato {
    Texto(String),
    Entero(u64),
    Otro,
}

struct Lector {
    archivo: BufReader<File>,
    pos: u64,
}

impl Lector {
    fn trozo<const N: usize>(&mut self) -> io::Result<[u8; N]> {
        let mut b = [0; N];
        self.archivo.read_exact(&mut b)?;
        self.pos += u64::try_from(N).map_err(|_| mala())?;
        Ok(b)
    }

    fn u32(&mut self) -> io::Result<u32> {
        self.trozo().map(u32::from_le_bytes)
    }

    fn u64(&mut self) -> io::Result<u64> {
        self.trozo().map(u64::from_le_bytes)
    }

    /// Lo que se va a leer tiene que caber en una cabecera, contando lo que ya se lleva leído.
    fn cabe(&self, n: u64) -> io::Result<()> {
        match self.pos.checked_add(n) {
            Some(fin) if fin <= MAX_CABECERA => Ok(()),
            _ => Err(mala()),
        }
    }

    fn saltar(&mut self, n: u64) -> io::Result<()> {
        self.cabe(n)?;
        let mut quedan = n;
        while quedan > 0 {
            let hay = self.archivo.fill_buf()?.len();
            if hay == 0 {
                return Err(ErrorKind::UnexpectedEof.into());
            }
            let paso = hay.min(usize::try_from(quedan).map_err(|_| mala())?);
            self.archivo.consume(paso);
            quedan -= u64::try_from(paso).map_err(|_| mala())?;
        }
        self.pos += n;
        Ok(())
    }

    fn texto(&mut self) -> io::Result<String> {
        let n = self.u64()?;
        self.cabe(n)?;
        let mut b = Vec::new();
        let leidos = self.archivo.by_ref().take(n).read_to_end(&mut b)?;
        if u64::try_from(leidos).map_err(|_| mala())? != n {
            return Err(ErrorKind::UnexpectedEof.into());
        }
        self.pos += n;
        Ok(String::from_utf8_lossy(&b).into_owned())
    }

    fn valor(&mut self, tipo: u32) -> io::Result<Dato> {
        match tipo {
            8 => self.texto().map(Dato::Texto),
            9 => {
                let (dentro, cuantos) = (self.u32()?, self.u64()?);
                if let Some(ancho) = fijo(dentro) {
                    self.saltar(cuantos.checked_mul(ancho).ok_or_else(mala)?)?;
                } else if dentro == 8 && cuantos <= MAX_CABECERA / 8 {
                    for _ in 0..cuantos {
                        let n = self.u64()?;
                        self.saltar(n)?;
                    }
                } else {
                    return Err(mala());
                }
                Ok(Dato::Otro)
            }
            0 | 7 => self.trozo::<1>().map(|b| Dato::Entero(b[0].into())),
            2 => self
                .trozo()
                .map(|b| Dato::Entero(u16::from_le_bytes(b).into())),
            4 => self.u32().map(|n| Dato::Entero(n.into())),
            10 => self.u64().map(Dato::Entero),
            5 => Ok(entero(i32::from_le_bytes(self.trozo()?).into())),
            11 => Ok(entero(i64::from_le_bytes(self.trozo()?))),
            otro => {
                let ancho = fijo(otro).ok_or_else(mala)?;
                self.saltar(ancho).map(|()| Dato::Otro)
            }
        }
    }
}

fn entero(n: i64) -> Dato {
    u64::try_from(n).map_or(Dato::Otro, Dato::Entero)
}

fn gguf(l: &mut Lector, total: u64) -> io::Result<Archivo> {
    if l.trozo::<4>()? != *b"GGUF" || !(1..=3).contains(&l.u32()?) {
        return Err(mala());
    }
    let (tensores, claves) = (l.u64()?, l.u64()?);
    if tensores > 1_000_000 || claves > 100_000 {
        return Err(mala());
    }
    let mut meta = BTreeMap::new();
    for _ in 0..claves {
        let clave = l.texto()?;
        let tipo = l.u32()?;
        let valor = l.valor(tipo)?;
        meta.insert(clave, valor);
    }
    let mut ultimo = (0, 0, 0);
    for _ in 0..tensores {
        let _nombre = l.texto()?;
        let ejes = l.u32()?;
        if ejes > 8 {
            return Err(mala());
        }
        let mut elementos: u64 = 1;
        for _ in 0..ejes {
            elementos = elementos.checked_mul(l.u64()?).ok_or_else(mala)?;
        }
        let (tipo, desde) = (l.u32()?, l.u64()?);
        ultimo = ultimo.max((desde, elementos, tipo));
    }
    let numero = |clave: &str| match meta.get(clave) {
        Some(Dato::Entero(n)) => Some(*n),
        _ => None,
    };
    let texto = |clave: &str| match meta.get(clave) {
        Some(Dato::Texto(t)) => t.clone(),
        _ => String::new(),
    };
    let paso = match meta.get("general.alignment") {
        None | Some(Dato::Entero(0)) => 32,
        Some(Dato::Entero(n)) if *n <= 1 << 20 => *n,
        Some(_) => return Err(mala()),
    };
    let (desde, elementos, tipo) = ultimo;
    let suyo = bloque(tipo);
    let ocupa = suyo.map_or(Some(0), |(cada, bytes)| {
        elementos.div_ceil(cada).checked_mul(bytes)
    });
    let acaba = ocupa
        .and_then(|n| n.checked_add(desde))
        .and_then(|n| n.checked_add(l.pos.div_ceil(paso) * paso))
        .ok_or_else(mala)?;
    // De un tipo que Brida no conoce no se sabe dónde acaba el último tensor, pero sí que empieza dentro del archivo.
    let estado = if tensores > 0 && total < acaba {
        Estado::Danado
    } else if tensores > 0 && suyo.is_none() {
        Estado::NoSeSabe
    } else {
        Estado::Instalado
    };
    let trozo = match (
        numero("split.no"),
        numero("split.count"),
        numero("split.tensors.count"),
    ) {
        (Some(cual), Some(cuantos), Some(suman)) if cuantos > 1 => Some((cual, cuantos, suman)),
        _ => None,
    };
    Ok(Archivo {
        arquitectura: texto("general.architecture"),
        clase: texto("general.type"),
        nombre: texto("general.name"),
        trozo,
        tensores,
        ..Archivo::de(estado, total)
    })
}

fn safetensors(l: &mut Lector, total: u64) -> io::Result<Archivo> {
    let largo = l.u64()?;
    if !(2..=MAX_CABECERA).contains(&largo) || 8 + largo > total {
        return Err(mala());
    }
    let mut crudo = Vec::new();
    l.archivo.by_ref().take(largo).read_to_end(&mut crudo)?;
    let tabla: Map<String, Value> = serde_json::from_slice(&crudo).map_err(|_| mala())?;
    let mut acaba = 0;
    let (mut tensores, mut lora) = (0, true);
    for (nombre, tensor) in tabla.iter().filter(|(n, _)| *n != "__metadata__") {
        let hasta = tensor
            .get("data_offsets")
            .and_then(|d| d.get(1))
            .and_then(Value::as_u64)
            .ok_or_else(mala)?;
        acaba = acaba.max(hasta);
        tensores += 1;
        lora &= nombre.to_lowercase().contains("lora")
            || Path::new(nombre)
                .extension()
                .is_some_and(|ext| ext.eq_ignore_ascii_case("alpha"));
    }
    if tensores == 0 || 8 + largo + acaba != total {
        return Err(mala());
    }
    Ok(Archivo {
        tensores,
        lora,
        ..Archivo::de(Estado::Instalado, total)
    })
}

/// Abre el archivo y lee su cabecera. `Err` si no se deja leer: no es culpa del archivo.
fn mirar(ruta: &str, bajo: &str) -> io::Result<Archivo> {
    let mut archivo = File::open(ruta)?;
    let total = archivo.metadata()?.len();
    let mut inicio = Vec::new();
    archivo.by_ref().take(64).read_to_end(&mut inicio)?;
    if inicio.is_empty() {
        return Ok(Archivo::de(Estado::Danado, 0));
    }
    if inicio.starts_with(RESGUARDO_GIT) {
        return Ok(Archivo::de(Estado::AMedias, total));
    }
    let tiene_extension = |ext: &str| {
        Path::new(bajo)
            .extension()
            .is_some_and(|e| e.eq_ignore_ascii_case(ext))
    };
    let formato: fn(&mut Lector, u64) -> io::Result<Archivo> = if tiene_extension("gguf") {
        gguf
    } else if tiene_extension("safetensors") || tiene_extension("sft") {
        safetensors
    } else {
        let mut visto = Archivo::de(Estado::Instalado, total);
        if inicio.starts_with(b"lmgg") || inicio.starts_with(b"ggml") {
            "ggml".clone_into(&mut visto.arquitectura);
        }
        return Ok(visto);
    };
    archivo.rewind()?;
    let mut lector = Lector {
        archivo: BufReader::with_capacity(1 << 20, archivo),
        pos: 0,
    };
    match formato(&mut lector, total) {
        Err(e) if matches!(e.kind(), ErrorKind::InvalidData | ErrorKind::UnexpectedEof) => {
            Ok(Archivo::de(Estado::Danado, total))
        }
        visto => visto,
    }
}

/// Dónde está una ruta, o qué se contesta si no se puede llegar a ella.
fn situar(rutas: &RutasBrida, ruta: &str) -> Result<String, Estado> {
    let entorno = rutas.entorno();
    match estado_ruta(
        ruta,
        UltimoTramo::Seguir,
        entorno.home_para_expandir(),
        entorno.cwd(),
    ) {
        EstadoRuta::Existe(real) => Ok(real),
        EstadoRuta::Falta => {
            let ruta = entorno.expandir(ruta);
            let enlace = std::fs::symlink_metadata(&ruta).is_ok_and(|m| m.is_symlink());
            Err(match (rutas.volumen_disponible(&ruta), enlace) {
                (false, _) => Estado::NoSeSabe,
                // Un enlace que no lleva a nada es lo que queda de unos pesos que sí estuvieron.
                (true, true) => Estado::AMedias,
                (true, false) => Estado::NoInstalado,
            })
        }
        _ => Err(Estado::NoSeSabe),
    }
}

fn archivo(rutas: &RutasBrida, ruta: &str) -> Archivo {
    match situar(rutas, ruta) {
        Err(estado) => Archivo::de(estado, 0),
        Ok(real) if Path::new(&real).is_file() => {
            mirar(&real, &ruta.to_lowercase()).unwrap_or_else(|_| Archivo::de(Estado::NoSeSabe, 0))
        }
        Ok(_) => Archivo::de(Estado::NoInstalado, 0),
    }
}

// ── Una carpeta ─────────────────────────────────────────────────────────────────────────────────

fn primero(estados: impl IntoIterator<Item = Estado>, orden: [Estado; 5]) -> Estado {
    let vistos: BTreeSet<Estado> = estados.into_iter().collect();
    orden
        .into_iter()
        .find(|e| vistos.contains(e))
        .unwrap_or(Estado::NoInstalado)
}

/// `hf.es_pieza_gguf`, con el nombre ya en minúsculas.
fn es_pieza_gguf(bajo: &str, n: &Nombres) -> bool {
    PIEZAS_GGUF.iter().any(|p| bajo.contains(p))
        || n.cabezal.is_match(bajo)
        || n.adaptador.is_match(bajo)
}

fn papel_gguf(c: &Conjunto, n: &Nombres) -> Papel {
    let nombre = c.nombre.to_lowercase();
    let con_punto = format!("{nombre}.");
    let cabeza = c.trozos.iter().find(|t| !t.arquitectura.is_empty());
    let (arquitectura, clase) =
        cabeza.map_or(("", ""), |t| (t.arquitectura.as_str(), t.clase.as_str()));
    if clase == "mmproj" || arquitectura == "clip" || n.vision.is_match(&con_punto) {
        return Papel::Vision;
    }
    if clase == "adapter" {
        return Papel::Adaptador;
    }
    if clase == "imatrix" {
        return Papel::Pieza;
    }
    if let Some(cabeza) = cabeza {
        if n.arquitectura_borrador.is_match(arquitectura) {
            return Papel::Borrador;
        }
        // La cabecera manda sobre llamarse como un borrador; la memoria Engram y las LoRA llevan la de su modelo.
        let limpio = format!("{nombre}.gguf")
            .replace("draft", "-")
            .replace("dspark", "-");
        let limpio = n.borrador.replace_all(&limpio, "-");
        return if es_pieza_gguf(&limpio, n) || cabeza.tensores == 0 {
            Papel::Pieza
        } else {
            Papel::Modelo
        };
    }
    if n.borrador.is_match(&con_punto) {
        return Papel::Borrador;
    }
    // Sin arquitectura solo es de un modelo si dice de cuántos trozos es uno, o si no se ha podido leer.
    let suelto = c
        .trozos
        .iter()
        .any(|t| t.trozo.is_some() || t.estado != Estado::Instalado);
    if suelto && !es_pieza_gguf(&format!("{nombre}.gguf"), n) {
        Papel::Modelo
    } else {
        Papel::Pieza
    }
}

/// `artefactos.rol_config`: si la configuración es la de un borrador.
fn config_de_borrador(config: &Map<String, Value>) -> bool {
    let clases = config.get("architectures").and_then(Value::as_array);
    clases.is_some_and(|l| {
        l.iter()
            .any(|a| json_py::texto_py(a).to_lowercase().contains("draft"))
    }) || config.contains_key("dflash_config")
        || config
            .get("model_type")
            .and_then(Value::as_str)
            .is_some_and(|t| t.to_lowercase().ends_with("-mtp"))
}

fn base(ruta: &str) -> &str {
    ruta.rsplit_once('/').map_or(ruta, |(_, n)| n)
}

fn de_modelo(carpeta: &str) -> bool {
    CARPETAS_DE_MODELO.contains(&base(carpeta))
}

fn papel(c: &Conjunto, config: &Map<String, Value>, nombres: &[String], n: &Nombres) -> Papel {
    let Some(uno) = c.archivos.first() else {
        return Papel::Modelo;
    };
    let con_adaptador = nombres.iter().any(|x| x == "adapter_config.json");
    if uno.to_lowercase().ends_with(".gguf") {
        return papel_gguf(c, n);
    }
    if con_adaptador || c.trozos.iter().all(|t| t.lora) {
        return Papel::Adaptador;
    }
    if c.archivos.iter().all(|a| n.de_entrenar.is_match(a)) {
        return Papel::Pieza;
    }
    if config_de_borrador(config) {
        return Papel::Borrador;
    }
    if !config.is_empty()
        || de_modelo(&c.carpeta)
        || c.trozos.iter().any(|t| !t.arquitectura.is_empty())
    {
        Papel::Modelo
    } else {
        Papel::Pieza
    }
}

fn objeto(ruta: &str) -> Map<String, Value> {
    match util::leer_json(Path::new(ruta)) {
        Some(Value::Object(o)) => o,
        _ => Map::new(),
    }
}

/// `{archivo: bytes}` de lo que publica el repositorio en esa revisión, si la caché lo guarda. Solo lo de esa carpeta.
fn listado(carpeta: &str, n: &Nombres) -> BTreeMap<String, u64> {
    let Some(m) = n.instantanea.captures(carpeta) else {
        return BTreeMap::new();
    };
    let arbol = objeto(&format!("{}/trees/{}.json", &m[1], &m[2]));
    let dentro = m
        .get(3)
        .map_or_else(String::new, |d| format!("{}/", d.as_str()));
    let Some(Value::Object(archivos)) = arbol.get("files") else {
        return BTreeMap::new();
    };
    archivos
        .iter()
        .filter_map(|(ruta, a)| {
            let nombre = ruta.strip_prefix(&dentro)?;
            let bytes = a.get("size")?.as_u64()?;
            (!nombre.contains('/')).then(|| (nombre.to_owned(), bytes))
        })
        .collect()
}

fn es_peso(nombre: &str) -> bool {
    let bajo = nombre.to_lowercase();
    !nombre.starts_with('.') && EXTENSIONES.iter().any(|e| bajo.ends_with(e))
}

fn sin_extension(nombre: &str) -> &str {
    nombre.rsplit_once('.').map_or(nombre, |(n, _)| n)
}

/// Los conjuntos de una carpeta, cada uno con cuántos trozos tiene que tener.
fn agrupar(carpeta: &str, nombres: &[String], n: &Nombres) -> Vec<Conjunto> {
    let mut grupos: BTreeMap<String, Conjunto> = BTreeMap::new();
    let mut sueltos = Vec::new();
    for nombre in nombres.iter().filter(|x| es_peso(x)) {
        if let Some(p) = n.parte.captures(nombre) {
            let total = p[3].parse().unwrap_or(0);
            grupos
                .entry(format!("{}{}", &p[1], p[4].to_lowercase()))
                .or_insert_with(|| Conjunto::nuevo(carpeta, &p[1], Vec::new(), total))
                .archivos
                .push(nombre.clone());
        } else if nombre.to_lowercase().ends_with(".gguf") {
            let uno = Conjunto::nuevo(carpeta, sin_extension(nombre), vec![nombre.clone()], 1);
            grupos.insert(nombre.clone(), uno);
        } else {
            sueltos.push(nombre.clone());
        }
    }
    for indice in nombres
        .iter()
        .filter(|x| x.ends_with(".safetensors.index.json") || x.ends_with(".bin.index.json"))
    {
        let suyo = objeto(&posix::unir(carpeta, &[indice]));
        let pedidos: BTreeSet<String> = match suyo.get("weight_map") {
            Some(Value::Object(m)) => m.values().map(json_py::texto_py).collect(),
            _ => BTreeSet::new(),
        };
        if pedidos.is_empty() {
            continue;
        }
        grupos.retain(|_, c| !c.archivos.iter().any(|a| pedidos.contains(a)));
        let hay = pedidos
            .iter()
            .filter(|p| nombres.contains(p))
            .cloned()
            .collect();
        let nombre = indice.split('.').next().unwrap_or(indice);
        grupos.insert(
            indice.clone(),
            Conjunto::nuevo(carpeta, nombre, hay, pedidos.len()),
        );
        sueltos.retain(|s| !pedidos.contains(s));
    }
    // Sin índice, los que llevan el nombre de siempre son cada uno un modelo; los demás van juntos.
    let (con_nombre, resto): (Vec<String>, Vec<String>) = sueltos
        .into_iter()
        .partition(|s| n.principal.is_match(s) || de_modelo(carpeta));
    for s in con_nombre {
        let uno = Conjunto::nuevo(carpeta, sin_extension(&s), vec![s.clone()], 1);
        grupos.insert(s, uno);
    }
    if !resto.is_empty() {
        let total = resto.len();
        grupos.insert(
            "*".to_owned(),
            Conjunto::nuevo(carpeta, base(carpeta), resto, total),
        );
    }
    grupos.into_values().collect()
}

/// Lo que hay en una carpeta y en las que cuelgan de ella. `Err` si alguna no se deja leer.
fn conjuntos(
    rutas: &RutasBrida,
    carpeta: &str,
    hondo: usize,
    heredada: &Map<String, Value>,
    n: &Nombres,
) -> io::Result<Vec<Conjunto>> {
    let (mut nombres, mut carpetas) = (Vec::new(), Vec::new());
    for entrada in std::fs::read_dir(carpeta)? {
        let entrada = entrada?;
        let nombre = entrada.file_name().to_string_lossy().into_owned();
        if entrada.path().is_dir() {
            carpetas.push(nombre);
        } else {
            nombres.push(nombre);
        }
    }
    nombres.sort();
    carpetas.sort();
    let config = ["config.json", "params.json"]
        .iter()
        .map(|c| objeto(&posix::unir(carpeta, &[c])))
        .find(|c| !c.is_empty())
        .unwrap_or_else(|| heredada.clone());
    let publica = listado(carpeta, n);
    let mut salida = Vec::new();
    for mut c in agrupar(carpeta, &nombres, n) {
        c.trozos = c
            .archivos
            .iter()
            .map(|a| archivo(rutas, &posix::unir(carpeta, &[a])))
            .collect();
        let mut estados: Vec<Estado> = c
            .archivos
            .iter()
            .zip(&c.trozos)
            .map(|(nombre, t)| match (t.estado, publica.get(nombre)) {
                (Estado::NoInstalado, _) => Estado::AMedias,
                (Estado::Instalado, Some(b)) if *b != t.bytes => Estado::Danado,
                (Estado::NoSeSabe, Some(b)) if *b == t.bytes && t.bytes > 0 => Estado::Instalado,
                (otro, _) => otro,
            })
            .collect();
        if c.archivos.len() < c.total {
            estados.push(Estado::AMedias);
        }
        c.estado = primero(estados, PEOR);
        c.papel = papel(&c, &config, &nombres, n);
        salida.push(c);
    }
    // Los pesos principales que publica su repositorio y aquí no están: lo que haya suelto es solo parte de ese modelo.
    let es_principal = |a: &String| n.principal.is_match(a);
    let ausentes = publica
        .keys()
        .any(|a| es_principal(a) && es_peso(a) && !nombres.contains(a));
    let hay_principal = salida.iter().any(|c| c.archivos.iter().any(es_principal));
    if ausentes && !config.is_empty() && !hay_principal {
        for c in salida.iter_mut().filter(|c| c.papel == Papel::Modelo) {
            c.estado = primero([c.estado, Estado::AMedias], PEOR);
        }
    }
    if let Some(hondo) = hondo.checked_sub(1) {
        for hija in carpetas.iter().filter(|c| !c.starts_with('.')) {
            let suya = posix::unir(carpeta, &[hija]);
            salida.extend(conjuntos(rutas, &suya, hondo, &config, n)?);
        }
    }
    Ok(salida)
}

/// Un GGUF repartido puede tener los trozos con otro nombre, en otra carpeta o en otra revisión del mismo repositorio: los
/// que comparten todas sus versiones se publican una sola vez. Los une su cabecera, que dice cuál es cada uno.
/// Si los trozos que dicen de qué modelo son dicen todos lo mismo: misma arquitectura y mismo nombre.
fn de_acuerdo(identidades: &[(String, String)]) -> bool {
    let arquitecturas: BTreeSet<&str> = identidades
        .iter()
        .map(|(a, _)| a.as_str())
        .filter(|a| !a.is_empty())
        .collect();
    let nombres: BTreeSet<&str> = identidades
        .iter()
        .map(|(_, n)| n.as_str())
        .filter(|n| !n.is_empty())
        .collect();
    arquitecturas.len() <= 1 && nombres.len() <= 1
}

/// Trozos sueltos por modelo: (cuántos trozos, cuántos tensores) → (cuál es, arquitectura, nombre).
type SueltosPorModelo = BTreeMap<(u64, u64), Vec<(u64, String, String)>>;

fn completar_repartidos<'c>(vistos: impl Iterator<Item = &'c mut Conjunto>) {
    let mut vistos: Vec<&mut Conjunto> = vistos.collect();
    let sueltos: SueltosPorModelo = {
        let mut mapa: SueltosPorModelo = BTreeMap::new();
        for t in vistos.iter().flat_map(|c| &c.trozos) {
            if let (Some((cual, cuantos, tensores)), Estado::Instalado) = (t.trozo, t.estado) {
                mapa.entry((cuantos, tensores)).or_default().push((
                    cual,
                    t.arquitectura.clone(),
                    t.nombre.clone(),
                ));
            }
        }
        mapa
    };
    for c in &mut vistos {
        if c.estado != Estado::AMedias || c.papel != Papel::Modelo || c.trozos.is_empty() {
            continue;
        }
        let identidad = |t: &Archivo| (t.arquitectura.clone(), t.nombre.clone());
        let propios: Vec<(String, String)> = c.trozos.iter().map(identidad).collect();
        if !c
            .trozos
            .iter()
            .all(|t| t.trozo.is_some() && t.estado == Estado::Instalado)
            || !de_acuerdo(&propios)
        {
            continue;
        }
        let Some((_, cuantos, tensores)) = c.trozos.first().and_then(|t| t.trozo) else {
            continue;
        };
        if cuantos < 2 {
            continue;
        }
        let mut elegidos = propios;
        let mut presentes: Vec<u64> = c
            .trozos
            .iter()
            .filter_map(|t| t.trozo.map(|(cual, _, _)| cual))
            .collect();
        let mut completo = true;
        for n in 0..cuantos {
            if presentes.contains(&n) {
                continue;
            }
            let candidatos = sueltos
                .get(&(cuantos, tensores))
                .into_iter()
                .flatten()
                .filter(|(cual, _, _)| *cual == n)
                .map(|(_, arquitectura, nombre)| (arquitectura.clone(), nombre.clone()));
            let elegido = candidatos.filter(|candidato| {
                let mut con = elegidos.clone();
                con.push(candidato.clone());
                de_acuerdo(&con)
            });
            if let Some(candidato) = elegido.into_iter().next() {
                elegidos.push(candidato);
                presentes.push(n);
            } else {
                completo = false;
                break;
            }
        }
        if completo {
            c.estado = Estado::Instalado;
        }
    }
}

/// El de una carpeta: manda el modelo que está más arriba, no lo que lleve por dentro.
fn veredicto(carpeta: &str, vistos: &[Conjunto]) -> Estado {
    let componentes = objeto(&posix::unir(carpeta, &["model_index.json"]));
    if !componentes.is_empty() {
        let con_pesos: BTreeSet<&str> = vistos
            .iter()
            .filter_map(|c| {
                c.carpeta
                    .strip_prefix(carpeta)?
                    .strip_prefix('/')?
                    .split('/')
                    .next()
            })
            .collect();
        let falta = componentes
            .iter()
            .filter(|(_, v)| {
                v.as_array()
                    .is_some_and(|l| l.iter().any(|x| json_py::verdadero(Some(x))))
            })
            .any(|(nombre, _)| {
                let suya = posix::unir(carpeta, &[nombre]);
                !Path::new(&suya).is_dir()
                    || !con_pesos.contains(nombre.as_str())
                        && Path::new(&posix::unir(&suya, &["config.json"])).is_file()
            });
        let extra = (falta || vistos.is_empty()).then_some(Estado::AMedias);
        return primero(vistos.iter().map(|c| c.estado).chain(extra), PEOR);
    }
    let hondura = |c: &Conjunto| c.carpeta.matches('/').count();
    let modelos = || vistos.iter().filter(|c| c.papel == Papel::Modelo);
    let arriba = modelos().map(hondura).min();
    primero(
        modelos()
            .filter(|c| Some(hondura(c)) == arriba)
            .map(|c| c.estado),
        MEJOR,
    )
}

fn a_medio_bajar(carpeta: &str) -> bool {
    carpeta.split_once("/snapshots/").is_some_and(|(repo, _)| {
        std::fs::read_dir(posix::unir(repo, &["blobs"])).is_ok_and(|entradas| {
            entradas
                .flatten()
                .any(|e| e.file_name().to_string_lossy().ends_with(".incomplete"))
        })
    })
}

/// El estado del modelo que hay en una carpeta.
pub fn carpeta(rutas: &RutasBrida, ruta: &str) -> Estado {
    let real = match situar(rutas, ruta) {
        Ok(real) => real,
        Err(estado) => return estado,
    };
    let Some(n) = NOMBRES.as_ref() else {
        return Estado::NoSeSabe;
    };
    let mut vistos = match conjuntos(rutas, &real, HONDO, &Map::new(), n) {
        Ok(vistos) => vistos,
        Err(e) if e.kind() == ErrorKind::NotFound && rutas.volumen_disponible(&real) => {
            return Estado::NoInstalado;
        }
        Err(_) => return Estado::NoSeSabe,
    };
    completar_repartidos(vistos.iter_mut());
    match veredicto(&real, &vistos) {
        Estado::NoInstalado if a_medio_bajar(&real) => Estado::AMedias,
        estado => estado,
    }
}

/// Si un GGUF es un modelo y no lo que acompaña a otro: su visión, su borrador, su memoria o una `LoRA`.
pub fn es_modelo(rutas: &RutasBrida, ruta: &str) -> bool {
    let Some(n) = NOMBRES.as_ref() else {
        return false;
    };
    let nombre = base(ruta);
    let suyo = n
        .parte
        .captures(nombre)
        .map_or_else(|| sin_extension(nombre).to_owned(), |p| p[1].to_owned());
    let mut c = Conjunto::nuevo("", &suyo, vec![nombre.to_owned()], 1);
    c.trozos = vec![archivo(rutas, ruta)];
    papel_gguf(&c, n) == Papel::Modelo
}

/// Los archivos que hay que abrir para cargar ese: él solo o, si va repartido, todos.
pub fn trozos(ruta: &str) -> Vec<String> {
    let Some(p) = NOMBRES.as_ref().and_then(|n| n.parte.captures(ruta)) else {
        return vec![ruta.to_owned()];
    };
    let cuantos: u32 = p[3].parse().unwrap_or(0);
    (1..=cuantos)
        .map(|cual| format!("{}-{cual:05}-of-{}{}", &p[1], &p[3], &p[4]))
        .collect()
}

/// El estado de lo que carga un motor: un archivo, con todos sus trozos si va repartido, o una carpeta.
pub fn modelo(rutas: &RutasBrida, ruta: &str) -> Estado {
    if situar(rutas, ruta).is_ok_and(|real| Path::new(&real).is_dir()) {
        return carpeta(rutas, ruta);
    }
    let estados: Vec<Estado> = trozos(ruta)
        .iter()
        .map(|t| archivo(rutas, t).estado)
        .collect();
    if estados.iter().all(|e| *e == Estado::NoInstalado) {
        return Estado::NoInstalado;
    }
    primero(
        estados.into_iter().map(|e| match e {
            Estado::NoInstalado => Estado::AMedias,
            otro => otro,
        }),
        PEOR,
    )
}

/// Si de los pesos que hay ahí ninguno está dañado ni a medias, sean de un modelo o de una pieza. Lo pregunta el Estudio,
/// que trabaja con piezas sueltas y ya sabe cuáles necesita.
pub fn sin_danos(rutas: &RutasBrida, ruta: &str) -> bool {
    let vale = |e: Estado| matches!(e, Estado::Instalado | Estado::NoSeSabe);
    if !Path::new(ruta).is_dir() {
        return vale(modelo(rutas, ruta));
    }
    NOMBRES.as_ref().is_none_or(|n| {
        // Lo que no se deja mirar no está mal: no se sabe.
        conjuntos(rutas, &util::realpath(ruta), HONDO, &Map::new(), n)
            .map_or(true, |vistos| vistos.iter().all(|c| vale(c.estado)))
    })
}

/// `(estado, papel)` de un repositorio de Hugging Face, con todas sus revisiones de todas las bibliotecas. El papel dice qué
/// es: un modelo o, si no lleva ninguno, lo que acompaña a otro.
pub fn repositorio(rutas: &RutasBrida, carpetas: &[String]) -> (Estado, Option<Papel>) {
    let Some(n) = NOMBRES.as_ref() else {
        return (Estado::NoSeSabe, None);
    };
    let (mut vistos, mut estados) = (Vec::new(), Vec::new());
    for c in carpetas {
        match situar(rutas, c) {
            Err(estado) => estados.push(estado),
            Ok(real) => match conjuntos(rutas, &real, HONDO, &Map::new(), n) {
                Ok(suyos) => vistos.push((real, suyos)),
                Err(_) => estados.push(Estado::NoSeSabe),
            },
        }
    }
    completar_repartidos(vistos.iter_mut().flat_map(|(_, suyos)| suyos.iter_mut()));
    estados.extend(vistos.iter().map(|(real, suyos)| veredicto(real, suyos)));
    let mut estado = primero(estados, MEJOR);
    if estado == Estado::NoInstalado && vistos.iter().any(|(real, _)| a_medio_bajar(real)) {
        estado = Estado::AMedias;
    }
    let papel = vistos
        .iter()
        .flat_map(|(_, suyos)| suyos.iter().map(|c| c.papel))
        .min();
    (estado, papel)
}

#[cfg(test)]
mod pruebas {
    use std::os::unix::fs::{PermissionsExt as _, symlink};

    use base64::Engine as _;

    use super::*;
    use crate::apoyo_pruebas::{TempDir, rutas_prueba};

    /// El banco del original: los mismos discos, byte a byte, con la misma respuesta.
    const CASOS: &str = include_str!("../../../gestor_modelos/pruebas/casos_deteccion.json");

    fn montar(raiz: &str, disco: &Map<String, Value>) {
        let permisos = |ruta: &str, modo: u32| {
            std::fs::set_permissions(ruta, std::fs::Permissions::from_mode(modo))
                .expect("permisos");
        };
        for (ruta, que) in disco {
            let completa = format!("{raiz}/{ruta}");
            std::fs::create_dir_all(posix::directorio(&completa)).expect("carpeta");
            if que.get("carpeta").is_some() {
                std::fs::create_dir_all(&completa).expect("carpeta");
            } else if let Some(destino) = que["enlace"].as_str() {
                symlink(destino, &completa).expect("enlace");
            } else {
                let crudo = base64::engine::general_purpose::STANDARD
                    .decode(que["b64"].as_str().expect("contenido"))
                    .expect("base64");
                std::fs::write(&completa, crudo).expect("archivo");
            }
        }
        for (ruta, que) in disco {
            if let Some(modo) = que["modo"].as_str() {
                let modo = u32::from_str_radix(modo, 8).expect("modo");
                permisos(&format!("{raiz}/{ruta}"), modo);
            }
        }
    }

    #[test]
    fn la_regla_es_la_misma_que_en_python() {
        let original = include_str!("../../../gestor_modelos/pesos_estado.py");
        assert!(original.contains(&format!("\nREGLA = {REGLA}\n")));
        let con = |regla: Value| Map::from_iter([("regla".to_owned(), regla)]);
        assert!(de_esta_regla(&con(Value::from(REGLA))));
        assert!(!de_esta_regla(&con(Value::from(REGLA - 1))));
        assert!(
            !de_esta_regla(&Map::new()),
            "sin regla es de una Brida anterior"
        );
    }

    #[test]
    fn cada_caso_tiene_su_respuesta() {
        let casos: Vec<Value> = serde_json::from_str(CASOS).expect("casos");
        assert!(casos.len() > 40, "faltan casos");
        for caso in &casos {
            let tmp = TempDir::nuevo("deteccion");
            let rutas = rutas_prueba(&tmp.ruta);
            let base = tmp.ruta.join("disco");
            std::fs::create_dir_all(&base).expect("disco");
            let raiz = std::fs::canonicalize(&base).expect("real");
            let raiz = raiz.to_string_lossy();
            let disco = caso["disco"].as_object().expect("disco");
            montar(&raiz, disco);
            for p in caso["preguntas"].as_array().expect("preguntas") {
                if let Some(ruta) = p["modelo"].as_str() {
                    let estado = modelo(&rutas, &format!("{raiz}/{ruta}"));
                    assert_eq!(p["estado"], estado.id(), "{}: {p}", caso["nombre"]);
                } else {
                    let carpetas: Vec<String> = p["repositorio"]
                        .as_array()
                        .expect("carpetas")
                        .iter()
                        .map(|c| format!("{raiz}/{}", c.as_str().expect("ruta")))
                        .collect();
                    let (estado, papel) = repositorio(&rutas, &carpetas);
                    assert_eq!(p["estado"], estado.id(), "{}: {p}", caso["nombre"]);
                    let papel = papel.map(Papel::id);
                    assert_eq!(p["papel"].as_str(), papel, "{}: {p}", caso["nombre"]);
                }
            }
            for (ruta, que) in disco {
                if que.get("modo").is_some() {
                    let abierta = std::fs::Permissions::from_mode(0o700);
                    std::fs::set_permissions(format!("{raiz}/{ruta}"), abierta).expect("abrir");
                }
            }
        }
    }
}
