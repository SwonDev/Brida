//! `generar.recursos()`: los recursos de generación que hay en local, con la ficha que publica el
//! original. Lo usan el manifiesto y el contrato de `generar-recursos`.
//!
//! Cada recurso es el `dict` del original con sus claves en el mismo orden: los pesos de
//! `imagen` (uno por archivo real), los repos Flux de la caché de HF para `MFLUX`, los pesos de
//! vídeo que la caché aún no enlaza y los repos de mlx-audio. Lo que solo el original resuelve
//! igual deriva: nombres que no son ASCII imprimible (`NFKC` y `casefold` no tienen equivalente
//! exacto aquí), cabeceras de `.safetensors` raras, enlaces en ciclo y JSON que `serde_json` no lee
//! como `json.loads`. Una excepción del original se informa por su nombre ([`Corte::Excepcion`]).

mod familia;
mod procedencia;
pub(in crate::app) use procedencia::de_id_hf;

use std::collections::{BTreeSet, HashMap};

use brida_nucleo::estado::Fallo;
use brida_nucleo::motores::catalogo;
use brida_nucleo::{RutasBrida, almacenamiento, cache_hf, json_py, montajes, pesos_estado, util};
use serde_json::{Map, Value, json};

pub(in crate::app) use familia::{cuantizacion, es_peso_de_difusion, raiz_nombre};
pub(in crate::app) use procedencia::{normpath, procedencia};

use super::commonpath;
use crate::py;

/// Un recurso: el `dict` del original, con sus claves en orden.
pub(in crate::app) type Recurso = Map<String, Value>;

/// Por qué se corta el recorrido: la excepción con que el original llena `error`, o la
/// derivación al original.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(in crate::app) enum Corte {
    /// `type(e).__name__` de la excepción que el original captura.
    Excepcion(&'static str),
    /// Solo el original reproduce el resultado.
    Derivar,
}

impl From<Fallo> for Corte {
    fn from(_: Fallo) -> Self {
        Self::Derivar
    }
}

pub(in crate::app) type Paso<T> = Result<T, Corte>;

/// Las extensiones de los pesos de `imagen` (`generar.EXTENSIONES`).
const EXTENSIONES: [&str; 2] = [".safetensors", ".gguf"];
/// Lo que la caché de HF tiene sin enlazar en `imagen` (`CARPETAS_CACHE_VIDEO`).
const CARPETAS_CACHE_VIDEO: [&str; 3] = ["diffusion_models", "text_encoders", "vae"];
/// Nombres que no dicen qué modelo es (`_NOMBRES_DE_ARCHIVO_GENERICOS`).
const GENERICOS: [&str; 8] = [
    "model",
    "modelo",
    "models",
    "weights",
    "pesos",
    "checkpoint",
    "diffusion",
    "unet",
];
/// Las marcas de la ficha de Civitai, en su orden.
const MARCAS: [&str; 3] = ["minor", "poi", "nsfw"];
/// `generar.KOKORO_IDIOMAS`, ya ordenados.
const KOKORO_IDIOMAS: [&str; 5] = ["e", "f", "h", "i", "p"];
const PHONON_VOCES_45: [&str; 9] = [
    "Tilly", "Reuben", "Sterling", "Russell", "Toby", "Harper", "Marlowe", "Brooklyn", "Freya",
];
const PHONON_IDIOMAS_MULTILINGUE: [&str; 5] = ["en", "fr", "de", "es", "pt"];

/// Las raíces y las sondas que el recorrido consulta, ya resueltas.
pub(in crate::app) struct Inventario<'a> {
    rutas: &'a RutasBrida,
    home: &'a str,
    cwd: &'a str,
    imagen: String,
}

impl<'a> Inventario<'a> {
    /// Con más de una biblioteca, `Fallo::Original`: las recorre `bibliotecas.py`.
    pub(in crate::app) fn de(rutas: &'a RutasBrida) -> Result<Self, Fallo> {
        if almacenamiento::hay_otras_bibliotecas(rutas) {
            return Err(Fallo::Original);
        }
        let entorno = rutas.entorno();
        Ok(Self {
            rutas,
            home: entorno.home_para_expandir(),
            cwd: entorno.cwd(),
            imagen: rutas.imagen(),
        })
    }

    pub(in crate::app) fn rutas(&self) -> &RutasBrida {
        self.rutas
    }

    /// `rutas.IMAGEN`.
    pub(in crate::app) fn imagen(&self) -> &str {
        &self.imagen
    }

    /// `rutas.HF_HUB`.
    pub(in crate::app) fn hub(&self) -> &str {
        self.rutas.hf_hub()
    }

    /// `almacenamiento_config.inaccesible(ruta)`: mirarla obligaría a tocar un montaje que no
    /// responde.
    pub(in crate::app) fn inaccesible(&self, ruta: &str) -> bool {
        montajes::inaccesible(ruta, self.home, self.cwd)
    }

    /// `rutas.dentro_nvme(ruta)`: la ruta resuelta cuelga de la biblioteca o de la caché de modelos
    /// elegida (en una prueba, también del espacio de pruebas, nunca de la carpeta de la prueba).
    pub(in crate::app) fn dentro_nvme(&self, ruta: &str) -> bool {
        if self.inaccesible(ruta) {
            return false;
        }
        let real = util::realpath(ruta);
        let mut raices: Vec<String> = [self.rutas.nvme(), self.rutas.hf_hub()]
            .into_iter()
            .filter(|raiz| !self.inaccesible(raiz))
            .map(util::realpath)
            .collect();
        if let Some(prueba) = self.rutas.prueba() {
            let prueba = util::realpath(prueba);
            if commonpath(&real, &prueba) == prueba {
                return false;
            }
            raices.push(util::realpath(self.rutas.nvme_pruebas()));
        }
        raices.iter().any(|raiz| commonpath(&real, raiz) == *raiz)
    }

    /// `os.path.join(rutas.IMAGEN, id)`: el archivo que se lee de un recurso enlazado.
    pub(in crate::app) fn ruta_real_de(&self, r: &Recurso) -> String {
        match r.get("ruta_real") {
            Some(Value::String(ruta)) if !ruta.is_empty() => ruta.clone(),
            _ => unir(&self.imagen, &texto_o_vacio(r.get("id"))),
        }
    }
}

