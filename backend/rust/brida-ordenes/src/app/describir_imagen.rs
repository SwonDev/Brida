//! `modelos-control describir-imagen <ruta> --json` (`descripcion_imagen.despachar`): describe una
//! imagen de las generaciones con el VLM local de mlx-vlm.
//!
//! Se responden aquí la forma de la orden y las comprobaciones baratas de la imagen: la ruta, los
//! enlaces en sus componentes, que cuelgue de las generaciones, el tamaño, el tipo y los topes de
//! lado y de píxeles de la cabecera. Una imagen válida pide el motor, los pesos del registro, la
//! memoria, la decodificación con Pillow y el VLM en subprocesos: eso lo resuelve el original.

use std::fs;
use std::io::Read as _;
use std::path::Path;
use std::process::ExitCode;

use brida_nucleo::estado::Fallo;
use brida_nucleo::{Entorno, RutasBrida};
use serde_json::{Map, Value};

use super::artefactos::dentro;
use super::{arrancar, es_id_de_generacion, responder};

type Campos = Map<String, Value>;

/// `MAX_RUTA`, `MAX_LADO`, `MAX_PIXELES` y `generar.MAX_ENTRADA_BYTES`.
const MAX_RUTA: usize = 1024;
const MAX_LADO: u64 = 8192;
const MAX_PIXELES: u64 = 40_000_000;
const MAX_BYTES: u64 = 32 * 1024 * 1024;
/// `_CABECERA_BYTES`.
const CABECERA: u64 = 64 * 1024;
const FIRMA_PNG: &[u8] = b"\x89PNG\r\n\x1a\n";
const FIRMA_JPEG: &[u8] = b"\xff\xd8";

const NO_ES_DE_BRIDA: &str = "la imagen no está guardada por Brida o no se puede leer";

/// Responde `describir-imagen` o declina (`None`) antes de imprimir nada.
pub(super) fn ejecutar(argumentos: &[String]) -> Option<ExitCode> {
    let rutas = arrancar(argumentos)?;
    let respuesta = match argumentos {
        // Un id lo busca el original en la Galería y en el Estudio.
        [_, id, forma] if forma == "--json" && es_id_de_generacion(id) => Err(Fallo::Original),
        [_, ruta, forma] if forma == "--json" => validar_imagen(&rutas, ruta),
        _ => Ok(salida_error("orden", "uso: describir-imagen <ruta> --json")),
    };
    responder(&rutas, respuesta)
}

/// `_error(codigo, mensaje)`: el sobre de `_salida("error", …)`.
fn salida_error(codigo: &str, mensaje: &str) -> Campos {
    let error: Campos = [("codigo", codigo), ("mensaje", mensaje)]
        .into_iter()
        .map(|(k, v)| (k.to_owned(), Value::from(v)))
        .collect();
    [
        ("version_contrato", Value::from(1)),
        ("estado", Value::from("error")),
        ("error", Value::Object(error)),
        ("texto", Value::Null),
        ("modelo", Value::Null),
        ("duracion_s", Value::Null),
        ("accion", Value::Null),
    ]
    .into_iter()
    .map(|(k, v)| (k.to_owned(), v))
    .collect()
}

/// `_validar_imagen(ruta)` y, si pasa, la derivación del resto de `describir`.
fn validar_imagen(rutas: &RutasBrida, ruta: &str) -> Result<Campos, Fallo> {
    if !ruta_admitida(ruta) {
        return Ok(salida_error(
            "entrada",
            "la orden necesita la ruta de una imagen guardada por Brida",
        ));
    }
    let entorno = rutas.entorno();
    if enlace_en_componentes(entorno, ruta) || !es_archivo_de(entorno, ruta, rutas.generaciones()) {
        return Ok(salida_error("imagen", NO_ES_DE_BRIDA));
    }
    let real = entorno.real(ruta);
    let ilegible = || {
        Ok(salida_error(
            "imagen",
            "la imagen no se puede leer: solo PNG, JPEG o WebP de hasta 33,6 MB",
        ))
    };
    let tamano = fs::metadata(&real).map_err(|_| Fallo::Original)?.len();
    if !(1..=MAX_BYTES).contains(&tamano) {
        return ilegible();
    }
    // `_tipo_imagen` abre el archivo sin protegerse: un error de lectura lo responde el original.
    let cabeza = leer_cabecera(&real, CABECERA).map_err(|_| Fallo::Original)?;
    if !es_imagen(&cabeza) {
        return ilegible();
    }
    if let Some((ancho, alto)) = dimensiones(&cabeza)
        && let Some(motivo) = fuera_de_topes(ancho, alto)
    {
        return Ok(salida_error("imagen", &motivo));
    }
    // El motor, los pesos, la memoria, Pillow y el VLM son del original.
    Err(Fallo::Original)
}

