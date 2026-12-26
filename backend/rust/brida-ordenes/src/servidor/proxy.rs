//! `Handler._proxy(metodo)`: las rutas `/v1/` que no son el chat van al servidor de su modelo, y su
//! respuesta se devuelve tal cual.
//!
//! - Sin modalidad, al backend de la instancia tras asegurar el modelo ([`chat::asegurar_chat`]), o, con
//!   servidor dedicado (`compartido`, motor `externo` o LM Studio), a su puerto tras comprobar que
//!   responde, sin tocar el backend de la instancia ([`Dedicado`]).
//! - Con modalidad, a su servidor compartido, sin asegurar nada ni tocar el backend: solo las rutas
//!   de su lista blanca, nunca un parámetro de archivo en el `GET` de la música, y solo si su ruta
//!   de salud responde 200.
//!
//! El reenvío es un cliente HTTP mínimo que habla como `urllib` con el `opener` del puente: cierra la
//! conexión, pone la clave del puerto ([`claves_motor`]) y lee la respuesta como `http.client`. Solo va
//! a `127.0.0.1`. El `model` de un `multipart` se lee en su forma estricta ([`multipart`]), y una
//! clonación de voz con `ref_audio` necesita la carpeta permitida y el consentimiento ([`clonacion`]).
//! Las redirecciones (que `urllib` sigue) no se siguen aquí.

mod clonacion;
mod multipart;

use std::collections::HashSet;
use std::io::{BufRead, BufReader, Read as _, Write as _};
use std::net::TcpStream;
use std::sync::atomic::AtomicBool;
use std::time::{Duration, Instant};

use brida_nucleo::{idioma, json_py};
use serde_json::{Map, Value, json};

use super::chat::{self, uso, vigia};
use super::cuerpo;
use super::dedicado::{Dedicado, Dedicados, Identidad, Quien};
use super::gestor::{Fallo, Gestor, sin_portar_salvo_dedicado};
use super::http::{self, LINEA_MAXIMA, Peticion, Respuesta};
use super::liberar::{primero, ruta_salud};
use super::motivo;
use super::simulado::{Entero, int_py};
use super::turno::{Turno, tokens_estimados};
use crate::http_local::{self, Contacto};
use crate::{claves_motor, cuerpo_http};

/// El `timeout` del reenvío.
const PLAZO: Duration = Duration::from_mins(15);

/// `_proxy(metodo, crudo)`, con el método de la petición: un `POST` reenvía su cuerpo.
pub(super) fn proxy(
    gestor: &Gestor,
    (peticion, mut crudo): (&Peticion, Vec<u8>),
    respuesta: &mut Respuesta<'_>,
) -> Result<(), Fallo> {
    let tipo = peticion.cabecera("Content-Type").unwrap_or_default();
    let formulario = es_formulario(tipo, &crudo);
    if formulario && let Some(motivo) = multipart::rechazo(gestor, tipo, &crudo) {
        // Antes que el modelo: si no se puede leer, tampoco se sabe cuál pide.
        error(respuesta, 400, &motivo);
        return Ok(());
    }
    gestor.refrescar()?;
    let catalogo = gestor.catalogo();
    let ident = modelo_de_peticion(&peticion.ruta, tipo, &crudo)?.unwrap_or_default();
    if ident.is_empty() || !catalogo.contains_key(&ident) {
        let ident = if ident.is_empty() { "—" } else { &ident };
        let mensaje = format!("falta «model» o no está en el catálogo: {ident}");
        error(respuesta, 400, &mensaje);
        return Ok(());
    }
    let con_modalidad = catalogo
        .get(&ident)
        .is_some_and(|spec| json_py::verdadero(spec.get("modalidad")));
    if !con_modalidad && !cuerpo::ruta_admitida(&peticion.comando, &peticion.ruta) {
        let ruta: String = peticion.ruta.chars().take(200).collect();
        let motivo = cuerpo::motivo(gestor, "ruta_no_admitida", &[("ruta", &ruta)]);
        error(respuesta, 403, &motivo);
        return Ok(());
    }
    let revisado = if formulario {
        Ok(crudo)
    } else {
        cuerpo::revisar_json(gestor, &ident, crudo)?
    };
    crudo = match revisado {
        Ok(crudo) => crudo,
        Err(motivo) => {
            error(respuesta, 400, &motivo);
            return Ok(());
        }
    };
    let dedicado = match catalogo.get(&ident) {
        Some(Value::Object(spec)) => {
            if json_py::verdadero(spec.get("modalidad")) {
                let datos = (peticion, tipo, crudo.as_slice());
                return por_modalidad((&ident, spec), datos, gestor, respuesta);
            }
            if sin_portar_salvo_dedicado(&Value::Object(spec.clone())) {
                return Err(Fallo::NoPortado(
                    "un puerto_proxy sin proxy_externo o un respaldo que no es un objeto",
                ));
            }
            Dedicado::de_spec(spec)?
        }
        Some(valor) if json_py::verdadero(Some(valor)) => {
            return Err(Fallo::NoPortado("una spec que no es un objeto"));
        }
        _ => None,
    };
    if let Some(motivo) = clonacion::validar(gestor, &peticion.ruta, &crudo)? {
        error(respuesta, 403, &motivo);
        return Ok(());
    }
    let modelo = (ident.as_str(), &catalogo[&ident], dedicado.as_ref());
    uso::registrar_uso(gestor, &ident, respuesta)?;
    let servida = con_turno(modelo, (peticion, tipo, crudo), gestor, respuesta);
    // La respuesta ya está escrita: que no se pueda apuntar no la convierte en un fallo.
    let _ = uso::registrar_uso(gestor, &ident, respuesta);
    servida
}

