//! Las órdenes externas de la instalación de motores (git, uv, codesign, gh, la ayuda del binario)
//! tras un [`Ejecutor`] inyectable: el real lanza el proceso con plazo; las pruebas usan otro que
//! simula sus efectos y deja constancia de cada orden, para comparar la secuencia con el original.

use std::collections::BTreeMap;

use std::path::PathBuf;
use std::process::{Command, Stdio};
use std::time::Duration;

use super::error::ErrorMotor;

/// Una orden externa: lo que en el original es un `subprocess.run(orden, cwd=, env=, timeout=)`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct OrdenExterna {
    /// El argv completo.
    pub argv: Vec<String>,
    /// Carpeta de trabajo; `None` hereda la del proceso.
    pub cwd: Option<PathBuf>,
    /// Entorno completo; `None` hereda el del proceso.
    pub entorno: Option<BTreeMap<String, String>>,
    /// Plazo (`timeout=`).
    pub plazo: Duration,
}

impl OrdenExterna {
    /// Una orden que hereda carpeta y entorno.
    pub fn new(argv: Vec<String>, plazo: Duration) -> Self {
        Self {
            argv,
            cwd: None,
            entorno: None,
            plazo,
        }
    }

    /// La misma orden en `cwd`.
    #[must_use]
    pub fn en(mut self, cwd: impl Into<PathBuf>) -> Self {
        self.cwd = Some(cwd.into());
        self
    }

    /// La misma orden con este entorno y solo este.
    #[must_use]
    pub fn con_entorno(mut self, entorno: BTreeMap<String, String>) -> Self {
        self.entorno = Some(entorno);
        self
    }
}

/// Lo que devuelve una orden terminada (`text=True`: salidas como texto).
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct SalidaExterna {
    /// Código de salida; `None` si murió por una señal.
    pub codigo: Option<i32>,
    /// Salida estándar.
    pub stdout: String,
    /// Salida de errores.
    pub stderr: String,
}

impl SalidaExterna {
    /// `r.returncode == 0`.
    pub fn bien(&self) -> bool {
        self.codigo == Some(0)
    }

    /// `(r.stderr or r.stdout).strip()` con sus últimos `n` caracteres.
    pub fn cola(&self, n: usize) -> String {
        let texto = if self.stderr.is_empty() {
            &self.stdout
        } else {
            &self.stderr
        };
        let texto = texto.trim();
        let total = texto.chars().count();
        texto.chars().skip(total.saturating_sub(n)).collect()
    }
}

/// Por qué no se pudo ejecutar una orden: el nombre de la excepción del original
/// (`FileNotFoundError`, `PermissionError`, `TimeoutExpired`, `OSError`) y su texto.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct FalloExterno {
    /// La clase de la excepción equivalente de Python.
    pub clase: &'static str,
    /// La causa legible.
    pub causa: String,
}

impl FalloExterno {
    /// El fallo como error que no es de dominio (en el original sube tal cual).
    pub fn como_error(&self) -> ErrorMotor {
        ErrorMotor::sistema(format!("{}: {}", self.clase, self.causa))
    }
}

/// `shutil.which(nombre)`: el primer ejecutable con ese nombre en el `PATH` del proceso.
pub(crate) fn en_path(nombre: &str) -> Option<PathBuf> {
    let path = std::env::var_os("PATH")?;
    std::env::split_paths(&path)
        .map(|d| d.join(nombre))
        .find(|r| crate::util::es_ejecutable(r))
}

/// Quien ejecuta las órdenes externas.
pub trait Ejecutor {
    /// Ejecuta `orden` y espera a que termine o se agote su plazo.
    ///
    /// # Errors
    ///
    /// [`FalloExterno`] si no se pudo lanzar o se agotó el plazo.
    fn ejecutar(&self, orden: &OrdenExterna) -> Result<SalidaExterna, FalloExterno>;
}

/// El ejecutor de verdad: lanza el proceso sin entrada y lo mata si se agota el plazo.
#[derive(Debug, Default, Clone, Copy)]
pub struct EjecutorReal;

fn clase_error_os(e: &crate::Error) -> &'static str {
    match e {
        crate::Error::Io { causa, .. } => match causa.kind() {
            std::io::ErrorKind::NotFound => "FileNotFoundError",
            std::io::ErrorKind::PermissionDenied => "PermissionError",
            std::io::ErrorKind::TimedOut => "TimeoutExpired",
            _ => "OSError",
        },
        _ => "OSError",
    }
}

impl Ejecutor for EjecutorReal {
    fn ejecutar(&self, orden: &OrdenExterna) -> Result<SalidaExterna, FalloExterno> {
        let (programa, resto) = orden.argv.split_first().ok_or_else(|| FalloExterno {
            clase: "OSError",
            causa: "orden vacía".to_owned(),
        })?;
        let mut proceso = Command::new(programa);
        proceso.args(resto).stdin(Stdio::null());
        if let Some(cwd) = &orden.cwd {
            proceso.current_dir(cwd);
        }
        if let Some(entorno) = &orden.entorno {
            proceso.env_clear().envs(entorno);
        }
        let salida =
            crate::procesos::con_espera(&mut proceso, orden.plazo).map_err(|e| FalloExterno {
                clase: clase_error_os(&e),
                causa: e.to_string(),
            })?;
        Ok(SalidaExterna {
            codigo: salida.codigo,
            stdout: String::from_utf8_lossy(&salida.stdout).into_owned(),
            stderr: String::from_utf8_lossy(&salida.stderr).into_owned(),
        })
    }
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn la_cola_prefiere_stderr_y_recorta_por_caracteres() {
        let s = SalidaExterna {
            codigo: Some(1),
            stdout: "fuera".to_owned(),
            stderr: "  añadido  ".to_owned(),
        };
        assert_eq!(s.cola(3), "ido", "últimos tres caracteres de stderr");
        let s = SalidaExterna {
            stderr: String::new(),
            ..s
        };
        assert_eq!(s.cola(300), "fuera", "sin stderr, stdout");
    }

    #[test]
    fn el_ejecutor_real_distingue_un_programa_que_no_existe() {
        let orden = OrdenExterna::new(
            vec!["/no/existe/brida-prueba".to_owned()],
            Duration::from_secs(5),
        );
        let fallo = EjecutorReal.ejecutar(&orden).expect_err("no existe");
        assert_eq!(fallo.clase, "FileNotFoundError", "como subprocess.run");
    }
}
