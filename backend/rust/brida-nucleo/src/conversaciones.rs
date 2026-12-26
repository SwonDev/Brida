//! Lo que cada modelo puede guardar en disco de sus conversaciones
//! (`gestor_modelos/conversaciones_disco.py`). El reparto lo calcula el original y lo deja en
//! `conversaciones-reparto.json`; aquí solo se lee y se pasa al motor al arrancarlo.

use std::path::Path;

use serde_json::Value;

use crate::{RutasBrida, util};

/// Nombre del archivo con el reparto.
pub const ARCHIVO_REPARTO: &str = "conversaciones-reparto.json";

/// Con qué opciones guarda llama.cpp las conversaciones, si la ficha del modelo lo pide: la carpeta y su límite en MiB.
const CARPETA_LLAMACPP: &str = "--cache-disk";
const LIMITE_LLAMACPP: &str = "--cache-disk-max-size";

/// `cuota(motor, modelo)`: lo que puede guardar en su próximo arranque, en GiB; `None` si no hay
/// reparto y vale lo de siempre. Todos los modelos de mlx-serve comparten una.
fn cuota(rutas: &RutasBrida, motor: &str, modelo: &str) -> Option<u64> {
    let datos = util::leer_json(Path::new(&rutas.estado(ARCHIVO_REPARTO)))?;
    let clave = if motor == "mlx-serve" {
        motor.to_owned()
    } else {
        format!("{motor}/{modelo}")
    };
    datos.get("cuotas")?.get(&clave).and_then(Value::as_u64)
}

/// La posición del valor de `opcion`, si lo lleva.
fn tras(orden: &[String], opcion: &str) -> Option<usize> {
    let i = orden.iter().position(|a| a == opcion)? + 1;
    (i < orden.len()).then_some(i)
}

/// Quita `opcion` y los `valores` que lleva detrás.
fn quitar(orden: &mut Vec<String>, opcion: &str, valores: usize) {
    if let Some(i) = orden.iter().position(|a| a == opcion) {
        let fin = (i + 1 + valores).min(orden.len());
        orden.drain(i..fin);
    }
}

