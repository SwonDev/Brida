//! `modelos-control artefactos …` (`_despachar_artefactos` de `app_api` y `artefactos_busqueda`):
//! las raíces extra de la búsqueda por significado de las salidas generadas, el estado y el borrado
//! de su índice, la validación del indexado y la consulta.
//!
//! Se responden aquí el despachador, `raices añadir|quitar|listar`, `borrar`, `estado` ([`estado`]),
//! `consultar` ([`consultar`]) y los rechazos de `indexar`. `listar`, `borrar`, `estado` y
//! `consultar` reconcilian antes el trabajo de indexado; si hay alguno (`indexar_artefactos`) en el
//! registro de trabajos, lo resuelve el original. Un `indexar` válido registra el trabajo y lanza el
//! trabajador de Python: se deriva.

use std::fs::{self, DirBuilder, Permissions};
use std::os::unix::fs::{DirBuilderExt as _, PermissionsExt as _};
use std::path::Path;
use std::process::ExitCode;

use brida_nucleo::estado::Fallo;
use brida_nucleo::{Cerrojo, Entorno, RutasBrida, json_py, util};
use serde_json::{Map, Value};

use super::grafo::espacio_py;

mod consultar;
pub(super) use consultar::{aparece_como_palabra, consultar_tras, coseno, es_loopback, minusculas};
mod estado;
use super::{arrancar, entrada_de_familia, error, ok, responder};
pub(super) use estado::{almacenamiento_visible, estado};

/// `MAX_STDIN`.
const MAX_ENTRADA: usize = 16 * 1024;
/// `MAX_ROOT`, en caracteres.
const MAX_RUTA: usize = 1024;
/// `MAX_RAICES` extra.
const MAX_RAICES: usize = 20;
/// `TIPO_TRABAJO`.
const TIPO_TRABAJO: &str = "indexar_artefactos";
/// `MODELO_DEFECTO` y su dimensión.
const MODELO_DEFECTO: (&str, i64) = ("embeddinggemma-2", 256);
/// `MODELO_MISTRAL` (`adaptador_mistral_embed.MODELO_ID`) y su dimensión.
const MODELO_MISTRAL: (&str, i64) = ("mistral-multimodal-embed-1b", 1024);
/// Los nombres que `_normalizar_modelo_embed` lleva a Mistral.
const ALIAS_MISTRAL: [&str; 4] = [
    "mistral",
    "mistral-embed",
    "mistral-multimodal-embed",
    MODELO_MISTRAL.0,
];
/// `_ENLACES_SISTEMA_MAC`: enlaces de macOS que no cuentan como tramo enlazado de una ruta.
const ENLACES_SISTEMA: [&str; 3] = ["/tmp", "/var", "/etc"];

/// Responde `artefactos …` o declina (`None`) antes de imprimir nada.
pub(super) fn ejecutar(argumentos: &[String]) -> Option<ExitCode> {
    let rutas = arrancar(argumentos)?;
    let respuesta = despachar(&rutas, argumentos);
    responder(&rutas, respuesta)
}

fn despachar(rutas: &RutasBrida, argv: &[String]) -> Result<Map<String, Value>, Fallo> {
    let resto: Vec<&str> = argv.iter().skip(1).map(String::as_str).collect();
    match resto.as_slice() {
        ["indexar", "--json-stdin"] => match entrada_de_familia(MAX_ENTRADA)? {
            Ok(datos) => indexar(rutas, &datos),
            Err(respuesta) => Ok(respuesta),
        },
        ["estado", "--json"] => estado::estado(rutas),
        ["consultar", "--json-stdin"] => match entrada_de_familia(MAX_ENTRADA)? {
            Ok(datos) => consultar::consultar(rutas, &datos),
            Err(respuesta) => Ok(respuesta),
        },
        ["raices", "listar", "--json"] => listar(rutas),
        ["raices", "añadir", "--json-stdin"] => match entrada_de_familia(MAX_ENTRADA)? {
            Ok(datos) => anadir(rutas, &datos),
            Err(respuesta) => Ok(respuesta),
        },
        ["raices", "quitar", "--json-stdin"] => match entrada_de_familia(MAX_ENTRADA)? {
            Ok(datos) => quitar(rutas, &datos),
            Err(respuesta) => Ok(respuesta),
        },
        ["borrar", "--json"] => borrar(rutas),
        _ => Ok(error("entrada", "artefactos: forma no admitida", None)),
    }
}

