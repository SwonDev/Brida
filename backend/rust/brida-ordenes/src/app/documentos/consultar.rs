//! `documentos consultar <id> --json-stdin` (`documentos.consultar`): la búsqueda por significado en
//! una colección.
//!
//! Antes de buscar, el original reindexa la colección. Aquí se responde cuando ese reindexado no
//! cambia nada: los mismos archivos, sin cambios de tamaño y fecha (o con el mismo contenido) y las
//! URL ya ingeridas. Lo que exige extraer texto, pedir embeddings de documentos o reescribir el
//! índice (un archivo nuevo, cambiado o borrado, una URL nueva, otro modelo) lo resuelve el
//! original, y siempre antes de la primera petición.

use std::collections::BTreeSet;
use std::fs::{self, File};
use std::io::Read as _;
use std::os::unix::fs::MetadataExt as _;
use std::time::{Duration, Instant};

use brida_nucleo::RutasBrida;
use brida_nucleo::estado::Fallo;
use brida_nucleo::json_py;
use serde_json::{Map, Value};
use sha2::{Digest as _, Sha256};

use super::super::artefactos::{coseno, es_loopback, minusculas, recortar, unir};
use super::super::buscar_semantico::{Servicio, extraer_vectores, url_sencilla};
use super::super::{error, ok};
use super::{
    Campos, MAX_CONSULTA, MODELO_DEFECTO, MODELO_MISTRAL, URL_DEFECTO, cerrojo, id_valido,
    identidad, leer_indice, modelo_embed, sin_trabajo,
};

/// `MAX_K`.
const MAX_K: u64 = 20;
/// `MAX_ARCHIVO`.
const MAX_ARCHIVO: u64 = 8 * 1024 * 1024;
/// `UMBRAL_MINIMO`.
const UMBRAL: f64 = 0.25;
/// `TIMEOUT_S` de la consulta.
const PLAZO: Duration = Duration::from_secs(5);
/// `MODELO_CONSULTA`.
const MODELO_CONSULTA: &str = "embeddinggemma-2:query";
/// `_EXTENSIONES_SOPORTADO`.
const EXTENSIONES: [&str; 63] = [
    ".md",
    ".markdown",
    ".txt",
    ".text",
    ".log",
    ".rst",
    ".py",
    ".pyw",
    ".js",
    ".mjs",
    ".cjs",
    ".ts",
    ".tsx",
    ".jsx",
    ".vue",
    ".svelte",
    ".swift",
    ".m",
    ".mm",
    ".java",
    ".kt",
    ".kts",
    ".go",
    ".rs",
    ".c",
    ".cc",
    ".cpp",
    ".cxx",
    ".h",
    ".hpp",
    ".hxx",
    ".cs",
    ".rb",
    ".pl",
    ".sh",
    ".zsh",
    ".bash",
    ".ps1",
    ".yaml",
    ".yml",
    ".json",
    ".toml",
    ".ini",
    ".cfg",
    ".conf",
    ".xml",
    ".html",
    ".htm",
    ".css",
    ".scss",
    ".sql",
    ".csv",
    ".gitignore",
    ".editorconfig",
    ".lua",
    ".scala",
    ".clj",
    ".hs",
    ".erl",
    ".ex",
    ".exs",
    ".pdf",
    ".docx",
];

