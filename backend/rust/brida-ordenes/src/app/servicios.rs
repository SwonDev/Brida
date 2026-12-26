//! `modelos-control voz-servicio|haru-servicio|vlm-servicio …` (`generar` 4c y 4e): los servicios efímeros en
//! loopback de voz en tiempo real, conversación con Haru y chat multimodal.
//!
//! Se responden aquí las formas que no existen, la entrada que no es un objeto, el `estado` sin servicio
//! registrado (y, en la voz, con un registro sin proceso), el contrato de `vlm-servicio chat` y los rechazos
//! de la entrada de `haru-servicio iniciar`. `voz-servicio iniciar` e `iniciar-tts` toman aquí sus dos
//! cerrojos y responden si mlx-audio no está instalado. Lo demás mira procesos, mide la memoria, escribe el
//! token o arranca el ejecutor: lo resuelve el original. `parar` también deriva: abre la carpeta de secretos
//! con `asegurar_firmas`, que aún no está en Rust.

use std::fs;
use std::io::{ErrorKind, Read};
use std::path::Path;
use std::process::ExitCode;

use brida_nucleo::estado::Fallo;
use brida_nucleo::motores::{catalogo, deteccion};
use brida_nucleo::{Cerrojo, RutasBrida, json_py};
use serde_json::{Map, Value, json};

use super::artefactos::{almacenamiento_visible, leer_json};
use super::servidor_motor::{Entero, int_py};
use super::{MAX_ENTRADA_B7, Respuesta, arrancar, entrada_objeto, es_id_de_generacion, responder};

const CABECERA: &str = "X-Gestor-Token";
/// `REPOSO_S` de la voz y de Haru.
const REPOSO_S: i64 = 600;
/// `REPOSO_S` del VLM.
const REPOSO_VLM_S: i64 = 300;
/// `generar.CONSENTIMIENTOS`.
const CONSENTIMIENTOS: [&str; 2] = ["propia", "autorizada"];
/// Las claves que admite `haru-servicio iniciar`.
const CLAVES_HARU: [&str; 6] = [
    "version_contrato",
    "referencia",
    "consentimiento",
    "sistema",
    "modelo",
    "texto_referencia",
];
/// `generar.MAX_PROMPT`: el tope de `_texto`.
const MAX_PROMPT: usize = 4000;
/// `generar.MAX_AUDIO_BYTES`.
const MAX_AUDIO_BYTES: u64 = 64 * 1024 * 1024;
const TEXTO_SISTEMA: &str = "sistema: texto de hasta 4000 caracteres, sin caracteres de control";
const RUTA_SIN_ENLACES: &str = "referencia: una ruta (sin enlaces)";

/// Lo que pide cada forma de las tres órdenes.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Paso {
    Estado,
    /// `voz-servicio iniciar` (`false`) o `iniciar-tts` (`true`).
    IniciarVoz(bool),
    IniciarHaru,
    IniciarVlm,
    ChatVlm,
    /// Arranca o para un servicio, o mira los modelos instalados: lo hace el original.
    Original,
    /// `raise ValueError(…)` o «orden no permitida en `app_api`».
    NoExiste,
}

fn paso(servicio: &str, resto: &[&str]) -> Paso {
    match (servicio, resto) {
        (_, ["estado", "--json"]) => Paso::Estado,
        ("voz-servicio", ["iniciar", "--json"]) => Paso::IniciarVoz(false),
        ("voz-servicio", ["iniciar-tts", "--json"]) => Paso::IniciarVoz(true),
        ("voz-servicio" | "haru-servicio" | "vlm-servicio", ["parar", "--json"])
        | ("voz-servicio", ["opciones", "--json"] | ["elegir" | "medir", "--json-stdin"]) => {
            Paso::Original
        }
        ("haru-servicio", ["iniciar", "--json-stdin"]) => Paso::IniciarHaru,
        ("vlm-servicio", ["iniciar", "--json-stdin"]) => Paso::IniciarVlm,
        ("vlm-servicio", ["chat", "--json-stdin"]) => Paso::ChatVlm,
        _ => Paso::NoExiste,
    }
}

