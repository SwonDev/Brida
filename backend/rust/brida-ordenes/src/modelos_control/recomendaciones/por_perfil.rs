//! `recomendaciones.recomendacion_por_perfil()` y las piezas de la comparación ciega que usa
//! (`medidas.validar_catalogo_ciega`, `leer_catalogo_ciega`, `comparar_ciega`, `medidas_ciega` y
//! `recomendaciones.payload_error_comparacion`): la recomendación por perfil de uso (texto, código
//! y visión) con su descripción en los tres idiomas de la interfaz. Se apoya en las medidas ya
//! registradas (representativas) y en el catálogo con revisión, cuantización y licencia; lo que no
//! está medido queda «sin-dato» hasta que se mida. No descarga ni carga modelos.
//!
//! Lo que solo el original reproduce (un error con el texto del sistema, un valor que no tiene la
//! forma esperada) devuelve el caso al original: [`ErrorHf::Original`].

use std::collections::{HashMap, HashSet};

use brida_nucleo::hf::ErrorHf;
use brida_nucleo::modelo_omision::{self, Uso};
use brida_nucleo::motores::catalogo::raiz_backend;
use brida_nucleo::primera_ejecucion::strip_py;
use brida_nucleo::{RutasBrida, json_py};
use serde_json::{Map, Value, json};

use super::super::medidas;

/// `MARGEN_CALIDAD_PP`: una candidata se descarta solo si su calidad cae más de este margen (en
/// puntos porcentuales) bajo la línea de los controles del perfil.
const MARGEN: f64 = 2.0;

/// `PERFILES_CIEGA`: el orden en que [`recomendacion`] recorre los perfiles.
const PERFILES: [&str; 3] = ["texto", "codigo", "vision"];

/// `_ESTADOS_MTP`: los estados de MTP que admite el catálogo.
const ESTADOS_MTP: [&str; 4] = ["activo", "declarado", "ausente", "omitido"];

/// `_LICENCIAS_VACIAS`: licencias que el catálogo no admite aunque su forma sea válida.
const LICENCIAS_VACIAS: [&str; 5] = ["NOASSERTION", "UNKNOWN", "NONE", "SIN-DATO", "N/A"];

/// El mayor entero que un `f64` representa sin perder nada: más allá, la aritmética de Python con
/// enteros y la del `f64` pueden no coincidir.
const ENTERO_EXACTO: u64 = 1 << 53;

/// `recomendaciones.recomendacion_por_perfil()`: la recomendación por perfil. `medidas` y
/// `catalogo` inyectados son los de las pruebas; `None` → [`medidas_ciega`] y [`leer`] con el
/// catálogo del paquete.
///
/// # Errors
///
/// [`ErrorHf::Original`] donde el original lanzaría un error sin texto reproducible, y
/// [`ErrorHf::Valor`] con el `ValueError` del catálogo inválido.
pub(crate) fn recomendacion(
    rutas: &RutasBrida,
    medidas: Option<Map<String, Value>>,
    catalogo: Option<Value>,
) -> Result<Map<String, Value>, ErrorHf> {
    let catalogo = match catalogo {
        Some(catalogo) => catalogo,
        None => leer(&ruta_catalogo(rutas))?,
    };
    let vision = modelo_omision::instalado(rutas, Uso::Vision);
    let comparacion = comparar_ciega(
        &medidas.unwrap_or(medidas_ciega(rutas)?),
        &catalogo,
        MARGEN,
        vision.as_deref(),
    )?;
    ensamblar(&catalogo, &comparacion)
}

/// El ensamblado de `recomendacion_por_perfil` sobre una comparación ya calculada: por cada perfil,
/// el estado, el motivo, el modelo y sus datos tal cual los publica el original.
///
/// # Errors
///
/// [`ErrorHf::Original`] para un catálogo o una comparación con formas que el original no lee.
#[expect(
    clippy::too_many_lines,
    reason = "el ensamblado de los tres perfiles con sus campos en el orden del original"
)]
fn ensamblar(catalogo: &Value, comparacion: &Value) -> Result<Map<String, Value>, ErrorHf> {
    let modelos = catalogo
        .get("modelos")
        .and_then(Value::as_array)
        .ok_or(ErrorHf::Original)?;
    // `por_id = {m["id"]: m for m in catalogo["modelos"]}`: el último id gana.
    let mut por_id: HashMap<String, &Value> = HashMap::new();
    for modelo in modelos {
        let identificador = modelo
            .get("id")
            .and_then(Value::as_str)
            .ok_or(ErrorHf::Original)?;
        por_id.insert(identificador.to_owned(), modelo);
    }
    let perfiles_comparacion = comparacion
        .get("perfiles")
        .and_then(Value::as_object)
        .ok_or(ErrorHf::Original)?;
    let vacio = Map::new();
    let modelo_vacio = Value::Object(Map::new());
    let mut perfiles = Map::new();
    for perfil in PERFILES {
        // `sel = comparacion["perfiles"].get(perfil) or {}`: un valor falso queda como `{}`.
        let sel = match perfiles_comparacion.get(perfil) {
            Some(Value::Object(sel)) => sel,
            Some(otro) if json_py::verdadero(Some(otro)) => return Err(ErrorHf::Original),
            _ => &vacio,
        };
        let elegido = sel.get("elegido");
        // `m = por_id.get(elegido) or {}`.
        let modelo = elegido
            .and_then(Value::as_str)
            .and_then(|id| por_id.get(id).copied())
            .unwrap_or(&modelo_vacio);
        // `sel.get("linea_base", True)`.
        let linea_base = match sel.get("linea_base") {
            None => true,
            Some(valor) => json_py::verdadero(Some(valor)),
        };
        let elegido_texto = elegido.and_then(Value::as_str);
        let (estado, motivo) = if elegido_texto.is_some_and(|texto| !texto.is_empty()) {
            if linea_base {
                let nombre = match modelo.get("nombre") {
                    Some(nombre) if json_py::verdadero(Some(nombre)) => {
                        json_py::str_py(Some(nombre)).ok_or(ErrorHf::Original)?
                    }
                    _ => elegido_texto.unwrap_or_default().to_owned(),
                };
                let licencia = match modelo.get("licencia") {
                    Some(licencia) if json_py::verdadero(Some(licencia)) => {
                        json_py::str_py(Some(licencia)).ok_or(ErrorHf::Original)?
                    }
                    _ => "licencia sin dato".to_owned(),
                };
                let calidad = json_py::str_py(sel.get("calidad_pp")).ok_or(ErrorHf::Original)?;
                let tok_s = json_py::str_py(sel.get("tok_s")).ok_or(ErrorHf::Original)?;
                (
                    "recomendado",
                    Value::String(format!(
                        "{nombre} ({licencia}) para el perfil {perfil}; \
                         calidad {calidad} pp y {tok_s} tok/s medidos en este Mac."
                    )),
                )
            } else {
                (
                    "sin-línea-base",
                    motivo_o(
                        sel.get("motivo"),
                        format!("Sin línea base para el perfil {perfil}."),
                    ),
                )
            }
        } else {
            (
                "sin-dato",
                motivo_o(
                    sel.get("motivo"),
                    format!("Aún no hay medidas para el perfil {perfil}."),
                ),
            )
        };
        let mut perfil_objeto = Map::new();
        perfil_objeto.insert("descripcion".to_owned(), descripcion(perfil));
        perfil_objeto.insert("estado".to_owned(), Value::String(estado.to_owned()));
        perfil_objeto.insert("motivo".to_owned(), motivo);
        perfil_objeto.insert("modelo".to_owned(), elegido.cloned().unwrap_or(Value::Null));
        perfil_objeto.insert(
            "nombre".to_owned(),
            modelo.get("nombre").cloned().unwrap_or(Value::Null),
        );
        perfil_objeto.insert(
            "licencia".to_owned(),
            modelo.get("licencia").cloned().unwrap_or(Value::Null),
        );
        perfil_objeto.insert("linea_base".to_owned(), Value::Bool(linea_base));
        for clave in ["tok_s", "calidad_pp", "pico_ram_gib", "mtp"] {
            perfil_objeto.insert(
                clave.to_owned(),
                sel.get(clave).cloned().unwrap_or(Value::Null),
            );
        }
        perfiles.insert(perfil.to_owned(), Value::Object(perfil_objeto));
    }
    let mut res = Map::new();
    res.insert("version".to_owned(), json!(1));
    res.insert("perfiles".to_owned(), Value::Object(perfiles));
    Ok(res)
}

/// `medidas.validar_catalogo_ciega(datos)`: el catálogo exige revisión (commit de 40),
/// cuantización, licencia y perfiles válidos por modelo, y al menos un control y un candidato. No
/// consulta la red ni descarga nada.
///
/// # Errors
///
/// [`ErrorHf::Valor`] con el texto del `ValueError` del original, y [`ErrorHf::Original`] para un
/// id que no es texto y pasa la expresión (claves de diccionario y de conjunto que no son texto:
/// solo el original los trata igual).
pub(crate) fn validar(datos: &Value) -> Result<(), ErrorHf> {
    const NO_VALIDO: &str = "catálogo de comparación ciega no válido";
    let Some(raiz) = datos.as_object() else {
        return Err(ErrorHf::Valor(NO_VALIDO.to_owned()));
    };
    // `datos.get("version") != 1`: el `1` entero, el `1.0` y el `True` de Python cuentan.
    let version = match raiz.get("version") {
        Some(Value::Number(n)) => n.as_f64() == Some(1.0),
        Some(Value::Bool(true)) => true,
        _ => false,
    };
    let Some(modelos) = raiz.get("modelos").and_then(Value::as_array) else {
        return Err(ErrorHf::Valor(NO_VALIDO.to_owned()));
    };
    if !version {
        return Err(ErrorHf::Valor(NO_VALIDO.to_owned()));
    }
    // `set(datos.get("perfiles") or PERFILES_CIEGA)`.
    let perfiles = conjunto_perfiles(raiz.get("perfiles"))?;
    let mut ids = HashSet::new();
    for modelo in modelos {
        validar_modelo(modelo, &perfiles, &mut ids)?;
    }
    // `{"control", "candidato"} <= {m.get("rol") for m in datos["modelos"]}`.
    let roles: HashSet<&str> = modelos
        .iter()
        .filter_map(|modelo| modelo.as_object()?.get("rol")?.as_str())
        .collect();
    if !roles.contains("control") || !roles.contains("candidato") {
        return Err(ErrorHf::Valor(
            "el catálogo de comparación ciega necesita al menos un control y un candidato"
                .to_owned(),
        ));
    }
    Ok(())
}

