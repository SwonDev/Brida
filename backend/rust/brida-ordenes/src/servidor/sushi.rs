//! La rama Sushi de `comando_backend` (`lanzador_sushi.comando`) y su parte de `entorno_backend`
//! (`lanzador_sushi.entorno_servidor`): `sushi serve` en loopback con el id del catálogo, sin avisos
//! de versión ni registro propio, y con el HOME (y por tanto `.sushi`) en la raíz de datos.
//!
//! Sushi nombra el modelo por su carpeta, así que se publica `<servir>/<id>/<id>` → pack y se
//! arranca con `--model` sobre ese enlace y `--model-dir` sobre su carpeta. El presupuesto de
//! streaming desde el SSD es la memoria disponible al arrancar menos un 20 %, con tope de 96 GiB,
//! salvo que la spec lo fije.
//!
//! Todo lo que haría fallar al original se comprueba antes de tocar nada; entonces deriva y el
//! original lo rechaza con su mensaje. Los efectos (la carpeta publicada, su enlace y las carpetas
//! de la sesión) son los del original y van al final.

use std::collections::BTreeMap;
use std::path::Path;
use std::process::Command;
use std::time::Duration;

use brida_nucleo::{NVME_NO_MONTADO, RutasBrida, json_py, memoria, montajes, util};
use regex::Regex;
use serde_json::Value;

use super::comando::{Spec, Variables, expandir, extra_args};
use crate::harness::proceso;

/// `HOST_LOCAL`.
const HOST_LOCAL: &str = "127.0.0.1";
/// `TOPE_SSD_GIB`.
const TOPE_SSD_GIB: i64 = 96;
/// `MINIMO_SSD_GIB`.
const MINIMO_SSD_GIB: i64 = 18;
/// `RESERVADOS`: lo que fija el lanzador y un argumento extra no puede pisar.
const RESERVADOS: [&str; 8] = [
    "--host",
    "--port",
    "--model",
    "--model-dir",
    "--no-update-check",
    "--log-file",
    "--api-key",
    "--api-key-env",
];
/// `SUBDIRS_SESION`: cada variable y su subcarpeta del HOME de Sushi.
const SUBDIRS_SESION: [(&str, &str); 6] = [
    ("TMPDIR", "tmp"),
    ("XDG_CACHE_HOME", "cache"),
    ("XDG_CONFIG_HOME", "config"),
    ("XDG_STATE_HOME", "estado"),
    ("HF_HOME", "hf"),
    ("HF_HUB_CACHE", "hf/hub"),
];

/// `comando_backend` de Sushi y las variables de `entorno_backend`; `None` deriva.
pub(super) fn orden(
    rutas: &RutasBrida,
    ident: &str,
    spec: &Spec,
    puerto: u16,
    home: &str,
) -> Option<(Vec<String>, Variables)> {
    let entorno = rutas.entorno();
    if puerto < 1024
        || montajes::inaccesible(
            &rutas.sushi_raiz(),
            entorno.home_para_expandir(),
            entorno.cwd(),
        )
    {
        return None;
    }
    let pack = carpeta_segura(rutas, spec.get("ruta"), home)?;
    if !ident_seguro(ident) {
        return None;
    }
    let carpeta = format!("{}/{ident}", rutas.sushi_servir());
    let enlace = format!("{carpeta}/{ident}");
    let rehacer = entorno.real(&enlace) != pack;
    let previo = std::fs::symlink_metadata(&enlace).ok();
    if rehacer && previo.as_ref().is_some_and(|m| !m.file_type().is_symlink()) {
        return None;
    }
    let mut args = vec![
        binario(rutas, spec, home)?,
        "serve".into(),
        "--model".into(),
        enlace.clone(),
        "--model-dir".into(),
        carpeta.clone(),
        "--host".into(),
        HOST_LOCAL.into(),
        "--port".into(),
        puerto.to_string(),
        "--no-update-check".into(),
        "--log-file".into(),
        "off".into(),
    ];
    if let Some(contexto) = spec.get("contexto").filter(|c| json_py::verdadero(Some(c))) {
        args.extend([
            "--ctx-size".into(),
            entero(contexto, 1, 1_048_576)?.to_string(),
        ]);
    }
    let presupuesto = match spec
        .get("ssd_budget_gb")
        .filter(|p| json_py::verdadero(Some(p)))
    {
        Some(fijado) => entero(fijado, MINIMO_SSD_GIB, 1024)?,
        None => presupuesto_ssd_gb()?,
    };
    args.extend(["--ssd-budget-gb".into(), presupuesto.to_string()]);
    if !json_py::verdadero(spec.get("vision")) {
        args.push("--no-vision".into());
    }
    args.extend(argumentos_extra(rutas, spec, home)?);
    if !nvme_exigible(rutas) {
        return None;
    }
    util::makedirs(&carpeta, 0o700).ok()?;
    if rehacer {
        if previo.is_some() {
            std::fs::remove_file(&enlace).ok()?;
        }
        std::os::unix::fs::symlink(&pack, &enlace).ok()?;
    }
    Some((args, entorno_servidor(rutas)?))
}