/// `voz-servicio iniciar|iniciar-tts|parar|estado|opciones --json`, `voz-servicio elegir|medir
/// --json-stdin`, `haru-servicio iniciar --json-stdin`,
/// `haru-servicio parar|estado --json`, `vlm-servicio iniciar|chat --json-stdin` y
/// `vlm-servicio parar|estado --json`.
pub(super) fn ejecutar(argumentos: &[String]) -> Option<ExitCode> {
    let rutas = arrancar(argumentos)?;
    let servicio = argumentos.first()?.as_str();
    let resto: Vec<&str> = argumentos.get(1..)?.iter().map(String::as_str).collect();
    let respuesta = match paso(servicio, &resto) {
        Paso::Estado => estado(&rutas, servicio),
        Paso::IniciarVoz(_) => iniciar_voz(&rutas),
        Paso::IniciarHaru => match entrada_objeto(MAX_ENTRADA_B7) {
            Ok(datos) => validar_haru(&rutas, &datos),
            Err(respuesta) => respuesta,
        },
        // `iniciar` mira el servicio y las generaciones en curso antes de validar la entrada.
        Paso::IniciarVlm => match entrada_objeto(MAX_ENTRADA_B7) {
            Ok(_) => Err(Fallo::Original),
            Err(respuesta) => respuesta,
        },
        Paso::ChatVlm => match entrada_objeto(MAX_ENTRADA_B7) {
            Ok(datos) => chat_vlm(&datos),
            Err(respuesta) => respuesta,
        },
        Paso::Original => return None,
        Paso::NoExiste => Err(Fallo::excepcion()),
    };
    responder(&rutas, respuesta)
}

/// `voz_servicio.iniciar()` e `iniciar_tts()` hasta el motor. Con el cerrojo de la migración
/// (`migracion.cerrojo_de_arranque`) y el de turno de mlx-audio (`generar.cerrojo_de_servicio`)
/// tomados, sin servicio activo y sin mlx-audio instalado, responde «parado» con el error `motor`.
/// Los dos modos llegan igual hasta ahí. Un cerrojo tomado por otro (el original reintenta o
/// espera), un servicio activo, el motor instalado o un registro de motores dudoso derivan.
fn iniciar_voz(rutas: &RutasBrida) -> Respuesta {
    let _migracion = cerrojo_inmediato(&rutas.estado("migracion-runtimes.lock"))?;
    let reg = registro(rutas, "voz-servicio.json")?;
    parado(reg.as_ref(), SinProceso::Responde)?;
    let _turno = cerrojo_inmediato(&rutas.estado("generar-mlx-audio.lock"))?;
    let motores = catalogo::registro(rutas).map_err(|_| Fallo::Original)?;
    let binario = deteccion::binario(rutas, &motores, "mlx-audio").map_err(|_| Fallo::Original)?;
    if hay_python(binario.as_deref()) {
        return Err(Fallo::Original);
    }
    let mut salida = salida_voz("parado");
    let error = campos([
        ("codigo", json!("motor")),
        ("mensaje", json!("mlx-audio no está instalado")),
    ]);
    salida.insert("error".to_owned(), Value::Object(error));
    Ok(salida)
}

/// `binario and os.path.isfile(<carpeta del binario>/python)`: con él, el original sigue con los
/// modelos, la memoria y el arranque.
fn hay_python(binario: Option<&str>) -> bool {
    binario
        .filter(|b| !b.is_empty())
        .and_then(|b| Path::new(b).parent())
        .is_some_and(|carpeta| carpeta.join("python").is_file())
}

/// `util.cerrojo(ruta, no_bloqueante=True)` tras crear su carpeta. Tomado por otro, deriva.
fn cerrojo_inmediato(ruta: &str) -> Result<Cerrojo, Fallo> {
    if let Some(carpeta) = Path::new(ruta).parent() {
        fs::create_dir_all(carpeta).map_err(|_| Fallo::Original)?;
    }
    Cerrojo::intentar(Path::new(ruta)).map_err(|_| Fallo::Original)
}

