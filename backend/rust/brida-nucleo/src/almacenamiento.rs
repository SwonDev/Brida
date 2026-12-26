//! Configuración del almacenamiento de Brida (`almacenamiento.json`) y las raíces que se derivan de
//! ella, como `almacenamiento_config.py`: sin rutas por defecto y con fallo cerrado. Un volumen solo
//! se acepta si el que está montado en su ruta es el declarado (UUID del volumen).

use std::os::unix::fs::MetadataExt as _;
use std::path::Path;

use serde_json::{Map, Value};

use crate::Error;
use crate::RutasBrida;
use crate::entorno::Entorno;
use crate::idioma;
use crate::json_py;
use crate::montajes;
use crate::posix;
use crate::rutas::NVME_NO_MONTADO;
use crate::sistema;

/// Carpeta de Brida en el volumen de sistema.
const CARPETA_EN_SISTEMA: &str = "Brida";
/// Subcarpeta de modelos.
const SUBCARPETA_MODELOS: &str = "AI";
/// Subcarpeta de datos.
const SUBCARPETA_DATOS: &str = "Datos";

/// Ruta del `almacenamiento.json`: `BRIDA_ALMACENAMIENTO_CONFIG` o `~/.config/brida/…`.
pub fn ruta_configuracion(entorno: &Entorno) -> String {
    match entorno.var_no_vacia("BRIDA_ALMACENAMIENTO_CONFIG") {
        Some(indicada) => posix::normalizar_pathlib(&entorno.expandir(indicada)),
        None => posix::normalizar_pathlib(&posix::unir(
            &entorno.expandir("~"),
            &[".config", "brida", "almacenamiento.json"],
        )),
    }
}

/// `cargar()`: la configuración si es un objeto con `version == 1`; si no, vacía.
pub fn cargar(entorno: &Entorno) -> Map<String, Value> {
    let Ok(texto) = std::fs::read_to_string(ruta_configuracion(entorno)) else {
        return Map::new();
    };
    match serde_json::from_str::<Value>(&texto) {
        Ok(Value::Object(mapa)) if json_py::igual_a_uno(mapa.get("version")) => mapa,
        _ => Map::new(),
    }
}

/// `protegerDiscoInterno` es exactamente `true`.
pub fn protege_disco_interno(config: &Map<String, Value>) -> bool {
    config.get("protegerDiscoInterno") == Some(&Value::Bool(true))
}

/// Si el troncal configurado es un volumen de red (`red:…`). Solo lee la configuración.
pub fn troncal_de_red(config: &Map<String, Value>) -> bool {
    config
        .get("troncal")
        .and_then(|t| t.get("uuid"))
        .and_then(Value::as_str)
        .is_some_and(|uuid| uuid.to_lowercase().starts_with("red:"))
}

fn normalizada(texto: &str) -> Option<String> {
    let limpio = texto.trim();
    if limpio.is_empty() {
        return None;
    }
    let ruta = posix::normalizar(limpio);
    ruta.starts_with('/').then_some(ruta)
}

fn cuelga_de_la_raiz_del_sistema(ruta: &str) -> bool {
    ruta == "/" || posix::directorio(ruta) == "/"
}

/// `(carpeta escribible del volumen, si es el volumen de sistema)`.
fn escribible_y_sistema(raiz_volumen: Option<&str>, carpeta: &str) -> (Option<String>, bool) {
    let Some(raiz) = raiz_volumen.and_then(normalizada) else {
        return (None, false);
    };
    if raiz == "/" {
        return match normalizada(carpeta) {
            Some(casa) if !cuelga_de_la_raiz_del_sistema(&casa) => (Some(casa), true),
            _ => (None, true),
        };
    }
    if cuelga_de_la_raiz_del_sistema(&raiz) {
        return (None, false);
    }
    (Some(raiz), false)
}

/// Raíz de modelos (`<volumen>/AI`, o `<casa>/Brida/AI` en el volumen de sistema). `carpeta` es la
/// carpeta personal de la cuenta.
pub fn raiz_modelos(raiz_volumen: Option<&str>, carpeta: &str) -> Option<String> {
    let (base, sistema) = escribible_y_sistema(raiz_volumen, carpeta);
    let base = base?;
    let destino = if sistema {
        posix::unir(&base, &[CARPETA_EN_SISTEMA, SUBCARPETA_MODELOS])
    } else {
        posix::unir(&base, &[SUBCARPETA_MODELOS])
    };
    (!cuelga_de_la_raiz_del_sistema(&destino)).then_some(destino)
}

/// Si hay modelos fuera de la biblioteca vigente y su caché: en una biblioteca que se quedó en su
/// sitio al cambiar de almacén, o en la caché del almacén cuando se eligió otra. Quien lista o abre
/// modelos declina entonces: las recorre `gestor_modelos/bibliotecas.py`, que es el lector único.
pub fn hay_otras_bibliotecas(rutas: &RutasBrida) -> bool {
    let entorno = rutas.entorno();
    let declaradas = match cargar(entorno).get("adicionales") {
        Some(Value::Array(adicionales)) => adicionales
            .iter()
            .any(|a| json_py::verdadero(a.get("bibliotecas"))),
        _ => false,
    };
    let cache_del_almacen = posix::unir(rutas.nvme(), &["huggingface", "hub"]);
    declaradas
        || raiz_modelos(Some("/"), entorno.home_para_expandir()).is_some_and(|de_este_mac| {
            montajes::comparable(&de_este_mac) != montajes::comparable(rutas.nvme())
                && posix::es_directorio(&de_este_mac)
        })
        || (cache_del_almacen != rutas.hf_hub()
            && (montajes::inaccesible(
                &cache_del_almacen,
                entorno.home_para_expandir(),
                entorno.cwd(),
            ) || posix::es_directorio(&cache_del_almacen)))
}

/// Datos propios de Brida en el volumen: `<carpeta escribible>/Brida/Datos`.
pub fn raiz_datos(raiz_volumen: Option<&str>, carpeta: &str) -> Option<String> {
    let (base, _) = escribible_y_sistema(raiz_volumen, carpeta);
    let destino = posix::unir(&base?, &[CARPETA_EN_SISTEMA, SUBCARPETA_DATOS]);
    (!cuelga_de_la_raiz_del_sistema(&destino)).then_some(destino)
}

