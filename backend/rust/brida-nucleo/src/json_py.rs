//! JSON con la forma exacta del módulo `json` de Python: `json.dumps(…, ensure_ascii=False)` en una
//! línea (separadores `", "` y `": "`) o con `indent`, el orden de inserción de las claves, los
//! flotantes como `repr` y la veracidad de `bool()`.
//!
//! Diferencias conocidas con `json.loads`: no admite `NaN`, `Infinity` ni sustitutos UTF-16 sueltos,
//! y un entero que no cabe en 64 bits se lee como flotante.

use std::borrow::Cow;
use std::fmt::Write as _;

use serde_json::Value;

use crate::estado::Fallo;

/// `json.loads(texto)`: `Some` si lo lee, `None` si el original tampoco lo lee. `Err(Original)`
/// si solo lo lee el original (`NaN`, `Infinity`, sustitutos sueltos, números enormes, mucho
/// anidamiento) o `serde_json` perdería algo al leerlo.
///
/// # Errors
///
/// `Fallo::Original` en esos casos.
pub fn cargar(texto: &str) -> Result<Option<Value>, Fallo> {
    match analizar(texto) {
        Ok(valor) if fiel(&valor) => Ok(Some(valor)),
        Ok(_) => Err(Fallo::Original),
        Err(error) => {
            let mensaje = error.to_string();
            let dudosa = ["NaN", "Infinity", "\\u"].iter().any(|t| texto.contains(t))
                || mensaje.contains("recursion limit")
                || mensaje.contains("out of range");
            if dudosa {
                Err(Fallo::Original)
            } else {
                Ok(None)
            }
        }
    }
}

/// `serde_json::from_str` con el `-0` entero como el 0 de `json.loads`: `serde_json` lo lee como
/// el flotante `-0.0`, que se volvería a escribir `-0.0`. Un `-0` con parte decimal o exponente
/// (`-0.0`, `-0e1`) sí es el flotante negativo en Python, y se queda así.
///
/// # Errors
///
/// El error de `serde_json` si el texto no es JSON.
pub fn analizar(texto: &str) -> serde_json::Result<Value> {
    serde_json::from_str(&sin_cero_negativo_entero(texto))
}

/// El texto con cada `-0` entero fuera de las cadenas cambiado por `0`. En JSON válido, tras el `0`
/// de un número solo puede venir `.`, un exponente o el fin del número.
fn sin_cero_negativo_entero(texto: &str) -> Cow<'_, str> {
    if !texto.contains("-0") {
        return Cow::Borrowed(texto);
    }
    let bytes = texto.as_bytes();
    let mut salida = String::with_capacity(texto.len());
    let (mut en_cadena, mut escapado, mut desde) = (false, false, 0);
    for (i, &b) in bytes.iter().enumerate() {
        if en_cadena {
            match (escapado, b) {
                (true, _) => escapado = false,
                (false, b'\\') => escapado = true,
                (false, b'"') => en_cadena = false,
                _ => {}
            }
            continue;
        }
        if b == b'"' {
            en_cadena = true;
        } else if b == b'-'
            && bytes.get(i + 1) == Some(&b'0')
            && !matches!(bytes.get(i + 2), Some(b'.' | b'e' | b'E' | b'0'..=b'9'))
        {
            // Los dos lados del corte son ASCII, así que son límites de carácter.
            salida.push_str(&texto[desde..i]);
            desde = i + 1;
        }
    }
    if desde == 0 {
        return Cow::Borrowed(texto);
    }
    salida.push_str(&texto[desde..]);
    Cow::Owned(salida)
}

/// `util.leer_json(ruta, None)`: [`cargar`] del archivo, o `None` si no se abre o no es UTF-8.
///
/// # Errors
///
/// `Fallo::Original` en los casos de [`cargar`].
pub fn leer_archivo(ruta: &std::path::Path) -> Result<Option<Value>, Fallo> {
    match std::fs::read(ruta).map(String::from_utf8) {
        Ok(Ok(texto)) => cargar(&texto),
        _ => Ok(None),
    }
}

