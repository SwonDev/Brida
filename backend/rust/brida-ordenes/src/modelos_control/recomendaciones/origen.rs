//! `gestor_modelos/origen_modelo.py`, sin lo que mira el disco: de qué modelo sale cada repositorio y qué modelos ya
//! tiene la persona aunque los publique otro. El Hub marca `quantized` cualquier GGUF, MLX o FP8 cuyo autor no diga la
//! relación, también los de un afinado: una versión tiene además que llamarse como su origen, sin más palabras que las
//! de formato.

use std::collections::{BTreeSet, HashMap};
use std::path::Path;
use std::sync::LazyLock;

use brida_nucleo::estado::Fallo;
use brida_nucleo::hf::repo_valido;
use brida_nucleo::recomendaciones::{fichas_catalogo, repo_de};
use brida_nucleo::{RutasBrida, ajuste, json_py, pesos_estado};
use regex::Regex;
use serde_json::{Map, Value};

/// `_ES_VERSION`: el mismo modelo con otra precisión o en otro formato.
const ES_VERSION: &str = "base_model:quantized:";
const MAX_PASOS: usize = 5;

fn patron(texto: &str) -> Regex {
    Regex::new(texto).unwrap_or_else(|e| unreachable!("patrón fijo: {e}"))
}

/// `_FORMATO`: las palabras de un nombre que solo dicen cómo está guardado el modelo.
static FORMATO: LazyLock<Regex> = LazyLock::new(|| {
    patron(concat!(
        r"^(?:mlx|gguf|safetensors|onnx|exl[23]?|exllamav?[23]|mlc|mnn|uqff|openvino|ov|ct2|hf|(?:auto)?(?:gptq|awq)|",
        r"autoround|bnb|bitsandbytes|torchao|modelopt|squeezellm|hqq|ptq|qat|rtn|a?sym|imatrix|imat|i1|o?dwq|ud|unsloth|",
        r"dynamic|mixed|quant|quants|quantized|quantization|lossless|optimized|quality|mtp|mtplx|gsq|rco|",
        r"[iou]?q[0-9][a-z0-9]*|w[0-9]+(?:a[a-z]*[0-9]+)?|[0-9.]+bpw|[0-9.]+bits?|",
        r"(?:mxfp|mxint|nvfp|blockfp|bf|fp|nf|int|uint)[0-9][a-z0-9]*|f16|f32|instruct|it|chat|preview)$",
    ))
});
/// `_CUANTIZACION` y `_SIGUE`: `Q4_K_M`, `mixed_4_6`, `DWQ-053125`.
static CUANTIZACION: LazyLock<Regex> =
    LazyLock::new(|| patron(r"^(?:[iou]?q[0-9][a-z0-9]*|o?dwq|mixed)$"));
static SIGUE: LazyLock<Regex> = LazyLock::new(|| patron(r"^(?:[kmsl]|x+[sl]|[0-9]|[0-9]{4,8})$"));
/// `_PEGADA`: «qwen3.5» y «qwen-3.5» son el mismo nombre.
static PEGADA: LazyLock<Regex> = LazyLock::new(|| patron(r"^([a-z]{2,})([0-9][0-9.]*)$"));

/// `_trozos(texto)`: las palabras de un nombre; el punto solo une cifras.
fn trozos(texto: &str) -> Vec<String> {
    let minusculas: Vec<char> = texto.to_lowercase().chars().collect();
    let cifra = |i: Option<usize>| {
        i.and_then(|i| minusculas.get(i))
            .is_some_and(char::is_ascii_digit)
    };
    let mut lista = Vec::new();
    let mut actual = String::new();
    for (i, c) in minusculas.iter().enumerate() {
        let sigue = c.is_ascii_lowercase()
            || c.is_ascii_digit()
            || *c == '.' && cifra(i.checked_sub(1)) && cifra(i.checked_add(1));
        if sigue {
            actual.push(*c);
        } else if !actual.is_empty() {
            lista.push(std::mem::take(&mut actual));
        }
    }
    if !actual.is_empty() {
        lista.push(actual);
    }
    lista
}

