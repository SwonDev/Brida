//! Redacción de los registros de los servidores (`gestor_modelos/logs_servidor.py`, `redactar`):
//! ninguna línea de log sale del backend sin ocultar tokens, claves, cookies ni cabeceras
//! `Authorization`. Conserva el nombre del campo y la estructura de la línea.
//!
//! Las expresiones son las del original. Las dos que usan referencias hacia atrás (`\1`, `\3`,
//! `\4`) se escriben como alternativas con el mismo orden de preferencia, que es lo que hace el
//! motor de Python al retroceder. `\s` incluye `\x1c`-`\x1f`, que Python cuenta como espacio.
//! Donde la semántica Unicode de los dos motores difiere (qué es una letra para `\b`, o la `ı`
//! turca con `(?i)`), [`redactable`] dice que la línea la tiene que redactar el original.

use std::sync::OnceLock;

use regex::{Captures, Regex};

/// La marca que sustituye a cada secreto.
pub const MARCA_REDACCION: &str = "[REDACTADO]";
/// Líneas que se devuelven como mucho (`MAX_LINEAS`).
pub const MAX_LINEAS: usize = 200;
/// Bytes del final del archivo que se leen como mucho (`MAX_BYTES`).
pub const MAX_BYTES: u64 = 256 * 1024;
/// Caracteres de una línea antes de recortarla (`MAX_LONGITUD_LINEA`).
pub const MAX_LONGITUD_LINEA: usize = 1200;

/// `_CAMPO`: el nombre de un campo secreto, con prefijo propio opcional (`OPENAI_API_KEY`, `HF_TOKEN`…).
const CAMPO: &str = r"(?:[A-Za-z0-9]+[_-])?(?:api[_-]?key|apikey|token|access[_-]?token|secret|password|clave|contraseña|cookie|session[_-]?id|authorization)";
/// `\s` de Python para `str`, como clase.
const ESP: &str = r"[\s\x1c-\x1f]";
/// Lo mismo, para meterlo dentro de otra clase.
const ESP_EN_CLASE: &str = r"\s\x1c-\x1f";

struct Expresiones {
    consulta: Regex,
    basica: Regex,
    json: Regex,
    bandera: Regex,
    autorizacion: Regex,
    entrecomillado: Regex,
    campo: Regex,
    porteador: Regex,
    valor: Regex,
    palabra_rust: Regex,
    palabra_python: Regex,
}

fn compilar(patron: &str) -> Regex {
    Regex::new(patron).unwrap_or_else(|error| unreachable!("patrón fijo válido: {error}"))
}

fn expresiones() -> &'static Expresiones {
    static EXPRESIONES: OnceLock<Expresiones> = OnceLock::new();
    EXPRESIONES.get_or_init(|| {
        let valor_libre = format!(r#"[^{ESP_EN_CLASE}"',;}}]+"#);
        Expresiones {
            consulta: compilar(&format!(
                r"(?i)([?&](?:token|api[_-]?key|key|access_token|authorization)=)[^&{ESP_EN_CLASE}]+"
            )),
            basica: compilar(&format!(
                r"(?i)(://)[^/@{ESP_EN_CLASE}:]+:[^/@{ESP_EN_CLASE}]+@"
            )),
            json: compilar(&format!(
                r#"(?i)("{CAMPO}"{ESP}*:{ESP}*")([^"\\]*(?:\\.[^"\\]*)*)(")"#
            )),
            bandera: compilar(&format!(r"(?i)(--?{CAMPO})({ESP}+|=)({valor_libre})")),
            autorizacion: compilar(&format!(
                r"(?i)\b(authorization{ESP}*[:=]{ESP}*)(?:(?:bearer|basic){ESP}+)?({valor_libre})"
            )),
            // `(["']?)\b(campo)\b\1(sep)(["'])([^"'\n]*?)\4`, con las comillas como alternativas.
            entrecomillado: compilar(&format!(
                r#"(?i)(?:"\b({CAMPO})\b"|'\b({CAMPO})\b'|\b({CAMPO})\b)({ESP}*[:=]{ESP}*)(?:"([^"'\n]*)"|'([^"'\n]*)')"#
            )),
            // `\b(campo)\b(sep)(["']?)([^…]+)(\3)`, con las comillas como alternativas.
            campo: compilar(&format!(
                r#"(?i)\b({CAMPO})\b({ESP}*[:=]{ESP}*)(?:"([^{ESP_EN_CLASE}"',;}})]+)"|'([^{ESP_EN_CLASE}"',;}})]+)'|([^{ESP_EN_CLASE}"',;}})]+))"#
            )),
            porteador: compilar(&format!(r"(?i)\b(bearer){ESP}+({valor_libre})")),
            valor: compilar(r"(?i)\b(?:sk-ant|sk|hf|gh[a-z]|github_pat|xox[baprs]|AIza)[-_][A-Za-z0-9_-]{6,}"),
            palabra_rust: compilar(r"^\w$"),
            palabra_python: compilar(r"^[\p{L}\p{N}_]$"),
        }
    })
}

/// El texto de un grupo, o vacío si no participó.
fn grupo<'t>(c: &Captures<'t>, i: usize) -> &'t str {
    c.get(i).map_or("", |m| m.as_str())
}

