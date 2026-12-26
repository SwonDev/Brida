//! Los escaneos de la biblioteca de `mcode-catalogo`: GGUF sueltos, MLX, oMLX, Qwegn y MTPLX, los
//! perfiles de Hermes y las piezas pequeñas (`id_desde_carpeta`, `elige_pesos`, `contexto_de`).
//!
//! Cada función devuelve `None` para declinar: un JSON con una forma con la que el original falla
//! (sin `try`) o que solo Python lee, un nombre que no es UTF-8, una carpeta que no se puede listar.

use std::collections::BTreeMap;
use std::fs;
use std::os::unix::ffi::OsStrExt as _;
use std::path::Path;
use std::sync::{LazyLock, OnceLock};

use regex::Regex;
use serde_json::{Map, Value, json};

use super::Contexto;
use brida_nucleo::json_py::verdadero;
use brida_nucleo::pesos_estado::{self, Estado};

/// `NO_SON_CHAT`, en minúsculas contra el nombre de la carpeta.
const NO_SON_CHAT: [&str; 6] = ["flux", "ideogram", "tts", "whisper", "loras", "embed"];
/// `CONTEXTOS_CONOCIDOS`, en orden (gana la primera que encaje).
const CONTEXTOS_CONOCIDOS: [(&str, i64); 5] = [
    ("lfm2.5-8b-a1b", 128_000),
    ("bonsai", 262_144),
    ("qwen3.6-35b", 131_072),
    ("ornith", 131_072),
    ("mimo-v2.6", 262_144),
];
const CONTEXTO_POR_DEFECTO: i64 = 32_768;
/// `IDS_CONOCIDOS`.
const IDS_CONOCIDOS: [(&str, &str); 4] = [
    ("ternary-bonsai-2-27b-guf", "bonsai2-27b"),
    ("ternary-bonsai-2-27b", "bonsai2-27b"),
    ("qwen3.6-35b-a3b-uncensored", "qwen3.6-35b-a3b-uncensored"),
    ("mimo-v2.6-distill-qwen-9b", "mimo-v2.6-9b"),
];
/// `IDS_MTPLX` de `mcode-catalogo`: carpetas de pack Qwen4 con identificador oficial propio.
const IDS_MTPLX: [(&str, &str); 6] = [
    ("qwen4-35b-a3b-mtplx-bare-speed", "qwen4-35b-a3b-bare-speed"),
    (
        "qwen4-35b-a3b-mtplx-optimized-speed",
        "qwen4-35b-a3b-optimized-speed",
    ),
    (
        "qwen4-35b-a3b-mtplx-optimized-quality",
        "qwen4-35b-a3b-optimized-quality",
    ),
    (
        "qwen4-35b-a3b-mtplx-bare-speed-fp16",
        "qwen4-35b-a3b-bare-speed-fp16",
    ),
    (
        "qwen4-35b-a3b-mtplx-optimized-speed-fp16",
        "qwen4-35b-a3b-optimized-speed-fp16",
    ),
    (
        "qwen4-35b-a3b-mtplx-optimized-quality-fp16",
        "qwen4-35b-a3b-optimized-quality-fp16",
    ),
];
/// Único prefijo de organización del código de descargas (`hf.py::_carpeta_repo`).
const PREFIJO_ORG_MTPLX: &str = "models--youssofal--";
/// `CUANT_PREFERIDA`.
const CUANT_PREFERIDA: [(&str, &str); 1] = [("bonsai", "PQ2_0")];
const GIB: f64 = 1_073_741_824.0;
const GIB_BYTES: i128 = 1_073_741_824;
/// Tope del contexto de oMLX y Qwegn.
const CONTEXTO_MAXIMO: i128 = 1_048_576;
/// Hasta aquí un entero pasa a real sin perder nada (2^53).
const ENTERO_EXACTO: i128 = 1 << 53;

/// Un GGUF suelto: sus pesos, su proyector y sus borradores, en el orden en que se encontraron.
pub(super) struct Gguf {
    pub(super) pesos: Vec<String>,
    pub(super) mmproj: Option<String>,
    pub(super) borradores: Vec<String>,
}

/// Una carpeta MLX: su ruta y si es un pack de `PrismML`.
pub(super) struct Mlx {
    pub(super) ruta: String,
    pub(super) prism: bool,
}

/// Una carpeta de oMLX o Qwegn ya leída.
pub(super) struct Servida {
    pub(super) ruta: String,
    pub(super) contexto: i128,
    pub(super) vision: bool,
    pub(super) pesos_gib: Option<f64>,
}

/// Un pack de MTPLX completo.
pub(super) struct Mtplx {
    pub(super) ruta: String,
    pub(super) runtime: Map<String, Value>,
    pub(super) config: Map<String, Value>,
}

/// `json.load(open(ruta, encoding="utf-8"))` dentro de un `try`: `Some(None)` si el original
/// cae en su `except`, `None` (declinar) si es un JSON que solo Python lee ([`crate::py::leer_json`]).
#[expect(
    clippy::option_option,
    reason = "fuera, declinar; dentro, el `except` del original"
)]
pub(super) fn leer_json(ruta: &str) -> Option<Option<Value>> {
    crate::py::leer_json(ruta).ok()
}

