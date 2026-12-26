//! Lee el cuerpo de una petición HTTP, venga con su largo (`Content-Length`) o por trozos
//! (`Transfer-Encoding: chunked`). Es el gemelo de `gestor_modelos/cuerpo_http.py`: mismo tope y
//! mismos motivos. Lo que no se puede leer entero no llega a ningún motor.

use std::io::{BufRead, ErrorKind, Read as _};

use crate::acceso_local::Rechazo;

/// `MAX_CUERPO_BYTES`: en un cuerpo por trozos cuentan también las líneas que los separan.
const MAX_CUERPO: u64 = 512 * 1024 * 1024;
/// `_LINEA_MAXIMA`: lo más que se lee buscando el final de una línea.
const LINEA_MAXIMA: u64 = 65536;

const INCOMPLETO: Rechazo = Rechazo::nuevo(400, "cuerpo_incompleto");
const LARGO_INVALIDO: Rechazo = Rechazo::nuevo(400, "cuerpo_largo");
const GRANDE: Rechazo = Rechazo::nuevo(413, "cuerpo_grande");
const TRANSFERENCIA: Rechazo = Rechazo::nuevo(501, "cuerpo_transferencia");

/// El cuerpo de la petición con esos `Content-Length` y `Transfer-Encoding`, o por qué no se puede
/// leer: el resto queda sin leer, así que la conexión no puede seguir. Una cabecera que falta es un
/// texto vacío, y una repetida trae todos sus valores.
pub(crate) fn leer(
    largo: &str,
    transferencia: &str,
    lector: &mut dyn BufRead,
) -> Result<Vec<u8>, Rechazo> {
    leer_hasta(MAX_CUERPO, (largo, transferencia), lector)
}

fn leer_hasta(
    tope: u64,
    (largo, transferencia): (&str, &str),
    lector: &mut dyn BufRead,
) -> Result<Vec<u8>, Rechazo> {
    let transferencia = transferencia.trim_matches([' ', '\t']);
    match transferencia.to_ascii_lowercase().as_str() {
        "" => {}
        "chunked" => return por_trozos(tope, lector),
        _ => return Err(TRANSFERENCIA),
    }
    let largo = largo.trim_matches([' ', '\t']);
    if !largo.bytes().all(|b| b.is_ascii_digit()) {
        return Err(LARGO_INVALIDO);
    }
    let mut cuerpo = Vec::new();
    if !largo.is_empty() {
        // Un número que no cabe en 64 bits también supera el tope.
        let largo = largo.parse().ok().filter(|n| *n <= tope).ok_or(GRANDE)?;
        exacto(largo, lector, &mut cuerpo)?;
    }
    Ok(cuerpo)
}

/// Añade a `cuerpo` los `largo` bytes siguientes. La memoria crece con lo que llega, no con lo que
/// se anuncia. Copia desde el búfer: `read_to_end` prepara en cada llamada todo el hueco libre de
/// `cuerpo`, y con muchos trozos el tiempo crecería con el cuadrado del tamaño.
pub(crate) fn exacto(
    largo: u64,
    lector: &mut dyn BufRead,
    cuerpo: &mut Vec<u8>,
) -> Result<(), Rechazo> {
    let mut falta = usize::try_from(largo).map_err(|_| GRANDE)?;
    while falta > 0 {
        let datos = match lector.fill_buf() {
            Ok(datos) => &datos[..datos.len().min(falta)],
            Err(error) if error.kind() == ErrorKind::Interrupted => continue,
            Err(_) => return Err(INCOMPLETO),
        };
        if datos.is_empty() {
            return Err(INCOMPLETO);
        }
        cuerpo.extend_from_slice(datos);
        let leidos = datos.len();
        lector.consume(leidos);
        falta -= leidos;
    }
    Ok(())
}

/// La línea siguiente, con su `final_de_linea`, descontada de lo que `queda` para el tope.
fn linea(
    final_de_linea: &[u8],
    queda: &mut u64,
    lector: &mut dyn BufRead,
) -> Result<Vec<u8>, Rechazo> {
    let mut leida = Vec::new();
    let resultado = lector.take(LINEA_MAXIMA).read_until(b'\n', &mut leida);
    if resultado.is_err() || !leida.ends_with(final_de_linea) {
        return Err(INCOMPLETO);
    }
    let gastado = u64::try_from(leida.len()).map_err(|_| GRANDE)?;
    *queda = queda.checked_sub(gastado).ok_or(GRANDE)?;
    Ok(leida)
}

