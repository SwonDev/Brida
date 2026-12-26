//! `artefactos consultar --json-stdin` (`artefactos_busqueda.consultar`): la búsqueda por
//! significado en el índice de las salidas, con el vector de la consulta pedido al servicio de
//! embeddings en loopback (`POST /embed`).
//!
//! Se responden aquí la validación (`_coerce_consulta`), las consultas por texto y por archivo y la
//! consulta por fotograma con Mistral, que recibe el vídeo y el segundo. Con `EmbeddingGemma` el
//! fotograma lo extrae `ffmpeg`: eso lo resuelve el original. También se deriva lo que Python
//! leería, compararía o puntuaría de otro modo.

use std::cmp::Ordering;
use std::fmt::Write as _;
use std::io::Read as _;
use std::time::Duration;

use brida_nucleo::estado::Fallo;
use brida_nucleo::{RutasBrida, json_py};
use serde_json::{Map, Value};
use sha2::{Digest as _, Sha256};

use super::super::{error, ok};
use super::{
    ALIAS_MISTRAL, Indice, MODELO_DEFECTO, MODELO_MISTRAL, cerrojo, dentro, espacio_py,
    hay_trabajo_de_indexado, normalizar, raices_configuradas, recortar, ruta_limpia,
    tiene_enlace_en_ruta, validar_modelo,
};

/// `MAX_CONSULTA`, `MAX_LIMITE` y `MAX_SEGUNDO_FOTOGRAMA`.
const MAX_CONSULTA: usize = 500;
const MAX_LIMITE: i64 = 50;
const MAX_SEGUNDO: f64 = 86400.0;
/// `MAX_PROMPT` y el límite del proyecto en `_cargar_indice`.
const MAX_PROMPT: usize = 500;
const MAX_PROYECTO: usize = 128;
/// `TIMEOUT_S` de la petición de embeddings.
const PLAZO: Duration = Duration::from_secs(60);
/// `URL_DEFAULT`.
const URL_DEFECTO: &str = "http://127.0.0.1:8737";
/// `video_max_frames` de cada modelo.
const FOTOGRAMAS_DEFECTO: i64 = 114;
const FOTOGRAMAS_MISTRAL: i64 = 16;
/// `busqueda_semantica.URLS_LOOP`.
const LOOPBACK: [&str; 3] = ["127.0.0.1", "localhost", "::1"];
const MODALIDADES: [&str; 6] = ["imagen", "audio", "video", "3d", "prompt", "documento"];
const IMAGEN: [&str; 6] = [".png", ".jpg", ".jpeg", ".webp", ".gif", ".avif"];
const AUDIO: [&str; 9] = [
    ".wav", ".flac", ".mp3", ".m4a", ".ogg", ".opus", ".aac", ".wma", ".aiff",
];
const VIDEO: [&str; 8] = [
    ".mp4", ".mov", ".mkv", ".webm", ".m4v", ".avi", ".mpg", ".mpeg",
];
const TRES_D: [&str; 5] = [".ply", ".glb", ".gltf", ".obj", ".fbx"];

type Campos = Map<String, Value>;

/// El tipo de consulta.
#[derive(Clone, Copy, PartialEq, Eq)]
enum Tipo {
    Texto,
    Archivo,
    Fotograma,
}

/// `_coerce_consulta(datos)` aceptada.
struct Consulta {
    tipo: Tipo,
    valor: String,
    /// `float(fotograma["segundo"])`; 0 en el resto.
    segundo: f64,
    limite: usize,
    umbral: f64,
    modalidad: Option<Vec<String>>,
    desde: Option<String>,
    hasta: Option<String>,
    modelo: Option<String>,
    proyecto: Option<String>,
    modelo_embed: Option<&'static str>,
}

impl Consulta {
    /// `consulta["modalidad"] == [modalidad]`.
    fn solo(&self, modalidad: &str) -> bool {
        self.modalidad
            .as_deref()
            .is_some_and(|m| m.len() == 1 && m.iter().all(|x| x == modalidad))
    }
}

/// `consultar(datos)`.
pub(super) fn consultar(rutas: &RutasBrida, datos: &Campos) -> Result<Campos, Fallo> {
    consultar_tras(rutas, datos, || Ok(())).map(|(respuesta, ())| respuesta)
}