/// Las comprobaciones por modelo de `validar_catalogo_ciega`: id, duplicados, rol, revisión,
/// cuantización, licencia, perfiles y MTP. `ids` acumula los ids vistos para detectar duplicados.
///
/// # Errors
///
/// [`ErrorHf::Valor`] con el texto del `ValueError` del original, y [`ErrorHf::Original`] para un
/// id que no es texto y pasa la expresión (claves de diccionario y de conjunto que no son texto:
/// solo el original los trata igual).
fn validar_modelo(
    modelo: &Value,
    perfiles: &HashSet<String>,
    ids: &mut HashSet<String>,
) -> Result<(), ErrorHf> {
    const SIN_ID: &str = "identificador de modelo no válido en el catálogo de comparación ciega";
    let Some(modelo) = modelo.as_object() else {
        return Err(ErrorHf::Valor(SIN_ID.to_owned()));
    };
    // `not re.fullmatch(r"[a-z0-9][a-z0-9.-]{0,95}", str(m.get("id") or ""))`.
    let id = modelo.get("id");
    let Some(texto) = cadena(id) else {
        return Err(ErrorHf::Valor(SIN_ID.to_owned()));
    };
    if !coincide_id(&texto) {
        return Err(ErrorHf::Valor(SIN_ID.to_owned()));
    }
    if !id.is_some_and(Value::is_string) {
        return Err(ErrorHf::Original);
    }
    if !ids.insert(texto.clone()) {
        return Err(ErrorHf::Valor(format!(
            "identificador duplicado en el catálogo de comparación ciega: {texto}"
        )));
    }
    let identificador = &texto;
    // `m.get("rol") not in ("control", "candidato")`.
    let rol = modelo.get("rol").and_then(Value::as_str);
    if rol != Some("control") && rol != Some("candidato") {
        return Err(ErrorHf::Valor(format!("rol no válido en {identificador}")));
    }
    // `_RE_COMMIT_CIEGA.fullmatch(str(m.get("revision") or ""))`.
    let revision_ok =
        cadena(modelo.get("revision")).is_some_and(|revision| coincide_commit(&revision));
    if !revision_ok {
        return Err(ErrorHf::Valor(format!(
            "falta la revisión (commit de 40) fijada en {identificador}"
        )));
    }
    // `not isinstance(m.get("cuantizacion"), str) or not m["cuantizacion"].strip()`.
    let cuantizacion = modelo
        .get("cuantizacion")
        .and_then(Value::as_str)
        .is_some_and(|cuantizacion| !strip_py(cuantizacion).is_empty());
    if !cuantizacion {
        return Err(ErrorHf::Valor(format!(
            "falta la cuantización fijada en {identificador}"
        )));
    }
    // `_RE_LICENCIA_CIEGA.fullmatch(str(m.get("licencia") or "").strip())` y las licencias vacías.
    let licencia = cadena(modelo.get("licencia"))
        .map_or_else(String::new, |licencia| strip_py(&licencia).to_owned());
    if !coincide_licencia(&licencia) || LICENCIAS_VACIAS.contains(&licencia.to_uppercase().as_str())
    {
        return Err(ErrorHf::Valor(format!(
            "licencia no válida en {identificador}"
        )));
    }
    // `not isinstance(m.get("perfiles"), list) or not m["perfiles"] or not set(m["perfiles"]) <= perfiles`.
    let Some(lista) = modelo.get("perfiles").and_then(Value::as_array) else {
        return Err(ErrorHf::Valor(format!(
            "perfiles no válidos en {identificador}"
        )));
    };
    if lista.is_empty() {
        return Err(ErrorHf::Valor(format!(
            "perfiles no válidos en {identificador}"
        )));
    }
    for perfil in lista {
        match perfil {
            Value::String(perfil) => {
                if !perfiles.contains(perfil) {
                    return Err(ErrorHf::Valor(format!(
                        "perfiles no válidos en {identificador}"
                    )));
                }
            }
            // Un número o un booleano nunca está en un conjunto de texto; una lista o un objeto
            // dentro lanza `TypeError` al hacer `set`.
            Value::Number(_) | Value::Bool(_) => {
                return Err(ErrorHf::Valor(format!(
                    "perfiles no válidos en {identificador}"
                )));
            }
            _ => return Err(ErrorHf::Original),
        }
    }
    // `not isinstance(mtp, dict) or mtp.get("estado") not in _ESTADOS_MTP or not isinstance(mtp.get("medido"), bool)`.
    let mtp = modelo.get("mtp").and_then(Value::as_object);
    let mtp_ok = mtp.is_some_and(|mtp| {
        mtp.get("estado")
            .and_then(Value::as_str)
            .is_some_and(|estado| ESTADOS_MTP.contains(&estado))
            && mtp.get("medido").is_some_and(Value::is_boolean)
    });
    if !mtp_ok {
        return Err(ErrorHf::Valor(format!(
            "estado MTP no válido en {identificador}"
        )));
    }
    Ok(())
}

/// `medidas.leer_catalogo_ciega(ruta)`: el catálogo leído y validado. Un archivo que no existe o
/// no es UTF-8, o un JSON que el original tampoco lee, devuelve el caso al original: el texto de
/// esos errores lleva el sistema o la versión del intérprete.
///
/// # Errors
///
/// [`ErrorHf::Original`] si el archivo no se puede leer o el JSON no es el mismo que lee el
/// original, y [`ErrorHf::Valor`] con el `ValueError` del catálogo inválido.
pub(crate) fn leer(ruta: &str) -> Result<Value, ErrorHf> {
    let Ok(bytes) = std::fs::read(ruta) else {
        return Err(ErrorHf::Original);
    };
    let Ok(texto) = String::from_utf8(bytes) else {
        return Err(ErrorHf::Original);
    };
    let datos = json_py::cargar(&texto)
        .map_err(ErrorHf::from)?
        .ok_or(ErrorHf::Original)?;
    validar(&datos)?;
    Ok(datos)
}

/// `medidas.comparar_ciega()`: la selección por perfil de la comparación ciega. `medidas` es
/// `{id: {"calidad_pp", "calidad_vision_pp", "tok_s", "pico_ram_gib"}}`; por cada perfil, la línea
/// base es la mejor calidad de los CONTROLES que lo cubren y tienen calidad medida; el perfil visión
/// se compara con `calidad_vision_pp` y el resto con `calidad_pp`. Una candidata se descarta solo
/// si hay evidencia de que su calidad cae más de `margen` puntos porcentuales bajo esa línea (sin
/// calidad medida no se descarta: queda «sin dato»). Entre las aceptables gana la de más calidad y,
/// a igual calidad, más tok/s y menos pico de RAM. Un perfil sin línea base medida no elige
/// candidato: conserva el predeterminado del producto, que solo tiene el de visión (`vision`).
///
/// # Errors
///
/// [`ErrorHf::Original`] donde el original lanzaría (un catálogo o unas medidas con formas que la
/// comparación no puede leer).
pub(crate) fn comparar_ciega(
    medidas: &Map<String, Value>,
    catalogo: &Value,
    margen: f64,
    vision: Option<&str>,
) -> Result<Value, ErrorHf> {
    let (grupos, por_id) = grupos_y_por_id(catalogo)?;
    let mut resultado = Map::new();
    for (perfil, controles, candidatos) in &grupos {
        let pred = vision.filter(|_| perfil == "vision");
        let sel = seleccion(
            perfil, controles, candidatos, medidas, &por_id, margen, pred,
        )?;
        resultado.insert(perfil.clone(), Value::Object(sel));
    }
    let mut res = Map::new();
    res.insert("version".to_owned(), json!(1));
    res.insert("margen_pp".to_owned(), json!(margen));
    res.insert("perfiles".to_owned(), Value::Object(resultado));
    Ok(Value::Object(res))
}

/// El `(grupos, por_id)` que devuelve [`grupos_y_por_id`].
type GruposYPorId<'a> = (
    Vec<(String, Vec<String>, Vec<String>)>,
    HashMap<String, &'a Value>,
);

/// `grupos: {perfil: {"control": [], "candidato": []}}` y `por_id` de `comparar_ciega`, en el
/// orden del catálogo.
///
/// # Errors
///
/// [`ErrorHf::Original`] para un catálogo con formas que la comparación no puede leer.
fn grupos_y_por_id(catalogo: &Value) -> Result<GruposYPorId<'_>, ErrorHf> {
    let modelos = catalogo
        .get("modelos")
        .and_then(Value::as_array)
        .ok_or(ErrorHf::Original)?;
    let mut grupos: Vec<(String, Vec<String>, Vec<String>)> = Vec::new();
    let mut por_id: HashMap<String, &Value> = HashMap::new();
    for elemento in modelos {
        let Some(modelo) = elemento.as_object() else {
            return Err(ErrorHf::Original);
        };
        let identificador = modelo
            .get("id")
            .and_then(Value::as_str)
            .ok_or(ErrorHf::Original)?;
        let rol = match modelo.get("rol").and_then(Value::as_str) {
            Some("control") => 0,
            Some("candidato") => 1,
            _ => return Err(ErrorHf::Original),
        };
        let perfiles = modelo
            .get("perfiles")
            .and_then(Value::as_array)
            .ok_or(ErrorHf::Original)?;
        por_id.insert(identificador.to_owned(), elemento);
        for perfil in perfiles {
            let perfil = perfil.as_str().ok_or(ErrorHf::Original)?;
            let posicion =
                if let Some(posicion) = grupos.iter().position(|(nombre, _, _)| nombre == perfil) {
                    posicion
                } else {
                    grupos.push((perfil.to_owned(), Vec::new(), Vec::new()));
                    grupos.len() - 1
                };
            match rol {
                0 => grupos[posicion].1.push(identificador.to_owned()),
                _ => grupos[posicion].2.push(identificador.to_owned()),
            }
        }
    }
    Ok((grupos, por_id))
}

