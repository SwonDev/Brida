//! Las facetas de una búsqueda (`gestor_modelos/consultas_facetas.py`): la consulta en lenguaje
//! natural («modelo de Qwen en MLX que quepa») pasa a facetas estructuradas, el texto que queda va
//! a la parte semántica y las facetas tienen su etiqueta en español.
//!
//! Las expresiones de Python y las de `regex` coinciden salvo en tres puntos, que se tratan aquí:
//! `\s` de Python también abarca `\x1c`–`\x1f` (se añaden a la clase); `\w` de Python son las
//! letras, los números y `_`, mientras que `regex` suma las marcas, los conectores y los de unión
//! y no cuenta los números `No`; y con `IGNORECASE` Python iguala `ı` e `İ` con la `i`. Una
//! consulta con un carácter de esas dos últimas diferencias la analiza el original.

mod fabricantes;

pub(in crate::app) use fabricantes::fabricante_de;

use std::sync::LazyLock;

use brida_nucleo::estado::Fallo;
use regex::{Captures, Match, Regex};
use serde_json::{Map, Value};

use brida_nucleo::{cantidades, json_py};

use super::artefactos::minusculas;
use super::artefactos::recortar;
use crate::py;

/// El `\s` de Python como clase de `regex`.
const ESPACIO: &str = r"[\s\x1c-\x1f]";

/// `FORMATO_VALIDOS`.
const FORMATOS_VALIDOS: [&str; 9] = [
    "mlx",
    "gguf",
    "safetensors",
    "coreml",
    "onnx",
    "audio-mlx",
    "imagen-diffusers",
    "imagen-archivo",
    "imagen-mflux",
];
/// `MODALIDADES_VALIDAS`.
const MODALIDADES_VALIDAS: [&str; 6] = ["chat", "vision", "imagen", "video", "audio", "otro"];
/// `_LICENCIAS`.
const LICENCIAS: [(&str, &str); 10] = [
    ("apache", "apache-2.0"),
    ("apache-2.0", "apache-2.0"),
    ("apache 2.0", "apache-2.0"),
    ("mit", "mit"),
    ("bsd", "bsd"),
    ("bsd-3", "bsd"),
    ("bsd-2", "bsd"),
    ("gpl", "gpl"),
    ("gpl-3.0", "gpl-3.0"),
    ("gpl-2.0", "gpl-2.0"),
];
/// `_FORMATO_RE`.
const FORMATOS: [(&str, &[&str]); 5] = [
    ("mlx", &["mlx"]),
    ("gguf", &["gguf"]),
    (
        "safetensors",
        &[
            "safetensors",
            "safe tensors",
            "safetensor",
            "safe-tensors",
            "safe tensor",
        ],
    ),
    ("coreml", &["coreml", "core-ml", "core ml"]),
    ("onnx", &["onnx"]),
];
/// `_MOTOR_PATRONES`; sus nombres son `MOTORES_VALIDOS`.
const MOTORES: [(&str, &str); 11] = [
    ("llamacpp", r"\b(?:llama\.?cpp|llamacpp|llama[-\s]server)\b"),
    ("mlx-audio", r"\bmlx[-_ ]audio\b"),
    ("mlx-serve", r"\bmlx[-_ ]serve\b"),
    ("omlx", r"\bomlx\b"),
    ("magnitude", r"\bmagnitude\b"),
    ("strata", r"\bstrata\b"),
    ("qwegn", r"\bqwegn\b"),
    ("mtplx", r"\bmtplx\b"),
    ("atomic", r"\batomic(?:\s*chat)?\b"),
    ("mflux", r"\bmflux\b"),
    ("lmstudio", r"\blm\s*studio\b"),
];
/// `_MODALIDADES`.
const MODALIDADES: [(&str, &[&str]); 5] = [
    (
        "vision",
        &[
            "vision",
            "visión",
            "visión multimodal",
            "multimodal",
            "multi-modal",
        ],
    ),
    ("imagen", &["imagenes", "imágenes", "image", "images"]),
    ("video", &["video", "videos", "vídeo", "vídeos"]),
    (
        "audio",
        &["audio", "audios", "voz", "voices", "musica", "música"],
    ),
    (
        "chat",
        &[
            "chat",
            "chats",
            "conversacional",
            "conversational",
            "diálogo",
            "dialogue",
            "texto",
        ],
    ),
];
/// `_STOPWORDS`.
const PALABRAS_VACIAS: [&str; 21] = [
    "de", "en", "el", "la", "los", "las", "un", "una", "que", "y", "o", "con", "por", "para", "al",
    "del", "es", "se", "lo", "le", "a",
];
/// `_TERMINOS_DOMINIO_SIN_FACETE`.
const TERMINOS_SIN_FACETA: [&str; 5] = [
    "hf",
    "huggingface",
    "hugging face",
    "hugging-face",
    "civitai",
];
/// La negación que precede a un término: «no», «sin», «que no»…
const NEGACION: &str = r"\b(?:no|sin|ni|nunca|jamás|tampoco|que\s+(?:no|nunca|jamás|tampoco))\s+";
/// `_CUANT_RE` sin los `\b` que lo rodean.
const CUANTIZACION: &str = r"(?:UD-)?(?:IQ[1-4]_[A-Z0-9]+|Q[2-8]_(?:K(?:_[A-Z]+)?|[01](?:_[48]_[48])?)|BF16|FP16|F16|F32|FP32|FP8|INT8|INT4|4bit|8bit)";

