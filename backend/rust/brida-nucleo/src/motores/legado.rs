//! La adopción de lo que dejó un actualizador legado en la carpeta de un motor de registro
//! (`adoptar_legado` de `motores.py`): no descarga nada; verifica el CLI y su `ORIGEN.txt` y
//! lo anota como instalación propia, con la versión anterior si también cumple.

use std::path::Path;
use std::sync::OnceLock;
use std::time::Duration;

use regex::Regex;
use serde_json::{Map, Value};

use super::compilar_regex;
use super::deteccion::{binario_instalado, carpeta, exigir_destino, no_responde_enlace};
use super::error::ErrorMotor;
use super::estado::{
    asegurar_vetos, ruta_candado_vetos, ruta_instalados, versiones_malas, versiones_propias, vetada,
};
use super::externo::OrdenExterna;
use super::instalacion::validar_origen_legado;
use super::instalar::{Contexto, origen_de, texto_de};
use crate::{Cerrojo, posix, util};

/// El equipo Developer ID de Ollama.
pub const OLLAMA_EQUIPO: &str = "3MU9H2V9Y9";

/// `(estado, detalle)` de la verificación del CLI de un motor legado.
pub type Verificacion = (String, String);

/// Cómo se verifica el CLI de un motor sin descargar nada (`VERIFICADOR_CLI`).
type Verificador = fn(&Contexto<'_>, &str, &str) -> Result<Verificacion, ErrorMotor>;

fn re_nombre_version() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| compilar_regex(r"\Av?[0-9]+(\.[0-9]+){1,3}\z"))
}

/// `_verificador_cli(ident)`: los motores cuya instalación previa dejó un actualizador legado.
fn verificador_cli(ident: &str) -> Option<Verificador> {
    let ollama: Verificador = verificar_cli_ollama;
    LEGADOS.contains(&ident).then_some(ollama)
}

/// Los motores cuya instalación previa pudo dejar un actualizador legado (`VERIFICADOR_CLI`).
const LEGADOS: [&str; 1] = ["ollama"];

fn sistema(e: &std::io::Error) -> ErrorMotor {
    ErrorMotor::sistema(format!("OSError: {e}"))
}

fn es_enlace(ruta: &str) -> bool {
    Path::new(ruta).is_symlink()
}

fn leer_enlace(ruta: &str) -> Result<String, ErrorMotor> {
    std::fs::read_link(ruta)
        .map(|r| r.to_string_lossy().into_owned())
        .map_err(|e| sistema(&e))
}

fn fallo(detalle: impl Into<String>) -> Verificacion {
    ("fallo".to_owned(), detalle.into())
}

/// Si alguna carpeta bajo `raiz` (sin seguir enlaces) se llama `*.app`, como `os.walk`, que
/// lista los enlaces a carpetas sin entrar en ellos.
fn trae_app(raiz: &str) -> bool {
    let Ok(entradas) = std::fs::read_dir(raiz) else {
        return false;
    };
    entradas.flatten().any(|entrada| {
        let ruta = posix::unir(raiz, &[&entrada.file_name().to_string_lossy()]);
        if !Path::new(&ruta).is_dir() {
            return false;
        }
        entrada
            .file_name()
            .to_string_lossy()
            .to_lowercase()
            .ends_with(".app")
            || (!es_enlace(&ruta) && trae_app(&ruta))
    })
}

/// `re.search(rf"version is {re.escape(esperada)}(?![0-9A-Za-z.])", texto)`.
fn informa_version(texto: &str, esperada: &str) -> bool {
    let buscado = format!("version is {esperada}");
    texto.match_indices(&buscado).any(|(i, _)| {
        texto[i + buscado.len()..]
            .chars()
            .next()
            .is_none_or(|c| !(c.is_ascii_alphanumeric() || c == '.'))
    })
}

