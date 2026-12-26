//! `brida_mcp/nucleo.py`: catálogo, niveles de permiso y flujo de invocación.
//!
//! Toda llamada pasa por el mismo camino: existencia, lista de la sesión, esquema y nivel de
//! permiso. Lo que destruye, sale del Mac, cuesta dinero o actúa en otra app exige una confirmación
//! del usuario, guardada fuera del alcance del modelo y firmada por la app; el resto se ejecuta sin
//! interrumpirle, hasta que en la conversación entra texto escrito por otros: desde ahí, cada cambio
//! lo decide la persona.

use std::cell::RefCell;
use std::cmp::Ordering;
use std::collections::HashSet;
use std::io::Write as _;
use std::rc::Rc;
use std::sync::LazyLock;
use std::thread;
use std::time::{Duration, Instant};

use brida_nucleo::json_py;
use regex::Regex;
use serde_json::{Map, Value, json};
use sha2::{Digest, Sha256};

use super::areas::Areas;
use super::auditoria::{Auditoria, Evento};
use super::confirmaciones::{Confirmaciones, Consumo, EstadoConfirmacion, Fallo, Peticion};
use super::herramienta_privada;
use super::marcas::{Marca, Marcas};
use super::modelos_control::Preparado;
use super::procedencia::Procedencia;
use super::redaccion::{redactar, redactar_hasta, redactar_texto};
use super::referencias::Referencias;

/// `LIMITE_DATOS_BYTES`: el envoltorio JSON hasta 2 KB añade menos de 200 bytes.
const LIMITE_DATOS_BYTES: usize = 1_800;
/// `ESPERA_AUTOMATICA_S`: lo que tarda la app en firmar una acción que no necesita a la persona.
const ESPERA_AUTOMATICA: Duration = Duration::from_secs(15);
const PASO_ESPERA: Duration = Duration::from_millis(100);

/// Lo que podría falsear el texto de una confirmación: caracteres de control, de formato y los que
/// no se ven aunque cuenten como letra o marca, separadores de línea y de párrafo, huecos largos y
/// las comillas angulares que delimitan cada argumento.
static NO_FIABLE: LazyLock<Option<Regex>> = LazyLock::new(|| {
    Regex::new(concat!(
        r"[\p{C}\p{Zl}\p{Zp}«»",
        r"\u{034f}\u{115f}\u{1160}\u{17b4}\u{17b5}\u{180b}-\u{180f}\u{2800}\u{3164}",
        r"\u{fe00}-\u{fe0f}\u{ffa0}\u{e0100}-\u{e01ef}]|\s{4,}",
    ))
    .ok()
});

/// `Causa`: por qué no se hizo algo. La app lo cuenta con ella.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(super) enum Causa {
    /// El Asistente pidió algo mal.
    Modelo,
    /// Se intentó y no salió.
    Brida,
    /// Brida no lo permite.
    Veto,
    /// El permiso caducó sin respuesta.
    Caducada,
}

impl Causa {
    pub(super) const fn valor(self) -> &'static str {
        match self {
            Self::Modelo => "modelo",
            Self::Brida => "brida",
            Self::Veto => "veto",
            Self::Caducada => "caducada",
        }
    }
}

/// Lo que puede lanzar una herramienta.
#[derive(Debug)]
pub(super) enum ErrorHerramienta {
    /// `ErrorHerramienta`: un fallo esperado, con su causa y un mensaje que puede ver el usuario.
    Esperado(Causa, String),
    /// Cualquier otra excepción: solo «fallo interno de la herramienta».
    Interno,
}

impl std::fmt::Display for ErrorHerramienta {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::Esperado(_, mensaje) => f.write_str(mensaje),
            Self::Interno => f.write_str("fallo interno de la herramienta"),
        }
    }
}

impl ErrorHerramienta {
    pub(super) fn esperado(mensaje: impl Into<String>) -> Self {
        Self::Esperado(Causa::Brida, mensaje.into())
    }

    /// `ErrorDelModelo`: con otros argumentos podría salir.
    pub(super) fn del_modelo(mensaje: impl Into<String>) -> Self {
        Self::Esperado(Causa::Modelo, mensaje.into())
    }

    /// `Vetado`: Brida no lo permite, se pida como se pida.
    pub(super) fn vetado(mensaje: impl Into<String>) -> Self {
        Self::Esperado(Causa::Veto, mensaje.into())
    }
}

/// `Nivel`.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(super) enum Nivel {
    Lectura,
    Navegacion,
    Accion,
    Destructiva,
}

impl Nivel {
    pub(super) const fn valor(self) -> &'static str {
        match self {
            Self::Lectura => "lectura",
            Self::Navegacion => "navegacion",
            Self::Accion => "accion",
            Self::Destructiva => "destructiva",
        }
    }
}

/// Los argumentos ya validados de una herramienta.
pub(super) type Argumentos = Map<String, Value>;
/// Lo que se preparó y la firma de su acción, si la orden va en dos fases.
#[derive(Debug, Clone, Copy, Default)]
pub(super) struct Fase<'a> {
    pub(super) preparado: Option<&'a Preparado>,
    pub(super) firma: Option<&'a Value>,
}

type Ejecutar = Box<dyn Fn(&Argumentos, Fase<'_>) -> Result<Value, ErrorHerramienta>>;
pub(super) type Preparar = Box<dyn Fn(&Argumentos) -> Result<Preparado, ErrorHerramienta>>;
type Impacto = Box<dyn Fn(&Argumentos, Option<&Preparado>) -> Result<String, ErrorHerramienta>>;
type Texto = Box<dyn Fn(&Argumentos) -> Result<String, ErrorHerramienta>>;
type Exige = Box<dyn Fn(&Argumentos, Option<&Preparado>) -> bool>;
/// Pasa los nombres de los argumentos a sus ids.
pub(super) type Normalizar = Box<dyn Fn(&Argumentos) -> Argumentos>;
/// Los campos legibles de la auditoría.
pub(super) type Resumen = Box<dyn Fn(&Argumentos) -> Map<String, Value>>;

/// Lo que confirma la persona antes de ejecutar.
pub(super) struct Aprobacion {
    /// Con los argumentos y lo preparado.
    pub(super) impacto: Impacto,
    pub(super) objetivo: Texto,
    /// Solo se confirma si en esta sesión ya se leyó algo de la persona.
    pub(super) tras_privado: bool,
    /// Si esta llamada se confirma, con los argumentos y lo preparado.
    pub(super) exige: Exige,
    /// Lo escrito se confirma leyendo lo preparado, que conserva sus líneas.
    pub(super) lee_lo_preparado: bool,
}

/// `Herramienta`.
pub(super) struct Herramienta {
    pub(super) nombre: String,
    pub(super) nivel: Nivel,
    pub(super) descripcion: String,
    pub(super) esquema: Value,
    pub(super) ejecutar: Ejecutar,
    /// Antes de comprobar la llamada.
    pub(super) normalizar: Option<Normalizar>,
    /// Sin ella, la herramienta se ejecuta sin preguntar.
    pub(super) aprobacion: Option<Aprobacion>,
    /// Lo que ve el modelo; si falta, `esquema`.
    pub(super) esquema_publicado: Option<Value>,
    pub(super) resumen_auditoria: Option<Resumen>,
    pub(super) operacion: Value,
    pub(super) titulo: String,
    /// Primera fase: enseña lo que va a pasar.
    pub(super) preparar: Option<Preparar>,
}

impl Herramienta {
    /// `en_dos_llamadas`: si puede responder `pendiente_confirmacion` y esperar una segunda llamada
    /// con su id.
    pub(super) const fn en_dos_llamadas(&self) -> bool {
        self.aprobacion.is_some() || self.preparar.is_some()
    }

    /// `se_confirma`: si esta llamada la decide la persona.
    fn se_confirma(&self, argumentos: &Argumentos, preparado: Option<&Preparado>) -> bool {
        self.aprobacion
            .as_ref()
            .is_some_and(|aprobacion| (aprobacion.exige)(argumentos, preparado))
    }
}

impl std::fmt::Debug for Herramienta {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Herramienta")
            .field("nombre", &self.nombre)
            .field("nivel", &self.nivel)
            .finish_non_exhaustive()
    }
}

