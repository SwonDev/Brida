//! `models.json` del proveedor `local`: los modelos del catálogo con su razonamiento, generado del
//! catálogo compartido (antes la función `modelos`/`asegurar_models` del original).

use std::path::Path;

use brida_nucleo::{json_py, puertos_gestores};
use serde_json::{Map, Value, json};

use crate::harness_config::{Lectura, lee_json, ventana_harness};

use super::{Estado, Rutas, escribir_json, lee_objeto};

/// El proveedor que escribe este archivo.
const PROVEEDOR: &str = "local";
/// Los nombres de siempre para los modelos que el catálogo no nombra.
const NOMBRES: &[(&str, &str)] = &[
    ("bonsai2-27b", "Bonsai 2 27B (local, 131k, visión)"),
    (
        "qwen3.6-35b-a3b-uncensored",
        "Qwen3.6 35B A3B sin censura (local, visión)",
    ),
    ("ornith-1.5-9b", "Ornith 1.5 9B (local, visión)"),
    ("lfm2.5-8b-a1b", "LFM2.5 8B A1B (local)"),
    ("mimo-v2.6-9b", "MiMo V2.6 9B (local, 262k, visión)"),
    (
        "inkling-2-mini",
        "Inkling 2 Mini (local, visión, contexto largo)",
    ),
    ("qwen4-35b-a3b", "Qwen4 35B A3B (local, visión, 256K)"),
    (
        "qwen4-35b-a3b-uncensored",
        "Qwen4 35B A3B sin censura (local, visión, 256K)",
    ),
    ("hy4-flash", "Hy4 Flash 220B (local, visión)"),
    (
        "sensenova-loop-9b",
        "SenseNova Loop 9B 8 bits (local, 512K, solo texto)",
    ),
];

/// Lo común a los modelos del gestor: es un llama-server, que Pi autodetecta como `OpenAI` estándar.
fn compat_base() -> Map<String, Value> {
    let mut compat = Map::new();
    compat.insert("supportsDeveloperRole".to_owned(), Value::Bool(false));
    compat.insert("supportsStore".to_owned(), Value::Bool(false));
    compat.insert(
        "maxTokensField".to_owned(),
        Value::String("max_tokens".to_owned()),
    );
    compat
}

/// La entrada de la tabla de razonamiento de un modelo, o `None` si no está en la tabla.
fn tabla(ident: &str) -> Option<Value> {
    Some(match ident {
        // Bonsai 2 27B (PrismML, plantilla Qwen 3.8): `reasoning_effort` xhigh (el de fábrica) o
        // medium; `low` no lo admite y se comporta como xhigh.
        "bonsai2-27b" => json!({
            "compat": {"thinkingFormat": "chat-template", "chatTemplateKwargs": {
                "enable_thinking": {"$var": "thinking.enabled"},
                "reasoning_effort": {"$var": "thinking.effort", "omitWhenOff": true}}},
            "thinkingLevelMap": {"minimal": null, "low": null, "medium": "medium",
                                 "high": null, "xhigh": "xhigh", "max": null},
            "nivel": "xhigh",
        }),
        // Razonan por defecto y su plantilla solo tiene `enable_thinking` (sin niveles): «off» o
        // «high» (= razonamiento activado).
        "qwen3.8-flash-next"
        | "lfm3-1.7b"
        | "lfm3-vl-2b"
        | "ornith-1.5-9b"
        | "mimo-v2.6-9b"
        | "qwen3.6-35b-a3b-uncensored"
        | "sensenova-loop-9b" => json!({
            "compat": {"thinkingFormat": "qwen-chat-template"},
            "thinkingLevelMap": {"minimal": null, "low": null, "medium": null},
            "nivel": "high",
        }),
        // `reasoning_effort` estándar; el gestor lo traduce a su plantilla. «off» llega como «none».
        "inkling-2-mini" => json!({
            "compat": {"thinkingFormat": "openai"},
            "thinkingLevelMap": {"off": "none", "minimal": "minimal", "low": "low",
                                 "medium": "medium", "high": "high", "xhigh": "xhigh", "max": null},
            "nivel": "high",
        }),
        "hy4-flash" => json!({
            "compat": {"thinkingFormat": "openai"},
            "thinkingLevelMap": {"off": "none", "minimal": null, "low": "low", "medium": null,
                                 "high": "high", "xhigh": null, "max": null},
            "nivel": "high",
        }),
        // Mistral 5 Nano 95B: reasoning_effort admite none, low, high y max.
        "mistral-5-nano-95b" => json!({
            "compat": {"thinkingFormat": "openai"},
            "thinkingLevelMap": {"off": "none", "minimal": null, "low": "low", "medium": null,
                                 "high": "high", "xhigh": null, "max": "max"},
            "nivel": "high",
        }),
        // LFM2.5 8B A1B: siempre razona y su plantilla no tiene interruptor; solo «high».
        "lfm2.5-8b-a1b" => json!({
            "compat": {"thinkingFormat": "chat-template", "chatTemplateKwargs": {}},
            "thinkingLevelMap": {"off": null, "minimal": null, "low": null, "medium": null},
            "nivel": "high",
        }),
        _ => return None,
    })
}

