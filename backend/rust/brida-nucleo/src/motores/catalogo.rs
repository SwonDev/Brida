//! Registro de motores (`motores.json` + motores integrados automáticamente), alias,
//! modalidades, preferencias, elegibilidad de instalación, auditoría de mantenimiento y validación
//! de esquema (`gestor_modelos/motores.py`).

use std::collections::BTreeSet;
use std::path::Path;
use std::sync::OnceLock;

use regex::Regex;
use serde_json::{Map, Value};

use super::compilar_regex;
use crate::RutasBrida;
use crate::idioma;
use crate::json_py::verdadero;
use crate::motores::ErrorMotor;
use crate::motores::decisiones;
use crate::motores::estado::sin_frenos;
use crate::motores::seguimiento;
use crate::motores::versiones::{
    CANAL_CONGELADA, CANAL_ESTABLE, CANAL_FIJADA, CANAL_VERIFICADA, TIPOS_ORIGEN,
    VERSIONADOS_PERMITIDOS, canal, congelacion, descarte, es_commit, es_nombre_seguro, es_sha256,
    es_version_estable, esta_fijado, fijacion, repr_valor, sin_v, ultima_verificada_de,
    version_fijada_de,
};
use crate::posix;
use crate::util;

/// Marcador de la raíz de runtimes dedicados en `motores.json`.
pub const RAIZ_DEDICADOS: &str = "{runtimes_dedicados}";

/// Subtipos admitidos para la modalidad de voz.
pub const SUBTIPOS_VOZ: [&str; 5] = ["tts", "stt", "tiempo_real", "clonacion", "conversion"];

/// Campos obligatorios de `mantenimiento` en un motor `actualizador`.
pub const CAMPOS_MANTENIMIENTO: [&str; 6] = [
    "estado",
    "fuente",
    "version",
    "verificacion",
    "rollback",
    "responsable",
];
/// Campo opcional de motivo cuando las garantías son insuficientes.
pub const MOTIVO_MANTENIMIENTO: &str = "motivo";
/// Campo de excepción tipada al canal estable (solo llama.cpp).
pub const CAMPO_CANAL_ESTABLE_EXCEPCIONAL: &str = "canal_estable_excepcional";
/// Estados admitidos de `mantenimiento.estado`.
pub const ESTADOS_MANTENIMIENTO: [&str; 4] =
    ["verificado", "fijado", "externo", "sin_actualizador"];
/// Tipos admitidos de `mantenimiento.fuente.tipo`.
pub const TIPOS_FUENTE: [&str; 4] = ["github_release", "feed_firmado", "pypi", "otro"];
/// Tipos admitidos de `mantenimiento.verificacion.tipo`.
pub const TIPOS_VERIFICACION: [&str; 4] = [
    "sha256_fijo",
    "digest_asset_publicado",
    "firma_ed25519",
    "commit_exacto",
];

/// Archivo de estado de motores integrados automáticamente.
pub const ARCHIVO_INTEGRADOS: &str = "motores-integrados.json";

/// Motivo fijo de congelación de un motor integrado automáticamente.
const CONGELADA_INTEGRADO: &str =
    "versión fijada al integrarlo: solo cambia con un pin nuevo del catálogo de confianza";

/// Licencias permisivas admitidas para motores integrados (`motores_descriptor.LICENCIAS`).
const LICENCIAS_INTEGRADO: [&str; 7] = [
    "MIT",
    "Apache-2.0",
    "BSD-2-Clause",
    "BSD-3-Clause",
    "ISC",
    "Zlib",
    "0BSD",
];
const MARCADORES_DESCRIPTOR: [&str; 4] = ["{modelo}", "{host}", "{puerto}", "{api_key}"];
const CLAVES_DESCRIPTOR: [&str; 15] = [
    "version",
    "nombre",
    "repo",
    "asset",
    "binario",
    "orden",
    "salud",
    "cache_modelos",
    "formatos",
    "modelo_como",
    "modelo_prueba",
    "requisitos",
    "licencia",
    "verificacion",
    "autenticacion_interna",
];
const MAX_GIB_PRUEBA: f64 = 8.0;

fn re_ref_fuente() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| compilar_regex(r"\A(?:[A-Za-z0-9._-]+/[A-Za-z0-9._-]+|https://\S+)\z"))
}

fn re_repo() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| {
        compilar_regex(r"\A[A-Za-z0-9][A-Za-z0-9._-]{0,99}/[A-Za-z0-9][A-Za-z0-9._-]{0,99}\z")
    })
}

fn re_argumento() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| compilar_regex(r"\A[A-Za-z0-9_./:=-]{1,80}\z"))
}

fn re_salud() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| compilar_regex(r"\A/[A-Za-z0-9_./-]{0,60}\z"))
}

fn re_variable() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| {
        compilar_regex(
            r"\A[A-Z][A-Z0-9]{0,30}(?:_[A-Z0-9]{1,30}){0,4}_(?:CACHE|CACHE_DIR|MODELS|MODELS_DIR)\z",
        )
    })
}

fn re_formato() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| compilar_regex(r"\A[a-z0-9][a-z0-9-]{1,30}\z"))
}

fn re_macos_min() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| compilar_regex(r"\A[0-9]{2}(?:\.[0-9])?\z"))
}

fn re_no_alnum() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| compilar_regex(r"[^a-z0-9]+"))
}

/// Modalidades derivadas de `tipo` cuando el motor no declara `modalidades`.
pub fn modalidades_por_tipo(tipo: &str) -> &'static [&'static str] {
    match tipo {
        "chat" => &["texto", "codigo", "multimodal"],
        "imagen" => &["imagen"],
        "video" => &["video"],
        "audio" => &["audio_voz", "musica"],
        "3d" => &["3d"],
        "embeddings" => &["embeddings"],
        "decision" => &["decision"],
        _ => &[],
    }
}

/// Preferencia de motores por modalidad/clave (`PREFERENCIA` de `motores.py`).
pub fn preferencia_modalidad(clave: &str) -> &'static [&'static str] {
    match clave {
        "imagen" => &["comfyui", "mflux", "sd-cpp"],
        "imagen-flux" => &["mflux", "comfyui"],
        "video" => &["comfyui", "fastvideo"],
        "video-fasth3" => &["fastvideo", "comfyui"],
        "musica" => &["acemusic", "mlx-audio", "acestep", "yue"],
        "musica-comfyui" => &["comfyui"],
        "3d" => &["trellis-silicon", "idol-sdk", "sculta"],
        "audio_voz" => &["mlx-audio", "whisper-cpp", "haru-mlx", "seed-vc", "rvc"],
        "audio_voz-tts" | "audio_voz-clonacion" => &["mlx-audio"],
        "audio_voz-stt" | "audio_voz-stt-lotes" => &["mlx-audio", "whisper-cpp"],
        "audio_voz-tiempo_real" => &["haru-mlx", "mlx-audio"],
        "audio_voz-conversion" => &["seed-vc", "rvc"],
        "embeddings" => &["egemma"],
        "decision" => &["laya-mlx"],
        _ => &[],
    }
}