/// `consultar(datos)` con `antes` ejecutado una vez, tras todo lo que puede derivar sin red y antes
/// de la petición al servicio (o de responder sin ella). Así, quien consulta después de otro trabajo
/// (la búsqueda mixta de `buscar-semantico`) hace ese trabajo en el orden del original y nunca lo
/// repite al derivar.
pub(in crate::app) fn consultar_tras<T>(
    rutas: &RutasBrida,
    datos: &Campos,
    antes: impl FnOnce() -> Result<T, Fallo>,
) -> Result<(Campos, T), Fallo> {
    let consulta = match validar(datos)? {
        Ok(consulta) => consulta,
        Err(mensaje) => return Ok((error("entrada", &mensaje, None), antes()?)),
    };
    let _cerrojo = cerrojo(rutas)?;
    if hay_trabajo_de_indexado(rutas)? {
        return Err(Fallo::Original);
    }
    let indice = Indice::leer(rutas)?;
    let archivos = indice
        .entradas()
        .into_iter()
        .map(|(ruta, a)| sanear(a).map(|a| (ruta.as_str(), a)))
        .collect::<Result<Vec<_>, Fallo>>()?;
    let (modelo, dimension) = match consulta.modelo_embed {
        Some(m) if m == MODELO_MISTRAL.0 => MODELO_MISTRAL,
        Some(_) => MODELO_DEFECTO,
        None => indice.modelo(),
    };
    let url = url_servicio(rutas, modelo)?;
    if !es_loopback(&url)? {
        let respuesta = error(
            "servicio",
            "la búsqueda por significado solo puede usar un servicio en este Mac",
            None,
        );
        return Ok((respuesta, antes()?));
    }
    let (cuerpo, clave) = match peticion(rutas, &consulta, (modelo, dimension))? {
        Ok(par) => par,
        Err(respuesta) => return Ok((respuesta, antes()?)),
    };
    // La consulta de texto solo en 3D puntúa por metadatos: no pide vector.
    let base = if consulta.tipo == Tipo::Texto && consulta.solo("3d") {
        None
    } else {
        Some(base_embed(&url)?)
    };
    let previo = antes()?;
    let vector = match base {
        None => None,
        Some(base) => {
            let Some(vector) = pedir_vector(base, &cuerpo, consulta.tipo)? else {
                let respuesta = error("servicio", "la búsqueda por significado no respondió", None);
                return Ok((respuesta, previo));
            };
            Some(vector)
        }
    };
    let mut resultados = buscar(&archivos, &consulta, &clave, vector.as_deref())?;
    if consulta.tipo == Tipo::Archivo {
        let entorno = rutas.entorno();
        let propia = normalizar(entorno, &consulta.valor);
        let mut quedan = Vec::with_capacity(resultados.len());
        for r in resultados {
            let ruta = r.get("ruta").and_then(Value::as_str).unwrap_or_default();
            // `realpath` de una ruta relativa depende del directorio de trabajo del original.
            if !ruta.starts_with('/') || ruta.contains('\0') {
                return Err(Fallo::Original);
            }
            if entorno.real(ruta) != propia {
                quedan.push(r);
            }
        }
        resultados = quedan;
    }
    let total = archivos.len();
    let con_error = archivos.iter().filter(|(_, a)| a.error).count();
    let cuantizacion = match indice.texto("cuantizacion_embed", Value::Null) {
        Value::String(t) if !t.is_empty() => Value::String(t),
        _ => Value::from("bf16"),
    };
    let tipo = match consulta.tipo {
        Tipo::Texto => "texto",
        Tipo::Archivo => "archivo",
        Tipo::Fotograma => "fotograma",
    };
    let n = resultados.len();
    let respuesta = ok([
        ("consulta", salida_consulta(&consulta, tipo)),
        ("modelo_embed", Value::from(modelo)),
        ("dimension", Value::from(dimension)),
        ("cuantizacion_embed", cuantizacion),
        (
            "resultados",
            Value::Array(resultados.into_iter().map(Value::Object).collect()),
        ),
        ("total", Value::from(n)),
        (
            "cubierto",
            objeto([
                ("total", Value::from(total)),
                ("indexados", Value::from(total - con_error)),
                ("con_error", Value::from(con_error)),
            ]),
        ),
        ("actualizado", indice.numero("actualizado")),
        ("aviso", Value::Null),
    ]);
    Ok((respuesta, previo))
}

/// `consulta_out`: el tipo, el valor y, en la consulta por fotograma, el segundo.
fn salida_consulta(consulta: &Consulta, tipo: &str) -> Value {
    let mut salida = mapa([
        ("tipo", Value::from(tipo)),
        ("valor", Value::from(consulta.valor.as_str())),
    ]);
    if consulta.tipo == Tipo::Fotograma {
        salida.insert("segundo".to_owned(), Value::from(consulta.segundo));
    }
    Value::Object(salida)
}

/// El cuerpo de `POST /embed` y la clave literal de la consulta, o la respuesta que la rechaza.
fn peticion(
    rutas: &RutasBrida,
    consulta: &Consulta,
    (modelo, dimension): (&str, i64),
) -> Result<Result<(Campos, String), Campos>, Fallo> {
    let mut cuerpo = Campos::new();
    let clave = if consulta.tipo == Tipo::Texto {
        cuerpo.insert(
            "inputs".to_owned(),
            Value::Array(vec![Value::from(consulta.valor.as_str())]),
        );
        if modelo == MODELO_DEFECTO.0 {
            cuerpo.insert("task".to_owned(), Value::from("query"));
        }
        consulta.valor.clone()
    } else {
        let (modalidad, real) = match archivo_de_consulta(rutas, &consulta.valor)? {
            Ok(par) => par,
            Err((codigo, mensaje)) => return Ok(Err(error(codigo, mensaje, None))),
        };
        if consulta.tipo == Tipo::Fotograma {
            if modalidad != "video" {
                return Ok(Err(error(
                    "entrada",
                    "la consulta por fotograma exige un archivo de vídeo",
                    None,
                )));
            }
            // Con EmbeddingGemma el original extrae el fotograma con `ffmpeg`.
            if modelo != MODELO_MISTRAL.0 {
                return Err(Fallo::Original);
            }
        }
        let entrada = match modalidad {
            _ if consulta.tipo == Tipo::Fotograma => objeto([(
                "frame",
                objeto([
                    ("video", Value::from(real.as_str())),
                    ("timestamp_s", Value::from(consulta.segundo)),
                ]),
            )]),
            "imagen" => objeto([("image", Value::from(real.as_str()))]),
            "audio" => objeto([("audio", objeto([("src", Value::from(real.as_str()))]))]),
            _ => objeto([("video", Value::from(real.as_str()))]),
        };
        cuerpo.insert("inputs".to_owned(), Value::Array(vec![entrada]));
        nombre_base(&real).to_owned()
    };
    if modelo == MODELO_DEFECTO.0 {
        cuerpo.insert("dimensions".to_owned(), Value::from(dimension));
    } else {
        cuerpo.insert("model".to_owned(), Value::from(modelo));
    }
    let es_video = cuerpo
        .get("inputs")
        .and_then(|i| i.get(0))
        .and_then(|e| e.get("video"))
        .is_some();
    if es_video {
        let fotogramas = if modelo == MODELO_MISTRAL.0 {
            FOTOGRAMAS_MISTRAL
        } else {
            FOTOGRAMAS_DEFECTO
        };
        cuerpo.insert("video_max_frames".to_owned(), Value::from(fotogramas));
        cuerpo.insert("video_overflow".to_owned(), Value::from("uniform"));
    }
    Ok(Ok((cuerpo, clave)))
}

