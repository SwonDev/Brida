//! Los motores de gestión «servicio» y la versión de su runtime: `estado_servicio`,
//! `version_runtime` y `con_version_instalada` de `estado_sistema`. No arrancan nada: la salud
//! HTTP, con medio segundo como mucho, y lo que hay en disco.

use std::time::Duration;

use brida_nucleo::estado::Fallo;
use brida_nucleo::motores::deteccion;
use brida_nucleo::{RutasBrida, json_py, montajes, util};
use regex::Regex;
use serde_json::{Map, Value};

use crate::app::estado_app::servicio::pedir_objeto;
use crate::py;

/// Plazo de `urlopen` en la salud de un servicio de `motores`.
const ESPERA_SALUD: Duration = Duration::from_millis(500);

/// `estado_servicio(ident, spec)`: `(versión, estado)` de un motor de gestión «servicio».
pub(super) fn estado_servicio(
    rutas: &RutasBrida,
    registro: &Map<String, Value>,
    ident: &str,
    spec: &Map<String, Value>,
) -> Result<(Option<String>, String), Fallo> {
    if !deteccion::instalado(rutas, registro, ident) {
        // «No responde» no es «no instalado»: el usuario no debe reinstalar lo que solo no responde.
        let estado = if deteccion::sin_respuesta(rutas, registro, ident) {
            "su almacenamiento no responde"
        } else {
            "no instalado"
        };
        return Ok((None, estado.to_owned()));
    }
    let version = version_runtime(rutas, spec)?;
    let srv = match spec.get("servicio") {
        Some(Value::Object(s)) => Some(s),
        v if !json_py::verdadero(v) => None,
        _ => return Err(Fallo::excepcion()),
    };
    if let Some(srv) = srv
        && json_py::verdadero(srv.get("url"))
        && json_py::verdadero(srv.get("salud"))
    {
        // `url + salud` con algo que no es texto lanza dentro del `try`: «parado».
        let datos = match (srv.get("url"), srv.get("salud")) {
            (Some(Value::String(url)), Some(Value::String(salud))) => {
                pedir_objeto(&format!("{url}{salud}"), ESPERA_SALUD)?
            }
            _ => None,
        };
        let estado = match datos {
            Some(d) if d.get("status") == Some(&Value::from("ok")) => "activo",
            Some(_) => "instalado, sin salud",
            None => "instalado, parado",
        };
        return Ok((version, estado.to_owned()));
    }
    Ok((version, "instalado (se arranca bajo demanda)".to_owned()))
}

/// `con_version_instalada(texto, spec)`: el texto del registro con la versión que se lee del
/// runtime; sin versión legible, el texto tal cual.
pub(super) fn con_version_instalada(
    rutas: &RutasBrida,
    texto: Option<String>,
    spec: &Map<String, Value>,
) -> Result<Value, Fallo> {
    let Some(texto) = texto.filter(|t| !t.is_empty()) else {
        return Ok(Value::Null);
    };
    Ok(Value::from(match version_runtime(rutas, spec)? {
        Some(v) if !v.is_empty() => format!("{texto} (versión instalada: {v})"),
        _ => texto,
    }))
}