/// `Resultado`.
#[derive(Debug, Clone, PartialEq)]
pub(super) struct Resultado {
    estado: &'static str,
    datos: Option<Value>,
    motivo: Option<String>,
    confirmacion: Option<Value>,
    /// Los que encajan con un nombre: la persona dice cuál.
    varios: Vec<String>,
}

impl Resultado {
    fn nuevo(estado: &'static str) -> Self {
        Self {
            estado,
            datos: None,
            motivo: None,
            confirmacion: None,
            varios: Vec::new(),
        }
    }

    fn error(motivo: impl Into<String>) -> Self {
        Self {
            motivo: Some(motivo.into()),
            ..Self::nuevo("error")
        }
    }

    /// `_con_lo_de_antes`: añade cómo estaba lo que se cambió, si cabe: es lo que permite deshacerlo. Lo que
    /// sigue igual no se repite.
    fn con_lo_de_antes(mut self, antes: &Value) -> Self {
        if self.estado == "ejecutada"
            && let Value::Object(antes) = antes
            && let Some(Value::Object(datos)) = &mut self.datos
        {
            let cambia = |(campo, valor): &(&String, &Value)| datos.get(*campo) != Some(*valor);
            let antes: Map<String, Value> = antes
                .iter()
                .filter(cambia)
                .map(|(campo, valor)| (campo.clone(), valor.clone()))
                .collect();
            if antes.is_empty() {
                return self;
            }
            datos.insert("antes".to_owned(), redactar(&Value::Object(antes)));
            if json_py::volcar(&Value::Object(datos.clone())).len() > LIMITE_DATOS_BYTES {
                datos.shift_remove("antes");
            }
        }
        self
    }

    /// `es_error`.
    pub(super) fn es_error(&self) -> bool {
        matches!(self.estado, "denegada" | "error")
    }

    /// `a_dict()`: los datos si los hay, el motivo y la confirmación si no están vacíos.
    pub(super) fn a_dict(&self) -> Value {
        let mut salida = Map::new();
        salida.insert("estado".to_owned(), Value::from(self.estado));
        if let Some(datos) = &self.datos {
            salida.insert("datos".to_owned(), datos.clone());
        }
        if let Some(motivo) = self.motivo.as_ref().filter(|m| !m.is_empty()) {
            salida.insert("motivo".to_owned(), Value::from(motivo.as_str()));
        }
        if let Some(c) = self
            .confirmacion
            .as_ref()
            .filter(|c| json_py::verdadero(Some(c)))
        {
            salida.insert("confirmacion".to_owned(), c.clone());
        }
        if !self.varios.is_empty() {
            salida.insert("varios".to_owned(), json!(self.varios));
        }
        Value::Object(salida)
    }
}

/// `texto_no_fiable(argumentos)`: rechaza en una llamada que se confirma lo que podría falsear el
/// texto que lee el usuario.
fn texto_no_fiable(valor: &Value, nombre: &str) -> Option<String> {
    match valor {
        Value::Object(mapa) => mapa.iter().find_map(|(clave, elemento)| {
            let nombre = if nombre.is_empty() { clave } else { nombre };
            texto_no_fiable(&Value::from(clave.as_str()), clave)
                .or_else(|| texto_no_fiable(elemento, nombre))
        }),
        Value::Array(lista) => lista.iter().find_map(|e| texto_no_fiable(e, nombre)),
        // Sin la expresión (nunca ocurre) ningún texto es fiable: falla cerrado.
        Value::String(texto) if NO_FIABLE.as_ref().is_none_or(|p| p.is_match(texto)) => {
            Some(format!("{nombre} contiene caracteres no permitidos"))
        }
        _ => None,
    }
}

/// `_en_una_linea(argumentos)`: sin saltos de línea, tabuladores ni comillas angulares, para comprobar lo
/// demás. Valen en un texto que la persona no lee entre comillas, sino ya preparado.
fn en_una_linea(argumentos: &Value) -> Value {
    let Value::Object(mapa) = argumentos else {
        return argumentos.clone();
    };
    let limpio = mapa.iter().map(|(clave, valor)| {
        let valor = valor.as_str().map_or_else(
            || valor.clone(),
            |texto| {
                let partes = texto.split(['\n', '\t', ' ', '«', '»']);
                Value::from(
                    partes
                        .filter(|parte| !parte.is_empty())
                        .collect::<Vec<_>>()
                        .join(" "),
                )
            },
        );
        (clave.clone(), valor)
    });
    Value::Object(limpio.collect())
}

/// `_lo_que_admite(spec)`: qué hay que mandar en un argumento, para que quien se equivoca acierte a la
/// siguiente.
fn lo_que_admite(spec: &Value) -> String {
    if let Some(opciones) = spec.get("enum").and_then(Value::as_array) {
        let opciones: Vec<String> = opciones.iter().map(json_py::texto_py).collect();
        return format!(": {}", opciones.join(", "));
    }
    spec["description"]
        .as_str()
        .filter(|descripcion| !descripcion.is_empty())
        .map_or_else(String::new, |descripcion| format!(": {descripcion}"))
}

/// `valor_valido(spec, valor)`.
pub(super) fn valor_valido(spec: &Value, valor: &Value) -> bool {
    validar_valor(spec, valor, "").is_none()
}

