//! `senales.adjuntar`: las señales con peso y frescura de cada candidato, calculadas al leer y sin
//! red con lo que ya hay en caché (la tendencia de Hugging Face del último refresco, la actividad
//! del motor según `motores-descubrir`, las menciones de `novedades-x` y los resultados
//! autodeclarados del Hub).
//!
//! Lo que en el original lanzaría (una forma que no recorre, una clave que falta, tipos que no se
//! comparan) se deriva, igual que lo que solo él trata igual: números que no caben en un `f64` o
//! los `int()` de un texto.

use std::cmp::Ordering;

use brida_nucleo::cantidades;
use brida_nucleo::estado::Fallo;
use brida_nucleo::json_py::{redondear, verdadero};
use jiff::Timestamp;
use serde_json::{Map, Value, json};

use super::familia;
use super::fechas::{fecha, iso_local, segundos};
use crate::py;

/// `DIAS_ANTIGUA`.
const DIAS_ANTIGUA: f64 = 30.0;
/// `DIAS_RELEASE`.
const DIAS_RELEASE: f64 = 30.0;
/// `DIAS_X`.
const DIAS_X: f64 = 7.0;
/// El mayor entero que un `f64` guarda sin perder nada.
const EXACTO: f64 = 9_007_199_254_740_992.0;

/// `PESOS_REGLA`, en su orden.
const PESOS_REGLA: [(&str, &str); 5] = [
    (
        "hf",
        "trendingScore del candidato entre el máximo de los candidatos del mismo refresco (0-1); sin \
         trendingScore, 0,5 × likes/máximo de likes",
    ),
    (
        "release",
        "última actividad (push) del repo del motor del candidato en motores-descubrir: 1 el mismo día, \
         decae linealmente hasta 0 a los 30 días; sin entrada del motor, no se emite",
    ),
    (
        "x",
        "menciones en novedades-x del modelo (su familia o un prefijo de su nombre de al menos dos \
         segmentos y 8 letras): cada una vale 1 − edad/7 días y el peso es 1 − e^(−suma): satura, no es \
         un recuento",
    ),
    (
        "leaderboard",
        "resultados autodeclarados en el Hub (.eval_results del repo o de su modelo base; `verified` dice \
         si el Hub los verificó). Por cada benchmark y tarea que comparte con otros candidatos del mismo \
         refresco (por repo evaluado distinto: las cuantizaciones de un mismo base cuentan una vez): \
         (n − puesto) / (n − 1), con el mayor valor primero; el peso es la media. Sin benchmark \
         compartido, peso fijo 0,1 (solo indica que hay resultados). Sin resultados, no se emite",
    ),
    (
        "frescura",
        "una señal con fecha de hace más de 30 días es «antigua»; sin fecha, «sin_dato»",
    ),
];

/// Lo que viene de las cachés de `motores-descubrir` y `novedades-x`.
pub(super) struct Caches<'a> {
    pub(super) motores: &'a Map<String, Value>,
    pub(super) x: &'a Map<String, Value>,
    pub(super) registro: &'a Map<String, Value>,
}

/// Un número de Python que se opera igual como `f64` (sin booleanos ni enteros enormes).
fn real(valor: &Value) -> Option<f64> {
    match valor {
        Value::Number(n) => n.as_f64().filter(|f| n.is_f64() || f.abs() <= EXACTO),
        _ => None,
    }
}

/// `x or 0` de un número; `Err(Original)` si es otra cosa verdadera.
fn real_o_cero(valor: Option<&Value>) -> Result<f64, Fallo> {
    if verdadero(valor) {
        valor.and_then(real).ok_or(Fallo::Original)
    } else {
        Ok(0.0)
    }
}

/// `int(x)` de un número (`Err(Original)` para textos, booleanos y lo que no cabe).
#[expect(
    clippy::as_conversions,
    clippy::cast_possible_truncation,
    reason = "se comprueba antes que el real truncado cabe en un i64"
)]
fn entero(valor: Option<&Value>) -> Result<i64, Fallo> {
    match valor {
        Some(Value::Number(n)) if n.is_i64() => n.as_i64().ok_or(Fallo::Original),
        Some(Value::Number(n)) if n.is_f64() => n
            .as_f64()
            .filter(|f| f.is_finite() && f.abs() < 9.2e18)
            .map(|f| f.trunc() as i64)
            .ok_or(Fallo::Original),
        _ => Err(Fallo::Original),
    }
}