/// Qué hace `estado()` con un registro cuyo proceso no existe.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum SinProceso {
    /// La voz responde «parado».
    Responde,
    /// Haru y el VLM llaman a `parar()`, que borra el token y los temporales.
    Para,
}

/// El `_salida(estado)` de un servicio.
type Salida = fn(&str) -> Map<String, Value>;

/// `estado()` de cada servicio.
fn estado(rutas: &RutasBrida, servicio: &str) -> Respuesta {
    let (salida, sin_proceso): (Salida, SinProceso) = match servicio {
        "voz-servicio" => (salida_voz, SinProceso::Responde),
        "haru-servicio" => (salida_haru, SinProceso::Para),
        _ => (salida_vlm, SinProceso::Para),
    };
    let reg = registro(rutas, &format!("{servicio}.json"))?;
    parado(reg.as_ref(), sin_proceso)?;
    // Con un catálogo publicado puede haber modelos instalados: los lista el original.
    if servicio == "vlm-servicio" && Path::new(rutas.catalogo()).exists() {
        return Err(Fallo::Original);
    }
    Ok(salida("parado"))
}

/// `Ok` si `estado()` responde «parado» sin más. Parar o mirar un proceso lo hace el original.
fn parado(reg: Option<&Map<String, Value>>, sin_proceso: SinProceso) -> Result<(), Fallo> {
    let Some(reg) = reg else {
        return Ok(());
    };
    if hay_proceso(reg)? || sin_proceso == SinProceso::Para {
        return Err(Fallo::Original);
    }
    Ok(())
}

/// `util.leer_json(ruta, None) or {}`: `None` si no hay registro (o es falso); un registro verdadero
/// que no es un objeto hace fallar `.get` en el original.
fn registro(rutas: &RutasBrida, nombre: &str) -> Result<Option<Map<String, Value>>, Fallo> {
    match leer_json(&rutas.estado(nombre))? {
        reg if !json_py::verdadero(reg.as_ref()) => Ok(None),
        Some(Value::Object(reg)) => Ok(Some(reg)),
        Some(_) => Err(Fallo::excepcion()),
        None => Ok(None),
    }
}

/// Si `int(registro.get("pid") or 0) > 0`, que es cuando `_vivo` mira el proceso. Lo que `int()` no
/// convierte lanza en el original.
fn hay_proceso(reg: &Map<String, Value>) -> Result<bool, Fallo> {
    match reg.get("pid") {
        pid if !json_py::verdadero(pid) => Ok(false),
        Some(Value::Bool(_)) => Ok(true),
        Some(Value::Number(n)) => Ok(match (n.as_i64(), n.as_f64()) {
            (Some(entero), _) => entero > 0,
            // `int()` trunca hacia cero: solo desde 1 queda positivo.
            (None, Some(decimal)) if n.is_f64() => decimal >= 1.0,
            // Un entero mayor que `i64::MAX`.
            _ => true,
        }),
        Some(Value::String(texto)) => match int_py(texto) {
            Entero::Valor(pid) => Ok(pid > 0),
            Entero::Invalido => Err(Fallo::excepcion()),
            Entero::Deriva => Err(Fallo::Original),
        },
        // Una lista o un objeto no vacíos: `int()` lanza `TypeError`.
        _ => Err(Fallo::excepcion()),
    }
}

