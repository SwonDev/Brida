//! `hf_tareas.py`: taxonomía de tareas del Hub y clasificación de un repo por tarea, etiquetas,
//! arquitectura, base y ficha.

use std::collections::HashSet;
use std::sync::LazyLock;

use regex::Regex;
use serde_json::{Map, Value};

use super::{ErrorHf, Info};
use crate::json_py;

/// Una entrada de `TAREAS_HF`: modalidad visible, familia local y subtipo.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
struct Tarea {
    modalidad: &'static str,
    familia: &'static str,
    subtipo: Option<&'static str>,
}

const fn tarea(
    modalidad: &'static str,
    familia: &'static str,
    subtipo: Option<&'static str>,
) -> Tarea {
    Tarea {
        modalidad,
        familia,
        subtipo,
    }
}

/// `TAREAS_HF`: las tareas publicadas en el Hub y los alias históricos.
const TAREAS_HF: [(&str, Tarea); 51] = [
    ("any-to-any", tarea("multimodal", "chat", None)),
    (
        "audio-text-to-text",
        tarea("audio", "audio", Some("audio-text-to-text")),
    ),
    (
        "document-question-answering",
        tarea("multimodal", "other", None),
    ),
    (
        "visual-document-retrieval",
        tarea("multimodal", "other", None),
    ),
    ("image-text-to-text", tarea("multimodal", "chat", None)),
    ("image-text-to-image", tarea("imagen", "image", None)),
    ("image-text-to-video", tarea("video", "video", None)),
    ("video-text-to-text", tarea("multimodal", "chat", None)),
    (
        "visual-question-answering",
        tarea("multimodal", "chat", None),
    ),
    (
        "feature-extraction",
        tarea("embeddings", "embeddings", None),
    ),
    ("fill-mask", tarea("texto", "other", None)),
    ("question-answering", tarea("texto", "other", None)),
    (
        "sentence-similarity",
        tarea("embeddings", "embeddings", None),
    ),
    ("summarization", tarea("texto", "other", None)),
    ("table-question-answering", tarea("texto", "other", None)),
    ("text-classification", tarea("decision", "other", None)),
    ("text-generation", tarea("texto", "chat", None)),
    (
        "text-ranking",
        tarea("embeddings", "embeddings", Some("reranker")),
    ),
    ("token-classification", tarea("texto", "other", None)),
    ("translation", tarea("texto", "other", None)),
    ("zero-shot-classification", tarea("decision", "other", None)),
    ("depth-estimation", tarea("imagen", "image", None)),
    ("image-classification", tarea("imagen", "image", None)),
    ("image-feature-extraction", tarea("imagen", "image", None)),
    ("image-segmentation", tarea("imagen", "image", None)),
    ("image-to-image", tarea("imagen", "image", None)),
    ("image-to-text", tarea("multimodal", "other", None)),
    ("image-to-video", tarea("video", "video", None)),
    ("keypoint-detection", tarea("imagen", "image", None)),
    ("mask-generation", tarea("imagen", "image", None)),
    ("object-detection", tarea("imagen", "image", None)),
    ("video-classification", tarea("video", "video", None)),
    ("text-to-image", tarea("imagen", "image", None)),
    ("text-to-video", tarea("video", "video", None)),
    (
        "unconditional-image-generation",
        tarea("imagen", "image", None),
    ),
    ("video-to-video", tarea("video", "video", None)),
    (
        "zero-shot-image-classification",
        tarea("imagen", "image", None),
    ),
    ("zero-shot-object-detection", tarea("imagen", "image", None)),
    ("text-to-3d", tarea("3d", "other", None)),
    ("image-to-3d", tarea("3d", "other", None)),
    (
        "audio-classification",
        tarea("audio", "audio", Some("audio-classification")),
    ),
    (
        "audio-to-audio",
        tarea("audio", "audio", Some("audio-to-audio")),
    ),
    (
        "automatic-speech-recognition",
        tarea("audio", "audio", Some("transcripcion")),
    ),
    ("text-to-speech", tarea("audio_voz", "audio", Some("voz"))),
    ("tabular-classification", tarea("otro", "other", None)),
    ("tabular-regression", tarea("otro", "other", None)),
    ("reinforcement-learning", tarea("otro", "other", None)),
    ("text2text-generation", tarea("texto", "other", None)),
    (
        "text-to-audio",
        tarea("audio", "audio", Some("text-to-audio")),
    ),
    (
        "text-embeddings-inference",
        tarea("embeddings", "embeddings", None),
    ),
    (
        "voice-activity-detection",
        tarea("audio", "audio", Some("audio")),
    ),
];

/// _AUDIO: categorías de audio en el orden de next del original.
const AUDIO: [(&str, &[&str]); 6] = [
    (
        "separation",
        &[
            "separation",
            "source-separation",
            "audio-separation",
            "music-separation",
            "stem-separation",
        ],
    ),
    (
        "enhancement",
        &[
            "enhancement",
            "speech-enhancement",
            "audio-enhancement",
            "noise-reduction",
            "denoising",
        ],
    ),
    (
        "effects",
        &["effects", "audio-effects", "sound-effects", "foley"],
    ),
    (
        "transcripcion",
        &[
            "transcription",
            "transcribe",
            "asr",
            "speech-to-text",
            "automatic-speech-recognition",
            "whisper",
        ],
    ),
    (
        "musica",
        &[
            "music",
            "music-generation",
            "text-to-music",
            "musicgen",
            "music3",
        ],
    ),
    (
        "voz",
        &[
            "voice",
            "speech",
            "text-to-speech",
            "tts",
            "voice-generation",
        ],
    ),
];

/// `_ETIQUETAS_3D`.
const ETIQUETAS_3D: [&str; 10] = [
    "3d",
    "mesh",
    "gaussian-splatting",
    "3d-generation",
    "nerf",
    "point-cloud",
    "text-to-3d",
    "image-to-3d",
    "trellis",
    "hunyuan3d",
];

/// `_TAGS_RERANKER`.
const TAGS_RERANKER: [&str; 4] = ["reranker", "cross-encoder", "text-ranking", "rerank"];

