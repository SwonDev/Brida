//! `_puerto_simulado()` y `puertos_prueba.rango()`: el puerto del motor de prueba, validado dentro
//! del bloque de puertos de la suite, y `int()` de Python sobre un texto.

use crate::py;

/// `puertos_prueba`: `TAMANO`, `BASE_DEFECTO`, `BLOQUES_DEFECTO` y el intervalo TCP legal.
const TAMANO_BLOQUE: i64 = 10;
const BASE_DEFECTO: i64 = 8890;
const BLOQUES_DEFECTO: i64 = 3;
const PUERTO_MINIMO: i64 = 1024;
const PUERTO_MAXIMO: i64 = 65535;

/// Lo que da `_puerto_simulado()`.
#[derive(Debug, PartialEq, Eq)]
pub(super) enum Puerto {
    /// El puerto y el bloque `[desde, hasta)` de la suite en que cae.
    Bueno { puerto: i64, bloque: (i64, i64) },
    /// Su `ValueError`, con el mensaje del original.
    Malo(String),
    /// Lo que solo el original resuelve igual.
    Deriva,
}

/// `_puerto_simulado()` con el entorno del proceso.
pub(super) fn puerto_simulado() -> Puerto {
    let leer = |nombre| variable(nombre).map_err(|()| Puerto::Deriva);
    let entorno = (|| {
        Ok((
            leer("GESTOR_SIMULADO_PUERTO")?,
            leer("GESTOR_PUERTOS_PRUEBA_BASE")?,
            leer("GESTOR_PUERTOS_PRUEBA_BLOQUES")?,
        ))
    })();
    match entorno {
        Ok((crudo, base, bloques)) => puerto_de(
            crudo.as_deref(),
            bloque(base.as_deref(), bloques.as_deref()),
        ),
        Err(puerto) => puerto,
    }
}

/// `_puerto_simulado()`: `GESTOR_SIMULADO_PUERTO` vacío vale el último puerto del bloque; si no,
/// tiene que ser un número dentro del bloque de puertos de la suite (`None` si `rango()` lanza).
fn puerto_de(crudo: Option<&str>, bloque: Option<(i64, i64)>) -> Puerto {
    let numero = match crudo {
        None => None,
        Some(t) if !t.is_ascii() => return Puerto::Deriva,
        Some(t) if t.trim_matches(espacio_ascii).is_empty() => None,
        Some(t) => match int_py(t) {
            Entero::Valor(n) => Some(n),
            Entero::Invalido => {
                return Puerto::Malo(format!(
                    "GESTOR_SIMULADO_PUERTO no es un número: {}",
                    py::repr(t)
                ));
            }
            Entero::Deriva => return Puerto::Deriva,
        },
    };
    // `puertos_prueba.rango()` también lanza con una configuración mala: lo dice el original.
    let Some((desde, hasta)) = bloque else {
        return Puerto::Deriva;
    };
    match numero {
        Some(n) if !(desde..hasta).contains(&n) => Puerto::Malo(format!(
            "GESTOR_SIMULADO_PUERTO debe estar entre {desde} y {} (el bloque de puertos de la suite)",
            hasta - 1
        )),
        Some(puerto) => Puerto::Bueno {
            puerto,
            bloque: (desde, hasta),
        },
        None => Puerto::Bueno {
            puerto: hasta - 1,
            bloque: (desde, hasta),
        },
    }
}

/// `puertos_prueba.rango()` con `GESTOR_PUERTOS_PRUEBA_BASE` y `GESTOR_PUERTOS_PRUEBA_BLOQUES`,
/// como `[desde, hasta)`, o `None` donde `_leer_configuracion` lanzaría.
fn bloque(base: Option<&str>, bloques: Option<&str>) -> Option<(i64, i64)> {
    let base = base.unwrap_or_default().trim_matches(espacio_ascii);
    let base = if base.is_empty() {
        BASE_DEFECTO
    } else {
        entero(base)?
    };
    let bloques = match bloques {
        Some(t) if !t.is_empty() => entero(t)?,
        _ => BLOQUES_DEFECTO,
    };
    let ultimo = bloques
        .checked_mul(TAMANO_BLOQUE)
        .and_then(|n| n.checked_add(base - 1))?;
    let bien = (PUERTO_MINIMO..=PUERTO_MAXIMO).contains(&base)
        && base % TAMANO_BLOQUE == 0
        && bloques >= 1
        && ultimo <= PUERTO_MAXIMO;
    bien.then(|| (base, (base + TAMANO_BLOQUE).min(PUERTO_MAXIMO + 1)))
}

/// Un entero que `int()` lee como aquí; `None` si lanzaría o hay que derivar.
fn entero(texto: &str) -> Option<i64> {
    match int_py(texto) {
        Entero::Valor(n) => Some(n),
        Entero::Invalido | Entero::Deriva => None,
    }
}

/// Lo que da `int(texto)` en Python.
pub(in crate::app) enum Entero {
    Valor(i64),
    /// `int()` lanzaría `ValueError`.
    Invalido,
    /// Cifras o espacios no ASCII, o un entero de más de 64 bits.
    Deriva,
}

/// Los espacios ASCII que quita `str.strip()`.
pub(super) fn espacio_ascii(c: char) -> bool {
    espacio_int(c) || matches!(c, '\x1c'..='\x1f')
}

