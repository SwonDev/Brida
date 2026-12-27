//! `modelos-control buscar-semantico --json-stdin` (`busqueda_semantica.buscar_desde_stdin`): búsqueda
//! por significado en el catálogo, el inventario, las descargas, el historial y los artefactos.
//!
//! Se responde aquí la entrada que no cumple el contrato (con los filtros con tabla) y la búsqueda
//! entera en los ámbitos que no dependen de los metadatos de modelo: detectados, descargas, fichas y
//! actividad, el historial de conversaciones y los artefactos, solos o junto a esos ámbitos. Lo
//! guardado de X lo responde el original. La consulta pasa a facetas, los documentos se leen del disco
//! con los secretos redactados, el servicio local de embeddings da los vectores (en loopback y con un
//! presupuesto de 5 s) y los índices guardan los nuevos: `busqueda/index.json` y, junto a cada
//! conversación, el suyo. Todo lo que puede derivar se comprueba antes de la primera petición.

mod artefactos;
mod conversaciones;
mod documentos;
mod indice;
mod puntuacion;
mod servicio;
pub(super) use servicio::{Servicio, extraer_vectores, leer_respuesta};

use std::cmp::Ordering;
use std::fmt::Write as _;
use std::process::ExitCode;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use brida_nucleo::RutasBrida;
use brida_nucleo::estado::Fallo;
use brida_nucleo::json_py;
use serde_json::{Map, Number, Value};
use sha2::{Digest as _, Sha256};

use self::documentos::Documento;
use self::servicio::Num;
use super::artefactos::{es_loopback, minusculas, recortar};
use super::facetas::{Analisis, analizar, aplicar_filtro, etiquetas_de, valor_de_tabla};
use super::manifiesto::normpath;
use super::{arrancar, responder};

/// `MAX_STDIN`, `MAX_CONSULTA` y `MAX_RESULTADOS_CAP`.
const MAX_STDIN: usize = 16 * 1024;
const MAX_CONSULTA: usize = 500;
const MAX_LIMITE: i64 = 50;
/// El tope de `directorio_conversaciones`.
const MAX_DIRECTORIO: usize = 4096;
/// `AMBITOS`.
const AMBITOS: [&str; 10] = [
    "catalogo",
    "recomendaciones",
    "detectados",
    "descargas",
    "fichas",
    "actividad",
    "inventario",
    "conversaciones",
    "artefactos",
    "guardados_x",
];
/// Los filtros cuyo valor se contrasta con una tabla (`consultas_facetas`, `fabricantes`).
const FILTROS_DE_TABLA: [&str; 6] = [
    "fabricante",
    "formato",
    "cuantizacion",
    "modalidad",
    "motor",
    "licencia",
];
/// `URL_DEFAULT`: el servicio local de `EmbeddingGemma`.
const URL_DEFECTO: &str = "http://127.0.0.1:8737";
/// `TIMEOUT_S`: el presupuesto de toda la búsqueda con el servicio.
const PRESUPUESTO: Duration = Duration::from_secs(5);
/// El aviso cuando no queda ningún documento que leer.
const SIN_DOCUMENTOS: &str = "No hay documentos en disco para los ámbitos pedidos";
/// `AVISO_RESERVA`.
const AVISO_RESERVA: &str =
    "La búsqueda por significado no respondió en 5 s; se muestran resultados por palabras";
/// Los otros dos motivos por los que se busca por palabras.
const AVISO_SOLO_FILTROS: &str =
    "Solo hay filtros, sin texto que buscar: se muestran resultados por palabras";
const AVISO_FUERA_DEL_MAC: &str =
    "La dirección del servicio no está en este Mac: se muestran resultados por palabras";

/// Responde `buscar-semantico` o declina (`None`) antes de imprimir nada.
pub(super) fn ejecutar(argumentos: &[String]) -> Option<ExitCode> {
    let rutas = arrancar(argumentos)?;
    // Otra forma lanza `ValueError` en el despachador, que responde su error interno.
    let respuesta = if argumentos.get(1..)? == ["--json-stdin"] {
        buscar(&rutas)
    } else {
        Err(Fallo::excepcion())
    };
    responder(&rutas, respuesta)
}

/// `_entrada_invalida()`.
fn entrada_invalida() -> Map<String, Value> {
    salida_error(
        "formato",
        "entrada no válida; use JSON con consulta (≤500 caracteres), ambitos, limite (1-50) y \
         filtros (opcional)",
    )
}