static VECTOR: LazyLock<Option<Regex>> = LazyLock::new(|| {
    Regex::new(
        r"(?i)(?:image\s*(?:-|\s)?to\s*(?:-|\s)?svg|images?\s+(?:as|into|to)\s+(?:[\w-]+\s+){0,6}svg|svg\s+(?:conversion|generation|drawing)|(?:vectori[sz]|trace|redraw)[\w ,;:-]{0,80}svg)",
    )
    .ok()
});
static OCR: LazyLock<Option<Regex>> = LazyLock::new(|| {
    Regex::new(r"\b(?:ocr|optical character recognition|text recognition)\b").ok()
});
static REPO_BASE: LazyLock<Option<Regex>> = LazyLock::new(|| {
    Regex::new(r"\A[A-Za-z0-9][A-Za-z0-9._-]{0,95}/[A-Za-z0-9][A-Za-z0-9._-]{0,95}\z").ok()
});
static PALABRA_AUDIO: LazyLock<Option<Regex>> =
    LazyLock::new(|| Regex::new(r"[a-z][a-z0-9-]+").ok());
static CODIGO: LazyLock<Option<Regex>> =
    LazyLock::new(|| Regex::new(r"(?i)coder|codestral|code-?llama").ok());
static RERANK: LazyLock<Option<Regex>> = LazyLock::new(|| Regex::new(r"(?i)rerank").ok());
static ROUTER: LazyLock<Option<Regex>> = LazyLock::new(|| Regex::new(r"(?i)router").ok());

// Las expresiones son fijas y no pueden fallar; `expect_used` está denegado en el espacio de
// trabajo, así que se guardan como `Option` y un fallo imposible se trata como `ErrorHf::Original`,
// igual que el resto de `hf`.
fn coincide(re: &LazyLock<Option<Regex>>, texto: &str) -> Result<bool, ErrorHf> {
    re.as_ref()
        .map(|r| r.is_match(texto))
        .ok_or(ErrorHf::Original)
}

/// _lista(valor): texto recortado de los elementos cadena o entero (también booleanos, que en
/// Python son enteros); un valor que no es lista se envuelve en una.
///
/// Los nombres `lista_py`, `modelos_base` y `clasificar` (con su `expect(clippy::too_many_lines)`)
/// conservan a propósito los del original para poder contrastarlos con `hf_tareas.py`.
fn lista_py(valor: Option<&Value>) -> Vec<String> {
    let elementos: Vec<&Value> = match valor {
        Some(Value::Array(lista)) => lista.iter().collect(),
        Some(v) => vec![v],
        None => return Vec::new(),
    };
    elementos
        .into_iter()
        .filter_map(|v| {
            let texto = match v {
                Value::String(s) => s.clone(),
                Value::Number(n) if !n.is_f64() => n.to_string(),
                Value::Bool(b) => {
                    if *b {
                        "True".to_owned()
                    } else {
                        "False".to_owned()
                    }
                }
                _ => return None,
            };
            let recortado = json_py::recortar_py(&texto);
            (!recortado.is_empty()).then(|| recortado.to_owned())
        })
        .collect()
}

fn registro(nombre: &str) -> Option<&'static Tarea> {
    TAREAS_HF
        .iter()
        .find(|(clave, _)| *clave == nombre)
        .map(|(_, valor)| valor)
}

/// `tarea in hf_tareas.TAREAS_HF`.
pub(super) fn catalogada(nombre: &str) -> bool {
    registro(nombre).is_some()
}

/// `modelos_base(datos)`: repos base declarados por la ficha y las etiquetas del Hub, con la forma
/// de repo validada, sin el propio repo, sin duplicados y como máximo ocho.
///
/// # Errors
///
/// `ErrorHf::Original` si la expresión regular de la forma de repo no compila.
pub(super) fn modelos_base(datos: &Map<String, Value>) -> Result<Vec<String>, ErrorHf> {
    let vacio = Map::new();
    let card = match datos.get("cardData") {
        Some(Value::Object(m)) => m,
        _ => &vacio,
    };
    let crudo = card
        .get("base_model")
        .filter(|v| json_py::verdadero(Some(*v)))
        .or_else(|| {
            card.get("baseModel")
                .filter(|v| json_py::verdadero(Some(*v)))
        });
    let mut candidatos: Vec<Value> = Vec::new();
    if let Some(valor) = crudo {
        match valor {
            Value::String(_) => candidatos.push(valor.clone()),
            Value::Array(lista) => candidatos.extend(lista.iter().cloned()),
            _ => {}
        }
    }
    for clave in ["baseModels", "base_models"] {
        if let Some(Value::Array(lista)) = datos.get(clave) {
            candidatos.extend(lista.iter().cloned());
        }
    }
    for etiqueta in lista_py(datos.get("tags")) {
        if etiqueta.starts_with("base_model:")
            && let Some(ultimo) = etiqueta.rsplit(':').next()
        {
            candidatos.push(Value::String(ultimo.to_owned()));
        }
    }
    let repo = datos
        .get("id")
        .filter(|v| json_py::verdadero(Some(*v)))
        .or_else(|| datos.get("repo").filter(|v| json_py::verdadero(Some(*v))))
        .map_or_default(json_py::texto_py);
    let mut bases: Vec<String> = Vec::new();
    for candidato in &candidatos {
        let mut valor = candidato;
        if let Value::Object(m) = valor {
            let Some(elegido) = m
                .get("id")
                .filter(|v| json_py::verdadero(Some(*v)))
                .or_else(|| m.get("repo").filter(|v| json_py::verdadero(Some(*v))))
                .or_else(|| m.get("model").filter(|v| json_py::verdadero(Some(*v))))
            else {
                continue;
            };
            valor = elegido;
        }
        let Value::String(texto) = valor else {
            continue;
        };
        if coincide(&REPO_BASE, texto)? && texto != &repo && !bases.iter().any(|b| b == texto) {
            bases.push(texto.clone());
            if bases.len() == 8 {
                break;
            }
        }
    }
    Ok(bases)
}

