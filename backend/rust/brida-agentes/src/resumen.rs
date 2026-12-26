//! Cuánto ha cambiado una tarea: archivos y líneas de su último guardado. Se cuenta una vez por guardado y se deja apuntado, porque
//! se enseña en cada fila y se pregunta cada pocos segundos.

use std::path::Path;

use brida_nucleo::util;
use serde_json::{Value, json};

use crate::almacen::Lugar;
use crate::copia::Taller;
use crate::fallo::Hecho;
use crate::registro::Copia;

/// Lo que ha cambiado la tarea de esa copia, sin lo que hiciera la anterior de su cadena. `None` si aún no tiene copia o no se puede
/// contar.
///
/// No toma el turno del proyecto: lo que lee del almacén no cambia nunca, y esperar a que otra tarea acabe de copiarse dejaría la
/// lista entera sin contestar.
pub(crate) fn cambios(taller: impl FnOnce() -> Hecho<Taller>, lugar: &Lugar) -> Option<Value> {
    let copia = Copia::leer(&lugar.registro()).ok()?;
    let entre = format!("{}..{}", copia.inicio()?, copia.ultimo().ok()?.commit);
    let apuntado = lugar.copia.join("resumen.json");
    if let Some(datos) = util::leer_json(&apuntado).filter(|d| d["entre"] == entre.as_str()) {
        return datos.get("cambios").cloned();
    }
    let cambios = contar(
        &taller().ok()?,
        &lugar.proyecto.join("guardados.git"),
        &entre,
    )
    .ok()?;
    let datos = json!({ "entre": entre, "cambios": cambios });
    // Si no se puede apuntar, se vuelve a contar la próxima vez.
    let _ = util::guardar_json(&apuntado, &datos, None);
    Some(cambios)
}

fn contar(taller: &Taller, guardados: &Path, entre: &str) -> Hecho<Value> {
    let salida = taller
        .git
        .orden(["diff", "--numstat", "-z", "--no-renames"])
        .y("--no-ext-diff")
        .y("--no-textconv")
        .y(entre)
        .leyendo(guardados)
        .bytes()?;
    let (mut archivos, mut mas, mut menos) = (0_u64, 0_u64, 0_u64);
    for uno in salida.split(|b| *b == 0).filter(|u| !u.is_empty()) {
        // «12\t3\truta», y con guiones en vez de cifras si no es texto.
        let texto = String::from_utf8_lossy(uno);
        let mut partes = texto.split('\t');
        let mut cifra = || {
            partes
                .next()
                .and_then(|n| n.parse::<u64>().ok())
                .unwrap_or(0)
        };
        archivos += 1;
        mas += cifra();
        menos += cifra();
    }
    Ok(json!({ "archivos": archivos, "mas": mas, "menos": menos }))
}
