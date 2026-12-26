//! `inventario-manifiesto --json` (`gestor_modelos/manifiesto.py`): lo instalado con su origen,
//! su revisión y su hash, para exportar e importar el inventario.
//!
//! Solo se responde la forma exacta de la línea; cualquier otra la atiende el original. El sobre
//! sale con las claves y los valores de Python, y una excepción del original se informa por su
//! nombre, como hace su `except`. Se deriva antes de imprimir nada cuando el original haría algo
//! que esta versión no hace (relanzar el recálculo del índice de Civitai) o cuando solo él
//! reproduce el resultado (JSON que `serde_json` no lee igual, nombres que no son UTF-8, enlaces
//! en ciclo).

mod recursos;
pub(super) use super::recursos_locales::normpath;

use std::collections::BTreeMap;
use std::process::ExitCode;
use std::time::{SystemTime, UNIX_EPOCH};

use brida_nucleo::estado::Fallo;
use brida_nucleo::{RutasBrida, cache_hf, json_py, pesos_estado, util};
use regex::Regex;
use serde_json::{Map, Value};

use super::recursos_locales::{
    self, Corte, Inventario, Paso, base_de, es_carpeta, es_hex, texto_o_vacio, unir,
};
use super::{arrancar, responder};
use crate::py;

/// La versión del contrato del sobre.
const VERSION_CONTRATO: i64 = 1;
/// El tope de entradas del manifiesto (`MAX_ENTRADAS`).
const MAX_ENTRADAS: usize = 2000;
/// Las extensiones de pesos de una instantánea (`actualizaciones.PESOS`).
const PESOS: [&str; 6] = [".safetensors", ".gguf", ".bin", ".pt", ".pth", ".ckpt"];
/// Edad máxima del índice de lo instalado antes de que el original lo recalcule (`MAX_EDAD_S`).
const MAX_EDAD_S: f64 = 600.0;
/// Un recálculo lanzado hace menos de esto no se vuelve a lanzar (`RELANZAR_S`).
const RELANZAR_S: f64 = 60.0;

/// La clave con que `_de_recursos` descarta lo ya visto: repo, revisión y archivo.
type Clave = (String, String, Value);

/// Responde `inventario-manifiesto --json` o declina (`None`) antes de tocar nada.
pub(super) fn ejecutar(argumentos: &[String]) -> Option<ExitCode> {
    if argumentos.get(1..) != Some(&["--json".to_owned()][..]) {
        return None;
    }
    let rutas = arrancar(argumentos)?;
    let respuesta = Inventario::de(&rutas).and_then(|inv| sobre(&inv).map_err(|_| Fallo::Original));
    responder(&rutas, respuesta)
}

/// `manifiesto.manifiesto()`: el sobre completo, con `error` lleno si el original lanzaría.
fn sobre(inv: &Inventario<'_>) -> Paso<Map<String, Value>> {
    let generado = jiff::ZonedDateTime::now()
        .strftime("%Y-%m-%dT%H:%M:%S%z")
        .to_string();
    let (manifiesto, sin_origen, error) = match contenido(inv) {
        Ok((manifiesto, sin_origen)) => (manifiesto, sin_origen, Value::Null),
        Err(Corte::Excepcion(nombre)) => {
            let mut error = Map::new();
            error.insert("codigo".to_owned(), Value::from("manifiesto"));
            let mensaje = format!("no se pudo leer el inventario ({nombre})");
            error.insert("mensaje".to_owned(), Value::from(mensaje));
            (Vec::new(), Vec::new(), Value::Object(error))
        }
        Err(Corte::Derivar) => return Err(Corte::Derivar),
    };
    let mut red = Map::new();
    red.insert("usa".to_owned(), Value::Bool(false));
    let mut sobre = Map::new();
    sobre.insert("version_contrato".to_owned(), Value::from(VERSION_CONTRATO));
    sobre.insert("generado".to_owned(), Value::from(generado));
    sobre.insert("manifiesto".to_owned(), Value::Array(manifiesto));
    sobre.insert("sin_origen".to_owned(), Value::Array(sin_origen));
    sobre.insert("red".to_owned(), Value::Object(red));
    sobre.insert("lee_llavero".to_owned(), Value::Bool(false));
    sobre.insert("error".to_owned(), error);
    Ok(sobre)
}