/// Lo que devuelve `hf_tareas.clasificar(info)`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(super) struct Clasificada {
    /// tarea.
    pub(super) tarea: Option<String>,
    /// modalidad.
    pub(super) modalidad: &'static str,
    /// familia.
    pub(super) familia: &'static str,
    /// subtipo.
    pub(super) subtipo: Option<String>,
    /// descripcion.
    pub(super) descripcion: Option<&'static str>,
}

impl Clasificada {
    /// El diccionario de `hf_tareas.clasificar`.
    #[must_use]
    pub(super) fn valor(&self) -> Value {
        serde_json::json!({
            "tarea": self.tarea.as_deref(),
            "modalidad": self.modalidad,
            "familia": self.familia,
            "subtipo": self.subtipo.as_deref(),
            "descripcion": self.descripcion,
        })
    }
}

/// `_es_vectorial(info, tags, card, arquitectura)` con el `pipeline_tag` ya efectivo.
fn es_vectorial(
    info: &Info,
    efectiva: &str,
    tags: &HashSet<String>,
    card: &str,
    arquitectura: &str,
) -> Result<bool, ErrorHf> {
    let base = modelos_base(&info.crudo)?.join(" ").to_lowercase();
    // El orden no cambia las búsquedas del texto, pero se fija ordenado para no depender del orden
    // de iteración de `HashSet`.
    let mut ordenadas: Vec<&str> = tags.iter().map(String::as_str).collect();
    ordenadas.sort_unstable();
    let texto = format!(
        "{card} {} {arquitectura} {} {base}",
        ordenadas.join(" "),
        info.model_type
    )
    .to_lowercase();
    let mut uso_svg = coincide(&VECTOR, &texto)?
        || tags.contains("image-to-svg")
        || tags.contains("svg-generation");
    let contexto_vision = texto.contains("deepseekocr")
        || tags.contains("image-to-svg")
        || tags.contains("svg-generation")
        || (efectiva == "image-text-to-text" && !card.is_empty());
    let base_vectorial = base.is_empty() || base.contains("svg") || base.contains("image-to-svg");
    uso_svg |= !base.is_empty() && base_vectorial && texto.contains("deepseekocr");
    Ok(uso_svg && contexto_vision && base_vectorial)
}

/// `_es_ocr(tags, card, arquitectura)`.
fn es_ocr(tags: &HashSet<String>, card: &str, arquitectura: &str) -> Result<bool, ErrorHf> {
    const SENALES: [&str; 5] = [
        "ocr",
        "text-recognition",
        "text-detection-recognition",
        "paddleocr",
        "trocr",
    ];
    let texto = format!("{card} {arquitectura}").to_lowercase();
    Ok(tags.iter().any(|t| SENALES.contains(&t.as_str())) || coincide(&OCR, &texto)?)
}

/// Las palabras [a-z][a-z0-9-]+ de un texto ya en minúsculas.
fn palabras(texto: &str) -> Result<Vec<String>, ErrorHf> {
    let re = PALABRA_AUDIO.as_ref().ok_or(ErrorHf::Original)?;
    Ok(re.find_iter(texto).map(|m| m.as_str().to_owned()).collect())
}