/// `entorno_servidor()`: el HOME de Sushi resuelto, sin secretos y con temporales y cachés
/// dentro; crea cada carpeta con modo 0700.
fn entorno_servidor(rutas: &RutasBrida) -> Option<Variables> {
    let base = rutas.entorno().real(&rutas.sushi_home());
    let mut env: Variables = [
        ("PATH", "/usr/bin:/bin:/usr/sbin:/sbin"),
        ("LANG", "C.UTF-8"),
        ("HOME", base.as_str()),
        ("HF_HUB_OFFLINE", "1"),
        ("TRANSFORMERS_OFFLINE", "1"),
    ]
    .into_iter()
    .map(|(k, v)| (k.to_owned(), v.to_owned()))
    .collect();
    util::makedirs(&base, 0o700).ok()?;
    for (clave, sub) in SUBDIRS_SESION {
        let ruta = format!("{base}/{sub}");
        util::makedirs(&ruta, 0o700).ok()?;
        env.push((clave.to_owned(), ruta));
    }
    Some(env)
}

/// `rutas.exigir_nvme()` sin lanzar: el volumen de datos montado, que responde y sin marcas de
/// «no montado» ni configuración rota.
fn nvme_exigible(rutas: &RutasBrida) -> bool {
    let entorno = rutas.entorno();
    let marcado = |ruta: &str| {
        entorno
            .absoluta(ruta)
            .split('/')
            .any(|p| p == NVME_NO_MONTADO)
    };
    rutas.estado_partido().is_none()
        && rutas.raices_error().is_none()
        && !marcado(rutas.nvme())
        && !marcado(rutas.raiz_estado())
        && !montajes::inaccesible(rutas.nvme(), entorno.home_para_expandir(), entorno.cwd())
        && Path::new(rutas.nvme()).is_dir()
        && rutas.volumen_disponible(rutas.nvme())
}

/// `_modelo_seguro` y `_adaptador_seguro`: una carpeta resuelta dentro del almacenamiento de datos
/// o del de pruebas. `str(valor or "")`: lo que no es texto deriva.
fn carpeta_segura(rutas: &RutasBrida, valor: Option<&Value>, home: &str) -> Option<String> {
    let Some(Value::String(ruta)) = valor.filter(|v| json_py::verdadero(Some(v))) else {
        return None;
    };
    let entorno = rutas.entorno();
    let real = entorno.real(&expandir(ruta, home)?);
    let dentro = [
        Some(rutas.nvme()),
        Some(rutas.nvme_pruebas()),
        rutas.prueba(),
    ]
    .into_iter()
    .flatten()
    .any(|raiz| cuelga_de(&real, &entorno.real(raiz)));
    (dentro && Path::new(&real).is_dir()).then_some(real)
}