/// `_error(codigo, mensaje)`: el error con todos los demás campos vacíos y sin modo.
fn salida_error(codigo: &str, mensaje: &str) -> Map<String, Value> {
    let mut error = Map::new();
    error.insert("codigo".into(), Value::from(codigo));
    error.insert("mensaje".into(), Value::from(mensaje));
    [
        ("version_contrato", Value::from(1)),
        ("error", Value::Object(error)),
        ("modo", Value::Null),
        ("aviso", Value::Null),
        ("resultados", Value::Array(Vec::new())),
        ("facetas", Value::Array(Vec::new())),
        ("avisos", Value::Array(Vec::new())),
        ("facetas_filtros", Value::Object(Map::new())),
        ("recuentos", Value::Object(Map::new())),
        ("texto_libre", Value::from("")),
    ]
    .into_iter()
    .map(|(k, v)| (k.to_owned(), v))
    .collect()
}

/// `buscar_desde_stdin()`: la entrada, validada, y la búsqueda si sus ámbitos se leen aquí.
fn buscar(rutas: &RutasBrida) -> Result<Map<String, Value>, Fallo> {
    // Un stdin que no es UTF-8 lo decodifica el original a su manera.
    let texto = crate::entrada::texto_limitado(MAX_STDIN).map_err(|()| Fallo::Original)?;
    let Some(texto) = texto else {
        return Ok(entrada_invalida());
    };
    let Some(datos) = json_py::cargar(texto)? else {
        return Ok(entrada_invalida());
    };
    let Some(entrada) = validar(&datos)? else {
        return Ok(entrada_invalida());
    };
    if entrada.ambitos.iter().any(|a| a == artefactos::AMBITO) {
        return artefactos::buscar(rutas, &entrada);
    }
    // Un ámbito que no se lee aquí deriva al leer los documentos, antes de cualquier petición.
    resolver(rutas, &entrada)
}

/// Una entrada válida (`_validar`), con los filtros ya normalizados.
#[derive(Debug)]
struct Entrada {
    consulta: String,
    ambitos: Vec<String>,
    limite: usize,
    filtros: Map<String, Value>,
    /// `directorio_conversaciones`, si se pide el historial.
    directorio: Option<String>,
}

/// `_validar(datos)`: la entrada, o `None` si el original la rechaza (cualquier excepción da el
/// mismo error). `Err(Original)` si un filtro de tabla solo lo juzga el original.
fn validar(datos: &Value) -> Result<Option<Entrada>, Fallo> {
    let Some(datos) = datos.as_object() else {
        return Ok(None);
    };
    let consulta = datos.get("consulta").and_then(Value::as_str).map(recortar);
    let Some(consulta) = consulta.filter(|c| !c.is_empty() && c.chars().count() <= MAX_CONSULTA)
    else {
        return Ok(None);
    };
    let Some(ambitos) = datos.get("ambitos").and_then(ambitos_validos) else {
        return Ok(None);
    };
    let limite = datos.get("limite").and_then(Value::as_i64);
    let Some(limite) = limite
        .filter(|l| (1..=MAX_LIMITE).contains(l))
        .and_then(|l| usize::try_from(l).ok())
    else {
        return Ok(None);
    };
    let Some(filtros) = filtros(datos.get("filtros"))? else {
        return Ok(None);
    };
    if !directorio_valido(datos.get("directorio_conversaciones"), &ambitos) {
        return Ok(None);
    }
    Ok(Some(Entrada {
        consulta: consulta.to_owned(),
        ambitos: ambitos.into_iter().map(str::to_owned).collect(),
        limite,
        filtros,
        directorio: datos
            .get("directorio_conversaciones")
            .and_then(Value::as_str)
            .map(str::to_owned),
    }))
}

/// Una lista no vacía de ámbitos conocidos y sin repetir. Un elemento que no es un texto o no se
/// puede meter en un `set` también la invalida.
fn ambitos_validos(valor: &Value) -> Option<Vec<&str>> {
    let lista = valor.as_array().filter(|l| !l.is_empty())?;
    let mut vistos: Vec<&str> = Vec::with_capacity(lista.len());
    for ambito in lista {
        let ambito = ambito.as_str().filter(|a| AMBITOS.contains(a))?;
        if vistos.contains(&ambito) {
            return None;
        }
        vistos.push(ambito);
    }
    Some(vistos)
}

/// Un número de Python que no es `bool` y no es negativo (`v < 0` sin excepción).
fn no_negativo(valor: &Value) -> bool {
    valor
        .as_number()
        .and_then(Number::as_f64)
        .is_some_and(|v| v >= 0.0)
}

/// Un número que `f64` representa sin pérdida, para comparar dos como Python.
fn exacto(valor: &Value) -> Option<f64> {
    let numero = valor.as_number()?;
    if numero.is_f64() {
        return numero.as_f64();
    }
    let entero = numero.as_i64()?;
    let limite = 1_i64 << 53;
    (-limite..=limite)
        .contains(&entero)
        .then(|| numero.as_f64())
        .flatten()
}