fn en_memoria(valor: Option<&Value>) -> Result<String, Fallo> {
    let gib = valor.and_then(Value::as_f64).ok_or(Fallo::Original)?;
    Ok(cantidades::memoria(gib, "es"))
}

/// `_num(x, decimales)`: con coma decimal.
fn num(valor: Option<&Value>, decimales: usize) -> Result<String, Fallo> {
    let x = match valor {
        Some(Value::Number(n)) => n.as_f64().ok_or(Fallo::Original)?,
        _ => return Err(Fallo::Original),
    };
    Ok(con_coma(x, decimales))
}

fn con_coma(x: f64, decimales: usize) -> String {
    format!("{x:.decimales$}").replace('.', ",")
}

/// `str(x or defecto)`.
fn texto_o(valor: Option<&Value>, defecto: &str) -> String {
    if verdadero(valor) {
        py::texto_de(valor)
    } else {
        defecto.to_owned()
    }
}

fn corto(texto: &str, n: usize) -> String {
    texto.chars().take(n).collect()
}

/// `_plano(texto)`.
fn plano(texto: &str) -> String {
    texto
        .to_lowercase()
        .chars()
        .filter(|c| c.is_ascii_lowercase() || c.is_ascii_digit())
        .collect()
}

/// `_claves(repo)`: el nombre sin organización por prefijos de al menos dos segmentos y su
/// familia, sin separadores y con 8 letras o más.
fn claves(repo: &str) -> Vec<String> {
    let nombre = repo.rsplit('/').next().unwrap_or_default();
    let partes: Vec<&str> = nombre
        .split(|c: char| matches!(c, '-' | '_' | '.') || py::espacio(c))
        .filter(|p| !p.is_empty())
        .collect();
    let mut claves: Vec<String> = (2..=partes.len())
        .map(|n| plano(&partes[..n].concat()))
        .collect();
    claves.push(plano(&familia(repo)));
    claves.retain(|k| k.len() >= 8);
    claves
}

/// Edad en días de una fecha, sin negativos (`_edad_dias`).
fn edad_dias(valor: Option<&Value>, ahora: Timestamp) -> Result<Option<f64>, Fallo> {
    // `max(0.0, x)` nunca da `-0.0`.
    Ok(fecha(valor)?.map(|d| {
        let dias = segundos(d, ahora) / 86_400.0;
        if dias > 0.0 { dias } else { 0.0 }
    }))
}

/// `_senal(...)`.
#[expect(
    clippy::too_many_arguments,
    reason = "es la firma de `_senal` del original, campo por campo"
)]
fn senal(
    fuente: &str,
    peso: f64,
    modalidad: &str,
    fecha_senal: Option<&Value>,
    procedencia: String,
    enlace: Value,
    resumen: String,
    ahora: Timestamp,
) -> Result<Value, Fallo> {
    let edad = edad_dias(fecha_senal, ahora)?;
    let frescura = match edad {
        None => "sin_dato",
        Some(e) if e > DIAS_ANTIGUA => "antigua",
        Some(_) => "fresca",
    };
    let mut s = Map::new();
    for (clave, valor) in [
        ("fuente", Value::from(fuente)),
        ("peso", Value::from(redondear(peso.clamp(0.0, 1.0), 3))),
        ("modalidad", Value::from(modalidad)),
        ("fecha", fecha_senal.cloned().unwrap_or(Value::Null)),
        ("edad_dias", edad.map(|e| redondear(e, 1)).into()),
        ("frescura", Value::from(frescura)),
        ("procedencia", Value::from(procedencia)),
        ("enlace", enlace),
        ("resumen", Value::from(resumen)),
    ] {
        s.insert(clave.to_owned(), valor);
    }
    Ok(Value::Object(s))
}

/// Un objeto o, si es falso, ninguno (`x or {}`); `Err(Original)` si es otra cosa verdadera.
fn objeto_o_nada(valor: Option<&Value>) -> Result<Option<&Map<String, Value>>, Fallo> {
    match valor {
        Some(Value::Object(m)) => Ok(Some(m)),
        v if !verdadero(v) => Ok(None),
        _ => Err(Fallo::Original),
    }
}