/// Declaración exacta requerida para el canal estable excepcional de `llamacpp`.
pub fn declaracion_canal_llama_cpp() -> Value {
    let mut mapa = Map::new();
    mapa.insert("tipo".to_owned(), Value::from("compilacion_b_verificada"));
    mapa.insert("patron".to_owned(), Value::from("^b[0-9]{5,}$"));
    mapa.insert(
        "verificacion".to_owned(),
        Value::from("digest_asset_publicado"),
    );
    mapa.insert("prueba_humo".to_owned(), Value::from("metal"));
    Value::Object(mapa)
}

/// Raíz del paquete Python (`backend`) a partir del entorno de `rutas`.
pub fn raiz_backend(rutas: &RutasBrida) -> String {
    rutas.entorno().backend().map_or_else(
        || posix::unir(rutas.home(), &[".local", "lib"]),
        str::to_owned,
    )
}

/// `rutas.orden_propia(nombre)`: la orden de Brida que viaja con el paquete, en la app o en el repositorio.
/// `GESTOR_BIN` manda, como `GESTOR_LIB` con el paquete.
pub fn orden_propia(rutas: &RutasBrida, nombre: &str) -> String {
    let entorno = rutas.entorno();
    entorno.var_no_vacia("GESTOR_BIN").map_or_else(
        || posix::unir(&entorno.real(&raiz_backend(rutas)), &["bin", nombre]),
        |carpeta| posix::unir(carpeta, &[nombre]),
    )
}

/// `rutas.herramienta_app(nombre)`: un programa que viaja en la app junto a su Python (`uv`, `uvx`); puede no existir.
pub fn herramienta_app(rutas: &RutasBrida, nombre: &str) -> String {
    let backend = rutas.entorno().real(&raiz_backend(rutas));
    posix::unir(&posix::directorio(&backend), &["herramientas", nombre])
}

/// `rutas.PYTHON_CONTROL`: lanza Python con el intérprete del control que viaja con el paquete.
pub fn python_control(rutas: &RutasBrida) -> String {
    posix::unir(
        &rutas.entorno().real(&raiz_backend(rutas)),
        &["python-control"],
    )
}

/// Ruta de `gestor_modelos/motores.json` para estas `rutas`.
pub fn ruta_registro_json(rutas: &RutasBrida) -> String {
    posix::unir(&raiz_backend(rutas), &["gestor_modelos", "motores.json"])
}

/// Estado leído de `motores-integrados.json` (`motores_genericos.leer()`).
#[derive(Debug, Clone, PartialEq)]
pub struct EstadoIntegrados {
    /// Si la integración automática está habilitada (por defecto `true`).
    pub automatica: bool,
    /// Fichas por identificador (solo las que son objetos JSON).
    pub motores: Map<String, Value>,
}

/// Lee `motores-integrados.json` como `motores_genericos.leer()`.
pub fn leer_motores_integrados(rutas: &RutasBrida) -> EstadoIntegrados {
    let ruta = rutas.estado(ARCHIVO_INTEGRADOS);
    let leido = util::leer_json(Path::new(&ruta));
    let Some(Value::Object(datos)) = leido else {
        return EstadoIntegrados {
            automatica: true,
            motores: Map::new(),
        };
    };
    let automatica = datos.get("automatica") != Some(&Value::Bool(false));
    let mut motores = Map::new();
    if let Some(Value::Object(fichas)) = datos.get("motores") {
        for (k, v) in fichas {
            if v.is_object() {
                motores.insert(k.clone(), v.clone());
            }
        }
    }
    EstadoIntegrados {
        automatica,
        motores,
    }
}

/// Identificador estable de un motor integrado desde su `dueño/repo` (`motores_descriptor.identificador`).
pub fn identificador_generico(repo: &str) -> String {
    let repo_min = repo.to_lowercase();
    let limpio = re_no_alnum().replace_all(&repo_min, "-");
    let recortado = limpio.trim_matches('-');
    let completo = format!("gen-{recortado}");
    let prefijo: String = completo.chars().take(64).collect();
    prefijo.trim_end_matches('-').to_owned()
}

#[expect(
    clippy::fn_params_excessive_bools,
    reason = "predicado interno equivalente a exigir(condicion, que) de motores_descriptor.py"
)]
fn exigir_descriptor(cond: bool, que: &str) -> Result<(), ErrorMotor> {
    if cond {
        Ok(())
    } else {
        Err(ErrorMotor::sin_motor(format!(
            "descriptor no válido: {que}"
        )))
    }
}

fn validar_orden_descriptor(orden: Option<&Vec<Value>>) -> Result<(), ErrorMotor> {
    let Some(orden) = orden.filter(|o| !o.is_empty() && o.len() <= 20) else {
        return Err(ErrorMotor::sin_motor("descriptor no válido: orden"));
    };
    let mut argumentos = Vec::with_capacity(orden.len());
    for item in orden {
        let Some(arg) = item.as_str() else {
            return Err(ErrorMotor::sin_motor("descriptor no válido: orden"));
        };
        argumentos.push(arg);
    }
    for &arg in &argumentos {
        let mut resto = arg.to_owned();
        for marcador in MARCADORES_DESCRIPTOR {
            resto = resto.replace(marcador, "x");
        }
        if !re_argumento().is_match(&resto) || resto.contains("0.0.0.0") || resto.contains("::") {
            let muestra: String = arg.chars().take(40).collect();
            return Err(ErrorMotor::sin_motor(format!(
                "descriptor no válido: argumento no permitido en la orden ('{muestra}')"
            )));
        }
    }
    let todos_marcadores = MARCADORES_DESCRIPTOR.iter().all(|m| {
        argumentos
            .iter()
            .map(|a| a.matches(m).count())
            .sum::<usize>()
            == 1
    });
    exigir_descriptor(
        todos_marcadores,
        "la orden necesita una vez {modelo}, {host}, {puerto} y {api_key}",
    )?;
    let api_key_tras_flag = argumentos
        .windows(2)
        .any(|par| par[0] == "--api-key" && par[1] == "{api_key}");
    exigir_descriptor(api_key_tras_flag, "{api_key} debe seguir a --api-key")
}

