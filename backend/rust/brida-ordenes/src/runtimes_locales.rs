//! `runtimes-locales`: el mantenedor de los runtimes binarios de `~/AI/runtimes` (llama.cpp, mlx-serve,
//! bun, Node, uv y el MCP de GitHub).
//!
//! Rust atiende lo que no consulta la red ni prueba binarios nuevos: la ayuda y los argumentos,
//! `--estado` (con el resumen de MLX de `mlx_entornos`), `--reparar` (los enlaces `actual` rotos y
//! los binarios públicos de `~/.local/bin`) y la ejecución que cae dentro del intervalo entre
//! comprobaciones, que solo repara. La pasada que toca —GitHub y nodejs.org, descarga, SHA-256,
//! firma, arranque en seco, prueba de humo, `actual`/`anterior`, limpieza y MLX con `--solo mlx`— siguen
//! en Python: declinan antes de tocar nada. Lo que el original no atendería (un JSON con otra forma, un
//! enlace que no podría crear) también declina, para que falle a su manera.

use std::fmt::Write as _;
use std::fs;
use std::io::{ErrorKind, Write as _};
use std::os::unix::fs::symlink;
use std::path::Path;
use std::process::{Command, ExitCode};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use brida_nucleo::argumentos::atender;
use brida_nucleo::json_py::{fiel, verdadero};
use brida_nucleo::motores::procedencia;
use brida_nucleo::{Entorno, Error, RutasBrida, util};
use serde_json::{Map, Value};

use crate::{FilaDerivable, paquete, py};

const NOMBRE: &str = "runtimes-locales";
const AYUDA: &str = include_str!("ayudas/runtimes-locales.txt");
const OPCIONES: &[&str] = &["--estado", "--reparar", "--forzar", "--solo", "--aplicar"];
const CON_VALOR: &[&str] = &["--solo"];
/// `intervalo_actualizaciones_s()` sin preferencia válida del usuario: 6 h.
const INTERVALO_S: f64 = 6.0 * 3600.0;
/// El mínimo que `intervalo_actualizaciones_s()` acepta de la preferencia.
const INTERVALO_MINIMO_S: f64 = 300.0;
/// `version_de`: `--version` tiene un minuto para responder.
const ESPERA_VERSION: Duration = Duration::from_secs(60);

/// La fila de la tabla derivable.
pub(crate) const FILAS: &[FilaDerivable] = &[(NOMBRE, None, ejecutar)];

/// Un runtime de `RUNTIMES`: su carpeta, su binario y, si lo tiene, su enlace en `~/.local/bin`.
struct Runtime {
    nombre: &'static str,
    binario: &'static str,
    publico: Option<&'static str>,
}

/// `RUNTIMES` del original, en su orden (`node24` se añade al final).
const RUNTIMES: [Runtime; 7] = [
    runtime("node", "node", Some("node")),
    runtime("uv", "uv", Some("uv")),
    runtime("llamacpp", "llama-server", None),
    runtime("github-mcp-server", "github-mcp-server", None),
    runtime("bun", "bun", None),
    runtime("mlx-serve", "mlx-serve", None),
    runtime("node24", "node", None),
];

const fn runtime(
    nombre: &'static str,
    binario: &'static str,
    publico: Option<&'static str>,
) -> Runtime {
    Runtime {
        nombre,
        binario,
        publico,
    }
}

/// Un cambio de `reparar()`, ya comprobado: el original lo haría sin fallar.
enum Accion {
    /// `actual` apunta a una versión sin binario y `anterior` sí lo tiene: se vuelve a ella.
    Volver {
        base: String,
        carpeta: String,
        nombre: &'static str,
    },
    /// El binario público no apunta a `actual`: se cambia el enlace.
    Publicar {
        destino: String,
        objetivo: String,
        nombre: &'static str,
    },
}

