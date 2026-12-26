//! Lo que el gestor deja llegar a un motor dentro de una petición. Es el gemelo de
//! `gestor_modelos/cuerpo_peticion.py`, que explica las listas; una prueba las compara.

use std::collections::{BTreeSet, HashSet};
use std::sync::{LazyLock, Mutex};

use brida_nucleo::{idioma, json_py};
use serde_json::{Map, Value};

use super::gestor::{Fallo, Gestor};
use super::proxy;

/// Una lista de palabras del original, tal cual.
type Lista = LazyLock<HashSet<&'static str>>;

const TEXTO_CAMPOS: &str = "
model messages prompt suffix input inputs instructions system stream stream_options
n best_of echo max_tokens max_completion_tokens max_output_tokens n_predict min_tokens stop stop_sequences stop_token_ids
temperature top_p top_k min_p typical_p typical top_a top_n_sigma p_less tfs_z dynatemp_range dynatemp_exponent
presence_penalty frequency_penalty repetition_penalty repeat_penalty repeat_last_n repetition_context_size
presence_context_size frequency_context_size no_repeat_ngram_size ngram_window xtc_probability xtc_threshold
dry_multiplier dry_base dry_allowed_length dry_penalty_last_n dry_sequence_breakers mirostat mirostat_tau mirostat_eta
adaptive_target adaptive_decay samplers seed logit_bias logprobs top_logprobs n_probs post_sampling_probs ignore_eos
skip_special_tokens
tools tool_choice parallel_tool_calls max_tool_calls tool_parser parse_tool_calls functions function_call
response_format text grammar grammar_lazy json_schema structured_outputs
guided_json guided_grammar guided_regex guided_choice guided_decoding_backend
reasoning reasoning_effort reasoning_format reasoning_budget include_reasoning separate_reasoning thinking thinking_budget
thinking_budget_tokens thinking_token_budget preserve_thinking
thinking_start_token thinking_end_token enable_thinking chat_template_kwargs role_mapping output_config
verbosity modalities audio prediction web_search_options
user metadata store service_tier safety_identifier prompt_cache_key prompt_cache_retention cache_control
previous_response_id conversation include truncation truncate background context_management transient_context tool_result_context
cache_prompt cache_salt session_id id_slot n_keep n_discard n_indent n_cache_reuse t_max_predict_ms priority
return_progress return_tokens timings_per_token response_fields num_draft_tokens
specprefill specprefill_keep_pct specprefill_threshold
max_denoising_steps block_length num_to_transfer max_transfer_per_step editing_threshold max_post_steps stability_steps
diffusion_full_canvas diffusion_min_canvas_length diffusion_max_canvas_length diffusion_sampler threshold min_threshold
min_pixels max_pixels resize_shape
encoding_format dimensions max_length items query documents texts top_n return_documents max_chunks_per_doc return_text
instruction task state questions images videos
content tokens add_special add_special_tokens with_pieces return_token_strs add_generation_prompt continue_final_message
input_prefix input_suffix input_extra
voice speed instruct language lang_code gender pitch ref_audio ref_text consentimiento_confirmado cfg_scale stream_format
streaming_interval verbose
image mask size quality style background_removal width height steps num_inference_steps guidance guidance_scale
negative_prompt output_format output_compression output_resolution moderation partial_images input_fidelity sampler
sampling_method scheduler strength batch_size clip_skip upsample_prompt auto_json_caption boxes
";
const TEXTO_FORMULARIO: &str = "
file model language prompt response_format temperature seed stream max_tokens timestamp_granularities
include chunking_strategy known_speaker_names known_speaker_references hotwords vad_filter
verbose chunk_duration frame_threshold context prefill_step_size text word_timestamps task translate
image mask n size quality background output_format output_compression input_fidelity moderation partial_images user
width height steps num_inference_steps guidance guidance_scale negative_prompt strength
";
const TEXTO_RUTAS: &str = "
/v1/completions /v1/embeddings /v1/rerank /v1/reranking /v1/responses /v1/responses/compact /v1/responses/input_tokens
/v1/messages /v1/messages/count_tokens /v1/chat/completions/input_tokens /v1/tokenize /v1/detokenize /v1/moderations
/v1/score /v1/decisions /v1/systemone /v1/audio/speech /v1/audio/transcriptions /v1/audio/translations
/v1/images/generations /v1/images/edits /v1/images/variations /v1/video/generations
";
static CAMPOS: Lista = LazyLock::new(|| TEXTO_CAMPOS.split_whitespace().collect());
static CAMPOS_FORMULARIO: Lista = LazyLock::new(|| TEXTO_FORMULARIO.split_whitespace().collect());
static RUTAS_POST: Lista = LazyLock::new(|| TEXTO_RUTAS.split_whitespace().collect());
const RUTAS_GET: [&str; 2] = ["/v1/audio", "/v1/audio/voices"];