/// La entrada de razonamiento del modelo o, si no la tiene (un alta automática del gestor o una
/// añadida a mano), la que se deduce de su `razonamiento_plantilla` del catálogo.
pub(crate) fn razonamiento_de(ident: &str, spec: &Map<String, Value>) -> Value {
    if let Some(entrada) = tabla(ident) {
        return entrada;
    }
    let plantilla = spec
        .get("razonamiento_plantilla")
        .and_then(Value::as_object);
    let clave = plantilla
        .and_then(|plantilla| plantilla.get("clave"))
        .and_then(Value::as_str);
    if matches!(
        clave,
        Some("enable_thinking" | "thinking" | "enable_reasoning")
    ) {
        return json!({
            "compat": {"thinkingFormat": "qwen-chat-template"},
            "thinkingLevelMap": {"minimal": null, "low": null, "medium": null},
            "nivel": "high",
        });
    }
    let mapa = plantilla
        .and_then(|plantilla| plantilla.get("mapa"))
        .and_then(Value::as_object);
    let sin_mapa = mapa.is_none_or(Map::is_empty);
    let mut niveles = Map::new();
    for nivel in ["minimal", "low", "medium", "high", "xhigh"] {
        let puesto = sin_mapa || mapa.is_some_and(|mapa| mapa.contains_key(nivel));
        niveles.insert(
            nivel.to_owned(),
            if puesto {
                Value::String(nivel.to_owned())
            } else {
                Value::Null
            },
        );
    }
    niveles.insert("off".to_owned(), Value::String("none".to_owned()));
    niveles.insert("max".to_owned(), Value::Null);
    json!({"compat": {"thinkingFormat": "openai"}, "thinkingLevelMap": niveles, "nivel": "high"})
}

/// Los modelos del catálogo, sin los ambiguos, ordenados por id (`sorted(catalogo)`).
fn modelos(catalogo: &Map<String, Value>) -> Value {
    let mut ids: Vec<&String> = catalogo.keys().collect();
    ids.sort();
    let mut salida = Vec::new();
    for ident in ids {
        // La precomprobación ya garantiza que cada entrada es un objeto.
        let Some(spec) = catalogo.get(ident).and_then(Value::as_object) else {
            continue;
        };
        if json_py::verdadero(spec.get("ambiguo")) {
            continue;
        }
        // INFALIBLE: la precomprobación garantiza que la ventana cabe en un entero de 64 bits.
        let ctx = ventana_harness(spec);
        let nombre = match spec.get("nombre") {
            Some(nombre) if json_py::verdadero(Some(nombre)) => nombre.clone(),
            _ => NOMBRES
                .iter()
                .find(|(clave, _)| *clave == ident)
                .map_or_else(
                    || Value::String(format!("{ident} (local)")),
                    |(_, valor)| Value::String((*valor).to_owned()),
                ),
        };
        let mut modelo = Map::new();
        modelo.insert("id".to_owned(), Value::String(ident.clone()));
        modelo.insert("name".to_owned(), nombre);
        modelo.insert("reasoning".to_owned(), Value::Bool(true));
        modelo.insert(
            "input".to_owned(),
            if json_py::verdadero(spec.get("vision")) {
                json!(["text", "image"])
            } else {
                json!(["text"])
            },
        );
        modelo.insert("contextWindow".to_owned(), json!(ctx));
        modelo.insert("maxTokens".to_owned(), json!(ctx));
        modelo.insert(
            "cost".to_owned(),
            json!({"input": 0, "output": 0, "cacheRead": 0, "cacheWrite": 0}),
        );
        let extra = razonamiento_de(ident, spec);
        let mut compat = compat_base();
        if let Some(extra_compat) = extra.get("compat").and_then(Value::as_object) {
            for (clave, valor) in extra_compat {
                compat.insert(clave.clone(), valor.clone());
            }
        }
        modelo.insert("compat".to_owned(), Value::Object(compat));
        if let Some(niveles) = extra.get("thinkingLevelMap") {
            modelo.insert("thinkingLevelMap".to_owned(), niveles.clone());
        }
        salida.push(Value::Object(modelo));
    }
    Value::Array(salida)
}

