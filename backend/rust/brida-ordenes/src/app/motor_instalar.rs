//! `modelos-control motor-instalar <id> [<versión>] --json` (`instalar_motor.propuesta`): propone instalar un
//! motor del registro con su artefacto oficial y su hash, sin escribir ni descargar nada.
//!
//! Se responden aquí los rechazos que solo miran el identificador, la versión pedida y la entrada del registro. Lo
//! bloqueado no se rechaza: el original lo propone con su veto para que decida la persona. La propuesta que pasa
//! toma la fase del motor, mira sus vetos y pregunta a GitHub o a `PyPI` por la publicación: eso lo resuelve el
//! original, igual que `confirmar` (una operación con firma), `estado` y `cancelar` (el registro de trabajos) y
//! las comprobaciones propias de Ollama, oMLX y Rapid-MLX.

use std::process::ExitCode;
use std::sync::OnceLock;

use brida_nucleo::estado::Fallo;
use brida_nucleo::motores::desinstalados::CON_MANTENEDOR;
use brida_nucleo::{json_py, motores};
use regex::Regex;
use serde_json::{Map, Value, json};

use super::{Respuesta, arrancar, responder};

/// `APPS_EXTERNAS_NO_INSTALABLES`.
const APPS_EXTERNAS: [&str; 4] = ["lmstudio", "lm-studio", "lms", "bionic"];
/// Los motores con comprobaciones propias del registro (`_ollama_cli_registro` y compañía).
const CON_COMPROBACION_PROPIA: [&str; 3] = ["ollama", "omlx", "rapid-mlx"];
/// Los verbos que no son una propuesta.
const VERBOS: [&str; 4] = ["confirmar", "estado", "cancelar", "deshacer"];
const LM_STUDIO: &str = "LM Studio es una aplicación de escritorio externa: Brida la detecta y la mide, pero no la instala";
const OLLAMA: &str = "solo se permite el CLI/daemon oficial de Ollama, sin su app";

/// Responde la propuesta o declina (`None`) antes de imprimir nada.
pub(super) fn ejecutar(argumentos: &[String]) -> Option<ExitCode> {
    let rutas = arrancar(argumentos)?;
    let resto: Vec<&str> = argumentos.get(1..)?.iter().map(String::as_str).collect();
    let (ident, version) = match resto.as_slice() {
        [ident, "--json"] => (*ident, None),
        [ident, version, "--json"] => (*ident, Some(*version)),
        _ => return None,
    };
    if VERBOS.contains(&ident) {
        return None;
    }
    let respuesta = match motores::registro(&rutas) {
        Ok(registro) => propuesta(ident, version, &registro),
        // `open`/`json.load` del registro lanzan en el original: su error lo da él.
        Err(_) => Err(Fallo::Original),
    };
    responder(&rutas, respuesta)
}

fn id_seguro() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| {
        Regex::new(r"\A[A-Za-z0-9][A-Za-z0-9._-]{0,63}\z")
            .unwrap_or_else(|e| unreachable!("patrón fijo válido: {e}"))
    })
}

fn nombre_seguro() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| {
        Regex::new(r"\A[A-Za-z0-9][A-Za-z0-9._+-]{0,127}\z")
            .unwrap_or_else(|e| unreachable!("patrón fijo válido: {e}"))
    })
}

/// El motor cuyo actualizador no lo instala, solo lo pone al día (`instalar_motor.SOLO_AL_DIA`).
const SOLO_AL_DIA: &str = "strata";

