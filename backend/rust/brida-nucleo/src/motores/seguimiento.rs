//! Los motores que Brida ya instala pero que todavía no sirven para conversar (`sin_servidor` en el
//! registro). Gemelo de lo que el registro necesita de `motores_seguimiento.py`; mirar sus versiones
//! nuevas y compilarlos sigue en Python.

use std::sync::OnceLock;

use regex::Regex;
use serde_json::{Map, Value, json};

use super::compilar_regex;
use super::error::ErrorMotor;
use super::versiones::{es_commit, es_sha256};

/// Lo que cambia de la cadena de compilación entre versiones; el resto sale siempre del registro.
const PIEZA: [&str; 3] = ["version", "sha256", "bytes"];

fn re_version() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| compilar_regex(r"\A\d+(?:\.\d+){1,3}\z"))
}

fn texto<'v>(valor: &'v Value, clave: &str) -> &'v str {
    valor.get(clave).and_then(Value::as_str).unwrap_or("")
}

/// `se_compila(origen)`: es un programa nativo que se compila aquí desde su código.
pub(crate) fn se_compila(origen: &Map<String, Value>) -> bool {
    crate::json_py::verdadero(origen.get("compilacion"))
}

/// El repositorio, en minúsculas, de un motor curado que aún no tiene servidor; `None` si no se sigue.
pub(crate) fn repo_seguido(curado: Option<&Value>) -> Option<String> {
    let curado = curado?;
    if !crate::json_py::verdadero(curado.get("sin_servidor")) {
        return None;
    }
    let repo = curado.get("origen")?.get("repo")?.as_str()?;
    (!repo.is_empty()).then(|| repo.to_lowercase())
}

/// `origen_compilado(m, fuente, etiqueta, motivo)`: el origen de una versión posterior. La receta sale
/// del registro; de `fuente`, solo qué código y qué cadena.
///
/// # Errors
///
/// `SinMotor` si la versión no fija su código o su cadena.
pub(crate) fn origen_compilado(
    curado: &Value,
    fuente: Option<&Value>,
    etiqueta: &str,
    motivo: &str,
) -> Result<Map<String, Value>, ErrorMotor> {
    let nada = Value::Null;
    let fuente = fuente.unwrap_or(&nada);
    let (commit, arbol) = (texto(fuente, "commit"), texto(fuente, "arbol"));
    if !es_commit(commit) || !es_commit(arbol) {
        return Err(ErrorMotor::sin_motor(
            "la versión seguida no fija su código",
        ));
    }
    let mal_fijada = || {
        ErrorMotor::sin_motor("el registro no fija bien la cadena de compilación; no se instala")
    };
    let mut origen = curado
        .get("origen")
        .and_then(Value::as_object)
        .cloned()
        .ok_or_else(mal_fijada)?;
    let cadena = origen
        .get_mut("compilacion")
        .and_then(|c| c.get_mut("cadena"))
        .and_then(Value::as_object_mut)
        .ok_or_else(mal_fijada)?;
    let propia = fuente.get("cadena").unwrap_or(&nada);
    let valida = re_version().is_match(texto(propia, "version"))
        && es_sha256(texto(propia, "sha256"))
        && propia
            .get("bytes")
            .and_then(Value::as_i64)
            .is_some_and(|b| b > 0);
    if !valida {
        return Err(mal_fijada());
    }
    for clave in PIEZA {
        cadena.insert(
            clave.to_owned(),
            propia.get(clave).cloned().unwrap_or(Value::Null),
        );
    }
    origen.insert("etiqueta".to_owned(), Value::from(etiqueta));
    origen.insert("commit".to_owned(), Value::from(commit));
    origen.insert("arbol".to_owned(), Value::from(arbol));
    origen.insert("fijacion".to_owned(), json!({"motivo": motivo}));
    Ok(origen)
}

#[cfg(test)]
mod pruebas {
    use serde_json::{Value, json};

    use super::{origen_compilado, repo_seguido};

    fn curado() -> Value {
        json!({"sin_servidor": {"motivo": "aún no conversa"}, "origen": {
            "tipo": "github-commit", "repo": "Autor/Motor", "commit": "1".repeat(40), "arbol": "2".repeat(40),
            "compilacion": {"orden": ["build"], "cadena": {"nombre": "Lengua", "programa": "lengua",
                "version": "0.0.1", "sha256": "a".repeat(64), "bytes": 5}}}})
    }

    #[test]
    fn solo_se_sigue_al_curado_sin_servidor() {
        assert_eq!(
            repo_seguido(Some(&curado())).as_deref(),
            Some("autor/motor")
        );
        assert_eq!(repo_seguido(None), None);
        assert_eq!(
            repo_seguido(Some(&json!({"origen": {"repo": "a/b"}}))),
            None
        );
    }

    #[test]
    fn de_la_ficha_solo_salen_el_codigo_y_la_cadena() {
        let fuente = json!({"commit": "3".repeat(40), "arbol": "4".repeat(40), "orden": ["otra"],
            "cadena": {"version": "0.0.2", "sha256": "b".repeat(64), "bytes": 7, "programa": "otro"}});
        let origen =
            origen_compilado(&curado(), Some(&fuente), "v0.2.0", "fijada").expect("válida");
        let compilacion = origen.get("compilacion").expect("la receta");
        assert_eq!(compilacion.get("orden"), Some(&json!(["build"])));
        assert_eq!(
            compilacion.get("cadena"),
            Some(
                &json!({"nombre": "Lengua", "programa": "lengua", "version": "0.0.2",
                "sha256": "b".repeat(64), "bytes": 7})
            )
        );
        assert_eq!(origen.get("commit"), Some(&json!("3".repeat(40))));
        assert!(origen_compilado(&curado(), None, "v0.2.0", "fijada").is_err());
        let sin_suma = json!({"commit": "3".repeat(40), "arbol": "4".repeat(40),
            "cadena": {"version": "0.0.2", "sha256": "corta", "bytes": 7}});
        assert!(origen_compilado(&curado(), Some(&sin_suma), "v0.2.0", "fijada").is_err());
    }
}