/// `consultar(id, consulta, k)`.
pub(super) fn consultar(rutas: &RutasBrida, id: &str, datos: &Campos) -> Result<Campos, Fallo> {
    if !id_valido(id) {
        return Ok(error(
            "coleccion",
            "identificador de colección inválido",
            None,
        ));
    }
    let Some(consulta) = datos
        .get("consulta")
        .and_then(Value::as_str)
        .map(recortar)
        .filter(|c| !c.is_empty())
    else {
        return Ok(error(
            "entrada",
            "consulta ausente o vacía",
            Some("consulta"),
        ));
    };
    if consulta.chars().count() > MAX_CONSULTA {
        let mensaje = format!("consulta demasiado larga (máx {MAX_CONSULTA} caracteres)");
        return Ok(error("entrada", &mensaje, Some("consulta")));
    }
    let Some(k) = k_de(datos.get("k")) else {
        return Ok(error("entrada", "k debe ser un entero", Some("k")));
    };
    let _cerrojo = cerrojo(rutas, id)?;
    sin_trabajo(rutas)?;
    let Some(indice) = leer_indice(rutas, id)? else {
        return Ok(error("coleccion", "la colección no existe", None));
    };
    // Sin nada indexado, el modelo depende de cuáles tiene este Mac (`_modelo_de`): lo decide el original.
    let fragmentos = fragmentos(&indice)?;
    if fragmentos.is_empty() {
        return Err(Fallo::Original);
    }
    let modelo = modelo_embed(indice.get("modelo_embed"))?;
    let entorno = rutas.entorno();
    let declarada = if modelo == MODELO_MISTRAL.0 {
        // Sin una URL declarada, el servicio se arranca al usarlo y se comprueba de quién es: lo hace el original.
        entorno
            .var_no_vacia("GESTOR_MISTRAL_EMBED_URL")
            .ok_or(Fallo::Original)?
    } else {
        entorno
            .var_no_vacia("GESTOR_EMBEDDINGS_URL")
            .unwrap_or(URL_DEFECTO)
    };
    let url = declarada.trim_end_matches('/');
    if !es_loopback(url)? {
        return Ok(error(
            "servicio",
            "la búsqueda por significado solo puede usar un servicio en este Mac",
            None,
        ));
    }
    let errores = sin_cambios(&indice, &modelo)?;
    // Lo que el original puntúa o escribe a su manera se decide antes de pedir el vector de la
    // consulta, para que la derivación no repita la petición.
    if !fragmentos
        .iter()
        .all(|f| embedding(f).is_none_or(|e| numerico(e) && archivo(f).is_some()))
    {
        return Err(Fallo::Original);
    }
    // Una URL que `urllib` lee a su manera la pide el original.
    if !url_sencilla(url) {
        return Err(Fallo::Original);
    }

    let servicio = Servicio {
        url,
        plazo: Instant::now() + PLAZO,
    };
    let Some(vector) = vector_consulta(&servicio, consulta, &modelo)? else {
        return Ok(error(
            "servicio",
            "la búsqueda por significado no respondió; inténtalo de nuevo más tarde",
            None,
        ));
    };
    let mut puntuados = Vec::new();
    for f in fragmentos {
        // Un vector vacío puntúa 0: no llega al umbral.
        let Some(embedding) = embedding(f) else {
            continue;
        };
        let puntos = coseno(&vector, embedding)?;
        if puntos >= UMBRAL {
            puntuados.push((puntos, f));
        }
    }
    // Orden estable de mayor a menor, como `sort(key=-puntos)`.
    puntuados.sort_by(|a, b| b.0.total_cmp(&a.0));
    let resultados = puntuados
        .into_iter()
        .take(k)
        .map(|(puntos, f)| resultado(puntos, f))
        .collect::<Vec<_>>();
    let total = resultados.len();
    Ok(ok([
        ("coleccion", identidad(&indice)),
        ("resultados", Value::Array(resultados)),
        ("total", Value::from(total)),
        ("errores", Value::Array(errores)),
    ]))
}

/// `k`: 5 si falta; un entero fuera de 1-20 se acota. `None` si no es un entero.
fn k_de(valor: Option<&Value>) -> Option<usize> {
    let k = match valor {
        None => 5,
        Some(Value::Number(n)) if !n.is_f64() => match n.as_i64() {
            Some(k) => u64::try_from(k).unwrap_or(0),
            // Un entero que no cabe en `i64` es positivo.
            None => MAX_K,
        },
        Some(_) => return None,
    };
    usize::try_from(k.clamp(1, MAX_K)).ok()
}

