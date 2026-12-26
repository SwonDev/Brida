//! La familia de un peso (`generar._familia` y `_familia_por_cabecera`), su cabecera de
//! `.safetensors`, la cuantización que dice su nombre y la raíz de un componente.
//!
//! Las expresiones del original con anticipación (`(?=…)`, `(?!…)`, `(?<!…)`) se escriben aquí
//! consumiendo esos caracteres: solo se usa si casan y qué capturan, y eso no cambia. Todas
//! trabajan sobre ASCII imprimible ([`super::ascii`]), donde `NFKC` es la identidad, `casefold` es
//! `lower` y el `\s` de Python es el de `regex`.

use std::io::Read as _;
use std::sync::OnceLock;

use brida_nucleo::json_py;
use regex::Regex;
use serde_json::{Map, Value};

use super::{Corte, Paso, ascii};
use crate::py;

/// El tope de la cabecera de un `.safetensors` que el original lee.
const MAX_CABECERA: u64 = 64 * 1024 * 1024;

/// Una expresión compilada una vez; si no compilara, deriva.
fn patron(celda: &'static OnceLock<Option<Regex>>, fuente: &str) -> Paso<&'static Regex> {
    celda
        .get_or_init(|| Regex::new(fuente).ok())
        .as_ref()
        .ok_or(Corte::Derivar)
}

macro_rules! patrones {
    ($($nombre:ident = $fuente:expr;)*) => {
        $(
            fn $nombre() -> Paso<&'static Regex> {
                static CELDA: OnceLock<Option<Regex>> = OnceLock::new();
                patron(&CELDA, $fuente)
            }
        )*
    };
}

patrones! {
    re_h3 = r"minimax[\s_-]*h3|(?:^|[^a-z0-9])h3(?:[^a-z0-9]|$)";
    re_h3_imagen = r"minimax[\s_-]*h3[\s_-]*image|p[\s_-]*h3[\s_-]*image";
    re_qwen21 = r"(?:qwen|p[\s_-]*q)[\s_-]*(?:image[\s_-]*)?2[._]1(?:[^0-9]|$)";
    re_qwen = r"qwen[\s_-]*image";
    re_zimage = r"z[\s_-]?image";
    re_krea2 = r"krea[\s_-]?2";
    re_flux3 = r"flux[\s._-]?3(?:[^0-9a-z]|$)";
    re_flux2 = r"flux[\s._-]?2|klein";
    re_ming = r"(?:^|[^a-z0-9])ming[\s_-]?image";
    re_ideogram46 = r"ideogram[\s_-]*4[._]6(?:[^0-9]|$)";
    re_wan22_14b = r"(?i)wan[\s_-]*(?:video[\s_-]*)?2[._]?2[\s_-]*(t2v|i2v)[\s_-].*?(high|low)(?:[\s_-]*noise)?(?:$|[^a-z0-9])";
    re_wan22_5b = r"wan[\s_-]*(?:video[\s_-]*)?2[._]?2[\s_-]*ti2v[\s_-]*5b";
    re_yue2 = r"yue2|sheetsage2";
    re_ace15 = r"ace[\s_-]?step[\s_-]?v?1[._]?5|ace_1\.5";
    re_idol = r"^idol_";
    re_separadores_sfx = r"[\s_-]+";
    re_alto_bajo = r"(?:^|[^a-z])(high|low)(?:[^a-z]|$|noise)";
    re_sdxl = r"(?:^|[^a-z])(?:sdxl|xl)(?:[^a-z]|$)";
    re_sd15 = r"sd[-_ ]?1[._-]?5|v1[-_]5";
    re_flux2_repo = r"(?i)flux[._-]?2|klein";
    re_tensor_bloques = r"^blocks\.\d+\.";
    re_tensor_vae = r"(?i)^(?:first_stage_model|cond_stage_model|conditioner|vae)\.";
    re_tensor_lora = r"(?i)lora_(?:a|b|up|down)|\.lora\.|lora_unet|lora_te";
    re_cuant = r"(?i)(int8_convrot|mxfp4|mxfp8|nvfp4|fp8_e4m3fn|fp8_e5m2|fp8|bf16|fp16|fp32|int8|int4|q[2-8]_k(?:_[sml])?|q[2-8]_[01]|iq[1-4]_[a-z]+|q[2-8]|[2-8]bit|[2-8]-bit)";
    re_cuant_nombre = r"[_-](?:int8|int4|fp8|fp16|bf16|fp32|nvfp4|mxfp8|w4a8|w6a8|e4m3fn|e5m2|scaled|awq|gptq|convrot|mixed|q[2-8](?:_[a-z0-9]+)?)(?:[_.-]|$)";
    re_extension = r"\.(?:safetensors|sft|gguf)$";
}

