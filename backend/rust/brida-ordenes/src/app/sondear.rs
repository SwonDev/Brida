//! `modelos-control sondear --json-stdin` (`sondas.sondear`): comprueba con tres peticiones
//! cortas si el modelo cargado llama herramientas, separa el razonamiento y devuelve JSON
//! estructurado. Con el modelo ya cargado va directa a su backend; cargarlo solo para la sonda
//! (`«cargar»: true`) es del original.

use std::io::Read as _;
use std::process::ExitCode;
use std::sync::LazyLock;
use std::time::{Duration, Instant};

use brida_nucleo::estado::Fallo;
use brida_nucleo::{RutasBrida, json_py};
use regex::Regex;
use serde_json::{Map, Value, json};

use super::sondas::{self, Cargado, cargado};
use super::{Respuesta, arrancar, cabecera, error, responder};
use crate::http_local::{self, Peticion};
use crate::modelos_control::servidores;
use crate::py;

/// El plazo de cada petición al backend (`_pedir(…, timeout=300)`).
const PLAZO_SONDA: Duration = Duration::from_mins(5);

/// `_THINK`: las marcas de razonamiento dentro del contenido. Con `re.I`, Python iguala también
/// la `i` con `İ` y `ı`, que la `(?i)` de `regex` no pliega.
static RE_THINK: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"(?i)</?th[iİı]nk>|<\|channel\|>analys[iİı]s|<reason[iİı]ng>")
        .unwrap_or_else(|e| unreachable!("patrón fijo inválido: {e}"))
});

/// Las vallas de Markdown alrededor del JSON (`^```(?:json)?\s*|\s*```$`); el `\s` de Python
/// incluye `\x1c`-`\x1f`.
static RE_VALLA: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"\A```(?:json)?[\s\x1c-\x1f]*|[\s\x1c-\x1f]*```\z")
        .unwrap_or_else(|e| unreachable!("patrón fijo inválido: {e}"))
});

/// Responde `sondear --json-stdin` o declina (`None`). Otra forma la rechaza el despacho del
/// original con su error genérico; se le deja a él.
pub(super) fn ejecutar(argumentos: &[String]) -> Option<ExitCode> {
    if argumentos.get(1..) != Some(&["--json-stdin".to_owned()][..]) {
        return None;
    }
    let rutas = arrancar(argumentos)?;
    let respuesta = sondear(&rutas);
    responder(&rutas, respuesta)
}

fn sondear(rutas: &RutasBrida) -> Respuesta {
    let entrada = match sondas::leer_entrada() {
        Ok(entrada) => entrada,
        Err(respuesta) => return respuesta,
    };
    let validado = sondas::ident(&entrada).and_then(|i| Ok((i, sondas::motor(&entrada)?)));
    let (ident, pedido) = match validado {
        Ok(validado) => validado,
        Err(mensaje) => return Ok(error("entrada", mensaje, None)),
    };
    let catalogo = servidores::catalogo(rutas).ok_or(Fallo::Original)?;
    let spec = catalogo.get(&ident);
    if !json_py::verdadero(spec) {
        let mensaje = format!("«{ident}» no está en el catálogo");
        return Ok(error("modelo", &mensaje, None));
    }
    let Some(Value::Object(spec)) = spec else {
        return Err(Fallo::excepcion());
    };
    let del_catalogo = spec.get("motor").cloned().unwrap_or(Value::Null);
    let motor = pedido.map_or_else(|| del_catalogo.clone(), Value::from);
    if motor != del_catalogo {
        // Otro motor del modelo nunca está cargado aquí: solo se valida la variante.
        if let Some(respuesta) = variante(spec, &ident, &motor)? {
            return Ok(respuesta);
        }
        return no_cargado(&entrada, &ident, &motor);
    }
    let inicio = Instant::now();
    let Some(ya) = cargado(rutas, &ident)? else {
        return no_cargado(&entrada, &ident, &motor);
    };
    if sondas::trabajando(rutas, &ident)? != Some(false) {
        let motivo =
            "el modelo está respondiendo a alguien; la comprobación espera a que quede libre";
        return Ok(aviso("ocupado", &ident, &motor, motivo));
    }
    let pruebas = match pruebas(rutas, &ident, &ya, spec)? {
        Ok(pruebas) => pruebas,
        Err(motivo) => return Ok(error("interrumpida", &motivo, None)),
    };
    let mut respuesta = cabecera("ok", Value::Null);
    respuesta.insert("modelo".to_owned(), Value::from(ident));
    respuesta.insert("motor".to_owned(), motor);
    respuesta.insert("cargado_para_la_sonda".to_owned(), Value::Bool(false));
    respuesta.insert("carga_s".to_owned(), Value::Null);
    respuesta.insert("pruebas".to_owned(), Value::Object(pruebas));
    let duracion = json_py::redondear(inicio.elapsed().as_secs_f64(), 1);
    respuesta.insert("duracion_s".to_owned(), Value::from(duracion));
    Ok(respuesta)
}

