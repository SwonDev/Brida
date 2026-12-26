//! `estado_sistema.actividad()`: los eventos locales de `estado.json` y `vigilante.json` (avisos
//! con `avisos.clasificar` e historial de avisos) y los de `operaciones.historial`, cada campo
//! redactado antes de salir.
//!
//! Frontera: el historial de operaciones (trabajos, ajustes, limpiezas, generaciones, medidas,
//! pruebas, vueltas atrás del autopiloto y firmas del operador) sigue en el original. Aquí solo
//! se responde cuando ninguna de esas fuentes existe, que es cuando el original no saca ninguna
//! entrada; si alguna existe, la orden se deriva entera.

use std::sync::LazyLock;

use brida_nucleo::estado::Fallo;
use brida_nucleo::motores::catalogo as registro_motores;
use brida_nucleo::{RutasBrida, idioma, json_py, util};
use regex::{Captures, Regex};
use serde_json::{Map, Value, json};

use super::harnesses::marca_de;
use super::sucesos;
use crate::app::estado_app::iso_utc;
use crate::modelos_control::servidores::nombre_dicho;
use crate::py;

/// `VERSION` del contrato de `estado_sistema`.
const VERSION_CONTRATO: u8 = 1;
/// `redactar_texto(texto, limite=500)`.
const LIMITE_TEXTO: usize = 500;
/// `avisos.clasificar`: el texto se corta a esto.
const LIMITE_AVISO: usize = 1000;
/// `_PREFIJOS_INFO` de `avisos`: ajustes que ya ocurrieron, no avisos.
const PREFIJOS_INFO: [&str; 6] = [
    "comparativa:programada:",
    "comparativa:resultado:",
    "pruebas_pesadas:sesion:",
    "comparativa:revertido:",
    "comparativa:cambio:",
    "comparativa:inestable:",
];

type Paso<T> = Result<T, Fallo>;

/// `_REGEX_SECRETOS`, en el mismo orden: credenciales, prompts y URL.
static SECRETOS: LazyLock<Vec<Regex>> = LazyLock::new(|| {
    [
        r"(?i)hf_[A-Za-z0-9]{8,}",
        r"(?i)\b(?:sk|pk)-[A-Za-z0-9_-]{8,}\b",
        r"(?i)\bbearer\s+\S+",
        r"(?i)\b(?:prompt|token|api[_-]?key|clave|password|contraseña)\s*[:=][^\n,;]{1,200}",
        r"\b[A-Za-z0-9]{20,64}\b",
        r"https?://\S+",
    ]
    .iter()
    .filter_map(|patron| Regex::new(patron).ok())
    .collect()
});

/// `_ETAPAS`: de qué habla un suceso, por cómo empiezan sus palabras.
static ETAPAS: LazyLock<Vec<(&str, Regex)>> = LazyLock::new(|| {
    [
        ("descarga", "descarga|baj"),
        ("instalacion", "instal|compilando"),
        ("carga", "carg|loaded"),
        ("generacion", "gener|token|inferenc"),
    ]
    .into_iter()
    .filter_map(|(etapa, inicios)| {
        let patron = Regex::new(&format!(r"(?i)(?:^|[\W_])(?:{inicios})")).ok()?;
        Some((etapa, patron))
    })
    .collect()
});

/// `avisos._ETIQUETAS`: lo que el catálogo añade entre paréntesis al nombre de un modelo.
static ETIQUETAS: LazyLock<Option<Regex>> = LazyLock::new(|| {
    let etiqueta = "(?:local|visi[oó]n|(?:mlx|gguf)(?: lossless)?|(?:hf-)?safetensors|lossless|mtp|int[0-9]{1,2}|b?fp?[0-9]{1,2}|\
                    [0-9]{1,2}[ -]?bits?|(?:ud-)?i?q[0-9][a-z0-9_]*|[0-9.]+ ?bpw|\
                    [0-9]+(?:[.,][0-9]+)? ?[km])";
    Regex::new(&format!(
        r"(?i) \((?:local(?:, ?[^(),]+)+|{etiqueta}(?:, ?{etiqueta})*)\)"
    ))
    .ok()
});

