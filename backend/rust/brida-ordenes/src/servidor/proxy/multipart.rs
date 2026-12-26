//! El `model` de un cuerpo `multipart/form-data` (la transcripción de audio), como
//! `modalidades.modelo_de_peticion`: el primer campo `model`, con su texto sin espacios a los lados,
//! o `None` si está vacío o no es UTF-8.
//!
//! Con varios campos `model` no hay destino.
//!
//! El original lo lee con el analizador de correo de Python (`BytesParser(policy=HTTP)`), que
//! tolera mucho más de lo que mandan los clientes. El port lee solo la forma estricta: la frontera
//! de la cabecera, cada delimitador al principio de una línea `\r\n` y seguido de `\r\n` (o del
//! cierre `--` al final), partes con cabeceras `Nombre: valor` en ASCII (solo `Content-Disposition`
//! y `Content-Type`, sin anidar) y parámetros simples. Lo demás deriva.

use crate::servidor::cuerpo;
use crate::servidor::gestor::{Fallo, Gestor};

/// Las cabeceras de una parte: nombre en minúsculas y valor.
type Cabeceras = Vec<(String, String)>;

const DERIVA: Fallo = Fallo::NoPortado("un multipart fuera de la forma estricta");

/// `modelo_de_peticion(ruta, tipo, cuerpo)` con un `tipo` que empieza por `multipart/form-data`.
pub(super) fn modelo(tipo: &str, cuerpo: &[u8]) -> Result<Option<String>, Fallo> {
    let frontera = frontera(tipo).ok_or(DERIVA)?;
    let mut campos = Vec::new();
    for parte in partes(cuerpo, frontera.as_bytes())? {
        let (cabeceras, contenido) = separar(parte)?;
        if nombre(&cabeceras)?.as_deref() == Some("model") {
            campos.push(contenido);
        }
    }
    // Con varios `model`, el servidor de la modalidad podría leer otro que el comprobado contra el
    // catálogo: sin uno solo no hay destino.
    let [contenido] = campos.as_slice() else {
        return Ok(None);
    };
    let Ok(texto) = std::str::from_utf8(contenido) else {
        return Ok(None);
    };
    // `str.strip()` de Python también quita los espacios de Unicode; el ASCII basta para los ids.
    // Los saltos de línea del valor se conservan, como al leer por líneas.
    if !texto.is_ascii() {
        return Err(DERIVA);
    }
    let modelo = texto.trim_matches(|c: char| {
        c.is_ascii_whitespace() || ('\x1c'..='\x1f').contains(&c) || c == '\x0b'
    });
    Ok((!modelo.is_empty()).then(|| modelo.to_owned()))
}

/// Por qué no se admite el formulario: un campo que no está en la lista, o que no se puede leer de una
/// sola forma.
pub(super) fn rechazo(gestor: &Gestor, tipo: &str, crudo: &[u8]) -> Option<String> {
    match nombres(tipo, crudo) {
        Ok(nombres) => cuerpo::motivo_formulario(gestor, &nombres),
        Err(_) => Some(cuerpo::motivo(gestor, "formulario_ilegible", &[])),
    }
}

/// `modalidades.campos_de_formulario`: los nombres de sus campos.
fn nombres(tipo: &str, cuerpo: &[u8]) -> Result<Vec<String>, Fallo> {
    let frontera = frontera(tipo).ok_or(DERIVA)?;
    partes(cuerpo, frontera.as_bytes())?
        .into_iter()
        .map(|parte| {
            let (cabeceras, _) = separar(parte)?;
            nombre(&cabeceras)?.filter(|n| !n.is_empty()).ok_or(DERIVA)
        })
        .collect()
}

/// La frontera de `multipart/form-data; boundary=…` (o `boundary="…"`), con caracteres seguros.
fn frontera(tipo: &str) -> Option<String> {
    let resto = tipo.strip_prefix("multipart/form-data;")?;
    let valor = resto
        .strip_prefix(' ')
        .unwrap_or(resto)
        .strip_prefix("boundary=")?;
    let valor = valor
        .strip_prefix('"')
        .and_then(|v| v.strip_suffix('"'))
        .unwrap_or(valor);
    let segura = |c: char| c.is_ascii_alphanumeric() || c == '-' || c == '_';
    (!valor.is_empty() && valor.len() <= 70 && valor.chars().all(segura)).then(|| valor.to_owned())
}

