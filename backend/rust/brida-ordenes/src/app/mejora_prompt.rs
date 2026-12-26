//! `modelos-control mejora-prompt --json-stdin` (`mejora_prompt.operar`): mejora o traduce un prompt
//! con un modelo local, consulta o prepara ese modelo y describe fichas de modelos.
//!
//! Se responden aquí la lectura medida de la entrada (64 KiB, o la ficha completa de
//! `describir_modelo`) y los rechazos de `validar`, y `traducir_ingles` de un texto que la app ya da
//! por inglés, que vuelve sin cambios. Cualquier otra operación válida consulta la caché, elige y
//! carga el modelo, genera o descarga: eso lo resuelve el original.

use std::process::ExitCode;

use brida_nucleo::estado::Fallo;
use brida_nucleo::json_py;
use serde_json::{Map, Value};

use super::grafo::espacio_py;
use super::{arrancar, error, responder};

type Campos = Map<String, Value>;

/// `MAX_ENTRADA` y `MAX_ENTRADA_DESCRIBIR`.
const MAX_ENTRADA: usize = 64 * 1024;
const MAX_ENTRADA_DESCRIBIR: usize = 2 * 1024 * 1024 + 64 * 1024;
/// La operación que admite la ficha completa.
const DESCRIBIR: &str = "describir_modelo";
/// `MAX_TEXTO`, `MAX_PROTEGIDOS`, `MIN_PROTEGIDO` y `MAX_PROTEGIDO`.
const MAX_TEXTO: usize = 4000;
const MAX_PROTEGIDOS: usize = 50;
const MIN_PROTEGIDO: usize = 2;
const MAX_PROTEGIDO: usize = 120;
/// `OPERACIONES`, `MODALIDADES` e `_IDIOMAS_ADMITIDOS`.
const OPERACIONES: [&str; 5] = [
    "mejorar",
    "traducir_ingles",
    "modelo_estado",
    "preparar_modelo",
    DESCRIBIR,
];
const MODALIDADES: [&str; 3] = ["imagen", "video", "musica"];
const IDIOMAS: [&str; 6] = ["en", "es", "fr", "de", "it", "pt"];

/// Responde `mejora-prompt` o declina (`None`) antes de imprimir nada.
pub(super) fn ejecutar(argumentos: &[String]) -> Option<ExitCode> {
    let rutas = arrancar(argumentos)?;
    // Otra forma lanza `ValueError` en el despachador, que responde su error interno.
    let respuesta = if argumentos.get(1..)? == ["--json-stdin"] {
        operar()
    } else {
        Err(Fallo::excepcion())
    };
    responder(&rutas, respuesta)
}

/// El error de tamaño del despachador, con el tope que cita.
fn demasiado_grande(tope: usize) -> Campos {
    error(
        "entrada",
        &format!("entrada demasiado grande (máximo {tope} bytes)"),
        None,
    )
}

/// `_leer_entrada_mejora_prompt` y `operar` hasta la operación válida.
fn operar() -> Result<Campos, Fallo> {
    // Un carácter ocupa como mucho 4 bytes: así se ven siempre `MAX_ENTRADA_DESCRIBIR + 1`.
    let tope = (MAX_ENTRADA_DESCRIBIR + 1) * 4;
    let bytes = crate::entrada::leer(tope);
    let texto = match std::str::from_utf8(bytes) {
        Ok(texto) => texto,
        // Cortado a mitad de un carácter en el tope: vale lo leído hasta ahí.
        Err(e) if e.error_len().is_none() && bytes.len() >= tope => bytes
            .get(..e.valid_up_to())
            .and_then(|b| std::str::from_utf8(b).ok())
            .ok_or(Fallo::Original)?,
        // Un stdin que no es UTF-8 lo decodifica el original a su manera.
        Err(_) => return Err(Fallo::Original),
    };
    let leido = lectura_medida(texto);
    let leidos = leido.chars().count();
    if leidos > MAX_ENTRADA_DESCRIBIR {
        return Ok(demasiado_grande(MAX_ENTRADA_DESCRIBIR));
    }
    let datos = match json_py::cargar(leido)? {
        Some(Value::Object(datos)) => datos,
        _ if leidos > MAX_ENTRADA => return Ok(demasiado_grande(MAX_ENTRADA)),
        _ => return Ok(error("entrada", "la entrada no es un JSON válido", None)),
    };
    if leidos > MAX_ENTRADA && datos.get("operacion").and_then(Value::as_str) != Some(DESCRIBIR) {
        return Ok(demasiado_grande(MAX_ENTRADA));
    }
    match rechazo(&datos) {
        Some(mensaje) => {
            let operacion = datos
                .get("operacion")
                .and_then(Value::as_str)
                .filter(|op| OPERACIONES.contains(op))
                .unwrap_or("desconocida");
            Ok(resultado_error(operacion, &mensaje))
        }
        None => sin_cambios(&datos).ok_or(Fallo::Original),
    }
}

