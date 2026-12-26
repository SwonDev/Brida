//! Señal de refresco para el panel nativo de la barra (`gestor_modelos/panel.py`): publicar la marca
//! `refresco-panel` con reemplazo atómico cambia una entrada de la carpeta del estado, que el panel
//! vigila; una reescritura en el sitio no daría ese evento.

use std::path::Path;
use std::time::{SystemTime, UNIX_EPOCH};

use serde_json::{Map, Value};

use crate::{RutasBrida, util};

/// Nombre de la marca en la carpeta del estado.
pub const MARCA: &str = "refresco-panel";

/// `avisar(origen)`: publica la marca y devuelve su ruta, o `None` si no se pudo escribir. Es una
/// señal, no una orden: quien la llama sigue igual si falla (el panel relee cada 15 s).
pub fn avisar(rutas: &RutasBrida, origen: &str) -> Option<String> {
    let destino = rutas.estado(MARCA);
    let ahora = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0.0, |d| d.as_secs_f64());
    let mut datos = Map::new();
    datos.insert(
        "refresco".into(),
        Value::from((ahora * 1000.0).round() / 1000.0),
    );
    datos.insert(
        "origen".into(),
        origen.chars().take(80).collect::<String>().into(),
    );
    util::guardar_json(Path::new(&destino), &Value::Object(datos), None).ok()?;
    Some(destino)
}