/// `avisos._SIN_CENSURA`: lo que distingue a un modelo del original y se queda en su nombre.
static SIN_CENSURA: LazyLock<Option<Regex>> =
    LazyLock::new(|| Regex::new(r"(?i)\b(?:sin censura|uncensored)\b").ok());

/// `avisos.sin_etiquetas(texto)`: el nombre de un modelo, sin sus datos entre paréntesis.
fn sin_etiquetas(texto: &str) -> String {
    let (Some(etiquetas), Some(sin_censura)) = (ETIQUETAS.as_ref(), SIN_CENSURA.as_ref()) else {
        return texto.to_owned();
    };
    etiquetas
        .replace_all(texto, |grupo: &Captures<'_>| {
            sin_censura
                .find(&grupo[0])
                .map_or_else(String::new, |dato| format!(" {}", dato.as_str()))
        })
        .into_owned()
}

/// Un evento crudo (`_fuentes_actividad_locales`) antes de normalizarlo.
struct Crudo {
    id: Value,
    fecha: Value,
    fuente: Value,
    severidad: Value,
    tipo: Value,
    resumen: Value,
    detalle: Value,
    frase: Option<String>,
    /// Sigue ocurriendo: su hora es la de esta lectura.
    ahora: bool,
}

/// `actividad()`: `{version_contrato, capturado, eventos, error}`.
///
/// # Errors
///
/// `Excepcion` donde el original lanza (unos avisos verdaderos que no son un objeto); `Original`
/// donde solo él da lo mismo, y siempre que exista alguna fuente del historial de operaciones.
pub(super) fn actividad(rutas: &RutasBrida) -> Paso<Map<String, Value>> {
    let capturado = iso_utc(jiff::Timestamp::now());
    let mut crudos = fuentes(rutas)?;
    if crudos.is_empty() {
        crudos.push(Crudo {
            id: json!("sin-fuentes"),
            fecha: Value::from(capturado.clone()),
            fuente: json!("local"),
            severidad: json!("aviso"),
            tipo: json!("sin_fuentes"),
            resumen: json!("sin fuentes de actividad locales disponibles"),
            detalle: Value::Null,
            frase: None,
            ahora: true,
        });
    }
    let mut eventos = Vec::with_capacity(crudos.len());
    for crudo in crudos {
        // Sin hora no se sabe cuándo pasó, y la de esta lectura lo daría por nuevo.
        let vigente = crudo.ahora.then(|| capturado.clone());
        if let Some(fecha) = marca_de(Some(&crudo.fecha))?.or(vigente) {
            eventos.push(Value::Object(evento(&crudo, fecha)?));
        }
    }
    let mut salida = Map::new();
    salida.insert("version_contrato".to_owned(), json!(VERSION_CONTRATO));
    salida.insert("capturado".to_owned(), Value::from(capturado));
    salida.insert("eventos".to_owned(), Value::Array(eventos));
    salida.insert("error".to_owned(), Value::Null);
    Ok(salida)
}

const MAX_SEGMENTO: usize = 80;
/// El id de un aviso lleva dentro el caso o el chat que hay que resolver.
const MAX_ID: usize = 160;

/// Un evento normalizado: cada texto pasa por `_segmento` y `redactar_texto`.
fn evento(crudo: &Crudo, fecha: String) -> Paso<Map<String, Value>> {
    let severidad = crudo
        .severidad
        .as_str()
        .filter(|s| ["info", "aviso", "error"].contains(s))
        .unwrap_or("info");
    let texto = [&crudo.resumen, &crudo.detalle]
        .into_iter()
        .filter_map(|campo| campo.as_str())
        .collect::<Vec<_>>()
        .join(" ");
    let mut dto = Map::new();
    for (clave, valor) in [
        ("id", texto_o(segmento(&crudo.id, MAX_ID), "evt")?),
        // Solo el historial de operaciones trae `operacion_id`, y aquí siempre está vacío.
        ("operacion_id", Value::Null),
        ("fecha", Value::from(fecha)),
        (
            "fuente",
            texto_o(segmento(&crudo.fuente, MAX_SEGMENTO), "local")?,
        ),
        ("severidad", Value::from(severidad)),
        // Igual que `operacion_id`: el resultado es de las operaciones.
        ("resultado", Value::Null),
        (
            "tipo",
            texto_o(segmento(&crudo.tipo, MAX_SEGMENTO), "evento")?,
        ),
        (
            "resumen",
            Value::from(redactar(&crudo.resumen)?.unwrap_or_else(|| "sin detalle".to_owned())),
        ),
        ("detalle_redactado", Value::from(redactar(&crudo.detalle)?)),
        (
            "frase",
            Value::from(redactar(&Value::from(crudo.frase.clone()))?),
        ),
        ("etapas", Value::from(etapas(&texto))),
        ("reintento", Value::from(es_reintento(&texto))),
    ] {
        dto.insert(clave.to_owned(), valor);
    }
    Ok(dto)
}