fn mapa<const N: usize>(campos: [(&str, Value); N]) -> Campos {
    campos.into_iter().map(|(k, v)| (k.to_owned(), v)).collect()
}

fn objeto<const N: usize>(campos: [(&str, Value); N]) -> Value {
    Value::Object(mapa(campos))
}

/// `isinstance(v, int) and not isinstance(v, bool)`. Un entero que no cabe en `i64` queda fuera
/// de cualquier rango que se pida aquí.
fn entero(valor: &Value) -> Option<i64> {
    match valor {
        Value::Number(n) => n.as_i64().or_else(|| n.as_u64().map(|_| i64::MAX)),
        _ => None,
    }
}

/// `isinstance(v, (int, float)) and not isinstance(v, bool)`, como flotante.
fn numero(valor: &Value) -> Option<f64> {
    match valor {
        Value::Number(n) => n.as_f64(),
        _ => None,
    }
}

/// El texto recortado y no vacío de un campo de texto.
fn texto_no_vacio(valor: &Value) -> Option<&str> {
    valor
        .as_str()
        .map(recortar)
        .filter(|texto| !texto.is_empty())
}

/// `_coerce_consulta(datos)`: la consulta, o el mensaje del error de entrada.
fn validar(datos: &Campos) -> Result<Result<Consulta, String>, Fallo> {
    let mal = |mensaje: &str| Ok(Err(mensaje.to_owned()));
    let (tipo, valor, segundo) = match tipo_y_valor(datos) {
        Ok(par) => par,
        Err(mensaje) => return Ok(Err(mensaje)),
    };
    let Some(limite) = datos
        .get("limite")
        .map_or(Some(20), entero)
        .filter(|l| (1..=MAX_LIMITE).contains(l))
        .and_then(|l| usize::try_from(l).ok())
    else {
        return mal("limite debe ser un entero entre 1 y 50");
    };
    let Some(umbral) = datos
        .get("umbral")
        .map_or(Some(0.0), numero)
        .filter(|u| (-1.0..=1.0).contains(u))
    else {
        return mal("umbral debe ser un número entre -1 y 1");
    };
    let Ok(modalidad) = modalidad_de_consulta(datos.get("modalidad")) else {
        return mal("modalidad inválida (imagen, audio, video, 3d, prompt, documento)");
    };
    let mut fechas: [Option<&str>; 2] = [None, None];
    for (fecha, nombre) in fechas.iter_mut().zip(["desde", "hasta"]) {
        match datos.get(nombre) {
            None | Some(Value::Null) => {}
            Some(Value::String(s)) => {
                // `\d` de Python casa cifras de cualquier escritura.
                if !s.is_ascii() {
                    return Err(Fallo::Original);
                }
                if !es_fecha(recortar(s)) {
                    return mal(&format!("{nombre} debe ser YYYY-MM-DD"));
                }
                *fecha = Some(s.as_str());
            }
            Some(_) => return mal(&format!("{nombre} debe ser YYYY-MM-DD")),
        }
    }
    // Se comparan sin recortar, como en el original.
    if let [Some(desde), Some(hasta)] = fechas
        && desde > hasta
    {
        return mal("desde no puede ser posterior a hasta");
    }
    let mut textos: [Option<String>; 2] = [None, None];
    for (texto, nombre) in textos.iter_mut().zip(["modelo", "proyecto"]) {
        match datos.get(nombre) {
            None | Some(Value::Null) => {}
            Some(v) => match texto_no_vacio(v) {
                Some(t) => *texto = Some(t.to_owned()),
                None => return mal(&format!("{nombre} debe ser un texto")),
            },
        }
    }
    if let Some(mensaje) = validar_modelo(datos.get("modelo_embed")) {
        return Ok(Err(mensaje));
    }
    let modelo_embed = datos.get("modelo_embed").and_then(Value::as_str).map(|m| {
        if ALIAS_MISTRAL.contains(&recortar(m).to_lowercase().as_str()) {
            MODELO_MISTRAL.0
        } else {
            MODELO_DEFECTO.0
        }
    });
    let [desde, hasta] = fechas.map(|f| f.map(|f| recortar(f).to_owned()));
    let [modelo, proyecto] = textos;
    Ok(Ok(Consulta {
        tipo,
        valor: valor.to_owned(),
        segundo,
        limite,
        umbral,
        modalidad,
        desde,
        hasta,
        modelo,
        proyecto,
        modelo_embed,
    }))
}

/// El tipo y el valor recortado de `consulta`, o el mensaje que los rechaza.
fn tipo_y_valor(datos: &Campos) -> Result<(Tipo, &str, f64), String> {
    let mal = |mensaje: &str| Err(mensaje.to_owned());
    let una = "consulta: exactamente una de texto, archivo o fotograma";
    let Some((clave, valor)) = datos
        .get("consulta")
        .and_then(Value::as_object)
        .filter(|c| c.len() == 1)
        .and_then(|c| c.iter().next())
    else {
        return mal(una);
    };
    match clave.as_str() {
        "fotograma" => {
            let Some(fotograma) = valor.as_object() else {
                return mal("fotograma debe ser un objeto con ruta y segundo");
            };
            let Some(ruta) = fotograma.get("ruta").and_then(texto_no_vacio) else {
                return mal("fotograma.ruta debe ser un texto no vacío");
            };
            if ruta.chars().count() > MAX_CONSULTA * 4 {
                return mal("archivo demasiado largo");
            }
            let segundo = fotograma.get("segundo").map_or(Some(0.0), numero);
            let Some(segundo) =
                segundo.filter(|s| s.is_finite() && (0.0..=MAX_SEGUNDO).contains(s))
            else {
                return mal("fotograma.segundo debe ser un número válido (≥ 0)");
            };
            Ok((Tipo::Fotograma, ruta, segundo))
        }
        "texto" | "archivo" => {
            let Some(texto) = texto_no_vacio(valor) else {
                return mal(&format!("{clave} debe ser un texto no vacío"));
            };
            if clave == "archivo" {
                if texto.chars().count() > MAX_CONSULTA * 4 {
                    return mal("archivo demasiado largo");
                }
                Ok((Tipo::Archivo, texto, 0.0))
            } else {
                if texto.chars().count() > MAX_CONSULTA {
                    return mal(&format!("texto de hasta {MAX_CONSULTA} caracteres"));
                }
                if texto.chars().any(|c| c < ' ' && c != '\n' && c != '\t') {
                    return mal("texto con caracteres no válidos");
                }
                Ok((Tipo::Texto, texto, 0.0))
            }
        }
        _ => mal(una),
    }
}

