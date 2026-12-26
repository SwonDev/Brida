//! `modelos-control comfyui-lista-curada --json` y `comfyui-guardar-plantilla --json-stdin`
//! (`inspector_comfyui.py`): los nodos de las plantillas curadas y las plantillas que guarda la
//! persona, sin tocar el runtime de `ComfyUI`.
//!
//! Las dos se responden aquí enteras, también la escritura de la plantilla (un archivo nuevo 0600 en
//! `AI/plantillas-usuario/comfyui/` del almacenamiento, sin sobrescribir). Derivan las plantillas del
//! paquete con una forma que solo Python recorre igual, un nombre que no es texto o no es ASCII (el
//! nombre del archivo pasa por `unicodedata.normalize`) y un workflow con enteros fuera de `i64`.

use std::fs::{self, DirBuilder, OpenOptions};
use std::io::{ErrorKind, Write as _};
use std::os::unix::fs::{DirBuilderExt as _, OpenOptionsExt as _};
use std::path::Path;
use std::process::ExitCode;
use std::sync::OnceLock;

use brida_nucleo::almacenamiento::aviso_sin_almacen;
use brida_nucleo::estado::Fallo;
use brida_nucleo::motores::catalogo::raiz_backend;
use brida_nucleo::motores::paquete::sha256_hex;
use brida_nucleo::{NVME_NO_MONTADO, RutasBrida, json_py};
use regex::Regex;
use serde_json::{Map, Value, json};

use super::artefactos::unir;
use super::grafo::espacio_py;
use super::{MAX_ENTRADA_B7, Respuesta, arrancar, entrada_objeto, responder};

/// `generar.MOTORES`.
const MOTORES: [&str; 6] = [
    "comfyui",
    "mflux",
    "mlx-audio",
    "parakeet-mlx",
    "seed-vc",
    "idol-sdk",
];
const MAX_BYTES_WORKFLOW: usize = 4 * 1024 * 1024;
const MAX_NOMBRE: usize = 80;

/// Responde la orden o declina (`None`) antes de imprimir nada.
pub(super) fn ejecutar(argumentos: &[String]) -> Option<ExitCode> {
    let rutas = arrancar(argumentos)?;
    let forma: Vec<&str> = argumentos.iter().map(String::as_str).collect();
    let respuesta = match forma.as_slice() {
        ["comfyui-lista-curada", "--json"] => lista_curada(&rutas),
        ["comfyui-guardar-plantilla", "--json-stdin"] => match entrada_objeto(MAX_ENTRADA_B7) {
            Ok(datos) => guardar_plantilla(&rutas, &datos),
            Err(respuesta) => respuesta,
        },
        _ => return None,
    };
    responder(&rutas, respuesta)
}

/// `_sobre(**campos)`: el contrato, los campos y `error: None`.
fn sobre(campos: impl IntoIterator<Item = (&'static str, Value)>) -> Map<String, Value> {
    let mut m = Map::new();
    m.insert("version_contrato".to_owned(), json!(1));
    for (clave, valor) in campos {
        m.insert(clave.to_owned(), valor);
    }
    m.insert("error".to_owned(), Value::Null);
    m
}

/// `_error(codigo, mensaje)`: sin `estado`.
fn error(codigo: &str, mensaje: &str) -> Map<String, Value> {
    let mut m = Map::new();
    m.insert("version_contrato".to_owned(), json!(1));
    m.insert(
        "error".to_owned(),
        json!({"codigo": codigo, "mensaje": mensaje}),
    );
    m
}

/// Una plantilla del paquete: su identificador, su versión y las clases de nodo de su grafo.
#[derive(Debug, Clone, PartialEq, Eq)]
struct Plantilla {
    id: String,
    version: i64,
    motor: String,
    nodos: Vec<String>,
}

fn nombre_plantilla() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| {
        Regex::new(r"\A[a-z0-9-]+@v\d+\.json\z")
            .unwrap_or_else(|e| unreachable!("patrón fijo válido: {e}"))
    })
}