/// Variables de almacenamiento que se derivan de una raíz de modelos, en el orden del original.
pub type VariablesAlmacenamiento = Vec<(&'static str, String)>;

/// `rutas_entorno(raiz, raices={"hf_hub": hf_hub})`: las variables de la raíz de modelos `raiz`,
/// con `HF_HUB_CACHE` en `hf_hub` si es una ruta absoluta. Vacías si `raiz` no lo es.
pub fn rutas_entorno_de(raiz: &str, hf_hub: Option<&str>) -> VariablesAlmacenamiento {
    variables_de(normalizada(raiz), hf_hub.and_then(normalizada))
}

/// `rutas_entorno()`: las variables de la raíz de modelos del troncal de `almacenamiento.json` o, si
/// no se deriva, del `nvme` de `raices.json` (con su `hf_hub`). Nunca lee `rutas.env`; sin raíz,
/// vacías (fallo cerrado).
pub fn rutas_entorno(entorno: &Entorno) -> VariablesAlmacenamiento {
    let config = cargar(entorno);
    // Solo un `troncal.ruta` verdadero se mira; uno que no es un texto no da raíz.
    let troncal = match config.get("troncal") {
        Some(Value::Object(troncal)) if json_py::verdadero(troncal.get("ruta")) => raiz_modelos(
            troncal.get("ruta").and_then(Value::as_str),
            entorno.home_canonico(),
        ),
        _ => None,
    };
    if troncal.is_some() {
        // Sin `raices` explícitas, el `hf_hub` de `raices.json` no cuenta con un troncal.
        return variables_de(troncal, None);
    }
    let raices = raices_de_brida(entorno);
    let Some(nvme) = raices.get("nvme") else {
        return Vec::new();
    };
    variables_de(
        normalizada(nvme),
        raices.get("hf_hub").and_then(|h| normalizada(h)),
    )
}

/// `rutas.RAICES_CONFIG`.
fn archivo_de_raices(entorno: &Entorno) -> String {
    let carpeta = match entorno.var_no_vacia("BRIDA_CONFIG_DIR") {
        Some(indicada) => entorno.expandir(indicada),
        None => posix::unir(&entorno.expandir("~"), &[".config", "brida"]),
    };
    posix::unir(&carpeta, &["raices.json"])
}

/// `_leer_raices_brida()`: los textos no vacíos de `raices.json` (`BRIDA_CONFIG_DIR` o
/// `~/.config/brida`). Lo que no se lee o no es un objeto da un mapa vacío.
fn raices_de_brida(entorno: &Entorno) -> std::collections::HashMap<String, String> {
    let Ok(texto) = std::fs::read_to_string(archivo_de_raices(entorno)) else {
        return std::collections::HashMap::new();
    };
    let Ok(Value::Object(datos)) = serde_json::from_str::<Value>(&texto) else {
        return std::collections::HashMap::new();
    };
    datos
        .into_iter()
        .filter_map(|(clave, valor)| match valor {
            Value::String(texto) if !texto.trim().is_empty() => Some((clave, texto)),
            _ => None,
        })
        .collect()
}

/// El diccionario final de `rutas_entorno` para una raíz ya normalizada.
fn variables_de(base: Option<String>, hf_hub: Option<String>) -> VariablesAlmacenamiento {
    let Some(base) = base else {
        return Vec::new();
    };
    let limpia = base.trim_end_matches('/');
    vec![
        ("MODELOS_LOCALES", format!("{limpia}/models")),
        (
            "HF_HUB_CACHE",
            hf_hub.unwrap_or_else(|| format!("{limpia}/huggingface/hub")),
        ),
        ("HF_ASSETS_CACHE", format!("{limpia}/huggingface/assets")),
        ("HF_XET_CACHE", format!("{limpia}/huggingface/xet")),
        ("LLAMA_CACHE", format!("{limpia}/llama.cpp")),
        ("TORCH_HOME", format!("{limpia}/torch")),
        ("UV_CACHE_DIR", format!("{limpia}/cache/uv")),
    ]
}

/// Resultado de verificar un volumen declarado.
#[derive(Debug, Clone, PartialEq, Eq)]
#[non_exhaustive]
pub enum Verificacion {
    /// Montado y es el declarado.
    Conectado {
        /// Carpeta declarada, ya resuelta.
        raiz: String,
        /// Punto de montaje.
        punto: String,
    },
    /// Montado, pero su identidad, su carpeta o sus permisos no cuadran.
    SinVerificar {
        /// Punto de montaje.
        punto: String,
        /// Motivo legible.
        motivo: &'static str,
    },
    /// No está conectado.
    NoConectado {
        /// Motivo legible.
        motivo: &'static str,
    },
}

fn dispositivo(ruta: &str) -> Option<u64> {
    std::fs::metadata(ruta).ok().map(|m| m.dev())
}

/// Identificador del volumen que contiene `ruta`: `red:…` en red, el UUID en un disco.
fn uuid_del_volumen(ruta: &str) -> Option<String> {
    let propio = dispositivo(ruta)?;
    let consulta = if Some(propio) == dispositivo("/") {
        "/System/Volumes/Data"
    } else {
        ruta
    };
    let datos = sistema::statfs(Path::new(consulta));
    let tipo = datos.as_ref().map_or_default(|d| d.tipo.to_lowercase());
    match datos {
        Some(d) if ["smbfs", "nfs", "afpfs", "webdav"].contains(&tipo.as_str()) => {
            montajes::identificador_de_red(&tipo, &d.origen)
        }
        _ => sistema::uuid_del_volumen(Path::new(consulta)),
    }
}

fn es_el_volumen_esperado(ruta: &str, esperado: &str) -> bool {
    let Some(real) = uuid_del_volumen(ruta) else {
        return false;
    };
    if real.starts_with("red:") || esperado.starts_with("red:") {
        let clave = montajes::clave_de_red(&real);
        return clave.is_some() && clave == montajes::clave_de_red(esperado);
    }
    real.to_uppercase() == esperado.to_uppercase()
}

/// Sube hasta el punto de montaje de `raiz` con `ismount`, como `verificar_volumen`.
fn subir_al_montaje(raiz: &str) -> String {
    let mut cursor = raiz.to_owned();
    loop {
        let padre = posix::directorio(&cursor);
        if padre == cursor || posix::es_montaje(&cursor) {
            return cursor;
        }
        cursor = padre;
    }
}

/// `verificar_volumen`: estado de un volumen de `almacenamiento.json`.
///
/// # Errors
///
/// `NoPortado` para un volumen de red (`red:…`): su identidad TOFU (token del volumen y registro
/// de este Mac) sigue en `almacenamiento_config` de Python.
pub fn verificar_volumen(
    asignacion: Option<&Value>,
    config: &Map<String, Value>,
    entorno: &Entorno,
) -> Result<Verificacion, Error> {
    let no_conectado = |motivo| Ok(Verificacion::NoConectado { motivo });
    let Some(Value::Object(asignacion)) = asignacion else {
        return no_conectado("no está configurado");
    };
    let ruta = asignacion.get("ruta").and_then(Value::as_str);
    let identificador = asignacion.get("uuid").and_then(Value::as_str);
    let (Some(ruta), Some(identificador)) = (ruta, identificador) else {
        return no_conectado("su configuración no es válida");
    };
    if !ruta.starts_with('/') || identificador.is_empty() {
        return no_conectado("su configuración no es válida");
    }
    if !montajes::ruta_accesible(ruta) {
        return no_conectado("no responde");
    }
    let Some(raiz) = montajes::realpath_seguro(ruta, entorno.home_para_expandir(), entorno.cwd())
    else {
        return no_conectado("no está montado");
    };
    let protegido = json_py::verdadero(config.get("protegerDiscoInterno"));
    let sin_verificar = |punto: &str, motivo| {
        Ok(Verificacion::SinVerificar {
            punto: punto.to_owned(),
            motivo,
        })
    };
    if raiz == "/" {
        if protegido {
            return sin_verificar("/", "el disco del Mac está protegido");
        }
        if !es_el_volumen_esperado("/", identificador) {
            return sin_verificar("/", "no es el volumen configurado");
        }
        return Ok(Verificacion::Conectado {
            raiz: "/".to_owned(),
            punto: "/".to_owned(),
        });
    }
    let cursor = subir_al_montaje(&raiz);
    if cursor == "/" || !posix::es_montaje(&cursor) {
        return no_conectado("no está montado");
    }
    let (Some(propio), Some(del_cursor)) = (dispositivo(&raiz), dispositivo(&cursor)) else {
        return no_conectado("no está montado");
    };
    if !posix::es_directorio(&raiz) || propio != del_cursor {
        return sin_verificar(&cursor, "la carpeta configurada no está en ese volumen");
    }
    if protegido {
        let Some(del_sistema) = dispositivo("/") else {
            return no_conectado("no está montado");
        };
        if propio == del_sistema {
            return sin_verificar(&cursor, "el disco del Mac está protegido");
        }
    }
    if identificador.starts_with("red:") {
        return Err(Error::NoPortado {
            que: "la verificación TOFU de un volumen de red".to_owned(),
        });
    }
    if !es_el_volumen_esperado(&cursor, identificador) {
        if !montajes::responde_ahora(&cursor) {
            return no_conectado("no responde");
        }
        return sin_verificar(&cursor, "hay otro volumen en su lugar");
    }
    Ok(Verificacion::Conectado {
        raiz,
        punto: cursor,
    })
}

/// `raiz_troncal()`: la carpeta del troncal si está conectado y verificado.
///
/// # Errors
///
/// Los de [`verificar_volumen`].
pub fn raiz_troncal(entorno: &Entorno) -> Result<Option<String>, Error> {
    let config = cargar(entorno);
    Ok(
        match verificar_volumen(config.get("troncal"), &config, entorno)? {
            Verificacion::Conectado { raiz, .. } => Some(raiz),
            _ => None,
        },
    )
}

/// Nombre del archivo de ficha caducada de volumen (`volumen-nvme.json`).
pub const ARCHIVO_VOLUMEN_NVME: &str = "volumen-nvme.json";

/// Nombre genérico del almacenamiento de datos.
pub const NOMBRE_GENERICO: &str = "el almacenamiento de datos";

/// Nivel de confianza de una raíz resuelta contra `almacenamiento.json` (C0).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[non_exhaustive]
pub enum Confianza {
    /// Volumen declarado e identidad verificada.
    Verificada,
    /// Conflicto de identidad o volumen externo/red no declarado.
    Conflicto,
    /// Volumen no montado o ruta inválida.
    Desconectado,
    /// La sonda de almacenamiento no respondió.
    Colgado,
    /// Disco interno del Mac.
    Local,
}

impl Confianza {
    /// Texto de la confianza en el contrato JSON.
    pub const fn as_str(self) -> &'static str {
        match self {
            Self::Verificada => "verificada",
            Self::Conflicto => "conflicto",
            Self::Desconectado => "desconectado",
            Self::Colgado => "colgado",
            Self::Local => "local",
        }
    }

    /// Si se considera confiable (`verificada` o `local`).
    pub const fn es_confiable(self) -> bool {
        matches!(self, Self::Verificada | Self::Local)
    }
}

