//! `megakernel-actualizar`: Rust atiende `--estado` y la pasada bloqueada por síntomas, que no
//! consulta la red ni prueba nada. La pasada ordinaria (GitHub, instalación del commit fijado y
//! humo), `--volver` y `--desbloquear` siguen en Python.

use std::path::Path;
use std::process::ExitCode;

use brida_nucleo::RutasBrida;
use brida_nucleo::json_py;
use brida_nucleo::motores::barra;
use serde_json::{Map, Value};

use super::{Candado, Salida, campos, cargar_json, enlace, o_raya, primeros, raiz_home, texto_py};

const NOMBRE: &str = "megakernel-actualizar";
const AYUDA: &str = include_str!("../../ayudas/megakernel-actualizar.txt");
const OPCIONES: &[&str] = &["--estado", "--volver", "--desbloquear", "--manual"];
const FIJADO_CORTO: &str = "95e315c";

/// Punto de entrada (`TABLA_DERIVABLE`).
pub(crate) fn ejecutar(argumentos: &[String]) -> Option<ExitCode> {
    let pide = |opcion: &str| argumentos.iter().any(|a| a == opcion);
    let estado = pide("--estado");
    if !estado && (pide("--volver") || pide("--desbloquear")) {
        return super::declinar(NOMBRE, argumentos, AYUDA, OPCIONES);
    }
    super::ejecutar(NOMBRE, argumentos, AYUDA, OPCIONES, Candado::Con, |rutas| {
        let raiz = raiz_home(rutas, "megakernel-zoo");
        std::fs::create_dir_all(&raiz).ok()?;
        if estado {
            informe(&raiz)
        } else {
            pasada(rutas, &raiz)
        }
    })
}

/// `--estado`: los enlaces, el commit fijado y el bloqueo por síntomas si lo hay.
fn informe(raiz: &Path) -> Option<Salida> {
    let sintomas = raiz.join(".sintomas.json");
    let actual = enlace(&raiz.join("actual"));
    let anterior = enlace(&raiz.join("anterior"));
    let bloqueo = if sintomas.exists() {
        cargar_json(&sintomas)?
    } else {
        Value::Null
    };
    // `if bloqueo`: un JSON vacío o falso no añade nada; uno verdadero ha de ser un objeto.
    let sufijo = if json_py::verdadero(Some(&bloqueo)) {
        let datos = bloqueo.as_object()?;
        format!(
            " BLOQUEADO ({}: {})",
            texto_py(datos.get("fecha"))?,
            texto_py(datos.get("origen"))?
        )
    } else {
        String::new()
    };
    let mut salida = Salida::default();
    salida.linea(&format!(
        "megakernel actual={} anterior={} fijado={FIJADO_CORTO}{sufijo}",
        o_raya(actual.as_deref()),
        o_raya(anterior.as_deref())
    ));
    Some(salida)
}

/// La pasada: nativa solo si está bloqueada por síntomas.
fn pasada(rutas: &RutasBrida, raiz: &Path) -> Option<Salida> {
    let sintomas = raiz.join(".sintomas.json");
    let mut salida = Salida::default();
    if !sintomas.exists() {
        // La pasada ordinaria consulta GitHub y puede instalar: la hace el original.
        return None;
    }
    let datos: Map<String, Value> = cargar_json(&sintomas)?.as_object()?.clone();
    let fecha = texto_py(datos.get("fecha"))?;
    let origen = texto_py(datos.get("origen"))?;
    let linea = match datos.get("linea") {
        None => String::new(),
        Some(Value::String(texto)) => primeros(texto, 200),
        // `linea[:200]` de otra forma: el original la recorta o falla; que lo haga él.
        Some(_) => return None,
    };
    barra::anotar(
        rutas,
        "megakernel",
        campos([(
            "resultado",
            Value::from(format!("bloqueado por síntomas del {fecha} ({origen})")),
        )]),
    )
    .ok()?;
    salida.linea(&format!(
        "megakernel bloqueado por síntomas del {fecha}: {linea}"
    ));
    Some(salida)
}