/// Las partes entre delimitadores. Cada aparición de `--frontera` tiene que empezar el cuerpo o
/// seguir a `\r\n`, e ir seguida de `\r\n`; la última es el cierre `--frontera--`, con solo saltos de
/// línea detrás.
fn partes<'a>(cuerpo: &'a [u8], frontera: &[u8]) -> Result<Vec<&'a [u8]>, Fallo> {
    let delimitador = [b"--", frontera].concat();
    let posiciones: Vec<usize> = cuerpo
        .windows(delimitador.len())
        .enumerate()
        .filter_map(|(i, v)| (v == delimitador.as_slice()).then_some(i))
        .collect();
    let (Some(&0), Some(&ultima)) = (posiciones.first(), posiciones.last()) else {
        return Err(DERIVA);
    };
    let cierre = &cuerpo[ultima + delimitador.len()..];
    let final_limpio = cierre.strip_prefix(b"--").is_some_and(|resto| {
        let (saltos, suelto) = resto.as_chunks::<2>();
        suelto.is_empty() && saltos.iter().all(|salto| salto == b"\r\n")
    });
    if posiciones.len() < 2 || !final_limpio {
        return Err(DERIVA);
    }
    let mut partes = Vec::new();
    for par in posiciones.windows(2) {
        let (inicio, fin) = (par[0] + delimitador.len(), par[1]);
        let parte = cuerpo
            .get(inicio..fin)
            .and_then(|p| p.strip_prefix(b"\r\n"))
            .and_then(|p| p.strip_suffix(b"\r\n"))
            .ok_or(DERIVA)?;
        partes.push(parte);
    }
    Ok(partes)
}

/// Las cabeceras (nombre en minúsculas y valor) y el contenido de una parte.
fn separar(parte: &[u8]) -> Result<(Cabeceras, &[u8]), Fallo> {
    let (bloque, contenido) = if let Some(contenido) = parte.strip_prefix(b"\r\n") {
        (&b""[..], contenido)
    } else {
        let corte = parte
            .windows(4)
            .position(|v| v == b"\r\n\r\n")
            .ok_or(DERIVA)?;
        (&parte[..corte], &parte[corte + 4..])
    };
    let bloque = std::str::from_utf8(bloque).map_err(|_| DERIVA)?;
    let mut cabeceras: Cabeceras = Vec::new();
    for linea in bloque.split("\r\n").filter(|l| !l.is_empty()) {
        let (nombre, valor) = linea.split_once(": ").ok_or(DERIVA)?;
        let nombre = nombre.to_ascii_lowercase();
        let imprimible = |c: char| (' '..='~').contains(&c);
        let conocida = ["content-disposition", "content-type"].contains(&nombre.as_str());
        let anidada = nombre == "content-type" && {
            let tipo = valor.to_ascii_lowercase();
            tipo.starts_with("multipart") || tipo.starts_with("message")
        };
        if !conocida
            || anidada
            || !valor.chars().all(imprimible)
            || cabeceras.iter().any(|(n, _)| *n == nombre)
        {
            return Err(DERIVA);
        }
        cabeceras.push((nombre, valor.trim().to_owned()));
    }
    Ok((cabeceras, contenido))
}

