//! `disco.py`: lo que el cálculo de recomendaciones usa de la medida del volumen de modelos. La
//! medida (`medir`) sigue en el original.

use serde_json::{Map, Value};

use crate::RutasBrida;
use crate::estado::Fallo;
use crate::json_py;
use crate::util;

/// `volumen_de(ruta)`: el volumen de una ruta de macOS (`/Volumes/<nombre>`), o `"interno"`.
fn volumen_de(ruta: &str) -> String {
    let real = util::realpath(ruta);
    let partes: Vec<&str> = real.split('/').collect();
    if partes.len() > 2 && partes[1] == "Volumes" {
        partes[2].to_owned()
    } else {
        "interno".to_owned()
    }
}

/// `float(valor)` de un número o un booleano de JSON (`True` vale 1).
fn flotante(valor: Option<&Value>) -> Option<f64> {
    match valor {
        Some(Value::Number(n)) => n.as_f64(),
        Some(Value::Bool(b)) => Some(if *b { 1.0 } else { 0.0 }),
        _ => None,
    }
}

/// `leer()`: la última medida, si su velocidad es positiva y es de un volumen que puede
/// guardar los modelos de ahora. Si `volumen` es texto y no es el de `rutas.hf_hub()`, no se
/// usa; las medidas sin `volumen` se aceptan.
///
/// # Errors
///
/// [`Fallo::Original`] con un archivo que `json` lee distinto (NaN, infinitos, enteros enormes).
pub fn leer(rutas: &RutasBrida) -> Result<Option<Map<String, Value>>, Fallo> {
    let Ok(bruto) = std::fs::read(rutas.estado("disco-modelos.json")) else {
        return Ok(None);
    };
    let Ok(texto) = String::from_utf8(bruto) else {
        return Ok(None);
    };
    let Some(Value::Object(d)) = json_py::cargar(&texto)? else {
        return Ok(None);
    };
    if !flotante(d.get("lectura_gbs")).is_some_and(|x| x > 0.0) {
        return Ok(None);
    }
    if let Some(Value::String(volumen)) = d.get("volumen")
        && *volumen != volumen_de(rutas.hf_hub())
    {
        return Ok(None);
    }
    Ok(Some(d))
}

/// `carga_s(pesos_bytes, disco)`: los segundos que tarda en leerse `pesos_bytes` del volumen
/// medido, con un decimal; `None` sin medida o sin pesos. `disco` es lo que da [`leer`] (o
/// `None`): el original, sin `disco`, llama él mismo a `leer()`.
#[must_use]
pub fn carga_s(pesos_bytes: Option<f64>, disco: Option<&Map<String, Value>>) -> Option<f64> {
    let disco = disco.filter(|d| !d.is_empty())?;
    let pesos = pesos_bytes.filter(|p| *p != 0.0)?;
    let lectura = flotante(disco.get("lectura_gbs"))?;
    Some(json_py::redondear(pesos / (lectura * 1e9), 1))
}

#[cfg(test)]
mod pruebas {
    use super::*;
    use serde_json::json;

    #[test]
    fn la_carga_redondea_a_un_decimal() {
        let disco = json!({"lectura_gbs": 3.0});
        let disco = disco.as_object();
        assert_eq!(carga_s(Some(4.5e9), disco), Some(1.5));
        assert_eq!(carga_s(Some(0.0), disco), None);
        assert_eq!(carga_s(None, disco), None);
        assert_eq!(carga_s(Some(1e9), None), None);
    }

    #[test]
    fn volumen_de_una_ruta() {
        assert_eq!(
            volumen_de("/Volumes/VolumenDePrueba-RV01/AI/m.gguf"),
            "VolumenDePrueba-RV01"
        );
        assert_eq!(volumen_de("/Users/u/AI/modelos-mac/m.gguf"), "interno");
        assert_eq!(volumen_de("/Volumes"), "interno");
    }

    #[test]
    fn no_usa_la_medida_de_otro_volumen() {
        let tmp = crate::apoyo_pruebas::TempDir::nuevo("disco");
        let rutas = crate::apoyo_pruebas::rutas_prueba(&tmp.ruta);
        let archivo = std::path::Path::new(&rutas.estado("disco-modelos.json")).to_owned();
        if let Some(padre) = archivo.parent() {
            std::fs::create_dir_all(padre).expect("crear estado");
        }
        let actual = volumen_de(rutas.hf_hub());
        std::fs::write(
            &archivo,
            r#"{"volumen": "VolumenDePrueba-RV02", "lectura_gbs": 0.96, "medido": "2026-11-25 22:45:43"}"#,
        )
        .expect("escribir medida ajena");
        assert!(leer(&rutas).expect("leer medida ajena").is_none());
        std::fs::write(
            &archivo,
            format!(r#"{{"volumen": "{actual}", "lectura_gbs": 0.96}}"#),
        )
        .expect("escribir medida del volumen actual");
        let medida = leer(&rutas)
            .expect("leer medida actual")
            .expect("medida válida");
        assert_eq!(carga_s(Some(18.8e9), Some(&medida)), Some(19.6));
        std::fs::write(&archivo, r#"{"lectura_gbs": 1.0}"#).expect("escribir medida sin volumen");
        assert!(leer(&rutas).expect("leer medida sin volumen").is_some());
    }
}