/// Una ruta no vacía de hasta 1024 caracteres y sin caracteres de control.
fn ruta_admitida(ruta: &str) -> bool {
    !ruta.is_empty() && ruta.chars().count() <= MAX_RUTA && !ruta.chars().any(|c| c < ' ')
}

/// `_enlace_en_componentes(ruta)`: algún componente de la ruta absoluta es un enlace. Un componente
/// que no existe corta la búsqueda.
fn enlace_en_componentes(entorno: &Entorno, ruta: &str) -> bool {
    let absoluta = entorno.absoluta(ruta);
    let mut actual = String::new();
    for parte in absoluta.split('/').filter(|p| !p.is_empty()) {
        actual.push('/');
        actual.push_str(parte);
        match fs::symlink_metadata(&actual) {
            Ok(m) if m.file_type().is_symlink() => return true,
            Ok(_) => {}
            Err(_) => return false,
        }
    }
    false
}

/// La ruta real cuelga de `raiz` sin ser ella y es un archivo.
fn es_archivo_de(entorno: &Entorno, ruta: &str, raiz: &str) -> bool {
    let real = entorno.real(ruta);
    real != entorno.real(raiz) && dentro(entorno, ruta, raiz) && Path::new(&real).is_file()
}

/// Los primeros `tope` bytes del archivo.
fn leer_cabecera(ruta: &str, tope: u64) -> std::io::Result<Vec<u8>> {
    let mut datos = Vec::new();
    fs::File::open(ruta)?.take(tope).read_to_end(&mut datos)?;
    Ok(datos)
}

/// `generar._tipo_imagen`: PNG, JPEG (`FF D8 FF`) o WebP por los primeros bytes.
fn es_imagen(cabeza: &[u8]) -> bool {
    cabeza.starts_with(FIRMA_PNG)
        || cabeza.starts_with(b"\xff\xd8\xff")
        || (cabeza.starts_with(b"RIFF") && cabeza.get(8..12) == Some(b"WEBP"))
}

/// `_dimensiones_cabecera`: el ancho y el alto de PNG o JPEG, si la cabecera los deja ver.
fn dimensiones(cabeza: &[u8]) -> Option<(u64, u64)> {
    if cabeza.starts_with(FIRMA_PNG) {
        return (cabeza.get(12..16) == Some(b"IHDR"))
            .then(|| Some((grande(cabeza.get(16..20)?), grande(cabeza.get(20..24)?))))
            .flatten();
    }
    if cabeza.starts_with(FIRMA_JPEG) {
        return dimensiones_jpeg(cabeza);
    }
    None
}

/// Un entero sin signo en orden de red.
fn grande(bytes: &[u8]) -> u64 {
    bytes.iter().fold(0, |n, b| (n << 8) | u64::from(*b))
}

/// `_dimensiones_jpeg`: recorre los marcadores hasta el primer SOF.
fn dimensiones_jpeg(datos: &[u8]) -> Option<(u64, u64)> {
    let n = datos.len();
    let mut pos = FIRMA_JPEG.len();
    while pos < n {
        if datos.get(pos) != Some(&0xFF) {
            return None;
        }
        while datos.get(pos) == Some(&0xFF) {
            pos += 1;
        }
        let marcador = *datos.get(pos)?;
        pos += 1;
        // Autónomos, sin segmento de longitud.
        if marcador == 0x01 || (0xD0..0xD8).contains(&marcador) {
            continue;
        }
        if marcador == 0xD9 {
            return None;
        }
        let longitud = usize::try_from(grande(datos.get(pos..pos + 2)?)).ok()?;
        if longitud < 2 || pos + longitud > n {
            return None;
        }
        if (0xC0..=0xCF).contains(&marcador) && ![0xC4, 0xC8, 0xCC].contains(&marcador) {
            if longitud < 7 {
                return None;
            }
            return Some((
                grande(datos.get(pos + 3..pos + 5)?),
                grande(datos.get(pos + 5..pos + 7)?),
            ));
        }
        pos += longitud;
    }
    None
}

/// `_topes_dimensionales`: el motivo del rechazo, si lo hay.
fn fuera_de_topes(ancho: u64, alto: u64) -> Option<String> {
    if ancho == 0 || alto == 0 {
        return Some("la imagen no tiene dimensiones válidas".to_owned());
    }
    if ancho > MAX_LADO || alto > MAX_LADO {
        return Some(format!("la imagen supera el tope de {MAX_LADO} px de lado"));
    }
    (ancho * alto > MAX_PIXELES).then(|| "la imagen supera el tope total de píxeles".to_owned())
}

#[cfg(test)]
mod pruebas {
    use std::collections::BTreeMap;
    use std::os::unix::fs::symlink;

    use super::*;

    fn png(ancho: u32, alto: u32) -> Vec<u8> {
        let mut d = FIRMA_PNG.to_vec();
        d.extend([0, 0, 0, 13]);
        d.extend(b"IHDR");
        d.extend(ancho.to_be_bytes());
        d.extend(alto.to_be_bytes());
        d
    }

