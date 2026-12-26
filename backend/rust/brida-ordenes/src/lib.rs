//! Órdenes del backend de Brida en Rust.
//!
//! La puerta (`brida`) llama a [`ejecutar`] con `<ejecutable> [argumentos…]`. Si la orden está en
//! la tabla [`buscar`], se responde aquí; si no, devuelve `None` y la puerta la deriva al CLI
//! original de `backend/bin`. El interruptor `BRIDA_ORIGINAL` devuelve órdenes concretas al
//! original sin recompilar.

use std::ffi::OsString;
use std::process::ExitCode;

pub use entrada::entrada_consumida;

/// Una orden en Rust: recibe los argumentos que siguen al ejecutable y devuelve el código de salida.
pub type Orden = fn(&[String]) -> ExitCode;

/// Una fila de la tabla: `(ejecutable, suborden)` → función. La suborden es la primera palabra
/// tras el ejecutable; `None` cubre el ejecutable entero.
pub(crate) type Fila = (&'static str, Option<&'static str>, Orden);

/// Una orden en Rust que puede declinar: `None` devuelve la línea al original (la ayuda compartida que
/// aún vive en Python, o un estado que el original resuelve con un error propio). Se declina antes de
/// cualquier efecto propio de la orden; como mucho ya ocurrieron los del import de `rutas` (sondas de
/// escritura, herencia de `~/.minimax`), que el original repite igual.
pub type OrdenDerivable = fn(&[String]) -> Option<ExitCode>;

/// Una fila de órdenes que pueden declinar, con la misma clave que [`Fila`].
pub(crate) type FilaDerivable = (&'static str, Option<&'static str>, OrdenDerivable);

mod acceso_local;
mod app;
mod argos;
mod argparse;
mod brida_red;
mod casa;
mod claves_motor;
mod cuerpo_http;
mod entrada;
mod gentle_shell_config;
mod gestor_omp;
mod harness;
mod harness_config;
mod http_local;
mod lectura;
mod magnitude;
mod mcode_catalogo;
mod mcode_config;
mod mcp;
mod modelos_control;
mod modelos_descargas;
mod modelos_harness_extra;
mod modelos_servicios;
mod modelos_sincronizar;
mod modelos_vigilante;
mod motores;
mod nanoattention_actualizar;
mod nanoattention_toolchain;
mod omp_modelos;
mod otros_programas;
mod panel;
mod paquete;
mod programar_modelos;
#[cfg(test)]
mod pruebas_falsos;
mod py;
mod runtimes_locales;
mod servidor;
mod unificada;

/// Tabla de órdenes, por grupos: cada grupo vive en su módulo con sus filas, para que dos
/// cambios a la vez choquen lo mínimo.
const TABLA: &[&[Fila]] = &[
    mcp::FILAS,
    motores::ACTUALIZADORES,
    panel::FILAS,
    mcode_config::FILAS,
    brida_red::FILAS,
    unificada::FILAS,
    modelos_sincronizar::FILAS,
    nanoattention_toolchain::FILAS,
    nanoattention_actualizar::FILAS,
];

/// Tabla de las órdenes que pueden declinar, por grupos; se consulta antes que [`TABLA`].
const TABLA_DERIVABLE: &[&[FilaDerivable]] = &[
    modelos_control::FILAS,
    motores::FILAS,
    runtimes_locales::FILAS,
    mcode_catalogo::FILAS,
    modelos_descargas::FILAS,
    modelos_vigilante::FILAS,
    servidor::FILAS,
    app::FILAS,
    magnitude::FILAS,
    argos::FILAS,
    gentle_shell_config::FILAS,
    omp_modelos::FILAS,
    modelos_harness_extra::FILAS,
    programar_modelos::FILAS,
    modelos_servicios::FILAS,
];

pub use gestor_omp::asegurar_gestor_de_omp;
pub use omp_modelos::ficha as ficha_de_omp;
pub use servidor::{Cabida, caben};