/// `aplicar_cuota(modelo, orden)`: la orden de arranque de un motor con la cuota que le toca. El
/// motor se reconoce por sus opciones; con otro, o sin reparto, la orden queda igual. Con cuota 0
/// arranca sin guardar nada.
pub fn aplicar_cuota(rutas: &RutasBrida, modelo: &str, orden: &mut Vec<String>) {
    if let Some(i) = tras(orden, "--max-cache-disk") {
        match cuota(rutas, "splash", modelo) {
            Some(0) => {
                "0".clone_into(&mut orden[i]);
                quitar(orden, "--persistent-cache", 0);
                quitar(orden, "--cache-dir", 1);
            }
            Some(gib) => orden[i] = format!("{gib}G"),
            None => {}
        }
    } else if let Some(i) = tras(orden, "--ssd-session-cache-max-size") {
        match cuota(rutas, "mtplx", modelo) {
            Some(0) => {
                if let Some(activa) = tras(orden, "--ssd-session-cache") {
                    "off".clone_into(&mut orden[activa]);
                }
            }
            Some(gib) => orden[i] = format!("{gib}GB"),
            None => {}
        }
    } else if let Some(i) = tras(orden, "--paged-ssd-cache-max-size") {
        // La variable la pone la persona: manda sobre el reparto.
        if rutas
            .entorno()
            .var_no_vacia("BRIDA_OMLX_CACHE_MAX")
            .is_some()
        {
            return;
        }
        match cuota(rutas, "omlx", modelo) {
            Some(0) => {
                quitar(orden, "--paged-ssd-cache-dir", 1);
                quitar(orden, "--paged-ssd-cache-max-size", 1);
                orden.push("--no-cache".to_owned());
            }
            Some(gib) => orden[i] = format!("{gib}GB"),
            None => {}
        }
    } else if let Some(i) = tras(orden, "--prefix-cache-disk") {
        if let Some(gib) = cuota(rutas, "mlx-serve", modelo) {
            orden[i] = if gib == 0 {
                "0".to_owned()
            } else {
                format!("{gib}GB")
            };
        }
    } else if tras(orden, CARPETA_LLAMACPP).is_some() {
        if let Some(gib) = cuota(rutas, "llamacpp", modelo) {
            quitar(orden, LIMITE_LLAMACPP, 1);
            if gib == 0 {
                quitar(orden, CARPETA_LLAMACPP, 1);
            } else if let Some(carpeta) = tras(orden, CARPETA_LLAMACPP) {
                let (en, mib) = (carpeta + 1, gib.saturating_mul(1024));
                orden.splice(en..en, [LIMITE_LLAMACPP.to_owned(), mib.to_string()]);
            }
        }
    } else if orden.iter().any(|a| a == "--max-concurrent-sessions")
        && let Some(carpeta) = tras(orden, "--cache-dir")
        && let Some(gib) = cuota(rutas, "qwegn", modelo)
    {
        if let Some(i) = tras(orden, "--ssd-cache-limit") {
            orden[i] = gib.to_string();
        } else {
            let en = carpeta + 1;
            orden.splice(en..en, ["--ssd-cache-limit".to_owned(), gib.to_string()]);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::{ARCHIVO_REPARTO, aplicar_cuota};
    use crate::RutasBrida;
    use crate::apoyo_pruebas::{TempDir, rutas_prueba};

    fn con_reparto(tmp: &TempDir, cuotas: &str) -> RutasBrida {
        let rutas = rutas_prueba(&tmp.ruta);
        let ruta = rutas.estado(ARCHIVO_REPARTO);
        let carpeta = std::path::Path::new(&ruta)
            .parent()
            .expect("carpeta del estado");
        std::fs::create_dir_all(carpeta).expect("crear el estado");
        std::fs::write(&ruta, format!(r#"{{"cuotas": {cuotas}}}"#)).expect("escribir el reparto");
        rutas
    }

    fn aplicada(rutas: &RutasBrida, orden: &str) -> String {
        let mut orden: Vec<String> = orden.split(' ').map(str::to_owned).collect();
        aplicar_cuota(rutas, "m", &mut orden);
        orden.join(" ")
    }

    #[test]
    fn cada_motor_recibe_su_parte_en_su_unidad() {
        let tmp = TempDir::nuevo("cuotas");
        let rutas = con_reparto(
            &tmp,
            r#"{"splash/m": 12, "mtplx/m": 7, "omlx/m": 5, "mlx-serve": 9, "qwegn/m": 4, "llamacpp/m": 3}"#,
        );
        for (orden, esperada) in [
            ("s --max-cache-disk 80G", "s --max-cache-disk 12G"),
            (
                "m --ssd-session-cache-max-size 50GB",
                "m --ssd-session-cache-max-size 7GB",
            ),
            (
                "o --paged-ssd-cache-max-size 40GB",
                "o --paged-ssd-cache-max-size 5GB",
            ),
            ("x --prefix-cache-disk 20GB", "x --prefix-cache-disk 9GB"),
            (
                "q --max-concurrent-sessions 2 --cache-dir /c --port 1",
                "q --max-concurrent-sessions 2 --cache-dir /c --ssd-cache-limit 4 --port 1",
            ),
            (
                "l --cache-disk /c --cache-disk-max-size 16384 --port 1",
                "l --cache-disk /c --cache-disk-max-size 3072 --port 1",
            ),
            (
                "l --port 1 --cache-disk /c",
                "l --port 1 --cache-disk /c --cache-disk-max-size 3072",
            ),
            ("otro --port 1", "otro --port 1"),
        ] {
            assert_eq!(aplicada(&rutas, orden), esperada);
        }
    }

    #[test]
    fn con_cuota_cero_no_se_guarda_nada() {
        let tmp = TempDir::nuevo("cuotas-cero");
        let rutas = con_reparto(&tmp, r#"{"splash/m": 0, "omlx/m": 0, "llamacpp/m": 0}"#);
        assert_eq!(
            aplicada(
                &rutas,
                "s --persistent-cache --cache-dir /c --max-cache-disk 80G --port 1"
            ),
            "s --max-cache-disk 0 --port 1"
        );
        assert_eq!(
            aplicada(
                &rutas,
                "o --paged-ssd-cache-dir /c --paged-ssd-cache-max-size 40GB"
            ),
            "o --no-cache"
        );
        assert_eq!(
            aplicada(
                &rutas,
                "l --cache-disk /c --cache-disk-max-size 16384 --port 1"
            ),
            "l --port 1"
        );
    }

    #[test]
    fn sin_reparto_la_orden_queda_igual() {
        let tmp = TempDir::nuevo("cuotas-sin");
        let rutas = rutas_prueba(&tmp.ruta);
        let orden = "s --persistent-cache --max-cache-disk 80G";
        assert_eq!(aplicada(&rutas, orden), orden);
    }
}
