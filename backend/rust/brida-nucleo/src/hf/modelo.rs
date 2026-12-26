//! Las consultas de `hf.py` que hace el cálculo de recomendaciones: `listar`, `info_modelo`,
//! `leer_archivo` y `completar_config`.

use serde_json::{Map, Value};

use super::red::Cliente;
use super::tareas;
use super::{EXCESIVA, ErrorHf, Info};
use crate::json_py;
use crate::primera_ejecucion::strip_py;

/// `_EXPAND`.
const EXPAND: [&str; 9] = [
    "downloads",
    "likes",
    "trendingScore",
    "safetensors",
    "library_name",
    "tags",
    "gated",
    "lastModified",
    "pipeline_tag",
];

/// `[\w.-]` en ASCII.
fn palabra(b: u8) -> bool {
    b.is_ascii_alphanumeric() || b == b'_' || b == b'.' || b == b'-'
}

/// `_validar_repo(repo)`.
///
/// # Errors
///
/// `ValueError` con el texto del original, o [`ErrorHf::Original`] con un salto de línea final
/// (que el `$` del original admite).
pub fn validar_repo(repo: &str) -> Result<(), ErrorHf> {
    if repo.ends_with('\n') {
        return Err(ErrorHf::Original);
    }
    let error = || {
        ErrorHf::Valor(
            "el repositorio debe tener la forma «organización/nombre» con caracteres válidos"
                .to_owned(),
        )
    };
    let Some((org, nombre)) = repo.split_once('/') else {
        return Err(error());
    };
    let bien = org
        .bytes()
        .next()
        .is_some_and(|b| b.is_ascii_alphanumeric())
        && org.len() <= 96
        && org.bytes().all(palabra)
        && (1..=95).contains(&nombre.len())
        && nombre.bytes().all(palabra)
        && !repo.contains("..")
        && !repo.contains("--")
        && !nombre.starts_with('.');
    if bien { Ok(()) } else { Err(error()) }
}

/// `_validar_revision(revision)` de una revisión dada.
///
/// # Errors
///
/// `ValueError` con el texto del original, o [`ErrorHf::Original`] con un salto de línea final
/// (que el `$` del original admite).
pub fn validar_revision(revision: &str) -> Result<(), ErrorHf> {
    if revision.ends_with('\n') {
        return Err(ErrorHf::Original);
    }
    let bien = revision
        .bytes()
        .next()
        .is_some_and(|b| b.is_ascii_alphanumeric())
        && revision.len() <= 128
        && revision.bytes().all(|b| palabra(b) || b == b'/')
        && !revision.contains("..");
    if bien {
        Ok(())
    } else {
        Err(ErrorHf::Valor(
            "la revisión (rama, etiqueta o commit) no es válida".to_owned(),
        ))
    }
}

/// `_validar_ruta(ruta)` de una ruta dada.
///
/// # Errors
///
/// `ValueError` con el texto del original.
pub fn validar_ruta(ruta: &str) -> Result<(), ErrorHf> {
    let mal = ruta.is_empty()
        || ruta.starts_with('/')
        || ruta.contains('\\')
        || ruta
            .chars()
            .any(|c| u32::from(c) < 32 || u32::from(c) == 127)
        || ruta.split('/').any(|p| p == ".." || p.is_empty());
    if mal {
        Err(ErrorHf::Valor(
            "la ruta del archivo no es válida".to_owned(),
        ))
    } else {
        Ok(())
    }
}

/// `urllib.parse.quote(texto, safe=seguros)`: los bytes UTF-8 fuera de las letras, las cifras,
/// `_.-~` y `seguros`, en `%XX`.
#[must_use]
pub fn citar(texto: &str, seguros: &str) -> String {
    use std::fmt::Write as _;
    let mut sal = String::with_capacity(texto.len());
    for b in texto.bytes() {
        if b.is_ascii_alphanumeric() || b"_.-~".contains(&b) || seguros.as_bytes().contains(&b) {
            sal.push(char::from(b));
        } else {
            let _ = write!(sal, "%{b:02X}");
        }
    }
    sal
}

/// `str(datos.get(clave))` como texto, o el error de tipo del original.
fn objeto_o_vacio<'a>(
    valor: Option<&'a Value>,
    vacio: &'a Map<String, Value>,
) -> Result<&'a Map<String, Value>, ErrorHf> {
    match valor {
        Some(Value::Object(m)) => Ok(m),
        otro if !json_py::verdadero(otro) => Ok(vacio),
        _ => Err(ErrorHf::Original),
    }
}