// ---------------------------------------------------------------------------------------------
// Rutas y textos
// ---------------------------------------------------------------------------------------------

/// `os.path.join(base, parte)` con una parte relativa.
pub(in crate::app) fn unir(base: &str, parte: &str) -> String {
    if base.is_empty() || base.ends_with('/') {
        format!("{base}{parte}")
    } else {
        format!("{base}/{parte}")
    }
}

/// `os.path.basename`.
pub(in crate::app) fn base_de(ruta: &str) -> &str {
    ruta.rsplit('/').next().unwrap_or(ruta)
}

/// `os.path.isdir`, que sigue los enlaces.
pub(in crate::app) fn es_carpeta(ruta: &str) -> bool {
    std::fs::metadata(ruta).is_ok_and(|m| m.is_dir())
}

/// `os.path.isfile`, que sigue los enlaces.
pub(in crate::app) fn es_archivo(ruta: &str) -> bool {
    std::fs::metadata(ruta).is_ok_and(|m| m.is_file())
}

/// `sorted(os.listdir(ruta))` de una carpeta que el original lista sin protegerse: un nombre que
/// no es UTF-8 o una carpeta que no se deja listar los resuelve el original.
pub(in crate::app) fn listar(ruta: &str) -> Paso<Vec<String>> {
    let mut nombres = Vec::new();
    for entrada in std::fs::read_dir(ruta).map_err(|_| Corte::Derivar)? {
        let entrada = entrada.map_err(|_| Corte::Derivar)?;
        nombres.push(
            entrada
                .file_name()
                .into_string()
                .map_err(|_| Corte::Derivar)?,
        );
    }
    nombres.sort();
    Ok(nombres)
}

/// `sorted(os.listdir(ruta)) if os.path.isdir(ruta) else []`.
pub(in crate::app) fn listar_si_carpeta(ruta: &str) -> Paso<Vec<String>> {
    if es_carpeta(ruta) {
        listar(ruta)
    } else {
        Ok(Vec::new())
    }
}

/// `[0-9a-f]{n}` en minúsculas y de longitud exacta.
pub(in crate::app) fn es_hex(texto: &str, largo: usize) -> bool {
    texto.len() == largo
        && texto
            .bytes()
            .all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f'))
}

/// `str(valor or "")`.
pub(in crate::app) fn texto_o_vacio(valor: Option<&Value>) -> String {
    if json_py::verdadero(valor) {
        py::texto_de(valor)
    } else {
        String::new()
    }
}

/// Un nombre que el original pasa por `NFKC`, `casefold`, `lower` o expresiones con `\s` y `$`:
/// solo en ASCII imprimible se comportan igual aquí; fuera, deriva.
pub(in crate::app) fn ascii(texto: &str) -> Paso<&str> {
    if texto.bytes().all(|b| (b' '..=b'~').contains(&b)) {
        Ok(texto)
    } else {
        Err(Corte::Derivar)
    }
}

/// `util.leer_json(ruta, {}) or {}`: el objeto de un archivo, vacío si trae otra cosa.
pub(in crate::app) fn objeto_de(ruta: &str) -> Paso<Map<String, Value>> {
    Ok(match py::leer_json(ruta)? {
        Some(Value::Object(m)) => m,
        _ => Map::new(),
    })
}

/// `valor or {}` usado con `.get`: un valor veraz que no es objeto es el `AttributeError` del
/// original.
pub(in crate::app) fn como_objeto(valor: Option<&Value>) -> Paso<Map<String, Value>> {
    match valor {
        Some(Value::Object(m)) => Ok(m.clone()),
        Some(v) if json_py::verdadero(Some(v)) => Err(Corte::Excepcion("AttributeError")),
        _ => Ok(Map::new()),
    }
}

/// `os.path.getsize`, con la excepción del original si no se puede.
fn tamano(ruta: &str) -> Paso<i64> {
    match std::fs::metadata(ruta) {
        Ok(m) => i64::try_from(m.len()).map_err(|_| Corte::Derivar),
        Err(e) => Err(excepcion_de(&e)),
    }
}

/// El nombre de la excepción de Python para un error de `os.stat`.
fn excepcion_de(error: &std::io::Error) -> Corte {
    const ELOOP: i32 = 62;
    match error.kind() {
        std::io::ErrorKind::NotFound => Corte::Excepcion("FileNotFoundError"),
        std::io::ErrorKind::PermissionDenied => Corte::Excepcion("PermissionError"),
        _ if error.raw_os_error() == Some(ELOOP) => Corte::Excepcion("OSError"),
        _ => Corte::Derivar,
    }
}

// ---------------------------------------------------------------------------------------------
// El recorrido
// ---------------------------------------------------------------------------------------------

/// El desempate de dos rutas al mismo peso: ficha con nombre, repo de HF, base, sha, palabras
/// de activación y nombre propio.
type Prioridad = (bool, bool, bool, bool, usize, bool);

/// Los pesos de `imagen` ya vistos por su archivo real: posición en la lista y prioridad.
type PorReal = HashMap<String, (usize, Prioridad)>;

/// `generar.recursos()`: lo de `imagen` (uno por peso real), los repos Flux de la caché para
/// `MFLUX`, los pesos de vídeo sin enlazar, los repos de mlx-audio y ACE Music, en ese orden.
pub(in crate::app) fn recursos(inv: &Inventario<'_>) -> Paso<Vec<Recurso>> {
    let mut res = Vec::new();
    let mut por_real = PorReal::new();
    let raiz = inv.imagen();
    if !inv.inaccesible(raiz) && es_carpeta(raiz) {
        let mut pila = vec![util::realpath(raiz)];
        recorrer_imagen(inv, raiz, "", &mut pila, &mut res, &mut por_real)?;
    }
    let hub = inv.hub();
    let hub_vivo = !inv.inaccesible(hub) && es_carpeta(hub);
    if hub_vivo {
        flux(hub, &mut res)?;
    }
    let ya_enlazados: BTreeSet<String> = por_real.into_keys().collect();
    let mut ids: BTreeSet<String> = res.iter().map(|r| texto_o_vacio(r.get("id"))).collect();
    if hub_vivo {
        cache_video(inv, hub, &ya_enlazados, &mut ids, &mut res)?;
        audio(hub, &mut res)?;
        ace_music(inv, hub, &mut res)?;
    }
    // Uno cortado o al que le falta una parte no se puede usar: ofrecerlo acabaría en un error a mitad de la creación.
    res.retain(|r| pesos_estado::sin_danos(inv.rutas(), &donde(hub, r)));
    Ok(res)
}

