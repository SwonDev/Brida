//! Los lectores de documentos de los ámbitos que no dependen de los metadatos de modelo
//! (`_doc_detectados`, `_doc_descargas`, `_doc_fichas` y `_doc_actividad`) y la redacción de
//! secretos (`estado_sistema.redactar_texto`) que pasa cada texto antes de indexarlo.

use std::sync::LazyLock;

use brida_nucleo::RutasBrida;
use brida_nucleo::estado::Fallo;
use brida_nucleo::{json_py, pesos_estado};
use regex::Regex;
use serde_json::{Map, Value};

use super::super::artefactos::minusculas;
use super::super::facetas::{comprobar_caracteres, fabricante_de};
use super::conversaciones;
use crate::py;

/// `MAX_CHARS_DOC`.
pub(super) const MAX_CHARS_DOC: usize = 2000;
/// El tope de cada campo libre (`_ficha(…, 500)`).
const MAX_CHARS_CAMPO: usize = 500;
/// `MAX_DOCUMENTOS_POR_AMBITO` de los ámbitos de aquí.
const MAX_DOCUMENTOS: usize = 100;
/// Un documento de la búsqueda.
#[derive(Debug, Clone)]
pub(super) struct Documento {
    pub(super) id: String,
    pub(super) ambito: &'static str,
    pub(super) titulo: String,
    pub(super) texto: String,
    pub(super) procedencia: String,
    /// Las facetas del documento; solo las tienen los detectados.
    pub(super) facetas: Option<Map<String, Value>>,
    /// El índice privado de su conversación; `None` para el global.
    pub(super) indice: Option<String>,
}

/// Lo que corta la lectura de los documentos.
pub(super) enum Corte {
    /// Una excepción que `buscar` recoge con `docs = []`.
    Excepcion,
    /// Lo resuelve el original.
    Fallo(Fallo),
}

impl From<Fallo> for Corte {
    fn from(fallo: Fallo) -> Self {
        Self::Fallo(fallo)
    }
}

/// `_documentos(ambitos)`: los de cada ámbito, en su orden y con su tope. `Ok(vec![])` si un lector
/// lanza (el original los descarta todos); `Err(Original)` si solo el original los reproduce.
pub(super) fn leer(
    rutas: &RutasBrida,
    ambitos: &[String],
    directorio_conversaciones: Option<&str>,
) -> Result<Vec<Documento>, Fallo> {
    let mut docs = Vec::new();
    for ambito in ambitos {
        let leidos = match ambito.as_str() {
            "detectados" => detectados(rutas),
            "descargas" => descargas(rutas),
            "fichas" => fichas(rutas),
            "actividad" => actividad(rutas),
            // `_validar` exige la carpeta cuando se pide el historial.
            "conversaciones" => directorio_conversaciones
                .map_or(Err(Corte::Fallo(Fallo::Original)), conversaciones::leer),
            // El catálogo, las recomendaciones y el inventario los lee el original.
            _ => Err(Corte::Fallo(Fallo::Original)),
        };
        match leidos {
            // El historial ya llega acotado a su propio tope.
            Ok(leidos) if ambito == "conversaciones" => docs.extend(leidos),
            Ok(leidos) => docs.extend(leidos.into_iter().take(MAX_DOCUMENTOS)),
            Err(Corte::Excepcion) => return Ok(Vec::new()),
            Err(Corte::Fallo(fallo)) => return Err(fallo),
        }
    }
    Ok(docs)
}

/// `_REGEX_SECRETOS` con el `\s` de Python (que abarca `\x1c`–`\x1f`).
static SECRETOS: LazyLock<Option<Vec<Regex>>> = LazyLock::new(|| {
    [
        r"(?i)hf_[A-Za-z0-9]{8,}",
        r"(?i)\b(?:sk|pk)-[A-Za-z0-9_-]{8,}\b",
        r"(?i)\bbearer[\s\x1c-\x1f]+[^\s\x1c-\x1f]+",
        r"(?i)\b(?:prompt|token|api[_-]?key|clave|password|contraseña)[\s\x1c-\x1f]*[:=][^\n,;]{1,200}",
        r"\b[A-Za-z0-9]{20,64}\b",
        r"https?://[^\s\x1c-\x1f]+",
    ]
    .iter()
    .map(|p| Regex::new(p).ok())
    .collect()
});

