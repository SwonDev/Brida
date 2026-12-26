//! Las fechas de las señales (`senales._fecha`, `_edad_dias` y `ts`). `_fecha` prueba
//! `datetime.fromisoformat` y tres formatos de `strptime`: aquí se leen las formas ISO habituales
//! y se descarta lo que no empieza por un dígito, que ninguno de los dos lee. Lo demás se deriva.

use brida_nucleo::estado::Fallo;
use brida_nucleo::json_py;
use jiff::civil::{Date, DateTime, Time};
use jiff::tz::{Offset, TimeZone};
use jiff::{Timestamp, ZonedDateTime};
use serde_json::Value;

use crate::py;

/// `_fecha(texto)`: el instante, `None` si el original no lee la fecha, o `Err(Original)` si
/// solo él sabe leerla.
pub(crate) fn fecha(valor: Option<&Value>) -> Result<Option<Timestamp>, Fallo> {
    if !json_py::verdadero(valor) {
        return Ok(None);
    }
    let texto = py::texto_de(valor);
    let texto = texto.trim_matches(py::espacio).replace('Z', "+00:00");
    // Las dos vías empiezan por el año: sin un dígito delante no hay fecha.
    if !texto.chars().next().is_some_and(char::is_numeric) {
        return Ok(None);
    }
    iso(&texto).map(Some).ok_or(Fallo::Original)
}

/// `AAAA-MM-DD`, o con `T` o un espacio, `HH:MM[:SS[.fff|.ffffff]]` y un desfase `±HH:MM`
/// opcional. Sin desfase es hora local, como `astimezone()`; una hora local ambigua o que no existe
/// se deja al original.
fn iso(texto: &str) -> Option<Timestamp> {
    let cad = texto.as_bytes();
    let num = |desde: usize, n: usize| -> Option<i32> {
        let trozo = cad.get(desde..desde + n)?;
        trozo
            .iter()
            .all(u8::is_ascii_digit)
            .then(|| trozo.iter().fold(0, |a, d| a * 10 + i32::from(d - b'0')))
    };
    let sep = |pos: usize, c: u8| cad.get(pos) == Some(&c);
    if !(sep(4, b'-') && sep(7, b'-')) {
        return None;
    }
    let (ano, mes, dia) = (num(0, 4)?, num(5, 2)?, num(8, 2)?);
    if !(1970..=9000).contains(&ano) {
        return None;
    }
    let dia = Date::new(
        i16::try_from(ano).ok()?,
        i8::try_from(mes).ok()?,
        i8::try_from(dia).ok()?,
    )
    .ok()?;
    let mut hora = Time::midnight();
    let mut desfase = None;
    if cad.len() > 10 {
        if !(sep(10, b'T') || sep(10, b' ')) || !sep(13, b':') {
            return None;
        }
        let (hh, mm) = (num(11, 2)?, num(14, 2)?);
        let mut pos = 16;
        let (mut ss, mut micro) = (0, 0);
        if sep(pos, b':') {
            ss = num(pos + 1, 2)?;
            pos += 3;
            if sep(pos, b'.') {
                let cifras = cad[pos + 1..]
                    .iter()
                    .take_while(|c| c.is_ascii_digit())
                    .count();
                let fraccion = num(pos + 1, cifras)?;
                micro = match cifras {
                    3 => fraccion * 1000,
                    6 => fraccion,
                    _ => return None,
                };
                pos += 1 + cifras;
            }
        }
        if hh > 23 || mm > 59 || ss > 59 {
            return None;
        }
        hora = Time::new(
            i8::try_from(hh).ok()?,
            i8::try_from(mm).ok()?,
            i8::try_from(ss).ok()?,
            micro * 1000,
        )
        .ok()?;
        if pos < cad.len() {
            let signo = match cad[pos] {
                b'+' => 1,
                b'-' => -1,
                _ => return None,
            };
            let (dh, dm) = (num(pos + 1, 2)?, num(pos + 4, 2)?);
            if !sep(pos + 3, b':') || pos + 6 != cad.len() || dh > 23 || dm > 59 {
                return None;
            }
            desfase = Some(Offset::from_seconds(signo * (dh * 3600 + dm * 60)).ok()?);
        }
    }
    let civil = DateTime::from_parts(dia, hora);
    match desfase {
        Some(desfase) => desfase.to_timestamp(civil).ok(),
        None => TimeZone::system()
            .to_ambiguous_timestamp(civil)
            .unambiguous()
            .ok(),
    }
}

/// Los segundos de `desde` a `hasta`, como `timedelta.total_seconds()` (al microsegundo).
#[expect(
    clippy::as_conversions,
    clippy::cast_precision_loss,
    reason = "los microsegundos entre dos fechas de los años 1970-9000 caben de sobra en 53 bits"
)]
pub(super) fn segundos(desde: Timestamp, hasta: Timestamp) -> f64 {
    let micro = |t: Timestamp| t.as_microsecond();
    (micro(hasta) - micro(desde)) as f64 / 1e6
}

/// `ts(v)`: `datetime.fromtimestamp(float(v)).astimezone().isoformat(timespec="seconds")`, o
/// `None` si `v` es falso.
pub(super) fn iso_local(valor: Option<&Value>) -> Result<Value, Fallo> {
    if !json_py::verdadero(valor) {
        return Ok(Value::Null);
    }
    let Some(Value::Number(n)) = valor else {
        return Err(Fallo::Original);
    };
    let segundos = n
        .as_f64()
        .filter(|f| f.abs() < 9e15)
        .ok_or(Fallo::Original)?;
    let momento = crate::app::estado_app::marca(segundos)?;
    let local: ZonedDateTime = momento.to_zoned_datetime(TimeZone::system());
    if local.offset().seconds() % 60 != 0 || local.year() < 1000 {
        return Err(Fallo::Original);
    }
    Ok(Value::from(
        local.strftime("%Y-%m-%dT%H:%M:%S%:z").to_string(),
    ))
}

#[cfg(test)]
mod pruebas {
    use super::*;
    use serde_json::json;

    #[test]
    fn las_fechas_como_fromisoformat() {
        let utc = |t: &str| fecha(Some(&json!(t))).map(|f| f.map(|f| f.to_string()));
        assert_eq!(
            utc("2026-12-01T10:00:00Z"),
            Ok(Some("2026-12-01T10:00:00Z".to_owned()))
        );
        assert_eq!(
            utc(" 2026-12-01T10:00:00.250+01:00 "),
            Ok(Some("2026-12-01T09:00:00.25Z".to_owned()))
        );
        assert_eq!(utc("sin fecha"), Ok(None));
        assert_eq!(utc("   "), Ok(None));
        assert_eq!(fecha(Some(&json!(0))), Ok(None));
        // Lo que lee `strptime` con sus cifras sueltas, o una fecha imposible: al original.
        assert_eq!(utc("2026-1-5"), Err(Fallo::Original));
        assert_eq!(utc("2026-02-30"), Err(Fallo::Original));
        assert_eq!(utc("2026-12-01T10:00:00.25Z"), Err(Fallo::Original));
        assert_eq!(fecha(Some(&json!(2026))), Err(Fallo::Original));
    }

    #[test]
    fn los_segundos_al_microsegundo() {
        let t = |s: &str| s.parse::<Timestamp>().unwrap_or_else(|e| panic!("{e}"));
        assert!(
            (segundos(t("2026-01-01T00:00:00Z"), t("2026-01-02T00:00:00.5Z")) - 86_400.5).abs()
                < f64::EPSILON
        );
    }
}
