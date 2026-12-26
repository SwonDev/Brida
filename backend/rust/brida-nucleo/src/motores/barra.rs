//! El estado de cada motor para el menú de la barra (`motores_prueba.ESTADO`, `estado.json` del
//! estado de Brida): versión instalada, última publicada y resultado de la última pasada. La barra
//! nunca consulta internet; lo anotan las pasadas de los mantenedores.

use std::path::Path;

use serde_json::{Map, Value};

use crate::{RutasBrida, cerrojo::Cerrojo, util};

/// El archivo del estado de la barra.
pub fn ruta(rutas: &RutasBrida) -> String {
    rutas.estado("estado.json")
}

/// El estado como lo lee el original: si falta o no es JSON, vacío; si es JSON pero no un objeto,
/// `None`, porque el original falla al anotar sobre él.
pub fn leer(rutas: &RutasBrida) -> Option<Map<String, Value>> {
    let Ok(texto) = std::fs::read_to_string(ruta(rutas)) else {
        return Some(Map::new());
    };
    match serde_json::from_str::<Value>(&texto) {
        Ok(Value::Object(datos)) => Some(datos),
        Ok(_) => None,
        Err(_) => Some(Map::new()),
    }
}

/// `motores_prueba._solo_mirado`: lo que se apunta al mirar si hay versión nueva, sin que haya pasado nada.
fn solo_mirado(resultado: &str) -> bool {
    resultado.starts_with("al día") || resultado.starts_with("sin acceso al feed")
}

/// `motores_prueba.anotar_estado(motor, **campos)`: fusiona los campos en la fila del motor, sella
/// `comprobado` con la hora UTC (y `resultado_en` si lo que se anota es un suceso nuevo) y reemplaza el archivo (temporal y `rename`). Varios mantenedores
/// escriben a la vez: el mismo `estado.json.lock` que toma el original evita que uno pise los datos
/// del otro. Un estado que no es un objeto se empieza de cero, como el original.
///
/// # Errors
///
/// La fila del motor no es un objeto, no se concede el cerrojo o no se puede escribir. Si falla la
/// escritura no deja el temporal, para que quien derive al original no encuentre restos.
pub fn anotar(rutas: &RutasBrida, motor: &str, campos: Map<String, Value>) -> std::io::Result<()> {
    let ruta = ruta(rutas);
    if let Some(carpeta) = Path::new(&ruta).parent() {
        std::fs::create_dir_all(carpeta)?;
    }
    // Quien declina deriva al original: sin esta comprobación quedaría el archivo del cerrojo.
    if Path::new(&ruta).is_dir() {
        return Err(std::io::Error::from(std::io::ErrorKind::IsADirectory));
    }
    let _cerrojo =
        Cerrojo::tomar(Path::new(&format!("{ruta}.lock"))).map_err(std::io::Error::other)?;
    let mut datos = leer(rutas).unwrap_or_default();
    let fila = datos
        .entry(motor.to_owned())
        .or_insert_with(|| Value::Object(Map::new()));
    let Value::Object(fila) = fila else {
        return Err(std::io::Error::other("el estado del motor no es un objeto"));
    };
    let ahora = Value::from(super::fecha_utc());
    let anterior = fila.get("suceso").or_else(|| fila.get("resultado"));
    let suceso = campos.get("resultado").filter(|resultado| {
        resultado
            .as_str()
            .is_some_and(|r| !r.is_empty() && !solo_mirado(r))
            && (campos.contains_key("prueba") || anterior != Some(resultado))
    });
    let suceso = suceso.cloned();
    fila.extend(campos);
    if let Some(suceso) = suceso {
        fila.insert("suceso".to_owned(), suceso);
        fila.insert("resultado_en".to_owned(), ahora.clone());
    }
    fila.insert("comprobado".to_owned(), ahora);
    util::guardar_json(Path::new(&ruta), &Value::Object(datos), Some(0o644))
        .map_err(std::io::Error::other)
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn varios_mantenedores_a_la_vez_no_se_pisan() {
        let tmp = crate::apoyo_pruebas::TempDir::nuevo("estado-barra");
        let rutas = crate::apoyo_pruebas::rutas_prueba(&tmp.ruta);
        std::thread::scope(|hilos| {
            for i in 0..12 {
                let rutas = &rutas;
                hilos.spawn(move || {
                    let campos = Map::from_iter([("version".to_owned(), Value::from(i))]);
                    anotar(rutas, &format!("motor-{i}"), campos).expect("anota su motor");
                });
            }
        });
        let datos = leer(&rutas).expect("el estado es un objeto");
        assert_eq!(datos.len(), 12, "cada motor conserva su fila");
    }

    #[test]
    fn mirar_un_motor_no_cambia_la_hora_de_lo_que_le_paso() {
        let tmp = crate::apoyo_pruebas::TempDir::nuevo("estado-barra-hora");
        let rutas = crate::apoyo_pruebas::rutas_prueba(&tmp.ruta);
        let campos = |pares: &[(&str, &str)]| {
            pares
                .iter()
                .map(|(clave, valor)| ((*clave).to_owned(), Value::from(*valor)))
                .collect::<Map<_, _>>()
        };
        let fila = |motor: &str| leer(&rutas).expect("objeto")[motor].clone();
        anotar(&rutas, "mlx", campos(&[("publicada", "2")])).expect("anota");
        assert_eq!(
            fila("mlx").get("resultado_en"),
            None,
            "no le ha pasado nada"
        );
        anotar(
            &rutas,
            "mlx",
            campos(&[("resultado", "actualizado de 1 a 2")]),
        )
        .expect("anota");
        assert!(fila("mlx")["resultado_en"].is_string());
        anotar(
            &rutas,
            "mlx",
            campos(&[("resultado_en", "2026-01-01 10:00:00")]),
        )
        .expect("anota");
        for vuelta in [
            &[("publicada", "3")][..],
            &[("resultado", "actualizado de 1 a 2")],
        ] {
            anotar(&rutas, "mlx", campos(vuelta)).expect("anota");
            assert_eq!(fila("mlx")["resultado_en"], "2026-01-01 10:00:00");
        }
        for mirada in ["sin acceso al feed", "al día (experimental)"] {
            anotar(&rutas, "mlx", campos(&[("resultado", mirada)])).expect("anota");
            assert_eq!(fila("mlx")["resultado_en"], "2026-01-01 10:00:00");
            assert_eq!(fila("mlx")["suceso"], "actualizado de 1 a 2");
            assert_eq!(fila("mlx")["resultado"], mirada);
        }
        let otra_prueba = [("resultado", "actualizado de 1 a 2"), ("prueba", "arranca")];
        anotar(&rutas, "mlx", campos(&otra_prueba)).expect("anota");
        assert_ne!(fila("mlx")["resultado_en"], "2026-01-01 10:00:00");
    }

    #[test]
    fn un_estado_que_no_es_un_objeto_se_empieza_de_cero() {
        let tmp = crate::apoyo_pruebas::TempDir::nuevo("estado-barra-lista");
        let rutas = crate::apoyo_pruebas::rutas_prueba(&tmp.ruta);
        let archivo = ruta(&rutas);
        std::fs::create_dir_all(Path::new(&archivo).parent().expect("carpeta")).expect("carpeta");
        std::fs::write(&archivo, "[1]").expect("estado raro");
        anotar(&rutas, "mlx", Map::new()).expect("anota");
        assert!(leer(&rutas).expect("objeto").contains_key("mlx"));
    }
}
