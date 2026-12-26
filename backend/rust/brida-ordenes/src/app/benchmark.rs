//! `modelos-control benchmark-multimedia …`, `benchmark-historial --json …` y `modelo-probar
//! --json-stdin`: los rechazos de la entrada, antes de que el original toque el registro de
//! trabajos, los recursos o los motores.
//!
//! Rust responde los errores de forma de los filtros de `benchmark-multimedia --json`, los de
//! `preparar` (medida estándar) y `preparar_ab` (prueba A/B de MFLUX), las excepciones de los
//! argumentos de `benchmark-historial` y los rechazos de `probar_modelo.validar` hasta el motor.
//! Deriva todo lo que sigue: leer medidas y trabajos (registro), la versión instalada de un
//! motor, `generar.recursos()`, el sondeo de qlip-mlx, si el motor de la prueba está instalado,
//! `benchmark-multimedia ab --json <id>` y `benchmark-ejecutar` (`mantenimiento_app`).

use std::process::ExitCode;

use brida_nucleo::estado::Fallo;
use brida_nucleo::json_py::{igual_a_uno, str_py, verdadero};
use brida_nucleo::motores::catalogo;
use serde_json::{Map, Value, json};

use super::grafo::espacio_py;
use super::servidor_motor::{Entero, int_py};
use super::{MAX_ENTRADA_B7, Respuesta, arrancar, entrada_objeto, responder};
use crate::modelos_sincronizar::ahora_local;

/// `benchmark_multimedia.MODALIDADES`.
const MODALIDADES: [&str; 7] = [
    "imagen",
    "video",
    "musica",
    "audio_voz",
    "3d",
    "embeddings",
    "decision",
];
/// Las claves de `benchmark_multimedia.ESTANDAR`: las modalidades con medida estándar.
const ESTANDAR: [&str; 4] = ["imagen", "audio_voz", "musica", "video"];
/// `benchmark_multimedia.CAMPOS_MEDIDA`.
const CAMPOS_MEDIDA: [&str; 10] = [
    "version_contrato",
    "modalidad",
    "modelo",
    "repeticiones",
    "motor",
    "motor_version",
    "pasos",
    "resolucion",
    "concurrencia",
    "confirmacion",
];
/// `probar_modelo.CAMPOS`.
const CAMPOS_PRUEBA: [&str; 7] = [
    "version_contrato",
    "tipo",
    "accion",
    "modelo",
    "motor_id",
    "prueba_id",
    "opciones",
];
/// `probar_modelo.PRUEBAS`: id, tipo y motores, en el orden del original.
const PRUEBAS: [(&str, &str, &[&str]); 5] = [
    ("embedding-pares-v1", "embeddings", &["egemma"]),
    ("embedding-multimodal-v1", "embeddings", &["mlx-vlm-embed"]),
    ("embeddings-recall-v1", "embeddings", &["egemma"]),
    (
        "embeddings-recall-mistral-v1",
        "embeddings",
        &["mlx-vlm-embed"],
    ),
    ("decision-ruta-v1", "decision", &["laya-mlx"]),
];