/// `_donde(r)`: el archivo de un recurso o, si es un repositorio entero, la carpeta de su revisión.
fn donde(hub: &str, r: &Recurso) -> String {
    match de_id_hf(&texto_o_vacio(r.get("id"))) {
        Some((repo, revision)) => {
            format!(
                "{hub}/models--{}/snapshots/{revision}",
                repo.replace('/', "--")
            )
        }
        None => texto_o_vacio(r.get("ruta_real")),
    }
}

/// `generar.recursos_audio(rutas.HF_HUB)`: los repos de la caché que sirve mlx-audio (y
/// Parakeet), sin mirar un almacenamiento que no responde.
pub(in crate::app) fn recursos_audio(inv: &Inventario<'_>) -> Paso<Vec<Recurso>> {
    let mut res = Vec::new();
    let hub = inv.hub();
    if !inv.inaccesible(hub) && es_carpeta(hub) {
        audio(hub, &mut res)?;
    }
    Ok(res)
}

/// `os.walk(IMAGEN, followlinks=True)`: carpetas y archivos ordenados y sin los ocultos; los
/// archivos de una carpeta antes que sus subcarpetas. Un enlace a una carpeta antecesora haría
/// que el original diera vueltas hasta el tope de la ruta: eso lo resuelve él.
fn recorrer_imagen(
    inv: &Inventario<'_>,
    actual: &str,
    relativa: &str,
    pila: &mut Vec<String>,
    res: &mut Vec<Recurso>,
    por_real: &mut PorReal,
) -> Paso<()> {
    let Ok(entradas) = std::fs::read_dir(actual) else {
        return Ok(());
    };
    let (mut carpetas, mut archivos) = (Vec::new(), Vec::new());
    for entrada in entradas.flatten() {
        let nombre = entrada
            .file_name()
            .into_string()
            .map_err(|_| Corte::Derivar)?;
        if nombre.starts_with('.') {
            continue;
        }
        if es_carpeta(&unir(actual, &nombre)) {
            carpetas.push(nombre);
        } else {
            archivos.push(nombre);
        }
    }
    carpetas.sort();
    archivos.sort();
    let rel = |nombre: &str| {
        if relativa.is_empty() {
            nombre.to_owned()
        } else {
            format!("{relativa}/{nombre}")
        }
    };
    for nombre in archivos {
        let bajo = nombre.to_lowercase();
        if EXTENSIONES.iter().any(|e| bajo.ends_with(e)) {
            let ruta = unir(actual, &nombre);
            de_imagen(inv, &ruta, &nombre, &rel(&nombre), res, por_real)?;
        }
    }
    for nombre in carpetas {
        let ruta = unir(actual, &nombre);
        let destino = util::realpath(&ruta);
        if pila.contains(&destino) {
            return Err(Corte::Derivar);
        }
        pila.push(destino);
        recorrer_imagen(inv, &ruta, &rel(&nombre), pila, res, por_real)?;
        pila.pop();
    }
    Ok(())
}

/// El recurso de un peso de `imagen`, desempatado con los que apuntan al mismo archivo real.
fn de_imagen(
    inv: &Inventario<'_>,
    ruta: &str,
    nombre: &str,
    relativa: &str,
    res: &mut Vec<Recurso>,
    por_real: &mut PorReal,
) -> Paso<()> {
    let real = util::realpath(ruta);
    if !inv.dentro_nvme(&real) || !es_archivo(&real) {
        return Ok(());
    }
    ascii(relativa)?;
    let carpeta = relativa.split('/').next().unwrap_or(relativa).to_owned();
    let ficha = objeto_de(&format!("{ruta}.civitai.json"))?;
    let hf = objeto_de(&format!("{ruta}.hf.json"))?;
    let sha = match texto_o_vacio(ficha.get("sha256")) {
        s if s.is_empty() => cache_hf::sha256_de(ruta).map(Value::from),
        s => Some(Value::from(ascii(&s)?.to_ascii_lowercase())),
    };
    // `ficha.baseModel or hf.baseModel or hf.base_model or hf.base or None`: el sidecar de HF
    // solo cuenta si la ficha no trae base.
    let base = match ficha.get("baseModel") {
        Some(b) if json_py::verdadero(Some(b)) => b.clone(),
        _ => ["baseModel", "base_model", "base"]
            .iter()
            .find_map(|k| hf.get(*k).filter(|v| json_py::verdadero(Some(v))))
            .cloned()
            .unwrap_or(Value::Null),
    };
    let con_base = json_py::verdadero(Some(&base));
    let (familia, familia_fuente) = if carpeta == "upscale_models" {
        (
            Some("upscaler".to_owned()),
            con_base.then_some("base_civitai"),
        )
    } else {
        familia::de_peso(&base, nombre, ruta)?
    };
    let espejo = |clave: &str| -> Paso<Value> {
        Ok(como_objeto(ficha.get("espejo"))?
            .get(clave)
            .cloned()
            .unwrap_or(Value::Null))
    };
    let repo = match hf.get("repo") {
        Some(r) if json_py::verdadero(Some(r)) => r.clone(),
        _ => match espejo("repo")? {
            r if json_py::verdadero(Some(&r)) => r,
            _ => cache_hf::repo_de(ruta).map_or(Value::Null, Value::from),
        },
    };
    let nombre_visible = nombre_visible(nombre, &ficha, &hf, &carpeta);
    let bytes = tamano(&real)?;
    let revision = match hf.get("revision") {
        Some(r) if json_py::verdadero(Some(r)) => r.clone(),
        _ => espejo("commit")?,
    };
    let marcas: Map<String, Value> = MARCAS
        .iter()
        .map(|k| {
            (
                (*k).to_owned(),
                Value::Bool(json_py::verdadero(ficha.get(*k))),
            )
        })
        .collect();
    let verificado = !(json_py::verdadero(ficha.get("sin_verificar"))
        || (ficha.is_empty() && procedencia::civitai_en_hf(ruta)?));
    let palabras = palabras_trigger(&ficha, &hf)?;
    let base_modelo = base_modelo(familia.as_deref(), &repo)?;
    let prioridad = (
        json_py::verdadero(ficha.get("nombre")),
        json_py::verdadero(hf.get("repo")),
        con_base,
        sha.is_some(),
        palabras.len(),
        nombre_visible.as_str() != Some(nombre),
    );
    let mut recurso = registro(json!({
        "id": relativa, "carpeta": carpeta, "motor": "comfyui", "nombre": nombre_visible,
        "archivo": nombre, "bytes": bytes, "sha256": sha, "base": base, "familia": familia,
        "familia_fuente": familia_fuente, "origen": origen(&ficha, &hf, relativa),
        "repo": repo, "revision": revision, "marcas": marcas, "verificado": verificado,
        "palabras": palabras, "enlazado": true, "ruta_real": ruta, "base_modelo": base_modelo,
    }))?;
    if carpeta == "loras" {
        recurso.extend(metadatos_lora(&ficha, &hf));
    }
    desempatar(res, por_real, real, prioridad, recurso);
    Ok(())
}