/// `_embeddings_consulta(url, texto, deadline, modelo)`: el vector normalizado, o `None` si el
/// servicio no da uno válido.
fn vector_consulta(
    servicio: &Servicio<'_>,
    texto: &str,
    modelo: &str,
) -> Result<Option<Vec<f64>>, Fallo> {
    let mut cuerpo = Map::new();
    if modelo == MODELO_MISTRAL.0 {
        cuerpo.insert("model".into(), Value::from(MODELO_MISTRAL.0));
    } else {
        cuerpo.insert("model".into(), Value::from(MODELO_CONSULTA));
        cuerpo.insert("task".into(), Value::from("query"));
        cuerpo.insert("dimensions".into(), Value::from(MODELO_DEFECTO.1));
    }
    cuerpo.insert("input".into(), Value::Array(vec![Value::from(texto)]));
    let Some(datos) = servicio.enviar(&cuerpo)? else {
        return Ok(None);
    };
    let Some(vector) = extraer_vectores(&datos, 1).and_then(|v| v.into_iter().next()) else {
        return Ok(None);
    };
    normalizar(&vector).map(Some)
}

/// Un sumando de `sum()`: un entero de Python (aquí, uno que cabe en `i128`) o un real.
#[derive(Debug, Clone, Copy, PartialEq)]
pub(in crate::app) enum Sumando {
    Entero(i128),
    Real(f64),
}

/// `_normalizar(v)`: `v / sum(x * x for x in v) ** 0.5`, con los enteros del servicio como los opera
/// Python (cuadrados exactos y la suma de `sum()`); con norma nula, `v` tal cual. Un elemento que
/// no es un número de JSON corriente o una suma que pasa a enteros grandes lo resuelve el original.
fn normalizar(v: &[Value]) -> Result<Vec<f64>, Fallo> {
    let elementos = v
        .iter()
        .map(|x| match x.as_number() {
            Some(n) if n.is_f64() => n.as_f64().map(Sumando::Real),
            Some(n) => n.as_i64().map(|e| Sumando::Entero(i128::from(e))),
            None => None,
        })
        .collect::<Option<Vec<_>>>()
        .ok_or(Fallo::Original)?;
    let cuadrados = elementos.iter().map(|x| match *x {
        Sumando::Entero(e) => Sumando::Entero(e * e),
        Sumando::Real(r) => Sumando::Real(r * r),
    });
    let norma = real(suma_python(cuadrados)?).powf(0.5);
    let reales = elementos.into_iter().map(real);
    if norma <= 0.0 {
        return Ok(reales.collect());
    }
    Ok(reales.map(|x| x / norma).collect())
}

/// `float(x)`: el entero, redondeado al par más cercano.
#[expect(
    clippy::as_conversions,
    clippy::cast_precision_loss,
    reason = "`float(int)` de Python redondea al par más cercano, igual que `as`"
)]
fn real(x: Sumando) -> f64 {
    match x {
        Sumando::Entero(e) => e as f64,
        Sumando::Real(r) => r,
    }
}

/// `sum()` de Python 3.12 sobre enteros y reales: enteros exactos mientras quepan en un `long`; al
/// primer real, `int + float` y, desde ahí, la suma compensada de Neumaier para los reales y la
/// suma directa para los enteros. `Err(Original)` si un entero no cabe en un `long` (la suma sigue
/// con enteros grandes).
pub(in crate::app) fn suma_python(
    sumandos: impl IntoIterator<Item = Sumando>,
) -> Result<Sumando, Fallo> {
    let mut sumandos = sumandos.into_iter();
    let mut entero: i64 = 0;
    let mut total = loop {
        match sumandos.next() {
            None => return Ok(Sumando::Entero(i128::from(entero))),
            Some(Sumando::Entero(e)) => {
                entero = i64::try_from(e)
                    .ok()
                    .and_then(|e| entero.checked_add(e))
                    .ok_or(Fallo::Original)?;
            }
            Some(Sumando::Real(r)) => break real(Sumando::Entero(i128::from(entero))) + r,
        }
    };
    let mut c = 0.0_f64;
    for x in sumandos {
        match x {
            Sumando::Real(x) => {
                let t = total + x;
                if total.abs() >= x.abs() {
                    c += (total - t) + x;
                } else {
                    c += (x - t) + total;
                }
                total = t;
            }
            Sumando::Entero(e) => {
                total += real(Sumando::Entero(i128::from(
                    i64::try_from(e).map_err(|_| Fallo::Original)?,
                )));
            }
        }
    }
    if c != 0.0 && c.is_finite() {
        total += c;
    }
    Ok(Sumando::Real(total))
}