/// El servidor del gestor de `mcode-servidor` en un puerto de pruebas, para las pruebas HTTP de
/// `brida-prueba`; el de verdad lo levanta `mcode-servidor` sin orden. Devuelve el código de
/// salida.
#[must_use]
pub fn gestor_de_prueba(argumentos: &[String]) -> u8 {
    servidor::gestor_de_prueba(argumentos)
}

/// La pasada de `motores-registro-actualizar` con registro y red fijos, para `brida-prueba`.
/// Devuelve el código de salida.
#[must_use]
pub fn registro_de_prueba(argumentos: &[String]) -> u8 {
    motores::registro_de_prueba(argumentos)
}

/// `brida-mcp` con el reloj fijo y ids deterministas, para `brida-prueba`. Devuelve el
/// código de salida.
#[must_use]
pub fn brida_mcp_de_prueba(argumentos: &[String]) -> u8 {
    mcp::brida::de_prueba(argumentos)
}

/// Las facetas de búsqueda (`brida-prueba facetas-json`).
#[must_use]
pub fn facetas_de_prueba() -> u8 {
    app::facetas_de_prueba()
}

/// `recomendaciones.calcular()` con la presión de memoria dada, para `brida-prueba`:
/// el resultado ya guardado.
///
/// # Errors
///
/// [`brida_nucleo::estado::Fallo::Original`] donde el cálculo lo devuelve al original.
pub fn recomendaciones_de_prueba(
    rutas: &brida_nucleo::RutasBrida,
    presion: Option<u64>,
) -> Result<serde_json::Map<String, serde_json::Value>, brida_nucleo::estado::Fallo> {
    modelos_control::recomendaciones::calcular::calcular(rutas, presion)
}

/// `recomendaciones.recomendacion_por_perfil()` con las piezas inyectadas (`None` → [`medidas_ciega`] y el catálogo del paquete), para `brida-prueba`.
///
/// # Errors
///
/// [`brida_nucleo::hf::ErrorHf::Original`] donde la recomendación lo devuelve al original, y
/// [`brida_nucleo::hf::ErrorHf::Valor`] con el `ValueError` del catálogo inválido.
pub fn por_perfil_de_prueba(
    rutas: &brida_nucleo::RutasBrida,
    medidas: Option<serde_json::Map<String, serde_json::Value>>,
    catalogo: Option<serde_json::Value>,
) -> Result<serde_json::Map<String, serde_json::Value>, brida_nucleo::hf::ErrorHf> {
    modelos_control::recomendaciones::por_perfil::recomendacion(rutas, medidas, catalogo)
}

/// `medidas.validar_catalogo_ciega(datos)`, para `brida-prueba`.
///
/// # Errors
///
/// [`brida_nucleo::hf::ErrorHf::Valor`] con el texto del `ValueError` del original.
pub fn validar_catalogo_ciega_de_prueba(
    datos: &serde_json::Value,
) -> Result<(), brida_nucleo::hf::ErrorHf> {
    modelos_control::recomendaciones::por_perfil::validar(datos)
}

/// `medidas.leer_catalogo_ciega(ruta)`, para `brida-prueba`.
///
/// # Errors
///
/// [`brida_nucleo::hf::ErrorHf::Original`] si el archivo no se puede leer o el JSON no es el mismo
/// que lee el original, y [`brida_nucleo::hf::ErrorHf::Valor`] si el catálogo no es válido.
pub fn leer_catalogo_ciega_de_prueba(
    ruta: &str,
) -> Result<serde_json::Value, brida_nucleo::hf::ErrorHf> {
    modelos_control::recomendaciones::por_perfil::leer(ruta)
}

/// `recomendaciones.payload_error_comparacion()`, para `brida-prueba`.
#[must_use]
pub fn payload_error_de_prueba(texto: &str) -> serde_json::Value {
    modelos_control::recomendaciones::por_perfil::payload_error(texto)
}

/// `modelos-recomendar <argumentos>` con la presión de memoria dada, para `brida-prueba`:
/// lo que escribe en la salida, o `None` si lo resuelve el original.
#[must_use]
pub fn recomendar_de_prueba(
    rutas: &brida_nucleo::RutasBrida,
    argumentos: &[String],
    presion: Option<u64>,
) -> Option<String> {
    let mut salida = Vec::new();
    modelos_control::recomendaciones::recomendar::responder_en(
        rutas,
        argumentos,
        || presion,
        &mut salida,
    )?;
    String::from_utf8(salida).ok()
}