/// `x or []` de algo que se recorre como lista; `Err(Original)` si no.
fn lista_o_nada(valor: Option<&Value>) -> Result<&[Value], Fallo> {
    match valor {
        Some(Value::Array(l)) => Ok(l),
        v if !verdadero(v) => Ok(&[]),
        _ => Err(Fallo::Original),
    }
}

/// `adjuntar(datos)`: una copia de las recomendaciones con `candidatos[].senales`, `frescura` por
/// fuente y `pesos_regla`.
pub(super) fn adjuntar(
    datos: Map<String, Value>,
    caches: &Caches<'_>,
    ahora: Timestamp,
) -> Result<Map<String, Value>, Fallo> {
    let mut res = datos;
    let mut cands: Vec<Map<String, Value>> = Vec::new();
    for c in lista_o_nada(res.get("candidatos"))? {
        let Value::Object(c) = c else {
            return Err(Fallo::Original);
        };
        cands.push(c.clone());
    }
    let mut tendencias = Vec::new();
    let mut likes = Vec::new();
    for c in &cands {
        let t = objeto_o_nada(c.get("tendencia_hf"))?;
        tendencias.push(real_o_cero(t.and_then(|t| t.get("trending_score")))?);
        likes.push(real_o_cero(t.and_then(|t| t.get("likes")))?);
    }
    // `max(lista or [0])`: los valores son números sin NaN.
    let maximo = |v: &[f64]| v.iter().copied().reduce(f64::max).unwrap_or(0.0);
    let (max_t, max_l) = (maximo(&tendencias), maximo(&likes));
    let mut novedades = Vec::new();
    for n in lista_o_nada(caches.motores.get("novedades"))? {
        let Value::Object(n) = n else {
            return Err(Fallo::Original);
        };
        if verdadero(n.get("repo")) {
            novedades.push(n);
        }
    }
    let items: Vec<&Map<String, Value>> = match caches.x.get("items") {
        Some(Value::Array(l)) => l.iter().filter_map(Value::as_object).collect(),
        Some(Value::Object(_) | Value::String(_)) => Vec::new(),
        v if !verdadero(v) => Vec::new(),
        _ => return Err(Fallo::Original),
    };
    let fecha_res = res.get("fecha").cloned();
    let mut con_senales = Vec::with_capacity(cands.len());
    for i in 0..cands.len() {
        let c = &cands[i];
        let modalidad = if verdadero(c.get("vision")) {
            "multimodal"
        } else {
            "texto"
        };
        let Some(Value::String(repo)) = c.get("repo") else {
            return Err(Fallo::Original);
        };
        let mut senales = Vec::new();
        if let Some(t) = objeto_o_nada(c.get("tendencia_hf"))?.filter(|t| !t.is_empty()) {
            let maximos = (max_t, max_l);
            senales.push(tendencia(
                t,
                repo,
                maximos,
                fecha_res.as_ref(),
                modalidad,
                ahora,
            )?);
        }
        if let Some(s) = release(c, &novedades, caches.registro, modalidad, ahora)? {
            senales.push(s);
        }
        if let Some(s) = menciones(repo, &items, modalidad, ahora)? {
            senales.push(s);
        }
        if let Some(s) = leaderboard(c, &cands, modalidad, ahora)? {
            senales.push(s);
        }
        con_senales.push(senales);
    }
    let mut finales = Vec::with_capacity(cands.len());
    for (mut c, senales) in cands.into_iter().zip(con_senales) {
        c.insert("senales".to_owned(), Value::Array(senales));
        c.entry("a_32k").or_insert(Value::Null);
        c.entry("evaluaciones").or_insert(Value::Null);
        let por_que = por_que(&c)?;
        c.insert("por_que".to_owned(), Value::from(por_que));
        finales.push(Value::Object(c));
    }
    res.insert("candidatos".to_owned(), Value::Array(finales));
    let fuente = |capturado: Value| -> Result<Value, Fallo> {
        let edad = fecha(Some(&capturado))?.map(|d| redondear(segundos(d, ahora) / 3600.0, 1));
        Ok(json!({"capturado": capturado, "edad_h": edad}))
    };
    let frescura = json!({
        "hf": fuente(fecha_res.unwrap_or(Value::Null))?,
        "release": fuente(iso_local(caches.motores.get("ts"))?)?,
        "x": fuente(iso_local(caches.x.get("ts"))?)?,
    });
    res.insert("frescura".to_owned(), frescura);
    res.insert(
        "pesos_regla".to_owned(),
        Value::Object(
            PESOS_REGLA
                .iter()
                .map(|(k, v)| ((*k).to_owned(), Value::from(*v)))
                .collect(),
        ),
    );
    Ok(res)
}

