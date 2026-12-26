//! El texto de los errores con los que `json.load(open(ruta, encoding="utf-8"))` rechaza un
//! archivo: `UnicodeDecodeError` del códec UTF-8 y `JSONDecodeError` del escáner de C de `json`,
//! con sus mismas posiciones. El gestor los anota al leer el catálogo, también al releerlo con el
//! servidor en marcha.
//!
//! Solo se dan los textos que no cambian entre versiones de Python. La coma final (`[1,]`,
//! `{"a": 1,}`) da «Expecting value» o «Expecting property name…» hasta 3.12 e «Illegal trailing
//! comma…» desde 3.13, así que no se responde, y tampoco un anidamiento hondo, que acaba en
//! `RecursionError`.

use std::str::Utf8Error;

/// Más hondo que esto, el escáner de C podría acabar en `RecursionError`.
const HONDURA_MAXIMA: usize = 100;

/// `str(UnicodeDecodeError)` del códec UTF-8 al leer `bytes` entero.
pub(super) fn error_utf8(bytes: &[u8], error: Utf8Error) -> String {
    let inicio = error.valid_up_to();
    let (fin, motivo) = match error.error_len() {
        None => (bytes.len(), "unexpected end of data"),
        Some(largo) => {
            let primero = bytes.get(inicio).copied().unwrap_or_default();
            let motivo = if matches!(primero, 0x80..=0xC1 | 0xF5..=0xFF) {
                "invalid start byte"
            } else {
                "invalid continuation byte"
            };
            (inicio + largo, motivo)
        }
    };
    if fin - inicio <= 1 {
        let byte = bytes.get(inicio).copied().unwrap_or_default();
        format!("'utf-8' codec can't decode byte 0x{byte:02x} in position {inicio}: {motivo}")
    } else {
        format!(
            "'utf-8' codec can't decode bytes in position {inicio}-{}: {motivo}",
            fin - 1
        )
    }
}

/// `str(JSONDecodeError)` de `json.loads` sobre el texto de un archivo abierto en modo texto
/// (con los saltos de línea universales), o `None` si Python lo lee, si el texto depende de la
/// versión o si el escáner podría quedarse sin pila.
pub(super) fn error_json(texto: &str) -> Option<String> {
    let caracteres: Vec<char> = saltos_universales(texto);
    let Err(Error::Mensaje(mensaje, posicion)) = analizar(&caracteres) else {
        return None;
    };
    let antes = caracteres.get(..posicion)?;
    let linea = antes.iter().filter(|c| **c == '\n').count() + 1;
    let columna = posicion - antes.iter().rposition(|c| *c == '\n').map_or(0, |i| i + 1) + 1;
    Some(format!(
        "{mensaje}: line {linea} column {columna} (char {posicion})"
    ))
}

/// Lo que `TextIOWrapper` con `newline=None` entrega: `\r\n` y `\r` pasan a `\n`.
fn saltos_universales(texto: &str) -> Vec<char> {
    let mut salida = Vec::with_capacity(texto.len());
    let mut caracteres = texto.chars().peekable();
    while let Some(c) = caracteres.next() {
        if c == '\r' {
            if caracteres.peek() == Some(&'\n') {
                caracteres.next();
            }
            salida.push('\n');
        } else {
            salida.push(c);
        }
    }
    salida
}