/// `asegurar_backend(ident)` y `puerto_de_modelo(ident)`: un dedicado solo se comprueba (o se enciende) y la petición va a
/// su puerto, como en el chat. También como él, con otro modelo respondiendo en esta instancia espera su turno, y mientras
/// responde nadie lo apaga.
fn con_turno(
    (ident, spec, dedicado): (&str, &Value, Option<&Dedicado>),
    (peticion, tipo, mut crudo): (&Peticion, &str, Vec<u8>),
    gestor: &Gestor,
    respuesta: &mut Respuesta<'_>,
) -> Result<(), Fallo> {
    let capacidad = match spec {
        Value::Object(spec) => chat::capacidad_kv(spec)?,
        _ => None,
    };
    let compartido = dedicado.map(|_| gestor.dedicados().kv(ident));
    let kv = compartido.as_deref().unwrap_or_else(|| gestor.kv());
    let conviven = dedicado.map_or_else(HashSet::new, |_| Dedicados::conviven(gestor, ident));
    let tokens = (
        capacidad.unwrap_or(chat::SIN_LIMITE),
        tokens_estimados(&crudo),
    );
    let turno = Turno::con_conviven(kv, tokens, ident, conviven);
    let mut turno = Dedicado::sin_esperar_a_que_carguen(dedicado, (gestor, ident), turno);
    if !vigia::esperar_turno(&mut turno, respuesta.cliente(), &AtomicBool::new(false)) {
        // Si no hay motivo, el cliente se fue mientras esperaba.
        if let Some(motivo) = chat::otro_ocupado(gestor, ident, &turno) {
            sin_encender(gestor, ident, &motivo, respuesta);
        }
        return Ok(());
    }
    chat::anotar_espera(gestor, ident, &turno);
    if let Err(motivo) = chat::asegurar_chat(gestor, ident, dedicado, &mut turno)? {
        sin_encender(gestor, ident, &motivo, respuesta);
        return Ok(());
    }
    if spec.get("motor").and_then(Value::as_str) == Some("mlx")
        && !es_formulario(tipo, &crudo)
        && let Some(Value::Object(mut datos)) = json_de(&crudo)?
        && let Some(reescrito) = chat::reapuntar_modelo(&mut datos)
    {
        crudo = reescrito;
    }
    let puerto = dedicado.map_or_else(|| gestor.puerto_backend(), Dedicado::puerto);
    let destino = (puerto, peticion.comando.as_str());
    let cuerpo = (peticion.comando == "POST").then_some(&crudo[..]);
    let recibido = reenviar(destino, &peticion.ruta, tipo, cuerpo)?;
    responder(ident, recibido, respuesta);
    Ok(())
}

/// `modalidades.es_formulario(tipo)`, con cuerpo.
fn es_formulario(tipo: &str, crudo: &[u8]) -> bool {
    !crudo.is_empty() && tipo.starts_with("multipart/form-data")
}

/// La rama de una modalidad `(ident, spec)`.
fn por_modalidad(
    (ident, spec): (&str, &Map<String, Value>),
    (peticion, tipo, crudo): (&Peticion, &str, &[u8]),
    gestor: &Gestor,
    respuesta: &mut Respuesta<'_>,
) -> Result<(), Fallo> {
    let Some(Value::String(modalidad)) = spec.get("modalidad") else {
        return Err(Fallo::NoPortado("una modalidad que no es un texto"));
    };
    let (comando, ruta) = (peticion.comando.as_str(), peticion.ruta.as_str());
    if !ruta_permitida(modalidad, comando, ruta) {
        let mensaje = format!("ruta no permitida para «{ident}» ({modalidad}): {ruta}");
        error(respuesta, 403, &mensaje);
        return Ok(());
    }
    if let Some(motivo) = clonacion::validar(gestor, ruta, crudo)? {
        error(respuesta, 403, &motivo);
        return Ok(());
    }
    let archivo = if modalidad == "musica" && comando == "GET" {
        param_archivo_en(ruta)?
    } else {
        None
    };
    if let Some(param) = archivo {
        let mensaje =
            format!("parámetro de archivo no permitido para «{ident}» ({modalidad}): {param}");
        error(respuesta, 403, &mensaje);
        return Ok(());
    }
    let puerto = puerto_compartido(spec)?;
    if puerto == 0 {
        let mensaje = format!("«{ident}» no declara su puerto compartido");
        sin_encender(gestor, ident, &mensaje, respuesta);
        return Ok(());
    }
    let salud = ruta_salud(spec.get("motor"))
        .map_err(|_| Fallo::NoPortado("un motor que no sirve de clave"))?;
    // `urlopen` con un puerto fuera de rango lanza, y `_salud_puerto` lo toma por «no responde».
    let destino = u16::try_from(puerto).ok().filter(|&p| p != 0);
    // Los servidores de una modalidad no anuncian su modelo: solo se mira si launchd conoce su servicio.
    let identidad = Identidad::de(ident, spec);
    let contesta = destino.map_or(Err(SinDestino::NoResponde), |destino| {
        comprobar(gestor, (ident, destino, salud), &identidad).map(|()| destino)
    });
    let destino = match contesta {
        Ok(destino) => destino,
        Err(motivo) => {
            let clave = match motivo {
                SinDestino::NoResponde => None,
                SinDestino::Ajeno => Some("dedicado_puerto_ajeno"),
                SinDestino::SinComprobar => Some("dedicado_sin_comprobar"),
            };
            let codigo = idioma::resolver(gestor.rutas().entorno());
            let valores = [("modelo", ident), ("puerto", &puerto.to_string())];
            let mensaje = clave.map_or_else(
                || format!("el servidor de «{ident}» (:{puerto}) no responde"),
                |clave| idioma::texto(clave, codigo, &valores),
            );
            sin_encender(gestor, ident, &mensaje, respuesta);
            return Ok(());
        }
    };
    // No espera sitio, pero nadie apaga su servidor a media respuesta.
    let _respondiendo = gestor.respuestas().contar(ident);
    // Deja su hora, pero no una sesión: la app sigue abierta siempre y ninguna modalidad llegaría a descansar.
    uso::marcar_uso(gestor, ident);
    let cuerpo = (comando == "POST").then_some(crudo);
    let recibido = reenviar((destino, comando), ruta, tipo, cuerpo);
    uso::marcar_uso(gestor, ident);
    responder(ident, recibido?, respuesta);
    Ok(())
}