const MEDIOS: [&str; 15] = [
    "image_url",
    "input_image",
    "image",
    "images",
    "mask",
    "video_url",
    "input_video",
    "video",
    "videos",
    "audio_url",
    "input_audio",
    "audio",
    "file_url",
    "file",
    "input_file",
];
const DIRECCIONES: [&str; 12] = [
    "url",
    "uri",
    "path",
    "file_path",
    "file_url",
    "image_url",
    "video_url",
    "audio_url",
    "image",
    "video",
    "audio",
    "file",
];
const CON_PARTES: [&str; 10] = [
    "messages",
    "input",
    "inputs",
    "items",
    "documents",
    "query",
    "system",
    "prompt",
    "content",
    "output",
];
const TIPOS: [&str; 5] = ["image", "video", "audio", "document", "file"];

/// `ruta_admitida(metodo, ruta)`: si la ruta se reenvía al motor de un modelo sin modalidad.
pub(super) fn ruta_admitida(metodo: &str, ruta: &str) -> bool {
    let ruta = ruta.split('#').next().unwrap_or_default();
    let ruta = ruta.split('?').next().unwrap_or_default();
    let ruta = ruta.trim_end_matches('/');
    match metodo {
        "POST" => RUTAS_POST.contains(ruta),
        "GET" => RUTAS_GET.contains(&ruta),
        _ => false,
    }
}

/// `quitar_ajenos(peticion)`: quita los campos que no están en la lista y devuelve sus nombres.
fn quitar_ajenos(peticion: &mut Map<String, Value>) -> Vec<String> {
    let mut sobran = Vec::new();
    peticion.retain(|clave, _| {
        let admitido = CAMPOS.contains(clave.as_str());
        if !admitido {
            sobran.push(clave.clone());
        }
        admitido
    });
    sobran
}

fn es_data(texto: &str) -> bool {
    texto
        .get(..5)
        .is_some_and(|inicio| inicio.eq_ignore_ascii_case("data:"))
}

/// `_contenido_dentro(datos)`: si `data` es el propio contenido, en base64, y no una ruta.
fn contenido_dentro(datos: Option<&Value>) -> bool {
    let texto = match datos {
        None | Some(Value::Null) => return true,
        Some(Value::String(texto)) => texto,
        Some(_) => return false,
    };
    // `str.isspace` de Python: lo que `\s` admite.
    let cuerpo = texto
        .trim_end_matches(char::is_whitespace)
        .trim_end_matches('=');
    let base64 = cuerpo
        .chars()
        .all(|c| c.is_ascii_alphanumeric() || c == '+' || c == '/' || c.is_whitespace());
    es_data(texto) || (base64 && !(texto.starts_with('/') && texto.len() < 1024))
}

/// `_direcciones_dentro(valor)`: si todos los textos que dicen dónde está un medio son `data:`.
fn direcciones_dentro(valor: Option<&Value>) -> bool {
    match valor {
        Some(Value::String(texto)) => texto.is_empty() || es_data(texto),
        Some(Value::Array(lista)) => lista.iter().all(|uno| direcciones_dentro(Some(uno))),
        Some(Value::Object(objeto)) => {
            campos_dentro(objeto) && contenido_dentro(objeto.get("data"))
        }
        _ => true,
    }
}

fn campos_dentro(objeto: &Map<String, Value>) -> bool {
    DIRECCIONES
        .iter()
        .all(|clave| direcciones_dentro(objeto.get(*clave)))
}

/// `source`, como los de Anthropic: el de un documento puede llevar en `data` su texto, sin más.
fn origen_dentro(tipo: &str, origen: Option<&Value>) -> bool {
    match origen {
        Some(Value::Object(origen)) => {
            let de_texto =
                tipo == "document" && origen.get("type").and_then(Value::as_str) == Some("text");
            campos_dentro(origen) && (de_texto || contenido_dentro(origen.get("data")))
        }
        _ => true,
    }
}

/// De dónde sale lo que se revisa: solo las partes de un mensaje pueden llevar lo que el modelo le pasó
/// a una herramienta.
#[derive(Clone, Copy, PartialEq, Eq)]
enum Parte {
    DeUnMensaje,
    Suelta,
}