pub(super) use brida_nucleo::primera_ejecucion::strip_py as recortar;

/// `os.path.join(base, nombre)` con `base` absoluta.
pub(super) fn unir(base: &str, nombre: &str) -> String {
    if base.ends_with('/') {
        format!("{base}{nombre}")
    } else {
        format!("{base}/{nombre}")
    }
}

/// `_ruta_limpia`: `normpath(abspath(expanduser(ruta.strip())))`.
fn ruta_limpia(entorno: &Entorno, ruta: &str) -> String {
    entorno.absoluta(&entorno.expandir(recortar(ruta)))
}

/// `_normalizar`: `realpath(expanduser(ruta.strip()))`.
fn normalizar(entorno: &Entorno, ruta: &str) -> String {
    entorno.real(&entorno.absoluta(&entorno.expandir(recortar(ruta))))
}

/// `_es_enlace_lstat`: un error de `lstat` no es un enlace.
fn es_enlace(ruta: &str) -> bool {
    fs::symlink_metadata(ruta).is_ok_and(|m| m.file_type().is_symlink())
}

/// `_tiene_enlace_en_ruta(ruta)` sin `base`: algún tramo es un enlace simbólico, salvo los enlaces
/// del sistema de macOS cuando no son la ruta entera.
fn tiene_enlace_en_ruta(entorno: &Entorno, ruta: &str) -> bool {
    let p = ruta_limpia(entorno, ruta);
    let mut actual = "/".to_owned();
    for parte in p.split('/').filter(|parte| !parte.is_empty()) {
        actual = unir(&actual, parte);
        if ENLACES_SISTEMA.contains(&actual.as_str()) && actual != p {
            continue;
        }
        if es_enlace(&actual) {
            return true;
        }
    }
    false
}

/// La carpeta privada del índice (`_dir_estado()`).
fn carpeta(rutas: &RutasBrida) -> String {
    rutas.estado("artefactos-busqueda")
}

/// `util.leer_json(ruta, None)`: `None` si no se puede leer o no es JSON; `Err(Original)` si solo
/// Python lo lee igual.
pub(super) fn leer_json(ruta: &str) -> Result<Option<Value>, Fallo> {
    match fs::read_to_string(ruta) {
        Ok(texto) => json_py::cargar(&texto),
        Err(_) => Ok(None),
    }
}

/// `os.makedirs(carpeta, mode=0o700, exist_ok=True)`: los padres con el modo por defecto y la
/// última con 0700. Que ya exista como carpeta no es un error.
pub(super) fn crear_privada(carpeta: &str) -> Result<(), Fallo> {
    let ruta = Path::new(carpeta);
    if let Some(padre) = ruta.parent().filter(|p| !p.exists()) {
        // Como `makedirs(head, exist_ok=True)`: otro proceso puede crearla a la vez.
        let _ = fs::create_dir_all(padre);
    }
    match DirBuilder::new().mode(0o700).create(ruta) {
        Ok(()) => Ok(()),
        Err(_) if ruta.is_dir() => Ok(()),
        Err(_) => Err(Fallo::excepcion()),
    }
}

/// `_cerrojo()`: la carpeta privada y su cerrojo, que serializa raíces, índice y trabajo.
fn cerrojo(rutas: &RutasBrida) -> Result<Cerrojo, Fallo> {
    let carpeta = carpeta(rutas);
    crear_privada(&carpeta)?;
    Cerrojo::tomar(&Path::new(&carpeta).join(".cerrojo")).map_err(|_| Fallo::excepcion())
}

/// `_guardar_raices_config` y `_guardar_indice`: carpeta 0700 y el JSON 0600, atómico.
fn guardar(rutas: &RutasBrida, nombre: &str, datos: &Value) -> Result<(), Fallo> {
    let carpeta = carpeta(rutas);
    crear_privada(&carpeta)?;
    fs::set_permissions(&carpeta, Permissions::from_mode(0o700)).map_err(|_| Fallo::excepcion())?;
    util::guardar_json(Path::new(&unir(&carpeta, nombre)), datos, Some(0o600))
        .map_err(|_| Fallo::excepcion())
}