enum Error {
    /// El mensaje del `JSONDecodeError` y su posición, en caracteres.
    Mensaje(&'static str, usize),
    /// Un caso cuyo texto depende de la versión de Python o que podría lanzar otra cosa.
    Incierto,
}

/// `JSONDecoder.decode`: el BOM, el valor y lo que sobra.
fn analizar(s: &[char]) -> Result<(), Error> {
    if s.first() == Some(&'\u{feff}') {
        return Err(Error::Mensaje(
            "Unexpected UTF-8 BOM (decode using utf-8-sig)",
            0,
        ));
    }
    let inicio = blancos(s, 0);
    let fin = valor(s, inicio, 0)?;
    let fin = blancos(s, fin);
    if fin == s.len() {
        Ok(())
    } else {
        Err(Error::Mensaje("Extra data", fin))
    }
}

fn blancos(s: &[char], mut i: usize) -> usize {
    while matches!(s.get(i), Some(' ' | '\t' | '\n' | '\r')) {
        i += 1;
    }
    i
}

fn es(s: &[char], i: usize, c: char) -> bool {
    s.get(i) == Some(&c)
}

fn digito(s: &[char], i: usize) -> bool {
    s.get(i).is_some_and(char::is_ascii_digit)
}

/// `scan_once`: un valor desde `i`; su fin, o «Expecting value» en `i` (el `StopIteration`).
fn valor(s: &[char], i: usize, hondura: usize) -> Result<usize, Error> {
    let esperaba = Err(Error::Mensaje("Expecting value", i));
    let Some(&c) = s.get(i) else {
        return esperaba;
    };
    let literal = |texto: &str| {
        let largo = texto.chars().count();
        (s.len() > i + largo - 1
            && s.get(i..i + largo)
                .is_some_and(|tramo| tramo.iter().copied().eq(texto.chars())))
        .then_some(i + largo)
    };
    let constante = match c {
        '"' => return cadena(s, i + 1),
        '{' => return objeto(s, i + 1, hondura + 1),
        '[' => return lista(s, i + 1, hondura + 1),
        'n' => literal("null"),
        't' => literal("true"),
        'f' => literal("false"),
        'N' => literal("NaN"),
        'I' => literal("Infinity"),
        '-' => literal("-Infinity"),
        _ => None,
    };
    if let Some(fin) = constante {
        return Ok(fin);
    }
    numero(s, i).map_or(esperaba, Ok)
}

/// `_match_number_unicode`: el fin del número, o `None` si no empieza uno.
fn numero(s: &[char], inicio: usize) -> Option<usize> {
    let ultimo = s.len().checked_sub(1)?;
    let mut i = inicio;
    if es(s, i, '-') {
        i += 1;
        if i > ultimo {
            return None;
        }
    }
    match s.get(i) {
        Some('1'..='9') => {
            i += 1;
            while digito(s, i) {
                i += 1;
            }
        }
        Some('0') => i += 1,
        _ => return None,
    }
    if i < ultimo && es(s, i, '.') && digito(s, i + 1) {
        i += 2;
        while digito(s, i) {
            i += 1;
        }
    }
    if i < ultimo && matches!(s.get(i), Some('e' | 'E')) {
        let exponente = i;
        i += 1;
        if i < ultimo && matches!(s.get(i), Some('-' | '+')) {
            i += 1;
        }
        while digito(s, i) {
            i += 1;
        }
        if !digito(s, i - 1) {
            i = exponente;
        }
    }
    Some(i)
}

/// `scanstring_unicode` con `strict`: `i` es el primer carácter tras la comilla.
fn cadena(s: &[char], mut fin: usize) -> Result<usize, Error> {
    let comienzo = fin - 1;
    let sin_cerrar = Error::Mensaje("Unterminated string starting at", comienzo);
    loop {
        let mut siguiente = fin;
        let mut c = None;
        while let Some(&d) = s.get(siguiente) {
            if d == '"' || d == '\\' {
                c = Some(d);
                break;
            }
            if d <= '\u{1f}' {
                return Err(Error::Mensaje("Invalid control character at", siguiente));
            }
            siguiente += 1;
        }
        let Some(c) = c else {
            return Err(sin_cerrar);
        };
        siguiente += 1;
        if c == '"' {
            return Ok(siguiente);
        }
        let Some(&escape) = s.get(siguiente) else {
            return Err(sin_cerrar);
        };
        if escape == 'u' {
            siguiente += 1;
            fin = siguiente + 4;
            if fin >= s.len() {
                return Err(Error::Mensaje("Invalid \\uXXXX escape", siguiente - 1));
            }
            let alto =
                hex4(s, siguiente).ok_or(Error::Mensaje("Invalid \\uXXXX escape", fin - 5))?;
            siguiente = fin;
            // Un sustituto alto seguido de `\u`: se leen otras cuatro cifras.
            if (0xD800..=0xDBFF).contains(&alto)
                && fin + 6 < s.len()
                && es(s, siguiente, '\\')
                && es(s, siguiente + 1, 'u')
            {
                fin += 6;
                hex4(s, siguiente + 2).ok_or(Error::Mensaje("Invalid \\uXXXX escape", fin - 5))?;
            }
        } else {
            fin = siguiente + 1;
            if !matches!(escape, '"' | '\\' | '/' | 'b' | 'f' | 'n' | 'r' | 't') {
                return Err(Error::Mensaje("Invalid \\escape", fin - 2));
            }
        }
    }
}

fn hex4(s: &[char], i: usize) -> Option<u32> {
    let tramo = s.get(i..i + 4)?;
    tramo
        .iter()
        .try_fold(0, |n, c| c.to_digit(16).map(|d| n * 16 + d))
}

/// `_parse_object_unicode`: `i` es el primer carácter tras la llave.
fn objeto(s: &[char], i: usize, hondura: usize) -> Result<usize, Error> {
    if hondura > HONDURA_MAXIMA {
        return Err(Error::Incierto);
    }
    let mut i = blancos(s, i);
    if es(s, i, '}') {
        return Ok(i + 1);
    }
    loop {
        if !es(s, i, '"') {
            return Err(Error::Mensaje(
                "Expecting property name enclosed in double quotes",
                i,
            ));
        }
        i = blancos(s, cadena(s, i + 1)?);
        if !es(s, i, ':') {
            return Err(Error::Mensaje("Expecting ':' delimiter", i));
        }
        i = blancos(s, valor(s, blancos(s, i + 1), hondura)?);
        if es(s, i, '}') {
            return Ok(i + 1);
        }
        if !es(s, i, ',') {
            return Err(Error::Mensaje("Expecting ',' delimiter", i));
        }
        i = blancos(s, i + 1);
        if es(s, i, '}') {
            return Err(Error::Incierto);
        }
    }
}

/// `_parse_array_unicode`: `i` es el primer carácter tras el corchete.
fn lista(s: &[char], i: usize, hondura: usize) -> Result<usize, Error> {
    if hondura > HONDURA_MAXIMA {
        return Err(Error::Incierto);
    }
    let mut i = blancos(s, i);
    if es(s, i, ']') {
        return Ok(i + 1);
    }
    loop {
        i = blancos(s, valor(s, i, hondura)?);
        if es(s, i, ']') {
            return Ok(i + 1);
        }
        if !es(s, i, ',') {
            return Err(Error::Mensaje("Expecting ',' delimiter", i));
        }
        i = blancos(s, i + 1);
        if es(s, i, ']') {
            return Err(Error::Incierto);
        }
    }
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn los_errores_de_json_son_los_de_python() {
        // Salidas de `str(e)` de CPython 3.12 y 3.15, iguales en las dos.
        for (texto, esperado) in [
            ("", "Expecting value: line 1 column 1 (char 0)"),
            (
                "{",
                "Expecting property name enclosed in double quotes: line 1 column 2 (char 1)",
            ),
            ("[1 2]", "Expecting ',' delimiter: line 1 column 4 (char 3)"),
            (
                "\"a",
                "Unterminated string starting at: line 1 column 1 (char 0)",
            ),
            (
                "{\"a\" 1}",
                "Expecting ':' delimiter: line 1 column 6 (char 5)",
            ),
            ("\"\\x\"", "Invalid \\escape: line 1 column 2 (char 1)"),
            (
                "\"\\u12\"",
                "Invalid \\uXXXX escape: line 1 column 3 (char 2)",
            ),
            ("1 2", "Extra data: line 1 column 3 (char 2)"),
            (
                "\"a\u{1}\"",
                "Invalid control character at: line 1 column 3 (char 2)",
            ),
            (
                "\u{feff}{}",
                "Unexpected UTF-8 BOM (decode using utf-8-sig): line 1 column 1 (char 0)",
            ),
            ("nul", "Expecting value: line 1 column 1 (char 0)"),
            ("[", "Expecting value: line 1 column 2 (char 1)"),
            ("-", "Expecting value: line 1 column 1 (char 0)"),
            ("1e", "Extra data: line 1 column 2 (char 1)"),
            ("01", "Extra data: line 1 column 2 (char 1)"),
            ("[1,,2]", "Expecting value: line 1 column 4 (char 3)"),
            (
                "{\"a\":1,,}",
                "Expecting property name enclosed in double quotes: line 1 column 8 (char 7)",
            ),
            (
                "{\r\n\"ñ\": x}",
                "Expecting value: line 2 column 6 (char 7)",
            ),
        ] {
            assert_eq!(error_json(texto).as_deref(), Some(esperado), "{texto:?}");
        }
    }

    #[test]
    fn lo_que_python_lee_o_cambia_con_la_version_no_se_responde() {
        for texto in [
            "NaN",
            "[-Infinity]",
            "{\"a\": 1e400}",
            "[1,]",
            "{\"a\": 1,}",
            &"[".repeat(200),
        ] {
            assert_eq!(error_json(texto), None, "{texto:?}");
        }
    }

    #[test]
    fn los_errores_de_utf8_son_los_de_python() {
        for (bytes, esperado) in [
            (
                &b"\xff"[..],
                "'utf-8' codec can't decode byte 0xff in position 0: invalid start byte",
            ),
            (
                b"a\x80",
                "'utf-8' codec can't decode byte 0x80 in position 1: invalid start byte",
            ),
            (
                b"\xc0\x80",
                "'utf-8' codec can't decode byte 0xc0 in position 0: invalid start byte",
            ),
            (
                b"\xe2(\xa1",
                "'utf-8' codec can't decode byte 0xe2 in position 0: invalid continuation byte",
            ),
            (
                b"\xe2\x82(",
                "'utf-8' codec can't decode bytes in position 0-1: invalid continuation byte",
            ),
            (
                b"\xe2\x82",
                "'utf-8' codec can't decode bytes in position 0-1: unexpected end of data",
            ),
            (
                b"\xf0\x9f\x98(",
                "'utf-8' codec can't decode bytes in position 0-2: invalid continuation byte",
            ),
            (
                b"\xed\xa0\x80",
                "'utf-8' codec can't decode byte 0xed in position 0: invalid continuation byte",
            ),
            (
                b"\xf4\x90\x80\x80",
                "'utf-8' codec can't decode byte 0xf4 in position 0: invalid continuation byte",
            ),
            (
                b"\xc3",
                "'utf-8' codec can't decode byte 0xc3 in position 0: unexpected end of data",
            ),
        ] {
            let error = std::str::from_utf8(bytes).expect_err("no es UTF-8");
            assert_eq!(error_utf8(bytes, error), esperado);
        }
    }
}