/// Varias rutas al mismo peso son una sola entrada, la más informativa (en empate, la primera);
/// quien pierde cede su repo y su revisión. `normcase` es la identidad aquí.
fn desempatar(
    res: &mut Vec<Recurso>,
    por_real: &mut PorReal,
    real: String,
    prioridad: Prioridad,
    mut recurso: Recurso,
) {
    let Some((indice, anterior)) = por_real.get(&real).copied() else {
        por_real.insert(real, (res.len(), prioridad));
        res.push(recurso);
        return;
    };
    let previo = &mut res[indice];
    let (ganador, perdedor) = if prioridad > anterior {
        (&mut recurso, &*previo)
    } else {
        (previo, &recurso)
    };
    for campo in ["repo", "revision"] {
        if !json_py::verdadero(ganador.get(campo)) {
            let cedido = perdedor.get(campo).cloned().unwrap_or(Value::Null);
            ganador.insert(campo.to_owned(), cedido);
        }
    }
    if prioridad > anterior {
        res[indice] = recurso;
        por_real.insert(real, (indice, prioridad));
    }
}

/// `generar._nombre_visible`: el nombre de la ficha; sin ella, el del repo de HF cuando un peso
/// principal no se nombra a sí mismo; si no, el archivo.
fn nombre_visible(
    archivo: &str,
    ficha: &Map<String, Value>,
    hf: &Map<String, Value>,
    carpeta: &str,
) -> Value {
    if let Some(nombre) = ficha.get("nombre").filter(|n| json_py::verdadero(Some(n))) {
        return nombre.clone();
    }
    let tallo = sin_extension(archivo);
    let clave = tallo.trim_matches(py::espacio).to_lowercase();
    let generico = tallo.chars().count() <= 3 || GENERICOS.contains(&clave.as_str());
    if !matches!(carpeta, "checkpoints" | "diffusion_models") || !generico {
        return Value::from(archivo);
    }
    let repo = texto_o_vacio(hf.get("repo"));
    let repo = repo
        .rsplit('/')
        .next()
        .unwrap_or_default()
        .trim_matches(py::espacio);
    Value::from(if repo.is_empty() { archivo } else { repo })
}

/// `os.path.splitext(nombre)[0]`: los puntos iniciales no cuentan como extensión.
fn sin_extension(nombre: &str) -> &str {
    match nombre.rfind('.') {
        Some(i) if nombre[..i].chars().any(|c| c != '.') => &nombre[..i],
        _ => nombre,
    }
}

/// `generar._origen_recurso`: el origen que declara la ficha; la existencia de la ficha de
/// Civitai no convierte en Civitai una ficha de HF.
fn origen(ficha: &Map<String, Value>, hf: &Map<String, Value>, relativa: &str) -> &'static str {
    match texto_o_vacio(ficha.get("origen")).to_lowercase().as_str() {
        "hf" | "huggingface" => "huggingface",
        "civitai" | "civitai.com" => "civitai",
        _ if !ficha.is_empty() => "civitai",
        _ if !hf.is_empty() || relativa.split('/').any(|p| p == "huggingface") => "huggingface",
        _ => "local",
    }
}

/// `generar._palabras_trigger`: las palabras de activación distintas que declara, hasta 20.
/// `casefold` solo coincide con `to_lowercase` en ASCII; fuera, se deriva.
fn palabras_trigger(ficha: &Map<String, Value>, hf: &Map<String, Value>) -> Paso<Vec<Value>> {
    let fuente = [
        ficha.get("trainedWords"),
        hf.get("trainedWords"),
        hf.get("palabras"),
        hf.get("trigger_words"),
    ]
    .into_iter()
    .flatten()
    .find(|v| json_py::verdadero(Some(v)));
    let mut salida = Vec::new();
    let Some(Value::Array(lista)) = fuente else {
        return Ok(salida);
    };
    let mut vistas = BTreeSet::new();
    for bruto in lista.iter().filter_map(Value::as_str) {
        let palabra: String = bruto.trim_matches(py::espacio).chars().take(80).collect();
        if !palabra.is_ascii() {
            return Err(Corte::Derivar);
        }
        if !palabra.is_empty() && vistas.insert(palabra.to_ascii_lowercase()) {
            salida.push(Value::from(palabra));
        }
        if salida.len() == 20 {
            break;
        }
    }
    Ok(salida)
}