/// Escribe el proveedor `local` en `models.json`, conservando lo que ya hubiera.
///
/// # Errors
///
/// Los de la lectura de `models.json` y del [`escribir_json`] subyacente.
pub(crate) fn asegurar_models(
    estado: &mut Estado,
    rutas: &Rutas,
    catalogo: &Map<String, Value>,
) -> Result<(), std::io::Error> {
    let ruta = format!("{}/models.json", rutas.agente);
    let mut datos = lee_objeto(&ruta)?;
    let proveedores = datos
        .entry("providers".to_owned())
        .or_insert_with(|| Value::Object(Map::new()));
    // La precomprobación garantiza que «providers» es un objeto; si no, el original revienta aquí.
    let Some(proveedores) = proveedores.as_object_mut() else {
        return Err(std::io::Error::other("providers no es un objeto"));
    };
    proveedores.insert(
        PROVEEDOR.to_owned(),
        json!({
            "name": "Modelos locales (mcode-servidor)",
            "baseUrl": puertos_gestores::url(Path::new(&rutas.home), "gentle-shell"),
            "api": "openai-completions",
            // El gestor no pide clave; Pi exige una para mostrar el proveedor.
            "apiKey": "local",
            "models": modelos(catalogo),
        }),
    );
    escribir_json(estado, &ruta, &Value::Object(datos), Some(0o600)).map(|_| ())
}

/// Falso si `models.json` se puede leer y usar como el original lo usa: ausente, o un objeto con
/// «providers» ausente o objeto. Cualquier otra forma le deja traza y la orden declinea.
pub(crate) fn declina(ruta: &Path) -> bool {
    match lee_json(ruta) {
        Lectura::Ausente => false,
        Lectura::Error(_) | Lectura::Declina => true,
        Lectura::Datos(valor) => !valor
            .as_object()
            .is_some_and(|datos| datos.get("providers").is_none_or(Value::is_object)),
    }
}

#[cfg(test)]
mod pruebas {
    use super::{modelos, razonamiento_de};
    use serde_json::{Map, Value, json};

    /// El `spec` de un modelo del catálogo, como objeto.
    fn spec(valor: &Value) -> Map<String, Value> {
        valor.as_object().expect("un objeto de prueba").clone()
    }

    #[test]
    fn la_tabla_fija_manda_sobre_la_plantilla() {
        // Bonsai 2 27B: arranca en xhigh (el de fábrica) y solo admite medium y xhigh.
        let razonamiento = razonamiento_de("bonsai2-27b", &Map::new());
        assert_eq!(
            razonamiento.get("nivel"),
            Some(&json!("xhigh")),
            "el nivel de fábrica del Bonsai 2"
        );
        let niveles = razonamiento.get("thinkingLevelMap").expect("los niveles");
        assert_eq!(
            niveles.get("medium"),
            Some(&json!("medium")),
            "medium sí se admite"
        );
        assert_eq!(niveles.get("low"), Some(&json!(null)), "low no se admite");
        assert_eq!(
            niveles.get("xhigh"),
            Some(&json!("xhigh")),
            "xhigh sí se admite"
        );
    }

    #[test]
    fn la_clave_de_la_plantilla_da_el_formato_qwen() {
        let spec = spec(&json!({"razonamiento_plantilla": {"clave": "enable_thinking"}}));
        let razonamiento = razonamiento_de("modelo-nuevo", &spec);
        assert_eq!(
            razonamiento
                .get("compat")
                .and_then(|compat| compat.get("thinkingFormat")),
            Some(&json!("qwen-chat-template")),
            "una plantilla con enable_thinking va por el formato Qwen"
        );
        assert_eq!(
            razonamiento.get("nivel"),
            Some(&json!("high")),
            "arranca en high"
        );
        let niveles = razonamiento.get("thinkingLevelMap").expect("los niveles");
        assert_eq!(
            niveles.get("medium"),
            Some(&json!(null)),
            "sin niveles: solo off o high"
        );
    }