fn validar_metadatos_descriptor(obj: &Map<String, Value>) -> Result<(), ErrorMotor> {
    let prueba_ok = match obj.get("modelo_prueba") {
        Some(Value::Null) => true,
        Some(Value::Object(p)) => {
            let claves_p: BTreeSet<&str> = p.keys().map(String::as_str).collect();
            let esp_p: BTreeSet<&str> = ["repo", "revision", "patrones", "gib"]
                .into_iter()
                .collect();
            claves_p == esp_p
                && p.get("repo")
                    .and_then(Value::as_str)
                    .is_some_and(|r| re_repo().is_match(r))
                && p.get("revision")
                    .and_then(Value::as_str)
                    .is_some_and(es_commit)
                && p.get("patrones")
                    .and_then(Value::as_array)
                    .is_some_and(|a| !a.is_empty())
                && p.get("gib")
                    .and_then(Value::as_f64)
                    .is_some_and(|g| g > 0.0 && g <= MAX_GIB_PRUEBA)
        }
        _ => false,
    };
    exigir_descriptor(prueba_ok, "modelo_prueba")?;
    let req_ok = match obj.get("requisitos") {
        Some(Value::Object(r)) => {
            let claves_r: BTreeSet<&str> = r.keys().map(String::as_str).collect();
            let esp_r: BTreeSet<&str> = ["macos_min", "chip"].into_iter().collect();
            claves_r == esp_r
                && r.get("macos_min")
                    .and_then(Value::as_str)
                    .is_some_and(|m| re_macos_min().is_match(m))
                && r.get("chip").and_then(Value::as_str) == Some("apple_silicon")
        }
        _ => false,
    };
    exigir_descriptor(req_ok, "requisitos")?;
    exigir_descriptor(
        obj.get("licencia")
            .and_then(Value::as_str)
            .is_some_and(|l| LICENCIAS_INTEGRADO.contains(&l)),
        "licencia no permisiva",
    )?;
    let verificacion = obj.get("verificacion").and_then(Value::as_object);
    exigir_descriptor(
        verificacion.is_some_and(|v| v.len() == 1)
            && matches!(
                tipo_verificacion(obj),
                Some("digest_asset_publicado" | "commit_exacto")
            ),
        "sin verificación de integridad no se integra",
    )
}

/// Valida el descriptor de un motor integrado (`motores_descriptor.validar`).
///
/// # Errors
///
/// `SinMotor` con el primer campo que incumple el contrato del descriptor.
pub fn validar_descriptor(d: Option<&Value>) -> Result<&Map<String, Value>, ErrorMotor> {
    let Some(Value::Object(obj)) = d else {
        return Err(ErrorMotor::sin_motor(
            "descriptor no válido: claves o versión inesperadas",
        ));
    };
    let claves_obj: BTreeSet<&str> = obj.keys().map(String::as_str).collect();
    let claves_esp: BTreeSet<&str> = CLAVES_DESCRIPTOR.into_iter().collect();
    exigir_descriptor(
        claves_obj == claves_esp && crate::json_py::igual_a_uno(obj.get("version")),
        "claves o versión inesperadas",
    )?;
    exigir_descriptor(
        obj.get("autenticacion_interna").and_then(Value::as_str) == Some("api_key_argv"),
        "este motor no admite autenticación interna",
    )?;
    let nombre = obj.get("nombre").and_then(Value::as_str);
    exigir_descriptor(
        nombre.is_some_and(|n| !n.is_empty() && n.chars().count() <= 80),
        "nombre",
    )?;
    let repo = obj.get("repo").and_then(Value::as_str);
    exigir_descriptor(
        repo.is_some_and(|r| re_repo().is_match(r) && !r.contains("..")),
        "repo",
    )?;
    let asset = obj.get("asset").and_then(Value::as_str);
    exigir_descriptor(
        asset.is_some_and(|a| !a.is_empty() && a.chars().count() <= 300),
        "asset",
    )?;
    exigir_descriptor(
        Regex::new(asset.unwrap_or("")).is_ok(),
        "el patrón del asset no es una expresión regular",
    )?;
    exigir_descriptor(
        obj.get("binario")
            .and_then(Value::as_str)
            .is_some_and(es_nombre_seguro),
        "binario",
    )?;
    validar_orden_descriptor(obj.get("orden").and_then(Value::as_array))?;
    exigir_descriptor(
        obj.get("salud")
            .and_then(Value::as_str)
            .is_some_and(|s| re_salud().is_match(s) && !s.contains("..")),
        "salud",
    )?;
    exigir_descriptor(
        obj.get("cache_modelos")
            .and_then(Value::as_array)
            .is_some_and(|c| {
                c.len() <= 6
                    && c.iter().all(|v| {
                        v.as_str().is_some_and(|s| {
                            re_variable().is_match(s)
                                && !s.starts_with("DYLD")
                                && !s.starts_with("LD_")
                                && !s.starts_with("XDG")
                        })
                    })
            }),
        "cache_modelos",
    )?;
    exigir_descriptor(
        obj.get("formatos")
            .and_then(Value::as_array)
            .is_some_and(|f| {
                !f.is_empty()
                    && f.iter()
                        .all(|x| x.as_str().is_some_and(|s| re_formato().is_match(s)))
            }),
        "formatos",
    )?;
    exigir_descriptor(
        matches!(
            obj.get("modelo_como").and_then(Value::as_str),
            Some("ruta" | "repo")
        ),
        "modelo_como",
    )?;
    validar_metadatos_descriptor(obj)?;
    Ok(obj)
}

fn tipo_verificacion(descriptor: &Map<String, Value>) -> Option<&str> {
    descriptor.get("verificacion")?.get("tipo")?.as_str()
}

/// El origen de un motor integrado que publica su programa: la versión y la suma comprobadas al integrarlo.
fn origen_publicado(
    d: &Map<String, Value>,
    ficha: &Map<String, Value>,
    repo: &str,
    version: &str,
) -> Map<String, Value> {
    let mut congelada = Map::new();
    congelada.insert("motivo".to_owned(), Value::from(CONGELADA_INTEGRADO));
    let mut origen = Map::new();
    origen.insert("tipo".to_owned(), Value::from("github-release"));
    origen.insert("repo".to_owned(), Value::from(repo));
    origen.insert(
        "asset".to_owned(),
        d.get("asset").cloned().unwrap_or(Value::Null),
    );
    origen.insert("verificacion".to_owned(), Value::from("digest"));
    origen.insert("version_fijada".to_owned(), Value::from(version));
    origen.insert("congelada".to_owned(), Value::Object(congelada));
    if crate::json_py::verdadero(ficha.get("atestacion")) {
        origen.insert("atestacion_github".to_owned(), Value::Bool(true));
    }
    origen
}

