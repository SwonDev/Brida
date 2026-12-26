//! `splash-actualizar`: Rust atiende `--estado`. La pasada (`splash_automatico.ciclo`) y `--forzar`
//! siguen en Python.

use std::cmp::Ordering;
use std::path::Path;
use std::process::ExitCode;

use brida_nucleo::RutasBrida;

use super::{Candado, Salida, enlace, o_raya};

const NOMBRE: &str = "splash-actualizar";
const AYUDA: &str = include_str!("../../ayudas/splash-actualizar.txt");
const OPCIONES: &[&str] = &["--estado", "--forzar"];

/// Punto de entrada (`TABLA_DERIVABLE`).
pub(crate) fn ejecutar(argumentos: &[String]) -> Option<ExitCode> {
    if !argumentos.iter().any(|a| a == "--estado") {
        return super::declinar(NOMBRE, argumentos, AYUDA, OPCIONES);
    }
    super::ejecutar(NOMBRE, argumentos, AYUDA, OPCIONES, Candado::Con, |rutas| {
        let mut salida = Salida::default();
        salida.linea(&estado(rutas));
        Some(salida)
    })
}

/// `estado()` del original.
fn estado(rutas: &RutasBrida) -> String {
    let raiz = Path::new(rutas.runtimes_dedicados()).join("splash");
    let tengo = instaladas(&raiz).join(",");
    format!(
        "splash instaladas={} actual={} anterior={}",
        o_raya(Some(&tengo)),
        o_raya(enlace(&raiz.join("actual")).as_deref()),
        o_raya(enlace(&raiz.join("anterior")).as_deref()),
    )
}

/// `instaladas()`: las versiones (`[0-9.]+`) con `ORIGEN.txt`, de menor a mayor por sus números.
fn instaladas(raiz: &Path) -> Vec<String> {
    let Ok(entradas) = std::fs::read_dir(raiz) else {
        return Vec::new();
    };
    let mut versiones: Vec<String> = entradas
        .filter_map(Result::ok)
        .filter_map(|e| e.file_name().into_string().ok())
        .filter(|d| !d.is_empty() && d.chars().all(|c| c.is_ascii_digit() || c == '.'))
        .filter(|d| raiz.join(d).join("ORIGEN.txt").is_file())
        .collect();
    versiones.sort_by(|a, b| comparar_numeros(&numeros(a), &numeros(b)));
    versiones
}

/// `re.findall(r"\d+", v)` sin ceros a la izquierda: se comparan como enteros de cualquier tamaño.
fn numeros(version: &str) -> Vec<&str> {
    version
        .split(|c: char| !c.is_ascii_digit())
        .filter(|g| !g.is_empty())
        .map(|g| {
            let sin_ceros = g.trim_start_matches('0');
            if sin_ceros.is_empty() { "0" } else { sin_ceros }
        })
        .collect()
}

/// La comparación de tuplas de enteros de Python sobre grupos de dígitos normalizados.
fn comparar_numeros(a: &[&str], b: &[&str]) -> Ordering {
    for (x, y) in a.iter().zip(b) {
        let orden = x.len().cmp(&y.len()).then_with(|| x.cmp(y));
        if orden != Ordering::Equal {
            return orden;
        }
    }
    a.len().cmp(&b.len())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn las_versiones_se_ordenan_como_tuplas_de_enteros() {
        let mut v = vec!["1.10", "1.9", "1.9.0", "01.2", "100000000000000000000000.1"];
        v.sort_by(|a, b| comparar_numeros(&numeros(a), &numeros(b)));
        assert_eq!(
            v,
            ["01.2", "1.9", "1.9.0", "1.10", "100000000000000000000000.1"]
        );
    }
}