/// `base = max((c[campo] for c in controles), default=None)`, con el valor crudo para el texto.
///
/// # Errors
///
/// [`ErrorHf::Original`] para una calidad que no es un número.
fn linea_base(
    campo: &str,
    controles: &[String],
    medidas: &Map<String, Value>,
) -> Result<Option<(Value, f64)>, ErrorHf> {
    let mut base: Option<(Value, f64)> = None;
    for identificador in controles {
        let Some(Value::Object(medida)) = medidas.get(identificador) else {
            continue;
        };
        let Some(valor) = medida.get(campo).filter(|valor| !valor.is_null()) else {
            continue;
        };
        let numero = numero(valor)?;
        let reemplaza = match &base {
            None => true,
            Some((_, previo)) => numero > *previo,
        };
        if reemplaza {
            base = Some((valor.clone(), numero));
        }
    }
    Ok(base)
}

/// El `(aceptables, descartes, sin_dato)` que devuelve [`clasificar`].
type Clasificacion = (Vec<Aceptable>, Vec<Value>, Vec<String>);

/// Clasifica las candidatas en descartadas (cuya calidad cae más de `margen` bajo la línea), sin
/// datos (sin medida para el perfil) y aceptables.
///
/// # Errors
///
/// [`ErrorHf::Original`] para una calidad o un tok/s que no son números.
fn clasificar(
    campo: &str,
    candidatos: &[String],
    medidas: &Map<String, Value>,
    base: Option<&(Value, f64)>,
    margen: f64,
) -> Result<Clasificacion, ErrorHf> {
    let mut aceptables: Vec<Aceptable> = Vec::new();
    let mut descartes = Vec::new();
    let mut sin_dato = Vec::new();
    for identificador in candidatos {
        let Some(Value::Object(medida)) = medidas.get(identificador) else {
            sin_dato.push(identificador.clone());
            continue;
        };
        let Some(valor) = medida.get(campo).filter(|valor| !valor.is_null()) else {
            sin_dato.push(identificador.clone());
            continue;
        };
        let numero = numero(valor)?;
        if let Some((linea, previo)) = base
            && numero < *previo - margen
        {
            descartes.push(json!({
                "id": identificador,
                "motivo": format!(
                    "calidad {} pp cae más de {} pp bajo el control {} pp",
                    json_py::str_py(Some(valor)).ok_or(ErrorHf::Original)?,
                    repr_flotante(margen),
                    json_py::str_py(Some(linea)).ok_or(ErrorHf::Original)?,
                ),
            }));
            continue;
        }
        aceptables.push(Aceptable {
            identificador: identificador.clone(),
            valor: valor.clone(),
            numero,
            tok_s: medida.get("tok_s").cloned().unwrap_or(Value::Null),
            pico: medida.get("pico_ram_gib").cloned().unwrap_or(Value::Null),
        });
    }
    Ok((aceptables, descartes, sin_dato))
}

/// La selección de un perfil: línea base, descartes, sin datos y ganador — o el predeterminado
/// del producto cuando no hay línea base medida.
///
/// # Errors
///
/// [`ErrorHf::Original`] para medidas con formas que la comparación no puede leer.
fn seleccion(
    perfil: &str,
    controles: &[String],
    candidatos: &[String],
    medidas: &Map<String, Value>,
    por_id: &HashMap<String, &Value>,
    margen: f64,
    pred: Option<&str>,
) -> Result<Map<String, Value>, ErrorHf> {
    // La visión se compara con su propia calidad (ítems de imagen); el resto, con la de texto.
    let campo = if perfil == "vision" {
        "calidad_vision_pp"
    } else {
        "calidad_pp"
    };
    let base = linea_base(campo, controles, medidas)?;
    let (aceptables, descartes, sin_dato) =
        clasificar(campo, candidatos, medidas, base.as_ref(), margen)?;
    if let Some((linea, _)) = &base {
        if aceptables.is_empty() {
            let mut sel = Map::new();
            sel.insert("elegido".to_owned(), Value::Null);
            sel.insert("linea_control_pp".to_owned(), linea.clone());
            sel.insert("linea_base".to_owned(), Value::Bool(true));
            sel.insert("descartes".to_owned(), Value::Array(descartes));
            sel.insert("sin_dato".to_owned(), Value::Array(ids(sin_dato)));
            sel.insert(
                "motivo".to_owned(),
                Value::String("ningún candidato medido y aceptable en este perfil".to_owned()),
            );
            return Ok(sel);
        }
        // `aceptables.sort(key=lambda im: (-(calidad), -(tok_s), pico))`: orden estable, como
        // `sorted`, y la clave con `-1.0` para lo ausente y `inf` para el pico ausente.
        let mut orden: Vec<((f64, f64, f64), usize)> = Vec::new();
        for (indice, aceptable) in aceptables.iter().enumerate() {
            orden.push((clave_orden(aceptable)?, indice));
        }
        orden.sort_by(|a, b| {
            let (ka, _) = a;
            let (kb, _) = b;
            ka.0.partial_cmp(&kb.0)
                .unwrap_or(std::cmp::Ordering::Equal)
                .then(ka.1.partial_cmp(&kb.1).unwrap_or(std::cmp::Ordering::Equal))
                .then(ka.2.partial_cmp(&kb.2).unwrap_or(std::cmp::Ordering::Equal))
        });
        let gana = &aceptables[orden[0].1];
        let mut sel = Map::new();
        sel.insert(
            "elegido".to_owned(),
            Value::String(gana.identificador.clone()),
        );
        sel.insert("calidad_pp".to_owned(), gana.valor.clone());
        sel.insert("tok_s".to_owned(), gana.tok_s.clone());
        sel.insert("pico_ram_gib".to_owned(), gana.pico.clone());
        sel.insert("linea_control_pp".to_owned(), linea.clone());
        sel.insert("linea_base".to_owned(), Value::Bool(true));
        sel.insert(
            "mtp".to_owned(),
            mtp_probado(por_id.get(&gana.identificador).and_then(|m| m.get("mtp"))),
        );
        sel.insert("descartes".to_owned(), Value::Array(descartes));
        sel.insert("sin_dato".to_owned(), Value::Array(ids(sin_dato)));
        return Ok(sel);
    }
    // Sin línea base medida el perfil no elige candidato: conserva el predeterminado vigente
    // del producto (si lo tiene) y queda marcado «sin línea base».
    let conserva = pred.map_or_else(
        || "; este perfil no tiene predeterminado".to_owned(),
        |pred| format!("; conserva el predeterminado {pred}"),
    );
    let mut sel = Map::new();
    sel.insert(
        "elegido".to_owned(),
        pred.map_or(Value::Null, |pred| Value::String(pred.to_owned())),
    );
    sel.insert("calidad_pp".to_owned(), Value::Null);
    sel.insert("tok_s".to_owned(), Value::Null);
    sel.insert("pico_ram_gib".to_owned(), Value::Null);
    sel.insert("linea_control_pp".to_owned(), Value::Null);
    sel.insert("linea_base".to_owned(), Value::Bool(false));
    sel.insert("mtp".to_owned(), Value::Null);
    sel.insert("descartes".to_owned(), Value::Array(descartes));
    sel.insert("sin_dato".to_owned(), Value::Array(ids(sin_dato)));
    sel.insert(
        "motivo".to_owned(),
        Value::String(format!(
            "sin línea base: el perfil no tiene ningún control con calidad medida{conserva}"
        )),
    );
    Ok(sel)
}