/// `validar_argumentos(esquema, argumentos)`: el subconjunto de JSON Schema que usan las
/// herramientas, estricto y sin claves de más.
pub(super) fn validar_argumentos(esquema: &Value, argumentos: &Value) -> Option<String> {
    let Value::Object(argumentos) = argumentos else {
        return Some("los argumentos deben ser un objeto".to_owned());
    };
    let vacio = Map::new();
    let propiedades = esquema
        .get("properties")
        .and_then(Value::as_object)
        .unwrap_or(&vacio);
    let mut extra: Vec<&str> = argumentos
        .keys()
        .filter(|k| !propiedades.contains_key(*k))
        .map(String::as_str)
        .collect();
    if !extra.is_empty() {
        extra.sort_unstable();
        return Some(format!("argumentos no admitidos: {}", extra.join(", ")));
    }
    let requeridos = esquema.get("required").and_then(Value::as_array);
    for requerido in requeridos.into_iter().flatten().filter_map(Value::as_str) {
        if !argumentos.contains_key(requerido) {
            let admite = propiedades
                .get(requerido)
                .map_or_else(String::new, lo_que_admite);
            return Some(format!("falta «{requerido}»{admite}"));
        }
    }
    argumentos
        .iter()
        .find_map(|(nombre, valor)| validar_valor(&propiedades[nombre], valor, nombre))
}

fn validar_lista(spec: &Value, valor: &Value, nombre: &str) -> Option<String> {
    let Value::Array(lista) = valor else {
        return Some(format!("{nombre} debe ser una lista"));
    };
    let tamano = |clave, defecto| spec.get(clave).and_then(Value::as_u64).unwrap_or(defecto);
    let elementos = u64::try_from(lista.len()).unwrap_or(u64::MAX);
    if !(tamano("minItems", 0)..=tamano("maxItems", 50)).contains(&elementos) {
        return Some(format!(
            "{nombre} no tiene un número de elementos permitido"
        ));
    }
    lista
        .iter()
        .find_map(|elemento| validar_valor(&spec["items"], elemento, nombre))
}

/// Compara un número con un tope entero: exacto si los dos son enteros.
fn comparar(valor: &Value, tope: i64) -> Option<Ordering> {
    match super::entero_json(valor) {
        Some(entero) => Some(entero.cmp(&i128::from(tope))),
        // Los topes de un número con decimales son pequeños: caben exactos en un `f64`.
        None => valor.as_f64()?.partial_cmp(&Value::from(tope).as_f64()?),
    }
}

/// `TEXTO_OMITIDO`: lo que deja en la auditoría un argumento escrito con libertad.
const TEXTO_OMITIDO: &str = "(texto)";

/// `_cerrado`: el esquema solo admite números, opciones o identificadores.
fn cerrado(spec: &Value) -> bool {
    match spec["type"].as_str() {
        Some("object") => spec["properties"]
            .as_object()
            .is_none_or(|propias| propias.values().all(cerrado)),
        Some("array") => cerrado(&spec["items"]),
        Some("string") => spec.get("enum").is_some() || spec.get("pattern").is_some(),
        _ => true,
    }
}

/// `REFERENCIAS`: dicen de cuál se habla. No guardan nada, y con el nombre de un modelo coincidiría
/// cualquier consulta.
const REFERENCIAS: [&str; 5] = ["modelo", "cual", "recurso", "proyecto", "plantilla"];

/// `_libres`: lo escrito con libertad en unos argumentos ya validados; es lo que puede quedar
/// guardado.
fn libres<'a>(spec: &Value, valor: &'a Value) -> Vec<&'a str> {
    match valor {
        Value::Object(partes) => partes
            .iter()
            .filter(|(nombre, _)| !REFERENCIAS.contains(&nombre.as_str()))
            .flat_map(|(nombre, parte)| libres(&spec["properties"][nombre], parte))
            .collect(),
        Value::Array(partes) => partes
            .iter()
            .flat_map(|parte| libres(&spec["items"], parte))
            .collect(),
        Value::String(texto) if !cerrado(spec) => vec![texto],
        _ => Vec::new(),
    }
}

/// `auditables`: los argumentos que pueden quedar en la auditoría y si la llamada es privada. De lo
/// que se escribe con libertad se anota que llegó, no lo que dice; tampoco el detalle, que puede
/// citarlo, salvo el motivo de una denegada, que escribe este servidor.
fn auditables(
    nombre: &str,
    esquema: Option<&Value>,
    argumentos: &Value,
) -> Result<(Value, bool), FalloInterno> {
    if herramienta_privada(&Value::from(nombre))? {
        return Ok((json!({}), true));
    }
    let Value::Object(argumentos) = argumentos else {
        return Ok((json!({}), false));
    };
    let mut privada = false;
    let vistos = argumentos.iter().map(|(clave, valor)| {
        let spec = esquema.and_then(|e| e.get("properties")?.get(clave));
        let visible = spec.is_some_and(|s| cerrado(s) && validar_valor(s, valor, clave).is_none());
        privada |= !visible;
        let visto = if visible {
            valor.clone()
        } else {
            Value::from(TEXTO_OMITIDO)
        };
        (clave.clone(), visto)
    });
    let vistos = Value::Object(vistos.collect());
    Ok((vistos, privada))
}

fn validar_valor(spec: &Value, valor: &Value, nombre: &str) -> Option<String> {
    match (spec.get("type").and_then(Value::as_str), valor) {
        (Some("object"), v) => {
            return validar_argumentos(spec, v).map(|error| format!("{nombre}: {error}"));
        }
        (Some("array"), v) => return validar_lista(spec, v, nombre),
        (Some("number"), v) if !v.is_number() => {
            return Some(format!("{nombre} debe ser un número"));
        }
        (Some("string"), v) if !v.is_string() => return Some(format!("{nombre} debe ser texto")),
        (Some("boolean"), v) if !v.is_boolean() => {
            return Some(format!("{nombre} debe ser verdadero o falso"));
        }
        (Some("integer"), v) if super::entero_json(v).is_none() => {
            return Some(format!("{nombre} debe ser un entero"));
        }
        _ => {}
    }
    if let Value::String(texto) = valor {
        let minimo = spec.get("minLength").and_then(Value::as_u64).unwrap_or(0);
        if u64::try_from(texto.chars().count()).unwrap_or(0) < minimo {
            return Some(format!("{nombre} es más corto que el mínimo permitido"));
        }
        let maximo = spec.get("maxLength").and_then(Value::as_u64).unwrap_or(200);
        if u64::try_from(texto.chars().count()).unwrap_or(u64::MAX) > maximo {
            return Some(format!("{nombre} supera la longitud permitida"));
        }
    }
    if let Some(opciones) = spec.get("enum").and_then(Value::as_array)
        && !opciones.contains(valor)
    {
        let admite = lo_que_admite(spec);
        return Some(format!("«{nombre}» no admite ese valor{admite}"));
    }
    if let Some(patron) = spec.get("pattern").and_then(Value::as_str)
        && let Value::String(texto) = valor
        && !regex::Regex::new(&format!("^(?:{patron})$")).is_ok_and(|r| r.is_match(texto))
    {
        let admite = lo_que_admite(spec);
        return Some(format!("«{nombre}» no admite ese valor{admite}"));
    }
    let tope = |clave| spec.get(clave).and_then(Value::as_i64);
    if let Some(minimo) = tope("minimum")
        && comparar(valor, minimo) == Some(Ordering::Less)
    {
        return Some(format!("{nombre} debe ser al menos {minimo}"));
    }
    if let Some(maximo) = tope("maximum")
        && comparar(valor, maximo) == Some(Ordering::Greater)
    {
        return Some(format!("{nombre} no puede superar {maximo}"));
    }
    None
}