/// `generar._metadatos_lora`: lo que la ficha declara de la `LoRA`; nunca se deduce del nombre.
fn metadatos_lora(ficha: &Map<String, Value>, hf: &Map<String, Value>) -> Map<String, Value> {
    let fichas = [ficha, hf];
    let real = |claves: &[&str], minimo: f64, maximo: f64| -> Value {
        numero_sidecar(&fichas, claves, |n| {
            n.as_f64()
                .filter(|f| (minimo..=maximo).contains(f))
                .map(Value::from)
        })
    };
    let pasos = numero_sidecar(
        &fichas,
        &[
            "pasos_sugeridos",
            "recommended_steps",
            "recommendedSteps",
            "steps",
        ],
        |n| {
            n.as_i64()
                .filter(|e| (1..=200).contains(e))
                .map(Value::from)
        },
    );
    let aceleradora = ["aceleradora", "accelerator"]
        .iter()
        .find_map(|clave| {
            fichas
                .iter()
                .find_map(|f| f.get(*clave).filter(|v| v.is_boolean()))
        })
        .cloned()
        .unwrap_or(Value::Null);
    let mut sal = Map::new();
    sal.insert(
        "peso_recomendado".to_owned(),
        real(
            &[
                "peso_recomendado",
                "recommended_weight",
                "recommendedWeight",
                "strength_model",
                "weight",
            ],
            -2.0,
            2.0,
        ),
    );
    sal.insert(
        "peso_clip_recomendado".to_owned(),
        real(
            &[
                "peso_clip_recomendado",
                "recommended_clip_weight",
                "recommendedClipWeight",
                "strength_clip",
                "clip_weight",
            ],
            -2.0,
            2.0,
        ),
    );
    sal.insert("aceleradora".to_owned(), aceleradora);
    sal.insert("pasos_sugeridos".to_owned(), pasos);
    sal.insert(
        "cfg_sugerido".to_owned(),
        real(
            &["cfg_sugerido", "recommended_cfg", "recommendedCfg", "cfg"],
            -2.0,
            20.0,
        ),
    );
    sal
}

/// `generar._numero_sidecar`: el primer número (no booleano) que `acepta`, ficha por ficha y
/// clave por clave.
fn numero_sidecar(
    fichas: &[&Map<String, Value>],
    claves: &[&str],
    acepta: impl Fn(&serde_json::Number) -> Option<Value>,
) -> Value {
    fichas
        .iter()
        .flat_map(|f| claves.iter().filter_map(|c| f.get(*c)))
        .find_map(|v| match v {
            Value::Number(n) => acepta(n),
            _ => None,
        })
        .unwrap_or(Value::Null)
}

/// `generar._base_modelo`: un `DiT` con la firma de `MiniMax` H3 que no sale de un repo de
/// `MiniMax` H3 es un ajuste suyo. `repo.lower()` sobre algo que no es texto es el
/// `AttributeError` del original.
fn base_modelo(familia: Option<&str>, repo: &Value) -> Paso<Value> {
    if familia != Some("h3") || !json_py::verdadero(Some(repo)) {
        return Ok(Value::Null);
    }
    let Value::String(repo) = repo else {
        return Err(Corte::Excepcion("AttributeError"));
    };
    let propio = ascii(repo)?
        .to_ascii_lowercase()
        .replace('_', "-")
        .contains("minimax-h3");
    Ok(if propio {
        Value::Null
    } else {
        Value::from("MiniMax H3")
    })
}

/// El objeto de un `json!` ya escrito como objeto.
fn registro(valor: Value) -> Paso<Recurso> {
    match valor {
        Value::Object(m) => Ok(m),
        _ => Err(Corte::Derivar),
    }
}

/// Las marcas de un recurso de la caché, que nunca trae ficha.
fn sin_marcas() -> Value {
    json!({"minor": false, "poi": false, "nsfw": false})
}

/// Los repos Flux de la caché de HF guardados por componentes, para `MFLUX`.
fn flux(hub: &str, res: &mut Vec<Recurso>) -> Paso<()> {
    for carpeta in listar(hub)? {
        let Some(repo) = carpeta.strip_prefix("models--") else {
            continue;
        };
        if !carpeta.to_lowercase().contains("flux") {
            continue;
        }
        let repo = ascii(repo)?.replacen("--", "/", 1);
        let snaps = unir(&unir(hub, &carpeta), "snapshots");
        for rev in listar_si_carpeta(&snaps)? {
            let snap = unir(&snaps, &rev);
            if !es_hex(&rev, 40) || !por_componentes(&snap) {
                continue;
            }
            let total = total_bytes(&snap)?;
            let ficha = json!({
                "id": format!("hf:{repo}@{rev}"), "carpeta": "huggingface", "motor": "mflux",
                "nombre": repo, "archivo": null, "bytes": total, "sha256": null, "revision": rev,
                "base": null, "familia": familia::de_repo_flux(&repo)?, "origen": "huggingface",
                "marcas": sin_marcas(), "palabras": [], "verificado": true,
            });
            res.push(registro(ficha)?);
        }
    }
    Ok(())
}

/// `generar._recursos_ace_music`: las instantáneas completas de ACE Music v1 Flash en la caché, con
/// la licencia que el registro pide aceptar.
fn ace_music(inv: &Inventario<'_>, hub: &str, res: &mut Vec<Recurso>) -> Paso<()> {
    const REPO: &str = "ACE-Music/ACE-Music-V1-Flash";
    const COMPONENTES: [&str; 4] = ["lm", "drafter", "dit", "decoder"];
    let carpeta = format!("models--{}", REPO.replace('/', "--"));
    let snaps = unir(&unir(hub, &carpeta), "snapshots");
    if !es_carpeta(&snaps) {
        return Ok(());
    }
    let (licencia, licencia_url) = licencia_de_pesos(inv, "acemusic", REPO)?;
    for rev in listar(&snaps)? {
        let snap = unir(&snaps, &rev);
        if !es_hex(&rev, 40)
            || !es_archivo(&unir(&snap, "config.json"))
            || !COMPONENTES.iter().all(|c| es_carpeta(&unir(&snap, c)))
        {
            continue;
        }
        let ficha = json!({
            "id": format!("hf:{REPO}@{rev}"), "carpeta": "huggingface", "motor": "acemusic",
            "nombre": "ACE Music v1 Flash", "archivo": null, "bytes": total_bytes(&snap)?,
            "sha256": null, "revision": rev, "base": null, "familia": "ace_music_flash",
            "origen": "huggingface", "repo": REPO, "marcas": sin_marcas(), "palabras": [],
            "verificado": true, "licencia": licencia, "licencia_url": licencia_url,
        });
        res.push(registro(ficha)?);
    }
    Ok(())
}