/// `_plantilla_chat(datos, gguf)`.
fn plantilla_chat(
    datos: &Map<String, Value>,
    gguf: Option<&Map<String, Value>>,
) -> Result<Option<String>, ErrorHf> {
    let vacio = Map::new();
    let cfg = objeto_o_vacio(datos.get("config"), &vacio)?;
    let mut plantilla = cfg.get("chat_template_jinja").cloned();
    if !json_py::verdadero(plantilla.as_ref()) {
        plantilla = objeto_o_vacio(cfg.get("tokenizer_config"), &vacio)?
            .get("chat_template")
            .cloned();
    }
    if let Some(Value::Array(lista)) = &plantilla {
        let por_defecto = lista.iter().find_map(|p| {
            p.as_object()
                .filter(|m| m.get("name").and_then(Value::as_str) == Some("default"))
        });
        let elegida = por_defecto.or_else(|| lista.first().and_then(Value::as_object));
        plantilla = elegida
            .filter(|m| !m.is_empty())
            .and_then(|m| m.get("template").cloned());
    }
    if !json_py::verdadero(plantilla.as_ref())
        && let Some(gguf) = gguf.filter(|g| !g.is_empty())
    {
        plantilla = gguf.get("chat_template").cloned();
    }
    Ok(match plantilla {
        Some(Value::String(s)) if !s.is_empty() => Some(s),
        _ => None,
    })
}

/// `_licencia_con_fuente(datos)`: la licencia publicada y de qué campo salió; las dos nulas si no consta.
fn licencia_con_fuente(datos: &Map<String, Value>) -> Result<(Value, Value), ErrorHf> {
    let vacio = Map::new();
    let tarjeta = objeto_o_vacio(datos.get("cardData"), &vacio)?;
    let mut lic = tarjeta.get("license").cloned();
    let de = |licencia: String, fuente: &str| Ok((Value::from(licencia), Value::from(fuente)));
    if let Some(Value::Array(lista)) = &lic {
        let partes = lista
            .iter()
            .map(|x| json_py::str_py(Some(x)).ok_or(ErrorHf::Original))
            .collect::<Result<Vec<_>, _>>()?;
        lic = Some(Value::String(partes.join(", ")));
    }
    let texto = json_py::verdadero(lic.as_ref())
        .then(|| json_py::str_py(lic.as_ref()).ok_or(ErrorHf::Original))
        .transpose()?;
    // Hugging Face deja «other» en las licencias propias y pone su nombre real en `license_name`.
    let propia = texto
        .as_ref()
        .is_none_or(|t| strip_py(t).to_lowercase() == "other");
    if propia && let Some(nombre) = tarjeta.get("license_name").and_then(Value::as_str) {
        let nombre = strip_py(nombre);
        if !nombre.is_empty() {
            return de(nombre.to_owned(), "cardData.license_name");
        }
    }
    let Some(texto) = texto else {
        match datos.get("tags") {
            Some(Value::Array(tags)) => {
                for t in tags {
                    let t = t.as_str().ok_or(ErrorHf::Original)?;
                    if let Some(resto) = t.strip_prefix("license:") {
                        return de(resto.to_owned(), "tags.license");
                    }
                }
            }
            Some(Value::String(_)) => {}
            Some(Value::Object(m)) => {
                for t in m.keys() {
                    if let Some(resto) = t.strip_prefix("license:") {
                        return de(resto.to_owned(), "tags.license");
                    }
                }
            }
            otro if !json_py::verdadero(otro) => {}
            _ => return Err(ErrorHf::Original),
        }
        return Ok((Value::Null, Value::Null));
    };
    de(texto, "cardData.license")
}

/// `int(tam if tam is not None else lfs.get("size") or 0)` con los tipos que no necesitan al
/// original.
fn tamano(valor: Option<&Value>) -> Result<i64, ErrorHf> {
    match valor {
        Some(Value::Number(n)) => n.as_i64().ok_or(ErrorHf::Original),
        Some(Value::Bool(b)) => Ok(i64::from(*b)),
        _ => Err(ErrorHf::Original),
    }
}

fn es_hex_40(valor: &str) -> bool {
    valor.len() == 40
        && valor
            .bytes()
            .all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f'))
}