/// `generar.plantillas()`, de cada una lo que usan la lista curada y la validación. Una plantilla
/// que no es un objeto, con un identificador o una versión que no son texto y entero, o con un
/// grafo que no recorre igual, la lee el original.
fn plantillas(rutas: &RutasBrida) -> Result<Vec<Plantilla>, Fallo> {
    let carpeta = unir(
        &unir(&raiz_backend(rutas), "gestor_modelos"),
        "plantillas_generacion",
    );
    let Ok(entradas) = fs::read_dir(&carpeta) else {
        return if Path::new(&carpeta).is_dir() {
            Err(Fallo::Original)
        } else {
            Ok(Vec::new())
        };
    };
    let mut nombres = Vec::new();
    for entrada in entradas {
        let nombre = entrada.map_err(|_| Fallo::Original)?.file_name();
        nombres.push(nombre.into_string().map_err(|_| Fallo::Original)?);
    }
    nombres.sort();
    let mut lista = Vec::new();
    for nombre in nombres.iter().filter(|n| nombre_plantilla().is_match(n)) {
        let texto = fs::read_to_string(unir(&carpeta, nombre)).map_err(|_| Fallo::Original)?;
        let Some(Value::Object(p)) = json_py::cargar(&texto)? else {
            return Err(Fallo::Original);
        };
        if let Some(plantilla) = plantilla(nombre, &p)? {
            lista.push(plantilla);
        }
    }
    Ok(lista)
}

/// Una plantilla leída, o `None` si su nombre no casa con su contenido o su motor no es de
/// `motor instalar`.
fn plantilla(nombre: &str, p: &Map<String, Value>) -> Result<Option<Plantilla>, Fallo> {
    let (Some(Value::String(id)), Some(Value::Number(version))) = (p.get("id"), p.get("version"))
    else {
        return Err(Fallo::Original);
    };
    let version = version.as_i64().ok_or(Fallo::Original)?;
    let motor = match p.get("motor") {
        Some(Value::String(motor)) if MOTORES.contains(&motor.as_str()) => motor.clone(),
        // `p.get("motor") not in MOTORES`.
        _ => return Ok(None),
    };
    if format!("{id}@v{version}.json") != nombre {
        return Ok(None);
    }
    Ok(Some(Plantilla {
        id: id.clone(),
        version,
        motor,
        nodos: nodos_de(p)?,
    }))
}

/// `generar.nodos_de(plantilla)`: las clases de nodo de su grafo, sin repetir y ordenadas.
fn nodos_de(p: &Map<String, Value>) -> Result<Vec<String>, Fallo> {
    let grafo = match p.get("grafo") {
        Some(Value::Object(grafo)) => grafo.values().collect(),
        otro if !json_py::verdadero(otro) => Vec::new(),
        _ => return Err(Fallo::Original),
    };
    let mut clases = Vec::new();
    for nodo in grafo {
        let Value::Object(nodo) = nodo else {
            return Err(Fallo::Original);
        };
        match nodo.get("class_type") {
            Some(Value::String(clase)) if !clase.is_empty() => clases.push(clase.clone()),
            clase if !json_py::verdadero(clase) => {}
            // Una clase que no es texto se ordena (o no) con las demás a la manera de Python.
            _ => return Err(Fallo::Original),
        }
    }
    clases.sort();
    clases.dedup();
    Ok(clases)
}

/// `generar.nodos_comfyui()`.
fn nodos_comfyui(lista: &[Plantilla]) -> Vec<String> {
    let mut nodos: Vec<String> = lista
        .iter()
        .filter(|p| p.motor == "comfyui")
        .flat_map(|p| p.nodos.iter().cloned())
        .collect();
    nodos.sort();
    nodos.dedup();
    nodos
}

