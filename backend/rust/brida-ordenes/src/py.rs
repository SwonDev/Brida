//! Lo que las órdenes de Python escribían con `str()` y `repr()`: mismo texto byte a byte, para que quien las llama y
//! los registros no noten el cambio.

use brida_nucleo::estado::Fallo;
use serde_json::Value;
use std::fmt::Write as _;

/// Un número JSON como lo vuelve a escribir Python: los enteros tal cual y los reales con su
/// `repr` (`20.0`, no `20`).
pub(crate) fn numero(n: &serde_json::Number) -> String {
    if n.is_i64() || n.is_u64() {
        return n.to_string();
    }
    n.as_f64().map_or_else(|| n.to_string(), real)
}

/// `repr(f)` de un real de Python.
pub(crate) fn real(f: f64) -> String {
    if f.is_nan() {
        return "nan".to_owned();
    }
    if f.is_infinite() {
        return if f > 0.0 { "inf" } else { "-inf" }.to_owned();
    }
    let texto = f.to_string();
    if texto.contains(['.', 'e', 'E']) {
        texto
    } else if f.abs() < 1e16 {
        format!("{texto}.0")
    } else {
        // Python pasa a notación científica a partir de 1e16: 1e+16, 1.5e+20…
        let exp = format!("{f:e}");
        match exp.split_once('e') {
            Some((m, e)) if !e.starts_with('-') => format!("{m}e+{e}"),
            _ => exp,
        }
    }
}

/// `str(valor)` de Python para un valor JSON; `None` si falta.
pub(crate) fn texto_de(valor: Option<&Value>) -> String {
    match valor {
        None | Some(Value::Null) => "None".to_owned(),
        Some(Value::String(s)) => s.clone(),
        Some(otro) => representa(otro),
    }
}

/// `repr(valor)` de Python para un valor JSON (lo que sale dentro de una lista o un `dict`).
fn representa(valor: &Value) -> String {
    match valor {
        Value::Null => "None".to_owned(),
        Value::Bool(true) => "True".to_owned(),
        Value::Bool(false) => "False".to_owned(),
        Value::Number(n) => numero(n),
        Value::String(s) => repr(s),
        Value::Array(a) => format!(
            "[{}]",
            a.iter().map(representa).collect::<Vec<_>>().join(", ")
        ),
        Value::Object(o) => format!(
            "{{{}}}",
            o.iter()
                .map(|(k, v)| format!("{}: {}", repr(k), representa(v)))
                .collect::<Vec<_>>()
                .join(", ")
        ),
    }
}

/// `repr(texto)` de Python: comillas simples salvo que el texto lleve simples y no dobles, y los
/// caracteres no imprimibles escapados.
pub(crate) fn repr(texto: &str) -> String {
    let comilla = if texto.contains('\'') && !texto.contains('"') {
        '"'
    } else {
        '\''
    };
    let mut salida = String::from(comilla);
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
            c if u32::from(c) < 0x20 || (0x7f..=0xa0).contains(&u32::from(c)) || c == '\u{ad}' => {
                let _ = write!(salida, "\\x{:02x}", u32::from(c));
            }
            c => salida.push(c),
        }
    }
    salida.push(comilla);
    salida
}

/// `texto.splitlines()` de Python: corta también en `\r`, `\v`, `\f`, `\x1c`-`\x1e`, `\x85`,
/// U+2028 y U+2029, y `\r\n` cuenta como un solo corte.
pub(crate) fn lineas(texto: &str) -> Vec<&str> {
    let mut salida = Vec::new();
    let mut inicio = 0;
    let mut iter = texto.char_indices().peekable();
    while let Some((i, c)) = iter.next() {
        let corte = matches!(
            c,
            '\n' | '\r'
                | '\u{b}'
                | '\u{c}'
                | '\u{1c}'
                | '\u{1d}'
                | '\u{1e}'
                | '\u{85}'
                | '\u{2028}'
                | '\u{2029}'
        );
        if corte {
            salida.push(&texto[inicio..i]);
            let mut fin = i + c.len_utf8();
            if c == '\r' && iter.peek().is_some_and(|(_, s)| *s == '\n') {
                iter.next();
                fin += 1;
            }
            inicio = fin;
        }
    }
    if inicio < texto.len() {
        salida.push(&texto[inicio..]);
    }
    salida
}