/// Nombre y URL de la licencia (`requiere_aceptacion_local`) de los pesos de `repo` en el registro
/// de motores; `None` en lo que falte. Un registro con otra forma lo resuelve el original.
fn licencia_de_pesos(
    inv: &Inventario<'_>,
    motor: &str,
    repo: &str,
) -> Paso<(Option<String>, Option<String>)> {
    let registro = catalogo::registro(inv.rutas()).map_err(|_| Corte::Derivar)?;
    let pesos = match registro.get(motor).and_then(|m| m.get("pesos")) {
        Some(Value::Array(pesos)) => pesos.as_slice(),
        v if !json_py::verdadero(v) => &[],
        _ => return Err(Corte::Derivar),
    };
    let ficha = pesos
        .iter()
        .filter(|p| p.get("repo").and_then(Value::as_str) == Some(repo))
        .find_map(|p| p.get("requiere_aceptacion_local")?.as_object());
    let campo = |clave: &str| {
        Some(texto_o_vacio(ficha.and_then(|f| f.get(clave)))).filter(|t| !t.is_empty())
    };
    Ok((campo("nombre"), campo("url")))
}

/// `generar._es_repo_por_componentes`: diffusers (`model_index.json`) o `MFLUX` (`transformer/`
/// y `vae/`).
fn por_componentes(snap: &str) -> bool {
    es_archivo(&unir(snap, "model_index.json"))
        || (es_carpeta(&unir(snap, "transformer")) && es_carpeta(&unir(snap, "vae")))
}

/// `sum(os.path.getsize(…) for … in os.walk(snap, followlinks=True))`: `os.walk` calla los
/// errores al listar, `getsize` no.
fn total_bytes(snap: &str) -> Paso<i64> {
    let mut pila = vec![util::realpath(snap)];
    sumar(snap, &mut pila)
}

fn sumar(carpeta: &str, pila: &mut Vec<String>) -> Paso<i64> {
    let Ok(entradas) = std::fs::read_dir(carpeta) else {
        return Ok(0);
    };
    let (mut total, mut carpetas) = (0_i64, Vec::new());
    for entrada in entradas.flatten() {
        let nombre = entrada
            .file_name()
            .into_string()
            .map_err(|_| Corte::Derivar)?;
        let ruta = unir(carpeta, &nombre);
        if es_carpeta(&ruta) {
            carpetas.push(ruta);
        } else {
            total = total.checked_add(tamano(&ruta)?).ok_or(Corte::Derivar)?;
        }
    }
    for ruta in carpetas {
        let real = util::realpath(&ruta);
        if pila.contains(&real) {
            return Err(Corte::Derivar);
        }
        pila.push(real);
        let parcial = sumar(&ruta, pila)?;
        pila.pop();
        total = total.checked_add(parcial).ok_or(Corte::Derivar)?;
    }
    Ok(total)
}

/// `generar._revisiones_de_cache`: las revisiones que apuntan `refs/`; sin ninguna válida, todas.
fn revisiones(carpeta_repo: &str, snaps: &str) -> Paso<Vec<String>> {
    let refs = unir(carpeta_repo, "refs");
    let mut apuntadas = BTreeSet::new();
    if es_carpeta(&refs) {
        for nombre in listar(&refs)? {
            let Some(rev) = leer_ref(&unir(&refs, &nombre))? else {
                continue;
            };
            if es_hex(&rev, 40) && es_carpeta(&unir(snaps, &rev)) {
                apuntadas.insert(rev);
            }
        }
    }
    if apuntadas.is_empty() {
        listar_si_carpeta(snaps)
    } else {
        Ok(apuntadas.into_iter().collect())
    }
}

/// `open(ruta, encoding="utf-8").read(64).strip()`; `None` si no se abre (`OSError`). Un
/// contenido que no es UTF-8 tumba el original con `UnicodeDecodeError`: se le deriva.
fn leer_ref(ruta: &str) -> Paso<Option<String>> {
    const BLOQUE: usize = 8192;
    let Ok(datos) = std::fs::read(ruta) else {
        return Ok(None);
    };
    let corte = &datos[..datos.len().min(BLOQUE)];
    let texto = match std::str::from_utf8(corte) {
        Ok(t) => t,
        Err(e) if e.error_len().is_none() && datos.len() > BLOQUE => {
            std::str::from_utf8(&corte[..e.valid_up_to()]).map_err(|_| Corte::Derivar)?
        }
        Err(_) => return Err(Corte::Derivar),
    };
    let texto = texto.replace("\r\n", "\n").replace('\r', "\n");
    let leido: String = texto.chars().take(64).collect();
    Ok(Some(leido.trim_matches(py::espacio).to_owned()))
}

/// `generar._recursos_cache_video`: los pesos de difusión, VAE y codificador de la caché de HF
/// que `imagen` aún no enlaza.
fn cache_video(
    inv: &Inventario<'_>,
    hub: &str,
    ya_enlazados: &BTreeSet<String>,
    ids: &mut BTreeSet<String>,
    res: &mut Vec<Recurso>,
) -> Paso<()> {
    for carpeta_repo in listar(hub)? {
        let Some(repo) = carpeta_repo.strip_prefix("models--") else {
            continue;
        };
        let repo = repo.replacen("--", "/", 1);
        let base_repo = unir(hub, &carpeta_repo);
        let snaps = unir(&base_repo, "snapshots");
        for rev in revisiones(&base_repo, &snaps)? {
            let snap = unir(&snaps, &rev);
            if !es_hex(&rev, 40) || por_componentes(&snap) {
                continue;
            }
            for raiz in [snap.clone(), unir(&snap, "split_files")] {
                for carpeta in CARPETAS_CACHE_VIDEO {
                    let dir_c = unir(&raiz, carpeta);
                    for nombre in listar_si_carpeta(&dir_c)? {
                        let bajo = nombre.to_lowercase();
                        if nombre.starts_with('.')
                            || ![".safetensors", ".sft"].iter().any(|e| bajo.ends_with(e))
                        {
                            continue;
                        }
                        let ruta = unir(&dir_c, &nombre);
                        let real = util::realpath(&ruta);
                        let id = format!("{carpeta}/huggingface/{nombre}");
                        if ya_enlazados.contains(&real)
                            || ids.contains(&id)
                            || !es_archivo(&real)
                            || !inv.dentro_nvme(&real)
                        {
                            continue;
                        }
                        ascii(&id)?;
                        let sha = cache_hf::sha256_de(&ruta);
                        let (familia, familia_fuente) =
                            familia::de_peso(&Value::Null, &nombre, &ruta)?;
                        ids.insert(id.clone());
                        let repo_valor = Value::from(repo.as_str());
                        let ficha = json!({
                            "id": id, "carpeta": carpeta, "motor": "comfyui", "nombre": nombre,
                            "archivo": nombre, "bytes": tamano(&real)?, "sha256": sha,
                            "base": null,
                            "base_modelo": base_modelo(familia.as_deref(), &repo_valor)?,
                            "familia": familia, "familia_fuente": familia_fuente,
                            "origen": "huggingface", "repo": repo, "revision": rev,
                            "marcas": sin_marcas(), "verificado": sha.is_some(), "palabras": [],
                            "enlazado": false, "ruta_real": ruta,
                        });
                        res.push(registro(ficha)?);
                    }
                }
            }
        }
    }
    Ok(())
}