/// `_cargar_raices_config()`: las raíces extra que siguen siendo carpetas reales sin enlaces, sin
/// repetir. Una ruta con un nulo hace fallar `lstat` con `ValueError` en el original: lo responde él.
fn raices_usuario(rutas: &RutasBrida) -> Result<Vec<String>, Fallo> {
    let entorno = rutas.entorno();
    let datos = leer_json(&unir(&carpeta(rutas), "raices.json"))?;
    let Some(lista) = datos
        .as_ref()
        .and_then(|d| d.get("raíces"))
        .and_then(Value::as_array)
    else {
        return Ok(Vec::new());
    };
    let mut salida: Vec<String> = Vec::new();
    for r in lista {
        let Some(cruda) = r.get("ruta").and_then(Value::as_str).map(recortar) else {
            continue;
        };
        if cruda.is_empty() || !cruda.starts_with('/') {
            continue;
        }
        if cruda.contains('\0') {
            return Err(Fallo::Original);
        }
        let limpia = ruta_limpia(entorno, cruda);
        if es_enlace(&limpia) || tiene_enlace_en_ruta(entorno, &limpia) {
            continue;
        }
        if !fs::symlink_metadata(&limpia).is_ok_and(|m| m.is_dir()) {
            continue;
        }
        let real = normalizar(entorno, &limpia);
        if !Path::new(&real).is_dir() || salida.contains(&real) {
            continue;
        }
        salida.push(real);
    }
    Ok(salida)
}

/// La raíz de la galería (`realpath(GENERACIONES)`), siempre la primera y no se puede quitar.
fn raiz_galeria(rutas: &RutasBrida) -> String {
    rutas.entorno().real(rutas.generaciones())
}

/// `_raices_configuradas()`: `(ruta, origen)` de la galería y de las extra.
fn raices_configuradas(rutas: &RutasBrida) -> Result<Vec<(String, &'static str)>, Fallo> {
    let galeria = raiz_galeria(rutas);
    let mut salida = vec![(galeria.clone(), "defecto")];
    for ruta in raices_usuario(rutas)? {
        if ruta != galeria {
            salida.push((ruta, "usuario"));
        }
    }
    Ok(salida)
}

fn objeto_raiz(ruta: &str, origen: &str) -> Map<String, Value> {
    let mut m = Map::new();
    m.insert("ruta".to_owned(), Value::from(ruta));
    m.insert("origen".to_owned(), Value::from(origen));
    m
}

/// La respuesta de `añadir` y `quitar`: las raíces que quedan.
fn respuesta_raices(rutas: &RutasBrida) -> Result<Map<String, Value>, Fallo> {
    let raices = raices_configuradas(rutas)?
        .iter()
        .map(|(ruta, origen)| Value::Object(objeto_raiz(ruta, origen)))
        .collect();
    Ok(ok([("raíces", Value::Array(raices))]))
}

/// `_validar_raiz(ruta)`: `(código, mensaje)` si la ruta no vale como raíz extra.
fn validar_raiz(
    rutas: &RutasBrida,
    valor: Option<&Value>,
) -> Result<Option<(&'static str, &'static str)>, Fallo> {
    let entorno = rutas.entorno();
    let Some(p) = valor
        .and_then(Value::as_str)
        .map(recortar)
        .filter(|p| !p.is_empty())
    else {
        return Ok(Some(("entrada", "la ruta debe ser un texto no vacío")));
    };
    if p.chars().count() > MAX_RUTA {
        return Ok(Some(("entrada", "la ruta es demasiado larga")));
    }
    if !entorno.expandir(p).starts_with('/') {
        return Ok(Some(("entrada", "la ruta debe ser absoluta")));
    }
    if p.contains('\0') {
        return Err(Fallo::Original);
    }
    let limpia = ruta_limpia(entorno, p);
    let Ok(info) = fs::symlink_metadata(&limpia) else {
        return Ok(Some(("ruta", "la carpeta no existe")));
    };
    if info.file_type().is_symlink() || tiene_enlace_en_ruta(entorno, &limpia) {
        return Ok(Some(("ruta", "la raíz no puede ser un enlace simbólico")));
    }
    if !info.is_dir() {
        return Ok(Some(("ruta", "la ruta debe ser una carpeta")));
    }
    let real = normalizar(entorno, &limpia);
    if real == "/" {
        return Ok(Some(("ruta", "no se puede indexar la raíz del sistema")));
    }
    let estado = entorno.real(&carpeta(rutas));
    if real == estado || real == util::directorio(&estado) || dentro(entorno, &estado, &real) {
        return Ok(Some((
            "ruta",
            "la carpeta del gestor y sus padres no son raíces válidas",
        )));
    }
    Ok(None)
}