/// `json.dumps(valor, ensure_ascii=False)`: una línea con los separadores de Python.
pub fn volcar(valor: &Value) -> String {
    let mut salida = String::new();
    escribir(valor, None, 0, &mut salida);
    salida
}

/// `json.dumps(valor, ensure_ascii=False, separators=(",", ":"))`: una línea sin espacios.
pub fn volcar_compacto(valor: &Value) -> String {
    fn escribir_compacto(valor: &Value, salida: &mut String) {
        match valor {
            Value::Array(lista) => {
                salida.push('[');
                for (i, elemento) in lista.iter().enumerate() {
                    if i > 0 {
                        salida.push(',');
                    }
                    escribir_compacto(elemento, salida);
                }
                salida.push(']');
            }
            Value::Object(mapa) => {
                salida.push('{');
                for (i, (clave, elemento)) in mapa.iter().enumerate() {
                    if i > 0 {
                        salida.push(',');
                    }
                    cadena(clave, salida);
                    salida.push(':');
                    escribir_compacto(elemento, salida);
                }
                salida.push('}');
            }
            escalar => escribir(escalar, None, 0, salida),
        }
    }
    let mut salida = String::new();
    escribir_compacto(valor, &mut salida);
    salida
}

/// `json.dumps(valor, ensure_ascii=False, indent=sangria)`.
pub fn volcar_con_sangria(valor: &Value, sangria: usize) -> String {
    let mut salida = String::new();
    escribir(valor, Some(sangria), 0, &mut salida);
    salida
}

/// Lo que `ensure_ascii=True` cambia sobre un JSON ya volcado: cada carácter no ASCII pasa a
/// `\uXXXX` (con pares sustitutos por encima de U+FFFF). Fuera de las cadenas no hay caracteres
/// no ASCII, así que basta con recorrer el texto entero.
pub fn a_ascii(json: &str) -> String {
    let mut salida = String::with_capacity(json.len());
    for c in json.chars() {
        if c.is_ascii() {
            salida.push(c);
        } else {
            let mut unidades = [0_u16; 2];
            for unidad in c.encode_utf16(&mut unidades) {
                let _ = write!(salida, "\\u{unidad:04x}");
            }
        }
    }
    salida
}

/// `str(numero)` de un flotante en Python (igual que su `repr`).
pub fn repr_flotante(numero: f64) -> String {
    flotante(numero)
}

/// El valor con las claves de cada objeto ordenadas, como `json.dumps(…, sort_keys=True)`: el
/// orden de `str` en Python es el de los puntos de código, el mismo que el de los bytes UTF-8.
pub fn ordenar_claves(valor: &Value) -> Value {
    match valor {
        Value::Object(mapa) => {
            let mut claves: Vec<&String> = mapa.keys().collect();
            claves.sort();
            Value::Object(
                claves
                    .into_iter()
                    .filter_map(|c| mapa.get(c).map(|v| (c.clone(), ordenar_claves(v))))
                    .collect(),
            )
        }
        Value::Array(lista) => Value::Array(lista.iter().map(ordenar_claves).collect()),
        otro => otro.clone(),
    }
}

/// Si `serde_json` leyó `valor` sin perder nada que Python sí conserva: un entero de JSON fuera
/// del rango de `i64` llega como flotante y, al reescribirlo, perdería precisión.
pub fn fiel(valor: &Value) -> bool {
    /// 2^63: a partir de aquí un entero de JSON ya no cabe en `i64`.
    const LIMITE: f64 = 9_223_372_036_854_775_808.0;
    match valor {
        Value::Number(numero) => numero
            .as_f64()
            .filter(|_| numero.is_f64())
            .is_none_or(|x| x.fract() != 0.0 || x.abs() < LIMITE),
        Value::Array(lista) => lista.iter().all(fiel),
        Value::Object(mapa) => mapa.values().all(fiel),
        _ => true,
    }
}

/// `round(numero, decimales)` de Python: redondea el valor binario exacto, con los empates al par.
pub fn redondear(numero: f64, decimales: usize) -> f64 {
    format!("{numero:.decimales$}").parse().unwrap_or(numero)
}

