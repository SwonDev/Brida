//! El catálogo curado de Magnitude (`gestor_modelos/catalogo_magnitude.py`): recomendaciones y
//! aceleradores versionados en `catalogo_magnitude.json`, junto al paquete. Se valida entero antes
//! de usarlo; un catálogo que no vale es un error, nunca un catálogo a medias.

use std::sync::OnceLock;

use regex::Regex;
use serde_json::{Map, Value};

use crate::estado::Fallo;
use crate::json_py;

/// Los estados de un modelo y de un peldaño de cuantización (`ESTADOS`).
const ESTADOS: [&str; 3] = ["supported", "deprecated", "disabled"];

fn compilar(patron: &str) -> Regex {
    Regex::new(patron).unwrap_or_else(|e| unreachable!("patrón fijo válido: {e}"))
}

fn coincide(celda: &'static OnceLock<Regex>, patron: &str, texto: &str) -> bool {
    celda.get_or_init(|| compilar(patron)).is_match(texto)
}

/// `_leer()`: el catálogo validado de `archivo`. Cualquier fallo de lectura o de validación es la
/// excepción del original; un JSON que solo Python lee, o un valor que `str()` convertiría, se le
/// deriva.
///
/// # Errors
///
/// [`Fallo::Excepcion`] si no se lee o no vale; [`Fallo::Original`] si solo el original lo resuelve.
pub fn leer(archivo: &str) -> Result<Vec<Value>, Fallo> {
    let bytes = std::fs::read(archivo).map_err(|_| Fallo::excepcion())?;
    let texto = std::str::from_utf8(&bytes).map_err(|_| Fallo::excepcion())?;
    let datos: Value = serde_json::from_str(texto).map_err(|_| Fallo::Original)?;
    if !json_py::fiel(&datos) {
        return Err(Fallo::Original);
    }
    validar(&datos)?;
    match datos.get("modelos") {
        Some(Value::Array(modelos)) => Ok(modelos.clone()),
        _ => Err(Fallo::excepcion()),
    }
}

/// `modelo(ident)`: el modelo del catálogo con ese `id`.
pub fn modelo<'c>(modelos: &'c [Value], ident: &str) -> Option<&'c Map<String, Value>> {
    modelos
        .iter()
        .filter_map(Value::as_object)
        .find(|m| m.get("id").and_then(Value::as_str) == Some(ident))
}

fn texto(valor: Option<&Value>) -> Option<&str> {
    valor.and_then(Value::as_str)
}

fn es_estado(valor: Option<&Value>) -> bool {
    texto(valor).is_some_and(|e| ESTADOS.contains(&e))
}

/// `str(valor or "")` de un campo que debe ser texto: `Ok` con el texto, `Err(Original)` si es un
/// valor verdadero que no es texto (lo que `str()` daría solo lo sabe el original).
fn texto_o_vacio(valor: Option<&Value>) -> Result<&str, Fallo> {
    match valor {
        Some(Value::String(t)) => Ok(t),
        otro if json_py::verdadero(otro) => Err(Fallo::Original),
        _ => Ok(""),
    }
}

/// `validar(datos)`.
fn validar(datos: &Value) -> Result<(), Fallo> {
    static ID: OnceLock<Regex> = OnceLock::new();
    static COMMIT: OnceLock<Regex> = OnceLock::new();
    let mal = Err(Fallo::excepcion());
    let Value::Object(raiz) = datos else {
        return mal;
    };
    if !json_py::igual_a_uno(raiz.get("version")) {
        return mal;
    }
    let Some(Value::Array(modelos)) = raiz.get("modelos") else {
        return mal;
    };
    let mut ids: Vec<&str> = Vec::new();
    for (indice, modelo) in modelos.iter().enumerate() {
        let Value::Object(modelo) = modelo else {
            return mal;
        };
        let ident = texto_o_vacio(modelo.get("id"))?;
        if !coincide(&ID, r"^[a-z0-9][a-z0-9.-]{0,95}$", ident) || ids.contains(&ident) {
            return mal;
        }
        ids.push(ident);
        if !es_estado(modelo.get("estado")) || !repo_valido(modelo.get("repositorio")) {
            return mal;
        }
        let commit = texto_o_vacio(modelo.get("commit"))?;
        if !coincide(&COMMIT, r"^[0-9a-f]{40}$", commit) {
            return mal;
        }
        validar_cuantizaciones(modelo.get("cuantizaciones"))?;
        validar_aceleradores(modelo)?;
        if retirado(modelo) {
            sustituto_incluido(modelo.get("sustituto"), &ids, &modelos[indice..])?;
        }
    }
    for modelo in modelos.iter().filter_map(Value::as_object) {
        if retirado(modelo) {
            let buscado = modelo.get("sustituto");
            let sustituto = modelos
                .iter()
                .filter_map(Value::as_object)
                .find(|m| m.get("id") == buscado)
                .ok_or(Fallo::excepcion())?;
            if texto(sustituto.get("estado")) != Some("supported") {
                return mal;
            }
        }
    }
    Ok(())
}

