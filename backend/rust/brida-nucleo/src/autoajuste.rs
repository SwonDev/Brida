//! Lo que Brida aprendió del uso de cada modelo, al arrancar (`gestor_modelos/autoajuste.py`).
//!
//! `autoajustes.json` guarda por modelo la configuración de la que partió (`base`) y los `cambios`
//! vigentes. Decidirlos, juzgarlos y deshacerlos es de la pasada del vigilante, que corre en Python;
//! aquí solo se aplican, con las mismas condiciones.

use std::collections::BTreeSet;
use std::path::Path;

use serde_json::{Map, Value};

use crate::{RutasBrida, convivencia, memoria, util};

type Spec = Map<String, Value>;

/// `aplicar(ident, spec, fijados)`: la spec definitiva de `ident` con lo aprendido. No cambia si
/// arrancaría con otra base o si la persona fijó alguno de esos campos.
#[must_use]
pub fn aplicar(
    rutas: &RutasBrida,
    ident: &str,
    spec: &Spec,
    fijados: &BTreeSet<&'static str>,
) -> Spec {
    cambios(rutas, ident, spec, fijados).map_or_else(
        || spec.clone(),
        |cambios| {
            let mut nueva = spec.clone();
            nueva.extend(cambios);
            nueva
        },
    )
}

/// Los campos que cambian, o `None` si no hay nada que aplicar.
fn cambios(
    rutas: &RutasBrida,
    ident: &str,
    spec: &Spec,
    fijados: &BTreeSet<&'static str>,
) -> Option<Spec> {
    let datos = util::leer_json(Path::new(&rutas.estado("autoajustes.json")))?;
    let entrada = datos.get("modelos")?.get(ident)?;
    let base = entrada.get("base")?.as_object()?;
    let vigentes = entrada.get("cambios")?.as_object()?;
    if vigentes.keys().any(|c| fijados.contains(c.as_str()))
        || convivencia::configuracion(spec) != *base
    {
        return None;
    }
    let mut cambios = vigentes
        .iter()
        .map(|(campo, cambio)| Some((campo.clone(), cambio.get("valor")?.clone())))
        .collect::<Option<Spec>>()?;
    // Al atender a más hay que pedir el contexto de cada una: si no, el motor repartiría el que hay.
    if let Some(ranuras) = cambios.get("parallel_slots") {
        let antes = base.get("parallel_slots").and_then(Value::as_i64);
        if memoria::campo_tope(spec).is_none() && ranuras.as_i64()? > antes.unwrap_or(1) {
            cambios.insert("contexto_por_peticion".into(), true.into());
        }
    }
    Some(cambios)
}

#[cfg(test)]
mod pruebas {
    use super::*;
    use crate::apoyo_pruebas::{TempDir, rutas_prueba};
    use serde_json::json;

    fn spec(valor: &Value) -> Spec {
        valor.as_object().cloned().unwrap_or_default()
    }

    /// `original` con `cambios` aprendidos a partir de ella misma, arrancada como `pedida`.
    fn arranca(
        original: &Value,
        cambios: &Value,
        pedida: &Value,
        fijados: &[&'static str],
    ) -> Spec {
        let tmp = TempDir::nuevo("autoajuste");
        let rutas = rutas_prueba(&tmp.ruta);
        let datos = json!({"modelos": {"m": {
            "base": convivencia::configuracion(&spec(original)), "cambios": cambios}}});
        let ruta = rutas.estado("autoajustes.json");
        util::guardar_json(Path::new(&ruta), &datos, Some(0o600)).expect("guardar");
        aplicar(
            &rutas,
            "m",
            &spec(pedida),
            &fijados.iter().copied().collect(),
        )
    }

    #[test]
    fn aplica_los_cambios_a_la_misma_base() {
        let llama = json!({"motor": "llamacpp", "contexto": 8192, "parallel_slots": 1});
        let mas = json!({"parallel_slots": {"valor": 2}});
        let r = arranca(&llama, &mas, &llama, &[]);
        assert_eq!(r.get("parallel_slots"), Some(&json!(2)));
        assert_eq!(r.get("contexto_por_peticion"), Some(&json!(true)));
        let splash = json!({"motor": "splash", "contexto": 8192, "parallel_slots": 1,
            "max_memoria": "40G"});
        let tope = json!({"max_memoria": {"valor": "34G"}, "parallel_slots": {"valor": 2}});
        let r = arranca(&splash, &tope, &splash, &[]);
        assert_eq!(r.get("max_memoria"), Some(&json!("34G")));
        assert!(!r.contains_key("contexto_por_peticion"));
    }

    #[test]
    fn no_toca_lo_fijado_ni_otra_base() {
        let llama = json!({"motor": "llamacpp", "contexto": 8192, "parallel_slots": 1});
        let otra = json!({"motor": "llamacpp", "contexto": 4096, "parallel_slots": 1});
        let mas = json!({"parallel_slots": {"valor": 2}});
        assert_eq!(
            arranca(&llama, &mas, &llama, &["parallel_slots"]),
            spec(&llama)
        );
        assert_eq!(arranca(&llama, &mas, &otra, &[]), spec(&otra));
        assert_eq!(arranca(&llama, &json!([]), &llama, &[]), spec(&llama));
    }
}
