//! El encierro de uzu (CLI `mirai`) de `lanzador_uzu.py`: un entorno completo que no hereda nada
//! y lo deja todo dentro de su HOME propio, y una orden sin más red que loopback.
//!
//! uzu pide su carpeta a Foundation (`NSHomeDirectory`), que ignora `$HOME`: sin
//! `CFFIXED_USER_HOME` escribiría en el HOME real. Activa proveedores remotos si ve claves de API
//! en el entorno y envía datos del equipo al catálogo de Mirai en cada arranque; por eso el
//! entorno va cerrado (`env -i`) y la red saliente, cortada (`sandbox-exec`).

use super::deteccion::destino_instalable;
use super::error::ErrorMotor;
use crate::{RutasBrida, montajes, posix};

/// `PERFIL_RED`: solo loopback.
pub const PERFIL_RED: &str = "(version 1)(allow default)(deny network-outbound)\
(allow network-outbound (remote ip \"localhost:*\"))";

/// `SUBDIRS_SESION`: lo que uzu escribe, cada cosa en su subcarpeta del HOME propio.
pub const SUBDIRS_SESION: [(&str, &str); 4] = [
    ("TMPDIR", "tmp"),
    ("XDG_CACHE_HOME", "cache"),
    ("HF_HOME", "hf"),
    ("HF_HUB_CACHE", "hf/hub"),
];

/// `entorno_servidor(home)`: el entorno completo del proceso, en el orden del original (es el de
/// los argumentos de `env -i`). Crea el HOME y sus subcarpetas con modo 0700.
///
/// # Errors
///
/// [`ErrorMotor::Sistema`] si el almacenamiento de `home` (por defecto
/// [`RutasBrida::uzu_home`]) no está disponible: nunca se cae a `~`; o si no se pueden crear
/// las carpetas.
pub fn entorno_servidor(
    rutas: &RutasBrida,
    home: Option<&str>,
) -> Result<Vec<(String, String)>, ErrorMotor> {
    let base = home.map_or_else(|| rutas.uzu_home(), str::to_owned);
    if !destino_instalable(rutas, &base) {
        return Err(ErrorMotor::sistema(
            "el almacenamiento de los datos de uzu no está disponible: nunca se cae a `~`",
        ));
    }
    let entorno = rutas.entorno();
    let base = montajes::real_de_la_ruta(&base, entorno.home_para_expandir(), entorno.cwd())
        .1
        .unwrap_or(base);
    let mut env: Vec<(String, String)> = [
        ("PATH", "/usr/bin:/bin:/usr/sbin:/sbin"),
        ("LANG", "C.UTF-8"),
        ("HOME", base.as_str()),
        ("CFFIXED_USER_HOME", base.as_str()),
        ("HF_HUB_OFFLINE", "1"),
    ]
    .into_iter()
    .map(|(k, v)| (k.to_owned(), v.to_owned()))
    .collect();
    let crear = |ruta: &str| {
        posix::makedirs(ruta, 0o700)
            .map_err(|e| ErrorMotor::sistema(format!("no se pudo crear {ruta}: {e}")))
    };
    crear(&base)?;
    for (clave, sub) in SUBDIRS_SESION {
        let ruta = posix::unir(&base, &[sub]);
        crear(&ruta)?;
        env.push((clave.to_owned(), ruta));
    }
    Ok(env)
}

/// `encerrado(env, orden)`: `orden` con ese entorno y solo ese, y sin más red que loopback.
/// `env` y `sandbox-exec` hacen `exec`, así que el PID que se lanza es el de uzu.
pub fn encerrado(env: &[(String, String)], orden: &[String]) -> Vec<String> {
    ["/usr/bin/env", "-i"]
        .into_iter()
        .map(str::to_owned)
        .chain(env.iter().map(|(k, v)| format!("{k}={v}")))
        .chain(
            ["/usr/bin/sandbox-exec", "-p", PERFIL_RED]
                .into_iter()
                .map(str::to_owned),
        )
        .chain(orden.iter().cloned())
        .collect()
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn el_encierro_pone_el_entorno_antes_del_sandbox_y_la_orden_al_final() {
        let env = vec![("HOME".to_owned(), "/h".to_owned())];
        let argv = encerrado(&env, &["mirai".to_owned(), "--help".to_owned()]);
        assert_eq!(
            argv,
            [
                "/usr/bin/env",
                "-i",
                "HOME=/h",
                "/usr/bin/sandbox-exec",
                "-p",
                PERFIL_RED,
                "mirai",
                "--help"
            ],
            "mismo argv que lanzador_uzu.encerrado"
        );
    }
}