/// `redactar_texto(texto, limite)`: sin credenciales, prompts ni URL, con los espacios en uno y
/// acotado; `None` si queda vacío. Un carácter que las expresiones leen distinto aquí y en Python
/// lo resuelve el original.
pub(super) fn redactar(texto: &str, limite: usize) -> Result<Option<String>, Fallo> {
    comprobar_caracteres(texto)?;
    let mut valor = texto.to_owned();
    for patron in SECRETOS.as_ref().ok_or(Fallo::Original)? {
        valor = patron.replace_all(&valor, "[redactado]").into_owned();
    }
    let valor: String = unir_palabras(&valor).chars().take(limite).collect();
    Ok((!valor.is_empty()).then_some(valor))
}

/// `" ".join(texto.split())`.
pub(super) fn unir_palabras(texto: &str) -> String {
    texto
        .split(py::espacio)
        .filter(|p| !p.is_empty())
        .collect::<Vec<_>>()
        .join(" ")
}

/// `str(valor)` de un valor que ya se sabe verdadero. Una lista o un objeto (su `repr`) los
/// escribe el original.
fn texto(valor: &Value) -> Result<String, Fallo> {
    json_py::str_py(Some(valor)).ok_or(Fallo::Original)
}

/// `str(valor or "")`.
fn texto_o_vacio(valor: Option<&Value>) -> Result<String, Fallo> {
    match valor {
        Some(v) if json_py::verdadero(Some(v)) => texto(v),
        _ => Ok(String::new()),
    }
}

/// `_ficha(valor, limite)` (`_redactar`): el texto redactado o `""`.
pub(super) fn ficha(valor: Option<&Value>, limite: usize) -> Result<String, Fallo> {
    Ok(redactar(&texto_o_vacio(valor)?, limite)?.unwrap_or_default())
}

/// `a or b` cuando solo importa si es verdadero: el primero que lo es. Si ninguno lo es, el original
/// se queda con el último falso, que todos los que llaman descartan igual.
fn o<'a>(valores: &[Option<&'a Value>]) -> Option<&'a Value> {
    valores
        .iter()
        .copied()
        .find(|v| json_py::verdadero(*v))
        .flatten()
}

/// `util.leer_json(ruta, defecto) or defecto`: `None` si falta o es falso.
fn leer_json(ruta: &str) -> Result<Option<Value>, Fallo> {
    Ok(py::leer_json(ruta)?.filter(|v| json_py::verdadero(Some(v))))
}

/// `"; ".join(p for p in partes if p)`, redactado al tope del documento.
fn texto_documento(partes: &[String]) -> Result<Option<String>, Fallo> {
    let unidas: Vec<&str> = partes
        .iter()
        .map(String::as_str)
        .filter(|p| !p.is_empty())
        .collect();
    redactar(&unidas.join("; "), MAX_CHARS_DOC)
}

/// `f"{etiqueta} {valor}" if valor else None`.
fn parte(etiqueta: &str, valor: Option<&Value>) -> Result<String, Fallo> {
    match valor {
        Some(v) if json_py::verdadero(Some(v)) => Ok(format!("{etiqueta} {}", texto(v)?)),
        _ => Ok(String::new()),
    }
}

/// `f"visión {'sí' if v else 'no'}" if v is not None else None`.
fn vision(valor: Option<&Value>) -> String {
    match valor {
        None | Some(Value::Null) => String::new(),
        Some(v) => format!(
            "visión {}",
            if json_py::verdadero(Some(v)) {
                "sí"
            } else {
                "no"
            }
        ),
    }
}

/// El identificador de un documento: un texto (otro valor rompería el orden del original).
fn ident(valor: &Value) -> Result<String, Fallo> {
    valor.as_str().map(str::to_owned).ok_or(Fallo::Original)
}

