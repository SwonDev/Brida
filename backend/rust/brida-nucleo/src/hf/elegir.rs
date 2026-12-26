//! La selección de archivos de `hf.py`: cuantizaciones GGUF agrupadas por partes, su preferencia,
//! el `mmproj` y la lista blanca de lo que se descarga.
//!
//! Los nombres que no son ASCII imprimible los resuelve el original: sus expresiones regulares
//! (con lookaround, `re.I` y `\d` de Unicode) solo coinciden con las de aquí en ASCII.

use std::cmp::Ordering;
use std::collections::HashMap;

use super::{Archivo, ErrorHf, Info};
use crate::json_py;

/// `PERMITIDOS`.
pub const PERMITIDOS: [&str; 12] = [
    "*.safetensors",
    "*.json",
    "*.jinja",
    "tokenizer.model",
    "*/tokenizer.model",
    "*.tiktoken",
    "*.txt",
    "README.md",
    "MTPLX_PACK_MANIFEST.json",
    "mtplx_runtime.json",
    "model.qwp",
    "assets/*",
];
/// `PROHIBIDOS`.
pub const PROHIBIDOS: [&str; 11] = [
    "*.bin",
    "*.pt",
    "*.pth",
    "*.ckpt",
    "*.pkl",
    "*.pickle",
    "*.py",
    "*.onnx",
    "*.onnx_data",
    "*.h5",
    "*.msgpack",
];
/// `_EXCLUIR_GGUF`.
const EXCLUIR_GGUF: [&str; 5] = ["imatrix", "draft", "dspark", "dflash", "ngram"];
/// `_ORDEN_GGUF`.
const ORDEN_GGUF: [&str; 6] = ["Q8_0", "Q6_K", "Q5_K_M", "Q4_K_M", "IQ4_XS", "Q3_K_M"];
/// `_BPW`.
const BPW: [(&str, f64); 36] = [
    ("F32", 32.0),
    ("BF16", 16.0),
    ("F16", 16.0),
    ("Q8_1", 9.0),
    ("Q8_0", 8.5),
    ("Q6_K", 6.56),
    ("Q5_1", 6.0),
    ("Q5_K_M", 5.69),
    ("Q5_K", 5.6),
    ("Q5_K_S", 5.54),
    ("Q5_0", 5.5),
    ("Q4_1", 5.0),
    ("Q4_K_M", 4.85),
    ("Q4_K", 4.8),
    ("Q4_K_S", 4.58),
    ("Q4_0", 4.5),
    ("IQ4_NL", 4.5),
    ("NVFP4", 4.5),
    ("IQ4_XS", 4.25),
    ("MXFP4", 4.25),
    ("MXFP4_MOE", 4.25),
    ("Q3_K_L", 4.0),
    ("Q3_K_M", 3.89),
    ("Q3_K", 3.9),
    ("IQ3_M", 3.66),
    ("Q3_K_S", 3.5),
    ("IQ3_S", 3.44),
    ("IQ3_XS", 3.3),
    ("IQ3_XXS", 3.06),
    ("Q2_K", 2.96),
    ("IQ2_M", 2.7),
    ("IQ2_S", 2.5),
    ("IQ2_XS", 2.31),
    ("IQ2_XXS", 2.06),
    ("IQ1_M", 1.75),
    ("IQ1_S", 1.56),
];
/// `_BPW_OBJETIVO` (`Q4_K_M`).
const BPW_OBJETIVO: f64 = 4.85;
/// `_FAMILIA_XL`.
const FAMILIA_XL: [(&str, &str); 9] = [
    ("Q8_K_XL", "Q8_0"),
    ("Q6_K_XL", "Q6_K"),
    ("Q5_K_XL", "Q5_K_M"),
    ("Q4_K_XL", "Q4_K_M"),
    ("Q3_K_XL", "Q3_K_M"),
    ("Q2_K_XL", "Q2_K"),
    ("Q4_0_4_4", "Q4_0"),
    ("Q4_0_4_8", "Q4_0"),
    ("Q4_0_8_8", "Q4_0"),
];