/// `sorted(os.listdir(ruta))`; `None` si no se puede listar o algún nombre no es UTF-8.
pub(super) fn listar(ruta: &str) -> Option<Vec<String>> {
    let mut nombres = fs::read_dir(ruta)
        .ok()?
        .map(|e| e.ok()?.file_name().into_string().ok())
        .collect::<Option<Vec<_>>>()?;
    nombres.sort();
    Some(nombres)
}

/// `any(f.endswith(sufijo) for f in os.listdir(ruta))`, sin exigir nombres UTF-8.
fn alguno_acaba_en(ruta: &str, sufijo: &str) -> Option<bool> {
    let mut hay = false;
    for entrada in fs::read_dir(ruta).ok()? {
        hay |= entrada
            .ok()?
            .file_name()
            .as_bytes()
            .ends_with(sufijo.as_bytes());
    }
    Some(hay)
}

/// Los `.safetensors` de una carpeta (nombres UTF-8), en el orden de `listdir`.
fn safetensors(ruta: &str) -> Option<Vec<String>> {
    fs::read_dir(ruta)
        .ok()?
        .filter_map(|e| {
            let nombre = e.ok().map(|e| e.file_name());
            match nombre {
                None => Some(None),
                Some(n) if n.as_bytes().ends_with(b".safetensors") => Some(n.into_string().ok()),
                Some(_) => None,
            }
        })
        .collect()
}

/// `sum(os.path.getsize(f"{ruta}/{f}") for f in os.listdir(ruta) if f.endswith(".safetensors"))`.
pub(super) fn tamano_safetensors(ruta: &str) -> Option<u64> {
    safetensors(ruta)?
        .iter()
        .map(|f| fs::metadata(format!("{ruta}/{f}")).ok().map(|m| m.len()))
        .sum()
}

fn es_dir(ruta: &str) -> bool {
    Path::new(ruta).is_dir()
}

fn es_archivo(ruta: &str) -> bool {
    Path::new(ruta).is_file()
}

/// `round(bytes / 2**30, decimales)`.
pub(super) fn gib(bytes: u64, decimales: usize) -> Option<f64> {
    let bytes = i128::from(bytes);
    if bytes > ENTERO_EXACTO {
        return None;
    }
    #[expect(
        clippy::as_conversions,
        clippy::cast_precision_loss,
        reason = "acotado a 2^53"
    )]
    let real = bytes as f64;
    Some(brida_nucleo::json_py::redondear(real / GIB, decimales))
}

fn no_es_chat(nombre: &str) -> bool {
    let n = nombre.to_lowercase();
    NO_SON_CHAT.iter().any(|x| n.contains(x))
}

/// `es_borrador(nombre, ruta)`.
fn es_borrador(nombre: &str, ruta: &str) -> bool {
    let n = nombre.to_lowercase();
    n.contains("dspark") || n.contains("draft") || ruta.contains("/dspark/")
}

/// `os.walk(top)`: cada carpeta con sus ficheros, de arriba abajo, sin entrar en enlaces a
/// carpetas y saltando las que no se pueden leer. `None` con un nombre que no es UTF-8.
fn recorrer(top: &str, salida: &mut Vec<(String, Vec<String>)>) -> Option<()> {
    let Ok(lector) = fs::read_dir(top) else {
        return Some(());
    };
    let (mut carpetas, mut ficheros) = (Vec::new(), Vec::new());
    for entrada in lector {
        let Ok(entrada) = entrada else {
            return Some(());
        };
        let nombre = entrada.file_name().into_string().ok()?;
        if fs::metadata(entrada.path()).is_ok_and(|m| m.is_dir()) {
            carpetas.push(nombre);
        } else {
            ficheros.push(nombre);
        }
    }
    salida.push((top.to_owned(), ficheros));
    for carpeta in carpetas {
        let ruta = format!("{top}/{carpeta}");
        if !fs::symlink_metadata(&ruta).is_ok_and(|m| m.file_type().is_symlink()) {
            recorrer(&ruta, salida)?;
        }
    }
    Some(())
}