/// `float(n)` de un número de JSON.
fn real(valor: &Value) -> Value {
    valor
        .as_f64()
        .and_then(Number::from_f64)
        .map_or(Value::Null, Value::Number)
}

/// `{"min": …, "max": …}` con los extremos dados como reales.
fn rango(pares: &[(&str, Option<&Value>)]) -> Value {
    Value::Object(
        pares
            .iter()
            .map(|(k, v)| ((*k).to_owned(), v.map_or(Value::Null, real)))
            .collect(),
    )
}

/// `_validar_filtros(filtros)`: los filtros normalizados (los textos recortados y en minúsculas,
/// los números como reales), o `None` si alguno no vale.
fn filtros(filtros: Option<&Value>) -> Result<Option<Map<String, Value>>, Fallo> {
    let filtros = match filtros {
        None | Some(Value::Null) => return Ok(Some(Map::new())),
        Some(Value::Object(filtros)) => filtros,
        Some(_) => return Ok(None),
    };
    let mut normalizados = Map::new();
    for (clave, valor) in filtros {
        let normal = match (clave.as_str(), valor) {
            (_, Value::Null) => {
                let conocida = [
                    "moe",
                    "cabe",
                    "tamano_gib",
                    "parametros_totales",
                    "parametros_activos",
                ]
                .contains(&clave.as_str())
                    || FILTROS_DE_TABLA.contains(&clave.as_str());
                if conocida {
                    continue;
                }
                None
            }
            ("moe", Value::Bool(_)) | ("cabe", Value::Bool(true)) => Some(valor.clone()),
            ("tamano_gib", Value::Object(r)) if tamano_valido(r) => {
                let extremo = |k| r.get(k).filter(|v| !v.is_null());
                Some(rango(&[("min", extremo("min")), ("max", extremo("max"))]))
            }
            ("parametros_totales" | "parametros_activos", Value::Number(_)) => {
                no_negativo(valor).then(|| rango(&[("min", Some(valor))]))
            }
            ("parametros_totales" | "parametros_activos", Value::Object(r)) => r
                .get("min")
                .filter(|m| no_negativo(m))
                .map(|m| rango(&[("min", Some(m))])),
            (clave, Value::String(v)) => {
                valor_de_tabla(clave, v)?.then(|| Value::from(recortar(v).to_lowercase()))
            }
            _ => None,
        };
        let Some(normal) = normal else {
            return Ok(None);
        };
        normalizados.insert(clave.clone(), normal);
    }
    Ok(Some(normalizados))
}

/// `tamano_gib`: `{min, max}` con al menos uno, ninguno negativo y `min <= max`.
fn tamano_valido(rango: &Map<String, Value>) -> bool {
    let extremo = |k| rango.get(k).filter(|v| !v.is_null());
    let (minimo, maximo) = (extremo("min"), extremo("max"));
    if minimo.is_some_and(|v| !no_negativo(v)) || maximo.is_some_and(|v| !no_negativo(v)) {
        return false;
    }
    match (minimo, maximo) {
        (None, None) => false,
        // Dos enteros enormes se comparan exactos en Python: si `f64` no basta, lo juzga el original.
        (Some(a), Some(b)) => !matches!((exacto(a), exacto(b)), (Some(a), Some(b)) if a > b),
        _ => true,
    }
}

/// `directorio_conversaciones`: con el ámbito `conversaciones`, una ruta absoluta ya normalizada de
/// hasta 4096 caracteres y sin NUL; sin él, ausente o `null`.
fn directorio_valido(directorio: Option<&Value>, ambitos: &[&str]) -> bool {
    if !ambitos.contains(&"conversaciones") {
        return directorio.is_none_or(Value::is_null);
    }
    directorio.and_then(Value::as_str).is_some_and(|d| {
        !d.is_empty()
            && d.chars().count() <= MAX_DIRECTORIO
            && !d.contains('\0')
            && d.starts_with('/')
            && normpath(d) == d.trim_end_matches('/')
    })
}

/// La salida de una búsqueda sin error, con el modo semántico de partida.
fn salida_base() -> Map<String, Value> {
    [
        ("version_contrato", Value::from(1)),
        ("error", Value::Null),
        ("modo", Value::from("semantico")),
        ("aviso", Value::Null),
        ("resultados", Value::Array(Vec::new())),
        ("facetas", Value::Array(Vec::new())),
        ("avisos", Value::Array(Vec::new())),
        ("facetas_filtros", Value::Object(Map::new())),
        ("recuentos", Value::Object(Map::new())),
        ("texto_libre", Value::from("")),
    ]
    .into_iter()
    .map(|(k, v)| (k.to_owned(), v))
    .collect()
}