/// Las etapas de un suceso. La app no las busca en el texto, que le llega traducido.
fn etapas(texto: &str) -> Vec<&'static str> {
    ETAPAS
        .iter()
        .filter(|(_, inicios)| inicios.is_match(texto))
        .map(|(etapa, _)| *etapa)
        .collect()
}

fn es_reintento(texto: &str) -> bool {
    let texto = texto.to_lowercase();
    texto.contains("reintent") || texto.contains("retry")
}

/// `limpiar(texto) or defecto`.
fn texto_o(texto: String, defecto: &str) -> Paso<Value> {
    Ok(Value::from(
        redactar(&Value::from(texto))?.unwrap_or_else(|| defecto.to_owned()),
    ))
}

/// `_segmento(valor)`: solo `[A-Za-z0-9_.:-]`, sin esos signos en los extremos y hasta `maximo`
/// caracteres; «desconocido» si no queda nada o no es texto.
fn segmento(valor: &Value, maximo: usize) -> String {
    let Some(texto) = valor.as_str() else {
        return "desconocido".to_owned();
    };
    let limpio: String = texto
        .chars()
        .filter(|c| c.is_ascii_alphanumeric() || "_.:-".contains(*c))
        .collect();
    let recortado: String = limpio
        .trim_matches(|c| "._:-".contains(c))
        .chars()
        .take(maximo)
        .collect();
    if recortado.is_empty() {
        "desconocido".to_owned()
    } else {
        recortado
    }
}

/// `redactar_texto(texto)`: quita credenciales, prompts y URL, junta los espacios y corta a 500
/// caracteres; `None` si no es texto o queda vacío.
fn redactar(valor: &Value) -> Paso<Option<String>> {
    let Some(texto) = valor.as_str() else {
        return Ok(None);
    };
    if !comparable(texto) {
        return Err(Fallo::Original);
    }
    let mut actual = texto.to_owned();
    for patron in SECRETOS.iter() {
        actual = patron.replace_all(&actual, "[redactado]").into_owned();
    }
    let junto = actual
        .split(py::espacio)
        .filter(|t| !t.is_empty())
        .collect::<Vec<_>>()
        .join(" ");
    let cortado: String = junto.chars().take(LIMITE_TEXTO).collect();
    Ok((!cortado.is_empty()).then_some(cortado))
}

/// ¿Leen `re` de Python y `regex` lo mismo en este texto? Las clases `\b`, `\s` y la comparación
/// sin mayúsculas solo coinciden en ASCII, en las letras latinas de U+00A0–U+017F (sin `ſ`,
/// `İ` ni `ı`, que se pliegan distinto, ni las cifras volada y fracciones, que `\w` de Python
/// cuenta como palabra) y en la puntuación tipográfica habitual. Los separadores `\x1c`–`\x1f`
/// son espacio para Python y no para `regex`.
fn comparable(texto: &str) -> bool {
    texto.chars().all(|c| {
        let n = u32::from(c);
        let raro = matches!(n, 0x1c..=0x1f | 0xb2 | 0xb3 | 0xb9 | 0xbc..=0xbe | 0x130 | 0x131 | 0x17f);
        let conocido = matches!(
            n,
            0..=0x7f | 0xa0..=0x17f | 0x2013 | 0x2014 | 0x2018 | 0x2019 | 0x201c | 0x201d | 0x2026 | 0x20ac
        );
        conocido && !raro
    })
}