impl Contexto<'_> {
    /// `no_responde(ruta)`: ¿mirar `ruta` tocaría un almacenamiento que no responde? Lo anota.
    pub(super) fn no_responde(&mut self, ruta: &str) -> bool {
        let entorno = self.rutas.entorno();
        if (self.inaccesible)(ruta, self.rutas.home(), entorno.cwd()) {
            self.sin_respuesta.push(ruta.to_owned());
            true
        } else {
            false
        }
    }

    /// `publicable(ruta)`: si el escaneo anuncia ese modelo. Entero, o en un sitio que ahora no se deja leer; uno que ya
    /// estaba publicado sigue aunque le falte algo o se haya dañado, y su ficha ofrece repararlo.
    fn publicable(&self, ruta: &str) -> bool {
        matches!(
            pesos_estado::modelo(self.rutas, ruta),
            Estado::Instalado | Estado::NoSeSabe
        ) || self.publicados.contains(ruta)
    }

    /// `con_enlaces_sin_respuesta(carpeta)`: si algo de `carpeta` es un enlace a un almacenamiento que no
    /// responde. Se mira antes de abrir nada: leer uno solo de sus archivos dejaría la pasada esperando.
    pub(super) fn con_enlaces_sin_respuesta(&mut self, carpeta: &str) -> bool {
        let Ok(entradas) = fs::read_dir(carpeta) else {
            return false;
        };
        for entrada in entradas.flatten() {
            let (Ok(tipo), Ok(nombre)) = (entrada.file_type(), entrada.file_name().into_string())
            else {
                continue;
            };
            let ruta = format!("{carpeta}/{nombre}");
            let caido = if tipo.is_symlink() {
                self.no_responde(&ruta)
            } else {
                tipo.is_dir() && self.con_enlaces_sin_respuesta(&ruta)
            };
            if caido {
                return true;
            }
        }
        false
    }

    /// `carpetas_de_modelos()`: las entradas de la biblioteca que se pueden mirar. Ninguna si no responde
    /// o falta, y sin las que son un enlace a un almacenamiento que no responde o tienen alguno dentro.
    /// Se calculan una vez por pasada.
    fn entradas(&mut self) -> Option<Vec<String>> {
        if let Some(carpetas) = &self.carpetas {
            return Some(carpetas.clone());
        }
        let modelos = self.modelos.clone();
        let mut entradas = Vec::new();
        if !self.no_responde(&modelos) && es_dir(&modelos) {
            entradas = listar(&modelos)?;
            entradas.retain(|entrada| {
                let ruta = format!("{modelos}/{entrada}");
                if Path::new(&ruta).is_symlink() && self.no_responde(&ruta) {
                    return false;
                }
                !self.con_enlaces_sin_respuesta(&ruta)
            });
        }
        self.carpetas = Some(entradas.clone());
        Some(entradas)
    }

    /// `escanear_gguf()`.
    #[expect(
        clippy::case_sensitive_file_extension_comparisons,
        reason = "`str.endswith` del original distingue mayúsculas"
    )]
    pub(super) fn escanear_gguf(&mut self) -> Option<BTreeMap<String, Gguf>> {
        let mut encontrados = BTreeMap::new();
        for entrada in self.entradas()? {
            let carpeta = format!("{}/{entrada}", self.modelos);
            if !es_dir(&carpeta) || no_es_chat(&entrada) {
                continue;
            }
            let (mut pesos, mut mmproj, mut borradores) = (Vec::new(), None, Vec::new());
            let mut arbol = Vec::new();
            recorrer(&carpeta, &mut arbol)?;
            for (raiz, mut ficheros) in arbol {
                ficheros.sort();
                for f in ficheros.iter().filter(|f| f.ends_with(".gguf")) {
                    let ruta = format!("{raiz}/{f}");
                    if es_borrador(f, &ruta) {
                        borradores.push(ruta);
                    } else if f.to_lowercase().contains("mmproj") {
                        mmproj = mmproj.or(Some(ruta));
                    } else if self.no_responde(&ruta) || pesos_estado::es_modelo(self.rutas, &ruta)
                    {
                        pesos.push(ruta);
                    }
                }
            }
            pesos.retain(|p| self.publicable(p));
            if !pesos.is_empty() || mmproj.is_some() {
                encontrados.insert(
                    entrada,
                    Gguf {
                        pesos,
                        mmproj,
                        borradores,
                    },
                );
            }
        }
        Some(encontrados)
    }

    /// `escanear_mlx()`.
    pub(super) fn escanear_mlx(&mut self) -> Option<BTreeMap<String, Mlx>> {
        let mut encontrados = BTreeMap::new();
        for entrada in self.entradas()? {
            let carpeta = format!("{}/{entrada}", self.modelos);
            let cfg = format!("{carpeta}/config.json");
            if !es_dir(&carpeta) || no_es_chat(&entrada) || !es_archivo(&cfg) {
                continue;
            }
            let Some(c) = leer_json(&cfg)? else {
                continue;
            };
            let c = c.as_object()?;
            if !c.contains_key("quantization") {
                continue;
            }
            if es_archivo(&format!("{carpeta}/MTPLX_PACK_MANIFEST.json")) {
                continue;
            }
            if alguno_acaba_en(&carpeta, ".safetensors")? && self.publicable(&carpeta) {
                let prism = es_pack_prism(c)?;
                encontrados.insert(
                    entrada,
                    Mlx {
                        ruta: carpeta,
                        prism,
                    },
                );
            }
        }
        Some(encontrados)
    }

    /// `escanear_omlx()`, con el binario activo de oMLX del registro (o ninguno).
    pub(super) fn escanear_omlx(
        &mut self,
        binario: Option<&str>,
    ) -> Option<BTreeMap<String, Servida>> {
        let mut encontrados = BTreeMap::new();
        if !binario.is_some_and(|b| !b.is_empty() && es_archivo(b)) {
            return Some(encontrados);
        }
        for entrada in self.entradas()? {
            let carpeta = format!("{}/{entrada}", self.modelos);
            let cfg = format!("{carpeta}/config.json");
            if !es_dir(&carpeta) || no_es_chat(&entrada) || !es_archivo(&cfg) {
                continue;
            }
            let Some(c) = leer_json(&cfg)? else {
                continue;
            };
            let c = c.as_object()?;
            if c.contains_key("quantization") || !alguno_acaba_en(&carpeta, ".safetensors")? {
                continue;
            }
            if !self.publicable(&carpeta) {
                continue;
            }
            let ctx = contexto_hf(c)?;
            let vision = verdadero(c.get("vision_config"))
                || es_archivo(&format!("{carpeta}/processor_config.json"));
            encontrados.insert(
                entrada,
                Servida {
                    ruta: carpeta,
                    contexto: ctx.min(CONTEXTO_MAXIMO),
                    vision,
                    pesos_gib: None,
                },
            );
        }
        Some(encontrados)
    }

    /// `escanear_qwegn()`.
    pub(super) fn escanear_qwegn(&mut self, binario: &str) -> Option<BTreeMap<String, Servida>> {
        let mut encontrados = BTreeMap::new();
        if !es_archivo(binario) {
            return Some(encontrados);
        }
        for entrada in self.entradas()? {
            let carpeta = format!("{}/{entrada}", self.modelos);
            if !(es_archivo(&format!("{carpeta}/model.qwp"))
                && es_archivo(&format!("{carpeta}/assets/manifest.json"))
                && self.publicable(&format!("{carpeta}/model.qwp")))
            {
                continue;
            }
            let c = leer_json(&format!("{carpeta}/assets/config.json"))?
                .unwrap_or_else(|| Value::Object(Map::new()));
            let c = c.as_object()?;
            let texto = texto_config(c)?;
            let mut ctx = contexto_hf(c)?;
            let rope = [texto.get("rope_scaling"), c.get("rope_scaling")]
                .into_iter()
                .find(|v| verdadero(*v))
                .flatten();
            let factor = match rope {
                None => None,
                Some(Value::Object(r)) => r.get("factor").filter(|f| verdadero(Some(f))),
                Some(_) => return None,
            };
            if let Some(factor) = factor
                && ctx <= 262_144
            {
                ctx = entero_de_real(real_de(ctx)? * numero_real(factor)?)?;
            }
            let qwp = fs::metadata(format!("{carpeta}/model.qwp")).ok()?.len();
            encontrados.insert(
                entrada,
                Servida {
                    contexto: ctx.min(CONTEXTO_MAXIMO),
                    vision: es_archivo(&format!("{carpeta}/assets/preprocessor_config.json")),
                    pesos_gib: Some(gib(qwp, 1)?),
                    ruta: carpeta,
                },
            );
        }
        Some(encontrados)
    }

    /// `escanear_mtplx()`.
    pub(super) fn escanear_mtplx(&mut self, binario: &str) -> Option<BTreeMap<String, Mtplx>> {
        let mut encontrados = BTreeMap::new();
        if !es_archivo(binario) {
            return Some(encontrados);
        }
        for entrada in self.entradas()? {
            let carpeta = format!("{}/{entrada}", self.modelos);
            let hay_manifiesto = es_archivo(&format!("{carpeta}/mtplx-pack.json"))
                || es_archivo(&format!("{carpeta}/MTPLX_PACK_MANIFEST.json"));
            if !hay_manifiesto {
                continue;
            }
            let Some(runtime) = leer_json(&format!("{carpeta}/mtplx_runtime.json"))? else {
                continue;
            };
            let Some(config) = leer_json(&format!("{carpeta}/config.json"))? else {
                continue;
            };
            if !self.publicable(&carpeta) {
                continue;
            }
            let (Value::Object(runtime), Value::Object(config)) = (runtime, config) else {
                return None;
            };
            encontrados.insert(
                entrada,
                Mtplx {
                    ruta: carpeta,
                    runtime,
                    config,
                },
            );
        }
        Some(encontrados)
    }

    /// `leer_perfiles()`: id → perfil de `~/.hermes/models.d`.
    #[expect(
        clippy::case_sensitive_file_extension_comparisons,
        reason = "`str.endswith` del original distingue mayúsculas"
    )]
    pub(super) fn leer_perfiles(&self) -> Option<BTreeMap<String, Map<String, Value>>> {
        let carpeta = format!("{}/.hermes/models.d", self.h);
        let mut salida = BTreeMap::new();
        if !es_dir(&carpeta) {
            return Some(salida);
        }
        for f in listar(&carpeta)? {
            if !f.ends_with(".json") || f.ends_with(".bak") {
                continue;
            }
            let Some(d) = leer_json(&format!("{carpeta}/{f}"))? else {
                continue;
            };
            let Value::Object(d) = d else {
                return None;
            };
            match d.get("id") {
                Some(Value::String(id)) if !id.is_empty() => {
                    salida.insert(id.clone(), d);
                }
                Some(id) if verdadero(Some(id)) => return None,
                _ => {}
            }
        }
        Some(salida)
    }
}