/// El cuerpo del `try` del original: catálogo, fichas de Civitai y recursos, en ese orden.
fn contenido(inv: &Inventario<'_>) -> Paso<(Vec<Value>, Vec<Value>)> {
    let catalogo = py::leer_json(inv.rutas().catalogo())?;
    let (de_cat, sin_origen) = de_catalogo(inv, catalogo.as_ref())?;
    let mut vistos: Vec<Clave> = de_cat
        .iter()
        .map(|e| (e.texto("id"), e.texto("revision"), Value::Null))
        .collect();
    let civitai = de_civitai(inv, &indice_instalados(inv.rutas())?);
    let encontrados = recursos_locales::recursos(inv)?;
    let de_rec = recursos::de_recursos(inv, &encontrados, &mut vistos)?;
    let mut manifiesto: Vec<Value> = de_cat
        .into_iter()
        .chain(civitai)
        .chain(de_rec)
        .map(Entrada::json)
        .collect();
    manifiesto.truncate(MAX_ENTRADAS);
    Ok((manifiesto, sin_origen))
}

/// Una entrada del manifiesto (`_entrada`): las doce claves en su orden.
pub(super) struct Entrada(Map<String, Value>);

impl Entrada {
    /// `_entrada(origen, ident, revision, sha, motor)` con los campos aditivos vacíos.
    pub(super) fn nueva(
        origen: &str,
        id: &str,
        revision: &str,
        hash: Option<String>,
        motor: Option<String>,
    ) -> Self {
        let mut m = Map::new();
        m.insert("origen".to_owned(), Value::from(origen));
        m.insert("id".to_owned(), Value::from(id));
        m.insert("revision".to_owned(), Value::from(revision));
        m.insert("hash".to_owned(), opcional(hash));
        m.insert("motor".to_owned(), opcional(motor));
        for clave in [
            "catalogo_id",
            "nombre",
            "tipo",
            "archivo",
            "bytes",
            "hash_fuente",
        ] {
            m.insert(clave.to_owned(), Value::Null);
        }
        m.insert("archivos".to_owned(), Value::Array(Vec::new()));
        Self(m)
    }

    /// Fija un campo aditivo (`**extra`), que conserva su lugar en el orden de las claves.
    pub(super) fn con(mut self, clave: &str, valor: Value) -> Self {
        self.0.insert(clave.to_owned(), valor);
        self
    }

    fn texto(&self, clave: &str) -> String {
        self.0
            .get(clave)
            .and_then(Value::as_str)
            .unwrap_or_default()
            .to_owned()
    }

    fn json(self) -> Value {
        Value::Object(self.0)
    }
}

/// `None` → `null`; un texto, tal cual.
pub(super) fn opcional(texto: Option<String>) -> Value {
    texto.map_or(Value::Null, Value::from)
}

/// `_texto(v, tope)`: solo textos; sin caracteres de control, sin espacios en los extremos y
/// cortado a `tope` caracteres; `None` si no queda nada.
pub(super) fn texto(valor: Option<&Value>, tope: usize) -> Option<String> {
    texto_str(valor?.as_str()?, tope)
}

/// `_texto` sobre un texto ya extraído.
pub(super) fn texto_str(valor: &str, tope: usize) -> Option<String> {
    let limpio: String = valor.chars().filter(|c| *c >= ' ').collect();
    let recortado: String = limpio
        .trim_matches(py::espacio)
        .chars()
        .take(tope)
        .collect();
    (!recortado.is_empty()).then_some(recortado)
}

/// `RE_REPO.fullmatch(texto)`: `org/nombre` en ASCII, con los topes de longitud.
pub(super) fn es_repo(texto: &str) -> bool {
    let palabra = |c: char| c.is_ascii_alphanumeric() || matches!(c, '_' | '.' | '-');
    let Some((org, nombre)) = texto.split_once('/') else {
        return false;
    };
    let mut cabeza = org.chars();
    cabeza.next().is_some_and(|c| c.is_ascii_alphanumeric())
        && org.len() <= 96
        && cabeza.all(palabra)
        && (1..=95).contains(&nombre.len())
        && nombre.chars().all(palabra)
}