/// La lista de modalidades de la consulta sin repetir (`None` sin filtro), o `Err` si no vale.
fn modalidad_de_consulta(valor: Option<&Value>) -> Result<Option<Vec<String>>, ()> {
    let lista: Vec<String> = match valor {
        None | Some(Value::Null) => return Ok(None),
        Some(Value::String(s)) => vec![recortar(s).to_lowercase()],
        Some(Value::Array(l)) => l
            .iter()
            .map(|x| x.as_str().map(|s| recortar(s).to_lowercase()))
            .collect::<Option<_>>()
            .ok_or(())?,
        Some(_) => return Err(()),
    };
    if lista.is_empty() || !lista.iter().all(|x| MODALIDADES.contains(&x.as_str())) {
        return Err(());
    }
    let mut lista = lista;
    lista.sort_unstable();
    lista.dedup();
    Ok(Some(lista))
}

/// `_RE_FECHA.match(t)`: `\d{4}-\d{2}-\d{2}\Z` sobre ASCII.
fn es_fecha(t: &str) -> bool {
    t.len() == 10
        && t.bytes().enumerate().all(|(i, c)| {
            if i == 4 || i == 7 {
                c == b'-'
            } else {
                c.is_ascii_digit()
            }
        })
}

/// `embeddings_servicio.en_marcha(modelo)`: sin una URL declarada, el servicio de Mistral se arranca al
/// usarlo y se comprueba de quién es; lo hace el original.
fn url_servicio(rutas: &RutasBrida, modelo: &str) -> Result<String, Fallo> {
    let entorno = rutas.entorno();
    let url = if modelo == MODELO_MISTRAL.0 {
        entorno
            .var_no_vacia("GESTOR_MISTRAL_EMBED_URL")
            .ok_or(Fallo::Original)?
    } else {
        entorno
            .var_no_vacia("GESTOR_EMBEDDINGS_URL")
            .unwrap_or(URL_DEFECTO)
    };
    Ok(url.trim_end_matches('/').to_owned())
}

/// `busqueda_semantica._loopback(url)`: `^(https?)://([^/:]+)(?::(\d+))?(?:/|$)` con el anfitrión
/// en la lista de loopback y el puerto entre 1 y 65535. Deriva lo que la expresión casaría de otro
/// modo: cifras de otras escrituras o el salto de línea final que admite `$`.
pub(in crate::app) fn es_loopback(url: &str) -> Result<bool, Fallo> {
    if !url.is_ascii() || url.contains('\n') {
        return Err(Fallo::Original);
    }
    let (esquema, resto) = if let Some(r) = url.strip_prefix("http://") {
        ("http", r)
    } else if let Some(r) = url.strip_prefix("https://") {
        ("https", r)
    } else {
        return Ok(false);
    };
    let (anfitrion, tras) = resto.split_at(resto.find(['/', ':']).unwrap_or(resto.len()));
    if anfitrion.is_empty() {
        return Ok(false);
    }
    let (puerto, tras) = match tras.strip_prefix(':') {
        Some(p) if p.starts_with(|c: char| c.is_ascii_digit()) => {
            let fin = p.find(|c: char| !c.is_ascii_digit()).unwrap_or(p.len());
            let (cifras, tras) = p.split_at(fin);
            (Some(cifras), tras)
        }
        _ => (None, tras),
    };
    if !(tras.is_empty() || tras.starts_with('/')) {
        return Ok(false);
    }
    let anfitrion = anfitrion.to_ascii_lowercase();
    if !LOOPBACK.contains(&anfitrion.trim_matches(['[', ']'])) {
        return Ok(false);
    }
    let puerto = match puerto {
        Some(cifras) => cifras.parse::<u64>().unwrap_or(u64::MAX),
        None if esquema == "https" => 443,
        None => 80,
    };
    Ok((1..=65_535).contains(&puerto))
}

/// `_base_embed(url)`: sin la barra final ni el `/v1`. Deriva las URL que `urllib` trata a su
/// manera: `https`, credenciales, consultas, fragmentos o un puerto con ceros a la izquierda.
fn base_embed(url: &str) -> Result<&str, Fallo> {
    let sencilla = url
        .bytes()
        .all(|b| b.is_ascii_alphanumeric() || b":/._~-".contains(&b));
    if !url.starts_with("http://") || !sencilla || url.contains(":0") {
        return Err(Fallo::Original);
    }
    let mut base = url.trim_end_matches('/');
    if let Some(sin) = base.strip_suffix("/v1") {
        base = sin.trim_end_matches('/');
    }
    Ok(base)
}