/// `get_param("name", header="content-disposition")`: `form-data; name="…"` (o sin comillas), con
/// parámetros simples. Sin `Content-Disposition`, `None`.
fn nombre(cabeceras: &[(String, String)]) -> Result<Option<String>, Fallo> {
    let Some((_, valor)) = cabeceras.iter().find(|(n, _)| n == "content-disposition") else {
        return Ok(None);
    };
    let mut trozos = valor.split(';');
    if trozos.next().map(str::trim) != Some("form-data") {
        return Err(DERIVA);
    }
    let mut nombre = None;
    for trozo in trozos {
        let (clave, dato) = trozo.trim().split_once('=').ok_or(DERIVA)?;
        let dato = match dato.strip_prefix('"') {
            Some(entre) => entre
                .strip_suffix('"')
                .filter(|d| !d.contains(['"', '\\']))
                .ok_or(DERIVA)?,
            None if !dato.is_empty()
                && dato
                    .chars()
                    .all(|c| c.is_ascii_alphanumeric() || "-_.".contains(c)) =>
            {
                dato
            }
            None => return Err(DERIVA),
        };
        if !clave.chars().all(|c| c.is_ascii_lowercase()) || clave.is_empty() {
            return Err(DERIVA);
        }
        if clave == "name" {
            if nombre.is_some() {
                return Err(DERIVA);
            }
            nombre = Some(dato.to_owned());
        }
    }
    Ok(nombre)
}

#[cfg(test)]
mod pruebas {
    use super::*;

    const TIPO: &str = "multipart/form-data; boundary=XyZ";

    /// `Err(())` si deriva.
    fn leer(tipo: &str, cuerpo: &[u8]) -> Result<Option<String>, ()> {
        modelo(tipo, cuerpo).map_err(|_| ())
    }

    /// Lo que el original lee con `BytesParser`: el primer `model`, sin espacios; vacío o no UTF-8
    /// es `None`. Lo que el analizador de correo leería de otra forma deriva (`None` aquí).
    #[test]
    fn lee_el_model_de_la_forma_estricta() {
        let audio = b"--XyZ\r\nContent-Disposition: form-data; name=\"file\"; filename=\"a.wav\"\r\nContent-Type: audio/wav\r\n\r\n\x00\xff\r\n";
        let cuerpo = [
            &audio[..],
            b"--XyZ\r\nContent-Disposition: form-data; name=model\r\n\r\n whisper \r\n--XyZ--\r\n",
        ]
        .concat();
        assert_eq!(leer(TIPO, &cuerpo), Ok(Some("whisper".into())));
        assert_eq!(
            leer(
                "multipart/form-data; boundary=\"XyZ\"",
                b"--XyZ\r\nContent-Disposition: form-data; name=\"model\"\r\n\r\n\r\n--XyZ--"
            ),
            Ok(None)
        );
        assert_eq!(
            leer(
                TIPO,
                b"--XyZ\r\nContent-Disposition: form-data; name=\"model\"\r\n\r\n\xff\r\n--XyZ--"
            ),
            Ok(None)
        );
        assert_eq!(
            leer(
                TIPO,
                b"--XyZ\r\nContent-Type: text/plain\r\n\r\nx\r\n--XyZ--"
            ),
            Ok(None)
        );
        // Un delimitador tras un salto suelto, sin cierre o con cabeceras plegadas: deriva.
        for raro in [
            &b"--XyZ\r\nContent-Disposition: form-data; name=model\r\n\r\nw\n--XyZ\r\n--XyZ--"[..],
            b"--XyZ\r\nContent-Disposition: form-data; name=model\r\n\r\nw",
            b"--XyZ\r\nContent-Disposition: form-data;\r\n name=model\r\n\r\nw\r\n--XyZ--",
            b"preambulo\r\n--XyZ\r\nContent-Disposition: form-data; name=model\r\n\r\nw\r\n--XyZ--",
            "--XyZ\r\nContent-Disposition: form-data; name=model\r\n\r\nñ\r\n--XyZ--".as_bytes(),
        ] {
            assert_eq!(
                leer(TIPO, raro),
                Err(()),
                "{}",
                String::from_utf8_lossy(raro)
            );
        }
        let doble = b"--XyZ\r\nContent-Disposition: form-data; name=model\r\n\r\na\r\n--XyZ\r\nContent-Disposition: form-data; name=model\r\n\r\nb\r\n--XyZ--";
        assert_eq!(leer(TIPO, doble), Ok(None), "varios `model`");
        assert_eq!(
            leer("multipart/form-data; charset=x; boundary=XyZ", b"--XyZ--"),
            Err(())
        );
    }
}