/// La señal `hf`: la tendencia del candidato frente a la mayor del mismo refresco.
fn tendencia(
    t: &Map<String, Value>,
    repo: &str,
    (max_t, max_l): (f64, f64),
    fecha_res: Option<&Value>,
    modalidad: &str,
    ahora: Timestamp,
) -> Result<Value, Fallo> {
    let peso = if max_t != 0.0 {
        real_o_cero(t.get("trending_score"))? / max_t
    } else if max_l != 0.0 {
        0.5 * real_o_cero(t.get("likes"))? / max_l
    } else {
        0.0
    };
    senal(
        "hf",
        peso,
        modalidad,
        fecha_res,
        format!(
            "Hugging Face, refresco de recomendaciones del {}",
            py::texto_de(fecha_res)
        ),
        json!(format!("https://huggingface.co/{repo}")),
        format!(
            "trendingScore {}, {} likes; repo modificado {}",
            py::texto_de(t.get("trending_score")),
            py::texto_de(t.get("likes")),
            corto(&texto_o(t.get("modificado"), "sin fecha"), 10)
        ),
        ahora,
    )
}

/// La señal `release`: la actividad más reciente del repo del motor del candidato.
fn release(
    c: &Map<String, Value>,
    novedades: &[&Map<String, Value>],
    registro: &Map<String, Value>,
    modalidad: &str,
    ahora: Timestamp,
) -> Result<Option<Value>, Fallo> {
    // `reg.get(c.get("motor") or "")`: una lista o un objeto verdaderos no se pueden buscar.
    let motor = c.get("motor");
    let entrada = if verdadero(motor) {
        match motor {
            Some(Value::String(m)) => registro.get(m),
            Some(Value::Array(_) | Value::Object(_)) => return Err(Fallo::Original),
            _ => None,
        }
    } else {
        registro.get("")
    };
    let origen = objeto_o_nada(entrada)?
        .map(|e| objeto_o_nada(e.get("origen")))
        .transpose()?
        .flatten();
    let repo_motor = texto_o(origen.and_then(|o| o.get("repo")), "").to_lowercase();
    if repo_motor.is_empty() {
        return Ok(None);
    }
    let clave = |n: &Map<String, Value>| {
        let v = if verdadero(n.get("actualizado")) {
            n.get("actualizado")
        } else {
            n.get("fecha")
        };
        texto_o(v, "")
    };
    let mut rel: Vec<&Map<String, Value>> = novedades
        .iter()
        .copied()
        .filter(|n| py::texto_de(n.get("repo")).to_lowercase() == repo_motor)
        .collect();
    // `sorted(…, reverse=True)` es estable: entre iguales manda el orden de llegada.
    rel.sort_by_key(|n| std::cmp::Reverse(clave(n)));
    let Some(n) = rel.first() else {
        return Ok(None);
    };
    let cuando = if verdadero(n.get("actualizado")) {
        n.get("actualizado")
    } else {
        n.get("fecha")
    };
    let peso = edad_dias(cuando, ahora)?.map_or(0.0, |e| 1.0 - e / DIAS_RELEASE);
    let nombre = if verdadero(n.get("nombre")) {
        py::texto_de(n.get("nombre"))
    } else {
        repo_motor.clone()
    };
    senal(
        "release",
        peso,
        modalidad,
        cuando,
        format!("motores-descubrir ({})", texto_o(n.get("fuente"), "GitHub")),
        n.get("enlace").cloned().unwrap_or(Value::Null),
        format!(
            "actividad del repo del motor {nombre}: {}",
            corto(&texto_o(n.get("resumen"), ""), 140)
        ),
        ahora,
    )
    .map(Some)
}

