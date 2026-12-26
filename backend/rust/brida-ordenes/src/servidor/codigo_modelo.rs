//! El código que trae un modelo no se ejecuta fuera de un recinto: el gemelo de
//! `gestor_modelos/codigo_modelo.py`, que explica la regla. Los dos comparten los casos de
//! `datos_codigo_modelo.json`.

use std::collections::BTreeSet;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::{Mutex, PoisonError};
use std::time::Duration;

use brida_nucleo::{Entorno, idioma, json_py};
use serde_json::{Map, Value};

use super::comando::{Spec, expandir};

/// `SIN_PYTHON`: los que no ejecutan código del modelo. Uno que no esté aquí se comprueba.
const SIN_PYTHON: [&str; 10] = [
    "llamacpp",
    "mlx-serve",
    "qwegn",
    "sushi",
    "uzu",
    "sd-cpp",
    "ollama",
    "externo",
    "lmstudio",
    "transformers",
];
/// `CONFIGURACIONES`.
const CONFIGURACIONES: [&str; 5] = [
    "config.json",
    "tokenizer_config.json",
    "processor_config.json",
    "preprocessor_config.json",
    "video_preprocessor_config.json",
];
/// `_RUTAS`.
const RUTAS: [&str; 7] = [
    "ruta",
    "modelo_dir",
    "draft",
    "draft_model",
    "pesos",
    "adapter",
    "adapter_path",
];
/// `_MAX_JSON`.
const MAX_JSON: u64 = 16 << 20;
/// `SONDA_MLX_LM`.
const SONDA_MLX_LM: &str = "import inspect; from mlx_lm.utils import load_model; raise SystemExit('trust_remote_code' not in inspect.signature(load_model).parameters)";

/// Por qué un modelo no puede arrancar.
enum Impide {
    /// Este archivo suyo se ejecutaría.
    Archivo(String),
    /// Esta opción de su orden deja ejecutarlo.
    Opcion(String),
}

/// `_json(ruta)`: `None` si no se puede juzgar.
fn configuracion(ruta: &Path) -> Option<Map<String, Value>> {
    let Ok(estado) = std::fs::metadata(ruta) else {
        return Some(Map::new());
    };
    if estado.len() > MAX_JSON {
        return None;
    }
    let Ok(texto) = std::fs::read_to_string(ruta) else {
        return Some(Map::new());
    };
    match json_py::analizar(&texto) {
        Ok(Value::Object(datos)) => Some(datos),
        Ok(_) => Some(Map::new()),
        // Python lee más que `serde_json` (`NaN`, sustitutos sueltos): si nombra código, no arranca.
        Err(_) => {
            let nombra = ["model_file", "auto_map", "\\u"]
                .iter()
                .any(|t| texto.contains(t));
            (!nombra).then(Map::new)
        }
    }
}

/// `_referencias(valor)`.
fn referencias<'v>(valor: &'v Value, vistas: &mut Vec<&'v str>) {
    match valor {
        Value::Object(mapa) => mapa.values().for_each(|v| referencias(v, vistas)),
        Value::Array(lista) => lista.iter().for_each(|v| referencias(v, vistas)),
        Value::String(texto) if !texto.is_empty() => vistas.push(texto),
        _ => {}
    }
}

/// `_instantaneas(carpeta)`.
fn instantaneas(carpeta: &Path) -> Vec<PathBuf> {
    let mut revisiones: Vec<PathBuf> = std::fs::read_dir(carpeta.join("snapshots"))
        .into_iter()
        .flatten()
        .filter_map(Result::ok)
        .map(|r| r.path())
        .filter(|r| r.is_dir())
        .collect();
    revisiones.sort();
    revisiones.insert(0, carpeta.to_owned());
    revisiones
}

fn recortado(texto: &str) -> String {
    texto.chars().take(80).collect()
}