/// `generar._normal`: `NFKC` y `casefold`, que en ASCII imprimible son `lower`.
fn normal(texto: &str) -> Paso<String> {
    Ok(ascii(texto)?.to_ascii_lowercase())
}

/// La familia de un peso de `ComfyUI` y de dónde sale (`recursos()` y `_recursos_cache_video`): por
/// la base de Civitai, por el nombre y, si ninguno la dice, por la cabecera del archivo.
pub(super) fn de_peso(
    base: &Value,
    nombre: &str,
    ruta: &str,
) -> Paso<(Option<String>, Option<&'static str>)> {
    let con_base = json_py::verdadero(Some(base));
    let texto_base = if con_base {
        py::texto_de(Some(base))
    } else {
        String::new()
    };
    match familia(&texto_base, nombre)? {
        Some(f) => Ok((
            Some(f),
            Some(if con_base { "base_civitai" } else { "nombre" }),
        )),
        None => match por_cabecera(ruta)? {
            Some(f) => Ok((Some(f.to_owned()), Some("cabecera"))),
            None => Ok((None, con_base.then_some("base_civitai"))),
        },
    }
}

/// `generar._familia(base, nombre)`: por la base de Civitai si la hay y es conocida; si no, por
/// el nombre. Una base conocida manda sobre un «h3» casual en el nombre.
fn familia(base: &str, nombre: &str) -> Paso<Option<String>> {
    let b = normal(base)?;
    let n = normal(nombre)?;
    let f = |s: &str| Ok(Some(s.to_owned()));
    if re_h3_imagen()?.is_match(&b) {
        return f("h3_imagen");
    }
    if re_h3()?.is_match(&b) {
        return f("h3");
    }
    let n_sfx = re_separadores_sfx()?.replace_all(&n, " ");
    if n_sfx.contains("stable audio 3 small sfx") || n_sfx.contains("stable audio 3 sfx") {
        return f("stable_audio_3_sfx");
    }
    if re_yue2()?.is_match(&b) || re_yue2()?.is_match(&n) {
        return f("yue2");
    }
    if re_ace15()?.is_match(&b) || re_ace15()?.is_match(&n) {
        return f("ace_step15");
    }
    // El codificador y su LoRA de redacción llevan «ideogram_4.6» en el nombre, pero son piezas.
    if re_ideogram46()?.is_match(if b.is_empty() { &n } else { &b }) {
        return Ok((!n.contains("qwen3vl")).then(|| "ideogram46".to_owned()));
    }
    if !b.is_empty() {
        return por_base(&b, &n);
    }
    if re_h3_imagen()?.is_match(&n) {
        return f("h3_imagen");
    }
    if re_h3()?.is_match(&n) {
        return f("h3");
    }
    if re_qwen21()?.is_match(&n) {
        return f("qwen_image21");
    }
    if re_qwen()?.is_match(&n) {
        return f("qwen_image");
    }
    if re_zimage()?.is_match(&n) {
        return f("zimage");
    }
    if re_wan22_5b()?.is_match(&n) {
        return f("wan22_5b");
    }
    if let Some(wan) = wan14b(&n)? {
        return Ok(Some(wan));
    }
    // El decodificador es una pieza, no el modelo.
    if re_idol()?.is_match(&n) && !n.starts_with("idol_decoder") {
        return f("idol");
    }
    let por_nombre = [
        (re_krea2()?, "krea2"),
        (re_flux3()?, "flux3"),
        (re_ming()?, "ming"),
        (re_flux2()?, "flux2"),
    ];
    if let Some((_, familia)) = por_nombre.iter().find(|(re, _)| re.is_match(&n)) {
        return f(familia);
    }
    if n.contains("flux") {
        return f("flux");
    }
    if re_sdxl()?.is_match(&n) {
        return f("sdxl");
    }
    if re_sd15()?.is_match(&n) {
        return f("sd15");
    }
    Ok(None)
}