/// `huella(argumentos)`: SHA-256 de `json.dumps(argumentos, sort_keys=True, ensure_ascii=False)`.
/// Una confirmación solo vale para la llamada que se confirmó.
pub(super) fn huella(argumentos: &Value) -> String {
    let canonico = json_py::volcar(&json_py::ordenar_claves(argumentos));
    super::hex(&Sha256::digest(canonico.as_bytes()))
}

/// `MOTIVO_POR_ESTADO`.
fn motivo_por_estado(estado: EstadoConfirmacion) -> &'static str {
    match estado {
        EstadoConfirmacion::Caducada => "la confirmación caducó",
        EstadoConfirmacion::NoCoincide => "la confirmación no corresponde a esta llamada",
        EstadoConfirmacion::Invalida => "la confirmación no tiene una firma válida",
        _ => "confirmación desconocida o ya usada",
    }
}

/// `CAUSA_POR_ESTADO`.
fn causa_por_estado(estado: EstadoConfirmacion) -> Causa {
    match estado {
        EstadoConfirmacion::Caducada => Causa::Caducada,
        EstadoConfirmacion::Invalida => Causa::Veto,
        _ => Causa::Modelo,
    }
}

/// Un fallo que el invocador no captura: en el servidor acaba en «fallo interno del servidor».
#[derive(Debug)]
pub(super) struct FalloInterno(pub(super) String);

impl From<Fallo> for FalloInterno {
    fn from(fallo: Fallo) -> Self {
        match fallo {
            Fallo::Limite(m) | Fallo::Interno(m) => Self(m),
            Fallo::Firma => Self("FirmaInvalida".to_owned()),
            Fallo::Caducada => Self("KeyError".to_owned()),
        }
    }
}

impl From<std::io::Error> for FalloInterno {
    fn from(error: std::io::Error) -> Self {
        Self(error.to_string())
    }
}

/// Por qué no se llegó a pedir la decisión.
enum Rechazo {
    /// Los límites de seguridad.
    Limite(String),
    /// La herramienta no pudo preparar la acción o contar su efecto.
    Herramienta(Causa, String),
    Interno(FalloInterno),
}

impl From<ErrorHerramienta> for Rechazo {
    fn from(fallo: ErrorHerramienta) -> Self {
        match fallo {
            ErrorHerramienta::Esperado(causa, motivo) => Self::Herramienta(causa, motivo),
            ErrorHerramienta::Interno => Self::Interno(FalloInterno(
                "la aprobación del catálogo no se puede redactar".to_owned(),
            )),
        }
    }
}

impl From<Fallo> for Rechazo {
    fn from(fallo: Fallo) -> Self {
        match fallo {
            Fallo::Limite(motivo) => Self::Limite(motivo),
            otro => Self::Interno(otro.into()),
        }
    }
}

impl From<FalloInterno> for Rechazo {
    fn from(fallo: FalloInterno) -> Self {
        Self::Interno(fallo)
    }
}

/// `Invocador`.
pub(super) struct Invocador {
    herramientas: Vec<Herramienta>,
    confirmaciones: Confirmaciones,
    auditoria: Auditoria,
    /// Qué se enseña y qué permite la persona del asistente.
    areas: Rc<Areas>,
    marcas: Rc<Marcas>,
    procedencia: Option<Procedencia>,
    /// Pasa los nombres a identificadores.
    referencias: Referencias,
    /// Lo preparado vive en memoria: si el servidor se reinicia, se vuelve a preparar y a decidir.
    preparado: RefCell<Option<(String, Preparado)>>,
    /// Lo que ya ha salido a un catálogo de Internet, con permiso o antes de leer nada, y los modelos
    /// que ha dicho él.
    ya_fuera: RefCell<HashSet<String>>,
}

impl std::fmt::Debug for Invocador {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Invocador")
            .field("herramientas", &self.herramientas)
            .finish_non_exhaustive()
    }
}

/// Lo que se audita de una llamada, además de la herramienta y sus argumentos.
#[derive(Debug, Default)]
struct Anotacion<'a> {
    /// El nivel de esta llamada, si no es el de la herramienta.
    nivel: Option<Nivel>,
    causa: Option<Causa>,
    detalle: Option<String>,
    confirmado_por: Option<&'static str>,
    confirmacion_id: Option<&'a Value>,
}

impl Invocador {
    pub(super) fn new(
        herramientas: Vec<Herramienta>,
        confirmaciones: Confirmaciones,
        auditoria: Auditoria,
        areas: Rc<Areas>,
        marcas: Rc<Marcas>,
        procedencia: Option<Procedencia>,
        referencias: Referencias,
    ) -> Self {
        let invocador = Self {
            herramientas,
            confirmaciones,
            auditoria,
            areas,
            marcas,
            procedencia,
            referencias,
            preparado: RefCell::default(),
            ya_fuera: RefCell::default(),
        };
        invocador.cambio_el_catalogo();
        invocador
    }

    /// `catalogo()`: las herramientas que se enseñan ahora, en el orden del registro.
    pub(super) fn catalogo(&self) -> impl Iterator<Item = &Herramienta> {
        self.retener_lo_que_espera();
        self.herramientas
            .iter()
            .filter(|h| self.areas.visible(&h.nombre))
    }

    pub(super) fn cambio_el_catalogo(&self) -> bool {
        self.retener_lo_que_espera();
        self.areas.consumir_cambio()
    }

    /// La persona decide o deja caducar la petición sin que el modelo llame a nada: se mira cada
    /// vez.
    fn retener_lo_que_espera(&self) {
        self.areas
            .retener(self.confirmaciones.herramienta_en_espera());
    }

    /// `invocar(nombre, argumentos, confirmacion_id)`.
    pub(super) fn invocar(
        &self,
        nombre: &str,
        argumentos: &Value,
        confirmacion_id: Option<&Value>,
    ) -> Result<Resultado, FalloInterno> {
        let Some(herramienta) = self.herramientas.iter().find(|h| h.nombre == nombre) else {
            let causa = Causa::Modelo;
            return self.denegar(
                nombre,
                None,
                argumentos,
                "herramienta no registrada",
                causa,
                None,
            );
        };
        if !self.areas.permitida(nombre) {
            return self.denegar(
                nombre,
                Some(herramienta),
                argumentos,
                "la sesión del asistente no incluye esta herramienta",
                Causa::Veto,
                None,
            );
        }
        let normalizados = match (&herramienta.normalizar, argumentos) {
            (Some(normalizar), Value::Object(llegados)) => {
                Some(Value::Object(normalizar(llegados)))
            }
            _ => None,
        };
        let argumentos = normalizados.as_ref().unwrap_or(argumentos);
        let (argumentos, pista) = match self.referencias.resolver(&herramienta.esquema, argumentos)
        {
            Ok(resueltos) => resueltos,
            Err(fallo) => {
                let auditado = format!(
                    "argumentos no válidos: {} no se pudo resolver",
                    fallo.argumento
                );
                let causa = Causa::Modelo;
                self.denegar(
                    nombre,
                    Some(herramienta),
                    argumentos,
                    &auditado,
                    causa,
                    None,
                )?;
                return Ok(Resultado {
                    motivo: Some(format!("argumentos no válidos: {}", fallo.mensaje)),
                    varios: fallo.varios,
                    ..Resultado::nuevo("denegada")
                });
            }
        };
        let mut resultado = self.invocar_resuelta(herramienta, &argumentos, confirmacion_id)?;
        // Lo que falló hablaba de algo que no está en su lista: decir qué hay ahorra ir a buscarlo.
        if resultado.estado == "error"
            && !pista.is_empty()
            && let Some(motivo) = &mut resultado.motivo
        {
            motivo.push(' ');
            motivo.push_str(&pista);
        }
        Ok(resultado)
    }