fn por_trozos(tope: u64, lector: &mut dyn BufRead) -> Result<Vec<u8>, Rechazo> {
    let mut cuerpo = Vec::new();
    let mut queda = tope;
    loop {
        let leida = linea(b"\r\n", &mut queda, lector)?;
        let tamano = leida.split(|b| *b == b';').next().unwrap_or_default();
        let tamano = String::from_utf8_lossy(tamano);
        let tamano = tamano.trim_matches([' ', '\t', '\r', '\n']);
        if tamano.is_empty() || !tamano.bytes().all(|b| b.is_ascii_hexdigit()) {
            return Err(INCOMPLETO);
        }
        let largo = u64::from_str_radix(tamano, 16).map_err(|_| GRANDE)?;
        if largo == 0 {
            // El tráiler acaba en una línea vacía.
            while !matches!(
                linea(b"\n", &mut queda, lector)?.as_slice(),
                b"\r\n" | b"\n"
            ) {}
            return Ok(cuerpo);
        }
        queda = queda.checked_sub(largo).ok_or(GRANDE)?;
        exacto(largo, lector, &mut cuerpo)?;
        let mut salto = Vec::new();
        exacto(2, lector, &mut salto)?;
        if salto != b"\r\n" {
            return Err(INCOMPLETO);
        }
        queda = queda.saturating_sub(2);
    }
}

#[cfg(test)]
pub(crate) mod pruebas {
    use std::io::{BufRead, BufReader, Cursor, Read};
    use std::time::{Duration, Instant};

    use super::{GRANDE, INCOMPLETO, LARGO_INVALIDO, MAX_CUERPO, TRANSFERENCIA, leer, leer_hasta};

    /// Los mismos casos que `test_acceso_local.py`: los dos lados los leen del mismo archivo.
    const CASOS: &str = include_str!(concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../../gestor_modelos/pruebas/datos_cuerpo_http.json"
    ));

    #[test]
    fn lee_y_rechaza_como_el_original() {
        let casos: serde_json::Value = serde_json::from_str(CASOS).unwrap();
        for caso in casos.as_array().unwrap() {
            let texto = |clave: &str| caso[clave].as_str();
            let tope = caso["tope"].as_u64().unwrap_or(MAX_CUERPO);
            let mut lector = Cursor::new(format!("{}GET /", texto("envia").unwrap()));
            if caso["cortado"] == true {
                lector = Cursor::new(texto("envia").unwrap().to_owned());
            }
            let cabecera = |clave| texto(clave).unwrap_or_default();
            let cabeceras = (cabecera("largo"), cabecera("transferencia"));
            let leido = leer_hasta(tope, cabeceras, &mut lector);
            let esperado = match texto("rechazo") {
                None => Ok(texto("cuerpo").unwrap().as_bytes().to_vec()),
                Some("cuerpo_incompleto") => Err(INCOMPLETO),
                Some("cuerpo_largo") => Err(LARGO_INVALIDO),
                Some("cuerpo_grande") => Err(GRANDE),
                Some("cuerpo_transferencia") => Err(TRANSFERENCIA),
                Some(otro) => panic!("rechazo desconocido: {otro}"),
            };
            assert_eq!(leido, esperado, "{caso}");
            if leido.is_ok() {
                let mut resto = String::new();
                lector.read_to_string(&mut resto).unwrap();
                assert_eq!(
                    resto, "GET /",
                    "la petición siguiente queda intacta: {caso}"
                );
            }
        }
    }

    /// Una conexión que entrega cada trozo de 64 KiB en varias lecturas cortas.
    struct PorTrozos {
        trozos: usize,
        pendiente: Cursor<Vec<u8>>,
    }

    impl Read for PorTrozos {
        fn read(&mut self, datos: &mut [u8]) -> std::io::Result<usize> {
            let corta = datos.len().min(9000);
            let leidos = self.pendiente.read(&mut datos[..corta])?;
            if leidos > 0 || self.trozos == 0 {
                return Ok(leidos);
            }
            self.trozos -= 1;
            let trozo = match self.trozos {
                0 => b"0\r\n\r\n".to_vec(),
                _ => format!("10000\r\n{}\r\n", "x".repeat(65536)).into_bytes(),
            };
            self.pendiente = Cursor::new(trozo);
            self.read(datos)
        }
    }

    /// Comprueba que `lee` saca 32 MiB por trozos en un tiempo proporcional a su tamaño.
    pub(crate) fn lee_en_proporcion(lee: impl FnOnce(&mut dyn BufRead) -> Vec<u8>) {
        let conexion = PorTrozos {
            trozos: 513,
            pendiente: Cursor::default(),
        };
        let inicio = Instant::now();
        assert_eq!(lee(&mut BufReader::new(conexion)).len(), 32 << 20);
        // Son centésimas; preparando el hueco libre en cada trozo, más de seis segundos.
        assert!(inicio.elapsed() < Duration::from_secs(2));
    }

    #[test]
    fn muchos_trozos_no_tardan_mas_que_en_proporcion() {
        lee_en_proporcion(|lector| leer("", "chunked", lector).unwrap());
    }

    #[test]
    fn un_largo_enorme_no_reserva_memoria_ni_espera_a_leerlo() {
        let mut nada = std::io::empty();
        assert_eq!(leer("99999999999", "", &mut nada), Err(GRANDE));
        assert_eq!(leer("536870912", "", &mut nada), Err(INCOMPLETO));
    }
}