/// `_doc_detectados()`.
fn detectados(rutas: &RutasBrida) -> Result<Vec<Documento>, Corte> {
    let procedencia = rutas.estado("detectados.json");
    let Some(Value::Array(lista)) = leer_json(&procedencia)? else {
        return Ok(Vec::new());
    };
    // La lista que dejó otra versión de Brida no vale: el vigilante la rehace en su primera pasada.
    if !lista
        .iter()
        .filter_map(Value::as_object)
        .all(pesos_estado::de_esta_regla)
    {
        return Ok(Vec::new());
    }
    let mut docs = Vec::new();
    for x in lista.iter().filter_map(Value::as_object) {
        let Some(repo) = x.get("repo").filter(|r| json_py::verdadero(Some(r))) else {
            continue;
        };
        let partes = [
            format!("detectado {}", texto(repo)?),
            parte("formato", x.get("formato"))?,
            vision(x.get("vision")),
        ];
        let Some(texto_doc) = texto_documento(&partes)? else {
            continue;
        };
        let mut facetas = Map::new();
        if let Some(fabricante) = repo.as_str().and_then(fabricante_de) {
            facetas.insert("fabricante".into(), Value::from(fabricante));
        }
        if let Some(formato) = x.get("formato").and_then(Value::as_str) {
            let formato = minusculas(formato)?;
            if formato != "hf" {
                facetas.insert("formato".into(), Value::from(formato));
            }
        }
        if json_py::verdadero(x.get("vision")) {
            facetas.insert("modalidad".into(), Value::from("vision"));
        }
        let id = ident(repo)?;
        docs.push(Documento {
            titulo: id.clone(),
            id,
            ambito: "detectados",
            texto: texto_doc,
            procedencia: procedencia.clone(),
            facetas: Some(facetas),
            indice: None,
        });
    }
    Ok(docs)
}

/// `_doc_descargas()`.
fn descargas(rutas: &RutasBrida) -> Result<Vec<Documento>, Corte> {
    let procedencia = rutas.estado("descargas.json");
    let Some(Value::Array(lista)) = leer_json(&procedencia)? else {
        return Ok(Vec::new());
    };
    let mut docs = Vec::new();
    for x in lista.iter().filter_map(Value::as_object) {
        // `entrada.get("repo") if isinstance(entrada, dict) else None`, con `x.get(…) or {}`.
        let campo = |de: &str, clave: &str| x.get(de).and_then(Value::as_object)?.get(clave);
        let Some(repo) = o(&[
            campo("entrada", "repo"),
            campo("resumen", "que"),
            x.get("id"),
        ])
        .filter(|r| json_py::verdadero(Some(r))) else {
            continue;
        };
        let repo = texto(repo)?;
        let partes = [
            format!("descarga {repo}"),
            parte("estado", x.get("estado"))?,
            ficha(x.get("mensaje"), MAX_CHARS_CAMPO)?,
            parte("ident", x.get("ident"))?,
        ];
        let Some(texto_doc) = texto_documento(&partes)? else {
            continue;
        };
        let id = match x.get("id") {
            Some(id) if json_py::verdadero(Some(id)) => ident(id)?,
            _ => repo.clone(),
        };
        docs.push(Documento {
            id,
            ambito: "descargas",
            titulo: repo,
            texto: texto_doc,
            procedencia: procedencia.clone(),
            facetas: None,
            indice: None,
        });
    }
    Ok(docs)
}

/// `_doc_fichas()`: las fichas que ya están en disco.
fn fichas(rutas: &RutasBrida) -> Result<Vec<Documento>, Corte> {
    let procedencia = rutas.estado("fichas.json");
    let Some(Value::Array(lista)) = leer_json(&procedencia)? else {
        return Ok(Vec::new());
    };
    let mut docs = Vec::new();
    for x in lista.iter().filter_map(Value::as_object) {
        let id = o(&[x.get("id"), x.get("repo")]);
        let cuerpo = o(&[x.get("text"), x.get("texto"), x.get("descripcion")]);
        let texto_doc = ficha(cuerpo, MAX_CHARS_DOC)?;
        let Some(id) = id.filter(|i| json_py::verdadero(Some(i))) else {
            continue;
        };
        if texto_doc.is_empty() {
            continue;
        }
        docs.push(Documento {
            id: texto(id)?,
            ambito: "fichas",
            titulo: texto(o(&[x.get("titulo"), Some(id)]).unwrap_or(id))?,
            texto: texto_doc,
            procedencia: procedencia.clone(),
            facetas: None,
            indice: None,
        });
    }
    Ok(docs)
}

