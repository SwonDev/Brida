//! La rama Rapid-MLX de `comando_backend` (`lanzador_rapid_mlx.comando`) y su `entorno_backend`
//! (`lanzador_rapid_mlx.entorno_servidor`): `python -P -m rapid_mlx serve` con el intérprete del
//! runtime dedicado, solo en loopback, sin cachés en disco ni descargas, y con un entorno cerrado
//! (una lista blanca, sin el del proceso ni el del catálogo) cuyo HOME, temporales y cachés viven
//! en una sesión junto al runtime.
//!
//! Solo se porta el arranque sin ajustes de la instancia (sin `--loop` ni `--ssd-offload`): con
//! ajustes, `--probar-spec` y `--servir-modelo` ya derivan antes de llegar aquí. Todo lo que haría
//! fallar al original deriva antes de crear nada; el único efecto son las carpetas de la sesión.

use std::path::Path;

use brida_nucleo::{RutasBrida, json_py, montajes, motores, util};
use serde_json::Value;

use super::comando::{Spec, Variables, expandir, extra_args};

/// `HOST_LOCAL`.
pub(super) const HOST_LOCAL: &str = "127.0.0.1";
/// `RESERVADOS`: lo que fija el lanzador; tampoco valen sus abreviaturas (argparse las acepta).
const RESERVADOS: [&str; 6] = [
    "--host",
    "--port",
    "--served-model-name",
    "--loop",
    "--loop-adapter",
    "--ssd-offload",
];
/// `PRIVACIDAD`: sin cachés en disco, sin descargas y el registro en `WARNING`.
const PRIVACIDAD: [&str; 4] = [
    "--disable-disk-caches",
    "--disable-model-downloads",
    "--log-level",
    "WARNING",
];
/// `VARIABLES_FIJAS`: la lista blanca del entorno del servidor.
const VARIABLES_FIJAS: [(&str, &str); 7] = [
    ("PATH", "/usr/bin:/bin:/usr/sbin:/sbin"),
    ("LANG", "C.UTF-8"),
    ("PYTHONDONTWRITEBYTECODE", "1"),
    ("PYTHONNOUSERSITE", "1"),
    ("HF_HUB_OFFLINE", "1"),
    ("TRANSFORMERS_OFFLINE", "1"),
    ("DO_NOT_TRACK", "1"),
];
/// `VARIABLES_RAPID`: la telemetría, las cachés y las descargas de Rapid-MLX, apagadas.
const VARIABLES_RAPID: [(&str, &str); 4] = [
    ("RAPID_MLX_TELEMETRY", "0"),
    ("RAPID_MLX_DISABLE_VERSION_CHECK", "1"),
    ("RAPID_MLX_DISABLE_DISK_CACHES", "1"),
    ("RAPID_MLX_DISABLE_MODEL_DOWNLOADS", "1"),
];
/// `SUBDIRS_SESION`: cada variable y su subcarpeta de la sesión.
const SUBDIRS_SESION: [(&str, &str); 8] = [
    ("HOME", "home"),
    ("TMPDIR", "tmp"),
    ("XDG_CACHE_HOME", "cache"),
    ("XDG_CONFIG_HOME", "config"),
    ("XDG_STATE_HOME", "estado"),
    ("XDG_DATA_HOME", "datos"),
    ("HF_HOME", "hf"),
    ("HF_HUB_CACHE", "hf/hub"),
];

/// `comando_backend` de Rapid-MLX sin ajustes de la instancia y su entorno completo; `None` deriva.
pub(super) fn orden(
    rutas: &RutasBrida,
    ident: &str,
    spec: &Spec,
    puerto: u16,
    home: &str,
) -> Option<(Vec<String>, Variables)> {
    if !python_moderno() {
        return None;
    }
    let servidor = Servidor {
        motor: "rapid-mlx",
        reservados: &RESERVADOS,
        propias: &VARIABLES_RAPID,
    };
    let p = servidor.preparar(rutas, ident, spec, puerto, home)?;
    Some((
        orden_serve(&p.python, &p.pesos, ident, puerto, p.extra),
        p.variables,
    ))
}

/// Lo que cambia entre los servidores de MLX que arrancan con el Python de su runtime dedicado.
pub(super) struct Servidor {
    pub(super) motor: &'static str,
    /// Los argumentos que fija Brida; tampoco valen sus abreviaturas.
    pub(super) reservados: &'static [&'static str],
    /// Sus variables, además de `VARIABLES_FIJAS`.
    pub(super) propias: &'static [(&'static str, &'static str)],
}

/// Lo comprobado antes de componer la orden, con las carpetas de la sesión ya creadas.
pub(super) struct Preparado {
    pub(super) python: String,
    pub(super) pesos: String,
    pub(super) extra: Vec<String>,
    pub(super) variables: Variables,
}

