//! `Gestor.comando_backend` y la parte de `entorno_backend` que depende del motor: la orden con
//! que arranca cada motor, las variables que le añade y si su salida pasa por el filtro de
//! privacidad. La comparten `--probar-spec` y, después, `--servir-modelo`.
//!
//! Cada constructor devuelve `None` para derivar al original cuando Python leería un valor de la
//! spec de otra forma (`int()` de un texto, `str()` de una lista, `expanduser` de una cuenta
//! ajena) o lanzaría una excepción. Los únicos efectos son las carpetas de caché y de sesiones y
//! el enlace de oMLX: los mismos que crea el original, que los repite al derivar. Splash, megakernel,
//! uzu, Sushi y Rapid-MLX viven en `splash.rs`, `megakernel.rs`, `uzu.rs`, `sushi.rs` y
//! `rapid_mlx.rs`.

use std::fs::{self, DirBuilder};
use std::os::unix::fs::DirBuilderExt as _;
use std::path::{Path, PathBuf};

use brida_nucleo::motores::catalogo::{orden_propia, python_control, raiz_backend};
use brida_nucleo::{RutasBrida, cache_hf, json_py};
use serde_json::{Map, Value};

use super::prever::Deriva;

/// Una spec como la del original.
pub(super) type Spec = Map<String, Value>;
/// Variables que un motor añade al entorno.
pub(super) type Variables = Vec<(String, String)>;

/// Los motores que arranca Rust.
#[derive(Clone, Copy, PartialEq, Eq)]
pub(super) enum Motor {
    /// El camino por defecto de `comando_backend`: sin `motor`, `null` o `llamacpp`.
    LlamaCpp,
    Mtplx,
    Omlx,
    Splash,
    Megakernel,
    Qwegn,
    Strata,
    MlxServe,
    Ollama,
    Magnitude,
    SdCpp,
    MlxAudio,
    MlxVlm,
    Acestep,
    Mlx,
    Uzu,
    Sushi,
    RapidMlx,
    VllmMlx,
}

impl Motor {
    /// Su nombre en el catálogo.
    pub(super) const fn nombre(self) -> &'static str {
        match self {
            Self::LlamaCpp => "llamacpp",
            Self::Mtplx => "mtplx",
            Self::Omlx => "omlx",
            Self::Splash => "splash",
            Self::Megakernel => "megakernel",
            Self::Qwegn => "qwegn",
            Self::Strata => "strata",
            Self::MlxServe => "mlx-serve",
            Self::Ollama => "ollama",
            Self::Magnitude => "magnitude",
            Self::SdCpp => "sd-cpp",
            Self::MlxAudio => "mlx-audio",
            Self::MlxVlm => "mlx-vlm",
            Self::Acestep => "acestep",
            Self::Mlx => "mlx",
            Self::Uzu => "uzu",
            Self::Sushi => "sushi",
            Self::RapidMlx => "rapid-mlx",
            Self::VllmMlx => "vllm-mlx",
        }
    }

    /// Si preparar su orden no escribe nada (ni carpetas, ni enlaces, ni cachés): solo con estos
    /// puede prepararse antes de apagar otros servicios sin cambiar el orden de los efectos.
    pub(super) const fn prepara_sin_efectos(self) -> bool {
        matches!(
            self,
            Self::LlamaCpp
                | Self::Mtplx
                | Self::Strata
                | Self::MlxServe
                | Self::Ollama
                | Self::Magnitude
                | Self::SdCpp
                | Self::MlxAudio
                | Self::MlxVlm
                | Self::Acestep
                | Self::Mlx
        )
    }

    /// `None` deriva: otro motor, un adaptador o la variante de embeddings de mlx-vlm.
    pub(super) fn de(spec: &Spec) -> Option<Self> {
        if json_py::verdadero(spec.get("adaptador")) {
            return None;
        }
        let nombre = match spec.get("motor") {
            None | Some(Value::Null) => return Some(Self::LlamaCpp),
            Some(Value::String(m)) => m.as_str(),
            Some(_) => return None,
        };
        Some(match nombre {
            "llamacpp" => Self::LlamaCpp,
            "mtplx" => Self::Mtplx,
            "omlx" => Self::Omlx,
            "splash" => Self::Splash,
            "megakernel" => Self::Megakernel,
            "qwegn" => Self::Qwegn,
            "strata" => Self::Strata,
            "mlx-serve" => Self::MlxServe,
            "ollama" => Self::Ollama,
            "magnitude" => Self::Magnitude,
            "sd-cpp" => Self::SdCpp,
            "mlx-audio" => Self::MlxAudio,
            "mlx-vlm" if spec.get("modalidad").and_then(Value::as_str) != Some("embeddings") => {
                Self::MlxVlm
            }
            "acestep" => Self::Acestep,
            "mlx" => Self::Mlx,
            "uzu" => Self::Uzu,
            "sushi" => Self::Sushi,
            "rapid-mlx" => Self::RapidMlx,
            "vllm-mlx" => Self::VllmMlx,
            _ => return None,
        })
    }
}

/// Lo que `comando_backend` y `entorno_backend` preparan para un motor.
pub(super) struct Orden {
    pub(super) args: Vec<String>,
    pub(super) variables: Variables,
    /// La salida pasa por `privacidad.py --filtro` (`MOTORES_CON_FILTRO`).
    pub(super) filtro: bool,
    /// `variables` es el entorno completo: ni el del proceso ni el `entorno`.
    pub(super) cerrado: bool,
    /// Avisos de `extra_args` retirados, para escribirlos después de los ajustes aplicados.
    pub(super) avisos: Vec<String>,
}

/// La orden de arranque de `ident` con `motor` y lo que puede guardar de sus conversaciones
/// (`conversaciones_disco.aplicar_cuota` sobre `comando_backend`), con la spec ya con su perfil.
pub(super) fn construir(
    motor: Motor,
    rutas: &RutasBrida,
    ident: &str,
    instancia: &str,
    spec: &Spec,
    puerto_y_casa: (u16, &str),
) -> Option<Orden> {
    let mut orden = comando_backend(motor, rutas, ident, instancia, spec, puerto_y_casa)?;
    brida_nucleo::conversaciones::aplicar_cuota(rutas, ident, &mut orden.args);
    Some(orden)
}

/// `comando_backend(ident, spec, puerto)` para `motor`.
fn comando_backend(
    motor: Motor,
    rutas: &RutasBrida,
    ident: &str,
    instancia: &str,
    spec: &Spec,
    (puerto, home): (u16, &str),
) -> Option<Orden> {
    let simple = |args: Option<Vec<String>>| {
        args.map(|args| Orden {
            args,
            variables: Vec::new(),
            filtro: false,
            cerrado: false,
            avisos: Vec::new(),
        })
    };
    match motor {
        Motor::LlamaCpp => simple(orden_llamacpp(ident, spec, puerto, home)),
        Motor::Mtplx => {
            let (args, variables, avisos) =
                orden_mtplx(rutas, ident, instancia, spec, puerto, home)?;
            Some(Orden {
                args,
                variables,
                filtro: false,
                cerrado: false,
                avisos,
            })
        }
        Motor::Omlx => simple(orden_omlx(rutas, ident, spec, puerto, home)),
        Motor::Splash => simple(super::splash::orden(rutas, ident, spec, puerto, home)),
        Motor::Megakernel => simple(super::megakernel::orden(rutas, ident, spec, puerto, home)),
        Motor::Qwegn => simple(orden_qwegn(rutas, ident, spec, puerto, home)),
        Motor::Strata => simple(orden_strata(spec, puerto, home)),
        Motor::MlxServe => Some(Orden {
            args: orden_mlx_serve(spec, puerto, home)?,
            variables: Vec::new(),
            filtro: true,
            cerrado: false,
            avisos: Vec::new(),
        }),
        Motor::Ollama => simple(orden_ollama(rutas, ident, spec, puerto, home)),
        Motor::Magnitude => simple(orden_magnitude(rutas, ident, spec, puerto)),
        Motor::SdCpp => simple(orden_sd_cpp(rutas, spec, puerto, home)),
        Motor::MlxAudio | Motor::MlxVlm | Motor::Acestep => {
            simple(orden_modalidad(motor, spec, puerto, home))
        }
        Motor::Mlx => simple(orden_mlx(spec, puerto, home)),
        Motor::Uzu => simple(super::uzu::orden(rutas, ident, spec, puerto, home)),
        Motor::Sushi => {
            let (args, variables) = super::sushi::orden(rutas, ident, spec, puerto, home)?;
            Some(Orden {
                args,
                variables,
                filtro: false,
                cerrado: false,
                avisos: Vec::new(),
            })
        }
        Motor::RapidMlx | Motor::VllmMlx => {
            let preparar = if motor == Motor::RapidMlx {
                super::rapid_mlx::orden
            } else {
                super::vllm_mlx::orden
            };
            let (args, variables) = preparar(rutas, ident, spec, puerto, home)?;
            Some(Orden {
                args,
                variables,
                filtro: false,
                cerrado: true,
                avisos: Vec::new(),
            })
        }
    }
}