/// `idx.get("fragmentos") or []`, que el original recorre con `.get`: una lista de objetos. Otra
/// cosa lanza en el original.
fn fragmentos(indice: &Campos) -> Result<Vec<&Campos>, Fallo> {
    match indice.get("fragmentos") {
        Some(v) if json_py::verdadero(Some(v)) => v
            .as_array()
            .ok_or(Fallo::Original)?
            .iter()
            .map(|f| f.as_object().ok_or(Fallo::Original))
            .collect(),
        _ => Ok(Vec::new()),
    }
}

/// El vector de un fragmento, si es una lista (el original salta los demás).
fn embedding(f: &Campos) -> Option<&[Value]> {
    f.get("embedding")
        .and_then(Value::as_array)
        .map(Vec::as_slice)
}

/// Un vector que el coseno opera como Python: números o booleanos. Otra cosa (un texto, una lista)
/// lanza en el original. La puntuación siempre es finita: `json_py::cargar` ya deriva los reales
/// enteros de 2^63 en adelante, así que ningún producto ni suma se acerca al máximo de `f64`.
fn numerico(e: &[Value]) -> bool {
    e.iter()
        .all(|x| matches!(x, Value::Number(_) | Value::Bool(_)))
}

/// `f.get("ruta") or ""`.
fn ruta(f: &Campos) -> Value {
    match f.get("ruta") {
        Some(v) if json_py::verdadero(Some(v)) => v.clone(),
        _ => Value::from(""),
    }
}

/// `f.get("url")` si es verdadera.
fn url(f: &Campos) -> Option<&Value> {
    f.get("url").filter(|u| json_py::verdadero(Some(u)))
}

/// El `archivo` del resultado: el título de una URL o el nombre de la ruta. `None` si el original
/// lo escribe a su manera: una URL sin título (el anfitrión de `urlsplit`) o una ruta que no es
/// un texto.
fn archivo(f: &Campos) -> Option<Value> {
    if url(f).is_some() {
        f.get("title")
            .filter(|t| json_py::verdadero(Some(t)))
            .cloned()
    } else {
        let ruta = ruta(f);
        Some(Value::from(
            ruta.as_str()?.rsplit('/').next().unwrap_or_default(),
        ))
    }
}

/// Un resultado de la consulta, de un fragmento que ya pasó por `archivo`.
fn resultado(puntos: f64, f: &Campos) -> Value {
    let campo = |clave: &str| f.get(clave).cloned().unwrap_or(Value::Null);
    let mut fila = Map::new();
    fila.insert("archivo".into(), archivo(f).unwrap_or_default());
    fila.insert("ruta".into(), ruta(f));
    if let Some(url) = url(f) {
        fila.insert("url".into(), url.clone());
    }
    for (clave, origen) in [
        ("tipo", "tipo"),
        ("pagina", "pagina"),
        ("linea", "linea"),
        ("indice", "indice"),
        ("fragmento", "texto"),
    ] {
        fila.insert(clave.into(), campo(origen));
    }
    fila.insert(
        "puntuacion".into(),
        Value::from(json_py::redondear(puntos, 4)),
    );
    fila.insert("title".into(), campo("title"));
    Value::Object(fila)
}