    /// Un JPEG con un SOF2 de `alto` por `ancho`. El original devuelve primero el alto.
    fn jpeg(segmentos: &[u8], alto: u16, ancho: u16) -> Vec<u8> {
        let mut d = b"\xff\xd8".to_vec();
        d.extend(segmentos);
        d.extend([0xFF, 0xC2, 0, 11, 8]);
        d.extend(alto.to_be_bytes());
        d.extend(ancho.to_be_bytes());
        d.extend([3, 0, 0, 0]);
        d
    }

    #[test]
    fn las_dimensiones_salen_de_la_cabecera() {
        assert_eq!(dimensiones(&png(640, 480)), Some((640, 480)));
        assert_eq!(dimensiones(&png(640, 480)[..23]), None);
        // APP0 con su longitud, un relleno de FF y un marcador autónomo antes del SOF2.
        let app0 = [0xFF, 0xE0, 0, 4, 1, 2, 0xFF, 0xFF, 0xD3];
        assert_eq!(dimensiones(&jpeg(&app0, 100, 50)), Some((100, 50)));
        assert_eq!(dimensiones(&jpeg(&[0xFF, 0xC4, 0, 2], 7, 9)), Some((7, 9)));
        assert_eq!(dimensiones(&jpeg(&[0xFF, 0xD9], 7, 9)), None);
        assert_eq!(dimensiones(&jpeg(&[0x00], 7, 9)), None);
        assert_eq!(dimensiones(b"RIFF\0\0\0\0WEBP"), None);
    }

    #[test]
    fn la_cabecera_decide_tipo_y_dimensiones() {
        let mut otro_chunk = png(5, 5);
        otro_chunk.splice(12..16, *b"IDAT");
        assert_eq!(dimensiones(&otro_chunk), None);
        assert!(es_imagen(b"\xff\xd8\xff\xe0") && !es_imagen(b"\xff\xd8\x00\x00"));
        // RST7 es autónomo; tras un EOI no se busca más.
        assert_eq!(dimensiones(&jpeg(&[0xFF, 0xD7], 3, 4)), Some((3, 4)));
        let mut eoi = b"\xff\xd8\xff\xd9\x00\x02".to_vec();
        eoi.extend(jpeg(&[], 3, 4).get(2..).expect("sof"));
        assert_eq!(dimensiones(&eoi), None);
        assert!(ruta_admitida("con espacio.png") && ruta_admitida(&"ñ".repeat(1024)));
        assert!(
            !ruta_admitida("") && !ruta_admitida(&"x".repeat(1025)) && !ruta_admitida("a\u{1f}")
        );
    }

    #[test]
    fn los_topes_siguen_al_original() {
        assert_eq!(fuera_de_topes(8000, 5000), None);
        assert!(fuera_de_topes(1, 8193).is_some());
        assert_eq!(fuera_de_topes(8192, 4882), None);
        assert!(fuera_de_topes(8192, 4883).is_some_and(|m| m.contains("total")));
        assert!(fuera_de_topes(8193, 1).is_some_and(|m| m.contains("8192 px")));
        assert!(fuera_de_topes(0, 5).is_some_and(|m| m.contains("dimensiones")));
    }

    #[test]
    fn un_enlace_en_cualquier_componente_rechaza() {
        let base = std::env::temp_dir().join(format!("brida-describir-{}", std::process::id()));
        let _ = fs::remove_dir_all(&base);
        fs::create_dir_all(base.join("gen/a")).expect("carpeta");
        let base = fs::canonicalize(&base).expect("real");
        let texto = base.to_str().expect("utf-8").to_owned();
        fs::write(base.join("gen/a/x.png"), png(1, 1)).expect("imagen");
        symlink(base.join("gen/a"), base.join("gen/b")).expect("enlace");
        let entorno = Entorno::nuevo(BTreeMap::new(), texto.clone());
        let raiz = format!("{texto}/gen");
        assert!(!enlace_en_componentes(
            &entorno,
            &format!("{texto}/gen/a/x.png")
        ));
        assert!(enlace_en_componentes(
            &entorno,
            &format!("{texto}/gen/b/x.png")
        ));
        assert!(!enlace_en_componentes(
            &entorno,
            &format!("{texto}/nada/b/x.png")
        ));
        assert!(es_archivo_de(
            &entorno,
            &format!("{texto}/gen/a/x.png"),
            &raiz
        ));
        assert!(!es_archivo_de(&entorno, &raiz, &raiz));
        let archivo = format!("{texto}/gen/a/x.png");
        assert!(!es_archivo_de(&entorno, &archivo, &archivo));
        assert!(!es_archivo_de(&entorno, &format!("{texto}/gen/a"), &raiz));
        assert!(!es_archivo_de(
            &entorno,
            &format!("{texto}/gen/../gen2/x.png"),
            &raiz
        ));
        let _ = fs::remove_dir_all(&base);
    }
}