/// `os.path.commonpath((ruta, raiz)) == raiz` de dos rutas absolutas ya resueltas.
fn cuelga_de(ruta: &str, raiz: &str) -> bool {
    let raiz = raiz.trim_end_matches('/');
    ruta == raiz || raiz.is_empty() || ruta.starts_with(&format!("{raiz}/"))
}

/// `IDENT`: `[A-Za-z0-9][A-Za-z0-9._-]{0,127}`.
fn ident_seguro(ident: &str) -> bool {
    let b = ident.as_bytes();
    b.first().is_some_and(u8::is_ascii_alphanumeric)
        && b.len() <= 128
        && b.iter()
            .all(|c| c.is_ascii_alphanumeric() || matches!(c, b'.' | b'_' | b'-'))
}

/// `_binario(spec)`: `binario_forzado`, el activo del registro o `binario`, resuelto y ejecutable.
fn binario(rutas: &RutasBrida, spec: &Spec, home: &str) -> Option<String> {
    let propio = |clave: &str| spec.get(clave).filter(|v| json_py::verdadero(Some(v)));
    let candidato = match propio("binario_forzado") {
        Some(Value::String(c)) => c.clone(),
        Some(_) => return None,
        None => {
            let registro = brida_nucleo::motores::registro(rutas).ok()?;
            match brida_nucleo::motores::binario_activo(rutas, &registro, "sushi").ok()? {
                Some(activo) if !activo.is_empty() => activo,
                _ => match propio("binario") {
                    Some(Value::String(c)) => c.clone(),
                    _ => return None,
                },
            }
        }
    };
    let ruta = rutas.entorno().real(&expandir(&candidato, home)?);
    util::es_ejecutable(Path::new(&ruta)).then_some(ruta)
}

/// `_entero(valor, nombre, minimo, maximo)` con los enteros que `int()` deja igual; el resto
/// (booleanos, flotantes, textos) deriva.
fn entero(valor: &Value, minimo: i64, maximo: i64) -> Option<i64> {
    match valor {
        Value::Number(n) => n.as_i64().filter(|n| (minimo..=maximo).contains(n)),
        _ => None,
    }
}

/// `_argumentos_extra(spec)`: ni los reservados ni un adaptador de bucle fuera de la raíz de
/// datos; `--loop` pasa resuelto (u `off`) y `--loop-depth`, como entero de 1 a 8.
fn argumentos_extra(rutas: &RutasBrida, spec: &Spec, home: &str) -> Option<Vec<String>> {
    let mut extra = extra_args(spec)?;
    let mut i = 0;
    while let Some(valor) = extra.get(i) {
        let clave = valor.split('=').next().unwrap_or_default();
        if RESERVADOS.contains(&clave) {
            return None;
        }
        if clave != "--loop" && clave != "--loop-depth" {
            i += 1;
            continue;
        }
        let es_loop = clave == "--loop";
        if valor.contains('=') {
            return None;
        }
        let argumento = extra.get(i + 1)?;
        let nuevo = if !es_loop {
            profundidad(argumento)?
        } else if argumento == "off" {
            "off".to_owned()
        } else {
            carpeta_segura(rutas, Some(&Value::String(argumento.clone())), home)?
        };
        *extra.get_mut(i + 1)? = nuevo;
        i += 2;
    }
    Some(extra)
}

/// `str(_entero(valor, "--loop-depth", 1, 8))` solo con dígitos ASCII: `int()` también acepta
/// espacios, signos y guiones bajos, y esos derivan.
fn profundidad(valor: &str) -> Option<String> {
    if valor.is_empty() || !valor.bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    let n: i64 = valor.parse().ok()?;
    (1..=8).contains(&n).then(|| n.to_string())
}

