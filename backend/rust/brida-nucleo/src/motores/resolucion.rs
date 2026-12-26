//! Resolución de herramientas externas del manifiesto de dependencias (`base_dependencias.json`):
//! copias candidatas en el `PATH` y el hogar, humo de versión, consulta de la última estable y de
//! avisos OSV, y juicio de seguridad de una versión (`gestor_modelos/base.py`). La usan
//! `modelos-control base` y la instalación de motores (`ruta_uv`, `ruta_uvx`).

use std::collections::{BTreeMap, HashSet};
use std::path::{Path, PathBuf};
use std::sync::OnceLock;
use std::time::Duration;

use regex::Regex;
use serde_json::{Map, Value, json};

use super::catalogo::herramienta_app;
use super::deteccion::no_responde;
use super::error::ErrorMotor;
use super::externo::{Ejecutor, EjecutorReal, OrdenExterna};
use super::instalar::{DE_XCODE, herramientas_desarrollo};
use crate::{RutasBrida, posix};

const MAX_RESPUESTA: u64 = 2 << 20;
const DOMINIOS_OFICIALES: &[&str] = &[
    "api.github.com",
    "api.osv.dev",
    "ffmpeg.org",
    "git-scm.com",
    "pypi.org",
    "registry.npmjs.org",
    "www.python.org",
];

/// Salud de seguridad de una versión: estado, última estable publicada y avisos OSV.
#[derive(Debug)]
pub struct EstadoVersion {
    /// `al_dia`, `desactualizada`, `vulnerable`, `vulnerable_sin_corrección` o `versión sin comprobar`.
    pub estado: String,
    /// Última versión estable publicada, si la fuente la dio.
    pub ultima: Value,
    /// Avisos de seguridad de OSV para la versión consultada.
    pub avisos: Value,
    /// Versión juzgada, si la pieza la declara o la obtuvo el humo.
    pub version: Option<String>,
}
/// Copia externa encontrada de un ejecutable: ruta, versión del humo, salud y tamaño.
#[derive(Debug)]
pub struct Candidata {
    /// Ruta absoluta o del `PATH` de la copia.
    pub ruta: String,
    /// Versión que confirmó el humo.
    pub version: String,
    /// Salud de seguridad de esa versión.
    pub estado: EstadoVersion,
    /// Tamaño del ejecutable en bytes, si se pudo leer.
    pub bytes: Option<u64>,
}

impl EstadoVersion {
    /// Estado de una versión de la que no se conoce última estable ni avisos.
    pub fn desconocida(version: Option<&str>) -> Self {
        Self {
            estado: "versión sin comprobar".into(),
            ultima: Value::Null,
            avisos: json!([]),
            version: version.map(str::to_owned),
        }
    }
}

/// `_resolver(pieza)`: la primera copia externa sana de `p` en las rutas candidatas, con el humo
/// del manifiesto y su versión mínima; conserva la preferida cuando solo hay vulnerables.
pub fn resolver(p: &Map<String, Value>, r: &RutasBrida) -> Option<Candidata> {
    let id = p.get("id")?.as_str()?;
    let mut ffmpeg_sin_correccion = None;
    let mut ffmpeg_sin_comprobar = None;
    let mut ultimo_vulnerable = None;
    let mut incluida_vulnerable = None;
    for ruta in candidatas(id, r) {
        if no_responde(r, &ruta) || !ejecutable(Path::new(&ruta)) {
            continue;
        }
        let args = p
            .get("humo")
            .and_then(Value::as_object)
            .and_then(|h| h.get("argumentos"))
            .and_then(Value::as_array)
            .map_or_else(
                || vec!["--version"],
                |argumentos| argumentos.iter().filter_map(Value::as_str).collect(),
            );
        let Some(v) = humo(&ruta, &args, r) else {
            continue;
        };
        let min = if p.get("actualizacion").is_some_and(|x| !x.is_null()) {
            None
        } else {
            p.get("version_minima").and_then(Value::as_str)
        };
        if !suficiente(&v, min) {
            continue;
        }
        let estado = estado_version(p, &v);
        let c = Candidata {
            bytes: std::fs::metadata(&ruta).ok().map(|m| m.len()),
            ruta,
            version: v,
            estado,
        };
        match c.estado.estado.as_str() {
            "vulnerable_sin_corrección" => {
                if matches!(id, "ffmpeg" | "ffprobe")
                    && c.estado
                        .ultima
                        .as_str()
                        .is_some_and(|ultima| key(&c.version) == key(ultima))
                {
                    ffmpeg_sin_correccion = Some(c);
                }
            }
            "vulnerable" if c.ruta == herramienta_app(r, id) => incluida_vulnerable = Some(c),
            "vulnerable" => ultimo_vulnerable = Some(c),
            "versión sin comprobar" if matches!(id, "ffmpeg" | "ffprobe") => {
                if ffmpeg_sin_comprobar
                    .as_ref()
                    .is_none_or(|old: &Candidata| key(&c.version) > key(&old.version))
                {
                    ffmpeg_sin_comprobar = Some(c);
                }
            }
            _ => return Some(c),
        }
    }
    ffmpeg_sin_correccion
        .or(ffmpeg_sin_comprobar)
        .or(incluida_vulnerable)
        .or(ultimo_vulnerable)
}