/// `_medios_dentro(valor)`: si los medios de unos mensajes, o de las partes de uno, van todos dentro.
fn medios_dentro(valor: &Value, parte: Parte) -> bool {
    match valor {
        Value::Array(lista) => lista.iter().all(|uno| medios_dentro(uno, parte)),
        Value::Object(objeto) => partes_dentro(objeto, parte),
        _ => true,
    }
}

fn partes_dentro(objeto: &Map<String, Value>, parte: Parte) -> bool {
    let tipo = objeto
        .get("type")
        .and_then(Value::as_str)
        .unwrap_or_default();
    let en_la_parte = !TIPOS.iter().any(|medio| tipo.contains(medio))
        || (["url", "path"]
            .iter()
            .all(|clave| direcciones_dentro(objeto.get(*clave)))
            && contenido_dentro(objeto.get("data")));
    // Lo que el modelo le pasó a una herramienta es texto suyo, aunque hable de imágenes.
    let ajena = (parte == Parte::DeUnMensaje && tipo == "tool_use").then_some("input");
    en_la_parte
        && origen_dentro(tipo, objeto.get("source"))
        && MEDIOS
            .iter()
            .all(|clave| direcciones_dentro(objeto.get(*clave)))
        && CON_PARTES
            .iter()
            .filter(|clave| Some(**clave) != ajena)
            .filter_map(|clave| Some((clave, objeto.get(*clave)?)))
            .all(|(clave, valor)| {
                let parte = if *clave == "content" {
                    Parte::DeUnMensaje
                } else {
                    Parte::Suelta
                };
                medios_dentro(valor, parte)
            })
}

/// El motivo de un rechazo, en el idioma de la app.
pub(super) fn motivo(gestor: &Gestor, clave: &str, valores: &[(&str, &str)]) -> String {
    idioma::texto(clave, idioma::resolver(gestor.rutas().entorno()), valores)
}

/// Por qué no se admite un formulario: el primer campo que no está en la lista.
pub(super) fn motivo_formulario(gestor: &Gestor, nombres: &[String]) -> Option<String> {
    let sobra = nombres.iter().find(|nombre| {
        let nombre = nombre.strip_suffix("[]").unwrap_or(nombre);
        !CAMPOS_FORMULARIO.contains(nombre)
    })?;
    let sobra: String = sobra.chars().take(60).collect();
    Some(motivo(gestor, "campo_no_admitido", &[("campo", &sobra)]))
}

/// Revisa una petición ya leída: quita lo que no va al motor y, con `nombre`, deja ese en `model`. `Ok(Err(motivo))` es un rechazo y `Ok(Ok(true))`, que hay que volver a escribirla.
pub(super) fn revisar(
    gestor: &Gestor,
    ident: &str,
    peticion: &mut Map<String, Value>,
    nombre: Option<&str>,
) -> Result<bool, String> {
    if !partes_dentro(peticion, Parte::Suelta) {
        return Err(motivo(gestor, "medio_fuera", &[]));
    }
    let sobran = quitar_ajenos(peticion);
    anotar_ajenos(gestor, ident, &sobran);
    let nombre = nombre.filter(|n| peticion.get("model").and_then(Value::as_str) != Some(*n));
    if let Some(nombre) = nombre {
        peticion.insert("model".into(), nombre.into());
    }
    Ok(!sobran.is_empty() || nombre.is_some())
}

/// `revisar_json(crudo)`: el cuerpo de una petición que no es de chat, sin tocar sus bytes si no hay
/// nada que quitar.
pub(super) fn revisar_json(
    gestor: &Gestor,
    ident: &str,
    crudo: Vec<u8>,
) -> Result<Result<Vec<u8>, String>, Fallo> {
    let Some(Value::Object(mut peticion)) = proxy::json_de(&crudo)? else {
        return Ok(Ok(crudo));
    };
    Ok(match revisar(gestor, ident, &mut peticion, None) {
        Ok(true) => Ok(volcar(peticion)?),
        Ok(false) => Ok(crudo),
        Err(motivo) => Err(motivo),
    })
}

/// `volcar(peticion)`: compacto y sin `ensure_ascii`.
pub(super) fn volcar(peticion: Map<String, Value>) -> Result<Vec<u8>, Fallo> {
    let peticion = Value::Object(peticion);
    if !json_py::fiel(&peticion) {
        return Err(Fallo::NoPortado("un JSON que solo Python vuelca"));
    }
    Ok(json_py::volcar_compacto(&peticion).into_bytes())
}