/// `detectar_idioma` con la pista `"en"` en `traducir_ingles`: el texto ya está en inglés y vuelve
/// tal cual, sin caché ni modelo. Lo demás (caché, elegir, cargar o descargar el modelo y generar)
/// es del original.
fn sin_cambios(entrada: &Campos) -> Option<Campos> {
    if entrada.get("operacion").and_then(Value::as_str) != Some("traducir_ingles")
        || entrada.get("idioma").and_then(Value::as_str) != Some("en")
    {
        return None;
    }
    let texto = entrada.get("texto")?.clone();
    let idioma: Campos = [
        ("codigo".to_owned(), Value::from("en")),
        ("confianza".to_owned(), Value::from(1.0)),
    ]
    .into_iter()
    .collect();
    let mut resultado = resultado_base("traducir_ingles", "sin_cambios");
    let modalidad = entrada.get("modalidad").cloned().unwrap_or(Value::Null);
    resultado.insert("modalidad".to_owned(), modalidad);
    resultado.insert("idioma_detectado".to_owned(), Value::Object(idioma));
    resultado.insert("texto_original".to_owned(), texto.clone());
    resultado.insert("texto_resultado".to_owned(), texto);
    Some(resultado)
}

/// Lo que lee `_EntradaMedida.read(MAX_ENTRADA_DESCRIBIR + 1)`: tramos de `MAX_ENTRADA + 1`
/// caracteres, y en cuanto pasa de `MAX_ENTRADA` y el prefijo deja ver una `"operacion"` que no es
/// `describir_modelo`, deja de leer.
fn lectura_medida(texto: &str) -> &str {
    let n = MAX_ENTRADA_DESCRIBIR + 1;
    let largo = texto.chars().count();
    let mut total = 0;
    while total < n {
        let siguiente = (total + (n - total).min(MAX_ENTRADA + 1)).min(largo);
        if siguiente == total {
            break;
        }
        total = siguiente;
        if total > MAX_ENTRADA && operacion_rechazada(prefijo(texto, total)) {
            break;
        }
    }
    prefijo(texto, total)
}

/// Los `n` primeros caracteres de `texto`.
fn prefijo(texto: &str, n: usize) -> &str {
    let fin = texto.char_indices().nth(n).map_or(texto.len(), |(i, _)| i);
    texto.get(..fin).unwrap_or(texto)
}

/// `_RE_OPERACION.search(texto)` (`(?<!\\)"operacion"\s*:\s*"([A-Za-z_]+)"`) encuentra una
/// operación que no es `describir_modelo`.
fn operacion_rechazada(texto: &str) -> bool {
    const CLAVE: &str = "\"operacion\"";
    let mut desde = 0;
    while let Some(posicion) = texto.get(desde..).and_then(|t| t.find(CLAVE)) {
        let inicio = desde + posicion;
        desde = inicio + 1;
        if texto
            .get(..inicio)
            .is_some_and(|antes| antes.ends_with('\\'))
        {
            continue;
        }
        let resto = texto.get(inicio + CLAVE.len()..).unwrap_or_default();
        let Some(resto) = resto.trim_start_matches(espacio_py).strip_prefix(':') else {
            continue;
        };
        let Some(resto) = resto.trim_start_matches(espacio_py).strip_prefix('"') else {
            continue;
        };
        let largo = resto
            .find(|c: char| !(c.is_ascii_alphabetic() || c == '_'))
            .unwrap_or(resto.len());
        let (nombre, cola) = resto.split_at(largo);
        if !nombre.is_empty() && cola.starts_with('"') {
            return nombre != DESCRIBIR;
        }
    }
    false
}

/// `_error(operacion, "entrada", mensaje)`: el resultado vacío con el error.
fn resultado_error(operacion: &str, mensaje: &str) -> Campos {
    let error: Campos = [("codigo", "entrada"), ("mensaje", mensaje)]
        .into_iter()
        .map(|(k, v)| (k.to_owned(), Value::from(v)))
        .collect();
    let mut resultado = resultado_base(operacion, "error");
    resultado.insert("error".to_owned(), Value::Object(error));
    resultado
}