/// `c.get("text_config") or c`.
fn texto_config(c: &Map<String, Value>) -> Option<&Map<String, Value>> {
    match c.get("text_config") {
        Some(v) if verdadero(Some(v)) => v.as_object(),
        _ => Some(c),
    }
}

/// `int(texto.get("max_position_embeddings") or c.get("max_position_embeddings") or 131072)`.
fn contexto_hf(c: &Map<String, Value>) -> Option<i128> {
    let texto = texto_config(c)?;
    let valor = [
        texto.get("max_position_embeddings"),
        c.get("max_position_embeddings"),
    ]
    .into_iter()
    .find(|v| verdadero(*v))
    .flatten();
    match valor {
        None => Some(131_072),
        Some(Value::Bool(b)) => Some(i128::from(*b)),
        Some(Value::Number(n)) if !n.is_f64() => n.as_i64().map(i128::from),
        Some(Value::Number(n)) => entero_de_real(n.as_f64()?),
        Some(_) => None,
    }
}

/// `int(real)`: hacia cero; un infinito o un NaN es la excepción del original (se declina).
fn entero_de_real(real: f64) -> Option<i128> {
    if !real.is_finite() || real.abs() > 1.0e30 {
        return None;
    }
    #[expect(
        clippy::as_conversions,
        clippy::cast_possible_truncation,
        reason = "finito y acotado a 1e30"
    )]
    Some(real.trunc() as i128)
}

