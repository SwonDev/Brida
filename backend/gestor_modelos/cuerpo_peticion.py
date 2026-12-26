"""Lo que el gestor deja llegar a un motor dentro de una petición.

Un motor acepta en la petición más de lo que hace falta para responder: varios cargan otro modelo o unos adaptadores si la
petición los nombra, y algunos escriben donde se les diga o abren la dirección o el archivo de una imagen. Por eso pasan los
campos y las rutas de estas listas, que son los que usan los programas, y de lo demás nada. Un campo que falte aquí solo hace
que el motor no lo tenga en cuenta.

Su gemelo en Rust es `servidor/cuerpo.rs`; una prueba compara las listas.
"""
from __future__ import annotations

import json
import re

from . import idioma

# OpenAI (chat, texto, responses, embeddings, voz e imagen), Anthropic y lo que añaden los motores para muestrear, razonar y
# usar su caché. Fuera, a propósito: `draft_model`, `adapters`, `adapter_path`, `lora`, `chat_template`, `output_path`…
CAMPOS = frozenset("""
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
""".split())

# Los campos de un formulario: transcribir una grabación o editar una imagen.
CAMPOS_FORMULARIO = frozenset("""
file model language prompt response_format temperature seed stream max_tokens timestamp_granularities
include chunking_strategy known_speaker_names known_speaker_references hotwords vad_filter
verbose chunk_duration frame_threshold context prefill_step_size text word_timestamps task translate
image mask n size quality background output_format output_compression input_fidelity moderation partial_images user
width height steps num_inference_steps guidance guidance_scale negative_prompt strength
""".split())

# Las rutas de `/v1/` que se reenvían al motor de un modelo sin modalidad. Cargar, soltar o borrar modelos, configurar
# proveedores o vaciar cachés no entra: eso lo hace Brida.
RUTAS = {
    "POST": frozenset("""
/v1/completions /v1/embeddings /v1/rerank /v1/reranking /v1/responses /v1/responses/compact /v1/responses/input_tokens
/v1/messages /v1/messages/count_tokens /v1/chat/completions/input_tokens /v1/tokenize /v1/detokenize /v1/moderations
/v1/score /v1/decisions /v1/systemone /v1/audio/speech /v1/audio/transcriptions /v1/audio/translations
/v1/images/generations /v1/images/edits /v1/images/variations /v1/video/generations
""".split()),
    "GET": frozenset(("/v1/audio", "/v1/audio/voices")),
}

# Dónde puede ir una imagen, un vídeo o un sonido, y con qué nombre lleva su dirección.
_MEDIOS = ("image_url", "input_image", "image", "images", "mask", "video_url", "input_video", "video", "videos", "audio_url",
           "input_audio", "audio", "file_url", "file", "input_file")
_DIRECCIONES = ("url", "uri", "path", "file_path", "file_url", "image_url", "video_url", "audio_url", "image", "video",
                "audio", "file")
_CON_PARTES = ("messages", "input", "inputs", "items", "documents", "query", "system", "prompt", "content", "output")
_TIPOS = ("image", "video", "audio", "document", "file")
_BASE64 = re.compile(r"[A-Za-z0-9+/\s]*+=*+\s*")


def ruta_admitida(metodo: str, ruta: str) -> bool:
    return ruta.split("#", 1)[0].split("?", 1)[0].rstrip("/") in RUTAS.get(metodo, ())


def quitar_ajenos(peticion: dict) -> list[str]:
    """Quita de la petición los campos que no están en la lista y devuelve sus nombres."""
    sobran = [clave for clave in peticion if clave not in CAMPOS]
    for clave in sobran:
        del peticion[clave]
    return sobran


def _contenido_dentro(datos) -> bool:
    """¿Es `data` el propio contenido del medio, en base64? Hay motores que, si no lo es, lo toman por una ruta o una
    dirección. Una ruta de macOS no llega a 1024 letras, y sin punto ni guion también parece base64."""
    if datos is None:
        return True
    if not isinstance(datos, str):
        return False
    return datos[:5].lower() == "data:" or (_BASE64.fullmatch(datos) is not None
                                            and not (datos[:1] == "/" and len(datos) < 1024))


def _direcciones_dentro(valor, *, de_texto: bool = False) -> bool:
    """¿Van todos los medios que nombra `valor` dentro de la petición, como `data:`? Con `de_texto`, su `data` es texto."""
    if isinstance(valor, str):
        return not valor or valor[:5].lower() == "data:"
    if isinstance(valor, list):
        return all(map(_direcciones_dentro, valor))
    if isinstance(valor, dict):
        return all(_direcciones_dentro(valor.get(clave)) for clave in _DIRECCIONES) and \
            (de_texto or _contenido_dentro(valor.get("data")))
    return True


def _medios_dentro(valor, *, de_un_mensaje: bool = False) -> bool:
    """¿Van dentro los medios de unos mensajes, o los de las partes de uno?"""
    if isinstance(valor, list):
        return all(_medios_dentro(uno, de_un_mensaje=de_un_mensaje) for uno in valor)
    if not isinstance(valor, dict):
        return True
    tipo = valor["type"] if isinstance(valor.get("type"), str) else ""
    # Un medio también puede llevar la dirección en la propia parte o en `source`, como los de Anthropic.
    if any(medio in tipo for medio in _TIPOS) and not _direcciones_dentro({k: valor.get(k) for k in ("url", "path", "data")}):
        return False
    if isinstance(origen := valor.get("source"), dict):
        # Un documento de Anthropic puede llevar en `data` su texto, sin más.
        if not _direcciones_dentro(origen, de_texto=tipo == "document" and origen.get("type") == "text"):
            return False
    if not all(_direcciones_dentro(valor.get(clave)) for clave in _MEDIOS):
        return False
    # Lo que el modelo le pasó a una herramienta es texto suyo, aunque hable de imágenes: el motor no lo abre.
    ajena = "input" if de_un_mensaje and tipo == "tool_use" else None
    return all(_medios_dentro(valor.get(clave), de_un_mensaje=clave == "content") for clave in _CON_PARTES if clave != ajena)


def motivo_medios(peticion: dict) -> str | None:
    """Por qué no se admite una imagen, un vídeo o un sonido: solo valen dentro de la petición, como `data:`."""
    return None if _medios_dentro(peticion) else idioma.texto("medio_fuera")


def revisar_json(crudo: bytes) -> tuple[bytes, list[str], str | None]:
    """El cuerpo JSON de una petición que no es de chat: (lo que se envía, campos quitados, motivo de rechazo). Sin nada que
    quitar, los bytes son los mismos."""
    try:
        peticion = json.loads(crudo)
    except ValueError:
        return crudo, [], None
    if not isinstance(peticion, dict):
        return crudo, [], None
    if motivo := motivo_medios(peticion):
        return crudo, [], motivo
    sobran = quitar_ajenos(peticion)
    return (volcar(peticion) if sobran else crudo), sobran, None


def motivo_formulario(nombres: list[str] | None) -> str | None:
    """Por qué no se admite un formulario: rehacerlo sin un campo es más frágil que decir cuál sobra. Uno que no se puede
    leer con seguridad (`None`) tampoco pasa: el motor podría encontrar en él otros campos."""
    if nombres is None:
        return idioma.texto("formulario_ilegible")
    sobra = next((n for n in nombres if n.removesuffix("[]") not in CAMPOS_FORMULARIO), None)
    return None if sobra is None else idioma.texto("campo_no_admitido", campo=sobra[:60])


def volcar(peticion: dict) -> bytes:
    return json.dumps(peticion, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