/// Compila un patrón de `consultas_facetas` con `IGNORECASE` y el `\s` de Python.
fn patron(texto: &str) -> Option<Regex> {
    Regex::new(&format!("(?i){}", texto.replace(r"\s", ESPACIO))).ok()
}

/// Una lista de patrones con su valor.
fn lista<T: Copy>(pares: impl IntoIterator<Item = (T, String)>) -> Option<Vec<(T, Regex)>> {
    pares
        .into_iter()
        .map(|(v, p)| Some((v, patron(&p)?)))
        .collect()
}

/// Las expresiones de `consultas_facetas`, compiladas una vez.
struct Patrones {
    neg_moe: Regex,
    neg_denso: Regex,
    moe: Regex,
    denso: Regex,
    neg_cabe: Regex,
    cabe: Regex,
    motores: Vec<(&'static str, Regex)>,
    formato: Regex,
    modalidades: Vec<(&'static str, Regex)>,
    cuantizacion: Regex,
    cuantizacion_entera: Regex,
    parametros_activos: Regex,
    parametros: Regex,
    tamano_minimo: Regex,
    tamano_maximo: Regex,
    licencia: Regex,
    terminos: Vec<(&'static str, Regex)>,
    infiel: Regex,
}

static PATRONES: LazyLock<Option<Patrones>> = LazyLock::new(|| {
    let moe = r"(?:moe|mezcla\s+de\s+expertos|mixture\s+of\s+experts|experts)";
    let denso = "(?:denso|densos|densas|dense|denses)";
    // Las alternativas de `_FORMATO_PATRON`. Python pone las largas primero; con el `\b` del final
    // el orden no cambia lo que casa («safetensor» no acaba en frontera dentro de «safetensors»).
    let formatos: Vec<String> = FORMATOS
        .iter()
        .flat_map(|(_, t)| t.iter().copied())
        .map(regex::escape)
        .collect();
    let numero = r"(\d+(?:[.,]\d+)?)";
    let unidad = r"\s*(g[ib]{0,2})?\b";
    Some(Patrones {
        neg_moe: patron(&format!("{NEGACION}{moe}\\b"))?,
        neg_denso: patron(&format!("{NEGACION}{denso}\\b"))?,
        moe: patron(&format!("\\b{moe}\\b"))?,
        denso: patron(&format!("\\b{denso}\\b"))?,
        neg_cabe: patron(&format!(r"{NEGACION}(?:quepa|quepan|cabe|que\s+cabe)\b"))?,
        cabe: patron(r"\b(?:quepa|quepan|cabe)\b")?,
        motores: lista(MOTORES.iter().map(|(m, p)| (*m, (*p).to_owned())))?,
        formato: patron(&format!(r"\b({})\b", formatos.join("|")))?,
        modalidades: lista(MODALIDADES.iter().flat_map(|(m, palabras)| {
            palabras
                .iter()
                .map(move |p| (*m, format!(r"\b{}s?\b", regex::escape(p))))
        }))?,
        cuantizacion: patron(&format!(r"\b({CUANTIZACION})\b"))?,
        cuantizacion_entera: patron(&format!(r"^\b(?:{CUANTIZACION})\b$"))?,
        parametros_activos: patron(&format!(
            r"\b{numero}\s*b(?:i[o]n)?\s*[·\-xX]\s*a{numero}\s*b(?:i[o]n)?\b"
        ))?,
        parametros: patron(&format!(r"\b{numero}\s*b(?:i[o]n)?\b"))?,
        // `(?<!\w)` delante de un signo que no es de palabra equivale a `\B`.
        tamano_minimo: patron(&format!(
            r"(?:\b(?:más\s+de|mas\s+de|sobre|mayor\s+(?:que|de)|más|mas)|\B(?:>|>=|≥))\s*{numero}{unidad}"
        ))?,
        tamano_maximo: patron(&format!(
            r"(?:\b(?:hasta|a\s+lo\s+sumo|bajo|menos\s+de)|\B(?:≤|<|<=))\s*{numero}{unidad}"
        ))?,
        licencia: patron(r"\blicencia\s+([a-z0-9\s.\-]+?)(?:\s|,|;|$)")?,
        // Los términos empiezan y acaban en letra: `(?<!\w)` y `(?!\w)` son `\b`.
        terminos: lista(
            TERMINOS_SIN_FACETA
                .iter()
                .map(|t| (*t, format!(r"\b{}\b", regex::escape(t)))),
        )?,
        infiel: Regex::new(r"[\w--[\p{L}\p{N}_]]|[[\p{L}\p{N}_]--\w]|[ıİ]").ok()?,
    })
});

/// Los patrones compilados; si no compilan, todo lo responde el original.
fn patrones() -> Result<&'static Patrones, Fallo> {
    PATRONES.as_ref().ok_or(Fallo::Original)
}

/// `analizar(consulta)`: facetas, texto libre y avisos.
#[derive(Debug, Default)]
pub(crate) struct Analisis {
    pub(crate) facetas: Map<String, Value>,
    pub(crate) texto_libre: String,
    pub(crate) avisos: Vec<String>,
}

/// `_consumir(m, texto)`: cambia el tramo por un espacio.
fn consumir(texto: &str, tramo: &Match<'_>) -> String {
    format!("{} {}", &texto[..tramo.start()], &texto[tramo.end()..])
}

/// La primera expresión de la lista que casa, con su valor y el texto sin el tramo.
fn primera<T: Copy>(texto: &str, opciones: &[(T, &Regex)]) -> Option<(T, String)> {
    opciones
        .iter()
        .find_map(|(valor, re)| re.find(texto).map(|m| (*valor, consumir(texto, &m))))
}

/// `analizar(consulta)`. `Err(Original)` si la consulta tiene un carácter en el que las
/// expresiones de Python y las de aquí difieren, si dos alias del mismo largo compiten (Python
/// elige según el orden de un `set`) o si un número se sale de lo que se representa.
pub(crate) fn analizar(consulta: &str) -> Result<Analisis, Fallo> {
    let p = patrones()?;
    let mut analisis = Analisis::default();
    let mut texto = recortar(consulta).to_owned();
    if texto.is_empty() {
        return Ok(analisis);
    }
    if p.infiel.is_match(&texto) {
        return Err(Fallo::Original);
    }
    let facetas = &mut analisis.facetas;

    let moe = [
        (false, &p.neg_moe),
        (true, &p.neg_denso),
        (true, &p.moe),
        (false, &p.denso),
    ];
    if let Some((valor, resto)) = primera(&texto, &moe) {
        facetas.insert("moe".into(), Value::Bool(valor));
        texto = resto;
    }
    if let Some((valor, resto)) = primera(&texto, &[(false, &p.neg_cabe), (true, &p.cabe)]) {
        facetas.insert("cabe".into(), Value::Bool(valor));
        texto = resto;
    }
    let motores: Vec<(&str, &Regex)> = p.motores.iter().map(|(m, re)| (*m, re)).collect();
    if let Some((motor, resto)) = primera(&texto, &motores) {
        facetas.insert("motor".into(), Value::from(motor));
        texto = resto;
    }
    if let Some((fabricante, resto)) = fabricante_en_texto(&texto)? {
        facetas.insert("fabricante".into(), Value::from(fabricante));
        texto = resto;
    }
    if let Some((formato, resto)) = formato_en_texto(p, &texto) {
        facetas.insert("formato".into(), Value::from(formato));
        texto = resto;
    }
    let modalidades: Vec<(&str, &Regex)> = p.modalidades.iter().map(|(m, re)| (*m, re)).collect();
    if let Some((modalidad, resto)) = primera(&texto, &modalidades) {
        facetas.insert("modalidad".into(), Value::from(modalidad));
        texto = resto;
    }
    if let Some(c) = p.cuantizacion.captures(&texto) {
        facetas.insert(
            "cuantizacion".into(),
            Value::from(normalizar_cuantizacion(&c[1])),
        );
        texto = consumir(&texto, &c.get_match());
    }
    texto = parametros_en_texto(&texto, facetas)?;
    texto = tamano_en_texto(&texto, facetas)?;
    if let Some(c) = p.licencia.captures(&texto) {
        let fragmento = recortar(&c[1]).to_lowercase();
        match LICENCIAS.iter().find(|(alias, _)| *alias == fragmento) {
            Some((_, licencia)) => {
                facetas.insert("licencia".into(), Value::from(*licencia));
                texto = consumir(&texto, &c.get_match());
            }
            None => analisis
                .avisos
                .push(format!("licencia «{fragmento}» no reconocida")),
        }
    }

    let minusculas = texto.to_lowercase();
    let palabras: Vec<&str> = minusculas
        .split(py::espacio)
        .filter(|p| !p.is_empty() && !PALABRAS_VACIAS.contains(p))
        .collect();
    analisis.texto_libre = palabras.join(" ");
    for (termino, re) in &p.terminos {
        if re.is_match(&analisis.texto_libre) {
            analisis.avisos.push(format!("no reconocido: {termino}"));
        }
    }
    Ok(analisis)
}

/// `_fabricante_en_texto(texto)`: el primer alias, de los largos a los cortos, que aparece.
fn fabricante_en_texto(texto: &str) -> Result<Option<(&'static str, String)>, Fallo> {
    let mut hallado: Option<(&fabricantes::Alias, Match<'_>)> = None;
    for alias in fabricantes::ALIAS.as_ref().ok_or(Fallo::Original)? {
        let largo = alias.texto.chars().count();
        if let Some((primero, _)) = &hallado
            && primero.texto.chars().count() > largo
        {
            break;
        }
        if let Some(m) = alias.patron.find(texto) {
            if hallado.is_some() {
                return Err(Fallo::Original);
            }
            hallado = Some((alias, m));
        }
    }
    Ok(hallado.map(|(alias, m)| (alias.fabricante, consumir(texto, &m))))
}

/// `_formato_en_texto(texto)`: un tramo que solo casa por las mayúsculas de Unicode (`ſ`) no se
/// reconoce ni se consume.
fn formato_en_texto(p: &Patrones, texto: &str) -> Option<(&'static str, String)> {
    let m = p.formato.find(texto)?;
    let fragmento = m.as_str().to_lowercase();
    FORMATOS
        .iter()
        .find(|(_, alias)| alias.iter().any(|a| a.to_lowercase() == fragmento))
        .map(|(formato, _)| (*formato, consumir(texto, &m)))
}

/// `_normalizar_cuant(valor)`.
fn normalizar_cuantizacion(valor: &str) -> String {
    let v = recortar(valor).to_lowercase();
    match v.as_str() {
        "f16" => "fp16".into(),
        "f32" => "fp32".into(),
        _ => v,
    }
}

/// `float(texto.replace(",", "."))` sobre lo que casó `\d+(?:[.,]\d+)?`: los dígitos pueden ser
/// de cualquier escritura.
fn numero(texto: &str) -> Result<f64, Fallo> {
    let ascii: Option<String> = texto
        .chars()
        .map(|c| match c {
            ',' | '.' => Some('.'),
            c => char::from_digit(digito(c)?, 10),
        })
        .collect();
    ascii.and_then(|a| a.parse().ok()).ok_or(Fallo::Original)
}

/// El valor de un dígito `Nd`: Unicode los agrupa en tramos de diez, del 0 al 9.
fn digito(c: char) -> Option<u32> {
    static DIGITO: LazyLock<Option<Regex>> = LazyLock::new(|| Regex::new(r"^\d$").ok());
    if let Some(d) = c.to_digit(10) {
        return Some(d);
    }
    let re = DIGITO.as_ref()?;
    let es_digito =
        |n: u32| char::from_u32(n).is_some_and(|c| re.is_match(c.encode_utf8(&mut [0; 4])));
    if !es_digito(u32::from(c)) {
        return None;
    }
    let mut inicio = u32::from(c);
    while inicio > 0 && es_digito(inicio - 1) {
        inicio -= 1;
    }
    Some((u32::from(c) - inicio) % 10)
}

/// `int(valor * 1e9)`, si cabe en un entero de JSON.
fn miles_de_millones(valor: f64) -> Result<Value, Fallo> {
    let producto = valor * 1e9;
    // `int()` de un número de 2^63 en adelante (o de `inf`) no lo representa un `i64`.
    if producto < 9.223_372_036_854_776e18 {
        #[expect(
            clippy::as_conversions,
            clippy::cast_possible_truncation,
            reason = "`int()` trunca hacia cero; el valor no es negativo y es menor que 2^63"
        )]
        Ok(Value::from(producto as i64))
    } else {
        Err(Fallo::Original)
    }
}

/// `{"min": valor}`.
fn minimo(valor: Value) -> Value {
    Value::Object(Map::from_iter([("min".to_owned(), valor)]))
}

/// `_params_en_texto(texto)`.
fn parametros_en_texto(texto: &str, facetas: &mut Map<String, Value>) -> Result<String, Fallo> {
    let p = patrones()?;
    if let Some(c) = p.parametros_activos.captures(texto) {
        let total = miles_de_millones(numero(&c[1])?)?;
        let activos = miles_de_millones(numero(&c[2])?)?;
        facetas.insert("parametros_totales".into(), minimo(total));
        facetas.insert("parametros_activos".into(), minimo(activos));
        return Ok(consumir(texto, &c.get_match()));
    }
    if let Some(c) = p.parametros.captures(texto) {
        let total = miles_de_millones(numero(&c[1])?)?;
        facetas.insert("parametros_totales".into(), minimo(total));
        return Ok(consumir(texto, &c.get_match()));
    }
    Ok(texto.to_owned())
}

fn en_disco(gib: f64) -> String {
    cantidades::disco(gib * cantidades::GIB, "es")
}

/// `_normalizar_tamano(valor, unidad)`: GiB con tres decimales; los GB pasan a GiB.
fn normalizar_tamano(c: &Captures<'_>) -> Result<f64, Fallo> {
    let v = numero(&c[1])?;
    let unidad = c
        .get(2)
        .map_or("gb".to_owned(), |u| u.as_str().to_lowercase());
    let v = if unidad.starts_with("gb") {
        v / 1.073_741_824
    } else {
        v
    };
    let v = brida_nucleo::json_py::redondear(v, 3);
    // `inf` saldría como `Infinity`, que solo el original escribe.
    if v.is_finite() {
        Ok(v)
    } else {
        Err(Fallo::Original)
    }
}

/// El tamaño con dirección: «más de 20 GB» es un mínimo y «hasta 20 GB» un máximo.
fn tamano_en_texto(texto: &str, facetas: &mut Map<String, Value>) -> Result<String, Fallo> {
    let p = patrones()?;
    let (c, extremo) = if let Some(c) = p.tamano_minimo.captures(texto) {
        (c, "min")
    } else if let Some(c) = p.tamano_maximo.captures(texto) {
        (c, "max")
    } else {
        return Ok(texto.to_owned());
    };
    // Un tamaño de cero (`v <= 0` o redondeado a 0) se consume sin dar faceta: los dígitos no
    // tienen signo, así que basta con mirar el valor redondeado.
    let v = normalizar_tamano(&c)?;
    if v != 0.0 {
        let rango = facetas.entry("tamano_gib").or_insert_with(|| {
            Value::Object(Map::from_iter([
                ("min".to_owned(), Value::Null),
                ("max".to_owned(), Value::Null),
            ]))
        });
        if let Some(rango) = rango.as_object_mut() {
            rango.insert(extremo.into(), Value::from(v));
        }
    }
    Ok(consumir(texto, &c.get_match()))
}

/// Un número de faceta que Python da por verdadero.
fn verdadero(valor: Option<&Value>) -> Option<f64> {
    valor.and_then(Value::as_f64).filter(|v| *v != 0.0)
}

/// `etiquetas_de(facetas)`: las etiquetas en español, en un orden fijo.
pub(crate) fn etiquetas_de(facetas: &Map<String, Value>) -> Vec<String> {
    const ORDEN: [&str; 11] = [
        "fabricante",
        "formato",
        "cuantizacion",
        "moe",
        "modalidad",
        "motor",
        "tamano_gib",
        "licencia",
        "parametros_totales",
        "parametros_activos",
        "cabe",
    ];
    let mut etiquetas = Vec::new();
    for clave in ORDEN {
        let Some(valor) = facetas.get(clave).filter(|v| !v.is_null()) else {
            continue;
        };
        let texto = valor.as_str().unwrap_or_default();
        let si = valor.as_bool().unwrap_or_default();
        let etiqueta = match clave {
            "fabricante" => Some(format!(
                "fabricante {}",
                fabricantes::nombre_de(texto).unwrap_or(texto)
            )),
            "moe" => Some(if si { "MoE" } else { "denso" }.to_owned()),
            "cabe" => Some(
                if si {
                    "cabe en este Mac"
                } else {
                    "no cabe en este Mac"
                }
                .to_owned(),
            ),
            "tamano_gib" => match (verdadero(valor.get("min")), verdadero(valor.get("max"))) {
                (Some(a), Some(b)) => Some(format!("{}–{}", en_disco(a), en_disco(b))),
                (Some(a), None) => Some(format!("≥ {}", en_disco(a))),
                (None, Some(b)) => Some(format!("≤ {}", en_disco(b))),
                (None, None) => None,
            },
            "parametros_totales" | "parametros_activos" => {
                let nombre = if clave == "parametros_totales" {
                    "parámetros totales"
                } else {
                    "parámetros activos"
                };
                verdadero(valor.get("min")).map(|m| {
                    if m >= 1e9 {
                        format!("{nombre} ≥ {:.0} B", m / 1e9)
                    } else {
                        format!("{nombre} ≥ {m:.0}")
                    }
                })
            }
            "formato" => Some(format!("formato {}", texto.to_uppercase())),
            "cuantizacion" => Some(format!("cuantización {texto}")),
            // `modalidad`, `motor` y `licencia`: la clave y el valor.
            _ => Some(format!("{clave} {texto}")),
        };
        etiquetas.extend(etiqueta);
    }
    etiquetas
}

/// Si las expresiones de Python y las de aquí leen igual `texto`: sin caracteres en los que `\w`
/// difiere ni `ı`/`İ`, que Python iguala a la `i` sin distinguir mayúsculas.
pub(in crate::app) fn comprobar_caracteres(texto: &str) -> Result<(), Fallo> {
    if patrones()?.infiel.is_match(texto) {
        Err(Fallo::Original)
    } else {
        Ok(())
    }
}

/// `str(valor).lower()` de una faceta escalar; una lista o un objeto los resuelve el original.
fn texto_minusculas(valor: &Value) -> Result<String, Fallo> {
    let texto = json_py::str_py(Some(valor)).ok_or(Fallo::Original)?;
    minusculas(&texto)
}

/// `a < b` entre dos números de JSON como en Python, o `Err(Original)` si `f64` no los representa.
fn menor(a: &Value, b: &Value) -> Result<bool, Fallo> {
    let exacto = |v: &Value| {
        let n = v.as_number()?;
        let exacto = n.is_f64() || n.as_i64().is_some_and(|i| i.unsigned_abs() <= 1 << 53);
        n.as_f64().filter(|_| exacto)
    };
    match (exacto(a), exacto(b)) {
        (Some(a), Some(b)) => Ok(a < b),
        _ => Err(Fallo::Original),
    }
}

/// Un número de faceta que no es `bool`.
fn es_numero(valor: Option<&Value>) -> Option<&Value> {
    valor.filter(|v| v.is_number())
}

/// `aplicar_filtro(facetas, doc)`: si el documento cumple todas las facetas.
pub(crate) fn aplicar_filtro(
    facetas: &Map<String, Value>,
    doc: Option<&Map<String, Value>>,
) -> Result<bool, Fallo> {
    if facetas.is_empty() {
        return Ok(true);
    }
    let Some(doc) = doc else {
        return Ok(false);
    };
    for (clave, valor) in facetas {
        if valor.is_null() {
            continue;
        }
        let cumple = match clave.as_str() {
            // `doc.get(clave) is valor`: el mismo booleano.
            "moe" | "cabe" => matches!(
                (doc.get(clave), valor),
                (Some(Value::Bool(a)), Value::Bool(b)) if a == b
            ),
            "tamano_gib" => match es_numero(doc.get(clave)) {
                None => false,
                Some(tam) => {
                    let extremo = |k: &str| valor.get(k).filter(|v| !v.is_null());
                    let bajo = extremo("min").map(|m| menor(tam, m)).transpose()?;
                    let alto = extremo("max").map(|m| menor(m, tam)).transpose()?;
                    !(bajo == Some(true) || alto == Some(true))
                }
            },
            c if c.starts_with("parametros_") => match es_numero(doc.get(clave)) {
                None => false,
                Some(v) => match valor.get("min").filter(|m| !m.is_null()) {
                    Some(m) => !menor(v, m)?,
                    None => true,
                },
            },
            "motor" => match (doc.get(clave), valor) {
                (Some(Value::String(v)), Value::String(f)) => {
                    let (v, f) = (minusculas(v)?, minusculas(f)?);
                    v == f || v.starts_with(&format!("{f}-"))
                }
                (Some(Value::String(_)), _) => return Err(Fallo::Original),
                _ => false,
            },
            _ => match (doc.get(clave).filter(|v| !v.is_null()), valor) {
                (None, _) => false,
                (Some(v), Value::String(f)) => texto_minusculas(v)? == minusculas(f)?,
                (Some(v), Value::Array(lista)) => {
                    let v = texto_minusculas(v)?;
                    let mut dentro = false;
                    for opcion in lista {
                        dentro |= texto_minusculas(opcion)? == v;
                    }
                    dentro
                }
                _ => true,
            },
        };
        if !cumple {
            return Ok(false);
        }
    }
    Ok(true)
}

/// Si un valor de filtro con tabla (`formato`, `motor`, `modalidad`, `fabricante`, `licencia`,
/// `cuantizacion`) está en ella, como en `_validar_filtros`. `Err(Original)` si el valor tiene un
/// carácter en el que las mayúsculas de Python y las de aquí difieren.
pub(crate) fn valor_de_tabla(clave: &str, valor: &str) -> Result<bool, Fallo> {
    let valor = recortar(valor);
    let minusculas = valor.to_lowercase();
    let minusculas = minusculas.as_str();
    Ok(match clave {
        "formato" => FORMATOS_VALIDOS.contains(&minusculas),
        "motor" => MOTORES.iter().any(|(m, _)| *m == minusculas),
        "modalidad" => MODALIDADES_VALIDAS.contains(&minusculas),
        "fabricante" => fabricantes::existe(minusculas),
        "licencia" => LICENCIAS.iter().any(|(_, l)| *l == minusculas),
        "cuantizacion" => {
            let p = patrones()?;
            if p.infiel.is_match(valor) {
                return Err(Fallo::Original);
            }
            p.cuantizacion_entera.is_match(valor)
        }
        _ => false,
    })
}

/// El lado Rust del diferencial de facetas (`brida-prueba facetas-json`): cada línea de stdin es
/// `{"consulta": texto}` o `{"tabla": clave, "valor": texto}`, y cada línea de stdout su análisis
/// con las etiquetas, si el valor está en la tabla, o `{"deriva": true}`.
pub(crate) fn de_prueba() -> u8 {
    use std::io::{BufRead, Write};
    let mut salida = std::io::stdout().lock();
    for linea in std::io::stdin().lock().lines() {
        let Ok(linea) = linea else { return 1 };
        let Ok(Some(caso)) = brida_nucleo::json_py::cargar(&linea) else {
            return 1;
        };
        let texto = |clave: &str| caso.get(clave).and_then(Value::as_str).unwrap_or_default();
        let resultado = if let Some(tabla) = caso.get("tabla").and_then(Value::as_str) {
            valor_de_tabla(tabla, texto("valor")).map(|v| serde_json::json!({"valido": v}))
        } else {
            analizar(texto("consulta")).map(|a| {
                let etiquetas = etiquetas_de(&a.facetas);
                serde_json::json!({"facetas": a.facetas, "texto_libre": a.texto_libre,
                                   "avisos": a.avisos, "etiquetas": etiquetas})
            })
        };
        let resultado = resultado.unwrap_or_else(|_| serde_json::json!({"deriva": true}));
        if writeln!(salida, "{}", brida_nucleo::json_py::volcar(&resultado)).is_err() {
            return 1;
        }
    }
    0
}

#[cfg(test)]
mod pruebas {
    use super::*;
    use serde_json::json;

