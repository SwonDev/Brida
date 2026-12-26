//! hf.clasificar(info): formato, visión y tipo de uso de un repo, con el motivo en español.

use std::sync::LazyLock;

use regex::Regex;
use serde_json::{Map, Value};

use super::tareas::{self, Clasificada};
use super::{ErrorHf, Info};
use crate::json_py;

/// `_TAGS_EMBEDDINGS`.
const TAGS_EMBEDDINGS: [&str; 4] = [
    "sentence-transformers",
    "text-embeddings-inference",
    "embeddings",
    "embedding",
];
/// `_FORMATOS_PASIVOS`, en el orden del diccionario del original.
const FORMATOS_PASIVOS: [(&str, &str); 3] = [
    (".onnx", "onnx"),
    (".tflite", "tflite"),
    (".mlxfn", "mlxfn"),
];
/// `_MIN_IMAGEN_ARCHIVO`.
const MIN_IMAGEN_ARCHIVO: i64 = 500 * 1024 * 1024;

// El $ de Python también casa antes de un salto de línea final: de ahí el \n?.
static ARQ_CHAT: LazyLock<Option<Regex>> =
    LazyLock::new(|| Regex::new(r"(ForCausalLM|ForConditionalGeneration)\n?$").ok());

fn casa(re: &LazyLock<Option<Regex>>, texto: &str) -> Result<bool, ErrorHf> {
    re.as_ref()
        .map(|r| r.is_match(texto))
        .ok_or(ErrorHf::Original)
}

/// _arquitecturas(info): las de config.architectures que son texto. Un texto se recorre
/// carácter a carácter y un objeto por sus claves, como en el original.
fn arquitecturas(config: &Map<String, Value>) -> Result<Vec<String>, ErrorHf> {
    match config.get("architectures") {
        Some(Value::Array(lista)) => Ok(lista
            .iter()
            .filter_map(|a| a.as_str().map(str::to_owned))
            .collect()),
        Some(Value::String(s)) => Ok(s.chars().map(String::from).collect()),
        Some(Value::Object(m)) => Ok(m.keys().cloned().collect()),
        otro if !json_py::verdadero(otro) => Ok(Vec::new()),
        _ => Err(ErrorHf::Original),
    }
}

struct Vista<'a> {
    info: &'a Info,
    pt: &'a str,
    tags: Vec<String>,
    arqs: Vec<String>,
}

impl Vista<'_> {
    fn tag(&self, t: &str) -> bool {
        self.tags.iter().any(|x| x == t)
    }

    fn algun_tag(&self, lista: &[&str]) -> bool {
        self.tags.iter().any(|x| lista.contains(&x.as_str()))
    }

    fn chat(&self) -> Result<bool, ErrorHf> {
        for a in &self.arqs {
            if casa(&ARQ_CHAT, a)? {
                return Ok(true);
            }
        }
        Ok(false)
    }

    /// `_motivo_otro(info)`.
    fn motivo_otro(&self, tarea: &Clasificada) -> String {
        if es_reranker(tarea) {
            return "reordenador (reranker); ningún motor lo planifica".to_owned();
        }
        if tarea.familia == "audio" {
            let biblioteca = self.info.library_name.as_str();
            return if biblioteca.is_empty() {
                "tarea de audio reconocida; solo se planifican modelos para mlx-audio".to_owned()
            } else {
                format!(
                    "tarea de audio reconocida en {biblioteca}; solo se planifican modelos para mlx-audio"
                )
            };
        }
        let Some(nombre) = tarea.tarea.as_deref().filter(|t| !t.is_empty()) else {
            return "sin pipeline_tag; el recurso se conserva como «otro»".to_owned();
        };
        if !tareas::catalogada(nombre) {
            return format!(
                "tarea {nombre} no catalogada; se conserva como «otro» para descargarla y administrarla"
            );
        }
        if tarea.familia == "other" {
            return format!("tarea {nombre} reconocida, pero ningún motor la planifica");
        }
        if tarea.familia == "vector" {
            return "convierte imágenes a SVG; Brida todavía no ejecuta este formato".to_owned();
        }
        "recurso que ningún motor planifica".to_owned()
    }
}

