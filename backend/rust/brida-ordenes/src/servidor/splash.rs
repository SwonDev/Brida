//! La rama Splash de `comando_backend`: el lanzador Python empaquetado sobre el motor Metal de
//! `incoai/splash`. Arranca cualquier versión que esté en la carpeta de motores de Brida; fuera de
//! ella deriva al original, que la rechaza con su mensaje. Los únicos efectos, las carpetas de caché
//! y de temporales junto a los datos, se crean cuando ya no queda nada que pueda derivar.

use brida_nucleo::{RutasBrida, json_py, montajes};
use serde_json::Value;

use super::comando::{Spec, bajo_home, entero_o, expandir, extra_args};

/// `comando_backend` de Splash. `None` deriva: raíz o datos en un almacenamiento que no responde,
/// versión de otra carpeta o un valor de la spec que Python leería de otra forma.
pub(super) fn orden(
    rutas: &RutasBrida,
    ident: &str,
    spec: &Spec,
    puerto: u16,
    home: &str,
) -> Option<Vec<String>> {
    let entorno = rutas.entorno();
    let cwd = entorno.cwd();
    // `realpath(expanduser(spec.get("binario") or ""))`: sin binario, Python resolvería la
    // carpeta actual; ese caso deriva.
    let binario = spec
        .get("binario")
        .filter(|v| json_py::verdadero(Some(v)))?
        .as_str()?;
    let python = entorno.real(&expandir(binario, home)?);
    let raices: Vec<String> = [
        bajo_home(home, "AI/runtimes/splash")?,
        format!("{}/splash", rutas.runtimes_dedicados()),
    ]
    .iter()
    .filter(|r| !montajes::inaccesible(r, entorno.home_para_expandir(), cwd))
    .map(|r| entorno.real(r))
    .collect();
    let raiz = raices
        .iter()
        .find(|r| !relativa(&python, r).starts_with(".."))
        .or_else(|| raices.last())?;
    let rel = relativa(&python, raiz);
    let version = rel.split('/').next().unwrap_or_default();
    if rel.starts_with("..") {
        return None;
    }
    let base = format!("{raiz}/{version}/splash");
    let datos = match spec.get("datos").filter(|v| json_py::verdadero(Some(v))) {
        None => format!("{}/splash", rutas.nvme()),
        Some(Value::String(d)) => expandir(d, home)?,
        Some(_) => return None,
    };
    if montajes::inaccesible(&datos, entorno.home_para_expandir(), cwd) {
        return None;
    }
    let cache = format!("{datos}/cache/{ident}");
    let mut args = vec![
        python,
        "-u".into(),
        format!("{base}/install/launcher.py"),
        "serve".into(),
        "--model".into(),
        texto_de(spec, "modelo_hf")?,
    ];
    if spec
        .get("modelo_dir")
        .is_some_and(|v| json_py::verdadero(Some(v)))
    {
        args.extend(["--model-dir".into(), ruta_de(spec, "modelo_dir", home)?]);
        if spec
            .get("mmproj")
            .is_some_and(|v| json_py::verdadero(Some(v)))
        {
            args.extend(["--mmproj".into(), ruta_de(spec, "mmproj", home)?]);
        }
    } else {
        args.extend(["--revision".into(), texto_de(spec, "revision")?]);
    }
    args.extend([
        "--draft-model".into(),
        ruta_de(spec, "draft", home)?,
        "--host".into(),
        "127.0.0.1".into(),
        "--port".into(),
        puerto.to_string(),
        "--served-model-name".into(),
        ident.into(),
        "--max-context".into(),
        contexto(spec)?,
    ]);
    args.extend(memoria(spec)?);
    args.extend([
        "--max-concurrent-requests".into(),
        entero_o(spec, "parallel_slots", 1)?,
        "--persistent-cache".into(),
        "--cache-dir".into(),
        cache.clone(),
        "--max-cache-disk".into(),
        texto_o(spec, "cache_disco", "16G")?,
    ]);
    args.extend(extra_args(spec)?);
    std::fs::create_dir_all(&cache).ok()?;
    std::fs::create_dir_all(format!("{datos}/tmp")).ok()?;
    Some(args)
}

/// `os.path.relpath(ruta, raiz)` de dos rutas ya resueltas: lo que cuelga de `raiz`, `"."` si son
/// la misma y algo que empieza por `..` si `ruta` queda fuera.
pub(super) fn relativa(ruta: &str, raiz: &str) -> String {
    if ruta == raiz {
        return ".".into();
    }
    let prefijo = if raiz.ends_with('/') {
        raiz.to_owned()
    } else {
        format!("{raiz}/")
    };
    ruta.strip_prefix(&prefijo)
        .map_or_else(|| "..".into(), str::to_owned)
}

/// `spec[clave]` como texto; Python pasaría otro tipo tal cual a la orden y fallaría.
fn texto_de(spec: &Spec, clave: &str) -> Option<String> {
    spec.get(clave)?.as_str().map(str::to_owned)
}

/// `os.path.expanduser(spec[clave])`.
fn ruta_de(spec: &Spec, clave: &str, home: &str) -> Option<String> {
    expandir(spec.get(clave)?.as_str()?, home)
}

/// `str(spec.get(clave) or defecto)`.
fn texto_o(spec: &Spec, clave: &str, defecto: &str) -> Option<String> {
    match spec.get(clave).filter(|v| json_py::verdadero(Some(v))) {
        None => Some(defecto.to_owned()),
        Some(v) => json_py::str_py(Some(v)),
    }
}

/// `--max-context`: `int(spec.get("contexto") or 262144)` en miles exactos (`512K`) o tal cual.
fn contexto(spec: &Spec) -> Option<String> {
    let ctx: i64 = entero_o(spec, "contexto", 262_144)?.parse().ok()?;
    Some(if ctx.rem_euclid(1024) == 0 {
        format!("{}K", ctx.div_euclid(1024))
    } else {
        ctx.to_string()
    })
}

/// `--max-memory`: nada con `max_memoria: "auto"` (el presupuesto de Metal lo decide Splash); si
/// no, el valor o `40G`.
fn memoria(spec: &Spec) -> Option<Vec<String>> {
    let valor = match spec
        .get("max_memoria")
        .filter(|v| json_py::verdadero(Some(v)))
    {
        None => None,
        Some(v) => Some(json_py::str_py(Some(v))?),
    };
    Some(match valor {
        Some(v) if v.to_lowercase() == "auto" => Vec::new(),
        valor => vec!["--max-memory".into(), valor.unwrap_or_else(|| "40G".into())],
    })
}

#[cfg(test)]
mod pruebas {
    use super::{contexto, relativa};
    use serde_json::json;

    #[test]
    fn relativa_como_relpath() {
        assert_eq!(relativa("/r/v1/bin/python", "/r"), "v1/bin/python");
        assert_eq!(relativa("/r", "/r"), ".");
        assert_eq!(relativa("/otra/v1", "/r"), "..");
        assert_eq!(relativa("/rr/v1", "/r"), "..");
        assert_eq!(relativa("/v1/x", "/"), "v1/x");
    }

    #[test]
    fn contexto_en_miles_exactos() {
        let spec = |v| {
            json!({ "contexto": v })
                .as_object()
                .cloned()
                .unwrap_or_default()
        };
        assert_eq!(contexto(&spec(json!(524_288))).as_deref(), Some("512K"));
        assert_eq!(contexto(&spec(json!(1000))).as_deref(), Some("1000"));
        assert_eq!(contexto(&spec(json!(0))).as_deref(), Some("256K"));
        assert_eq!(contexto(&spec(json!("8K"))), None);
    }
}