/// `_fuentes_actividad_locales()`: los avisos del vigilante, lo último que les pasó a los motores y el historial de
/// operaciones.
fn fuentes(rutas: &RutasBrida) -> Paso<Vec<Crudo>> {
    let mut crudos = Vec::new();
    let mut avisos = Vec::new();
    let codigo = idioma::resolver(rutas.entorno());
    if !rutas.volumen_disponible(&rutas.estado("vigilante.json")) {
        return Err(Fallo::Original); // el aviso del disco caído, con su causa, lo da el original
    }
    for nombre in ["estado.json", "vigilante.json"] {
        let Some(Value::Object(datos)) = py::leer_json(&rutas.estado(nombre))? else {
            continue;
        };
        if datos.is_empty() {
            continue;
        }
        if nombre == "estado.json" {
            let registro = registro_motores::registro(rutas).map_err(|_| Fallo::Original)?;
            crudos.extend(motores(&datos, nombre, &registro, codigo));
        } else {
            let nombrar = |ident: &str| nombre_dicho(rutas, ident);
            vigilante(&datos, codigo, &nombrar, &mut avisos)?;
        }
    }
    historial_vacio(rutas)?;
    avisos.extend(crudos);
    Ok(avisos)
}

/// La época en segundos de una fecha de motor (`util.instante_de_fecha`): ISO con zona UTC u hora local
/// sin zona (`2026-12-24 19:09:18`). `None` si no se reconoce.
#[expect(
    clippy::cast_precision_loss,
    reason = "la época en segundos cabe exacta en f64 hasta miles de años"
)]
#[expect(
    clippy::as_conversions,
    reason = "i64 a f64 para comparar fechas con la precisión de time.mktime"
)]
fn instante_de_fecha(texto: &str) -> Option<f64> {
    let cad = texto.trim().as_bytes();
    let num = |desde: usize, n: usize| -> Option<i32> {
        let trozo = cad.get(desde..desde + n)?;
        trozo
            .iter()
            .all(u8::is_ascii_digit)
            .then(|| trozo.iter().fold(0, |a, d| a * 10 + i32::from(d - b'0')))
    };
    if cad.len() < 19 || cad.get(4) != Some(&b'-') || cad.get(7) != Some(&b'-') {
        return None;
    }
    let (anio, mes, dia) = (num(0, 4)?, num(5, 2)?, num(8, 2)?);
    if !(1..=9999).contains(&anio) || cad.get(13) != Some(&b':') || cad.get(16) != Some(&b':') {
        return None;
    }
    let (hora, minuto, segundo) = (num(11, 2)?, num(14, 2)?, num(17, 2)?);
    let civil = jiff::civil::Date::new(
        i16::try_from(anio).ok()?,
        i8::try_from(mes).ok()?,
        i8::try_from(dia).ok()?,
    )
    .ok()?
    .at(
        i8::try_from(hora).ok()?,
        i8::try_from(minuto).ok()?,
        i8::try_from(segundo).ok()?,
        0,
    );
    let resto = &texto.trim()[19..];
    if resto.is_empty() {
        if !matches!(cad.get(10), Some(b' ' | b'T')) {
            return None;
        }
        let instante = jiff::tz::TimeZone::system()
            .to_ambiguous_timestamp(civil)
            .compatible()
            .ok()?;
        return Some(instante.as_second() as f64);
    }
    if cad.get(10) != Some(&b'T') {
        return None;
    }
    let desfase = match resto {
        "Z" => 0,
        otro => {
            let signo = match otro.as_bytes().first()? {
                b'+' => 1,
                b'-' => -1,
                _ => return None,
            };
            let cifras = otro[1..].replace(':', "");
            if cifras.len() != 4 || !cifras.bytes().all(|c| c.is_ascii_digit()) {
                return None;
            }
            let dh: i32 = cifras[0..2].parse().ok()?;
            let dm: i32 = cifras[2..4].parse().ok()?;
            let segundos = signo * (dh * 3600 + dm * 60);
            if segundos.abs() >= 86_400 {
                return None;
            }
            segundos
        }
    };
    let huso = jiff::tz::Offset::from_seconds(desfase).ok()?;
    let instante = huso.to_timestamp(civil).ok()?;
    Some(instante.as_second() as f64)
}

