//! Lectura de archivos con los mismos textos de error que daba Python: de ellos depende lo que ve la persona.

use std::path::Path;

/// Un fallo con la clase que tenía en Python, porque de ella depende quién lo recoge.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) enum Fallo {
    /// `ValueError`: el contenido no es UTF-8.
    Valor(String),
    /// `OSError`: no se pudo leer.
    Sistema(String),
}

impl std::fmt::Display for Fallo {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::Valor(m) | Self::Sistema(m) => f.write_str(m),
        }
    }
}

/// El texto de un `OSError` de Python: `[Errno 2] No such file or directory: '/ruta'`.
pub(crate) fn error_so(error: &std::io::Error, ruta: &Path) -> String {
    match error.raw_os_error() {
        Some(n) => {
            let texto = error.to_string();
            let mensaje = texto
                .strip_suffix(&format!(" (os error {n})"))
                .unwrap_or(&texto)
                .to_owned();
            format!(
                "[Errno {n}] {mensaje}: {}",
                crate::py::repr(&ruta.to_string_lossy())
            )
        }
        None => error.to_string(),
    }
}

/// `open(ruta).read()`: el texto entero, con el fallo de Python si no se puede y sus saltos de
/// línea universales (`\r\n` y `\r` suelto se leen como `\n`).
pub(crate) fn lee(ruta: &Path) -> Result<String, Fallo> {
    let bytes = std::fs::read(ruta).map_err(|e| Fallo::Sistema(error_so(&e, ruta)))?;
    let texto = String::from_utf8(bytes).map_err(|e| {
        Fallo::Valor(format!(
            "'utf-8' codec can't decode byte 0x{:02x} in position {}: invalid start byte",
            e.as_bytes()
                .get(e.utf8_error().valid_up_to())
                .copied()
                .unwrap_or(0),
            e.utf8_error().valid_up_to()
        ))
    })?;
    Ok(if texto.contains('\r') {
        texto.replace("\r\n", "\n").replace('\r', "\n")
    } else {
        texto
    })
}

#[cfg(test)]
mod pruebas {
    #[test]
    fn lee_con_saltos_universales() {
        let ruta = std::env::temp_dir().join(format!("brida-lee-{}", std::process::id()));
        std::fs::write(&ruta, "a\r\nb\rc\n").unwrap();
        let leido = super::lee(&ruta);
        let _ = std::fs::remove_file(&ruta);
        assert_eq!(leido, Ok("a\nb\nc\n".to_owned()));
    }
}