fn candidatas(id: &str, r: &RutasBrida) -> Vec<String> {
    // Lo que viaja en la app va delante: es la versión fijada y no depende de lo que haya en el Mac.
    let mut v = vec![herramienta_app(r, id)];
    // Preguntarle la versión al `git` de un Mac sin Xcode abre el aviso de Apple que ofrece instalarlo.
    let solo_avisa = DE_XCODE.contains(&id) && !herramientas_desarrollo();
    if let Some(p) = buscar(id, r.entorno().var("PATH")).filter(|_| !solo_avisa) {
        v.push(p);
    }
    for d in [
        PathBuf::from(r.home()).join(".local/bin"),
        PathBuf::from(r.home()).join(".bun/bin"),
        PathBuf::from(r.home()).join("Library/Application Support/Tern/omp/bin"),
        PathBuf::from("/opt/homebrew/bin"),
        PathBuf::from("/usr/local/bin"),
    ] {
        v.push(d.join(id).to_string_lossy().into_owned());
    }
    v.push(posix::unir(r.runtimes(), &[id, "actual", id]));
    let mut seen = HashSet::new();
    v.retain(|p| seen.insert(p.clone()));
    v
}
/// `shutil.which(id, path)`: el primer ejecutable `id` en `path`.
pub fn buscar(id: &str, path: Option<&str>) -> Option<String> {
    std::env::split_paths(path?)
        .map(|d| d.join(id))
        .find(|p| ejecutable(p))
        .map(|p| p.to_string_lossy().into_owned())
}
/// `os.access(p, os.X_OK)`: existe como archivo y tiene algún bit de ejecución.
pub fn ejecutable(p: &Path) -> bool {
    if !p.is_file() {
        return false;
    }
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt as _;
        std::fs::metadata(p).is_ok_and(|m| m.permissions().mode() & 0o111 != 0)
    }
    #[cfg(not(unix))]
    {
        true
    }
}
/// Ejecuta el humo del manifiesto (`--version` u otros argumentos) con el entorno de `orden` y
/// devuelve la primera versión estable de su salida, o `None` si falla.
pub fn humo(path: &str, args: &[&str], r: &RutasBrida) -> Option<String> {
    let o = EjecutorReal.ejecutar(&orden(path, args, r)).ok()?;
    if o.bien() {
        version_estable(&format!("{} {}", o.stdout, o.stderr))
    } else {
        None
    }
}
/// La orden del humo: el ejecutable con sus argumentos, `PATH` a su carpeta y `/usr/bin:/bin`,
/// `HOME` el de las rutas y un plazo de 3 s.
pub fn orden(path: &str, args: &[&str], r: &RutasBrida) -> OrdenExterna {
    let mut env = BTreeMap::new();
    env.insert(
        "PATH".into(),
        format!(
            "{}:/usr/bin:/bin",
            Path::new(path).parent().unwrap_or(Path::new("")).display()
        ),
    );
    env.insert("HOME".into(), r.home().to_owned());
    let mut argumentos_ordenados = vec![path.to_owned()];
    argumentos_ordenados.extend(args.iter().map(|argumento| (*argumento).to_owned()));
    OrdenExterna::new(argumentos_ordenados, Duration::from_secs(3)).con_entorno(env)
}

