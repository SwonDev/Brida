//! `brida agentes tareas repartir`: un modelo de este Mac propone cómo partir un encargo en tareas. Solo propone: contesta con el plan y
//! no crea nada.
//!
//! Lee el proyecto en una copia de usar y tirar, sin internet y con herramientas que solo leen, como quien repasa.

use std::fs;
use std::path::Path;

use brida_agentes::repasos;
use brida_agentes::tareas::{TOPE_PLAN, comprobar_plan};
use brida_nucleo::RutasBrida;
use serde_json::{Map, Value, json};

use crate::repaso::{self, Mezcla};
use crate::{lectura, textos};

/// Las veces que se le pide, si no contesta con lo que se le pide.
const VECES: usize = 2;

/// La forma de la respuesta.
const ESQUEMA: &str = r#"{
  "type": "object",
  "additionalProperties": false,
  "required": ["tareas"],
  "properties": {
    "tareas": {
      "type": "array",
      "items": {
        "type": "object",
        "additionalProperties": false,
        "required": ["titulo", "encargo", "tras", "archivos"],
        "properties": {
          "titulo": { "type": "string" },
          "encargo": { "type": "string" },
          "tras": { "type": "array", "items": { "type": "integer" } },
          "archivos": { "type": "array", "items": { "type": "string" } }
        }
      }
    }
  }
}
"#;

pub(crate) fn repartir(
    rutas: &RutasBrida,
    programa: Option<&Path>,
) -> Result<Map<String, Value>, brida_agentes::Fallo> {
    let idioma = textos::idioma_de(rutas.entorno());
    let mal = || brida_agentes::Fallo::nuevo("entrada");
    let pide: Value = serde_json::from_reader(std::io::stdin().lock()).map_err(|_| mal())?;
    let texto = |clave: &str| {
        let texto = pide[clave].as_str().map(str::trim);
        texto.filter(|t| !t.is_empty()).ok_or_else(mal)
    };
    let (carpeta, pedido, modelo) = (texto("carpeta")?, texto("encargo")?, texto("modelo")?);
    let aparte = repasos::de_carpeta(rutas, Path::new(carpeta))?;
    let lugar = aparte.lugar();
    let id = lugar.copia.file_name().unwrap_or_default();
    let id = id.to_string_lossy().into_owned();
    let marca = repasos::nuevo();
    let tope = TOPE_PLAN.to_string();
    let valores = [("marca", &*marca), ("tope", &*tope)];
    let encargo = format!(
        "{}\n\n<texto-{marca}>\n{pedido}\n</texto-{marca}>",
        textos::REPARTE.en(idioma, &valores),
    );
    for (nombre, texto) in [
        (repaso::ENCARGO, encargo.as_str()),
        (repaso::CAMBIOS, ""),
        (repaso::ESQUEMA, ESQUEMA),
    ] {
        fs::write(lugar.copia.join(nombre), texto).map_err(repaso::interno)?;
    }
    let programa = programa.map(|p| p.to_string_lossy().into_owned());
    let mut argumentos = vec!["agentes", "tareas", "leer", &id, modelo];
    if let Some(programa) = &programa {
        argumentos.extend(["--programa", programa]);
    }
    let mut sin_plan = brida_agentes::Fallo::nuevo("plan_ilegible");
    for _ in 0..VECES {
        // Si se cierra Brida, ya no hay quien lo lea.
        let fin = repaso::lanzar(rutas, &sigue_quien_pregunta, &argumentos, Mezcla::Salida)?;
        let plan = lectura::objeto(&fin.salida).unwrap_or_default();
        match comprobar_plan(&plan) {
            Ok(mut tareas) => {
                // Con quién va cada una lo elige la persona: lo que el modelo lee en el proyecto no puede acabar gastando su cuenta.
                for tarea in &mut tareas {
                    tarea.programa = None;
                }
                let mut datos = Map::new();
                datos.insert("tareas".to_owned(), json!(tareas));
                return Ok(datos);
            }
            Err(fallo) => sin_plan = fallo,
        }
        if fin.codigo != 0 || !sigue_quien_pregunta() {
            break;
        }
    }
    Err(sin_plan)
}

/// Cuando muere quien lanza un proceso, macOS se lo da al primero de todos.
fn sigue_quien_pregunta() -> bool {
    // SAFETY: no toma argumentos y no falla.
    unsafe { libc::getppid() != 1 }
}