/// `lista_curada()`.
fn lista_curada(rutas: &RutasBrida) -> Respuesta {
    let lista = plantillas(rutas)?;
    let mut ids: Vec<String> = lista
        .iter()
        .filter(|p| p.motor == "comfyui")
        .map(|p| format!("{}@{}", p.id, p.version))
        .collect();
    ids.sort();
    Ok(sobre([
        ("nodos", json!(nodos_comfyui(&lista))),
        ("plantillas", json!(ids)),
    ]))
}

/// `clases_de_workflow(workflow)`: las clases de nodo del formato UI (`nodes[].type`) o API
/// (`{id: {class_type}}`), o el rechazo de la estructura.
fn clases_de_workflow(workflow: Option<&Value>) -> Result<Vec<String>, &'static str> {
    let Some(Value::Object(workflow)) = workflow else {
        return Err("El archivo no es un flujo de ComfyUI.");
    };
    let tipos: Vec<Option<&Value>> = match workflow.get("nodes") {
        Some(Value::Array(nodos)) => nodos
            .iter()
            .filter_map(Value::as_object)
            .map(|n| n.get("type"))
            .collect(),
        _ => workflow
            .values()
            .filter_map(Value::as_object)
            .filter_map(|v| v.get("class_type").map(Some))
            .collect(),
    };
    let mut clases: Vec<String> = tipos
        .into_iter()
        .filter_map(|t| t.and_then(Value::as_str))
        .filter(|t| !t.trim_matches(espacio_py).is_empty())
        .map(str::to_owned)
        .collect();
    if clases.is_empty() {
        return Err("El archivo no contiene nodos de ComfyUI.");
    }
    clases.sort();
    clases.dedup();
    Ok(clases)
}

/// `slug_nombre(nombre)` de un nombre ASCII (para él, `NFKD` no cambia nada).
fn slug_nombre(nombre: &str) -> String {
    let mut slug = String::new();
    for c in nombre.to_ascii_lowercase().chars() {
        if c.is_ascii_lowercase() || c.is_ascii_digit() {
            slug.push(c);
        } else if !slug.ends_with('-') {
            slug.push('-');
        }
    }
    let slug = slug.trim_matches('-');
    let corto = slug.get(..40).unwrap_or(slug).trim_end_matches('-');
    if corto.is_empty() {
        "plantilla".to_owned()
    } else {
        corto.to_owned()
    }
}

/// `guardar_plantilla(datos)`.
fn guardar_plantilla(rutas: &RutasBrida, datos: &Map<String, Value>) -> Respuesta {
    // `str(datos.get("nombre") or "").strip()`.
    let crudo = if json_py::verdadero(datos.get("nombre")) {
        json_py::str_py(datos.get("nombre")).ok_or(Fallo::Original)?
    } else {
        String::new()
    };
    let nombre = crudo.trim_matches(espacio_py);
    if nombre.is_empty() || nombre.chars().count() > MAX_NOMBRE {
        return Ok(error(
            "nombre",
            &format!("El nombre debe tener entre 1 y {MAX_NOMBRE} caracteres."),
        ));
    }
    let workflow = datos.get("workflow");
    // El flujo como texto lo lee el original.
    if workflow.is_some_and(Value::is_string) {
        return Err(Fallo::Original);
    }
    if !workflow.is_none_or(json_py::fiel) {
        return Err(Fallo::Original);
    }
    let serializado = json_py::volcar_con_sangria(
        &json_py::ordenar_claves(workflow.unwrap_or(&Value::Null)),
        2,
    );
    if serializado.len() > MAX_BYTES_WORKFLOW {
        return Ok(error("tamano", "El workflow supera el límite de 4,2 MB."));
    }
    let curada = nodos_comfyui(&plantillas(rutas)?);
    let clases = match clases_de_workflow(workflow) {
        Ok(clases) => clases,
        Err(mensaje) => return Ok(error("estructura", mensaje)),
    };
    let fuera: Vec<&str> = clases
        .iter()
        .filter(|c| !curada.contains(c))
        .map(String::as_str)
        .collect();
    if !fuera.is_empty() {
        let mensaje = format!(
            "Contiene nodos fuera de la lista curada: {}.",
            fuera.join(", ")
        );
        return Ok(error("fuera_de_lista", &mensaje));
    }
    let base = rutas.nvme();
    if !conectado(base) {
        let mensaje = format!(
            "{}: no se guarda la plantilla.",
            aviso_sin_almacen(base, rutas.entorno())
        );
        return Ok(error("nvme", &mensaje));
    }
    // El nombre del archivo pasa por `unicodedata.normalize("NFKD", …)`: fuera de ASCII, el original.
    if !nombre.is_ascii() {
        return Err(Fallo::Original);
    }
    let sha = sha256_hex(serializado.as_bytes());
    let nombre_archivo = format!(
        "{}-{}.json",
        slug_nombre(nombre),
        sha.get(..8).unwrap_or_default()
    );
    let carpeta = unir(&unir(base, "plantillas-usuario"), "comfyui");
    crear_carpeta(&carpeta)?;
    let ya_existia = escribir_nuevo(&unir(&carpeta, &nombre_archivo), &serializado)?;
    Ok(sobre([
        ("nombre_archivo", json!(nombre_archivo)),
        ("sha256", json!(sha)),
        ("nodos", json!(clases)),
        ("ya_existia", json!(ya_existia)),
    ]))
}