    /// `_invocar`: la llamada con sus identificadores ya resueltos.
    fn invocar_resuelta(
        &self,
        herramienta: &Herramienta,
        argumentos: &Value,
        confirmacion_id: Option<&Value>,
    ) -> Result<Resultado, FalloInterno> {
        let nombre = herramienta.nombre.as_str();
        if let Some(error) = validar_argumentos(&herramienta.esquema, argumentos) {
            let motivo = format!("argumentos no válidos: {error}");
            let causa = Causa::Modelo;
            return self.denegar(nombre, Some(herramienta), argumentos, &motivo, causa, None);
        }
        let Value::Object(validados) = argumentos else {
            return Err(FalloInterno("argumentos sin validar".to_owned()));
        };
        let de_mas = self.pregunta_de_mas(herramienta, validados, None);
        let aprobacion = herramienta.aprobacion.as_ref();
        let no_fiable = if de_mas.is_some() || aprobacion.is_some_and(|a| a.lee_lo_preparado) {
            texto_no_fiable(&en_una_linea(argumentos), "")
        } else if aprobacion.is_some() {
            texto_no_fiable(argumentos, "")
        } else {
            None
        };
        if let Some(error) = no_fiable {
            let motivo = format!("argumentos no válidos: {error}");
            // Lo que podría engañar a quien lo aprueba no se enseña.
            let causa = Causa::Veto;
            return self.denegar(nombre, Some(herramienta), argumentos, &motivo, causa, None);
        }
        if let Some(preparar) = &herramienta.preparar {
            return match confirmacion_id {
                None => {
                    let pedida = self.preparar(herramienta, preparar, validados);
                    self.pedida_o_error(herramienta, argumentos, pedida)
                }
                Some(cid) => self.resolver_confirmacion(herramienta, validados, cid),
            };
        }
        let tras_privado = herramienta
            .aprobacion
            .as_ref()
            .is_some_and(|a| a.tras_privado && self.marcas.puesta(Marca::Privado));
        if herramienta.nivel == Nivel::Lectura && !tras_privado {
            return self.ejecutar(
                herramienta,
                validados,
                Fase::default(),
                Anotacion::default(),
            );
        }
        // Lo que navega como `ui_filtrar` se hace solo hasta que en la sesión se lee algo de la persona.
        let sin_nada_suyo = aprobacion.is_some_and(|a| a.tras_privado) && !tras_privado;
        let confirmada = !sin_nada_suyo && herramienta.se_confirma(validados, None);
        let ya_pedida = if de_mas.is_some() && confirmacion_id.is_none() {
            // Su esquema no lleva `confirmacion_id`: el modelo repite la llamada tal cual.
            self.confirmaciones
                .id_en_espera(nombre, &huella(argumentos))
                .map(Value::from)
        } else {
            None
        };
        match confirmacion_id.or(ya_pedida.as_ref()) {
            _ if !confirmada && de_mas.is_none() => match self.confirmaciones.registrar_accion() {
                Err(Fallo::Limite(motivo)) => Ok(Resultado::error(motivo)),
                Err(otro) => Err(otro.into()),
                Ok(()) => {
                    // Una llamada eximida no destruye nada: se registra como la acción que es.
                    let nivel = (herramienta.nivel == Nivel::Destructiva).then_some(Nivel::Accion);
                    let anotacion = Anotacion {
                        nivel,
                        ..Anotacion::default()
                    };
                    self.ejecutar(herramienta, validados, Fase::default(), anotacion)
                }
            },
            None => match self.pedir_confirmacion(herramienta, validados, None) {
                Err(Rechazo::Limite(motivo)) => Ok(Resultado::error(motivo)),
                pedida => self.pedida_o_error(herramienta, argumentos, pedida),
            },
            Some(cid) => self.resolver_confirmacion(herramienta, validados, cid),
        }
    }