/// Por qué se corta la validación: todas las entradas válidas siguen en el original.
#[derive(Debug, PartialEq, Eq)]
enum Corte {
    /// El original responde con este error (`codigo`, `mensaje`).
    Error(&'static str, String),
    /// Solo el original sabe seguir.
    Deriva,
    /// El original lanza una excepción («error interno»).
    Excepcion,
}

/// De qué sobre se trata: la medida estándar (`preparar`) o la prueba A/B (`preparar_ab`).
#[derive(Clone, Copy)]
enum Medida {
    Estandar,
    Ab,
}

/// Responde la orden o declina (`None`) antes de imprimir nada.
pub(super) fn ejecutar(argumentos: &[String]) -> Option<ExitCode> {
    let rutas = arrancar(argumentos)?;
    let forma: Vec<&str> = argumentos.iter().map(String::as_str).collect();
    let respuesta = match forma.as_slice() {
        ["benchmark-multimedia", "--json", filtros @ ..] => {
            responder_corte(filtros_multimedia(filtros), error_filtros)
        }
        ["benchmark-multimedia", "ejecutar", "--json-stdin"] => con_entrada(|datos| {
            responder_corte(preparar(datos), |e| sobre_medida(Medida::Estandar, e))
        }),
        ["benchmark-multimedia", "ab", "--json-stdin"] => con_entrada(|datos| {
            responder_corte(preparar_ab(datos), |e| sobre_medida(Medida::Ab, e))
        }),
        ["benchmark-historial", "--json", resto @ ..] => responder_corte(historial(resto), |_| {
            unreachable!("benchmark-historial solo lanza o deriva")
        }),
        ["modelo-probar", "--json-stdin"] => con_entrada(|datos| {
            let corte = match validar_prueba(datos) {
                Ok((ident, motores)) => match catalogo::registro(&rutas) {
                    Ok(reg) => motor_de_prueba(&reg, &ident, motores),
                    Err(_) => Corte::Deriva,
                },
                Err(corte) => corte,
            };
            responder_corte(corte, sobre_prueba)
        }),
        _ => return None,
    };
    responder(&rutas, respuesta)
}

/// Lee el objeto de la entrada (con el tope y los rechazos comunes) y lo pasa a `seguir`.
fn con_entrada(seguir: impl FnOnce(&Map<String, Value>) -> Respuesta) -> Respuesta {
    match entrada_objeto(MAX_ENTRADA_B7) {
        Ok(datos) => seguir(&datos),
        Err(respuesta) => respuesta,
    }
}

/// El corte como respuesta: el error en su sobre, la excepción o la derivación.
fn responder_corte(corte: Corte, sobre: impl FnOnce(Value) -> Map<String, Value>) -> Respuesta {
    match corte {
        Corte::Error(codigo, mensaje) => Ok(sobre(json!({"codigo": codigo, "mensaje": mensaje}))),
        Corte::Deriva => Err(Fallo::Original),
        Corte::Excepcion => Err(Fallo::excepcion()),
    }
}

fn error(codigo: &'static str, mensaje: &str) -> Corte {
    Corte::Error(codigo, mensaje.to_owned())
}

/// `_error(mensaje)` de `benchmark-multimedia --json`: con la hora local de la respuesta.
fn error_filtros(error: Value) -> Map<String, Value> {
    let mut m = Map::new();
    m.insert("version_contrato".to_owned(), json!(1));
    m.insert("capturado".to_owned(), Value::from(ahora_local()));
    m.insert("medidas".to_owned(), json!([]));
    m.insert("series".to_owned(), json!([]));
    m.insert("error".to_owned(), error);
    m
}

/// `{**sal, "error": …}` de `preparar` y `preparar_ab` (este con `lados`).
fn sobre_medida(medida: Medida, error: Value) -> Map<String, Value> {
    let mut m = Map::new();
    m.insert("version_contrato".to_owned(), json!(1));
    m.insert("estado".to_owned(), json!("error"));
    m.insert("peticion".to_owned(), Value::Null);
    m.insert("repeticiones".to_owned(), Value::Null);
    if matches!(medida, Medida::Ab) {
        m.insert("lados".to_owned(), Value::Null);
    }
    m.insert("efectos".to_owned(), json!([]));
    m.insert("confirmacion".to_owned(), Value::Null);
    m.insert("error".to_owned(), error);
    m
}

/// `probar_modelo._salida("error", error=…)`.
fn sobre_prueba(error: Value) -> Map<String, Value> {
    let Value::Object(mut m) = json!({
        "version_contrato": 1, "job_id": null, "tipo": "probar_modelo", "estado": "error", "paso": null,
        "cancelable": false, "progreso": {"hechos": null, "total": null, "unidad": "casos"},
        "vista_previa": null, "salidas": [], "aplazado": null, "prueba": null, "resultado": null,
        "red": {"usa": false, "proveedores": [], "peticiones_estimadas": 0,
                "coste_conocido": "local: sin red ni coste de API"},
        "lee_llavero": false, "error": null,
    }) else {
        unreachable!("el literal es un objeto")
    };
    m.insert("error".to_owned(), error);
    m
}

/// `desde_argv(argv)` hasta `leer(...)`: los pares de filtros, la modalidad y el límite.
fn filtros_multimedia(argumentos: &[&str]) -> Corte {
    let mut modalidad = None;
    let mut limite = None;
    let mut resto = argumentos;
    while let [bandera, cola @ ..] = resto {
        let [valor, cola @ ..] = cola else {
            return uso_multimedia();
        };
        match *bandera {
            "--modalidad" => modalidad = Some(*valor),
            "--limite" => limite = Some(*valor),
            "--motor" | "--modelo" => {}
            _ => return uso_multimedia(),
        }
        resto = cola;
    }
    if modalidad.is_some_and(|m| !m.is_empty() && !MODALIDADES.contains(&m)) {
        return error(
            "entrada",
            &format!("modalidad: una de {}", MODALIDADES.join(", ")),
        );
    }
    match limite.map_or(Entero::Valor(500), int_py) {
        Entero::Valor(n) if (1..=2000).contains(&n) => Corte::Deriva,
        Entero::Valor(_) => error("entrada", "limite: de 1 a 2000"),
        Entero::Invalido => error("entrada", "limite: un entero"),
        Entero::Deriva => Corte::Deriva,
    }
}

fn uso_multimedia() -> Corte {
    error(
        "entrada",
        "benchmark-multimedia --json [--modalidad M] [--motor X] [--modelo Y] [--limite N]",
    )
}

/// Un entero de Python (no `bool`) en `rango`. Un flotante de JSON nunca lo es: tampoco un
/// entero enorme que `serde_json` lee como flotante, que en Python quedaría fuera del rango.
fn entero_en(valor: &Value, rango: std::ops::RangeInclusive<i64>) -> bool {
    valor.as_i64().is_some_and(|n| rango.contains(&n))
}

/// `ID_MOTOR`: `[a-z0-9][a-z0-9._-]{0,39}`, entero.
fn id_motor(texto: &str) -> bool {
    let b = texto.as_bytes();
    (1..=40).contains(&b.len())
        && (b[0].is_ascii_lowercase() || b[0].is_ascii_digit())
        && b.iter()
            .all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || b"._-".contains(c))
}