/// `motor not in spec["motores"]` y `{**spec, **spec["motores"][motor]}`: la respuesta de error si
/// el modelo no tiene ese motor.
fn variante(
    spec: &Map<String, Value>,
    ident: &str,
    motor: &Value,
) -> Result<Option<Map<String, Value>>, Fallo> {
    // El motor pedido es siempre texto: sin pedido, el del catálogo coincide consigo mismo.
    let Value::String(nombre) = motor else {
        return Err(Fallo::Original);
    };
    let sin_motor = || {
        let mensaje = format!("«{ident}» no tiene el motor «{nombre}»");
        Ok(Some(error("motor", &mensaje, None)))
    };
    match spec.get("motores") {
        motores if !json_py::verdadero(motores) => sin_motor(),
        Some(Value::Object(motores)) => match motores.get(nombre) {
            None => sin_motor(),
            Some(Value::Object(_)) => Ok(None),
            // Mezclar lo que no es un dict lanza.
            Some(_) => Err(Fallo::excepcion()),
        },
        // `in` sobre una lista o un texto: del original.
        _ => Err(Fallo::Original),
    }
}

/// Sin el modelo cargado: el aviso, o el original si hay que cargarlo para la sonda.
fn no_cargado(entrada: &Map<String, Value>, ident: &str, motor: &Value) -> Respuesta {
    if entrada.get("cargar") != Some(&Value::Bool(true)) {
        let motivo = "no está cargado: con «cargar»: true se carga solo para la comprobación y luego se quita de la memoria";
        return Ok(aviso("no_cargado", ident, motor, motivo));
    }
    Err(Fallo::Original)
}

/// `_respuesta(estado, None, modelo=…, motor=…, motivo=…)`.
fn aviso(estado: &str, ident: &str, motor: &Value, motivo: &str) -> Map<String, Value> {
    let mut m = cabecera(estado, Value::Null);
    m.insert("modelo".to_owned(), Value::from(ident));
    m.insert("motor".to_owned(), motor.clone());
    m.insert("motivo".to_owned(), Value::from(motivo));
    m
}

/// Una sonda: lo que mide, o lo que lanzaría el original.
type Sonda = fn(&Cargado, &Map<String, Value>) -> Result<Map<String, Value>, Fallo>;