/// `_dentro(ruta, raiz)`: la ruta real es la raíz real o cuelga de ella.
pub(super) fn dentro(entorno: &Entorno, ruta: &str, raiz: &str) -> bool {
    let real = entorno.real(ruta);
    let base = entorno.real(raiz);
    real == base || real.starts_with(&format!("{base}/"))
}

/// `raíces_anadir(datos)`.
fn anadir(rutas: &RutasBrida, datos: &Map<String, Value>) -> Result<Map<String, Value>, Fallo> {
    if let Some((codigo, mensaje)) = validar_raiz(rutas, datos.get("ruta"))? {
        return Ok(error(codigo, mensaje, Some("ruta")));
    }
    let ruta = datos
        .get("ruta")
        .and_then(Value::as_str)
        .unwrap_or_default();
    let real = normalizar(rutas.entorno(), ruta);
    {
        let _cerrojo = cerrojo(rutas)?;
        let mut existentes = raices_usuario(rutas)?;
        if existentes.contains(&real) {
            return Ok(error(
                "entrada",
                "la raíz ya está configurada",
                Some("ruta"),
            ));
        }
        if existentes.len() >= MAX_RAICES {
            let mensaje = format!("máximo {MAX_RAICES} raíces extra");
            return Ok(error("entrada", &mensaje, Some("ruta")));
        }
        existentes.push(real);
        guardar_raices(rutas, &existentes)?;
    }
    respuesta_raices(rutas)
}

/// `raíces_quitar(datos)`.
fn quitar(rutas: &RutasBrida, datos: &Map<String, Value>) -> Result<Map<String, Value>, Fallo> {
    let Some(ruta) = datos
        .get("ruta")
        .and_then(Value::as_str)
        .filter(|r| !recortar(r).is_empty())
    else {
        return Ok(error(
            "entrada",
            "ruta debe ser un texto no vacío",
            Some("ruta"),
        ));
    };
    if ruta.contains('\0') {
        return Err(Fallo::Original);
    }
    let real = normalizar(rutas.entorno(), ruta);
    if real == raiz_galeria(rutas) {
        return Ok(error(
            "permisos",
            "la raíz de galería por defecto no se puede quitar",
            Some("ruta"),
        ));
    }
    {
        let _cerrojo = cerrojo(rutas)?;
        let existentes = raices_usuario(rutas)?;
        if !existentes.contains(&real) {
            return Ok(error("ruta", "la raíz no está configurada", Some("ruta")));
        }
        let nuevas: Vec<String> = existentes.into_iter().filter(|r| *r != real).collect();
        guardar_raices(rutas, &nuevas)?;
    }
    respuesta_raices(rutas)
}

fn guardar_raices(rutas: &RutasBrida, raices: &[String]) -> Result<(), Fallo> {
    let lista = raices
        .iter()
        .map(|r| Value::Object(objeto_raiz(r, "usuario")))
        .collect();
    let mut datos = Map::new();
    datos.insert("version".to_owned(), Value::from(1));
    datos.insert("raíces".to_owned(), Value::Array(lista));
    guardar(rutas, "raices.json", &Value::Object(datos))
}

/// Si el registro de trabajos tiene alguno de indexado (`_job_de()` no es `None`). Su
/// reconciliación (vivo o muerto, el estado del índice) la hace el original.
fn hay_trabajo_de_indexado(rutas: &RutasBrida) -> Result<bool, Fallo> {
    hay_trabajo(rutas, TIPO_TRABAJO)
}

/// Si el registro de trabajos tiene alguno del `tipo` dado.
pub(super) fn hay_trabajo(rutas: &RutasBrida, tipo: &str) -> Result<bool, Fallo> {
    let directorio = rutas.estado("trabajos");
    if !Path::new(&directorio).is_dir() {
        return Ok(false);
    }
    let entradas = fs::read_dir(&directorio).map_err(|_| Fallo::excepcion())?;
    for entrada in entradas {
        let entrada = entrada.map_err(|_| Fallo::excepcion())?;
        let nombre = entrada.file_name();
        let Some(id) = nombre.to_str().and_then(|n| n.strip_suffix(".json")) else {
            continue;
        };
        // `trabajos._ruta`: un identificador fuera de `[A-Za-z0-9_-]{1,64}` no se lee.
        let valido = (1..=64).contains(&id.len())
            && id
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || b == b'_' || b == b'-');
        if !valido {
            continue;
        }
        let trabajo = leer_json(&unir(&directorio, &nombre.to_string_lossy()))?;
        if trabajo
            .as_ref()
            .and_then(|t| t.as_object())
            .and_then(|t| t.get("tipo"))
            .and_then(Value::as_str)
            == Some(tipo)
        {
            return Ok(true);
        }
    }
    Ok(false)
}