/// El reindexado de `_reindexar_documentos_inner` cuando no cambia nada: los errores que anota
/// (archivos que no se leen o demasiado grandes, enlaces). `Err(Original)` si el reindexado
/// extraería, pediría embeddings o escribiría el índice.
fn sin_cambios(indice: &Campos, modelo: &str) -> Result<Vec<Value>, Fallo> {
    let dimension = if modelo == MODELO_MISTRAL.0 {
        MODELO_MISTRAL.1
    } else {
        MODELO_DEFECTO.1
    };
    let otra_dimension = match indice.get("dimension") {
        None | Some(Value::Null) => false,
        Some(d) => !igual_entero(d, i128::from(dimension)),
    } || fragmentos(indice)?.iter().any(|f| {
        f.get("embedding")
            .and_then(Value::as_array)
            .is_some_and(|e| i64::try_from(e.len()).ok() != Some(dimension))
    });
    let previos = match indice.get("archivos") {
        _ if otra_dimension => None,
        Some(v) if json_py::verdadero(Some(v)) => Some(v.as_object().ok_or(Fallo::Original)?),
        _ => None,
    };
    let raices = lista_de_textos(indice.get("rutas"))?;
    let urls = lista_de_textos(indice.get("urls"))?;

    let mut errores = Vec::new();
    let mut candidatos: Vec<String> = Vec::new();
    for raiz in &raices {
        if !raiz.starts_with('/') || raiz.contains('\0') {
            return Err(Fallo::Original);
        }
        descubrir(raiz, &mut errores, &mut candidatos)?;
    }
    let mut nuevos: Vec<&str> = Vec::new();
    for ruta in &candidatos {
        nuevos.push(ruta);
        let Ok(meta) = fs::metadata(ruta) else {
            errores.push(error_archivo(ruta, "ruta", "no se pudo leer el archivo"));
            continue;
        };
        if meta.len() > MAX_ARCHIVO {
            errores.push(error_archivo(
                ruta,
                "tamaño",
                "archivo demasiado grande (máx 8,4 MB)",
            ));
            continue;
        }
        let antiguo = match previos.and_then(|p| p.get(ruta.as_str())) {
            Some(a) if json_py::verdadero(Some(a)) => {
                Some(a.as_object().ok_or(Fallo::Original)?).filter(|a| !quedo_sin_servicio(a))
            }
            _ => None,
        };
        let mtime = i128::from(meta.mtime()) * 1_000_000_000 + i128::from(meta.mtime_nsec());
        let igual = |clave: &str, valor: i128| {
            antiguo
                .and_then(|a| a.get(clave))
                .is_some_and(|v| igual_entero(v, valor))
        };
        if igual("mtime", mtime) && igual("size", i128::from(meta.len())) {
            continue;
        }
        let Ok(hash) = resumen(ruta) else {
            errores.push(error_archivo(ruta, "ruta", "no se pudo leer el archivo"));
            continue;
        };
        let mismo = antiguo
            .and_then(|a| a.get("hash"))
            .and_then(Value::as_str)
            .is_some_and(|h| h == hash);
        if !mismo {
            return Err(Fallo::Original);
        }
    }
    for url in &urls {
        // Una URL nueva, o que se quedó sin servicio, se descarga: eso lo hace el original.
        if previos
            .and_then(|p| p.get(url.as_str()))
            .is_none_or(|v| v.is_null() || v.as_object().is_some_and(quedo_sin_servicio))
        {
            return Err(Fallo::Original);
        }
        nuevos.push(url);
    }
    // Un archivo que desaparece o aparece reescribe el índice.
    let mismas = previos.map_or(0, Map::len) == nuevos.iter().collect::<BTreeSet<_>>().len()
        && nuevos
            .iter()
            .all(|n| previos.is_some_and(|p| p.contains_key(*n)));
    if !mismas {
        return Err(Fallo::Original);
    }
    Ok(errores)
}

/// `_quedo_sin_servicio`: no se indexó porque el servicio no respondía, así que no está al día.
fn quedo_sin_servicio(registro: &Campos) -> bool {
    registro
        .get("error")
        .and_then(|e| e.get("codigo"))
        .and_then(Value::as_str)
        == Some("servicio")
}