/// Construye la entrada de registro para una ficha de motor integrado (`motores_genericos.entrada_registro`).
/// `curado` es la ficha del registro cuando se trata de una versión nueva de un motor que Brida ya sigue.
///
/// # Errors
///
/// `SinMotor` si el descriptor no valida, la versión no es estable o se compila sin receta en el registro.
pub fn entrada_registro_generico(
    ficha: &Map<String, Value>,
    curado: Option<&Value>,
) -> Result<Value, ErrorMotor> {
    let d = validar_descriptor(ficha.get("descriptor"))?;
    let version = sin_v(ficha.get("version").and_then(Value::as_str).unwrap_or(""));
    if !es_version_estable(&version) {
        return Err(ErrorMotor::sin_motor("la versión integrada no es estable"));
    }
    let repo = d.get("repo").and_then(Value::as_str).unwrap_or("");
    let compilado = tipo_verificacion(d) == Some("commit_exacto");
    let origen = if compilado {
        let curado = curado.ok_or_else(|| {
            ErrorMotor::sin_motor("solo se compila un motor con su receta en el registro")
        })?;
        let etiqueta = format!("v{version}");
        seguimiento::origen_compilado(curado, ficha.get("fuente"), &etiqueta, CONGELADA_INTEGRADO)?
    } else {
        origen_publicado(d, ficha, repo, &version)
    };
    let mut entrada = Map::new();
    entrada.insert(
        "nombre".to_owned(),
        d.get("nombre").cloned().unwrap_or(Value::Null),
    );
    entrada.insert("tipo".to_owned(), Value::from("chat"));
    entrada.insert(
        "formatos".to_owned(),
        d.get("formatos").cloned().unwrap_or(Value::Null),
    );
    entrada.insert("modalidades".to_owned(), Value::from(vec!["texto"]));
    entrada.insert("gestion".to_owned(), Value::from("registro"));
    entrada.insert("clase".to_owned(), Value::from("runtime_dedicado"));
    entrada.insert(
        "binario".to_owned(),
        d.get("binario").cloned().unwrap_or(Value::Null),
    );
    entrada.insert(
        "licencia".to_owned(),
        d.get("licencia").cloned().unwrap_or(Value::Null),
    );
    entrada.insert("origen".to_owned(), Value::Object(origen));
    entrada.insert("descriptor".to_owned(), Value::Object(d.clone()));
    entrada.insert(
        "nota".to_owned(),
        Value::from(if compilado {
            format!(
                "Integrado desde github.com/{repo} tras verificar su código y compilarlo en este Mac \
                 sin red saliente."
            )
        } else {
            format!(
                "Integrado desde github.com/{repo} tras verificar su sha256 y probarlo en este Mac \
                 sin red saliente."
            )
        }),
    );
    Ok(Value::Object(entrada))
}

/// Entradas de registro de los motores integrados que no colisionan con `curados`. La única que lo sustituye es la
/// de un motor que Brida sigue porque aún no tenía servidor.
fn entradas_genericas(rutas: &RutasBrida, curados: &Map<String, Value>) -> Map<String, Value> {
    let fichas = leer_motores_integrados(rutas).motores;
    if fichas.is_empty() {
        return Map::new();
    }
    let repos: BTreeSet<String> = curados
        .values()
        .filter_map(Value::as_object)
        .filter_map(|m| m.get("origen").and_then(Value::as_object))
        .filter_map(|o| o.get("repo").and_then(Value::as_str))
        .map(str::to_lowercase)
        .collect();
    let mut salida = Map::new();
    for (ident, ficha_val) in &fichas {
        let Some(ficha) = ficha_val.as_object() else {
            continue;
        };
        let estado = ficha.get("estado").and_then(Value::as_str);
        let curado = curados.get(ident);
        let seguido = seguimiento::repo_seguido(curado);
        if !matches!(estado, Some("probando" | "integrado"))
            || (curado.is_some() && seguido.is_none())
        {
            continue;
        }
        let Ok(entrada) = entrada_registro_generico(ficha, curado) else {
            continue;
        };
        let repo = entrada
            .get("descriptor")
            .and_then(|o| o.get("repo"))
            .and_then(Value::as_str)
            .unwrap_or("");
        let admitida = match &seguido {
            Some(suyo) => repo.to_lowercase() == *suyo,
            None => *ident == identificador_generico(repo) && !repos.contains(&repo.to_lowercase()),
        };
        if admitida {
            salida.insert(ident.clone(), entrada);
        }
    }
    salida
}

/// Carga el registro curado desde una ruta de `motores.json` (sin las claves `_`).
///
/// # Errors
///
/// `SinMotor` si el archivo no se puede leer o no es un objeto JSON válido.
pub fn cargar_curado(ruta: &Path) -> Result<Map<String, Value>, ErrorMotor> {
    let texto = std::fs::read_to_string(ruta)
        .map_err(|e| ErrorMotor::sin_motor(format!("no se puede leer {}: {e}", ruta.display())))?;
    let valor: Value = serde_json::from_str(&texto).map_err(|e| {
        ErrorMotor::sin_motor(format!("{} no es un JSON válido: {e}", ruta.display()))
    })?;
    let Value::Object(mapa) = valor else {
        return Err(ErrorMotor::sin_motor(format!(
            "{} no es un objeto JSON",
            ruta.display()
        )));
    };
    let mut curados = Map::new();
    for (k, v) in mapa {
        if !k.starts_with('_') {
            curados.insert(k, v);
        }
    }
    Ok(curados)
}

/// `registro()`: registro curado de `motores.json` más los motores integrados automáticamente
/// (que nunca pisan a los curados), en el mismo orden `{**integrados, **curados}`. El que la persona
/// desinstaló lleva `desinstalado` ([`super::desinstalados`]).
///
/// # Errors
///
/// `SinMotor` si `motores.json` no se puede leer o parsear.
pub fn registro(rutas: &RutasBrida) -> Result<Map<String, Value>, ErrorMotor> {
    let ruta = ruta_registro_json(rutas);
    registro_desde(rutas, Path::new(&ruta))
}

/// Como [`registro`], indicando explícitamente la ruta de `motores.json` (útil en pruebas).
///
/// # Errors
///
/// Los de [`cargar_curado`].
pub fn registro_desde(
    rutas: &RutasBrida,
    ruta_motores_json: &Path,
) -> Result<Map<String, Value>, ErrorMotor> {
    let curados = cargar_curado(ruta_motores_json)?;
    let mut combinado = entradas_genericas(rutas, &curados);
    for (k, v) in curados {
        combinado.entry(k).or_insert(v);
    }
    super::desinstalados::anotar_en(rutas, &mut combinado);
    Ok(combinado)
}

