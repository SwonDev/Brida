//! Lo que `recursos_contrato` añade a cada recurso: dónde encaja como pieza (`componente_de`),
//! qué plantillas puede usar, qué le falta para cada una y `_enriquecer` (procedencia, licencia,
//! cuantización, de dónde sale la familia, requisitos de memoria y, en las `LoRA`, con qué
//! modelos encajan).
//!
//! Los requisitos de un modelo con todos sus componentes cuentan su memoria y miran si cabe ahora
//! ([`super::memoria_generar`]).
//!
//! **Frontera.** La detección de `ComfyUI` sin caché (un componente que no se llama como los
//! oficiales) deriva, como la memoria en vivo con algún chat cargado.

use std::collections::{BTreeMap, BTreeSet};
use std::os::unix::fs::MetadataExt as _;
use std::sync::OnceLock;

use brida_nucleo::{json_py, memoria, util};
use regex::Regex;
use serde_json::{Map, Value, json};

use super::memoria_generar::{
    Guardia, Receta, familia_memoria, necesidad_bytes, pesos_magenta, stt_disponible,
};
use crate::app::capacidad::truncar;
use crate::app::recursos_locales::{
    Corte, Inventario, Paso, Recurso, ascii, base_de, como_objeto, cuantizacion,
    es_peso_de_difusion, objeto_de, procedencia, raiz_nombre, texto_o_vacio,
};
use crate::py;

/// Las carpetas de los modelos principales de `ComfyUI` (`componentes.PRINCIPALES`).
const PRINCIPALES: [&str; 2] = ["diffusion_models", "checkpoints"];
/// La caché de detecciones de `ComfyUI` (`componentes.DETECCIONES`).
const DETECCIONES: &str = "detecciones-comfyui.json";
/// Un GiB.
const GIB: f64 = 1_073_741_824.0;
/// La nota de los requisitos.
const NOTA: &str = "estimación con los componentes compatibles de mayor tamaño; se valida otra vez antes de generar";

/// Cómo se buscan las equivalencias de un componente que no se llama como los oficiales.
#[derive(Clone, Copy, PartialEq, Eq)]
enum Deteccion {
    /// Solo lo ya detectado (`detectar_fn` con `deteccion_en_cache`).
    EnCache,
    /// `componentes.detectar`, que pregunta a `ComfyUI` por lo nuevo y escribe su caché: deriva.
    Viva,
}

/// La caché de detecciones de `ComfyUI`, leída una vez.
struct Detecciones<'a> {
    inv: &'a Inventario<'a>,
    cache: Option<Map<String, Value>>,
}

impl Detecciones<'_> {
    /// `componentes.deteccion_en_cache(ruta)`: la detección ya hecha del archivo, o `None`.
    fn de(&mut self, ruta: &str) -> Paso<Value> {
        let Some(clave) = clave_deteccion(ruta)? else {
            return Ok(Value::Null);
        };
        if self.cache.is_none() {
            self.cache = Some(objeto_de(&self.inv.rutas().estado(DETECCIONES))?);
        }
        Ok(self
            .cache
            .as_ref()
            .and_then(|c| c.get(&clave))
            .cloned()
            .unwrap_or(Value::Null))
    }
}

/// La clave de un archivo en la caché de detecciones, `{realpath}|{tamaño}|{int(mtime)}`, o
/// `None` si no existe.
fn clave_deteccion(ruta: &str) -> Paso<Option<String>> {
    let real = util::realpath(ruta);
    let Ok(meta) = std::fs::metadata(&real) else {
        return Ok(None);
    };
    // `int(st_mtime)` trunca hacia cero; antes de 1970 no coincide con los segundos enteros.
    if meta.mtime() < 0 {
        return Err(Corte::Derivar);
    }
    Ok(Some(format!("{real}|{}|{}", meta.len(), meta.mtime())))
}

/// `p["id"]@v{p["version"]}`.
fn etiqueta(p: &Map<String, Value>) -> String {
    format!(
        "{}@v{}",
        py::texto_de(p.get("id")),
        py::texto_de(p.get("version"))
    )
}

/// `valor in (lista or [])`, con la lista de una plantilla; otra forma (un texto, un objeto)
/// deriva.
fn en_lista(valor: Option<&Value>, lista: Option<&Value>) -> Paso<bool> {
    let valor = valor.unwrap_or(&Value::Null);
    match lista {
        l if !json_py::verdadero(l) => Ok(false),
        Some(Value::Array(a)) => Ok(a.contains(valor)),
        _ => Err(Corte::Derivar),
    }
}

/// `valor in p["familias"]` sin el `or []`: lo que no es iterable es el `TypeError` del original.
fn en_familias(valor: Option<&Value>, lista: Option<&Value>) -> Paso<bool> {
    match lista {
        Some(Value::Array(a)) => Ok(a.contains(valor.unwrap_or(&Value::Null))),
        None | Some(Value::Null | Value::Bool(_) | Value::Number(_)) => {
            Err(Corte::Excepcion("TypeError"))
        }
        _ => Err(Corte::Derivar),
    }
}