/// `haru_servicio._validar(datos)` hasta la referencia; lo que pasa (y un `sistema` con texto, que
/// miran los patrones de contenido de `generar`) lo resuelve el original.
fn validar_haru(rutas: &RutasBrida, datos: &Map<String, Value>) -> Respuesta {
    let rechazo = |codigo: &str, mensaje: &str| Ok(error_haru(codigo, mensaje));
    if let Some((codigo, mensaje)) = rechazo_de_campos(datos)? {
        return rechazo(codigo, mensaje);
    }
    let Some(Value::String(ruta)) = datos.get("referencia") else {
        return rechazo("entrada", RUTA_SIN_ENLACES);
    };
    // Un nulo hace lanzar a `realpath` en el original, y un id lo busca en la Galería y en el Estudio.
    if ruta.contains('\0') || es_id_de_generacion(ruta) {
        return Err(Fallo::Original);
    }
    if fs::symlink_metadata(ruta).is_ok_and(|m| m.file_type().is_symlink()) {
        return rechazo("entrada", RUTA_SIN_ENLACES);
    }
    if referencia_valida(ruta, rutas.generaciones())? {
        return Err(Fallo::Original);
    }
    let lugar = almacenamiento_visible(rutas, "de")?;
    let mensaje =
        format!("referencia: WAV, FLAC o MP3 de hasta 67,1 MB bajo AI/generaciones {lugar}");
    rechazo("entrada", &mensaje)
}

/// Los rechazos de `_validar` que solo miran la entrada, en su orden: contrato y claves,
/// consentimiento y `sistema` (`generar._texto`). `Ok(None)` sigue con la referencia; un `sistema`
/// con texto pasa por los patrones de contenido de `generar`, que los aplica el original.
fn rechazo_de_campos(
    datos: &Map<String, Value>,
) -> Result<Option<(&'static str, &'static str)>, Fallo> {
    // Sherry no usa grabación y tiene sus propios campos: los comprueba el original.
    if datos.get("modelo").and_then(Value::as_str) == Some("sherry") {
        return Err(Fallo::Original);
    }
    if !json_py::igual_a_uno(datos.get("version_contrato"))
        || datos.keys().any(|k| !CLAVES_HARU.contains(&k.as_str()))
    {
        return Ok(Some((
            "entrada",
            "{version_contrato: 1, referencia, consentimiento, sistema?, modelo?, texto_referencia?}",
        )));
    }
    // Con otro modelo cambian los requisitos de la referencia: los comprueba el original.
    if datos.contains_key("modelo") || datos.contains_key("texto_referencia") {
        return Err(Fallo::Original);
    }
    let consentimiento = datos.get("consentimiento").and_then(Value::as_str);
    if !consentimiento.is_some_and(|c| CONSENTIMIENTOS.contains(&c)) {
        return Ok(Some((
            "consentimiento",
            "la voz de la conversación es la de la referencia: consentimiento «propia» o «autorizada»",
        )));
    }
    match datos.get("sistema") {
        None => Ok(None),
        Some(Value::String(sistema)) if sistema.is_empty() => Ok(None),
        Some(Value::String(sistema)) if sistema.chars().count() > MAX_PROMPT => {
            Ok(Some(("entrada", TEXTO_SISTEMA)))
        }
        Some(Value::String(_)) => Err(Fallo::Original),
        Some(_) => Ok(Some(("entrada", TEXTO_SISTEMA))),
    }
}

/// `realpath` bajo `realpath(GENERACIONES)`, un archivo de 1 byte a 64 MB y audio por sus primeros
/// bytes. `realpath` no falla con una ruta que no existe: la ruta, entonces, no es un archivo.
fn referencia_valida(ruta: &str, generaciones: &str) -> Result<bool, Fallo> {
    let (Some(real), Some(raiz)) = (real(ruta)?, real(generaciones)?) else {
        return Ok(false);
    };
    if !real.starts_with(&raiz) {
        return Ok(false);
    }
    let Ok(meta) = fs::metadata(&real) else {
        return Ok(false);
    };
    if !meta.is_file() || !(1..=MAX_AUDIO_BYTES).contains(&meta.len()) {
        return Ok(false);
    }
    es_audio(&real)
}

/// `os.path.realpath(ruta)` de lo que existe; `None` si no existe.
fn real(ruta: &str) -> Result<Option<std::path::PathBuf>, Fallo> {
    match fs::canonicalize(ruta) {
        Ok(real) => Ok(Some(real)),
        Err(e) if matches!(e.kind(), ErrorKind::NotFound | ErrorKind::NotADirectory) => Ok(None),
        // Un bucle de enlaces o un permiso: `realpath` sigue a su manera.
        Err(_) => Err(Fallo::Original),
    }
}

