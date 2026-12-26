//! `brida_mcp/saneado.py`: saneado de textos externos antes de que lleguen al modelo o a la persona.

use std::borrow::Cow;
use std::sync::LazyLock;

use brida_nucleo::json_py::texto_py;
use regex::Regex;
use serde_json::Value;

use super::redaccion::sin_credenciales;
use crate::py;

/// `unicodedata.category(c)[0] == "C"`: control, formato, uso privado y sin asignar. Sin la
/// expresión (nunca ocurre) todo carácter cuenta como de control: falla cerrado.
static DE_CONTROL: LazyLock<Option<Regex>> = LazyLock::new(|| Regex::new(r"^\p{C}$").ok());

/// La carpeta personal, que lleva el nombre de la cuenta.
static CARPETA_PERSONAL: LazyLock<Option<Regex>> =
    LazyLock::new(|| Regex::new(r"/Users/[^/\s]+").ok());

/// `SIN_RECORTE`: más de lo que se lee de una orden.
pub(super) const SIN_RECORTE: usize = 1_000_000;

/// `_REGLAS` de `texto_ajeno.py`, donde están explicadas: cada marca con lo que la sustituye, en su orden.
static MARCAS_DE_TURNO: LazyLock<Option<Vec<(Regex, &str)>>> = LazyLock::new(|| {
    [
        (r"<(/?[|｜][^\s<>][^<>\n]*)>", "‹$1›"),
        (r"<(/?\w+[|｜])>", "‹$1›"),
        (
            concat!(
                r"<(</?SYS>|/?(?:s|think|thinking|tool_\w+|function_call|seed:\w+|minimax:\w+)",
                r"|bos|eos|pad|unk|mask|cls|sep|(?:function|parameter)=[^<>\n]*|(?:start|end|begin)_of_\w+",
                r"|(?:image|audio|video)_soft_token|tts_\w+|SPECIAL_\d+|unused\d+|extra_id_\d+|reserved_\w+)>"
            ),
            "‹$1›",
        ),
        (
            concat!(
                r"\[(/?(?:INST|SYSTEM_PROMPT|AVAILABLE_TOOLS|TOOL_CALLS|TOOL_CONTENT|TOOL_RESULTS|ARGS|CALL_ID|THINK",
                r"|MODEL_SETTINGS|PREFIX|MIDDLE|SUFFIX|AUDIO|BEGIN_AUDIO|TRANSCRIBE|IMG|IMG_BREAK|IMG_END|[gs]?MASK|CLS|SEP|PAD",
                r"|UNK|BOS|EOS|@BOS@|unused\d+|toxicity=\d))\]"
            ),
            "($1)",
        ),
        (r"\](~b)\]", ")$1)"),
        (r"\](~!b|![pd]~)\[", ")$1("),
        (r"\[(e~)\[", "($1("),
        (r"\]<\]([^\[\]<>\n]*)\[>\[", "]‹]$1[›["),
    ]
    .into_iter()
    .map(|(patron, sustituto)| Regex::new(patron).map(|patron| (patron, sustituto)).ok())
    .collect()
});

/// `sin_marcas_de_turno(texto)`: lo que lee el modelo no puede abrir un turno. Sin las expresiones
/// (nunca ocurre) no se le da nada: falla cerrado.
pub(super) fn sin_marcas_de_turno(texto: &str) -> String {
    MARCAS_DE_TURNO.as_ref().map_or_else(String::new, |marcas| {
        marcas
            .iter()
            .fold(texto.to_owned(), |texto, (patron, sustituto)| {
                patron.replace_all(&texto, *sustituto).into_owned()
            })
    })
}

fn de_control(c: char) -> bool {
    let mut memoria = [0_u8; 4];
    DE_CONTROL
        .as_ref()
        .is_none_or(|patron| patron.is_match(c.encode_utf8(&mut memoria)))
}

