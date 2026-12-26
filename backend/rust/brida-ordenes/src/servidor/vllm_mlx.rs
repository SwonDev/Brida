//! La rama vLLM-MLX de `comando_backend` (`lanzador_vllm_mlx.comando`) y su `entorno_backend`: el
//! servidor de `vllm-mlx` con el intérprete de su runtime dedicado, solo en loopback, sin descargas
//! y con el registro en `WARNING` antes de importarlo. Comparte con Rapid-MLX las comprobaciones,
//! el entorno cerrado y la sesión.

use brida_nucleo::RutasBrida;

use super::comando::{Spec, Variables};
use super::rapid_mlx::{HOST_LOCAL, Servidor};

/// `RESERVADOS`.
const RESERVADOS: [&str; 6] = [
    "--host",
    "--port",
    "--served-model-name",
    "--models-config",
    "--trust-remote-code",
    "--api-key",
];
/// `FIJOS`.
const FIJOS: [&str; 5] = [
    "--offline",
    "--timeout",
    "3600",
    "--max-request-tokens",
    "1048576",
];
/// `ARRANQUE`.
const ARRANQUE: &str = "import os, sys; clave = os.environ.pop('BRIDA_CLAVE_MOTOR', None); \
                        sys.argv += ['--api-key=' + clave] if clave else []; \
                        import logging; logging.basicConfig(level=logging.WARNING); \
                        from vllm_mlx.cli import main; main()";

/// `comando_backend` de vLLM-MLX y su entorno completo; `None` deriva.
pub(super) fn orden(
    rutas: &RutasBrida,
    ident: &str,
    spec: &Spec,
    puerto: u16,
    home: &str,
) -> Option<(Vec<String>, Variables)> {
    let servidor = Servidor {
        motor: "vllm-mlx",
        reservados: &RESERVADOS,
        propias: &[],
    };
    let p = servidor.preparar(rutas, ident, spec, puerto, home)?;
    Some((
        orden_serve(&p.python, &p.pesos, ident, puerto, p.extra),
        p.variables,
    ))
}

/// `orden(python, pesos, ident, puerto, extra)`.
fn orden_serve(
    python: &str,
    pesos: &str,
    ident: &str,
    puerto: u16,
    extra: Vec<String>,
) -> Vec<String> {
    let puerto = puerto.to_string();
    [
        python,
        "-P",
        "-c",
        ARRANQUE,
        "serve",
        pesos,
        "--host",
        HOST_LOCAL,
        "--port",
        &puerto,
        "--served-model-name",
        ident,
    ]
    .into_iter()
    .chain(FIJOS)
    .map(str::to_owned)
    .chain(extra)
    .collect()
}

#[cfg(test)]
mod pruebas {
    use super::{ARRANQUE, RESERVADOS, orden_serve};
    use crate::servidor::rapid_mlx::{argumentos_extra, variables};
    use serde_json::json;

    /// La salida de `lanzador_vllm_mlx.orden("/r/p", "/d/m", "m", 47003, ["--x"])`.
    #[test]
    fn la_orden_como_la_del_original() {
        assert_eq!(
            orden_serve("/r/p", "/d/m", "m", 47003, vec!["--x".into()]),
            [
                "/r/p",
                "-P",
                "-c",
                ARRANQUE,
                "serve",
                "/d/m",
                "--host",
                "127.0.0.1",
                "--port",
                "47003",
                "--served-model-name",
                "m",
                "--offline",
                "--timeout",
                "3600",
                "--max-request-tokens",
                "1048576",
                "--x"
            ]
        );
    }

    #[test]
    fn el_entorno_no_lleva_las_variables_de_rapid_mlx() {
        let entorno = variables("/s", &[]);
        assert_eq!(entorno.len(), 15);
        assert!(!entorno.iter().any(|(k, _)| k.starts_with("RAPID_")));
    }

    #[test]
    fn los_reservados_y_sus_abreviaturas_derivan() {
        for (argumento, vale) in [
            ("--max-num-seqs", true),
            ("--trust", false),
            ("--models-config=/x", false),
        ] {
            let spec = json!({ "extra_args": [argumento] })
                .as_object()
                .cloned()
                .unwrap_or_default();
            assert_eq!(
                argumentos_extra(&spec, &RESERVADOS).is_some(),
                vale,
                "{argumento}"
            );
        }
    }
}
