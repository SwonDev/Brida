//! Lo que `generar.py` aporta al manifiesto: los recursos de generación con procedencia de
//! Hugging Face (`_de_recursos`).

use brida_nucleo::json_py;
use serde_json::Value;

use super::{Clave, Entrada, archivos_de, es_repo, opcional, pesos_locales, texto};
use crate::app::recursos_locales::{
    Corte, Inventario, Paso, Recurso, es_hex, procedencia, texto_o_vacio, unir,
};
use crate::py;

/// `_de_recursos(recursos, vistos)`: los recursos de HF con repo y commit conocidos, una vez
/// cada (repo, revisión, archivo). Un recurso cuya procedencia lanza en el original se salta.
pub(super) fn de_recursos(
    inv: &Inventario<'_>,
    recursos: &[Recurso],
    vistos: &mut Vec<Clave>,
) -> Paso<Vec<Entrada>> {
    let mut sal = Vec::new();
    for r in recursos {
        let p = match procedencia(inv, r) {
            Ok(p) => p,
            Err(Corte::Excepcion(_)) => continue,
            Err(Corte::Derivar) => return Err(Corte::Derivar),
        };
        let campo = |clave: &str| p.get(clave).cloned().unwrap_or(Value::Null);
        let (repo, revision, archivo) = (campo("repo"), campo("revision"), campo("archivo"));
        let repo_texto = py::texto_de(Some(&repo));
        let revision_texto = texto_o_vacio(Some(&revision));
        if p.get("fuente") != Some(&Value::from("huggingface"))
            || !json_py::verdadero(Some(&repo))
            || !es_repo(&repo_texto)
            || !es_hex(&revision_texto, 40)
        {
            continue;
        }
        // `clave in vistos` calcula el hash de la tupla: una lista o un objeto no lo tienen.
        if archivo.is_array() || archivo.is_object() {
            return Err(Corte::Excepcion("TypeError"));
        }
        if vistos
            .iter()
            .any(|(a, b, c)| *a == repo_texto && *b == revision_texto && igual(c, &archivo))
        {
            continue;
        }
        vistos.push((repo_texto.clone(), revision_texto.clone(), archivo.clone()));
        let sha = texto_o_vacio(r.get("sha256")).to_lowercase();
        let sha = es_hex(&sha, 64).then_some(sha);
        let archivos = if json_py::verdadero(Some(&archivo)) {
            Vec::new()
        } else {
            // Repo completo (MFLUX, mlx-audio): cada peso con el sha de su blob LFS.
            let snap = unir(
                &unir(
                    &unir(
                        inv.hub(),
                        &format!("models--{}", repo_texto.replace('/', "--")),
                    ),
                    "snapshots",
                ),
                &revision_texto,
            );
            archivos_de(pesos_locales(inv, Some(&snap))?)
        };
        let fuente = if sha.is_some() {
            "blob LFS de la caché de HF"
        } else {
            "repo completo: ver archivos[]"
        };
        let bytes = r.get("bytes").filter(|b| b.is_i64() || b.is_u64()).cloned();
        sal.push(
            Entrada::nueva(
                "hf",
                &repo_texto,
                &revision_texto,
                sha,
                texto(r.get("motor"), 80),
            )
            .con("nombre", opcional(texto(r.get("nombre"), 200)))
            .con("tipo", opcional(texto(r.get("carpeta"), 40)))
            .con("archivo", opcional(texto(Some(&archivo), 500)))
            .con("bytes", bytes.unwrap_or(Value::Null))
            .con("hash_fuente", Value::from(fuente))
            .con("archivos", Value::Array(archivos)),
        );
    }
    Ok(sal)
}

/// `==` de Python entre dos valores con hash (textos, números, booleanos y `None`).
fn igual(a: &Value, b: &Value) -> bool {
    let numero = |v: &Value| match v {
        Value::Bool(b) => Some(if *b { 1.0 } else { 0.0 }),
        Value::Number(n) => n.as_f64(),
        _ => None,
    };
    match (numero(a), numero(b)) {
        (Some(x), Some(y)) => (x - y).abs() < f64::EPSILON,
        _ => a == b,
    }
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn igualdad_de_python_entre_numeros_y_booleanos() {
        assert!(igual(&Value::from(1), &Value::from(1.0)), "entero y real");
        assert!(
            igual(&Value::from(true), &Value::from(1)),
            "booleano y entero"
        );
        assert!(!igual(&Value::from("1"), &Value::from(1)), "texto y número");
        assert!(igual(&Value::Null, &Value::Null), "nulos");
    }
}