fn archivo_hf(valor: &Value, vacio: &Map<String, Value>) -> Result<Value, ErrorHf> {
    let Value::Object(datos) = valor else {
        return Err(ErrorHf::Original);
    };
    let lfs = objeto_o_vacio(datos.get("lfs"), vacio)?;
    let ruta = datos.get("rfilename").ok_or(ErrorHf::Original)?.clone();
    let tam = match datos.get("size") {
        Some(v) if !v.is_null() => tamano(Some(v))?,
        _ => match lfs.get("size") {
            v if !json_py::verdadero(v) => 0,
            v => tamano(v)?,
        },
    };
    let sha256 = lfs
        .get("sha256")
        .filter(|v| json_py::verdadero(Some(v)))
        .cloned()
        .unwrap_or(Value::Null);
    let git_oid = if json_py::verdadero(datos.get("blobId")) {
        let id = json_py::str_py(datos.get("blobId"))
            .unwrap_or_default()
            .to_lowercase();
        if !es_hex_40(&id) {
            let nombre = datos
                .get("rfilename")
                .and_then(Value::as_str)
                .unwrap_or("archivo");
            return Err(ErrorHf::Hf(format!(
                "{nombre}: el Hub devolvió un blobId git no válido"
            )));
        }
        Value::String(id)
    } else {
        Value::Null
    };
    let mut archivo = Map::new();
    archivo.insert("ruta".to_owned(), ruta);
    archivo.insert("tam".to_owned(), Value::from(tam));
    archivo.insert("sha256".to_owned(), sha256);
    archivo.insert("git_oid".to_owned(), git_oid);
    Ok(Value::Object(archivo))
}

/// `info_modelo(repo, None, token)`.
///
/// # Errors
///
/// `ValueError` con un repo no válido, `ErrorHf` sin commit, los de [`Cliente::json`] y
/// [`ErrorHf::Original`] con valores que solo el original recorre.
pub fn info_modelo(cliente: &Cliente, repo: &str) -> Result<Info, ErrorHf> {
    validar_repo(repo)?;
    let datos = cliente.json(&cliente.url(&format!("api/models/{repo}?blobs=true")))?;
    let sin_commit = || {
        ErrorHf::Hf(
            "Hugging Face no devolvió la versión del modelo; no se puede fijar la revisión"
                .to_owned(),
        )
    };
    let Value::Object(datos) = datos else {
        return Err(sin_commit());
    };
    let sha = match datos.get("sha") {
        Some(Value::String(s)) if es_hex_40(s) => s.clone(),
        Some(Value::String(s)) if s.strip_suffix('\n').is_some_and(es_hex_40) => {
            return Err(ErrorHf::Original);
        }
        // `str()` de un número de 40 cifras también pasa `RE_SHA` en el original.
        Some(Value::Number(_)) => return Err(ErrorHf::Original),
        _ => return Err(sin_commit()),
    };
    let mut archivos = Vec::new();
    let vacio = Map::new();
    match datos.get("siblings") {
        Some(Value::Array(lista)) => {
            for s in lista {
                archivos.push(archivo_hf(s, &vacio)?);
            }
        }
        otro if !json_py::verdadero(otro) => {}
        _ => return Err(ErrorHf::Original),
    }
    let gguf = datos.get("gguf").and_then(Value::as_object);
    let plantilla = plantilla_chat(&datos, gguf)?;
    let gguf_sin = gguf.map(|g| {
        let mut g = g.clone();
        g.shift_remove("chat_template");
        Value::Object(g)
    });
    let repo_id = datos
        .get("id")
        .filter(|v| json_py::verdadero(Some(v)))
        .cloned()
        .unwrap_or_else(|| Value::String(repo.to_owned()));
    let tags = match datos.get("tags") {
        Some(Value::Array(l)) => Value::Array(l.clone()),
        otro if !json_py::verdadero(otro) => Value::Array(Vec::new()),
        _ => return Err(ErrorHf::Original),
    };
    let config = objeto_o_vacio(datos.get("config"), &vacio)?.clone();
    let total = objeto_o_vacio(datos.get("safetensors"), &vacio)?
        .get("total")
        .cloned()
        .unwrap_or(Value::Null);
    let crudo = |clave: &str| datos.get(clave).cloned().unwrap_or(Value::Null);
    let base_models = tareas::modelos_base(&datos)?;
    let mut m = Map::new();
    m.insert("repo".to_owned(), repo_id);
    m.insert("sha".to_owned(), Value::String(sha));
    m.insert("archivos".to_owned(), Value::Array(archivos));
    m.insert("tags".to_owned(), tags);
    m.insert("pipeline_tag".to_owned(), crudo("pipeline_tag"));
    m.insert("library_name".to_owned(), crudo("library_name"));
    m.insert(
        "gated".to_owned(),
        datos.get("gated").cloned().unwrap_or(Value::Bool(false)),
    );
    let (licencia, fuente) = licencia_con_fuente(&datos)?;
    m.insert("licencia".to_owned(), licencia);
    m.insert("licencia_fuente".to_owned(), fuente);
    m.insert("config".to_owned(), Value::Object(config));
    m.insert("safetensors_total".to_owned(), total);
    m.insert("gguf".to_owned(), gguf_sin.unwrap_or(Value::Null));
    m.insert(
        "chat_template".to_owned(),
        plantilla.map_or(Value::Null, Value::String),
    );
    m.insert("descargas".to_owned(), crudo("downloads"));
    m.insert("likes".to_owned(), crudo("likes"));
    m.insert("modificado".to_owned(), crudo("lastModified"));
    m.insert(
        "base_models".to_owned(),
        Value::Array(base_models.into_iter().map(Value::String).collect()),
    );
    Ok(Info::desde(&m)?)
}