/// `hf_tareas.clasificar(info)`.
///
/// # Errors
///
/// `ErrorHf::Original` si una expresión regular fija no compila.
#[expect(
    clippy::too_many_lines,
    reason = "las reglas de hf_tareas.clasificar en el orden del original"
)]
pub(super) fn clasificar(info: &Info) -> Result<Clasificada, ErrorHf> {
    let tarea_bruta =
        json_py::recortar_py(info.pipeline_tag.as_deref().unwrap_or_default()).to_owned();
    let mut bases: Vec<&Value> = Vec::new();
    match &info.base_models {
        v @ (Value::String(_) | Value::Object(_)) if json_py::verdadero(Some(v)) => {
            bases.push(v);
        }
        Value::Array(lista) if !lista.is_empty() => bases.extend(lista.iter()),
        _ => {}
    }
    let base_tarea = if json_py::verdadero(Some(&info.base_pipeline_tag)) {
        match &info.base_pipeline_tag {
            Value::String(s) => s.clone(),
            _ => String::new(),
        }
    } else {
        bases
            .iter()
            .find_map(|b| {
                let Value::Object(m) = b else {
                    return None;
                };
                let valor = m
                    .get("pipeline_tag")
                    .filter(|v| json_py::verdadero(Some(*v)))
                    .or_else(|| {
                        m.get("pipelineTag")
                            .filter(|v| json_py::verdadero(Some(*v)))
                    })?;
                Some(json_py::texto_py(valor))
            })
            .unwrap_or_default()
    };
    let efectiva: &str = if registro(&tarea_bruta).is_some() {
        &tarea_bruta
    } else if registro(&base_tarea).is_some() {
        &base_tarea
    } else {
        &tarea_bruta
    };
    let mut tags: HashSet<String> = HashSet::new();
    for t in &info.tags {
        let recortado = json_py::recortar_py(t);
        if !recortado.is_empty() {
            tags.insert(recortado.to_lowercase());
        }
    }
    let config = &info.config;
    let arqs_valor = if json_py::verdadero(Some(&info.architectures)) {
        Some(&info.architectures)
    } else {
        config.get("architectures")
    };
    let arquitecturas = lista_py(arqs_valor);
    let mut partes = arquitecturas.clone();
    partes.push(
        config
            .get("model_type")
            .filter(|v| json_py::verdadero(Some(*v)))
            .map_or_default(json_py::texto_py),
    );
    let arquitectura = partes.join(" ");
    let card = info.model_card_markdown.as_str();
    if tarea_bruta.is_empty() && tags.iter().any(|t| ETIQUETAS_3D.contains(&t.as_str())) {
        return Ok(Clasificada {
            tarea: None,
            modalidad: "3d",
            familia: "other",
            subtipo: Some("3d".to_owned()),
            descripcion: None,
        });
    }
    if registro(efectiva).is_some() && es_vectorial(info, efectiva, &tags, card, &arquitectura)? {
        return Ok(Clasificada {
            tarea: Some(efectiva.to_owned()),
            modalidad: "vector",
            familia: "vector",
            subtipo: Some("image-to-svg".to_owned()),
            descripcion: Some("Convierte imágenes en dibujos vectoriales (SVG) editables"),
        });
    }
    if matches!(efectiva, "image-text-to-text" | "image-to-text")
        && es_ocr(&tags, card, &arquitectura)?
    {
        return Ok(Clasificada {
            tarea: Some(efectiva.to_owned()),
            modalidad: "imagen",
            familia: "image",
            subtipo: Some("ocr".to_owned()),
            descripcion: Some("Reconoce texto en imágenes"),
        });
    }
    let Some(reg) = registro(efectiva) else {
        if tarea_bruta.is_empty() {
            let rutas: HashSet<String> = info
                .archivos
                .iter()
                .map(|a| a.ruta.to_lowercase())
                .collect();
            let biblioteca = info.biblioteca.as_str();
            if rutas.contains("model_index.json") {
                return Ok(Clasificada {
                    tarea: None,
                    modalidad: "imagen",
                    familia: "image",
                    subtipo: Some("image".to_owned()),
                    descripcion: None,
                });
            }
            if biblioteca == "mlx-audio" || tags.contains("mlx-audio") {
                return Ok(Clasificada {
                    tarea: None,
                    modalidad: "audio",
                    familia: "audio",
                    subtipo: Some("audio".to_owned()),
                    descripcion: None,
                });
            }
            if biblioteca == "sentence-transformers" || tags.contains("sentence-transformers") {
                let reranker = tags.iter().any(|t| TAGS_RERANKER.contains(&t.as_str()))
                    || coincide(&RERANK, &info.repo)?
                    || arquitecturas
                        .iter()
                        .any(|a| a.ends_with("ForSequenceClassification"));
                return Ok(Clasificada {
                    tarea: None,
                    modalidad: "embeddings",
                    familia: "embeddings",
                    subtipo: Some(if reranker { "reranker" } else { "embedding" }.to_owned()),
                    descripcion: None,
                });
            }
            if arquitecturas
                .iter()
                .any(|a| a.ends_with("ForCausalLM") || a.ends_with("ForConditionalGeneration"))
            {
                return Ok(Clasificada {
                    tarea: None,
                    modalidad: "texto",
                    familia: "chat",
                    subtipo: Some("text-generation".to_owned()),
                    descripcion: None,
                });
            }
            if biblioteca == "uzu"
                || tags
                    .iter()
                    .any(|t| ["gguf", "mlx", "mtplx", "qwegn", "mirai"].contains(&t.as_str()))
            {
                return Ok(Clasificada {
                    tarea: None,
                    modalidad: "texto",
                    familia: "chat",
                    subtipo: Some("chat".to_owned()),
                    descripcion: None,
                });
            }
        }
        return Ok(Clasificada {
            tarea: (!tarea_bruta.is_empty()).then(|| tarea_bruta.clone()),
            modalidad: "otro",
            familia: "other",
            subtipo: (!tarea_bruta.is_empty()).then(|| format!("pipeline_tag:{tarea_bruta}")),
            descripcion: None,
        });
    };
    let mut modalidad = reg.modalidad;
    let mut familia = reg.familia;
    let mut subtipo: Option<String> = reg.subtipo.map(str::to_owned);
    let repo = info.repo.as_str();
    if modalidad == "texto"
        && (tags
            .iter()
            .any(|t| ["code", "code-generation", "programming"].contains(&t.as_str()))
            || coincide(&CODIGO, repo)?)
    {
        modalidad = "codigo";
    }
    let reranker = efectiva == "text-ranking"
        || tags.iter().any(|t| TAGS_RERANKER.contains(&t.as_str()))
        || coincide(&RERANK, repo)?
        || (arquitecturas
            .iter()
            .any(|a| a.ends_with("ForSequenceClassification"))
            && efectiva != "feature-extraction");
    if reranker {
        modalidad = "embeddings";
        familia = "embeddings";
        subtipo = Some("reranker".to_owned());
    } else if familia == "embeddings" {
        subtipo = Some("embedding".to_owned());
    } else if modalidad == "decision" {
        subtipo = Some(
            if tags.contains("router") || coincide(&ROUTER, repo)? {
                "router"
            } else if efectiva == "zero-shot-classification" {
                "zero_shot"
            } else {
                "clasificador"
            }
            .to_owned(),
        );
    }
    if !reranker && reg.familia == "audio" {
        let mut senales = tags.clone();
        senales.extend(palabras(&card.to_lowercase())?);
        senales.extend(palabras(&arquitectura.to_lowercase())?);
        let categoria = AUDIO.iter().find_map(|(clave, claves)| {
            senales
                .iter()
                .any(|s| claves.contains(&s.as_str()))
                .then_some(*clave)
        });
        let categoria = if efectiva == "automatic-speech-recognition" {
            Some("transcripcion")
        } else if efectiva == "text-to-speech" {
            Some("voz")
        } else {
            categoria
        };
        if categoria == Some("musica") {
            modalidad = "musica";
            subtipo = Some("musica".to_owned());
        } else if categoria == Some("voz") {
            modalidad = "audio_voz";
            subtipo = Some("voz".to_owned());
        } else {
            modalidad = "audio";
            subtipo = Some(
                categoria
                    .map(str::to_owned)
                    .or(subtipo)
                    .unwrap_or_else(|| "audio".to_owned()),
            );
        }
    }
    Ok(Clasificada {
        tarea: Some(efectiva.to_owned()),
        modalidad,
        familia,
        subtipo,
        descripcion: None,
    })
}

#[cfg(test)]
mod pruebas {
    use super::*;
    use serde_json::json;

    fn datos(valor: Value) -> Map<String, Value> {
        match valor {
            Value::Object(m) => m,
            otro => panic!("la prueba espera un objeto: {otro}"),
        }
    }

    fn info(cambios: Value) -> Info {
        let mut base = datos(json!({
            "repo": "org/repo",
            "sha": "0123456789abcdef0123456789abcdef01234567",
            "archivos": [],
            "tags": [],
            "pipeline_tag": null
        }));
        for (clave, valor) in datos(cambios) {
            base.insert(clave, valor);
        }
        Info::desde(&base).expect("info de prueba válido")
    }