impl Servidor {
    /// `python_y_pesos`, `argumentos_extra` y `entorno_servidor`; `None` deriva sin crear nada.
    pub(super) fn preparar(
        &self,
        rutas: &RutasBrida,
        ident: &str,
        spec: &Spec,
        puerto: u16,
        home: &str,
    ) -> Option<Preparado> {
        if !ident_seguro(ident) || puerto < 1024 {
            return None;
        }
        let python = interprete(rutas, spec, self.motor)?;
        let pesos = pesos(rutas, spec, home)?;
        let extra = argumentos_extra(spec, self.reservados)?;
        let runtime = format!("{}/{}", rutas.runtimes_dedicados(), self.motor);
        if !motores::destino_instalable(rutas, &runtime) {
            return None;
        }
        let variables = variables(&format!("{runtime}/sesion"), self.propias);
        for (clave, _) in SUBDIRS_SESION {
            let carpeta = variables.iter().find(|(k, _)| k == clave)?;
            util::makedirs(&carpeta.1, 0o700).ok()?;
        }
        Some(Preparado {
            python,
            pesos,
            extra,
            variables,
        })
    }
}

/// `IDENT`: `[A-Za-z0-9][A-Za-z0-9._-]{0,127}`.
fn ident_seguro(ident: &str) -> bool {
    let b = ident.as_bytes();
    b.first().is_some_and(u8::is_ascii_alphanumeric)
        && b.len() <= 128
        && b.iter()
            .all(|c| c.is_ascii_alphanumeric() || matches!(c, b'.' | b'_' | b'-'))
}

/// `orden_python` emite `-P -m` solo con un Python 3.11 o posterior, el que ejecuta el original
/// (`#!/usr/bin/env python3`). Se reconoce por el nombre del `python3` del PATH ya resuelto
/// (`python3.N`); cualquier otro deriva.
fn python_moderno() -> bool {
    let Some(path) = std::env::var_os("PATH") else {
        return false;
    };
    let Some(python) = std::env::split_paths(&path)
        .map(|d| d.join("python3"))
        .find(|p| util::es_ejecutable(p))
    else {
        return false;
    };
    let Ok(real) = std::fs::canonicalize(python) else {
        return false;
    };
    let nombre = real
        .file_name()
        .and_then(|n| n.to_str())
        .unwrap_or_default();
    nombre
        .strip_prefix("python3.")
        .filter(|v| !v.is_empty() && v.bytes().all(|b| b.is_ascii_digit()))
        .and_then(|v| v.parse::<u32>().ok())
        .is_some_and(|menor| menor >= 11)
}

/// `spec.get("binario_forzado") or motores.binario_activo(MOTOR)`, sin expandir, con su ruta real
/// dentro de los runtimes dedicados y fuera de cualquier montaje de red.
fn interprete(rutas: &RutasBrida, spec: &Spec, motor: &str) -> Option<String> {
    let python = match spec
        .get("binario_forzado")
        .filter(|v| json_py::verdadero(Some(v)))
    {
        Some(Value::String(p)) => p.clone(),
        Some(_) => return None,
        None => {
            let registro = motores::registro(rutas).ok()?;
            motores::binario_activo(rutas, &registro, motor)
                .ok()?
                .filter(|p| !p.is_empty())?
        }
    };
    let entorno = rutas.entorno();
    let real = entorno.real(&python);
    let raiz = entorno.real(rutas.runtimes_dedicados());
    (real.starts_with(&format!("{raiz}/")) && !montajes::en_volumen_de_red(&real)).then_some(python)
}

/// `os.path.expanduser(str(spec.get("ruta") or spec.get("pesos") or ""))`: una carpeta que
/// responde.
fn pesos(rutas: &RutasBrida, spec: &Spec, home: &str) -> Option<String> {
    let valor = ["ruta", "pesos"]
        .into_iter()
        .find_map(|clave| spec.get(clave).filter(|v| json_py::verdadero(Some(v))));
    let Some(Value::String(pesos)) = valor else {
        return None;
    };
    let pesos = expandir(pesos, home)?;
    let entorno = rutas.entorno();
    (!montajes::inaccesible(&pesos, entorno.home_para_expandir(), entorno.cwd())
        && Path::new(&pesos).is_dir())
    .then_some(pesos)
}

/// `argumentos_extra(spec, reservados)`: ningún reservado ni una abreviatura suya.
pub(super) fn argumentos_extra(spec: &Spec, reservados: &[&str]) -> Option<Vec<String>> {
    let extra = extra_args(spec)?;
    let reservado = |valor: &str| {
        let opcion = valor.split('=').next().unwrap_or_default();
        reservados.contains(&opcion)
            || (opcion.chars().count() > 2 && reservados.iter().any(|r| r.starts_with(opcion)))
    };
    (!extra.iter().any(|v| reservado(v))).then_some(extra)
}