/// `list(valor or [])` de rutas o URL: textos. Otra cosa la recorre el original a su manera.
fn lista_de_textos(valor: Option<&Value>) -> Result<Vec<String>, Fallo> {
    match valor {
        Some(v) if json_py::verdadero(Some(v)) => v
            .as_array()
            .ok_or(Fallo::Original)?
            .iter()
            .map(|x| x.as_str().map(str::to_owned).ok_or(Fallo::Original))
            .collect(),
        _ => Ok(Vec::new()),
    }
}

/// `valor == n` de Python con `n` entero: un entero igual, un real con el mismo valor exacto o un
/// booleano (vale 0 o 1).
fn igual_entero(valor: &Value, n: i128) -> bool {
    match valor {
        Value::Bool(b) => i128::from(u8::from(*b)) == n,
        Value::Number(numero) => {
            if let Some(i) = numero.as_i64() {
                i128::from(i) == n
            } else if let Some(u) = numero.as_u64() {
                i128::from(u) == n
            } else {
                // Un real es exacto si es entero y está dentro de `i128`.
                numero.as_f64().is_some_and(|f| {
                    f.is_finite() && f.fract() == 0.0 && f.abs() < 1.7e38 && {
                        #[expect(
                            clippy::as_conversions,
                            clippy::cast_possible_truncation,
                            reason = "un real entero dentro de `i128` se convierte exacto"
                        )]
                        let entero = f as i128;
                        entero == n
                    }
                })
            }
        }
        _ => false,
    }
}

/// `_hash_fichero(ruta)`: el SHA-256 del contenido en hexadecimal.
fn resumen(ruta: &str) -> std::io::Result<String> {
    let mut archivo = File::open(ruta)?;
    let mut h = Sha256::new();
    let mut trozo = vec![0_u8; 65536];
    loop {
        let n = archivo.read(&mut trozo)?;
        if n == 0 {
            break;
        }
        h.update(trozo.get(..n).unwrap_or_default());
    }
    Ok(h.finalize()
        .iter()
        .fold(String::with_capacity(64), |mut hex, b| {
            use std::fmt::Write as _;
            let _ = write!(hex, "{b:02x}");
            hex
        }))
}

/// `_error_archivo(ruta, codigo, mensaje)`.
fn error_archivo(ruta: &str, codigo: &str, mensaje: &str) -> Value {
    let mut e = Map::new();
    e.insert("ruta".into(), Value::from(ruta));
    e.insert("codigo".into(), Value::from(codigo));
    e.insert("mensaje".into(), Value::from(mensaje));
    Value::Object(e)
}

/// `_descubrir_archivos(raiz, errores, visto)`: los archivos admitidos bajo la raíz, sin seguir
/// enlaces, en el orden de `os.walk` con carpetas y nombres ordenados. Un archivo repetido (dos
/// raíces que se solapan) se comprueba dos veces con el mismo resultado: no hace falta quitarlo.
fn descubrir(
    raiz: &str,
    errores: &mut Vec<Value>,
    candidatos: &mut Vec<String>,
) -> Result<(), Fallo> {
    let Ok(meta) = fs::metadata(raiz) else {
        errores.push(error_archivo(
            raiz,
            "ruta",
            "la ruta seleccionada desapareció",
        ));
        return Ok(());
    };
    if meta.is_file() {
        candidatos.push(raiz.to_owned());
        return Ok(());
    }
    recorrer(raiz, errores, candidatos)
}