/// `resolver(ident)`: resuelve un alias (`idol` → `idol-sdk`, `haru` → `haru-mlx`, etc.).
pub fn resolver(reg: &Map<String, Value>, ident: &str) -> String {
    if reg.contains_key(ident) {
        return ident.to_owned();
    }
    for (k, v) in reg {
        if let Some(alias) = v
            .as_object()
            .and_then(|o| o.get("alias"))
            .and_then(Value::as_array)
            && alias.iter().any(|a| a.as_str() == Some(ident))
        {
            return k.clone();
        }
    }
    ident.to_owned()
}

/// `es_dedicado(ident)`: `clase == "runtime_dedicado"` y `gestion == "registro"`.
pub fn es_dedicado(reg: &Map<String, Value>, ident: &str) -> bool {
    let Some(m) = reg.get(ident).and_then(Value::as_object) else {
        return false;
    };
    m.get("clase").and_then(Value::as_str) == Some("runtime_dedicado")
        && m.get("gestion").and_then(Value::as_str) == Some("registro")
}

/// `_instalable_spec(m)`: `motor instalar` sabe instalarla y no está bloqueada
/// ni retirada.
pub fn instalable_spec(m: &Map<String, Value>) -> bool {
    !crate::json_py::verdadero(m.get("bloqueo")) && admite_instalacion(m)
}

/// `_instalable_spec({**m, "bloqueo": None})`: `motor instalar` sabría instalarla si no
/// estuviera bloqueada.
pub fn admite_instalacion(m: &Map<String, Value>) -> bool {
    let gestion = m.get("gestion").and_then(Value::as_str);
    let retirado = crate::json_py::verdadero(m.get("retirado"));
    let tipo = m
        .get("origen")
        .and_then(Value::as_object)
        .and_then(|o| o.get("tipo"))
        .and_then(Value::as_str);
    gestion == Some("registro") && !retirado && tipo.is_some_and(|t| TIPOS_ORIGEN.contains(&t))
}

/// `instalable(ident, reg)`.
pub fn instalable(reg: &Map<String, Value>, ident: &str) -> bool {
    let clave = resolver(reg, ident);
    reg.get(&clave)
        .and_then(Value::as_object)
        .is_some_and(instalable_spec)
}

/// `motivo_no_instalable(ident, reg)`: motivo legible o `None` si sí es instalable.
pub fn motivo_no_instalable(reg: &Map<String, Value>, ident: &str, codigo: &str) -> Option<String> {
    let clave = resolver(reg, ident);
    let Some(m) = reg.get(&clave).and_then(Value::as_object) else {
        return Some(idioma::texto("motivo_no_esta_en_registro", codigo, &[]));
    };
    if m.is_empty() {
        return Some(idioma::texto("motivo_no_esta_en_registro", codigo, &[]));
    }
    if crate::json_py::verdadero(m.get("retirado")) {
        return Some(idioma::texto("motivo_retirado_catalogo", codigo, &[]));
    }
    if crate::json_py::verdadero(m.get("bloqueo")) {
        let detalle = m
            .get("bloqueo")
            .and_then(Value::as_object)
            .and_then(|b| b.get("motivo"))
            .filter(|v| crate::json_py::verdadero(Some(v)))
            .map(crate::motores::versiones::valor_como_texto);
        let bloqueado = idioma::texto("motivo_bloqueado", codigo, &[]);
        return Some(match detalle {
            Some(d) => format!("{bloqueado}: {d}"),
            None => bloqueado,
        });
    }
    let gestion = m.get("gestion").and_then(Value::as_str);
    if gestion == Some("registro") {
        let tipo = m
            .get("origen")
            .and_then(Value::as_object)
            .and_then(|o| o.get("tipo"))
            .and_then(Value::as_str);
        if tipo.is_none_or(|t| !TIPOS_ORIGEN.contains(&t)) {
            return Some(idioma::texto("motivo_origen_no_permite", codigo, &[]));
        }
        return None;
    }
    Some(match gestion.unwrap_or("") {
        "conocido" => idioma::texto("motivo_gestion_conocido", codigo, &[]),
        "actualizador" => idioma::texto("motivo_gestion_actualizador", codigo, &[]),
        "servicio" => idioma::texto("motivo_gestion_servicio", codigo, &[]),
        _ => idioma::texto("motivo_gestion_desconocido", codigo, &[]),
    })
}

/// `modalidades(ident)`: declaradas en la entrada o derivadas de su `tipo`.
pub fn modalidades(reg: &Map<String, Value>, ident: &str) -> Vec<String> {
    let clave = resolver(reg, ident);
    let Some(m) = reg.get(&clave).and_then(Value::as_object) else {
        return Vec::new();
    };
    if let Some(declaradas) = m.get("modalidades").and_then(Value::as_array) {
        return declaradas
            .iter()
            .filter_map(Value::as_str)
            .map(str::to_owned)
            .collect();
    }
    let tipo = m.get("tipo").and_then(Value::as_str).unwrap_or("");
    modalidades_por_tipo(tipo)
        .iter()
        .map(|s| (*s).to_owned())
        .collect()
}

/// `_bin_actualizador(nombre)` usando el entorno de `rutas`.
pub fn bin_actualizador(rutas: &RutasBrida, nombre: &str) -> String {
    let propia = orden_propia(rutas, nombre);
    if posix::es_archivo(&propia) {
        return propia;
    }
    if let Some(path) = rutas.entorno().var("PATH") {
        for dir in path.split(':').filter(|d| !d.is_empty()) {
            let cand = posix::unir(dir, &[nombre]);
            if posix::es_archivo(&cand) {
                return cand;
            }
        }
    }
    propia
}

/// Cómo se busca el identificador en un catálogo: resolviendo alias o por clave exacta.
#[non_exhaustive]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ResolucionAlias {
    /// Resuelve alias del registro (`idol` → `idol-sdk`).
    Resolver,
    /// Busca la clave tal cual sin resolver alias (como cuando en Python se pasa `catalogo=…`).
    Exacto,
}