/// `_tipo(info, formato)`.
fn tipo(formato: &str, tarea: &Clasificada) -> &'static str {
    if matches!(
        formato,
        "imagen-diffusers" | "imagen-archivo" | "imagen-mflux"
    ) {
        return "imagen";
    }
    if formato == "audio-mlx" {
        return "audio";
    }
    if formato == "embeddings-mlx" {
        return if es_reranker(tarea) {
            "otro"
        } else {
            "embeddings"
        };
    }
    let familia = tarea.familia;
    if tarea.tarea.as_deref().is_none_or(str::is_empty) {
        if tarea.modalidad == "3d" {
            return "otro";
        }
        return if familia == "chat"
            || matches!(
                formato,
                "gguf" | "mirai" | "mlx" | "mtplx" | "qwegn" | "hf-safetensors"
            ) {
            "chat"
        } else {
            "otro"
        };
    }
    match familia {
        "image" => "imagen",
        "video" => "video",
        "embeddings" => {
            if es_reranker(tarea) {
                "otro"
            } else {
                "embeddings"
            }
        }
        "chat" => "chat",
        _ => "otro",
    }
}

fn es_reranker(tarea: &Clasificada) -> bool {
    tarea.subtipo.as_deref() == Some("reranker")
}

/// Lo que devuelve clasificar.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Clasificacion {
    /// formato.
    pub formato: &'static str,
    /// vision.
    pub vision: bool,
    /// tipo.
    pub tipo: &'static str,
    /// motivo.
    pub motivo: String,
    /// catalogada.
    pub catalogada: bool,
}

impl Clasificacion {
    /// El diccionario del original.
    #[must_use]
    pub fn valor(&self) -> Value {
        serde_json::json!({
            "formato": self.formato,
            "vision": self.vision,
            "tipo": self.tipo,
            "motivo": self.motivo,
            "catalogada": self.catalogada,
        })
    }
}