/// `str(valor)` de Python sobre un valor JSON escalar (`None` y los booleanos con su nombre, los
/// números con su `repr`). `None` para listas y objetos, cuyo texto solo el original reproduce.
#[must_use]
pub fn str_py(valor: Option<&Value>) -> Option<String> {
    match valor {
        None | Some(Value::Null) => Some("None".to_owned()),
        Some(Value::Bool(b)) => Some(if *b { "True" } else { "False" }.to_owned()),
        Some(Value::Number(n)) if n.is_f64() => n.as_f64().map(flotante),
        Some(Value::Number(n)) => Some(n.to_string()),
        Some(Value::String(s)) => Some(s.clone()),
        Some(Value::Array(_) | Value::Object(_)) => None,
    }
}

/// `str.strip()` de Python: los espacios de Unicode y, además de `char::is_whitespace`, los
/// separadores `\u{1c}`–`\u{1f}` que `str.isspace()` también considera espacio.
#[must_use]
pub fn recortar_py(texto: &str) -> &str {
    texto.trim_matches(|c: char| c.is_whitespace() || ('\u{1c}'..='\u{1f}').contains(&c))
}

/// `bool(valor)` de Python sobre un valor JSON.
pub fn verdadero(valor: Option<&Value>) -> bool {
    match valor {
        None | Some(Value::Null) => false,
        Some(Value::Bool(b)) => *b,
        Some(Value::Number(n)) => n.as_f64().is_some_and(|f| f != 0.0),
        Some(Value::String(s)) => !s.is_empty(),
        Some(Value::Array(a)) => !a.is_empty(),
        Some(Value::Object(o)) => !o.is_empty(),
    }
}

/// `valor == 1` en Python: el entero 1, el flotante 1.0 o `True`.
pub fn igual_a_uno(valor: Option<&Value>) -> bool {
    match valor {
        Some(Value::Bool(b)) => *b,
        Some(Value::Number(n)) => n.as_f64().is_some_and(|f| (f - 1.0).abs() < f64::EPSILON),
        _ => false,
    }
}

fn escribir(valor: &Value, sangria: Option<usize>, nivel: usize, salida: &mut String) {
    match valor {
        Value::Null => salida.push_str("null"),
        Value::Bool(true) => salida.push_str("true"),
        Value::Bool(false) => salida.push_str("false"),
        Value::Number(numero) => {
            if numero.is_f64() {
                salida.push_str(&flotante(numero.as_f64().unwrap_or_default()));
            } else {
                salida.push_str(&numero.to_string());
            }
        }
        Value::String(texto) => cadena(texto, salida),
        Value::Array(lista) => {
            if lista.is_empty() {
                salida.push_str("[]");
                return;
            }
            salida.push('[');
            for (i, elemento) in lista.iter().enumerate() {
                separar(i, sangria, nivel + 1, salida);
                escribir(elemento, sangria, nivel + 1, salida);
            }
            cerrar(sangria, nivel, salida);
            salida.push(']');
        }
        Value::Object(mapa) => {
            if mapa.is_empty() {
                salida.push_str("{}");
                return;
            }
            salida.push('{');
            for (i, (clave, elemento)) in mapa.iter().enumerate() {
                separar(i, sangria, nivel + 1, salida);
                cadena(clave, salida);
                salida.push_str(": ");
                escribir(elemento, sangria, nivel + 1, salida);
            }
            cerrar(sangria, nivel, salida);
            salida.push('}');
        }
    }
}

fn separar(indice: usize, sangria: Option<usize>, nivel: usize, salida: &mut String) {
    match sangria {
        None => {
            if indice > 0 {
                salida.push_str(", ");
            }
        }
        Some(ancho) => {
            if indice > 0 {
                salida.push(',');
            }
            salida.push('\n');
            salida.push_str(&" ".repeat(ancho * nivel));
        }
    }
}

fn cerrar(sangria: Option<usize>, nivel: usize, salida: &mut String) {
    if let Some(ancho) = sangria {
        salida.push('\n');
        salida.push_str(&" ".repeat(ancho * nivel));
    }
}