    #[test]
    fn tabla_completa_sin_duplicados() {
        let nombres: Vec<&str> = TAREAS_HF.iter().map(|(nombre, _)| *nombre).collect();
        let unicos: HashSet<&str> = nombres.iter().copied().collect();
        assert_eq!(
            TAREAS_HF.len(),
            51,
            "la tabla tiene las 47 tareas y los 4 alias"
        );
        assert_eq!(unicos.len(), 51, "sin nombres repetidos");
        for nombre in [
            "any-to-any",
            "audio-text-to-text",
            "document-question-answering",
            "visual-document-retrieval",
            "image-text-to-text",
            "image-text-to-image",
            "image-text-to-video",
            "video-text-to-text",
            "visual-question-answering",
            "feature-extraction",
            "fill-mask",
            "question-answering",
            "sentence-similarity",
            "summarization",
            "table-question-answering",
            "text-classification",
            "text-generation",
            "text-ranking",
            "token-classification",
            "translation",
            "zero-shot-classification",
            "depth-estimation",
            "image-classification",
            "image-feature-extraction",
            "image-segmentation",
            "image-to-image",
            "image-to-text",
            "image-to-video",
            "keypoint-detection",
            "mask-generation",
            "object-detection",
            "video-classification",
            "text-to-image",
            "text-to-video",
            "unconditional-image-generation",
            "video-to-video",
            "zero-shot-image-classification",
            "zero-shot-object-detection",
            "text-to-3d",
            "image-to-3d",
            "audio-classification",
            "audio-to-audio",
            "automatic-speech-recognition",
            "text-to-speech",
            "tabular-classification",
            "tabular-regression",
            "reinforcement-learning",
        ] {
            assert!(registro(nombre).is_some(), "falta la tarea {nombre}");
        }
        for nombre in [
            "text2text-generation",
            "text-to-audio",
            "text-embeddings-inference",
            "voice-activity-detection",
        ] {
            assert!(registro(nombre).is_some(), "falta el alias {nombre}");
        }
        let casos = [
            ("any-to-any", ("multimodal", "chat", None)),
            ("text-to-speech", ("audio_voz", "audio", Some("voz"))),
            (
                "text-ranking",
                ("embeddings", "embeddings", Some("reranker")),
            ),
            ("text-to-3d", ("3d", "other", None)),
            (
                "automatic-speech-recognition",
                ("audio", "audio", Some("transcripcion")),
            ),
            (
                "voice-activity-detection",
                ("audio", "audio", Some("audio")),
            ),
            ("text2text-generation", ("texto", "other", None)),
        ];
        for (nombre, esperado) in casos {
            let tarea = registro(nombre).expect("la tarea existe en la tabla");
            assert_eq!(
                (tarea.modalidad, tarea.familia, tarea.subtipo),
                esperado,
                "campos de {nombre}"
            );
        }
        assert!(registro("no-existe").is_none(), "una tarea ajena no está");
        assert!(catalogada("text-to-speech"), "una tarea oficial sí está");
        assert!(!catalogada("no-existe"), "una tarea ajena no está");
    }