// ---------------------------------------------------------------------------------------------
// Catálogo
// ---------------------------------------------------------------------------------------------

/// `_de_catalogo(util.leer_json(CATALOGO, {}) or {})`: los modelos de chat con repo y commit de
/// HF, y aparte los que no tienen origen.
fn de_catalogo(inv: &Inventario<'_>, catalogo: Option<&Value>) -> Paso<(Vec<Entrada>, Vec<Value>)> {
    let (mut sal, mut sin) = (Vec::new(), Vec::new());
    let Some(Value::Object(catalogo)) = catalogo else {
        return Ok((sal, sin));
    };
    let ordenado: BTreeMap<&String, &Value> = catalogo.iter().collect();
    for (ident, spec) in ordenado {
        let Value::Object(spec) = spec else {
            continue;
        };
        let nombre = texto(spec.get("nombre"), 200).or_else(|| texto_str(ident, 200));
        let origen =
            hf_de(inv, spec)?.filter(|(repo, commit, _)| es_repo(repo) && es_hex(commit, 40));
        let Some((repo, commit, carpeta)) = origen else {
            let mut fila = Map::new();
            fila.insert("id".to_owned(), opcional(texto_str(ident, 200)));
            fila.insert("nombre".to_owned(), opcional(nombre));
            let motivo = "sin repo ni commit de Hugging Face conocidos";
            fila.insert("motivo".to_owned(), Value::from(motivo));
            sin.push(Value::Object(fila));
            continue;
        };
        let archivos = archivos_de(pesos_locales(inv, carpeta.as_deref())?);
        let unico = (archivos.len() == 1).then(|| archivos[0]["sha256"].clone());
        let (hash, fuente) = match unico {
            Some(Value::String(sha)) => (Some(sha), "blob LFS de la caché de HF"),
            _ if archivos.is_empty() => (None, "la instantánea local no está o no tiene pesos"),
            _ => (None, "varios archivos de pesos: ver archivos[]"),
        };
        let motor = texto(spec.get("motor_elegido"), 80).or_else(|| texto(spec.get("motor"), 80));
        sal.push(
            Entrada::nueva("hf", &repo, &commit, hash, motor)
                .con("catalogo_id", opcional(texto_str(ident, 200)))
                .con("nombre", opcional(nombre))
                .con("tipo", Value::from("chat"))
                .con("hash_fuente", Value::from(fuente))
                .con("archivos", Value::Array(archivos)),
        );
    }
    Ok((sal, sin))
}

/// `actualizaciones._hf_de(spec)`: (repo, commit, carpeta de la instantánea local).
fn hf_de(
    inv: &Inventario<'_>,
    spec: &Map<String, Value>,
) -> Paso<Option<(String, String, Option<String>)>> {
    static RE_SNAPSHOT: std::sync::OnceLock<Option<Regex>> = std::sync::OnceLock::new();
    let re = RE_SNAPSHOT.get_or_init(|| {
        Regex::new(
            r"/models--([A-Za-z0-9][\w.-]{0,95})--([\w.-]{1,95})/snapshots/([0-9a-f]{40})(?:/|$)",
        )
        .ok()
    });
    let re = re.as_ref().ok_or(Corte::Derivar)?;
    let vacio = Map::new();
    let od = spec
        .get("origen_descarga")
        .and_then(Value::as_object)
        .unwrap_or(&vacio);
    let ruta = texto_o_vacio(spec.get("ruta"));
    // `\w` de Python y el de `regex` no coinciden fuera de ASCII (marcas, `No`, `Pc`).
    if !ruta.is_ascii() && ruta.contains("models--") {
        return Err(Corte::Derivar);
    }
    let encontrado = re.captures(&ruta);
    let mut carpeta = encontrado
        .as_ref()
        .and_then(|c| c.get(0))
        .map(|m| ruta[..m.end()].trim_end_matches('/').to_owned());
    let fuente = od.get("fuente").and_then(Value::as_str);
    let commit = texto_o_vacio(od.get("commit"));
    if matches!(fuente, Some("huggingface" | "cache-hf-local"))
        && json_py::verdadero(od.get("repo"))
        && es_hex(&commit, 40)
    {
        let repo = py::texto_de(od.get("repo"));
        if carpeta.is_none() {
            let candidata = unir(
                &unir(
                    &unir(inv.hub(), &format!("models--{}", repo.replace('/', "--"))),
                    "snapshots",
                ),
                &commit,
            );
            carpeta = (!inv.inaccesible(&candidata) && es_carpeta(&candidata)).then_some(candidata);
        }
        return Ok(Some((repo, commit, carpeta)));
    }
    Ok(encontrado.map(|c| {
        let grupo = |i| c.get(i).map_or("", |m| m.as_str());
        (
            format!("{}/{}", grupo(1), grupo(2)),
            grupo(3).to_owned(),
            carpeta,
        )
    }))
}