/// ASCII imprimible: lo único en que las expresiones del original coinciden con las de aquí.
fn imprimible(texto: &str) -> Result<(), ErrorHf> {
    if texto.bytes().all(|b| (0x20..0x7f).contains(&b)) {
        Ok(())
    } else {
        Err(ErrorHf::Original)
    }
}

/// `[A-Za-z0-9]` con `re.I` (en ASCII).
fn alnum(b: Option<&u8>) -> bool {
    b.is_some_and(u8::is_ascii_alphanumeric)
}

/// El final de la racha más larga de `pred` desde `i`.
fn racha(s: &[u8], i: usize, pred: fn(&u8) -> bool) -> usize {
    i + s
        .get(i..)
        .map_or(0, |r| r.iter().take_while(|b| pred(b)).count())
}

/// Si `s[i..]` empieza por `pref` sin distinguir mayúsculas.
fn empieza(s: &[u8], i: usize, pref: &str) -> bool {
    s.get(i..i + pref.len())
        .is_some_and(|t| t.eq_ignore_ascii_case(pref.as_bytes()))
}

/// Los finales posibles del cuerpo de `_RE_CUANT` desde `i`, en el orden en que los prueba el
/// motor de expresiones de Python (alternativas en orden, cuantificadores voraces).
fn finales_cuerpo(s: &[u8], i: usize) -> Vec<usize> {
    let mut sal = Vec::new();
    // IQ[1-4]_[A-Z0-9]+
    if empieza(s, i, "IQ")
        && s.get(i + 2).is_some_and(|b| (b'1'..=b'4').contains(b))
        && s.get(i + 3) == Some(&b'_')
    {
        let fin = racha(s, i + 4, u8::is_ascii_alphanumeric);
        sal.extend((i + 5..=fin).rev());
    }
    // Q[2-8]_(?:K(?:_[A-Z]+)?|[01](?:_[48]_[48])?)
    if empieza(s, i, "Q")
        && s.get(i + 1).is_some_and(|b| (b'2'..=b'8').contains(b))
        && s.get(i + 2) == Some(&b'_')
    {
        let j = i + 3;
        if empieza(s, j, "K") {
            if s.get(j + 1) == Some(&b'_') {
                let fin = racha(s, j + 2, u8::is_ascii_alphabetic);
                sal.extend((j + 3..=fin).rev());
            }
            sal.push(j + 1);
        }
        if s.get(j).is_some_and(|b| *b == b'0' || *b == b'1') {
            let ocho = |b: Option<&u8>| b.is_some_and(|b| *b == b'4' || *b == b'8');
            if s.get(j + 1) == Some(&b'_')
                && ocho(s.get(j + 2))
                && s.get(j + 3) == Some(&b'_')
                && ocho(s.get(j + 4))
            {
                sal.push(j + 5);
            }
            sal.push(j + 1);
        }
    }
    // MXFP4(?:_MOE)?|NVFP4|BF16|F16|F32
    if empieza(s, i, "MXFP4") {
        if empieza(s, i + 5, "_MOE") {
            sal.push(i + 9);
        }
        sal.push(i + 5);
    }
    for literal in ["NVFP4", "BF16", "F16", "F32"] {
        if empieza(s, i, literal) {
            sal.push(i + literal.len());
        }
    }
    sal
}

/// `_RE_CUANT.findall(texto)`: cada coincidencia, con el lookbehind y el lookahead de letras y
/// cifras y el retroceso del original.
fn cuantizaciones(texto: &str) -> Vec<String> {
    let s = texto.as_bytes();
    let mut sal = Vec::new();
    let mut i = 0;
    while i < s.len() {
        let detras = i.checked_sub(1).and_then(|k| s.get(k));
        let mut fin = None;
        if !alnum(detras) {
            let mut inicios = Vec::new();
            if empieza(s, i, "UD-") {
                inicios.push(i + 3);
            }
            inicios.push(i);
            fin = inicios
                .into_iter()
                .flat_map(|j| finales_cuerpo(s, j))
                .find(|f| !alnum(s.get(*f)));
        }
        match fin {
            Some(f) => {
                sal.push(texto.get(i..f).unwrap_or_default().to_owned());
                i = f;
            }
            None => i += 1,
        }
    }
    sal
}