/// `spec[clave]` como ruta expandida; `None` si falta o no es texto (el original lanzaría).
fn ruta(spec: &Spec, clave: &str, home: &str) -> Option<String> {
    expandir(spec.get(clave)?.as_str()?, home)
}

/// `os.path.expanduser(spec.get(clave) or defecto)`.
fn ruta_o(spec: &Spec, clave: &str, defecto: &str, home: &str) -> Option<String> {
    match spec.get(clave).filter(|v| json_py::verdadero(Some(v))) {
        None => expandir(defecto, home),
        Some(Value::String(v)) => expandir(v, home),
        Some(_) => None,
    }
}

/// `str(int(spec.get(clave) or defecto))`, solo con enteros que `int()` deja igual.
pub(super) fn entero_o(spec: &Spec, clave: &str, defecto: i64) -> Option<String> {
    match spec.get(clave).filter(|v| json_py::verdadero(Some(v))) {
        None => Some(defecto.to_string()),
        Some(v) => entero(v).map(|n| n.to_string()),
    }
}

/// `str(spec.get(clave) or ident)`.
fn texto_o(spec: &Spec, clave: &str, ident: &str) -> Option<String> {
    match spec.get(clave).filter(|v| json_py::verdadero(Some(v))) {
        None => Some(ident.to_owned()),
        Some(v) => texto(v),
    }
}

/// `f"{H}/{resto}"`, con `H = os.path.expanduser("~")`.
pub(super) fn bajo_home(home: &str, resto: &str) -> Option<String> {
    Some(format!("{}/{resto}", expandir("~", home)?))
}

/// La rama oMLX: sirve una carpeta propia del modelo con un enlace `<id>` a los pesos (así responde
/// con nuestro id), con caché de prompts en RAM y en el almacenamiento de datos, y el tope de
/// memoria proporcional a la RAM. Todo lo que puede derivar se resuelve antes de crear nada.
fn orden_omlx(
    rutas: &RutasBrida,
    ident: &str,
    spec: &Spec,
    puerto: u16,
    home: &str,
) -> Option<Vec<String>> {
    let base = Path::new(rutas.nvme()).join("omlx/servir").join(ident);
    let enlace = base.join(ident);
    let pesos = ruta(spec, "ruta", home)?;
    let cache = Path::new(rutas.nvme()).join("omlx/ssd-cache").join(ident);
    let guardia = guardia_omlx(spec)?;
    let binario = binario_omlx(rutas, spec)?;
    let mut args = vec![
        expandir(&binario, home)?,
        "serve".into(),
        "--base-path".into(),
        bajo_home(home, ".omlx")?,
        "--model-dir".into(),
        base.to_str()?.into(),
        "--host".into(),
        "127.0.0.1".into(),
        "--port".into(),
        puerto.to_string(),
        "--headless".into(),
        "--paged-ssd-cache-dir".into(),
        cache.to_str()?.into(),
        "--paged-ssd-cache-max-size".into(),
        rutas
            .entorno()
            .var_no_vacia("BRIDA_OMLX_CACHE_MAX")
            .unwrap_or("20GB")
            .into(),
        "--hot-cache-max-size".into(),
        "8GB".into(),
        "--memory-guard-gb".into(),
        guardia.to_string(),
        "--max-concurrent-requests".into(),
        entero_o(spec, "parallel_slots", 2)?,
    ];
    args.extend(extra_args(spec)?);
    // El enlace se rehace si no apunta ya a los pesos. Si en su sitio hay algo que no es un
    // enlace, el original lanzaría al crearlo: deriva antes de crear nada.
    let entorno = rutas.entorno();
    let enlace_texto = enlace.to_str()?;
    let rehacer = entorno.real(enlace_texto) != entorno.real(&pesos);
    let previo = std::fs::symlink_metadata(&enlace).ok();
    if rehacer && previo.as_ref().is_some_and(|m| !m.file_type().is_symlink()) {
        return None;
    }
    std::fs::create_dir_all(&base).ok()?;
    if rehacer {
        if previo.is_some() {
            std::fs::remove_file(&enlace).ok()?;
        }
        std::os::unix::fs::symlink(&pesos, &enlace).ok()?;
    }
    std::fs::create_dir_all(&cache).ok()?;
    Some(args)
}

/// `--memory-guard-gb` de oMLX: `int(max(16, min(RAM · 0,75, pesos · 1,5 + 76)))`, o `guardia_gb`
/// si la spec lo fija.
fn guardia_omlx(spec: &Spec) -> Option<i64> {
    if let Some(fijada) = spec
        .get("guardia_gb")
        .filter(|g| json_py::verdadero(Some(g)))
    {
        return match fijada {
            Value::Number(n) if n.is_f64() => truncar(n.as_f64()?),
            Value::Number(n) => n.as_i64(),
            _ => None,
        };
    }
    let pesos = match spec
        .get("pesos_gib")
        .filter(|p| json_py::verdadero(Some(p)))
    {
        None => 16.0,
        Some(valor) => super::prever::flotante(valor)?,
    };
    let tope = (super::prever::ram_gib() * 0.75).min(pesos * 1.5 + 76.0);
    truncar(tope.max(16.0))
}

/// `int(x)` de un flotante finito: trunca hacia cero.
fn truncar(x: f64) -> Option<i64> {
    let entero = x.trunc();
    if !entero.is_finite() || entero.abs() >= 9.0e15 {
        return None;
    }
    format!("{entero:.0}").parse().ok()
}

/// `spec.get("binario_forzado") or registro_motores.binario_activo("omlx") or spec.get("binario")
/// or "omlx"`, sin expandir. `None` deriva si el registro no se puede leer.
fn binario_omlx(rutas: &RutasBrida, spec: &Spec) -> Option<String> {
    let texto_de = |clave: &str| match spec.get(clave).filter(|v| json_py::verdadero(Some(v))) {
        None => Ok(None),
        Some(Value::String(v)) => Ok(Some(v.clone())),
        Some(_) => Err(Deriva),
    };
    if let Some(forzado) = texto_de("binario_forzado").ok()? {
        return Some(forzado);
    }
    let registro = brida_nucleo::motores::registro(rutas).ok()?;
    if let Some(activo) = brida_nucleo::motores::binario_activo(rutas, &registro, "omlx").ok()? {
        return Some(activo);
    }
    Some(
        texto_de("binario")
            .ok()?
            .unwrap_or_else(|| "omlx".to_owned()),
    )
}

/// La rama Qwegn: KV q4, caché de prefijos en el almacenamiento de datos y política segura.
fn orden_qwegn(
    rutas: &RutasBrida,
    ident: &str,
    spec: &Spec,
    puerto: u16,
    home: &str,
) -> Option<Vec<String>> {
    let cache = Path::new(rutas.nvme()).join("qwegn/cache").join(ident);
    std::fs::create_dir_all(&cache).ok()?;
    let mut args = vec![
        ruta_o(spec, "binario", "~/AI/runtimes/qwegn/actual/qwg", home)?,
        "serve".into(),
        ruta(spec, "ruta", home)?,
        "--host".into(),
        "127.0.0.1".into(),
        "--port".into(),
        puerto.to_string(),
        "--kv-mode".into(),
        "q4".into(),
        "--context-tokens".into(),
        entero_o(spec, "contexto", 262_144)?,
        "--no-lazy".into(),
        "--memory-policy".into(),
        "safe".into(),
        "--os-reserve".into(),
        "16".into(),
        "--cache-dir".into(),
        cache.to_str()?.into(),
        "--max-concurrent-sessions".into(),
        entero_o(spec, "parallel_slots", 2)?,
    ];
    // `muestreo_qwegn`: cada clave presente, aunque valga `null`.
    let m = muestreo(spec)?;
    for (clave, flag) in [
        ("temperature", "--temperature"),
        ("top_p", "--top-p"),
        ("top_k", "--top-k"),
        ("repetition_penalty", "--repetition-penalty"),
    ] {
        if let Some(v) = m.get(clave) {
            args.extend([flag.into(), texto(v)?]);
        }
    }
    args.extend(extra_args(spec)?);
    Some(args)
}