/// `actualizaciones._pesos_locales(carpeta)`: {archivo de pesos: sha256 del blob} de una
/// instantánea, recorrida con `os.walk` sin seguir los enlaces a carpetas.
pub(super) fn pesos_locales(
    inv: &Inventario<'_>,
    carpeta: Option<&str>,
) -> Paso<BTreeMap<String, Option<String>>> {
    let mut sal = BTreeMap::new();
    let Some(carpeta) = carpeta.filter(|c| !c.is_empty()) else {
        return Ok(sal);
    };
    if inv.inaccesible(carpeta) || !es_carpeta(carpeta) {
        return Ok(sal);
    }
    recorrer_pesos(carpeta, "", &mut sal)?;
    Ok(sal)
}

fn recorrer_pesos(
    actual: &str,
    relativa: &str,
    sal: &mut BTreeMap<String, Option<String>>,
) -> Paso<()> {
    // `os.walk` calla los errores al listar: esa carpeta no aporta nada.
    let Ok(entradas) = std::fs::read_dir(actual) else {
        return Ok(());
    };
    let mut carpetas = Vec::new();
    for entrada in entradas.flatten() {
        let nombre = entrada
            .file_name()
            .into_string()
            .map_err(|_| Corte::Derivar)?;
        let ruta = unir(actual, &nombre);
        let rel = if relativa.is_empty() {
            nombre.clone()
        } else {
            format!("{relativa}/{nombre}")
        };
        if es_carpeta(&ruta) {
            let enlace = std::fs::symlink_metadata(&ruta).is_ok_and(|m| m.file_type().is_symlink());
            if !enlace {
                carpetas.push((ruta, rel));
            }
            continue;
        }
        let bajo = nombre.to_lowercase();
        if !PESOS.iter().any(|p| bajo.ends_with(p)) {
            continue;
        }
        sal.insert(rel, cache_hf::sha256_de(&ruta));
    }
    for (ruta, rel) in carpetas {
        recorrer_pesos(&ruta, &rel, sal)?;
    }
    Ok(())
}

/// `[{"ruta": _texto(r, 500), "sha256": s si es un sha}, …][:50]`, ya en orden.
pub(super) fn archivos_de(pesos: BTreeMap<String, Option<String>>) -> Vec<Value> {
    pesos
        .into_iter()
        .take(50)
        .map(|(ruta, sha)| {
            let mut fila = Map::new();
            fila.insert("ruta".to_owned(), opcional(texto_str(&ruta, 500)));
            fila.insert("sha256".to_owned(), opcional(sha));
            Value::Object(fila)
        })
        .collect()
}

// ---------------------------------------------------------------------------------------------
// Civitai
// ---------------------------------------------------------------------------------------------