/// Un entero como real, si pasa sin perder nada.
fn real_de(n: i128) -> Option<f64> {
    (n.abs() <= ENTERO_EXACTO).then(|| {
        #[expect(
            clippy::as_conversions,
            clippy::cast_precision_loss,
            reason = "acotado a 2^53"
        )]
        let r = n as f64;
        r
    })
}

/// `float(v)` de un número o un booleano.
fn numero_real(v: &Value) -> Option<f64> {
    match v {
        Value::Bool(b) => Some(f64::from(u8::from(*b))),
        Value::Number(n) if !n.is_f64() => real_de(i128::from(n.as_i64()?)),
        Value::Number(n) => n.as_f64(),
        _ => None,
    }
}

/// `es_pack_prism(config)`; `None` si `model_type` no es un texto (el original falla).
fn es_pack_prism(c: &Map<String, Value>) -> Option<bool> {
    let tipo = match c.get("model_type") {
        None => "",
        Some(Value::String(t)) => t,
        Some(_) => return None,
    };
    Some(tipo.starts_with("prism_hadamard") || c.contains_key("hadamard_config"))
}

/// `id_desde_carpeta(carpeta)`: LFM2.5-8B-A1B-GGUF → lfm2.5-8b-a1b.
pub(super) fn id_desde_carpeta(carpeta: &str) -> String {
    static CUANT: OnceLock<Option<Regex>> = OnceLock::new();
    let mut n = carpeta;
    for sufijo in [
        "-GGUF",
        "-gguf",
        "-MLX-8bit",
        "-MLX-4bit",
        "-MLX-2bit",
        "-MLX",
        "-unsloth",
    ] {
        n = n.strip_suffix(sufijo).unwrap_or(n);
    }
    let sin_cuant = CUANT
        .get_or_init(|| Regex::new(r"(?i)-Q\d+_K_[MSL]$").ok())
        .as_ref()
        .map_or_else(|| n.to_owned(), |re| re.replace(n, "").into_owned());
    let n = sin_cuant.to_lowercase();
    IDS_CONOCIDOS
        .iter()
        .find(|(clave, _)| *clave == n)
        .map_or(n.clone(), |(_, id)| (*id).to_owned())
}

/// `elige_pesos(pesos, perfil, carpeta)`: los pesos y si la elección fue ambigua; `None` para
/// declinar (un `gguf` del perfil que no es texto).
pub(super) fn elige_pesos(
    pesos: &[String],
    perfil: Option<&Map<String, Value>>,
    carpeta: &str,
    expandir: impl Fn(&str) -> String,
) -> Option<(Option<String>, bool)> {
    static FRAGMENTO: OnceLock<Option<Regex>> = OnceLock::new();
    if let Some(gguf) = perfil
        .and_then(|p| p.get("gguf"))
        .filter(|g| verdadero(Some(g)))
    {
        return Some((Some(expandir(gguf.as_str()?)), false));
    }
    let fragmento = FRAGMENTO
        .get_or_init(|| Regex::new(r"-(\d{5})-of-\d{5}\.gguf$").ok())
        .as_ref()?;
    let pesos: Vec<&String> = pesos
        .iter()
        .filter(|p| {
            fragmento
                .captures(p)
                .is_none_or(|m| m.get(1).is_some_and(|g| g.as_str() == "00001"))
        })
        .collect();
    match pesos.as_slice() {
        [] => return Some((None, false)),
        [uno] => return Some((Some((*uno).clone()), false)),
        _ => {}
    }
    let nombre = |p: &str| p.rsplit('/').next().unwrap_or_default().to_owned();
    let n = carpeta.to_lowercase();
    for (clave, marca) in CUANT_PREFERIDA {
        if n.contains(clave) {
            let elegidos: Vec<&&String> =
                pesos.iter().filter(|p| nombre(p).contains(marca)).collect();
            if let [uno] = elegidos.as_slice() {
                return Some((Some((**uno).clone()), false));
            }
        }
    }
    let q8: Vec<&&String> = pesos
        .iter()
        .filter(|p| nombre(p).contains("Q8_0"))
        .collect();
    if let [uno] = q8.as_slice() {
        return Some((Some((**uno).clone()), false));
    }
    Some((None, true))
}