/// `palabras(repo)`: las del nombre de un repositorio que dicen qué modelo es.
fn palabras(repo: &str) -> Vec<String> {
    let mut dichas: Vec<String> = Vec::new();
    let mut tras_cuantizacion = false;
    for trozo in trozos(repo.rsplit('/').next().unwrap_or_default()) {
        if tras_cuantizacion && SIGUE.is_match(&trozo) {
            continue;
        }
        tras_cuantizacion = CUANTIZACION.is_match(&trozo);
        let tras_cifra = dichas
            .last()
            .is_some_and(|d| d.bytes().all(|b| b.is_ascii_digit()));
        if matches!(trozo.as_str(), "bit" | "bits") && tras_cifra {
            dichas.pop();
        } else if !FORMATO.is_match(&trozo) {
            match PEGADA.captures(&trozo) {
                Some(c) => dichas.extend([c[1].to_owned(), c[2].to_owned()]),
                None => dichas.push(trozo),
            }
        }
    }
    dichas
}

/// `_se_llama_igual(repo, base)`: el nombre de `repo` no añade nada al de `base` salvo su formato o quién hizo el
/// original, ni calla que el original es una versión base.
fn se_llama_igual(repo: &str, base: &str) -> bool {
    let (suyas, originales) = (palabras(repo), palabras(base));
    let quien = trozos(base.split('/').next().unwrap_or_default());
    let es_base = |lista: &[String]| lista.iter().any(|p| p == "base");
    suyas
        .iter()
        .all(|p| originales.contains(p) || quien.contains(p))
        && suyas.iter().any(|p| originales.contains(p))
        && (es_base(&suyas) || !es_base(&originales))
}

/// `nombre_comun(repo)`: lo que comparten los nombres de las versiones de un modelo; uno sin censura no es el original.
fn nombre_comun(repo: &str) -> String {
    let dichas = palabras(repo);
    if dichas.is_empty() {
        repo.to_lowercase()
    } else {
        dichas.join("-")
    }
}

/// `lo_que_tengo()`: {modelo de origen o familia del nombre: repositorio o id del catálogo}.
pub(super) type Tengo = HashMap<String, String>;

/// Candidatos de la lista, con sus campos en el orden del original.
type Candidatos = Vec<Map<String, Value>>;

/// `de_etiquetas(repo, etiquetas)`: el origen según las etiquetas del Hub; él mismo si no es una versión de otro.
pub(super) fn de_etiquetas(repo: &str, etiquetas: &[String]) -> String {
    let bases: BTreeSet<&str> = etiquetas
        .iter()
        .filter_map(|e| e.strip_prefix(ES_VERSION))
        .collect();
    match bases.first() {
        Some(base) if bases.len() == 1 && repo_valido(base) && se_llama_igual(repo, base) => {
            (*base).to_owned()
        }
        _ => repo.to_owned(),
    }
}

/// `seguir(repo, conocidos)`: el primer origen de la cadena.
fn seguir(repo: &str, conocidos: &HashMap<String, String>) -> String {
    let mut repo = repo.to_owned();
    for _ in 0..MAX_PASOS {
        match conocidos.get(&repo.to_lowercase()) {
            Some(siguiente) if siguiente.to_lowercase() != repo.to_lowercase() => {
                repo.clone_from(siguiente);
            }
            _ => break,
        }
    }
    repo
}

/// `indice_instalados.origenes()`, con los repos en minúsculas y en el orden del archivo.
fn origenes(rutas: &RutasBrida) -> Result<Vec<(String, String)>, Fallo> {
    let ruta = rutas.estado("indice-instalados.json");
    let Some(Value::Object(d)) = json_py::leer_archivo(Path::new(&ruta))? else {
        return Ok(Vec::new());
    };
    if !json_py::igual_a_uno(d.get("version"))
        || !d.get("sidecars").is_some_and(Value::is_array)
        || !pesos_estado::de_esta_regla(&d)
    {
        return Ok(Vec::new());
    }
    Ok(d.get("origenes")
        .and_then(Value::as_object)
        .into_iter()
        .flatten()
        .filter_map(|(r, o)| {
            Some((
                r.to_lowercase(),
                o.as_str().filter(|o| !o.is_empty())?.to_owned(),
            ))
        })
        .collect())
}