/// `generar.recursos_audio`: los repos que sirve mlx-audio (y Parakeet), por su `config.json`,
/// con sus voces e idiomas.
fn audio(hub: &str, res: &mut Vec<Recurso>) -> Paso<()> {
    for carpeta in listar(hub)? {
        let Some(repo) = carpeta.strip_prefix("models--") else {
            continue;
        };
        let repo = repo.replacen("--", "/", 1);
        let snaps = unir(&unir(hub, &carpeta), "snapshots");
        for rev in listar_si_carpeta(&snaps)? {
            let snap = unir(&snaps, &rev);
            let config = if es_hex(&rev, 40) {
                py::leer_json(&unir(&snap, "config.json"))?
            } else {
                None
            };
            let Some(Value::Object(config)) = config else {
                continue;
            };
            let mut motor = "mlx-audio";
            let familia = match familia_audio(&config, &repo) {
                Some(f) => f,
                None if repo.to_lowercase().contains("parakeet")
                    && es_archivo(&unir(&snap, "model.safetensors")) =>
                {
                    motor = "parakeet-mlx";
                    "parakeet".to_owned()
                }
                None => continue,
            };
            if !listar(&snap)?.iter().any(|n| n.ends_with(".safetensors")) {
                continue;
            }
            ascii(&repo)?;
            let (voces, idiomas) = voces_e_idiomas(&config, &familia, &repo, &snap)?;
            let total = total_bytes(&snap)?;
            let ficha = json!({
                "id": format!("hf:{repo}@{rev}"), "carpeta": "huggingface", "motor": motor,
                "nombre": repo, "archivo": null, "bytes": total, "sha256": null, "revision": rev,
                "base": null, "familia": familia, "origen": "huggingface", "marcas": sin_marcas(),
                "palabras": [], "verificado": true, "voces": voces, "idiomas": idiomas,
            });
            res.push(registro(ficha)?);
        }
    }
    Ok(())
}

/// `generar.familia_audio`.
fn familia_audio(config: &Map<String, Value>, repo: &str) -> Option<String> {
    let tipo = texto_o_vacio(config.get("model_type"));
    match tipo.as_str() {
        "qwen3_tts" => match texto_o_vacio(config.get("tts_model_type")).as_str() {
            "custom_voice" => Some("qwen3_tts_custom".to_owned()),
            "base" => Some("qwen3_tts_base".to_owned()),
            _ => None,
        },
        // El alineador forzado declara el mismo tipo, pero no transcribe.
        "qwen3_asr" => {
            let alineador = config
                .get("thinker_config")
                .and_then(|pensador| pensador.get("model_type"))
                .and_then(Value::as_str)
                == Some("qwen3_forced_aligner");
            (!alineador).then_some(tipo)
        }
        "cohere_asr_v2" | "voxtral_realtime" | "whisper" | "minimax_music3"
        | "gradium_phonon_tts" => Some(tipo),
        "" if config.contains_key("istftnet") && repo.to_lowercase().contains("kokoro") => {
            Some("kokoro".to_owned())
        }
        _ => None,
    }
}

/// Los hablantes e idiomas de Qwen3-TTS, las voces de Kokoro o las opciones de Phonon.
fn voces_e_idiomas(
    config: &Map<String, Value>,
    familia: &str,
    repo: &str,
    snap: &str,
) -> Paso<(Value, Value)> {
    let (mut voces, mut idiomas) = (Vec::new(), Vec::new());
    if familia.starts_with("qwen3_tts") {
        let talker = como_objeto(config.get("talker_config"))?;
        if familia == "qwen3_tts_custom" {
            voces = ordenados(talker.get("spk_id"))?;
        }
        idiomas.push(Value::from("auto"));
        idiomas.extend(sin_guion_bajo(talker.get("codec_language_id"))?);
    }
    if familia == "kokoro" {
        let mut nombres: Vec<String> = listar_si_carpeta(&unir(snap, "voices"))?
            .iter()
            .filter_map(|n| n.strip_suffix(".safetensors").map(str::to_owned))
            .collect();
        nombres.sort();
        voces = nombres.into_iter().map(Value::from).collect();
        idiomas = KOKORO_IDIOMAS.iter().map(|i| Value::from(*i)).collect();
    }
    if familia == "gradium_phonon_tts" {
        let nombre = repo.rsplit('/').next().unwrap_or(repo).to_lowercase();
        voces = voces_phonon(config, &nombre);
        idiomas = if nombre == "phonon-40m-multilingual" {
            PHONON_IDIOMAS_MULTILINGUE
                .iter()
                .map(|idioma| Value::from(*idioma))
                .collect()
        } else {
            idioma_phonon(&nombre)
                .into_iter()
                .map(Value::from)
                .collect()
        };
    }
    Ok((Value::Array(voces), Value::Array(idiomas)))
}

/// Usa primero las voces declaradas por el snapshot; los nombres fijos solo son respaldo.
fn voces_phonon(config: &Map<String, Value>, repo: &str) -> Vec<Value> {
    let nombres = match config.get("voice_name") {
        Some(Value::Object(tabla)) => tabla.keys().cloned().collect::<Vec<_>>(),
        Some(Value::Array(tabla)) => tabla
            .iter()
            .filter_map(Value::as_str)
            .map(str::to_owned)
            .collect(),
        _ => Vec::new(),
    };
    let nombres: BTreeSet<String> = nombres
        .into_iter()
        .filter(|nombre| {
            nombre.chars().count() <= 80
                && !nombre
                    .chars()
                    .any(|caracter| caracter <= '\u{1f}' || caracter == '\u{7f}')
        })
        .map(|nombre| nombre.trim().to_owned())
        .filter(|nombre| !nombre.is_empty())
        .collect();
    if !nombres.is_empty() {
        return nombres.into_iter().map(Value::from).collect();
    }
    if repo == "phonon-4.5m-en-9voices" {
        PHONON_VOCES_45
            .iter()
            .map(|voz| Value::from(*voz))
            .collect()
    } else {
        vec![Value::from("default")]
    }
}