/// `ID_MODELO`: `[A-Za-z0-9][A-Za-z0-9._-]{0,79}`, entero.
fn id_modelo(texto: &str) -> bool {
    let b = texto.as_bytes();
    (1..=80).contains(&b.len())
        && b[0].is_ascii_alphanumeric()
        && b.iter()
            .all(|c| c.is_ascii_alphanumeric() || b"._-".contains(c))
}

/// `_lados(resolucion) is None`, o `None` si solo el original lo sabe: su `\d` admite cifras de
/// Unicode que `int()` convierte.
fn resolucion_invalida(valor: &Value) -> Option<bool> {
    let Value::String(texto) = valor else {
        // `str(x or "")` de lo que no es texto nunca tiene la forma «ancho x alto».
        return Some(true);
    };
    if !texto.is_ascii() {
        return None;
    }
    let lado = |parte: &str| {
        (3..=4).contains(&parte.len())
            && parte.bytes().all(|c| c.is_ascii_digit())
            && parte
                .parse::<u16>()
                .is_ok_and(|n| (256..=2048).contains(&n))
    };
    Some(
        !texto
            .split_once('x')
            .is_some_and(|(ancho, alto)| lado(ancho) && lado(alto)),
    )
}

/// El contrato de `preparar`/`preparar_ab`: versión 1 y solo campos conocidos.
fn contrato_medida(datos: &Map<String, Value>) -> bool {
    igual_a_uno(datos.get("version_contrato"))
        && datos.keys().all(|k| CAMPOS_MEDIDA.contains(&k.as_str()))
}