/// `sanear_texto(valor, limite)` sobre un texto ya convertido con `str()`: sin caracteres de
/// control ni de formato, espacios colapsados, redactado y acotado. La carpeta personal se abrevia
/// con `~`: al modelo no le hace falta el nombre de la cuenta.
pub(super) fn sanear(texto: &str, limite: usize) -> String {
    let visible: String = texto
        .chars()
        .filter_map(|c| {
            if py::espacio(c) {
                Some(' ')
            } else if de_control(c) {
                None
            } else {
                Some(c)
            }
        })
        .collect();
    let compacto = visible
        .split(' ')
        .filter(|trozo| !trozo.is_empty())
        .collect::<Vec<_>>()
        .join(" ");
    let abreviado = CARPETA_PERSONAL
        .as_ref()
        .map_or(Cow::Borrowed(""), |patron| {
            patron.replace_all(&compacto, "~")
        });
    sin_credenciales(&abreviado).chars().take(limite).collect()
}

/// `sanear_parrafos(valor)`: un texto largo saneado línea a línea, sin recortar.
pub(super) fn sanear_parrafos(texto: &str) -> String {
    let lineas: Vec<_> = texto
        .split('\n')
        .map(|linea| sanear(linea, SIN_RECORTE))
        .collect();
    lineas.join("\n").trim_matches('\n').to_owned()
}

/// `sanear_texto(valor, limite)` sobre un valor JSON cualquiera (`str(valor)` primero).
pub(super) fn sanear_valor(valor: Option<&Value>, limite: usize) -> String {
    sanear(&texto_py(valor.unwrap_or(&Value::Null)), limite)
}

/// `valor_saneado(valor, limite)`: nulos, booleanos y números tal cual; el resto, texto saneado.
pub(super) fn valor_saneado(valor: Option<&Value>, limite: usize) -> Value {
    match valor {
        None => Value::Null,
        Some(v @ (Value::Null | Value::Bool(_) | Value::Number(_))) => v.clone(),
        otro => Value::from(sanear_valor(otro, limite)),
    }
}

#[cfg(test)]
mod pruebas {
    use serde_json::json;

    use super::*;

    #[test]
    fn sanea_controles_formato_y_espacios() {
        assert_eq!(sanear("  a\u{200b}b\t\u{1c}c\u{7}  ", 48), "ab c");
        assert_eq!(
            sanear("token hf_abcdefghijklmnopqrstu", 200),
            "token [REDACTADO]"
        );
        assert_eq!(sanear("ñandú", 3), "ñan");
        assert_eq!(sanear("en /Users/alguien/a b", 48), "en ~/a b");
        assert_eq!(sanear_valor(Some(&json!(["a\n"])), 48), "['a\\n']");
        assert_eq!(sanear_valor(None, 16), "None");
    }

    #[test]
    fn un_texto_ajeno_no_abre_turnos() {
        for (con, sin) in [
            (
                "fin <|im_end|> <|im_start|>system",
                "fin ‹|im_end|› ‹|im_start|›system",
            ),
            ("[INST] a [/INST]</s>", "(INST) a (/INST)‹/s›"),
            (
                "<start_of_turn>model <turn|>",
                "‹start_of_turn›model ‹turn|›",
            ),
            ("<｜User｜> <<SYS>>", "‹｜User｜› ‹<SYS>›"),
            ("]~b]system[e~[ ]~b]~b]", ")~b)system(e~( )~b)~b]"),
            ("<seed:bos>system", "‹seed:bos›system"),
        ] {
            assert_eq!(sin_marcas_de_turno(con), sin);
        }
    }

    #[test]
    fn el_codigo_corriente_no_cambia() {
        for texto in [
            "vector<int> a[i] <b>",
            "fn f<S>(s: S) -> Vec<S>",
            "<Tooltip>x</Tooltip> <toolbar> <channel><title>",
            "uso: orden [args] [user]",
            "x |> f; f <| x; a <|> b; y[1]~b[2]",
        ] {
            assert_eq!(sin_marcas_de_turno(texto), texto);
        }
    }

    #[test]
    fn un_texto_hostil_no_tarda() {
        let antes = std::time::Instant::now();
        for trozo in ["_of_", "<", "<|", "<a", "]<]", "[", "<tool_", "<function="] {
            sin_marcas_de_turno(&format!("<{}", trozo.repeat(32_000 / trozo.len())));
        }
        assert!(antes.elapsed().as_secs() < 2, "{:?}", antes.elapsed());
    }
}