/// `_pedir_embed(url, cuerpo)`, `_validar_vectores(…, 1)` y `_normal`: el vector normalizado de la
/// consulta, o `None` si el servicio no da uno válido.
fn pedir_vector(base: &str, cuerpo: &Campos, tipo: Tipo) -> Result<Option<Vec<f64>>, Fallo> {
    let texto = json_py::a_ascii(&json_py::volcar(&Value::Object(cuerpo.clone())));
    let agente: ureq::Agent = ureq::Agent::config_builder()
        .timeout_global(Some(PLAZO))
        .http_status_as_error(false)
        .max_redirects(0)
        .proxy(None)
        .build()
        .into();
    let Ok(respuesta) = agente
        .post(&format!("{base}/embed"))
        .header("Content-Type", "application/json")
        .header("Accept", "application/json")
        .send(texto.as_bytes())
    else {
        return Ok(None);
    };
    let exito = respuesta.status().is_success();
    let mut bytes = Vec::new();
    let leido = respuesta
        .into_body()
        .into_reader()
        .read_to_end(&mut bytes)
        .is_ok();
    if !exito || !leido {
        return Ok(None);
    }
    // `json.load` detecta UTF-16, UTF-32 y la marca de UTF-8, y deja pasar sustitutos sueltos.
    if bytes.starts_with(&[0xef, 0xbb, 0xbf]) || bytes.iter().take(4).any(|b| *b == 0) {
        return Err(Fallo::Original);
    }
    let texto = std::str::from_utf8(&bytes).map_err(|_| Fallo::Original)?;
    let Some(datos) = json_py::cargar(texto)? else {
        // En la consulta por fotograma, el `ValueError` de `json.load` sale como error de entrada
        // con el mensaje del decodificador: eso lo escribe el original.
        if tipo == Tipo::Fotograma {
            return Err(Fallo::Original);
        }
        return Ok(None);
    };
    Ok(vector_valido(&datos).map(|v| normal(&v)))
}

/// `_validar_vectores(datos, 1)[0]`: una lista no vacía de números (`bool` no cuenta).
fn vector_valido(datos: &Value) -> Option<Vec<f64>> {
    let [v] = datos.get("embeddings")?.as_array()?.as_slice() else {
        return None;
    };
    let v = v.as_array().filter(|v| !v.is_empty())?;
    v.iter().map(numero).collect()
}

/// `sum()` de flotantes de Python 3.12: la suma compensada de Neumaier.
fn suma(valores: impl IntoIterator<Item = f64>) -> f64 {
    let mut total = 0.0_f64;
    let mut c = 0.0_f64;
    for x in valores {
        let t = total + x;
        if total.abs() >= x.abs() {
            c += (total - t) + x;
        } else {
            c += (x - t) + total;
        }
        total = t;
    }
    if c != 0.0 && c.is_finite() {
        total += c;
    }
    total
}

/// `_normal(v)`.
fn normal(v: &[f64]) -> Vec<f64> {
    let norma = suma(v.iter().map(|x| x * x)).powf(0.5);
    if norma <= 0.0 {
        return v.to_vec();
    }
    v.iter().map(|x| x / norma).collect()
}

/// `_cosine(a, b)` con `b` del índice: `float()` de cada elemento usado (`bool` vale 1 o 0). Lo
/// que `float()` rechaza o lee de un texto lo resuelve el original.
pub(in crate::app) fn coseno(a: &[f64], b: &[Value]) -> Result<f64, Fallo> {
    let productos = a
        .iter()
        .zip(b)
        .map(|(x, y)| match y {
            Value::Number(n) => n.as_f64().map(|y| x * y).ok_or(Fallo::Original),
            Value::Bool(v) => Ok(x * f64::from(u8::from(*v))),
            _ => Err(Fallo::Original),
        })
        .collect::<Result<Vec<f64>, Fallo>>()?;
    Ok(suma(productos))
}

/// Una entrada de `archivos` tras `_cargar_indice`, con lo que usan la búsqueda y los resultados.
struct Archivo<'a> {
    /// Los campos del resultado que salen tal cual del saneo.
    campos: Campos,
    error: bool,
    modalidad: Option<&'a str>,
    ruta_logica: &'a str,
    prompt: Option<String>,
    proyecto: Option<String>,
    fecha: Option<&'a str>,
    modelo: Option<&'a Campos>,
    receta: Option<&'a Campos>,
    embedding: Option<&'a [Value]>,
    prompt_embedding: Option<&'a [Value]>,
    tramos: Option<&'a [Value]>,
}

/// `_texto_corto(s, limite)`.
fn texto_corto(valor: Option<&Value>, limite: usize) -> Option<String> {
    valor
        .and_then(texto_no_vacio)
        .map(|t| t.chars().take(limite).collect())
}

/// El saneo de una entrada de `archivos` (`_cargar_indice`).
fn sanear(a: &Campos) -> Result<Archivo<'_>, Fallo> {
    let texto = |clave: &str| a.get(clave).and_then(Value::as_str);
    let ruta_logica = texto("ruta_logica").unwrap_or_default();
    let id = if let Some(id) = texto("id") {
        id.to_owned()
    } else {
        // `_id_de(a.get("raiz") or "", ruta_logica)`.
        let raiz = if json_py::verdadero(a.get("raiz")) {
            json_py::str_py(a.get("raiz")).ok_or(Fallo::Original)?
        } else {
            String::new()
        };
        let resumen = Sha256::digest(format!("{raiz}/{ruta_logica}").as_bytes());
        resumen
            .iter()
            .take(8)
            .fold(String::with_capacity(16), |mut hex, byte| {
                let _ = write!(hex, "{byte:02x}");
                hex
            })
    };
    let lista = |clave: &str| a.get(clave).and_then(Value::as_array).map(Vec::as_slice);
    let llena = |clave: &str| lista(clave).filter(|l| !l.is_empty());
    let modalidad = texto("modalidad");
    let embedding = match modalidad {
        Some("imagen" | "audio" | "video" | "documento") => llena("embedding"),
        Some("3d") => None,
        _ => lista("embedding"),
    };
    let si = |clave: &str, vale: fn(&Value) -> bool| {
        a.get(clave)
            .filter(|v| vale(v))
            .cloned()
            .unwrap_or(Value::Null)
    };
    let prompt = texto_corto(a.get("prompt"), MAX_PROMPT);
    let proyecto = texto_corto(a.get("proyecto"), MAX_PROYECTO);
    let campos = mapa([
        ("id", Value::from(id)),
        ("modalidad", si("modalidad", Value::is_string)),
        ("job_id", si("job_id", Value::is_string)),
        ("fecha", si("fecha", Value::is_string)),
        ("duracion_s", si("duracion_s", Value::is_number)),
        ("minuto", si("minuto", |v| entero(v).is_some())),
        ("modelo", si("modelo", Value::is_object)),
        ("receta", si("receta", Value::is_object)),
        ("mime", si("mime", Value::is_string)),
        ("bytes", si("bytes", |v| entero(v).is_some())),
        ("prompt", prompt.clone().map_or(Value::Null, Value::from)),
        (
            "proyecto",
            proyecto.clone().map_or(Value::Null, Value::from),
        ),
        ("tipo", si("tipo", Value::is_string)),
    ]);
    Ok(Archivo {
        campos,
        error: a
            .get("error")
            .and_then(Value::as_object)
            .is_some_and(|e| !e.is_empty()),
        modalidad,
        ruta_logica,
        prompt,
        proyecto,
        fecha: texto("fecha").filter(|f| !f.is_empty()),
        modelo: a.get("modelo").and_then(Value::as_object),
        receta: a.get("receta").and_then(Value::as_object),
        embedding,
        prompt_embedding: llena("prompt_embedding"),
        tramos: lista("tramos"),
    })
}

