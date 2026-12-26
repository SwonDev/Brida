//! `argos-entorno` (`backend/bin`): el entorno dedicado de Argos Translate.
//!
//! Rust atiende `instalar [--runtimes <carpeta>]`: crea el entorno con `uv` desde
//! `argos_requisitos.lock` (ruedas con SHA-256 exigido) y deja las cachés dentro del entorno.
//! Declina al original la ayuda, los errores de `argparse` (con subórdenes) y `comprobar`, que
//! prueba Argos en proceso con `traduccion.py` (en Python).

use std::io::Write as _;
use std::path::Path;
use std::process::ExitCode;
use std::time::Duration;

use brida_nucleo::motores::ErrorMotor;
use brida_nucleo::motores::entorno_python::PYTHON_ENTORNOS;
use brida_nucleo::motores::externo::EjecutorReal;
use brida_nucleo::motores::instalar::{Contexto, Plataforma, correr, ruta_uv};
use brida_nucleo::motores::red::RedReal;
use brida_nucleo::util::{abspath, es_ejecutable};
use brida_nucleo::{Entorno, RutasBrida};

use crate::FilaDerivable;

/// Filas de la tabla de órdenes que pueden declinar de este grupo.
pub(crate) const FILAS: &[FilaDerivable] = &[("argos-entorno", None, ejecutar)];

/// La carpeta de runtimes que pide `instalar`.
#[derive(Debug, PartialEq, Eq)]
enum Runtimes<'a> {
    /// Sin `--runtimes` (o vacía): la de las rutas.
    Defecto,
    /// `--runtimes <carpeta>`.
    Carpeta(&'a str),
}

impl<'a> Runtimes<'a> {
    /// `os.path.abspath(runtimes) if runtimes else …`: la cadena vacía es la de las rutas.
    fn de(valor: &'a str) -> Self {
        if valor.is_empty() {
            Self::Defecto
        } else {
            Self::Carpeta(valor)
        }
    }
}

/// `instalar` con su `--runtimes`, si los argumentos son exactamente una forma que `argparse`
/// acepta sin ambigüedad; `None` para todo lo demás (lo responde el original).
fn forma_instalar(argumentos: &[String]) -> Option<Runtimes<'_>> {
    match argumentos {
        [orden] if orden == "instalar" => Some(Runtimes::Defecto),
        [orden, opcion, valor]
            if orden == "instalar" && opcion == "--runtimes" && !valor.starts_with('-') =>
        {
            Some(Runtimes::de(valor))
        }
        [orden, opcion] if orden == "instalar" => {
            opcion.strip_prefix("--runtimes=").map(Runtimes::de)
        }
        _ => None,
    }
}

fn ejecutar(argumentos: &[String]) -> Option<ExitCode> {
    let runtimes = forma_instalar(argumentos)?;
    let entorno = Entorno::del_proceso().ok()?;
    // Como el original: el lock se busca en su `LIB`, aunque el paquete se importe del `PYTHONPATH`.
    let lib = crate::paquete::biblioteca(&entorno);
    let lock = format!("{lib}/gestor_modelos/argos_requisitos.lock");
    let python_base = entorno
        .var_no_vacia("PYTHON")
        .unwrap_or(PYTHON_ENTORNOS)
        .to_owned();
    let rutas = crate::paquete::rutas("argos-entorno")?;
    let base = match runtimes {
        Runtimes::Carpeta(r) => abspath(r, entorno.cwd()),
        Runtimes::Defecto => rutas.runtimes_dedicados().to_owned(),
    };
    let destino = format!("{}/argos", base.trim_end_matches('/'));
    let mut stdout = std::io::stdout().lock();
    let _ = writeln!(stdout, "destino: {destino}\nlock:    {lock}");
    let _ = stdout.flush();
    match instalar(&rutas, &destino, &lock, &python_base) {
        Ok(()) => {
            let _ = writeln!(stdout, "Argos listo en {destino}");
            Some(ExitCode::SUCCESS)
        }
        Err(e) => {
            let _ = writeln!(std::io::stderr().lock(), "argos-entorno: {}", e.mensaje());
            Some(ExitCode::FAILURE)
        }
    }
}

/// `uv venv` (si aún no hay intérprete) y `uv pip install --require-hashes` del lock, con todas
/// las cachés en `<destino>/.cache`.
fn instalar(
    rutas: &RutasBrida,
    destino: &str,
    lock: &str,
    python_base: &str,
) -> Result<(), ErrorMotor> {
    let plataforma = Plataforma::actual();
    let ctx = Contexto {
        rutas,
        red: &RedReal,
        ejecutor: &EjecutorReal,
        raiz_cache: None,
        al_progreso: None,
        plataforma: &plataforma,
    };
    let ctx = ctx.en_fase(Some(format!("{destino}/.cache")));
    let python = format!("{destino}/bin/python3");
    let uv = ruta_uv(rutas)?;
    let uv = uv.as_str();
    let texto = |v: &[&str]| v.iter().map(|s| (*s).to_owned()).collect::<Vec<_>>();
    if !es_ejecutable(Path::new(&python)) {
        let venv = texto(&[
            uv,
            "venv",
            "--quiet",
            "--allow-existing",
            "--python",
            python_base,
            destino,
        ]);
        correr(&ctx, venv, None, Duration::from_mins(5))?;
    }
    let pip = texto(&[
        uv,
        "pip",
        "install",
        "--quiet",
        "--python",
        &python,
        "--require-hashes",
        "--only-binary",
        ":all:",
        "--no-deps",
        "-r",
        lock,
    ]);
    correr(&ctx, pip, None, Duration::from_mins(30))?;
    Ok(())
}

#[cfg(test)]
mod pruebas {
    use super::{Runtimes, forma_instalar};

    fn args(v: &[&str]) -> Vec<String> {
        v.iter().map(|s| (*s).to_owned()).collect()
    }

    #[test]
    fn solo_las_formas_claras_de_instalar_son_nativas() {
        assert_eq!(
            forma_instalar(&args(&["instalar"])),
            Some(Runtimes::Defecto)
        );
        assert_eq!(
            forma_instalar(&args(&["instalar", "--runtimes", "r"])),
            Some(Runtimes::Carpeta("r"))
        );
        assert_eq!(
            forma_instalar(&args(&["instalar", "--runtimes="])),
            Some(Runtimes::Defecto)
        );
        for declina in [
            &["--help"][..],
            &["instalar", "-h"],
            &["instalar", "--runtimes"],
            &["instalar", "--runtimes", "-x"],
            &["instalar", "--runt", "r"],
            &["instalar", "--runtimes", "a", "--runtimes", "b"],
            &["comprobar", "raiz"],
            &[],
        ] {
            assert_eq!(forma_instalar(&args(declina)), None, "{declina:?}");
        }
    }
}