/// `medidas.medidas_ciega()`: `{id: medidas}` para los modelos del catálogo, desde las medidas ya
/// registradas (representativas). Lo que no está medido queda con calidad `null`; no inicia
/// consultas ni carga modelos.
///
/// # Errors
///
/// [`ErrorHf::Original`] donde el original lanzaría o leería distinto (el catálogo o el archivo de
/// medidas con formas que la comparación no puede leer).
pub(crate) fn medidas_ciega(rutas: &RutasBrida) -> Result<Map<String, Value>, ErrorHf> {
    let catalogo = leer(&ruta_catalogo(rutas))?;
    let grupos =
        medidas::representativas(&rutas.estado("medidas.jsonl"), medidas::Modo::Comparacion)
            .map_err(|_| ErrorHf::Original)?;
    let modelos = catalogo
        .get("modelos")
        .and_then(Value::as_array)
        .ok_or(ErrorHf::Original)?;
    let mut res = Map::new();
    for modelo in modelos {
        let identificador = modelo
            .get("id")
            .and_then(Value::as_str)
            .ok_or(ErrorHf::Original)?;
        let mut mejor: Option<Map<String, Value>> = None;
        if let Some(Value::Object(por_motor)) = grupos.get(identificador) {
            for (motor, tipos) in por_motor {
                let Value::Object(tipos) = tipos else {
                    return Err(ErrorHf::Original);
                };
                // `ciega = tipos.get("ciega") or {}` y `bench = tipos.get("benchmark") or {}`.
                let ciega = o_vacio(tipos.get("ciega"))?;
                let banco = o_vacio(tipos.get("benchmark"))?;
                let calidad = ciega.and_then(|ciega| ciega.get("calidad_pp"));
                let pico = ciega.and_then(|ciega| ciega.get("pico_ram_gib"));
                let medido = |valor: Option<&Value>| valor.is_some_and(|valor| !valor.is_null());
                if !medido(calidad) && !medido(pico) && banco.is_none_or(Map::is_empty) {
                    continue;
                }
                // `ciega.get("tok_s_mediana") or bench.get("tok_s_mediana")`.
                let tok_s = ciega
                    .and_then(|ciega| ciega.get("tok_s_mediana"))
                    .filter(|tok| json_py::verdadero(Some(tok)))
                    .or_else(|| banco.and_then(|banco| banco.get("tok_s_mediana")));
                let mut candidato = Map::new();
                candidato.insert(
                    "calidad_pp".to_owned(),
                    calidad.cloned().unwrap_or(Value::Null),
                );
                candidato.insert(
                    "calidad_vision_pp".to_owned(),
                    ciega
                        .and_then(|ciega| ciega.get("calidad_vision_pp"))
                        .cloned()
                        .unwrap_or(Value::Null),
                );
                candidato.insert("tok_s".to_owned(), tok_s.cloned().unwrap_or(Value::Null));
                candidato.insert(
                    "pico_ram_gib".to_owned(),
                    pico.cloned().unwrap_or(Value::Null),
                );
                candidato.insert("motor".to_owned(), Value::String(motor.clone()));
                // `(cand["tok_s"] or 0) > (mejor["tok_s"] or 0)`.
                let nuevo = numero_o_cero(tok_s)?;
                let reemplaza = match &mejor {
                    None => true,
                    Some(mejor) => nuevo > numero_o_cero(mejor.get("tok_s"))?,
                };
                if reemplaza {
                    mejor = Some(candidato);
                }
            }
        }
        res.insert(
            identificador.to_owned(),
            mejor.map_or_else(
                || json!({"calidad_pp": null, "tok_s": null, "pico_ram_gib": null, "motor": null}),
                Value::Object,
            ),
        );
    }
    Ok(res)
}

/// `recomendaciones.payload_error_comparacion()`: lo que `calcular()` guarda cuando la parte ciega
/// falla. El mensaje se recorta a 120 CARACTERES (no bytes), como `str(e)[:120]`.
#[must_use]
pub(crate) fn payload_error(texto: &str) -> Value {
    let recortado: String = texto.chars().take(120).collect();
    json!({"version": 1, "perfiles": {},
           "error": format!("La comparación ciega no está disponible: {recortado}")})
}

/// `_mtp_probado()`: MTP solo se da por «probado» si está medido; si no, queda declarado sin
/// ganancia medida.
fn mtp_probado(mtp: Option<&Value>) -> Value {
    let mtp = mtp.and_then(Value::as_object);
    let medido = json_py::verdadero(mtp.and_then(|mtp| mtp.get("medido")));
    json!({"estado": mtp.and_then(|mtp| mtp.get("estado")).cloned().unwrap_or(Value::Null),
           "medido": medido, "probado": medido})
}

/// `DESCRIPCIONES_PERFIL`: las descripciones del perfil de uso en los tres idiomas de la interfaz.
fn descripcion(perfil: &str) -> Value {
    match perfil {
        "texto" => json!({"es": "Charla y preguntas generales de texto.",
                          "en": "General text chat and questions.",
                          "zh": "日常文本聊天与问答。"}),
        "codigo" => json!({"es": "Programación, depuración y razonamiento de código.",
                           "en": "Coding, debugging and code reasoning.",
                           "zh": "编程、调试与代码推理。"}),
        "vision" => json!({"es": "Comprensión de imágenes: describirlas y responder sobre ellas.",
                           "en": "Image understanding: describing images and answering about them.",
                           "zh": "图像理解：描述图像并据此回答问题。"}),
        _ => json!({}),
    }
}

/// `sel.get("motivo") or defecto`: el motivo del original tal cual si es verdadero; si no, el
/// defecto (en la comparación los motivos son siempre texto).
fn motivo_o(motivo: Option<&Value>, defecto: String) -> Value {
    match motivo {
        Some(motivo) if json_py::verdadero(Some(motivo)) => motivo.clone(),
        _ => Value::String(defecto),
    }
}

/// Los ids de `sin_dato` como lista JSON.
fn ids(nombres: Vec<String>) -> Vec<Value> {
    nombres.into_iter().map(Value::String).collect()
}

/// `valor or {}`: el objeto si es verdadero; `None` si es falso. Un verdadero que no es un objeto
/// lanza el original (la comparación solo recibe objetos construidos por
/// la selección de representativas de `medidas`).
fn o_vacio(valor: Option<&Value>) -> Result<Option<&Map<String, Value>>, ErrorHf> {
    match valor {
        Some(valor) if json_py::verdadero(Some(valor)) => {
            valor.as_object().ok_or(ErrorHf::Original).map(Some)
        }
        _ => Ok(None),
    }
}

/// `valor or 0` como `f64`: el número si es verdadero; `0.0` si es falso. Un verdadero que no es
/// número lanza el original al compararlo.
fn numero_o_cero(valor: Option<&Value>) -> Result<f64, ErrorHf> {
    match valor {
        Some(valor) if json_py::verdadero(Some(valor)) => numero(valor),
        _ => Ok(0.0),
    }
}

/// Un `int`, `float` o `bool` de Python como `f64`; [`ErrorHf::Original`] si no lo es (la
/// comparación lo usa en cuentas y textos donde Python lanzaría) o si es un entero que el `f64` no
/// representa exacto.
fn numero(valor: &Value) -> Result<f64, ErrorHf> {
    match valor {
        Value::Bool(booleno) => Ok(f64::from(u8::from(*booleno))),
        Value::Number(n) => {
            let entero = n.as_i64().map(i64::unsigned_abs).or_else(|| n.as_u64());
            if entero.is_some_and(|entero| entero > ENTERO_EXACTO) {
                return Err(ErrorHf::Original);
            }
            n.as_f64().ok_or(ErrorHf::Original)
        }
        _ => Err(ErrorHf::Original),
    }
}

/// Una candidata aceptable, con los campos que la comparación usa.
struct Aceptable {
    /// El id de la candidata.
    identificador: String,
    /// `med.get(campo)`: la calidad del perfil (nunca `null`).
    valor: Value,
    /// La calidad como número, para comparar y ordenar.
    numero: f64,
    /// `med.get("tok_s")`.
    tok_s: Value,
    /// `med.get("pico_ram_gib")`.
    pico: Value,
}

/// La clave de orden de Python: `(-(calidad), -(tok_s), pico)`, con `-1.0` para una calidad o un
/// tok/s ausentes y `inf` para un pico ausente.
fn clave_orden(aceptable: &Aceptable) -> Result<(f64, f64, f64), ErrorHf> {
    let calidad = -aceptable.numero;
    let tok_s = match &aceptable.tok_s {
        Value::Null => 1.0,
        otro => -numero(otro)?,
    };
    let pico = match &aceptable.pico {
        Value::Null => f64::INFINITY,
        otro => numero(otro)?,
    };
    Ok((calidad, tok_s, pico))
}

/// `str(flote)` de Python: el flotante más corto que lo reproduce, con `.0` si es entero
/// (`2.0` → `"2.0"`). Solo se usa con el margen, que en la práctica es un flotante JSON pequeño.
fn repr_flotante(valor: f64) -> String {
    if valor.is_finite() && valor.fract() == 0.0 {
        format!("{valor:.1}")
    } else {
        format!("{valor}")
    }
}

/// `str(valor or "")` de Python para los campos que se comparan con expresiones regulares: el
/// texto exacto, o `None` si el valor es una lista u objeto (cuyo `str` empieza por `[` o `{`, que
/// ninguna de las expresiones admite).
fn cadena(valor: Option<&Value>) -> Option<String> {
    match valor {
        None => Some(String::new()),
        Some(valor) => {
            if !json_py::verdadero(Some(valor)) {
                return Some(String::new());
            }
            match valor {
                Value::String(texto) => Some(texto.clone()),
                Value::Bool(booleno) => Some(if *booleno {
                    "True".to_owned()
                } else {
                    "False".to_owned()
                }),
                Value::Number(_) => json_py::str_py(Some(valor)),
                // Listas y objetos: su `str` nunca pasa las expresiones.
                _ => None,
            }
        }
    }
}

/// `re.fullmatch(r"[a-z0-9][a-z0-9.-]{0,95}", texto)`: de 1 a 96 caracteres, el primero
/// `[a-z0-9]` y el resto `[a-z0-9.-]`.
fn coincide_id(texto: &str) -> bool {
    let mut caracteres = texto.chars();
    let Some(primero) = caracteres.next() else {
        return false;
    };
    if !(primero.is_ascii_lowercase() || primero.is_ascii_digit()) {
        return false;
    }
    let resto: Vec<char> = caracteres.collect();
    resto.len() <= 95
        && resto
            .iter()
            .all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || *c == '.' || *c == '-')
}

/// `_RE_COMMIT_CIEGA.fullmatch(texto)`: 40 caracteres `[0-9a-f]` (minúsculas).
fn coincide_commit(texto: &str) -> bool {
    texto.len() == 40
        && texto
            .bytes()
            .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
}

