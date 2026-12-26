//! `magnitude-aislado`: lanza Magnitude aislado dentro de `<RUNTIMES_DEDICADOS>/magnitude`, con
//! `HOME`, `XDG_*` y `TMPDIR` propios, `HF_HUB_CACHE` en el almacenamiento de datos (nunca bajo el
//! disco interno), `autoDownloadUpdates: false` y bloqueando subórdenes prohibidas (`_install-cli`,
//! `connections`, `hf`, `update`).

use std::io::Write as _;
use std::os::unix::fs::PermissionsExt as _;
use std::os::unix::process::CommandExt as _;
use std::path::Path;
use std::process::{Command, ExitCode};

use serde_json::{Map, Value};

use brida_nucleo::{Entorno, Error, RutasBrida, montajes, motores, util};

use crate::FilaDerivable;

/// Filas de la tabla derivable de este grupo: si el troncal requiere verificación TOFU de red aún
/// en Python (`Error::NoPortado`), declina al original antes de cualquier efecto.
pub(crate) const FILAS: &[FilaDerivable] = &[("magnitude-aislado", None, ejecutar)];

/// Subórdenes bloqueadas en el Magnitude aislado: la versión la gestiona `magnitude-actualizar`.
const PROHIBIDAS: [&str; 4] = ["_install-cli", "connections", "hf", "update"];

/// `os.path.join(base, *partes)` con semántica POSIX.
fn unir(base: &str, partes: &[&str]) -> String {
    let mut ruta = base.to_owned();
    for parte in partes {
        if parte.starts_with('/') {
            (*parte).clone_into(&mut ruta);
        } else if ruta.is_empty() || ruta.ends_with('/') {
            ruta.push_str(parte);
        } else {
            ruta.push('/');
            ruta.push_str(parte);
        }
    }
    ruta
}