fn validar_verificacion_mantenimiento(
    ident: &str,
    verificacion: Option<&Value>,
) -> Result<(), ErrorMotor> {
    let Some(v) = verificacion else {
        return Ok(());
    };
    let Some(vobj) = v.as_object() else {
        return Err(ErrorMotor::sin_motor(format!(
            "{ident}: mantenimiento.verificacion es {{tipo: {}}} o null",
            TIPOS_VERIFICACION.join("|")
        )));
    };
    let Some(tipo) = vobj
        .get("tipo")
        .and_then(Value::as_str)
        .filter(|t| TIPOS_VERIFICACION.contains(t))
    else {
        return Err(ErrorMotor::sin_motor(format!(
            "{ident}: mantenimiento.verificacion es {{tipo: {}}} o null",
            TIPOS_VERIFICACION.join("|")
        )));
    };
    if tipo == "sha256_fijo"
        && !vobj
            .get("valor")
            .and_then(Value::as_str)
            .is_some_and(es_sha256)
    {
        return Err(ErrorMotor::sin_motor(format!(
            "{ident}: la verificación sha256_fijo exige un «valor» sha256 de 64 hexadecimales"
        )));
    }
    if tipo == "firma_ed25519"
        && vobj
            .get("clave")
            .and_then(Value::as_str)
            .is_none_or(|s| s.trim().is_empty())
        && vobj
            .get("referencia")
            .and_then(Value::as_str)
            .is_none_or(|s| s.trim().is_empty())
    {
        return Err(ErrorMotor::sin_motor(format!(
            "{ident}: la verificación firma_ed25519 exige la clave o la referencia del feed"
        )));
    }
    if tipo == "commit_exacto"
        && vobj
            .get("referencia")
            .and_then(Value::as_str)
            .is_none_or(|s| s.trim().is_empty())
    {
        return Err(ErrorMotor::sin_motor(format!(
            "{ident}: la verificación commit_exacto exige la referencia de dónde sale el commit"
        )));
    }
    Ok(())
}

fn validar_rollback_mantenimiento(
    ident: &str,
    rollback: Option<&Value>,
) -> Result<bool, ErrorMotor> {
    let Some(rb) = rollback else {
        return Ok(false);
    };
    let Some(robj) = rb.as_object() else {
        return Err(ErrorMotor::sin_motor(format!(
            "{ident}: mantenimiento.rollback es {{mecanismo, probado: bool}} o null"
        )));
    };
    let mec_ok = robj
        .get("mecanismo")
        .and_then(Value::as_str)
        .is_some_and(|s| !s.trim().is_empty());
    let Some(probado) = robj.get("probado").and_then(Value::as_bool) else {
        return Err(ErrorMotor::sin_motor(format!(
            "{ident}: mantenimiento.rollback es {{mecanismo, probado: bool}} o null"
        )));
    };
    if !mec_ok {
        return Err(ErrorMotor::sin_motor(format!(
            "{ident}: mantenimiento.rollback es {{mecanismo, probado: bool}} o null"
        )));
    }
    Ok(probado)
}

fn validar_excepcion_llamacpp(
    ident: &str,
    m: &Map<String, Value>,
    verificacion: Option<&Value>,
    excepcion: &Value,
) -> Result<(), ErrorMotor> {
    let origen = m.get("origen").and_then(Value::as_object);
    if ident != "llamacpp" {
        return Err(ErrorMotor::sin_motor(format!(
            "{ident}: el canal estable excepcional solo está permitido para llama.cpp"
        )));
    }
    if *excepcion != declaracion_canal_llama_cpp() {
        return Err(ErrorMotor::sin_motor(
            "llamacpp: canal_estable_excepcional debe declarar la build b verificada con humo Metal",
        ));
    }
    let verif_ok = verificacion
        .and_then(Value::as_object)
        .and_then(|v| v.get("tipo"))
        .and_then(Value::as_str)
        == Some("digest_asset_publicado");
    if m.get("actualizador").and_then(Value::as_str) != Some("runtimes-locales")
        || origen.and_then(|o| o.get("tipo")).and_then(Value::as_str) != Some("github-release")
        || origen.and_then(|o| o.get("repo")).and_then(Value::as_str) != Some("ggml-org/llama.cpp")
        || !verif_ok
    {
        return Err(ErrorMotor::sin_motor(
            "llamacpp: la excepción requiere el updater y el digest oficial de ggml-org/llama.cpp",
        ));
    }
    Ok(())
}

fn validar_campos_mantenimiento(
    ident: &str,
    datos: &Map<String, Value>,
) -> Result<&'static str, ErrorMotor> {
    use std::fmt::Write as _;
    let esperados: BTreeSet<&str> = CAMPOS_MANTENIMIENTO.into_iter().collect();
    let presentes: BTreeSet<&str> = datos.keys().map(String::as_str).collect();
    let faltan: Vec<&str> = esperados.difference(&presentes).copied().collect();
    let sobran: Vec<&str> = presentes
        .iter()
        .copied()
        .filter(|k| {
            !esperados.contains(k)
                && *k != MOTIVO_MANTENIMIENTO
                && *k != CAMPO_CANAL_ESTABLE_EXCEPCIONAL
        })
        .collect();
    if !faltan.is_empty() || !sobran.is_empty() {
        let mut msg = format!(
            "{ident}: mantenimiento debe declarar exactamente {}",
            CAMPOS_MANTENIMIENTO.join(", ")
        );
        if !sobran.is_empty() {
            let _ = write!(msg, "; sobran: {}", sobran.join(", "));
        }
        if !faltan.is_empty() {
            let _ = write!(msg, "; faltan: {}", faltan.join(", "));
        }
        return Err(ErrorMotor::sin_motor(msg));
    }
    let estado = datos.get("estado");
    let Some(&estado_str) = estado
        .and_then(Value::as_str)
        .and_then(|e| ESTADOS_MANTENIMIENTO.iter().find(|&&v| v == e))
    else {
        return Err(ErrorMotor::sin_motor(format!(
            "{ident}: estado de mantenimiento desconocido: {}",
            estado.map_or_else(|| "None".to_owned(), repr_valor)
        )));
    };
    let Some(fuente) = datos.get("fuente").and_then(Value::as_object) else {
        return Err(ErrorMotor::sin_motor(format!(
            "{ident}: mantenimiento.fuente es {{tipo: github_release|feed_firmado|pypi|otro, ref}}"
        )));
    };
    if !fuente
        .get("tipo")
        .and_then(Value::as_str)
        .is_some_and(|t| TIPOS_FUENTE.contains(&t))
    {
        return Err(ErrorMotor::sin_motor(format!(
            "{ident}: mantenimiento.fuente es {{tipo: github_release|feed_firmado|pypi|otro, ref}}"
        )));
    }
    let ref_val = fuente.get("ref");
    if !ref_val
        .and_then(Value::as_str)
        .is_some_and(|r| re_ref_fuente().is_match(r))
    {
        return Err(ErrorMotor::sin_motor(format!(
            "{ident}: mantenimiento.fuente.ref es un repo (dueño/nombre) o una URL exacta: {}",
            ref_val.map_or_else(|| "None".to_owned(), repr_valor)
        )));
    }
    let version = datos.get("version").and_then(Value::as_str);
    if !version.is_some_and(|v| v == "ultima_estable" || es_version_estable(v) || es_commit(v)) {
        return Err(ErrorMotor::sin_motor(format!(
            "{ident}: mantenimiento.version es «ultima_estable» o una versión exacta (semver o commit)"
        )));
    }
    if datos
        .get("responsable")
        .and_then(Value::as_str)
        .is_none_or(|r| r.trim().is_empty())
    {
        return Err(ErrorMotor::sin_motor(format!(
            "{ident}: mantenimiento.responsable es obligatorio y no puede estar vacío"
        )));
    }
    Ok(estado_str)
}