/// `r.get(clave) == otro.get(clave)` entre textos o nulos.
fn igual(a: &Map<String, Value>, b: &Map<String, Value>, clave: &str) -> bool {
    a.get(clave).unwrap_or(&Value::Null) == b.get(clave).unwrap_or(&Value::Null)
}

/// Los textos de una lista de la plantilla.
fn textos(valor: Option<&Value>) -> Paso<Vec<&str>> {
    match valor {
        Some(Value::Array(a)) => a.iter().map(|v| v.as_str().ok_or(Corte::Derivar)).collect(),
        _ => Err(Corte::Derivar),
    }
}

/// Completa la lista de `recursos()` como `recursos_contrato`: componentes, plantillas,
/// lo que falta a cada modelo principal y `_enriquecer`; al final quita `ruta_real`.
pub(super) fn completar(
    inv: &Inventario<'_>,
    lista: &mut [Recurso],
    todas: &[Map<String, Value>],
    tpl: &[Value],
) -> Paso<()> {
    let tpl: Vec<&Map<String, Value>> = tpl.iter().filter_map(Value::as_object).collect();
    let mut detecciones = Detecciones { inv, cache: None };
    for r in lista.iter_mut() {
        let componente_de = componente_de(inv, r, todas, &mut detecciones)?;
        r.insert("componente_de".to_owned(), Value::Array(componente_de));
        let plantillas = plantillas_de(inv, r, todas, &tpl)?;
        r.insert("plantillas".to_owned(), Value::Array(plantillas));
    }
    for i in 0..lista.len() {
        if let Some(componentes) = faltan_b29(inv, &lista[i], lista, todas, &mut detecciones)? {
            lista[i].insert("componentes".to_owned(), Value::Object(componentes));
        }
    }
    enriquecer(inv, lista, &tpl)?;
    for r in lista.iter_mut() {
        r.shift_remove("ruta_real");
    }
    Ok(())
}

/// `[{plantilla, componente}]` donde encaja el recurso como pieza (solo `ComfyUI`).
fn componente_de(
    inv: &Inventario<'_>,
    r: &Recurso,
    todas: &[Map<String, Value>],
    detecciones: &mut Detecciones<'_>,
) -> Paso<Vec<Value>> {
    let mut sal = Vec::new();
    if r.get("motor") != Some(&json!("comfyui")) {
        return Ok(sal);
    }
    let det = detecciones.de(&inv.ruta_real_de(r))?;
    for p in todas {
        let componentes = como_objeto(p.get("componentes"))?;
        for (nombre, regla) in &componentes {
            let Value::Object(regla) = regla else {
                return Err(Corte::Derivar);
            };
            if cumple(regla, r, &det)?.is_some() {
                sal.push(json!({"plantilla": etiqueta(p), "componente": nombre}));
            }
        }
    }
    Ok(sal)
}

/// Las plantillas donde se puede usar: para una `LoRA`, las que admiten `LoRA` de su familia
/// (de cualquier motor); para lo demás, aquellas cuyo modelo puede ser.
fn plantillas_de(
    inv: &Inventario<'_>,
    r: &Recurso,
    todas: &[Map<String, Value>],
    tpl: &[&Map<String, Value>],
) -> Paso<Vec<Value>> {
    let familia = r.get("familia");
    let mut sal = Vec::new();
    if r.get("carpeta") == Some(&json!("loras")) {
        for p in tpl {
            if !json_py::verdadero(p.get("admite_loras")) {
                continue;
            }
            let mut sirve = en_familias(familia, p.get("familias"))?;
            if !sirve && let Some(Value::Object(destinos)) = p.get("lora_modelos") {
                for conf in destinos.values() {
                    sirve = sirve || en_lista(familia, conf.get("familias"))?;
                }
            }
            if sirve {
                sal.push(Value::from(etiqueta(p)));
            }
        }
    } else {
        for p in todas {
            if modelo_sirve_para(inv, r, p)? {
                sal.push(Value::from(etiqueta(p)));
            }
        }
    }
    Ok(sal)
}

/// `generar._modelo_sirve_para`: mismo motor y familia y, en `ComfyUI`, la carpeta que declara la
/// plantilla o un peso de difusión para `diffusion_models`. En `MFLUX`, que el repo parta de uno
/// de los modelos base de la plantilla.
fn modelo_sirve_para(inv: &Inventario<'_>, r: &Recurso, p: &Map<String, Value>) -> Paso<bool> {
    if r.get("motor") != p.get("motor") || !json_py::verdadero(p.get("requiere_modelo")) {
        return Ok(false);
    }
    if !en_lista(r.get("familia"), p.get("familias"))? {
        return Ok(false);
    }
    let motor = r.get("motor").and_then(Value::as_str);
    if motor == Some("mflux") {
        let id = texto_o_vacio(r.get("id"));
        let repo = id.strip_prefix("hf:").unwrap_or(&id);
        let repo = repo.split('@').next().unwrap_or_default();
        return parte_de_mflux(repo, p);
    }
    if motor != Some("comfyui") || r.get("carpeta") == p.get("carpeta_modelo") {
        return Ok(true);
    }
    if p.get("carpeta_modelo") != Some(&json!("diffusion_models")) {
        return Ok(false);
    }
    es_peso_de_difusion(&inv.ruta_real_de(r))
}