/// `_hash(texto)`: el SHA-256 en hexadecimal.
fn resumen(texto: &str) -> String {
    Sha256::digest(texto.as_bytes())
        .iter()
        .fold(String::with_capacity(64), |mut hex, byte| {
            let _ = write!(hex, "{byte:02x}");
            hex
        })
}

/// Una URL que `urllib` y `ureq` tratan igual: `http`, sin credenciales, consulta ni fragmento y
/// sin ceros a la izquierda en el puerto.
pub(super) fn url_sencilla(url: &str) -> bool {
    url.starts_with("http://")
        && !url.contains(":0")
        && url
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b":/._~-".contains(&b))
}

/// Un documento con lo que lleva a la puntuación.
struct Candidato<'a> {
    doc: &'a Documento,
    hash: String,
    /// El vector del índice o el recién pedido (crudo, para guardarlo, y operable).
    vector: Option<(Vec<Value>, Vec<Num>)>,
    nuevo: bool,
    /// La posición de su índice en la lista de índices.
    indice: usize,
}

/// Las facetas de la consulta con los filtros explícitos encima. El original quita además las nulas
/// y los rangos sin extremos, pero ni el análisis ni los filtros normalizados dan ninguno.
fn unir_facetas(
    de_consulta: &Map<String, Value>,
    filtros: &Map<String, Value>,
) -> Map<String, Value> {
    let mut facetas = de_consulta.clone();
    for (clave, valor) in filtros {
        facetas.insert(clave.clone(), valor.clone());
    }
    facetas
}

/// `_url_servicio()`: la de `GESTOR_EMBEDDINGS_URL` o la local, sin la barra final.
fn url_servicio(rutas: &RutasBrida) -> String {
    rutas
        .entorno()
        .var_no_vacia("GESTOR_EMBEDDINGS_URL")
        .unwrap_or(URL_DEFECTO)
        .trim_end_matches('/')
        .to_owned()
}

/// `buscar(datos)` desde la validación: facetas, documentos, embeddings, índice y resultados.
fn resolver(rutas: &RutasBrida, e: &Entrada) -> Result<Map<String, Value>, Fallo> {
    let analisis = analisis(e)?;
    let facetas = unir_facetas(&analisis.facetas, &e.filtros);
    // `cabe` hace que el original lea el perfil de la máquina (y lo guarde): eso queda allí.
    if facetas.contains_key("cabe") {
        return Err(Fallo::Original);
    }
    let etiquetas = etiquetas_de(&facetas);
    let texto_semantico = recortar(&analisis.texto_libre);
    let docs = documentos::leer(rutas, &e.ambitos, e.directorio.as_deref())?;

    let mut salida = salida_base();
    let lista = |l: &[String]| Value::Array(l.iter().cloned().map(Value::from).collect());
    salida.insert("facetas".into(), lista(&etiquetas));
    salida.insert("avisos".into(), lista(&analisis.avisos));
    let url = url_servicio(rutas);
    let historial = e.ambitos.iter().any(|a| a == "conversaciones");
    let en_loopback = es_loopback(&url)?;
    let permitido = en_loopback && (!historial || historial_permitido(&url, rutas));
    if docs.is_empty() {
        salida.insert("modo".into(), Value::from("texto"));
        salida.insert("aviso".into(), Value::from(SIN_DOCUMENTOS));
        return Ok(salida);
    }
    let plazo = Instant::now() + PRESUPUESTO;

    // Lo que no depende de los vectores se resuelve antes de preguntar al servicio: así, si algo
    // lo tiene que resolver el original, este nunca ve una petición repetida.
    let mut pasan = pasan(&e.consulta, &facetas, &docs)?;
    let (indices, de_cada) = cargar_indices(rutas, &docs)?;
    let mut candidatos = candidatos(&docs, &de_cada, &indices)?;
    if !texto_semantico.is_empty() && en_loopback && !url_sencilla(&url) {
        return Err(Fallo::Original);
    }

    let servicio = Servicio { url: &url, plazo };
    let consulta_vec = if !texto_semantico.is_empty() && permitido {
        servicio
            .consulta(texto_semantico)?
            .map(|v| servicio::vector(&v))
            .transpose()?
    } else {
        None
    };
    if consulta_vec.is_some() {
        pedir_documentos(&servicio, &mut candidatos)?;
    }
    let borrados = guardar_indices(&indices, &candidatos);

    let modo_vacio = if consulta_vec.is_some() {
        "semantico"
    } else {
        "texto"
    };
    salida.insert("facetas_filtros".into(), Value::Object(facetas));
    salida.insert(
        "texto_libre".into(),
        Value::from(analisis.texto_libre.as_str()),
    );
    if candidatos.iter().all(|c| borrados.contains(&c.indice)) {
        salida.insert("modo".into(), Value::from(modo_vacio));
        salida.insert("aviso".into(), Value::from(SIN_DOCUMENTOS));
        return Ok(salida);
    }
    pasan.retain(|(i, _)| {
        candidatos
            .get(*i)
            .is_some_and(|c| !borrados.contains(&c.indice))
    });
    let pasan_docs = pasan.iter().filter_map(|(i, _)| docs.get(*i));
    let recuentos = puntuacion::recuentos(pasan_docs.map(puntuacion::de_documento))?;
    salida.insert("recuentos".into(), Value::Object(recuentos));
    if pasan.is_empty() {
        salida.insert("modo".into(), Value::from(modo_vacio));
        salida.insert(
            "aviso".into(),
            Value::from(format!(
                "Ningún documento cumple las facetas: {}",
                etiquetas.join(", ")
            )),
        );
    } else {
        let semantico = consulta_vec.as_deref().filter(|q| {
            pasan.iter().all(|(i, _)| {
                candidatos
                    .get(*i)
                    .and_then(|c| c.vector.as_ref())
                    .is_some_and(|(_, v)| v.len() == q.len())
            })
        });
        let (modo, aviso) = match semantico {
            Some(_) => ("semantico", None),
            None if texto_semantico.is_empty() => ("texto", Some(AVISO_SOLO_FILTROS)),
            None if !permitido => ("texto", Some(AVISO_FUERA_DEL_MAC)),
            None => ("texto", Some(AVISO_RESERVA)),
        };
        salida.insert("modo".into(), Value::from(modo));
        salida.insert("aviso".into(), aviso.map_or(Value::Null, Value::from));
        let filas = puntuar(&candidatos, &pasan, semantico, e.limite);
        salida.insert("resultados".into(), Value::Array(filas));
    }
    Ok(salida)
}