/// `_pruebas`: las tres sondas; tras cada una se comprueba que el backend sigue sirviendo el modelo
/// y que respondió. `Ok(Err(motivo))` si se interrumpe.
fn pruebas(
    rutas: &RutasBrida,
    ident: &str,
    ya: &Cargado,
    spec: &Map<String, Value>,
) -> Result<Result<Map<String, Value>, String>, Fallo> {
    let sondas: [(&str, Sonda); 3] = [
        ("herramientas", herramientas),
        ("razonamiento", razonamiento),
        ("estructurada", estructurada),
    ];
    let mut res = Map::new();
    for (nombre, sonda) in sondas {
        let resultado = sonda(ya, spec)?;
        let sin_conexion = resultado.get("http").and_then(Value::as_u64) == Some(0);
        res.insert(nombre.to_owned(), Value::Object(resultado));
        if cargado(rutas, ident)?.as_ref() != Some(ya) {
            return Ok(Err(
                "el modelo dejó de estar cargado durante la comprobación".to_owned(),
            ));
        }
        if sin_conexion {
            return Ok(Err(format!(
                "el motor no respondió en la comprobación «{nombre}»"
            )));
        }
    }
    Ok(Ok(res))
}

/// El cuerpo de una sonda: el modelo servido, temperatura 0, el tope y un mensaje del usuario, con
/// el razonamiento traducido.
fn base(
    ya: &Cargado,
    spec: &Map<String, Value>,
    max_tokens: i64,
    extra: &[(&str, Value)],
    pregunta: &str,
    nivel: &str,
) -> Result<Map<String, Value>, Fallo> {
    let mut cuerpo = Map::new();
    cuerpo.insert("model".to_owned(), ya.modelo_servido.clone());
    cuerpo.insert("temperature".to_owned(), Value::from(0));
    cuerpo.insert("max_tokens".to_owned(), Value::from(max_tokens));
    for (clave, valor) in extra {
        cuerpo.insert((*clave).to_owned(), valor.clone());
    }
    cuerpo.insert(
        "messages".to_owned(),
        json!([{"role": "user", "content": pregunta}]),
    );
    sondas::con_razonamiento(&mut cuerpo, spec, Some(Value::from(nivel)))?;
    Ok(cuerpo)
}

/// Herramientas: si llama a `obtener_hora` con argumentos JSON.
fn herramientas(ya: &Cargado, spec: &Map<String, Value>) -> Result<Map<String, Value>, Fallo> {
    let herramienta = json!({"type": "function", "function": {
        "name": "obtener_hora", "description": "Devuelve la hora actual de una ciudad.",
        "parameters": {"type": "object", "properties": {"ciudad": {"type": "string"}}, "required": ["ciudad"]}}});
    let extra = [
        ("tools", Value::Array(vec![herramienta])),
        ("tool_choice", Value::from("auto")),
    ];
    let pregunta = "¿Qué hora es en Madrid? Usa la herramienta obtener_hora.";
    let cuerpo = base(ya, spec, 1024, &extra, pregunta, "low")?;
    let (codigo, resp) = pedir(ya.puerto, &cuerpo);
    if codigo != 200 {
        return Ok(objeto(
            json!({"ok": false, "formato": "error", "http": codigo}),
        ));
    }
    let (msg, fin) = mensaje(&resp)?;
    let llamadas = msg.get("tool_calls");
    if json_py::verdadero(llamadas) {
        let Some(Value::Array(llamadas)) = llamadas else {
            return Err(Fallo::excepcion());
        };
        let funcion = match &llamadas[0] {
            llamada if !json_py::verdadero(Some(llamada)) => Map::new(),
            Value::Object(llamada) => match llamada.get("function") {
                f if !json_py::verdadero(f) => Map::new(),
                Some(Value::Object(f)) => f.clone(),
                _ => return Err(Fallo::excepcion()),
            },
            _ => return Err(Fallo::excepcion()),
        };
        let nombre = funcion.get("name").and_then(Value::as_str) == Some("obtener_hora");
        let argumentos = argumentos_validos(funcion.get("arguments"));
        return Ok(objeto(json!({
            "ok": nombre && argumentos, "formato": "tool_calls", "nombre_correcto": nombre,
            "argumentos_json": argumentos, "llamadas": llamadas.len(), "finish_reason": fin,
        })));
    }
    // `"obtener_hora" in texto`, sea texto, lista u objeto.
    let con_llamada = match msg.get("content") {
        texto if !json_py::verdadero(texto) => false,
        Some(Value::String(texto)) => texto.contains("obtener_hora"),
        Some(Value::Array(lista)) => lista.contains(&Value::from("obtener_hora")),
        Some(Value::Object(m)) => m.contains_key("obtener_hora"),
        _ => return Err(Fallo::excepcion()),
    };
    let formato = if con_llamada {
        "texto_con_llamada"
    } else {
        "sin_llamada"
    };
    Ok(objeto(json!({
        "ok": false, "formato": formato, "nombre_correcto": false, "argumentos_json": false,
        "llamadas": 0, "finish_reason": fin,
    })))
}