/// La rama de `_familia` con una base de Civitai que no es `MiniMax` H3 ni
/// música.
fn por_base(b: &str, n: &str) -> Paso<Option<String>> {
    let familia = match b {
        "qwen 2.1" => "qwen_image21",
        "qwen" => "qwen_image",
        "zimageturbo" | "zimagebase" => "zimage",
        "wan video 2.2 ti2v-5b" => "wan22_5b",
        "wan video 2.2 t2v-a14b" | "wan video 2.2 i2v-a14b" => {
            // El modo por la base; alto o bajo, por el nombre. Sin «high» ni «low», de A14B sin
            // saber de cuál (una LoRA así vale para los dos).
            let modo = if b.contains("t2v") { "t2v" } else { "i2v" };
            let Some(grupos) = re_alto_bajo()?.captures(n) else {
                return Ok(Some(format!("wan22_{modo}")));
            };
            let alto = grupos.get(1).is_some_and(|g| g.as_str() == "high");
            return Ok(Some(format!(
                "wan22_{modo}_{}",
                if alto { "alto" } else { "bajo" }
            )));
        }
        _ if b.starts_with("krea 2") => "krea2",
        "flux.3" | "flux.3 klein" | "flux.3 klein-base" => "flux3",
        _ if b.contains("flux.3") || b.contains("flux 3") => return Ok(None),
        _ if b.contains("flux.2") || b.contains("flux 2") || b.contains("klein") => "flux2",
        _ if b.contains("flux") => "flux",
        _ if ["sdxl", "pony", "illustrious", "noobai", "playground v2"]
            .iter()
            .any(|x| b.contains(x)) =>
        {
            "sdxl"
        }
        _ if b.starts_with("sd 1.") || b.starts_with("sd1.") => "sd15",
        _ => return Ok(re_h3()?.is_match(n).then(|| "h3".to_owned())),
    };
    Ok(Some(familia.to_owned()))
}

/// `generar._familia_wan14b`: Wan 2.2 A14B lleva dos modelos (ruido alto y bajo) por modo.
fn wan14b(n: &str) -> Paso<Option<String>> {
    Ok(re_wan22_14b()?.captures(n).map(|g| {
        let modo = g.get(1).map_or("", |m| m.as_str()).to_ascii_lowercase();
        let alto = g
            .get(2)
            .is_some_and(|m| m.as_str().eq_ignore_ascii_case("high"));
        format!("wan22_{modo}_{}", if alto { "alto" } else { "bajo" })
    }))
}

/// La familia de un repo Flux de la caché para `MFLUX`.
pub(super) fn de_repo_flux(repo: &str) -> Paso<&'static str> {
    Ok(if re_flux3()?.is_match(&repo.to_ascii_lowercase()) {
        "flux3"
    } else if re_flux2_repo()?.is_match(repo) {
        "flux2"
    } else {
        "flux"
    })
}

/// `generar._cabecera_safetensors`: la cabecera de un `.safetensors`, o `None` donde el original
/// tendría `{}` (otra extensión, un archivo que no se lee, JSON que no es o una cabecera falsa).
/// Una cabecera veraz que no es objeto, o JSON que `serde_json` no lee como `json.loads`, deriva.
fn cabecera(ruta: &str) -> Paso<Option<Map<String, Value>>> {
    if !ruta.to_lowercase().ends_with(".safetensors") {
        return Ok(None);
    }
    let Ok(mut archivo) = std::fs::File::open(ruta) else {
        return Ok(None);
    };
    let mut largo = [0_u8; 8];
    if archivo.read_exact(&mut largo).is_err() {
        return Ok(None);
    }
    let largo = u64::from_le_bytes(largo);
    if !(1..=MAX_CABECERA).contains(&largo) {
        return Ok(None);
    }
    let mut datos = Vec::new();
    if archivo.take(largo).read_to_end(&mut datos).is_err() {
        return Ok(None);
    }
    // `json.loads(bytes)` detecta UTF-16/32 y la marca UTF-8 por los primeros bytes.
    if datos.starts_with(&[0xef, 0xbb, 0xbf]) || datos.iter().take(4).any(|b| *b == 0) {
        return Err(Corte::Derivar);
    }
    let Ok(texto) = std::str::from_utf8(&datos) else {
        return Ok(None);
    };
    match py::cargar_json(texto)? {
        Some(Value::Object(m)) if !m.is_empty() => Ok(Some(m)),
        Some(v) if json_py::verdadero(Some(&v)) => Err(Corte::Derivar),
        _ => Ok(None),
    }
}