/// Por qué no se le manda nada al servidor de una modalidad.
enum SinDestino {
    NoResponde,
    /// En su puerto contesta otro programa.
    Ajeno,
    /// No se ha podido comprobar quién contesta.
    SinComprobar,
}

/// `_comprobar_modalidad(ident, spec, puerto, ruta)`: si el servidor de `ident` atiende en su puerto y es el suyo. Al que
/// tarda, o del que no se sabe de quién es, se le vuelve a preguntar hasta [`PLAZO_COMPROBAR`].
fn comprobar(
    gestor: &Gestor,
    (ident, puerto, salud): (&str, u16, &str),
    identidad: &Identidad,
) -> Result<(), SinDestino> {
    let fin = Instant::now() + PLAZO_COMPROBAR;
    loop {
        let quien = match http_local::preguntar(puerto, salud, Duration::from_secs(2)) {
            Contacto::Nadie => return Err(SinDestino::NoResponde),
            Contacto::Tarda => None,
            Contacto::Atiende(_) => {
                let dedicados = gestor.dedicados();
                Some(dedicados.quien_contesta(gestor, (ident, puerto), identidad, Some(true)))
            }
        };
        match quien {
            Some(Quien::Suyo) => return Ok(()),
            Some(Quien::Ajeno) => return Err(SinDestino::Ajeno),
            Some(Quien::NoSeSabe) if Instant::now() >= fin => return Err(SinDestino::SinComprobar),
            None if Instant::now() >= fin => return Err(SinDestino::NoResponde),
            _ => std::thread::sleep(Duration::from_millis(500)),
        }
    }
}

/// `PLAZO_COMPROBAR_S`: lo que se insiste al servidor de una modalidad que tarda.
const PLAZO_COMPROBAR: Duration = Duration::from_secs(10);

/// `_sin_encender(ident, motivo)`: el 503 de quien pidió `ident` y no lo tuvo, dicho para la persona.
fn sin_encender(gestor: &Gestor, ident: &str, motivo: &str, respuesta: &mut Respuesta<'_>) {
    let mensaje = motivo::para_la_persona(gestor, ident, motivo);
    error(respuesta, 503, &mensaje);
}

/// La respuesta del servidor tal cual, con su `Content-Type` (o `application/octet-stream`), o el
/// 502 si no respondió.
fn responder(ident: &str, recibido: Result<Recibido, String>, respuesta: &mut Respuesta<'_>) {
    match recibido {
        Ok(Recibido {
            codigo,
            tipo,
            cuerpo,
        }) => {
            let tipo = tipo
                .filter(|t| !t.is_empty())
                .map_or_else(|| b"application/octet-stream".to_vec(), |t| latin1(&t));
            respuesta.enviar(codigo, &tipo, &cuerpo);
        }
        Err(motivo) => {
            let mensaje = format!("el servidor de «{ident}» no responde: {motivo}");
            error(respuesta, 502, &mensaje);
        }
    }
}

/// `modalidades.RUTAS_POR_MODALIDAD` y `ruta_permitida(modalidad, metodo, ruta)`: el método y la
/// ruta, sin la barra final, de la lista blanca de la modalidad.
fn ruta_permitida(modalidad: &str, metodo: &str, ruta: &str) -> bool {
    let permitidas: &[(&str, &str)] = match modalidad {
        "asr" => &[("POST", "/v1/audio/transcriptions")],
        "tts" | "clonacion" => &[("POST", "/v1/audio/speech")],
        "rerank" => &[("POST", "/v1/rerank")],
        "traduccion" | "codigo" | "ocr" | "vlm" => &[("POST", "/v1/chat/completions")],
        "musica" => &[
            ("POST", "/release_task"),
            ("POST", "/query_result"),
            ("GET", "/v1/audio"),
        ],
        _ => &[],
    };
    permitidas.contains(&(metodo, ruta_de(ruta).trim_end_matches('/')))
}

/// `modalidades._PARAMS_ARCHIVO`: los parámetros que nombran un archivo o una carpeta del disco.
const PARAMS_ARCHIVO: [&str; 20] = [
    "path",
    "paths",
    "file",
    "files",
    "archivo",
    "archivos",
    "fichero",
    "ficheros",
    "ruta",
    "rutas",
    "carpeta",
    "carpetas",
    "directorio",
    "source",
    "origin",
    "dest",
    "destination",
    "output",
    "target",
    "salida",
];

/// `modalidades._SUFIJOS_ARCHIVO`.
const SUFIJOS_ARCHIVO: [&str; 11] = [
    "_path",
    "_file",
    "_ruta",
    "_carpeta",
    "_fichero",
    "_archivo",
    "_directorio",
    "_salida",
    "_destino",
    "_origen",
    "_source",
];

/// `modalidades.param_archivo_en(ruta)`: el primer parámetro de la consulta que nombra un archivo.
fn param_archivo_en(ruta: &str) -> Result<Option<String>, Fallo> {
    Ok(consulta(ruta)?
        .into_iter()
        .map(|(nombre, _)| nombre)
        .find(|nombre| {
            let nombre = nombre.to_lowercase();
            PARAMS_ARCHIVO.contains(&nombre.as_str())
                || SUFIJOS_ARCHIVO.iter().any(|s| nombre.ends_with(s))
        }))
}