/// `_estado_version(pieza, version)`: consulta la última estable oficial y OSV, y juzga la versión.
pub fn estado_version(p: &Map<String, Value>, v: &str) -> EstadoVersion {
    let Some((ultima, avisos)) = consulta_version(p, v) else {
        return EstadoVersion {
            estado: "versión sin comprobar".into(),
            ultima: Value::Null,
            avisos: json!([]),
            version: Some(v.into()),
        };
    };
    let estado = juzgar(p, v, &ultima, &avisos);
    EstadoVersion {
        estado: estado.into(),
        ultima: json!(ultima),
        avisos: json!(avisos),
        version: Some(v.into()),
    }
}

/// Regla de juicio de `estado_version`, aislada para probarla sin red.
fn juzgar(p: &Map<String, Value>, v: &str, ultima: &str, avisos: &[Value]) -> &'static str {
    if !avisos.is_empty() {
        let fixed = avisos.iter().all(|a| {
            a.get("versiones_corregidas")
                .and_then(Value::as_array)
                .is_some_and(|xs| {
                    xs.iter()
                        .filter_map(Value::as_str)
                        .any(|x| key(x) <= key(ultima))
                })
        });
        if fixed
            || !matches!(
                p.get("id").and_then(Value::as_str),
                Some("ffmpeg" | "ffprobe")
            )
        {
            "vulnerable"
        } else {
            "vulnerable_sin_corrección"
        }
    } else if p
        .get("actualizacion")
        .and_then(Value::as_object)
        .and_then(|x| x.get("ecosistema"))
        .and_then(Value::as_str)
        == Some("GIT")
    {
        "versión sin comprobar"
    } else if key(v) == key(ultima) {
        "al_dia"
    } else {
        "desactualizada"
    }
}
fn consulta_version(p: &Map<String, Value>, v: &str) -> Option<(String, Vec<Value>)> {
    let f = p.get("actualizacion")?.as_object()?;
    let tipo = f.get("tipo")?.as_str()?;
    let url = f.get("version_url")?.as_str()?;
    let pkg = f.get("paquete")?.as_str()?;
    let eco = f.get("ecosistema")?.as_str()?;
    let prefix = f
        .get("version_tag_prefix")
        .and_then(Value::as_str)
        .unwrap_or_default();
    let data = request(url, None)?;
    let latest = ultima(tipo, v, &data)?;
    let body = json!({"package":{"name":pkg,"ecosystem":eco},"version":format!("{prefix}{v}")});
    let osv = request(
        "https://api.osv.dev/v1/query",
        Some(body.to_string().as_bytes()),
    )?;
    let vulns = osv.get("vulns")?.as_array()?;
    let advisories = vulns
        .iter()
        .map(|advisory| {
            json!({
                "id": advisory.get("id").cloned().unwrap_or(Value::Null),
                "resumen": advisory.get("summary").and_then(Value::as_str).unwrap_or_default(),
                "versiones_corregidas": versiones_corregidas(advisory, prefix),
            })
        })
        .collect();
    Some((latest, advisories))
}