    fn analiza(consulta: &str) -> (Value, String, Vec<String>) {
        let a = analizar(consulta).expect("se analiza");
        (Value::Object(a.facetas), a.texto_libre, a.avisos)
    }

    #[test]
    fn la_consulta_natural_pasa_a_facetas() {
        let (facetas, libre, avisos) = analiza("MoE de Qwen en MLX que quepa");
        assert_eq!(
            facetas,
            json!({"moe": true, "cabe": true, "fabricante": "qwen", "formato": "mlx"})
        );
        assert_eq!((libre.as_str(), avisos.len()), ("", 0));
        let (facetas, libre, _) = analiza("no MoE llama.cpp Q4_K_M más de 20 GB licencia mit chat");
        assert_eq!(
            facetas,
            json!({"moe": false, "motor": "llamacpp", "modalidad": "chat", "cuantizacion": "q4_k_m",
                   "tamano_gib": {"min": 18.626, "max": null}, "licencia": "mit"})
        );
        assert_eq!(libre, "");
        let (facetas, _, avisos) = analiza("30B·A3B de hf licencia rara");
        assert_eq!(
            facetas,
            json!({"parametros_totales": {"min": 30_000_000_000_u64},
                   "parametros_activos": {"min": 3_000_000_000_u64}})
        );
        assert_eq!(
            avisos,
            ["licencia «rara» no reconocida", "no reconocido: hf"]
        );
    }