/// La señal `x`: las menciones del modelo en `novedades-x` de los últimos 7 días.
fn menciones(
    repo: &str,
    items: &[&Map<String, Value>],
    modalidad: &str,
    ahora: Timestamp,
) -> Result<Option<Value>, Fallo> {
    let claves = claves(repo);
    let mut vistas: Vec<(f64, &Map<String, Value>)> = Vec::new();
    for i in items {
        let texto = plano(&format!(
            "{} {}",
            texto_o(i.get("nombre"), ""),
            texto_o(i.get("resumen"), "")
        ));
        if !claves.is_empty()
            && claves.iter().any(|k| texto.contains(k.as_str()))
            && let Some(edad) = edad_dias(i.get("fecha"), ahora)?.filter(|e| *e <= DIAS_X)
        {
            vistas.push((edad, i));
        }
    }
    if vistas.is_empty() {
        return Ok(None);
    }
    vistas.sort_by(|a, b| a.0.partial_cmp(&b.0).unwrap_or(Ordering::Equal));
    let suma = vistas.iter().fold(0.0, |s, (e, _)| s + (1.0 - e / DIAS_X));
    let ultima = vistas[0].1;
    senal(
        "x",
        1.0 - (-suma).exp(),
        modalidad,
        ultima.get("fecha"),
        format!(
            "novedades-x ({})",
            texto_o(ultima.get("procedencia"), "agent-reach")
        ),
        ultima.get("enlace").cloned().unwrap_or(Value::Null),
        format!(
            "{} menciones en 7 días; la más reciente: {}",
            vistas.len(),
            corto(&texto_o(ultima.get("resumen"), ""), 160)
        ),
        ahora,
    )
    .map(|mut senal| {
        if let Some(objeto) = senal.as_object_mut() {
            objeto.insert("menciones".to_owned(), Value::from(vistas.len()));
        }
        Some(senal)
    })
}

/// Un resultado de evaluación con las formas que el original compara sin sorpresas.
struct Resultado<'a> {
    dataset: &'a str,
    tarea: Option<&'a str>,
    valor: f64,
    original: &'a Value,
    fecha: Option<&'a Value>,
}

/// `evaluaciones` de un candidato: `(repo evaluado, resultados)` si trae alguno.
/// Las evaluaciones de un candidato y sus resultados.
type Evaluadas<'a> = (&'a Map<String, Value>, Vec<Resultado<'a>>);
/// `tabla[(dataset, tarea)][repo evaluado]`, en orden de llegada.
type Tabla<'a> = Vec<((&'a str, Option<&'a str>), Vec<(&'a str, f64)>)>;

fn evaluaciones(c: &Map<String, Value>) -> Result<Option<Evaluadas<'_>>, Fallo> {
    let Some(Value::Object(ev)) = c.get("evaluaciones") else {
        return Ok(None);
    };
    if !verdadero(ev.get("resultados")) {
        return Ok(None);
    }
    let Some(Value::Array(lista)) = ev.get("resultados") else {
        return Err(Fallo::Original);
    };
    let mut resultados = Vec::new();
    for r in lista {
        let Value::Object(r) = r else {
            return Err(Fallo::Original);
        };
        let (Some(Value::String(dataset)), tarea, Some(original)) =
            (r.get("dataset"), r.get("tarea"), r.get("valor"))
        else {
            return Err(Fallo::Original);
        };
        let tarea = match tarea {
            None | Some(Value::Null) => None,
            Some(Value::String(t)) => Some(t.as_str()),
            Some(_) => return Err(Fallo::Original),
        };
        let fecha = r.get("fecha").filter(|f| verdadero(Some(f)));
        if fecha.is_some_and(|f| !f.is_string()) {
            return Err(Fallo::Original);
        }
        resultados.push(Resultado {
            dataset,
            tarea,
            valor: real(original).ok_or(Fallo::Original)?,
            original,
            fecha,
        });
    }
    Ok(Some((ev, resultados)))
}