/// `int(srv.get("puerto") or spec.get("puerto") or 0)`, con `srv = spec.get("compartido") or {}`.
/// Lo que no es un entero (un texto, un decimal) deriva.
fn puerto_compartido(spec: &Map<String, Value>) -> Result<i64, Fallo> {
    let srv = match spec
        .get("compartido")
        .filter(|c| json_py::verdadero(Some(c)))
    {
        None => None,
        Some(Value::Object(srv)) => Some(srv),
        Some(_) => return Err(Fallo::NoPortado("un `compartido` que no es un objeto")),
    };
    match primero(&[srv.and_then(|s| s.get("puerto")), spec.get("puerto")]) {
        None => Ok(0),
        Some(Value::Number(n)) => n
            .as_i64()
            .ok_or(Fallo::NoPortado("un puerto que no es un entero")),
        Some(Value::Bool(_)) => Ok(1),
        Some(_) => Err(Fallo::NoPortado("un puerto que no es un número")),
    }
}

/// `self._json({"error": {"message": mensaje}}, codigo)`.
pub(super) fn error(respuesta: &mut Respuesta<'_>, codigo: u16, mensaje: &str) {
    let cuerpo = json!({"error": {"message": mensaje}});
    respuesta.json(
        codigo,
        json_py::a_ascii(&json_py::volcar(&cuerpo)).as_bytes(),
    );
}

/// `urlsplit(ruta).path`: sin el fragmento ni la consulta.
fn ruta_de(ruta: &str) -> &str {
    let ruta = ruta.split_once('#').map_or(ruta, |(r, _)| r);
    ruta.split_once('?').map_or(ruta, |(r, _)| r)
}

/// `modalidades.modelo_de_peticion(ruta, tipo, cuerpo)`: el `model` del cuerpo (JSON o multipart)
/// o, sin cuerpo, de la consulta.
fn modelo_de_peticion(ruta: &str, tipo: &str, cuerpo: &[u8]) -> Result<Option<String>, Fallo> {
    if cuerpo.is_empty() {
        return modelo_de_consulta(ruta);
    }
    if tipo.starts_with("multipart/form-data") {
        return multipart::modelo(tipo, cuerpo);
    }
    modelo_de_json(cuerpo)
}

/// `parse_qs(urlsplit(ruta).query).get("model")[0]`: el primer `model` con valor.
fn modelo_de_consulta(ruta: &str) -> Result<Option<String>, Fallo> {
    let valor = consulta(ruta)?
        .into_iter()
        .find(|(nombre, _)| nombre == "model")
        .map(|(_, valor)| valor);
    Ok(valor)
}

/// `parse_qsl(urlsplit(ruta).query)`: los pares con `=` y valor, desescapados y en orden. Una
/// consulta que no es ASCII deriva.
fn consulta(ruta: &str) -> Result<Vec<(String, String)>, Fallo> {
    let sin_fragmento = ruta.split_once('#').map_or(ruta, |(r, _)| r);
    let Some((_, consulta)) = sin_fragmento.split_once('?') else {
        return Ok(Vec::new());
    };
    if !consulta.is_ascii() {
        return Err(Fallo::NoPortado("una consulta que no es ASCII"));
    }
    Ok(consulta
        .split('&')
        .filter_map(|par| par.split_once('='))
        .filter(|(_, valor)| !valor.is_empty())
        .map(|(nombre, valor)| (desescapar(nombre), desescapar(valor)))
        .collect())
}

/// `unquote(texto.replace("+", " "))` con UTF-8 y sustitución de lo inválido.
fn desescapar(texto: &str) -> String {
    let bytes = texto.as_bytes();
    let mut salida = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        let hexa = bytes
            .get(i + 1..i + 3)
            .filter(|par| par.iter().all(u8::is_ascii_hexdigit))
            .and_then(|par| std::str::from_utf8(par).ok())
            .and_then(|par| u8::from_str_radix(par, 16).ok());
        match (bytes[i], hexa) {
            (b'%', Some(byte)) => {
                salida.push(byte);
                i += 3;
            }
            (b'+', _) => {
                salida.push(b' ');
                i += 1;
            }
            (byte, _) => {
                salida.push(byte);
                i += 1;
            }
        }
    }
    String::from_utf8_lossy(&salida).into_owned()
}

/// `json.loads(cuerpo).get("model")` si es un texto no vacío.
fn modelo_de_json(cuerpo: &[u8]) -> Result<Option<String>, Fallo> {
    Ok(match json_de(cuerpo)? {
        Some(Value::Object(datos)) => datos
            .get("model")
            .and_then(Value::as_str)
            .filter(|m| !m.is_empty())
            .map(str::to_owned),
        _ => None,
    })
}

/// `json.loads(cuerpo)`, con `None` si lanza `ValueError`. Lo que Python lee y `serde_json` no
/// (UTF-32, `NaN`, sustitutos sueltos, números fuera de rango) deriva.
pub(super) fn json_de(cuerpo: &[u8]) -> Result<Option<Value>, Fallo> {
    let Some(texto) = decodificar_json(cuerpo)? else {
        // `UnicodeDecodeError` es un `ValueError`.
        return Ok(None);
    };
    let texto = texto.as_str();
    match json_py::analizar(texto) {
        Ok(valor) => Ok(Some(valor)),
        Err(fallo) => {
            let mensaje = fallo.to_string();
            let solo_python = ["NaN", "Infinity", "\\u"].iter().any(|t| texto.contains(t))
                || mensaje.contains("number out of range")
                || mensaje.contains("recursion limit");
            if solo_python {
                Err(Fallo::NoPortado("un JSON que solo Python lee"))
            } else {
                Ok(None)
            }
        }
    }
}