/// `generar._tipo_audio(ruta)`: WAV, FLAC o MP3 por los primeros 12 bytes.
fn es_audio(ruta: &Path) -> Result<bool, Fallo> {
    let mut cabeza = Vec::with_capacity(12);
    fs::File::open(ruta)
        .and_then(|f| f.take(12).read_to_end(&mut cabeza))
        .map_err(|_| Fallo::Original)?;
    let c = cabeza.as_slice();
    let mp3 = c.starts_with(b"ID3")
        || matches!(c, [0xFF, segundo, ..] if segundo & 0xE0 == 0xE0 && segundo & 0x06 != 0);
    Ok((c.starts_with(b"RIFF") && c.get(8..12) == Some(b"WAVE")) || c.starts_with(b"fLaC") || mp3)
}

/// `vlm_servicio.chat(datos)`: sin el contrato, el error de entrada; con él, arranca el servicio y
/// le pasa la conversación, que lo hace el original.
fn chat_vlm(datos: &Map<String, Value>) -> Respuesta {
    if json_py::igual_a_uno(datos.get("version_contrato")) {
        return Err(Fallo::Original);
    }
    Ok(campos([
        ("version_contrato", json!(1)),
        ("estado", json!("error")),
        ("modelo", Value::Null),
        ("respuesta", Value::Null),
        ("razonamiento", Value::Null),
        ("truncado", json!(false)),
        ("metricas", Value::Null),
        ("guarda_contenido", json!(false)),
        ("aplazado", Value::Null),
        (
            "error",
            json!({"codigo": "entrada", "mensaje": "version_contrato: 1"}),
        ),
    ]))
}

fn campos<const N: usize>(pares: [(&str, Value); N]) -> Map<String, Value> {
    pares.into_iter().map(|(k, v)| (k.to_owned(), v)).collect()
}

/// `voz_servicio._salida(estado)`.
fn salida_voz(estado: &str) -> Map<String, Value> {
    campos([
        ("version_contrato", json!(1)),
        ("estado", json!(estado)),
        ("url_tiempo_real", Value::Null),
        ("url_http", Value::Null),
        ("cabecera_token", json!(CABECERA)),
        ("token", Value::Null),
        ("modelo", Value::Null),
        ("pid", Value::Null),
        ("reposo_s", json!(REPOSO_S)),
        ("aplazado", Value::Null),
        ("error", Value::Null),
        ("modelo_tts", Value::Null),
        ("voces_tts", json!([])),
        ("dictado", Value::Null),
        ("tts", Value::Null),
    ])
}

/// `haru_servicio._salida(estado)`.
fn salida_haru(estado: &str) -> Map<String, Value> {
    campos([
        ("version_contrato", json!(1)),
        ("estado", json!(estado)),
        ("url_tiempo_real", Value::Null),
        ("cabecera_token", json!(CABECERA)),
        ("token", Value::Null),
        ("modelo", Value::Null),
        ("pid", Value::Null),
        ("reposo_s", json!(REPOSO_S)),
        ("muestreo_hz", json!(24000)),
        ("muestras_por_trama", json!(3200)),
        ("aplazado", Value::Null),
        ("error", Value::Null),
    ])
}

/// `_salida("parado", error={codigo, mensaje})` de Haru.
fn error_haru(codigo: &str, mensaje: &str) -> Map<String, Value> {
    let mut salida = salida_haru("parado");
    salida.insert(
        "error".to_owned(),
        json!({"codigo": codigo, "mensaje": mensaje}),
    );
    salida
}