/// `_carpeta_destino()`: el almacenamiento está conectado si su carpeta existe.
fn conectado(base: &str) -> bool {
    !base.is_empty() && base != NVME_NO_MONTADO && Path::new(base).is_dir()
}

/// `os.makedirs(carpeta, mode=0o700, exist_ok=True)`: los padres con el modo por defecto y la
/// última con 0700; que ya sea una carpeta no es un error.
fn crear_carpeta(carpeta: &str) -> Result<(), Fallo> {
    let ruta = Path::new(carpeta);
    if let Some(padre) = ruta.parent().filter(|p| !p.is_dir()) {
        fs::create_dir_all(padre).map_err(|_| Fallo::excepcion())?;
    }
    match DirBuilder::new().mode(0o700).create(ruta) {
        Ok(()) => Ok(()),
        Err(_) if ruta.is_dir() => Ok(()),
        Err(_) => Err(Fallo::excepcion()),
    }
}

/// `os.open(ruta, O_WRONLY | O_CREAT | O_EXCL, 0o600)` y el texto con su salto final. `true` si ya
/// existía (no se toca).
fn escribir_nuevo(ruta: &str, texto: &str) -> Result<bool, Fallo> {
    let archivo = OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o600)
        .open(ruta);
    let mut archivo = match archivo {
        Ok(archivo) => archivo,
        Err(e) if e.kind() == ErrorKind::AlreadyExists => return Ok(true),
        Err(_) => return Err(Fallo::excepcion()),
    };
    archivo
        .write_all(texto.as_bytes())
        .and_then(|()| archivo.write_all(b"\n"))
        .map_err(|_| Fallo::excepcion())?;
    Ok(false)
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn las_clases_salen_de_los_dos_formatos() {
        let clases = |w: Value| clases_de_workflow(Some(&w));
        assert_eq!(
            clases(
                json!({"nodes": [{"type": "B"}, {"type": "A"}, {"type": "B"}, 3, {"type": " "}, {"type": 5}]})
            ),
            Ok(vec!["A".to_owned(), "B".to_owned()])
        );
        assert_eq!(
            clases(
                json!({"1": {"class_type": "K"}, "2": {"x": 1}, "3": "y", "4": {"class_type": "\x1f"}})
            ),
            Ok(vec!["K".to_owned()])
        );
        assert_eq!(
            clases(json!({"nodes": "x", "1": {"class_type": "K"}})),
            Ok(vec!["K".to_owned()]),
            "nodes no lista"
        );
        assert_eq!(
            clases(json!({"nodes": []})),
            Err("El archivo no contiene nodos de ComfyUI.")
        );
        assert_eq!(
            clases(json!([1])),
            Err("El archivo no es un flujo de ComfyUI.")
        );
        assert_eq!(
            clases_de_workflow(None),
            Err("El archivo no es un flujo de ComfyUI.")
        );
        assert_eq!(
            clases(json!({"nodes": [{"type": " A "}]})),
            Ok(vec![" A ".to_owned()]),
            "sin recortar"
        );
    }

    #[test]
    fn el_slug_es_el_de_python() {
        assert_eq!(slug_nombre("Mi Plantilla 2"), "mi-plantilla-2");
        assert_eq!(slug_nombre("--__--"), "plantilla");
        assert_eq!(slug_nombre("a!!b??"), "a-b");
        assert_eq!(
            slug_nombre(&format!("{}-b", "a".repeat(39))),
            "a".repeat(39)
        );
        assert_eq!(slug_nombre(&"x".repeat(50)), "x".repeat(40));
    }

    #[test]
    fn la_plantilla_se_lee_con_su_nombre() {
        let p = |v: Value| plantilla("flux@v1.json", v.as_object().unwrap_or(&Map::new()));
        let leida = p(json!({"id": "flux", "version": 1, "motor": "comfyui",
                             "grafo": {"1": {"class_type": "B"}, "2": {"class_type": "A"}, "3": {"class_type": "B"}}}));
        assert_eq!(
            leida.ok().flatten().map(|p| p.nodos),
            Some(vec!["A".to_owned(), "B".to_owned()])
        );
        assert_eq!(
            p(json!({"id": "flux", "version": 2, "motor": "comfyui"})).ok(),
            Some(None),
            "otro nombre"
        );
        assert_eq!(
            p(json!({"id": "flux", "version": 1, "motor": "otro"})).ok(),
            Some(None),
            "motor ajeno"
        );
        assert!(matches!(
            p(json!({"id": "flux", "version": "1", "motor": "comfyui"})),
            Err(Fallo::Original)
        ));
        assert!(matches!(
            p(
                json!({"id": "flux", "version": 1, "motor": "comfyui", "grafo": {"1": {"class_type": 3}}})
            ),
            Err(Fallo::Original)
        ));
        assert!(matches!(
            p(json!({"id": "flux", "version": 1, "motor": "comfyui", "grafo": [1]})),
            Err(Fallo::Original)
        ));
        assert_eq!(
            p(json!({"id": "flux", "version": 1, "motor": "mflux", "grafo": {}}))
                .ok()
                .flatten()
                .map(|p| p.nodos),
            Some(vec![])
        );
    }

    #[test]
    fn sin_carpeta_no_hay_almacenamiento() {
        assert!(!conectado(""));
        assert!(!conectado(NVME_NO_MONTADO));
        assert!(!conectado("/nada/de/nada"));
        let carpeta = std::env::temp_dir();
        assert!(conectado(&carpeta.to_string_lossy()));
    }

    #[test]
    fn el_archivo_nuevo_no_se_sobrescribe() {
        let carpeta = std::env::temp_dir().join(format!("brida-comfyui-{}", std::process::id()));
        let destino = carpeta.join("a").join("comfyui");
        let destino = destino.to_string_lossy();
        assert!(crear_carpeta(&destino).is_ok());
        assert!(crear_carpeta(&destino).is_ok(), "ya existe");
        let ruta = format!("{destino}/p.json");
        assert_eq!(escribir_nuevo(&ruta, "{}").ok(), Some(false));
        assert_eq!(escribir_nuevo(&ruta, "otro").ok(), Some(true));
        assert_eq!(fs::read_to_string(&ruta).ok().as_deref(), Some("{}\n"));
        fs::remove_dir_all(&carpeta).ok();
    }
}