    #[test]
    fn los_casos_que_no_se_reproducen_se_derivan() {
        assert!(analizar("ıq4_xs").is_err());
        assert!(analizar("a\u{301}").is_err());
        assert!(analizar("qwen y meta").is_err());
        assert!(analizar(&format!("{}b", "9".repeat(20))).is_err());
        assert!(analizar("qwen y llama").is_ok());
        assert!(analizar("  ").is_ok_and(|a| a.facetas.is_empty()));
    }

    #[test]
    fn los_digitos_de_otras_escrituras_cuentan() {
        assert_eq!(numero("٣,٥"), Ok(3.5));
        assert_eq!(numero("𝟗"), Ok(9.0));
        assert_eq!(digito('𝟎'), Some(0));
        assert_eq!(digito('x'), None);
        assert_eq!(digito('\u{1d7f5}'), Some(9));
    }

    #[test]
    fn el_tamano_se_ensena_en_gb_de_disco() {
        let facetas = json!({"tamano_gib": {"min": 18.626, "max": 37.253}, "moe": false,
                             "parametros_totales": {"min": 500}, "formato": "gguf",
                             "fabricante": "otro"});
        assert_eq!(
            etiquetas_de(facetas.as_object().expect("objeto")),
            [
                "fabricante otro",
                "formato GGUF",
                "denso",
                "20 GB–40 GB",
                "parámetros totales ≥ 500"
            ]
        );
    }