/// `tabla[(dataset, tarea)][repo evaluado]` de todos los candidatos: el primer valor de cada repo.
fn tabla(cands: &[Map<String, Value>]) -> Result<Tabla<'_>, Fallo> {
    let mut tabla: Tabla<'_> = Vec::new();
    for otro in cands {
        let Some((oe, rs)) = evaluaciones(otro)? else {
            continue;
        };
        let Some(Value::String(repo)) = oe.get("repo") else {
            return Err(Fallo::Original);
        };
        for r in rs {
            let clave = (r.dataset, r.tarea);
            let pos = if let Some(p) = tabla.iter().position(|(k, _)| *k == clave) {
                p
            } else {
                tabla.push((clave, Vec::new()));
                tabla.len() - 1
            };
            if !tabla[pos].1.iter().any(|(rp, _)| *rp == repo.as_str()) {
                tabla[pos].1.push((repo.as_str(), r.valor));
            }
        }
    }
    Ok(tabla)
}

/// La señal `leaderboard`: el puesto del candidato en cada benchmark que comparte con otros.
fn leaderboard(
    c: &Map<String, Value>,
    cands: &[Map<String, Value>],
    modalidad: &str,
    ahora: Timestamp,
) -> Result<Option<Value>, Fallo> {
    let Some((ev, resultados)) = evaluaciones(c)? else {
        return Ok(None);
    };
    let tabla = tabla(cands)?;
    let Some(Value::String(repo)) = ev.get("repo") else {
        return Err(Fallo::Original);
    };
    let mut puestos: Vec<(f64, &Resultado<'_>, usize, usize)> = Vec::new();
    for r in &resultados {
        let valores = tabla
            .iter()
            .find(|(k, _)| *k == (r.dataset, r.tarea))
            .map_or_default(|(_, v)| v.as_slice());
        let Some(&(_, propio)) = valores.iter().find(|(rp, _)| *rp == repo.as_str()) else {
            continue;
        };
        if valores.len() < 2 {
            continue;
        }
        let mut orden: Vec<f64> = valores.iter().map(|(_, v)| *v).collect();
        orden.sort_by(|a, b| b.partial_cmp(a).unwrap_or(Ordering::Equal));
        // `orden.index(valor)`: la igualdad de Python, con -0.0 igual a 0.0.
        let puesto = orden
            .iter()
            .position(|v| v.partial_cmp(&propio) == Some(Ordering::Equal))
            .unwrap_or_default();
        let n = orden.len();
        #[expect(
            clippy::as_conversions,
            clippy::cast_precision_loss,
            reason = "cuenta candidatos: unos pocos"
        )]
        let fraccion = (n - 1 - puesto) as f64 / (n - 1) as f64;
        puestos.push((fraccion, r, puesto + 1, n));
    }
    let mut fechas: Vec<&str> = resultados
        .iter()
        .filter_map(|r| r.fecha.and_then(Value::as_str))
        .collect();
    fechas.sort_by(|a, b| b.cmp(a));
    let base = if verdadero(ev.get("propio")) {
        String::new()
    } else {
        format!(" (de su modelo base {repo})")
    };
    let ultimo = |d: &str| d.rsplit('/').next().unwrap_or_default().to_owned();
    let (peso, resumen) = if puestos.is_empty() {
        let r = &resultados[0];
        (
            0.1,
            format!(
                "{} resultados sin benchmark compartido con otros candidatos; p. ej. {} {}{base}",
                resultados.len(),
                ultimo(r.dataset),
                num(Some(r.original), 2)?
            ),
        )
    } else {
        puestos.sort_by(|a, b| b.0.partial_cmp(&a.0).unwrap_or(Ordering::Equal));
        #[expect(
            clippy::as_conversions,
            clippy::cast_precision_loss,
            reason = "cuenta resultados: unos pocos"
        )]
        let peso = puestos.iter().fold(0.0, |s, p| s + p.0) / puestos.len() as f64;
        let mut partes = Vec::new();
        for (_, r, puesto, n) in puestos.iter().take(3) {
            let tarea = r
                .tarea
                .filter(|t| !t.is_empty())
                .map_or_default(|t| format!("/{t}"));
            partes.push(format!(
                "{}{tarea} {}: {puesto}.º de {n}",
                ultimo(r.dataset),
                num(Some(r.original), 2)?
            ));
        }
        let mut resumen = partes.join("; ");
        resumen.push_str(&base);
        (peso, resumen)
    };
    let verificados = texto_o(ev.get("verificados"), "0");
    senal(
        "leaderboard",
        peso,
        modalidad,
        fechas.first().map(|f| Value::from(*f)).as_ref(),
        format!(
            "Hugging Face, resultados autodeclarados (.eval_results), {verificados} de {} verificados",
            resultados.len()
        ),
        json!(format!("https://huggingface.co/{repo}")),
        resumen,
        ahora,
    )
    .map(Some)
}