/// `len(valor)` de Python; un número o un booleano lanzan `TypeError`.
fn largo(valor: &Value) -> Result<usize, Corte> {
    match valor {
        Value::Array(a) => Ok(a.len()),
        Value::Object(o) => Ok(o.len()),
        Value::String(s) => Ok(s.chars().count()),
        _ => Err(Corte::Excepcion),
    }
}

/// `_doc_actividad()`: un documento por motor de `estado.json` y otro con los procesos sueltos.
fn actividad(rutas: &RutasBrida) -> Result<Vec<Documento>, Corte> {
    let mut docs = Vec::new();
    let procedencia = rutas.estado("estado.json");
    if let Some(Value::Object(estado)) = leer_json(&procedencia)? {
        let mut motores: Vec<(&String, &Value)> = estado.iter().collect();
        motores.sort_by(|a, b| a.0.cmp(b.0));
        for (nombre, info) in motores {
            let Some(info) = info.as_object() else {
                continue;
            };
            let mut partes = vec![format!("actividad {nombre}")];
            for clave in ["resultado", "prueba"] {
                if json_py::verdadero(info.get(clave)) {
                    partes.push(ficha(info.get(clave), MAX_CHARS_CAMPO)?);
                }
            }
            let Some(texto_doc) = texto_documento(&partes)? else {
                continue;
            };
            docs.push(Documento {
                id: format!("motor-{nombre}"),
                ambito: "actividad",
                titulo: nombre.clone(),
                texto: texto_doc,
                procedencia: procedencia.clone(),
                facetas: None,
                indice: None,
            });
        }
    }
    let procedencia = rutas.estado("vigilante.json");
    if let Some(Value::Object(vigilante)) = leer_json(&procedencia)? {
        let sueltos = vigilante
            .get("sueltos")
            .filter(|s| json_py::verdadero(Some(s)));
        if let Some(sueltos) = sueltos {
            let frase = format!("{} procesos sueltos registrados", largo(sueltos)?);
            if let Some(texto_doc) = redactar(&frase, MAX_CHARS_DOC)? {
                docs.push(Documento {
                    id: "vigilante-sueltos".into(),
                    ambito: "actividad",
                    titulo: "Procesos sueltos".into(),
                    texto: texto_doc,
                    procedencia,
                    facetas: None,
                    indice: None,
                });
            }
        }
    }
    Ok(docs)
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn la_redaccion_quita_secretos_y_url() {
        let r = |t: &str| redactar(t, 500).expect("se redacta aquí");
        assert_eq!(
            r("token: abc, hola https://x.y/z  fin"),
            Some("[redactado], hola [redactado] fin".into())
        );
        assert_eq!(
            r("HF_abcdefgh1 y sk-12345678"),
            Some("[redactado] y [redactado]".into())
        );
        assert_eq!(r("Bearer\u{1c}xyz ok"), Some("[redactado] ok".into()));
        assert_eq!(r(&"a".repeat(20)), Some("[redactado]".into()));
        assert_eq!(r(&"a".repeat(65)), Some("a".repeat(65)));
        assert_eq!(r(" \u{1f} "), None);
        assert_eq!(redactar("abc def", 5).ok().flatten(), Some("abc d".into()));
        assert!(redactar("ıx", 5).is_err());
    }

    #[test]
    fn o_es_el_or_de_python() {
        let (cero, uno, nulo) = (Value::from(0), Value::from(1), Value::Null);
        assert_eq!(o(&[Some(&cero), Some(&uno)]), Some(&uno));
        assert_eq!(o(&[Some(&uno), None]), Some(&uno));
        assert_eq!(o(&[None, Some(&cero)]), None);
        assert_eq!(o(&[Some(&nulo), None]), None);
        assert!(largo(&Value::from(3)).is_err());
        assert_eq!(largo(&Value::from("ñañ")).ok(), Some(3));
    }
}