/// `componentes._cumple(regla, r, det)`: el rango de preferencia (menor, mejor) con que el
/// recurso cumple la regla, o `None`.
fn cumple(regla: &Map<String, Value>, r: &Recurso, det: &Value) -> Paso<Option<usize>> {
    if !igual(r, regla, "carpeta") {
        return Ok(None);
    }
    if !json_py::verdadero(regla.get("oficiales")) {
        if !igual(r, regla, "familia") {
            return Ok(None);
        }
        return match regla.get("contiene") {
            c if !json_py::verdadero(c) => Ok(Some(0)),
            Some(Value::String(c)) => {
                Ok(archivo_en_minusculas(r)?.contains(c.as_str()).then_some(0))
            }
            _ => Err(Corte::Derivar),
        };
    }
    let oficiales = textos(regla.get("oficiales"))?;
    let archivo = r.get("archivo").and_then(Value::as_str);
    if let Some(i) = archivo.and_then(|a| oficiales.iter().position(|o| *o == a)) {
        return Ok(Some(i));
    }
    let det = match det {
        Value::Object(d) if !d.is_empty() => Some(d),
        d if json_py::verdadero(Some(d)) => return Err(Corte::Derivar),
        _ => None,
    };
    if let Some(det) = det {
        for clave in ["te_modelo", "firma_forma"] {
            let pide = regla.get(clave);
            if json_py::verdadero(pide) && det.get(clave) == pide {
                let raiz = raiz_nombre(&archivo_o_vacio(r)?)?;
                let raices = oficiales
                    .iter()
                    .map(|o| raiz_nombre(o))
                    .collect::<Paso<BTreeSet<_>>>()?;
                if raices.contains(&raiz) {
                    return Ok(Some(oficiales.len()));
                }
            }
        }
    }
    if json_py::verdadero(regla.get("familia")) && igual(r, regla, "familia") {
        return Ok(Some(oficiales.len() + 1));
    }
    Ok(None)
}

/// `r.get("archivo") or ""`, que el original trata como texto.
fn archivo_o_vacio(r: &Recurso) -> Paso<String> {
    match r.get("archivo") {
        Some(Value::String(a)) => Ok(a.clone()),
        a if !json_py::verdadero(a) => Ok(String::new()),
        _ => Err(Corte::Derivar),
    }
}

/// `(r.get("archivo") or "").lower()`.
fn archivo_en_minusculas(r: &Recurso) -> Paso<String> {
    Ok(ascii(&archivo_o_vacio(r)?)?.to_ascii_lowercase())
}

/// `componentes.candidatos(regla, inventario)`: las posiciones de lo instalado que cumple la
/// regla, la mejor primero (por rango y por id).
fn candidatos(
    inv: &Inventario<'_>,
    regla: &Map<String, Value>,
    lista: &[Recurso],
    modo: Deteccion,
    detecciones: &mut Detecciones<'_>,
) -> Paso<Vec<usize>> {
    let de_carpeta: Vec<usize> = (0..lista.len())
        .filter(|i| igual(&lista[*i], regla, "carpeta"))
        .collect();
    let mut det: BTreeMap<usize, Value> = BTreeMap::new();
    let con_equivalencia = json_py::verdadero(regla.get("oficiales"))
        && (json_py::verdadero(regla.get("te_modelo"))
            || json_py::verdadero(regla.get("firma_forma")));
    if con_equivalencia {
        let oficiales = textos(regla.get("oficiales"))?;
        for i in &de_carpeta {
            let archivo = lista[*i].get("archivo").and_then(Value::as_str);
            if archivo.is_some_and(|a| oficiales.contains(&a)) {
                continue;
            }
            if modo == Deteccion::Viva {
                return Err(Corte::Derivar);
            }
            // El original atrapa lo que lance la detección y lo avisa por stderr.
            let leida = detecciones
                .de(&inv.ruta_real_de(&lista[*i]))
                .map_err(|_| Corte::Derivar)?;
            det.insert(*i, leida);
        }
    }
    let mut pares = Vec::new();
    for i in de_carpeta {
        let d = det.get(&i).unwrap_or(&Value::Null);
        if let Some(rango) = cumple(regla, &lista[i], d)? {
            pares.push((rango, texto_o_vacio(lista[i].get("id")), i));
        }
    }
    pares.sort();
    Ok(pares.into_iter().map(|(_, _, i)| i).collect())
}