/// `propuesta(ident, version)` hasta tomar la fase del motor.
fn propuesta(ident: &str, version: Option<&str>, registro: &Map<String, Value>) -> Respuesta {
    let rechazo = |codigo: &str, mensaje: Value| Ok(salida(ident, codigo, &mensaje));
    if !id_seguro().is_match(ident) {
        return rechazo("entrada", json!("identificador de motor no permitido"));
    }
    // El patrón solo deja pasar ASCII: `lower()` es el de siempre.
    let ident_min = ident.to_ascii_lowercase();
    if APPS_EXTERNAS.iter().any(|p| ident_min.contains(p)) {
        return rechazo("entrada", json!(LM_STUDIO));
    }
    if ident != "ollama" && ident_min.contains("ollama") {
        return rechazo("entrada", json!(OLLAMA));
    }
    // `reg.get(ident) or {}`: lo que no es un objeto y es verdadero lanza en `.get`.
    let entrada = match registro.get(ident) {
        Some(Value::Object(entrada)) => entrada.clone(),
        otro if json_py::verdadero(otro) => return Err(Fallo::Original),
        _ => Map::new(),
    };
    // Un motor bloqueado que mantiene su propio actualizador puede ofrecer la versión que ya descargó.
    if entrada.get("gestion").and_then(Value::as_str) == Some("actualizador")
        && json_py::verdadero(entrada.get("bloqueo"))
    {
        return Err(Fallo::Original);
    }
    // El que instala o pone al día su propio actualizador lo propone el original.
    if CON_MANTENEDOR.contains(&ident) || ident == SOLO_AL_DIA {
        return Err(Fallo::Original);
    }
    if entrada.is_empty() || entrada.get("gestion").and_then(Value::as_str) != Some("registro") {
        return rechazo("entrada", json!("motor no instalable desde el registro"));
    }
    if CON_COMPROBACION_PROPIA.contains(&ident) {
        return Err(Fallo::Original);
    }
    // `str(entrada.get("nombre") or "").lower()`: un nombre que no es texto, o con mayúsculas que no son
    // ASCII, lo convierte el original.
    let nombre_min = match entrada.get("nombre") {
        Some(Value::String(nombre)) if nombre.is_ascii() => nombre.to_ascii_lowercase(),
        otro if json_py::verdadero(otro) => return Err(Fallo::Original),
        _ => String::new(),
    };
    if APPS_EXTERNAS.iter().any(|p| nombre_min.contains(p)) {
        return rechazo("entrada", json!(LM_STUDIO));
    }
    if ident != "ollama" && nombre_min.contains("ollama") {
        return rechazo("entrada", json!(OLLAMA));
    }
    if version.is_some_and(|v| !nombre_seguro().is_match(v) || v.contains("..")) {
        return rechazo("version", json!("versión no válida"));
    }
    Err(Fallo::Original)
}

/// `_salida(motor, "error", (codigo, mensaje))`.
fn salida(motor: &str, codigo: &str, mensaje: &Value) -> Map<String, Value> {
    let campos = [
        ("version_contrato", json!(1)),
        ("job_id", Value::Null),
        ("motor", json!(motor)),
        ("estado", json!("error")),
        ("version", Value::Null),
        ("origen_oficial", Value::Null),
        ("sha256_esperado", Value::Null),
        ("sha256_verificado", json!(false)),
        ("paso", Value::Null),
        ("cancelable", json!(false)),
        ("rollback", json!({"disponible": false, "estado": null})),
        (
            "red",
            json!({"usa": true, "proveedores": ["github"], "peticiones_estimadas": 2, "coste_conocido": null}),
        ),
        (
            "confirmacion",
            json!({"requerida": true, "huella": null, "confirmado": false}),
        ),
        ("destino", json!({"ruta": null, "staging_nvme": false})),
        (
            "compilacion",
            json!({"max_jobs": 2, "makeflags": "-j2", "cmake_build_parallel_level": "2"}),
        ),
        (
            "prueba",
            json!({"turno_separado": true, "estado": null, "detalle": null}),
        ),
        ("progreso", json!({"fases": [], "pasos": []})),
        ("requiere_confirmacion", json!(true)),
        ("notas", Value::Null),
        ("error", json!({"codigo": codigo, "mensaje": mensaje})),
    ];
    campos.into_iter().map(|(k, v)| (k.to_owned(), v)).collect()
}