/// Responde la orden si está en la tabla y no la desvía el interruptor; si no,
/// `None`.
///
/// Los argumentos que no son UTF-8 válido no se tocan: los responde el original.
pub fn ejecutar(argv: &[OsString]) -> Option<ExitCode> {
    let argv: Vec<String> = argv
        .iter()
        .map(|a| a.to_str().map(str::to_owned))
        .collect::<Option<_>>()?;
    let (ejecutable, resto) = argv.split_first()?;
    let suborden = resto.first().map(String::as_str);
    if desviada(
        std::env::var("BRIDA_ORIGINAL").ok().as_deref(),
        ejecutable,
        suborden,
    ) {
        return None;
    }
    if let Some(orden) = buscar_derivable(ejecutable, suborden) {
        return orden(resto);
    }
    let orden = buscar(ejecutable, suborden)?;
    Some(orden(resto))
}

/// Si la puerta, al derivar `argv`, debe sustituirse por el original (`exec`) en vez de lanzarlo
/// como hijo: solo el gestor de `mcode-servidor`, un demonio de launchd cuyo PID tiene que seguir
/// siendo el que lanzó launchd.
#[must_use]
pub fn sustituye(argv: &[OsString]) -> bool {
    argv.iter()
        .map(|a| a.to_str().map(str::to_owned))
        .collect::<Option<Vec<_>>>()
        .is_some_and(|argv| servidor::sustituye(&argv))
}

/// La función de [`TABLA_DERIVABLE`] para `ejecutable` y `suborden`, si la hay, con la misma
/// precedencia que [`buscar`].
pub fn buscar_derivable(ejecutable: &str, suborden: Option<&str>) -> Option<OrdenDerivable> {
    let filas = || TABLA_DERIVABLE.iter().flat_map(|grupo| grupo.iter());
    let exacta = filas().find(|(e, s, _)| *e == ejecutable && s.is_some() && *s == suborden);
    let entera = || filas().find(|(e, s, _)| *e == ejecutable && s.is_none());
    exacta.or_else(entera).map(|(_, _, f)| *f)
}

/// La función de la tabla para `ejecutable` y `suborden`, si la hay. Una entrada con suborden
/// manda sobre la del ejecutable entero.
pub fn buscar(ejecutable: &str, suborden: Option<&str>) -> Option<Orden> {
    let filas = || TABLA.iter().flat_map(|grupo| grupo.iter());
    let exacta = filas().find(|(e, s, _)| *e == ejecutable && s.is_some() && *s == suborden);
    let entera = || filas().find(|(e, s, _)| *e == ejecutable && s.is_none());
    exacta.or_else(entera).map(|(_, _, f)| *f)
}

/// Si el interruptor (`ejecutable` o `ejecutable:suborden`, separados por comas) desvía la orden.
fn desviada(interruptor: Option<&str>, ejecutable: &str, suborden: Option<&str>) -> bool {
    interruptor.is_some_and(|valor| {
        valor
            .split(',')
            .map(str::trim)
            .any(|entrada| match entrada.split_once(':') {
                Some((e, s)) => e == ejecutable && Some(s) == suborden,
                None => entrada == ejecutable,
            })
    })
}

#[cfg(test)]
mod pruebas {
    use super::desviada;

    #[test]
    fn el_interruptor_desvia_el_ejecutable_o_la_suborden() {
        assert!(
            desviada(
                Some("modelos-control"),
                "modelos-control",
                Some("prometheus")
            ),
            "ejecutable entero"
        );
        assert!(
            desviada(
                Some("x, modelos-control:prometheus"),
                "modelos-control",
                Some("prometheus")
            ),
            "suborden"
        );
        assert!(
            !desviada(
                Some("modelos-control:uso"),
                "modelos-control",
                Some("prometheus")
            ),
            "otra suborden"
        );
        assert!(!desviada(None, "modelos-control", None), "sin interruptor");
    }
}