/// Para un modelo principal de `ComfyUI`, qué le falta para cada plantilla que lo usa.
fn faltan_b29(
    inv: &Inventario<'_>,
    r: &Recurso,
    lista: &[Recurso],
    todas: &[Map<String, Value>],
    detecciones: &mut Detecciones<'_>,
) -> Paso<Option<Map<String, Value>>> {
    let carpeta = r.get("carpeta").and_then(Value::as_str).unwrap_or_default();
    if r.get("motor") != Some(&json!("comfyui")) || !PRINCIPALES.contains(&carpeta) {
        return Ok(None);
    }
    let mut sal = Map::new();
    let claves = r
        .get("plantillas")
        .and_then(Value::as_array)
        .into_iter()
        .flatten();
    for clave in claves {
        let clave = clave.as_str().unwrap_or_default();
        let p = todas
            .iter()
            .find(|p| etiqueta(p) == clave)
            .ok_or(Corte::Derivar)?;
        let mut faltan = Vec::new();
        for (rol, regla) in &como_objeto(p.get("componentes"))? {
            let Value::Object(regla) = regla else {
                return Err(Corte::Derivar);
            };
            if candidatos(inv, regla, lista, Deteccion::EnCache, detecciones)?.is_empty() {
                // `(regla.get("oficiales") or [None])[0]`.
                let oficial = match regla.get("oficiales") {
                    o if !json_py::verdadero(o) => Value::Null,
                    Some(Value::Array(a)) => a[0].clone(),
                    _ => return Err(Corte::Derivar),
                };
                let carpeta = regla.get("carpeta").cloned().unwrap_or(Value::Null);
                faltan.push(json!({"rol": rol, "carpeta": carpeta, "oficial": oficial}));
            }
        }
        let estado = if faltan.is_empty() {
            "completo"
        } else {
            "faltan"
        };
        sal.insert(
            clave.to_owned(),
            json!({"estado": estado, "faltan": faltan}),
        );
    }
    Ok(Some(sal))
}

/// `generar.base_de_mflux(repo, plantilla)` sin lanzar: si algún modelo base de la plantilla
/// (sin separadores) aparece en el nombre del repo. Unas bases que no son una lista de textos las
/// resuelve el original.
fn parte_de_mflux(repo: &str, p: &Map<String, Value>) -> Paso<bool> {
    let limpio = |texto: &str| -> String {
        texto
            .chars()
            .filter(|c| c.is_ascii_lowercase() || c.is_ascii_digit())
            .collect()
    };
    let nombre = limpio(&ascii(repo.rsplit('/').next().unwrap_or_default())?.to_ascii_lowercase());
    let bases = match p.get("bases_mflux") {
        Some(Value::Array(bases)) => bases.as_slice(),
        b if !json_py::verdadero(b) => &[],
        _ => return Err(Corte::Derivar),
    };
    let mut parte = false;
    for base in bases {
        let base = base.as_str().ok_or(Corte::Derivar)?;
        parte |= nombre.contains(&limpio(base));
    }
    Ok(parte)
}

/// `generar._bytes_en_mps(item, motor)`: en `ComfyUI` un peso fp8 ocupa el doble en MPS.
pub(super) fn bytes_en_mps(item: &Map<String, Value>, motor: Option<&Value>) -> Paso<i64> {
    static RE: OnceLock<Option<Regex>> = OnceLock::new();
    let re = RE
        .get_or_init(|| Regex::new("fp8|e4m3|e5m2").ok())
        .as_ref()
        .ok_or(Corte::Derivar)?;
    let b = entero(item.get("bytes"))?;
    let dobla = motor.is_none_or(|m| m.is_null() || m == "comfyui");
    let nombre = match item.get("id").filter(|v| json_py::verdadero(Some(v))) {
        Some(id) => texto_o_vacio(Some(id)),
        None => texto_o_vacio(item.get("archivo")),
    };
    let nombre = ascii(&nombre)?.to_ascii_lowercase();
    Ok(if dobla && re.is_match(base_de(&nombre)) {
        b.checked_mul(2).ok_or(Corte::Derivar)?
    } else {
        b
    })
}

/// `int(valor or 0)` de los bytes de un recurso, que siempre son un entero.
pub(super) fn entero(valor: Option<&Value>) -> Paso<i64> {
    match valor {
        v if !json_py::verdadero(v) => Ok(0),
        Some(Value::Number(n)) => n.as_i64().ok_or(Corte::Derivar),
        _ => Err(Corte::Derivar),
    }
}

/// `_cuantizacion_recurso(r)`: la cuantización de su archivo o de su id.
fn cuantizacion_de(r: &Recurso) -> Paso<Option<String>> {
    cuantizacion(&[
        &texto_o_vacio(r.get("archivo")),
        &texto_o_vacio(r.get("id")),
    ])
}

