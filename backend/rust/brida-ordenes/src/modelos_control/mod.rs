//! Órdenes de `modelos-control` en Rust. Cada una revisa la línea como `main` de
//! `backend/bin/modelos-control` (ayuda y opciones desconocidas con `argumentos.revisar`) y declina
//! lo que aún responde el original: la ayuda compartida y los errores de importación.

mod base;
mod base_servicios;
mod carga;
pub(crate) mod estado;
mod medidas;
pub(crate) mod menu;
mod peticiones;
mod prometheus;
pub(crate) mod puerto;
pub(crate) mod recomendaciones;
mod reposo;
pub(crate) mod retencion;
pub(crate) mod servidores;
mod uso;

pub(crate) use servidores::en_vuelo_dedicado;

use brida_nucleo::argumentos::{self, Revision};
use brida_nucleo::{Entorno, RutasBrida};

use crate::FilaDerivable;

/// Filas de la tabla de órdenes de este grupo.
pub(crate) const FILAS: &[FilaDerivable] = &[
    ("modelos-control", Some("base"), base::ejecutar),
    ("modelos-control", Some("prometheus"), prometheus::ejecutar),
    ("modelos-control", Some("cargar"), carga::ejecutar),
    ("modelos-control", Some("descargar"), carga::ejecutar),
    ("modelos-control", Some("soltar"), carga::ejecutar),
    ("modelos-control", Some("cerrar"), carga::ejecutar),
    ("modelos-control", Some("liberar"), carga::ejecutar),
    ("modelos-control", Some("inkling"), carga::ejecutar),
    ("modelos-control", Some("reposo"), carga::ejecutar),
    ("modelos-control", Some("retencion"), retencion::ejecutar),
    ("modelos-control", Some("medidas"), medidas::ejecutar),
    ("modelos-control", Some("uso"), uso::ejecutar),
    (
        "modelos-control",
        Some("recomendaciones"),
        recomendaciones::ejecutar,
    ),
    (
        "modelos-recomendar",
        None,
        recomendaciones::recomendar::ejecutar,
    ),
    (
        "modelos-control",
        Some("peticiones"),
        peticiones::ejecutar_peticiones,
    ),
    (
        "modelos-control",
        Some("abortar-peticion"),
        peticiones::ejecutar_abortar,
    ),
    ("modelos-control", Some("puerto"), puerto::ejecutar),
    // Sin orden es `estado`; el resto de órdenes sin fila propia pasan por aquí y se declinan.
    ("modelos-control", None, estado::ejecutar),
];

/// Opciones con efecto de `modelos-control` (el conjunto que `main` pasa a `revisar`).
const CONOCIDAS: &[&str] = &[
    "--json",
    "--json-stdin",
    "--refrescar",
    "--si",
    "--dias",
    "--modelo",
    "--motor",
    "--por",
    "--concurrente",
    "--limite",
    "--contexto",
    "--todos",
    "--lineas",
    "--solo-diagnostico",
    "--motivo",
    "--ventana",
    "--ocioso",
    "--desde",
    "--compilada",
    "--capacidades",
    "--rechazadas",
    "--ligeras",
    "--apagando",
    "--corregir",
    "--ahora",
];

/// Lo común antes de responder una orden de `modelos-control`: la línea pasa `revisar` y las rutas
/// se resuelven como al importar el paquete. `None` si algo de eso lo debe responder el original
/// (la ayuda, una opción desconocida o un import que lanza).
pub(crate) fn preparar(argumentos: &[String]) -> Option<RutasBrida> {
    if argumentos::revisar(argumentos, CONOCIDAS, &[]) != Revision::Seguir {
        return None;
    }
    let entorno = Entorno::del_proceso().ok()?;
    // De la carpeta del paquete deduce `rutas.py` el checkout para los temporales de desarrollo.
    let lib = crate::paquete::biblioteca(&entorno);
    RutasBrida::resolver(&entorno.con_backend(lib)).ok()
}

/// La carpeta del paquete `gestor_modelos` que importa `modelos-control`, la de sus datos. `None`
/// si en la biblioteca no hay un paquete normal: el import lo buscaría en el resto de `sys.path`.
pub(crate) fn carpeta_paquete() -> Option<String> {
    let entorno = Entorno::del_proceso().ok()?;
    let carpeta = format!("{}/gestor_modelos", crate::paquete::biblioteca(&entorno));
    std::path::Path::new(&format!("{carpeta}/__init__.py"))
        .is_file()
        .then_some(carpeta)
}

/// Escribe una línea en una salida; si está cerrada no hay nada más que hacer.
pub(crate) fn linea(salida: &mut dyn std::io::Write, texto: &str) {
    let _ = writeln!(salida, "{texto}");
}
