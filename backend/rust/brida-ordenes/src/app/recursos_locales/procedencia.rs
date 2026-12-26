//! `generar.procedencia`: de dónde viene un recurso (fuente, repo y revisión o ids de Civitai) y
//! su licencia como dato; y lo que dice el enlace de un peso a la caché de HF.

use std::io::Read as _;
use std::sync::OnceLock;

use brida_nucleo::json_py;
use regex::Regex;
use serde_json::{Map, Value, json};

use super::{
    Corte, Inventario, Paso, Recurso, como_objeto, es_hex, objeto_de, texto_o_vacio, unir,
};
use crate::py;

/// Los caracteres de README que el original lee (`read(8192)`).
const MAX_README: usize = 8192;

fn re_snap_hf() -> Paso<&'static Regex> {
    static RE: OnceLock<Option<Regex>> = OnceLock::new();
    RE.get_or_init(|| Regex::new(r"/models--([^/]+?)--([^/]+)/snapshots/([0-9a-f]{40})/(.+)$").ok())
        .as_ref()
        .ok_or(Corte::Derivar)
}

fn re_civitai_en_hf() -> Paso<&'static Regex> {
    static RE: OnceLock<Option<Regex>> = OnceLock::new();
    RE.get_or_init(|| Regex::new(r"/snapshots/[0-9a-f]{40}/\d{1,10}/\d{1,10}/[^/]+$").ok())
        .as_ref()
        .ok_or(Corte::Derivar)
}

/// `generar.procedencia(r)`: la ficha `{fuente, repo, revision, archivo, modelo_id, version_id,
/// licencia}`. Lo que en el original lanza sale como [`Corte::Excepcion`].
pub(in crate::app) fn procedencia(inv: &Inventario<'_>, r: &Recurso) -> Paso<Map<String, Value>> {
    let fuente = match r.get("origen") {
        Some(o) if json_py::verdadero(Some(o)) => o.clone(),
        _ => Value::from("local"),
    };
    let Value::Object(mut p) = json!({
        "fuente": fuente, "repo": null, "revision": null, "archivo": null, "modelo_id": null,
        "version_id": null, "licencia": null,
    }) else {
        return Err(Corte::Derivar);
    };
    let campo = |m: &Map<String, Value>, clave: &str| m.get(clave).cloned().unwrap_or(Value::Null);
    let comfyui = r.get("motor") == Some(&json!("comfyui"));
    let enlazado = r
        .get("enlazado")
        .is_none_or(|e| json_py::verdadero(Some(e)));
    let pares = if comfyui && !enlazado {
        // Solo en la caché de HF.
        let snap = instantanea(
            inv,
            &texto_o_vacio(r.get("repo")),
            &texto_o_vacio(r.get("revision")),
        );
        vec![
            ("fuente", Value::from("huggingface")),
            ("repo", campo(r, "repo")),
            ("revision", campo(r, "revision")),
            ("archivo", campo(r, "archivo")),
            ("licencia", licencia_readme(&snap)),
        ]
    } else if comfyui {
        de_imagen(inv, &unir(inv.imagen(), &texto_o_vacio(r.get("id"))))?
    } else if let Some((repo, revision)) = de_id_hf(&texto_o_vacio(r.get("id"))) {
        let snap = instantanea(inv, &repo, &revision);
        vec![
            ("fuente", Value::from("huggingface")),
            ("repo", Value::from(repo)),
            ("revision", Value::from(revision)),
            ("licencia", licencia_readme(&snap)),
        ]
    } else {
        Vec::new()
    };
    for (clave, valor) in pares {
        p.insert(clave.to_owned(), valor);
    }
    Ok(p)
}