/// `json.load` de un archivo abierto como texto UTF-8: `None` si lanza `ValueError` (no es UTF-8,
/// empieza con la marca de orden de bytes o no es JSON). Lo que solo Python lee deriva, como en
/// [`json_de`].
pub(super) fn json_de_texto(bytes: &[u8]) -> Result<Option<Value>, Fallo> {
    // Como texto, `json.loads` no salta la marca ni adivina UTF-16 o UTF-32 por los ceros.
    if std::str::from_utf8(bytes).is_err()
        || bytes.starts_with("\u{feff}".as_bytes())
        || bytes.iter().take(4).any(|b| *b == 0)
    {
        return Ok(None);
    }
    json_de(bytes)
}

/// `json.detect_encoding` y la decodificación con `surrogatepass`: `Ok(None)` si no se decodifica.
fn decodificar_json(cuerpo: &[u8]) -> Result<Option<String>, Fallo> {
    let utf32 = cuerpo.starts_with(&[0, 0, 0xfe, 0xff])
        || cuerpo.starts_with(&[0xff, 0xfe, 0, 0])
        || (cuerpo.len() >= 4
            && ((cuerpo[0] == 0 && cuerpo[1] == 0)
                || (cuerpo[1] == 0 && cuerpo[2] == 0 && cuerpo[3] == 0)));
    if utf32 {
        return Err(Fallo::NoPortado("un cuerpo JSON en UTF-32"));
    }
    let utf16 = |datos: &[u8], grande: bool| -> Result<Option<String>, Fallo> {
        let (pares, sobra) = datos.as_chunks::<2>();
        if !sobra.is_empty() {
            return Ok(None);
        }
        let unidades = pares.iter().map(|par| {
            if grande {
                u16::from_be_bytes(*par)
            } else {
                u16::from_le_bytes(*par)
            }
        });
        char::decode_utf16(unidades)
            .collect::<Result<String, _>>()
            .map(Some)
            .map_err(|_| Fallo::NoPortado("sustitutos sueltos en UTF-16"))
    };
    match cuerpo {
        [0xff, 0xfe, resto @ ..] => utf16(resto, false),
        [0xfe, 0xff, resto @ ..] => utf16(resto, true),
        [0xef, 0xbb, 0xbf, resto @ ..] => utf8(resto),
        [0, _, _, _, ..] | [0, _] => utf16(cuerpo, true),
        [_, 0, _, _, ..] | [_, 0] => utf16(cuerpo, false),
        _ => utf8(cuerpo),
    }
}

/// UTF-8 con `surrogatepass`: los sustitutos codificados no los lee Rust.
fn utf8(datos: &[u8]) -> Result<Option<String>, Fallo> {
    match std::str::from_utf8(datos) {
        Ok(texto) => Ok(Some(texto.to_owned())),
        Err(_) if datos.windows(2).any(|par| par[0] == 0xed && par[1] >= 0xa0) => {
            Err(Fallo::NoPortado("sustitutos codificados en UTF-8"))
        }
        Err(_) => Ok(None),
    }
}

/// La respuesta del backend: el código, su primer `Content-Type` y el cuerpo.
struct Recibido {
    codigo: u16,
    tipo: Option<String>,
    cuerpo: Vec<u8>,
}

/// Lo que `urlopen` devuelve o lanza: `Ok(Err(texto))` es un `OSError` (el proxy responde 502).
type Reenvio = Result<Result<Recibido, String>, Fallo>;

/// `urlopen(Request(url, data, method, headers={"Content-Type": tipo}), timeout=900)`.
fn reenviar(
    (puerto, metodo): (u16, &str),
    ruta: &str,
    tipo: &str,
    cuerpo: Option<&[u8]>,
) -> Reenvio {
    let envio = Envio {
        destino: (puerto, metodo),
        ruta,
        tipo,
        cuerpo,
        plazo: PLAZO,
    };
    match enviar(&envio)? {
        Ok(flujo) => leer_respuesta(&mut BufReader::new(flujo)),
        Err(motivo) => Ok(Err(motivo)),
    }
}

/// Una petición de `urlopen` a `127.0.0.1`.
struct Envio<'a> {
    /// El puerto y el método.
    destino: (u16, &'a str),
    ruta: &'a str,
    /// `Content-Type`; vacío, sin él (o el de JSON si hay cuerpo).
    tipo: &'a str,
    cuerpo: Option<&'a [u8]>,
    plazo: Duration,
}

/// Conecta y manda la petición como `urllib` con el `opener` del puente: `Ok(Err(texto))` es el
/// `URLError` de no poder conectar o enviar.
fn enviar(envio: &Envio<'_>) -> Result<Result<TcpStream, String>, Fallo> {
    let (puerto, metodo) = envio.destino;
    // `Request` quita el fragmento; `http.client` rechaza los controles y lo que no es ASCII.
    let ruta = envio.ruta.rsplit_once('#').map_or(envio.ruta, |(r, _)| r);
    if ruta
        .chars()
        .any(|c| c <= ' ' || c == '\u{7f}' || !c.is_ascii())
    {
        return Err(Fallo::Lanza(format!("InvalidURL: {ruta}")));
    }
    let mut flujo = match TcpStream::connect(("127.0.0.1", puerto)) {
        Ok(flujo) => flujo,
        Err(e) => return Ok(Err(format!("<urlopen error {}>", errno_py(&e)))),
    };
    let _ = flujo.set_read_timeout(Some(envio.plazo));
    let _ = flujo.set_write_timeout(Some(envio.plazo));
    let mut datos =
        format!("{metodo} {ruta} HTTP/1.1\r\nAccept-Encoding: identity\r\n").into_bytes();
    let tipo = match (envio.tipo, envio.cuerpo) {
        ("", Some(_)) => "application/json",
        (tipo, _) => tipo,
    };
    if !tipo.is_empty() {
        datos.extend_from_slice(b"Content-Type: ");
        datos.extend(latin1(tipo));
        datos.extend_from_slice(b"\r\n");
    }
    if let Some(cuerpo) = envio.cuerpo {
        let _ = write!(datos, "Content-Length: {}\r\n", cuerpo.len());
    }
    let _ = write!(datos, "Host: 127.0.0.1:{puerto}\r\n");
    if let Some(token) = claves_motor::leer(puerto) {
        datos.extend_from_slice(b"Authorization: Bearer ");
        datos.extend(latin1(&token));
        datos.extend_from_slice(b"\r\n");
    }
    datos.extend_from_slice(b"Connection: close\r\n\r\n");
    datos.extend_from_slice(envio.cuerpo.unwrap_or_default());
    if let Err(e) = flujo.write_all(&datos) {
        return Ok(Err(format!("<urlopen error {}>", errno_py(&e))));
    }
    Ok(Ok(flujo))
}