/// Lo último que les pasó a los diez motores que cambiaron hace menos, con su hora. Los que solo se han mirado no son un suceso.
fn motores(
    datos: &Map<String, Value>,
    nombre: &str,
    registro: &Map<String, Value>,
    codigo: &str,
) -> Vec<Crudo> {
    let mut pasados: Vec<(&String, &Map<String, Value>, &str)> = datos
        .iter()
        .filter_map(|(ident, info)| {
            let info = info.as_object()?;
            Some((ident, info, info.get("resultado_en")?.as_str()?))
        })
        .collect();
    // Las fechas nuevas llevan zona (UTC) y las antiguas son locales sin zona: se ordenan por instante
    // y no como texto; el texto y el ident desempatan, como en el original.
    pasados.sort_by(
        |a, b| match (instante_de_fecha(a.2), instante_de_fecha(b.2)) {
            (Some(x), Some(y)) => y
                .total_cmp(&x)
                .then_with(|| b.2.cmp(a.2))
                .then_with(|| a.0.cmp(b.0)),
            (Some(_), None) => std::cmp::Ordering::Less,
            (None, Some(_)) => std::cmp::Ordering::Greater,
            (None, None) => b.2.cmp(a.2).then_with(|| a.0.cmp(b.0)),
        },
    );
    pasados
        .into_iter()
        .take(10)
        .map(|(ident, info, cuando)| {
            // El resultado puede ser ya otro: «al día».
            let resultado = info
                .get("suceso")
                .filter(|v| json_py::verdadero(Some(v)))
                .or_else(|| info.get("resultado"))
                .filter(|v| json_py::verdadero(Some(v)));
            Crudo {
                id: Value::from(format!("motor-{ident}")),
                fecha: Value::from(cuando),
                fuente: Value::from(nombre),
                severidad: json!("info"),
                tipo: json!("motor"),
                resumen: resultado
                    .cloned()
                    .unwrap_or_else(|| json!("estado de motor")),
                detalle: info.get("prueba").cloned().unwrap_or(Value::Null),
                frase: Some(sucesos::motor(
                    registro
                        .get(ident)
                        .and_then(|m| m.get("nombre"))
                        .and_then(Value::as_str)
                        .unwrap_or(ident),
                    resultado.and_then(Value::as_str),
                    codigo,
                )),
                ahora: false,
            }
        })
        .collect()
}

/// Los avisos (`avisos.clasificar`) y los 50 avisos más recientes del historial.
fn vigilante(
    datos: &Map<String, Value>,
    codigo: &str,
    nombrar: &dyn Fn(&str) -> String,
    avisos: &mut Vec<Crudo>,
) -> Paso<()> {
    match datos.get("avisos").filter(|v| json_py::verdadero(Some(v))) {
        None => {}
        Some(Value::Object(lista)) => {
            let mut claves: Vec<&String> = lista.keys().collect();
            claves.sort();
            for clave in claves {
                if let Some(Value::Object(aviso)) = lista.get(clave) {
                    avisos.push(clasificar(clave, aviso, codigo, nombrar)?);
                }
            }
        }
        // `.items()` de algo que no es un objeto.
        Some(_) => return Err(Fallo::excepcion()),
    }
    let historial = datos
        .get("historial_avisos")
        .filter(|v| json_py::verdadero(Some(v)));
    if let Some(Value::Array(lista)) = historial {
        let mut entradas = Vec::new();
        for entrada in lista.iter().filter_map(Value::as_object) {
            entradas.push((desde_historial(entrada.get("desde"))?, entrada));
        }
        // `sorted(..., reverse=True)` es estable: los iguales conservan su orden.
        entradas.sort_by(|a, b| b.0.total_cmp(&a.0));
        for (_, aviso) in entradas.into_iter().take(50) {
            let o = |clave: &str| aviso.get(clave).cloned().unwrap_or(Value::Null);
            let o_defecto = |clave: &str, defecto: &str| {
                aviso
                    .get(clave)
                    .filter(|v| json_py::verdadero(Some(v)))
                    .cloned()
                    .unwrap_or_else(|| Value::from(defecto))
            };
            avisos.push(Crudo {
                id: o("id"),
                fecha: o("desde"),
                fuente: o_defecto("origen", "vigilante"),
                severidad: json!("info"),
                tipo: o_defecto("tipo", "actividad"),
                frase: aviso.get("id").and_then(Value::as_str).and_then(|id| {
                    sucesos::aviso(
                        id,
                        aviso
                            .get("texto")
                            .and_then(Value::as_str)
                            .unwrap_or_default(),
                        codigo,
                        nombrar,
                    )
                }),
                resumen: o("texto"),
                detalle: Value::Null,
                ahora: false,
            });
        }
    }
    Ok(())
}

