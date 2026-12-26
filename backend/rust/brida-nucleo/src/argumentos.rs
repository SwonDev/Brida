//! Ayuda y opciones desconocidas de los CLI del gestor, resueltas antes de tocar estado
//! (`gestor_modelos/argumentos.py`): `-h`, `--help` y `help` piden la ayuda (salida 0); una opción
//! desconocida o sin su valor la muestra con un aviso (salida 2).

use std::io::Write as _;

/// Palabras que piden la ayuda.
pub const AYUDA: [&str; 3] = ["-h", "--help", "help"];

/// Qué decide `revisar` sobre una línea de órdenes.
#[derive(Debug, Clone, PartialEq, Eq)]
#[non_exhaustive]
pub enum Revision {
    /// Pidió la ayuda: se imprime y se sale con 0.
    Ayuda,
    /// Una opción que no existe: aviso «<nombre>: opción desconocida «x»», ayuda y salida 2.
    Desconocida(String),
    /// Una opción que necesita valor y no lo trae: aviso «<nombre>: x necesita un valor», ayuda y 2.
    SinValor(String),
    /// Todo en orden: cada orden valida sus argumentos posicionales.
    Seguir,
}

/// `revisar(nombre, argv, ayuda, conocidas, valores)` sin imprimir: quien llama decide la salida.
/// `valores` se recorre en el orden dado (en Python es un conjunto; el gestor no pasa más de uno
/// que falte a la vez).
pub fn revisar(argv: &[String], conocidas: &[&str], valores: &[&str]) -> Revision {
    if argv.iter().any(|x| AYUDA.contains(&x.as_str())) {
        return Revision::Ayuda;
    }
    if let Some(x) = argv
        .iter()
        .find(|x| x.starts_with('-') && !conocidas.contains(&x.as_str()))
    {
        return Revision::Desconocida(x.clone());
    }
    for opcion in valores {
        if let Some(i) = argv.iter().position(|x| x == opcion) {
            let falta = argv
                .get(i + 1)
                .is_none_or(|siguiente| siguiente.starts_with('-'));
            if falta {
                return Revision::SinValor((*opcion).to_owned());
            }
        }
    }
    Revision::Seguir
}

/// `revisar(nombre, argv, ayuda, conocidas, valores)` entero: imprime la ayuda (y el aviso en
/// stderr) como el original y devuelve el código de salida, o `None` si la orden sigue.
pub fn atender(
    nombre: &str,
    argv: &[String],
    ayuda: &str,
    (conocidas, valores): (&[&str], &[&str]),
) -> Option<u8> {
    let aviso = match revisar(argv, conocidas, valores) {
        Revision::Seguir => return None,
        Revision::Ayuda => None,
        Revision::Desconocida(x) => Some(format!("{nombre}: opción desconocida «{x}»")),
        Revision::SinValor(x) => Some(format!("{nombre}: {x} necesita un valor")),
    };
    let codigo = if let Some(aviso) = aviso {
        let _ = writeln!(std::io::stderr().lock(), "{aviso}");
        2
    } else {
        0
    };
    let _ = writeln!(std::io::stdout().lock(), "{ayuda}");
    Some(codigo)
}

#[cfg(test)]
mod pruebas {
    use super::*;

    fn a(texto: &[&str]) -> Vec<String> {
        texto.iter().map(|s| (*s).to_owned()).collect()
    }

    #[test]
    fn decide_como_argumentos_py() {
        assert_eq!(
            revisar(&a(&["x", "help"]), &[], &[]),
            Revision::Ayuda,
            "help"
        );
        assert_eq!(
            revisar(&a(&["x", "--nada"]), &["--json"], &[]),
            Revision::Desconocida("--nada".to_owned()),
            "desconocida"
        );
        assert_eq!(
            revisar(&a(&["x", "--dias"]), &["--dias"], &["--dias"]),
            Revision::SinValor("--dias".to_owned()),
            "sin valor"
        );
        assert_eq!(
            revisar(&a(&["x", "--json"]), &["--json"], &[]),
            Revision::Seguir,
            "conocida"
        );
    }
}