/// `re.fullmatch(r"^[A-Za-z0-9][A-Za-z0-9.+-]{1,63}$", licencia)`: de 2 a 64 caracteres, el
/// primero `[A-Za-z0-9]` y el resto (entre 1 y 63) `[A-Za-z0-9.+-]`.
fn coincide_licencia(texto: &str) -> bool {
    let mut caracteres = texto.chars();
    let Some(primero) = caracteres.next() else {
        return false;
    };
    if !primero.is_ascii_alphanumeric() {
        return false;
    }
    let resto: Vec<char> = caracteres.collect();
    !resto.is_empty()
        && resto.len() <= 63
        && resto
            .iter()
            .all(|c| c.is_ascii_alphanumeric() || *c == '.' || *c == '+' || *c == '-')
}

/// `set(datos.get("perfiles") or PERFILES_CIEGA)`: los perfiles admitidos. Una cadena se recorre
/// carácter a carácter, un objeto por sus claves y una lista por sus elementos, como `set` de
/// Python; los números y booleanos de una lista nunca están en un conjunto de texto, así que no
/// hacen falta, y una lista u objeto dentro lanza [`ErrorHf::Original`] (`TypeError`).
fn conjunto_perfiles(valor: Option<&Value>) -> Result<HashSet<String>, ErrorHf> {
    let por_defecto: HashSet<String> = PERFILES.iter().map(|p| (*p).to_owned()).collect();
    let Some(valor) = valor.filter(|v| json_py::verdadero(Some(*v))) else {
        return Ok(por_defecto);
    };
    let mut conjunto = HashSet::new();
    match valor {
        Value::Array(lista) => {
            for elemento in lista {
                match elemento {
                    Value::String(elemento) => {
                        conjunto.insert(elemento.clone());
                    }
                    Value::Number(_) | Value::Bool(_) => {}
                    _ => return Err(ErrorHf::Original),
                }
            }
        }
        Value::String(texto) => {
            for caracter in texto.chars() {
                conjunto.insert(caracter.to_string());
            }
        }
        Value::Object(mapa) => {
            for clave in mapa.keys() {
                conjunto.insert(clave.clone());
            }
        }
        _ => return Err(ErrorHf::Original),
    }
    Ok(conjunto)
}

/// `CATALOGO_CIEGA`: el catálogo del paquete, bajo la raíz del backend de `rutas`.
fn ruta_catalogo(rutas: &RutasBrida) -> String {
    let raiz = raiz_backend(rutas);
    let base = raiz.strip_suffix('/').unwrap_or(raiz.as_str());
    format!("{base}/gestor_modelos/fixtures_comparacion/catalogo.json")
}

#[cfg(test)]
mod pruebas {
    use super::*;
    use brida_nucleo::estado::Fallo;
    use serde_json::json;

    /// El modelo instalado que mira imágenes por omisión.
    const VISION: Option<&str> = Some("inventado-vl");

    fn catalogo_valido() -> Value {
        json!({
            "version": 1,
            "descripcion": "Catálogo de prueba",
            "modelos": [
                {
                    "id": "control-a",
                    "rol": "control",
                    "nombre": "Control A",
                    "revision": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
                    "cuantizacion": "q8_0",
                    "licencia": "Apache-2.0",
                    "perfiles": ["texto", "codigo", "vision"],
                    "mtp": {"estado": "activo", "medido": true}
                },
                {
                    "id": "candidato-b",
                    "rol": "candidato",
                    "nombre": "Candidato B",
                    "revision": "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
                    "cuantizacion": "q4_k",
                    "licencia": "MIT",
                    "perfiles": ["texto", "codigo", "vision"],
                    "mtp": {"estado": "ausente", "medido": false}
                },
                {
                    "id": "candidato-c",
                    "rol": "candidato",
                    "nombre": "Candidato C",
                    "revision": "cccccccccccccccccccccccccccccccccccccccc",
                    "cuantizacion": "q4_k",
                    "licencia": "MIT",
                    "perfiles": ["texto", "codigo", "vision"],
                    "mtp": {"estado": "omitido", "medido": false}
                }
            ]
        })
    }

    fn raiz_parcheada(campo: &str, valor: Value) -> Value {
        let mut catalogo = catalogo_valido();
        if let Some(raiz) = catalogo.as_object_mut() {
            raiz.insert(campo.to_owned(), valor);
        }
        catalogo
    }

    fn modelo_parcheado(indice: usize, campo: &str, valor: Value) -> Value {
        let mut catalogo = catalogo_valido();
        let Some(modelos) = catalogo.get_mut("modelos").and_then(Value::as_array_mut) else {
            return catalogo;
        };
        if let Some(modelo) = modelos.get_mut(indice).and_then(Value::as_object_mut) {
            modelo.insert(campo.to_owned(), valor);
        }
        catalogo
    }

    fn medidas_con(modelos: &Value) -> Map<String, Value> {
        modelos.as_object().cloned().unwrap_or_default()
    }

    fn medidas_gana() -> Map<String, Value> {
        medidas_con(&json!({
            "control-a": {"motor": "llama.cpp", "tok_s": 100.0, "calidad_pp": 80.0},
            "candidato-b": {"motor": "llama.cpp", "tok_s": 90.0, "calidad_pp": 87.0}
        }))
    }

    fn sel(comparacion: &Value, nombre: &str) -> Value {
        comparacion
            .get("perfiles")
            .and_then(Value::as_object)
            .and_then(|perfiles| perfiles.get(nombre))
            .cloned()
            .unwrap_or(Value::Null)
    }

    #[test]
    fn payload_error_trunca_por_caracteres_y_no_por_bytes() {
        let largo = payload_error(&"é".repeat(200));
        assert_eq!(
            largo,
            json!({"version": 1, "perfiles": {},
                   "error": format!("La comparación ciega no está disponible: {}", "é".repeat(120))}),
            "el texto se trunca a 120 caracteres, no a 120 bytes"
        );
        let acentos = payload_error(&"aéí".repeat(100));
        assert_eq!(
            acentos,
            json!({"version": 1, "perfiles": {},
                   "error": format!("La comparación ciega no está disponible: {}", "aéí".repeat(40))}),
            "120 caracteres de «aéí» son 40 repeticiones completas (240 bytes de texto)"
        );
        let corto = payload_error("catálogo roto");
        assert_eq!(
            corto,
            json!({"version": 1, "perfiles": {},
                   "error": "La comparación ciega no está disponible: catálogo roto"}),
            "un texto corto se conserva entero"
        );
    }

    #[test]
    fn validar_acepta_un_catalogo_valido() {
        assert!(
            validar(&catalogo_valido()).is_ok(),
            "el catálogo de prueba debe pasar la validación"
        );
        let con_espacios = modelo_parcheado(0, "licencia", json!(" MIT "));
        assert!(
            validar(&con_espacios).is_ok(),
            "la licencia se compara tras quitarle los espacios"
        );
        let con_control = modelo_parcheado(0, "licencia", json!("\u{1c}MIT\u{1f}"));
        assert!(
            validar(&con_control).is_ok(),
            "la licencia se recorta como str.strip() de Python"
        );
        let cuantizacion_control = modelo_parcheado(0, "cuantizacion", json!("\u{1c}q4_k\u{1f}"));
        assert!(
            validar(&cuantizacion_control).is_ok(),
            "la cuantización se recorta como str.strip() de Python"
        );
    }

    /// Cada caso debe rechazar con `Err(Valor)` reproduciendo el texto del `ValueError` original.
    fn validar_rechaza_iguales(casos: &[(Value, &str)]) {
        for (datos, esperado) in casos {
            match validar(datos) {
                Err(ErrorHf::Valor(texto)) => {
                    assert_eq!(
                        texto, *esperado,
                        "el ValueError debe reproducirse con su texto"
                    );
                }
                otro => panic!("se esperaba Err(Valor) con «{esperado}», se obtuvo {otro:?}"),
            }
        }
    }

    #[test]
    fn validar_rechaza_raiz_id_y_duplicados_con_el_texto_del_original() {
        let mut duplicado = catalogo_valido();
        if let Some(modelos) = duplicado.get_mut("modelos").and_then(Value::as_array_mut)
            && let Some(segundo) = modelos.get_mut(1).and_then(Value::as_object_mut)
        {
            segundo.insert("id".to_owned(), json!("control-a"));
        }
        let mut solo_control = catalogo_valido();
        if let Some(modelos) = solo_control
            .get_mut("modelos")
            .and_then(Value::as_array_mut)
        {
            modelos.truncate(1);
        }
        let casos = [
            (json!([]), "catálogo de comparación ciega no válido"),
            (json!("texto"), "catálogo de comparación ciega no válido"),
            (
                raiz_parcheada("version", json!(2)),
                "catálogo de comparación ciega no válido",
            ),
            (
                raiz_parcheada("version", json!(1.5)),
                "catálogo de comparación ciega no válido",
            ),
            (
                raiz_parcheada("version", json!("1")),
                "catálogo de comparación ciega no válido",
            ),
            (
                json!({"version": 1}),
                "catálogo de comparación ciega no válido",
            ),
            (
                raiz_parcheada("modelos", json!({})),
                "catálogo de comparación ciega no válido",
            ),
            (
                raiz_parcheada("modelos", json!([[]])),
                "identificador de modelo no válido en el catálogo de comparación ciega",
            ),
            (
                modelo_parcheado(0, "id", json!("-x")),
                "identificador de modelo no válido en el catálogo de comparación ciega",
            ),
            (
                modelo_parcheado(0, "id", json!("")),
                "identificador de modelo no válido en el catálogo de comparación ciega",
            ),
            (
                modelo_parcheado(0, "id", json!("x".repeat(97))),
                "identificador de modelo no válido en el catálogo de comparación ciega",
            ),
            (
                duplicado,
                "identificador duplicado en el catálogo de comparación ciega: control-a",
            ),
            (
                solo_control,
                "el catálogo de comparación ciega necesita al menos un control y un candidato",
            ),
        ];
        validar_rechaza_iguales(&casos);
    }