/// `version_runtime(spec)`: la versión del runtime según `version_desde`: el `dist-info` del
/// paquete en su entorno, el `runtime` de su lock («laya-mlx==0.8.1» → 0.8.1) o el destino de su
/// enlace. Cada fuente se mira solo si su almacenamiento responde. Lo que el original lanza fuera
/// de su `try` (un `version_desde` o un lock que no son objetos, un `paquete` que falta) es su
/// error genérico.
pub(super) fn version_runtime(
    rutas: &RutasBrida,
    spec: &Map<String, Value>,
) -> Result<Option<String>, Fallo> {
    let vacio = Map::new();
    let v = match spec.get("version_desde") {
        Some(Value::Object(v)) => v,
        valor if !json_py::verdadero(valor) => &vacio,
        _ => return Err(Fallo::excepcion()),
    };
    let entorno = rutas.entorno();
    let (home, cwd) = (entorno.home_para_expandir(), entorno.cwd());
    if json_py::verdadero(v.get("dist_info")) {
        let Some(Value::String(patron)) = v.get("dist_info") else {
            return Err(Fallo::excepcion());
        };
        let patron = entorno.expandir(patron);
        let prefijo = patron.split(['*', '?', '[']).next().unwrap_or_default();
        let carpeta = util::directorio(prefijo);
        let carpeta = if carpeta.is_empty() { "/" } else { &carpeta };
        if montajes::inaccesible(carpeta, home, cwd) {
            return Ok(None);
        }
        for sitio in glob(&patron)? {
            let Ok(entradas) = std::fs::read_dir(&sitio) else {
                return Ok(None);
            };
            let mut patron_paquete = None;
            for entrada in entradas {
                let Ok(entrada) = entrada else {
                    return Ok(None);
                };
                let re = match &patron_paquete {
                    Some(re) => re,
                    None => patron_paquete.insert(dist_info(v.get("paquete"))?),
                };
                let nombre = entrada.file_name();
                // Un nombre que no es UTF-8 no puede casar con un patrón de texto.
                let Some(nombre) = nombre.to_str() else {
                    continue;
                };
                if let Some(version) = re.captures(nombre).and_then(|c| c.get(1)) {
                    return Ok(Some(version.as_str().to_owned()));
                }
            }
        }
    }
    if json_py::verdadero(v.get("lock")) {
        let Some(Value::String(lock)) = v.get("lock") else {
            return Err(Fallo::excepcion());
        };
        let lock = entorno.expandir(lock);
        if montajes::inaccesible(&lock, home, cwd) {
            return Ok(None);
        }
        let datos = match py::leer_json(&lock)? {
            Some(Value::Object(d)) => d,
            Some(_) => return Err(Fallo::excepcion()),
            None => return Ok(None),
        };
        let valor = match v.get("clave") {
            Some(Value::String(c)) if !c.is_empty() => datos.get(c),
            c if !json_py::verdadero(c) => datos.get("runtime"),
            Some(Value::Array(_) | Value::Object(_)) => return Err(Fallo::excepcion()),
            // Un número o un booleano no es ninguna clave de un objeto JSON.
            _ => None,
        };
        let texto = if json_py::verdadero(valor) {
            py::texto_de(valor)
        } else {
            String::new()
        };
        return Ok(match texto.split_once("==") {
            Some((_, version)) => Some(version.to_owned()),
            None => (!texto.is_empty()).then_some(texto),
        });
    }
    if !json_py::verdadero(v.get("enlace")) {
        return Ok(None);
    }
    let Some(Value::String(enlace)) = v.get("enlace") else {
        return Err(Fallo::Original);
    };
    let enlace = deteccion::ruta_registro(rutas, enlace);
    if enlace.is_empty() {
        return Ok(None);
    }
    if montajes::inaccesible_sin_seguir(&enlace, home, cwd) {
        return Ok(None);
    }
    let Ok(destino) = std::fs::read_link(&enlace) else {
        return Ok(None);
    };
    let destino = destino.to_str().ok_or(Fallo::Original)?;
    let base = destino.trim_end_matches('/');
    let nombre = base.rsplit('/').next().unwrap_or_default();
    Ok((!nombre.is_empty()).then(|| nombre.to_owned()))
}

/// `rf"{re.escape(v['paquete'])}-([0-9][0-9A-Za-z.+-]*)\.dist-info"` para `fullmatch`.
fn dist_info(paquete: Option<&Value>) -> Result<Regex, Fallo> {
    let Some(Value::String(paquete)) = paquete else {
        return Err(Fallo::excepcion());
    };
    Regex::new(&format!(
        r"\A{}-([0-9][0-9A-Za-z.+-]*)\.dist-info\z",
        regex::escape(paquete)
    ))
    .map_err(|_| Fallo::Original)
}