    /// Por qué pregunta un cambio que se haría solo: con texto de otros en la conversación, pudo pedirlo
    /// ese texto; y si se ha pedido hablando y no tiene vuelta fácil, pudo oírse mal.
    fn pregunta_de_mas(
        &self,
        herramienta: &Herramienta,
        argumentos: &Argumentos,
        preparado: Option<&Preparado>,
    ) -> Option<&'static str> {
        if !matches!(herramienta.nivel, Nivel::Accion | Nivel::Destructiva)
            || herramienta.se_confirma(argumentos, preparado)
        {
            return None;
        }
        if herramienta.operacion["within_approval"] != true && self.marcas.puesta(Marca::DeFuera) {
            return Some("por_lo_leido");
        }
        (herramienta.operacion["asks_if_spoken"] == true && self.marcas.hablando())
            .then_some("por_lo_oido")
    }

    /// La petición, o el motivo por el que no se pudo hacer. Sin saber el efecto no se pide permiso.
    fn pedida_o_error(
        &self,
        herramienta: &Herramienta,
        argumentos: &Value,
        pedida: Result<Resultado, Rechazo>,
    ) -> Result<Resultado, FalloInterno> {
        let (causa, motivo) = match pedida {
            Ok(resultado) => return Ok(resultado),
            Err(Rechazo::Interno(fallo)) => return Err(fallo),
            Err(Rechazo::Limite(motivo)) => (Causa::Veto, redactar_texto(&motivo)),
            Err(Rechazo::Herramienta(causa, motivo)) => (causa, redactar_texto(&motivo)),
        };
        self.auditar(
            &herramienta.nombre,
            Some(herramienta),
            argumentos,
            "error",
            Anotacion {
                causa: Some(causa),
                detalle: Some(motivo.clone()),
                ..Anotacion::default()
            },
        )?;
        Ok(Resultado::error(motivo))
    }

    /// Primera llamada de una orden en dos fases: enseña lo que va a pasar y pide la decisión.
    fn preparar(
        &self,
        herramienta: &Herramienta,
        preparar: &Preparar,
        argumentos: &Argumentos,
    ) -> Result<Resultado, Rechazo> {
        // Antes de preparar: lo que falla también llega al modelo, con el motivo.
        self.anotar_lectura(herramienta);
        self.exigir_permiso_para_preparar(herramienta, argumentos)?;
        let preparado = preparar(argumentos)?;
        if preparado.accion.is_some()
            || herramienta.se_confirma(argumentos, Some(&preparado))
            || self
                .pregunta_de_mas(herramienta, argumentos, Some(&preparado))
                .is_some()
        {
            return self.pedir_confirmacion(herramienta, argumentos, Some(preparado));
        }
        self.confirmaciones.registrar_accion()?;
        let fase = Fase {
            preparado: Some(&preparado),
            firma: None,
        };
        let hecho = self.ejecutar(herramienta, argumentos, fase, Anotacion::default())?;
        Ok(hecho.con_lo_de_antes(&preparado.datos))
    }

    fn pedir_confirmacion(
        &self,
        herramienta: &Herramienta,
        argumentos: &Argumentos,
        preparado: Option<Preparado>,
    ) -> Result<Resultado, Rechazo> {
        let como_valor = Value::Object(argumentos.clone());
        let de_mas = self.pregunta_de_mas(herramienta, argumentos, preparado.as_ref());
        let automatica =
            !herramienta.se_confirma(argumentos, preparado.as_ref()) && de_mas.is_none();
        // Antes de redactar el efecto: si falla la consulta que cita, su motivo también llega al modelo.
        if de_mas.is_none() && !automatica {
            self.anotar_lectura(herramienta);
        }
        let (impacto, objetivo) = match &herramienta.aprobacion {
            Some(aprobacion) if de_mas.is_none() && !automatica => (
                (aprobacion.impacto)(argumentos, preparado.as_ref())?,
                Some((aprobacion.objetivo)(argumentos)?),
            ),
            // Sin efecto que redactar va el título, y con él los datos de esta llamada: la app los
            // enseña si pregunta.
            _ => (herramienta.titulo.clone(), None),
        };
        if herramienta.operacion["foreign"] == true {
            self.marcas.poner(Marca::DeFuera);
        }
        let firma = preparado.as_ref().and_then(|preparado| {
            let accion = preparado.accion.as_ref()?;
            Some(json!({"accion": accion, "huella": preparado.huella}))
        });
        let huella_argumentos = huella(&como_valor);
        // `pedir` devuelve el id y la solicitud leídos bajo el mismo bloqueo.
        let (visibles, privada) =
            auditables(&herramienta.nombre, Some(&herramienta.esquema), &como_valor)?;
        let (cid, solicitud) = self.confirmaciones.pedir(&Peticion {
            herramienta: &herramienta.nombre,
            huella: &huella_argumentos,
            impacto: &impacto,
            objetivo: objetivo.as_deref(),
            nivel: herramienta.nivel.valor(),
            argumentos: &visibles,
            firma: firma.as_ref(),
            automatica,
            privada,
        })?;
        // La app firma `herramienta`, `huella` y `expira_ms`: lo que ve el usuario en la tarjeta y
        // lo que se ejecuta son el mismo dato, y la aprobación no se alarga reescribiendo el
        // pendiente.
        let mut confirmacion = Map::new();
        confirmacion.insert("id".to_owned(), Value::from(cid.as_str()));
        for campo in ["herramienta", "huella", "expira_ms"] {
            let valor = solicitud.get(campo).cloned().unwrap_or(Value::Null);
            confirmacion.insert(campo.to_owned(), valor);
        }
        confirmacion.insert("impacto".to_owned(), Value::from(impacto.as_str()));
        confirmacion.insert("nivel".to_owned(), Value::from(herramienta.nivel.valor()));
        if let Some(objetivo) = objetivo.filter(|objetivo| !objetivo.is_empty()) {
            confirmacion.insert("objetivo".to_owned(), Value::from(objetivo));
        }
        if let Some(firma) = firma {
            confirmacion.insert("firma".to_owned(), firma);
        }
        if automatica || de_mas.is_some() {
            confirmacion.insert("argumentos".to_owned(), como_valor.clone());
        }
        if let Some(porque) = de_mas {
            confirmacion.insert(porque.to_owned(), Value::Bool(true));
        }
        let cid_valor = Value::from(cid.as_str());
        self.auditar(
            &herramienta.nombre,
            Some(herramienta),
            &como_valor,
            "pendiente",
            Anotacion {
                detalle: Some(impacto),
                confirmacion_id: Some(&cid_valor),
                ..Anotacion::default()
            },
        )?;
        let datos = preparado
            .as_ref()
            .map(|preparado| redactar(&preparado.datos));
        if let Some(preparado) = preparado {
            *self.preparado.borrow_mut() = Some((cid, preparado));
        }
        let motivo = if automatica {
            "Preparado, aún sin hacer. Brida lo autoriza sola: si los datos encajan con lo pedido, \
             repite la llamada con confirmacion_id."
        } else if de_mas.is_some() && !herramienta.en_dos_llamadas() {
            "Aún sin hacer: pide a la persona que lo confirme en Brida y acaba tu respuesta. Cuando lo haga \
             te lo dirá, y entonces repite la misma llamada."
        } else {
            "Aún sin hacer: pide a la persona que lo confirme en Brida y acaba tu respuesta. Cuando lo haga \
             te lo dirá, y entonces repite la misma llamada con confirmacion_id."
        };
        Ok(Resultado {
            datos,
            motivo: Some(motivo.to_owned()),
            confirmacion: Some(Value::Object(confirmacion)),
            ..Resultado::nuevo("pendiente_confirmacion")
        })
    }

    fn resolver_confirmacion(
        &self,
        herramienta: &Herramienta,
        argumentos: &Argumentos,
        cid: &Value,
    ) -> Result<Resultado, FalloInterno> {
        let como_valor = Value::Object(argumentos.clone());
        let denegar = |motivo: &str, causa: Causa| {
            self.denegar(
                &herramienta.nombre,
                Some(herramienta),
                &como_valor,
                motivo,
                causa,
                Some(cid),
            )
        };
        let esta_preparado = self
            .preparado
            .borrow()
            .as_ref()
            .is_some_and(|(suyo, _)| cid.as_str() == Some(suyo));
        if herramienta.preparar.is_some() && !esta_preparado {
            return denegar(
                "lo preparado ya no está: repite la llamada sin confirmacion_id",
                Causa::Caducada,
            );
        }
        let decide_la_persona = {
            let guardado = self.preparado.borrow();
            let preparado = guardado.as_ref().filter(|_| esta_preparado);
            herramienta.se_confirma(argumentos, preparado.map(|(_, preparado)| preparado))
        };
        let espera = if decide_la_persona {
            Duration::ZERO
        } else {
            ESPERA_AUTOMATICA
        };
        let consumo = match self.consumir(herramienta, &como_valor, cid, espera) {
            Ok(consumo) => consumo,
            // Registro de aprobaciones usadas ilegible: se rechaza y queda auditado.
            Err(Fallo::Limite(motivo)) => return denegar(&motivo, Causa::Veto),
            Err(otro) => return Err(otro.into()),
        };
        if consumo.estado == EstadoConfirmacion::Pendiente {
            return Ok(Resultado {
                motivo: Some(
                    "La persona aún no lo ha confirmado: acaba tu respuesta, te lo dirá cuando lo haga."
                        .to_owned(),
                ),
                confirmacion: Some(json!({"id": cid})),
                ..Resultado::nuevo("pendiente_confirmacion")
            });
        }
        if consumo.estado == EstadoConfirmacion::NoCoincide {
            return denegar(
                motivo_por_estado(consumo.estado),
                causa_por_estado(consumo.estado),
            );
        }
        let preparado = if esta_preparado {
            self.preparado.borrow_mut().take()
        } else {
            None
        };
        if consumo.estado != EstadoConfirmacion::Aprobada {
            return denegar(
                motivo_por_estado(consumo.estado),
                causa_por_estado(consumo.estado),
            );
        }
        self.ejecutar(
            herramienta,
            argumentos,
            Fase {
                preparado: preparado.as_ref().map(|(_, preparado)| preparado),
                firma: consumo.firma_accion.as_ref(),
            },
            Anotacion {
                confirmado_por: consumo.por,
                confirmacion_id: Some(cid),
                ..Anotacion::default()
            },
        )
    }

    /// Reclama la decisión. La automática se espera: la app la está firmando mientras el modelo
    /// repite la llamada.
    fn consumir(
        &self,
        herramienta: &Herramienta,
        argumentos: &Value,
        cid: &Value,
        espera: Duration,
    ) -> Result<Consumo, Fallo> {
        let inicio = Instant::now();
        loop {
            let consumo =
                self.confirmaciones
                    .consumir(cid, &herramienta.nombre, &huella(argumentos))?;
            if consumo.estado != EstadoConfirmacion::Pendiente || inicio.elapsed() >= espera {
                return Ok(consumo);
            }
            thread::sleep(PASO_ESPERA);
        }
    }

    fn ejecutar(
        &self,
        herramienta: &Herramienta,
        argumentos: &Argumentos,
        fase: Fase<'_>,
        anotacion: Anotacion<'_>,
    ) -> Result<Resultado, FalloInterno> {
        let como_valor = Value::Object(argumentos.clone());
        let fallo = |causa: Causa, motivo: String, anotacion: Anotacion<'_>| {
            self.auditar(
                &herramienta.nombre,
                Some(herramienta),
                &como_valor,
                "error",
                Anotacion {
                    causa: Some(causa),
                    detalle: Some(motivo.clone()),
                    ..anotacion
                },
            )?;
            Ok(Resultado::error(motivo))
        };
        // Antes de ejecutar: lo que falla también llega al modelo, con el motivo.
        self.anotar_lectura(herramienta);
        if herramienta.operacion["foreign"] == true {
            self.marcas.poner(Marca::DeFuera);
        }
        if !self.anotar_lo_que_guarda(herramienta, &como_valor) {
            return fallo(
                Causa::Brida,
                "no se pudo anotar de dónde sale ese texto; Brida no lo guardó".to_owned(),
                anotacion,
            );
        }
        let datos = match (herramienta.ejecutar)(argumentos, fase) {
            Ok(datos) => redactar_hasta(&datos, LIMITE_DATOS_BYTES),
            Err(ErrorHerramienta::Esperado(causa, mensaje)) => {
                return fallo(causa, redactar_texto(&mensaje), anotacion);
            }
            Err(ErrorHerramienta::Interno) => {
                // El `log.exception` del original, sin la traza.
                let _ = writeln!(
                    std::io::stderr(),
                    "ERROR:brida_mcp:fallo inesperado en la herramienta {}",
                    herramienta.nombre
                );
                let motivo = "fallo interno de la herramienta".to_owned();
                return fallo(Causa::Brida, motivo, anotacion);
            }
        };
        if json_py::volcar(&datos).len() > LIMITE_DATOS_BYTES {
            return fallo(
                Causa::Brida,
                "el resultado supera 2 KB y no se entrega al modelo".to_owned(),
                anotacion,
            );
        }
        self.anotar_lo_que_sale(herramienta, argumentos, &datos);
        self.auditar(
            &herramienta.nombre,
            Some(herramienta),
            &como_valor,
            "ejecutada",
            anotacion,
        )?;
        Ok(Resultado {
            datos: Some(datos),
            ..Resultado::nuevo("ejecutada")
        })
    }

    /// Lo preparado y el efecto de la tarjeta también se enseñan al modelo: cuentan como leídos aunque
    /// la persona no lo apruebe.
    fn anotar_lectura(&self, herramienta: &Herramienta) {
        if herramienta.operacion["private"] == true {
            self.marcas.poner(Marca::Privado);
        }
    }

    /// Preparar una descarga ya manda fuera el nombre que escribe el modelo, y su tarjeta llegaría
    /// tarde.
    fn exigir_permiso_para_preparar(
        &self,
        herramienta: &Herramienta,
        argumentos: &Argumentos,
    ) -> Result<(), Rechazo> {
        let sale = &herramienta.operacion["execution"]["prepare"]["after_private"];
        let (Some(cual), Some(pregunta)) = (sale["arg"].as_str(), sale["ask"].as_str()) else {
            return Ok(());
        };
        let permitido = argumentos
            .get(cual)
            .and_then(Value::as_str)
            .is_some_and(|texto| self.ya_fuera.borrow().contains(texto));
        if permitido || !self.marcas.puesta(Marca::Privado) {
            return Ok(());
        }
        Err(Rechazo::Herramienta(
            Causa::Modelo,
            format!(
                "Usa antes {pregunta} con el mismo {cual}: la persona decide si ese nombre sale de su Mac."
            ),
        ))
    }

    fn anotar_lo_que_sale(
        &self,
        herramienta: &Herramienta,
        argumentos: &Argumentos,
        datos: &Value,
    ) {
        let mut ya_fuera = self.ya_fuera.borrow_mut();
        let va_fuera = herramienta
            .aprobacion
            .as_ref()
            .is_some_and(|a| a.tras_privado);
        // Lo que se queda en el Mac, como filtrar el Inventario, no cuenta: no ha salido.
        if va_fuera && herramienta.se_confirma(argumentos, None) {
            ya_fuera.extend(
                argumentos
                    .values()
                    .filter_map(Value::as_str)
                    .map(str::to_owned),
            );
        }
        if herramienta.operacion["foreign"] == true && herramienta.operacion["private"] != true {
            let listas = datos.as_object().into_iter().flat_map(Map::values);
            let filas = listas.filter_map(Value::as_array).flatten();
            ya_fuera.extend(
                filas
                    .filter_map(|fila| fila["recurso"].as_str())
                    .map(str::to_owned),
            );
        }
    }

    /// Lo que se guarda desde una conversación marcada la marca donde se vuelva a leer. Falso si no se
    /// pudo anotar: entonces no se guarda.
    fn anotar_lo_que_guarda(&self, herramienta: &Herramienta, argumentos: &Value) -> bool {
        let Some(procedencia) = &self.procedencia else {
            return true;
        };
        !matches!(herramienta.nivel, Nivel::Accion | Nivel::Destructiva)
            || !self.marcas.puesta(Marca::DeFuera)
            || procedencia
                .anotar(&libres(&herramienta.esquema, argumentos))
                .is_ok()
    }

    fn denegar(
        &self,
        nombre: &str,
        herramienta: Option<&Herramienta>,
        argumentos: &Value,
        motivo: &str,
        causa: Causa,
        confirmacion_id: Option<&Value>,
    ) -> Result<Resultado, FalloInterno> {
        self.auditar(
            nombre,
            herramienta,
            argumentos,
            "denegada",
            Anotacion {
                causa: Some(causa),
                detalle: Some(motivo.to_owned()),
                confirmacion_id,
                ..Anotacion::default()
            },
        )?;
        Ok(Resultado {
            motivo: Some(motivo.to_owned()),
            ..Resultado::nuevo("denegada")
        })
    }

    fn auditar(
        &self,
        nombre: &str,
        herramienta: Option<&Herramienta>,
        argumentos: &Value,
        estado: &str,
        anotacion: Anotacion<'_>,
    ) -> Result<(), FalloInterno> {
        let (visibles, privada) = auditables(
            herramienta.map_or(nombre, |h| h.nombre.as_str()),
            herramienta.map(|h| &h.esquema),
            argumentos,
        )?;
        let resumen = match (herramienta, argumentos) {
            (Some(h), Value::Object(a)) => {
                h.resumen_auditoria.as_ref().map(|f| Value::Object(f(a)))
            }
            _ => None,
        };
        let sin_detalle = privada && (estado != "denegada" || visibles == json!({}));
        self.auditoria.registrar(Evento {
            herramienta: Value::from(nombre),
            nivel: herramienta.map_or(Value::Null, |h| {
                Value::from(anotacion.nivel.unwrap_or(h.nivel).valor())
            }),
            argumentos: visibles,
            estado,
            causa: anotacion.causa,
            detalle: anotacion.detalle.filter(|_| !sin_detalle).map(Value::from),
            resumen,
            confirmado_por: anotacion.confirmado_por,
            confirmacion_id: anotacion
                .confirmacion_id
                .and_then(Value::as_str)
                .map(str::to_owned),
        })?;
        Ok(())
    }
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn huella_canonica_como_python() {
        // `huella({"b": True, "a": "ñ"})` del original.
        assert_eq!(
            huella(&json!({"b": true, "a": "ñ"})),
            "8a3abee4eb523de5eb82804d9a4208675d33460218824ac52693473489a8b0af"
        );
    }

    #[test]
    fn validacion_estricta() {
        let esquema = json!({
            "type": "object",
            "properties": {
                "s": {"type": "string", "minLength": 1, "maxLength": 3, "enum": ["ab", "ñññ"]},
                "b": {"type": "boolean"}
            },
            "required": ["s"],
            "additionalProperties": false
        });
        let v = |a: Value| validar_argumentos(&esquema, &a);
        assert_eq!(
            v(json!([])).as_deref(),
            Some("los argumentos deben ser un objeto")
        );
        assert_eq!(
            v(json!({"z": 1, "y": 2})).as_deref(),
            Some("argumentos no admitidos: y, z")
        );
        assert_eq!(v(json!({"b": true})).as_deref(), Some("falta «s»: ab, ñññ"));
        assert_eq!(v(json!({"s": 1})).as_deref(), Some("s debe ser texto"));
        assert_eq!(v(json!({"s": "ñññ"})), None);
        assert_eq!(
            v(json!({"s": ""})).as_deref(),
            Some("s es más corto que el mínimo permitido")
        );
        assert_eq!(
            v(json!({"s": "abcd"})).as_deref(),
            Some("s supera la longitud permitida")
        );
        assert_eq!(
            v(json!({"s": "x"})).as_deref(),
            Some("«s» no admite ese valor: ab, ñññ")
        );
        assert_eq!(
            v(json!({"s": "ab", "b": 1})).as_deref(),
            Some("b debe ser verdadero o falso")
        );
    }

    #[test]
    fn listas_objetos_y_numeros_se_validan_por_dentro() {
        let esquema = json!({"type": "object", "additionalProperties": false, "properties": {
            "ids": {"type": "array", "minItems": 1, "maxItems": 2,
                    "items": {"type": "string", "enum": ["a", "b"]}},
            "guia": {"type": "number", "minimum": 0, "maximum": 10},
            "resta": {"type": "integer", "minimum": -5, "maximum": -1},
            "caja": {"type": "object", "additionalProperties": false, "required": ["x"],
                     "properties": {"x": {"type": "integer"}}}}});
        for valido in [
            json!({"ids": ["a", "b"]}),
            json!({"guia": 3.5}),
            json!({"guia": 10}),
            json!({"resta": -5}),
            json!({"caja": {"x": 1}}),
        ] {
            assert_eq!(validar_argumentos(&esquema, &valido), None, "{valido}");
        }
        for (invalido, motivo) in [
            (
                json!({"ids": []}),
                "ids no tiene un número de elementos permitido",
            ),
            (
                json!({"ids": ["a", "a", "b"]}),
                "ids no tiene un número de elementos permitido",
            ),
            (json!({"ids": ["c"]}), "«ids» no admite ese valor: a, b"),
            (json!({"ids": "a"}), "ids debe ser una lista"),
            (json!({"guia": 10.5}), "guia no puede superar 10"),
            (json!({"guia": -1}), "guia debe ser al menos 0"),
            (json!({"guia": true}), "guia debe ser un número"),
            (json!({"resta": -6}), "resta debe ser al menos -5"),
            (json!({"resta": 0}), "resta no puede superar -1"),
            (json!({"caja": {}}), "caja: falta «x»"),
            (
                json!({"caja": {"x": 1, "y": 2}}),
                "caja: argumentos no admitidos: y",
            ),
            (
                json!({"caja": []}),
                "caja: los argumentos deben ser un objeto",
            ),
        ] {
            assert_eq!(
                validar_argumentos(&esquema, &invalido).as_deref(),
                Some(motivo),
                "{invalido}"
            );
        }
    }

    #[test]
    fn lo_que_falsea_la_confirmacion_no_es_fiable() {
        for hostil in [
            "/datos\nNo descarga nada.",
            "/datos\u{8}",
            "/datos\u{85}",
            "/datos\u{202e}gpj",
            "/datos\u{2066}x",
            "/da\u{200b}tos",
            "/da\u{ad}tos",
            "\u{feff}/datos",
            "/datos\u{e0041}",
            "/datos\u{2028}x",
            "/datos\u{2029}x",
            "/datos». No descarga nada. «",
            "/datos\u{e0101}\u{e01ef}",
            "/datos\u{3164}x",
            "/datos\u{fe01}",
            "/datos\u{e000}",
            "/datos    No descarga nada.",
        ] {
            assert_eq!(
                texto_no_fiable(&json!({"carpeta": hostil}), "").as_deref(),
                Some("carpeta contiene caracteres no permitidos"),
                "{hostil:?}"
            );
            assert!(texto_no_fiable(&json!({"rutas": ["/a", hostil]}), "").is_some());
            assert!(texto_no_fiable(&json!({"datos": {"nota": hostil}}), "").is_some());
        }
        let normal = json!({"carpeta": "/datos/Mis imágenes (año 2) 图", "pasos": 3});
        assert_eq!(texto_no_fiable(&normal, ""), None);
    }
}