    #[test]
    fn validar_rechaza_campos_del_modelo_con_el_texto_del_original() {
        let casos = [
            (
                modelo_parcheado(0, "rol", json!("otro")),
                "rol no válido en control-a",
            ),
            (
                modelo_parcheado(0, "revision", json!("abc")),
                "falta la revisión (commit de 40) fijada en control-a",
            ),
            (
                modelo_parcheado(0, "revision", Value::Null),
                "falta la revisión (commit de 40) fijada en control-a",
            ),
            (
                modelo_parcheado(0, "cuantizacion", json!("")),
                "falta la cuantización fijada en control-a",
            ),
            (
                modelo_parcheado(0, "cuantizacion", json!("\u{1c}  \u{1f}")),
                "falta la cuantización fijada en control-a",
            ),
            (
                modelo_parcheado(0, "cuantizacion", json!(5)),
                "falta la cuantización fijada en control-a",
            ),
            (
                modelo_parcheado(0, "licencia", json!("NOASSERTION")),
                "licencia no válida en control-a",
            ),
            (
                modelo_parcheado(0, "licencia", json!("A")),
                "licencia no válida en control-a",
            ),
            (
                modelo_parcheado(0, "licencia", json!("licencia rara")),
                "licencia no válida en control-a",
            ),
            (
                modelo_parcheado(0, "perfiles", json!([])),
                "perfiles no válidos en control-a",
            ),
            (
                modelo_parcheado(0, "perfiles", json!(["texto", "otro"])),
                "perfiles no válidos en control-a",
            ),
            (
                modelo_parcheado(0, "perfiles", json!("texto")),
                "perfiles no válidos en control-a",
            ),
            (
                modelo_parcheado(0, "mtp", json!({"estado": "otro", "medido": true})),
                "estado MTP no válido en control-a",
            ),
            (
                modelo_parcheado(0, "mtp", json!({"estado": "activo", "medido": 1})),
                "estado MTP no válido en control-a",
            ),
            (
                modelo_parcheado(0, "mtp", Value::Null),
                "estado MTP no válido en control-a",
            ),
        ];
        validar_rechaza_iguales(&casos);
    }

    #[test]
    fn validar_deriva_las_formas_exoticas_que_el_original_trata_distinto() {
        let numerico = modelo_parcheado(0, "id", json!(97));
        assert!(
            matches!(validar(&numerico), Err(ErrorHf::Original)),
            "un id numérico agrupa en Python bajo una clave que no es texto: solo el original lo reproduce"
        );
        let perfiles_anidados = raiz_parcheada("perfiles", json!([["texto"]]));
        assert!(
            matches!(validar(&perfiles_anidados), Err(ErrorHf::Original)),
            "un conjunto de Python con una lista dentro lanza TypeError: al original"
        );
    }

    #[test]
    fn validar_admite_una_lista_de_perfiles_a_nivel_de_catalogo() {
        // Catálogo restringido a «texto»: los modelos con «codigo» quedan fuera del conjunto.
        let restringido = raiz_parcheada("perfiles", json!(["texto"]));
        match validar(&restringido) {
            Err(ErrorHf::Valor(texto)) => {
                assert_eq!(
                    texto, "perfiles no válidos en control-a",
                    "el conjunto del catálogo manda sobre los perfiles de los modelos"
                );
            }
            otro => panic!("se esperaba Err(Valor), se obtuvo {otro:?}"),
        }
        // Con los modelos reducidos al mismo conjunto, el catálogo restringido pasa.
        let mut valido = raiz_parcheada("perfiles", json!(["texto"]));
        if let Some(modelos) = valido.get_mut("modelos").and_then(Value::as_array_mut) {
            for modelo in modelos.iter_mut().filter_map(Value::as_object_mut) {
                modelo.insert("perfiles".to_owned(), json!(["texto"]));
            }
        }
        assert!(
            validar(&valido).is_ok(),
            "un catálogo con sus propios perfiles válidos pasa"
        );
        // Una cadena de perfiles se recorre carácter a carácter, como `set` de Python.
        let por_letra = raiz_parcheada("perfiles", json!("texto"));
        match validar(&por_letra) {
            Err(ErrorHf::Valor(texto)) => {
                assert_eq!(
                    texto, "perfiles no válidos en control-a",
                    "«texto» como cadena deja el conjunto {{t,e,x,o}}: «texto» no está"
                );
            }
            otro => panic!("se esperaba Err(Valor), se obtuvo {otro:?}"),
        }
    }

    #[test]
    fn comparar_ciega_gana_por_calidad_y_publica_la_comparacion_cruda() {
        let comparacion = comparar_ciega(&medidas_gana(), &catalogo_valido(), 2.0, VISION);
        let comparacion = comparacion.ok();
        assert_eq!(
            comparacion.as_ref().and_then(|c| c.get("version")),
            Some(&json!(1)),
            "la comparación viaja con su versión"
        );
        assert_eq!(
            comparacion.as_ref().and_then(|c| c.get("margen_pp")),
            Some(&json!(2.0)),
            "el margen viaja tal cual"
        );
        let perfiles = comparacion
            .as_ref()
            .and_then(|c| c.get("perfiles"))
            .and_then(Value::as_object);
        let orden: Vec<String> =
            perfiles.map_or_default(|perfiles| perfiles.keys().cloned().collect());
        assert_eq!(
            orden,
            vec!["texto".to_owned(), "codigo".to_owned(), "vision".to_owned()],
            "los perfiles viajan en el orden en que aparecen en el catálogo"
        );
        let texto = sel(&comparacion.unwrap_or(Value::Null), "texto");
        assert_eq!(
            texto.get("elegido"),
            Some(&json!("candidato-b")),
            "gana la candidata de más calidad aceptable"
        );
        assert_eq!(
            texto.get("linea_base"),
            Some(&json!(true)),
            "con línea base medida el perfil elige candidato"
        );
        assert_eq!(
            texto.get("calidad_pp"),
            Some(&json!(87.0)),
            "la calidad del elegido viaja cruda"
        );
        assert_eq!(
            texto.get("tok_s"),
            Some(&json!(90.0)),
            "el tok/s del elegido viaja crudo"
        );
        assert_eq!(
            texto.get("linea_control_pp"),
            Some(&json!(80.0)),
            "la línea base es la mejor calidad de los controles"
        );
        assert_eq!(
            texto.get("mtp"),
            Some(&json!({"estado": "ausente", "medido": false, "probado": false})),
            "el MTP del elegido se marca probado solo si está medido"
        );
        assert_eq!(
            texto.get("descartes"),
            Some(&json!([])),
            "sin candidatas bajo el margen no hay descartes"
        );
        assert_eq!(
            texto.get("sin_dato"),
            Some(&json!(["candidato-c"])),
            "la candidata sin medida queda sin dato"
        );
        assert!(
            texto.get("motivo").is_none(),
            "la rama con aceptables no lleva motivo"
        );
    }

    #[test]
    fn comparar_ciega_descarta_y_usa_la_calidad_cruda_de_la_linea_base() {
        // Candidata única bajo la línea: sin aceptables, elegido nulo y motivo del original.
        let medidas = medidas_con(&json!({
            "control-a": {"motor": "llama.cpp", "tok_s": 100.0, "calidad_pp": 87},
            "candidato-b": {"motor": "llama.cpp", "tok_s": 90.0, "calidad_pp": 84.0}
        }));
        let texto = sel(
            &comparar_ciega(&medidas, &catalogo_valido(), 2.0, VISION)
                .ok()
                .unwrap_or(Value::Null),
            "texto",
        );
        assert_eq!(
            texto.get("elegido"),
            Some(&Value::Null),
            "sin aceptables el perfil no elige a nadie"
        );
        assert_eq!(
            texto.get("linea_control_pp"),
            Some(&json!(87)),
            "la línea base conserva la calidad cruda (entero)"
        );
        assert_eq!(
            texto.get("motivo"),
            Some(&json!("ningún candidato medido y aceptable en este perfil")),
            "el motivo de la rama sin aceptables es el del original"
        );
        assert_eq!(
            texto
                .get("descartes")
                .and_then(Value::as_array)
                .and_then(|d| d.first()),
            Some(&json!({
                "id": "candidato-b",
                "motivo": "calidad 84.0 pp cae más de 2.0 pp bajo el control 87 pp"
            })),
            "el descarte lleva las calidades crudas: flotante de la candidata y entero de la línea"
        );
        // Con la candidata en el límite exacto (87 − 2.0 = 85.0), queda aceptable y la línea base
        // entera viaja cruda. El límite no se descarta: `<` estricto, no `<=`.
        let medidas = medidas_con(&json!({
            "control-a": {"motor": "llama.cpp", "tok_s": 100.0, "calidad_pp": 87},
            "candidato-b": {"motor": "llama.cpp", "tok_s": 90.0, "calidad_pp": 85.0}
        }));
        let texto = sel(
            &comparar_ciega(&medidas, &catalogo_valido(), 2.0, VISION)
                .ok()
                .unwrap_or(Value::Null),
            "texto",
        );
        assert_eq!(
            texto.get("elegido"),
            Some(&json!("candidato-b")),
            "85.0 cae exactamente 2.0 bajo 87: no se descarta"
        );
        assert_eq!(
            texto.get("linea_control_pp"),
            Some(&json!(87)),
            "la línea base entera viaja cruda"
        );
    }