/// El análisis de la consulta. En una búsqueda solo del historial los nombres de modelo no son
/// facetas: llegan tal cual al embedding de la conversación.
fn analisis(e: &Entrada) -> Result<Analisis, Fallo> {
    if e.ambitos == ["conversaciones"] {
        return Ok(Analisis {
            facetas: Map::new(),
            texto_libre: e.consulta.clone(),
            avisos: Vec::new(),
        });
    }
    analizar(&e.consulta)
}

/// Los documentos que cumplen las facetas, con su puntuación literal. Sus recuentos se rehacen si
/// se borra una conversación, así que se comprueba ya que cualquiera de ellos se puede contar.
fn pasan(
    consulta: &str,
    facetas: &Map<String, Value>,
    docs: &[Documento],
) -> Result<Vec<(usize, f64)>, Fallo> {
    let consulta_norm = minusculas(consulta)?;
    let mut pasan = Vec::new();
    for (i, doc) in docs.iter().enumerate() {
        if aplicar_filtro(facetas, doc.facetas.as_ref())? {
            puntuacion::recuentos(Some(puntuacion::de_documento(doc)))?;
            pasan.push((i, puntuacion::literal(&consulta_norm, doc)?));
        }
    }
    Ok(pasan)
}

/// `_loopback_conversaciones(url)`: el historial solo sale a `http://127.0.0.1`, sin ruta, en el
/// puerto 8737 (cualquiera en una prueba aislada). La URL ya es sencilla cuando cuenta.
fn historial_permitido(url: &str, rutas: &RutasBrida) -> bool {
    let Some(resto) = url.strip_prefix("http://").filter(|_| url_sencilla(url)) else {
        return false;
    };
    let (red, ruta) = resto.split_once('/').unwrap_or((resto, ""));
    let (host, puerto) = red.split_once(':').unwrap_or((red, ""));
    if !ruta.is_empty() || !host.eq_ignore_ascii_case("127.0.0.1") {
        return false;
    }
    // `partes.port or 80`: sin puerto, el 80 (una URL sencilla no lleva el 0 ni ceros delante);
    // uno que no es un número o se sale de rango lanza.
    let puerto = if puerto.is_empty() {
        80
    } else {
        match puerto.parse::<u32>() {
            Ok(p) if p <= 65_535 => p,
            _ => return false,
        }
    };
    if rutas.aislado() {
        puerto >= 1
    } else {
        puerto == 8737
    }
}

/// Un índice: su ruta y sus entradas.
type Indice = (String, Map<String, Value>);

