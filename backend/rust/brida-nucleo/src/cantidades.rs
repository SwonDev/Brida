//! Cómo se escribe una cantidad: disco y descargas, de 1.000 en 1.000, como el Finder y Hugging
//! Face; memoria, de 1.024 en 1.024, como el Monitor de Actividad. Las dos dicen «GB».
//!
//! Hasta un decimal (dos en TB), sin ceros de relleno y con coma en español. Gemelo de
//! `backend/gestor_modelos/cantidades.py`.

/// Un GiB en bytes, para lo de disco que se publica en GiB.
pub const GIB: f64 = 1_073_741_824.0;

const UNIDADES: [(&str, usize); 5] = [("B", 0), ("KB", 0), ("MB", 1), ("GB", 1), ("TB", 2)];

fn escrita(valor: f64, decimales: usize, codigo: &str) -> String {
    let mut texto = format!("{valor:.decimales$}");
    if texto.contains('.') {
        texto.truncate(texto.trim_end_matches('0').trim_end_matches('.').len());
    }
    if codigo == "es" {
        texto = texto.replace('.', ",");
    }
    texto
}

/// El número solo, para una frase en la que dos cifras comparten la unidad.
#[must_use]
pub fn cifra(valor: f64, codigo: &str) -> String {
    escrita(valor, 1, codigo)
}

/// Lo que ocupa, se descarga o queda libre en un disco, en bytes.
#[must_use]
pub fn disco(bytes: f64, codigo: &str) -> String {
    let mut valor = bytes.max(0.0);
    let mut elegida = UNIDADES[0];
    for unidad in &UNIDADES[1..] {
        // Lo que redondeado daría «1000 MB» ya es «1 GB».
        if valor.round_ties_even() < 1000.0 {
            break;
        }
        valor /= 1000.0;
        elegida = *unidad;
    }
    format!("{} {}", escrita(valor, elegida.1, codigo), elegida.0)
}

/// Memoria en GiB.
#[must_use]
pub fn memoria(gib: f64, codigo: &str) -> String {
    format!("{} GB", cifra(gib, codigo))
}

#[cfg(test)]
mod pruebas {
    use super::*;

    /// Los mismos casos que `test_cantidades.py`.
    #[test]
    fn disco_cuenta_de_mil_y_memoria_de_1024() {
        for (bytes, escrito) in [
            (0.0, "0 B"),
            (999.0, "999 B"),
            (32_768.0, "33 KB"),
            (999_600.0, "1 MB"),
            (270_000_000.0, "270 MB"),
            (35_700_000_000.0, "35,7 GB"),
            (17_179_869_184.0, "17,2 GB"),
            (1_995_218_165_760.0, "2 TB"),
            (7_890_000_000_000.0, "7,89 TB"),
        ] {
            assert_eq!(disco(bytes, "es"), escrito);
        }
        assert_eq!(disco(35_700_000_000.0, "en"), "35.7 GB");
        assert_eq!(memoria(128.0, "es"), "128 GB");
        assert_eq!(memoria(65.84, "es"), "65,8 GB");
        assert_eq!(memoria(65.84, "en"), "65.8 GB");
        assert_eq!(cifra(100.0, "es"), "100");
    }
}