/// `_cuantizacion(ruta)`: la del nombre del archivo y, si no, la de sus carpetas.
///
/// # Errors
///
/// [`ErrorHf::Original`] con un nombre que no es ASCII imprimible.
pub fn cuantizacion(ruta: &str) -> Result<Option<String>, ErrorHf> {
    imprimible(ruta)?;
    let (carpeta, nombre) = match ruta.rsplit_once('/') {
        Some((c, n)) => (c, n),
        None => ("", ruta),
    };
    for trozo in [nombre, carpeta] {
        if let Some(ultima) = cuantizaciones(trozo).pop() {
            return Ok(Some(ultima.to_ascii_uppercase()));
        }
    }
    Ok(None)
}

/// `_familia(cuant)`: (familia comparable, es `UD-`).
#[must_use]
pub fn familia(cuant: Option<&str>) -> (Option<String>, bool) {
    let Some(cuant) = cuant else {
        return (None, false);
    };
    let (ud, c) = match cuant.strip_prefix("UD-") {
        Some(resto) => (true, resto),
        None => (false, cuant),
    };
    let f = FAMILIA_XL
        .iter()
        .find(|(x, _)| *x == c)
        .map_or(c, |(_, f)| *f);
    (Some(f.to_owned()), ud)
}

/// `_bpw(familia)`: bits por peso; una desconocida cuenta como 16.
fn bpw(familia: Option<&str>) -> f64 {
    familia
        .and_then(|f| BPW.iter().find(|(c, _)| *c == f))
        .map_or(16.0, |(_, b)| *b)
}

/// `_patron_literal(ruta)`: el patrón de `fnmatch` que nombra exactamente ese archivo.
#[must_use]
pub fn patron_literal(ruta: &str) -> String {
    let mut sal = String::with_capacity(ruta.len());
    for c in ruta.chars() {
        if matches!(c, '*' | '?' | '[') {
            sal.push('[');
            sal.push(c);
            sal.push(']');
        } else {
            sal.push(c);
        }
    }
    sal
}

/// `fnmatchcase(ruta, patron)` para los patrones fijos de [`PERMITIDOS`] y [`PROHIBIDOS`], que
/// solo usan `*` (cualquier texto, también `/`).
fn encaja(ruta: &str, patron: &str) -> bool {
    let mut trozos = patron.split('*');
    let primero = trozos.next().unwrap_or_default();
    let Some(mut resto) = ruta.strip_prefix(primero) else {
        return false;
    };
    let trozos: Vec<&str> = trozos.collect();
    let Some((ultimo, medios)) = trozos.split_last() else {
        return resto.is_empty();
    };
    for medio in medios {
        match resto.find(medio) {
            Some(k) => resto = resto.get(k + medio.len()..).unwrap_or_default(),
            None => return false,
        }
    }
    resto.len() >= ultimo.len() && resto.ends_with(ultimo)
}

/// `_coincide(ruta, patrones)`.
#[must_use]
pub fn coincide(ruta: &str, patrones: &[&str]) -> bool {
    patrones.iter().any(|p| encaja(ruta, p))
}

/// Un grupo de `_grupos_gguf`: una cuantización con todas sus partes.
#[derive(Debug, Clone, PartialEq)]
pub struct Grupo {
    /// `partes`, en su orden.
    pub partes: Vec<Archivo>,
    /// `bytes`.
    pub bytes: i64,
    /// `cuant`.
    pub cuant: Option<String>,
    /// `familia`.
    pub familia: Option<String>,
    /// `ud`.
    pub ud: bool,
}