/// `mantenimiento(ident, catalogo)`: auditoría estructurada de un motor `actualizador`.
///
/// # Errors
///
/// `SinMotor` si el motor no es `actualizador`, faltan/sobran campos, algún tipo es inválido o el
/// actualizador declarado no existe.
pub fn mantenimiento(
    rutas: &RutasBrida,
    reg: &Map<String, Value>,
    ident: &str,
    modo: ResolucionAlias,
) -> Result<Map<String, Value>, ErrorMotor> {
    let clave = match modo {
        ResolucionAlias::Resolver => resolver(reg, ident),
        ResolucionAlias::Exacto => ident.to_owned(),
    };
    let Some(m) = reg.get(&clave).and_then(Value::as_object) else {
        return Err(ErrorMotor::sin_motor(format!(
            "{ident}: no es un motor de gestión «actualizador»"
        )));
    };
    if m.get("gestion").and_then(Value::as_str) != Some("actualizador") {
        return Err(ErrorMotor::sin_motor(format!(
            "{ident}: no es un motor de gestión «actualizador»"
        )));
    }
    let Some(datos) = m.get("mantenimiento").and_then(Value::as_object) else {
        return Err(ErrorMotor::sin_motor(format!(
            "{ident}: mantenimiento debe declarar {}",
            CAMPOS_MANTENIMIENTO.join(", ")
        )));
    };
    let estado_str = validar_campos_mantenimiento(ident, datos)?;
    let verificacion = datos.get("verificacion").filter(|v| !v.is_null());
    validar_verificacion_mantenimiento(ident, verificacion)?;
    let rollback = datos.get("rollback").filter(|v| !v.is_null());
    let rollback_probado = validar_rollback_mantenimiento(ident, rollback)?;
    if let Some(excepcion) = datos
        .get(CAMPO_CANAL_ESTABLE_EXCEPCIONAL)
        .filter(|v| !v.is_null())
    {
        validar_excepcion_llamacpp(ident, m, verificacion, excepcion)?;
    }
    let insuficientes = verificacion.is_none() || rollback.is_none() || !rollback_probado;
    let motivo = datos.get(MOTIVO_MANTENIMIENTO).filter(|v| !v.is_null());
    if insuficientes {
        if motivo
            .and_then(Value::as_str)
            .is_none_or(|s| s.trim().is_empty())
        {
            return Err(ErrorMotor::sin_motor(format!(
                "{ident}: sin verificación o sin vuelta atrás probada, las garantías son \
                 insuficientes y exigen su motivo"
            )));
        }
    } else if motivo.is_some() {
        return Err(ErrorMotor::sin_motor(format!(
            "{ident}: el motivo de mantenimiento solo cabe con garantías insuficientes"
        )));
    }
    if estado_str != "sin_actualizador" {
        let script = m.get("actualizador");
        let existe = script
            .and_then(Value::as_str)
            .is_some_and(|s| posix::es_archivo(&bin_actualizador(rutas, s)));
        if !existe {
            return Err(ErrorMotor::sin_motor(format!(
                "{ident}: el actualizador declarado ({}) no existe; no se activa",
                script.map_or_else(|| "None".to_owned(), repr_valor)
            )));
        }
    }
    let mut salida = datos.clone();
    salida.insert(
        "garantias".to_owned(),
        Value::from(if insuficientes {
            "insuficientes"
        } else {
            "suficientes"
        }),
    );
    if insuficientes && let Some(texto) = motivo.and_then(Value::as_str) {
        salida.insert(MOTIVO_MANTENIMIENTO.to_owned(), Value::from(texto.trim()));
    }
    Ok(salida)
}

/// `canal_estable_excepcional(ident, catalogo)`.
///
/// # Errors
///
/// Los de [`mantenimiento`].
pub fn canal_estable_excepcional(
    rutas: &RutasBrida,
    reg: &Map<String, Value>,
    ident: &str,
    modo: ResolucionAlias,
) -> Result<Option<Map<String, Value>>, ErrorMotor> {
    if ident != "llamacpp" {
        return Ok(None);
    }
    let datos = mantenimiento(rutas, reg, ident, modo)?;
    if datos.get("garantias").and_then(Value::as_str) != Some("suficientes") {
        return Ok(None);
    }
    Ok(datos
        .get(CAMPO_CANAL_ESTABLE_EXCEPCIONAL)
        .and_then(Value::as_object)
        .cloned())
}

/// `motivo_sin_automatico(ident, catalogo)`.
pub fn motivo_sin_automatico(
    rutas: &RutasBrida,
    reg: &Map<String, Value>,
    ident: &str,
    modo: ResolucionAlias,
) -> Option<String> {
    // Una versión activa que no se puede leer no está decidida: se juzga por su registro.
    if decisiones::activa_autorizada(rutas, reg, ident).unwrap_or(false) {
        let codigo = idioma::resolver(rutas.entorno());
        return Some(idioma::texto("motor_en_uso_por_decision", codigo, &[]));
    }
    let clave = match modo {
        ResolucionAlias::Resolver => resolver(reg, ident),
        ResolucionAlias::Exacto => ident.to_owned(),
    };
    let m = reg.get(&clave).and_then(Value::as_object)?;
    if m.get("gestion").and_then(Value::as_str) != Some("actualizador") || sin_frenos(&clave) {
        return None;
    }
    let datos = match mantenimiento(rutas, reg, ident, modo) {
        Ok(d) => d,
        Err(e) => return Some(e.mensaje().to_owned()),
    };
    if datos.get("garantias").and_then(Value::as_str) == Some("insuficientes") {
        return datos
            .get(MOTIVO_MANTENIMIENTO)
            .and_then(Value::as_str)
            .map(str::to_owned);
    }
    let estado = datos.get("estado").and_then(Value::as_str).unwrap_or("");
    if !matches!(estado, "verificado" | "fijado") {
        return Some(format!("su estado de mantenimiento es «{estado}»"));
    }
    None
}

/// `solo_manual(ident, instalada, argumentos)`.
pub fn solo_manual(
    rutas: &RutasBrida,
    reg: &Map<String, Value>,
    ident: &str,
    instalada: &str,
    argumentos: &[&str],
) -> Option<String> {
    if instalada.is_empty() || argumentos.contains(&"--manual") {
        return None;
    }
    motivo_sin_automatico(rutas, reg, ident, ResolucionAlias::Resolver)
}

