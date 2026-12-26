//! Las tablas cerradas de los perfiles: campos, familias de motores, rangos por familia, valores
//! recomendados y presets. Un motor nuevo cae en la familia `servidor`, nunca en una laxa.

use serde_json::{Map, Value};

use super::numeros::Numero;
use crate::estado::Fallo;

/// Claves que admite un perfil.
pub(super) const CAMPOS: [&str; 17] = [
    "temperatura",
    "top_p",
    "top_k",
    "repeticion",
    "contexto",
    "max_tokens",
    "sistema",
    "plantilla",
    "origen_plantilla",
    "origen",
    "origen_contexto",
    "motor",
    "contexto_modelo",
    "min_p",
    "semilla",
    "presencia",
    "frecuencia",
];

/// Campos numéricos en el orden en que se validan (y en que se publican los límites).
pub(super) const NUMERICOS: [&str; 10] = [
    "temperatura",
    "top_p",
    "top_k",
    "repeticion",
    "min_p",
    "semilla",
    "presencia",
    "frecuencia",
    "contexto",
    "max_tokens",
];

/// Un extremo de un rango, con el tipo con que lo escribe el original (`0` o `0.0`).
#[derive(Debug, Clone, Copy, PartialEq)]
pub(super) enum Cota {
    Entero(i64),
    Flotante(f64),
}

impl Cota {
    pub(super) fn numero(self) -> Numero {
        match self {
            Self::Entero(e) => Numero::Entero(i128::from(e)),
            Self::Flotante(f) => Numero::Flotante(f),
        }
    }

    pub(super) fn texto(self) -> String {
        match self {
            Self::Entero(e) => e.to_string(),
            Self::Flotante(f) => crate::json_py::repr_flotante(f),
        }
    }

    fn json(self) -> Value {
        match self {
            Self::Entero(e) => Value::from(e),
            Self::Flotante(f) => Value::from(f),
        }
    }
}

/// Rangos y capacidades de una familia de motores.
#[expect(
    clippy::struct_excessive_bools,
    reason = "las cinco capacidades que publica el original, una por campo"
)]
#[derive(Debug, Clone, Copy)]
pub(super) struct Rangos {
    /// Un rango por cada campo de [`NUMERICOS`], en su orden.
    pub(super) cotas: [(Cota, Cota); 10],
    pub(super) admite_top_k: bool,
    pub(super) admite_repeticion: bool,
    pub(super) admite_min_p: bool,
    pub(super) admite_semilla: bool,
    pub(super) admite_penalizaciones: bool,
}

impl Rangos {
    /// El rango entero de `contexto` o `max_tokens`.
    pub(super) fn entero(&self, campo: &str) -> (i64, i64) {
        let posicion = NUMERICOS
            .iter()
            .position(|c| *c == campo)
            .unwrap_or_default();
        match self.cotas.get(posicion) {
            Some((Cota::Entero(a), Cota::Entero(b))) => (*a, *b),
            _ => (0, 0),
        }
    }
}

const fn f(a: f64, b: f64) -> (Cota, Cota) {
    (Cota::Flotante(a), Cota::Flotante(b))
}

const fn e(a: i64, b: i64) -> (Cota, Cota) {
    (Cota::Entero(a), Cota::Entero(b))
}

/// Rangos comunes; cambian por familia temperatura, `top_p`, `top_k`, repetición, contexto y tokens.
const fn cotas(
    (temperatura, top_p, top_k, repeticion): ((f64, f64), f64, i64, f64),
    (contexto, max_tokens): (i64, i64),
) -> [(Cota, Cota); 10] {
    [
        f(temperatura.0, temperatura.1),
        f(top_p, 1.0),
        e(0, top_k),
        f(1.0, repeticion),
        f(0.0, 1.0),
        e(-1, 2_147_483_647),
        f(-2.0, 2.0),
        f(-2.0, 2.0),
        e(512, contexto),
        e(1, max_tokens),
    ]
}

/// `familia(motor)`: la familia de capacidades de un motor (`servidor` si no se conoce).
///
/// # Errors
///
/// [`Fallo::Excepcion`] si el motor no puede ser clave de un diccionario (lista u objeto).
pub fn familia(motor: Option<&Value>) -> Result<&'static str, Fallo> {
    let nombre = match motor {
        Some(Value::String(m)) => m.as_str(),
        Some(Value::Array(a)) if !a.is_empty() => return Err(Fallo::excepcion()),
        Some(Value::Object(o)) if !o.is_empty() => return Err(Fallo::excepcion()),
        _ => "",
    };
    Ok(match nombre {
        "omlx" | "mlx-serve" | "mlx-vlm" | "rapid-mlx" | "atomic" | "vllm-mlx" | "strata"
        | "laya-mlx" => "mlx",
        "uzu" => "uzu",
        "llamacpp" | "llamacpp-prism" | "qwegn" | "splash" | "megakernel" => "gguf",
        "whisper-cpp" | "haru-mlx" | "llamacpp-sherry" | "acestep" | "yue" | "seed-vc" | "rvc"
        | "mlx-audio" => "audio",
        "egemma" | "comfyui" | "mflux" | "fastvideo" | "magnitude" => "generacion",
        _ => "servidor",
    })
}