/// `_RE_CABEZAL_GGUF.search(bajo)`: una carpeta o un archivo que empieza por «mtp», o un archivo que acaba en él.
fn es_cabezal(bajo: &str) -> bool {
    let empieza = |s: &str| {
        s.strip_prefix("mtp")
            .is_some_and(|r| r.starts_with(['-', '_', '.', '/']))
    };
    empieza(bajo)
        || bajo
            .match_indices('/')
            .any(|(i, _)| bajo.get(i + 1..).is_some_and(empieza))
        || bajo
            .strip_suffix("mtp.gguf")
            .is_some_and(|r| r.ends_with(['-', '_', '.']))
}

/// `_RE_ADAPTADOR_GGUF.search(bajo)`: «lora» o «adapter» como palabra de letras.
fn es_adaptador(bajo: &str) -> bool {
    let s = bajo.as_bytes();
    let letra = |b: Option<&u8>| b.is_some_and(u8::is_ascii_lowercase);
    (0..s.len()).any(|i| {
        ["lora", "adapter"].iter().any(|p| {
            s.get(i..).is_some_and(|r| r.starts_with(p.as_bytes()))
                && !letra(i.checked_sub(1).and_then(|k| s.get(k)))
                && !letra(s.get(i + p.len()))
        })
    })
}

/// `_RE_PARTE.match(nombre)`: `(base, n, m)` de `base-0000N-of-0000M.gguf`.
fn parte(nombre: &str) -> Option<(&str, u32, u32)> {
    let s = nombre.as_bytes();
    let largo = s.len();
    // «-NNNNN-of-MMMMM.gguf» son 20 bytes y la base no puede estar vacía.
    if largo < 21 || !s.get(largo - 5..)?.eq_ignore_ascii_case(b".gguf") {
        return None;
    }
    let cola = s.get(largo - 20..largo - 5)?;
    let cifras = |t: &[u8]| t.iter().all(u8::is_ascii_digit);
    if cola.first() != Some(&b'-')
        || !cifras(cola.get(1..6)?)
        || !cola.get(6..10)?.eq_ignore_ascii_case(b"-of-")
        || !cifras(cola.get(10..15)?)
    {
        return None;
    }
    let n = nombre.get(largo - 19..largo - 14)?.parse().ok()?;
    let m = nombre.get(largo - 10..largo - 5)?.parse().ok()?;
    Some((nombre.get(..largo - 20)?, n, m))
}

/// `_grupos_gguf(archivos)`: las cuantizaciones completas, en el orden en que aparecen.
///
/// # Errors
///
/// [`ErrorHf::Original`] con un nombre que no es ASCII imprimible.
#[expect(
    clippy::case_sensitive_file_extension_comparisons,
    reason = "el texto ya está en minúsculas, como el `endswith` del original"
)]
pub fn grupos_gguf(archivos: &[Archivo]) -> Result<Vec<Grupo>, ErrorHf> {
    struct Bruto {
        clave: (String, String),
        partes: Vec<(u32, Archivo)>,
        total: i64,
        referencia: String,
    }
    let mut grupos: Vec<Bruto> = Vec::new();
    for a in archivos {
        let bajo = a.ruta.to_lowercase();
        if !bajo.ends_with(".gguf")
            || bajo.contains("mmproj")
            || EXCLUIR_GGUF.iter().any(|x| bajo.contains(x))
            || es_cabezal(&bajo)
            || es_adaptador(&bajo)
        {
            continue;
        }
        imprimible(&a.ruta)?;
        let (carpeta, nombre) = a.ruta.rsplit_once('/').unwrap_or(("", &a.ruta));
        let m = parte(nombre);
        let base = m.map_or_else(
            || {
                nombre
                    .get(..nombre.len().saturating_sub(5))
                    .unwrap_or_default()
            },
            |(base, _, _)| base,
        );
        let clave = (carpeta.to_owned(), base.to_owned());
        let indice = if let Some(k) = grupos.iter().position(|g| g.clave == clave) {
            k
        } else {
            grupos.push(Bruto {
                clave,
                partes: Vec::new(),
                total: m.map_or(1, |(_, _, total)| i64::from(total)),
                referencia: a.ruta.clone(),
            });
            grupos.len() - 1
        };
        let Some(g) = grupos.get_mut(indice) else {
            continue;
        };
        let n = m.map_or(1, |(_, n, _)| n);
        match g.partes.iter_mut().find(|(k, _)| *k == n) {
            Some(hueco) => hueco.1 = a.clone(),
            None => g.partes.push((n, a.clone())),
        }
        if let Some((_, _, total)) = m
            && i64::from(total) != g.total
        {
            g.total = -1;
        }
    }
    let mut completos = Vec::new();
    for mut g in grupos {
        g.partes.sort_by_key(|(n, _)| *n);
        let esperadas = (1..=g.total).map(|k| u32::try_from(k).unwrap_or(0));
        if g.total <= 0 || !g.partes.iter().map(|(n, _)| *n).eq(esperadas) {
            continue;
        }
        let partes: Vec<Archivo> = g.partes.into_iter().map(|(_, a)| a).collect();
        let bytes = partes
            .iter()
            .try_fold(0_i64, |s, p| s.checked_add(p.tam))
            .ok_or(ErrorHf::Original)?;
        let cuant = cuantizacion(&g.referencia)?;
        let (familia, ud) = familia(cuant.as_deref());
        completos.push(Grupo {
            partes,
            bytes,
            cuant,
            familia,
            ud,
        });
    }
    Ok(completos)
}