fn versiones_corregidas(aviso: &Value, prefijo: &str) -> Vec<String> {
    let mut versiones = Vec::new();
    for afectado in aviso
        .get("affected")
        .and_then(Value::as_array)
        .into_iter()
        .flatten()
    {
        for rango in afectado
            .get("ranges")
            .and_then(Value::as_array)
            .into_iter()
            .flatten()
        {
            for evento in rango
                .get("events")
                .and_then(Value::as_array)
                .into_iter()
                .flatten()
            {
                if let Some(etiqueta) = evento.get("fixed").and_then(Value::as_str)
                    && let Some(version) =
                        version_estable(etiqueta.strip_prefix(prefijo).unwrap_or(etiqueta))
                {
                    versiones.push(version);
                }
            }
        }
    }
    versiones.sort_by_key(|version| key(version));
    versiones.dedup();
    versiones
}
fn request(url: &str, body: Option<&[u8]>) -> Option<Value> {
    let h = host(url)?;
    if !DOMINIOS_OFICIALES.contains(&h.as_str()) || !url.starts_with("https://") {
        return None;
    }
    let agent: ureq::Agent = ureq::Agent::config_builder()
        .timeout_global(Some(Duration::from_secs(2)))
        .max_redirects(0)
        .proxy(None)
        .build()
        .into();
    let response = if let Some(b) = body {
        agent
            .post(url)
            .header("User-Agent", "Dependency-Health-Checker/1.0")
            .header("Accept", "application/json")
            .header("Content-Type", "application/json")
            .send(b)
    } else {
        agent
            .get(url)
            .header("User-Agent", "Dependency-Health-Checker/1.0")
            .header(
                "Accept",
                if matches!(h.as_str(), "ffmpeg.org" | "git-scm.com" | "www.python.org") {
                    "text/html,application/json"
                } else {
                    "application/json"
                },
            )
            .call()
    }
    .ok()?;
    if !(200..300).contains(&response.status().as_u16()) {
        return None;
    }
    let html = matches!(h.as_str(), "ffmpeg.org" | "git-scm.com" | "www.python.org");
    let bytes = response
        .into_body()
        .with_config()
        .limit(MAX_RESPUESTA + 1)
        .read_to_vec()
        .ok()?;
    let limite_bytes = usize::try_from(MAX_RESPUESTA).ok()?;
    if bytes.len() > limite_bytes {
        return None;
    }
    if html {
        Some(Value::String(String::from_utf8_lossy(&bytes).into_owned()))
    } else {
        serde_json::from_slice(&bytes).ok()
    }
}
fn host(url: &str) -> Option<String> {
    let s = url
        .strip_prefix("https://")
        .or_else(|| url.strip_prefix("http://"))?;
    let end = s.find(['/', '?', '#']).unwrap_or(s.len());
    let a = &s[..end];
    if a.is_empty() || a.contains('@') || a.contains(':') {
        None
    } else {
        Some(a.to_ascii_lowercase())
    }
}
fn ultima(tipo: &str, current: &str, data: &Value) -> Option<String> {
    let html = data.as_str().unwrap_or_default();
    let raw = match tipo {
        "pypi" => {
            let releases = data.get("releases")?.as_object()?;
            let vs: Vec<String> = releases
                .iter()
                .filter(|(_, files)| {
                    files.as_array().is_some_and(|fs| {
                        !fs.is_empty()
                            && fs.iter().any(|f| {
                                f.as_object().is_some_and(|f| {
                                    f.get("yanked")
                                        .is_none_or(|y| y == &Value::Bool(false) || y == "")
                                })
                            })
                    })
                })
                .filter_map(|(v, _)| version_estable(v))
                .collect();
            return vs
                .into_iter()
                .max_by_key(|v| key(v))
                .or_else(|| version_estable(data.get("info")?.get("version")?.as_str()?));
        }
        "ffmpeg" => patron(r"FFmpeg\s+\d+(?:\.\d+){1,2}[^<]*")?
            .find(html)
            .map(|m| m.as_str().to_owned()),
        "python" => {
            let k = key(current);
            return patron(r"Python\s+(\d+\.\d+\.\d+)")?
                .captures_iter(html)
                .filter_map(|c| version_estable(c.get(1)?.as_str()))
                .filter(|v| {
                    let v = key(v);
                    v.first() == k.first() && v.get(1) == k.get(1)
                })
                .max_by_key(|v| key(v));
        }
        "git-scm" => patron(r"Latest version:\s*([0-9]+(?:\.[0-9]+){1,2})")?
            .captures(html)
            .and_then(|c| c.get(1).map(|m| m.as_str().to_owned())),
        "npm" => data.get("version")?.as_str().map(str::to_owned),
        "github-etiquetas" => {
            let etiquetas = data.as_array()?;
            return etiquetas
                .iter()
                .filter_map(|t| t.get("name")?.as_str())
                .filter_map(version_estable)
                .max_by_key(|v| key(v));
        }
        _ => data.get("tag_name")?.as_str().map(str::to_owned),
    }?;
    version_estable(&raw)
}
/// `base._version(s)`: la primera versión numérica estable de un texto, sin la `v` inicial.
pub fn version_estable(s: &str) -> Option<String> {
    static SEARCH: OnceLock<Option<Regex>> = OnceLock::new();
    static STABLE: OnceLock<Option<Regex>> = OnceLock::new();
    let search = SEARCH
        .get_or_init(|| {
            Regex::new(r"(?:^|[^\d])(v?\d+(?:\.\d+){1,3}(?:[-+.]?[A-Za-z][0-9A-Za-z.-]{0,20})?)")
                .ok()
        })
        .as_ref()?;
    let stable = STABLE
        .get_or_init(|| Regex::new(r"^v?\d+(?:\.\d+){1,3}$").ok())
        .as_ref()?;
    // Hay compilaciones oficiales que añaden su web a la versión («9.1-https://…»): no es un canal de prueba.
    search
        .captures(&s.replace("-https://", " https://"))
        .and_then(|c| c.get(1))
        .map(|m| m.as_str())
        .filter(|v| stable.is_match(v))
        .map(|v| v.strip_prefix('v').unwrap_or(v).to_owned())
}
fn key(v: &str) -> Vec<u64> {
    let mut p: Vec<u64> = v
        .trim_start_matches('v')
        .split('.')
        .take(4)
        .filter_map(|x| x.parse().ok())
        .collect();
    p.resize(4, 0);
    p
}
/// `_version_suficiente(actual, minima)`: la versión es estable y alcanza la mínima (si la hay).
pub fn suficiente(v: &str, min: Option<&str>) -> bool {
    let Some(v) = version_estable(v) else {
        return false;
    };
    min.and_then(version_estable)
        .is_none_or(|m| key(&v) >= key(&m))
}