/// Identidad y confianza de una raíz (`almacenamiento_config.identidad_raiz`).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct IdentidadRaiz {
    /// Nivel de confianza resuelto.
    pub confianza: Confianza,
    /// Punto de montaje real o esperado.
    pub punto: Option<String>,
    /// Nombre visible del volumen (`None` en el disco del Mac).
    pub volumen: Option<String>,
    /// `local`, `externo` o `red`.
    pub tipo: String,
    /// Si existe una asignación declarada en `almacenamiento.json`.
    pub declarado: bool,
    /// Motivo legible cuando no es confiable.
    pub motivo: Option<String>,
}

impl IdentidadRaiz {
    /// Serializa con las mismas claves que `almacenamiento_config.identidad_raiz`.
    pub fn a_json(&self) -> Value {
        let mut mapa = Map::new();
        mapa.insert("confianza".to_owned(), Value::from(self.confianza.as_str()));
        mapa.insert(
            "punto".to_owned(),
            self.punto.clone().map_or(Value::Null, Value::String),
        );
        mapa.insert(
            "volumen".to_owned(),
            self.volumen.clone().map_or(Value::Null, Value::String),
        );
        mapa.insert("tipo".to_owned(), Value::from(self.tipo.as_str()));
        mapa.insert("declarado".to_owned(), Value::Bool(self.declarado));
        mapa.insert(
            "motivo".to_owned(),
            self.motivo.clone().map_or(Value::Null, Value::String),
        );
        Value::Object(mapa)
    }
}

struct Declaracion<'a> {
    asignacion: &'a Value,
    ruta: String,
    punto: String,
    nombre: Option<String>,
    uuid: Option<String>,
    red: bool,
}

