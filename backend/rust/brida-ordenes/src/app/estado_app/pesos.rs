//! `pesos_presentes.py`: si están en este Mac los pesos de un modelo. Tener su motor no es tenerlo:
//! solo es que sí con todos sus archivos, en cualquiera de las bibliotecas. Aquí se sabe dónde mirar; si lo que hay está
//! entero lo dice `pesos_estado`.

use std::path::Path;

use brida_nucleo::estado::Fallo;
use brida_nucleo::json_py;
use brida_nucleo::pesos_estado::{self, Estado};
use serde_json::{Map, Value};

use crate::app::recursos_locales::Inventario;

/// `dicho(estado)`: sí, no o, si no se ha podido mirar, nada: un disco desconectado no desinstala un modelo.
fn dicho(estado: Estado) -> Option<bool> {
    (estado != Estado::NoSeSabe).then_some(estado == Estado::Instalado)
}

/// `alguno(…)`: con un sí basta; sin ninguno, solo es que no si no queda nada por saber.
pub(super) fn alguno(respuestas: impl IntoIterator<Item = Option<bool>>) -> Option<bool> {
    let mut falta = false;
    for r in respuestas {
        if r == Some(true) {
            return r;
        }
        falta |= r.is_none();
    }
    (!falta).then_some(false)
}

/// `del_catalogo(spec)`: los archivos que carga su motor. De los que guarda el propio motor no hay
/// ruta que mirar: valen.
pub(super) fn del_catalogo(inv: &Inventario<'_>, spec: &Map<String, Value>) -> Option<bool> {
    let elegido = [spec.get("motor_elegido"), spec.get("motor")]
        .into_iter()
        .find(|v| json_py::verdadero(*v))
        .flatten();
    let ficha = spec
        .get("motores")
        .and_then(Value::as_object)
        .zip(elegido.and_then(Value::as_str))
        .and_then(|(motores, elegido)| motores.get(elegido)?.as_object())
        .filter(|ficha| !ficha.is_empty())
        .unwrap_or(spec);
    let estados: Vec<Estado> = ["ruta", "pesos", "mmproj"]
        .iter()
        .filter_map(|c| ficha.get(*c)?.as_str())
        .filter(|ruta| ruta.starts_with('/'))
        .map(|ruta| pesos_estado::modelo(inv.rutas(), ruta))
        .collect();
    // Con una parte que falta no está, aunque de otra no se sepa.
    let falta = |e: &&Estado| !matches!(e, Estado::Instalado | Estado::NoSeSabe);
    let duda = || estados.iter().find(|e| **e == Estado::NoSeSabe);
    dicho(
        *estados
            .iter()
            .find(falta)
            .or_else(duda)
            .unwrap_or(&Estado::Instalado),
    )
}

/// `del_bloque(bloque)`: los de un bloque de la lista cerrada de un motor, con su tamaño.
pub(super) fn del_bloque(inv: &Inventario<'_>, bloque: &Map<String, Value>) -> Result<bool, Fallo> {
    let texto = |k: &str| {
        bloque
            .get(k)
            .and_then(Value::as_str)
            .ok_or(Fallo::Excepcion)
    };
    let (repo, commit) = (texto("repo")?, texto("commit")?);
    let archivos = bloque
        .get("archivos")
        .and_then(Value::as_array)
        .ok_or(Fallo::Excepcion)?;
    // `bibliotecas.snapshot`: la primera que tiene esa revisión.
    let Some(copia) = instantaneas(inv, repo)
        .into_iter()
        .map(|carpeta| format!("{carpeta}/{commit}"))
        .find(|copia| es_carpeta(inv, copia))
    else {
        return Ok(archivos.is_empty());
    };
    for a in archivos {
        let ruta = a
            .get("ruta")
            .and_then(Value::as_str)
            .ok_or(Fallo::Excepcion)?;
        let archivo = format!("{copia}/{ruta}");
        if inv.inaccesible(&archivo) || !Path::new(&archivo).is_file() {
            return Ok(false);
        }
        let bytes = Path::new(&archivo).metadata().ok().map(|m| m.len());
        let esperado = a
            .get("bytes")
            .or_else(|| a.get("tam"))
            .and_then(Value::as_u64);
        // Hay listas que no declaran el tamaño de todos: de esos basta con que estén.
        if bytes.is_none() || esperado.is_some_and(|e| bytes != Some(e)) {
            return Ok(false);
        }
    }
    Ok(true)
}

/// `del_servicio(modelo)`: los del modelo de un servicio, en la carpeta que declara o en la caché.
pub(super) fn del_servicio(inv: &Inventario<'_>, modelo: &Map<String, Value>) -> Option<bool> {
    let texto = |k: &str| {
        modelo
            .get(k)
            .and_then(Value::as_str)
            .filter(|t| !t.is_empty())
    };
    let carpeta = texto("ruta").map_or(Some(false), |ruta| {
        dicho(pesos_estado::modelo(
            inv.rutas(),
            &inv.rutas().entorno().expandir(ruta),
        ))
    });
    let repos = ["pesos", "pesos_bf16", "repo"]
        .iter()
        .filter_map(|c| texto(c))
        .map(|repo| del_repositorio(inv, repo));
    alguno(std::iter::once(carpeta).chain(repos))
}