/// `vlm_servicio._salida(estado)` sin catálogo publicado, y por tanto sin modelos instalados.
fn salida_vlm(estado: &str) -> Map<String, Value> {
    campos([
        ("version_contrato", json!(1)),
        ("estado", json!(estado)),
        ("url", Value::Null),
        ("cabecera_token", json!(CABECERA)),
        ("token", Value::Null),
        ("modelo", Value::Null),
        ("pid", Value::Null),
        ("reposo_s", json!(REPOSO_VLM_S)),
        ("guarda_contenido", json!(false)),
        ("modelos", json!([])),
        ("defecto", Value::Null),
        ("aplazado", Value::Null),
        ("error", Value::Null),
    ])
}

#[cfg(test)]
mod pruebas {
    use super::*;

    fn proceso(pid: Value) -> Result<bool, Fallo> {
        hay_proceso(&campos([("pid", pid)]))
    }

    #[test]
    fn el_pid_se_convierte_como_int_de_python() {
        for (pid, esperado) in [
            (json!(null), Some(false)),
            (json!(0), Some(false)),
            (json!(-3), Some(false)),
            (json!(0.9), Some(false)),
            (json!(-0.5), Some(false)),
            (json!(""), Some(false)),
            (json!([]), Some(false)),
            (json!(false), Some(false)),
            (json!(" -4 "), Some(false)),
            (json!(1), Some(true)),
            (json!(1.0), Some(true)),
            (json!(true), Some(true)),
            (json!("7"), Some(true)),
            (json!(u64::MAX), Some(true)),
            (json!("x"), None),
            (json!("1.5"), None),
            (json!([1]), None),
            (json!({"a": 1}), None),
        ] {
            assert_eq!(proceso(pid.clone()).ok(), esperado, "{pid}");
        }
        assert!(
            matches!(proceso(json!("٣")), Err(Fallo::Original)),
            "cifras no ASCII"
        );
        assert!(matches!(hay_proceso(&Map::new()), Ok(false)), "sin pid");
    }

    #[test]
    fn el_python_junto_al_binario_deriva() {
        let carpeta = std::env::temp_dir().join(format!("brida-voz-{}", std::process::id()));
        fs::create_dir_all(&carpeta).expect("carpeta");
        let binario = carpeta.join("mlx_audio.tts.generate");
        let texto = binario.to_str().expect("utf-8").to_owned();
        assert!(!hay_python(None) && !hay_python(Some("")));
        assert!(!hay_python(Some(&texto)), "sin python");
        fs::write(carpeta.join("python"), "").expect("python");
        assert!(hay_python(Some(&texto)), "con python");
        fs::remove_dir_all(&carpeta).expect("limpiar");
    }

    #[test]
    fn cada_forma_va_a_su_paso() {
        let p = |servicio, resto: &[&str]| paso(servicio, resto);
        assert_eq!(p("voz-servicio", &["estado", "--json"]), Paso::Estado);
        assert_eq!(p("vlm-servicio", &["estado", "--json"]), Paso::Estado);
        for resto in [
            ["parar", "--json"],
            ["opciones", "--json"],
            ["elegir", "--json-stdin"],
            ["medir", "--json-stdin"],
        ] {
            assert_eq!(p("voz-servicio", &resto), Paso::Original, "{resto:?}");
        }
        assert_eq!(
            p("voz-servicio", &["iniciar", "--json"]),
            Paso::IniciarVoz(false)
        );
        assert_eq!(
            p("voz-servicio", &["iniciar-tts", "--json"]),
            Paso::IniciarVoz(true)
        );
        assert_eq!(p("haru-servicio", &["parar", "--json"]), Paso::Original);
        assert_eq!(p("vlm-servicio", &["parar", "--json"]), Paso::Original);
        assert_eq!(
            p("haru-servicio", &["iniciar", "--json-stdin"]),
            Paso::IniciarHaru
        );
        assert_eq!(
            p("vlm-servicio", &["iniciar", "--json-stdin"]),
            Paso::IniciarVlm
        );
        assert_eq!(p("vlm-servicio", &["chat", "--json-stdin"]), Paso::ChatVlm);
        for (servicio, resto) in [
            ("voz-servicio", &["iniciar", "--json-stdin"][..]),
            ("voz-servicio", &["elegir", "--json"][..]),
            ("haru-servicio", &["iniciar", "--json"][..]),
            ("haru-servicio", &["iniciar-tts", "--json"][..]),
            ("haru-servicio", &["chat", "--json-stdin"][..]),
            ("vlm-servicio", &["iniciar", "--json"][..]),
            ("vlm-servicio", &[][..]),
            ("voz-servicio", &["estado", "--json", "x"][..]),
        ] {
            assert_eq!(p(servicio, resto), Paso::NoExiste, "{servicio} {resto:?}");
        }
    }