/// `orden(python, pesos, ident, puerto, extra)` con un solo pase y sin descarga a SSD.
fn orden_serve(
    python: &str,
    pesos: &str,
    ident: &str,
    puerto: u16,
    extra: Vec<String>,
) -> Vec<String> {
    let mut args: Vec<String> = [
        python,
        "-P",
        "-m",
        "rapid_mlx",
        "serve",
        pesos,
        "--host",
        HOST_LOCAL,
        "--port",
    ]
    .into_iter()
    .map(str::to_owned)
    .collect();
    args.push(puerto.to_string());
    args.extend(["--served-model-name".to_owned(), ident.to_owned()]);
    args.extend(PRIVACIDAD.into_iter().map(str::to_owned));
    args.extend(extra);
    args
}

/// `entorno_servidor(base, propias)` sin crear nada: la lista blanca y la sesión.
pub(super) fn variables(base: &str, propias: &[(&str, &str)]) -> Variables {
    VARIABLES_FIJAS
        .iter()
        .chain(propias)
        .map(|(k, v)| ((*k).to_owned(), (*v).to_owned()))
        .chain(
            SUBDIRS_SESION
                .into_iter()
                .map(|(k, sub)| (k.to_owned(), format!("{base}/{sub}"))),
        )
        .collect()
}

#[cfg(test)]
mod pruebas {
    use super::{RESERVADOS, VARIABLES_RAPID, argumentos_extra, orden_serve, variables};
    use serde_json::json;

    /// La salida de `lanzador_rapid_mlx.orden("/r/rapid-mlx/actual/bin/python", "/d/m", "qwen4-m",
    /// 47003, ["--x", "--y=1"])`: el diferencial no llega al camino nativo, porque con
    /// `GESTOR_PRUEBA` los runtimes dedicados son `aislados/<pid>/runtimes` de cada proceso.
    #[test]
    fn la_orden_como_la_del_original() {
        let orden = orden_serve(
            "/r/rapid-mlx/actual/bin/python",
            "/d/m",
            "qwen4-m",
            47003,
            vec!["--x".into(), "--y=1".into()],
        );
        assert_eq!(
            orden,
            [
                "/r/rapid-mlx/actual/bin/python",
                "-P",
                "-m",
                "rapid_mlx",
                "serve",
                "/d/m",
                "--host",
                "127.0.0.1",
                "--port",
                "47003",
                "--served-model-name",
                "qwen4-m",
                "--disable-disk-caches",
                "--disable-model-downloads",
                "--log-level",
                "WARNING",
                "--x",
                "--y=1"
            ]
        );
    }

    /// La salida de `lanzador_rapid_mlx.entorno_servidor(raiz="/s")`.
    #[test]
    fn el_entorno_como_el_del_original() {
        let esperado = [
            ("PATH", "/usr/bin:/bin:/usr/sbin:/sbin"),
            ("LANG", "C.UTF-8"),
            ("PYTHONDONTWRITEBYTECODE", "1"),
            ("PYTHONNOUSERSITE", "1"),
            ("HF_HUB_OFFLINE", "1"),
            ("TRANSFORMERS_OFFLINE", "1"),
            ("DO_NOT_TRACK", "1"),
            ("RAPID_MLX_TELEMETRY", "0"),
            ("RAPID_MLX_DISABLE_VERSION_CHECK", "1"),
            ("RAPID_MLX_DISABLE_DISK_CACHES", "1"),
            ("RAPID_MLX_DISABLE_MODEL_DOWNLOADS", "1"),
            ("HOME", "/s/home"),
            ("TMPDIR", "/s/tmp"),
            ("XDG_CACHE_HOME", "/s/cache"),
            ("XDG_CONFIG_HOME", "/s/config"),
            ("XDG_STATE_HOME", "/s/estado"),
            ("XDG_DATA_HOME", "/s/datos"),
            ("HF_HOME", "/s/hf"),
            ("HF_HUB_CACHE", "/s/hf/hub"),
        ]
        .map(|(k, v)| (k.to_owned(), v.to_owned()));
        assert_eq!(variables("/s", &VARIABLES_RAPID), esperado);
    }

    #[test]
    fn los_reservados_y_sus_abreviaturas_derivan() {
        let spec = |extra| {
            json!({ "extra_args": extra })
                .as_object()
                .cloned()
                .unwrap_or_default()
        };
        assert!(argumentos_extra(&spec(json!(["--x", "1", "--"])), &RESERVADOS).is_some());
        for malo in ["--host", "--ho", "--port=1", "--loop-a", "--ssd"] {
            assert!(
                argumentos_extra(&spec(json!([malo])), &RESERVADOS).is_none(),
                "{malo}"
            );
        }
        assert!(argumentos_extra(&spec(json!([7])), &RESERVADOS).is_none());
    }
}