/// `indice_instalados.leer()`: las fichas del índice si está fresco. Si el original relanzaría
/// el recálculo en segundo plano (índice viejo, parcial o ausente, sin un lanzamiento reciente),
/// se deriva: ese efecto es suyo.
fn indice_instalados(rutas: &RutasBrida) -> Paso<Vec<Value>> {
    let archivo = rutas.estado("indice-instalados.json");
    let leido = py::leer_json(&archivo)?;
    let valido = match &leido {
        Some(Value::Object(d))
            if json_py::igual_a_uno(d.get("version"))
                && d.get("sidecars").is_some_and(Value::is_array) =>
        {
            // Lo hizo otra versión de Brida con otra regla: se rehace antes de contestar, y eso es del original.
            if !pesos_estado::de_esta_regla(d) {
                return Err(Corte::Derivar);
            }
            Some(d)
        }
        _ => None,
    };
    let ahora = segundos(SystemTime::now());
    let fresco = match valido {
        None => false,
        // De una versión anterior: le faltan los modelos de origen y hay que rehacerlo.
        Some(d) if !d.get("origenes").is_some_and(Value::is_object) => false,
        Some(d) => {
            let marca = match d.get("_t") {
                v if !json_py::verdadero(v) => 0.0,
                Some(Value::Number(n)) => n.as_f64().ok_or(Corte::Derivar)?,
                Some(Value::Bool(_)) => 1.0,
                // `float(texto)` acepta números escritos con espacios, signos o `inf`.
                Some(Value::String(_)) => return Err(Corte::Derivar),
                _ => return Err(Corte::Excepcion("TypeError")),
            };
            util::reciente(marca, MAX_EDAD_S, ahora) && !json_py::verdadero(d.get("parcial"))
        }
    };
    if !fresco {
        let lanzado = std::fs::metadata(format!("{archivo}.lanzado"))
            .and_then(|m| m.modified())
            .is_ok_and(|t| util::reciente(segundos(t), RELANZAR_S, ahora));
        if !lanzado {
            return Err(Corte::Derivar);
        }
    }
    Ok(valido
        .and_then(|d| d.get("sidecars"))
        .and_then(Value::as_array)
        .cloned()
        .unwrap_or_default())
}

fn segundos(t: SystemTime) -> f64 {
    t.duration_since(UNIX_EPOCH)
        .map_or(0.0, |d| d.as_secs_f64())
}

/// `_de_civitai(sidecars)`: una entrada por ficha de Civitai del índice.
fn de_civitai(inv: &Inventario<'_>, sidecars: &[Value]) -> Vec<Entrada> {
    const SUFIJO: &str = ".civitai.json";
    let imagen = inv.imagen();
    let imagen_real = util::realpath(imagen);
    let mut sal = Vec::new();
    for sc in sidecars {
        let Value::Object(sc) = sc else {
            continue;
        };
        // Sin su modelo y su versión no dice cuál es: las demás fichas se listan igual.
        let (Some(modelo), Some(version)) = (sc.get("modelo_id"), sc.get("version_id")) else {
            continue;
        };
        let sha = texto_o_vacio(sc.get("sha256")).to_lowercase();
        let ruta = texto_o_vacio(sc.get("_ruta"));
        let archivo = ruta
            .strip_suffix(SUFIJO)
            .map(|resto| base_de(resto).to_owned());
        let motor = (ruta.starts_with(&format!("{imagen_real}/"))
            || ruta.starts_with(&format!("{imagen}/")))
        .then(|| "comfyui".to_owned());
        let valido = es_hex(&sha, 64);
        let nombre = texto(sc.get("nombre"), 200)
            .or_else(|| archivo.as_deref().and_then(|a| texto_str(a, 200)));
        let fuente = if valido {
            "sidecar de Civitai"
        } else {
            "el sidecar no trae sha256"
        };
        sal.push(
            Entrada::nueva(
                "civitai",
                &py::texto_de(Some(modelo)),
                &py::texto_de(Some(version)),
                valido.then_some(sha),
                motor,
            )
            .con("nombre", opcional(nombre))
            .con("tipo", opcional(texto(sc.get("tipo"), 40)))
            .con(
                "archivo",
                opcional(archivo.as_deref().and_then(|a| texto_str(a, 300))),
            )
            .con("hash_fuente", Value::from(fuente)),
        );
    }
    sal
}
