//! `modalidades.validar_clonacion(ruta, cuerpo)`: un `/audio/speech` con `ref_audio` (clonación de
//! voz) solo sigue si la referencia cae dentro de la carpeta permitida y la petición confirma el
//! consentimiento (`"consentimiento_confirmado": true`). Si no, el motivo va en un 403. Un cuerpo
//! que no es un objeto JSON no se puede validar y también se rechaza.
//!
//! La carpeta es `_config.ref_audio_carpeta` de `~/.config/modelos-locales/modalidades.json` o
//! `~/AI/generaciones`, y las dos rutas se comparan tras `_expandir_texto` (las variables del
//! almacenamiento de Brida y `expanduser`) y `realpath`.

use brida_nucleo::{json_py, util};
use serde_json::Value;

use super::{json_de, json_de_texto, ruta_de};
use crate::servidor::expandir::Expansor;
use crate::servidor::gestor::{Fallo, Gestor};

/// `REF_AUDIO_CARPETA_DEFECTO`.
const CARPETA_DEFECTO: &str = "~/AI/generaciones";

/// `CUERPO_NO_JSON`.
const CUERPO_NO_JSON: &str = "el cuerpo de /audio/speech debe ser un objeto JSON";

const ILEGIBLE: &str = "ref_audio debe ser una ruta legible";

const SIN_CONSENTIMIENTO: &str = "clonación de voz sin consentimiento confirmado: envía «consentimiento_confirmado»: true solo con la voz propia o autorizada";

/// El motivo de rechazo, o `None` si la petición puede seguir.
pub(super) fn validar(gestor: &Gestor, ruta: &str, crudo: &[u8]) -> Result<Option<String>, Fallo> {
    if !ruta_de(ruta)
        .trim_end_matches('/')
        .ends_with("/audio/speech")
    {
        return Ok(None);
    }
    // Solo un objeto JSON se puede validar: otro cuerpo (un multipart con `ref_audio`) se saltaría
    // la carpeta y el consentimiento.
    let Some(Value::Object(datos)) = json_de(crudo)? else {
        return Ok(Some(CUERPO_NO_JSON.into()));
    };
    let referencia = datos.get("ref_audio");
    if !json_py::verdadero(referencia) {
        return Ok(None);
    }
    let Some(Value::String(referencia)) = referencia else {
        return Ok(Some(ILEGIBLE.into()));
    };
    if referencia.trim_matches(espacio_py).is_empty() {
        return Ok(Some(ILEGIBLE.into()));
    }
    let expansor = Expansor::nuevo(gestor.rutas());
    let carpeta = carpeta_permitida(gestor, &expansor)?;
    if let Some(motivo) = fuera(referencia, &carpeta, &expansor) {
        return Ok(Some(motivo));
    }
    if datos.get("consentimiento_confirmado") == Some(&Value::Bool(true)) {
        return Ok(None);
    }
    Ok(Some(SIN_CONSENTIMIENTO.into()))
}

/// `str.isspace()` de Python: los espacios de Unicode y también los separadores \x1c-\x1f.
fn espacio_py(c: char) -> bool {
    c.is_whitespace() || ('\x1c'..='\x1f').contains(&c)
}

/// `ref_audio_carpeta()`: `realpath(_expandir_texto(carpeta))`. Un valor verdadero que no es un
/// texto lanza en el original (`re.sub` sobre él), y un byte nulo también (`realpath`).
fn carpeta_permitida(gestor: &Gestor, expansor: &Expansor<'_>) -> Result<String, Fallo> {
    let ruta = gestor
        .home()
        .join(".config/modelos-locales/modalidades.json");
    // `_opciones_de`: lo que no se lee o no es JSON da `{}`.
    let opciones = std::fs::read(ruta)
        .ok()
        .map(|bytes| json_de_texto(&bytes))
        .transpose()?
        .flatten();
    let valor = match &opciones {
        Some(Value::Object(datos)) => match datos.get("_config") {
            Some(Value::Object(config)) => config.get("ref_audio_carpeta"),
            _ => None,
        },
        _ => None,
    };
    let carpeta = match valor {
        Some(valor) if json_py::verdadero(Some(valor)) => valor
            .as_str()
            .ok_or_else(|| Fallo::Lanza("TypeError: ref_audio_carpeta no es un texto".into()))?,
        _ => CARPETA_DEFECTO,
    };
    if carpeta.contains('\0') {
        return Err(Fallo::Lanza("ValueError: embedded null byte".into()));
    }
    Ok(util::realpath(&expansor.texto(carpeta)))
}

/// `_ref_audio_fuera(ref, carpeta)`: el motivo si `ref`, normalizada, no es `carpeta` ni cuelga
/// de ella.
fn fuera(referencia: &str, carpeta: &str, expansor: &Expansor<'_>) -> Option<String> {
    if referencia.contains('\0') || carpeta.contains('\0') {
        return Some(format!("ref_audio no es una ruta legible: {referencia}"));
    }
    let real = util::realpath(&expansor.texto(referencia));
    let permitida = util::realpath(&expansor.texto(carpeta));
    if real != permitida && !real.starts_with(&format!("{permitida}/")) {
        return Some(format!(
            "ref_audio fuera de la carpeta permitida ({permitida}): {referencia}"
        ));
    }
    None
}
