//! El catálogo declarativo de motores y nodos (`gestor_modelos/catalogo_motores.py`): las fichas
//! curadas más lo que `motores-descubrir` dejó en su caché, sin consultar nada. Lo que solo el
//! original trataría igual (unos `topics` que no se recorren, un nombre que `casefold` cambia de
//! otra forma) se deriva.

use std::sync::LazyLock;

use brida_nucleo::estado::Fallo;
use regex::Regex;
use serde_json::{Map, Value, json};

use super::casefold;
use crate::py;

/// `VERSION_CATALOGO`.
pub(super) const VERSION_CATALOGO: i64 = 1;

/// `_RE_REPO`.
static RE_REPO: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"^[A-Za-z0-9_.-]{1,100}/[A-Za-z0-9_.-]{1,100}$")
        .unwrap_or_else(|e| unreachable!("patrón fijo: {e}"))
});
/// `_RE_SPDX`.
static RE_SPDX: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"^[A-Za-z0-9][A-Za-z0-9.+-]{1,63}$")
        .unwrap_or_else(|e| unreachable!("patrón fijo: {e}"))
});

/// Las modalidades que ya son canónicas.
const CANONICAS: [&str; 9] = [
    "texto",
    "codigo",
    "imagen",
    "video",
    "audio_voz",
    "musica",
    "embeddings",
    "multimodal",
    "3d",
];