/// `_resultado(operacion, estado)`: los campos del contrato, vacíos y en su orden.
fn resultado_base(operacion: &str, estado: &str) -> Campos {
    let cache: Campos = std::iter::once(("acierto".to_owned(), Value::Bool(false))).collect();
    [
        ("version_contrato", Value::from(1)),
        ("operacion", Value::from(operacion)),
        ("estado", Value::from(estado)),
        ("modalidad", Value::Null),
        ("idioma_detectado", Value::Null),
        ("texto_original", Value::Null),
        ("texto_resultado", Value::Null),
        ("modelo", Value::Null),
        ("protegidos_conservados", Value::from(0)),
        ("cache", Value::Object(cache)),
        ("accion_sugerida", Value::Null),
        ("plan_descarga", Value::Null),
        ("error", Value::Null),
    ]
    .into_iter()
    .map(|(k, v)| (k.to_owned(), v))
    .collect()
}

/// `validar(entrada)`: el mensaje de `ErrorEntrada`, o `None` si la entrada cumple el contrato.
fn rechazo(entrada: &Campos) -> Option<String> {
    let mal = |m: &str| Some(m.to_owned());
    if let Some(version) = entrada.get("version_contrato")
        && (version.is_boolean() || !json_py::igual_a_uno(Some(version)))
    {
        return mal("versión de contrato no admitida");
    }
    let Some(operacion) = entrada
        .get("operacion")
        .and_then(Value::as_str)
        .filter(|op| OPERACIONES.contains(op))
    else {
        return mal("operación no admitida");
    };
    if matches!(operacion, "mejorar" | "traducir_ingles")
        && let Some(mensaje) = rechazo_de_texto(entrada)
    {
        return Some(mensaje);
    }
    let modalidad = entrada.get("modalidad").filter(|m| !m.is_null());
    let modalidad_valida = modalidad
        .and_then(Value::as_str)
        .is_some_and(|m| MODALIDADES.contains(&m));
    if operacion == "mejorar" && !modalidad_valida {
        return mal("«mejorar» necesita una modalidad: imagen, video o musica");
    }
    if modalidad.is_some() && !modalidad_valida {
        return mal("modalidad no admitida");
    }
    let protegidos = entrada.get("protegidos");
    if json_py::verdadero(protegidos) {
        let Some(lista) = protegidos
            .and_then(Value::as_array)
            .filter(|l| l.len() <= MAX_PROTEGIDOS)
        else {
            return Some(format!(
                "«protegidos» debe ser una lista de hasta {MAX_PROTEGIDOS} términos"
            ));
        };
        let valido = |t: &Value| {
            t.as_str()
                .is_some_and(|t| (MIN_PROTEGIDO..=MAX_PROTEGIDO).contains(&t.chars().count()))
        };
        if !lista.iter().all(valido) {
            return Some(format!(
                "cada término protegido tiene de {MIN_PROTEGIDO} a {MAX_PROTEGIDO} caracteres"
            ));
        }
    }
    let variante = entrada.get("variante").map_or(Some(0), Value::as_i64);
    if !variante.is_some_and(|v| (0..=9).contains(&v)) {
        return mal("la variante debe ser un entero de 0 a 9");
    }
    None
}