/// `clasificar(info)`.
///
/// # Errors
///
/// `ErrorHf::Original` con un config que el original no recorre sin lanzar o una expresión
/// regular fija que no compila.
#[expect(
    clippy::too_many_lines,
    reason = "las reglas de clasificar en el orden del original"
)]
pub fn clasificar(info: &Info) -> Result<Clasificacion, ErrorHf> {
    let cfg = &info.config;
    let vista = Vista {
        info,
        pt: info.pipeline_tag.as_deref().unwrap_or_default(),
        tags: info.tags.iter().map(|t| t.to_lowercase()).collect(),
        arqs: arquitecturas(cfg)?,
    };
    let tarea = tareas::clasificar(info)?;
    let rutas: Vec<&str> = info.archivos.iter().map(|a| a.ruta.as_str()).collect();
    let bajas: Vec<String> = rutas.iter().map(|r| r.to_lowercase()).collect();
    let base = |nombre: &str| {
        rutas
            .iter()
            .any(|r| r.rsplit_once('/').map_or(*r, |(_, b)| b) == nombre)
    };
    let en_rutas = |nombre: &str| rutas.contains(&nombre);
    let biblioteca = info.biblioteca.as_str();
    let pt = vista.pt;
    let tipo_previo = tipo("desconocido", &tarea);
    let grandes = info
        .archivos
        .iter()
        .filter(|a| {
            !a.ruta.contains('/')
                && a.ruta.to_lowercase().ends_with(".safetensors")
                && a.tam >= MIN_IMAGEN_ARCHIVO
        })
        .count();
    let pasivo = FORMATOS_PASIVOS.iter().find_map(|(extension, nombre)| {
        bajas
            .iter()
            .any(|r| r.ends_with(extension))
            .then_some(*nombre)
    });
    let tipo_audio = cfg
        .get("model_type")
        .and_then(serde_json::Value::as_str)
        .unwrap_or_default();
    let phonon_mlx_prioritario = tipo_audio == "gradium_phonon_tts" || vista.tag("phonon");
    let (formato, mut motivo) = if phonon_mlx_prioritario {
        (
            "audio-mlx",
            "modelo Phonon en MLX (para mlx-audio)".to_owned(),
        )
    } else if bajas.iter().any(|r| r.strip_suffix(".gguf").is_some()) {
        ("gguf", "contiene archivos .gguf".to_owned())
    } else if let Some(pasivo) = pasivo.filter(|_| !en_rutas("model_index.json")) {
        (
            pasivo,
            format!(
                "formato {} reconocido; la ejecución local todavía no está disponible",
                pasivo.to_uppercase()
            ),
        )
    } else if base("MTPLX_PACK_MANIFEST.json")
        || base("mtplx-pack.json")
        || base("mtplx_runtime.json")
        || biblioteca == "mtplx"
        || vista.tag("mtplx")
    {
        (
            "mtplx",
            "es un paquete MTPLX (manifiesto o biblioteca mtplx)".to_owned(),
        )
    } else if base("model.qwp") {
        ("qwegn", "contiene model.qwp (formato Qwegn)".to_owned())
    } else if biblioteca == "uzu" {
        ("mirai", "checkpoint de Mirai (biblioteca uzu)".to_owned())
    } else if biblioteca == "mflux" || vista.tag("mflux") {
        (
            "imagen-mflux",
            "biblioteca o etiqueta mflux (pesos de MFLUX por componentes)".to_owned(),
        )
    } else if biblioteca == "mlx-audio"
        || vista.tag("mlx-audio")
        || ((vista.tag("mlx") || biblioteca == "mlx")
            && (tarea.familia == "audio" || cfg.contains_key("istftnet")))
    {
        (
            "audio-mlx",
            "modelo de voz o música en MLX (para mlx-audio)".to_owned(),
        )
    } else if (biblioteca == "sentence-transformers"
        || vista.algun_tag(&TAGS_EMBEDDINGS)
        || tarea.familia == "embeddings")
        && !es_reranker(&tarea)
    {
        (
            "embeddings-mlx",
            "modelo de búsqueda por significado (para egemma)".to_owned(),
        )
    } else if vista.tag("mlx") || biblioteca == "mlx" || json_py::verdadero(cfg.get("quantization"))
    {
        (
            "mlx",
            "etiqueta mlx o configuración de cuantización MLX".to_owned(),
        )
    } else if en_rutas("model_index.json") {
        (
            "imagen-diffusers",
            "tiene model_index.json (pipeline diffusers)".to_owned(),
        )
    } else if tarea.familia == "image" && grandes == 1 && !vista.chat()? {
        (
            "imagen-archivo",
            "imagen con un único .safetensors grande y sin configuración de chat".to_owned(),
        )
    } else if bajas.iter().any(|r| r.ends_with(".safetensors")) && !info.config.is_empty() {
        (
            "hf-safetensors",
            "archivo SafeTensors con configuración de modelo".to_owned(),
        )
    } else if tipo_previo != "otro"
        && vista.chat()?
        && bajas.iter().any(|r| r.ends_with(".safetensors"))
    {
        let primera = vista.arqs.first().cloned().unwrap_or_default();
        (
            "hf-safetensors",
            format!("safetensors con arquitectura {primera}"),
        )
    } else {
        (
            "desconocido",
            "no coincide con ningún formato conocido".to_owned(),
        )
    };
    let tipo = tipo(formato, &tarea);
    if tipo == "otro" && matches!(formato, "hf-safetensors" | "desconocido") {
        motivo.push_str("; ");
        motivo.push_str(&vista.motivo_otro(&tarea));
    }
    let vision = cfg.contains_key("vision_config")
        || (matches!(pt, "image-text-to-text" | "image-to-text") && tarea.familia != "vector")
        || (formato == "gguf" && bajas.iter().any(|r| r.contains("mmproj")));
    let catalogada = tarea
        .tarea
        .as_deref()
        .is_some_and(|t| !t.is_empty() && tareas::catalogada(t));
    Ok(Clasificacion {
        formato,
        vision,
        tipo,
        motivo,
        catalogada,
    })
}

#[cfg(test)]
mod pruebas {
    use super::*;
    use serde_json::json;

    fn info(cambios: Value) -> Info {
        let mut base = match json!({
            "repo": "org/repo",
            "sha": "0123456789abcdef0123456789abcdef01234567",
            "archivos": [],
            "tags": [],
            "pipeline_tag": null
        }) {
            Value::Object(m) => m,
            otro => panic!("la prueba espera un objeto: {otro}"),
        };
        match cambios {
            Value::Object(m) => {
                for (clave, valor) in m {
                    base.insert(clave, valor);
                }
            }
            otro => panic!("la prueba espera un objeto: {otro}"),
        }
        Info::desde(&base).expect("info de prueba válido")
    }