/// Las entradas curadas, en su orden de preferencia.
static CURADO: LazyLock<Vec<Value>> = LazyLock::new(|| {
    vec![
        json!({
            "id": "uzu", "tipo": "motor", "nombre": "uzu", "repo": "trymirai/uzu",
            "enlace": "https://github.com/trymirai/uzu", "madurez": "Experimental",
            "licencia": "MIT", "licencia_fuente": "LICENSE del repositorio oficial",
            "modalidades": ["texto"],
            "requisitos": "macOS 27 o posterior y Apple Silicon; checkpoints de Mirai",
            "adaptador": true, "archivado": false, "alerta_archivado": false,
            "compatibilidad_m5": "Carga y genera en M5 Max (0.7.11, LFM2.5 230M); rendimiento sin comparar",
            "resumen": "Inferencia Rust/Metal para checkpoints de Mirai, con API compatible con OpenAI.",
        }),
        json!({
            "id": "omlx", "tipo": "motor", "nombre": "oMLX", "repo": "jundot/omlx",
            "enlace": "https://github.com/jundot/omlx", "madurez": "Verificado",
            "licencia": "Apache-2.0", "licencia_fuente": "evidencia medida · repositorio oficial",
            "modalidades": ["texto", "visión", "embeddings"],
            "requisitos": "Apple Silicon; memoria y macOS por verificar en cada versión",
            "adaptador": false, "archivado": false, "alerta_archivado": false,
            "compatibilidad_m5": "Sin prueba local", "resumen": "Servidor MLX con caché KV paginada y batching.",
        }),
        json!({
            "id": "ltx-2-mlx", "tipo": "motor", "nombre": "ltx-2-mlx", "repo": "dgrauet/ltx-2-mlx",
            "enlace": "https://github.com/dgrauet/ltx-2-mlx", "madurez": "Experimental",
            "licencia": "MIT", "licencia_fuente": "evidencia medida · repositorio oficial",
            "modalidades": ["vídeo", "audio"],
            "requisitos": "Apple Silicon; memoria y macOS por verificar en cada versión",
            "adaptador": false, "archivado": false, "alerta_archivado": false,
            "compatibilidad_m5": "Sin prueba local", "resumen": "Ejecución MLX de vídeo con audio sincronizado.",
        }),
        json!({
            "id": "qlip-mlx", "tipo": "motor", "nombre": "qlip-mlx", "repo": "TheStageAI/qlip-mlx",
            "enlace": "https://github.com/TheStageAI/qlip-mlx", "madurez": "Experimental",
            "licencia": "MIT", "licencia_fuente": "evidencia medida · repositorio oficial",
            "modalidades": ["imagen"],
            "requisitos": "Apple Silicon; aceleración NAX sin validar localmente",
            "adaptador": false, "archivado": false, "alerta_archivado": false,
            "compatibilidad_m5": "Sin prueba local", "resumen": "Aceleración de imagen MLX; requiere benchmark y paridad visual.",
        }),
        json!({
            "id": "parakeet-mlx", "tipo": "motor", "nombre": "parakeet-mlx", "repo": "senstella/parakeet-mlx",
            "enlace": "https://github.com/senstella/parakeet-mlx", "madurez": "Experimental",
            "licencia": "Apache-2.0", "licencia_fuente": "evidencia medida · repositorio oficial",
            "modalidades": ["audio", "voz"],
            "requisitos": "Apple Silicon y MLX; versión de macOS por verificar",
            "adaptador": false, "archivado": false, "alerta_archivado": false,
            "compatibilidad_m5": "Sin prueba local", "resumen": "Reconocimiento de voz Parakeet ejecutado con MLX.",
        }),
        json!({
            "id": "trellis-2-mac", "tipo": "motor", "nombre": "TRELLIS.2 Mac", "repo": "microsoft/TRELLIS.2",
            "enlace": "https://github.com/microsoft/TRELLIS.2", "madurez": "Experimental",
            "licencia": "MIT", "licencia_fuente": "evidencia medida · repositorio oficial",
            "modalidades": ["imagen", "3D"],
            "requisitos": "Port Apple Silicon MPS/MLX; memoria y exportación local por verificar",
            "adaptador": false, "archivado": false, "alerta_archivado": false,
            "compatibilidad_m5": "Sin prueba local", "resumen": "Referencia 3D para generar mallas PBR; el port Mac aún requiere validación local.",
        }),
        json!({
            "id": "heartmula", "tipo": "motor", "nombre": "HeartMuLa", "repo": "HeartMuLa/heartlib",
            "enlace": "https://github.com/HeartMuLa/heartlib", "madurez": "Experimental",
            "licencia": "Apache-2.0", "licencia_fuente": "evidencia medida · repositorio oficial",
            "modalidades": ["audio", "música"],
            "requisitos": "Apple Silicon; variante MLX y memoria por verificar",
            "adaptador": false, "archivado": false, "alerta_archivado": false,
            "compatibilidad_m5": "Sin prueba local", "resumen": "Motor de música con variante MLX.",
        }),
        json!({
            "id": "diffusionkit", "tipo": "motor", "nombre": "DiffusionKit", "repo": "argmaxinc/DiffusionKit",
            "enlace": "https://github.com/argmaxinc/DiffusionKit", "madurez": "Archivado",
            "licencia": "MIT", "licencia_fuente": "evidencia medida · repositorio oficial",
            "modalidades": ["imagen"], "requisitos": "Archivado; no recomendado para nuevas instalaciones",
            "adaptador": false, "archivado": true, "alerta_archivado": true,
            "compatibilidad_m5": "Sin prueba local", "resumen": "Proyecto archivado; revisar alternativas activas antes de continuar.",
        }),
        json!({
            "id": "comfyui-frame-interpolation", "tipo": "nodo", "nombre": "ComfyUI-Frame-Interpolation",
            "repo": "Fannovel16/ComfyUI-Frame-Interpolation",
            "enlace": "https://github.com/Fannovel16/ComfyUI-Frame-Interpolation",
            "madurez": "Verificado", "licencia": "MIT", "licencia_fuente": "evidencia medida · repositorio oficial",
            "modalidades": ["vídeo"], "requisitos": "ComfyUI y runtime compatible; compatibilidad local sin prueba",
            "adaptador": false, "archivado": false, "alerta_archivado": false,
            "compatibilidad_m5": "Sin prueba local", "resumen": "Nodo de interpolación temporal; revisar dependencias antes de instalar.",
        }),
        json!({
            "id": "mmaudio", "tipo": "motor", "nombre": "MMAudio", "repo": "hkchengrex/MMAudio",
            "enlace": "https://github.com/hkchengrex/MMAudio", "madurez": "Experimental",
            "licencia": "MIT (código; licencia de pesos aparte)",
            "licencia_fuente": "evidencia medida · repositorio oficial",
            "modalidades": ["audio", "vídeo"],
            "requisitos": "ComfyUI/PyTorch; revisar por separado licencia y requisitos de los pesos",
            "adaptador": false, "archivado": false, "alerta_archivado": false,
            "compatibilidad_m5": "Sin prueba local", "resumen": "Código MIT; la licencia de cada conjunto de pesos se evalúa aparte.",
        }),
    ]
});

/// `_MODALIDADES`: la modalidad canónica de una clave ya plegada.
fn traducir(clave: &str) -> Option<&'static str> {
    Some(match clave {
        "motor_texto" | "text" => "texto",
        "motor_imagen" | "image" => "imagen",
        "motor_audio" | "audio" | "voz" => "audio_voz",
        "motor_video" | "vídeo" => "video",
        "code" | "código" => "codigo",
        "visión" | "vision" => "multimodal",
        "music" | "música" => "musica",
        "3d" => "3d",
        _ => return None,
    })
}