    #[test]
    fn comparar_ciega_empate_resuelve_por_tok_s_y_por_pico() {
        // A igual calidad gana la de más tok/s.
        let medidas = medidas_con(&json!({
            "control-a": {"motor": "llama.cpp", "calidad_pp": 80.0},
            "candidato-b": {"motor": "llama.cpp", "tok_s": 90.0, "calidad_pp": 87.0},
            "candidato-c": {"motor": "llama.cpp", "tok_s": 100.0, "calidad_pp": 87.0}
        }));
        let texto = sel(
            &comparar_ciega(&medidas, &catalogo_valido(), 2.0, VISION)
                .ok()
                .unwrap_or(Value::Null),
            "texto",
        );
        assert_eq!(
            texto.get("elegido"),
            Some(&json!("candidato-c")),
            "a igual calidad gana la de más tok/s"
        );
        // A igual calidad y tok/s gana la de menos pico de RAM.
        let medidas = medidas_con(&json!({
            "control-a": {"motor": "llama.cpp", "calidad_pp": 80.0},
            "candidato-b": {"motor": "llama.cpp", "tok_s": 100.0, "calidad_pp": 87.0, "pico_ram_gib": 12.0},
            "candidato-c": {"motor": "llama.cpp", "tok_s": 100.0, "calidad_pp": 87.0, "pico_ram_gib": 8.0}
        }));
        let texto = sel(
            &comparar_ciega(&medidas, &catalogo_valido(), 2.0, VISION)
                .ok()
                .unwrap_or(Value::Null),
            "texto",
        );
        assert_eq!(
            texto.get("elegido"),
            Some(&json!("candidato-c")),
            "a igual calidad y tok/s gana la de menos pico de RAM"
        );
        // Sin pico medido la clave usa `inf` y esa candidata queda detrás.
        let medidas = medidas_con(&json!({
            "control-a": {"motor": "llama.cpp", "calidad_pp": 80.0},
            "candidato-b": {"motor": "llama.cpp", "tok_s": 100.0, "calidad_pp": 87.0, "pico_ram_gib": 8.0},
            "candidato-c": {"motor": "llama.cpp", "tok_s": 100.0, "calidad_pp": 87.0}
        }));
        let texto = sel(
            &comparar_ciega(&medidas, &catalogo_valido(), 2.0, VISION)
                .ok()
                .unwrap_or(Value::Null),
            "texto",
        );
        assert_eq!(
            texto.get("elegido"),
            Some(&json!("candidato-b")),
            "sin pico medido la candidata queda detrás de la que sí lo mide"
        );
    }

    #[test]
    fn comparar_ciega_vision_sin_base_conserva_el_predeterminado() {
        let mut catalogo = catalogo_valido();
        // Las candidatas dejan la visión; el control la conserva pero sin calidad de visión medida.
        if let Some(modelos) = catalogo.get_mut("modelos").and_then(Value::as_array_mut) {
            for modelo in modelos.iter_mut().skip(1).filter_map(Value::as_object_mut) {
                modelo.insert("perfiles".to_owned(), json!(["texto", "codigo"]));
            }
        }
        let comparacion = comparar_ciega(&medidas_gana(), &catalogo, 2.0, VISION)
            .ok()
            .unwrap_or(Value::Null);
        let vision = sel(&comparacion, "vision");
        assert_eq!(
            vision.get("elegido"),
            Some(&json!("inventado-vl")),
            "sin línea base la visión conserva el modelo instalado"
        );
        assert_eq!(
            vision.get("linea_base"),
            Some(&json!(false)),
            "el predeterminado no es una línea base"
        );
        assert_eq!(
            vision.get("motivo"),
            Some(&json!(
                "sin línea base: el perfil no tiene ningún control con calidad medida; conserva el predeterminado inventado-vl"
            )),
            "el motivo anuncia el predeterminado conservado"
        );
        assert_eq!(
            vision.get("descartes"),
            Some(&json!([])),
            "sin candidatas en la visión no hay descartes"
        );
        assert_eq!(
            vision.get("sin_dato"),
            Some(&json!([])),
            "sin candidatas en la visión no hay sin dato"
        );
        // El texto sigue eligiendo candidato con normalidad.
        let texto = sel(&comparacion, "texto");
        assert_eq!(
            texto.get("elegido"),
            Some(&json!("candidato-b")),
            "la ausencia de línea base en visión no afecta al texto"
        );
    }

    #[test]
    fn sin_un_modelo_con_vision_instalado_no_se_propone_ninguno() {
        let comparacion = comparar_ciega(&Map::new(), &catalogo_valido(), 2.0, None)
            .ok()
            .unwrap_or(Value::Null);
        let vision = sel(&comparacion, "vision");
        assert_eq!(vision.get("elegido"), Some(&Value::Null));
        assert_eq!(
            vision.get("motivo"),
            Some(&json!(
                "sin línea base: el perfil no tiene ningún control con calidad medida; este perfil no tiene predeterminado"
            ))
        );
    }

    #[test]
    fn comparar_ciega_perfil_sin_predeterminado_queda_sin_linea_base() {
        let mut catalogo = catalogo_valido();
        // El control deja el código: el perfil existe (las candidatas lo declaran) pero sin control.
        if let Some(modelos) = catalogo.get_mut("modelos").and_then(Value::as_array_mut)
            && let Some(control) = modelos.get_mut(0).and_then(Value::as_object_mut)
        {
            control.insert("perfiles".to_owned(), json!(["texto", "vision"]));
        }
        let codigo = sel(
            &comparar_ciega(&medidas_gana(), &catalogo, 2.0, VISION)
                .ok()
                .unwrap_or(Value::Null),
            "codigo",
        );
        assert_eq!(
            codigo.get("elegido"),
            Some(&Value::Null),
            "un perfil sin predeterminado no elige a nadie"
        );
        assert_eq!(
            codigo.get("linea_base"),
            Some(&json!(false)),
            "sin línea base el perfil queda sin línea base"
        );
        assert_eq!(
            codigo.get("motivo"),
            Some(&json!(
                "sin línea base: el perfil no tiene ningún control con calidad medida; este perfil no tiene predeterminado"
            )),
            "el motivo indica que el perfil no tiene predeterminado"
        );
    }

    #[test]
    fn comparar_ciega_deriv_los_catalogos_que_no_leen() {
        assert!(
            matches!(
                comparar_ciega(&Map::new(), &json!({}), 2.0, VISION),
                Err(ErrorHf::Original)
            ),
            "un catálogo sin modelos se deriva"
        );
        assert!(
            matches!(
                comparar_ciega(&Map::new(), &json!([]), 2.0, VISION),
                Err(ErrorHf::Original)
            ),
            "un catálogo que no es objeto se deriva"
        );
        let mut sin_id = catalogo_valido();
        if let Some(modelos) = sin_id.get_mut("modelos").and_then(Value::as_array_mut)
            && let Some(primero) = modelos.get_mut(0).and_then(Value::as_object_mut)
        {
            primero.insert("id".to_owned(), Value::Null);
        }
        assert!(
            matches!(
                comparar_ciega(&Map::new(), &sin_id, 2.0, VISION),
                Err(ErrorHf::Original)
            ),
            "un modelo sin id se deriva"
        );
        let mut rol_roto = catalogo_valido();
        if let Some(modelos) = rol_roto.get_mut("modelos").and_then(Value::as_array_mut)
            && let Some(primero) = modelos.get_mut(0).and_then(Value::as_object_mut)
        {
            primero.insert("rol".to_owned(), json!("otro"));
        }
        assert!(
            matches!(
                comparar_ciega(&Map::new(), &rol_roto, 2.0, VISION),
                Err(ErrorHf::Original)
            ),
            "un rol que no es control ni candidato se deriva"
        );
        let mut perfiles_roto = catalogo_valido();
        if let Some(modelos) = perfiles_roto
            .get_mut("modelos")
            .and_then(Value::as_array_mut)
            && let Some(primero) = modelos.get_mut(0).and_then(Value::as_object_mut)
        {
            primero.insert("perfiles".to_owned(), json!("texto"));
        }
        assert!(
            matches!(
                comparar_ciega(&Map::new(), &perfiles_roto, 2.0, VISION),
                Err(ErrorHf::Original)
            ),
            "unos perfiles que no son lista se derivan"
        );
    }

    /// Recomendación ensamblada a partir del catálogo válido y las medidas ganadoras.
    fn ensamblado_valido() -> Map<String, Value> {
        let comparacion = comparar_ciega(&medidas_gana(), &catalogo_valido(), 2.0, VISION)
            .ok()
            .unwrap_or(Value::Null);
        ensamblar(&catalogo_valido(), &comparacion)
            .ok()
            .unwrap_or_default()
    }

    /// Un perfil concreto del ensamblado, o `Null` si no está.
    fn perfil_del_ensamblado(ensamblado: &Map<String, Value>, nombre: &str) -> Value {
        ensamblado
            .get("perfiles")
            .and_then(Value::as_object)
            .and_then(|perfiles| perfiles.get(nombre))
            .cloned()
            .unwrap_or(Value::Null)
    }

