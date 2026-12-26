//! El ámbito «artefactos» (`_buscar_con_artefactos`): la consulta va al índice de las salidas
//! generadas (`artefactos consultar`) con su estado (`artefactos estado`).
//!
//! Solo, su ranking sale tal cual con las facetas de la consulta. Con otros ámbitos, la búsqueda de
//! esos ámbitos corre primero, como en el original, y los dos rankings se unen por puntuación. La
//! búsqueda de los demás ámbitos se hace justo antes de la petición de la consulta de artefactos:
//! todo lo que puede derivar en los dos lados se comprueba antes de la primera petición.

use std::cmp::Ordering;

use brida_nucleo::RutasBrida;
use brida_nucleo::estado::Fallo;
use brida_nucleo::json_py;
use serde_json::{Map, Value};

use super::super::artefactos::{consultar_tras, estado};
use super::{
    Entrada, analisis, entrada_invalida, puntuacion, recortar, resolver, salida_base, salida_error,
    unir_facetas, validar,
};
use crate::app::facetas::{Analisis, etiquetas_de};

/// El nombre del ámbito.
pub(super) const AMBITO: &str = "artefactos";

/// `_buscar_con_artefactos(consulta, ambitos, limite, filtros, directorio)`.
pub(super) fn buscar(rutas: &RutasBrida, e: &Entrada) -> Result<Map<String, Value>, Fallo> {
    let restantes: Vec<&str> = e
        .ambitos
        .iter()
        .map(String::as_str)
        .filter(|a| *a != AMBITO)
        .collect();
    let base = if restantes.is_empty() {
        None
    } else {
        // Un ámbito que no se lee aquí deriva al leer los documentos, antes de cualquier petición.
        let restantes: Vec<String> = restantes.into_iter().map(str::to_owned).collect();
        // El original vuelve a validar la entrada de los demás ámbitos.
        let mut datos = Map::new();
        datos.insert("consulta".into(), Value::from(e.consulta.as_str()));
        datos.insert("ambitos".into(), Value::from(restantes.clone()));
        datos.insert("limite".into(), Value::from(e.limite));
        if !e.filtros.is_empty() {
            datos.insert("filtros".into(), Value::Object(e.filtros.clone()));
        }
        if restantes.iter().any(|a| a == "conversaciones") {
            let directorio = e.directorio.as_deref().map_or(Value::Null, Value::from);
            datos.insert("directorio_conversaciones".into(), directorio);
        }
        let Some(entrada) = validar(&Value::Object(datos))? else {
            return Ok(entrada_invalida());
        };
        Some(entrada)
    };
    // Solo, la consulta se analiza antes de nada: la respuesta la necesita.
    let analisis = if base.is_none() {
        Some(analisis(e)?)
    } else {
        None
    };

    // Lo que lanza en `estado` o `consultar` lo recoge el original como un fallo del servicio:
    // eso lo resuelve él.
    let estado_indice = estado(rutas)
        .map_err(|_| Fallo::Original)?
        .remove("estado_indice")
        .unwrap_or(Value::Null);
    let mut consulta = Map::new();
    consulta.insert("texto".into(), Value::from(e.consulta.as_str()));
    let mut datos = Map::new();
    datos.insert("consulta".into(), Value::Object(consulta));
    datos.insert("limite".into(), Value::from(e.limite));
    let (respuesta, base) = consultar_tras(rutas, &datos, || {
        base.as_ref().map(|b| resolver(rutas, b)).transpose()
    })
    .map_err(|_| Fallo::Original)?;

    // Los errores de la consulta llevan siempre código y mensaje: los valores de reserva del
    // original (`servicio`, «la búsqueda de archivos falló») no hacen falta.
    if respuesta.get("estado").and_then(Value::as_str) == Some("error") {
        let campo = |clave: &str| {
            let error = respuesta.get("error").and_then(|e| e.get(clave));
            error.and_then(Value::as_str).unwrap_or_default()
        };
        return Ok(salida_error(campo("codigo"), campo("mensaje")));
    }
    let filas = respuesta
        .get("resultados")
        .and_then(Value::as_array)
        .map_or(&[][..], Vec::as_slice)
        .iter()
        .map(resultado)
        .collect::<Vec<_>>();
    let aviso = aviso(&estado_indice, &filas);

    if let Some(base) = base {
        return unir(base, filas, aviso, e.limite);
    }
    sola(e, analisis.ok_or(Fallo::Original)?, filas, aviso)
}