/// `preparar(datos)` hasta `motores.version_instalada` o `generar.recursos()`, que derivan.
fn preparar(datos: &Map<String, Value>) -> Corte {
    if !contrato_medida(datos) {
        return error(
            "entrada",
            "campos: version_contrato, modalidad, modelo, repeticiones?, motor?, motor_version?, \
             pasos?, resolucion?, concurrencia?, confirmacion?",
        );
    }
    match datos.get("modalidad") {
        // `x in ESTANDAR` con una lista o un diccionario: `TypeError`.
        Some(Value::Array(_) | Value::Object(_)) => return Corte::Excepcion,
        Some(Value::String(m)) if ESTANDAR.contains(&m.as_str()) => {}
        _ => {
            return error(
                "modalidad",
                "medida estándar de imagen, vídeo, audio_voz (TTS) o música; 3D e imágenes con \
                 entrada se miden con sus generaciones",
            );
        }
    }
    if datos
        .get("repeticiones")
        .is_some_and(|r| !entero_en(r, 1..=5))
    {
        return error("entrada", "repeticiones: de 1 a 5");
    }
    let motor = match datos.get("motor").filter(|m| !m.is_null()) {
        None => None,
        Some(m) => match str_py(Some(m)) {
            Some(texto) if id_motor(&texto) => Some(texto),
            Some(_) => return error("entrada", "motor: identificador no válido"),
            None => return Corte::Deriva,
        },
    };
    if let Some(version) = datos.get("motor_version").filter(|v| !v.is_null()) {
        let valida = version
            .as_str()
            .is_some_and(|v| !v.chars().all(espacio_py) && v.chars().count() <= 80);
        if !valida {
            return error("entrada", "motor_version: texto de hasta 80 caracteres");
        }
        if motor.is_none() {
            return error("entrada", "motor_version requiere motor");
        }
        // `motores.version_instalada(motor)`: la lee el original.
        return Corte::Deriva;
    }
    if datos
        .get("pasos")
        .is_some_and(|p| !p.is_null() && !entero_en(p, 1..=200))
    {
        return error("entrada", "pasos: entero de 1 a 200");
    }
    if let Some(resolucion) = datos.get("resolucion").filter(|r| !r.is_null()) {
        match resolucion_invalida(resolucion) {
            Some(true) => return error("entrada", "resolucion: «ancho x alto», de 256 a 2048"),
            Some(false) => {}
            None => return Corte::Deriva,
        }
    }
    if datos
        .get("concurrencia")
        .is_some_and(|c| !entero_en(c, 1..=4))
    {
        return error("entrada", "concurrencia: entero de 1 a 4");
    }
    Corte::Deriva
}

/// `preparar_ab(datos)` hasta `motor_mflux.qlip_estado()`, que deriva (puede sondear y escribir).
fn preparar_ab(datos: &Map<String, Value>) -> Corte {
    if !contrato_medida(datos) {
        return error(
            "entrada",
            "campos: version_contrato, modalidad, modelo, repeticiones?, motor?, motor_version?, \
             pasos?, resolucion?, confirmacion?",
        );
    }
    if datos
        .get("concurrencia")
        .is_some_and(|c| !igual_a_uno(Some(c)))
    {
        return error(
            "entrada",
            "la prueba A/B se mide de una en una: sin concurrencia",
        );
    }
    match datos.get("motor") {
        None | Some(Value::Null) => {}
        Some(Value::String(m)) if m == "mflux" => {}
        Some(_) => return error("motor", "la prueba A/B de qlip-mlx es de MFLUX"),
    }
    Corte::Deriva
}