/// `HTTPConnection("127.0.0.1", puerto, timeout=plazo).connect()`: `Err(str(e))` si no conecta.
pub(super) fn conectar(puerto: u16, plazo: Duration) -> Result<TcpStream, String> {
    let flujo = TcpStream::connect(("127.0.0.1", puerto)).map_err(|e| errno_py(&e))?;
    let _ = flujo.set_read_timeout(Some(plazo));
    let _ = flujo.set_write_timeout(Some(plazo));
    Ok(flujo)
}

/// `conexion.request("POST", ruta, body=cuerpo, headers={"Content-Type": "application/json",
/// "Authorization": …})` de `http.client`: `Host`, `Accept-Encoding`, `Content-Length` y esas dos,
/// sin `Connection: close`, y el cuerpo en el mismo envío. La autorización es el token del puente
/// del puerto o, sin él, la de la petición. `Ok(Err(str(e)))` si no se pudo enviar.
pub(super) fn pedir_json(
    flujo: &TcpStream,
    (puerto, ruta): (u16, &str),
    cuerpo: &[u8],
    autorizacion: &str,
) -> Result<Result<(), String>, Fallo> {
    // `putrequest` rechaza los controles y el espacio (`InvalidURL`) y lo que no es ASCII
    // (`UnicodeEncodeError`): el relay los trataría como un backend caído.
    if ruta
        .chars()
        .any(|c| c <= ' ' || c == '\u{7f}' || !c.is_ascii())
    {
        return Err(Fallo::NoPortado("una ruta que http.client no envía"));
    }
    let ruta = if ruta.is_empty() { "/" } else { ruta };
    let token = claves_motor::leer(puerto).map(|t| format!("Bearer {t}"));
    let mut datos = format!(
        "POST {ruta} HTTP/1.1\r\nHost: 127.0.0.1:{puerto}\r\nAccept-Encoding: identity\r\n\
         Content-Length: {}\r\nContent-Type: application/json\r\nAuthorization: ",
        cuerpo.len()
    )
    .into_bytes();
    datos.extend(latin1(token.as_deref().unwrap_or(autorizacion)));
    datos.extend_from_slice(b"\r\n\r\n");
    datos.extend_from_slice(cuerpo);
    let mut flujo = flujo;
    Ok(flujo.write_all(&datos).map_err(|e| errno_py(&e)))
}

/// Cómo llega el cuerpo de una respuesta.
pub(super) enum Cuerpo {
    Trozos,
    Largo(u64),
    HastaElCierre,
}

/// La línea de estado y las cabeceras de una respuesta.
pub(super) struct Inicio {
    pub(super) codigo: u16,
    pub(super) cabeceras: Vec<(String, String)>,
    pub(super) cuerpo: Cuerpo,
}

impl Inicio {
    fn cabecera(&self, nombre: &str) -> Option<&str> {
        self.cabeceras
            .iter()
            .find(|(n, _)| n.eq_ignore_ascii_case(nombre))
            .map(|(_, v)| v.as_str())
    }
}

/// `HTTPResponse.begin()` y `read()`: la respuesta entera.
fn leer_respuesta(lector: &mut impl BufRead) -> Reenvio {
    let inicio = match leer_inicio(lector)? {
        Ok(inicio) => inicio,
        Err(motivo) => return Ok(Err(motivo)),
    };
    if matches!(inicio.codigo, 301 | 302 | 303 | 307 | 308) {
        return Err(Fallo::NoPortado("una redirección del backend"));
    }
    let tipo = inicio.cabecera("content-type").map(str::to_owned);
    let cuerpo = match leer_cuerpo(lector, &inicio.cuerpo)? {
        Ok(cuerpo) => cuerpo,
        Err(motivo) => return Ok(Err(motivo)),
    };
    Ok(Ok(Recibido {
        codigo: inicio.codigo,
        tipo,
        cuerpo,
    }))
}

/// `HTTPResponse.read()`: el cuerpo entero; `Ok(Err(texto))` si falló el socket.
pub(super) fn leer_cuerpo(
    lector: &mut impl BufRead,
    forma: &Cuerpo,
) -> Result<Result<Vec<u8>, String>, Fallo> {
    let lanza = |motivo: &str| Fallo::Lanza(format!("http.client: {motivo}"));
    let mut cuerpo = Vec::new();
    match forma {
        Cuerpo::Trozos => {
            return Ok(Ok(
                leer_chunked(lector).map_err(|()| lanza("IncompleteRead"))?
            ));
        }
        Cuerpo::HastaElCierre => {
            if let Err(e) = lector.read_to_end(&mut cuerpo) {
                return Ok(Err(errno_py(&e)));
            }
        }
        Cuerpo::Largo(largo) => {
            if let Err(e) = lector.take(*largo).read_to_end(&mut cuerpo) {
                return Ok(Err(errno_py(&e)));
            }
            if u64::try_from(cuerpo.len()).ok() != Some(*largo) {
                return Err(lanza("IncompleteRead"));
            }
        }
    }
    Ok(Ok(cuerpo))
}