/// `archivo_con_codigo(carpeta)`.
fn archivo_con_codigo(carpeta: &Path) -> Option<String> {
    instantaneas(carpeta)
        .iter()
        .find_map(|base| codigo_de(base).or_else(|| pickle_de(base)))
}

fn codigo_de(base: &Path) -> Option<String> {
    for nombre in CONFIGURACIONES {
        let Some(datos) = configuracion(&base.join(nombre)) else {
            return Some(nombre.to_owned());
        };
        if json_py::verdadero(datos.get("model_file")) {
            let archivo = json_py::str_py(datos.get("model_file"));
            return Some(archivo.map_or_else(|| nombre.to_owned(), |a| recortado(&a)));
        }
        let mut vistas = Vec::new();
        if let Some(mapa) = datos.get("auto_map") {
            referencias(mapa, &mut vistas);
        }
        for referencia in vistas {
            if referencia.contains("--") {
                return Some(recortado(referencia));
            }
            let modulo = referencia.rsplit_once('.').map_or("", |(modulo, _)| modulo);
            let modulo = format!("{}.py", modulo.replace('.', "/"));
            if std::fs::symlink_metadata(base.join(&modulo)).is_ok() {
                return Some(recortado(&modulo));
            }
        }
    }
    None
}

/// Un pickle: leerlo ya es ejecutarlo.
fn pickle_de(base: &Path) -> Option<String> {
    let mut nombres: Vec<String> = std::fs::read_dir(base)
        .ok()?
        .filter_map(|e| e.ok()?.file_name().into_string().ok())
        .filter(|n| {
            let n = n.to_lowercase();
            [".pkl", ".pickle"].iter().any(|fin| n.ends_with(fin))
        })
        .collect();
    nombres.sort();
    nombres.first().map(|n| recortado(n))
}

fn impide(spec: &Spec, home: &str) -> Option<Impide> {
    let motor = spec.get("motor").and_then(Value::as_str);
    let motor = motor.filter(|m| !m.is_empty()).unwrap_or("llamacpp");
    if SIN_PYTHON.contains(&motor)
        || spec.get("adaptador").and_then(Value::as_str) == Some("generico")
    {
        return None;
    }
    let extra: Vec<&str> = spec
        .get("extra_args")
        .and_then(Value::as_array)
        .into_iter()
        .flatten()
        .filter_map(Value::as_str)
        .collect();
    let opcion = |a: &&str| a.split('=').next().unwrap_or_default().to_owned();
    if let Some(opcion) = extra.iter().map(opcion).find(|o| o.starts_with("--trust")) {
        return Some(Impide::Opcion(opcion.chars().take(60).collect()));
    }
    let de_la_spec = RUTAS
        .iter()
        .filter_map(|clave| spec.get(*clave)?.as_str())
        .filter(|r| !r.is_empty());
    let de_la_orden = extra.iter().map(|a| {
        if a.starts_with("--") {
            a.split_once('=').map_or("", |(_, valor)| valor)
        } else {
            a
        }
    });
    de_la_spec
        .chain(de_la_orden)
        .filter_map(|ruta| expandir(ruta, home).map(PathBuf::from))
        .filter(|carpeta| carpeta.is_dir())
        .find_map(|carpeta| archivo_con_codigo(&carpeta))
        .map(Impide::Archivo)
}

/// `motivo(ident, spec)`: por qué `ident` no puede arrancar con el motor de `spec`.
pub(super) fn motivo(entorno: &Entorno, ident: &str, spec: &Spec, home: &str) -> Option<String> {
    let codigo = idioma::resolver(entorno);
    match impide(spec, home) {
        Some(Impide::Archivo(archivo)) => Some(idioma::texto(
            "codigo_propio",
            codigo,
            &[("modelo", ident), ("archivo", &archivo)],
        )),
        Some(Impide::Opcion(opcion)) => Some(idioma::texto(
            "codigo_confiado",
            codigo,
            &[("modelo", ident), ("opcion", &opcion)],
        )),
        None => None,
    }
}