/// `humo_motores.verificar_cli_ollama(binario, raiz_version)`: firma Developer ID de Ollama,
/// notarización, ausencia de app y `--version` de la versión instalada. No descarga nada ni
/// arranca el daemon.
///
/// # Errors
///
/// [`ErrorMotor::Sistema`] si `codesign --verify` no se pudo lanzar (en el original no se captura).
pub fn verificar_cli_ollama(
    ctx: &Contexto<'_>,
    binario: &str,
    raiz_version: &str,
) -> Result<Verificacion, ErrorMotor> {
    let entorno = ctx.rutas.entorno();
    let binario_real = entorno.real(binario);
    let raiz_real = entorno.real(raiz_version);
    let dentro = binario_real == raiz_real || binario_real.starts_with(&format!("{raiz_real}/"));
    if !dentro || posix::nombre(&binario_real) != "ollama" {
        return Ok(fallo(
            "el binario no es el CLI ollama de la versión instalada",
        ));
    }
    if !crate::util::es_ejecutable(Path::new(&binario_real)) {
        return Ok(fallo("no existe el binario CLI de Ollama"));
    }
    if trae_app(&raiz_real) {
        return Ok(fallo(
            "el paquete incluye una app; solo se admite el CLI/daemon",
        ));
    }
    let plazo = Duration::from_secs(30);
    let orden =
        |argv: &[&str]| OrdenExterna::new(argv.iter().map(|a| (*a).to_owned()).collect(), plazo);
    let entorno_version = [
        ("PATH".to_owned(), "/usr/bin:/bin".to_owned()),
        ("HOME".to_owned(), raiz_real.clone()),
    ]
    .into_iter()
    .collect();
    let lanzadas = [
        orden(&["/usr/bin/codesign", "-dv", "--verbose=4", &binario_real]),
        orden(&[
            "/usr/sbin/spctl",
            "-a",
            "-vv",
            "-t",
            "install",
            &binario_real,
        ]),
        orden(&[&binario_real, "--version"])
            .en(&raiz_real)
            .con_entorno(entorno_version),
    ];
    let mut salidas = Vec::with_capacity(lanzadas.len());
    for peticion in &lanzadas {
        match ctx.ejecutor.ejecutar(peticion) {
            Ok(salida) => salidas.push(salida),
            Err(f) => {
                return Ok(fallo(format!(
                    "no se pudo verificar el CLI de Ollama ({})",
                    f.clase
                )));
            }
        }
    }
    let [firma, notarizacion, version] = <[_; 3]>::try_from(salidas)
        .map_err(|_| ErrorMotor::sistema("faltan salidas de la verificación"))?;
    if !firma
        .stderr
        .contains(&format!("TeamIdentifier={OLLAMA_EQUIPO}"))
    {
        return Ok(fallo(
            "la firma del CLI no pertenece al Developer ID oficial de Ollama",
        ));
    }
    let integridad = ctx
        .ejecutor
        .ejecutar(&orden(&[
            "/usr/bin/codesign",
            "--verify",
            "--strict",
            &binario_real,
        ]))
        .map_err(|f| f.como_error())?;
    if !integridad.bien() {
        return Ok(fallo(
            "la firma del CLI no verifica (binario alterado o firma rota)",
        ));
    }
    let notarizada = format!("{}{}", notarizacion.stderr, notarizacion.stdout);
    if !notarizacion.bien() || !notarizada.contains("Notarized Developer ID") {
        return Ok(fallo(
            "el CLI no tiene notarización Developer ID verificada",
        ));
    }
    let carpeta_version = posix::nombre(raiz_real.trim_end_matches('/'));
    let esperada = carpeta_version
        .strip_suffix(".incoming")
        .unwrap_or(carpeta_version)
        .trim_start_matches('v');
    let informada = format!("{}{}", version.stdout, version.stderr);
    if !version.bien() || !informa_version(&informada, esperada) {
        return Ok(fallo(format!(
            "ollama --version no informa la versión instalada {esperada}"
        )));
    }
    Ok((
        "ok".to_owned(),
        format!("CLI {esperada} firmado por {OLLAMA_EQUIPO} y notarizado"),
    ))
}

/// Lo que prueba que una versión legada viene del origen del registro.
struct Legada {
    sha: String,
    url: String,
    detalle: String,
}