/// `_modalidades_publicas(valores)`.
fn modalidades(valores: Option<&Value>) -> Result<Vec<Value>, Fallo> {
    let mut resultado: Vec<Value> = Vec::new();
    let Some(Value::Array(lista)) = valores else {
        return Ok(resultado);
    };
    for valor in lista {
        let Value::String(texto) = valor else {
            continue;
        };
        let clave = casefold(texto.trim_matches(py::espacio))?;
        let canonica = traducir(&clave).or_else(|| CANONICAS.iter().copied().find(|c| *c == clave));
        if let Some(canonica) = canonica.map(Value::from)
            && !resultado.contains(&canonica)
        {
            resultado.push(canonica);
        }
    }
    Ok(resultado)
}

/// `_licencia_spdx(valor)`.
fn licencia_spdx(valor: Option<&Value>) -> String {
    match valor {
        Some(Value::String(texto))
            if RE_SPDX.is_match(texto)
                && !["NOASSERTION", "OTHER"].contains(&texto.to_ascii_uppercase().as_str()) =>
        {
            texto.clone()
        }
        _ => "No verificada".to_owned(),
    }
}

/// `_tipo_dinamico(item)`; `Err(Original)` si sus `topics` no se recorren.
fn tipo_dinamico(item: &Map<String, Value>) -> Result<Option<&'static str>, Fallo> {
    const NODOS: [&str; 4] = [
        "custom-node",
        "custom-nodes",
        "comfyui-node",
        "comfyui-custom-nodes",
    ];
    let categoria = if json_verdadero(item.get("categoria")) {
        py::texto_de(item.get("categoria"))
    } else {
        String::new()
    };
    // `item.get("topics", [])`: una lista, las claves de un objeto o las letras de un texto.
    let topics: Vec<String> = match item.get("topics") {
        None => Vec::new(),
        Some(Value::Array(lista)) => lista
            .iter()
            .filter_map(Value::as_str)
            .map(str::to_lowercase)
            .collect(),
        Some(Value::Object(mapa)) => mapa.keys().map(|k| k.to_lowercase()).collect(),
        Some(Value::String(texto)) => texto.chars().map(|c| c.to_lowercase().collect()).collect(),
        Some(_) => return Err(Fallo::Original),
    };
    let repo = if json_verdadero(item.get("repo")) {
        py::texto_de(item.get("repo"))
    } else {
        String::new()
    };
    let ultimo = repo.rsplit('/').next().unwrap_or_default().to_lowercase();
    if topics.iter().any(|t| NODOS.contains(&t.as_str())) || ultimo.starts_with("comfyui-") {
        return Ok(Some("nodo"));
    }
    Ok(categoria.starts_with("motor_").then_some("motor"))
}

fn json_verdadero(valor: Option<&Value>) -> bool {
    brida_nucleo::json_py::verdadero(valor)
}

/// `str(valor or defecto)[:n]`.
fn texto_corto(valor: Option<&Value>, defecto: &str, n: usize) -> String {
    let texto = if json_verdadero(valor) {
        py::texto_de(valor)
    } else {
        defecto.to_owned()
    };
    texto.chars().take(n).collect()
}

/// `re.sub(r"[^a-z0-9]+", "-", repo.lower()).strip("-")` de un repo ya validado (ASCII).
fn identificador(repo: &str) -> String {
    let mut salida = String::new();
    let mut corte = false;
    for c in repo.to_ascii_lowercase().chars() {
        if c.is_ascii_lowercase() || c.is_ascii_digit() {
            if corte {
                salida.push('-');
            }
            corte = false;
            salida.push(c);
        } else {
            corte = true;
        }
    }
    if corte {
        salida.push('-');
    }
    salida.trim_matches('-').to_owned()
}