/// La rama Strata: sirve el perfil que generó `strata launch`, sin red saliente.
fn orden_strata(spec: &Spec, puerto: u16, home: &str) -> Option<Vec<String>> {
    let mut args = vec![
        ruta_o(spec, "binario", "~/.local/bin/strata", home)?,
        "serve".into(),
        "--profile".into(),
        ruta(spec, "ruta", home)?,
        "--host".into(),
        "127.0.0.1".into(),
        "--port".into(),
        puerto.to_string(),
        "--offline".into(),
    ];
    args.extend(extra_args(spec)?);
    Some(args)
}

/// La rama mlx-serve: sin archivo de registro propio, porque su salida pasa por el filtro.
fn orden_mlx_serve(spec: &Spec, puerto: u16, home: &str) -> Option<Vec<String>> {
    let mut args = vec![
        ruta(spec, "binario", home)?,
        "--model".into(),
        ruta(spec, "ruta", home)?,
        "--serve".into(),
        "--host".into(),
        "127.0.0.1".into(),
        "--port".into(),
        puerto.to_string(),
        "--ctx-size".into(),
        spec.get("contexto").map_or(Some("65536".into()), texto)?,
        "--log-file".into(),
        "off".into(),
    ];
    if !json_py::verdadero(spec.get("vision")) {
        args.push("--no-vision".into());
    }
    if json_py::verdadero(spec.get("perfil_aplicado")) {
        let slots = entero_o(spec, "parallel_slots", 1)?;
        if slots.parse::<i64>().ok()? > 1 {
            args.extend(["--max-concurrent".into(), slots]);
        }
    }
    match spec.get("cache_type_k").and_then(Value::as_str) {
        Some("q8_0") => args.extend(["--kv-quant".into(), "8".into()]),
        Some("q4_0") => args.extend(["--kv-quant".into(), "4".into()]),
        _ => {}
    }
    let m = muestreo(spec)?;
    for (clave, flag) in [
        ("temperature", "--temp"),
        ("top_p", "--top-p"),
        ("top_k", "--top-k"),
    ] {
        if let Some(v) = m.get(clave).filter(|v| !v.is_null()) {
            args.extend([flag.into(), texto(v)?]);
        }
    }
    args.extend(extra_args(spec)?);
    Some(args)
}

/// La rama Ollama: lo sirve su adaptador, que arranca `ollama serve` aparte.
fn orden_ollama(
    rutas: &RutasBrida,
    ident: &str,
    spec: &Spec,
    puerto: u16,
    home: &str,
) -> Option<Vec<String>> {
    let mut args = vec![
        python_control(rutas),
        "-I".into(),
        "-B".into(),
        format!("{}/gestor_modelos/adaptador_ollama.py", raiz_backend(rutas)),
        "--puerto".into(),
        puerto.to_string(),
        "--binario".into(),
        ruta(spec, "binario", home)?,
        "--modelo-ollama".into(),
        texto_o(spec, "modelo_ollama", ident)?,
        "--id".into(),
        ident.into(),
        "--contexto".into(),
        entero_o(spec, "contexto", 262_144)?,
        "--paralelo".into(),
        entero_o(spec, "parallel_slots", 1)?,
    ];
    args.extend(extra_args(spec)?);
    Some(args)
}

/// La rama Magnitude: lo sirve su adaptador sobre `magnitude-aislado serve`.
fn orden_magnitude(
    rutas: &RutasBrida,
    ident: &str,
    spec: &Spec,
    puerto: u16,
) -> Option<Vec<String>> {
    Some(vec![
        python_control(rutas),
        "-I".into(),
        "-B".into(),
        format!(
            "{}/gestor_modelos/adaptador_magnitude.py",
            raiz_backend(rutas)
        ),
        "--puerto".into(),
        puerto.to_string(),
        "--modelo-magnitude".into(),
        texto_o(spec, "modelo_magnitude", ident)?,
        "--id".into(),
        ident.into(),
        "--binario".into(),
        orden_propia(rutas, "magnitude-aislado"),
    ])
}

/// La rama `stable-diffusion.cpp`: `LoRA` y `embeddings` en la carpeta de imagen, si existen.
fn orden_sd_cpp(rutas: &RutasBrida, spec: &Spec, puerto: u16, home: &str) -> Option<Vec<String>> {
    let defecto = Path::new(rutas.nvme()).join("imagen");
    let raiz = ruta_o(spec, "raiz_imagen", defecto.to_str()?, home)?;
    let mut args = vec![
        ruta(spec, "binario", home)?,
        "-m".into(),
        ruta(spec, "ruta", home)?,
        "--listen-ip".into(),
        "127.0.0.1".into(),
        "--listen-port".into(),
        puerto.to_string(),
    ];
    if Path::new(&raiz).is_dir() {
        args.extend(["--model-dir".into(), raiz.clone()]);
    }
    for (sub, flag) in [("loras", "--lora-model-dir"), ("embeddings", "--embd-dir")] {
        let carpeta = format!("{raiz}/{sub}");
        if Path::new(&carpeta).is_dir() {
            args.extend([flag.into(), carpeta]);
        }
    }
    if json_py::verdadero(spec.get("vae")) {
        args.extend(["--vae".into(), ruta(spec, "vae", home)?]);
    }
    args.extend(extra_args(spec)?);
    Some(args)
}

/// Voz, OCR y música (`modalidades.comando_*`): el intérprete es el `binario` de la spec y el
/// módulo se arranca con `-P`, como `rutas.orden_python` en Python 3.11 o posterior.
fn orden_modalidad(motor: Motor, spec: &Spec, puerto: u16, home: &str) -> Option<Vec<String>> {
    let binario = ruta(spec, "binario", home)?;
    let puerto = puerto.to_string();
    let mut args = match motor {
        Motor::MlxAudio => vec![
            binario,
            "-P".into(),
            "-m".into(),
            "mlx_audio.server".into(),
            "--host".into(),
            "127.0.0.1".into(),
            "--port".into(),
            puerto,
        ],
        Motor::MlxVlm => vec![
            binario,
            "-P".into(),
            "-m".into(),
            "mlx_vlm.server".into(),
            "--host".into(),
            "127.0.0.1".into(),
            "--port".into(),
            puerto,
            "--model".into(),
            ruta(spec, "ruta", home)?,
        ],
        _ => vec![
            binario,
            ruta(spec, "ruta", home)?,
            "--host".into(),
            "127.0.0.1".into(),
            "--port".into(),
            puerto,
        ],
    };
    args.extend(extra_args(spec)?);
    Some(args)
}

/// La rama MLX con su intérprete y su envoltorio explícitos. Sin `python`, el original
/// busca un intérprete con `mlx_lm` lanzando sondas: deriva.
fn orden_mlx(spec: &Spec, puerto: u16, home: &str) -> Option<Vec<String>> {
    if !json_py::verdadero(spec.get("python")) {
        return None;
    }
    let interprete = ruta(spec, "python", home)?;
    let envoltorio = ruta_o(
        spec,
        "wrapper",
        "/opt/homebrew/bin/mlx-server-wrapper.py",
        home,
    )?;
    if interprete.is_empty()
        || !Path::new(&interprete).is_file()
        || !Path::new(&envoltorio).is_file()
    {
        return None;
    }
    let mut args = vec![
        interprete,
        envoltorio,
        "--model".into(),
        ruta(spec, "ruta", home)?,
        "--host".into(),
        "127.0.0.1".into(),
        "--port".into(),
        puerto.to_string(),
    ];
    let m = muestreo(spec)?;
    for (clave, flag) in [
        ("temperature", "--temp"),
        ("top_p", "--top-p"),
        ("top_k", "--top-k"),
        ("min_p", "--min-p"),
    ] {
        if let Some(v) = m.get(clave).filter(|v| !v.is_null()) {
            args.extend([flag.into(), texto(v)?]);
        }
    }
    if let Some(max) = tope_de_salida(spec).ok()? {
        args.extend(["--max-tokens".into(), max.to_string()]);
    }
    if spec.get("origen_plantilla").and_then(Value::as_str) == Some("usuario")
        && json_py::verdadero(spec.get("plantilla"))
    {
        args.extend(["--chat-template".into(), texto(spec.get("plantilla")?)?]);
    }
    args.extend(extra_args(spec)?);
    Some(args)
}

/// `str(valor)` de lo que va en la orden; `None` deriva (listas, objetos).
fn texto(valor: &Value) -> Option<String> {
    json_py::str_py(Some(valor))
}