/// `contexto_de(ident, perfil)`; `None` si el perfil trae un `context_length` que no es entero.
pub(super) fn contexto_de(ident: &str, perfil: Option<&Map<String, Value>>) -> Option<i64> {
    if let Some(c) = perfil
        .and_then(|p| p.get("context_length"))
        .filter(|c| verdadero(Some(c)))
    {
        return match c {
            Value::Number(n) if !n.is_f64() => n.as_i64(),
            _ => None,
        };
    }
    let n = ident.to_lowercase();
    Some(
        CONTEXTOS_CONOCIDOS
            .iter()
            .find(|(clave, _)| n.contains(clave))
            .map_or(CONTEXTO_POR_DEFECTO, |(_, v)| *v),
    )
}

/// `identificador_mtplx(nombre)`: solo coincidencia exacta (casefold) de la carpeta o del prefijo
/// de la organización HF; `None` si ninguna casa. Nunca coincide por subcadena.
fn identificador_mtplx(nombre: &str) -> Option<&'static str> {
    let nombre = nombre.to_lowercase();
    for (carpeta, identificador) in IDS_MTPLX {
        if nombre == carpeta {
            return Some(identificador);
        }
    }
    if let Some(slug) = nombre.strip_prefix(PREFIJO_ORG_MTPLX) {
        for (carpeta, identificador) in IDS_MTPLX {
            if slug == carpeta {
                return Some(identificador);
            }
        }
    }
    None
}

/// `(nombre, tamaño)` de cada `.safetensors` de una carpeta, en el orden de `listdir`.
fn safetensors_con_tamano(ruta: &str) -> Option<Vec<(String, u64)>> {
    safetensors(ruta)?
        .into_iter()
        .map(|f| {
            let tamano = fs::metadata(format!("{ruta}/{f}")).ok()?.len();
            Some((f, tamano))
        })
        .collect()
}

/// `bytes_pesos_residentes_qwen4`: pesos que MTPLX 3.0.0 cuenta en el suelo residente de un pack
/// Qwen4. `archivos` son `(nombre base, tamaño)`; `None` si ninguno casa o algún tamaño es ≤ 0.
pub(crate) fn bytes_pesos_residentes_qwen4(archivos: &[(String, u64)]) -> Option<i128> {
    let mut total: i128 = 0;
    let mut encontrados = 0;
    for (nombre, tamano) in archivos {
        let casa = (nombre.starts_with("model") && nombre.ends_with(".safetensors"))
            || nombre == "mtp.safetensors";
        if !casa {
            continue;
        }
        if *tamano == 0 {
            return None;
        }
        total += i128::from(*tamano);
        encontrados += 1;
    }
    (encontrados > 0).then_some(total)
}

/// `plan_memoria_qwen4(...)["tope_bytes"]`: tope por pack que configura Brida. Copia del preflight
/// de MTPLX 3.0.0 (`_resident_floor_margin_bytes` + `system_reserve_bytes`). `None` si las entradas
/// no son enteros positivos.
pub(crate) fn tope_memoria_qwen4(
    pesos_residentes_bytes: i128,
    ram_total_bytes: i128,
) -> Option<i128> {
    if pesos_residentes_bytes <= 0 || ram_total_bytes <= 0 {
        return None;
    }
    let margen = if ram_total_bytes >= 112 * GIB_BYTES {
        6 * GIB_BYTES
    } else {
        (2 * GIB_BYTES).max(ram_total_bytes / 32)
    };
    let reserva = (8 * GIB_BYTES).max(ram_total_bytes / 8).min(16 * GIB_BYTES);
    Some(pesos_residentes_bytes + margen + reserva)
}