/// Variables de entorno aisladas para el proceso `magnitude` (`magnitude_runtime.entorno_aislado`).
fn entorno_aislado(base: &str, hf: &str) -> [(&'static str, String); 10] {
    let casa = unir(base, &["home"]);
    [
        ("HOME", casa.clone()),
        ("TMPDIR", unir(base, &["tmp", ""])),
        ("XDG_CONFIG_HOME", format!("{casa}/.config")),
        ("XDG_CACHE_HOME", format!("{casa}/.cache")),
        ("XDG_DATA_HOME", format!("{casa}/.local/share")),
        ("XDG_STATE_HOME", format!("{casa}/.local/state")),
        ("HF_HUB_CACHE", hf.to_owned()),
        ("HF_HUB_DISABLE_TELEMETRY", "1".to_owned()),
        ("DO_NOT_TRACK", "1".to_owned()),
        ("PATH", "/usr/bin:/bin:/usr/sbin:/sbin".to_owned()),
    ]
}

/// Crea `tmp/` y asegura `autoDownloadUpdates: false` en `<base>/home/.magnitude/config.json` sin
/// pisar nunca un `config.json` ilegible o que no sea un objeto JSON.
fn preparar_casa(base: &str) -> Result<(), String> {
    let tmp = unir(base, &["tmp", ""]);
    std::fs::create_dir_all(&tmp).map_err(|e| e.to_string())?;
    let config = unir(base, &["home", ".magnitude", "config.json"]);
    let ruta_config = Path::new(&config);
    let mut datos: Map<String, Value> = if ruta_config.exists() {
        let texto = std::fs::read_to_string(ruta_config).map_err(|e| e.to_string())?;
        let valor: Value = serde_json::from_str(&texto).map_err(|e| e.to_string())?;
        match valor {
            Value::Object(mapa) => mapa,
            _ => return Err(format!("{config} no es un objeto JSON")),
        }
    } else {
        Map::new()
    };
    if datos.get("autoDownloadUpdates") != Some(&Value::Bool(false)) {
        datos.insert("autoDownloadUpdates".to_owned(), Value::Bool(false));
        util::guardar_json(ruta_config, &Value::Object(datos), None).map_err(|e| e.to_string())?;
    }
    Ok(())
}

/// La caché de HF es la de Brida, esté en el disco que esté: no sirve si falta o si es la que otras
/// aplicaciones tienen en la carpeta personal, fuera de la biblioteca.
fn cache_hf_invalida(home: &str, biblioteca: &str, hf: &str) -> bool {
    hf.is_empty() || (montajes::contiene(home, hf) && !montajes::contiene(biblioteca, hf))
}

fn es_ejecutable(ruta: &Path) -> bool {
    std::fs::metadata(ruta).is_ok_and(|m| m.is_file() && m.permissions().mode() & 0o111 != 0)
}

fn salir(codigo: u8, mensaje: &str) -> ExitCode {
    let _ = writeln!(std::io::stderr(), "{mensaje}");
    ExitCode::from(codigo)
}

fn resolver_rutas() -> Result<Option<RutasBrida>, ExitCode> {
    let Ok(entorno) = Entorno::del_proceso() else {
        return Err(salir(
            75,
            "no puedo cargar las rutas de Brida (RuntimeError): Magnitude no arranca",
        ));
    };
    let lib = crate::paquete::biblioteca(&entorno);
    match RutasBrida::resolver(&entorno.con_backend(lib)) {
        Ok(rutas) => Ok(Some(rutas)),
        Err(Error::NoPortado { .. }) => Ok(None),
        Err(_) => Err(salir(
            75,
            "no puedo cargar las rutas de Brida (RuntimeError): Magnitude no arranca",
        )),
    }
}

/// Punto de entrada de `magnitude-aislado`.
pub(crate) fn ejecutar(args: &[String]) -> Option<ExitCode> {
    if let Some(primera) = args.first()
        && PROHIBIDAS.contains(&primera.as_str())
    {
        return Some(salir(
            64,
            &format!("orden no permitida en el Magnitude aislado: {primera}"),
        ));
    }
    let rutas = match resolver_rutas() {
        Ok(Some(rutas)) => rutas,
        Ok(None) => return None,
        Err(codigo) => return Some(codigo),
    };
    let base = rutas.entorno().var_no_vacia("MAGNITUDE_RAIZ").map_or_else(
        || unir(rutas.runtimes_dedicados(), &["magnitude"]),
        str::to_owned,
    );
    if !motores::destino_instalable(&rutas, &base) {
        return Some(salir(
            75,
            &format!(
                "el destino del runtime de Brida ({base}) no está disponible: Magnitude no arranca"
            ),
        ));
    }
    if rutas.nvme().is_empty() || !Path::new(rutas.nvme()).is_dir() {
        return Some(salir(
            75,
            "el almacenamiento de datos de Brida no está disponible: Magnitude no arranca",
        ));
    }
    let hf = rutas.hf_hub();
    if cache_hf_invalida(rutas.home(), rutas.nvme(), hf) {
        return Some(salir(
            75,
            &format!(
                "la caché de Hugging Face de Brida ({hf}) no es válida o está en la carpeta personal, fuera de la biblioteca: Magnitude no arranca"
            ),
        ));
    }
    if !Path::new(hf).is_dir() {
        return Some(salir(
            75,
            &format!(
                "la caché de Hugging Face de Brida ({hf}) no está disponible: Magnitude no arranca"
            ),
        ));
    }
    let binario = unir(&base, &["cli", "actual", "magnitude"]);
    if !es_ejecutable(Path::new(&binario)) {
        return Some(salir(
            127,
            &format!(
                "Magnitude no está instalado en {base}: ejecuta magnitude-actualizar --instalar"
            ),
        ));
    }
    if let Err(error) = preparar_casa(&base) {
        return Some(salir(
            75,
            &format!(
                "no puedo preparar la casa aislada de Magnitude ({error}): Magnitude no arranca"
            ),
        ));
    }
    let error = Command::new(&binario)
        .args(args)
        .envs(entorno_aislado(&base, hf))
        .exec();
    Some(salir(
        75,
        &format!("no puedo arrancar Magnitude ({error}): Magnitude no arranca"),
    ))
}

#[cfg(test)]
mod pruebas {
    use super::*;
    use std::path::PathBuf;
    use std::time::{SystemTime, UNIX_EPOCH};

    fn carpeta_temp(nombre: &str) -> PathBuf {
        let nanos = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let ruta = std::env::temp_dir().join(format!(
            "brida-magnitude-test-{nombre}-{}-{nanos}",
            std::process::id()
        ));
        std::fs::create_dir_all(&ruta).unwrap();
        ruta
    }

    #[test]
    fn entorno_aislado_fija_todas_las_variables_y_barra_en_tmpdir() {
        let vars = entorno_aislado("/tmp/rt/magnitude", "/tmp/datos/hub");
        let mapa: std::collections::BTreeMap<&str, String> = vars.into_iter().collect();
        assert_eq!(mapa["HOME"], "/tmp/rt/magnitude/home", "HOME aislado");
        assert_eq!(
            mapa["TMPDIR"], "/tmp/rt/magnitude/tmp/",
            "TMPDIR termina en /"
        );
        assert_eq!(
            mapa["XDG_CONFIG_HOME"], "/tmp/rt/magnitude/home/.config",
            "XDG_CONFIG_HOME"
        );
        assert_eq!(
            mapa["XDG_CACHE_HOME"], "/tmp/rt/magnitude/home/.cache",
            "XDG_CACHE_HOME"
        );
        assert_eq!(
            mapa["XDG_DATA_HOME"], "/tmp/rt/magnitude/home/.local/share",
            "XDG_DATA_HOME"
        );
        assert_eq!(
            mapa["XDG_STATE_HOME"], "/tmp/rt/magnitude/home/.local/state",
            "XDG_STATE_HOME"
        );
        assert_eq!(mapa["HF_HUB_CACHE"], "/tmp/datos/hub", "HF_HUB_CACHE");
        assert_eq!(mapa["HF_HUB_DISABLE_TELEMETRY"], "1", "sin telemetría");
        assert_eq!(mapa["DO_NOT_TRACK"], "1", "DO_NOT_TRACK");
        assert_eq!(mapa["PATH"], "/usr/bin:/bin:/usr/sbin:/sbin", "PATH mínimo");
    }

    #[test]
    fn preparar_casa_escribe_autodownload_false_y_no_pisa_config_ilegible() {
        let base = carpeta_temp("casa");
        let base_str = base.to_str().unwrap();
        let config = base.join("home/.magnitude/config.json");
        std::fs::create_dir_all(config.parent().unwrap()).unwrap();
        std::fs::write(&config, r#"{"network": {"enabled": false}}"#).unwrap();

        preparar_casa(base_str).unwrap();
        let valor: Value =
            serde_json::from_str(&std::fs::read_to_string(&config).unwrap()).unwrap();
        assert_eq!(
            valor,
            serde_json::json!({"network": {"enabled": false}, "autoDownloadUpdates": false}),
            "conserva claves previas y desactiva autoDownloadUpdates"
        );
        assert!(base.join("tmp").is_dir(), "crea tmp/");

        std::fs::write(&config, "{roto").unwrap();
        assert!(preparar_casa(base_str).is_err(), "JSON roto falla");
        assert_eq!(
            std::fs::read_to_string(&config).unwrap(),
            "{roto",
            "no pisa config roto"
        );

        std::fs::write(&config, "[1, 2]").unwrap();
        assert!(preparar_casa(base_str).is_err(), "lista JSON falla");
        assert_eq!(
            std::fs::read_to_string(&config).unwrap(),
            "[1, 2]",
            "no pisa lista JSON"
        );

        std::fs::remove_dir_all(base).unwrap();
    }

    #[test]
    fn la_cache_de_hf_de_la_casa_solo_vale_dentro_de_la_biblioteca() {
        let invalida = |hf| cache_hf_invalida("/Users/ana", "/Users/ana/Brida/AI", hf);
        assert!(invalida("/Users/ana/.cache/huggingface/hub"));
        assert!(invalida("/Users/ana"));
        assert!(invalida(""));
        assert!(!invalida("/Users/ana/Brida/AI/huggingface/hub"));
        assert!(!invalida("/Volumes/Datos/hub"));
        assert!(!invalida("/Users/anabel/hub"));
    }

    #[test]
    fn ordenes_prohibidas_salen_con_64_sin_tocar_disco() {
        for orden in ["_install-cli", "connections", "hf", "update"] {
            let codigo = ejecutar(&[orden.to_owned()]);
            assert_eq!(
                codigo,
                Some(ExitCode::from(64)),
                "{orden} debe rechazarse con 64"
            );
        }
    }
}