/// Un entero de la spec que `int()` lee igual en Rust: ni booleanos ni flotantes.
fn entero(valor: &Value) -> Option<i64> {
    match valor {
        Value::Number(n) => n.as_i64(),
        _ => None,
    }
}

/// `list(spec.get("extra_args") or [])`, solo de textos.
pub(super) fn extra_args(spec: &Spec) -> Option<Vec<String>> {
    match spec
        .get("extra_args")
        .filter(|e| json_py::verdadero(Some(e)))
    {
        None => Some(Vec::new()),
        Some(Value::Array(lista)) => lista
            .iter()
            .map(|v| v.as_str().map(str::to_owned))
            .collect(),
        Some(_) => None,
    }
}

/// El muestreo de la spec (`spec.get("sampling") or {}`).
fn muestreo(spec: &Spec) -> Option<Spec> {
    match spec.get("sampling").filter(|s| json_py::verdadero(Some(s))) {
        None => Some(Map::new()),
        Some(Value::Object(m)) => Some(m.clone()),
        Some(_) => None,
    }
}

/// `_contexto_llamacpp(spec)`: el `-c` de llama.cpp, que reparte entre sus peticiones. Si el contexto
/// de la spec es el de cada una, es el de todas.
pub(super) fn contexto_llamacpp(spec: &Spec) -> Option<i64> {
    let contexto = match spec.get("contexto") {
        None => 32768,
        Some(v) => entero(v)?,
    };
    if !brida_nucleo::memoria::por_peticion(spec) {
        return Some(contexto);
    }
    let slots = match spec
        .get("parallel_slots")
        .filter(|s| json_py::verdadero(Some(s)))
    {
        None => 1,
        Some(v) => entero(v)?,
    };
    contexto.checked_mul(slots)
}

/// La rama por defecto de `comando_backend`: `llama-server`.
fn orden_llamacpp(ident: &str, spec: &Spec, puerto: u16, home: &str) -> Option<Vec<String>> {
    let binario = match spec.get("binario").filter(|b| json_py::verdadero(Some(b))) {
        None => "/opt/homebrew/bin/llama-server".to_owned(),
        Some(Value::String(b)) => expandir(b, home)?,
        Some(_) => return None,
    };
    if json_py::verdadero(spec.get("requiere_fork"))
        && (binario == "/opt/homebrew/bin/llama-server"
            || !brida_nucleo::util::es_ejecutable(Path::new(&binario)))
    {
        return None;
    }
    let alias = match spec.get("aliases").filter(|a| json_py::verdadero(Some(a))) {
        None => ident.to_owned(),
        Some(Value::Array(lista)) => lista
            .iter()
            .map(|v| v.as_str())
            .collect::<Option<Vec<_>>>()?
            .join(","),
        Some(_) => return None,
    };
    let c = contexto_llamacpp(spec)?;
    let mut args = vec![
        binario,
        "-m".into(),
        expandir(spec.get("pesos")?.as_str()?, home)?,
        "--alias".into(),
        alias,
        "--host".into(),
        "127.0.0.1".into(),
        "--port".into(),
        puerto.to_string(),
        "-c".into(),
        c.to_string(),
        "-ngl".into(),
        spec.get("n_gpu_layers").map_or(Some("999".into()), texto)?,
        "--jinja".into(),
    ];
    if json_py::verdadero(spec.get("vision")) && json_py::verdadero(spec.get("mmproj")) {
        args.extend([
            "--mmproj".into(),
            expandir(spec.get("mmproj")?.as_str()?, home)?,
        ]);
    }
    for (clave, flag) in [
        ("parallel_slots", "-np"),
        ("flash_attn", "-fa"),
        ("cache_type_k", "--cache-type-k"),
        ("cache_type_v", "--cache-type-v"),
        ("threads", "-t"),
        ("reasoning_format", "--reasoning-format"),
    ] {
        if let Some(v) = spec.get(clave).filter(|v| json_py::verdadero(Some(v))) {
            args.extend([flag.into(), texto(v)?]);
        }
    }
    args.extend(flags_borrador(spec, home)?);
    args.extend(flags_muestreo(spec)?);
    if let Some(max) = tope_de_salida(spec).ok()? {
        args.extend(["--n-predict".into(), max.to_string()]);
    }
    args.extend(extra_args(spec)?);
    Some(args)
}

/// El modelo borrador de llama.cpp, si `draft_gguf` es un archivo.
fn flags_borrador(spec: &Spec, home: &str) -> Option<Vec<String>> {
    let mut args = Vec::new();
    if let Some(draft) = spec
        .get("draft_gguf")
        .filter(|d| json_py::verdadero(Some(d)))
    {
        let draft = expandir(draft.as_str()?, home)?;
        if Path::new(&draft).is_file() {
            args.extend(["--model-draft".into(), draft]);
            for (clave, flag) in [
                ("spec_type", "--spec-type"),
                ("spec_draft_n_max", "--spec-draft-n-max"),
                ("spec_draft_n_min", "--spec-draft-n-min"),
                ("draft_cache_type_k", "--spec-draft-type-k"),
                ("draft_cache_type_v", "--spec-draft-type-v"),
                ("draft_n_gpu_layers", "--spec-draft-ngl"),
            ] {
                if let Some(v) = spec.get(clave).filter(|v| !v.is_null()) {
                    args.extend([flag.into(), texto(v)?]);
                }
            }
        }
    }
    Some(args)
}

/// El muestreo como flags de arranque: las penalizaciones a 0 son el neutro y no se pasan.
fn flags_muestreo(spec: &Spec) -> Option<Vec<String>> {
    let mut args = Vec::new();
    let muestreo = muestreo(spec)?;
    for (clave, flag) in [
        ("temperature", "--temp"),
        ("top_p", "--top-p"),
        ("top_k", "--top-k"),
        ("min_p", "--min-p"),
        ("repetition_penalty", "--repeat-penalty"),
        ("presence_penalty", "--presence-penalty"),
        ("frequency_penalty", "--frequency-penalty"),
    ] {
        let Some(v) = muestreo.get(clave).filter(|v| !v.is_null()) else {
            continue;
        };
        let penalizacion = matches!(clave, "presence_penalty" | "frequency_penalty");
        if !penalizacion || !es_cero(v) {
            args.extend([flag.into(), texto(v)?]);
        }
    }
    Some(args)
}

/// `v == 0` en Python para un valor de JSON.
fn es_cero(v: &Value) -> bool {
    match v {
        Value::Bool(b) => !b,
        Value::Number(n) => n.as_f64() == Some(0.0),
        _ => false,
    }
}

/// `min(max_tokens, int(spec.get("contexto") or max_tokens))` si `max_tokens` es un entero
/// positivo. `Ok(None)` si no hay tope; `Err` deriva (un booleano o un contexto raro).
fn tope_de_salida(spec: &Spec) -> Result<Option<i64>, Deriva> {
    let max = match spec.get("max_tokens") {
        Some(Value::Bool(true)) => return Err(Deriva),
        Some(Value::Number(n)) => match n.as_i64() {
            Some(m) if m > 0 => m,
            _ => return Ok(None),
        },
        _ => return Ok(None),
    };
    let contexto = match spec.get("contexto").filter(|c| json_py::verdadero(Some(c))) {
        None => max,
        Some(v) => entero(v).ok_or(Deriva)?,
    };
    Ok(Some(max.min(contexto)))
}