/// El nombre del snapshot determina los idiomas de los modelos Phonon monolingües.
fn idioma_phonon(nombre: &str) -> Option<String> {
    let (_, resto) = nombre.split_once("phonon-")?;
    let fin_modelo = resto.find("m-")?;
    let tamano = &resto[..fin_modelo];
    if tamano.is_empty() || !tamano.chars().all(|c| c.is_ascii_digit() || c == '.') {
        return None;
    }
    let idioma_y_sufijo = &resto[fin_modelo + 2..];
    let idioma = idioma_y_sufijo.get(..2)?;
    if !idioma.bytes().all(|b| b.is_ascii_lowercase()) {
        return None;
    }
    let sufijo = &idioma_y_sufijo[2..];
    (sufijo.is_empty() || sufijo.starts_with('-')).then(|| idioma.to_owned())
}

/// `sorted(valor or {})`: las claves de un objeto, las letras de un texto o una lista de textos,
/// ordenadas. Otras listas, cuyo orden o cuya excepción solo da el original, derivan.
fn ordenados(valor: Option<&Value>) -> Paso<Vec<Value>> {
    let mut textos: Vec<String> = match valor {
        v if !json_py::verdadero(v) => Vec::new(),
        Some(Value::Object(m)) => m.keys().cloned().collect(),
        Some(Value::String(s)) => s.chars().map(String::from).collect(),
        Some(Value::Array(a)) if a.len() <= 1 => return Ok(a.clone()),
        Some(Value::Array(a)) => a
            .iter()
            .map(|v| v.as_str().map(str::to_owned).ok_or(Corte::Derivar))
            .collect::<Paso<_>>()?,
        _ => return Err(Corte::Excepcion("TypeError")),
    };
    textos.sort();
    Ok(textos.into_iter().map(Value::from).collect())
}

/// `[i for i in (valor or {}) if "_" not in i]`: las claves de un objeto, las letras de un texto o
/// los elementos de una lista (`in` mira dentro de un texto, una lista o las claves de un objeto, y
/// sobre lo demás lanza).
fn sin_guion_bajo(valor: Option<&Value>) -> Paso<Vec<Value>> {
    let elementos: Vec<Value> = match valor {
        v if !json_py::verdadero(v) => Vec::new(),
        Some(Value::Object(m)) => m.keys().cloned().map(Value::from).collect(),
        Some(Value::String(s)) => s.chars().map(|c| Value::from(c.to_string())).collect(),
        Some(Value::Array(a)) => a.clone(),
        _ => return Err(Corte::Excepcion("TypeError")),
    };
    let mut sal = Vec::new();
    for i in elementos {
        let con_guion = match &i {
            Value::String(s) => s.contains('_'),
            Value::Array(a) => a.contains(&Value::from("_")),
            Value::Object(m) => m.contains_key("_"),
            _ => return Err(Corte::Excepcion("TypeError")),
        };
        if !con_guion {
            sal.push(i);
        }
    }
    Ok(sal)
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn la_extension_ignora_los_puntos_iniciales() {
        assert_eq!(
            sin_extension("modelo.safetensors"),
            "modelo",
            "una extensión"
        );
        assert_eq!(sin_extension(".oculto"), ".oculto", "solo un punto inicial");
        assert_eq!(sin_extension("..a"), "..a", "puntos iniciales");
        assert_eq!(sin_extension("a.b.c"), "a.b", "la última extensión");
    }

    #[test]
    fn los_numeros_de_la_ficha_de_una_lora() {
        let ficha = json!({"weight": 1, "strength_clip": true, "clip_weight": 3.0, "steps": 2.0,
                           "recommendedSteps": 30, "cfg": 25, "recommended_cfg": -1});
        let hf = json!({"accelerator": false, "aceleradora": "si"});
        let (Value::Object(ficha), Value::Object(hf)) = (ficha, hf) else {
            return;
        };
        let m = metadatos_lora(&ficha, &hf);
        assert_eq!(
            Value::Object(m),
            json!({"peso_recomendado": 1.0, "peso_clip_recomendado": null, "aceleradora": false,
                   "pasos_sugeridos": 30, "cfg_sugerido": -1.0}),
            "un entero vale como real, un booleano no cuenta y el rango se respeta"
        );
    }

    #[test]
    fn las_voces_y_los_idiomas_ordenados_como_python() {
        assert_eq!(
            ordenados(Some(&json!({"b": 1, "a": 2}))),
            Ok(vec![json!("a"), json!("b")]),
            "las claves de un objeto"
        );
        assert_eq!(
            ordenados(Some(&json!("ba"))),
            Ok(vec![json!("a"), json!("b")]),
            "las letras de un texto"
        );
        assert_eq!(
            ordenados(Some(&json!([3]))),
            Ok(vec![json!(3)]),
            "un solo elemento"
        );
        assert_eq!(
            ordenados(Some(&json!([2, 1]))),
            Err(Corte::Derivar),
            "números"
        );
        assert_eq!(
            ordenados(Some(&json!(5))),
            Err(Corte::Excepcion("TypeError")),
            "un número no se ordena"
        );
        assert_eq!(
            sin_guion_bajo(Some(&json!(["es", "es_mx", 1]))),
            Err(Corte::Excepcion("TypeError")),
            "`in` sobre un número"
        );
        assert_eq!(
            sin_guion_bajo(Some(&json!({"es": 1, "zh_tw": 2}))),
            Ok(vec![json!("es")]),
            "sin dialectos"
        );
        assert_eq!(
            sin_guion_bajo(Some(&json!(["es", ["x"], ["_"], {"_": 1}, {"a": 1}]))),
            Ok(vec![json!("es"), json!(["x"]), json!({"a": 1})]),
            "`in` dentro de listas y objetos"
        );
    }
}