/// El ámbito solo: el ranking de los artefactos con las facetas y el texto libre de la consulta.
fn sola(
    e: &Entrada,
    analisis: Analisis,
    filas: Vec<Value>,
    aviso: Option<String>,
) -> Result<Map<String, Value>, Fallo> {
    let facetas = unir_facetas(&analisis.facetas, &e.filtros);
    let lista = |l: Vec<String>| Value::Array(l.into_iter().map(Value::from).collect());
    let mut salida = salida_base();
    let modo = if filas.is_empty() {
        "texto"
    } else {
        "semantico"
    };
    salida.insert("modo".into(), Value::from(modo));
    salida.insert("aviso".into(), aviso.map_or(Value::Null, Value::from));
    salida.insert("recuentos".into(), Value::Object(recuentos(&filas)?));
    salida.insert("resultados".into(), Value::Array(filas));
    salida.insert("facetas".into(), lista(etiquetas_de(&facetas)));
    salida.insert("avisos".into(), lista(analisis.avisos));
    salida.insert("facetas_filtros".into(), Value::Object(facetas));
    let libre = recortar(&analisis.texto_libre);
    let libre = if libre.is_empty() { &e.consulta } else { libre };
    salida.insert("texto_libre".into(), Value::from(libre));
    Ok(salida)
}

/// La búsqueda mixta: los dos rankings unidos por puntuación (con el id para desempatar), el
/// límite, los recuentos de lo que queda y el aviso de los artefactos tras el de la base.
fn unir(
    mut salida: Map<String, Value>,
    filas: Vec<Value>,
    aviso: Option<String>,
    limite: usize,
) -> Result<Map<String, Value>, Fallo> {
    // `get_mut` y no `remove`: la salida conserva el orden de sus claves.
    let Some(Value::Array(mut resultados)) = salida.get_mut("resultados").map(Value::take) else {
        return Err(Fallo::Original);
    };
    resultados.extend(filas);
    // Orden estable por `(-puntuación, id)`.
    resultados.sort_by(|a, b| {
        let (pa, ia) = clave(a);
        let (pb, ib) = clave(b);
        pb.partial_cmp(&pa)
            .unwrap_or(Ordering::Equal)
            .then_with(|| ia.cmp(ib))
    });
    resultados.truncate(limite);
    salida.insert("recuentos".into(), Value::Object(recuentos(&resultados)?));
    salida.insert("resultados".into(), Value::Array(resultados));
    if let Some(aviso) = aviso {
        let unido = match salida.get("aviso") {
            // El aviso de la base es nulo o un texto con contenido.
            Some(Value::String(base)) => format!("{base} {aviso}"),
            _ => aviso,
        };
        salida.insert("aviso".into(), Value::from(unido));
    }
    Ok(salida)
}

/// La puntuación y el id de un resultado. Los dos rankings los escriben siempre: un número y un
/// texto.
fn clave(fila: &Value) -> (f64, &str) {
    let puntos = fila.get("puntuacion").and_then(Value::as_f64);
    let id = fila.get("id").and_then(Value::as_str);
    (puntos.unwrap_or_default(), id.unwrap_or_default())
}

/// `_recuentos` sobre los resultados: su id y sus facetas.
fn recuentos(filas: &[Value]) -> Result<Map<String, Value>, Fallo> {
    puntuacion::recuentos(filas.iter().map(|fila| {
        let facetas = fila.get("facetas").and_then(Value::as_object);
        (clave(fila).1, facetas)
    }))
}