/// La rama MTPLX de `comando_backend` y las variables que le añade `entorno_backend`.
fn orden_mtplx(
    rutas: &RutasBrida,
    ident: &str,
    instancia: &str,
    spec: &Spec,
    puerto: u16,
    home: &str,
) -> Option<(Vec<String>, Variables, Vec<String>)> {
    // Resuelve y valida todo antes de crear cachés o sesiones. Si algún dato no se puede
    // resolver aquí, el dispatcher deriva a Python sin dejar escrituras a medias.
    let ruta_modelo = resolver_ruta_mtplx(&expandir(spec.get("ruta")?.as_str()?, home)?)?;
    let ajustes = super::ajustes::efectivos(rutas, instancia)?;
    let modo = ajustes
        .get("mtplx_s_mode")
        .and_then(Value::as_str)
        .unwrap_or("off");
    let argumentos_s_mode = match modo {
        "off" => Vec::new(),
        "standard" => vec!["--s-mode".to_owned()],
        "extreme" => vec!["--s-mode=extreme".to_owned()],
        _ => return None,
    };
    let (extra_args, retirados) =
        filtrar_argumentos(spec.get("extra_args"), GESTIONADOS_MTPLX, CON_VALOR_MTPLX);
    let avisos = retirados
        .iter()
        .map(|nombre| format!("  ⚠ extra_args: «{nombre}» lo controla Brida; se retira"))
        .collect();
    let binario = expandir(spec.get("binario")?.as_str()?, home)?;
    let contexto = spec.get("contexto").map_or(Some("65536".into()), texto)?;
    let sesiones = Path::new(rutas.nvme()).join("mtplx/sesiones").join(ident);
    let sesiones_arg = sesiones.to_str()?.to_owned();
    let mut args = vec![
        binario,
        "serve".into(),
        "--model".into(),
        ruta_modelo,
        "--model-id".into(),
        ident.into(),
        "--host".into(),
        "127.0.0.1".into(),
        "--port".into(),
        puerto.to_string(),
        "--context-window".into(),
        contexto,
    ];
    if modo == "off" {
        args.extend(["--kv-quant".into(), "off".into()]);
    }
    args.extend(["--speculation".into(), "auto".into()]);
    args.extend(argumentos_s_mode);
    args.extend([
        "--fan-mode".into(),
        "default".into(),
        "--ssd-session-cache".into(),
        "on".into(),
        "--ssd-session-cache-dir".into(),
        sesiones_arg,
        "--ssd-session-cache-max-size".into(),
        "24GB".into(),
        "--no-stats-footer".into(),
        "--yes".into(),
    ]);
    args.extend(extra_args);

    // La preparación solo valida el entorno, sin escribir: ni la sesión ni las cachés se crean
    // aquí, sino al arrancar (`crear_caches_mtplx`), después de saber si el modelo cabe.
    let variables = entorno_mtplx(rutas, spec)?;
    Some((args, variables, avisos))
}

/// `resolver_ruta_modelo` del lanzador: una raíz de HF con `refs/main` se resuelve a su snapshot
/// solo si la referencia, el snapshot y `config.json` quedan confinados a esa caché.
fn resolver_ruta_mtplx(ruta: &str) -> Option<String> {
    let raiz = Path::new(ruta);
    let referencia = raiz.join("refs/main");
    if std::fs::symlink_metadata(&referencia).is_ok_and(|m| m.file_type().is_symlink()) {
        return None;
    }
    if !referencia.exists() {
        let parece_cache = raiz
            .file_name()
            .and_then(|n| n.to_str())
            .is_some_and(|n| n.starts_with("models--"))
            || raiz.join("refs").exists()
            || raiz.join("snapshots").exists();
        return (!parece_cache || raiz.join("config.json").is_file()).then(|| ruta.to_owned());
    }
    if !referencia.is_file() {
        return None;
    }
    if std::fs::metadata(&referencia).map_or(true, |m| m.len() > 256) {
        return None;
    }
    let bytes = std::fs::read(&referencia).ok()?;
    if !bytes.is_ascii() {
        return None;
    }
    let revision = std::str::from_utf8(&bytes).ok()?.trim();
    if revision.len() != 40
        || !revision
            .bytes()
            .all(|c| c.is_ascii_digit() || (b'a'..=b'f').contains(&c))
    {
        return None;
    }
    let snapshots = raiz.join("snapshots");
    let raiz_real = fs::canonicalize(raiz).ok()?;
    let snapshots_real = fs::canonicalize(&snapshots).ok()?;
    let ruta_snapshot_real = fs::canonicalize(snapshots.join(revision)).ok()?;
    let config_real = fs::canonicalize(ruta_snapshot_real.join("config.json")).ok()?;
    (snapshots_real.parent() == Some(raiz_real.as_path())
        && ruta_snapshot_real.parent() == Some(snapshots_real.as_path())
        && ruta_snapshot_real.is_dir()
        && config_real.is_file()
        && (config_real.starts_with(&raiz_real)
            || cache_hf::real_de_instantanea(
                ruta_snapshot_real.join("config.json").to_str()?,
                raiz_real.to_str()?,
            )
            .is_some()))
    .then(|| ruta_snapshot_real.to_str().map(str::to_owned))
    .flatten()
}

/// Opciones que Brida fija nativo al construir la orden serve de MTPLX, más las que Brida retira
/// por exponer el servidor, desactivar protecciones o cambiar lo que Brida registra.
const GESTIONADOS_MTPLX: &[&str] = &[
    "--kv-quant",
    "--paged-kv-quant",
    "--paged-kv-quantization",
    "--speculation",
    "--s-mode",
    "--no-s-mode",
    "--host",
    "--port",
    "--model",
    "--model-id",
    "--no-auth",
    "--trust-network",
    "--open-browser",
    "--api-key",
    "--api-key-file",
    "--rate-limit",
    "--unsafe-force-unverified",
    "--retrieval-trust-remote-code",
    "--yes",
    "--allow-swap",
    "--download",
    "--json",
    "--output",
    "--no-stats-footer",
    "--cache-dir",
    "--project-root",
    "--offline",
];
const CON_VALOR_MTPLX: &[&str] = &[
    "--kv-quant",
    "--paged-kv-quant",
    "--paged-kv-quantization",
    "--speculation",
    "--host",
    "--port",
    "--model",
    "--model-id",
    "--api-key",
    "--api-key-file",
    "--rate-limit",
    "--output",
    "--cache-dir",
    "--project-root",
];

/// Retira de `extra_args` las opciones que Brida fija nativo o que exponen o desactivan el
/// servidor. Cubre las abreviaturas de argparse (prefijos sin ambigüedad): `--hos` se retira como
/// `--host`. Devuelve los argumentos conservados y los nombres de los retirados (sin valor) para
/// que el llamante los avise en el registro. Reutilizable por otros motores.
pub(super) fn filtrar_argumentos(
    valor: Option<&Value>,
    gestionados: &[&str],
    con_valor: &[&str],
) -> (Vec<String>, Vec<String>) {
    let Some(Value::Array(argumentos)) = valor.filter(|v| json_py::verdadero(Some(v))) else {
        return (Vec::new(), Vec::new());
    };
    let bloqueado = |nombre: &str| {
        nombre.starts_with("--")
            && nombre.len() > 2
            && gestionados.iter().any(|opcion| opcion.starts_with(nombre))
    };
    let consume_valor = |nombre: &str| con_valor.iter().any(|opcion| opcion.starts_with(nombre));
    let mut salida = Vec::new();
    let mut retirados = Vec::new();
    let mut indice = 0;
    while indice < argumentos.len() {
        let Some(argumento) = argumentos[indice].as_str() else {
            indice += 1;
            continue;
        };
        let nombre = argumento
            .split_once('=')
            .map_or(argumento, |(nombre, _)| nombre);
        if bloqueado(nombre) {
            retirados.push(nombre.to_owned());
            if argumento == nombre
                && consume_valor(nombre)
                && argumentos
                    .get(indice + 1)
                    .and_then(Value::as_str)
                    .is_some_and(|siguiente| !siguiente.starts_with("--"))
            {
                indice += 1;
            }
        } else {
            salida.push(argumento.to_owned());
        }
        indice += 1;
    }
    (salida, retirados)
}

/// Entorno de MTPLX 3, con escritura confinada a `BRIDA_TMP` y el Hub de Brida seleccionado. La
/// preparación solo valida las rutas sin crear nada: las cachés se crean al arrancar
/// ([`crear_caches_mtplx`]), como `entorno_servidor` de Python dentro de `exec_backend`.
fn entorno_mtplx(rutas: &RutasBrida, spec: &Spec) -> Option<Variables> {
    entorno_mtplx_con(rutas, spec, &raiz_backend(rutas))
}

