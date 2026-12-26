//! La carpeta de la persona y el código de salida de lo que se lanza, como los da el shell.

use std::ffi::OsString;
use std::os::unix::process::ExitStatusExt as _;
use std::path::PathBuf;
use std::process::{ExitCode, ExitStatus};

/// Resuelve una carpeta `HOME` válida: rechaza ausencia, cadena vacía o ruta inexistente.
pub(crate) fn raiz_home_de(valor: Option<OsString>) -> Option<PathBuf> {
    let valor = valor.filter(|v| !v.is_empty())?;
    let ruta = PathBuf::from(valor);
    ruta.is_dir().then_some(ruta)
}

/// El HOME del proceso (`$HOME`), solo si está definido, no está vacío y existe como carpeta.
pub(crate) fn home() -> Option<PathBuf> {
    raiz_home_de(std::env::var_os("HOME"))
}

/// `$HOME` tal cual, como lo expande `sh`: sin definir es la cadena vacía (rutas relativas a `/`).
pub(crate) fn home_crudo() -> PathBuf {
    std::env::var_os("HOME").map_or_else(PathBuf::new, PathBuf::from)
}

/// El código de salida de un hijo, con la convención de los shells para las señales.
pub(crate) fn codigo_de(estado: ExitStatus) -> ExitCode {
    let codigo = estado
        .code()
        .or_else(|| estado.signal().map(|s| 128 + s))
        .unwrap_or(1);
    ExitCode::from(u8::try_from(codigo & 0xff).unwrap_or(1))
}

#[cfg(test)]
mod pruebas {
    use super::codigo_de;
    use std::process::{Command, ExitCode};

    #[test]
    fn el_codigo_de_un_hijo_muerto_por_senal_es_128_mas_la_senal() {
        let estado = Command::new("/bin/sh")
            .args(["-c", "kill -TERM $$"])
            .status()
            .unwrap();
        assert_eq!(codigo_de(estado), ExitCode::from(143), "SIGTERM");
        let estado = Command::new("/bin/sh")
            .args(["-c", "exit 7"])
            .status()
            .unwrap();
        assert_eq!(codigo_de(estado), ExitCode::from(7), "código normal");
    }
}