/// Los nombres de los tensores de una cabecera (sin `__metadata__`), en ASCII.
fn tensores(cabecera: &Map<String, Value>) -> Paso<Vec<&str>> {
    cabecera
        .keys()
        .filter(|k| *k != "__metadata__")
        .map(|k| ascii(k))
        .collect()
}

/// `generar._familia_por_cabecera`: los metadatos de un derivado de `MiniMax` H3 o la firma de
/// tensores de su `DiT`. Un checkpoint completo, con VAE o codificador dentro, no cuenta.
fn por_cabecera(ruta: &str) -> Paso<Option<&'static str>> {
    let Some(cabecera) = cabecera(ruta)? else {
        return Ok(None);
    };
    let meta = match cabecera.get("__metadata__") {
        Some(Value::Object(m)) => m.clone(),
        v if json_py::verdadero(v) => return Err(Corte::Derivar),
        _ => Map::new(),
    };
    let pistas: Vec<String> = meta
        .keys()
        .cloned()
        .chain(meta.values().map(|v| py::texto_de(Some(v))))
        .collect();
    let texto = normal(&pistas.join(" "))?;
    if re_h3_imagen()?.is_match(&texto) {
        return Ok(Some("h3_imagen"));
    }
    if re_h3()?.is_match(&texto) {
        return Ok(Some("h3"));
    }
    let claves = tensores(&cabecera)?;
    let vae = re_tensor_vae()?;
    if claves.iter().any(|k| vae.is_match(k)) {
        return Ok(None);
    }
    let bloques = re_tensor_bloques()?;
    let dit = claves.contains(&"adaln_t_table")
        && claves
            .iter()
            .any(|k| bloques.is_match(k) && k.ends_with("attn.qkv_proj.weight"));
    Ok(dit.then_some("h3"))
}

/// `generar._es_peso_de_difusion`: un `.safetensors` que `ComfyUI` carga con `UNETLoader`, con
/// firma de `DiT` y sin VAE, codificador ni `LoRA` dentro.
pub(in crate::app) fn es_peso_de_difusion(ruta: &str) -> Paso<bool> {
    let Some(cabecera) = cabecera(ruta)? else {
        return Ok(false);
    };
    let claves = tensores(&cabecera)?;
    let (vae, lora, bloques) = (re_tensor_vae()?, re_tensor_lora()?, re_tensor_bloques()?);
    if claves.is_empty() || claves.iter().any(|k| vae.is_match(k) || lora.is_match(k)) {
        return Ok(false);
    }
    Ok(
        (claves.contains(&"adaln_t_table") && claves.iter().any(|k| bloques.is_match(k)))
            || claves.iter().any(|k| k.starts_with("diffusion_model.")),
    )
}

/// `benchmark_multimedia.cuantizacion(*textos)`: la primera cuantización que nombra alguno.
pub(in crate::app) fn cuantizacion(textos: &[&str]) -> Paso<Option<String>> {
    let re = re_cuant()?;
    for texto in textos {
        if let Some(g) = re.captures(ascii(texto)?).and_then(|g| g.get(1)) {
            return Ok(Some(g.as_str().to_ascii_lowercase().replace("-bit", "bit")));
        }
    }
    Ok(None)
}

/// `componentes.raiz_nombre`: el nombre de un componente sin su cuantización ni su extensión.
pub(in crate::app) fn raiz_nombre(nombre: &str) -> Paso<String> {
    let base = ascii(super::base_de(nombre))?.to_ascii_lowercase();
    let base = re_extension()?.replace(&base, "").into_owned();
    Ok(match re_cuant_nombre()?.find(&base) {
        Some(m) => base[..m.start()].to_owned(),
        None => base,
    })
}

#[cfg(test)]
mod pruebas {
    use super::*;

    fn de(base: &str, nombre: &str) -> Option<String> {
        familia(base, nombre).ok().flatten()
    }