/// `json.loads(arguments)` es un objeto con `ciudad` de texto. Lo que no es texto o no se lee no
/// vale; lo que solo lee Python, tampoco.
fn argumentos_validos(argumentos: Option<&Value>) -> bool {
    let Some(Value::String(texto)) = argumentos else {
        return false;
    };
    matches!(
        json_py::cargar(texto),
        Ok(Some(Value::Object(args))) if matches!(args.get("ciudad"), Some(Value::String(_)))
    )
}

/// Razonamiento: si separa lo que piensa, en un campo propio o con marcas en el contenido.
fn razonamiento(ya: &Cargado, spec: &Map<String, Value>) -> Result<Map<String, Value>, Fallo> {
    let pregunta = "¿Cuánto es 17 × 23? Responde solo con el número.";
    let cuerpo = base(ya, spec, 1536, &[], pregunta, "high")?;
    let (codigo, resp) = pedir(ya.puerto, &cuerpo);
    if codigo != 200 {
        return Ok(objeto(json!({"ok": false, "http": codigo})));
    }
    let (msg, fin) = mensaje(&resp)?;
    let contenido = contenido(&msg)?;
    let campo = ["reasoning_content", "reasoning", "thinking"]
        .into_iter()
        .find(|k| json_py::verdadero(msg.get(*k)));
    let marca = RE_THINK.find(contenido).map(|m| m.as_str());
    let visible = sin_marcas(contenido);
    let plantilla = match spec.get("razonamiento_plantilla") {
        Some(Value::Object(p)) => p.get("clave").cloned().unwrap_or(Value::Null),
        _ => Value::Null,
    };
    Ok(objeto(json!({
        "ok": campo.is_some() || marca.is_some(), "campo_separado": campo,
        "en_contenido": marca.is_some(), "etiqueta": marca, "plantilla": plantilla,
        "respuesta_correcta": visible.contains("391"), "finish_reason": fin,
    })))
}

/// Estructurada: si devuelve el objeto pedido con `json_schema` o, si no lo acepta, con
/// `json_object`.
fn estructurada(ya: &Cargado, spec: &Map<String, Value>) -> Result<Map<String, Value>, Fallo> {
    let pregunta = "Devuelve un objeto JSON con color «azul» y numero 7, sin nada más.";
    let base = base(ya, spec, 1024, &[], pregunta, "low")?;
    let esquema = json!({"type": "object", "properties": {"color": {"type": "string"}, "numero": {"type": "integer"}},
                         "required": ["color", "numero"], "additionalProperties": false});
    let formatos = [
        (
            "json_schema",
            json!({"type": "json_schema", "json_schema": {"name": "sonda", "strict": true, "schema": esquema}}),
        ),
        ("json_object", json!({"type": "json_object"})),
    ];
    let mut codigo = 0;
    for (modo, formato) in formatos {
        let mut cuerpo = base.clone();
        cuerpo.insert("response_format".to_owned(), formato);
        let resp;
        (codigo, resp) = pedir(ya.puerto, &cuerpo);
        if codigo != 200 {
            continue;
        }
        let (msg, fin) = mensaje(&resp)?;
        let texto = sin_marcas(contenido(&msg)?);
        let texto = RE_VALLA.replace_all(texto.trim_matches(py::espacio), "");
        let valido = matches!(
            json_py::cargar(&texto),
            Ok(Some(Value::Object(obj)))
                if matches!(obj.get("color"), Some(Value::String(_)))
                    && obj.get("numero").is_some_and(|n| n.is_i64() || n.is_u64())
        );
        return Ok(objeto(json!({
            "ok": valido, "modo": modo, "json_valido": valido, "finish_reason": fin,
        })));
    }
    Ok(objeto(
        json!({"ok": false, "modo": null, "json_valido": false, "http": codigo}),
    ))
}