/// `sorted(glob.glob(patron))` de una ruta absoluta con `*` y `?`: un tramo con comodines lista
/// su carpeta (sin los ocultos, salvo que el tramo empiece por punto; solo carpetas si quedan
/// tramos); un tramo literal tras un comodín, o el último, tiene que existir (sin seguir el
/// enlace). Los corchetes, las rutas relativas y las barras dobles se derivan.
fn glob(patron: &str) -> Result<Vec<String>, Fallo> {
    if !patron.starts_with('/') || patron.contains('[') || patron.contains("//") {
        return Err(Fallo::Original);
    }
    let tramos: Vec<&str> = patron[1..].split('/').collect();
    let mut actuales = vec![String::new()];
    let mut hubo_comodin = false;
    for (i, tramo) in tramos.iter().enumerate() {
        let ultimo = i + 1 == tramos.len();
        if !tramo.contains(['*', '?']) {
            if tramo.is_empty() && !ultimo {
                return Err(Fallo::Original);
            }
            for actual in &mut actuales {
                actual.push('/');
                actual.push_str(tramo);
            }
            if hubo_comodin || ultimo {
                actuales.retain(|a| std::fs::symlink_metadata(a).is_ok());
            }
            continue;
        }
        hubo_comodin = true;
        let mut nuevos = Vec::new();
        for actual in &actuales {
            let carpeta = if actual.is_empty() { "/" } else { actual };
            let Ok(entradas) = std::fs::read_dir(carpeta) else {
                continue;
            };
            for entrada in entradas.flatten() {
                let nombre = entrada.file_name();
                let nombre = nombre.to_str().ok_or(Fallo::Original)?;
                if nombre.starts_with('.') && !tramo.starts_with('.') {
                    continue;
                }
                if !casa(tramo, nombre) {
                    continue;
                }
                let ruta = format!("{actual}/{nombre}");
                if !ultimo && !std::fs::metadata(&ruta).is_ok_and(|m| m.is_dir()) {
                    continue;
                }
                nuevos.push(ruta);
            }
        }
        actuales = nuevos;
    }
    actuales.sort();
    Ok(actuales)
}

/// `fnmatch` con `*` (cualquier tramo, también vacío) y `?` (un carácter).
fn casa(patron: &str, nombre: &str) -> bool {
    let patron: Vec<char> = patron.chars().collect();
    let nombre: Vec<char> = nombre.chars().collect();
    let (mut en_patron, mut en_nombre) = (0, 0);
    let mut estrella: Option<(usize, usize)> = None;
    while let Some(&actual) = nombre.get(en_nombre) {
        match patron.get(en_patron) {
            Some('*') => {
                estrella = Some((en_patron, en_nombre));
                en_patron += 1;
            }
            Some(&comodin) if comodin == '?' || comodin == actual => {
                en_patron += 1;
                en_nombre += 1;
            }
            _ => match estrella {
                Some((desde_patron, desde_nombre)) => {
                    en_patron = desde_patron + 1;
                    en_nombre = desde_nombre + 1;
                    estrella = Some((desde_patron, desde_nombre + 1));
                }
                None => return false,
            },
        }
    }
    patron[en_patron..].iter().all(|c| *c == '*')
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn los_comodines_de_fnmatch() {
        assert!(casa("python3*", "python3.12"));
        assert!(casa("python3*", "python3"));
        assert!(!casa("python3*", "python2.7"));
        assert!(casa("a?c*", "abcdef"));
        assert!(casa("*.dist-info", "x.dist-info"));
        assert!(!casa("a*b", "acbd"));
    }

    #[test]
    fn glob_como_el_de_python() {
        let base = std::env::temp_dir().join(format!("brida-glob-{}", std::process::id()));
        let raiz = base.to_string_lossy().into_owned();
        for carpeta in [
            "lib/python3.12/site-packages",
            "lib/python3.11",
            "lib/.python3.9/site-packages",
        ] {
            std::fs::create_dir_all(base.join(carpeta)).expect("carpeta");
        }
        std::fs::write(base.join("lib/python3.10"), "").expect("archivo");
        let hallado = glob(&format!("{raiz}/lib/python3*/site-packages")).expect("glob");
        assert_eq!(
            hallado,
            vec![format!("{raiz}/lib/python3.12/site-packages")]
        );
        let ocultos = glob(&format!("{raiz}/lib/.python3*/site-packages")).expect("glob");
        assert_eq!(
            ocultos,
            vec![format!("{raiz}/lib/.python3.9/site-packages")]
        );
        let todos = glob(&format!("{raiz}/lib/python3*")).expect("glob");
        assert_eq!(todos.len(), 3, "el último tramo también da archivos");
        assert_eq!(glob("relativo/*"), Err(Fallo::Original));
        std::fs::remove_dir_all(&base).expect("limpieza");
    }
}