fn retirado(elemento: &Map<String, Value>) -> bool {
    matches!(
        texto(elemento.get("estado")),
        Some("deprecated" | "disabled")
    )
}

/// `sustituto not in ids and not any(m.get("id") == sustituto for m in modelos)`: el original
/// recorre todos los modelos (también los que aún no validó) y lanza al dar con uno que no es un
/// objeto antes de encontrarlo. Se comprueban los anteriores y el resto desde el actual.
fn sustituto_incluido(
    sustituto: Option<&Value>,
    ids: &[&str],
    resto: &[Value],
) -> Result<(), Fallo> {
    let Some(Value::String(sustituto)) = sustituto else {
        return Err(Fallo::Original);
    };
    if ids.contains(&sustituto.as_str()) {
        return Ok(());
    }
    for m in resto {
        let Value::Object(m) = m else {
            return Err(Fallo::excepcion());
        };
        if m.get("id").and_then(Value::as_str) == Some(sustituto) {
            return Ok(());
        }
    }
    Err(Fallo::excepcion())
}

fn validar_cuantizaciones(valor: Option<&Value>) -> Result<(), Fallo> {
    let mal = Err(Fallo::excepcion());
    let Some(Value::Array(cuantizaciones)) = valor else {
        return mal;
    };
    if cuantizaciones.is_empty() {
        return mal;
    }
    let mut formatos: Vec<&str> = Vec::new();
    for q in cuantizaciones {
        let Value::Object(q) = q else {
            return mal;
        };
        let Some(Value::Array(archivos)) = q.get("archivos") else {
            return mal;
        };
        let Some(formato) = texto(q.get("formato")).filter(|f| !f.is_empty()) else {
            return mal;
        };
        if !es_estado(q.get("estado")) || formatos.contains(&formato) {
            return mal;
        }
        formatos.push(formato);
        if !archivos.iter().all(ruta_valida) {
            return mal;
        }
        if retirado(q) {
            let sustituto = texto(q.get("sustituto")).filter(|s| !s.is_empty() && *s != formato);
            let soportado = sustituto.is_some_and(|s| {
                cuantizaciones.iter().filter_map(Value::as_object).any(|x| {
                    texto(x.get("formato")) == Some(s)
                        && texto(x.get("estado")) == Some("supported")
                })
            });
            if !soportado {
                return mal;
            }
        }
    }
    Ok(())
}

fn validar_aceleradores(modelo: &Map<String, Value>) -> Result<(), Fallo> {
    let vacia = Value::Array(Vec::new());
    let Value::Array(aceleradores) = modelo.get("aceleradores").unwrap_or(&vacia) else {
        return Err(Fallo::excepcion());
    };
    let no_vacio = |v: Option<&Value>| texto(v).is_some_and(|t| !t.is_empty());
    let bueno = |a: &Value| {
        a.as_object().is_some_and(|a| {
            no_vacio(a.get("tipo"))
                && no_vacio(a.get("motor"))
                && matches!(
                    texto(a.get("estado")),
                    Some("activo" | "declarado" | "omitido")
                )
                && a.get("medido").is_some_and(Value::is_boolean)
        })
    };
    if aceleradores.iter().all(bueno) {
        Ok(())
    } else {
        Err(Fallo::excepcion())
    }
}

/// `hf._validar_repo`: `organización/nombre` con caracteres válidos. `re.match` con `$` admite un
/// salto de línea final.
fn repo_valido(valor: Option<&Value>) -> bool {
    static REPO: OnceLock<Regex> = OnceLock::new();
    let Some(repo) = texto(valor) else {
        return false;
    };
    coincide(
        &REPO,
        r"^[A-Za-z0-9][A-Za-z0-9_.-]{0,95}/[A-Za-z0-9_.-]{1,95}\n?$",
        repo,
    ) && !repo.contains("..")
        && !repo.contains("--")
        && !repo.split('/').nth(1).is_some_and(|n| n.starts_with('.'))
}

/// `hf._validar_ruta`: `None` vale; un texto, relativo, sin `\`, sin controles y sin tramos `..`
/// ni vacíos.
fn ruta_valida(valor: &Value) -> bool {
    match valor {
        Value::Null => true,
        Value::String(ruta) => {
            !ruta.is_empty()
                && !ruta.starts_with('/')
                && !ruta.contains('\\')
                && !ruta
                    .chars()
                    .any(|c| u32::from(c) < 32 || u32::from(c) == 127)
                && !ruta.split('/').any(|p| p.is_empty() || p == "..")
        }
        _ => false,
    }
}