/// `_enriquecer(lista, tpl)`: cada recurso con su procedencia, licencia, cuantización, fuente de
/// la familia y requisitos, y las `LoRA` con sus modelos compatibles.
fn enriquecer(
    inv: &Inventario<'_>,
    lista: &mut [Recurso],
    tpl: &[&Map<String, Value>],
) -> Paso<()> {
    let es_lora = |r: &Recurso| r.get("carpeta") == Some(&json!("loras"));
    let modelos: Vec<(Value, Value)> = lista
        .iter()
        .filter(|x| !es_lora(x))
        .filter(|x| {
            let con_plantillas = json_py::verdadero(x.get("plantillas"));
            let bajo = x
                .get("componente_de")
                .and_then(Value::as_array)
                .is_some_and(|c| {
                    c.iter()
                        .any(|c| c.get("componente") == Some(&json!("modelo_bajo")))
                });
            con_plantillas || bajo
        })
        .map(|x| {
            let campo = |k: &str| x.get(k).cloned().unwrap_or(Value::Null);
            (campo("id"), campo("familia"))
        })
        .collect();
    // La misma lectura de la memoria sirve para todos los modelos de la consulta.
    let guardia = Guardia::nueva(inv.rutas());
    for i in 0..lista.len() {
        let r = &lista[i];
        let bytes_mps = bytes_en_mps(r, r.get("motor"))?;
        let procedencia = procedencia(inv, r)?;
        // La licencia que el registro pide aceptar manda sobre la del README del repo.
        let licencia = [r.get("licencia"), procedencia.get("licencia")]
            .into_iter()
            .flatten()
            .find(|l| json_py::verdadero(Some(l)))
            .or_else(|| procedencia.get("licencia"))
            .cloned()
            .unwrap_or(Value::Null);
        let cuantizacion = cuantizacion_de(r)?;
        let familia_fuente = match r.get("familia_fuente") {
            Some(f) if json_py::verdadero(Some(f)) => f.clone(),
            _ if json_py::verdadero(r.get("base")) => json!("base_civitai"),
            _ if r.get("motor") == Some(&json!("mlx-audio")) => json!("config"),
            _ if json_py::verdadero(r.get("familia")) => json!("nombre"),
            _ => Value::Null,
        };
        let (mut requisitos, mut por_plantilla) = (Value::Null, Map::new());
        let mut compatibles = None;
        if es_lora(r) {
            compatibles = Some(compatible_con(r, &familia_fuente, tpl, &modelos)?);
        } else {
            let claves = r.get("plantillas").and_then(Value::as_array);
            let validas = claves.into_iter().flatten().filter_map(|k| {
                tpl.iter()
                    .find(|p| Some(etiqueta(p).as_str()) == k.as_str())
            });
            for (pos, p) in validas.enumerate() {
                let req = requisitos_de_plantilla(inv, r, bytes_mps, p, lista, &guardia)?;
                if pos == 0 {
                    requisitos = req.clone();
                }
                if !req.is_null() {
                    por_plantilla.insert(texto_o_vacio(p.get("id")), req);
                }
            }
        }
        let r = &mut lista[i];
        r.insert("bytes_mps".to_owned(), Value::from(bytes_mps));
        r.insert("procedencia".to_owned(), Value::Object(procedencia));
        r.insert("licencia".to_owned(), licencia);
        r.insert("cuantizacion".to_owned(), json!(cuantizacion));
        r.insert("familia_fuente".to_owned(), familia_fuente);
        r.insert("requisitos".to_owned(), requisitos);
        r.insert(
            "requisitos_por_plantilla".to_owned(),
            Value::Object(por_plantilla),
        );
        if let Some(compatibles) = compatibles {
            r.insert("compatible_con".to_owned(), Value::Array(compatibles));
        }
    }
    Ok(())
}

/// Con qué modelos encaja una `LoRA` y por qué: las familias válidas salen de su familia y de
/// los `lora_modelos` de las plantillas que la admiten en un flujo de dos modelos.
fn compatible_con(
    r: &Recurso,
    familia_fuente: &Value,
    tpl: &[&Map<String, Value>],
    modelos: &[(Value, Value)],
) -> Paso<Vec<Value>> {
    let familia = r.get("familia").cloned().unwrap_or(Value::Null);
    let mut familias = BTreeSet::new();
    if json_py::verdadero(Some(&familia)) {
        familias.insert(familia.as_str().ok_or(Corte::Derivar)?.to_owned());
        for p in tpl {
            let Some(Value::Object(destinos)) = p.get("lora_modelos") else {
                continue;
            };
            for conf in destinos.values() {
                if en_lista(Some(&familia), conf.get("familias"))? {
                    for f in textos(conf.get("familias"))? {
                        familias.insert(f.to_owned());
                    }
                }
            }
        }
    }
    let fuente = match familia_fuente.as_str() {
        Some("base_civitai") => "su base de Civitai",
        Some("cabecera") => "su cabecera safetensors",
        _ => "su nombre",
    };
    let motivo = if familias.len() > 1 {
        let lista: Vec<&str> = familias.iter().map(String::as_str).collect();
        format!(
            "el flujo de dos modelos la admite en {}; la familia de la LoRA sale de {fuente}",
            lista.join(", ")
        )
    } else {
        format!(
            "misma familia ({}): la de la LoRA sale de {fuente} y el modelo la declara",
            py::texto_de(Some(&familia))
        )
    };
    Ok(modelos
        .iter()
        .filter(|(_, f)| f.as_str().is_some_and(|f| familias.contains(f)))
        .map(|(id, _)| json!({"modelo": id, "familia": familia, "motivo": motivo}))
        .collect())
}