/// Punto de entrada.
pub(crate) fn ejecutar(argumentos: &[String]) -> Option<ExitCode> {
    // El original importa `gestor_modelos` y `harness_mantenimiento` antes de mirar los argumentos.
    let Some(rutas) = paquete::rutas(NOMBRE) else {
        return Some(ExitCode::FAILURE);
    };
    carpeta_con(rutas.entorno(), "harness_mantenimiento.py")?;
    if let Some(codigo) = atender(NOMBRE, argumentos, AYUDA, (OPCIONES, CON_VALOR)) {
        return Some(ExitCode::from(codigo));
    }
    // Como el original, que mira `sys.argv` tal cual (`--solo --estado` también es `--estado`).
    let tiene = |opcion: &str| argumentos.iter().any(|a| a == opcion);
    if tiene("--estado") {
        let texto = estado(&rutas)?;
        emitir(&texto);
        return Some(ExitCode::SUCCESS);
    }
    let home = rutas.home();
    let plan = planificar(home)?;
    // Sin `--reparar`, el original hace la pasada si le toca; Rust solo sigue si no toca nada.
    let solo_repara = tiene("--reparar") || (!tiene("--forzar") && dentro_del_intervalo(home));
    if !solo_repara {
        return None;
    }
    aplicar(home, &plan)
}

/// La primera carpeta de la ruta de importación del original (la del paquete y luego el
/// `PYTHONPATH`) que tiene `archivo`.
fn carpeta_con(entorno: &Entorno, archivo: &str) -> Option<String> {
    let pythonpath = entorno.var("PYTHONPATH").unwrap_or_default();
    entorno
        .backend()
        .into_iter()
        .chain(pythonpath.split(':').filter(|d| !d.is_empty()))
        .find(|d| Path::new(d).join(archivo).is_file())
        .map(str::to_owned)
}

/// `estado()`: una línea por runtime con sus enlaces y su versión, y el resumen de MLX. `None` si
/// algo se sale de lo que Rust reproduce (un binario que no se puede lanzar o tarda, una salida
/// que no es UTF-8, un enlace con un nombre que no lo es).
fn estado(rutas: &RutasBrida) -> Option<String> {
    let mut texto = String::new();
    for rt in &RUNTIMES {
        let base = format!("{}/AI/runtimes/{}", rutas.home(), rt.nombre);
        let actual = enlace(&format!("{base}/actual")).ok()?;
        let anterior = enlace(&format!("{base}/anterior")).ok()?;
        let version = version_de(&format!("{base}/actual/{}", rt.binario))?;
        let lineas: Vec<&str> = py::lineas(&version)
            .into_iter()
            .filter(|l| {
                !l.trim_matches(py::espacio).is_empty()
                    && !l.contains("Update available")
                    && !l.contains("To update")
            })
            .collect();
        let linea = lineas
            .iter()
            .find(|l| {
                let minusculas = l.to_lowercase();
                minusculas.contains("version") || minusculas.contains("build")
            })
            .or_else(|| lineas.first())
            .map_or("?", |l| l);
        let corta: String = linea.trim_matches(py::espacio).chars().take(60).collect();
        let _ = writeln!(
            texto,
            "  {:<18} actual={:<12} anterior={:<12} ·  {corta}",
            rt.nombre,
            o_raya(actual.as_deref()),
            o_raya(anterior.as_deref()),
        );
    }
    texto.push_str(&mlx(rutas)?);
    texto.push('\n');
    Some(texto)
}

/// `valor or '—'`.
fn o_raya(valor: Option<&str>) -> &str {
    valor.filter(|v| !v.is_empty()).unwrap_or("—")
}

/// `enlace(nombre, cual)`: el último tramo del destino del enlace, o `None` si no es un enlace.
/// Falla con un destino que no es UTF-8 (el original no lo puede imprimir) o que ya no se lee.
fn enlace(ruta: &str) -> Result<Option<String>, NoSeLee> {
    match fs::symlink_metadata(ruta) {
        Ok(m) if m.file_type().is_symlink() => {}
        _ => return Ok(None),
    }
    let destino = fs::read_link(ruta)
        .map_err(|_| NoSeLee)?
        .into_os_string()
        .into_string()
        .map_err(|_| NoSeLee)?;
    Ok(Some(
        destino.rsplit('/').next().unwrap_or_default().to_owned(),
    ))
}

/// Un enlace cuyo destino Rust no reproduce.
struct NoSeLee;

/// `os.readlink(ruta)` si es un enlace con destino UTF-8.
fn destino_de(ruta: &str) -> Option<String> {
    fs::symlink_metadata(ruta)
        .ok()
        .filter(|m| m.file_type().is_symlink())?;
    fs::read_link(ruta)
        .ok()?
        .into_os_string()
        .into_string()
        .ok()
}