/// `almacen_conectado(raiz)`: en un disco externo o de red exige el montaje; en el disco del Mac
/// basta con que la carpeta exista. Lo que no responde no está conectado.
#[must_use]
pub fn almacen_conectado(raiz_de_modelos: &str, home: &str, cwd: &str) -> bool {
    let volumen = posix::directorio(raiz_de_modelos);
    if !raiz_de_modelos.starts_with('/') || montajes::inaccesible(&volumen, home, cwd) {
        return false;
    }
    posix::es_montaje(&volumen)
        || montajes::realpath_seguro(raiz_de_modelos, home, cwd).is_some_and(|real| {
            let punto = volumen_de_la_ruta(&real);
            posix::es_directorio(&real) && (punto == "/" || posix::es_montaje(&punto))
        })
}

/// `_volumen_de_la_ruta`: `/Volumes/<nombre>` o `/` (el disco del Mac), solo por el texto.
pub(crate) fn volumen_de_la_ruta(ruta: &str) -> String {
    let norm = posix::normalizar(ruta);
    let partes: Vec<&str> = norm.split('/').collect();
    if let (Some(&"Volumes"), Some(&nombre)) = (partes.get(1), partes.get(2))
        && !nombre.is_empty()
    {
        return format!("/Volumes/{nombre}");
    }
    "/".to_owned()
}

fn nombre_del_punto(punto: &str) -> Option<String> {
    let limpio = punto.trim_end_matches('/');
    let nombre = posix::nombre(limpio);
    (!nombre.is_empty()).then(|| nombre.to_owned())
}

fn punto_declarado(ruta_declarada: &str) -> String {
    let norm = posix::normalizar(ruta_declarada);
    let partes: Vec<&str> = norm.split('/').collect();
    if let (Some(&"Volumes"), Some(&nombre)) = (partes.get(1), partes.get(2))
        && !nombre.is_empty()
    {
        return format!("/Volumes/{nombre}");
    }
    norm
}

fn mismo_identificador(uno: &str, otro: &str) -> bool {
    if uno.starts_with("red:") || otro.starts_with("red:") {
        let clave_uno = montajes::clave_de_red(uno);
        return clave_uno.is_some() && clave_uno == montajes::clave_de_red(otro);
    }
    uno.to_uppercase() == otro.to_uppercase()
}

fn declaraciones(config: &Map<String, Value>) -> Vec<Declaracion<'_>> {
    let mut candidatas: Vec<&Value> = Vec::new();
    if let Some(troncal) = config.get("troncal") {
        candidatas.push(troncal);
    }
    if let Some(Value::Array(lista)) = config.get("adicionales") {
        for item in lista {
            if let Some(volumen) = item.get("volumen") {
                candidatas.push(volumen);
            }
        }
    }
    let mut salida = Vec::new();
    for asignacion in candidatas {
        let Some(mapa) = asignacion.as_object() else {
            continue;
        };
        let Some(ruta) = mapa.get("ruta").and_then(Value::as_str) else {
            continue;
        };
        if !ruta.starts_with('/') {
            continue;
        }
        let punto = punto_declarado(ruta);
        let nombre = mapa
            .get("nombre")
            .and_then(Value::as_str)
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(str::to_owned)
            .or_else(|| nombre_del_punto(&punto));
        let uuid = mapa
            .get("uuid")
            .and_then(Value::as_str)
            .filter(|s| !s.is_empty())
            .map(str::to_owned);
        let red = uuid
            .as_deref()
            .is_some_and(|u| u.to_lowercase().starts_with("red:"));
        salida.push(Declaracion {
            asignacion,
            ruta: posix::normalizar(ruta),
            punto,
            nombre,
            uuid,
            red,
        });
    }
    salida
}

fn declaracion_por_punto<'a>(
    ruta: &str,
    config: &'a Map<String, Value>,
    entorno: &Entorno,
) -> Option<Declaracion<'a>> {
    let absoluta = posix::normalizar(&entorno.absoluta(&entorno.expandir(ruta)));
    let texto = montajes::comparable(&absoluta);
    // «/» es prefijo de todo, pero solo cubre el disco del Mac: nunca otro punto de montaje.
    let en_este_mac = !texto.starts_with("/volumes/")
        && montajes::montaje_de(&absoluta).is_none_or(|m| montajes::es_el_disco_del_mac(&m.punto));
    let mut elegida: Option<(usize, Declaracion<'a>)> = None;
    for declaracion in declaraciones(config) {
        let mut bases = vec![montajes::comparable(&declaracion.ruta)];
        if let (_, Some(resuelta)) = montajes::real_de_la_ruta(
            &declaracion.ruta,
            entorno.home_para_expandir(),
            entorno.cwd(),
        ) && !resuelta.is_empty()
        {
            let comp = montajes::comparable(&posix::normalizar(&resuelta));
            if !bases.contains(&comp) {
                bases.push(comp);
            }
        }
        let mejor_base = bases
            .into_iter()
            .filter(|base| base != "/" || en_este_mac)
            .filter(|base| {
                texto == *base || texto.starts_with(&format!("{}/", base.trim_end_matches('/')))
            })
            .map(|b| b.len())
            .max();
        if let Some(largo) = mejor_base
            && elegida.as_ref().is_none_or(|(prev, _)| largo > *prev)
        {
            elegida = Some((largo, declaracion));
        }
    }
    elegida.map(|(_, d)| d)
}

fn montado_en(punto_montaje: &str, punto_esperado: &str) -> bool {
    montajes::comparable(&posix::normalizar(punto_montaje))
        == montajes::comparable(&posix::normalizar(punto_esperado))
}

fn identidad_fallo_ruta(
    texto: String,
    declaracion: Option<&Declaracion<'_>>,
    mut resultado: IdentidadRaiz,
    confianza: Confianza,
    motivo: &str,
) -> IdentidadRaiz {
    let montaje = montajes::montaje_de(&texto);
    let punto = montaje
        .as_ref()
        .map(|m| m.punto.clone())
        .or_else(|| resultado.punto.clone())
        .unwrap_or(texto);
    let de_red = montaje.as_ref().is_some_and(montajes::Montaje::de_red);
    resultado.confianza = confianza;
    (if de_red { "red" } else { "externo" }).clone_into(&mut resultado.tipo);
    resultado.volumen = declaracion
        .and_then(|d| d.nombre.clone())
        .or_else(|| nombre_del_punto(&punto));
    resultado.punto = Some(punto);
    resultado.motivo = Some(motivo.to_owned());
    resultado
}