/// Si `\w` y `lower()` de Python y los de Rust coinciden en `c` con seguridad: ASCII, latín,
/// griego sin la sigma mayúscula (su minúscula depende del contexto), cirílico sin marcas
/// combinantes, puntuación general y las escrituras de Asia oriental más comunes.
fn caracter_seguro(c: char) -> bool {
    c != 'Σ'
        && matches!(u32::from(c),
            0x00..=0x024f
            | 0x0370..=0x03ff
            | 0x0400..=0x0482
            | 0x048a..=0x04ff
            | 0x2000..=0x206f
            | 0x3041..=0x3096
            | 0x30a1..=0x30fa
            | 0x4e00..=0x9fff
            | 0xac00..=0xd7a3)
}

/// `texto.lower()` de Python; fuera de lo seguro lo resuelve el original.
pub(in crate::app) fn minusculas(texto: &str) -> Result<String, Fallo> {
    let bajo = texto.to_lowercase();
    if texto.chars().chain(bajo.chars()).all(caracter_seguro) {
        Ok(bajo)
    } else {
        Err(Fallo::Original)
    }
}

/// `\w` de Python sobre los caracteres seguros.
fn palabra(c: char) -> bool {
    c == '_' || c.is_alphanumeric()
}

/// `re.search(rf"\b{re.escape(termino)}\b", cuerpo)`.
pub(in crate::app) fn aparece_como_palabra(termino: &[char], cuerpo: &[char]) -> bool {
    let limite = |i: usize| {
        let antes = i
            .checked_sub(1)
            .and_then(|j| cuerpo.get(j))
            .is_some_and(|c| palabra(*c));
        let despues = cuerpo.get(i).is_some_and(|c| palabra(*c));
        antes != despues
    };
    cuerpo
        .windows(termino.len())
        .enumerate()
        .any(|(i, ventana)| ventana == termino && limite(i) && limite(i + termino.len()))
}

fn contar(n: usize) -> Result<f64, Fallo> {
    u32::try_from(n).map(f64::from).map_err(|_| Fallo::Original)
}

/// `_score_literal(consulta, ficha)`.
fn puntuacion_literal(consulta: &str, ficha: &[&str]) -> Result<f64, Fallo> {
    let consulta = minusculas(consulta)?;
    let terminos: Vec<Vec<char>> = consulta
        .split(espacio_py)
        .filter(|t| !t.is_empty())
        .map(|t| t.chars().collect())
        .collect();
    if terminos.is_empty() {
        return Ok(0.0);
    }
    let unida = ficha
        .iter()
        .filter(|x| !x.is_empty())
        .copied()
        .collect::<Vec<&str>>()
        .join(" ");
    let cuerpo = minusculas(&unida)?;
    let letras: Vec<char> = cuerpo.chars().collect();
    let aciertos = terminos
        .iter()
        .filter(|t| aparece_como_palabra(t, &letras))
        .count();
    let mut base = contar(aciertos)? / contar(terminos.len())?;
    if cuerpo.contains(&consulta) {
        base = (base + 0.5).min(1.0);
    }
    Ok(json_py::redondear(base, 4))
}

/// La puntuación de reserva: el literal sobre el prompt y la ruta lógica.
fn literal(clave: &str, a: &Archivo<'_>) -> Result<f64, Fallo> {
    puntuacion_literal(
        clave,
        &[a.prompt.as_deref().unwrap_or_default(), a.ruta_logica],
    )
}

/// `_modelo_coincide(modelo, a)`.
fn modelo_coincide(modelo: &str, a: &Archivo<'_>) -> Result<bool, Fallo> {
    let buscado = minusculas(modelo)?;
    let Some(m) = a.modelo else {
        return Ok(false);
    };
    for clave in ["id", "familia", "base", "nombre", "sha256"] {
        let Some(valor) = m.get(clave).and_then(texto_no_vacio) else {
            continue;
        };
        let valor = minusculas(valor)?;
        if valor.contains(&buscado) || buscado.contains(&valor) {
            return Ok(true);
        }
    }
    Ok(false)
}