/// El texto y el idioma de `mejorar` y `traducir_ingles`.
fn rechazo_de_texto(entrada: &Campos) -> Option<String> {
    let texto = entrada.get("texto").and_then(Value::as_str);
    let Some(texto) = texto.filter(|t| !t.trim_matches(espacio_py).is_empty()) else {
        return Some("falta el texto".to_owned());
    };
    if texto.chars().count() > MAX_TEXTO {
        return Some(format!("el texto supera los {MAX_TEXTO} caracteres"));
    }
    if texto.contains(['⟦', '⟧']) {
        return Some("el texto no puede contener «⟦» ni «⟧»".to_owned());
    }
    let idioma = entrada.get("idioma").filter(|i| !i.is_null());
    if idioma.is_some_and(|i| !i.as_str().is_some_and(|i| IDIOMAS.contains(&i))) {
        return Some("«idioma» solo admite un código reconocido".to_owned());
    }
    None
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn la_operacion_se_busca_como_la_expresion_del_original() {
        assert!(!operacion_rechazada(r#"{"t": "x\"operacion": "mejorar"}"#));
        assert!(operacion_rechazada(r#"{"operacion" : "mejorar"}"#));
        assert!(operacion_rechazada(
            "{\"operacion\"\u{2003}:\n\"traducir_ingles\""
        ));
        assert!(!operacion_rechazada(
            r#"{"operacion": "describir_modelo", "x": {"operacion": "mejorar"}}"#
        ));
        assert!(!operacion_rechazada(
            r#"{"texto": "\"operacion\": \"mejorar\""}"#
        ));
        assert!(!operacion_rechazada(r#"{"operacion": "mejorar-2"}"#));
        assert!(!operacion_rechazada(r#"{"operacion": 5, "y": 1}"#));
        // La primera que casa manda, aunque otra anterior no llegue a casar.
        assert!(operacion_rechazada(
            r#"{"operacion": 5, "x": {"operacion": "ab"}}"#
        ));
    }

    #[test]
    fn la_lectura_para_en_el_tramo_que_deja_ver_la_operacion() {
        let relleno = "x".repeat(MAX_ENTRADA);
        let corto = format!(r#"{{"operacion": "mejorar", "t": "{relleno}"}}"#);
        assert_eq!(lectura_medida(&corto).chars().count(), MAX_ENTRADA + 1);
        let describir = format!(r#"{{"operacion": "describir_modelo", "t": "{relleno}"}}"#);
        assert_eq!(lectura_medida(&describir), describir);
        let tardio = format!(r#"{{"t": "{relleno}{relleno}", "operacion": "mejorar"}}"#);
        assert_eq!(lectura_medida(&tardio), tardio);
        let enorme = "y".repeat(MAX_ENTRADA_DESCRIBIR + 5);
        assert_eq!(
            lectura_medida(&enorme).chars().count(),
            MAX_ENTRADA_DESCRIBIR + 1
        );
        assert_eq!(lectura_medida("ñ{}"), "ñ{}");
    }

    #[test]
    fn solo_traducir_un_texto_ya_en_ingles_vuelve_sin_cambios() {
        let de = |v: serde_json::Value| sin_cambios(v.as_object().expect("objeto"));
        let ingles = serde_json::json!({"operacion": "traducir_ingles", "texto": "a cat",
            "idioma": "en", "modalidad": "video"});
        let hecho = de(ingles.clone()).expect("sin cambios");
        assert_eq!(hecho.get("estado"), Some(&serde_json::json!("sin_cambios")));
        assert_eq!(hecho.get("modalidad"), Some(&serde_json::json!("video")));
        assert_eq!(
            hecho.get("texto_resultado"),
            Some(&serde_json::json!("a cat"))
        );
        let claves: Vec<&str> = hecho.keys().map(String::as_str).collect();
        assert_eq!(
            claves.get(..3),
            Some(&["version_contrato", "operacion", "estado"][..])
        );
        assert_eq!(claves.last(), Some(&"error"));
        let con = |k: &str, v: serde_json::Value| {
            let mut b = ingles.clone();
            b.as_object_mut().expect("objeto").insert(k.to_owned(), v);
            de(b)
        };
        assert!(con("idioma", serde_json::json!("es")).is_none());
        assert!(con("idioma", serde_json::Value::Null).is_none());
        assert!(con("operacion", serde_json::json!("mejorar")).is_none());
    }

    #[test]
    fn la_validacion_sigue_el_orden_del_original() {
        let rechazo_de = |v: serde_json::Value| rechazo(v.as_object().expect("objeto"));
        let base =
            serde_json::json!({"operacion": "mejorar", "texto": "un gato", "modalidad": "imagen"});
        assert_eq!(rechazo_de(base.clone()), None);
        assert_eq!(
            rechazo_de(serde_json::json!({"operacion": "modelo_estado", "version_contrato": 1.0})),
            None
        );
        let con = |k: &str, v: serde_json::Value| {
            let mut b = base.clone();
            b.as_object_mut().expect("objeto").insert(k.to_owned(), v);
            rechazo_de(b)
        };
        assert_eq!(
            con("version_contrato", serde_json::json!(true)).as_deref(),
            Some("versión de contrato no admitida")
        );
        assert_eq!(
            con("texto", serde_json::json!(" \u{3000}")).as_deref(),
            Some("falta el texto")
        );
        assert_eq!(
            con("idioma", serde_json::json!("EN")).as_deref(),
            Some("«idioma» solo admite un código reconocido")
        );
        assert_eq!(con("protegidos", serde_json::json!(0)), None);
        assert!(con("protegidos", serde_json::json!(["a"])).is_some());
        assert!(con("protegidos", serde_json::json!("ab")).is_some());
        assert_eq!(con("variante", serde_json::json!(9)), None);
        assert_eq!(con("idioma", serde_json::json!(null)), None);
        assert_eq!(con("texto", serde_json::json!("x".repeat(MAX_TEXTO))), None);
        assert!(
            con("variante", serde_json::json!(9.0)).is_some()
                && con("variante", serde_json::json!(null)).is_some()
        );
    }
}