/// `HTTPResponse.begin()`: la línea de estado (saltando los `100 Continue`) y las cabeceras.
pub(super) fn leer_inicio(lector: &mut impl BufRead) -> Result<Result<Inicio, String>, Fallo> {
    let lanza = |motivo: &str| Fallo::Lanza(format!("http.client: {motivo}"));
    let (version, codigo) = loop {
        let linea = http::leer_linea(lector);
        if linea.len() > LINEA_MAXIMA {
            return Err(lanza("LineTooLong"));
        }
        if linea.is_empty() {
            return Ok(Err("Remote end closed connection without response".into()));
        }
        let texto: String = linea.iter().map(|&b| char::from(b)).collect();
        let mut partes = texto.split(espacio_py).filter(|p| !p.is_empty());
        let (Some(version), Some(codigo)) = (partes.next(), partes.next()) else {
            return Err(lanza("BadStatusLine"));
        };
        let codigo = match (
            version.starts_with("HTTP/"),
            codigo.chars().count(),
            int_py(codigo),
        ) {
            (true, 3, Entero::Valor(c)) => u16::try_from(c)
                .ok()
                .filter(|c| (100..=999).contains(c))
                .ok_or_else(|| lanza("BadStatusLine"))?,
            _ => return Err(lanza("BadStatusLine")),
        };
        if codigo != 100 {
            break (version.to_owned(), codigo);
        }
        saltar_cabeceras(lector).map_err(|()| lanza("LineTooLong"))?;
    };
    if version != "HTTP/1.0" && !version.starts_with("HTTP/1.") {
        return Err(lanza("UnknownProtocol"));
    }
    let cabeceras = http::leer_cabeceras(lector).map_err(|(motivo, _)| lanza(motivo))?;
    if (101..200).contains(&codigo) {
        return Err(Fallo::NoPortado("una respuesta informativa del backend"));
    }
    let mut inicio = Inicio {
        codigo,
        cabeceras,
        cuerpo: Cuerpo::HastaElCierre,
    };
    let chunked = inicio
        .cabecera("transfer-encoding")
        .is_some_and(|t| t.eq_ignore_ascii_case("chunked"));
    let largo = match inicio
        .cabecera("content-length")
        .filter(|l| !l.is_empty() && !chunked)
    {
        None => None,
        Some(texto) => match int_py(texto) {
            Entero::Valor(n) => u64::try_from(n).ok(),
            Entero::Invalido => None,
            Entero::Deriva => {
                return Err(Fallo::NoPortado("un Content-Length que solo Python lee"));
            }
        },
    };
    inicio.cuerpo = if chunked {
        Cuerpo::Trozos
    } else if matches!(codigo, 204 | 304) {
        Cuerpo::Largo(0)
    } else {
        largo.map_or(Cuerpo::HastaElCierre, Cuerpo::Largo)
    };
    Ok(Ok(inicio))
}

/// Las cabeceras de un `100 Continue`: líneas hasta la vacía.
fn saltar_cabeceras(lector: &mut impl BufRead) -> Result<(), ()> {
    loop {
        let linea = http::leer_linea(lector);
        if linea.len() > LINEA_MAXIMA {
            return Err(());
        }
        if linea.trim_ascii().is_empty() {
            return Ok(());
        }
    }
}

/// `_read_chunked()`: los trozos hasta el de tamaño cero y el resto hasta la línea vacía.
fn leer_chunked(lector: &mut impl BufRead) -> Result<Vec<u8>, ()> {
    let mut cuerpo = Vec::new();
    loop {
        let linea = http::leer_linea(lector);
        if linea.len() > LINEA_MAXIMA {
            return Err(());
        }
        let tamano = linea
            .split(|b| *b == b';')
            .next()
            .unwrap_or_default()
            .trim_ascii();
        if tamano.is_empty() || !tamano.iter().all(u8::is_ascii_hexdigit) {
            return Err(());
        }
        let tamano = std::str::from_utf8(tamano)
            .ok()
            .and_then(|t| u64::from_str_radix(t, 16).ok())
            .ok_or(())?;
        if tamano == 0 {
            loop {
                let linea = http::leer_linea(lector);
                if linea.len() > LINEA_MAXIMA {
                    return Err(());
                }
                if matches!(linea.as_slice(), b"\r\n" | b"\n" | b"") {
                    return Ok(cuerpo);
                }
            }
        }
        cuerpo_http::exacto(tamano, lector, &mut cuerpo).map_err(|_| ())?;
        cuerpo_http::exacto(2, lector, &mut Vec::new()).map_err(|_| ())?;
    }
}

/// `str.split()` de Python sobre texto decodificado en `latin-1`.
fn espacio_py(c: char) -> bool {
    matches!(c, '\t'..='\r' | '\u{1c}'..=' ' | '\u{85}' | '\u{a0}')
}

/// Un texto de `latin-1` (cada carácter, un byte) a sus bytes.
pub(super) fn latin1(texto: &str) -> Vec<u8> {
    texto
        .chars()
        .map(|c| u8::try_from(u32::from(c)).unwrap_or(b'?'))
        .collect()
}

/// `str(OSError)` sin ruta: `[Errno N] texto`, o `timed out` si venció el plazo.
pub(super) fn errno_py(error: &std::io::Error) -> String {
    if matches!(
        error.kind(),
        std::io::ErrorKind::TimedOut | std::io::ErrorKind::WouldBlock
    ) {
        return "timed out".into();
    }
    let Some(numero) = error.raw_os_error() else {
        return error.to_string();
    };
    let completo = error.to_string();
    let texto = completo
        .strip_suffix(&format!(" (os error {numero})"))
        .unwrap_or(&completo);
    format!("[Errno {numero}] {texto}")
}