pub(super) fn lo_que_tengo(rutas: &RutasBrida) -> Result<Tengo, Fallo> {
    let del_indice = origenes(rutas)?;
    let conocidos: HashMap<String, String> = del_indice.iter().cloned().collect();
    let entorno = rutas.entorno();
    let mut tengo = Tengo::new();
    let mut anotar = |clave: String, que: &str| {
        tengo.entry(clave).or_insert_with(|| que.to_owned());
    };
    for (ident, spec) in &fichas_catalogo(rutas)? {
        let repo = spec
            .as_object()
            .and_then(|s| repo_de(s, entorno.home_para_expandir(), entorno.cwd()));
        let origen = repo.as_deref().map(|r| seguir(r, &conocidos));
        for clave in [repo.as_deref(), origen.as_deref()].into_iter().flatten() {
            anotar(clave.to_lowercase(), ident);
        }
        for nombre in [Some(ident.as_str()), origen.as_deref()]
            .into_iter()
            .flatten()
        {
            anotar(nombre_comun(nombre), ident);
        }
    }
    for (repo, _) in &del_indice {
        let origen = seguir(repo, &conocidos);
        for clave in [repo.clone(), origen.to_lowercase(), nombre_comun(&origen)] {
            anotar(clave, repo);
        }
    }
    Ok(tengo)
}

/// `ya_esta(repo, origen, tengo)`: lo que hay en este Mac que es el mismo modelo.
fn ya_esta<'a>(repo: &str, origen: &str, tengo: &'a Tengo) -> Option<&'a str> {
    [
        repo.to_lowercase(),
        origen.to_lowercase(),
        nombre_comun(origen),
    ]
    .iter()
    .find_map(|clave| tengo.get(clave))
    .map(String::as_str)
}

/// `recomendaciones._repartir(cands, tengo)`: (lo que se propone, otras versiones de lo que ya hay en este Mac), cada una por
/// su nivel de velocidad y su puntuación.
pub(super) fn repartir(
    cands: Candidatos,
    tengo: &Tengo,
) -> Result<(Candidatos, Candidatos), Fallo> {
    let mut con_clave = Vec::with_capacity(cands.len());
    for c in cands {
        // `NIVELES.index(nivel)` lanza con un nivel desconocido.
        let nivel = c
            .get("nivel")
            .and_then(Value::as_str)
            .and_then(|n| ajuste::NIVELES.iter().position(|m| *m == n));
        let puntuacion = c
            .get("puntuacion")
            .and_then(Value::as_f64)
            .ok_or(Fallo::Original)?;
        con_clave.push((nivel.ok_or(Fallo::Original)?, -puntuacion, c));
    }
    // Estable y con `-0.0 == 0.0`, como `sorted(key=…)`.
    con_clave.sort_by(|a, b| {
        a.0.cmp(&b.0)
            .then(a.1.partial_cmp(&b.1).unwrap_or(std::cmp::Ordering::Equal))
    });
    let (mut nuevos, mut versiones) = (Vec::new(), Vec::new());
    for (_, _, mut c) in con_clave {
        let repo = c
            .get("repo")
            .and_then(Value::as_str)
            .ok_or(Fallo::Original)?;
        let origen = c
            .get("origen")
            .and_then(Value::as_str)
            .filter(|o| !o.is_empty())
            .unwrap_or(repo);
        let suyo = ya_esta(repo, origen, tengo).map(str::to_owned);
        if let Some(suyo) = suyo {
            c.insert("instalado".to_owned(), Value::from(suyo));
            versiones.push(c);
        } else {
            c.shift_remove("instalado");
            nuevos.push(c);
        }
    }
    Ok((nuevos, versiones))
}

/// Lo que hace `leer_con_senales` con la lista guardada: repartirla con lo que hay ahora en el Mac.
pub(super) fn al_dia(
    rutas: &RutasBrida,
    mut guardado: Map<String, Value>,
) -> Result<Map<String, Value>, Fallo> {
    let mut todos = Vec::new();
    for clave in ["candidatos", "versiones_de_lo_instalado"] {
        match guardado.get(clave) {
            Some(Value::Array(l)) => {
                for c in l {
                    todos.push(c.as_object().ok_or(Fallo::Original)?.clone());
                }
            }
            v if !json_py::verdadero(v) => {}
            _ => return Err(Fallo::Original),
        }
    }
    let completos = todos.iter().all(|c| {
        c.contains_key("puntuacion")
            && c.get("nivel")
                .and_then(Value::as_str)
                .is_some_and(|n| ajuste::NIVELES.contains(&n))
    });
    if todos.is_empty() || !completos {
        return Ok(guardado);
    }
    let (nuevos, versiones) = repartir(todos, &lo_que_tengo(rutas)?)?;
    let lista = |l: Candidatos| Value::Array(l.into_iter().map(Value::Object).collect());
    guardado.insert("candidatos".to_owned(), lista(nuevos));
    guardado.insert("versiones_de_lo_instalado".to_owned(), lista(versiones));
    Ok(guardado)
}