fn identidad_sin_declaracion(
    punto_montaje: &str,
    actual: &Map<String, Value>,
    mut resultado: IdentidadRaiz,
) -> IdentidadRaiz {
    if let Some(identificador) = uuid_del_volumen(punto_montaje) {
        for otra in declaraciones(actual) {
            if let Some(ref uuid) = otra.uuid
                && mismo_identificador(&identificador, uuid)
            {
                resultado.confianza = Confianza::Conflicto;
                resultado.volumen = otra.nombre;
                resultado.motivo = Some(format!(
                    "su volumen está declarado en {} y está montado en {punto_montaje}; \
                     actualiza su ruta en Ajustes",
                    otra.punto
                ));
                return resultado;
            }
        }
    }
    resultado.confianza = Confianza::Conflicto;
    resultado.motivo = Some("su volumen no está declarado en la configuración".to_owned());
    resultado
}

fn aplicar_verificacion_identidad(
    veredicto: Verificacion,
    mut resultado: IdentidadRaiz,
) -> IdentidadRaiz {
    match veredicto {
        Verificacion::Conectado { punto, .. } => {
            resultado.punto = Some(punto);
            resultado.confianza = Confianza::Verificada;
        }
        Verificacion::SinVerificar { punto, motivo } => {
            resultado.punto = Some(punto);
            resultado.confianza = Confianza::Conflicto;
            resultado.motivo = Some(motivo.to_owned());
        }
        Verificacion::NoConectado { motivo } => {
            resultado.confianza = if motivo == "no responde" {
                Confianza::Colgado
            } else {
                Confianza::Desconectado
            };
            resultado.motivo = Some(motivo.to_owned());
        }
    }
    resultado
}

/// `identidad_raiz(ruta)` de `almacenamiento_config.py`.
///
/// # Errors
///
/// `NoPortado` si la verificación requiere el token TOFU de un volumen de red.
pub fn identidad_raiz(
    ruta: &str,
    entorno: &Entorno,
    config: Option<&Map<String, Value>>,
) -> Result<IdentidadRaiz, Error> {
    let cargada;
    let actual = if let Some(c) = config {
        c
    } else {
        cargada = cargar(entorno);
        &cargada
    };
    let expandida = entorno.expandir(ruta);
    if !expandida.starts_with('/') {
        return Ok(IdentidadRaiz {
            confianza: Confianza::Desconectado,
            punto: None,
            volumen: None,
            tipo: "externo".to_owned(),
            declarado: false,
            motivo: Some("su ruta no es una ruta absoluta".to_owned()),
        });
    }
    let texto = entorno.absoluta(&expandida);
    let (estado, resuelta) =
        montajes::real_de_la_ruta(&texto, entorno.home_para_expandir(), entorno.cwd());
    let texto = resuelta.filter(|s| !s.is_empty()).unwrap_or(texto);
    let declaracion = declaracion_por_punto(&texto, actual, entorno);
    let mut resultado = IdentidadRaiz {
        confianza: Confianza::Desconectado,
        punto: declaracion.as_ref().map(|d| d.punto.clone()),
        volumen: declaracion.as_ref().and_then(|d| d.nombre.clone()),
        tipo: "externo".to_owned(),
        declarado: declaracion.is_some(),
        motivo: None,
    };
    if matches!(estado, montajes::EstadoRuta::Bucle) {
        return Ok(identidad_fallo_ruta(
            texto,
            declaracion.as_ref(),
            resultado,
            Confianza::Conflicto,
            "hay un bucle de enlaces simbólicos",
        ));
    }
    if matches!(estado, montajes::EstadoRuta::Inaccesible) {
        return Ok(identidad_fallo_ruta(
            texto,
            declaracion.as_ref(),
            resultado,
            Confianza::Colgado,
            "su disco no respondió a la comprobación de almacenamiento",
        ));
    }
    let Some(montaje) = montajes::montaje_de(&texto) else {
        resultado.motivo = Some("no se pudo determinar su punto de montaje".to_owned());
        return Ok(resultado);
    };
    let esperado = declaracion
        .as_ref()
        .map_or_else(|| volumen_de_la_ruta(&texto), |d| d.punto.clone());
    if esperado != "/" && !montado_en(&montaje.punto, &esperado) {
        resultado.confianza = Confianza::Desconectado;
        resultado.volumen = declaracion
            .as_ref()
            .and_then(|d| d.nombre.clone())
            .or_else(|| nombre_del_punto(&esperado));
        let tipo = if declaracion.as_ref().is_some_and(|d| d.red) {
            "red"
        } else {
            "externo"
        };
        tipo.clone_into(&mut resultado.tipo);
        resultado.punto = Some(esperado);
        resultado.motivo = Some("su volumen no está montado".to_owned());
        return Ok(resultado);
    }
    resultado.punto = Some(montaje.punto.clone());
    if montajes::es_el_disco_del_mac(&montaje.punto) && !montaje.de_red() {
        resultado.confianza = Confianza::Local;
        "local".clone_into(&mut resultado.tipo);
        resultado.volumen = None;
        return Ok(resultado);
    }
    (if montaje.de_red() { "red" } else { "externo" }).clone_into(&mut resultado.tipo);
    if resultado.volumen.is_none() {
        resultado.volumen = nombre_del_punto(&montaje.punto);
    }
    let Some(declaracion) = declaracion else {
        return Ok(identidad_sin_declaracion(&montaje.punto, actual, resultado));
    };
    let veredicto = verificar_volumen(Some(declaracion.asignacion), actual, entorno)?;
    Ok(aplicar_verificacion_identidad(veredicto, resultado))
}

fn respaldo_ficha_volumen(destino: &str, sello_fecha: Option<&str>) -> String {
    let fecha = sello_fecha.map_or_else(
        || {
            jiff::ZonedDateTime::now()
                .strftime("%Y%m%d-%H%M%S")
                .to_string()
        },
        str::to_owned,
    );
    let mut respaldo = format!("{destino}.bak-{fecha}");
    let mut sufijo = 2_u32;
    while posix::existe_sin_seguir(&respaldo) {
        respaldo = format!("{destino}.bak-{fecha}-{sufijo}");
        sufijo += 1;
    }
    respaldo
}