/// La procedencia de un peso enlazado en `imagen`: su ficha de Civitai (o de HF a través de
/// ella), su sidecar `.hf.json` o el enlace a la instantánea de la caché.
fn de_imagen(inv: &Inventario<'_>, ruta: &str) -> Paso<Vec<(&'static str, Value)>> {
    let campo = |m: &Map<String, Value>, clave: &str| m.get(clave).cloned().unwrap_or(Value::Null);
    let ficha = objeto_de(&format!("{ruta}.civitai.json"))?;
    let leer_hf = || -> Paso<Map<String, Value>> { objeto_de(&format!("{ruta}.hf.json")) };
    if ficha.is_empty() {
        let hfj = leer_hf()?;
        if !hfj.is_empty() {
            return Ok(vec![
                ("fuente", Value::from("huggingface")),
                ("repo", campo(&hfj, "repo")),
                ("revision", campo(&hfj, "revision")),
                ("archivo", campo(&hfj, "archivo")),
                ("licencia", campo(&hfj, "licencia")),
            ]);
        }
        let Some((repo, revision, archivo)) = snapshot_de_enlace(ruta)? else {
            return Ok(Vec::new());
        };
        let snap = instantanea(inv, &repo, &revision);
        return Ok(vec![
            ("fuente", Value::from("huggingface")),
            ("repo", Value::from(repo)),
            ("revision", Value::from(revision)),
            ("archivo", Value::from(archivo)),
            ("licencia", licencia_readme(&snap)),
        ]);
    }
    let origen = texto_o_vacio(ficha.get("origen")).to_lowercase();
    if matches!(origen.as_str(), "hf" | "huggingface") {
        let hfj = leer_hf()?;
        let uno = |clave: &str| match ficha.get(clave) {
            Some(v) if json_py::verdadero(Some(v)) => v.clone(),
            _ => campo(&hfj, clave),
        };
        return Ok(vec![
            ("fuente", Value::from("huggingface")),
            ("repo", uno("repo")),
            ("revision", uno("revision")),
            ("archivo", uno("archivo")),
            ("licencia", uno("licencia")),
        ]);
    }
    let espejo = como_objeto(ficha.get("espejo"))?;
    Ok(vec![
        ("fuente", Value::from("civitai")),
        ("modelo_id", campo(&ficha, "modelo_id")),
        ("version_id", campo(&ficha, "version_id")),
        ("repo", campo(&espejo, "repo")),
        ("revision", campo(&espejo, "commit")),
        ("archivo", campo(&ficha, "archivo")),
        ("licencia", campo(&ficha, "licencia")),
    ])
}

/// `re.fullmatch(r"hf:([^@]+)@([0-9a-f]{40})", id)`: el repo y la revisión de un repo entero.
pub(in crate::app) fn de_id_hf(id: &str) -> Option<(String, String)> {
    let (repo, revision) = id.strip_prefix("hf:")?.split_once('@')?;
    (!repo.is_empty() && es_hex(revision, 40)).then(|| (repo.to_owned(), revision.to_owned()))
}

/// `os.path.join(HF_HUB, "models--" + repo.replace("/", "--"), "snapshots", revision)`.
fn instantanea(inv: &Inventario<'_>, repo: &str, revision: &str) -> String {
    let carpeta = unir(inv.hub(), &format!("models--{}", repo.replace('/', "--")));
    unir(&unir(&carpeta, "snapshots"), revision)
}

/// `generar._licencia_readme`: la licencia de la cabecera YAML del README de una instantánea.
/// El original lo lee como texto (UTF-8 con sustitución y saltos universales) hasta 8192
/// caracteres.
fn licencia_readme(snapshot: &str) -> Value {
    static RE: OnceLock<Option<Regex>> = OnceLock::new();
    let Some(re) = RE
        .get_or_init(|| Regex::new(r"(?m)^license:[\s\x1c-\x1f]*([^\n]+)$").ok())
        .as_ref()
    else {
        return Value::Null;
    };
    let Ok(archivo) = std::fs::File::open(unir(snapshot, "README.md")) else {
        return Value::Null;
    };
    // Cada carácter ocupa como mucho 4 bytes: con esto se leen los 8192 primeros enteros.
    let mut datos = Vec::new();
    let tope = u64::try_from(MAX_README * 4 + 4).unwrap_or(u64::MAX);
    if archivo.take(tope).read_to_end(&mut datos).is_err() {
        return Value::Null;
    }
    let texto = String::from_utf8_lossy(&datos)
        .replace("\r\n", "\n")
        .replace('\r', "\n");
    let cabecera: String = texto.chars().take(MAX_README).collect();
    if !cabecera.starts_with("---") {
        return Value::Null;
    }
    let yaml = cabecera.split("\n---").next().unwrap_or_default();
    re.captures(yaml)
        .and_then(|g| g.get(1))
        .map_or(Value::Null, |g| {
            let limpio = g
                .as_str()
                .trim_matches(py::espacio)
                .trim_matches(['\'', '"']);
            Value::from(limpio.chars().take(80).collect::<String>())
        })
}