/// `version_de(binario)`: la salida de `--version` sin espacios a los lados, o el `ERROR …` de un
/// binario que no existe. `None` para el resto de fallos, que el original cuenta con su texto.
fn version_de(binario: &str) -> Option<String> {
    let mut orden = Command::new(binario);
    orden.arg("--version");
    match brida_nucleo::con_espera(&mut orden, ESPERA_VERSION) {
        Ok(salida) => {
            let stdout = String::from_utf8(salida.stdout).ok()?;
            let stderr = String::from_utf8(salida.stderr).ok()?;
            Some(
                format!("{stdout}{stderr}")
                    .trim_matches(py::espacio)
                    .to_owned(),
            )
        }
        Err(Error::Io { causa, .. }) if causa.kind() == ErrorKind::NotFound => Some(format!(
            "ERROR [Errno 2] No such file or directory: {}",
            py::repr(binario)
        )),
        Err(_) => None,
    }
}

/// `mlx_entornos.estado_legible(mlx_entornos.leer_estado())`, o la línea de error que imprime el
/// original si no se puede leer.
fn mlx(rutas: &RutasBrida) -> Option<String> {
    // El módulo, en el mismo paquete que importó el original.
    let lib = carpeta_con(rutas.entorno(), "gestor_modelos/__init__.py")?;
    if !Path::new(&lib)
        .join("gestor_modelos/mlx_entornos.py")
        .is_file()
    {
        return None;
    }
    let ruta = format!("{}/.minimax/mlx-entornos/estado.json", rutas.home());
    let sin_datos = || Value::Object(Map::from_iter([("estado".to_owned(), "sin datos".into())]));
    let estado = match fs::read(ruta) {
        Err(_) => sin_datos(),
        Ok(datos) => match std::str::from_utf8(&datos) {
            Err(_) => sin_datos(),
            // Lo que `serde_json` no lee (o lee perdiendo precisión) lo resuelve el original.
            Ok(texto) => serde_json::from_str(texto).ok().filter(fiel)?,
        },
    };
    Some(legible(&estado).unwrap_or_else(|tipo| format!("  MLX: estado no legible ({tipo})")))
}

/// `estado_legible(estado)`, o el nombre de la excepción con que fallaría.
fn legible(estado: &Value) -> Result<String, &'static str> {
    let Value::Object(estado) = estado else {
        return Err("AttributeError");
    };
    let mut lineas = vec![format!(
        "MLX · {}",
        estado
            .get("estado")
            .map_or_else(|| "?".to_owned(), |v| py::texto_de(Some(v)))
    )];
    if verdadero(estado.get("motivo")) {
        lineas.push(format!("  motivo: {}", py::texto_de(estado.get("motivo"))));
    }
    for e in elementos(estado.get("entornos"))? {
        let e = objeto(e)?;
        let mut linea = format!(
            "  {}: MLX {} · {}",
            clave(e, "id")?,
            clave(e, "mlx")?,
            clave(e, "estado")?
        );
        if verdadero(e.get("version")) {
            let _ = write!(linea, " → {}", py::texto_de(e.get("version")));
        }
        if verdadero(e.get("bloqueo")) {
            let _ = write!(linea, " · {}", py::texto_de(e.get("bloqueo")));
        }
        lineas.push(linea);
    }
    for m in elementos(estado.get("mejoras"))? {
        let m = objeto(m)?;
        let mut linea = format!("  {}: {}", clave(m, "id")?, py::texto_de(m.get("estado")));
        if verdadero(m.get("version")) {
            let _ = write!(linea, " en {}", py::texto_de(m.get("version")));
        }
        lineas.push(linea);
    }
    Ok(lineas.join("\n"))
}

/// `for x in estado.get(clave, [])`: los elementos de una lista. Un objeto o un texto no vacíos dan
/// claves o caracteres, que fallan al indexarlos, igual que lo que no se puede recorrer.
fn elementos(valor: Option<&Value>) -> Result<&[Value], &'static str> {
    match valor {
        None => Ok(&[]),
        Some(Value::Array(lista)) => Ok(lista),
        Some(Value::Object(mapa)) if mapa.is_empty() => Ok(&[]),
        Some(Value::String(texto)) if texto.is_empty() => Ok(&[]),
        Some(_) => Err("TypeError"),
    }
}