/// `_clave_preferencia(g)`: las de `_ORDEN_GGUF` primero, en su orden; las demás por cercanía a
/// `Q4_K_M` en bits por peso, con la de más calidad delante.
#[must_use]
pub fn clave_preferencia(a: &Grupo, b: &Grupo) -> Ordering {
    let orden = |g: &Grupo| {
        g.familia
            .as_deref()
            .and_then(|f| ORDEN_GGUF.iter().position(|o| *o == f))
    };
    match (orden(a), orden(b)) {
        (Some(x), Some(y)) => x.cmp(&y).then(a.ud.cmp(&b.ud)).then(a.bytes.cmp(&b.bytes)),
        (Some(_), None) => Ordering::Less,
        (None, Some(_)) => Ordering::Greater,
        (None, None) => {
            let (pa, pb) = (bpw(a.familia.as_deref()), bpw(b.familia.as_deref()));
            let (da, db) = (
                json_py::redondear((pa - BPW_OBJETIVO).abs(), 3),
                json_py::redondear((pb - BPW_OBJETIVO).abs(), 3),
            );
            da.total_cmp(&db)
                .then((-pa).total_cmp(&-pb))
                .then(a.ud.cmp(&b.ud))
                .then(a.bytes.cmp(&b.bytes))
        }
    }
}

/// `_elegir_mmproj(archivos, carpeta_pesos)`: el proyector de visión de la misma carpeta, en F16
/// si lo hay, y el más pequeño en empate.
///
/// # Errors
///
/// [`ErrorHf::Original`] con un nombre que no es ASCII imprimible.
#[expect(
    clippy::case_sensitive_file_extension_comparisons,
    reason = "el texto ya está en minúsculas, como el `endswith` del original"
)]
pub fn elegir_mmproj<'a>(
    archivos: &'a [Archivo],
    carpeta_pesos: &str,
) -> Result<Option<&'a Archivo>, ErrorHf> {
    const PREFERENCIA: [&str; 4] = ["F16", "BF16", "Q8_0", "F32"];
    let mut mejor: Option<((bool, usize, i64), &Archivo)> = None;
    for a in archivos {
        let bajo = a.ruta.to_lowercase();
        if !bajo.ends_with(".gguf") || !bajo.contains("mmproj") {
            continue;
        }
        let (carpeta, nombre) = a.ruta.rsplit_once('/').unwrap_or(("", &a.ruta));
        let c = cuantizacion(nombre)?;
        let posicion = c
            .as_deref()
            .and_then(|c| PREFERENCIA.iter().position(|p| *p == c))
            .unwrap_or(9);
        let clave = (carpeta != carpeta_pesos, posicion, a.tam);
        if mejor.as_ref().is_none_or(|(m, _)| clave < *m) {
            mejor = Some((clave, a));
        }
    }
    Ok(mejor.map(|(_, a)| a))
}