/// `listar(novedades)` sin motores integrados, como lo llama `leer_con_senales`.
pub(super) fn listar(novedades: &[Value]) -> Result<Vec<Value>, Fallo> {
    let mut fichas: Vec<Map<String, Value>> = Vec::new();
    for item in CURADO.iter() {
        let Value::Object(item) = item else {
            continue;
        };
        let mut ficha = item.clone();
        ficha.insert(
            "modalidades".to_owned(),
            Value::Array(modalidades(item.get("modalidades"))?),
        );
        fichas.push(ficha);
    }
    let curados = fichas.len();
    let repo_de = |f: &Map<String, Value>| {
        f.get("repo")
            .and_then(Value::as_str)
            .unwrap_or_default()
            .to_ascii_lowercase()
    };
    let mut por_repo: Vec<(String, usize)> = fichas
        .iter()
        .enumerate()
        .map(|(i, f)| (repo_de(f), i))
        .collect();
    let mut por_id: Vec<String> = fichas
        .iter()
        .map(|f| {
            f.get("id")
                .and_then(Value::as_str)
                .unwrap_or_default()
                .to_owned()
        })
        .collect();
    for novedad in novedades {
        let Value::Object(novedad) = novedad else {
            continue;
        };
        let tipo = tipo_dinamico(novedad)?;
        let (Some(Value::String(repo)), Some(tipo)) = (novedad.get("repo"), tipo) else {
            continue;
        };
        if !RE_REPO.is_match(repo) {
            continue;
        }
        let bajo = repo.to_ascii_lowercase();
        let archivado = novedad.get("archivado") == Some(&Value::Bool(true));
        let licencia = licencia_spdx(novedad.get("licencia"));
        // La última ficha con ese repo, como el `dict` que el original va pisando.
        if let Some(&(_, i)) = por_repo.iter().rev().find(|(r, _)| *r == bajo) {
            let curada = &mut fichas[i];
            if archivado {
                curada.insert("madurez".to_owned(), json!("Archivado"));
                curada.insert("archivado".to_owned(), json!(true));
                curada.insert("alerta_archivado".to_owned(), json!(true));
            }
            if curada.get("licencia") == Some(&json!("No verificada"))
                && licencia != "No verificada"
            {
                curada.insert("licencia".to_owned(), json!(licencia));
                curada.insert("licencia_fuente".to_owned(), json!("GitHub API"));
            }
            if json_verdadero(novedad.get("actualizado")) {
                curada.insert(
                    "actualizado".to_owned(),
                    novedad.get("actualizado").cloned().unwrap_or(Value::Null),
                );
            }
            continue;
        }
        let mut id = identificador(repo);
        if por_id.contains(&id) {
            id.push_str("-github");
        }
        fichas.push(ficha_nueva(novedad, repo, tipo, &id, &licencia)?);
        por_repo.push((bajo, fichas.len() - 1));
        por_id.push(id);
    }
    ordenar(fichas, curados)
}

/// La ficha «En vigilancia» de una novedad que no está curada.
fn ficha_nueva(
    novedad: &Map<String, Value>,
    repo: &str,
    tipo: &str,
    id: &str,
    licencia: &str,
) -> Result<Map<String, Value>, Fallo> {
    let archivado = novedad.get("archivado") == Some(&Value::Bool(true));
    let mut mods = modalidades(novedad.get("modalidades"))?;
    mods.truncate(8);
    let resumen = texto_corto(novedad.get("resumen"), "", 400);
    let verificada = licencia != "No verificada";
    let mut ficha = Map::new();
    for (clave, valor) in [
        ("id", json!(id)),
        ("tipo", json!(tipo)),
        (
            "nombre",
            json!(texto_corto(
                novedad.get("nombre"),
                repo.rsplit('/').next().unwrap_or_default(),
                120
            )),
        ),
        ("repo", json!(repo)),
        ("enlace", json!(format!("https://github.com/{repo}"))),
        (
            "madurez",
            json!(if archivado {
                "Archivado"
            } else {
                "En vigilancia"
            }),
        ),
        ("licencia", json!(licencia)),
        (
            "licencia_fuente",
            if verificada {
                json!("GitHub API")
            } else {
                Value::Null
            },
        ),
        ("modalidades", Value::Array(mods)),
        (
            "requisitos",
            json!("No declarados; validar en la ficha del proyecto"),
        ),
        ("adaptador", Value::Null),
        ("archivado", json!(archivado)),
        ("alerta_archivado", json!(archivado)),
        ("compatibilidad_m5", json!("Sin prueba local")),
        (
            "resumen",
            if resumen.is_empty() {
                Value::Null
            } else {
                json!(resumen)
            },
        ),
        (
            "actualizado",
            novedad.get("actualizado").cloned().unwrap_or(Value::Null),
        ),
    ] {
        ficha.insert(clave.to_owned(), valor);
    }
    Ok(ficha)
}

/// El orden del original: las curadas en su orden y, detrás, las demás por alerta de archivado,
/// madurez y nombre plegado.
fn ordenar(fichas: Vec<Map<String, Value>>, curados: usize) -> Result<Vec<Value>, Fallo> {
    let madurez = |m: Option<&Value>| match m.and_then(Value::as_str) {
        Some("Archivado") => 0,
        Some("En vigilancia") => 1,
        Some("Experimental") => 2,
        Some("Verificado") => 3,
        _ => 4,
    };
    let mut claves = Vec::with_capacity(fichas.len());
    for (i, ficha) in fichas.into_iter().enumerate() {
        let clave = if i < curados {
            (0, i, false, 0, String::new())
        } else {
            let nombre = ficha
                .get("nombre")
                .and_then(Value::as_str)
                .unwrap_or_default();
            (
                1,
                0,
                ficha.get("alerta_archivado") != Some(&Value::Bool(true)),
                madurez(ficha.get("madurez")),
                casefold(nombre)?,
            )
        };
        claves.push((clave, ficha));
    }
    claves.sort_by(|a, b| a.0.cmp(&b.0));
    Ok(claves.into_iter().map(|(_, f)| Value::Object(f)).collect())
}