/// Los argumentos de `benchmark-historial --json` y las comprobaciones de `historial_benchmark`:
/// todo error es un `ValueError` (excepción). Lo válido lee medidas y trabajos: deriva.
fn historial(argumentos: &[&str]) -> Corte {
    let mut vistos: Vec<&str> = Vec::new();
    let mut resto = argumentos;
    while !resto.is_empty() {
        let [bandera, valor, cola @ ..] = resto else {
            return Corte::Excepcion;
        };
        if !matches!(*bandera, "--modelo" | "--motor" | "--limite") || vistos.contains(bandera) {
            return Corte::Excepcion;
        }
        vistos.push(bandera);
        let bien = match *bandera {
            "--modelo" => id_modelo(valor),
            "--motor" => id_motor(valor),
            // `int(x) if x.isdigit() else x`: un texto que no son cifras ASCII queda como texto
            // (`ValueError` después) salvo si son cifras de Unicode, que solo el original convierte.
            _ if !valor.is_ascii() => true,
            _ => {
                !valor.is_empty()
                    && valor.bytes().all(|c| c.is_ascii_digit())
                    && limite_historial(valor)
            }
        };
        if !bien {
            return Corte::Excepcion;
        }
        resto = cola;
    }
    Corte::Deriva
}

/// Cifras ASCII cuyo valor está entre 1 y 200.
fn limite_historial(cifras: &str) -> bool {
    let sin_ceros = cifras.trim_start_matches('0');
    sin_ceros.len() <= 3
        && sin_ceros
            .parse::<u16>()
            .is_ok_and(|n| (1..=200).contains(&n))
}

/// `probar_modelo.validar(datos)` hasta el motor: el identificador pedido (antes de resolver su
/// alias) y los motores de la prueba, o el corte.
fn validar_prueba(datos: &Map<String, Value>) -> Result<(String, &'static [&'static str]), Corte> {
    if !igual_a_uno(datos.get("version_contrato")) {
        return Err(error("entrada", "falta version_contrato 1"));
    }
    let mut sobra: Vec<&str> = datos
        .keys()
        .map(String::as_str)
        .filter(|k| !CAMPOS_PRUEBA.contains(k))
        .collect();
    if !sobra.is_empty() {
        sobra.sort_unstable();
        let lista: String = sobra.join(", ").chars().take(200).collect();
        return Err(error("entrada", &format!("campos desconocidos: {lista}")));
    }
    let (tipo, motores) = match datos.get("prueba_id") {
        Some(Value::Array(_) | Value::Object(_)) => return Err(Corte::Excepcion),
        Some(Value::String(id)) => match PRUEBAS.iter().find(|(p, ..)| p == id) {
            Some((_, tipo, motores)) => (*tipo, *motores),
            None => return Err(error_prueba_id()),
        },
        _ => return Err(error_prueba_id()),
    };
    if datos.get("tipo").and_then(Value::as_str) != Some(tipo) {
        return Err(error("entrada", &format!("esa prueba es de {tipo}")));
    }
    match datos.get("accion") {
        None => {}
        Some(Value::String(a)) if a == "probar" || a == "benchmark" => {}
        Some(_) => return Err(error("entrada", "accion: probar o benchmark")),
    }
    let motor_id = datos.get("motor_id");
    let ident = if verdadero(motor_id) {
        str_py(motor_id).ok_or(Corte::Deriva)?
    } else {
        String::new()
    };
    Ok((ident, motores))
}

fn error_prueba_id() -> Corte {
    let ids: Vec<&str> = PRUEBAS.iter().map(|(id, ..)| *id).collect();
    error("entrada", &format!("prueba_id: {}", ids.join(", ")))
}

/// `motores.resolver(ident) not in prueba["motores"]`; si es de la prueba, si está instalado lo
/// mira el original (`inaccesible` y los archivos del registro).
fn motor_de_prueba(reg: &Map<String, Value>, ident: &str, motores: &[&str]) -> Corte {
    let motor = catalogo::resolver(reg, ident);
    if motores.contains(&motor.as_str()) {
        Corte::Deriva
    } else {
        error(
            "motor",
            &format!("esa prueba se hace con {}", motores.join(", ")),
        )
    }
}

#[cfg(test)]
mod pruebas {
    use super::*;

    fn objeto(texto: &str) -> Map<String, Value> {
        match serde_json::from_str(texto) {
            Ok(Value::Object(m)) => m,
            otro => panic!("no es un objeto: {otro:?}"),
        }
    }

    fn codigo(corte: &Corte) -> &str {
        match corte {
            Corte::Error(c, _) => c,
            Corte::Deriva => "deriva",
            Corte::Excepcion => "excepcion",
        }
    }