/// Carga y valida `base_dependencias.json` de la carpeta backend del entorno; el `Err` es el
/// motivo legible del error de manifiesto, que cada orden envuelve en su sobre.
///
/// # Errors
///
/// Si el archivo no se puede leer, no es un objeto JSON o no declara `version_contrato: 1`.
pub fn manifiesto(rutas: &RutasBrida) -> Result<Map<String, Value>, String> {
    let ruta = Path::new(rutas.entorno().backend().unwrap_or_default())
        .join("gestor_modelos/base_dependencias.json");
    let datos = std::fs::read_to_string(ruta)
        .ok()
        .and_then(|s| serde_json::from_str::<Value>(&s).ok());
    let Some(manifiesto) = datos.as_ref().and_then(Value::as_object) else {
        return Err("no se pudo leer el manifiesto de dependencias".to_owned());
    };
    if manifiesto.get("version_contrato") != Some(&json!(1)) {
        return Err("el manifiesto de dependencias no tiene versión válida".to_owned());
    }
    Ok(manifiesto.clone())
}

/// La pieza `ident` del manifiesto si figura en `ejecutables_declarados` (`base.ejecutable`).
fn pieza_ejecutable<'m>(
    manifiesto: &'m Map<String, Value>,
    ident: &str,
) -> Option<&'m Map<String, Value>> {
    let declarados = manifiesto.get("ejecutables_declarados")?.as_array()?;
    if !declarados
        .iter()
        .filter_map(Value::as_str)
        .any(|d| d == ident)
    {
        return None;
    }
    manifiesto
        .get("componentes")?
        .as_array()?
        .iter()
        .filter_map(Value::as_object)
        .find(|p| p.get("id").and_then(Value::as_str) == Some(ident))
}

/// `base.ejecutable(ident)`: la ruta de la herramienta externa sana del manifiesto de dependencias,
/// con el humo y la versión mínima de su pieza; `None` si no hay candidata sana o la encontrada
/// tiene avisos de seguridad.
///
/// # Errors
///
/// [`ErrorMotor::Sistema`] si el manifiesto de dependencias no se puede leer o no es válido.
pub fn ejecutable_declarado(rutas: &RutasBrida, ident: &str) -> Result<Option<String>, ErrorMotor> {
    let manifiesto = manifiesto(rutas).map_err(ErrorMotor::sistema)?;
    let Some(pieza) = pieza_ejecutable(&manifiesto, ident) else {
        return Ok(None);
    };
    let Some(candidata) = resolver(pieza, rutas) else {
        return Ok(None);
    };
    let sin_correccion_usable = candidata.estado.estado == "vulnerable_sin_corrección"
        && matches!(ident, "ffmpeg" | "ffprobe");
    // La copia de la app solo cambia al actualizar Brida: si no hay otra sana se sigue usando, porque sin ella no se
    // podría instalar ni actualizar ningún motor. `base estado` avisa de ello.
    let incluida = candidata.ruta == herramienta_app(rutas, ident);
    Ok(
        (candidata.estado.estado != "vulnerable" || sin_correccion_usable || incluida)
            .then_some(candidata.ruta),
    )
}