/// `anotar_ajenos(ident, campos)`: deja en el registro, una vez por campo, lo que un programa manda y
/// no se pasa al motor.
fn anotar_ajenos(gestor: &Gestor, ident: &str, campos: &[String]) {
    static AVISADOS: Mutex<BTreeSet<String>> = Mutex::new(BTreeSet::new());
    let mut avisados = AVISADOS
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner);
    let nuevos: Vec<String> = campos
        .iter()
        .take(20)
        .map(|c| crate::py::repr(&c.chars().take(60).collect::<String>()))
        .filter(|c| !avisados.contains(c))
        .collect();
    if nuevos.is_empty() || avisados.len() >= 200 {
        return;
    }
    let lista = nuevos.join(", ");
    avisados.extend(nuevos);
    drop(avisados);
    gestor.log(&format!(
        "{ident}: campos de la petición que no se pasan al motor: {lista}"
    ));
}

#[cfg(test)]
mod pruebas {
    use std::collections::BTreeSet;

    use serde_json::{Value, json};

    use super::{
        CON_PARTES, DIRECCIONES, MEDIOS, Parte, RUTAS_GET, TEXTO_CAMPOS, TEXTO_FORMULARIO,
        TEXTO_RUTAS, TIPOS, partes_dentro, quitar_ajenos, ruta_admitida,
    };

    const ORIGINAL: &str = include_str!(concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../../gestor_modelos/cuerpo_peticion.py"
    ));

    /// Las palabras de una tupla del original.
    fn tupla(desde: &str) -> BTreeSet<&'static str> {
        let resto = &ORIGINAL[ORIGINAL.find(desde).expect("la lista") + desde.len()..];
        resto[..resto.find(')').expect("su final")]
            .split(|c: char| c.is_whitespace() || c == ',')
            .map(|p| p.trim_matches('"'))
            .filter(|p| !p.is_empty())
            .collect()
    }

    #[test]
    fn las_listas_son_las_del_original() {
        for (desde, texto) in [
            ("\nCAMPOS = ", TEXTO_CAMPOS),
            ("\nCAMPOS_FORMULARIO = ", TEXTO_FORMULARIO),
            ("    \"POST\": ", TEXTO_RUTAS),
        ] {
            let entero = format!("{desde}frozenset(\"\"\"{texto}\"\"\"");
            assert!(ORIGINAL.contains(&entero), "{desde}");
        }
        for (desde, lista) in [
            ("\"GET\": frozenset((", RUTAS_GET.as_slice()),
            ("\n_MEDIOS = (", &MEDIOS),
            ("\n_DIRECCIONES = (", &DIRECCIONES),
            ("\n_CON_PARTES = (", &CON_PARTES),
            ("\n_TIPOS = (", &TIPOS),
        ] {
            assert_eq!(BTreeSet::from_iter(lista.iter().copied()), tupla(desde));
        }
    }

    #[test]
    fn lo_que_carga_algo_no_llega_al_motor() {
        let mut peticion = json!({"draft_model": "otro/modelo", "model": "m", "adapters": "/x",
            "messages": [], "top_k": 3, "adapter_path": "/x", "chat_template": "{{ x }}"});
        let peticion = peticion.as_object_mut().unwrap();
        let sobran = quitar_ajenos(peticion);
        assert_eq!(
            sobran,
            ["draft_model", "adapters", "adapter_path", "chat_template"]
        );
        let quedan: Vec<&str> = peticion.keys().map(String::as_str).collect();
        assert_eq!(quedan, ["model", "messages", "top_k"]);
    }

    /// Los mismos casos que `test_cuerpo_peticion.py`.
    #[test]
    fn los_medios_solo_valen_dentro_de_la_peticion() {
        let casos: Value = serde_json::from_str(include_str!(concat!(
            env!("CARGO_MANIFEST_DIR"),
            "/../../gestor_modelos/pruebas/datos_medios_peticion.json"
        )))
        .unwrap();
        for (admitida, peticiones) in casos.as_object().unwrap() {
            for peticion in peticiones.as_array().unwrap() {
                assert_eq!(
                    partes_dentro(peticion.as_object().unwrap(), Parte::Suelta),
                    admitida == "admitidas",
                    "{peticion}"
                );
            }
        }
    }

    #[test]
    fn solo_se_reenvian_las_rutas_de_la_lista() {
        assert!(ruta_admitida("POST", "/v1/messages?beta=true"));
        assert!(ruta_admitida("POST", "/v1/embeddings/"));
        for (metodo, ruta) in [
            ("POST", "/v1/models?model_name=otro/modelo"),
            ("POST", "/v1/load-model"),
            ("GET", "/v1/load-model"),
            ("GET", "/v1/completions"),
        ] {
            assert!(!ruta_admitida(metodo, ruta), "{metodo} {ruta}");
        }
    }
}