/// Un nivel de `os.walk`: sus archivos y, después, cada subcarpeta. Una carpeta que no se lista
/// se salta entera, como `os.walk` sin `onerror`.
fn recorrer(
    carpeta: &str,
    errores: &mut Vec<Value>,
    candidatos: &mut Vec<String>,
) -> Result<(), Fallo> {
    let Ok(lector) = fs::read_dir(carpeta) else {
        return Ok(());
    };
    let mut carpetas = Vec::new();
    let mut nombres = Vec::new();
    for entrada in lector {
        let Ok(entrada) = entrada else {
            return Ok(());
        };
        // `os.fsdecode` de un nombre que no es UTF-8 da sustitutos: lo resuelve el original.
        let nombre = entrada
            .file_name()
            .into_string()
            .map_err(|_| Fallo::Original)?;
        // `entry.is_dir()` sigue los enlaces.
        if fs::metadata(entrada.path()).is_ok_and(|m| m.is_dir()) {
            carpetas.push(nombre);
        } else {
            nombres.push(nombre);
        }
    }
    let es_enlace =
        |ruta: &str| fs::symlink_metadata(ruta).is_ok_and(|m| m.file_type().is_symlink());
    carpetas.retain(|d| !d.starts_with('.') && !es_enlace(&unir(carpeta, d)));
    carpetas.sort();
    nombres.sort();
    for nombre in nombres {
        let ruta = unir(carpeta, &nombre);
        if nombre.starts_with('.') {
            continue;
        }
        if es_enlace(&ruta) {
            errores.push(error_archivo(
                &ruta,
                "enlace",
                "enlace simbólico; no se sigue",
            ));
            continue;
        }
        if !fs::metadata(&ruta).is_ok_and(|m| m.is_file()) {
            continue;
        }
        // `os.path.splitext`: desde el último punto, salvo los del principio del nombre.
        let extension = nombre.rfind('.').map_or("", |i| &nombre[i..]);
        if !EXTENSIONES.contains(&minusculas(extension)?.as_str()) {
            continue;
        }
        candidatos.push(ruta);
    }
    for d in carpetas {
        recorrer(&unir(carpeta, &d), errores, candidatos)?;
    }
    Ok(())
}

#[cfg(test)]
mod pruebas {
    use super::*;
    use brida_nucleo::Entorno;
    use serde_json::json;
    use std::collections::BTreeMap;

    /// Una carpeta temporal propia, vacía.
    fn carpeta_de_prueba(nombre: &str) -> String {
        let ruta =
            std::env::temp_dir().join(format!("brida-documentos-{nombre}-{}", std::process::id()));
        let _ = fs::remove_dir_all(&ruta);
        fs::create_dir_all(&ruta).expect("carpeta de prueba");
        ruta.to_string_lossy().into_owned()
    }

    #[test]
    fn una_coleccion_sin_nada_indexado_la_resuelve_el_original() {
        let base = carpeta_de_prueba("vacia");
        let prueba = format!("{base}/btmp/pruebas-gestor/p");
        fs::create_dir_all(format!("{prueba}/datos")).expect("prueba");
        fs::create_dir_all(format!("{base}/home")).expect("home");
        let variables = BTreeMap::from([
            ("HOME".to_owned(), format!("{base}/home")),
            ("BRIDA_TMP".to_owned(), format!("{base}/btmp")),
            ("GESTOR_PRUEBA".to_owned(), prueba.clone()),
            ("GESTOR_PRUEBA_RAIZ".to_owned(), format!("{prueba}/datos")),
            // Si llegara a usar el modelo anotado, contestaría que este servicio no es local.
            (
                "GESTOR_EMBEDDINGS_URL".to_owned(),
                "http://192.0.2.1:9".to_owned(),
            ),
        ]);
        let rutas = RutasBrida::resolver(&Entorno::nuevo(variables, format!("{base}/home")))
            .expect("rutas de prueba");
        let id = "a".repeat(32);
        let coleccion = unir(&super::super::carpeta(&rutas), &id);
        fs::create_dir_all(&coleccion).expect("colección");
        let guardar = |fragmentos: Value| {
            let indice = json!({"id": id, "nombre": "Notas", "modelo_embed": "embeddinggemma-2",
                "rutas": [], "urls": [], "archivos": {}, "fragmentos": fragmentos});
            fs::write(unir(&coleccion, "indice.json"), indice.to_string()).expect("índice");
        };
        let datos = Map::from_iter([("consulta".to_owned(), json!("hola"))]);

        guardar(json!([]));
        assert_eq!(consultar(&rutas, &id, &datos), Err(Fallo::Original));
        guardar(json!([{"texto": "hola", "embedding": [1.0]}]));
        assert!(consultar(&rutas, &id, &datos).is_ok());
        let _ = fs::remove_dir_all(&base);
    }