/// `generar._requisitos_de_plantilla`: los requisitos de memoria del recurso para una
/// plantilla, con los componentes compatibles de mayor tamaño. Con todos, la memoria estimada y si
/// cabe ahora; si falta alguno, cuáles.
fn requisitos_de_plantilla(
    inv: &Inventario<'_>,
    r: &Recurso,
    bytes_mps: i64,
    primera: &Map<String, Value>,
    lista: &[Recurso],
    guardia: &Guardia<'_>,
) -> Paso<Value> {
    let motor = primera.get("motor");
    let mut detecciones = Detecciones { inv, cache: None };
    let mut comp: Vec<(String, Map<String, Value>)> = Vec::new();
    let componentes = como_objeto(primera.get("componentes"))?;
    for (rol, c) in &componentes {
        let Value::Object(c) = c else {
            return Err(Corte::Derivar);
        };
        let cands: Vec<&Recurso> = if rol == "modelo_bajo" {
            candidatos_modelo_bajo(inv, c, r, lista, &mut detecciones)?
        } else if json_py::verdadero(c.get("familia")) {
            let mismos: Vec<&Recurso> = lista
                .iter()
                .filter(|x| igual(x, c, "carpeta") && igual(x, c, "familia"))
                .collect();
            if rol == "codificador" {
                codificador_h3(r, mismos)?
            } else {
                mismos
            }
        } else {
            candidatos(inv, c, lista, Deteccion::Viva, &mut detecciones)?
                .into_iter()
                .map(|i| &lista[i])
                .collect()
        };
        let mut elegido: Option<(&Recurso, i64)> = None;
        for x in cands {
            let b = entero(x.get("bytes"))?;
            if elegido.is_none_or(|(_, mejor)| b > mejor) {
                elegido = Some((x, b));
            }
        }
        if let Some((x, b)) = elegido {
            let ficha = json!({
                "bytes": b, "bytes_mps": bytes_en_mps(x, motor)?,
                "id": x.get("id").cloned().unwrap_or(Value::Null),
                "familia": x.get("familia").cloned().unwrap_or(Value::Null),
            });
            comp.push((rol.clone(), ficha.as_object().cloned().unwrap_or_default()));
        }
    }
    let presentes: BTreeSet<&str> = comp.iter().map(|(rol, _)| rol.as_str()).collect();
    let faltan: Vec<&str> = componentes
        .keys()
        .map(String::as_str)
        .filter(|rol| !presentes.contains(rol))
        .collect::<BTreeSet<_>>()
        .into_iter()
        .collect();
    let modelo = json!({
        "bytes": entero(r.get("bytes"))?,
        "id": r.get("id").cloned().unwrap_or(Value::Null),
        "familia": r.get("familia").cloned().unwrap_or(Value::Null),
    });
    let modelo = modelo.as_object().cloned().unwrap_or_default();
    let receta = Receta {
        tipo: primera.get("tipo"),
        motor,
        modelo: &modelo,
        componentes: &comp,
        parametros: &Map::new(),
    };
    let (estimada, cabe, motivo) = estimacion(&receta, &faltan, lista, guardia)?;
    let familia_mem = familia_memoria(&receta)?;
    let (mut base, mut pesos, mut por_mpx) = (Value::Null, Value::Null, Value::Null);
    let (mut factor, mut clave) = (Value::Null, Value::Null);
    if let Some(f) = familia_mem {
        let mut suma = bytes_mps;
        for (_, c) in &comp {
            let mps = match entero(c.get("bytes_mps"))? {
                0 => entero(c.get("bytes"))?,
                n => n,
            };
            suma = suma.checked_add(mps).ok_or(Corte::Derivar)?;
        }
        let suma = memoria::exacto(suma).ok_or(Corte::Derivar)?;
        base = Value::from(truncar(f.base_gib * GIB)?);
        pesos = Value::from(truncar(f.factor * suma)?);
        por_mpx = Value::from(truncar(f.trabajo_mpx * GIB)?);
        factor = Value::from(f.factor);
        clave = Value::from(f.clave);
    }
    let con: BTreeSet<&str> = presentes;
    Ok(json!({
        "memoria_estimada_bytes": estimada,
        "plantilla": primera.get("id").cloned().unwrap_or(Value::Null),
        "memoria_base_bytes": base, "memoria_pesos_bytes": pesos,
        "memoria_por_mpx_bytes": por_mpx, "factor_pesos": factor, "familia_memoria": clave,
        "con_componentes": con, "cabe_ahora": cabe, "motivo_cabe": motivo, "nota": NOTA,
    }))
}