    fn archivo(ruta: &str, tam: i64) -> Value {
        json!({"ruta": ruta, "tam": tam})
    }

    #[test]
    fn info_recoge_ficha_y_modelo() {
        let i = info(json!({
            "model_card_markdown": "ficha",
            "card": "tarjeta",
            "description": "descripcion",
            "model_type": "tipo",
            "architectures": ["A"],
            "base_pipeline_tag": "text-to-speech"
        }));
        assert_eq!(i.model_card_markdown, "ficha", "manda model_card_markdown");
        assert_eq!(i.model_type, "tipo", "model_type se guarda como texto");
        assert_eq!(i.architectures, json!(["A"]), "architectures se conserva");
        assert_eq!(
            i.base_pipeline_tag,
            json!("text-to-speech"),
            "base_pipeline_tag se conserva"
        );
        let sin_ficha = info(json!({"card": "", "description": "solo descripcion"}));
        assert_eq!(
            sin_ficha.model_card_markdown, "solo descripcion",
            "card vacio deja paso a description"
        );
        let numero = info(json!({"description": 7}));
        assert_eq!(
            numero.model_card_markdown, "7",
            "un numero se convierte como str de Python"
        );
    }

    #[test]
    fn formatos_pasivos_y_gguf() {
        let onnx = clasificar(&info(json!({
            "archivos": [archivo("model.onnx", 10)]
        })))
        .expect("clasifica");
        assert_eq!(
            (
                onnx.formato,
                onnx.tipo,
                onnx.motivo.as_str(),
                onnx.vision,
                onnx.catalogada
            ),
            (
                "onnx",
                "otro",
                "formato ONNX reconocido; la ejecución local todavía no está disponible",
                false,
                false
            ),
            "un .onnx es formato pasivo onnx"
        );

        let tflite = clasificar(&info(json!({
            "archivos": [archivo("sub/model.tflite", 10)]
        })))
        .expect("clasifica");
        assert_eq!(
            (tflite.formato, tflite.motivo.as_str()),
            (
                "tflite",
                "formato TFLITE reconocido; la ejecución local todavía no está disponible"
            ),
            "un .tflite en subcarpeta es formato pasivo tflite"
        );

        let mlxfn = clasificar(&info(json!({
            "archivos": [archivo("PESOS.MLXFN", 10)]
        })))
        .expect("clasifica");
        assert_eq!(
            (mlxfn.formato, mlxfn.motivo.as_str()),
            (
                "mlxfn",
                "formato MLXFN reconocido; la ejecución local todavía no está disponible"
            ),
            "la extensión .mlxfn se mira sin mayúsculas"
        );

        let orden = clasificar(&info(json!({
            "archivos": [archivo("model.tflite", 10), archivo("model.onnx", 10)]
        })))
        .expect("clasifica");
        assert_eq!(
            orden.formato, "onnx",
            "con varios pasivos manda el orden onnx, tflite, mlxfn"
        );

        let diffusers = clasificar(&info(json!({
            "archivos": [archivo("model.onnx", 10), archivo("model_index.json", 10)]
        })))
        .expect("clasifica");
        assert_eq!(
            (diffusers.formato, diffusers.motivo.as_str()),
            (
                "imagen-diffusers",
                "tiene model_index.json (pipeline diffusers)"
            ),
            "model_index.json anula el pasivo y da imagen-diffusers"
        );

        let gguf = clasificar(&info(json!({
            "archivos": [
                archivo("Model.GGUF", 10),
                archivo("model.onnx", 10),
                archivo("sub/mmproj.gguf", 10)
            ]
        })))
        .expect("clasifica");
        assert_eq!(
            (gguf.formato, gguf.motivo.as_str(), gguf.tipo, gguf.vision),
            ("gguf", "contiene archivos .gguf", "chat", true),
            "gguf manda sobre pasivos y mmproj da visión"
        );
    }