/// `redactar(texto)`: oculta los secretos de una línea. Puro, determinista e idempotente.
pub fn redactar(texto: &str) -> String {
    let e = expresiones();
    let r = e.consulta.replace_all(texto, |c: &Captures<'_>| {
        format!("{}{MARCA_REDACCION}", grupo(c, 1))
    });
    let r = e.basica.replace_all(&r, |c: &Captures<'_>| {
        format!("{}{MARCA_REDACCION}@", grupo(c, 1))
    });
    let r = e.json.replace_all(&r, |c: &Captures<'_>| {
        format!("{}{MARCA_REDACCION}{}", grupo(c, 1), grupo(c, 3))
    });
    let r = e.bandera.replace_all(&r, |c: &Captures<'_>| {
        format!("{}{}{MARCA_REDACCION}", grupo(c, 1), grupo(c, 2))
    });
    let r = e.autorizacion.replace_all(&r, |c: &Captures<'_>| {
        format!("{}{MARCA_REDACCION}", grupo(c, 1))
    });
    let r = e.entrecomillado.replace_all(&r, |c: &Captures<'_>| {
        let (comilla, campo) = if c.get(1).is_some() {
            ("\"", grupo(c, 1))
        } else if c.get(2).is_some() {
            ("'", grupo(c, 2))
        } else {
            ("", grupo(c, 3))
        };
        let cierre = if c.get(5).is_some() { "\"" } else { "'" };
        format!(
            "{comilla}{campo}{comilla}{}{cierre}{MARCA_REDACCION}{cierre}",
            grupo(c, 4)
        )
    });
    let r = e.campo.replace_all(&r, |c: &Captures<'_>| {
        let comilla = if c.get(3).is_some() {
            "\""
        } else if c.get(4).is_some() {
            "'"
        } else {
            ""
        };
        format!(
            "{}{}{comilla}{MARCA_REDACCION}{comilla}",
            grupo(c, 1),
            grupo(c, 2)
        )
    });
    let r = e.porteador.replace_all(&r, |c: &Captures<'_>| {
        format!("{} {MARCA_REDACCION}", grupo(c, 1))
    });
    e.valor.replace_all(&r, MARCA_REDACCION).into_owned()
}

/// Si [`redactar`] da exactamente lo mismo que el original para `texto`. Solo puede diferir con
/// caracteres no ASCII: donde Python y `regex` no están de acuerdo sobre si un carácter forma
/// palabra (marcas combinantes, números como `²`, conectores distintos de `_`) o con la `ı` y la
/// `İ` turcas, que Python iguala a la `i` con `(?i)` y `regex` no.
pub fn redactable(texto: &str) -> bool {
    let e = expresiones();
    let mut buffer = [0_u8; 4];
    texto.chars().filter(|c| !c.is_ascii()).all(|c| {
        if matches!(c, 'ı' | 'İ') {
            return false;
        }
        let uno = c.encode_utf8(&mut buffer);
        e.palabra_rust.is_match(uno) == e.palabra_python.is_match(uno)
    })
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn redacta_cada_forma_de_secreto() {
        let casos = [
            // La consulta y después el campo `token=`, que se lleva el resto hasta un separador.
            ("GET /v1?token=abc123&x=1", "GET /v1?token=[REDACTADO]"),
            (
                "https://usuario:clave@hf.co/x",
                "https://[REDACTADO]@hf.co/x",
            ),
            (
                concat!(r#"{"api_key": "#, r#""sk-1234567890", "otro": 1}"#),
                r#"{"api_key": "[REDACTADO]", "otro": 1}"#,
            ),
            ("--hf-token abcdef1234", "--hf-token [REDACTADO]"),
            ("--api-key=xyz", "--api-key=[REDACTADO]"),
            (
                "Authorization: Bearer abc.def",
                "Authorization: [REDACTADO]",
            ),
            (
                "{'Authorization': 'Bearer X Y'}",
                "{'Authorization': '[REDACTADO]'}",
            ),
            ("OPENAI_API_KEY=secreto", "OPENAI_API_KEY=[REDACTADO]"),
            (r#"token: "con espacios""#, r#"token: "[REDACTADO]""#),
            ("usa bearer abcdef", "usa bearer [REDACTADO]"),
            ("clave hf_abcdefghij suelta", "clave [REDACTADO] suelta"),
            ("contraseña=hola", "contraseña=[REDACTADO]"),
            ("nada que ocultar", "nada que ocultar"),
        ];
        for (entrada, esperado) in casos {
            assert_eq!(redactar(entrada), esperado, "{entrada}");
            assert_eq!(redactar(esperado), esperado, "idempotente: {entrada}");
        }
    }

    #[test]
    fn la_comilla_de_cierre_tiene_que_ser_la_misma() {
        assert_eq!(
            redactar("token: \"abc'"),
            "token: \"abc'",
            "sin cierre: nada"
        );
        assert_eq!(redactar("token='abc'"), "token='[REDACTADO]'");
    }

    #[test]
    fn solo_redacta_en_rust_lo_que_ambos_motores_leen_igual() {
        assert!(redactable("Cargando modelo… ñandú ÁÉ"));
        assert!(!redactable("x\u{301}"), "marca combinante");
        assert!(!redactable("x²"), "número que Python cuenta como palabra");
        assert!(!redactable("TOKEN ı"), "i sin punto");
        assert!(redactable("separador\u{1f}y"));
    }
}