/// Un elemento que se indexa por clave: solo un objeto.
fn objeto(valor: &Value) -> Result<&Map<String, Value>, &'static str> {
    valor.as_object().ok_or("TypeError")
}

/// `f"{e[clave]}"`.
fn clave(mapa: &Map<String, Value>, nombre: &str) -> Result<String, &'static str> {
    mapa.get(nombre)
        .map(|v| py::texto_de(Some(v)))
        .ok_or("KeyError")
}

/// `reparar()` sin efectos: lo que haría, en orden. `None` si alguna operación fallaría (un
/// `anterior` que no es un enlace, un temporal que es una carpeta, `~/.local/bin` sin crear…).
fn planificar(home: &str) -> Option<Vec<Accion>> {
    let mut plan = Vec::new();
    for rt in &RUNTIMES {
        let base = format!("{home}/AI/runtimes/{}", rt.nombre);
        if !Path::new(&base).is_dir() {
            continue;
        }
        let actual = format!("{base}/actual");
        let mut con_actual = enlace(&actual).ok()?.is_some_and(|c| !c.is_empty());
        let es_enlace = fs::symlink_metadata(&actual).is_ok_and(|m| m.file_type().is_symlink());
        if es_enlace
            && !Path::new(&format!("{actual}/{}", rt.binario)).is_file()
            && Path::new(&format!("{base}/anterior/{}", rt.binario)).is_file()
            && !procedencia::es_suya(Path::new(&base), &[])
        {
            // Tal cual: lo de la persona puede estar en cualquier carpeta.
            let carpeta = destino_de(&format!("{base}/anterior")).filter(|c| !c.is_empty())?;
            if es_carpeta(&format!("{base}/.actual.tmp")) {
                return None;
            }
            plan.push(Accion::Volver {
                base,
                carpeta,
                nombre: rt.nombre,
            });
            con_actual = true;
        }
        let Some(publico) = rt.publico.filter(|_| con_actual) else {
            continue;
        };
        let destino = format!("{home}/.local/bin/{publico}");
        let objetivo = format!("{actual}/{}", rt.binario);
        if destino_de(&destino).as_deref() == Some(objetivo.as_str()) {
            continue;
        }
        let sin_carpeta = !Path::new(&destino).parent().is_some_and(Path::is_dir);
        if sin_carpeta || es_carpeta(&destino) || es_carpeta(&format!("{destino}.tmp")) {
            return None;
        }
        plan.push(Accion::Publicar {
            destino,
            objetivo,
            nombre: rt.nombre,
        });
    }
    Some(plan)
}

/// Una carpeta de verdad (no un enlace a una): ni `unlink` ni `rename` encima.
fn es_carpeta(ruta: &str) -> bool {
    fs::symlink_metadata(ruta).is_ok_and(|m| m.is_dir())
}

/// Si la ejecución cae dentro del intervalo entre comprobaciones: entonces el original solo repara.
/// Si no, o si no se sabe, toca la pasada y decide el original.
fn dentro_del_intervalo(home: &str) -> bool {
    let Some(intervalo) = intervalo(home) else {
        return false;
    };
    let ruta = format!("{home}/.minimax/runtimes-locales.json");
    let ultima = fs::read(ruta)
        .ok()
        .and_then(|datos| serde_json::from_slice::<Value>(&datos).ok())
        .and_then(|valor| match valor.get("ultima") {
            Some(Value::Number(n)) => n.as_f64(),
            Some(Value::Bool(b)) => Some(f64::from(u8::from(*b))),
            _ => None,
        });
    let ahora = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0.0, |d| d.as_secs_f64());
    ultima.is_some_and(|ultima| util::reciente(ultima, intervalo, ahora))
}