    #[test]
    fn la_familia_por_el_nombre() {
        for (nombre, esperada) in [
            ("minimax_h3_dit.safetensors", Some("h3")),
            ("model-h3.safetensors", Some("h3")),
            ("h3x.safetensors", None),
            ("p_h3_image_lora.safetensors", Some("h3_imagen")),
            ("qwen_image_2.1_bf16.safetensors", Some("qwen_image21")),
            ("qwen_image_2.10.safetensors", Some("qwen_image")),
            ("z_image_turbo.safetensors", Some("zimage")),
            ("wan2.2_ti2v_5B_fp16.safetensors", Some("wan22_5b")),
            (
                "wan2.2_t2v_high_noise_14B.safetensors",
                Some("wan22_t2v_alto"),
            ),
            (
                "wan2.2_i2v_low_noise_14B.safetensors",
                Some("wan22_i2v_bajo"),
            ),
            ("wan2.2_i2v_highway.safetensors", None),
            ("krea2.safetensors", Some("krea2")),
            ("flux3-image-klein.safetensors", Some("flux3")),
            ("flux2_klein.safetensors", Some("flux2")),
            ("flux_3.safetensors", Some("flux3")),
            ("flux_3d_style.safetensors", Some("flux")),
            ("ming_image_0.2.safetensors", Some("ming")),
            ("gaming_image.safetensors", None),
            ("idol_fp16.safetensors", Some("idol")),
            ("idol_decoder_fp16.safetensors", None),
            ("ideogram_4.6_int8_convrot.safetensors", Some("ideogram46")),
            ("ideogram_4_int8.safetensors", None),
            (
                "qwen3vl_8b_ideogram_4.6_magic_prompt_lora.safetensors",
                None,
            ),
            ("sdxl_base.safetensors", Some("sdxl")),
            ("juggernautxl.safetensors", None),
            ("ace_1.5_turbo.safetensors", Some("ace_step15")),
            ("ACE_1.5 Base.safetensors", Some("ace_step15")),
            ("ace_step_v1.5.safetensors", Some("ace_step15")),
            ("v1-5-pruned.safetensors", Some("sd15")),
            ("yue2.safetensors", Some("yue2")),
            (
                "stable_audio_3_small_sfx.safetensors",
                Some("stable_audio_3_sfx"),
            ),
            (
                "stable-audio-3-small-sfx.safetensors",
                Some("stable_audio_3_sfx"),
            ),
            (
                "Stable Audio 3 Small-SFX.safetensors",
                Some("stable_audio_3_sfx"),
            ),
        ] {
            assert_eq!(de("", nombre).as_deref(), esperada, "{nombre}");
        }
    }

    #[test]
    fn la_familia_por_la_base_de_civitai() {
        for (base, nombre, esperada) in [
            ("Qwen 2.1", "x", Some("qwen_image21")),
            ("Ideogram 4.6", "x", Some("ideogram46")),
            (
                "Wan Video 2.2 T2V-A14B",
                "lora_HIGH.safetensors",
                Some("wan22_t2v_alto"),
            ),
            (
                "Wan Video 2.2 I2V-A14B",
                "lora_lownoise.safetensors",
                Some("wan22_i2v_bajo"),
            ),
            (
                "Wan Video 2.2 I2V-A14B",
                "lora.safetensors",
                Some("wan22_i2v"),
            ),
            ("Flux.3 Video", "x", None),
            ("Flux.1 D", "h3", Some("flux")),
            ("Illustrious", "x", Some("sdxl")),
            ("SD 1.5", "x", Some("sd15")),
            ("Otra", "un h3", Some("h3")),
            ("Otra", "x", None),
        ] {
            assert_eq!(de(base, nombre).as_deref(), esperada, "{base} / {nombre}");
        }
        assert_eq!(
            familia("é", "x"),
            Err(Corte::Derivar),
            "fuera de ASCII deriva"
        );
    }

    #[test]
    fn la_cuantizacion_y_la_raiz_de_un_componente() {
        assert_eq!(
            cuantizacion(&["", "diffusion_models/x_FP8_e4m3fn.safetensors"]),
            Ok(Some("fp8_e4m3fn".to_owned())),
            "por el id, en minúsculas"
        );
        assert_eq!(
            cuantizacion(&["modelo-4-bit"]),
            Ok(Some("4bit".to_owned())),
            "bits"
        );
        assert_eq!(cuantizacion(&["nada"]), Ok(None), "sin cuantización");
        assert_eq!(
            raiz_nombre("text_encoders/qwen3vl_32b_minimax_h3_nvfp4_awq.safetensors"),
            Ok("qwen3vl_32b_minimax_h3".to_owned()),
            "sin cuantización ni extensión"
        );
        assert_eq!(
            raiz_nombre("umt5_xxl_q4_k_m.gguf"),
            Ok("umt5_xxl".to_owned()),
            "GGUF"
        );
        assert_eq!(
            raiz_nombre("ae.safetensors"),
            Ok("ae".to_owned()),
            "sin sufijo"
        );
        assert_eq!(
            raiz_nombre("x_int8x.sft"),
            Ok("x_int8x".to_owned()),
            "sin límite"
        );
    }
}
