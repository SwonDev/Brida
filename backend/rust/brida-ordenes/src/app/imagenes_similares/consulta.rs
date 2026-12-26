//! La consulta válida de `imagenes-similares`: `_puede_cargar`, `indexar` y la puntuación de
//! `buscar`.
//!
//! Todo lo que puede derivar se decide antes de escribir en el índice: las peticiones al servicio
//! (los lotes de `indexar` y luego la consulta, en el orden del original) van primero, y el índice se
//! escribe después con las mismas sentencias y transacciones que el original.

use std::cmp::Ordering;
use std::collections::HashSet;
use std::time::{Duration, Instant};

use brida_nucleo::estado::Fallo;
use brida_nucleo::{RutasBrida, json_py};
use serde_json::Value;

use super::fuentes::{self, Candidata};
use super::indice::{Indice, Nueva};
use super::servicio::{Salud, Servicio, suma};
use super::{AMBITOS, Campos, LIMITE, UMBRAL, objeto, salida, url};

/// `LOTE` y `PRESUPUESTO_S` de `indexar`.
const LOTE: usize = 16;
const PRESUPUESTO: Duration = Duration::from_secs(15);

/// Lo que se pide al servicio para la consulta.
pub(super) enum Entrada {
    /// `{"text": "task: search result | query: …"}`.
    Texto(String),
    /// `{"image": realpath(ruta)}`.
    Imagen(String),
}

/// La consulta ya validada y su descripción (`{tipo: valor}`).
pub(super) struct Consulta {
    pub(super) tipo: &'static str,
    pub(super) valor: String,
    pub(super) entrada: Entrada,
}

impl Entrada {
    fn json(&self) -> Value {
        match self {
            Self::Texto(texto) => objeto([("text", Value::from(texto.as_str()))]),
            Self::Imagen(ruta) => objeto([("image", Value::from(ruta.as_str()))]),
        }
    }
}

/// Lo que devuelve `indexar`.
struct Indexado {
    indexadas: i64,
    nuevas: usize,
    pendientes: usize,
}

/// El resto de `buscar(datos)` con la consulta válida.
pub(super) fn responder(
    rutas: &RutasBrida,
    datos: &Campos,
    consulta: &Consulta,
) -> Result<Campos, Fallo> {
    let ambitos: Vec<&str> = match datos.get("ambitos") {
        Some(Value::Array(lista)) => lista.iter().filter_map(Value::as_str).collect(),
        _ => AMBITOS.to_vec(),
    };
    let limite = datos
        .get("limite")
        .and_then(Value::as_i64)
        .unwrap_or(LIMITE);
    let umbral = datos
        .get("umbral")
        .and_then(Value::as_f64)
        .unwrap_or(UMBRAL);
    let descripcion = objeto([(consulta.tipo, Value::from(consulta.valor.as_str()))]);
    let servicio = Servicio { url: url(rutas) };
    if let Salud::NoResponde = servicio.salud()? {
        let motivo = format!(
            "la búsqueda por significado ({}) no responde",
            url(rutas).strip_prefix("http://").unwrap_or(url(rutas))
        );
        let error = objeto([
            ("codigo", Value::from("servicio")),
            ("mensaje", Value::from(motivo)),
        ]);
        return Ok(salida(
            rutas,
            "aplazado",
            [("consulta", descripcion), ("error", error)],
        ));
    }
    let mut indice = Indice::abrir(rutas)?;
    let (indexado, vector_consulta) =
        indexar(&mut indice, rutas, &ambitos, &servicio, &consulta.entrada)?;
    let estado = [
        ("consulta", descripcion),
        ("indexadas", Value::from(indexado.indexadas)),
        ("nuevas", Value::from(indexado.nuevas)),
        ("pendientes", Value::from(indexado.pendientes)),
    ];
    let Some(vector_consulta) = vector_consulta else {
        let error = objeto([
            ("codigo", Value::from("servicio")),
            (
                "mensaje",
                Value::from("la búsqueda por significado no pudo hacer la consulta"),
            ),
        ]);
        let [descripcion, indexadas, nuevas, pendientes] = estado;
        return Ok(salida(
            rutas,
            "error",
            [descripcion, indexadas, nuevas, pendientes, ("error", error)],
        ));
    };
    let filas = indice.filas(&ambitos)?;
    drop(indice);
    let propia = match &consulta.entrada {
        Entrada::Imagen(ruta) => Some(ruta.as_str()),
        Entrada::Texto(_) => None,
    };
    let mut puntos = Vec::new();
    for fila in filas {
        // La propia imagen no es un resultado.
        if propia.is_some_and(|p| rutas.entorno().real(&fila.ruta) == p) {
            continue;
        }
        let similitud = suma(
            vector_consulta
                .iter()
                .zip(&fila.vector)
                .map(|(a, b)| f64::from(*a) * f64::from(*b)),
        );
        if similitud >= umbral {
            puntos.push((json_py::redondear(similitud, 4), fila));
        }
    }
    // `sort(key=lambda p: -p["similitud"])`: estable, de mayor a menor.
    puntos.sort_by(|a, b| b.0.partial_cmp(&a.0).unwrap_or(Ordering::Equal));
    let resultados: Vec<Value> = puntos
        .into_iter()
        .take(usize::try_from(limite).unwrap_or(usize::MAX))
        .map(|(similitud, fila)| {
            objeto([
                ("ambito", Value::from(fila.ambito)),
                ("ruta", Value::from(fila.ruta)),
                ("clave", fila.clave.map_or(Value::Null, Value::from)),
                ("job_id", fila.job_id.map_or(Value::Null, Value::from)),
                ("tipo", fila.tipo.map_or(Value::Null, Value::from)),
                ("similitud", Value::from(similitud)),
            ])
        })
        .collect();
    let [descripcion, indexadas, nuevas, pendientes] = estado;
    let resultados = ("resultados", Value::Array(resultados));
    Ok(salida(
        rutas,
        "ok",
        [descripcion, resultados, indexadas, nuevas, pendientes],
    ))
}