/// `mlx_lm_pregunta(python)`, en `carpeta`. Un intérprete que vale se recuerda: se mira más de una vez
/// por carga y cada sonda importa `mlx_lm`.
pub(super) fn mlx_lm_pregunta(python: &str, carpeta: &str) -> bool {
    static VALEN: Mutex<BTreeSet<String>> = Mutex::new(BTreeSet::new());
    let valen = || VALEN.lock().unwrap_or_else(PoisonError::into_inner);
    if valen().contains(python) {
        return true;
    }
    let mut orden = Command::new(python);
    orden.args(["-P", "-c", SONDA_MLX_LM]).current_dir(carpeta);
    let vale = brida_nucleo::con_espera(&mut orden, Duration::from_secs(25))
        .is_ok_and(|r| r.codigo == Some(0));
    if vale {
        valen().insert(python.to_owned());
    }
    vale
}

#[cfg(test)]
mod pruebas {
    use serde_json::{Value, json};

    use super::{Impide, SONDA_MLX_LM, archivo_con_codigo, impide};

    #[test]
    fn decide_como_el_original() {
        let casos: Value = serde_json::from_str(include_str!(concat!(
            env!("CARGO_MANIFEST_DIR"),
            "/../../gestor_modelos/pruebas/datos_codigo_modelo.json"
        )))
        .unwrap();
        let raiz = std::env::temp_dir().join(format!("brida-codigo-{}", std::process::id()));
        for (n, caso) in casos.as_array().unwrap().iter().enumerate() {
            let carpeta = raiz.join(n.to_string());
            std::fs::create_dir_all(&carpeta).unwrap();
            for (nombre, contenido) in caso["archivos"].as_object().unwrap() {
                let ruta = carpeta.join(nombre);
                std::fs::create_dir_all(ruta.parent().unwrap()).unwrap();
                std::fs::write(ruta, contenido.to_string()).unwrap();
            }
            assert_eq!(
                archivo_con_codigo(&carpeta).as_deref(),
                caso["codigo"].as_str(),
                "{caso}"
            );
        }
        std::fs::remove_dir_all(&raiz).unwrap();
    }

    #[test]
    fn mira_los_motores_de_python_y_lo_que_nombra_la_orden() {
        let raiz = std::env::temp_dir().join(format!("brida-codigo-orden-{}", std::process::id()));
        std::fs::create_dir_all(&raiz).unwrap();
        std::fs::write(raiz.join("config.json"), r#"{"model_file": "x.py"}"#).unwrap();
        let carpeta = raiz.to_str().unwrap();
        let con = |spec: Value| impide(spec.as_object().unwrap(), "/nada");
        for motor in [
            "mlx",
            "mtplx",
            "omlx",
            "mlx-vlm",
            "vllm-mlx",
            "rapid-mlx",
            "uno-nuevo",
        ] {
            assert!(
                con(json!({"motor": motor, "ruta": carpeta})).is_some(),
                "{motor}"
            );
        }
        assert!(con(json!({"motor": "llamacpp", "ruta": carpeta})).is_none());
        assert!(con(json!({"motor": "nuevo", "adaptador": "generico", "ruta": carpeta})).is_none());
        assert!(con(json!({"motor": "mlx", "extra_args": ["--draft-model", carpeta]})).is_some());
        assert!(matches!(
            con(json!({"motor": "mlx", "extra_args": ["--trust-remote-code"]})),
            Some(Impide::Opcion(o)) if o == "--trust-remote-code"
        ));
        std::fs::remove_dir_all(&raiz).unwrap();
    }

    #[test]
    fn la_sonda_es_la_del_original() {
        let original = include_str!(concat!(
            env!("CARGO_MANIFEST_DIR"),
            "/../../gestor_modelos/codigo_modelo.py"
        ));
        let junto = original.replace("\"\n                \"", "");
        assert!(junto.contains(SONDA_MLX_LM));
    }
}