fn entorno_mtplx_con(rutas: &RutasBrida, spec: &Spec, lib: &str) -> Option<Variables> {
    let privacidad = format!("{lib}/gestor_modelos/privacidad_mtplx");
    let pythonpath = match spec_o_entorno(spec, "PYTHONPATH").ok()? {
        Some(previo) if !previo.is_empty() => format!("{privacidad}:{previo}"),
        _ => privacidad,
    };
    let temporal = PathBuf::from(rutas.tmp());
    let temporal = if temporal.is_absolute() {
        temporal
    } else {
        std::path::absolute(temporal).ok()?
    };
    let temporal_real = ruta_real_posible(&temporal)?;
    let raiz = temporal_real.join("mtplx");
    let rutas_cache = [
        raiz.join("hf-home"),
        raiz.join("hf-xet"),
        raiz.join("hf-assets"),
        raiz.join("xdg-cache"),
        raiz.join("tmp"),
    ];
    for ruta in &rutas_cache {
        if fs::symlink_metadata(ruta).is_ok_and(|m| m.file_type().is_symlink())
            || !ruta_real_posible(ruta)?.starts_with(&temporal_real)
        {
            return None;
        }
    }
    let hub = ruta_real_posible(Path::new(rutas.hf_hub()))?
        .to_string_lossy()
        .into_owned();
    Some(vec![
        (
            "HF_HOME".into(),
            rutas_cache[0].to_string_lossy().into_owned(),
        ),
        ("HF_HUB_CACHE".into(), hub.clone()),
        ("HUGGINGFACE_HUB_CACHE".into(), hub.clone()),
        ("TRANSFORMERS_CACHE".into(), hub),
        (
            "HF_XET_CACHE".into(),
            rutas_cache[1].to_string_lossy().into_owned(),
        ),
        (
            "HF_ASSETS_CACHE".into(),
            rutas_cache[2].to_string_lossy().into_owned(),
        ),
        (
            "XDG_CACHE_HOME".into(),
            rutas_cache[3].to_string_lossy().into_owned(),
        ),
        (
            "TMPDIR".into(),
            rutas_cache[4].to_string_lossy().into_owned(),
        ),
        ("TMP".into(), rutas_cache[4].to_string_lossy().into_owned()),
        ("TEMP".into(), rutas_cache[4].to_string_lossy().into_owned()),
        ("HF_HUB_DISABLE_TELEMETRY".into(), "1".into()),
        ("DO_NOT_TRACK".into(), "1".into()),
        ("MTPLX_FLIGHT_TEXT".into(), "off".into()),
        ("MTPLX_REQUEST_LOG_CONTENT".into(), "0".into()),
        ("PYTHONPATH".into(), pythonpath),
    ])
}

/// Mensaje del `ValueError` de Python (`entorno_servidor`) cuando una caché escapa del temporal.
pub(super) const MENSAJE_CACHES_MTPLX: &str =
    "las cachés de MTPLX deben quedarse dentro del temporal de la unidad";

/// Las rutas que MTPLX crea al arrancar: la raíz de sus cachés, cada caché del Hub (confinadas a
/// `BRIDA_TMP`) y la carpeta de sesión de SSD.
pub(super) struct MtplxCaches {
    pub(super) temporal_real: PathBuf,
    pub(super) raiz: PathBuf,
    pub(super) caches: Vec<PathBuf>,
    pub(super) sesiones: PathBuf,
}

/// Resuelve las rutas de caché de MTPLX a partir de `BRIDA_TMP` y del identificador. `None` si el
/// temporal no se puede resolver (la preparación ya deriva antes).
pub(super) fn caches_mtplx(rutas: &RutasBrida, ident: &str) -> Option<MtplxCaches> {
    let temporal = PathBuf::from(rutas.tmp());
    let temporal = if temporal.is_absolute() {
        temporal
    } else {
        std::path::absolute(temporal).ok()?
    };
    let temporal_real = ruta_real_posible(&temporal)?;
    let raiz = temporal_real.join("mtplx");
    let caches = vec![
        raiz.join("hf-home"),
        raiz.join("hf-xet"),
        raiz.join("hf-assets"),
        raiz.join("xdg-cache"),
        raiz.join("tmp"),
    ];
    let sesiones = Path::new(rutas.nvme()).join("mtplx/sesiones").join(ident);
    Some(MtplxCaches {
        temporal_real,
        raiz,
        caches,
        sesiones,
    })
}

/// Crea las cachés de MTPLX al arrancar, como `entorno_servidor` de Python dentro de
/// `exec_backend`: la raíz y cada caché con 0700, validando que queden confinadas a `BRIDA_TMP`;
/// después la carpeta de sesión. Un fallo de confinamiento lleva el mensaje del `ValueError`.
pub(super) fn crear_caches_mtplx(caches: &MtplxCaches) -> std::io::Result<()> {
    fs::create_dir_all(&caches.raiz)?;
    for ruta in &caches.caches {
        match DirBuilder::new().mode(0o700).create(ruta) {
            Ok(()) => {}
            Err(error) if error.kind() == std::io::ErrorKind::AlreadyExists => {}
            Err(error) => return Err(error),
        }
        let meta = fs::symlink_metadata(ruta)?;
        let real = fs::canonicalize(ruta)?;
        if meta.file_type().is_symlink()
            || !real.starts_with(&caches.temporal_real)
            || !ruta.is_dir()
        {
            return Err(std::io::Error::other(MENSAJE_CACHES_MTPLX));
        }
    }
    fs::create_dir_all(&caches.sesiones)?;
    Ok(())
}

/// `os.path.realpath` para rutas que aún pueden no existir.
fn ruta_real_posible(ruta: &Path) -> Option<PathBuf> {
    let mut cursor = ruta;
    let mut pendientes = Vec::new();
    loop {
        if let Ok(mut real) = fs::canonicalize(cursor) {
            for componente in pendientes.iter().rev() {
                real.push(componente);
            }
            return Some(real);
        }
        pendientes.push(cursor.file_name()?.to_owned());
        cursor = cursor.parent()?;
    }
}

/// `env.get(nombre)` del entorno que prepara `entorno_backend`: el del catálogo manda sobre el
/// del proceso. `None` deriva (un valor que no es texto).
fn spec_o_entorno(spec: &Spec, nombre: &str) -> Result<Option<String>, Deriva> {
    if let Some(Value::Object(propio)) = spec.get("entorno")
        && let Some(valor) = propio.get(nombre)
    {
        return valor.as_str().map(|v| Some(v.to_owned())).ok_or(Deriva);
    }
    match std::env::var(nombre) {
        Ok(v) => Ok(Some(v)),
        Err(std::env::VarError::NotPresent) => Ok(None),
        Err(std::env::VarError::NotUnicode(_)) => Err(Deriva),
    }
}

/// `os.path.expanduser` para `~` y `~/…` con el `HOME`; `None` para `~cuenta`.
pub(super) fn expandir(ruta: &str, home: &str) -> Option<String> {
    let Some(resto) = ruta.strip_prefix('~') else {
        return Some(ruta.to_owned());
    };
    if !resto.is_empty() && !resto.starts_with('/') {
        return None;
    }
    let resultado = format!("{}{resto}", home.trim_end_matches('/'));
    Some(if resultado.is_empty() {
        "/".into()
    } else {
        resultado
    })
}

#[cfg(test)]
mod pruebas {
    use super::*;
    use brida_nucleo::{Entorno, RutasBrida};
    use serde_json::json;
    use std::collections::BTreeMap;
    use std::os::unix::fs::symlink;
    use std::time::{SystemTime, UNIX_EPOCH};

    struct Limpiar(PathBuf);