/// `str.isspace()` de Python sobre un carácter: el espacio de Unicode más los separadores
/// `\x1c`–`\x1f`.
pub(crate) fn espacio(c: char) -> bool {
    c.is_whitespace() || ('\u{1c}'..='\u{1f}').contains(&c)
}

pub(crate) use brida_nucleo::json_py::cargar as cargar_json;

/// `util.leer_json(ruta, None)`: el JSON del archivo, o `None` si no se abre, no es UTF-8 o no
/// es JSON. `Err(Original)` en los mismos casos que [`cargar_json`].
pub(crate) fn leer_json(ruta: &str) -> Result<Option<Value>, Fallo> {
    match std::fs::read(ruta).map(String::from_utf8) {
        Ok(Ok(texto)) => cargar_json(&texto),
        _ => Ok(None),
    }
}

/// `a == b` de Python entre dos valores JSON: los diccionarios sin orden de claves, las listas en
/// orden y los números por su valor exacto (`1 == 1.0 == True`, `2**53 + 1 != 2.0**53`).
pub(crate) fn igual(a: &Value, b: &Value) -> bool {
    match (a, b) {
        (Value::Array(x), Value::Array(y)) => {
            x.len() == y.len() && x.iter().zip(y).all(|(u, v)| igual(u, v))
        }
        (Value::Object(x), Value::Object(y)) => {
            x.len() == y.len() && x.iter().all(|(k, v)| y.get(k).is_some_and(|w| igual(v, w)))
        }
        _ => match (cifra(a), cifra(b)) {
            (Some(x), Some(y)) => x.igual(y),
            _ => a == b,
        },
    }
}

/// Un número de Python leído de JSON: los booleanos son los enteros 0 y 1.
#[derive(Clone, Copy)]
enum Cifra {
    Entera(i128),
    Real(f64),
}

impl Cifra {
    #[expect(
        clippy::float_cmp,
        reason = "el `==` de Python compara los reales por su valor exacto"
    )]
    fn igual(self, otra: Self) -> bool {
        match (self, otra) {
            (Self::Entera(x), Self::Entera(y)) => x == y,
            (Self::Real(x), Self::Real(y)) => x == y,
            (Self::Entera(e), Self::Real(r)) | (Self::Real(r), Self::Entera(e)) => {
                // Exacto, como CPython: un real solo iguala a un entero si es entero y es el mismo.
                r.is_finite() && r.fract() == 0.0 && format!("{r:.0}").parse::<i128>() == Ok(e)
            }
        }
    }
}

fn cifra(valor: &Value) -> Option<Cifra> {
    match valor {
        Value::Bool(b) => Some(Cifra::Entera(i128::from(*b))),
        Value::Number(n) => n
            .as_i64()
            .map(|i| Cifra::Entera(i128::from(i)))
            .or_else(|| n.as_u64().map(|u| Cifra::Entera(i128::from(u))))
            .or_else(|| n.as_f64().map(Cifra::Real)),
        _ => None,
    }
}

#[cfg(test)]
mod pruebas {
    use super::{lineas, real, repr, texto_de};
    use serde_json::json;

    #[test]
    fn repr_y_str_como_python() {
        assert_eq!(repr("hola\n"), "'hola\\n'");
        assert_eq!(repr("l'x"), "\"l'x\"");
        assert_eq!(repr("'\""), "'\\'\"'");
        assert_eq!(texto_de(None), "None");
        assert_eq!(texto_de(Some(&json!(["a", true]))), "['a', True]");
        assert_eq!(real(1.5), "1.5");
        assert_eq!(real(3.0), "3.0");
        assert_eq!(real(1e16), "1e+16");
    }

    #[test]
    fn igual_compara_como_python() {
        use super::igual;
        assert!(igual(
            &json!({"a": 1, "b": [true]}),
            &json!({"b": [1.0], "a": 1})
        ));
        assert!(!igual(
            &json!(9_007_199_254_740_993_i64),
            &json!(9_007_199_254_740_992.0)
        ));
        assert!(!igual(&json!("1"), &json!(1)));
        assert!(!igual(&json!([1, 2]), &json!([2, 1])));
        assert!(igual(&json!(null), &json!(null)));
        assert!(!igual(&json!(0.5), &json!(0)));
    }

    #[test]
    fn lineas_corta_como_splitlines() {
        assert_eq!(lineas("a\r\nb\rc\n"), vec!["a", "b", "c"]);
        assert_eq!(lineas("a\n\nb"), vec!["a", "", "b"]);
        assert_eq!(lineas(""), Vec::<&str>::new());
    }
}