/// Una cadena como la escribe `json` con `ensure_ascii=False`: solo se escapan las comillas, la
/// barra invertida y los caracteres de control.
fn cadena(texto: &str, salida: &mut String) {
    salida.push('"');
    for c in texto.chars() {
        match c {
            '"' => salida.push_str("\\\""),
            '\\' => salida.push_str("\\\\"),
            '\n' => salida.push_str("\\n"),
            '\r' => salida.push_str("\\r"),
            '\t' => salida.push_str("\\t"),
            '\u{8}' => salida.push_str("\\b"),
            '\u{c}' => salida.push_str("\\f"),
            c if u32::from(c) < 0x20 => {
                let _ = write!(salida, "\\u{:04x}", u32::from(c));
            }
            c => salida.push(c),
        }
    }
    salida.push('"');
}

/// `repr(float)` de Python: el número más corto que vuelve al mismo valor, en notación científica
/// si el exponente decimal es menor que -4 o mayor o igual que 16.
pub(crate) fn flotante(numero: f64) -> String {
    if numero.is_nan() {
        return "NaN".to_owned();
    }
    if numero.is_infinite() {
        return if numero > 0.0 {
            "Infinity"
        } else {
            "-Infinity"
        }
        .to_owned();
    }
    // `{:e}` da los dígitos más cortos: «1.5e-5», «1e16», «-0e0».
    let cientifico = format!("{numero:e}");
    let (mantisa, exponente) = cientifico.split_once('e').unwrap_or((&cientifico, "0"));
    let exponente: i32 = exponente.parse().unwrap_or_default();
    let negativo = mantisa.starts_with('-');
    let digitos: String = mantisa.chars().filter(char::is_ascii_digit).collect();
    let signo = if negativo { "-" } else { "" };
    if !(-4..16).contains(&exponente) {
        let (primero, resto) = digitos.split_at(1);
        let mantisa = if resto.is_empty() {
            primero.to_owned()
        } else {
            format!("{primero}.{resto}")
        };
        let signo_exp = if exponente < 0 { '-' } else { '+' };
        return format!(
            "{signo}{mantisa}e{signo_exp}{:02}",
            exponente.unsigned_abs()
        );
    }
    let largo = i32::try_from(digitos.len()).unwrap_or(i32::MAX);
    if exponente < 0 {
        let ceros = "0".repeat(usize::try_from(-exponente - 1).unwrap_or_default());
        return format!("{signo}0.{ceros}{digitos}");
    }
    let enteros = exponente + 1;
    if largo <= enteros {
        let ceros = "0".repeat(usize::try_from(enteros - largo).unwrap_or_default());
        format!("{signo}{digitos}{ceros}.0")
    } else {
        let corte = usize::try_from(enteros).unwrap_or_default();
        let (ent, dec) = digitos.split_at(corte);
        format!("{signo}{ent}.{dec}")
    }
}

/// `str(valor)` de Python: los escalares con `str_py` y las listas y objetos con su `repr`.
pub fn texto_py(valor: &Value) -> String {
    str_py(Some(valor)).unwrap_or_else(|| repr_py(valor))
}

/// `repr(valor)` de Python sobre un valor JSON.
pub fn repr_py(valor: &Value) -> String {
    match valor {
        Value::String(s) => repr_texto(s),
        Value::Array(lista) => format!(
            "[{}]",
            lista.iter().map(repr_py).collect::<Vec<_>>().join(", ")
        ),
        Value::Object(mapa) => format!(
            "{{{}}}",
            mapa.iter()
                .map(|(k, v)| format!("{}: {}", repr_texto(k), repr_py(v)))
                .collect::<Vec<_>>()
                .join(", ")
        ),
        otro => str_py(Some(otro)).unwrap_or_default(),
    }
}

/// `repr(texto)`: comillas simples salvo que haya simples y no dobles; escapa la barra, la comilla
/// elegida y los caracteres de control.
fn repr_texto(texto: &str) -> String {
    let comilla = if texto.contains('\'') && !texto.contains('"') {
        '"'
    } else {
        '\''
    };
    let mut salida = String::with_capacity(texto.len() + 2);
    salida.push(comilla);
    for c in texto.chars() {
        match c {
            '\\' => salida.push_str("\\\\"),
            '\n' => salida.push_str("\\n"),
            '\r' => salida.push_str("\\r"),
            '\t' => salida.push_str("\\t"),
            c if c == comilla => {
                salida.push('\\');
                salida.push(c);
            }
            c if u32::from(c) < 0x20 || (0x7f..0xa0).contains(&u32::from(c)) => {
                let _escrito = write!(salida, "\\x{:02x}", u32::from(c));
            }
            c => salida.push(c),
        }
    }
    salida.push(comilla);
    salida
}