/// Un motor fijado explica por qué, y solo un motor fijado lo hace; un bloqueo o una retirada ya
/// llevan su propio motivo.
fn exigir_motivo_del_pin(
    m: &Map<String, Value>,
    clave: &str,
    congelada: Option<&Map<String, Value>>,
    fijacion: Option<&Map<String, Value>>,
) -> Result<(), ErrorMotor> {
    let fijado = esta_fijado(m)?;
    let parado = verdadero(m.get("bloqueo")) || verdadero(m.get("retirado"));
    if fijado && congelada.is_none() && fijacion.is_none() && !parado {
        return Err(ErrorMotor::sin_motor(format!(
            "{clave}: un motor fijado explica por qué en origen.fijacion o sigue la última estable"
        )));
    }
    if fijacion.is_some() && (congelada.is_some() || !fijado) {
        return Err(ErrorMotor::sin_motor(format!(
            "{clave}: origen.fijacion solo cabe en un motor fijado"
        )));
    }
    Ok(())
}

/// Cada canal de un motor del registro lleva los campos que necesita y ninguno que lo contradiga.
fn exigir_canal_coherente(
    clave: &str,
    origen: Option<&Map<String, Value>>,
    canal_m: &str,
    fijada: Option<&str>,
    verificada: Option<&str>,
    congelada: Option<&Map<String, Value>>,
) -> Result<(), ErrorMotor> {
    let tiene_vf_origen = origen
        .and_then(|o| o.get("version_fijada"))
        .is_some_and(|v| !v.is_null());
    if canal_m == CANAL_ESTABLE && (tiene_vf_origen || congelada.is_some()) {
        return Err(ErrorMotor::sin_motor(format!(
            "{clave}: el canal estable no admite version_fijada ni congelada"
        )));
    }
    if canal_m == CANAL_FIJADA {
        if fijada.is_none() {
            let tipo_commit =
                origen.and_then(|o| o.get("tipo")).and_then(Value::as_str) == Some("github-commit");
            let commit_ok = origen
                .and_then(|o| o.get("commit"))
                .and_then(Value::as_str)
                .is_some_and(es_commit);
            if !tipo_commit || !commit_ok {
                return Err(ErrorMotor::sin_motor(format!(
                    "{clave}: el canal fijado exige version_fijada o un commit de 40 hexadecimales"
                )));
            }
        }
        if congelada.is_some() {
            return Err(ErrorMotor::sin_motor(format!(
                "{clave}: el canal fijado no puede estar además congelado"
            )));
        }
    }
    if canal_m == CANAL_VERIFICADA {
        if verificada.is_none() {
            return Err(ErrorMotor::sin_motor(format!(
                "{clave}: el canal {CANAL_VERIFICADA} exige ultima_verificada"
            )));
        }
        if congelada.is_some() {
            return Err(ErrorMotor::sin_motor(format!(
                "{clave}: el canal {CANAL_VERIFICADA} no puede estar congelado"
            )));
        }
    }
    if canal_m == CANAL_CONGELADA && (congelada.is_none() || fijada.is_none()) {
        return Err(ErrorMotor::sin_motor(format!(
            "{clave}: una congelación exige congelada con motivo y version_fijada"
        )));
    }
    Ok(())
}

/// `esquema(ident, catalogo)`: valida canal, versión fijada, última verificada, congelación,
/// mantenimiento y descarte de una entrada del registro.
///
/// # Errors
///
/// `SinMotor` si el motor no existe o incumple cualquier regla de esquema.
pub fn esquema(
    rutas: &RutasBrida,
    reg: &Map<String, Value>,
    ident: &str,
    modo: ResolucionAlias,
) -> Result<Map<String, Value>, ErrorMotor> {
    let clave = match modo {
        ResolucionAlias::Resolver => resolver(reg, ident),
        ResolucionAlias::Exacto => ident.to_owned(),
    };
    let Some(m) = reg.get(&clave).and_then(Value::as_object) else {
        return Err(ErrorMotor::sin_motor(format!(
            "{ident}: no está en el registro"
        )));
    };
    if let Some(versionado_m) = m.get("versionado").filter(|v| !v.is_null())
        && !versionado_m
            .as_str()
            .is_some_and(|v| VERSIONADOS_PERMITIDOS.contains(&v))
    {
        return Err(ErrorMotor::sin_motor(format!(
            "{clave}: versionado desconocido: {}; admitidos: {}",
            repr_valor(versionado_m),
            VERSIONADOS_PERMITIDOS.join(", ")
        )));
    }
    let origen = m.get("origen").and_then(Value::as_object);
    let canal_m = canal(origen)?;
    let vf = version_fijada_de(origen, &clave)?;
    let uv = ultima_verificada_de(origen, &clave)?;
    let codigo = idioma::resolver(rutas.entorno());
    let cong = congelacion(origen, codigo)?;
    let fija = fijacion(origen, codigo)?;
    let gestion = m.get("gestion").cloned().unwrap_or(Value::Null);
    exigir_motivo_del_pin(m, &clave, cong.as_ref(), fija.as_ref())?;
    if gestion.as_str() == Some("registro") {
        exigir_canal_coherente(
            &clave,
            origen,
            canal_m,
            vf.as_deref(),
            uv.as_deref(),
            cong.as_ref(),
        )?;
    }
    let mut salida = Map::new();
    salida.insert("id".to_owned(), Value::from(clave.as_str()));
    salida.insert("gestion".to_owned(), gestion.clone());
    salida.insert("canal".to_owned(), Value::from(canal_m));
    salida.insert(
        "version_fijada".to_owned(),
        vf.map_or(Value::Null, Value::String),
    );
    salida.insert(
        "ultima_verificada".to_owned(),
        uv.map_or(Value::Null, Value::String),
    );
    salida.insert(
        "congelada".to_owned(),
        cong.map_or(Value::Null, Value::Object),
    );
    salida.insert(
        "fijacion".to_owned(),
        fija.map_or(Value::Null, Value::Object),
    );
    if gestion.as_str() == Some("actualizador") {
        salida.insert(
            "mantenimiento".to_owned(),
            Value::Object(mantenimiento(rutas, reg, &clave, modo)?),
        );
    }
    if let Some(datos_descarte) = descarte(m)? {
        salida.insert("descarte".to_owned(), Value::Object(datos_descarte));
    }
    Ok(salida)
}

#[cfg(test)]
mod pruebas {
    use serde_json::json;

    use super::*;

    #[test]
    fn un_commit_exacto_dice_de_donde_sale() {
        let con = json!({"tipo": "commit_exacto", "referencia": "fijado en Brida"});
        assert!(validar_verificacion_mantenimiento("m", Some(&con)).is_ok());
        for sin in [
            json!({"tipo": "commit_exacto"}),
            json!({"tipo": "commit_exacto", "referencia": " "}),
        ] {
            assert!(validar_verificacion_mantenimiento("m", Some(&sin)).is_err());
        }
    }
}