#[cfg(test)]
mod pruebas {
    use super::*;
    use serde_json::json;

    fn etiquetas(lista: &[&str]) -> Vec<String> {
        lista.iter().map(|e| (*e).to_owned()).collect()
    }

    /// [repositorio, base que el Hub le pone como `quantized`, si es una versión suya, nombre común]. Los comprueba
    /// también `test_origen_modelo.py`.
    const CASOS: &str =
        include_str!("../../../../../gestor_modelos/fixtures_prueba/origen-modelo.json");

    #[test]
    fn la_etiqueta_del_hub_no_basta_un_afinado_en_gguf_tambien_la_lleva() {
        let casos: Vec<(String, String, bool, String)> =
            serde_json::from_str(CASOS).expect("casos compartidos");
        for (repo, base, es_version, comun) in casos {
            let dichas = [
                format!("base_model:{base}"),
                format!("base_model:quantized:{base}"),
            ];
            let origen = if es_version { &base } else { &repo };
            assert_eq!(de_etiquetas(&repo, &dichas), *origen, "{repo}");
            assert_eq!(nombre_comun(&repo), comun, "{repo}");
        }
        for dichas in [
            &["base_model:a/Tal", "base_model:finetune:a/Tal"][..],
            &[][..],
            &["base_model:quantized:a/Tal", "base_model:quantized:b/Tal"][..],
        ] {
            assert_eq!(de_etiquetas("x/Tal-4bit", &etiquetas(dichas)), "x/Tal-4bit");
        }
    }

    #[test]
    fn uno_sin_censura_no_es_el_original_aunque_se_llame_casi_igual() {
        let original = Tengo::from([(nombre_comun("tal-7b"), "tal-7b".to_owned())]);
        let ajustado = Tengo::from([(nombre_comun("tal-7b-uncensored"), "x".to_owned())]);
        for (repo, en_original, en_ajustado) in [
            ("y/Tal-7B-4bit", true, false),
            ("y/Tal-7B-uncensored-4bit", false, true),
        ] {
            assert_eq!(
                ya_esta(repo, repo, &original).is_some(),
                en_original,
                "{repo}"
            );
            assert_eq!(
                ya_esta(repo, repo, &ajustado).is_some(),
                en_ajustado,
                "{repo}"
            );
        }
    }

    #[test]
    fn una_version_de_una_version_es_del_mismo_modelo() {
        let conocidos = HashMap::from([
            ("b/tal-4bit".to_owned(), "c/Tal".to_owned()),
            ("c/tal".to_owned(), "a/Tal".to_owned()),
        ]);
        assert_eq!(seguir("b/Tal-4bit", &conocidos), "a/Tal");
    }

    #[test]
    fn no_se_recomienda_lo_que_ya_se_tiene_y_se_propone_el_siguiente() {
        let tengo = Tengo::from([
            (
                "autor/nemotal-95b-preview".to_owned(),
                "tal-5-nano-95b".to_owned(),
            ),
            (nombre_comun("cual4-35b-a3b"), "cual4-35b-a3b".to_owned()),
        ]);
        let candidato = |repo: &str, origen: &str, puntuacion: f64| {
            json!({"repo": repo, "origen": origen, "nivel": "objetivo", "puntuacion": puntuacion})
                .as_object()
                .cloned()
                .unwrap_or_default()
        };
        let (nuevos, versiones) = repartir(
            vec![
                candidato("comunidad/Otro-2-Mini-8bit", "o/Otro-2-Mini", 0.8),
                candidato(
                    "comunidad/NemoTal-95B-Preview-oQ4e",
                    "autor/NemoTal-95B-Preview",
                    0.9,
                ),
                candidato("comunidad/Cual4-35B-A3B-8bit", "c/Cual4-35B-A3B", 0.7),
            ],
            &tengo,
        )
        .expect("candidatos completos");
        assert_eq!(nuevos.len(), 1);
        assert_eq!(nuevos[0]["repo"], "comunidad/Otro-2-Mini-8bit");
        let suyos: Vec<_> = versiones
            .iter()
            .map(|v| v["instalado"].as_str().unwrap_or_default())
            .collect();
        assert_eq!(suyos, ["tal-5-nano-95b", "cual4-35b-a3b"]);
    }
}