    #[test]
    #[expect(
        clippy::too_many_lines,
        reason = "tabla de entradas de modelos_base en una sola prueba"
    )]
    fn modelos_base_valida_forma_relacion_y_tope() {
        let base = modelos_base(&datos(json!({
            "id": "org/mio",
            "cardData": {"base_model": "org/base"}
        })))
        .expect("modelos_base no falla");
        assert_eq!(base, vec!["org/base"], "una base simple válida se conserva");

        let relacion = modelos_base(&datos(json!({
            "tags": ["base_model:quantized:Org/Base_1.2-x"]
        })))
        .expect("modelos_base no falla");
        assert_eq!(
            relacion,
            vec!["Org/Base_1.2-x"],
            "la relación conserva la última parte tras los dos puntos"
        );

        let propio = modelos_base(&datos(json!({
            "id": "Org/Base",
            "cardData": {"base_model": "Org/Base"},
            "tags": ["base_model:Org/Base"]
        })))
        .expect("modelos_base no falla");
        assert!(propio.is_empty(), "el propio repo no es su base");

        let invalidas = modelos_base(&datos(json!({
            "id": "org/mio",
            "cardData": {"base_model": [
                "malo base", "org/ok", "org/otro", "a/b/c", "/x", "x/", "x/y\n",
                ".org/repo", "-org/repo", "org/", "", 5, true, null,
                {"id": "org/dic", "model": "org/m2"}, {"model": "org/m3"}, {"nada": 1}
            ]}
        })))
        .expect("modelos_base no falla");
        assert_eq!(
            invalidas,
            vec!["org/ok", "org/otro", "org/dic", "org/m3"],
            "las formas que no son repo se descartan en orden"
        );

        let larga = format!("org/{}", "a".repeat(97));
        let demasiado = modelos_base(&datos(json!({
            "cardData": {"base_model": larga}
        })))
        .expect("modelos_base no falla");
        assert!(
            demasiado.is_empty(),
            "una parte de más de 96 caracteres no vale"
        );

        let orden = modelos_base(&datos(json!({
            "id": "org/mio",
            "cardData": {"base_model": "org/card"},
            "baseModels": ["org/m1", "org/card"],
            "base_models": ["org/m2"],
            "tags": ["base_model:quantized:org/t", "otra-cosa"]
        })))
        .expect("modelos_base no falla");
        assert_eq!(
            orden,
            vec!["org/card", "org/m1", "org/m2", "org/t"],
            "las fuentes se recorren en orden y sin duplicados"
        );

        let diez: Vec<String> = (0..10).map(|i| format!("org/b{i}")).collect();
        let tope = modelos_base(&datos(json!({
            "cardData": {"base_model": diez}
        })))
        .expect("modelos_base no falla");
        assert_eq!(
            tope,
            vec![
                "org/b0", "org/b1", "org/b2", "org/b3", "org/b4", "org/b5", "org/b6", "org/b7"
            ],
            "como máximo ocho bases"
        );

        let alterna = modelos_base(&datos(json!({
            "cardData": {"base_model": "", "baseModel": "org/alt"}
        })))
        .expect("modelos_base no falla");
        assert_eq!(
            alterna,
            vec!["org/alt"],
            "baseModel se usa cuando base_model está vacío"
        );

        let etiqueta_suelta = modelos_base(&datos(json!({
            "tags": "base_model:quantized:org/z"
        })))
        .expect("modelos_base no falla");
        assert_eq!(
            etiqueta_suelta,
            vec!["org/z"],
            "una etiqueta como texto suelto también se lista"
        );

        let no_objeto = modelos_base(&datos(json!({"cardData": "no-es-objeto"})))
            .expect("modelos_base no falla");
        assert!(
            no_objeto.is_empty(),
            "un cardData que no es objeto se ignora"
        );

        let repo_alterno = modelos_base(&datos(json!({
            "repo": "org/self",
            "cardData": {"base_model": "org/self"}
        })))
        .expect("modelos_base no falla");
        assert!(
            repo_alterno.is_empty(),
            "la clave repo también identifica el propio repo"
        );
    }

    #[test]
    #[expect(
        clippy::too_many_lines,
        reason = "tabla de tareas y familias en una sola prueba"
    )]
    fn clasificar_resuelve_tareas_y_familias() {
        let tres_d = clasificar(&info(json!({"tags": ["Mesh"]}))).expect("clasifica");
        assert_eq!(
            (
                tres_d.tarea.as_deref(),
                tres_d.modalidad,
                tres_d.familia,
                tres_d.subtipo.as_deref(),
                tres_d.descripcion
            ),
            (None, "3d", "other", Some("3d"), None),
            "sin tarea, una etiqueta 3D da modalidad 3d"
        );

        let rara = clasificar(&info(json!({"pipeline_tag": "  tarea-rara  "}))).expect("clasifica");
        assert_eq!(
            (
                rara.tarea.as_deref(),
                rara.modalidad,
                rara.familia,
                rara.subtipo.as_deref()
            ),
            (
                Some("tarea-rara"),
                "otro",
                "other",
                Some("pipeline_tag:tarea-rara")
            ),
            "una tarea desconocida se conserva como otro"
        );

        let vacia = clasificar(&info(json!({}))).expect("clasifica");
        assert_eq!(
            (
                vacia.tarea.as_deref(),
                vacia.modalidad,
                vacia.familia,
                vacia.subtipo.as_deref()
            ),
            (None, "otro", "other", None),
            "sin tarea ni señales queda otro sin subtipo"
        );

        let codigo = clasificar(&info(json!({
            "pipeline_tag": "text-generation",
            "tags": ["code"]
        })))
        .expect("clasifica");
        assert_eq!(
            (codigo.modalidad, codigo.familia, codigo.subtipo.as_deref()),
            ("codigo", "chat", None),
            "una tarea de texto con etiqueta de código cambia a codigo"
        );

        let coder = clasificar(&info(json!({
            "repo": "org/MiCoder",
            "pipeline_tag": "text-generation"
        })))
        .expect("clasifica");
        assert_eq!(coder.modalidad, "codigo", "el nombre coder cambia a codigo");

        let voz_repo = clasificar(&info(json!({
            "repo": "org/coder-tts",
            "pipeline_tag": "text-to-speech"
        })))
        .expect("clasifica");
        assert_eq!(
            voz_repo.modalidad, "audio_voz",
            "el nombre no determina el audio"
        );

        let ranking =
            clasificar(&info(json!({"pipeline_tag": "text-ranking"}))).expect("clasifica");
        assert_eq!(
            (
                ranking.modalidad,
                ranking.familia,
                ranking.subtipo.as_deref()
            ),
            ("embeddings", "embeddings", Some("reranker")),
            "text-ranking es un reordenador"
        );

        let extraccion = clasificar(&info(json!({
            "pipeline_tag": "feature-extraction",
            "architectures": ["XForSequenceClassification"]
        })))
        .expect("clasifica");
        assert_eq!(
            extraccion.subtipo.as_deref(),
            Some("embedding"),
            "feature-extraction no se vuelve reranker por la arquitectura"
        );

        let rerank_etiqueta = clasificar(&info(json!({
            "pipeline_tag": "feature-extraction",
            "tags": ["Rerank"]
        })))
        .expect("clasifica");
        assert_eq!(
            rerank_etiqueta.subtipo.as_deref(),
            Some("reranker"),
            "una etiqueta rerank lo convierte en reranker"
        );

        let router = clasificar(&info(json!({
            "pipeline_tag": "text-classification",
            "tags": ["router"]
        })))
        .expect("clasifica");
        assert_eq!(
            (router.modalidad, router.subtipo.as_deref()),
            ("decision", Some("router")),
            "una decisión con etiqueta router se marca router"
        );

        let repo_router = clasificar(&info(json!({
            "repo": "org/MyRouter",
            "pipeline_tag": "text-classification"
        })))
        .expect("clasifica");
        assert_eq!(
            repo_router.subtipo.as_deref(),
            Some("router"),
            "un repo router se marca router"
        );

        let cero = clasificar(&info(json!({"pipeline_tag": "zero-shot-classification"})))
            .expect("clasifica");
        assert_eq!(
            cero.subtipo.as_deref(),
            Some("zero_shot"),
            "zero-shot-classification se marca zero_shot"
        );

        let clasificador =
            clasificar(&info(json!({"pipeline_tag": "text-classification"}))).expect("clasifica");
        assert_eq!(
            clasificador.subtipo.as_deref(),
            Some("clasificador"),
            "el resto de decisiones son clasificadores"
        );

        let tts = clasificar(&info(json!({"pipeline_tag": "text-to-speech"}))).expect("clasifica");
        assert_eq!(
            (tts.modalidad, tts.familia, tts.subtipo.as_deref()),
            ("audio_voz", "audio", Some("voz")),
            "text-to-speech es voz"
        );

        let asr = clasificar(&info(json!({
            "pipeline_tag": "automatic-speech-recognition",
            "model_card_markdown": "music"
        })))
        .expect("clasifica");
        assert_eq!(
            (asr.modalidad, asr.subtipo.as_deref()),
            ("audio", Some("transcripcion")),
            "la transcripción manda sobre la ficha"
        );

        let musica = clasificar(&info(json!({
            "pipeline_tag": "audio-classification",
            "model_card_markdown": "music generation"
        })))
        .expect("clasifica");
        assert_eq!(
            (musica.modalidad, musica.familia, musica.subtipo.as_deref()),
            ("musica", "audio", Some("musica")),
            "la música en la ficha da modalidad musica"
        );

        let otra_voz = clasificar(&info(json!({
            "pipeline_tag": "audio-classification",
            "model_card_markdown": "voice clonada"
        })))
        .expect("clasifica");
        assert_eq!(
            (otra_voz.modalidad, otra_voz.subtipo.as_deref()),
            ("audio_voz", Some("voz")),
            "la voz en la ficha da modalidad audio_voz"
        );

        let efectos = clasificar(&info(json!({
            "pipeline_tag": "audio-to-audio",
            "tags": ["foley"]
        })))
        .expect("clasifica");
        assert_eq!(
            (efectos.modalidad, efectos.subtipo.as_deref()),
            ("audio", Some("effects")),
            "foley da subtipo effects"
        );

        let vad = clasificar(&info(json!({"pipeline_tag": "voice-activity-detection"})))
            .expect("clasifica");
        assert_eq!(
            (vad.modalidad, vad.subtipo.as_deref()),
            ("audio", Some("audio")),
            "voice-activity-detection conserva su subtipo audio"
        );

        let diffusers = clasificar(&info(json!({
            "archivos": [{"ruta": "model_index.json", "tam": 1}]
        })))
        .expect("clasifica");
        assert_eq!(
            (
                diffusers.tarea.as_deref(),
                diffusers.modalidad,
                diffusers.familia,
                diffusers.subtipo.as_deref()
            ),
            (None, "imagen", "image", Some("image")),
            "model_index.json sin tarea da imagen"
        );

        let mlx_audio = clasificar(&info(json!({"library_name": "MLX-Audio"}))).expect("clasifica");
        assert_eq!(
            (
                mlx_audio.tarea.as_deref(),
                mlx_audio.modalidad,
                mlx_audio.familia,
                mlx_audio.subtipo.as_deref()
            ),
            (None, "audio", "audio", Some("audio")),
            "la biblioteca mlx-audio sin tarea da audio"
        );

        let embeddings = clasificar(&info(json!({
            "library_name": "sentence-transformers"
        })))
        .expect("clasifica");
        assert_eq!(
            (
                embeddings.modalidad,
                embeddings.familia,
                embeddings.subtipo.as_deref()
            ),
            ("embeddings", "embeddings", Some("embedding")),
            "sentence-transformers sin señales de reranker es embedding"
        );

        let reranker_repo = clasificar(&info(json!({
            "repo": "org/Rerank-modelo",
            "library_name": "sentence-transformers"
        })))
        .expect("clasifica");
        assert_eq!(
            reranker_repo.subtipo.as_deref(),
            Some("reranker"),
            "un repo con rerank es reordenador"
        );

        let reranker_arq = clasificar(&info(json!({
            "library_name": "sentence-transformers",
            "architectures": ["XForSequenceClassification"]
        })))
        .expect("clasifica");
        assert_eq!(
            reranker_arq.subtipo.as_deref(),
            Some("reranker"),
            "ForSequenceClassification es reordenador"
        );

        let causal = clasificar(&info(json!({
            "architectures": ["Qwen2ForCausalLM"]
        })))
        .expect("clasifica");
        assert_eq!(
            (causal.modalidad, causal.familia, causal.subtipo.as_deref()),
            ("texto", "chat", Some("text-generation")),
            "ForCausalLM sin tarea da chat de generación"
        );

        let condicional = clasificar(&info(json!({
            "config": {"architectures": ["WhisperForConditionalGeneration"]}
        })))
        .expect("clasifica");
        assert_eq!(
            condicional.subtipo.as_deref(),
            Some("text-generation"),
            "config.architectures también se mira"
        );

        let uzu = clasificar(&info(json!({"library_name": "uzu"}))).expect("clasifica");
        assert_eq!(
            (uzu.modalidad, uzu.subtipo.as_deref()),
            ("texto", Some("chat")),
            "uzu sin tarea da chat"
        );

        let gguf = clasificar(&info(json!({"tags": ["gguf"]}))).expect("clasifica");
        assert_eq!(
            (gguf.modalidad, gguf.familia, gguf.subtipo.as_deref()),
            ("texto", "chat", Some("chat")),
            "la etiqueta gguf sin tarea da chat"
        );
    }

    #[test]
    #[expect(
        clippy::too_many_lines,
        reason = "tabla de vectorial, OCR y herencia de base"
    )]
    fn clasificar_vector_ocr_y_base_heredada() {
        let vector = clasificar(&info(json!({
            "pipeline_tag": "image-text-to-text",
            "tags": ["image-to-svg"],
            "model_card_markdown": "convierte a svg"
        })))
        .expect("clasifica");
        assert_eq!(
            (
                vector.tarea.as_deref(),
                vector.modalidad,
                vector.familia,
                vector.subtipo.as_deref(),
                vector.descripcion
            ),
            (
                Some("image-text-to-text"),
                "vector",
                "vector",
                Some("image-to-svg"),
                Some("Convierte imágenes en dibujos vectoriales (SVG) editables")
            ),
            "una tarea con image-to-svg es vectorial"
        );

        let base_mala = clasificar(&info(json!({
            "pipeline_tag": "image-text-to-text",
            "tags": ["image-to-svg"],
            "cardData": {"base_model": "malo base"},
            "model_card_markdown": "algo"
        })))
        .expect("clasifica");
        assert_eq!(
            base_mala.modalidad, "vector",
            "una base con forma inválida no bloquea el vectorial"
        );

        let base_valida = clasificar(&info(json!({
            "pipeline_tag": "image-text-to-text",
            "tags": ["image-to-svg"],
            "cardData": {"base_model": "org/base"},
            "model_card_markdown": "algo"
        })))
        .expect("clasifica");
        assert_ne!(
            base_valida.modalidad, "vector",
            "una base válida que no es vectorial bloquea el vectorial"
        );

        let ocr = clasificar(&info(json!({
            "pipeline_tag": "image-text-to-text",
            "model_card_markdown": "OCR de recibos"
        })))
        .expect("clasifica");
        assert_eq!(
            (
                ocr.tarea.as_deref(),
                ocr.modalidad,
                ocr.familia,
                ocr.subtipo.as_deref(),
                ocr.descripcion
            ),
            (
                Some("image-text-to-text"),
                "imagen",
                "image",
                Some("ocr"),
                Some("Reconoce texto en imágenes")
            ),
            "la ficha con OCR da subtipo ocr"
        );

        let ocr_etiqueta = clasificar(&info(json!({
            "pipeline_tag": "image-to-text",
            "tags": ["trocr"]
        })))
        .expect("clasifica");
        assert_eq!(
            ocr_etiqueta.subtipo.as_deref(),
            Some("ocr"),
            "una etiqueta trocr da ocr"
        );

        let heredada = clasificar(&info(json!({
            "pipeline_tag": "desconocida",
            "base_pipeline_tag": "text-to-speech"
        })))
        .expect("clasifica");
        assert_eq!(
            (
                heredada.tarea.as_deref(),
                heredada.modalidad,
                heredada.familia,
                heredada.subtipo.as_deref()
            ),
            (Some("text-to-speech"), "audio_voz", "audio", Some("voz")),
            "una tarea desconocida hereda la base_pipeline_tag"
        );

        let por_base = clasificar(&info(json!({
            "base_models": [{"pipeline_tag": "text-generation"}]
        })))
        .expect("clasifica");
        assert_eq!(
            (
                por_base.tarea.as_deref(),
                por_base.modalidad,
                por_base.familia
            ),
            (Some("text-generation"), "texto", "chat"),
            "la tarea base sale del objeto base_models"
        );

        let base_no_texto = clasificar(&info(json!({
            "pipeline_tag": "desconocida",
            "base_pipeline_tag": 7,
            "base_models": [{"pipelineTag": "text-to-speech"}]
        })))
        .expect("clasifica");
        assert_eq!(
            base_no_texto.tarea.as_deref(),
            Some("desconocida"),
            "una base_pipeline_tag que no es texto no hereda"
        );
    }

    #[test]
    fn clasifica_con_espacios_de_python_y_rfilename() {
        let espacios =
            clasificar(&info(json!({"pipeline_tag": "\u{1f}text-to-image"}))).expect("clasifica");
        assert_eq!(
            (
                espacios.tarea.as_deref(),
                espacios.modalidad,
                espacios.familia,
                espacios.subtipo.as_deref()
            ),
            (Some("text-to-image"), "imagen", "image", None),
            "pipeline_tag quita los separadores 1c–1f como str.strip()"
        );

        let etiqueta = clasificar(&info(json!({"tags": ["\u{1c}3d"]}))).expect("clasifica");
        assert_eq!(
            (
                etiqueta.tarea.as_deref(),
                etiqueta.modalidad,
                etiqueta.familia,
                etiqueta.subtipo.as_deref()
            ),
            (None, "3d", "other", Some("3d")),
            "las etiquetas quitan los separadores 1c–1f como str.strip()"
        );

        let arquitectura = clasificar(&info(json!({
            "architectures": ["\u{1f}Qwen2ForCausalLM"]
        })))
        .expect("clasifica");
        assert_eq!(
            arquitectura.subtipo.as_deref(),
            Some("text-generation"),
            "lista_py recorta los separadores 1c–1f de las arquitecturas"
        );

        let base_espacios = modelos_base(&datos(json!({
            "tags": ["\u{1f}base_model:org/espacios"]
        })))
        .expect("modelos_base no falla");
        assert_eq!(
            base_espacios,
            vec!["org/espacios"],
            "lista_py recorta los separadores 1c–1f de las etiquetas"
        );

        let rfilename = clasificar(&info(json!({
            "archivos": [{"ruta": "", "rfilename": "model_index.json", "tam": 1}]
        })))
        .expect("clasifica");
        assert_eq!(
            (
                rfilename.tarea.as_deref(),
                rfilename.modalidad,
                rfilename.familia,
                rfilename.subtipo.as_deref()
            ),
            (None, "imagen", "image", Some("image")),
            "rfilename se usa cuando ruta está vacía o falta"
        );

        let ruta_manda = clasificar(&info(json!({
            "archivos": [{"ruta": "model_index.json", "rfilename": "otro.bin", "tam": 1}]
        })))
        .expect("clasifica");
        assert_eq!(
            ruta_manda.modalidad, "imagen",
            "una ruta no vacía tiene prioridad sobre rfilename"
        );
    }

    #[test]
    fn voz_y_transcripcion_sin_palabras_en_la_ficha() {
        let tts = clasificar(&info(json!({"pipeline_tag": "text-to-speech"}))).expect("clasifica");
        assert_eq!(
            (
                tts.tarea.as_deref(),
                tts.modalidad,
                tts.familia,
                tts.subtipo.as_deref()
            ),
            (Some("text-to-speech"), "audio_voz", "audio", Some("voz")),
            "text-to-speech sin etiquetas ni palabras de voz sigue siendo voz"
        );

        let asr = clasificar(&info(json!({
            "pipeline_tag": "automatic-speech-recognition"
        })))
        .expect("clasifica");
        assert_eq!(
            (
                asr.tarea.as_deref(),
                asr.modalidad,
                asr.familia,
                asr.subtipo.as_deref()
            ),
            (
                Some("automatic-speech-recognition"),
                "audio",
                "audio",
                Some("transcripcion")
            ),
            "automatic-speech-recognition sin palabras de transcripción sigue siendo transcripción"
        );
    }
}