/// `_comprobar_legada(...)`: carpeta real, CLI verificado y `ORIGEN.txt` del mismo repo y asset
/// que el registro.
fn comprobar_legada(
    ctx: &Contexto<'_>,
    m: &Map<String, Value>,
    nombre: &str,
    base: &str,
    version: &str,
    verificar: Verificador,
) -> Result<Legada, ErrorMotor> {
    let final_ = posix::unir(base, &[version]);
    let rechazo = |motivo: &str| ErrorMotor::sin_motor(format!("{nombre} {version}: {motivo}"));
    if !re_nombre_version().is_match(version)
        || es_enlace(&final_)
        || !posix::es_directorio(&final_)
    {
        return Err(rechazo("no es una carpeta de versión"));
    }
    let (estado, detalle) = verificar(ctx, &binario_instalado(m, &final_), &final_)?;
    if estado != "ok" {
        return Err(rechazo(&format!("no se adopta ({detalle})")));
    }
    let bytes = std::fs::read(posix::unir(&final_, &["ORIGEN.txt"]))
        .map_err(|_| rechazo("falta ORIGEN.txt; no se adopta"))?;
    let texto = String::from_utf8(bytes)
        .map_err(|_| ErrorMotor::sistema("UnicodeDecodeError: ORIGEN.txt"))?;
    let (sha, url) = validar_origen_legado(nombre, m, version, &texto)?;
    Ok(Legada { sha, url, detalle })
}

/// La versión anterior legada, si también se verifica (sin ella, la vuelta atrás responde «no
/// disponible» en vez de adoptar a ciegas).
fn anterior_legada(
    ctx: &Contexto<'_>,
    m: &Map<String, Value>,
    nombre: &str,
    base: &str,
    version: &str,
    verificar: Verificador,
) -> Result<Option<String>, ErrorMotor> {
    let anterior = posix::unir(base, &["anterior"]);
    if no_responde_enlace(ctx.rutas, &anterior) || !es_enlace(&anterior) {
        return Ok(None);
    }
    let previa = leer_enlace(&anterior)?;
    if previa == version {
        return Ok(None);
    }
    match comprobar_legada(ctx, m, nombre, base, &previa, verificar) {
        Ok(_) => Ok(Some(previa)),
        Err(ErrorMotor::SinMotor(_)) => Ok(None),
        Err(otro) => Err(otro),
    }
}

