//! La rama megakernel de `comando_backend`: megakernel-zoo es experimental y de contexto corto, y lo
//! arranca `lanzador_megakernel.py`, que vigila los síntomas de watchdog/IOGPU. Aquí solo se arma su
//! orden. Una instalación bloqueada por síntomas, sin probar o fuera de su raíz deriva al original,
//! que la rechaza con su mensaje. No crea nada.

use std::path::Path;

use brida_nucleo::motores::catalogo::{python_control, raiz_backend};
use brida_nucleo::{RutasBrida, json_py};

use super::comando::{Spec, bajo_home, entero_o, expandir};
use super::splash::relativa;

/// El contexto más largo que megakernel-zoo admite.
const CONTEXTO_MAXIMO: i64 = 32_768;

/// `comando_backend` de megakernel; `None` deriva.
pub(super) fn orden(
    rutas: &RutasBrida,
    ident: &str,
    spec: &Spec,
    puerto: u16,
    home: &str,
) -> Option<Vec<String>> {
    let entorno = rutas.entorno();
    let raiz = entorno.real(&bajo_home(home, "AI/runtimes/megakernel-zoo")?);
    // `<versión>/.venv/bin/python`: la carpeta de la versión está tres niveles arriba. Sin binario,
    // Python resolvería la carpeta actual; ese caso deriva.
    let binario = spec
        .get("binario")
        .filter(|v| json_py::verdadero(Some(v)))?
        .as_str()?;
    let binario = expandir(binario, home)?;
    let tres_arriba = (0..3).try_fold(binario.as_str(), |ruta, _| {
        Some(directorio(ruta)).filter(|d| !d.is_empty())
    })?;
    let carpeta = entorno.real(tres_arriba);
    if Path::new(&format!("{raiz}/.sintomas.json")).exists()
        || relativa(&carpeta, &raiz).starts_with("..")
        || !Path::new(&format!("{carpeta}/ORIGEN.txt")).is_file()
    {
        return None;
    }
    let contexto: i64 = entero_o(spec, "contexto", CONTEXTO_MAXIMO)?.parse().ok()?;
    Some(vec![
        python_control(rutas),
        "-I".into(),
        "-B".into(),
        format!(
            "{}/gestor_modelos/lanzador_megakernel.py",
            raiz_backend(rutas)
        ),
        "--python".into(),
        format!("{carpeta}/.venv/bin/python"),
        "--raiz".into(),
        carpeta,
        "--puerto".into(),
        puerto.to_string(),
        "--modelo-dir".into(),
        expandir(spec.get("ruta")?.as_str()?, home)?,
        "--id".into(),
        ident.into(),
        "--contexto".into(),
        contexto.min(CONTEXTO_MAXIMO).to_string(),
    ])
}

/// `os.path.dirname(ruta)`: lo anterior a la última barra, sin las barras finales salvo que solo
/// queden barras.
fn directorio(ruta: &str) -> &str {
    let Some(i) = ruta.rfind('/') else {
        return "";
    };
    let cabeza = &ruta[..=i];
    let recortada = cabeza.trim_end_matches('/');
    if recortada.is_empty() {
        cabeza
    } else {
        recortada
    }
}

#[cfg(test)]
mod pruebas {
    use super::directorio;

    #[test]
    fn directorio_como_dirname() {
        assert_eq!(directorio("/r/v1/.venv/bin/python"), "/r/v1/.venv/bin");
        assert_eq!(directorio("/python"), "/");
        assert_eq!(directorio("//python"), "//");
        assert_eq!(directorio("python"), "");
        assert_eq!(directorio("a//b"), "a");
    }
}