/// `entrada_mtplx(carpeta, datos)`: el id y la entrada de un pack MTPLX.
pub(super) fn entrada_mtplx(
    carpeta: &str,
    datos: &Mtplx,
    binario: &str,
) -> Option<(String, Map<String, Value>)> {
    static SUFIJO: LazyLock<Option<Regex>> =
        LazyLock::new(|| Regex::new(r"-mtplx-optimized-.*$").ok());
    if carpeta.contains('\n') {
        return None;
    }
    let ruta = &datos.ruta;
    // `identificador_mtplx`: solo coincidencia exacta; el resto usa su propio identificador.
    let ident = if let Some(identificador) = identificador_mtplx(carpeta) {
        identificador.to_owned()
    } else {
        let sufijo = SUFIJO.as_ref()?;
        format!("{}-mtplx", sufijo.replace(&carpeta.to_lowercase(), ""))
    };
    let pesos = tamano_safetensors(ruta)?;
    let capacidades = match datos.runtime.get("capabilities") {
        Some(v) if verdadero(Some(v)) => v.as_object()?.get("vision").cloned(),
        _ => None,
    };
    let vision = verdadero(capacidades.as_ref())
        || (datos.config.contains_key("vision_config")
            && safetensors(ruta)?
                .iter()
                .any(|f| f.contains("vision") || f == "model.safetensors"));
    let muestreo = match datos.runtime.get("sampler") {
        Some(v) if verdadero(Some(v)) => v.clone(),
        _ => json!({}),
    };
    // Ajustes por defecto: `AJUSTES_MTPLX` está vacío, así que kv = "off" (16 bits, sin extra_args).
    let kv = brida_nucleo::json_py::redondear(kv_kib_por_token_de(&datos.config, 16.0)?, 1);
    let mut entorno = json!({
        "DO_NOT_TRACK": "1", "HF_HUB_DISABLE_TELEMETRY": "1",
        "MTPLX_MEMORY_LIMIT_BYTES": "14G", "MTPLX_WIRED_LIMIT_BYTES": "13G",
        "MTPLX_MLX_CACHE_LIMIT": "1G", "MTPLX_SESSION_BANK_MAX_BYTES": "1536M",
    });
    // Plan de memoria Qwen4: tope por pack según la RAM y los pesos residentes del pack.
    let reserva_memoria_gib = if ident.starts_with("qwen4-35b-a3b-") {
        let ram_total_bytes = {
            let gib = brida_nucleo::hardware::ram_gib();
            #[expect(
                clippy::as_conversions,
                clippy::cast_possible_truncation,
                reason = "ram_gib acotada; round() la vuelve entera y cabe en i128"
            )]
            let bytes = (gib * GIB).round() as i128;
            bytes
        };
        let tope = bytes_pesos_residentes_qwen4(&safetensors_con_tamano(ruta)?)
            .and_then(|residentes| tope_memoria_qwen4(residentes, ram_total_bytes));
        if let Some(tope) = tope
            && let Some(obj) = entorno.as_object_mut()
        {
            let tope = tope.to_string();
            obj.insert(
                "MTPLX_MEMORY_LIMIT_BYTES".into(),
                Value::String(tope.clone()),
            );
            obj.insert("MTPLX_WIRED_LIMIT_BYTES".into(), Value::String(tope));
        }
        1.0
    } else {
        0.0
    };
    let mut entrada = Map::new();
    entrada.insert("motor".into(), "mtplx".into());
    entrada.insert("requiere_fork".into(), false.into());
    entrada.insert("binario".into(), binario.into());
    entrada.insert("ruta".into(), ruta.as_str().into());
    entrada.insert("contexto".into(), 65_536.into());
    entrada.insert("vision".into(), vision.into());
    entrada.insert("origen".into(), "escaneo".into());
    entrada.insert("pesos_gib".into(), gib(pesos, 2)?.into());
    entrada.insert("reserva_memoria_gib".into(), reserva_memoria_gib.into());
    entrada.insert("kv_kib_por_token".into(), kv.into());
    entrada.insert("kv_fuente".into(), "config".into());
    entrada.insert("sampling".into(), muestreo);
    entrada.insert("medir".into(), false.into());
    entrada.insert("entorno".into(), entorno);
    entrada.insert("extra_args".into(), json!([]));
    Some((ident, entrada))
}

