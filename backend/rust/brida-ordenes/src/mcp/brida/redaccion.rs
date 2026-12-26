//! `brida_mcp/redaccion.py`: nada sensible llega a la auditoría ni al modelo.

use std::sync::LazyLock;

use regex::Regex;
use serde_json::Value;

/// `MARCA`.
pub(super) const MARCA: &str = "[REDACTADO]";
/// `LIMITE_CADENA`, en caracteres.
const LIMITE_CADENA: usize = 500;

/// `_CLAVE_SENSIBLE` sobre la clave ya plegada con [`plegar_py`]: el patrón solo tiene minúsculas
/// ASCII, así que basta con plegar la clave como lo hace `re.IGNORECASE`.
static CLAVE_SENSIBLE: LazyLock<Option<Regex>> = LazyLock::new(|| {
    Regex::new(
        "token|secret|secreto|clave|password|passwd|contrase|credencial|api[_-]?key\
         |authorization|cookie|session|sesion",
    )
    .ok()
});

/// `_VALOR_SENSIBLE`.
static VALOR_SENSIBLE: LazyLock<Option<Regex>> = LazyLock::new(|| {
    Regex::new("hf_[A-Za-z0-9]{16,}|sk-[A-Za-z0-9_-]{16,}|gh[a-z]_[A-Za-z0-9]{16,}|github_pat_[A-Za-z0-9_]{16,}").ok()
});

/// Usuario y contraseña dentro de una dirección, como los de un proxy.
static CREDENCIAL_URL: LazyLock<Option<Regex>> = LazyLock::new(|| Regex::new(r"://[^/\s@]+@").ok());

/// Un carácter como lo compara `re.IGNORECASE` con una letra ASCII minúscula: su minúscula simple
/// (`K` de Kelvin → `k`, `İ` → `i`) o su equivalente (`ı` ↔ `i`, `ſ` ↔ `s`). El resto queda igual
/// y no casa con ninguna letra ASCII, igual que en Python. El plegado de `(?i)` de `regex` no
/// incluye `İ` ni `ı`.
fn plegar_py(c: char) -> char {
    match c {
        '\u{212A}' => 'k',
        '\u{0130}' | '\u{0131}' => 'i',
        '\u{017F}' => 's',
        otro => otro.to_ascii_lowercase(),
    }
}

/// ¿Es sensible esta clave? Sin la expresión (nunca ocurre), todas lo son: falla cerrado.
fn clave_sensible(clave: &str) -> bool {
    let plegada: String = clave.chars().map(plegar_py).collect();
    CLAVE_SENSIBLE
        .as_ref()
        .is_none_or(|patron| patron.is_match(&plegada))
}

/// `redactar(valor)`: copia sin credenciales y con las cadenas largas acotadas.
pub(super) fn redactar(valor: &Value) -> Value {
    redactar_hasta(valor, LIMITE_CADENA)
}

/// `redactar(valor, limite)`: con las cadenas de más de `limite` caracteres acotadas.
pub(super) fn redactar_hasta(valor: &Value, limite: usize) -> Value {
    match valor {
        Value::Object(mapa) => Value::Object(
            mapa.iter()
                .map(|(clave, v)| {
                    let limpio = if clave_sensible(clave) {
                        Value::from(MARCA)
                    } else {
                        redactar_hasta(v, limite)
                    };
                    (clave.clone(), limpio)
                })
                .collect(),
        ),
        Value::Array(lista) => {
            Value::Array(lista.iter().map(|v| redactar_hasta(v, limite)).collect())
        }
        Value::String(texto) => Value::from(redactar_texto_hasta(texto, limite)),
        otro => otro.clone(),
    }
}

/// `sin_credenciales(texto)`: el texto entero, con las credenciales tapadas.
pub(super) fn sin_credenciales(texto: &str) -> String {
    match (VALOR_SENSIBLE.as_ref(), CREDENCIAL_URL.as_ref()) {
        (Some(valor), Some(credencial)) => credencial
            .replace_all(&valor.replace_all(texto, MARCA), format!("://{MARCA}@"))
            .into_owned(),
        _ => MARCA.to_owned(),
    }
}

/// `redactar` sobre un texto.
pub(super) fn redactar_texto(texto: &str) -> String {
    redactar_texto_hasta(texto, LIMITE_CADENA)
}

/// `redactar(texto, limite)`.
pub(super) fn redactar_texto_hasta(texto: &str, limite: usize) -> String {
    let limpio = sin_credenciales(texto);
    if limpio.chars().count() <= limite {
        limpio
    } else {
        let mut corto: String = limpio.chars().take(limite).collect();
        corto.push('…');
        corto
    }
}

#[cfg(test)]
mod pruebas {
    use serde_json::json;

    use super::*;

    #[test]
    fn claves_y_valores_sensibles() {
        let token = format!("hf_{}", "a".repeat(16));
        assert_eq!(
            redactar(&json!({
                "API-Key": 1, "Kelvin": {"ſecret": "x"}, "api_\u{212A}ey": 2, "SESİON": 3,
                "seſıon": 4, "n": [format!("t {token}")], "ok": 5
            })),
            json!({
                "API-Key": MARCA, "Kelvin": {"ſecret": MARCA}, "api_\u{212A}ey": MARCA,
                "SESİON": MARCA, "seſıon": MARCA, "n": [format!("t {MARCA}")], "ok": 5
            })
        );
        assert_eq!(
            redactar_texto("proxy http://ana:clave@proxy:8080/x"),
            format!("proxy http://{MARCA}@proxy:8080/x")
        );
        assert_eq!(
            redactar_texto(&"ñ".repeat(501)),
            format!("{}…", "ñ".repeat(500))
        );
    }
}