#[cfg(test)]
mod pruebas {
    use super::*;

    fn veredicto(ident: &str, version: Option<&str>, registro: &Value) -> String {
        let registro = registro.as_object().cloned().unwrap_or_default();
        match propuesta(ident, version, &registro) {
            Ok(m) => format!("{}: {}", m["error"]["codigo"], m["error"]["mensaje"]),
            Err(Fallo::Original) => "original".to_owned(),
            Err(_) => "otro".to_owned(),
        }
    }

    #[test]
    fn la_propuesta_valida_deriva() {
        let registro = json!({
            "m": {"gestion": "registro", "nombre": "M", "origen": {"tipo": "github-tag"}},
            "r": {"gestion": "registro", "origen": {"tipo": "github-release"}},
            "b": {"gestion": "registro", "bloqueo": {"motivo": "CVE"}},
            "a": {"gestion": "actualizador", "bloqueo": {"motivo": "pánico"}},
            "v": {"gestion": "registro", "bloqueo": {}},
            "ollama": {"gestion": "registro"},
            "lmx": {"gestion": "registro", "nombre": "Mi LMStudio"},
            "lme": {"gestion": "registro", "nombre": "LM Studio", "origen": {"tipo": "github-tag"}},
            "o2": {"gestion": "registro", "nombre": "Mi Ollama"},
            "c": {"gestion": "otra"},
            "strata": {"gestion": "actualizador"},
            "splash": {"gestion": "actualizador"},
        });
        assert_eq!(veredicto("strata", None, &registro), "original");
        assert_eq!(veredicto("splash", None, &registro), "original");
        assert_eq!(veredicto("m", None, &registro), "original");
        assert_eq!(veredicto("m", Some("v1.2.3"), &registro), "original");
        assert_eq!(veredicto("v", None, &registro), "original");
        assert_eq!(veredicto("ollama", None, &registro), "original");
        // Ollama, oMLX y Rapid-MLX miran su entrada antes que la versión: aunque el origen no sea una etiqueta.
        assert_eq!(veredicto("ollama", Some("v1"), &registro), "original");
        assert_eq!(
            veredicto("b", None, &registro),
            "original",
            "el original propone lo bloqueado con su veto para que decida la persona"
        );
        assert_eq!(veredicto("a", None, &registro), "original");
        assert_eq!(veredicto("r", Some("v1"), &registro), "original");
        assert_eq!(
            veredicto("m", Some("a..b"), &registro),
            r#""version": "versión no válida""#
        );
        assert_eq!(
            veredicto("m", Some("-v"), &registro),
            r#""version": "versión no válida""#
        );
        assert_eq!(
            veredicto("c", None, &registro),
            r#""entrada": "motor no instalable desde el registro""#
        );
        assert_eq!(
            veredicto("nada", None, &registro),
            r#""entrada": "motor no instalable desde el registro""#
        );
        assert!(veredicto("lmx", None, &registro).contains("LM Studio"));
        // «lm studio», con espacio, no contiene ningún patrón: el original tampoco lo rechaza.
        assert_eq!(veredicto("lme", None, &registro), "original");
        assert!(veredicto("o2", None, &registro).contains("Ollama"));
        assert!(veredicto("mi-lms", None, &registro).contains("LM Studio"));
        assert!(veredicto("Ollama2", None, &registro).contains("Ollama"));
        assert_eq!(
            veredicto("-x", None, &registro),
            r#""entrada": "identificador de motor no permitido""#
        );
        assert_eq!(
            veredicto(&"a".repeat(65), None, &registro),
            r#""entrada": "identificador de motor no permitido""#
        );
        assert_eq!(
            veredicto(&"a".repeat(64), None, &registro),
            r#""entrada": "motor no instalable desde el registro""#
        );
    }
}