#[cfg(test)]
mod pruebas_ascii {
    use super::a_ascii;

    #[test]
    fn a_ascii_escapa_como_python() {
        assert_eq!(a_ascii("[\"ñ😀\"]"), "[\"\\u00f1\\ud83d\\ude00\"]");
    }
}

#[cfg(test)]
mod pruebas {
    use super::*;
    use serde_json::json;

    /// `json.loads` lee `-0` como el entero 0 y `-0.0`, `-0e1` como el flotante negativo; en las
    /// cadenas no cambia nada.
    #[test]
    fn el_cero_negativo_entero_es_el_cero() {
        let valor =
            analizar(r#"{"a": -0, "b": [-0,-0.0, -0e1, -0E+0, -10, -01], "c": "-0 \" -0"}"#);
        assert!(valor.is_err(), "-01 no es JSON");
        let valor =
            analizar(r#"{"a": -0, "b": [-0,-0.0, -0e1, -0E+0, -10], "c": "-0 \" -0", "-0": -0}"#)
                .unwrap();
        assert_eq!(
            volcar(&valor),
            r#"{"a": 0, "b": [0, -0.0, -0.0, -0.0, -10], "c": "-0 \" -0", "-0": 0}"#
        );
        assert!(matches!(analizar("-0"), Ok(Value::Number(n)) if n.as_i64() == Some(0)));
        assert!(matches!(cargar("[-0]"), Ok(Some(v)) if volcar(&v) == "[0]"));
    }

    #[test]
    fn vuelca_como_json_dumps() {
        let valor = json!({"b": 1, "a": [true, null, "ñ\n\u{1}"], "c": {}, "d": []});
        assert_eq!(
            volcar(&valor),
            r#"{"b": 1, "a": [true, null, "ñ\n\u0001"], "c": {}, "d": []}"#,
            "una línea, orden de inserción y ensure_ascii=False"
        );
        assert_eq!(
            volcar_con_sangria(&json!({"a": [1, 2], "b": {}}), 1),
            "{\n \"a\": [\n  1,\n  2\n ],\n \"b\": {}\n}",
            "indent=1"
        );
    }

    #[test]
    fn los_flotantes_salen_como_repr() {
        for (numero, texto) in [
            (1.5, "1.5"),
            (100_000.0, "100000.0"),
            (1e16, "1e+16"),
            (1.5e-5, "1.5e-05"),
            (0.0001, "0.0001"),
            (-0.0, "-0.0"),
            (123_456_789.123, "123456789.123"),
            (1e22, "1e+22"),
        ] {
            assert_eq!(flotante(numero), texto, "repr de {numero}");
        }
    }

    #[test]
    fn recorta_como_strip_de_python() {
        assert_eq!(
            recortar_py("\u{1c} a b\t\n\u{85}\u{1f}"),
            "a b",
            "quita los espacios de Unicode y los separadores 1c–1f"
        );
        assert_eq!(
            recortar_py("\u{1d}\u{1e}"),
            "",
            "solo separadores queda vacío"
        );
        assert_eq!(recortar_py("sin-espacios"), "sin-espacios", "sin cambios");
    }

    #[test]
    fn la_veracidad_es_la_de_python() {
        assert!(!verdadero(Some(&json!(0.0))), "0.0 es falso");
        assert!(
            verdadero(Some(&json!("no"))),
            "una cadena no vacía es verdadera"
        );
        assert!(!verdadero(Some(&json!({}))), "un objeto vacío es falso");
        assert!(igual_a_uno(Some(&json!(true))), "True == 1");
        assert!(igual_a_uno(Some(&json!(1.0))), "1.0 == 1");
        assert!(!igual_a_uno(Some(&json!("1"))), "«1» no es 1");
    }
}