/// La memoria estimada de la receta, si cabe ahora y por qué no; sin estimación si faltan piezas.
fn estimacion(
    receta: &Receta<'_>,
    faltan: &[&str],
    lista: &[Recurso],
    guardia: &Guardia<'_>,
) -> Paso<(Value, bool, Value)> {
    if !faltan.is_empty() {
        let motivo = format!("faltan componentes: {}", faltan.join(", "));
        return Ok((Value::Null, false, Value::from(motivo)));
    }
    let estimada = necesidad_bytes(
        receta,
        || stt_disponible(lista),
        || pesos_magenta(guardia.rutas()),
    )?;
    let (cabe, motivo) = guardia.cabe(estimada)?;
    let motivo = if motivo.is_empty() {
        Value::Null
    } else {
        Value::from(motivo)
    };
    Ok((Value::from(estimada), cabe, motivo))
}

/// `generar._candidatos_modelo_bajo`: Wan 2.2 A14B necesita los dos expertos con la misma
/// cuantización.
fn candidatos_modelo_bajo<'l>(
    inv: &Inventario<'_>,
    regla: &Map<String, Value>,
    principal: &Recurso,
    lista: &'l [Recurso],
    detecciones: &mut Detecciones<'_>,
) -> Paso<Vec<&'l Recurso>> {
    let cands: Vec<&Recurso> = candidatos(inv, regla, lista, Deteccion::Viva, detecciones)?
        .into_iter()
        .map(|i| &lista[i])
        .collect();
    if !texto_o_vacio(principal.get("familia")).ends_with("_alto") {
        return Ok(cands);
    }
    let Some(propia) = cuantizacion_de(principal)? else {
        return Ok(Vec::new());
    };
    let mut sal = Vec::new();
    for x in cands {
        if cuantizacion_de(x)?.as_deref() == Some(propia.as_str()) {
            sal.push(x);
        }
    }
    Ok(sal)
}

/// `generar._candidatos_codificador_h3`: el codificador `MiniMax` H3 con la cuantización del
/// `DiT`, si lo hay.
fn codificador_h3<'l>(principal: &Recurso, cands: Vec<&'l Recurso>) -> Paso<Vec<&'l Recurso>> {
    if principal.get("familia") != Some(&json!("h3")) {
        return Ok(cands);
    }
    let Some(propia) = cuantizacion_de(principal)? else {
        return Ok(cands);
    };
    let mut emparejados = Vec::new();
    for x in &cands {
        if cuantizacion_de(x)?.as_deref() == Some(propia.as_str()) {
            emparejados.push(*x);
        }
    }
    Ok(if emparejados.is_empty() {
        cands
    } else {
        emparejados
    })
}

#[cfg(test)]
mod pruebas {
    use super::*;

    fn mapa(valor: Value) -> Map<String, Value> {
        match valor {
            Value::Object(m) => m,
            _ => Map::new(),
        }
    }

    #[test]
    fn la_equivalencia_medida_pide_el_tipo_y_la_raiz_de_un_oficial() {
        let regla = mapa(json!({
            "carpeta": "text_encoders", "te_modelo": "T5_XXL",
            "oficiales": ["umt5_xxl_fp8_e4m3fn_scaled.safetensors", "otro.safetensors"],
        }));
        let r = |archivo: &str| mapa(json!({"carpeta": "text_encoders", "archivo": archivo}));
        let det = json!({"te_modelo": "T5_XXL"});
        let oficial = r("otro.safetensors");
        assert_eq!(
            cumple(&regla, &oficial, &Value::Null).ok().flatten(),
            Some(1)
        );
        let misma_raiz = r("umt5_xxl_fp16.safetensors");
        assert_eq!(cumple(&regla, &misma_raiz, &det).ok().flatten(), Some(2));
        assert_eq!(
            cumple(&regla, &misma_raiz, &Value::Null).ok().flatten(),
            None
        );
        assert_eq!(
            cumple(&regla, &misma_raiz, &json!({"te_modelo": "CLIP_L"}))
                .ok()
                .flatten(),
            None
        );
        let otra_raiz = r("t5_otro_fp16.safetensors");
        assert_eq!(cumple(&regla, &otra_raiz, &det).ok().flatten(), None);
        // Una detección que no es un objeto: el original lanza al leerla.
        assert!(cumple(&regla, &misma_raiz, &json!([1])).is_err());
    }