    #[test]
    fn el_estado_sin_proceso_para_o_deriva() {
        let sin_pid = campos([("puerto", json!(8740))]);
        let vivo = campos([("pid", json!(7))]);
        let roto = campos([("pid", json!("x"))]);
        assert!(parado(None, SinProceso::Para).is_ok());
        assert!(
            parado(Some(&sin_pid), SinProceso::Responde).is_ok(),
            "la voz responde «parado»"
        );
        assert!(
            matches!(
                parado(Some(&sin_pid), SinProceso::Para),
                Err(Fallo::Original)
            ),
            "Haru y el VLM paran"
        );
        assert!(matches!(
            parado(Some(&vivo), SinProceso::Responde),
            Err(Fallo::Original)
        ));
        assert!(
            matches!(parado(Some(&roto), SinProceso::Para), Err(Fallo::Excepcion)),
            "int() lanza antes de parar"
        );
    }

    #[test]
    fn los_campos_de_haru_se_rechazan_en_orden() {
        let rechazo = |datos: Value| -> Option<&'static str> {
            match rechazo_de_campos(datos.as_object()?) {
                Ok(Some((codigo, mensaje))) => {
                    Some(if codigo == "entrada" { mensaje } else { codigo })
                }
                Ok(None) => Some("referencia"),
                Err(_) => Some("original"),
            }
        };
        let base = |extra: Value| {
            let mut d = json!({"version_contrato": 1, "consentimiento": "propia"});
            if let (Some(d), Some(extra)) = (d.as_object_mut(), extra.as_object()) {
                d.extend(extra.clone());
            }
            d
        };
        assert_eq!(
            rechazo(json!({"version_contrato": 2})),
            Some(
                "{version_contrato: 1, referencia, consentimiento, sistema?, modelo?, texto_referencia?}"
            )
        );
        assert_eq!(
            rechazo(base(json!({"x": 1}))),
            Some(
                "{version_contrato: 1, referencia, consentimiento, sistema?, modelo?, texto_referencia?}"
            )
        );
        assert_eq!(
            rechazo(json!({"version_contrato": true, "consentimiento": "autorizada"})),
            Some("referencia")
        );
        assert_eq!(
            rechazo(json!({"version_contrato": 1, "consentimiento": "otra"})),
            Some("consentimiento")
        );
        assert_eq!(rechazo(base(json!({"sistema": ""}))), Some("referencia"));
        assert_eq!(
            rechazo(base(json!({"sistema": "hola"}))),
            Some("original"),
            "patrones de contenido"
        );
        assert_eq!(
            rechazo(base(json!({"sistema": "ñ".repeat(2500)}))),
            Some("original"),
            "hasta 2000 caracteres"
        );
        assert_eq!(
            rechazo(base(json!({"sistema": "ñ".repeat(4001)}))),
            Some(TEXTO_SISTEMA)
        );
        assert_eq!(rechazo(base(json!({"sistema": null}))), Some(TEXTO_SISTEMA));
        assert_eq!(rechazo(base(json!({"sistema": 5}))), Some(TEXTO_SISTEMA));
        for otro in [json!({"modelo": "fish"}), json!({"texto_referencia": ""})] {
            assert_eq!(rechazo(base(otro)), Some("original"), "otro modelo");
        }
        assert_eq!(
            rechazo(json!({"version_contrato": 2, "modelo": "sherry", "voz": "clara"})),
            Some("original"),
            "Sherry valida lo suyo"
        );
    }

    #[test]
    fn el_contrato_admite_lo_que_python_iguala_a_uno() {
        for valor in [json!(1), json!(1.0), json!(true)] {
            assert!(json_py::igual_a_uno(Some(&valor)), "{valor}");
        }
        for valor in [
            json!(2),
            json!(0),
            json!(false),
            json!("1"),
            json!(null),
            json!([1]),
            json!(1.5),
        ] {
            assert!(!json_py::igual_a_uno(Some(&valor)), "{valor}");
        }
        assert!(!json_py::igual_a_uno(None));
        assert!(matches!(
            chat_vlm(&campos([("version_contrato", json!(true))])),
            Err(Fallo::Original)
        ));
        let rechazo = chat_vlm(&Map::new()).ok().unwrap_or_default();
        assert_eq!(rechazo["error"]["mensaje"], "version_contrato: 1");
    }

    #[test]
    fn el_audio_se_reconoce_por_sus_primeros_bytes() {
        let carpeta = std::env::temp_dir().join(format!("brida-servicios-{}", std::process::id()));
        fs::create_dir_all(&carpeta).ok();
        let probar = |nombre: &str, bytes: &[u8]| {
            let ruta = carpeta.join(nombre);
            fs::write(&ruta, bytes).ok();
            es_audio(&ruta).ok()
        };
        assert_eq!(probar("a.wav", b"RIFF\0\0\0\0WAVEfmt "), Some(true));
        assert_eq!(probar("a.flac", b"fLaC\0"), Some(true));
        assert_eq!(probar("a.mp3", b"ID3\x04"), Some(true));
        assert_eq!(probar("b.mp3", &[0xFF, 0xFB, 0x90]), Some(true));
        assert_eq!(
            probar("c.mp3", &[0xFF, 0xF9]),
            Some(false),
            "capa reservada"
        );
        assert_eq!(probar("d.mp3", &[0xFF]), Some(false));
        assert_eq!(probar("x.wav", b"RIFF\0\0\0\0WAVX"), Some(false));
        assert_eq!(probar("vacio", b""), Some(false));
        fs::remove_dir_all(&carpeta).ok();
    }

    #[test]
    fn la_referencia_es_un_audio_bajo_las_generaciones() {
        let base = std::env::temp_dir().join(format!("brida-referencia-{}", std::process::id()));
        let generaciones = base.join("gen");
        fs::create_dir_all(generaciones.join("sub")).ok();
        let escribir = |nombre: &str, bytes: &[u8]| {
            let ruta = base.join(nombre);
            fs::write(&ruta, bytes).ok();
            ruta.to_string_lossy().into_owned()
        };
        let wav = escribir("gen/sub/a.wav", b"RIFF\0\0\0\0WAVE");
        let fuera = escribir("a.wav", b"RIFF\0\0\0\0WAVE");
        let texto = escribir("gen/b.wav", b"hola");
        let vacio = escribir("gen/c.wav", b"");
        let raiz = generaciones.to_string_lossy().into_owned();
        let valida = |ruta: &str| referencia_valida(ruta, &raiz).ok();
        assert_eq!(valida(&wav), Some(true));
        assert_eq!(
            valida(&format!("{raiz}/sub/../sub/a.wav")),
            Some(true),
            "se resuelve"
        );
        assert_eq!(valida(&fuera), Some(false), "fuera de las generaciones");
        assert_eq!(valida(&texto), Some(false), "no es audio");
        assert_eq!(valida(&vacio), Some(false), "vacío");
        assert_eq!(valida(&raiz), Some(false), "una carpeta");
        assert_eq!(
            valida(&format!("{raiz}/nada.wav")),
            Some(false),
            "no existe"
        );
        assert_eq!(valida(&format!("{wav}/x")), Some(false), "bajo un archivo");
        assert_eq!(
            referencia_valida(&wav, &format!("{raiz}-no")).ok(),
            Some(false),
            "sin generaciones"
        );
        fs::remove_dir_all(&base).ok();
    }
}