/// `_aviso_artefactos(estado, resultados)`. Un estado vacío o nulo cuenta como `fallido`.
fn aviso(estado_indice: &Value, filas: &[Value]) -> Option<String> {
    let estado = if json_py::verdadero(Some(estado_indice)) {
        estado_indice.as_str()
    } else {
        Some("fallido")
    };
    match estado {
        Some(e @ ("sin_indice" | "fallido")) => {
            Some(format!("El índice de archivos no está listo ({e})"))
        }
        _ if filas.is_empty() => Some("Ningún archivo coincide con la búsqueda".to_owned()),
        _ => None,
    }
}

/// `_resultado_artefactos(r)`: el resultado del índice en el contrato de la búsqueda. La consulta
/// de artefactos escribe el id, la ruta y el prompt como textos (el prompt, o nulo) y la
/// puntuación como un número.
fn resultado(r: &Value) -> Value {
    let texto = |clave: &str| r.get(clave).and_then(Value::as_str).unwrap_or_default();
    let ruta_logica = texto("ruta_logica");
    let prompt = texto("prompt");
    let id = match texto("id") {
        "" => ruta_logica,
        id => id,
    };
    let base = ruta_logica.rsplit('/').next().unwrap_or_default();
    let titulo = [base, ruta_logica]
        .into_iter()
        .find(|t| !t.is_empty())
        .unwrap_or("artefacto");
    let puntos = r.get("score").and_then(Value::as_f64).unwrap_or_default();
    let mut facetas = Map::new();
    for clave in ["modalidad", "proyecto"] {
        if let Some(valor) = r
            .get(clave)
            .and_then(Value::as_str)
            .filter(|v| !v.is_empty())
        {
            facetas.insert(clave.into(), Value::from(valor));
        }
    }
    let fila: Map<String, Value> = [
        ("id", Value::from(id)),
        ("ambito", Value::from(AMBITO)),
        ("ambitos", Value::Array(vec![Value::from(AMBITO)])),
        ("titulo", Value::from(titulo)),
        // Ya viene redondeada a 4 decimales.
        ("puntuacion", Value::from(puntos)),
        ("procedencia", Value::from(ruta_logica)),
        (
            "fragmento",
            Value::from(puntuacion::fragmento(if prompt.is_empty() {
                ruta_logica
            } else {
                prompt
            })),
        ),
        ("facetas", Value::Object(facetas)),
    ]
    .into_iter()
    .map(|(k, v)| (k.to_owned(), v))
    .collect();
    Value::Object(fila)
}

#[cfg(test)]
mod pruebas {
    use super::*;
    use serde_json::json;

    #[test]
    fn el_resultado_sigue_a_python() {
        let fila = resultado(&json!({"id": "", "ruta_logica": "r1/a.png", "prompt": null,
            "score": 0.1235, "modalidad": "imagen", "proyecto": ""}));
        assert_eq!(
            fila,
            json!({"id": "r1/a.png", "ambito": "artefactos", "ambitos": ["artefactos"],
                "titulo": "a.png", "puntuacion": 0.1235, "procedencia": "r1/a.png",
                "fragmento": "r1/a.png", "facetas": {"modalidad": "imagen"}})
        );
        let vacia = resultado(&json!({"ruta_logica": "", "score": 0}));
        assert_eq!(vacia["titulo"], "artefacto");
        assert_eq!(vacia["puntuacion"], 0.0);
        assert_eq!(resultado(&json!({"ruta_logica": "r/"}))["titulo"], "r/");
    }

    #[test]
    fn el_aviso_sigue_a_python() {
        assert_eq!(
            aviso(&json!(""), &[json!({})]).as_deref(),
            Some("El índice de archivos no está listo (fallido)")
        );
        assert_eq!(
            aviso(&json!("sin_indice"), &[]).as_deref(),
            Some("El índice de archivos no está listo (sin_indice)")
        );
        assert_eq!(
            aviso(&json!(5), &[]).as_deref(),
            Some("Ningún archivo coincide con la búsqueda")
        );
        assert_eq!(aviso(&json!("listo"), &[json!({})]), None);
    }
}