/// `_cargar_indice()`: el objeto leído (vacío si no lo es) y los campos que sobreviven a su saneo.
struct Indice(Map<String, Value>);

impl Indice {
    fn leer(rutas: &RutasBrida) -> Result<Self, Fallo> {
        Ok(Self(
            match leer_json(&unir(&carpeta(rutas), "indice.json"))? {
                Some(Value::Object(datos)) => datos,
                _ => Map::new(),
            },
        ))
    }

    fn campo(&self, clave: &str) -> Option<&Value> {
        self.0.get(clave)
    }

    /// Las entradas de `archivos` que sobreviven al saneo: objetos con `ruta_logica` de texto.
    fn archivos(&self) -> Vec<&Map<String, Value>> {
        self.entradas().into_iter().map(|(_, a)| a).collect()
    }

    /// Como [`Self::archivos`], con la ruta que las indexa.
    fn entradas(&self) -> Vec<(&String, &Map<String, Value>)> {
        self.campo("archivos")
            .and_then(Value::as_object)
            .map_or_else(Vec::new, |archivos| {
                archivos
                    .iter()
                    .filter_map(|(ruta, a)| a.as_object().map(|a| (ruta, a)))
                    .filter(|(_, a)| a.get("ruta_logica").is_some_and(Value::is_string))
                    .collect()
            })
    }

    /// `_normalizar_modelo_embed` y la vuelta al de defecto: el modelo y su dimensión.
    fn modelo(&self) -> (&'static str, i64) {
        match self.campo("modelo_embed") {
            Some(Value::String(texto)) => {
                let clave = recortar(texto).to_lowercase();
                if ALIAS_MISTRAL.contains(&clave.as_str()) {
                    MODELO_MISTRAL
                } else {
                    MODELO_DEFECTO
                }
            }
            // `str()` de cualquier otro valor no es un alias de Mistral.
            _ => MODELO_DEFECTO,
        }
    }

    /// `isinstance(dim, int) and dim > 0` (`True` incluido), o la del modelo.
    fn dimension(&self) -> Value {
        let valida = match self.campo("dimension") {
            Some(Value::Bool(b)) => *b,
            Some(Value::Number(n)) => n.as_i64().map_or_else(|| n.is_u64(), |i| i > 0),
            _ => false,
        };
        if valida {
            self.campo("dimension").cloned().unwrap_or_default()
        } else {
            Value::from(self.modelo().1)
        }
    }

    /// El campo si es texto, o `defecto`.
    fn texto(&self, clave: &str, defecto: Value) -> Value {
        self.campo(clave)
            .filter(|v| v.is_string())
            .cloned()
            .unwrap_or(defecto)
    }

    /// El campo si es un número de Python (`bool` incluido), o `None`.
    fn numero(&self, clave: &str) -> Value {
        self.campo(clave)
            .filter(|v| v.is_number() || v.is_boolean())
            .cloned()
            .unwrap_or(Value::Null)
    }

    /// El campo si es una lista, o la lista vacía.
    fn lista(&self, clave: &str) -> Value {
        self.campo(clave)
            .filter(|v| v.is_array())
            .cloned()
            .unwrap_or_else(|| Value::Array(Vec::new()))
    }
}

/// `raíces_listar()`.
fn listar(rutas: &RutasBrida) -> Result<Map<String, Value>, Fallo> {
    let _cerrojo = cerrojo(rutas)?;
    if hay_trabajo_de_indexado(rutas)? {
        return Err(Fallo::Original);
    }
    let raices = raices_configuradas(rutas)?;
    let indice = Indice::leer(rutas)?;
    let archivos = indice.archivos();
    let lista = raices
        .iter()
        .map(|(ruta, origen)| {
            let mut r = objeto_raiz(ruta, origen);
            let indexados = archivos
                .iter()
                .filter(|a| a.get("raiz").and_then(Value::as_str) == Some(ruta.as_str()))
                .count();
            r.insert("indexados".to_owned(), Value::from(indexados));
            Value::Object(r)
        })
        .collect();
    Ok(ok([("raíces", Value::Array(lista))]))
}