/// `msg.get("content") or ""`, que tiene que ser texto para buscar en él.
fn contenido(msg: &Map<String, Value>) -> Result<&str, Fallo> {
    match msg.get("content") {
        texto if !json_py::verdadero(texto) => Ok(""),
        Some(Value::String(texto)) => Ok(texto),
        _ => Err(Fallo::excepcion()),
    }
}

/// `_THINK.sub("", contenido.split("</think>")[-1])`: lo que queda a la vista.
fn sin_marcas(contenido: &str) -> String {
    let ultimo = contenido.rsplit("</think>").next().unwrap_or_default();
    RE_THINK.replace_all(ultimo, "").into_owned()
}

/// `_mensaje(resp)`: el mensaje de la primera elección y su `finish_reason`.
fn mensaje(resp: &Value) -> Result<(Map<String, Value>, Value), Fallo> {
    let Value::Object(resp) = resp else {
        return Err(Fallo::excepcion());
    };
    let eleccion = match resp.get("choices") {
        lista if !json_py::verdadero(lista) => return Ok((Map::new(), Value::Null)),
        Some(Value::Array(lista)) => match &lista[0] {
            Value::Object(eleccion) => eleccion,
            _ => return Err(Fallo::excepcion()),
        },
        _ => return Err(Fallo::excepcion()),
    };
    let msg = match eleccion.get("message") {
        m if !json_py::verdadero(m) => Map::new(),
        Some(Value::Object(m)) => m.clone(),
        _ => return Err(Fallo::excepcion()),
    };
    let fin = eleccion
        .get("finish_reason")
        .cloned()
        .unwrap_or(Value::Null);
    Ok((msg, fin))
}

/// `_pedir(puerto, cuerpo)`: el código y el JSON de la respuesta; `(código, {})` con un error
/// HTTP y `(0, {})` si no responde o lo que responde no es JSON.
fn pedir(puerto: i64, cuerpo: &Map<String, Value>) -> (u16, Value) {
    let sin_respuesta = || (0, Value::Object(Map::new()));
    let Ok(puerto) = u16::try_from(puerto) else {
        return sin_respuesta();
    };
    let datos = json_py::a_ascii(&json_py::volcar(&Value::Object(cuerpo.clone())));
    let peticion = Peticion {
        metodo: "POST",
        ruta: "/v1/chat/completions",
        plazo: PLAZO_SONDA,
        cabeceras: &[("Content-Type", "application/json")],
        cuerpo: datos.as_bytes(),
    };
    let Some((codigo, mut flujo)) = http_local::abrir(puerto, &peticion) else {
        return sin_respuesta();
    };
    let mut bytes = Vec::new();
    let leido = flujo.read_to_end(&mut bytes);
    if !(200..300).contains(&codigo) {
        return (codigo, Value::Object(Map::new()));
    }
    // `json.load` de los bytes se salta el BOM de UTF-8.
    let bytes = bytes.strip_prefix(b"\xef\xbb\xbf").unwrap_or(&bytes);
    match (leido, std::str::from_utf8(bytes)) {
        (Ok(_), Ok(texto)) => match json_py::cargar(texto) {
            Ok(Some(valor)) => (codigo, valor),
            _ => sin_respuesta(),
        },
        _ => sin_respuesta(),
    }
}

fn objeto(valor: Value) -> Map<String, Value> {
    match valor {
        Value::Object(m) => m,
        _ => unreachable!("las sondas responden objetos"),
    }
}