/// `migrar_volumen_nvme`: migración única e idempotente de `volumen-nvme.json`.
pub fn migrar_volumen_nvme(
    ruta: &Path,
    entorno: &Entorno,
    config: Option<&Map<String, Value>>,
    sello_fecha: Option<&str>,
) -> Map<String, Value> {
    let destino = entorno.absoluta(&entorno.expandir(&ruta.to_string_lossy()));
    let mut resultado = Map::new();
    resultado.insert("estado".to_owned(), Value::from("ausente"));
    resultado.insert("origen".to_owned(), Value::from(destino.as_str()));
    resultado.insert("destino".to_owned(), Value::Null);
    resultado.insert("uuid".to_owned(), Value::Null);
    resultado.insert("motivo".to_owned(), Value::Null);
    if montajes::inaccesible(&destino, entorno.home_para_expandir(), entorno.cwd()) {
        resultado.insert("estado".to_owned(), Value::from("inaccesible"));
        resultado.insert(
            "motivo".to_owned(),
            Value::from("su carpeta de estado no responde"),
        );
        return resultado;
    }
    let texto = match std::fs::read_to_string(&destino) {
        Ok(t) => t,
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => return resultado,
        Err(_) => {
            resultado.insert("estado".to_owned(), Value::from("ilegible"));
            resultado.insert(
                "motivo".to_owned(),
                Value::from("no se puede leer la ficha de volumen"),
            );
            return resultado;
        }
    };
    let Ok(datos) = serde_json::from_str::<Value>(&texto) else {
        resultado.insert("estado".to_owned(), Value::from("ilegible"));
        resultado.insert(
            "motivo".to_owned(),
            Value::from("no se puede leer la ficha de volumen"),
        );
        return resultado;
    };
    let guardado = datos
        .as_object()
        .and_then(|o| o.get("uuid"))
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(str::to_owned);
    if let Some(ref uuid) = guardado {
        resultado.insert("uuid".to_owned(), Value::from(uuid.as_str()));
    }
    let cargada;
    let actual = if let Some(c) = config {
        c
    } else {
        cargada = cargar(entorno);
        &cargada
    };
    let declarados: Vec<String> = declaraciones(actual)
        .into_iter()
        .filter_map(|d| d.uuid)
        .collect();
    if let Some(ref uuid) = guardado
        && declarados
            .iter()
            .any(|otro| mismo_identificador(uuid, otro))
    {
        resultado.insert("estado".to_owned(), Value::from("conservado"));
        resultado.insert(
            "motivo".to_owned(),
            Value::from("su identificador coincide con un volumen declarado"),
        );
        return resultado;
    }
    let respaldo = respaldo_ficha_volumen(&destino, sello_fecha);
    if std::fs::rename(&destino, &respaldo).is_err() {
        resultado.insert("estado".to_owned(), Value::from("error"));
        resultado.insert("destino".to_owned(), Value::from(respaldo));
        resultado.insert(
            "motivo".to_owned(),
            Value::from("no se pudo renombrar la ficha"),
        );
        return resultado;
    }
    let motivo = if guardado.is_none() {
        "no tiene identificador"
    } else {
        "su identificador no corresponde a ningún volumen declarado"
    };
    resultado.insert("estado".to_owned(), Value::from("migrado"));
    resultado.insert("destino".to_owned(), Value::from(respaldo));
    resultado.insert("motivo".to_owned(), Value::from(motivo));
    resultado
}

/// Nombre del troncal configurado (sin espacios sobrantes), o `None`.
pub fn nombre_troncal(config: &Map<String, Value>) -> Option<String> {
    config
        .get("troncal")
        .and_then(Value::as_object)
        .and_then(|t| t.get("nombre"))
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(str::to_owned)
}

/// `almacen_en_este_mac`: ¿el almacén elegido está en el disco del Mac, exista ya su carpeta o no?
pub fn almacen_en_este_mac(raiz_de_modelos: &str, entorno: &Entorno) -> bool {
    let resuelta = || {
        montajes::real_de_la_ruta(raiz_de_modelos, entorno.home_para_expandir(), entorno.cwd()).1
    };
    volumen_de_la_ruta(raiz_de_modelos) == "/"
        && resuelta().is_none_or(|real| volumen_de_la_ruta(&real) == "/")
}

/// `_disco_de`: el nombre declarado del disco de `ruta` o, sin declarar, el de su carpeta en
/// `/Volumes`. `None` si la ruta no dice cuál es.
fn disco_de(ruta: &str, entorno: &Entorno) -> Option<String> {
    let config = cargar(entorno);
    // Lo que ya cuelga de `/Volumes` no se resuelve: ese disco puede no estar o no responder.
    let real = (volumen_de_la_ruta(ruta) == "/")
        .then(|| montajes::real_de_la_ruta(ruta, entorno.home_para_expandir(), entorno.cwd()).1)
        .flatten()
        .unwrap_or_else(|| ruta.to_owned());
    if let Some(declaracion) = declaracion_por_punto(&real, &config, entorno) {
        return declaracion.nombre;
    }
    nombre_del_punto(&volumen_de_la_ruta(&real))
        .filter(|nombre| nombre != NVME_NO_MONTADO)
        .or_else(|| nombre_troncal(&config))
}

/// `sin_elegir`, para una raíz que no está: nadie ha elegido aún dónde guardar los modelos. Un disco elegido que ahora no está
/// conectado no cuenta.
pub fn sin_elegir(raiz_de_modelos: &str, entorno: &Entorno) -> bool {
    raiz_de_modelos
        .split('/')
        .any(|tramo| tramo == NVME_NO_MONTADO)
        && !std::path::Path::new(&archivo_de_raices(entorno)).exists()
        && !crate::json_py::verdadero(cargar(entorno).get("troncal"))
}

/// `aviso_sin_almacen`: por qué no se puede usar el almacén, en el idioma de la orden y sin punto
/// final. Con el almacén en el disco del Mac no hay disco que conectar: falta su carpeta. Con la
/// carpeta de motores se nombra el disco de los motores, que puede ser otro.
pub fn aviso_sin_almacen(raiz_de_modelos: &str, entorno: &Entorno) -> String {
    let codigo = idioma::resolver(entorno);
    if almacen_en_este_mac(raiz_de_modelos, entorno) {
        return idioma::texto("almacen.sin_carpeta", codigo, &[]);
    }
    if sin_elegir(raiz_de_modelos, entorno) {
        return idioma::texto("almacen.sin_elegir", codigo, &[]);
    }
    let nombre = disco_de(raiz_de_modelos, entorno)
        .unwrap_or_else(|| idioma::texto("almacen.generico", codigo, &[]));
    idioma::texto("almacen.no_conectado", codigo, &[("nombre", &nombre)])
}