/// `del_repositorio(repo)`: los de alguna revisión, en cualquiera de las bibliotecas.
fn del_repositorio(inv: &Inventario<'_>, repo: &str) -> Option<bool> {
    let revisiones: Vec<String> = instantaneas(inv, repo)
        .iter()
        .filter(|carpeta| es_carpeta(inv, carpeta))
        .flat_map(|carpeta| {
            nombres(carpeta)
                .into_iter()
                .map(move |revision| format!("{carpeta}/{revision}"))
        })
        .collect();
    dicho(pesos_estado::repositorio(inv.rutas(), &revisiones).0)
}

/// Las carpetas de revisiones de un repositorio en cada `bibliotecas.hubs()`. `Inventario` ya ha
/// declinado si hay más de una biblioteca.
fn instantaneas(inv: &Inventario<'_>, repo: &str) -> Vec<String> {
    let del_almacen = format!("{}/huggingface/hub", inv.rutas().nvme());
    let mut hubs = vec![inv.hub().to_owned()];
    if !hubs.contains(&del_almacen) {
        hubs.push(del_almacen);
    }
    let carpeta = format!("models--{}/snapshots", repo.replace('/', "--"));
    hubs.iter().map(|hub| format!("{hub}/{carpeta}")).collect()
}

fn es_carpeta(inv: &Inventario<'_>, ruta: &str) -> bool {
    !inv.inaccesible(ruta) && Path::new(ruta).is_dir()
}

fn nombres(carpeta: &str) -> Vec<String> {
    let Ok(entradas) = std::fs::read_dir(carpeta) else {
        return Vec::new();
    };
    entradas
        .filter_map(Result::ok)
        .filter_map(|e| e.file_name().into_string().ok())
        .collect()
}

#[cfg(test)]
mod pruebas {
    use std::collections::BTreeMap;

    use brida_nucleo::{Entorno, RutasBrida};

    use super::*;
    use crate::app::recursos_locales::Inventario;
    use serde_json::json;

    fn rutas_de_prueba(etiqueta: &str) -> (std::path::PathBuf, RutasBrida) {
        let unico = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map_or(0, |d| d.as_nanos());
        let base = std::env::temp_dir().join(format!(
            "brida-pesos-{}-{etiqueta}-{unico}",
            std::process::id()
        ));
        let btmp = base.join("tmp");
        let prueba = btmp.join("pruebas-gestor").join("p");
        std::fs::create_dir_all(prueba.join("datos")).expect("crear prueba");
        std::fs::create_dir_all(base.join("home")).expect("crear home");
        let vars = BTreeMap::from([
            (
                "HOME".to_owned(),
                base.join("home").to_string_lossy().into_owned(),
            ),
            ("BRIDA_TMP".to_owned(), btmp.to_string_lossy().into_owned()),
            (
                "GESTOR_PRUEBA".to_owned(),
                prueba.to_string_lossy().into_owned(),
            ),
            (
                "GESTOR_PRUEBA_RAIZ".to_owned(),
                prueba.join("datos").to_string_lossy().into_owned(),
            ),
        ]);
        let home = vars.get("HOME").cloned().unwrap_or_default();
        let rutas = RutasBrida::resolver(&Entorno::nuevo(vars, home)).expect("rutas de prueba");
        (base, rutas)
    }

    #[test]
    fn el_bloque_acepta_tam_y_rechaza_carpetas() {
        let (base, rutas) = rutas_de_prueba("bloque");
        let inv = Inventario::de(&rutas).expect("inventario de prueba");
        let commit = "a".repeat(40);
        let copia = format!("{}/models--org--vlm/snapshots/{commit}", rutas.hf_hub());
        std::fs::create_dir_all(&copia).expect("crear snapshot");
        let archivo = format!("{copia}/model.safetensors");
        std::fs::write(&archivo, b"pesos").expect("escribir pesos");
        let bloque = |clave: &str, tam: u64| -> Map<String, Value> {
            json!({
                "repo": "org/vlm",
                "commit": commit,
                "archivos": [{"ruta": "model.safetensors", clave: tam}],
            })
            .as_object()
            .expect("objeto")
            .clone()
        };
        assert_eq!(
            del_bloque(&inv, &bloque("tam", 5)),
            Ok(true),
            "mlx-vlm usa tam"
        );
        assert_eq!(del_bloque(&inv, &bloque("bytes", 5)), Ok(true));
        assert_eq!(del_bloque(&inv, &bloque("bytes", 4)), Ok(false));
        assert_eq!(
            del_bloque(&inv, &bloque("git_oid", 4)),
            Ok(true),
            "sin tamaño declarado"
        );
        // Una carpeta con el mismo tamaño que el esperado no es un archivo de pesos.
        std::fs::remove_file(&archivo).expect("quitar archivo");
        std::fs::create_dir(&archivo).expect("crear carpeta");
        let tam_carpeta = std::fs::metadata(&archivo).map_or(0, |m| m.len());
        assert_eq!(del_bloque(&inv, &bloque("bytes", tam_carpeta)), Ok(false));
        let servicio = json!({"ruta": copia}).as_object().expect("objeto").clone();
        assert_eq!(del_servicio(&inv, &servicio), Some(false));
        let _ = std::fs::remove_dir_all(base);
    }
}
