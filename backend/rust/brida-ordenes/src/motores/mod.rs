//! Órdenes de `modelos-control` de la familia de motores que dependen solo de `brida_nucleo::motores`
//! y `brida_nucleo`: `motores-integrados` (lectura, `automatica si|no` y errores de uso) y
//! `motores-reconciliar estado` (lectura de reconciliación y errores de contrato).
//!
//! Comparten la ayuda y las opciones conocidas de `modelos-control` (por eso viven en
//! `TABLA_DERIVABLE`) y declinan al original las subórdenes de mutación que aún dependen de
//! módulos Python (`activar`, `retirar`, `red`, `preparar`, `aplicar`, `rehabilitar`, `probar`).
//!
//! Y la pasada horaria `motores-registro-actualizar`, que declina cuando necesita instalar.
//!
//! También los actualizadores legados `ollama-actualizar` y `omlx-actualizar`, que no declinan.

mod actualizadores;
mod dedicados;
mod integrados;
mod reconciliar;
mod registro;

pub(crate) use reconciliar::requiere_python;
pub(crate) use registro::de_prueba as registro_de_prueba;

use std::sync::OnceLock;

use brida_nucleo::RutasBrida;
use regex::Regex;
use serde_json::{Map, Value};

use crate::{Fila, FilaDerivable};

/// Filas de la tabla de órdenes de este grupo que no declinan.
pub(crate) const ACTUALIZADORES: &[Fila] = &[
    ("ollama-actualizar", None, actualizadores::ollama),
    ("omlx-actualizar", None, actualizadores::omlx),
];

/// Filas de la tabla derivable de este grupo.
pub(crate) const FILAS: &[FilaDerivable] = &[
    (
        "modelos-control",
        Some("motores-integrados"),
        integrados::ejecutar,
    ),
    (
        "modelos-control",
        Some("motores-reconciliar"),
        reconciliar::ejecutar,
    ),
    ("motores-registro-actualizar", None, registro::ejecutar),
    ("magnitude-actualizar", None, dedicados::magnitude::ejecutar),
    (
        "megakernel-actualizar",
        None,
        dedicados::megakernel::ejecutar,
    ),
    ("qwegn-actualizar", None, dedicados::qwegn::ejecutar),
    ("splash-actualizar", None, dedicados::splash::ejecutar),
    ("strata-actualizar", None, dedicados::strata::ejecutar),
];

/// El estado de reconciliación que reutiliza `modelos-control base estado`.
pub(crate) fn estado_reconciliar(rutas: &RutasBrida) -> Map<String, Value> {
    reconciliar::estado(rutas)
}

/// Equivale a `hf.ocultar_credenciales` (`modelos-control._seguro`): oculta `usuario:clave@` en URLs.
pub(crate) fn ocultar_credenciales(texto: &str) -> String {
    static RE: OnceLock<Regex> = OnceLock::new();
    let re = RE.get_or_init(|| match Regex::new(r"(?i)(https?://)[^/@\s]+@") {
        Ok(re) => re,
        // INFALLIBLE: expresión regular literal comprobada por pruebas.
        Err(error) => panic!("regex inválida en ocultar_credenciales: {error}"),
    });
    re.replace_all(texto, "${1}***@").into_owned()
}

#[cfg(test)]
mod pruebas {
    use super::ocultar_credenciales;

    #[test]
    fn oculta_credenciales_en_urls() {
        assert_eq!(
            ocultar_credenciales("fallo en https://usuario:secreto@ejemplo.invalid/ruta"),
            "fallo en https://***@ejemplo.invalid/ruta"
        );
        assert_eq!(
            ocultar_credenciales("http://127.0.0.1:8080/ok"),
            "http://127.0.0.1:8080/ok"
        );
    }
}