/// Los índices de los documentos, en el orden en que aparecen (el global y el privado de cada
/// conversación), y el de cada documento. `Err(Original)` si alguno solo lo lee o lo recorta bien
/// el original.
fn cargar_indices(
    rutas: &RutasBrida,
    docs: &[Documento],
) -> Result<(Vec<Indice>, Vec<usize>), Fallo> {
    let global = rutas.estado("busqueda/index.json");
    let mut indices: Vec<Indice> = Vec::new();
    let mut de_cada = Vec::with_capacity(docs.len());
    for doc in docs {
        let ruta = doc.indice.as_deref().unwrap_or(&global);
        let posicion = if let Some(posicion) = indices.iter().position(|(r, _)| r == ruta) {
            posicion
        } else {
            indices.push((ruta.to_owned(), indice::cargar(ruta)?));
            indices.len() - 1
        };
        de_cada.push(posicion);
    }
    for (posicion, (_, cache)) in indices.iter().enumerate() {
        let suyos = de_cada.iter().filter(|p| **p == posicion).count();
        indice::comprobar_tope(cache, suyos)?;
    }
    Ok((indices, de_cada))
}

/// Los documentos con su resumen y, si su índice ya lo tiene para ese mismo texto, su vector.
fn candidatos<'a>(
    docs: &'a [Documento],
    de_cada: &[usize],
    indices: &[Indice],
) -> Result<Vec<Candidato<'a>>, Fallo> {
    let mut candidatos = Vec::with_capacity(docs.len());
    for (doc, indice) in docs.iter().zip(de_cada.iter().copied()) {
        let hash = resumen(&doc.texto);
        let vector = match indices.get(indice).and_then(|(_, cache)| cache.get(&hash)) {
            Some(entrada) if entrada.get("texto").and_then(Value::as_str) == Some(&doc.texto) => {
                let crudo = entrada
                    .get("embedding")
                    .and_then(Value::as_array)
                    .cloned()
                    .unwrap_or_default();
                let operable = servicio::vector(&crudo)?;
                Some((crudo, operable))
            }
            _ => None,
        };
        candidatos.push(Candidato {
            doc,
            hash,
            vector,
            nuevo: false,
            indice,
        });
    }
    Ok(candidatos)
}

/// Guarda cada índice en el orden en que aparecen sus documentos y da los de las conversaciones que
/// ya no están en disco (o cuyo índice no se pudo guardar), que salen de los resultados.
fn guardar_indices(indices: &[Indice], candidatos: &[Candidato<'_>]) -> Vec<usize> {
    let ahora = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0.0, |d| d.as_secs_f64());
    let mut borrados = Vec::new();
    for (posicion, (ruta, cache)) in indices.iter().enumerate() {
        let suyos: Vec<&Candidato<'_>> =
            candidatos.iter().filter(|c| c.indice == posicion).collect();
        if suyos.iter().any(|c| c.doc.ambito == "conversaciones") {
            if !guardar_privado(ruta, cache, &suyos, ahora) {
                borrados.push(posicion);
            }
        } else {
            guardar_global(ruta, cache, &suyos, ahora);
        }
    }
    borrados
}

/// La entrada nueva de un vector recién pedido.
fn entrada_nueva(c: &Candidato<'_>, ahora: f64) -> Option<Value> {
    let (crudo, _) = c.vector.as_ref().filter(|_| c.nuevo)?;
    let entrada: Map<String, Value> = [
        ("embedding".to_owned(), Value::Array(crudo.clone())),
        ("texto".to_owned(), Value::from(c.doc.texto.as_str())),
        ("fecha".to_owned(), Value::from(ahora)),
    ]
    .into_iter()
    .collect();
    Some(Value::Object(entrada))
}

/// La entrada del índice para ese mismo texto.
fn entrada_previa<'a>(cache: &'a Map<String, Value>, c: &Candidato<'_>) -> Option<&'a Value> {
    cache
        .get(&c.hash)
        .filter(|en| en.get("texto").and_then(Value::as_str) == Some(c.doc.texto.as_str()))
}