/// `_por_que(c)`: memoria a 32K y margen, tok/s y las dos señales de más peso.
fn por_que(c: &Map<String, Value>) -> Result<String, Fallo> {
    let mut partes: Vec<String> = Vec::new();
    let a = c
        .get("a_32k")
        .and_then(Value::as_object)
        .filter(|a| !a.is_empty());
    if let Some(a) = a {
        let k = entero(a.get("contexto"))?.div_euclid(1024);
        if verdadero(a.get("cabe")) {
            partes.push(format!(
                "cabe a {k}K con {} (margen {})",
                en_memoria(a.get("memoria_gib"))?,
                en_memoria(a.get("margen_gib"))?
            ));
        } else {
            partes.push(format!("no cabe a {k}K"));
        }
    } else if verdadero(c.get("contexto")) {
        partes.push(format!(
            "cabe con {}K de contexto",
            entero(c.get("contexto"))?.div_euclid(1024)
        ));
    }
    if verdadero(c.get("tok_s_ref")) && verdadero(c.get("profundidad_ref")) {
        partes.push(format!(
            "~{} tok/s a {}K",
            entero(c.get("tok_s_ref"))?,
            entero(c.get("profundidad_ref"))?.div_euclid(1024)
        ));
        if matches!(
            c.get("nivel").and_then(Value::as_str),
            Some("usable" | "lento")
        ) {
            partes.push("por debajo del objetivo de 10 tok/s".to_owned());
        }
    } else if verdadero(c.get("tok_s")) {
        partes.push(format!("~{} tok/s", entero(c.get("tok_s"))?));
    }
    let mut senales: Vec<(f64, &str)> =
        c.get("senales")
            .and_then(Value::as_array)
            .map_or_default(|l| {
                l.iter()
                    .filter_map(|s| Some((s.get("peso")?.as_f64()?, s.get("fuente")?.as_str()?)))
                    .collect()
            });
    senales.sort_by(|a, b| b.0.partial_cmp(&a.0).unwrap_or(Ordering::Equal));
    for (peso, fuente) in senales.into_iter().take(2) {
        if peso >= 0.2 {
            let nombre = match fuente {
                "hf" => "tendencia en HF",
                "release" => "motor con release reciente",
                "x" => "mencionado en X",
                "leaderboard" => "evaluaciones",
                otra => otra,
            };
            partes.push(format!("{nombre} ({})", con_coma(peso, 2)));
        }
    }
    if texto_o(c.get("motivo"), "").starts_with("otra versión") {
        partes.push("otra versión de un modelo que ya tienes".to_owned());
    }
    Ok(partes.join(" · "))
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn las_cifras_con_coma_como_el_formato_de_python() {
        // f"{x:.2f}" redondea el valor binario exacto con los empates al par.
        assert_eq!(con_coma(0.125, 2), "0,12");
        assert_eq!(con_coma(0.375, 2), "0,38");
        assert_eq!(con_coma(2.675, 2), "2,67");
        assert_eq!(con_coma(-0.04, 1), "-0,0");
        assert_eq!(con_coma(1e20, 1), "100000000000000000000,0");
    }

    #[test]
    fn las_claves_de_un_repo() {
        // Un conjunto en el original: «inkling2» y la familia salen dos veces.
        let mut k = claves("mlx-community/Inkling-2-Mini-oQ4e-mtp");
        k.sort();
        k.dedup();
        assert_eq!(
            k,
            vec![
                "inkling2",
                "inkling2mini",
                "inkling2minioq4e",
                "inkling2minioq4emtp"
            ]
        );
    }
}