fn patron(s: &'static str) -> Option<&'static Regex> {
    static FFMPEG: OnceLock<Option<Regex>> = OnceLock::new();
    static PYTHON: OnceLock<Option<Regex>> = OnceLock::new();
    static GIT: OnceLock<Option<Regex>> = OnceLock::new();
    let cache = match s {
        r"FFmpeg\s+\d+(?:\.\d+){1,2}[^<]*" => &FFMPEG,
        r"Python\s+(\d+\.\d+\.\d+)" => &PYTHON,
        r"Latest version:\s*([0-9]+(?:\.[0-9]+){1,2})" => &GIT,
        _ => return None,
    };
    cache.get_or_init(|| Regex::new(s).ok()).as_ref()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reconoce_versiones_estables() {
        assert_eq!(
            version_estable("ffmpeg version 9.1-https://www.martin-riedl.de Copyright").as_deref(),
            Some("9.1"),
            "la web del autor no es un sufijo de prueba"
        );
        assert_eq!(
            version_estable("gh version 2.107.0 (test)"),
            Some("2.107.0".to_owned())
        );
        assert_eq!(
            version_estable("ffmpeg version 9.1"),
            Some("9.1".to_owned())
        );
        assert_eq!(version_estable("3.12.0rc1"), None);
    }

    #[test]
    fn respeta_version_minima() {
        assert!(suficiente("v1.4.5", Some("1.4.5")));
        assert!(!suficiente("1.4.4", Some("1.4.5")));
    }

    #[test]
    fn juzgar_ffmpeg_aviso_sin_correccion() {
        let p = json!({"id": "ffmpeg"});
        let avisos = json!([{"versiones_corregidas": ["7.0"]}]);
        assert_eq!(
            juzgar(
                p.as_object().unwrap(),
                "6.0",
                "6.0",
                avisos.as_array().unwrap()
            ),
            "vulnerable_sin_corrección"
        );
    }

    #[test]
    fn juzgar_ffmpeg_aviso_corregido() {
        let p = json!({"id": "ffmpeg"});
        let avisos = json!([{"versiones_corregidas": ["5.0"]}]);
        assert_eq!(
            juzgar(
                p.as_object().unwrap(),
                "6.0",
                "6.0",
                avisos.as_array().unwrap()
            ),
            "vulnerable"
        );
    }

    #[test]
    fn juzgar_sin_avisos_version_igual_es_al_dia() {
        let p = json!({"id": "python-app", "actualizacion": {"ecosistema": "PYPI"}});
        assert_eq!(
            juzgar(p.as_object().unwrap(), "3.12.16", "3.12.16", &[]),
            "al_dia"
        );
    }

    #[test]
    fn juzgar_sin_avisos_version_distinta_es_desactualizada() {
        let p = json!({"id": "python-app", "actualizacion": {"ecosistema": "PYPI"}});
        assert_eq!(
            juzgar(p.as_object().unwrap(), "3.12.16", "3.13.0", &[]),
            "desactualizada"
        );
    }

    #[test]
    fn juzgar_git_sin_avisos_es_version_sin_comprobar() {
        let p = json!({"id": "cualquiera", "actualizacion": {"ecosistema": "GIT"}});
        assert_eq!(
            juzgar(p.as_object().unwrap(), "1.0", "2.0", &[]),
            "versión sin comprobar"
        );
    }

    #[test]
    fn ultima_github_etiquetas_lee_la_ultima_estable() {
        let data = json!([{"name": "0.5.13"}, {"name": "0.5.15-beta"}, {"name": "0.5.15"}, {"name": "0.6.0-rc1"}, {"name": "0.5.14"}]);
        assert_eq!(
            ultima("github-etiquetas", "0.5.13", &data),
            Some("0.5.15".to_owned())
        );
    }
}