/// El índice privado de una conversación: solo los mensajes que siguen en ella, así que su borrado
/// también se lleva los vectores. Se escribe con el cerrojo de la carpeta y solo si la
/// conversación sigue en disco; `false` si no está o algo falla.
fn guardar_privado(
    ruta: &str,
    cache: &Map<String, Value>,
    suyos: &[&Candidato<'_>],
    ahora: f64,
) -> bool {
    let mut actualizados = Map::new();
    for c in suyos {
        if let Some(entrada) = entrada_previa(cache, c)
            .cloned()
            .or_else(|| entrada_nueva(c, ahora))
        {
            actualizados.insert(c.hash.clone(), entrada);
        }
    }
    conversaciones::con_bloqueo(ruta, |carpeta| {
        if !conversaciones::presente(carpeta, ruta) {
            return Ok(false);
        }
        if actualizados != *cache {
            indice::guardar(ruta, actualizados)?;
        }
        Ok(true)
    })
    .unwrap_or(false)
}

/// El índice global con los vectores nuevos: los de los documentos en su orden (los que ya
/// estaban, tal cual) y detrás el resto del índice. Solo se escribe si hay alguno nuevo; un error
/// al guardarlo no cambia la respuesta.
fn guardar_global(ruta: &str, cache: &Map<String, Value>, suyos: &[&Candidato<'_>], ahora: f64) {
    if !suyos.iter().any(|c| c.nuevo) {
        return;
    }
    let mut indice = Map::new();
    for c in suyos {
        if let Some(entrada) = entrada_nueva(c, ahora).or_else(|| entrada_previa(cache, c).cloned())
        {
            indice.insert(c.hash.clone(), entrada);
        }
    }
    for (h, v) in cache {
        if !indice.contains_key(h) {
            indice.insert(h.clone(), v.clone());
        }
    }
    let _ = indice::guardar(ruta, indice);
}

/// Los vectores de los documentos que el índice no tenía, por lotes y dentro del plazo.
fn pedir_documentos(
    servicio: &Servicio<'_>,
    candidatos: &mut [Candidato<'_>],
) -> Result<(), Fallo> {
    let sin_vector: Vec<usize> = (0..candidatos.len())
        .filter(|i| candidatos.get(*i).is_some_and(|c| c.vector.is_none()))
        .collect();
    if sin_vector.is_empty() {
        return Ok(());
    }
    let textos: Vec<&str> = sin_vector
        .iter()
        .filter_map(|i| candidatos.get(*i).map(|c| c.doc.texto.as_str()))
        .collect();
    let vectores = servicio.documentos(&textos)?;
    for (i, crudo) in sin_vector.into_iter().zip(vectores) {
        let operable = servicio::vector(&crudo)?;
        if let Some(c) = candidatos.get_mut(i) {
            c.vector = Some((crudo, operable));
            c.nuevo = true;
        }
    }
    Ok(())
}

/// La puntuación de los documentos que cumplen las facetas, ordenada y con una fila por modelo:
/// el coseno con la consulta (y el literal para desempatar) o, en modo texto, el literal.
fn puntuar(
    candidatos: &[Candidato<'_>],
    pasan: &[(usize, f64)],
    consulta: Option<&[Num]>,
    limite: usize,
) -> Vec<Value> {
    let mut filas: Vec<(&Documento, f64, f64)> = pasan
        .iter()
        .filter_map(|(i, literal)| {
            let c = candidatos.get(*i)?;
            let puntuacion = match (consulta, &c.vector) {
                (Some(q), Some((_, v))) => servicio::coseno(q, v),
                _ => *literal,
            };
            Some((c.doc, puntuacion, *literal))
        })
        .collect();
    // `(-puntuación, -literal, id)`; en modo texto la puntuación es el literal. Los vectores
    // acotados dan siempre números finitos.
    filas.sort_by(|a, b| {
        b.1.partial_cmp(&a.1)
            .unwrap_or(Ordering::Equal)
            .then_with(|| b.2.partial_cmp(&a.2).unwrap_or(Ordering::Equal))
            .then_with(|| a.0.id.cmp(&b.0.id))
    });
    puntuacion::unicos_por_modelo(filas.into_iter().map(|(d, p, _)| (d, p)))
        .into_iter()
        .take(limite)
        .map(|(doc, p, ambitos)| {
            let fila: Map<String, Value> = [
                ("id", Value::from(doc.id.as_str())),
                ("ambito", Value::from(doc.ambito)),
                (
                    "ambitos",
                    Value::Array(ambitos.into_iter().map(Value::from).collect()),
                ),
                ("titulo", Value::from(doc.titulo.as_str())),
                ("puntuacion", Value::from(json_py::redondear(p, 4))),
                ("procedencia", Value::from(doc.procedencia.as_str())),
                ("fragmento", Value::from(puntuacion::fragmento(&doc.texto))),
                (
                    "facetas",
                    Value::Object(doc.facetas.clone().unwrap_or_default()),
                ),
            ]
            .into_iter()
            .map(|(k, v)| (k.to_owned(), v))
            .collect();
            Value::Object(fila)
        })
        .collect()
}

#[cfg(test)]
mod pruebas {
    use super::*;
    use serde_json::json;

    fn base() -> Value {
        json!({"consulta": "qwen", "ambitos": ["catalogo"], "limite": 5})
    }

    fn con(campos: Value) -> bool {
        let mut datos = base();
        if let (Some(objeto), Value::Object(campos)) = (datos.as_object_mut(), campos) {
            objeto.extend(campos);
        }
        validar(&datos).expect("se valida aquí").is_some()
    }

    #[test]
    fn la_validacion_sigue_a_python() {
        assert!(con(json!({})));
        assert!(!con(json!({"limite": 0})) && !con(json!({"limite": -1})));
        assert!(!con(json!({"filtros": {"tamano_gib": {"min": -0.5}}})));
        assert!(!con(json!({"filtros": {"parametros_totales": -0.25}})));
        let largo = |n: usize| format!("/{}", "a".repeat(n - 1));
        let conversaciones =
            |d: String| con(json!({"ambitos": ["conversaciones"], "directorio_conversaciones": d}));
        assert!(conversaciones(largo(4096)) && !conversaciones(largo(4097)));
        assert!(con(json!({"limite": 50, "filtros": null})));
        assert!(
            !con(json!({"limite": 51}))
                && !con(json!({"limite": 5.0}))
                && !con(json!({"limite": true}))
        );
        assert!(
            !con(json!({"consulta": " \u{2003} "})) && !con(json!({"consulta": "x".repeat(501)}))
        );
        assert!(con(json!({"consulta": format!(" {} ", "ñ".repeat(500))})));
        assert!(
            !con(json!({"ambitos": ["catalogo", "catalogo"]})) && !con(json!({"ambitos": [[1]]}))
        );
        assert!(con(json!({"ambitos": ["guardados_x", "artefactos"]})));
        assert!(!con(json!({"directorio_conversaciones": "/x"})));
        assert!(con(json!({"directorio_conversaciones": null})));
    }

    #[test]
    fn los_filtros_siguen_a_python() {
        let filtro = |f: Value| con(json!({"filtros": f}));
        assert!(filtro(
            json!({"moe": false, "cabe": true, "formato": " GGUF", "motor": null})
        ));
        assert!(
            !filtro(json!({"formato": "cualquiera"})) && !filtro(json!({"fabricante": "Otro"}))
        );
        assert!(filtro(
            json!({"fabricante": "Qwen", "cuantizacion": "Q4_K_M", "licencia": "mit"})
        ));
        assert!(
            !filtro(json!({"cabe": false})) && !filtro(json!({"otra": 1})) && !filtro(json!([]))
        );
        assert!(!filtro(json!({"formato": 5})) && !filtro(json!({"moe": 1})));
        assert!(
            filtro(json!({"tamano_gib": {"min": 1, "max": 1.0}}))
                && filtro(json!({"tamano_gib": {"max": 0}}))
        );
        assert!(
            !filtro(json!({"tamano_gib": {"min": 2, "max": 1}}))
                && !filtro(json!({"tamano_gib": {}}))
        );
        assert!(
            !filtro(json!({"tamano_gib": {"min": -1}}))
                && !filtro(json!({"tamano_gib": {"min": true}}))
        );
        assert!(filtro(
            json!({"tamano_gib": {"min": 9_007_199_254_740_993_u64, "max": 9_007_199_254_740_992_u64}})
        ));
        assert!(filtro(
            json!({"parametros_totales": 7, "parametros_activos": {"min": 0.5}})
        ));
        assert!(
            !filtro(json!({"parametros_totales": -1}))
                && !filtro(json!({"parametros_activos": {}}))
        );
        assert!(
            !filtro(json!({"parametros_totales": true}))
                && !filtro(json!({"parametros_activos": "7"}))
        );
    }

    #[test]
    fn los_filtros_se_normalizan_como_en_python() {
        let normal = |f: Value| {
            filtros(Some(&f))
                .expect("se valida aquí")
                .map(Value::Object)
        };
        assert_eq!(
            normal(
                json!({"formato": " GGUF ", "moe": false, "motor": null, "tamano_gib": {"max": 3}})
            ),
            Some(json!({"formato": "gguf", "moe": false, "tamano_gib": {"min": null, "max": 3.0}}))
        );
        assert_eq!(
            normal(json!({"parametros_totales": 7, "parametros_activos": {"min": 0.5, "max": 1}})),
            Some(json!({"parametros_totales": {"min": 7.0}, "parametros_activos": {"min": 0.5}}))
        );
        assert_eq!(
            normal(json!({"tamano_gib": {"min": 1, "max": null}, "cabe": true})),
            Some(json!({"tamano_gib": {"min": 1.0, "max": null}, "cabe": true}))
        );
        assert_eq!(normal(json!({"otra": null})), None);
        assert_eq!(resumen("a").len(), 64);
        assert!(url_sencilla("http://127.0.0.1:8737/x") && !url_sencilla("https://localhost"));
        assert!(!url_sencilla("http://127.0.0.1:08737") && !url_sencilla("http://a/?b"));
    }

    #[test]
    fn el_directorio_es_absoluto_y_normalizado() {
        let dir = |d: &str| directorio_valido(Some(&Value::from(d)), &["conversaciones"]);
        assert!(dir("/a/b") && dir("/a/b/") && dir("//a"));
        assert!(
            !dir("/")
                && !dir("a/b")
                && !dir("/a/../b")
                && !dir("/a//b")
                && !dir("///a")
                && !dir("/a\0")
        );
        assert!(!directorio_valido(None, &["conversaciones"]));
    }
}