    #[test]
    fn lo_que_se_quedo_sin_servicio_no_esta_al_dia() {
        let base = carpeta_de_prueba("servicio");
        let archivo = format!("{base}/nota.txt");
        fs::write(&archivo, "hola").expect("nota");
        let meta = fs::metadata(&archivo).expect("metadatos");
        let mtime = i128::from(meta.mtime()) * 1_000_000_000 + i128::from(meta.mtime_nsec());
        let mtime = i64::try_from(mtime).expect("mtime");
        let revisar = |error: Value| {
            let indice = json!({"rutas": [base], "urls": [], "fragmentos": [],
                "archivos": {&archivo: {"mtime": mtime, "size": meta.len(), "hash": "x", "error": error}}});
            sin_cambios(indice.as_object().expect("índice"), MODELO_DEFECTO.0)
        };
        assert_eq!(revisar(Value::Null), Ok(vec![]));
        assert_eq!(revisar(json!({"codigo": "vacio"})), Ok(vec![]));
        assert_eq!(revisar(json!({"codigo": "servicio"})), Err(Fallo::Original));

        let url = "https://ejemplo.invalid/";
        let revisar = |error: Value| {
            let indice = json!({"rutas": [], "urls": [url], "fragmentos": [],
                "archivos": {url: {"error": error}}});
            sin_cambios(indice.as_object().expect("índice"), MODELO_DEFECTO.0)
        };
        assert_eq!(revisar(Value::Null), Ok(vec![]));
        assert_eq!(revisar(json!({"codigo": "servicio"})), Err(Fallo::Original));
        let _ = fs::remove_dir_all(&base);
    }

    #[test]
    fn k_se_acota_como_en_python() {
        assert_eq!(k_de(None), Some(5));
        assert_eq!(k_de(Some(&json!(0))), Some(1));
        assert_eq!(k_de(Some(&json!(-3))), Some(1));
        assert_eq!(k_de(Some(&json!(99))), Some(20));
        assert_eq!(k_de(Some(&json!(u64::MAX))), Some(20));
        assert_eq!(k_de(Some(&json!(2.0))), None);
        assert_eq!(k_de(Some(&json!(true))), None);
    }

    #[test]
    fn un_vector_nulo_queda_tal_cual() {
        assert_eq!(normalizar(&[json!(0), json!(0.0)]), Ok(vec![0.0, 0.0]));
        assert_eq!(normalizar(&[json!(3), json!(4.0)]), Ok(vec![0.6, 0.8]));
    }

    #[test]
    fn la_suma_es_la_de_python() {
        let e = Sumando::Entero;
        let r = Sumando::Real;
        // `sum([1e16, 1, 1])` no compensa los enteros; `sum([1e16, 1.0, 1.0])` sí.
        assert_eq!(suma_python([r(1e16), e(1), e(1)]), Ok(r(1e16)));
        assert_eq!(
            suma_python([r(1e16), r(1.0), r(1.0)]),
            Ok(r(1.000_000_000_000_000_2e16))
        );
        // Los enteros iniciales se suman exactos antes de pasar a real.
        assert_eq!(
            suma_python([e(1 << 53), e(1), r(0.0)]),
            Ok(r(9_007_199_254_740_992.0))
        );
        assert_eq!(suma_python([e(3), e(4)]), Ok(e(7)));
        assert_eq!(
            suma_python([e(i128::from(i64::MAX)), e(1)]),
            Err(Fallo::Original)
        );
    }

    #[test]
    fn la_igualdad_de_enteros_es_la_de_python() {
        assert!(igual_entero(&json!(5), 5));
        assert!(igual_entero(&json!(5.0), 5));
        assert!(!igual_entero(&json!(5.5), 5));
        assert!(igual_entero(&json!(true), 1));
        assert!(!igual_entero(&json!("5"), 5));
        assert!(igual_entero(
            &json!(1_700_000_000_123_456_789_i64),
            1_700_000_000_123_456_789
        ));
    }
}