/// `indexar(ambitos)` y el vector de la consulta. Las peticiones van en el orden del original (los
/// lotes y después la consulta); el índice se escribe cuando ya no puede derivar nada.
fn indexar(
    indice: &mut Indice,
    rutas: &RutasBrida,
    ambitos: &[&str],
    servicio: &Servicio<'_>,
    consulta: &Entrada,
) -> Result<(Indexado, Option<Vec<f32>>), Fallo> {
    let fin = Instant::now() + PRESUPUESTO;
    let candidatas = fuentes::candidatas(rutas, ambitos)?;
    let vistas = indice.vistas(ambitos)?;
    let actuales: HashSet<&str> = candidatas.iter().map(|c| c.ruta.as_str()).collect();
    let mut borrar: Vec<String> = vistas
        .keys()
        .filter(|r| !actuales.contains(r.as_str()))
        .cloned()
        .collect();
    borrar.sort_unstable();
    let por_hacer: Vec<(&Candidata, String)> = candidatas
        .iter()
        .filter_map(|c| {
            let firma = fuentes::firma(&c.ruta)?;
            (vistas.get(&c.ruta) != Some(&firma)).then_some((c, firma))
        })
        .collect();
    let mut lotes: Vec<Vec<Nueva<'_>>> = Vec::new();
    let mut hechas = 0_usize;
    for trozo in por_hacer.chunks(LOTE) {
        if Instant::now() >= fin {
            break;
        }
        let lote: Vec<&(&Candidata, String)> = trozo
            .iter()
            .filter(|(c, _)| fuentes::es_imagen(&c.ruta))
            .collect();
        let vectores = if lote.is_empty() {
            Vec::new()
        } else {
            let entradas: Vec<Value> = lote
                .iter()
                .map(|(c, _)| objeto([("image", Value::from(c.ruta.as_str()))]))
                .collect();
            servicio.vectores(&entradas)?
        };
        hechas += lote.len();
        lotes.push(
            lote.into_iter()
                .zip(vectores)
                .map(|((c, firma), vector)| Nueva {
                    ruta: &c.ruta,
                    ambito: c.ambito,
                    firma,
                    job_id: c.job_id.as_deref(),
                    tipo: c.tipo.as_deref(),
                    clave: c.clave.as_deref(),
                    vector,
                })
                .collect(),
        );
    }
    let pendientes = por_hacer.len().saturating_sub(hechas);
    let consultado = servicio
        .vectores(std::slice::from_ref(&consulta.json()))?
        .into_iter()
        .next()
        .flatten();
    indice.escribir(&borrar, &lotes)?;
    let indexado = Indexado {
        indexadas: indice.contar()?,
        nuevas: hechas,
        pendientes,
    };
    Ok((indexado, consultado))
}