/// `borrar()`: el índice saneado, sin archivos ni errores y con la hora de ahora.
fn borrar(rutas: &RutasBrida) -> Result<Map<String, Value>, Fallo> {
    let _cerrojo = cerrojo(rutas)?;
    if hay_trabajo_de_indexado(rutas)? {
        return Err(Fallo::Original);
    }
    let indice = Indice::leer(rutas)?;
    let eliminado = !indice.archivos().is_empty();
    let ahora = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0.0, |d| d.as_secs_f64());
    let campos: [(&str, Value); 13] = [
        ("version", Value::from(1)),
        ("estado", Value::from("sin_indice")),
        ("modelo_embed", Value::from(indice.modelo().0)),
        ("dimension", indice.dimension()),
        (
            "cuantizacion_embed",
            indice.texto("cuantizacion_embed", Value::from("bf16")),
        ),
        ("ram_libre_gib", indice.numero("ram_libre_gib")),
        ("aplazado_ram", indice.texto("aplazado_ram", Value::Null)),
        ("archivos", Value::Object(Map::new())),
        ("errores", Value::Array(Vec::new())),
        ("raíces", indice.lista("raíces")),
        ("creado", Value::Null),
        ("actualizado", Value::from(ahora)),
        ("comprobado", indice.numero("comprobado")),
    ];
    let nuevo: Map<String, Value> = campos.into_iter().map(|(k, v)| (k.to_owned(), v)).collect();
    guardar(rutas, "indice.json", &Value::Object(nuevo))?;
    Ok(ok([("eliminado", Value::Bool(eliminado))]))
}

/// `_validar_modelo_embed(valor)`: el mensaje si no es un modelo conocido. Ausente o nulo vale.
fn validar_modelo(valor: Option<&Value>) -> Option<String> {
    let texto = match valor {
        None | Some(Value::Null) => return None,
        Some(Value::String(texto)) if !recortar(texto).is_empty() => texto,
        Some(_) => return Some("modelo_embed debe ser un identificador válido".to_owned()),
    };
    let clave = recortar(texto).to_lowercase();
    let conocido = ALIAS_MISTRAL.contains(&clave.as_str())
        || ["egemma", "embeddinggemma", MODELO_DEFECTO.0].contains(&clave.as_str());
    (!conocido).then(|| {
        format!(
            "modelo_embed desconocido (válidos: {}, {})",
            MODELO_DEFECTO.0, MODELO_MISTRAL.0
        )
    })
}

/// `indexar(entrada)`: la validación de la petición. Una petición válida registra el trabajo en
/// el registro de trabajos y lanza el trabajador de Python: eso lo hace el original.
fn indexar(rutas: &RutasBrida, datos: &Map<String, Value>) -> Result<Map<String, Value>, Fallo> {
    if let Some(mensaje) = validar_modelo(datos.get("modelo_embed")) {
        return Ok(error("entrada", &mensaje, Some("modelo_embed")));
    }
    let raices = match datos.get("raíces") {
        None | Some(Value::Null) => return Err(Fallo::Original),
        Some(Value::Array(lista)) => lista,
        Some(_) => {
            return Ok(error(
                "entrada",
                "raíces debe ser una lista",
                Some("raíces"),
            ));
        }
    };
    if raices.len() > MAX_RAICES {
        let mensaje = format!("raíces admite máximo {MAX_RAICES} entradas");
        return Ok(error("entrada", &mensaje, Some("raíces")));
    }
    let mut vistas: Vec<String> = Vec::new();
    for raiz in raices {
        if let Some((codigo, mensaje)) = validar_raiz(rutas, Some(raiz))? {
            return Ok(error(codigo, mensaje, Some("raíces")));
        }
        let texto = raiz.as_str().unwrap_or_default();
        vistas.push(normalizar(rutas.entorno(), texto));
    }
    let mut unicas = vistas.clone();
    unicas.sort();
    unicas.dedup();
    if unicas.len() != vistas.len() {
        return Ok(error(
            "entrada",
            "raíces no puede repetir rutas",
            Some("raíces"),
        ));
    }
    Err(Fallo::Original)
}