/// `float(entrada.get("desde") or 0)`: un texto o una colección lanzan (o solo el original los
/// lee), y la orden entera da su error; eso lo resuelve el original.
fn desde_historial(valor: Option<&Value>) -> Paso<f64> {
    match valor.filter(|v| json_py::verdadero(Some(v))) {
        None => Ok(0.0),
        Some(Value::Bool(b)) => Ok(f64::from(u8::from(*b))),
        Some(Value::Number(n)) => n
            .as_f64()
            .filter(|f| f.is_finite() && f.abs() < 9e15)
            .ok_or(Fallo::Original),
        Some(_) => Err(Fallo::Original),
    }
}

/// `avisos.clasificar(clave, aviso)` reducido a lo que usa la actividad: el texto, la marca
/// (`desde`, si no `fecha`, si no ahora), la severidad y el origen.
fn clasificar(
    clave: &str,
    aviso: &Map<String, Value>,
    codigo: &str,
    nombrar: &dyn Fn(&str) -> String,
) -> Paso<Crudo> {
    let texto = match aviso.get("texto").filter(|v| json_py::verdadero(Some(v))) {
        None => "aviso sin detalle".to_owned(),
        Some(Value::String(t)) => sin_etiquetas(t.trim_matches(py::espacio)),
        // `str()` de otra cosa: su `repr`.
        Some(_) => return Err(Fallo::Original),
    };
    let desde = match aviso.get("desde").or_else(|| aviso.get("fecha")) {
        // `float(None)`, de una lista o de un objeto lanzan `TypeError`: ahora.
        None | Some(Value::Null | Value::Array(_) | Value::Object(_)) => ahora(),
        Some(Value::Bool(b)) => f64::from(u8::from(*b)),
        Some(Value::Number(n)) => n
            .as_f64()
            .filter(|f| f.is_finite() && f.abs() < 9e15)
            .ok_or(Fallo::Original)?,
        // `float()` de un texto lee formas que solo Python conoce (`" 1e9 "`, `inf`…).
        Some(Value::String(_)) => return Err(Fallo::Original),
    };
    let origen = match aviso.get("origen").filter(|v| json_py::verdadero(Some(v))) {
        Some(Value::String(o)) => o.clone(),
        Some(_) => return Err(Fallo::Original),
        None => match clave.split(':').next().unwrap_or_default() {
            "" => "vigilante".to_owned(),
            primero => primero.to_owned(),
        },
    };
    let severidad = if PREFIJOS_INFO.iter().any(|p| clave.starts_with(p)) {
        "info"
    } else if ["comparativa:aplazada:", "pruebas_pesadas:aplazada:"]
        .iter()
        .any(|p| clave.starts_with(p))
    {
        "aviso"
    } else if clave.starts_with("pruebas_pesadas:agotado:")
        || clave.starts_with("pruebas_pesadas:recarga:")
    {
        "error"
    } else {
        aviso
            .get("severidad")
            .and_then(Value::as_str)
            .filter(|s| ["info", "aviso", "error"].contains(s))
            .unwrap_or("aviso")
    };
    let tipo = clave.split(':').nth(1).unwrap_or("aviso");
    Ok(Crudo {
        id: Value::from(clave),
        fecha: serde_json::Number::from_f64(desde)
            .map(Value::Number)
            .ok_or(Fallo::Original)?,
        fuente: Value::from(origen),
        severidad: Value::from(severidad),
        tipo: Value::from(tipo),
        resumen: Value::from(texto.chars().take(LIMITE_AVISO).collect::<String>()),
        detalle: Value::Null,
        frase: sucesos::aviso(clave, texto.as_str(), codigo, nombrar),
        ahora: true,
    })
}