    #[test]
    fn preparar_corta_donde_el_original() {
        let caso = |t: &str| codigo(&preparar(&objeto(t))).to_owned();
        assert_eq!(
            caso(r#"{"version_contrato": true, "modalidad": "imagen"}"#),
            "deriva"
        );
        assert_eq!(caso(r#"{"version_contrato": 1, "x": 1}"#), "entrada");
        assert_eq!(
            caso(r#"{"version_contrato": 1, "modalidad": [1]}"#),
            "excepcion"
        );
        assert_eq!(
            caso(r#"{"version_contrato": 1, "modalidad": "3d"}"#),
            "modalidad"
        );
        assert_eq!(
            caso(r#"{"version_contrato": 1, "modalidad": "video", "repeticiones": null}"#),
            "entrada"
        );
        assert_eq!(
            caso(r#"{"version_contrato": 1, "modalidad": "video", "motor": 0}"#),
            "deriva"
        );
        assert_eq!(
            caso(r#"{"version_contrato": 1, "modalidad": "video", "motor": false}"#),
            "entrada"
        );
        // Una versión válida con motor llega a `version_instalada`: deriva aunque los pasos sobren.
        let t = r#"{"version_contrato": 1, "modalidad": "video", "motor": "mflux", "motor_version": "1", "pasos": 0}"#;
        assert_eq!(caso(t), "deriva");
        let t = r#"{"version_contrato": 1, "modalidad": "video", "motor_version": "1"}"#;
        assert_eq!(caso(t), "entrada");
        let t = r#"{"version_contrato": 1, "modalidad": "video", "motor": "m", "motor_version": " \u001f"}"#;
        assert_eq!(caso(t), "entrada");
        assert_eq!(
            caso(r#"{"version_contrato": 1, "modalidad": "musica", "pasos": null}"#),
            "deriva"
        );
        assert_eq!(
            caso(r#"{"version_contrato": 1, "modalidad": "musica", "pasos": 2.0}"#),
            "entrada"
        );
        assert_eq!(
            caso(r#"{"version_contrato": 1, "modalidad": "musica", "resolucion": 0}"#),
            "entrada"
        );
        assert_eq!(
            caso(r#"{"version_contrato": 1, "modalidad": "musica", "resolucion": "٥١٢x٥١٢"}"#),
            "deriva"
        );
        assert_eq!(
            caso(r#"{"version_contrato": 1, "modalidad": "musica", "concurrencia": null}"#),
            "entrada"
        );
        assert_eq!(
            caso(r#"{"version_contrato": 1, "modalidad": "musica", "concurrencia": 4}"#),
            "deriva"
        );
    }

    #[test]
    fn preparar_ab_corta_antes_del_sondeo() {
        let caso = |t: &str| codigo(&preparar_ab(&objeto(t))).to_owned();
        assert_eq!(
            caso(r#"{"version_contrato": 1, "concurrencia": true}"#),
            "deriva"
        );
        assert_eq!(
            caso(r#"{"version_contrato": 1, "concurrencia": null}"#),
            "entrada"
        );
        assert_eq!(caso(r#"{"version_contrato": 1, "motor": null}"#), "deriva");
        assert_eq!(
            caso(r#"{"version_contrato": 1, "motor": ["mflux"]}"#),
            "motor"
        );
    }

    #[test]
    fn resolucion_como_lados() {
        let caso = |t: &str| resolucion_invalida(&Value::from(t));
        assert_eq!(caso("256x2048"), Some(false));
        assert_eq!(caso("255x512"), Some(true));
        assert_eq!(caso("512x01024"), Some(true));
        assert_eq!(caso("0512x512"), Some(false));
        assert_eq!(caso("512x512\n"), Some(true));
        assert_eq!(caso("512×512"), None);
    }

    #[test]
    fn filtros_e_historial() {
        let f = |a: &[&str]| codigo(&filtros_multimedia(a)).to_owned();
        assert_eq!(f(&["--modalidad", ""]), "deriva");
        assert_eq!(f(&["--limite", " +2_0 "]), "deriva");
        assert_eq!(f(&["--limite", "0", "--limite", "7"]), "deriva");
        assert_eq!(f(&["--limite", "2001"]), "entrada");
        assert_eq!(f(&["--motor"]), "entrada");
        let h = |a: &[&str]| codigo(&historial(a)).to_owned();
        assert_eq!(h(&["--limite", "0200"]), "deriva");
        assert_eq!(h(&["--limite", "201"]), "excepcion");
        assert_eq!(h(&["--limite", " 5"]), "excepcion");
        assert_eq!(h(&["--limite", "٥"]), "deriva");
        assert_eq!(h(&["--limite", "٥", "--motor", "X"]), "excepcion");
        assert_eq!(h(&["--motor", "a", "--motor", "a"]), "excepcion");
        assert_eq!(h(&["--modelo", "Qwen.3-x_1"]), "deriva");
    }

    #[test]
    fn prueba_hasta_el_motor() {
        let caso = |t: &str| validar_prueba(&objeto(t)).map_err(|c| codigo(&c).to_owned());
        assert_eq!(
            caso(r#"{"version_contrato": 1, "prueba_id": {}}"#),
            Err("excepcion".into())
        );
        assert_eq!(
            caso(
                r#"{"version_contrato": 1, "prueba_id": "decision-ruta-v1", "tipo": "decision", "motor_id": 0}"#
            ),
            Ok((String::new(), &["laya-mlx"][..]))
        );
        let reg = objeto(r#"{"egemma": {"alias": ["embeddinggemma"]}}"#);
        assert_eq!(
            motor_de_prueba(&reg, "embeddinggemma", &["egemma"]),
            Corte::Deriva
        );
        assert_eq!(codigo(&motor_de_prueba(&reg, "", &["egemma"])), "motor");
    }

    #[test]
    fn limites_de_los_rangos() {
        let f = |a: &[&str]| codigo(&filtros_multimedia(a)).to_owned();
        assert_eq!(f(&["--limite", "2000"]), "deriva");
        assert_eq!(f(&["--limite", "x"]), "entrada");
        assert_eq!(f(&["--modelo", "x", "--limite", "1"]), "deriva");
        let h = |a: &[&str]| codigo(&historial(a)).to_owned();
        let (modelo, motor) = ("a".repeat(80), "b".repeat(40));
        assert_eq!(h(&["--modelo", &modelo, "--motor", &motor]), "deriva");
        assert_eq!(h(&["--modelo", &"a".repeat(81)]), "excepcion");
        assert_eq!(h(&["--motor", &"b".repeat(41)]), "excepcion");
        assert_eq!(h(&["--modelo", "a b"]), "excepcion");
        let ab = |t: &str| codigo(&preparar_ab(&objeto(t))).to_owned();
        assert_eq!(
            ab(r#"{"version_contrato": 1, "motor": "mflux", "concurrencia": 1.0}"#),
            "deriva"
        );
        let caso = |t: &str| codigo(&preparar(&objeto(t))).to_owned();
        let base = r#"{"version_contrato": 1, "modalidad": "imagen", "repeticiones": 5, "pasos": 200, "motor": "M"}"#;
        assert_eq!(
            caso(&base.replace("\"M\"", &format!("\"{}\"", "m".repeat(40)))),
            "deriva"
        );
        assert_eq!(
            caso(&base.replace("\"M\"", &format!("\"{}\"", "m".repeat(41)))),
            "entrada"
        );
        let valida = base.replace("\"M\"", "\"m\"");
        assert_eq!(caso(&valida), "deriva");
        assert_eq!(caso(&valida.replace("5,", "6,")), "entrada");
        assert_eq!(caso(&valida.replace("200", "201")), "entrada");
        // `len()` cuenta caracteres: 50 eñes son 100 bytes y caben.
        let version = format!(
            r#"{{"version_contrato": 1, "modalidad": "video", "motor": "m", "motor_version": "{}"}}"#,
            "ñ".repeat(50)
        );
        assert_eq!(caso(&version), "deriva");
    }
}