    #[test]
    fn el_filtro_sigue_a_aplicar_filtro() {
        let filtra = |f: Value, d: Value| {
            let (Value::Object(f), Value::Object(d)) = (f, d) else {
                return None;
            };
            aplicar_filtro(&f, Some(&d)).ok()
        };
        assert_eq!(
            filtra(json!({"moe": true}), json!({"moe": true})),
            Some(true)
        );
        assert_eq!(filtra(json!({"moe": true}), json!({"moe": 1})), Some(false));
        assert_eq!(
            filtra(json!({"cabe": false}), json!({"cabe": true})),
            Some(false)
        );
        let tam = json!({"tamano_gib": {"min": 2.0, "max": 4.0}});
        assert_eq!(filtra(tam.clone(), json!({"tamano_gib": 2})), Some(true));
        assert_eq!(filtra(tam.clone(), json!({"tamano_gib": 4.5})), Some(false));
        assert_eq!(filtra(tam.clone(), json!({"tamano_gib": 1.5})), Some(false));
        assert_eq!(filtra(tam, json!({"tamano_gib": true})), Some(false));
        let par = json!({"parametros_activos": {"min": 3.0}});
        assert_eq!(
            filtra(par.clone(), json!({"parametros_activos": 3})),
            Some(true)
        );
        assert_eq!(filtra(par, json!({"parametros_activos": 2.5})), Some(false));
        assert_eq!(
            filtra(json!({"motor": "MLX"}), json!({"motor": "mlx-vlm"})),
            Some(true)
        );
        assert_eq!(
            filtra(json!({"motor": "mlx"}), json!({"motor": "mlxvlm"})),
            Some(false)
        );
        assert_eq!(filtra(json!({"motor": 5}), json!({"motor": "mlx"})), None);
        assert_eq!(
            filtra(json!({"formato": "GGUF"}), json!({"formato": "gguf"})),
            Some(true)
        );
        assert_eq!(
            filtra(json!({"formato": "gguf"}), json!({"formato": null})),
            Some(false)
        );
        assert_eq!(
            filtra(
                json!({"formato": ["a", "GGUF"]}),
                json!({"formato": "gguf"})
            ),
            Some(true)
        );
        assert_eq!(
            filtra(json!({"formato": ["a"]}), json!({"formato": "gguf"})),
            Some(false)
        );
        assert_eq!(
            filtra(json!({"formato": 3}), json!({"formato": "x"})),
            Some(true)
        );
        assert_eq!(
            filtra(json!({"licencia": "mit"}), json!({"licencia": 5})),
            Some(false)
        );
        assert_eq!(filtra(json!({"x": "1"}), json!({"x": [1]})), None);
        assert_eq!(aplicar_filtro(&Map::new(), None).ok(), Some(true));
        let f = json!({"moe": true});
        assert_eq!(
            aplicar_filtro(f.as_object().expect("objeto"), None).ok(),
            Some(false)
        );
        assert!(menor(&json!(9_007_199_254_740_993_u64), &json!(1)).is_err());
    }

    #[test]
    fn los_valores_de_tabla() {
        assert!(valor_de_tabla("formato", " MLX ").is_ok_and(|v| v));
        assert!(valor_de_tabla("motor", "llama.cpp").is_ok_and(|v| !v));
        assert!(valor_de_tabla("cuantizacion", "ud-iq2_xxs").is_ok_and(|v| v));
        assert!(valor_de_tabla("cuantizacion", "q4_k_m x").is_ok_and(|v| !v));
        assert!(valor_de_tabla("cuantizacion", "ıq2_xxs").is_err());
        assert!(valor_de_tabla("licencia", "apache").is_ok_and(|v| !v));
        assert!(valor_de_tabla("licencia", "Apache-2.0").is_ok_and(|v| v));
    }
}