/// `adoptar_legado(ident)`: adopta la versión activa («actual») que dejó un actualizador legado y
/// que este registro no instaló, y también la anterior si cumple lo mismo. Idempotente: si la
/// activa ya es propia, devuelve `None`.
///
/// # Errors
///
/// `SinMotor` si el destino no es válido, la versión está vetada o no se puede comprobar su
/// origen; `VetosIlegibles` si los vetos no son fiables; [`ErrorMotor::Sistema`] si falla el disco.
pub fn adoptar_legado(
    ctx: &Contexto<'_>,
    reg: &Map<String, Value>,
    ident: &str,
) -> Result<Option<Map<String, Value>>, ErrorMotor> {
    let vacio = Map::new();
    let m = reg.get(ident).and_then(Value::as_object).unwrap_or(&vacio);
    let Some(verificar) = verificador_cli(ident) else {
        return Ok(None);
    };
    if super::desinstalados::quitado(m) {
        return Ok(None);
    }
    if texto_de(m, "gestion") != "registro" || texto_de(origen_de(m), "tipo") != "github-release" {
        return Ok(None);
    }
    let rutas = ctx.rutas;
    exigir_destino(rutas, reg, ident, "no adopto su árbol legado")?;
    let base = carpeta(rutas, reg, ident)?;
    let activa = posix::unir(&base, &["actual"]);
    if no_responde_enlace(rutas, &base) || no_responde_enlace(rutas, &activa) || !es_enlace(&activa)
    {
        return Ok(None);
    }
    let version = leer_enlace(&activa)?;
    if !re_nombre_version().is_match(&version) || versiones_propias(rutas, ident).contains(&version)
    {
        return Ok(None);
    }
    let nombre = m.get("nombre").and_then(Value::as_str).unwrap_or(ident);
    if vetada(
        rutas,
        reg,
        &version,
        &versiones_malas(rutas, ident)?,
        Some(ident),
    )? {
        return Err(ErrorMotor::sin_motor(format!(
            "{nombre} {version}: está vetada; no se adopta como instalación"
        )));
    }
    let legada = comprobar_legada(ctx, m, nombre, &base, &version, verificar)?;
    let previas: Vec<String> = anterior_legada(ctx, m, nombre, &base, &version, verificar)?
        .into_iter()
        .collect();
    let prueba = format!(
        "adoptada del actualizador legado: {}; origen en ORIGEN.txt",
        legada.detalle
    );
    let ruta_inst = ruta_instalados(rutas);
    let mut inst = match util::leer_json(Path::new(&ruta_inst)) {
        Some(Value::Object(datos)) => datos,
        _ => Map::new(),
    };
    let mut fila = inst
        .get(ident)
        .and_then(Value::as_object)
        .cloned()
        .unwrap_or_default();
    let mut propias: Vec<Value> =
        fila.get("versiones")
            .and_then(Value::as_array)
            .map_or_else(Vec::new, |l| {
                l.iter()
                    .filter(|v| {
                        v.as_str()
                            .is_none_or(|v| v != version && !previas.iter().any(|p| p == v))
                    })
                    .cloned()
                    .collect()
            });
    propias.extend(previas.iter().cloned().map(Value::String));
    propias.push(Value::String(version.clone()));
    for (clave, valor) in [
        ("version", Value::from(version.as_str())),
        ("sha256", Value::from(legada.sha)),
        ("fecha", Value::from(super::fecha_utc())),
        ("origen", Value::from(legada.url)),
        ("prueba", Value::from(prueba.as_str())),
        ("versiones", Value::Array(propias)),
    ] {
        fila.insert(clave.to_owned(), valor);
    }
    inst.insert(ident.to_owned(), Value::Object(fila));
    {
        let _candado = Cerrojo::tomar(Path::new(&ruta_candado_vetos(rutas)))
            .map_err(|e| ErrorMotor::sin_motor(e.to_string()))?;
        asegurar_vetos(rutas)?;
        util::guardar_json(Path::new(&ruta_inst), &Value::Object(inst), None)
            .map_err(|e| ErrorMotor::sin_motor(e.to_string()))?;
    }
    let mut adoptada = Map::new();
    adoptada.insert("version".to_owned(), Value::from(version));
    adoptada.insert(
        "ruta".to_owned(),
        Value::from(binario_instalado(m, &posix::unir(&base, &["actual"]))),
    );
    adoptada.insert("detalle".to_owned(), Value::from(prueba));
    Ok(Some(adoptada))
}

/// `adoptar_legados()`: adopta las instalaciones legadas de los motores que lo necesiten y
/// devuelve los avisos de la pasada. Un motor que aún no se puede adoptar no detiene a los demás.
///
/// # Errors
///
/// Los de [`adoptar_legado`] que no son de dominio ni de disco (en el original tampoco se
/// capturan).
pub fn adoptar_legados(
    ctx: &Contexto<'_>,
    reg: &Map<String, Value>,
) -> Result<Vec<String>, ErrorMotor> {
    let mut avisos = Vec::new();
    for ident in LEGADOS {
        match adoptar_legado(ctx, reg, ident) {
            Ok(Some(adoptada)) => avisos.push(format!(
                "{ident} {}: adoptada como instalación del registro",
                texto_de(&adoptada, "version")
            )),
            Ok(None) => {}
            Err(
                error @ (ErrorMotor::SinMotor(_)
                | ErrorMotor::Aplazada(_)
                | ErrorMotor::VetosIlegibles(_)),
            ) => avisos.push(format!("{ident}: no se adopta todavía ({error})")),
            Err(ErrorMotor::Sistema(causa)) if causa.starts_with("OSError") => {
                avisos.push(format!("{ident}: no se adopta todavía ({causa})"));
            }
            Err(otro) => return Err(otro),
        }
    }
    Ok(avisos)
}

#[cfg(test)]
mod tests {
    use super::informa_version;

    #[test]
    fn la_version_informada_es_exacta() {
        assert!(informa_version("client version is 0.9.0\n", "0.9.0"));
        assert!(!informa_version("client version is 0.9.01", "0.9.0"));
        assert!(!informa_version("client version is 0.9.0.1", "0.9.0"));
        assert!(informa_version(
            "version is 0.9.0a version is 0.9.0",
            "0.9.0"
        ));
    }
}