    #[test]
    #[expect(
        clippy::too_many_lines,
        reason = "tabla de formatos y motivos en una sola prueba"
    )]
    fn safetensors_con_config_y_motivos() {
        let chat = clasificar(&info(json!({
            "pipeline_tag": "text-generation",
            "archivos": [archivo("model.safetensors", 10)],
            "config": {"architectures": ["LlamaForCausalLM"]}
        })))
        .expect("clasifica");
        assert_eq!(
            (
                chat.formato,
                chat.motivo.as_str(),
                chat.tipo,
                chat.vision,
                chat.catalogada
            ),
            (
                "hf-safetensors",
                "archivo SafeTensors con configuración de modelo",
                "chat",
                false,
                true
            ),
            "safetensors con config de un chat conocido"
        );

        let rara = clasificar(&info(json!({
            "pipeline_tag": "tarea-rara",
            "archivos": [archivo("model.safetensors", 10)],
            "config": {"model_type": "x"}
        })))
        .expect("clasifica");
        assert_eq!(
            (
                rara.formato,
                rara.motivo.as_str(),
                rara.tipo,
                rara.catalogada
            ),
            (
                "hf-safetensors",
                "archivo SafeTensors con configuración de modelo; tarea tarea-rara no catalogada; se conserva como «otro» para descargarla y administrarla",
                "otro",
                false
            ),
            "una tarea no catalogada añade su motivo"
        );

        let reordenador = clasificar(&info(json!({
            "pipeline_tag": "text-ranking",
            "archivos": [archivo("model.safetensors", 10)],
            "config": {"model_type": "x"}
        })))
        .expect("clasifica");
        assert_eq!(
            (
                reordenador.tipo,
                reordenador.motivo.as_str(),
                reordenador.catalogada
            ),
            (
                "otro",
                "archivo SafeTensors con configuración de modelo; reordenador (reranker); ningún motor lo planifica",
                true
            ),
            "un reordenador añade su motivo"
        );

        let audio = clasificar(&info(json!({
            "pipeline_tag": "text-to-speech",
            "library_name": "MiAudio",
            "archivos": [archivo("model.safetensors", 10)],
            "config": {"model_type": "x"}
        })))
        .expect("clasifica");
        assert_eq!(
            (audio.tipo, audio.motivo.as_str()),
            (
                "otro",
                "archivo SafeTensors con configuración de modelo; tarea de audio reconocida en MiAudio; solo se planifican modelos para mlx-audio"
            ),
            "el motivo de audio conserva library_name tal cual"
        );

        let audio_sin_biblioteca = clasificar(&info(json!({
            "pipeline_tag": "text-to-speech",
            "archivos": [archivo("model.safetensors", 10)],
            "config": {"model_type": "x"}
        })))
        .expect("clasifica");
        assert_eq!(
            audio_sin_biblioteca.motivo.as_str(),
            "archivo SafeTensors con configuración de modelo; tarea de audio reconocida; solo se planifican modelos para mlx-audio",
            "sin library_name el motivo de audio es el genérico"
        );

        let vector = clasificar(&info(json!({
            "pipeline_tag": "image-text-to-text",
            "tags": ["image-to-svg"],
            "model_card_markdown": "algo",
            "archivos": [archivo("model.safetensors", 10)],
            "config": {"model_type": "x"}
        })))
        .expect("clasifica");
        assert_eq!(
            (vector.tipo, vector.motivo.as_str(), vector.catalogada),
            (
                "otro",
                "archivo SafeTensors con configuración de modelo; convierte imágenes a SVG; Brida todavía no ejecuta este formato",
                true
            ),
            "una tarea vectorial añade su motivo"
        );

        let otro_familia = clasificar(&info(json!({
            "pipeline_tag": "text-to-3d",
            "archivos": [archivo("model.safetensors", 10)],
            "config": {"model_type": "x"}
        })))
        .expect("clasifica");
        assert_eq!(
            otro_familia.motivo.as_str(),
            "archivo SafeTensors con configuración de modelo; tarea text-to-3d reconocida, pero ningún motor la planifica",
            "una tarea reconocida de otra familia añade su motivo"
        );

        let sin_tarea = clasificar(&info(json!({
            "archivos": [archivo("model.safetensors", 10)],
            "config": {"model_type": "x"}
        })))
        .expect("clasifica");
        assert_eq!(
            (sin_tarea.motivo.as_str(), sin_tarea.tipo),
            ("archivo SafeTensors con configuración de modelo", "chat"),
            "sin tarea, hf-safetensors se usa como chat y no añade motivo"
        );
    }

    #[test]
    #[expect(
        clippy::too_many_lines,
        reason = "tabla de formatos de audio, embeddings y empaquetados"
    )]
    fn embeddings_audio_mlx_y_otros_formatos() {
        let embeddings = clasificar(&info(json!({
            "pipeline_tag": "feature-extraction",
            "library_name": "sentence-transformers"
        })))
        .expect("clasifica");
        assert_eq!(
            (
                embeddings.formato,
                embeddings.motivo.as_str(),
                embeddings.tipo,
                embeddings.catalogada
            ),
            (
                "embeddings-mlx",
                "modelo de búsqueda por significado (para egemma)",
                "embeddings",
                true
            ),
            "sentence-transformers da embeddings-mlx"
        );

        let partir_reranker = clasificar(&info(json!({
            "pipeline_tag": "text-ranking",
            "library_name": "sentence-transformers"
        })))
        .expect("clasifica");
        assert_eq!(
            (partir_reranker.formato, partir_reranker.tipo),
            ("desconocido", "otro"),
            "un reranker no se clasifica como embeddings-mlx"
        );
        assert!(
            partir_reranker
                .motivo
                .ends_with("reordenador (reranker); ningún motor lo planifica"),
            "un reranker desconocido añade su motivo: {}",
            partir_reranker.motivo
        );

        let audio = clasificar(&info(json!({
            "pipeline_tag": "text-to-speech",
            "library_name": "MLX-Audio"
        })))
        .expect("clasifica");
        assert_eq!(
            (
                audio.formato,
                audio.motivo.as_str(),
                audio.tipo,
                audio.catalogada
            ),
            (
                "audio-mlx",
                "modelo de voz o música en MLX (para mlx-audio)",
                "audio",
                true
            ),
            "mlx-audio da audio-mlx"
        );

        let mlx_audio_por_etiqueta = clasificar(&info(json!({
            "pipeline_tag": "audio-classification",
            "tags": ["mlx"]
        })))
        .expect("clasifica");
        assert_eq!(
            mlx_audio_por_etiqueta.formato, "audio-mlx",
            "mlx con tarea de audio da audio-mlx"
        );

        let mlx = clasificar(&info(json!({
            "pipeline_tag": "text-generation",
            "config": {"quantization": {"bits": 4}}
        })))
        .expect("clasifica");
        assert_eq!(
            (mlx.formato, mlx.motivo.as_str(), mlx.tipo),
            (
                "mlx",
                "etiqueta mlx o configuración de cuantización MLX",
                "chat"
            ),
            "la cuantización en config da mlx"
        );

        let mtplx = clasificar(&info(json!({
            "pipeline_tag": "text-generation",
            "archivos": [archivo("sub/MTPLX_PACK_MANIFEST.json", 10)]
        })))
        .expect("clasifica");
        assert_eq!(
            (mtplx.formato, mtplx.motivo.as_str()),
            (
                "mtplx",
                "es un paquete MTPLX (manifiesto o biblioteca mtplx)"
            ),
            "el manifiesto MTPLX en subcarpeta da mtplx"
        );

        let qwegn = clasificar(&info(json!({
            "pipeline_tag": "text-generation",
            "archivos": [archivo("sub/model.qwp", 10)]
        })))
        .expect("clasifica");
        assert_eq!(
            (qwegn.formato, qwegn.motivo.as_str()),
            ("qwegn", "contiene model.qwp (formato Qwegn)"),
            "model.qwp en subcarpeta da qwegn"
        );

        let mirai = clasificar(&info(json!({"library_name": "uzu"}))).expect("clasifica");
        assert_eq!(
            (mirai.formato, mirai.motivo.as_str(), mirai.tipo),
            ("mirai", "checkpoint de Mirai (biblioteca uzu)", "chat"),
            "uzu da mirai"
        );

        let mflux = clasificar(&info(json!({
            "pipeline_tag": "text-to-image",
            "library_name": "mflux"
        })))
        .expect("clasifica");
        assert_eq!(
            (
                mflux.formato,
                mflux.motivo.as_str(),
                mflux.tipo,
                mflux.catalogada
            ),
            (
                "imagen-mflux",
                "biblioteca o etiqueta mflux (pesos de MFLUX por componentes)",
                "imagen",
                true
            ),
            "mflux da imagen-mflux"
        );
    }

    #[test]
    fn vision_imagen_archivo_y_catalogada() {
        let vision_config = clasificar(&info(json!({
            "pipeline_tag": "text-generation",
            "config": {"vision_config": null}
        })))
        .expect("clasifica");
        assert!(vision_config.vision, "la clave vision_config da visión");

        let multimodal = clasificar(&info(json!({
            "pipeline_tag": "image-text-to-text",
            "model_card_markdown": "describe imagenes"
        })))
        .expect("clasifica");
        assert!(
            multimodal.vision,
            "image-text-to-text da visión aunque el formato sea desconocido"
        );

        let vector = clasificar(&info(json!({
            "pipeline_tag": "image-text-to-text",
            "tags": ["image-to-svg"]
        })))
        .expect("clasifica");
        assert!(!vector.vision, "una tarea vectorial no cuenta como visión");

        let imagen_texto = clasificar(&info(json!({
            "pipeline_tag": "image-to-text"
        })))
        .expect("clasifica");
        assert!(imagen_texto.vision, "image-to-text da visión");

        let imagen_archivo = clasificar(&info(json!({
            "pipeline_tag": "text-to-image",
            "archivos": [archivo("model.safetensors", 500 * 1024 * 1024)]
        })))
        .expect("clasifica");
        assert_eq!(
            (
                imagen_archivo.formato,
                imagen_archivo.motivo.as_str(),
                imagen_archivo.tipo,
                imagen_archivo.catalogada
            ),
            (
                "imagen-archivo",
                "imagen con un único .safetensors grande y sin configuración de chat",
                "imagen",
                true
            ),
            "un safetensors grande de tarea de imagen sin config da imagen-archivo"
        );

        let justo_debajo = clasificar(&info(json!({
            "pipeline_tag": "text-to-image",
            "archivos": [archivo("model.safetensors", 500 * 1024 * 1024 - 1)]
        })))
        .expect("clasifica");
        assert_eq!(
            (justo_debajo.formato, justo_debajo.tipo),
            ("desconocido", "imagen"),
            "justo por debajo del umbral no es imagen-archivo"
        );

        let con_chat = clasificar(&info(json!({
            "pipeline_tag": "text-to-image",
            "archivos": [archivo("model.safetensors", 500 * 1024 * 1024)],
            "config": {"architectures": ["XForCausalLM"]}
        })))
        .expect("clasifica");
        assert_eq!(
            (con_chat.formato, con_chat.tipo),
            ("hf-safetensors", "imagen"),
            "una arquitectura de chat evita imagen-archivo"
        );

        let imagen_diffusers = clasificar(&info(json!({
            "pipeline_tag": "text-to-image",
            "archivos": [archivo("model_index.json", 10)]
        })))
        .expect("clasifica");
        assert_eq!(
            (imagen_diffusers.formato, imagen_diffusers.tipo),
            ("imagen-diffusers", "imagen"),
            "model_index.json da formato imagen-diffusers"
        );
    }

    #[test]
    fn kokoro_gguf_conserva_la_clasificacion_de_main() {
        let resultado = clasificar(&info(json!({
            "repo": "hexgrad/Kokoro-82M",
            "archivos": [archivo("modelo-q4_k_m.gguf", 1)],
            "tags": ["mlx"],
            "pipeline_tag": "text-to-speech",
            "library_name": "mlx",
            "config": {"model_type": "kokoro"},
        })))
        .unwrap_or_else(|_| panic!("la clasificación debe completarse"));
        assert_eq!((resultado.formato, resultado.tipo), ("gguf", "otro"));
        assert_eq!(resultado.motivo, "contiene archivos .gguf");
    }

    #[test]
    fn etiqueta_phonon_prioriza_audio_mlx_sin_model_type() {
        let resultado = clasificar(&info(json!({
            "repo": "gradium/phonon-etiqueta",
            "archivos": [archivo("modelo-q4_k_m.gguf", 1)],
            "tags": ["phonon"],
            "pipeline_tag": "text-to-speech",
            "library_name": "mlx",
            "config": {},
        })))
        .unwrap_or_else(|_| panic!("la clasificación debe completarse"));
        assert_eq!((resultado.formato, resultado.tipo), ("audio-mlx", "audio"));
    }
}