/// Si la entrada pasa los filtros de modalidad, fechas, modelo y proyecto.
fn pasa_filtros(consulta: &Consulta, a: &Archivo<'_>) -> Result<bool, Fallo> {
    if let Some(filtro) = consulta.modalidad.as_deref() {
        let tiene = |m: &str| filtro.iter().any(|f| f == m);
        let pasa = if consulta.solo("prompt") {
            a.prompt.is_some()
        } else {
            a.modalidad.is_some_and(tiene) || (tiene("prompt") && a.prompt.is_some())
        };
        if !pasa {
            return Ok(false);
        }
    }
    if let Some(desde) = consulta.desde.as_deref()
        && a.fecha.is_none_or(|f| f < desde)
    {
        return Ok(false);
    }
    if let Some(hasta) = consulta.hasta.as_deref()
        && a.fecha.is_none_or(|f| f > hasta)
    {
        return Ok(false);
    }
    if let Some(modelo) = &consulta.modelo
        && !modelo_coincide(modelo, a)?
    {
        return Ok(false);
    }
    if let Some(proyecto) = &consulta.proyecto
        && minusculas(a.proyecto.as_deref().unwrap_or_default())? != minusculas(proyecto)?
    {
        return Ok(false);
    }
    Ok(true)
}

/// La puntuación, su modo y el minuto del mejor tramo, si lo hay.
fn puntuar<'a>(
    consulta: &Consulta,
    clave: &str,
    vector: Option<&[f64]>,
    a: &'a Archivo<'_>,
) -> Result<(f64, &'static str, Option<&'a Value>), Fallo> {
    if consulta.solo("prompt") {
        return Ok(match (vector, a.prompt_embedding) {
            (Some(v), Some(p)) => (coseno(v, p)?, "semantico", None),
            _ => (literal(clave, a)?, "literal", None),
        });
    }
    if a.modalidad == Some("3d") {
        let texto_de = |m: Option<&'a Campos>, k: &str| {
            m.and_then(|m| m.get(k))
                .and_then(Value::as_str)
                .unwrap_or_default()
        };
        let ficha = [
            a.prompt.as_deref().unwrap_or_default(),
            texto_de(a.modelo, "id"),
            texto_de(a.receta, "modo"),
        ];
        return Ok((puntuacion_literal(clave, &ficha)?, "metadato", None));
    }
    let Some(v) = vector else {
        return Ok((literal(clave, a)?, "literal", None));
    };
    if let Some(tramos) = a.tramos.filter(|t| !t.is_empty()) {
        let mut mejor: Option<(f64, Option<&Value>)> = None;
        for tramo in tramos {
            let Some(tv) = tramo
                .get("embedding")
                .and_then(Value::as_array)
                .filter(|t| !t.is_empty())
            else {
                continue;
            };
            let s = coseno(v, tv)?;
            if mejor.is_none_or(|(m, _)| s > m) {
                let anterior = mejor.and_then(|(_, m)| m);
                mejor = Some((s, tramo.get("minuto").filter(|m| !m.is_null()).or(anterior)));
            }
        }
        return Ok(match (mejor, a.embedding.filter(|e| !e.is_empty())) {
            (Some((s, minuto)), _) => (s, "semantico", minuto),
            (None, Some(e)) => (coseno(v, e)?, "semantico", None),
            (None, None) => (literal(clave, a)?, "literal", None),
        });
    }
    if let Some(e) = a.embedding.filter(|e| !e.is_empty()) {
        let mut s = coseno(v, e)?;
        if a.modalidad != Some("audio")
            && let Some(p) = a.prompt_embedding
        {
            let sp = coseno(v, p)?;
            if sp > s {
                s = sp;
            }
        }
        return Ok((s, "semantico", None));
    }
    Ok(match a.prompt_embedding {
        Some(p) => (coseno(v, p)?, "semantico", None),
        None => (literal(clave, a)?, "literal", None),
    })
}