/// `kv_kib_por_token_de(config, bits)`: solo las capas de atención completa.
fn kv_kib_por_token_de(config: &Map<String, Value>, bits: f64) -> Option<f64> {
    let tc = match config.get("text_config") {
        None => config,
        Some(v) => v.as_object()?,
    };
    let tipos = match tc.get("layer_types") {
        Some(v) if verdadero(Some(v)) => v.as_array()?.as_slice(),
        _ => &[],
    };
    let completas = if tipos.is_empty() {
        numero_real(tc.get("num_hidden_layers").unwrap_or(&json!(0)))?
    } else {
        let mut n = 0.0;
        for x in tipos {
            n += f64::from(u8::from(x.as_str()?.contains("full")));
        }
        n
    };
    let cabezas = numero_real(tc.get("num_key_value_heads").unwrap_or(&json!(8)))?;
    let dim = numero_real(tc.get("head_dim").unwrap_or(&json!(128)))?;
    let producto = completas * 2.0 * cabezas * dim;
    // Con todo entero, el original multiplica enteros exactos antes de pasar a real.
    if producto.abs() > 9.0e15 {
        return None;
    }
    Some(producto * (bits / 8.0) / 1024.0)
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn el_id_quita_formato_y_cuantizacion() {
        assert_eq!(id_desde_carpeta("LFM2.5-8B-A1B-GGUF"), "lfm2.5-8b-a1b");
        assert_eq!(id_desde_carpeta("Ternary-Bonsai-2-27B-GGUF"), "bonsai2-27b");
        assert_eq!(id_desde_carpeta("Modelo-Q4_K_M"), "modelo");
        assert_eq!(id_desde_carpeta("X-MLX-8bit"), "x");
    }

    #[test]
    fn sin_perfil_varios_pesos_son_ambiguos_salvo_preferencia() {
        let p = |v: &[&str]| v.iter().map(|s| (*s).to_owned()).collect::<Vec<_>>();
        let id = |s: &str| s.to_owned();
        assert_eq!(
            elige_pesos(
                &p(&["/m/a-00001-of-00002.gguf", "/m/a-00002-of-00002.gguf"]),
                None,
                "a",
                id
            ),
            Some((Some("/m/a-00001-of-00002.gguf".to_owned()), false))
        );
        assert_eq!(
            elige_pesos(
                &p(&["/m/b-PQ2_0.gguf", "/m/b-PTQ1_0.gguf"]),
                None,
                "Bonsai",
                id
            ),
            Some((Some("/m/b-PQ2_0.gguf".to_owned()), false))
        );
        assert_eq!(
            elige_pesos(&p(&["/m/x-Q4.gguf", "/m/x-Q6.gguf"]), None, "x", id),
            Some((None, true))
        );
    }

    #[test]
    fn el_identificador_mtplx_solo_casa_exacto_o_prefijo_org() {
        // Coincidencia exacta de la carpeta.
        assert_eq!(
            identificador_mtplx("qwen4-35b-a3b-mtplx-optimized-speed"),
            Some("qwen4-35b-a3b-optimized-speed")
        );
        assert_eq!(
            identificador_mtplx("qwen4-35b-a3b-mtplx-optimized-quality"),
            Some("qwen4-35b-a3b-optimized-quality")
        );
        assert_eq!(
            identificador_mtplx("qwen4-35b-a3b-mtplx-optimized-speed-fp16"),
            Some("qwen4-35b-a3b-optimized-speed-fp16")
        );
        // Indiferente a mayúsculas.
        assert_eq!(
            identificador_mtplx("QWEN4-35B-A3B-MTPLX-BARE-SPEED"),
            Some("qwen4-35b-a3b-bare-speed")
        );
        // Prefijo de la organización HF.
        assert_eq!(
            identificador_mtplx("models--youssofal--qwen4-35b-a3b-mtplx-bare-speed-fp16"),
            Some("qwen4-35b-a3b-bare-speed-fp16")
        );
        // Suplantación: ni subcadena por delante ni por detrás casa.
        assert_eq!(
            identificador_mtplx("x-qwen4-35b-a3b-mtplx-optimized-speed-y"),
            None
        );
        // Suplantación solo por delante y solo por detrás: tampoco casa.
        assert_eq!(
            identificador_mtplx("no-real-qwen4-35b-a3b-mtplx-bare-speed"),
            None
        );
        assert_eq!(
            identificador_mtplx("qwen4-35b-a3b-mtplx-bare-speed-extra"),
            None
        );
        assert_eq!(identificador_mtplx("models--youssofal--"), None);
        assert_eq!(identificador_mtplx("models--youssofal--otro-modelo"), None);
        assert_eq!(identificador_mtplx("qwen4-35b-a3b-mtplx"), None);
    }

    #[test]
    fn el_tope_qwen4_usa_el_margen_y_la_reserva_de_mtplx_3() {
        let gib = 1_073_741_824i128;
        // RAM >= 112 GiB: margen 6 GiB; reserva min(16, max(8, 128/8)) = 16 GiB.
        assert_eq!(
            tope_memoria_qwen4(10 * gib, 128 * gib),
            Some(10 * gib + 6 * gib + 16 * gib)
        );
        // RAM < 112 GiB: margen max(2, 64/32) = 2 GiB; reserva min(16, max(8, 64/8)) = 8 GiB.
        assert_eq!(
            tope_memoria_qwen4(5 * gib, 64 * gib),
            Some(5 * gib + 2 * gib + 8 * gib)
        );
        // RAM chica: margen suelo 2 GiB; reserva suelo 8 GiB.
        assert_eq!(
            tope_memoria_qwen4(gib, 16 * gib),
            Some(gib + 2 * gib + 8 * gib)
        );
        // Entradas no positivas: sin plan.
        assert_eq!(tope_memoria_qwen4(0, 128 * gib), None);
        assert_eq!(tope_memoria_qwen4(-1, 128 * gib), None);
        assert_eq!(tope_memoria_qwen4(10 * gib, 0), None);
    }

    #[test]
    fn los_pesos_residentes_qwen4_suman_solo_sus_archivos() {
        let s = |v: &[(&str, u64)]| {
            v.iter()
                .map(|(n, t)| ((*n).to_string(), *t))
                .collect::<Vec<_>>()
        };
        // Suma `model*.safetensors` y `mtp.safetensors`; ignora el resto.
        assert_eq!(
            bytes_pesos_residentes_qwen4(&s(&[
                ("model-00001-of-00002.safetensors", 100),
                ("model-00002-of-00002.safetensors", 200),
                ("mtp.safetensors", 50),
                ("otro.safetensors", 999),
            ])),
            Some(350)
        );
        // Ninguno casa, o algún tamaño es ≤ 0: sin plan.
        assert_eq!(
            bytes_pesos_residentes_qwen4(&s(&[("otro.safetensors", 100)])),
            None
        );
        assert_eq!(
            bytes_pesos_residentes_qwen4(&s(&[("model-a.safetensors", 0)])),
            None
        );
        assert_eq!(bytes_pesos_residentes_qwen4(&s(&[])), None);
    }
}