    impl Drop for Limpiar {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.0);
        }
    }

    fn spec(valor: &Value) -> Spec {
        valor.as_object().cloned().unwrap_or_default()
    }

    fn base_aislada_mtplx(nombre: &str) -> PathBuf {
        let nonce = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .expect("reloj monotónico")
            .as_nanos();
        let base = std::env::temp_dir().join(format!(
            "brida-mtplx-{nombre}-{}-{nonce}",
            std::process::id()
        ));
        fs::create_dir_all(base.join("brida-tmp/pruebas-gestor/caso"))
            .expect("crear temporal aislado");
        fs::canonicalize(base).expect("canonicalizar temporal aislado")
    }

    fn rutas_mtplx(base: &Path) -> RutasBrida {
        let home = base.join("home");
        // Sin almacenamiento propio, la carpeta de sesiones iría al disco de modelos de este equipo.
        let almacen = base.join("brida-tmp/pruebas-gestor/caso/almacen");
        fs::create_dir_all(&home).expect("crear home aislado");
        fs::create_dir_all(&almacen).expect("crear almacenamiento aislado");
        let variables = BTreeMap::from([
            ("HOME".to_owned(), home.to_string_lossy().into_owned()),
            (
                "GESTOR_PRUEBA_RAIZ".to_owned(),
                almacen.to_string_lossy().into_owned(),
            ),
            (
                "BRIDA_TMP".to_owned(),
                base.join("brida-tmp").to_string_lossy().into_owned(),
            ),
            (
                "GESTOR_PRUEBA".to_owned(),
                base.join("brida-tmp/pruebas-gestor/caso")
                    .to_string_lossy()
                    .into_owned(),
            ),
        ]);
        let entorno = Entorno::nuevo(variables, home.to_string_lossy().into_owned());
        RutasBrida::resolver(&entorno).expect("resolver rutas aisladas")
    }

    #[test]
    fn mtplx_se_prepara_sin_efectos() {
        assert!(
            Motor::Mtplx.prepara_sin_efectos(),
            "MTPLX puede prepararse sin escribir"
        );
        assert!(
            !Motor::Uzu.prepara_sin_efectos(),
            "un motor fuera de la lista sí tiene efectos"
        );
    }

    #[test]
    fn crear_caches_mtplx_deja_las_caches_en_0700() {
        use std::os::unix::fs::MetadataExt;
        let base = base_aislada_mtplx("caches-0700");
        let _limpiar = Limpiar(base.clone());
        let rutas = rutas_mtplx(&base);
        let caches = caches_mtplx(&rutas, "ident").expect("resolver cachés");
        crear_caches_mtplx(&caches).expect("crear cachés");
        assert!(caches.raiz.is_dir(), "la raíz de cachés existe");
        for ruta in &caches.caches {
            assert!(ruta.is_dir(), "la caché {} es directorio", ruta.display());
            let meta = fs::metadata(ruta).expect("metadata de la caché");
            assert_eq!(
                meta.mode() & 0o777,
                0o700,
                "permisos 0700 en {}",
                ruta.display()
            );
        }
        assert!(caches.sesiones.is_dir(), "la carpeta de sesiones existe");
        assert!(
            caches.sesiones.starts_with(&base),
            "las sesiones no salen de la prueba"
        );
    }

    #[test]
    fn crear_caches_mtplx_rechaza_una_caché_enlazada_fuera_del_temporal() {
        let base = base_aislada_mtplx("caches-escape");
        let _limpiar = Limpiar(base.clone());
        let rutas = rutas_mtplx(&base);
        let caches = caches_mtplx(&rutas, "ident").expect("resolver cachés");
        fs::create_dir_all(&caches.raiz).expect("crear la raíz de cachés");
        let fuera = base.join("fuera");
        fs::create_dir_all(&fuera).expect("crear el destino externo");
        symlink(fuera, caches.caches[0].as_path()).expect("enlazar la caché fuera");
        let error =
            crear_caches_mtplx(&caches).expect_err("una caché enlazada fuera debe rechazar");
        assert_eq!(error.to_string(), MENSAJE_CACHES_MTPLX);
    }

    #[test]
    fn expandir_como_expanduser() {
        assert_eq!(expandir("~/m", "/h/").as_deref(), Some("/h/m"));
        assert_eq!(expandir("~", "/").as_deref(), Some("/"));
        assert_eq!(expandir("/a/~", "/h").as_deref(), Some("/a/~"));
        assert_eq!(expandir("~otra/x", "/h"), None);
    }

    #[test]
    fn entorno_mtplx_canonicaliza_el_hub_configurado_con_enlace_simbolico() {
        let nonce = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .expect("reloj monotónico")
            .as_nanos();
        let base = std::env::temp_dir().join(format!(
            "brida-mtplx-hub-symlink-{}-{nonce}",
            std::process::id()
        ));
        fs::create_dir_all(&base).expect("crear temporal aislado");
        let base = fs::canonicalize(base).expect("canonicalizar temporal aislado");
        let _limpiar = Limpiar(base.clone());

        let home = base.join("home");
        let brida_tmp = base.join("brida-tmp");
        let prueba = brida_tmp.join("pruebas-gestor/caso");
        let nvme_pruebas = brida_tmp.join("pruebas-gestor");
        let hub_real = base.join("hub-real");
        let hub_enlace = nvme_pruebas
            .join("aislados")
            .join(std::process::id().to_string())
            .join("hub");
        let volumenes = base.join("Volumes");
        for ruta in [&home, &prueba, &hub_real, &volumenes] {
            fs::create_dir_all(ruta).expect("crear raíz de prueba");
        }
        fs::create_dir_all(hub_enlace.parent().expect("directorio del enlace"))
            .expect("crear aislados");
        symlink(&hub_real, &hub_enlace).expect("enlazar el Hub aislado");

        let home = home.to_string_lossy().into_owned();
        let brida_tmp = brida_tmp.to_string_lossy().into_owned();
        let prueba = prueba.to_string_lossy().into_owned();
        let variables = BTreeMap::from([
            ("HOME".to_owned(), home.clone()),
            ("BRIDA_TMP".to_owned(), brida_tmp),
            ("GESTOR_PRUEBA".to_owned(), prueba),
        ]);
        let entorno =
            Entorno::nuevo(variables, home).con_raiz_volumenes(volumenes.to_string_lossy());
        let rutas = RutasBrida::resolver(&entorno).expect("resolver rutas aisladas");
        assert_eq!(rutas.hf_hub(), hub_enlace.to_string_lossy());

        let variables = entorno_mtplx(&rutas, &spec(&json!({"entorno": {"PYTHONPATH": ""}})))
            .expect("preparar el entorno MTPLX");
        let variables: std::collections::HashMap<_, _> = variables.into_iter().collect();
        let hub_real = fs::canonicalize(&hub_real).expect("resolver destino del enlace");
        assert_eq!(
            variables.get("HF_HUB_CACHE").map(String::as_str),
            hub_real.to_str()
        );
        assert_eq!(
            variables.get("HUGGINGFACE_HUB_CACHE"),
            variables.get("HF_HUB_CACHE")
        );
        assert_eq!(
            variables.get("TRANSFORMERS_CACHE"),
            variables.get("HF_HUB_CACHE")
        );
    }

    #[test]
    fn la_orden_de_llama_cpp_sigue_al_original() {
        let s = spec(
            &json!({"pesos": "~/m.gguf", "contexto": 4096, "parallel_slots": 2,
            "perfil_aplicado": true, "cache_type_k": "q8_0", "max_tokens": 9000,
            "sampling": {"temperature": 0.7, "presence_penalty": 0, "frequency_penalty": 0.5},
            "extra_args": ["--x"]}),
        );
        let orden = orden_llamacpp("m", &s, 8893, "/h").expect("orden");
        assert_eq!(
            orden.join(" "),
            "/opt/homebrew/bin/llama-server -m /h/m.gguf --alias m --host 127.0.0.1 --port 8893 \
             -c 8192 -ngl 999 --jinja -np 2 --cache-type-k q8_0 --temp 0.7 \
             --frequency-penalty 0.5 --n-predict 4096 --x"
        );
        assert!(orden_llamacpp("m", &spec(&json!({"pesos": 1})), 1, "/h").is_none());
        assert!(
            orden_llamacpp(
                "m",
                &spec(&json!({"pesos": "p", "max_tokens": true})),
                1,
                "/h"
            )
            .is_none()
        );
    }

    #[test]
    fn el_filtro_retira_las_cinco_opciones_nombres_de_c3_en_sus_dos_formas() {
        for opcion in ["--host", "--port", "--model", "--model-id"] {
            let (salida, retirados) = filtrar_argumentos(
                Some(&json!([opcion, "valor"])),
                GESTIONADOS_MTPLX,
                CON_VALOR_MTPLX,
            );
            assert!(
                salida.is_empty(),
                "{opcion} en forma --x valor debe retirarse con su valor: {salida:?}"
            );
            assert_eq!(
                retirados.join(" "),
                opcion,
                "{opcion} debe avisarse por su nombre"
            );
            let (salida, retirados) = filtrar_argumentos(
                Some(&json!([format!("{opcion}=valor")])),
                GESTIONADOS_MTPLX,
                CON_VALOR_MTPLX,
            );
            assert!(
                salida.is_empty(),
                "{opcion} en forma --x=valor debe retirarse: {salida:?}"
            );
            assert_eq!(
                retirados.join(" "),
                opcion,
                "{opcion} debe avisarse por su nombre"
            );
        }
        // --no-auth es una bandera: se retira sola y no se traga el argumento siguiente.
        let (salida, retirados) = filtrar_argumentos(
            Some(&json!(["--no-auth"])),
            GESTIONADOS_MTPLX,
            CON_VALOR_MTPLX,
        );
        assert!(salida.is_empty(), "--no-auth debe retirarse: {salida:?}");
        assert_eq!(
            retirados.join(" "),
            "--no-auth",
            "--no-auth debe avisarse por su nombre"
        );
        let (salida, retirados) = filtrar_argumentos(
            Some(&json!(["--no-auth", "--temperature", "0.2"])),
            GESTIONADOS_MTPLX,
            CON_VALOR_MTPLX,
        );
        assert_eq!(
            salida.join(" "),
            "--temperature 0.2",
            "--no-auth no consume el siguiente argumento"
        );
        assert_eq!(retirados.join(" "), "--no-auth");
    }

    #[test]
    fn el_filtro_retira_las_opciones_anadidas_por_la_revision_c3() {
        for opcion in [
            "--api-key",
            "--api-key-file",
            "--rate-limit",
            "--output",
            "--cache-dir",
            "--project-root",
        ] {
            let (salida, retirados) = filtrar_argumentos(
                Some(&json!([opcion, "valor"])),
                GESTIONADOS_MTPLX,
                CON_VALOR_MTPLX,
            );
            assert!(
                salida.is_empty(),
                "{opcion} debe retirarse con su valor: {salida:?}"
            );
            assert_eq!(
                retirados.join(" "),
                opcion,
                "{opcion} debe avisarse por su nombre"
            );
        }
        for opcion in [
            "--trust-network",
            "--open-browser",
            "--unsafe-force-unverified",
            "--retrieval-trust-remote-code",
            "--yes",
            "--allow-swap",
            "--download",
            "--json",
            "--no-stats-footer",
            "--offline",
        ] {
            let (salida, retirados) =
                filtrar_argumentos(Some(&json!([opcion])), GESTIONADOS_MTPLX, CON_VALOR_MTPLX);
            assert!(salida.is_empty(), "{opcion} debe retirarse: {salida:?}");
            assert_eq!(
                retirados.join(" "),
                opcion,
                "{opcion} debe avisarse por su nombre"
            );
        }
    }

    #[test]
    fn el_filtro_cubre_las_abreviaturas_sin_ambiguedad_de_argparse() {
        let (salida, retirados) = filtrar_argumentos(
            Some(&json!(["--hos", "0.0.0.0", "--po", "8080", "--top-k", "5"])),
            GESTIONADOS_MTPLX,
            CON_VALOR_MTPLX,
        );
        assert_eq!(
            salida.join(" "),
            "--top-k 5",
            "las opciones legítimas se conservan con su valor"
        );
        assert_eq!(
            retirados.join(" "),
            "--hos --po",
            "las abreviaturas se avisan por el nombre tecleado"
        );
    }

    #[test]
    fn el_filtro_conserva_las_opciones_legitimas_de_serve() {
        let mut entrada: Vec<&str> = Vec::new();
        for opcion in [
            "--context-window",
            "--temperature",
            "--top-k",
            "--top-p",
            "--fan-mode",
            "--ssd-session-cache",
            "--ssd-session-cache-dir",
            "--ssd-session-cache-max-size",
            "--memory-limit",
            "--max-tokens",
            "--reasoning-parser",
            "--embedding-model",
        ] {
            entrada.push(opcion);
            entrada.push("valor");
        }
        let (salida, retirados) =
            filtrar_argumentos(Some(&json!(entrada)), GESTIONADOS_MTPLX, CON_VALOR_MTPLX);
        assert!(
            retirados.is_empty(),
            "ninguna opción legítima debe retirarse: {retirados:?}"
        );
        assert_eq!(
            salida.join(" "),
            entrada.join(" "),
            "las opciones legítimas se conservan con su valor"
        );
    }

    #[test]
    fn el_filtro_mantiene_los_gestionados_históricos_de_pérdida_y_especulación() {
        let (salida, retirados) = filtrar_argumentos(
            Some(&json!([
                "--kv-quant",
                "q8",
                "--speculation=off",
                "--s-mode",
                "--temperature",
                "0.2",
                "--paged-kv-quantization",
                "q4",
                "--no-s-mode"
            ])),
            GESTIONADOS_MTPLX,
            CON_VALOR_MTPLX,
        );
        assert_eq!(
            salida.join(" "),
            "--temperature 0.2",
            "solo sobrevive lo que Brida no fija"
        );
        assert_eq!(
            retirados.join(" "),
            "--kv-quant --speculation --s-mode --paged-kv-quantization --no-s-mode",
            "los gestionados históricos se retiran por su nombre"
        );
    }

    #[test]
    fn el_núcleo_del_filtro_es_reutilizable_con_otro_conjunto() {
        // El núcleo genérico funciona con cualquier conjunto gestionado.
        let (salida, retirados) = filtrar_argumentos(
            Some(&json!(["--verbosity", "3", "--keep"])),
            &["--verbosity"],
            &["--verbosity"],
        );
        assert_eq!(salida.join(" "), "--keep", "lo no gestionado se conserva");
        assert_eq!(
            retirados.join(" "),
            "--verbosity",
            "lo gestionado se retira y se nombra"
        );
    }

    #[test]
    fn entorno_mtplx_usa_biblioteca_en_pythonpath() {
        let base = base_aislada_mtplx("mtplx-lib");
        let _limpiar = Limpiar(base.clone());
        let home = base.join("home");
        let brida_tmp = base.join("brida-tmp");
        let prueba = brida_tmp.join("pruebas-gestor/caso");
        let volumenes = base.join("Volumes");
        for ruta in [&home, &prueba, &volumenes] {
            fs::create_dir_all(ruta).expect("crear raíz");
        }
        let home_s = home.to_string_lossy().into_owned();
        let entorno = Entorno::nuevo(
            BTreeMap::from([
                ("HOME".to_owned(), home_s.clone()),
                (
                    "BRIDA_TMP".to_owned(),
                    brida_tmp.to_string_lossy().into_owned(),
                ),
                (
                    "GESTOR_PRUEBA".to_owned(),
                    prueba.to_string_lossy().into_owned(),
                ),
            ]),
            home_s.clone(),
        )
        .con_raiz_volumenes(volumenes.to_string_lossy());
        let rutas = RutasBrida::resolver(&entorno).expect("resolver rutas");
        let lib_externa = base.join("lib-externa");
        fs::create_dir_all(lib_externa.join("gestor_modelos/privacidad_mtplx"))
            .expect("crear privacidad_mtplx");
        let esperado = format!(
            "{}/gestor_modelos/privacidad_mtplx",
            lib_externa.to_string_lossy()
        );
        let variables = entorno_mtplx_con(
            &rutas,
            &spec(&json!({"entorno": {"PYTHONPATH": ""}})),
            &lib_externa.to_string_lossy(),
        )
        .expect("entorno_mtplx_con");
        let pythonpath = variables
            .into_iter()
            .find(|(k, _)| k == "PYTHONPATH")
            .map(|(_, v)| v)
            .expect("PYTHONPATH");
        assert_eq!(pythonpath, esperado);
        assert!(
            !pythonpath.starts_with(&home_s),
            "no debe apuntar a HOME/.local/lib cuando la biblioteca es externa"
        );
    }

    #[test]
    fn resolver_ruta_mtplx_limita_refs_main_a_256_bytes() {
        let base = base_aislada_mtplx("refs-main");
        let _limpiar = Limpiar(base.clone());
        let raiz = base.join("models--youssofal--qwen4-35b-a3b-mtplx-bare-speed");
        let revision = "a".repeat(40);
        let snapshot = raiz.join("snapshots").join(&revision);
        fs::create_dir_all(&snapshot).expect("crear snapshot");
        fs::write(snapshot.join("config.json"), b"{}").expect("escribir config");
        fs::create_dir_all(raiz.join("refs")).expect("crear refs");
        let referencia = raiz.join("refs/main");
        let ruta = raiz.to_str().expect("ruta UTF-8");
        // 256 bytes justos: la revisión con espacios alrededor sigue valiendo.
        fs::write(&referencia, format!("{revision}{}", " ".repeat(216)))
            .expect("escribir refs/main de 256 bytes");
        assert_eq!(
            resolver_ruta_mtplx(ruta),
            Some(snapshot.to_str().expect("snapshot UTF-8").to_owned())
        );
        // `config.json` en el almacén común de su caché vale; en otro sitio, no.
        let (config, comun) = (snapshot.join("config.json"), "ab".repeat(32));
        fs::create_dir_all(base.join("blobs/ab")).expect("crear almacén");
        fs::create_dir_all(raiz.join("blobs")).expect("crear blobs");
        fs::rename(&config, base.join("blobs/ab").join(&comun)).expect("llevar al almacén");
        symlink(format!("../../blobs/ab/{comun}"), raiz.join("blobs/c")).expect("enlazar blob");
        symlink("../../blobs/c", &config).expect("enlazar config");
        assert!(resolver_ruta_mtplx(ruta).is_some());
        fs::remove_file(&config).expect("quitar enlace");
        fs::write(base.join("fuera.json"), b"{}").expect("escribir fuera");
        symlink(base.join("fuera.json"), &config).expect("enlazar fuera");
        assert_eq!(resolver_ruta_mtplx(ruta), None);
        // 257 bytes: se rechaza igual que en Python (tope de 256).
        fs::write(&referencia, format!("{revision}{}", " ".repeat(217)))
            .expect("escribir refs/main de 257 bytes");
        assert_eq!(resolver_ruta_mtplx(ruta), None);
    }
}