/// Lo que devuelve `elegir_archivos`.
#[derive(Debug, Clone, PartialEq)]
pub struct Plan {
    /// `patrones`.
    pub patrones: Vec<String>,
    /// `archivos`.
    pub archivos: Vec<String>,
    /// `bytes`.
    pub bytes: i64,
    /// `gguf`.
    pub gguf: Option<String>,
    /// `mmproj`.
    pub mmproj: Option<String>,
    /// `cuantizacion`.
    pub cuantizacion: Option<String>,
}

impl Plan {
    /// El diccionario del original.
    #[must_use]
    pub fn valor(&self) -> serde_json::Value {
        let texto = |t: &Option<String>| {
            t.clone()
                .map_or(serde_json::Value::Null, serde_json::Value::String)
        };
        serde_json::json!({
            "patrones": self.patrones,
            "archivos": self.archivos,
            "bytes": self.bytes,
            "gguf": texto(&self.gguf),
            "mmproj": texto(&self.mmproj),
            "cuantizacion": texto(&self.cuantizacion),
        })
    }
}

/// `elegir_archivos(info, formato, cabe, preferido)`.
///
/// # Errors
///
/// - [`ErrorHf::Valor`] sin GGUF completo o con un `preferido` que no es una cuantización;
/// - [`ErrorHf::NoCabe`] si `cabe` no acepta ninguna;
/// - [`ErrorHf::Original`] si `cabe` deriva o con nombres que solo el original resuelve.
#[expect(
    clippy::too_many_lines,
    reason = "las ramas de `elegir_archivos` en el orden del original"
)]
pub fn elegir_archivos(
    info: &Info,
    formato: &str,
    cabe: Option<&mut dyn FnMut(i64) -> Result<bool, ErrorHf>>,
    preferido: Option<&str>,
) -> Result<Plan, ErrorHf> {
    let archivos = &info.archivos;
    let mut tamanos: HashMap<&str, i64> = HashMap::new();
    for a in archivos {
        tamanos.insert(&a.ruta, a.tam);
    }
    let sin_safetensors: Vec<&str> = PERMITIDOS
        .iter()
        .copied()
        .filter(|p| *p != "*.safetensors")
        .collect();
    let (patrones, seleccion, gguf, mmproj, cuant) = if formato == "gguf" {
        let grupos = grupos_gguf(archivos)?;
        if grupos.is_empty() {
            return Err(ErrorHf::Valor(
                "el repositorio no tiene ningún GGUF completo utilizable (sin imatrix, draft ni dspark)"
                    .to_owned(),
            ));
        }
        let mut con_mmproj = Vec::with_capacity(grupos.len());
        for g in grupos {
            let carpeta = g
                .partes
                .first()
                .and_then(|p| p.ruta.rsplit_once('/'))
                .map_or("", |(c, _)| c)
                .to_owned();
            let mm = elegir_mmproj(archivos, &carpeta)?.cloned();
            let total = g
                .bytes
                .checked_add(mm.as_ref().map_or(0, |m| m.tam))
                .ok_or(ErrorHf::Original)?;
            con_mmproj.push((g, mm, total));
        }
        let elegido = if let Some(preferido) = preferido.filter(|p| !p.is_empty()) {
            con_mmproj
                .into_iter()
                .find(|(g, _, _)| g.partes.iter().any(|p| p.ruta == preferido))
                .ok_or_else(|| {
                    ErrorHf::Valor(
                        "ese archivo no es una cuantización GGUF completa de este repositorio"
                            .to_owned(),
                    )
                })?
        } else if let Some(cabe) = cabe {
            con_mmproj.sort_by(|a, b| clave_preferencia(&a.0, &b.0));
            let mut hallado = None;
            for candidato in con_mmproj {
                if cabe(candidato.2)? {
                    hallado = Some(candidato);
                    break;
                }
            }
            hallado.ok_or_else(|| {
                ErrorHf::NoCabe(
                    "ninguna cuantización de este GGUF cabe en la memoria o el espacio disponible"
                        .to_owned(),
                )
            })?
        } else {
            let clave = |g: &Grupo| {
                let b = bpw(g.familia.as_deref());
                ((b - BPW_OBJETIVO).abs(), -b, g.ud)
            };
            let mut mejor: Option<(f64, f64, bool)> = None;
            let mut elegido = None;
            for candidato in con_mmproj {
                let k = clave(&candidato.0);
                let gana = mejor.is_none_or(|m| {
                    k.0.total_cmp(&m.0)
                        .then(k.1.total_cmp(&m.1))
                        .then(k.2.cmp(&m.2))
                        .is_lt()
                });
                if gana {
                    mejor = Some(k);
                    elegido = Some(candidato);
                }
            }
            elegido.ok_or(ErrorHf::Original)?
        };
        let (grupo, mm, _) = elegido;
        let mm_ruta = mm.map(|m| m.ruta);
        let mut exactos: Vec<String> = grupo.partes.iter().map(|p| p.ruta.clone()).collect();
        exactos.extend(mm_ruta.clone());
        let mut patrones: Vec<String> = exactos.iter().map(|r| patron_literal(r)).collect();
        patrones.extend(sin_safetensors.iter().map(|p| (*p).to_owned()));
        let seleccion: Vec<String> = archivos
            .iter()
            .filter(|a| {
                exactos.contains(&a.ruta)
                    || (coincide(&a.ruta, &sin_safetensors) && !coincide(&a.ruta, &PROHIBIDOS))
            })
            .map(|a| a.ruta.clone())
            .collect();
        (
            patrones,
            seleccion,
            grupo.partes.first().map(|p| p.ruta.clone()),
            mm_ruta,
            grupo.cuant,
        )
    } else {
        let seleccion: Vec<String> = archivos
            .iter()
            .filter(|a| coincide(&a.ruta, &PERMITIDOS) && !coincide(&a.ruta, &PROHIBIDOS))
            .map(|a| a.ruta.clone())
            .collect();
        (
            PERMITIDOS.iter().map(|p| (*p).to_owned()).collect(),
            seleccion,
            None,
            None,
            None,
        )
    };
    let bytes = seleccion
        .iter()
        .map(|r: &String| tamanos.get(r.as_str()).copied().unwrap_or(0))
        .try_fold(0_i64, i64::checked_add)
        .ok_or(ErrorHf::Original)?;
    Ok(Plan {
        patrones,
        archivos: seleccion,
        bytes,
        gguf,
        mmproj,
        cuantizacion: cuant,
    })
}