/// `listar(filtro, pipeline_tag, orden, limite, token)` con los valores fijos del cálculo
/// (etiquetas y órdenes sin caracteres que codificar).
///
/// # Errors
///
/// `ErrorHf` si no es una lista, los de [`Cliente::json`] y [`ErrorHf::Original`] con valores que
/// solo el original recorre.
pub fn listar(
    cliente: &Cliente,
    filtro: &str,
    pipeline_tag: &str,
    orden: &str,
    limite: u32,
    parametros: Option<&str>,
) -> Result<Vec<Map<String, Value>>, ErrorHf> {
    let limite = limite.clamp(1, 100);
    let tamano = parametros.map_or_else(String::new, |p| {
        format!(
            "&num_parameters={}",
            p.replace(':', "%3A").replace(',', "%2C")
        )
    });
    let mut consulta = format!(
        "filter={filtro}&pipeline_tag={pipeline_tag}{tamano}&sort={orden}&direction=-1&limit={limite}"
    );
    for e in EXPAND {
        consulta.push_str("&expand%5B%5D=");
        consulta.push_str(e);
    }
    let datos = cliente.json(&cliente.url(&format!("/api/models?{consulta}")))?;
    let Value::Array(lista) = datos else {
        return Err(ErrorHf::Hf(
            "Hugging Face devolvió un listado con formato inesperado".to_owned(),
        ));
    };
    let vacio = Map::new();
    let mut sal = Vec::new();
    for m in &lista {
        let Value::Object(m) = m else {
            return Err(ErrorHf::Original);
        };
        if !json_py::verdadero(m.get("id")) {
            continue;
        }
        let crudo = |clave: &str| m.get(clave).cloned().unwrap_or(Value::Null);
        let tags = match m.get("tags") {
            Some(Value::Array(l)) => Value::Array(l.clone()),
            otro if !json_py::verdadero(otro) => Value::Array(Vec::new()),
            _ => return Err(ErrorHf::Original),
        };
        let mut e = Map::new();
        e.insert("repo".to_owned(), crudo("id"));
        e.insert("descargas".to_owned(), crudo("downloads"));
        e.insert("likes".to_owned(), crudo("likes"));
        e.insert("tendencia".to_owned(), crudo("trendingScore"));
        e.insert(
            "safetensors_total".to_owned(),
            objeto_o_vacio(m.get("safetensors"), &vacio)?
                .get("total")
                .cloned()
                .unwrap_or(Value::Null),
        );
        e.insert("library_name".to_owned(), crudo("library_name"));
        e.insert("tags".to_owned(), tags);
        e.insert(
            "gated".to_owned(),
            m.get("gated").cloned().unwrap_or(Value::Bool(false)),
        );
        e.insert("modificado".to_owned(), crudo("lastModified"));
        e.insert("pipeline_tag".to_owned(), crudo("pipeline_tag"));
        sal.push(e);
    }
    Ok(sal)
}

/// `completar_config(info, token)`: el `config.json` real sobre el resumen de la API, si el repo
/// lo tiene y se puede leer.
///
/// # Errors
///
/// Los de [`Cliente::leer`] salvo `ErrorHf` y `RespuestaExcesiva` (que deja la información como estaba).
pub fn completar_config(cliente: &Cliente, info: &mut Info) -> Result<(), ErrorHf> {
    if !info.archivos.iter().any(|a| a.ruta == "config.json") {
        return Ok(());
    }
    // `leer_archivo` valida el repo y la revisión; su `ValueError` deja la información como estaba.
    match validar_repo(&info.repo).and_then(|()| validar_revision(&info.sha)) {
        Ok(()) => {}
        Err(ErrorHf::Valor(_)) => return Ok(()),
        Err(otro) => return Err(otro),
    }
    let destino = cliente.url(&format!(
        "{}/resolve/{}/config.json",
        info.repo,
        citar(&info.sha, "")
    ));
    let datos = match cliente.leer(&destino, 2_000_000) {
        Ok(d) => d,
        Err(ErrorHf::Hf(_) | ErrorHf::Valor(_)) => return Ok(()),
        Err(error) if error.clase() == Some(EXCESIVA) => return Ok(()),
        Err(otro) => return Err(otro),
    };
    let Ok(texto) = String::from_utf8(datos) else {
        return Ok(());
    };
    if let Some(Value::Object(real)) = json_py::cargar(&texto)? {
        for (clave, valor) in real {
            info.config.insert(clave, valor);
        }
    }
    Ok(())
}