/// `_RE_SNAP_HF.search(_primer_salto(ruta))`: repo, revisión y archivo del snapshot al que
/// enlaza la ruta.
fn snapshot_de_enlace(ruta: &str) -> Paso<Option<(String, String, String)>> {
    let salto = primer_salto(ruta)?;
    // El `$` de Python también casa antes de un salto de línea final.
    if salto.contains('\n') {
        return Err(Corte::Derivar);
    }
    Ok(re_snap_hf()?.captures(&salto).map(|c| {
        let g = |i| c.get(i).map_or("", |m| m.as_str());
        (
            format!("{}/{}", g(1), g(2)),
            g(3).to_owned(),
            g(4).to_owned(),
        )
    }))
}

/// `_RE_CIVITAI_EN_HF.search(_primer_salto(ruta))`: un archivo de una colección de HF organizada
/// por `<modelo>/<versión>` de Civitai.
pub(super) fn civitai_en_hf(ruta: &str) -> Paso<bool> {
    let salto = primer_salto(ruta)?;
    if salto.contains('\n') {
        return Err(Corte::Derivar);
    }
    Ok(re_civitai_en_hf()?.is_match(&salto))
}

/// `generar._primer_salto`: el destino inmediato de un enlace, no el final.
fn primer_salto(ruta: &str) -> Paso<String> {
    let enlace = std::fs::symlink_metadata(ruta).is_ok_and(|m| m.file_type().is_symlink());
    if !enlace {
        return Ok(ruta.to_owned());
    }
    let Ok(destino) = std::fs::read_link(ruta) else {
        return Ok(ruta.to_owned());
    };
    let destino = destino
        .into_os_string()
        .into_string()
        .map_err(|_| Corte::Derivar)?;
    let unido = if destino.starts_with('/') {
        destino
    } else {
        let carpeta = ruta.rsplit_once('/').map_or("", |(c, _)| c);
        unir(carpeta, &destino)
    };
    Ok(normpath(&unido))
}

/// `posixpath.normpath`.
pub(in crate::app) fn normpath(ruta: &str) -> String {
    if ruta.is_empty() {
        return ".".to_owned();
    }
    let barras = ruta.len() - ruta.trim_start_matches('/').len();
    let inicio = match barras {
        0 => "",
        2 => "//",
        _ => "/",
    };
    let mut partes: Vec<&str> = Vec::new();
    for parte in ruta.split('/') {
        match parte {
            "" | "." => {}
            ".." if !inicio.is_empty() && partes.is_empty() => {}
            ".." if partes.last().is_some_and(|p| *p != "..") => {
                partes.pop();
            }
            otra => partes.push(otra),
        }
    }
    let cuerpo = format!("{inicio}{}", partes.join("/"));
    if cuerpo.is_empty() {
        ".".to_owned()
    } else {
        cuerpo
    }
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn normpath_como_posixpath() {
        for (ruta, esperado) in [
            ("/a/b/../c", "/a/c"),
            ("a/../../b", "../b"),
            ("/../a", "/a"),
            ("//a//b/", "//a/b"),
            ("///a", "/a"),
            ("./", "."),
            ("", "."),
        ] {
            assert_eq!(normpath(ruta), esperado, "{ruta}");
        }
    }

    #[test]
    fn el_repo_y_la_revision_de_un_id_de_hf() {
        let rev = "a".repeat(40);
        assert_eq!(
            de_id_hf(&format!("hf:org/m@{rev}")),
            Some(("org/m".to_owned(), rev.clone())),
            "un repo entero"
        );
        assert_eq!(
            de_id_hf(&format!("hf:o@g/m@{rev}")),
            None,
            "una arroba en el repo"
        );
        assert_eq!(de_id_hf(&format!("hf:@{rev}")), None, "sin repo");
        assert_eq!(de_id_hf("hf:org/m@abc"), None, "revisión corta");
    }
}