/// `presupuesto_ssd_gb()`: `min(96, int(disponible · 0,8))` con la memoria disponible de
/// `vm_stat`; `None` deriva si no se puede medir o queda por debajo del mínimo de Sushi.
fn presupuesto_ssd_gb() -> Option<i64> {
    let disponible = disponible_gib()?;
    let presupuesto = truncar(disponible * (1.0 - 0.20))?.min(TOPE_SSD_GIB);
    (presupuesto >= MINIMO_SSD_GIB).then_some(presupuesto)
}

/// `int(x)` de un flotante finito y no negativo.
fn truncar(x: f64) -> Option<i64> {
    if !x.is_finite() || !(0.0..9.0e15).contains(&x) {
        return None;
    }
    format!("{:.0}", x.trunc()).parse().ok()
}

/// `procesos.memoria_disponible()["disponible_gib"]`: libres, inactivas, especulativas y
/// purgables de `vm_stat` (por el PATH), en GiB con un decimal.
fn disponible_gib() -> Option<f64> {
    let salida = proceso::corre(Command::new("vm_stat"), Duration::from_secs(10)).ok()?;
    let raros = [
        '\u{fffd}', '\r', '\u{b}', '\u{c}', '\u{1c}', '\u{1d}', '\u{1e}', '\u{1f}', '\u{85}',
        '\u{2028}', '\u{2029}',
    ];
    if salida.stdout.contains(raros) {
        return None;
    }
    leer_vm_stat(&salida.stdout)
}

/// El cálculo de `memoria_disponible` sobre la salida de `vm_stat`, con las expresiones del
/// original. Unos dígitos que `int()` lee y aquí no (no ASCII) derivan.
fn leer_vm_stat(texto: &str) -> Option<f64> {
    let tamano = Regex::new(r"page size of (\d+) bytes").ok()?;
    let linea = Regex::new(r"^Pages (free|inactive|speculative|purgeable):\s+(\d+)\.").ok()?;
    let pagina: i64 = tamano.captures(texto)?.get(1)?.as_str().parse().ok()?;
    let mut paginas: BTreeMap<&str, i64> = BTreeMap::new();
    for l in texto.lines() {
        if let Some(c) = linea.captures(l) {
            paginas.insert(c.get(1)?.as_str(), c.get(2)?.as_str().parse().ok()?);
        }
    }
    if paginas.is_empty() {
        return None;
    }
    let total = paginas.values().try_fold(0_i64, |a, n| a.checked_add(*n))?;
    let bytes = memoria::exacto(total.checked_mul(pagina)?)?;
    Some(json_py::redondear(bytes / 1_073_741_824.0, 1))
}

#[cfg(test)]
mod pruebas {
    use super::{cuelga_de, leer_vm_stat, profundidad, truncar};

    #[test]
    fn la_memoria_disponible_como_vm_stat_del_original() {
        let salida = "Mach Virtual Memory Statistics: (page size of 16384 bytes)\n\
                      Pages free:                               65536.\n\
                      Pages active:                            999999.\n\
                      Pages inactive:                         1048576.\n\
                      Pages speculative:                         6554.\n\
                      Pages purgeable:                              1.\n";
        // (65536 + 1048576 + 6554 + 1) · 16384 B = 17,1 GiB.
        assert_eq!(leer_vm_stat(salida), Some(17.1));
        assert_eq!(leer_vm_stat("Pages wired down: 1.\n"), None);
        assert_eq!(
            leer_vm_stat("(page size of 16384 bytes)\nPages active: 5.\n"),
            None
        );
    }

    #[test]
    fn profundidad_y_truncado_como_int() {
        assert_eq!(profundidad("03").as_deref(), Some("3"));
        for malo in ["", "9", "0", " 3", "+3", "3_0", "x"] {
            assert_eq!(profundidad(malo), None, "{malo}");
        }
        assert_eq!(truncar(79.99), Some(79));
        assert!(cuelga_de("/a/b", "/a") && cuelga_de("/a", "/a") && cuelga_de("/x", "/"));
        assert!(!cuelga_de("/ab", "/a"));
    }
}