    #[test]
    fn el_mapa_objeto_fija_los_niveles() {
        let spec = spec(&json!({
            "razonamiento_plantilla": {
                "clave": "reasoning_effort",
                "mapa": {"medium": "medium", "xhigh": "xhigh"}
            }
        }));
        let razonamiento = razonamiento_de("modelo-nuevo", &spec);
        assert_eq!(
            razonamiento
                .get("compat")
                .and_then(|compat| compat.get("thinkingFormat")),
            Some(&json!("openai")),
            "el reasoning_effort estándar va por el formato OpenAI"
        );
        let niveles = razonamiento.get("thinkingLevelMap").expect("los niveles");
        assert_eq!(
            niveles.get("medium"),
            Some(&json!("medium")),
            "medium está en el mapa"
        );
        assert_eq!(
            niveles.get("xhigh"),
            Some(&json!("xhigh")),
            "xhigh está en el mapa"
        );
        assert_eq!(
            niveles.get("high"),
            Some(&json!(null)),
            "high no está en el mapa"
        );
        assert_eq!(
            niveles.get("minimal"),
            Some(&json!(null)),
            "minimal no está en el mapa"
        );
        assert_eq!(
            niveles.get("off"),
            Some(&json!("none")),
            "off llega como none"
        );
        assert_eq!(niveles.get("max"), Some(&json!(null)), "max no se admite");
    }

    #[test]
    fn sin_plantilla_o_con_mapa_vacio_todos_los_niveles() {
        // Sin plantilla: el original usa `mapa = {}` y `not mapa` nombra todos los niveles.
        let razonamiento = razonamiento_de("modelo-nuevo", &Map::new());
        let niveles = razonamiento.get("thinkingLevelMap").expect("los niveles");
        assert_eq!(
            niveles.get("medium"),
            Some(&json!("medium")),
            "sin plantilla nombra todos los niveles"
        );
        assert_eq!(
            niveles.get("low"),
            Some(&json!("low")),
            "sin plantilla nombra todos los niveles"
        );
        // Mapa vacío: el `or {}` del original lo deja falso y nombra todos igual.
        let spec = spec(&json!({"razonamiento_plantilla": {"mapa": {}}}));
        let razonamiento = razonamiento_de("modelo-nuevo", &spec);
        let niveles = razonamiento.get("thinkingLevelMap").expect("los niveles");
        assert_eq!(
            niveles.get("high"),
            Some(&json!("high")),
            "un mapa vacío nombra todos los niveles"
        );
    }

    #[test]
    fn la_ventana_del_harness_y_el_fallback_llegan_a_ambos_limites() {
        let catalogo = Map::from_iter([
            (
                "con-ventana".to_owned(),
                json!({"contexto": 262_144, "ventana_harness": 131_072}),
            ),
            ("solo-contexto".to_owned(), json!({"contexto": 65536})),
            ("sin-ninguno".to_owned(), json!({})),
        ]);
        let salida = modelos(&catalogo);
        let salida = salida.as_array().expect("la salida es una lista");
        for (ident, esperado) in [
            ("con-ventana", 131_072),
            ("solo-contexto", 65536),
            ("sin-ninguno", 32768),
        ] {
            let modelo = salida
                .iter()
                .find(|modelo| modelo.get("id").and_then(Value::as_str) == Some(ident))
                .expect("el modelo está en la salida");
            assert_eq!(
                modelo.get("contextWindow"),
                Some(&json!(esperado)),
                "contextWindow usa la ventana del harness"
            );
            assert_eq!(
                modelo.get("maxTokens"),
                Some(&json!(esperado)),
                "maxTokens usa la misma ventana"
            );
        }
    }

    #[test]
    fn mistral_tiene_su_mapa_de_niveles() {
        let razonamiento = razonamiento_de("mistral-5-nano-95b", &Map::new());
        assert_eq!(
            razonamiento.get("thinkingLevelMap"),
            Some(
                &json!({"off": "none", "minimal": null, "low": "low", "medium": null,
                         "high": "high", "xhigh": null, "max": "max"})
            ),
            "el mapa fijo de Mistral no se deduce de la plantilla"
        );
        assert_eq!(razonamiento.get("nivel"), Some(&json!("high")));
    }
}