/// `intervalo_actualizaciones_s()`: el `intervalo_s` entero de la preferencia si es de 300 s o
/// más, si no 6 h. `None` si la preferencia es un JSON que solo Python lee.
fn intervalo(home: &str) -> Option<f64> {
    let ruta = format!("{home}/.config/harnesses/actualizaciones.json");
    let Ok(datos) = fs::read(ruta) else {
        return Some(INTERVALO_S);
    };
    let Ok(texto) = std::str::from_utf8(&datos) else {
        return Some(INTERVALO_S);
    };
    let valor: Value = serde_json::from_str(texto).ok()?;
    let propio = match valor.get("intervalo_s") {
        Some(Value::Number(n)) if !n.is_f64() => n.as_f64().filter(|v| *v >= INTERVALO_MINIMO_S),
        _ => None,
    };
    Some(propio.unwrap_or(INTERVALO_S))
}

/// Hace el plan de `reparar()` con su registro. Si una operación falla (otro proceso cambió algo
/// entre medias), emite lo ya hecho y declina: el original lo repite y falla a su manera.
fn aplicar(home: &str, plan: &[Accion]) -> Option<ExitCode> {
    let mut hecho = String::new();
    for accion in plan {
        let (resultado, mensaje) = match accion {
            Accion::Volver {
                base,
                carpeta,
                nombre,
            } => (
                cambiar_enlace(
                    &format!("{base}/actual"),
                    &format!("{base}/.actual.tmp"),
                    carpeta,
                ),
                format!(
                    "{nombre}: `actual` estaba roto; vuelvo a {}",
                    carpeta.rsplit('/').next().unwrap_or_default()
                ),
            ),
            Accion::Publicar {
                destino,
                objetivo,
                nombre,
            } => (
                cambiar_enlace(destino, &format!("{destino}.tmp"), objetivo),
                format!("  {} → {nombre}/actual", destino.replace(home, "~")),
            ),
        };
        if resultado.is_err() {
            emitir(&hecho);
            return None;
        }
        hecho.push_str(&registrar(home, &mensaje));
    }
    emitir(&hecho);
    Some(ExitCode::SUCCESS)
}

/// `apuntar` y `asegurar_enlace_bin`: un enlace temporal que se renombra encima.
fn cambiar_enlace(ruta: &str, temporal: &str, destino: &str) -> std::io::Result<()> {
    match fs::remove_file(temporal) {
        Err(e) if e.kind() != ErrorKind::NotFound => return Err(e),
        _ => {}
    }
    symlink(destino, temporal)?;
    fs::rename(temporal, ruta)
}

/// `log(msg)`: la línea con la fecha local, para stdout y añadida a `~/.minimax/runtimes-locales.log`
/// (si no se puede, se sigue).
fn registrar(home: &str, mensaje: &str) -> String {
    let fecha = jiff::ZonedDateTime::now().strftime("%Y-%m-%d %H:%M:%S");
    let linea = format!("[{fecha}] {mensaje}\n");
    if let Ok(mut log) = fs::OpenOptions::new()
        .append(true)
        .create(true)
        .open(format!("{home}/.minimax/runtimes-locales.log"))
    {
        let _ = log.write_all(linea.as_bytes());
    }
    linea
}

fn emitir(texto: &str) {
    let mut stdout = std::io::stdout().lock();
    let _ = stdout.write_all(texto.as_bytes());
    let _ = stdout.flush();
}

#[cfg(test)]
mod pruebas {
    use super::legible;
    use serde_json::json;

    #[test]
    fn el_estado_de_mlx_se_lee_como_estado_legible() {
        let estado = json!({"estado": "seco", "motivo": "",
            "entornos": [{"id": "omlx", "mlx": "0.30.1", "estado": "apto", "version": "0.30.2"}],
            "mejoras": [{"id": "mlx-lm", "version": 0.4}]});
        assert_eq!(
            legible(&estado).ok().as_deref(),
            Some("MLX · seco\n  omlx: MLX 0.30.1 · apto → 0.30.2\n  mlx-lm: None en 0.4")
        );
    }

    #[test]
    fn las_formas_ajenas_fallan_con_la_excepcion_del_original() {
        assert_eq!(legible(&json!([])), Err("AttributeError"));
        assert_eq!(legible(&json!({"entornos": {"a": 1}})), Err("TypeError"));
        assert_eq!(
            legible(&json!({"entornos": {}, "mejoras": ""}))
                .ok()
                .as_deref(),
            Some("MLX · ?")
        );
        assert_eq!(
            legible(&json!({"entornos": [{"id": "a"}]})),
            Err("KeyError")
        );
    }
}