    #[test]
    fn ensamblar_publica_la_version_el_orden_y_el_perfil_recomendado() {
        let ensamblado = ensamblado_valido();
        assert_eq!(
            ensamblado.get("version"),
            Some(&json!(1)),
            "la recomendación viaja con su versión"
        );
        let orden: Vec<String> = ensamblado
            .get("perfiles")
            .and_then(Value::as_object)
            .map_or_default(|perfiles| perfiles.keys().cloned().collect());
        assert_eq!(
            orden,
            vec!["texto".to_owned(), "codigo".to_owned(), "vision".to_owned()],
            "los perfiles viajan en el orden de PERFILES_CIEGA"
        );
        // texto: recomendado con el motivo crudo del original.
        let texto = perfil_del_ensamblado(&ensamblado, "texto");
        assert_eq!(
            texto.get("estado"),
            Some(&json!("recomendado")),
            "con línea base y elegido, el perfil queda recomendado"
        );
        assert_eq!(
            texto.get("modelo"),
            Some(&json!("candidato-b")),
            "el modelo elegido viaja tal cual"
        );
        assert_eq!(
            texto.get("nombre"),
            Some(&json!("Candidato B")),
            "el nombre del catálogo viaja crudo"
        );
        assert_eq!(
            texto.get("licencia"),
            Some(&json!("MIT")),
            "la licencia del catálogo viaja cruda"
        );
        assert_eq!(
            texto.get("linea_base"),
            Some(&json!(true)),
            "la línea base viaja como booleano"
        );
        assert_eq!(
            texto.get("calidad_pp"),
            Some(&json!(87.0)),
            "la calidad del elegido viaja cruda"
        );
        assert_eq!(
            texto.get("tok_s"),
            Some(&json!(90.0)),
            "el tok/s del elegido viaja crudo"
        );
        assert_eq!(
            texto.get("pico_ram_gib"),
            Some(&Value::Null),
            "sin pico medido viaja nulo"
        );
        assert_eq!(
            texto.get("mtp"),
            Some(&json!({"estado": "ausente", "medido": false, "probado": false})),
            "el MTP del elegido viaja con su estado"
        );
        assert_eq!(
            texto.get("motivo"),
            Some(&json!(
                "Candidato B (MIT) para el perfil texto; calidad 87.0 pp y 90.0 tok/s medidos en este Mac."
            )),
            "el motivo recomendado lleva nombre, licencia y valores crudos"
        );
        assert_eq!(
            texto.get("descripcion"),
            Some(&json!({"es": "Charla y preguntas generales de texto.",
                          "en": "General text chat and questions.",
                          "zh": "日常文本聊天与问答。"})),
            "la descripción del perfil viaja en los tres idiomas"
        );
    }

    #[test]
    fn ensamblar_publica_el_predeterminado_de_vision_sin_linea_base() {
        let ensamblado = ensamblado_valido();
        // vision: sin línea base con predeterminado.
        let vision = perfil_del_ensamblado(&ensamblado, "vision");
        assert_eq!(
            vision.get("estado"),
            Some(&json!("sin-línea-base")),
            "con elegido pero sin línea base, el perfil queda sin línea base"
        );
        assert_eq!(
            vision.get("modelo"),
            Some(&json!("inventado-vl")),
            "el predeterminado viaja como modelo"
        );
        assert_eq!(
            vision.get("nombre"),
            Some(&Value::Null),
            "el predeterminado no está en el catálogo: sin nombre"
        );
        assert_eq!(
            vision.get("licencia"),
            Some(&Value::Null),
            "el predeterminado no está en el catálogo: sin licencia"
        );
        assert_eq!(
            vision.get("linea_base"),
            Some(&json!(false)),
            "el predeterminado no es línea base"
        );
        assert_eq!(
            vision.get("motivo"),
            Some(&json!(
                "sin línea base: el perfil no tiene ningún control con calidad medida; conserva el predeterminado inventado-vl"
            )),
            "el motivo de la comparación se reproduce tal cual"
        );
    }

    #[test]
    fn ensamblar_usa_los_defectos_cuando_la_comparacion_no_trae_motivo() {
        // Una comparación hecha a mano, sin motivo: los defectos del original se publican.
        let comparacion = json!({"version": 1, "margen_pp": 2.0, "perfiles": {
            "texto": {"elegido": "candidato-b", "linea_base": false},
            "codigo": {}
        }});
        let ensamblado = ensamblar(&catalogo_valido(), &comparacion).ok();
        let perfiles = ensamblado
            .as_ref()
            .and_then(|e| e.get("perfiles"))
            .and_then(Value::as_object);
        let texto = perfiles
            .and_then(|perfiles| perfiles.get("texto"))
            .cloned()
            .unwrap_or(Value::Null);
        assert_eq!(
            texto.get("estado"),
            Some(&json!("sin-línea-base")),
            "elegido sin línea base queda sin línea base"
        );
        assert_eq!(
            texto.get("motivo"),
            Some(&json!("Sin línea base para el perfil texto.")),
            "sin motivo en la comparación, se publica el defecto del original"
        );
        let codigo = perfiles
            .and_then(|perfiles| perfiles.get("codigo"))
            .cloned()
            .unwrap_or(Value::Null);
        assert_eq!(
            codigo.get("estado"),
            Some(&json!("sin-dato")),
            "sin elegido el perfil queda sin dato"
        );
        assert_eq!(
            codigo.get("motivo"),
            Some(&json!("Aún no hay medidas para el perfil codigo.")),
            "sin elegido ni motivo, se publica el defecto del original"
        );
        assert_eq!(
            codigo.get("linea_base"),
            Some(&json!(true)),
            "un perfil vacío conserva la línea base por defecto"
        );
    }

    #[test]
    fn leer_lee_el_catalogo_y_deriv_los_errores_de_archivo() {
        let carpeta =
            std::env::temp_dir().join(format!("brida-por-perfil-leer-{}", std::process::id()));
        std::fs::create_dir_all(&carpeta).expect("preparar la carpeta de prueba");
        let ruta = carpeta.join("catalogo.json");
        std::fs::write(&ruta, catalogo_valido().to_string())
            .expect("escribir el catálogo de prueba");
        assert!(
            leer(&ruta.to_string_lossy()).is_ok(),
            "un catálogo válido se lee y valida"
        );
        std::fs::write(&ruta, "{roto").expect("re-escribir el catálogo de prueba");
        assert!(
            matches!(leer(&ruta.to_string_lossy()), Err(ErrorHf::Original)),
            "un JSON que el original tampoco lee devuelve el caso al original"
        );
        assert!(
            matches!(
                leer(&carpeta.join("no").to_string_lossy()),
                Err(ErrorHf::Original)
            ),
            "un archivo que no existe devuelve el caso al original"
        );
        std::fs::write(&ruta, json!({"version": 2}).to_string())
            .expect("re-escribir el catálogo inválido de prueba");
        assert!(
            matches!(leer(&ruta.to_string_lossy()), Err(ErrorHf::Valor(_))),
            "un catálogo inválido reproduce el ValueError"
        );
        std::fs::remove_dir_all(&carpeta).expect("limpiar la carpeta de prueba");
    }

    #[test]
    fn representativas_ciega_guarda_la_ultima_fila_ok() {
        let carpeta =
            std::env::temp_dir().join(format!("brida-por-perfil-repres-{}", std::process::id()));
        std::fs::create_dir_all(&carpeta).expect("preparar la carpeta de prueba");
        let ruta = carpeta.join("medidas.jsonl");
        let filas = [
            json!({"tipo": "ciega", "modelo": "m1", "motor": "llama.cpp", "estado": "ok", "tok_s_mediana": 10.0, "calidad_pp": 80.0}),
            json!({"tipo": "benchmark", "modelo": "m1", "motor": "llama.cpp", "estado": "ok", "tok_s_mediana": 50.0}),
            json!({"tipo": "ciega", "modelo": "m1", "motor": "llama.cpp", "estado": "ok", "tok_s_mediana": 20.0, "calidad_pp": 87.0}),
            json!({"tipo": "ciega", "modelo": "m2", "motor": "llama.cpp", "estado": "error"}),
            json!({"tipo": "ciega", "modelo": "m3", "motor": "mlx", "tok_s_mediana": 5.0}),
            json!({"tipo": "embeddings", "modelo": "m4", "motor": "llama.cpp", "tok_s_mediana": 1.0}),
            json!({"tipo": "ciega", "modelo": 5, "motor": "llama.cpp", "estado": "ok"}),
        ];
        let texto = filas
            .iter()
            .map(Value::to_string)
            .collect::<Vec<_>>()
            .join("\n");
        std::fs::write(&ruta, texto).expect("escribir las medidas de prueba");
        let medidas =
            medidas::representativas(&ruta.to_string_lossy(), medidas::Modo::Comparacion).ok();
        // La última fila de cada (modelo, motor, tipo) gana, sobre la benchmark y la ciega previa.
        assert_eq!(
            medidas
                .as_ref()
                .and_then(|m| m.get("m1"))
                .and_then(|m| m.get("llama.cpp"))
                .and_then(|m| m.get("ciega")),
            Some(&filas[2]),
            "la última medida de cada clave gana"
        );
        // Una medida con estado distinto de «ok» no cuenta; sin estado cuenta como «ok».
        assert!(
            medidas.as_ref().and_then(|m| m.get("m2")).is_none(),
            "una medida con estado «error» no cuenta"
        );
        assert_eq!(
            medidas
                .as_ref()
                .and_then(|m| m.get("m3"))
                .and_then(|m| m.get("mlx"))
                .and_then(|m| m.get("ciega")),
            Some(&filas[4]),
            "una fila sin estado cuenta como «ok»"
        );
        // Los tipos que la comparación no lee se guardan (medidas_ciega los ignora) y una clave que
        // no es texto queda invisible para una clave de texto.
        assert_eq!(
            medidas
                .as_ref()
                .and_then(|m| m.get("m4"))
                .and_then(|m| m.get("llama.cpp"))
                .and_then(|m| m.get("embeddings")),
            Some(&filas[5]),
            "las filas se guardan tal cual; filtrar por tipo es de medidas_ciega"
        );
        assert!(
            medidas.as_ref().and_then(|m| m.get("5")).is_none(),
            "un modelo que no es texto no se alcanza con la clave de texto del catálogo"
        );
        // Un motor que no es texto con un tipo que la comparación lee se deriva.
        let filas = [json!({"tipo": "ciega", "modelo": "m5", "motor": 5, "estado": "ok"})];
        let texto = filas
            .iter()
            .map(Value::to_string)
            .collect::<Vec<_>>()
            .join("\n");
        std::fs::write(&ruta, texto).expect("re-escribir las medidas de prueba");
        assert!(
            matches!(
                medidas::representativas(&ruta.to_string_lossy(), medidas::Modo::Comparacion),
                Err(Fallo::Original)
            ),
            "un motor que no es texto agrupa en Python bajo esa clave: al original"
        );
        std::fs::remove_dir_all(&carpeta).expect("limpiar la carpeta de prueba");
    }
}