/// `_coincide_version(version, cuantizacion)`: la etiqueta de una versión de Magnitude nombra el
/// formato del peldaño o su alias corto. `None` si el alias no es texto (el original le aplica
/// `str()`).
pub fn coincide_version(
    version: &Map<String, Value>,
    cuantizacion: &Map<String, Value>,
) -> Option<bool> {
    static ETIQUETA: OnceLock<Regex> = OnceLock::new();
    let minusculas = texto(version.get("label")).map_or_else(String::new, str::to_lowercase);
    let re = ETIQUETA.get_or_init(|| compilar(r"[a-z0-9]+(?:_[a-z0-9]+)*"));
    let etiquetas: Vec<&str> = re.find_iter(&minusculas).map(|m| m.as_str()).collect();
    comparar(&etiquetas, cuantizacion)
}

fn comparar(etiquetas: &[&str], cuantizacion: &Map<String, Value>) -> Option<bool> {
    let formato = texto_o_vacio(cuantizacion.get("formato"))
        .ok()?
        .to_lowercase();
    if etiquetas.contains(&formato.as_str()) {
        return Some(true);
    }
    let alias = texto_o_vacio(cuantizacion.get("modelo_magnitude")).ok()?;
    let alias = alias.rsplit(':').next().unwrap_or_default().to_lowercase();
    Some(!alias.is_empty() && etiquetas.contains(&alias.as_str()))
}

#[cfg(test)]
mod pruebas {
    use serde_json::json;

    use super::*;

    fn catalogo(modelos: &Value) -> Value {
        json!({"version": 1, "modelos": modelos})
    }

    fn modelo_bueno(id: &str) -> Value {
        json!({"id": id, "estado": "supported", "repositorio": "org/nombre",
               "commit": "0123456789abcdef0123456789abcdef01234567",
               "cuantizaciones": [{"formato": "Q4_0", "estado": "supported", "archivos": ["a.gguf", null]}]})
    }

    #[test]
    fn valida_como_el_original() {
        assert_eq!(validar(&catalogo(&json!([modelo_bueno("m1")]))), Ok(()));
        assert_eq!(
            validar(&catalogo(&json!([modelo_bueno("m1"), modelo_bueno("m1")]))),
            Err(Fallo::Excepcion),
            "id duplicado"
        );
        let mut retirado = modelo_bueno("viejo");
        retirado["estado"] = json!("deprecated");
        retirado["sustituto"] = json!("nuevo");
        assert_eq!(
            validar(&catalogo(&json!([retirado.clone(), modelo_bueno("nuevo")]))),
            Ok(()),
            "el sustituto puede venir después"
        );
        assert_eq!(
            validar(&catalogo(&json!([retirado, 5, modelo_bueno("nuevo")]))),
            Err(Fallo::Excepcion),
            "un modelo que no es objeto antes del sustituto"
        );
        assert_eq!(
            validar(&json!({"version": true, "modelos": [modelo_bueno("m")]})),
            Ok(()),
            "True == 1 en Python"
        );
        let mut id_numero = modelo_bueno("m");
        id_numero["id"] = json!(5);
        assert_eq!(
            validar(&catalogo(&json!([id_numero]))),
            Err(Fallo::Original)
        );
    }

    #[test]
    fn repos_y_rutas_de_hf() {
        assert!(
            repo_valido(Some(&json!("org/nombre\n"))),
            "re.match y $ admiten el salto final"
        );
        assert!(!repo_valido(Some(&json!("org/.oculto"))));
        assert!(!repo_valido(Some(&json!("org/a--b"))));
        assert!(ruta_valida(&json!("dir/a.gguf")));
        assert!(!ruta_valida(&json!("dir//a.gguf")));
        assert!(!ruta_valida(&json!("../a")));
        assert!(!ruta_valida(&json!(5)));
    }

    #[test]
    fn la_etiqueta_nombra_el_formato_o_su_alias() {
        let q = json!({"formato": "Q2_0", "modelo_magnitude": "org/m:q2"});
        let q = q.as_object().expect("objeto");
        let v = |l: &str| json!({"label": l}).as_object().cloned().expect("objeto");
        assert_eq!(coincide_version(&v("Modelo Q2_0 (rápido)"), q), Some(true));
        assert_eq!(coincide_version(&v("modelo q2"), q), Some(true));
        assert_eq!(coincide_version(&v("q4_0"), q), Some(false));
        assert_eq!(
            coincide_version(&json!({}).as_object().cloned().expect("objeto"), q),
            Some(false)
        );
    }
}