    #[test]
    fn sin_oficiales_manda_la_familia_y_luego_contiene() {
        let regla = mapa(json!({"carpeta": "vae", "familia": "h3", "contiene": "audio"}));
        let audio =
            mapa(json!({"carpeta": "vae", "familia": "h3", "archivo": "H3_Audio.safetensors"}));
        let video =
            mapa(json!({"carpeta": "vae", "familia": "h3", "archivo": "h3_video.safetensors"}));
        // Otra familia no llega a mirar el archivo, aunque no sea texto.
        let otra = mapa(json!({"carpeta": "vae", "familia": "flux", "archivo": 5}));
        assert_eq!(cumple(&regla, &audio, &Value::Null).ok().flatten(), Some(0));
        assert_eq!(cumple(&regla, &video, &Value::Null).ok().flatten(), None);
        assert_eq!(cumple(&regla, &otra, &Value::Null).ok().flatten(), None);
    }

    #[test]
    fn las_familias_que_no_son_una_lista() {
        let familia = json!("sd15");
        assert!(matches!(
            en_familias(Some(&familia), None),
            Err(Corte::Excepcion("TypeError"))
        ));
        assert!(matches!(
            en_familias(Some(&familia), Some(&json!("sd15"))),
            Err(Corte::Derivar)
        ));
        assert_eq!(
            en_lista(Some(&familia), Some(&Value::Null)).ok(),
            Some(false)
        );
        assert_eq!(
            en_lista(Some(&familia), Some(&json!(["sd15"]))).ok(),
            Some(true)
        );
    }

    #[test]
    fn la_familia_de_memoria_por_familia_por_nombre_o_sin_medir() {
        let plantilla = |tipo: &str, motor: Value| mapa(json!({"tipo": tipo, "motor": motor}));
        let r = |id: &str, familia: Value| mapa(json!({"id": id, "familia": familia}));
        let clave = |p: &Map<String, Value>, r: &Recurso| {
            familia_memoria(&Receta {
                tipo: p.get("tipo"),
                motor: p.get("motor"),
                modelo: r,
                componentes: &[],
                parametros: &Map::new(),
            })
            .ok()
            .flatten()
            .map(|f| f.clave)
        };
        let imagen = plantilla("imagen", json!("comfyui"));
        assert_eq!(
            clave(&imagen, &r("a.safetensors", json!("flux3"))),
            Some("flux3-int8")
        );
        assert_eq!(
            clave(&imagen, &r("d/flux1-dev-fp8.safetensors", Value::Null)),
            Some("flux1-fp8")
        );
        assert_eq!(
            clave(&imagen, &r("x.safetensors", json!("sdxl"))),
            Some("sin-medir-imagen")
        );
        let video = plantilla("video", json!("comfyui"));
        assert_eq!(
            clave(&video, &r("minimax_h3_x", json!("h3"))),
            Some("h3-video")
        );
        // Sin motor, solo por el nombre; con otro motor o tipo, ninguna.
        assert_eq!(
            clave(&plantilla("imagen", Value::Null), &r("x", json!("flux3"))),
            None
        );
        assert_eq!(
            clave(
                &plantilla("imagen", json!("mflux")),
                &r("x", json!("flux3"))
            ),
            None
        );
        assert_eq!(
            clave(
                &plantilla("audio_voz", json!("comfyui")),
                &r("x", Value::Null)
            ),
            None
        );
    }

    #[test]
    fn la_clave_de_la_cache_de_detecciones_es_la_del_original() {
        let carpeta = std::env::temp_dir().join(format!("brida-clave-{}", std::process::id()));
        let _ = std::fs::create_dir_all(&carpeta);
        let archivo = carpeta.join("vae.safetensors");
        let _ = std::fs::write(&archivo, b"12345");
        let enlace = carpeta.join("enlace.safetensors");
        let _ = std::os::unix::fs::symlink(&archivo, &enlace);
        let real = std::fs::canonicalize(&archivo).map(|r| r.to_string_lossy().into_owned());
        let segundos = std::fs::metadata(&archivo)
            .and_then(|m| m.modified())
            .ok()
            .and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok())
            .map(|d| d.as_secs());
        let esperada = match (real, segundos) {
            (Ok(real), Some(s)) => Some(format!("{real}|5|{s}")),
            _ => None,
        };
        let por_enlace = clave_deteccion(&enlace.to_string_lossy()).ok().flatten();
        let falta = clave_deteccion(&carpeta.join("no").to_string_lossy()).ok();
        let _ = std::fs::remove_dir_all(&carpeta);
        assert!(esperada.is_some());
        assert_eq!(por_enlace, esperada);
        assert_eq!(falta, Some(None));
    }

    #[test]
    fn un_peso_fp8_ocupa_el_doble_en_mps_solo_en_comfyui() {
        let item = mapa(json!({"id": "d/Modelo_FP8_scaled.safetensors", "bytes": 10}));
        assert_eq!(bytes_en_mps(&item, Some(&json!("comfyui"))).ok(), Some(20));
        assert_eq!(bytes_en_mps(&item, None).ok(), Some(20));
        assert_eq!(bytes_en_mps(&item, Some(&json!("mflux"))).ok(), Some(10));
        let carpeta = mapa(json!({"id": "fp8/modelo.safetensors", "bytes": 10}));
        assert_eq!(bytes_en_mps(&carpeta, None).ok(), Some(10));
    }
}