/// Los espacios ASCII que quita `int()`: no los separadores `\x1c`-`\x1f`, que `strip()` sí quita.
fn espacio_int(c: char) -> bool {
    matches!(c, ' ' | '\t'..='\r')
}

/// `int(texto)` en base 10: espacios alrededor, signo y guiones bajos sueltos entre cifras.
pub(in crate::app) fn int_py(texto: &str) -> Entero {
    if !texto.is_ascii() {
        return Entero::Deriva;
    }
    let limpio = texto.trim_matches(espacio_int);
    let cifras = limpio.strip_prefix(['+', '-']).unwrap_or(limpio).as_bytes();
    let bien = cifras.first().is_some_and(u8::is_ascii_digit)
        && cifras.last().is_some_and(u8::is_ascii_digit)
        && cifras.iter().all(|b| b.is_ascii_digit() || *b == b'_')
        && !cifras.windows(2).any(|par| par == b"__");
    if !bien {
        return Entero::Invalido;
    }
    limpio
        .replace('_', "")
        .parse()
        .map_or(Entero::Deriva, Entero::Valor)
}

/// Una variable de entorno: `Ok(None)` si falta y `Err` si no es UTF-8.
fn variable(nombre: &str) -> Result<Option<String>, ()> {
    match std::env::var(nombre) {
        Ok(valor) => Ok(Some(valor)),
        Err(std::env::VarError::NotPresent) => Ok(None),
        Err(std::env::VarError::NotUnicode(_)) => Err(()),
    }
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn el_bloque_sale_de_la_base_y_los_bloques() {
        assert_eq!(bloque(None, None), Some((8890, 8900)));
        assert_eq!(bloque(Some(" \t"), Some("")), Some((8890, 8900)));
        assert_eq!(bloque(Some(" 9000\n"), Some("2")), Some((9000, 9010)));
        assert_eq!(bloque(Some("1_030"), None), Some((1030, 1040)));
        assert_eq!(bloque(Some("65520"), Some("1")), Some((65520, 65530)));
        assert_eq!(
            bloque(Some("65530"), Some("1")),
            None,
            "el último puerto se sale"
        );
        assert_eq!(
            bloque(Some("65520"), Some("2")),
            None,
            "el segundo bloque se sale"
        );
        assert_eq!(bloque(Some("8895"), None), None, "base desalineada");
        assert_eq!(bloque(Some("1020"), None), None, "por debajo del mínimo");
        assert_eq!(
            bloque(Some("1030"), None),
            Some((1030, 1040)),
            "el primero alineado sobre el mínimo"
        );
        assert_eq!(bloque(Some("x"), None), None);
        assert_eq!(bloque(None, Some("0")), None);
        assert_eq!(bloque(None, Some(" ")), None, "int(' ') lanza");
        assert_eq!(bloque(None, Some("99999999999999999999")), None);
    }

    #[test]
    fn el_puerto_simulado_se_valida_como_el_original() {
        let bloque = Some((8890, 8900));
        let bueno = |puerto| Puerto::Bueno {
            puerto,
            bloque: (8890, 8900),
        };
        assert_eq!(puerto_de(None, bloque), bueno(8899));
        assert_eq!(puerto_de(Some(" "), bloque), bueno(8899));
        assert_eq!(puerto_de(Some("8890"), bloque), bueno(8890));
        assert_eq!(puerto_de(Some(" +8_897 "), bloque), bueno(8897));
        assert_eq!(
            puerto_de(Some("\x1c"), bloque),
            bueno(8899),
            "strip() sí lo quita"
        );
        assert!(matches!(
            puerto_de(Some("8899\x1f"), bloque),
            Puerto::Malo(_)
        ));
        let fuera = Puerto::Malo(
            "GESTOR_SIMULADO_PUERTO debe estar entre 8890 y 8899 (el bloque de puertos de la suite)"
                .to_owned(),
        );
        assert_eq!(puerto_de(Some("8900"), bloque), fuera);
        assert_eq!(puerto_de(Some("8889"), bloque), fuera);
        assert_eq!(
            puerto_de(Some("8_8x"), bloque),
            Puerto::Malo("GESTOR_SIMULADO_PUERTO no es un número: '8_8x'".to_owned())
        );
        assert_eq!(
            puerto_de(Some("x"), None),
            Puerto::Malo("GESTOR_SIMULADO_PUERTO no es un número: 'x'".to_owned()),
            "el número se lee antes que el bloque"
        );
        assert_eq!(puerto_de(Some("8890"), None), Puerto::Deriva);
        assert_eq!(puerto_de(None, None), Puerto::Deriva);
        assert_eq!(puerto_de(Some("٨٨٩٠"), bloque), Puerto::Deriva);
        assert_eq!(
            puerto_de(Some("99999999999999999999"), bloque),
            Puerto::Deriva
        );
    }

    #[test]
    fn int_py_lee_signos_espacios_y_guiones_bajos() {
        let valor = |t| match int_py(t) {
            Entero::Valor(n) => Some(n),
            _ => None,
        };
        assert_eq!(valor(" -0_7\x0b"), Some(-7));
        assert_eq!(valor("\x1f7"), None, "int() no quita los separadores");
        assert_eq!(valor("1__0"), None);
        assert_eq!(valor("_1"), None);
        assert_eq!(valor("1_"), None);
        assert_eq!(valor("+"), None);
        assert_eq!(valor(""), None);
        assert!(matches!(int_py("ñ"), Entero::Deriva));
    }
}