#[cfg(test)]
mod tests {
    use super::{Archivo, grupos_gguf};

    /// Así publican sus repositorios unsloth, Meta e ISTA: la pieza que acelera, junto al modelo.
    #[test]
    fn la_pieza_que_acelera_no_es_una_cuantizacion() {
        let archivos: Vec<Archivo> = [
            "Modelo-UD-Q4_K_M.gguf",
            "mtp-Modelo-Q8_0.gguf",
            "Modelo-MTP.gguf",
            "mtp/Modelo-BF16.gguf",
            "dflash-Modelo-Q8_0.gguf",
            "ngram/Modelo-Q8_0.gguf",
            "engram/Modelo-Q8_0.gguf",
            "Modelo-MTP-Q6_K.gguf",
        ]
        .iter()
        .map(|ruta| Archivo {
            ruta: (*ruta).to_owned(),
            tam: 1,
            sha256: None,
        })
        .collect();
        let quedan: Vec<String> = grupos_gguf(&archivos)
            .unwrap_or_default()
            .into_iter()
            .flat_map(|g| g.partes)
            .map(|p| p.ruta)
            .collect();
        assert_eq!(quedan, ["Modelo-UD-Q4_K_M.gguf", "Modelo-MTP-Q6_K.gguf"]);
    }
}