/// La subclase de `OSError` que Python levanta para el error de un socket o un archivo; un plazo
/// vencido es `TimeoutError` (`socket.timeout`).
pub(super) fn clase_io(error: &std::io::Error) -> &'static str {
    if matches!(
        error.kind(),
        std::io::ErrorKind::TimedOut | std::io::ErrorKind::WouldBlock
    ) {
        return "TimeoutError";
    }
    match error.raw_os_error() {
        Some(libc::EPIPE | libc::ESHUTDOWN) => "BrokenPipeError",
        Some(libc::ECONNABORTED) => "ConnectionAbortedError",
        Some(libc::ECONNREFUSED) => "ConnectionRefusedError",
        Some(libc::ECONNRESET) => "ConnectionResetError",
        Some(libc::EEXIST) => "FileExistsError",
        Some(libc::ENOENT) => "FileNotFoundError",
        Some(libc::EINTR) => "InterruptedError",
        Some(libc::EISDIR) => "IsADirectoryError",
        Some(libc::ENOTDIR) => "NotADirectoryError",
        Some(libc::EACCES | libc::EPERM) => "PermissionError",
        Some(libc::ESRCH) => "ProcessLookupError",
        Some(libc::ECHILD) => "ChildProcessError",
        Some(libc::EALREADY | libc::EINPROGRESS) => "BlockingIOError",
        _ => "OSError",
    }
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn una_respuesta_en_muchos_trozos_se_lee_en_proporcion() {
        cuerpo_http::pruebas::lee_en_proporcion(|mut lector| leer_chunked(&mut lector).unwrap());
    }

    #[test]
    fn el_modelo_de_la_consulta_como_parse_qs() {
        let modelo = |ruta| modelo_de_consulta(ruta).ok().flatten();
        assert_eq!(modelo("/v1/x?model=a%2Fb+c"), Some("a/b c".into()));
        assert_eq!(modelo("/v1/x?model=&model=b"), Some("b".into()));
        assert_eq!(modelo("/v1/x?model#?model=c"), None);
        assert_eq!(modelo("/v1/x?m%6fdel=%zz"), Some("%zz".into()));
        assert_eq!(modelo("/v1/x?model=%ff"), Some("\u{fffd}".into()));
    }

    #[test]
    fn las_rutas_y_los_parametros_de_una_modalidad() {
        assert!(ruta_permitida("rerank", "POST", "/v1/rerank/?a=1#b"));
        assert!(!ruta_permitida("rerank", "GET", "/v1/rerank"));
        assert!(!ruta_permitida("otra", "POST", "/v1/rerank"));
        assert!(ruta_permitida("musica", "GET", "/v1/audio"));
        let param = |ruta| param_archivo_en(ruta).ok().flatten();
        assert_eq!(
            param("/v1/audio?a=1&Mi_Archivo=x&path=y"),
            Some("Mi_Archivo".into())
        );
        assert_eq!(param("/v1/audio?path=&p%61th"), None);
        assert_eq!(param("/v1/audio?p%61th=1"), Some("path".into()));
    }

    #[test]
    fn el_puerto_compartido() {
        let puerto = |spec: Value| match spec {
            Value::Object(spec) => puerto_compartido(&spec).ok(),
            _ => None,
        };
        assert_eq!(
            puerto(json!({"compartido": {"puerto": 0}, "puerto": 7})),
            Some(7)
        );
        assert_eq!(puerto(json!({"compartido": {}, "puerto": null})), Some(0));
        assert_eq!(puerto(json!({"compartido": "x"})), None);
        assert_eq!(puerto(json!({"puerto": "8812"})), None);
        assert_eq!(puerto(json!({"puerto": true})), Some(1));
    }

    #[test]
    fn el_modelo_del_json() {
        let modelo = |cuerpo: &[u8]| modelo_de_json(cuerpo).ok().flatten();
        assert_eq!(modelo(br#"{"model": "a", "model": "b"}"#), Some("b".into()));
        assert_eq!(modelo(br#"{"model": ""}"#), None);
        assert_eq!(modelo(b"[1]"), None);
        assert_eq!(modelo(b"{\xff}"), None);
        assert!(modelo_de_json(br#"{"model": "a", "x": NaN}"#).is_err());
    }

    #[test]
    fn la_respuesta_se_lee_como_http_client() {
        let leer = |texto: &[u8]| match leer_respuesta(&mut &texto[..]) {
            Ok(Ok(r)) => Ok((r.codigo, r.tipo, r.cuerpo)),
            Ok(Err(motivo)) => Err(motivo),
            Err(_) => Err("lanza".into()),
        };
        let continua =
            b"HTTP/1.1 100 Continue\r\n\r\nHTTP/1.0 418 X\r\nContent-Type: a\r\n\r\ncuerpo";
        assert_eq!(
            leer(continua),
            Ok((418, Some("a".into()), b"cuerpo".to_vec()))
        );
        let negativo = b"HTTP/1.1 200 OK\r\nContent-Length: -1\r\n\r\nhasta el cierre";
        assert_eq!(leer(negativo), Ok((200, None, b"hasta el cierre".to_vec())));
        let trozos =
            b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n3;x\r\nabc\r\n0\r\nT: 1\r\n\r\n";
        assert_eq!(leer(trozos), Ok((200, None, b"abc".to_vec())));
        assert_eq!(
            leer(b""),
            Err("Remote end closed connection without response".into())
        );
        assert_eq!(
            leer(b"HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nab"),
            Err("lanza".into())
        );
        assert_eq!(leer(b"HTTP/2 200 OK\r\n\r\n"), Err("lanza".into()));
    }
}