/// `time.time()`.
fn ahora() -> f64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0.0, |d| d.as_secs_f64())
}

/// La frontera del historial de operaciones: el original no saca ninguna entrada si no existen
/// el registro de trabajos, `operaciones.jsonl`, `medidas.jsonl`, `pruebas.jsonl` ni el registro
/// del autopiloto. Si alguno existe, se deriva. Leer el registro del autopiloto crea su carpeta
/// (`autopiloto._dir`), como el original.
fn historial_vacio(rutas: &RutasBrida) -> Paso<()> {
    let trabajos = rutas.estado("trabajos");
    if std::path::Path::new(&trabajos).is_dir() {
        let entradas = std::fs::read_dir(&trabajos).map_err(|_| Fallo::Original)?;
        for entrada in entradas {
            let entrada = entrada.map_err(|_| Fallo::Original)?;
            if entrada.file_name().to_string_lossy().ends_with(".json") {
                return Err(Fallo::Original);
            }
        }
    }
    for nombre in ["operaciones.jsonl", "medidas.jsonl", "pruebas.jsonl"] {
        if std::path::Path::new(&rutas.estado(nombre)).is_file() {
            return Err(Fallo::Original);
        }
    }
    let carpeta = rutas.estado("autopiloto");
    // Si no se puede crear, la fuente falla y el original sigue sin sus entradas.
    let _ = util::makedirs(&carpeta, 0o700);
    if std::path::Path::new(&format!("{carpeta}/registro.jsonl")).is_file() {
        return Err(Fallo::Original);
    }
    Ok(())
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn el_segmento_como_el_original() {
        assert_eq!(
            segmento(&json!("..mo tor:á-1__.."), MAX_SEGMENTO),
            "motor:-1"
        );
        assert_eq!(segmento(&json!("--"), MAX_SEGMENTO), "desconocido");
        assert_eq!(segmento(&json!(5), MAX_SEGMENTO), "desconocido");
        assert_eq!(
            segmento(&json!("a".repeat(90)), MAX_SEGMENTO),
            "a".repeat(80)
        );
        assert_eq!(segmento(&json!("a".repeat(170)), MAX_ID), "a".repeat(160));
    }

    #[test]
    fn dice_de_que_habla_cada_suceso() {
        assert_eq!(etapas("Reintento de la descarga"), ["descarga"]);
        assert_eq!(
            etapas("Motor instalado; cargando"),
            ["instalacion", "carga"]
        );
        assert_eq!(etapas("generó 48 tokens"), ["generacion"]);
        assert_eq!(etapas("recarga pendiente"), Vec::<&str>::new());
        assert!(es_reintento("Reintento de la descarga"));
        assert!(!es_reintento("carga completada"));
    }

    #[test]
    fn el_nombre_de_un_modelo_sale_sin_sus_etiquetas() {
        assert_eq!(
            sin_etiquetas("Pesos de Modelo 7B (local, visión, INT4, 512K): falla (uno de tres)"),
            "Pesos de Modelo 7B: falla (uno de tres)"
        );
        assert_eq!(sin_etiquetas("Otro (MLX lossless) listo"), "Otro listo");
        assert_eq!(
            sin_etiquetas("Modelo 7B (local, visión, ISTA GSQ-RCO, 512K) falla"),
            "Modelo 7B falla"
        );
        assert_eq!(
            sin_etiquetas("Modelo 7B (local, sin censura, 512K) falla"),
            "Modelo 7B sin censura falla"
        );
    }

    #[test]
    fn la_redaccion_quita_secretos_y_junta_espacios() {
        let texto = json!("token: abc  hf_ABCDEFGHI y Bearer xyz\n https://x.y/z");
        assert_eq!(
            redactar(&texto),
            Ok(Some("[redactado] [redactado]".to_owned()))
        );
        assert_eq!(redactar(&json!("  ")), Ok(None));
        assert_eq!(redactar(&json!(3)), Ok(None));
        assert_eq!(redactar(&json!("ñ".repeat(600))), Ok(Some("ñ".repeat(500))));
        assert_eq!(redactar(&json!("x\u{1c}y")), Err(Fallo::Original));
        assert_eq!(redactar(&json!("ſ")), Err(Fallo::Original));
    }
}