/// Nombre visible del almacenamiento de datos (`frase`, `titulo`, `inicio`, `en`, `a`, `de`).
pub fn nombre_visible(forma: &str, config: &Map<String, Value>) -> Option<String> {
    let generica = match forma {
        "frase" => NOMBRE_GENERICO,
        "titulo" => "Almacenamiento de datos",
        "inicio" => "El almacenamiento de datos",
        "en" => "en el almacenamiento de datos",
        "a" => "al almacenamiento de datos",
        "de" => "del almacenamiento de datos",
        _ => return None,
    };
    match nombre_troncal(config) {
        None => Some(generica.to_owned()),
        Some(nombre) if matches!(forma, "en" | "a" | "de") => Some(format!("{forma} {nombre}")),
        Some(nombre) => Some(nombre),
    }
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn deriva_las_raices_como_la_app() {
        assert_eq!(
            raiz_modelos(Some("/Volumes/X"), "/Users/a"),
            Some("/Volumes/X/AI".to_owned()),
            "volumen"
        );
        assert_eq!(
            raiz_modelos(Some("/"), "/Users/a"),
            Some("/Users/a/Brida/AI".to_owned()),
            "sistema"
        );
        assert_eq!(
            raiz_modelos(Some("/X"), "/Users/a"),
            None,
            "cuelga de la raíz del sistema"
        );
        assert_eq!(raiz_modelos(Some("relativa"), "/Users/a"), None, "relativa");
        assert_eq!(raiz_modelos(None, "/Users/a"), None, "sin volumen");
        assert_eq!(raiz_datos(Some("/"), "/"), None, "casa en la raíz");
        assert_eq!(
            raiz_datos(Some(" /Volumes/X/ "), "/Users/a"),
            Some("/Volumes/X/Brida/Datos".to_owned()),
            "recorta y normaliza"
        );
    }

    /// Un caso de `rutas_entorno`: `(caso, almacenamiento.json, raices.json, MODELOS_LOCALES,
    /// HF_HUB_CACHE)`, con `None` en las dos últimas si no da ninguna variable.
    type CasoRutas = (
        &'static str,
        Option<&'static str>,
        Option<&'static str>,
        Option<&'static str>,
        Option<&'static str>,
    );

    /// La tabla sale de `almacenamiento_config.rutas_entorno(home=…, carpeta_personal_ruta=…)` del
    /// original con esos dos archivos.
    const CASOS_RUTAS: [CasoRutas; 14] = [
        (
            "troncal",
            Some(r#"{"version": 1, "troncal": {"ruta": "/Volumes/X"}}"#),
            Some(r#"{"nvme": "/r/AI", "hf_hub": "/otro/hub"}"#),
            Some("/Volumes/X/AI/models"),
            Some("/Volumes/X/AI/huggingface/hub"),
        ),
        (
            "sistema",
            Some(r#"{"version": 1, "troncal": {"ruta": "/"}}"#),
            None,
            Some("/Users/a/Brida/AI/models"),
            Some("/Users/a/Brida/AI/huggingface/hub"),
        ),
        (
            "barras",
            Some(r#"{"version": 1, "troncal": {"ruta": "/Volumes/X/"}}"#),
            None,
            Some("/Volumes/X/AI/models"),
            Some("/Volumes/X/AI/huggingface/hub"),
        ),
        (
            "doble",
            Some(r#"{"version": 1, "troncal": {"ruta": "//Volumes/X"}}"#),
            None,
            Some("//Volumes/X/AI/models"),
            Some("//Volumes/X/AI/huggingface/hub"),
        ),
        (
            "no-texto",
            Some(r#"{"version": 1, "troncal": {"ruta": 5}}"#),
            Some(r#"{"nvme": "/r/AI/", "hf_hub": " /h//hub "}"#),
            Some("/r/AI/models"),
            Some("/h/hub"),
        ),
        (
            "roto",
            Some(r#"{"version": 1, "troncal": {"ruta": "/X"}}"#),
            Some(r#"{"nvme": "/r/AI"}"#),
            Some("/r/AI/models"),
            Some("/r/AI/huggingface/hub"),
        ),
        (
            "vacia",
            Some(r#"{"version": 1, "troncal": {"ruta": ""}}"#),
            Some(r#"{"nvme": "/r/./AI"}"#),
            Some("/r/AI/models"),
            Some("/r/AI/huggingface/hub"),
        ),
        (
            "version",
            Some(r#"{"version": 2, "troncal": {"ruta": "/Volumes/X"}}"#),
            Some(r#"{"nvme": "/r/AI"}"#),
            Some("/r/AI/models"),
            Some("/r/AI/huggingface/hub"),
        ),
        ("nada", None, None, None, None),
        ("relativa", None, Some(r#"{"nvme": "r/AI"}"#), None, None),
        (
            "raiz",
            None,
            Some(r#"{"nvme": "/"}"#),
            Some("/models"),
            Some("/huggingface/hub"),
        ),
        (
            "blanca",
            None,
            Some(r#"{"nvme": "   ", "hf_hub": "/h"}"#),
            None,
            None,
        ),
        (
            "hub-relativo",
            None,
            Some(r#"{"nvme": "/r/AI", "hf_hub": "h"}"#),
            Some("/r/AI/models"),
            Some("/r/AI/huggingface/hub"),
        ),
        ("no-json", None, Some("no es json"), None, None),
    ];

    #[test]
    fn rutas_entorno_como_el_original() {
        let raiz = std::env::temp_dir().join(format!("brida-rutas-entorno-{}", std::process::id()));
        for (nombre, config, raices, modelos, hub) in CASOS_RUTAS {
            let casa = raiz.join(nombre);
            let carpeta = casa.join(".config/brida");
            std::fs::create_dir_all(&carpeta).expect("carpeta del caso");
            for (archivo, contenido) in [("almacenamiento.json", config), ("raices.json", raices)] {
                if let Some(contenido) = contenido {
                    std::fs::write(carpeta.join(archivo), contenido).expect("archivo del caso");
                }
            }
            let variables =
                std::collections::BTreeMap::from([("HOME".to_owned(), casa.display().to_string())]);
            let obtenidas = rutas_entorno(&Entorno::nuevo(variables, "/Users/a"));
            let buscar = |clave: &str| {
                obtenidas
                    .iter()
                    .find(|(c, _)| *c == clave)
                    .map(|(_, v)| v.as_str())
            };
            assert_eq!(buscar("MODELOS_LOCALES"), modelos, "{nombre}");
            assert_eq!(buscar("HF_HUB_CACHE"), hub, "{nombre}");
            assert_eq!(
                obtenidas.len(),
                if modelos.is_some() { 7 } else { 0 },
                "{nombre}"
            );
        }
        let _ = std::fs::remove_dir_all(raiz);
        assert_eq!(
            rutas_entorno_de("/n/AI/", Some("h")),
            rutas_entorno_de("/n/AI", None),
            "un hf_hub relativo no cuenta"
        );
    }

    #[test]
    fn un_volumen_sin_uuid_o_ausente_no_esta_conectado() {
        let entorno = Entorno::nuevo(std::collections::BTreeMap::new(), "/");
        let config = Map::new();
        let sin_uuid = serde_json::json!({"ruta": "/"});
        assert_eq!(
            verificar_volumen(Some(&sin_uuid), &config, &entorno).ok(),
            Some(Verificacion::NoConectado {
                motivo: "su configuración no es válida"
            }),
            "sin uuid"
        );
        let ausente = serde_json::json!({"ruta": "/no-existe-en-brida", "uuid": "X"});
        assert_eq!(
            verificar_volumen(Some(&ausente), &config, &entorno).ok(),
            Some(Verificacion::NoConectado {
                motivo: "no está montado"
            }),
            "ruta ausente"
        );
        let otro = serde_json::json!({"ruta": "/", "uuid": "00000000-0000-0000-0000-000000000001"});
        assert_eq!(
            verificar_volumen(Some(&otro), &config, &entorno).ok(),
            Some(Verificacion::SinVerificar {
                punto: "/".to_owned(),
                motivo: "no es el volumen configurado"
            }),
            "otro volumen"
        );
    }

    #[test]
    fn el_disco_del_mac_no_necesita_montaje_y_un_volumen_si() {
        let casa = std::env::temp_dir().join(format!("brida-almacen-{}", std::process::id()));
        let raiz = casa.join("Brida/AI");
        std::fs::create_dir_all(&raiz).expect("carpeta de prueba");
        let raiz = raiz.to_string_lossy().into_owned();
        let conectado = |ruta: &str| almacen_conectado(ruta, "/", "/");
        assert!(conectado(&raiz), "carpeta en el disco del Mac");
        assert!(
            !conectado(&format!("{raiz}/no-existe/AI")),
            "carpeta ausente"
        );
        assert!(
            !conectado("/Volumes/brida-disco-ausente/AI"),
            "volumen desconectado"
        );
        assert!(!conectado("__nvme_no_montado__"), "sin almacén");
        std::fs::remove_dir_all(casa).expect("limpieza");
    }

    /// Un entorno con su casa y su `almacenamiento.json`; la carpeta la borra quien llama.
    fn entorno_con(nombre: &str, config: &Value, idioma: &str) -> (std::path::PathBuf, Entorno) {
        let casa = std::env::temp_dir().join(format!("brida-{nombre}-{}", std::process::id()));
        let carpeta = casa.join(".config/brida");
        std::fs::create_dir_all(&carpeta).expect("carpeta de configuración");
        std::fs::write(carpeta.join("almacenamiento.json"), config.to_string()).expect("archivo");
        let variables = std::collections::BTreeMap::from([
            ("HOME".to_owned(), casa.display().to_string()),
            ("BRIDA_IDIOMA_ORDEN".to_owned(), idioma.to_owned()),
        ]);
        (casa, Entorno::nuevo(variables, "/"))
    }

    #[test]
    fn el_disco_del_mac_declarado_no_cubre_otros_puntos_de_montaje() {
        let config = serde_json::json!({"version": 1,
            "troncal": {"uuid": "x", "nombre": "Macintosh HD", "ruta": "/"},
            "adicionales": [{"volumen": {"uuid": "y", "nombre": "Otro", "ruta": "/puntos/otro"}, "tipos": []}]});
        let (casa, entorno) = entorno_con("cobertura", &config, "es");
        let confianza = |ruta: &str| {
            identidad_raiz(ruta, &entorno, None)
                .map(|i| (i.confianza, i.declarado))
                .expect("identidad")
        };
        assert_eq!(
            confianza("/Volumes/DiscoViejo/AI/runtimes"),
            (Confianza::Desconectado, false),
            "un disco ausente no es el del Mac"
        );
        assert_eq!(
            confianza("/puntos/otro/AI"),
            (Confianza::Desconectado, true),
            "un punto declarado fuera de /Volumes manda sobre «/»"
        );
        assert_eq!(
            confianza(&casa.display().to_string()),
            (Confianza::Local, true),
            "la carpeta personal sí"
        );
        std::fs::remove_dir_all(casa).expect("limpieza");
    }

    #[test]
    fn el_aviso_nombra_el_disco_de_la_ruta_y_no_el_del_almacen() {
        let config = serde_json::json!({"version": 1,
            "troncal": {"uuid": "x", "nombre": "Macintosh HD", "ruta": "/"},
            "adicionales": [{"volumen": {"uuid": "y", "nombre": "Mi archivo", "ruta": "/Volumes/Archivo"}, "tipos": []}]});
        for (codigo, viejo, declarado) in [
            (
                "es",
                "DiscoViejo no está conectado",
                "Mi archivo no está conectado",
            ),
            (
                "en",
                "DiscoViejo isn’t connected",
                "Mi archivo isn’t connected",
            ),
            ("zh-Hans", "DiscoViejo未连接", "Mi archivo未连接"),
        ] {
            let (casa, entorno) = entorno_con("aviso", &config, codigo);
            let aviso = |ruta: &str| aviso_sin_almacen(ruta, &entorno);
            assert_eq!(aviso("/Volumes/DiscoViejo/AI/runtimes"), viejo, "{codigo}");
            assert_eq!(aviso("/Volumes/Archivo/AI/runtimes"), declarado, "{codigo}");
            std::fs::remove_dir_all(casa).expect("limpieza");
        }
    }
}