/// `_buscar_en_indice(idx, consulta, vector)`.
fn buscar(
    archivos: &[(&str, Archivo<'_>)],
    consulta: &Consulta,
    clave: &str,
    vector: Option<&[f64]>,
) -> Result<Vec<Campos>, Fallo> {
    let mut resultados = Vec::new();
    for (ruta, a) in archivos {
        if a.error || !pasa_filtros(consulta, a)? {
            continue;
        }
        let (puntos, modo, minuto) = puntuar(consulta, clave, vector, a)?;
        // Un infinito o un `nan` se ordenan y se escriben a la manera de Python.
        if !puntos.is_finite() {
            return Err(Fallo::Original);
        }
        if puntos < consulta.umbral {
            continue;
        }
        let campo = |k: &str| a.campos.get(k).cloned().unwrap_or_default();
        let modalidad = if consulta.solo("prompt") {
            Value::from("prompt")
        } else {
            campo("modalidad")
        };
        resultados.push(mapa([
            ("id", campo("id")),
            ("ruta", Value::from(*ruta)),
            ("ruta_logica", Value::from(a.ruta_logica)),
            ("modalidad", modalidad),
            ("job_id", campo("job_id")),
            ("fecha", campo("fecha")),
            ("duracion_s", campo("duracion_s")),
            ("minuto", minuto.cloned().unwrap_or_else(|| campo("minuto"))),
            ("modelo", campo("modelo")),
            ("receta", campo("receta")),
            ("mime", campo("mime")),
            ("bytes", campo("bytes")),
            ("prompt", campo("prompt")),
            ("proyecto", campo("proyecto")),
            ("score", Value::from(json_py::redondear(puntos, 4))),
            ("modo", Value::from(modo)),
            ("tipo", campo("tipo")),
        ]));
    }
    resultados.sort_by(orden_resultado);
    resultados.truncate(consulta.limite);
    Ok(resultados)
}

/// `_clave_orden_resultado`: más puntos primero; con los mismos, la fecha de mayor a menor (la que
/// es prefijo de otra, antes) y sin fecha al final; luego el id.
fn orden_resultado(a: &Campos, b: &Campos) -> Ordering {
    let puntos = |r: &Campos| r.get("score").and_then(Value::as_f64).unwrap_or(0.0);
    let fecha = |r: &Campos| {
        r.get("fecha")
            .and_then(Value::as_str)
            .filter(|f| !f.is_empty())
            .map(|f| f.chars().collect::<Vec<char>>())
    };
    let id = |r: &Campos| {
        r.get("id")
            .and_then(Value::as_str)
            .unwrap_or_default()
            .to_owned()
    };
    puntos(b)
        .total_cmp(&puntos(a))
        .then_with(|| match (fecha(a), fecha(b)) {
            (Some(x), Some(y)) => x
                .iter()
                .zip(&y)
                .map(|(cx, cy)| cy.cmp(cx))
                .find(|o| o.is_ne())
                .unwrap_or_else(|| x.len().cmp(&y.len())),
            (Some(_), None) => Ordering::Less,
            (None, Some(_)) => Ordering::Greater,
            (None, None) => Ordering::Equal,
        })
        .then_with(|| id(a).cmp(&id(b)))
}

/// `os.path.basename`.
fn nombre_base(ruta: &str) -> &str {
    ruta.rsplit('/').next().unwrap_or(ruta)
}

/// `_modalidad_de(ruta)`: por la extensión (`os.path.splitext`) en minúsculas.
fn modalidad_de(ruta: &str) -> Option<&'static str> {
    let base = nombre_base(ruta).to_lowercase();
    let sin_puntos = base.trim_start_matches('.');
    let ext = sin_puntos.get(sin_puntos.rfind('.')?..)?;
    [
        ("imagen", &IMAGEN[..]),
        ("audio", &AUDIO[..]),
        ("video", &VIDEO[..]),
        ("3d", &TRES_D[..]),
    ]
    .into_iter()
    .find_map(|(modalidad, extensiones)| extensiones.contains(&ext).then_some(modalidad))
}

/// El código y el mensaje de un archivo de consulta rechazado.
type Rechazo = (&'static str, &'static str);

/// `consulta_archivo_entrada(idx, valor)`: la modalidad y la ruta real, o el rechazo.
fn archivo_de_consulta(
    rutas: &RutasBrida,
    valor: &str,
) -> Result<Result<(&'static str, String), Rechazo>, Fallo> {
    let entorno = rutas.entorno();
    if !valor.starts_with('/') {
        return Ok(Err((
            "entrada",
            "el archivo de consulta debe ser una ruta absoluta",
        )));
    }
    // `os.lstat` con un NUL lanza `ValueError`, que el original no recoge.
    if valor.contains('\0') {
        return Err(Fallo::Original);
    }
    let limpia = ruta_limpia(entorno, valor);
    let Ok(info) = std::fs::symlink_metadata(&limpia) else {
        return Ok(Err(("ruta", "el archivo de consulta no existe")));
    };
    if info.file_type().is_symlink() || tiene_enlace_en_ruta(entorno, &limpia) {
        return Ok(Err((
            "enlace",
            "el archivo de consulta es un enlace simbólico",
        )));
    }
    if !info.is_file() {
        return Ok(Err((
            "ruta",
            "el archivo de consulta no es un archivo regular",
        )));
    }
    let real = normalizar(entorno, &limpia);
    if !raices_configuradas(rutas)?
        .iter()
        .any(|(raiz, _)| dentro(entorno, &real, raiz))
    {
        return Ok(Err((
            "raiz",
            "el archivo de consulta no está dentro de una raíz configurada",
        )));
    }
    Ok(match modalidad_de(&real) {
        None => Err((
            "entrada",
            "el archivo de consulta no es una media soportada",
        )),
        Some("3d") => Err(("entrada", "3D no admite consulta por archivo")),
        Some(m) => Ok((m, real)),
    })
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn la_suma_es_la_compensada_de_python() {
        // `sum([1e16, 1.0, -1e16])` da 1.0 en Python 3.12; la suma ingenua, 0.0.
        assert!((suma([1e16, 1.0, -1e16]) - 1.0).abs() < f64::EPSILON);
        assert!(suma([]).abs() < f64::EPSILON);
    }

    #[test]
    fn los_limites_de_palabra_son_los_de_python() {
        let t = |s: &str| s.chars().collect::<Vec<char>>();
        let cuerpo = t("gato-negro azul");
        assert!(aparece_como_palabra(&t("gato"), &cuerpo));
        assert!(aparece_como_palabra(&t("negro"), &cuerpo));
        assert!(!aparece_como_palabra(&t("o-n"), &cuerpo));
        assert!(!aparece_como_palabra(&t("gat"), &cuerpo));
        // `\b` antes de un signo pide una letra delante: lo es «-negro» tras «gato».
        assert!(aparece_como_palabra(&t("-negro"), &cuerpo));
        assert!(!aparece_como_palabra(&t("-gato"), &cuerpo));
        assert!(!aparece_como_palabra(&t("gato-negro azul y más"), &cuerpo));
    }

    #[test]
    fn el_loopback_es_el_de_la_expresion_del_original() {
        assert_eq!(es_loopback("http://127.0.0.1:8737").ok(), Some(true));
        assert_eq!(es_loopback("http://LOCALHOST/v1").ok(), Some(true));
        assert_eq!(es_loopback("https://localhost").ok(), Some(true));
        assert_eq!(es_loopback("http://[::1]:8737").ok(), Some(false));
        assert_eq!(es_loopback("http://127.0.0.1:0").ok(), Some(false));
        assert_eq!(es_loopback("http://127.0.0.1:x").ok(), Some(false));
        assert_eq!(es_loopback("http://10.0.0.1:8737").ok(), Some(false));
        assert_eq!(es_loopback("ftp://127.0.0.1").ok(), Some(false));
        assert!(es_loopback("http://127.0.0.1\n").is_err());
    }

    #[test]
    fn la_modalidad_sale_de_la_extension() {
        assert_eq!(modalidad_de("/a/b.PNG"), Some("imagen"));
        assert_eq!(modalidad_de("/a/.png"), None);
        assert_eq!(modalidad_de("/a/x.tar.mp3"), Some("audio"));
        assert_eq!(modalidad_de("/a/x"), None);
    }
}