/// Los rangos de una familia.
pub(super) fn rangos(familia: &str) -> Rangos {
    let todo = |cotas, admite| Rangos {
        cotas,
        admite_top_k: admite,
        admite_repeticion: admite,
        admite_min_p: admite,
        admite_semilla: admite,
        admite_penalizaciones: admite,
    };
    let mlx = Rangos {
        admite_top_k: false,
        ..todo(
            cotas(((0.0, 2.0), 0.01, 512, 2.0), (1_048_576, 1_048_576)),
            true,
        )
    };
    match familia {
        "mlx" => mlx,
        "uzu" => Rangos {
            admite_top_k: true,
            admite_repeticion: false,
            admite_min_p: false,
            admite_penalizaciones: false,
            ..mlx
        },
        "gguf" => todo(
            cotas(((0.0, 2.0), 0.0, 256, 1.5), (1_048_576, 16_384)),
            true,
        ),
        "audio" => todo(cotas(((0.0, 1.0), 0.01, 0, 1.2), (32_768, 4_096)), false),
        "generacion" => todo(cotas(((0.0, 2.0), 0.0, 0, 1.5), (16_384, 4_096)), false),
        _ => todo(
            cotas(((0.0, 2.0), 0.01, 128, 1.5), (1_048_576, 8_192)),
            true,
        ),
    }
}

/// `limites(motor)`: los rangos de su familia como los publica el original.
///
/// # Errors
///
/// [`Fallo::Excepcion`] si el motor no puede ser clave de un diccionario.
pub fn limites(motor: Option<&Value>) -> Result<Value, Fallo> {
    let r = rangos(familia(motor)?);
    let mut m = Map::new();
    for (campo, (a, b)) in NUMERICOS.iter().zip(r.cotas) {
        m.insert((*campo).to_owned(), Value::Array(vec![a.json(), b.json()]));
    }
    for (campo, valor) in [
        ("admite_top_k", r.admite_top_k),
        ("admite_repeticion", r.admite_repeticion),
        ("admite_min_p", r.admite_min_p),
        ("admite_semilla", r.admite_semilla),
        ("admite_penalizaciones", r.admite_penalizaciones),
    ] {
        m.insert(campo.to_owned(), Value::Bool(valor));
    }
    Ok(Value::Object(m))
}

/// Los presets, con su descripción.
const PRESETS: [(&str, &str); 4] = [
    ("equilibrado", "Valores estándar, útiles para casi todo."),
    ("preciso", "Respuestas cortas y deterministas."),
    ("creativo", "Más variedad sin perder coherencia."),
    (
        "codigo",
        "Respuestas más estables y contexto amplio para código.",
    ),
];

/// `presets()`: `[{"nombre", "detalle"}]`.
#[must_use]
pub fn presets() -> Value {
    Value::Array(
        PRESETS
            .iter()
            .map(|(nombre, detalle)| {
                let mut m = Map::new();
                m.insert("nombre".to_owned(), Value::from(*nombre));
                m.insert("detalle".to_owned(), Value::from(*detalle));
                Value::Object(m)
            })
            .collect(),
    )
}

/// Temperatura, `top_p`, `top_k` y repetición: el muestreo de un preset o de una familia.
fn muestreo(
    (temperatura, top_p, top_k, repeticion): (f64, f64, i64, f64),
) -> [(&'static str, Value); 4] {
    [
        ("temperatura", Value::from(temperatura)),
        ("top_p", Value::from(top_p)),
        ("top_k", Value::from(top_k)),
        ("repeticion", Value::from(repeticion)),
    ]
}

/// Los cambios de un preset, si existe.
pub(super) fn cambios_preset(nombre: &str) -> Option<[(&'static str, Value); 4]> {
    let valores = match nombre {
        "equilibrado" => (0.2, 0.9, 40, 1.05),
        "preciso" => (0.0, 1.0, 0, 1.0),
        "creativo" => (0.85, 0.95, 60, 1.02),
        "codigo" => (0.1, 0.9, 20, 1.05),
        _ => return None,
    };
    Some(muestreo(valores))
}

/// El muestreo recomendado de una familia y los valores neutros de los campos nuevos.
pub(super) fn defectos_familia(familia: &str) -> Map<String, Value> {
    let valores = match familia {
        "mlx" => (0.2, 0.9, 0, 1.05),
        "gguf" => (0.2, 0.9, 40, 1.05),
        "audio" => (0.0, 1.0, 0, 1.0),
        "generacion" => (0.7, 1.0, 0, 1.0),
        "uzu" => (0.2, 0.9, 0, 1.0),
        _ => (0.2, 0.9, 20, 1.05),
    };
    let neutros = [
        ("min_p", Value::from(0.0)),
        ("semilla", Value::from(-1)),
        ("presencia", Value::from(0.0)),
        ("frecuencia", Value::from(0.0)),
    ];
    muestreo(valores)
        .into_iter()
        .chain(neutros)
        .map(|(k, v)| (k.to_owned(), v))
        .collect()
}

/// Si `origen` es uno de los admitidos: recomendado, medido, manual o un preset.
pub(super) fn origen_admitido(origen: &str) -> bool {
    matches!(origen, "recomendado" | "medido" | "manual")
        || origen
            .strip_prefix("preset:")
            .is_some_and(|p| PRESETS.iter().any(|(n, _)| *n == p))
}
