//! `nanoattention-actualizar`: mantenedor del motor `nanoattention` (`justrach/nanoattention`,
//! binario `nano`). Instala la revisión fijada (etiqueta anotada, objeto y commit exactos),
//! aplica el parche Metal Qwen3.5, compila con Zig 0.17.0 y Lean 4.35.0, crea el entorno aislado
//! de Transformers 5.27.0 con cierre SHA-256, cambia `actual`/`anterior` atómicamente y permite
//! volver y validar.

use std::fs::{self, File};
use std::io::{self, Read as _, Write as _};
use std::os::unix::fs::{DirBuilderExt as _, MetadataExt as _, symlink};
use std::path::{Path, PathBuf};
use std::process::{Command, ExitCode, Stdio};
use std::time::Duration;

use brida_nucleo::montajes::{self, EstadoRuta};
use brida_nucleo::motores::entorno_python::{PYTHON_ENTORNOS, python_gestionado};
use brida_nucleo::motores::externo::EjecutorReal;
use brida_nucleo::motores::instalar::{Contexto as ContextoMotor, Plataforma};
use brida_nucleo::motores::red::RedReal;
use brida_nucleo::motores::{desinstalados, procedencia};
use brida_nucleo::util::es_ejecutable;
use brida_nucleo::{Entorno, RutasBrida, escribir_privado};
use serde_json::Value;

use crate::Fila;
use crate::casa::{codigo_de, home_crudo};
use crate::harness::corre;
use crate::nanoattention_toolchain::{
    FalloCerrojo, LEAN_TOOLCHAIN, LEAN_VERSION, ZIG_VERSION, dirname_posix,
    instalar_desde_actualizador, sha256_archivo, tomar_cerrojo_nanoattention,
};

/// Filas de la tabla de órdenes de este grupo.
pub(crate) const FILAS: &[Fila] = &[("nanoattention-actualizar", None, ejecutar)];

const ETIQUETA: &str = "v0.3.75";
const OBJETO_ETIQUETA: &str = "9c54a162fc95bd062d30fd60ff0f880ed728a9fa";
const COMMIT: &str = "3177694056381261e505c0d22058c545f5eae271";
const VERSION: &str = "v0.3.75-31776940";
const REPO: &str = "https://github.com/justrach/nanoattention.git";
const TRANSFORMERS_VERSION: &str = "5.27.0";
const SIN_HERRAMIENTAS_APPLE: &str =
    "nanoattention necesita las herramientas de desarrollo de Apple y este Mac no las tiene";
const BANCO: &str = "qwen35-numpy-float64-v0.3.75";
const PLAZO_CANDADO: Duration = Duration::from_mins(15);
const PLAZO_VERSION: Duration = Duration::from_secs(20);
const USO: &str = "uso: nanoattention-actualizar --estado | --instalar [--forzar] | --volver | --validar --checkpoint <ruta>";

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum ModoInstalacion {
    Normal,
    Forzar,
}

#[derive(Debug, PartialEq, Eq)]
enum Accion {
    Estado,
    Instalar(ModoInstalacion),
    Volver,
    Validar { checkpoint: String },
}

#[derive(Debug, Clone)]
struct Contexto {
    raiz: PathBuf,
    runtimes: PathBuf,
    zig: PathBuf,
    elan_home: PathBuf,
    lean_bin: PathBuf,
    zig_cache: PathBuf,
    /// `NANOATTENTION_PYTHON`; sin ella, el entorno se crea con el Python gestionado de Brida.
    python_elegido: Option<String>,
    transformers_lock: Option<PathBuf>,
    paridad_script: Option<PathBuf>,
}

struct LimpiezaInstalacion {
    trabajo: PathBuf,
    tmp: PathBuf,
}

impl Drop for LimpiezaInstalacion {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.trabajo);
        let _ = fs::remove_dir(&self.tmp);
    }
}

fn ejecutar(argumentos: &[String]) -> ExitCode {
    let Some(accion) = analizar_argumentos(argumentos) else {
        let _ = writeln!(io::stderr().lock(), "{USO}");
        return ExitCode::from(2);
    };
    let Some(ctx) = construir_contexto() else {
        let _ = writeln!(
            io::stderr().lock(),
            "la raíz de runtimes dedicados de Brida no está disponible (sin resolver, en red o sin responder): no hago nada"
        );
        return ExitCode::from(75);
    };

    if accion == Accion::Estado && !ctx.raiz.is_dir() {
        imprimir_estado(&ctx);
        return ExitCode::SUCCESS;
    }

    let _cerrojo = match tomar_cerrojo_nanoattention(&ctx.runtimes, PLAZO_CANDADO) {
        Ok(c) => c,
        Err(FalloCerrojo::Ocupado(ruta)) => {
            let _ = writeln!(
                io::stderr().lock(),
                "lockf: {}: already locked",
                ruta.display()
            );
            return ExitCode::from(75);
        }
        Err(FalloCerrojo::Sistema(msg)) => {
            let _ = writeln!(io::stderr().lock(), "{msg}");
            return ExitCode::FAILURE;
        }
    };

    if recuperar_vuelta(&ctx).is_err() {
        return ExitCode::FAILURE;
    }

    match accion {
        Accion::Estado => {
            imprimir_estado(&ctx);
            ExitCode::SUCCESS
        }
        Accion::Volver => {
            if volver(&ctx).is_ok() {
                ExitCode::SUCCESS
            } else {
                ExitCode::FAILURE
            }
        }
        Accion::Validar { checkpoint } => validar(&ctx, &checkpoint),
        Accion::Instalar(modo) => {
            if let Some(motivo) = frenado(&ctx) {
                let _ = writeln!(io::stdout().lock(), "{motivo}");
                return ExitCode::SUCCESS;
            }
            if instalar(&ctx, modo).is_ok() {
                ExitCode::SUCCESS
            } else {
                ExitCode::FAILURE
            }
        }
    }
}

fn analizar_argumentos(args: &[String]) -> Option<Accion> {
    match args {
        [a] if a == "--estado" => Some(Accion::Estado),
        [a] if a == "--volver" => Some(Accion::Volver),
        [a] if a == "--instalar" => Some(Accion::Instalar(ModoInstalacion::Normal)),
        [a, b] if a == "--instalar" && b == "--forzar" => {
            Some(Accion::Instalar(ModoInstalacion::Forzar))
        }
        [a, b, c] if a == "--validar" && b == "--checkpoint" && !c.is_empty() => {
            Some(Accion::Validar {
                checkpoint: c.clone(),
            })
        }
        _ => None,
    }
}

fn construir_contexto() -> Option<Contexto> {
    let (raiz, runtimes) = resolver_raices()?;
    let elan_home = runtimes.join("lean/elan");
    let lean_bin = elan_home
        .join("toolchains")
        .join(LEAN_TOOLCHAIN)
        .join("bin");
    let zig = runtimes.join("zig").join(ZIG_VERSION).join("zig");
    let zig_cache = runtimes.join("zig/cache-global");
    let python_elegido = std::env::var("NANOATTENTION_PYTHON")
        .ok()
        .filter(|v| !v.is_empty());
    let transformers_lock = buscar_archivo_backend(&format!(
        "gestor_modelos/datos/nanoattention-transformers-{TRANSFORMERS_VERSION}.txt"
    ));
    let paridad_script = buscar_archivo_backend("gestor_modelos/nanoattention_paridad.py");
    Some(Contexto {
        raiz,
        runtimes,
        zig,
        elan_home,
        lean_bin,
        zig_cache,
        python_elegido,
        transformers_lock,
        paridad_script,
    })
}

/// Por qué no se instala: la persona desinstaló este motor o la versión en uso es suya.
fn frenado(ctx: &Contexto) -> Option<String> {
    let entorno = Entorno::del_proceso().ok()?;
    let lib = crate::paquete::lib_brida(&entorno);
    let rutas = RutasBrida::resolver(&entorno.con_backend(lib)).ok()?;
    let ident = "nanoattention";
    desinstalados::frenado(&rutas, ident, ident)
        .or_else(|| procedencia::motivo(&rutas, ident, &ctx.raiz, ident, &[]))
        .or_else(|| {
            let carpeta = ctx.raiz.join("versiones").join(VERSION);
            procedencia::motivo_carpeta(&rutas, ident, &carpeta)
        })
}

fn resolver_raices() -> Option<(PathBuf, PathBuf)> {
    if let Some(raiz_env) = std::env::var("NANOATTENTION_RAIZ")
        .ok()
        .filter(|v| !v.is_empty())
    {
        let runtimes = dirname_posix(&raiz_env);
        return Some((PathBuf::from(raiz_env), PathBuf::from(runtimes)));
    }
    let entorno = Entorno::del_proceso().ok()?;
    let lib = crate::paquete::lib_brida(&entorno);
    let rutas = RutasBrida::resolver(&entorno.con_backend(lib)).ok()?;
    let candidata = rutas.runtimes_dedicados();
    let (estado, real) = montajes::real_de_la_ruta(
        candidata,
        rutas.entorno().home_para_expandir(),
        rutas.entorno().cwd(),
    );
    if estado == EstadoRuta::Inaccesible
        || montajes::en_volumen_de_red(real.as_deref().unwrap_or(candidata))
    {
        return None;
    }
    let padre = candidata.strip_suffix("/runtimes").unwrap_or(candidata);
    if !Path::new(padre).is_dir() {
        return None;
    }
    let runtimes = PathBuf::from(candidata);
    let raiz = runtimes.join("nanoattention");
    Some((raiz, runtimes))
}

fn buscar_archivo_backend(relativa: &str) -> Option<PathBuf> {
    let mut bases: Vec<PathBuf> = Vec::new();
    for var in ["BRIDA_BACKEND", "GESTOR_LIB"] {
        if let Some(v) = std::env::var_os(var).filter(|s| !s.is_empty()) {
            bases.push(PathBuf::from(v));
        }
    }
    if let Ok(exe) = std::env::current_exe().and_then(fs::canonicalize)
        && let Some(contents) = exe.parent().and_then(Path::parent)
    {
        bases.push(contents.join("Resources/backend"));
        bases.push(contents.to_path_buf());
    }
    #[cfg(debug_assertions)]
    {
        bases.push(PathBuf::from(concat!(env!("CARGO_MANIFEST_DIR"), "/../..")));
    }
    bases.push(home_crudo().join(".local/lib"));
    bases
        .into_iter()
        .map(|b| b.join(relativa))
        .find(|p| p.is_file())
}

fn es_enlace(ruta: &Path) -> bool {
    fs::symlink_metadata(ruta).is_ok_and(|m| m.file_type().is_symlink())
}

fn leer_enlace(ruta: &Path) -> Option<String> {
    fs::read_link(ruta)
        .ok()
        .map(|p| p.to_string_lossy().into_owned())
}

fn contiene_linea_exacta(ruta: &Path, esperada: &str) -> bool {
    fs::read_to_string(ruta).is_ok_and(|t| t.lines().any(|ln| ln == esperada))
}

fn tiene_commit_valido(ruta: &Path) -> bool {
    fs::read_to_string(ruta).is_ok_and(|t| {
        t.lines().any(|ln| {
            ln.strip_prefix("commit: ")
                .is_some_and(|hex| hex.len() == 40 && hex.bytes().all(es_hex_min))
        })
    })
}

fn tiene_transformers_valido(ruta: &Path) -> bool {
    let prefijo = format!("transformers: {TRANSFORMERS_VERSION} (requirements sha256 ");
    fs::read_to_string(ruta).is_ok_and(|t| {
        t.lines().any(|ln| {
            ln.strip_prefix(&prefijo)
                .and_then(|r| r.strip_suffix(')'))
                .is_some_and(|hex| hex.len() == 64 && hex.bytes().all(es_hex_min))
        })
    })
}

fn es_hex_min(b: u8) -> bool {
    matches!(b, b'0'..=b'9' | b'a'..=b'f')
}

fn instalada(ctx: &Contexto) -> bool {
    let base = ctx.raiz.join("versiones").join(VERSION);
    let marca = fs::read_to_string(base.join(".venv/.brida-transformers-version")).ok();
    let origen = base.join("ORIGEN.txt");
    es_ejecutable(&base.join("zig-out/bin/nano"))
        && es_ejecutable(&base.join(".venv/bin/python"))
        && marca.as_deref().map(str::trim_end) == Some(TRANSFORMERS_VERSION)
        && contiene_linea_exacta(&origen, &format!("commit: {COMMIT}"))
        && tiene_transformers_valido(&origen)
}

/// Cambia el enlace con un único `rename`: nunca hay un instante sin él.
fn enlace_atomico(destino: &Path, objetivo: &str) -> io::Result<()> {
    let nombre = destino
        .file_name()
        .and_then(|n| n.to_str())
        .ok_or_else(|| io::Error::other("destino sin nombre"))?;
    let padre = destino
        .parent()
        .ok_or_else(|| io::Error::other("destino sin padre"))?;
    let temporal = padre.join(format!("{nombre}.tmp.{}", std::process::id()));
    let _ = fs::remove_file(&temporal);
    symlink(objetivo, &temporal)?;
    if let Err(error) = fs::rename(&temporal, destino) {
        let _ = fs::remove_file(&temporal);
        return Err(error);
    }
    Ok(())
}

fn activar(ctx: &Contexto) -> io::Result<()> {
    let destino = format!("versiones/{VERSION}");
    let actual = ctx.raiz.join("actual");
    let previa = if es_enlace(&actual) {
        leer_enlace(&actual)
    } else {
        None
    };
    if let Some(prev) = previa
        && !prev.is_empty()
        && prev != destino
    {
        enlace_atomico(&ctx.raiz.join("anterior"), &prev)?;
    }
    enlace_atomico(&actual, &destino)?;
    let _ = fs::remove_file(ctx.raiz.join(".volver"));
    Ok(())
}

fn ruta_version_valida(ctx: &Contexto, ruta: &str) -> bool {
    let Some(nombre) = ruta.strip_prefix("versiones/") else {
        return false;
    };
    if nombre.is_empty() || nombre.contains("..") || nombre.contains('/') {
        return false;
    }
    let dir_versiones = ctx.raiz.join("versiones");
    let dir_objetivo = ctx.raiz.join(ruta);
    !es_enlace(&dir_versiones)
        && !es_enlace(&dir_objetivo)
        && es_ejecutable(&dir_objetivo.join("zig-out/bin/nano"))
        && tiene_commit_valido(&dir_objetivo.join("ORIGEN.txt"))
}

fn validada(ctx: &Contexto) -> bool {
    let marca = ctx.raiz.join(".validado.json");
    let actual = ctx.raiz.join("actual");
    if !marca.is_file() || !es_enlace(&actual) {
        return false;
    }
    let Some(activo) = leer_enlace(&actual) else {
        return false;
    };
    if !ruta_version_valida(ctx, &activo) {
        return false;
    }
    let binario = ctx.raiz.join(&activo).join("zig-out/bin/nano");
    let Ok(sha) = sha256_archivo(&binario) else {
        return false;
    };
    let Ok(texto) = fs::read_to_string(&marca) else {
        return false;
    };
    let Ok(Value::Object(d)) = serde_json::from_str::<Value>(&texto) else {
        return false;
    };
    let metrica_ok = |clave: &str| {
        d.get(clave)
            .and_then(|v| match v {
                Value::Number(n) => n.as_f64(),
                _ => None,
            })
            .is_some_and(|v| v.is_finite() && (0.0..1e-3).contains(&v))
    };
    let prompts_ok = d
        .get("cantidad_prompts")
        .and_then(|v| match v {
            Value::Number(n) => n.as_i64(),
            _ => None,
        })
        .is_some_and(|n| n >= 3);
    let temp_ok = d.get("temperatura").is_some_and(|v| match v {
        Value::Number(n) => n.as_i64() == Some(0) || n.as_f64() == Some(0.0),
        _ => false,
    });
    d.get("commit").and_then(Value::as_str) == Some(COMMIT)
        && d.get("binario_sha256").and_then(Value::as_str) == Some(sha.as_str())
        && d.get("banco").and_then(Value::as_str) == Some(BANCO)
        && d.get("tokens_identicos") == Some(&Value::Bool(true))
        && prompts_ok
        && metrica_ok("logits_max_abs")
        && metrica_ok("ocultos_max_abs")
        && metrica_ok("feed_1_4_logits_max_abs")
        && metrica_ok("feed_1_4_ocultos_max_abs")
        && temp_ok
}

fn escribir_vuelta(
    ctx: &Contexto,
    estado: &str,
    destino_actual: &str,
    destino_anterior: &str,
) -> Result<(), ()> {
    let contenido =
        format!("estado={estado}\nactual={destino_actual}\nanterior={destino_anterior}\n");
    escribir_privado(&ctx.raiz.join(".volver"), contenido.as_bytes()).map_err(|error| {
        let _ = writeln!(
            io::stderr().lock(),
            "no pude escribir la marca de vuelta atrás: {error}"
        );
    })
}

fn leer_clave_volver(texto: &str, clave: &str) -> String {
    let prefijo = format!("{clave}=");
    texto
        .lines()
        .filter_map(|ln| ln.strip_prefix(&prefijo))
        .collect::<Vec<_>>()
        .join("\n")
}

fn recuperar_vuelta(ctx: &Contexto) -> Result<(), ()> {
    let marca = ctx.raiz.join(".volver");
    if !marca.is_file() {
        return Ok(());
    }
    let contenido = fs::read_to_string(&marca).unwrap_or_default();
    let estado = leer_clave_volver(&contenido, "estado");
    if estado != "pendiente" && estado != "completada" {
        let _ = writeln!(
            io::stderr().lock(),
            "la marca de vuelta atrás está dañada; no cambio los enlaces"
        );
        return Err(());
    }
    if estado != "pendiente" {
        return Ok(());
    }
    let destino_actual = leer_clave_volver(&contenido, "actual");
    let destino_anterior = leer_clave_volver(&contenido, "anterior");
    if !ruta_version_valida(ctx, &destino_actual) {
        let _ = writeln!(
            io::stderr().lock(),
            "la vuelta atrás pendiente apunta a una versión incompleta; no cambio los enlaces"
        );
        return Err(());
    }
    if destino_anterior != "ninguna" && !ruta_version_valida(ctx, &destino_anterior) {
        let _ = writeln!(
            io::stderr().lock(),
            "la vuelta atrás pendiente no conserva una versión anterior válida; no cambio los enlaces"
        );
        return Err(());
    }
    if enlace_atomico(&ctx.raiz.join("actual"), &destino_actual).is_err() {
        return Err(());
    }
    if destino_anterior == "ninguna" {
        let _ = fs::remove_file(ctx.raiz.join("anterior"));
    } else if enlace_atomico(&ctx.raiz.join("anterior"), &destino_anterior).is_err() {
        return Err(());
    }
    escribir_vuelta(ctx, "completada", &destino_actual, &destino_anterior)
}

fn zig_listo(ctx: &Contexto) -> bool {
    if !es_ejecutable(&ctx.zig) {
        return false;
    }
    let mut cmd = Command::new(&ctx.zig);
    cmd.arg("version");
    corre(cmd, PLAZO_VERSION).is_ok_and(|res| res.stdout.trim() == ZIG_VERSION)
}

fn lean_listo(ctx: &Contexto) -> bool {
    if !es_ejecutable(&ctx.lean_bin.join("lake")) {
        return false;
    }
    let mut cmd = Command::new(ctx.lean_bin.join("lean"));
    cmd.arg("--version");
    corre(cmd, PLAZO_VERSION)
        .is_ok_and(|res| res.codigo == Some(0) && res.stdout.contains(LEAN_VERSION))
}

fn toolchain_listo(ctx: &Contexto) -> bool {
    zig_listo(ctx) && lean_listo(ctx)
}

fn avisa_toolchain_faltante(ctx: &Contexto) {
    let mut stderr = io::stderr().lock();
    if !zig_listo(ctx) {
        let _ = writeln!(
            stderr,
            "falta Zig {ZIG_VERSION} en {}; instálalo con nanoattention-toolchain --instalar",
            ctx.zig.display()
        );
    }
    if !lean_listo(ctx) {
        let _ = writeln!(
            stderr,
            "falta el toolchain Lean {LEAN_VERSION} en {}; instálalo con nanoattention-toolchain --instalar",
            ctx.lean_bin.display()
        );
    }
}

fn autoinstala_toolchain(ctx: &Contexto) -> Result<(), ()> {
    let _ = writeln!(
        io::stdout().lock(),
        "falta el toolchain de compilación (Zig {ZIG_VERSION}, Lean {LEAN_VERSION}); lo instalo solo con nanoattention-toolchain --instalar"
    );
    let base = ctx.runtimes.to_string_lossy();
    if let Err(rc) = instalar_desde_actualizador(&base) {
        let mut stderr = io::stderr().lock();
        let _ = writeln!(
            stderr,
            "nanoattention-toolchain falló al instalar el toolchain (rc {rc}): nanoattention queda sin instalar."
        );
        let _ = writeln!(
            stderr,
            "corrige la causa indicada arriba y repite nanoattention-actualizar --instalar"
        );
        return Err(());
    }
    Ok(())
}

fn volver(ctx: &Contexto) -> Result<(), ()> {
    let anterior = ctx.raiz.join("anterior");
    if !es_enlace(&anterior) {
        let _ = writeln!(io::stderr().lock(), "no hay versión anterior guardada");
        return Err(());
    }
    let destino = leer_enlace(&anterior).unwrap_or_default();
    if destino.contains("..")
        || destino
            .strip_prefix("versiones/")
            .is_some_and(|r| r.contains('/'))
    {
        let _ = writeln!(
            io::stderr().lock(),
            "la versión anterior no es un nombre de versión simple"
        );
        return Err(());
    }
    if destino.strip_prefix("versiones/").is_none_or(str::is_empty) {
        let _ = writeln!(
            io::stderr().lock(),
            "la versión anterior no tiene una ruta de versión válida"
        );
        return Err(());
    }
    let dir_destino = ctx.raiz.join(&destino);
    if dir_destino.is_dir()
        && !es_enlace(&ctx.raiz.join("versiones"))
        && !es_enlace(&dir_destino)
        && !tiene_commit_valido(&dir_destino.join("ORIGEN.txt"))
    {
        let _ = writeln!(
            io::stderr().lock(),
            "la versión anterior carece de un ORIGEN.txt válido"
        );
        return Err(());
    }
    if !ruta_version_valida(ctx, &destino) {
        let _ = writeln!(
            io::stderr().lock(),
            "la versión anterior ({destino}) no está instalada completa"
        );
        return Err(());
    }
    let activa = leer_enlace(&ctx.raiz.join("actual")).unwrap_or_default();
    if activa == destino {
        let _ = writeln!(
            io::stderr().lock(),
            "la versión anterior ({destino}) ya es la activa"
        );
        return Err(());
    }
    if !activa.is_empty() && !ruta_version_valida(ctx, &activa) {
        let _ = writeln!(
            io::stderr().lock(),
            "la versión activa ({activa}) no está instalada completa; no hago la vuelta atrás"
        );
        return Err(());
    }
    if !toolchain_listo(ctx) {
        avisa_toolchain_faltante(ctx);
        return Err(());
    }
    let destino_anterior = if activa.is_empty() {
        "ninguna"
    } else {
        activa.as_str()
    };
    escribir_vuelta(ctx, "pendiente", &destino, destino_anterior)?;
    if enlace_atomico(&ctx.raiz.join("actual"), &destino).is_err() {
        return Err(());
    }
    if activa.is_empty() {
        let _ = fs::remove_file(&anterior);
    } else if enlace_atomico(&anterior, &activa).is_err() {
        return Err(());
    }
    escribir_vuelta(ctx, "completada", &destino, destino_anterior)?;
    let mut stdout = io::stdout().lock();
    let _ = writeln!(stdout, "activa: {destino}");
    let _ = writeln!(
        stdout,
        "aviso: el lanzador solo la arranca si .validado.json corresponde a ella, y --instalar no volverá a la fijada sin --forzar"
    );
    Ok(())
}

fn imprimir_estado(ctx: &Contexto) {
    let mut stdout = io::stdout().lock();
    for (enlace, etiqueta) in [("actual", "activa"), ("anterior", "anterior")] {
        let ruta = ctx.raiz.join(enlace);
        let nombre = if es_enlace(&ruta) {
            leer_enlace(&ruta).unwrap_or_else(|| "ninguna".to_owned())
        } else {
            "ninguna".to_owned()
        };
        let _ = writeln!(stdout, "{etiqueta}: {nombre}");
    }
    if instalada(ctx) {
        let _ = writeln!(stdout, "instalada: sí ({ETIQUETA}, commit {COMMIT})");
    } else {
        let _ = writeln!(stdout, "instalada: no");
    }
    if ctx.raiz.join(".volver").is_file() {
        let _ = writeln!(stdout, "vuelta_atras: sí");
    } else {
        let _ = writeln!(stdout, "vuelta_atras: no");
    }
    if validada(ctx) {
        let _ = writeln!(
            stdout,
            "validada: sí (3 o más prompts, logits < 1e-3 y tokens idénticos)"
        );
    } else {
        let _ = writeln!(
            stdout,
            "validada: no (falta una marca íntegra del banco de paridad)"
        );
    }
}

fn origen_herramienta(carpeta: &Path) -> String {
    match fs::read_to_string(carpeta.join("BRIDA-SHA256")) {
        Ok(texto) => format!("tarball verificado, sha256 {}", texto.trim_end()),
        Err(_) => "instalado fuera de nanoattention-toolchain, sha256 del tarball sin registrar"
            .to_owned(),
    }
}

fn preparar_fuente_qwen35(ruta: &Path) -> Result<(), ()> {
    let resultado = (|| -> Result<(), &'static str> {
        let contenido = fs::read_to_string(ruta)
            .map_err(|_| "no pude leer src/mega/gpu.zig para incorporar los kernels Qwen3.5")?;
        let inicio = contenido
            .find("pub const lfm_source =")
            .ok_or("el cierre de lfm_source no coincide con nanoattention v0.3.75")?;
        let fin = contenido[inicio..]
            .find(';')
            .map(|o| inicio + o)
            .ok_or("el cierre de lfm_source no coincide con nanoattention v0.3.75")?;
        let segmento = &contenido[inicio..fin];
        if segmento.contains("@embedFile(\"qwen4.metal\")")
            && segmento.contains("@embedFile(\"m1_opt.metal\")")
        {
            return Err("los kernels Qwen3.5 ya están incorporados");
        }
        let aguja = "@embedFile(\"exact2.metal\")";
        if segmento.matches(aguja).count() != 1 {
            return Err("el cierre de lfm_source no coincide con nanoattention v0.3.75");
        }
        let agregado =
            r#" ++ "\n" ++ @embedFile("qwen4.metal") ++ "\n" ++ @embedFile("m1_opt.metal")"#;
        let reemplazo = format!("{aguja}{agregado}");
        let segmento_nuevo = segmento.replacen(aguja, &reemplazo, 1);
        let nuevo = format!(
            "{}{segmento_nuevo}{}",
            &contenido[..inicio],
            &contenido[fin..]
        );
        fs::write(ruta, nuevo).map_err(|_| "no pude guardar src/mega/gpu.zig")
    })();
    if let Err(detalle) = resultado {
        let mut stderr = io::stderr().lock();
        let _ = writeln!(stderr, "{detalle}");
        let _ = writeln!(
            stderr,
            "no pude incorporar los kernels Metal Qwen3.5 requeridos por el checkpoint"
        );
        return Err(());
    }
    Ok(())
}

fn mismo_archivo(a: &Path, b: &Path) -> bool {
    let (Ok(ma), Ok(mb)) = (fs::metadata(a), fs::metadata(b)) else {
        return false;
    };
    ma.dev() == mb.dev() && ma.ino() == mb.ino()
}

fn ejecutable_en_path(programa: &str) -> bool {
    if programa.contains('/') {
        return es_ejecutable(Path::new(programa));
    }
    std::env::var_os("PATH").is_some_and(|rutas| {
        std::env::split_paths(&rutas).any(|dir| es_ejecutable(&dir.join(programa)))
    })
}

fn crear_trabajo(tmp: &Path) -> io::Result<PathBuf> {
    let mut bytes = [0_u8; 6];
    for _ in 0..32 {
        if let Ok(mut fuente) = File::open("/dev/urandom") {
            let _ = fuente.read_exact(&mut bytes);
        }
        let sufijo: String = bytes
            .iter()
            .map(|b| char::from(b"abcdefghijklmnopqrstuvwxyz0123456789"[usize::from(*b) % 36]))
            .collect();
        let candidata = tmp.join(format!("instalacion.{sufijo}"));
        match fs::DirBuilder::new().mode(0o700).create(&candidata) {
            Ok(()) => return Ok(candidata),
            Err(error) if error.kind() == io::ErrorKind::AlreadyExists => {}
            Err(error) => return Err(error),
        }
    }
    Err(io::Error::new(
        io::ErrorKind::AlreadyExists,
        "no pude crear carpeta temporal de instalación",
    ))
}

fn git_rev_parse(fuente: &Path, referencia: &str) -> Option<String> {
    let salida = Command::new("git")
        .arg("-C")
        .arg(fuente)
        .args(["rev-parse", referencia])
        .output()
        .ok()?;
    salida
        .status
        .success()
        .then(|| String::from_utf8_lossy(&salida.stdout).trim().to_owned())
}

fn instalar(ctx: &Contexto, modo: ModoInstalacion) -> Result<(), ()> {
    let destino_rel = format!("versiones/{VERSION}");
    let marca_volver = ctx.raiz.join(".volver");
    if marca_volver.is_file() && modo != ModoInstalacion::Forzar {
        let activa = leer_enlace(&ctx.raiz.join("actual")).unwrap_or_default();
        if activa != destino_rel {
            let _ = writeln!(
                io::stderr().lock(),
                "hay una vuelta atrás activa; usa --instalar --forzar para reactivar la revisión fijada {VERSION}"
            );
            return Err(());
        }
        let _ = fs::remove_file(&marca_volver);
    }

    let carpeta_version = ctx.raiz.join(&destino_rel);
    if instalada(ctx) {
        let _ = writeln!(
            io::stdout().lock(),
            "ya instalada: {}",
            carpeta_version.display()
        );
        return activar(ctx).map_err(|_| ());
    }

    let python_entorno = asegurar_prerrequisitos(ctx, &carpeta_version)?;
    let Some(transformers_lock) = ctx
        .transformers_lock
        .as_ref()
        .filter(|p| File::open(p).is_ok())
    else {
        return Err(());
    };

    let dir_versiones = ctx.raiz.join("versiones");
    let dir_tmp = ctx.raiz.join("tmp");
    if fs::create_dir_all(&dir_versiones).is_err() || fs::create_dir_all(&dir_tmp).is_err() {
        let _ = writeln!(
            io::stderr().lock(),
            "no pude preparar las carpetas de instalación en {}",
            ctx.raiz.display()
        );
        return Err(());
    }
    let Ok(trabajo) = crear_trabajo(&dir_tmp) else {
        let _ = writeln!(
            io::stderr().lock(),
            "no pude crear carpeta temporal en {}",
            dir_tmp.display()
        );
        return Err(());
    };
    let _limpieza = LimpiezaInstalacion {
        trabajo: trabajo.clone(),
        tmp: dir_tmp,
    };
    let fuente = trabajo.join("fuente");
    clonar_y_verificar_fuente(&fuente)?;
    preparar_fuente_qwen35(&fuente.join("src/mega/gpu.zig"))?;
    compilar_y_registrar_origen(ctx, &fuente, transformers_lock)?;
    publicar_version(
        ctx,
        &trabajo,
        &fuente,
        &carpeta_version,
        transformers_lock,
        &python_entorno,
    )?;
    let _ = writeln!(
        io::stdout().lock(),
        "instalada: {}",
        carpeta_version.display()
    );
    Ok(())
}

/// Comprueba lo que hace falta para compilar y devuelve el Python con el que se crea el entorno.
fn asegurar_prerrequisitos(ctx: &Contexto, carpeta_version: &Path) -> Result<String, ()> {
    if !Plataforma::actual().herramientas_apple {
        let _ = writeln!(io::stderr().lock(), "{SIN_HERRAMIENTAS_APPLE}");
        return Err(());
    }
    if !toolchain_listo(ctx) {
        autoinstala_toolchain(ctx)?;
        if !toolchain_listo(ctx) {
            avisa_toolchain_faltante(ctx);
            let _ = writeln!(
                io::stderr().lock(),
                "el toolchain instalado no responde con la versión esperada; nanoattention queda sin instalar"
            );
            return Err(());
        }
    }
    if ctx
        .transformers_lock
        .as_ref()
        .is_none_or(|p| File::open(p).is_err())
    {
        let _ = writeln!(
            io::stderr().lock(),
            "no encuentro el cierre con hashes de Transformers {TRANSFORMERS_VERSION} junto al backend de Brida"
        );
        return Err(());
    }
    let python_entorno = python_del_entorno(ctx).map_err(|motivo| {
        let _ = writeln!(
            io::stderr().lock(),
            "{motivo}\nfalta Python 3.12 para crear el entorno aislado de Transformers"
        );
    })?;
    for enlace in ["actual", "anterior"] {
        if carpeta_version.exists() && mismo_archivo(&ctx.raiz.join(enlace), carpeta_version) {
            let _ = writeln!(
                io::stderr().lock(),
                "la versión {VERSION} está referenciada por {enlace}; no la reemplazo"
            );
            return Err(());
        }
    }
    Ok(python_entorno)
}

fn clonar_y_verificar_fuente(fuente: &Path) -> Result<(), ()> {
    let clon = Command::new("git")
        .args(["clone", "--quiet", REPO])
        .arg(fuente)
        .status();
    if !clon.is_ok_and(|s| s.success()) {
        return Err(());
    }
    if git_rev_parse(fuente, &format!("refs/tags/{ETIQUETA}")).as_deref() != Some(OBJETO_ETIQUETA) {
        let _ = writeln!(
            io::stderr().lock(),
            "el objeto de la etiqueta {ETIQUETA} no coincide con {OBJETO_ETIQUETA}"
        );
        return Err(());
    }
    if git_rev_parse(fuente, &format!("refs/tags/{ETIQUETA}^{{}}")).as_deref() != Some(COMMIT) {
        let _ = writeln!(
            io::stderr().lock(),
            "la etiqueta {ETIQUETA} no resuelve al commit {COMMIT}"
        );
        return Err(());
    }
    let checkout = Command::new("git")
        .arg("-C")
        .arg(fuente)
        .args(["checkout", "--quiet", "--detach", COMMIT])
        .status();
    if !checkout.is_ok_and(|s| s.success()) {
        return Err(());
    }
    if git_rev_parse(fuente, "HEAD").as_deref() != Some(COMMIT) {
        let _ = writeln!(io::stderr().lock(), "el commit no coincide con {COMMIT}");
        return Err(());
    }
    Ok(())
}

fn compilar_y_registrar_origen(
    ctx: &Contexto,
    fuente: &Path,
    transformers_lock: &Path,
) -> Result<(), ()> {
    let path_actual = std::env::var("PATH").unwrap_or_default();
    let path_compilacion = format!("{}:{path_actual}", ctx.lean_bin.display());
    let compilado = Command::new(&ctx.zig)
        .args(["build", "nano", "-Doptimize=ReleaseSafe"])
        .current_dir(fuente)
        .env("ELAN_HOME", &ctx.elan_home)
        .env("ZIG_GLOBAL_CACHE_DIR", &ctx.zig_cache)
        .env("PATH", path_compilacion)
        .status();
    if !compilado.is_ok_and(|s| s.success()) {
        return Err(());
    }
    let binario_nuevo = fuente.join("zig-out/bin/nano");
    if !es_ejecutable(&binario_nuevo) {
        let _ = writeln!(io::stderr().lock(), "la compilación no produjo nano");
        return Err(());
    }
    let _ = fs::remove_dir_all(fuente.join(".zig-cache"));
    let _ = fs::remove_dir_all(fuente.join("proofs/.lake"));

    let Ok(binario_sha256) = sha256_archivo(&binario_nuevo) else {
        return Err(());
    };
    let Ok(transformers_lock_sha256) = sha256_archivo(transformers_lock) else {
        return Err(());
    };
    let origen_zig = origen_herramienta(&ctx.runtimes.join("zig").join(ZIG_VERSION));
    let lean_carpeta = ctx.lean_bin.parent().unwrap_or(&ctx.lean_bin);
    let origen_lean = origen_herramienta(lean_carpeta);
    let origen_txt = format!(
        "repo: justrach/nanoattention (público, MIT)\n\
         etiqueta: {ETIQUETA} (objeto de etiqueta {OBJETO_ETIQUETA}, peel a commit)\n\
         commit: {COMMIT}\n\
         zig: {ZIG_VERSION} ({origen_zig})\n\
         lean: {LEAN_VERSION} (leanprover/lean4:v{LEAN_VERSION} sin elan; {origen_lean})\n\
         compilación: zig build nano -Doptimize=ReleaseSafe, en la raíz de runtimes dedicados de Brida\n\
         parche-local: qwen35-m1-metal-v1 (añade qwen4.metal y m1_opt.metal a lfm_source)\n\
         binario_sha256: {binario_sha256}\n\
         transformers: {TRANSFORMERS_VERSION} (requirements sha256 {transformers_lock_sha256})\n"
    );
    fs::write(fuente.join("ORIGEN.txt"), origen_txt).map_err(|_| ())
}

fn publicar_version(
    ctx: &Contexto,
    trabajo: &Path,
    fuente: &Path,
    carpeta_version: &Path,
    transformers_lock: &Path,
    python_entorno: &str,
) -> Result<(), ()> {
    let reemplazada = trabajo.join("reemplazada");
    if carpeta_version.exists() && fs::rename(carpeta_version, &reemplazada).is_err() {
        let _ = writeln!(
            io::stderr().lock(),
            "no puedo apartar la versión fijada anterior sin tocar su contenido"
        );
        return Err(());
    }
    if fs::rename(fuente, carpeta_version).is_err() {
        if reemplazada.exists() {
            let _ = fs::rename(&reemplazada, carpeta_version);
        }
        let _ = writeln!(
            io::stderr().lock(),
            "no puedo colocar la versión compilada en {}",
            carpeta_version.display()
        );
        return Err(());
    }
    if instalar_transformers(carpeta_version, transformers_lock, python_entorno).is_err() {
        let _ = fs::remove_dir_all(carpeta_version);
        if reemplazada.exists() {
            let _ = fs::rename(&reemplazada, carpeta_version);
        }
        let _ = writeln!(
            io::stderr().lock(),
            "falló la instalación verificada de Transformers; se conserva la versión activa anterior"
        );
        return Err(());
    }
    activar(ctx).map_err(|_| ())
}

/// El Python 3.12 con el que se crea el entorno: el elegido por el usuario o el gestionado de Brida.
fn python_del_entorno(ctx: &Contexto) -> Result<String, String> {
    if let Some(elegido) = &ctx.python_elegido {
        return if ejecutable_en_path(elegido) {
            Ok(elegido.clone())
        } else {
            Err(format!(
                "NANOATTENTION_PYTHON no se puede ejecutar: {elegido}"
            ))
        };
    }
    let entorno = Entorno::del_proceso().map_err(|e| e.to_string())?;
    let lib = crate::paquete::lib_brida(&entorno);
    let rutas = RutasBrida::resolver(&entorno.con_backend(lib)).map_err(|e| e.to_string())?;
    let motor = ContextoMotor {
        rutas: &rutas,
        red: &RedReal,
        ejecutor: &EjecutorReal,
        raiz_cache: None,
        al_progreso: None,
        plataforma: &Plataforma::actual(),
    };
    python_gestionado(&motor, PYTHON_ENTORNOS).map_err(|e| e.mensaje().to_owned())
}

fn instalar_transformers(
    carpeta_version: &Path,
    transformers_lock: &Path,
    python_entorno: &str,
) -> Result<(), ()> {
    let venv = carpeta_version.join(".venv");
    let python = venv.join("bin/python");
    if fs::symlink_metadata(&venv).is_ok() {
        let _ = fs::remove_dir_all(&venv);
        let _ = fs::remove_file(&venv);
    }

    let entorno_pip = [
        ("PIP_CONFIG_FILE", "/dev/null"),
        ("PIP_NO_CACHE_DIR", "1"),
        ("PIP_DISABLE_PIP_VERSION_CHECK", "1"),
        ("PIP_NO_INPUT", "1"),
    ];
    let creado = Command::new(python_entorno)
        .args(["-I", "-B", "-m", "venv"])
        .arg(&venv)
        .envs(entorno_pip)
        .status();
    if !creado.is_ok_and(|s| s.success()) {
        let _ = writeln!(
            io::stderr().lock(),
            "no se pudo crear el entorno virtual de nanoattention"
        );
        return Err(());
    }

    let mut pip_args: Vec<String> = vec![
        "-I".to_owned(),
        "-B".to_owned(),
        "-m".to_owned(),
        "pip".to_owned(),
        "install".to_owned(),
        "--disable-pip-version-check".to_owned(),
        "--no-input".to_owned(),
        "--no-cache-dir".to_owned(),
        "--require-hashes".to_owned(),
    ];
    if let Some(wheels) = std::env::var("NANOATTENTION_TRANSFORMERS_WHEELS")
        .ok()
        .filter(|v| !v.is_empty())
    {
        pip_args.push("--no-index".to_owned());
        pip_args.push("--find-links".to_owned());
        pip_args.push(wheels);
    } else {
        pip_args.push("--index-url".to_owned());
        pip_args.push("https://pypi.org/simple".to_owned());
    }
    pip_args.push("-r".to_owned());
    pip_args.push(transformers_lock.to_string_lossy().into_owned());

    let instalado = Command::new(&python)
        .args(&pip_args)
        .envs(entorno_pip)
        .status();
    if !instalado.is_ok_and(|s| s.success()) {
        let _ = writeln!(
            io::stderr().lock(),
            "no se pudo instalar Transformers {TRANSFORMERS_VERSION} con el cierre SHA-256 fijado"
        );
        return Err(());
    }
    verificar_transformers_instalado(&venv, &python)
}

fn verificar_transformers_instalado(venv: &Path, python: &Path) -> Result<(), ()> {
    let check = Command::new(python)
        .args(["-I", "-B", "-m", "pip", "check"])
        .status();
    if !check.is_ok_and(|s| s.success()) {
        let _ = writeln!(
            io::stderr().lock(),
            "pip check detectó dependencias incompatibles"
        );
        return Err(());
    }
    let importado = Command::new(python)
        .args([
            "-I",
            "-B",
            "-c",
            "import transformers; print(transformers.__version__)",
        ])
        .stderr(Stdio::null())
        .output();
    let real = match importado {
        Ok(salida) if salida.status.success() => {
            String::from_utf8_lossy(&salida.stdout).trim().to_owned()
        }
        _ => {
            let _ = writeln!(
                io::stderr().lock(),
                "el entorno aislado no puede importar Transformers"
            );
            return Err(());
        }
    };
    if real != TRANSFORMERS_VERSION {
        let _ = writeln!(
            io::stderr().lock(),
            "Transformers no coincide con la versión fijada ({TRANSFORMERS_VERSION}): {real}"
        );
        return Err(());
    }
    fs::write(
        venv.join(".brida-transformers-version"),
        format!("{TRANSFORMERS_VERSION}\n"),
    )
    .map_err(|_| ())
}

fn validar(ctx: &Contexto, checkpoint: &str) -> ExitCode {
    let Some(paridad_script) = ctx.paridad_script.as_ref() else {
        let _ = writeln!(
            io::stderr().lock(),
            "no encuentro el banco nanoattention_paridad.py junto al backend de Brida"
        );
        return ExitCode::FAILURE;
    };
    let python_activo = ctx.raiz.join("actual/.venv/bin/python");
    if !es_ejecutable(&python_activo) {
        let _ = writeln!(
            io::stderr().lock(),
            "falta el entorno Python 3.12 de la versión activa"
        );
        return ExitCode::FAILURE;
    }
    let debug = std::env::var("NANOATTENTION_PARIDAD_DEBUG")
        .ok()
        .filter(|v| !v.is_empty())
        .unwrap_or_else(|| "0".to_owned());
    let estado = Command::new(&python_activo)
        .env_clear()
        .env("HOME", &ctx.raiz)
        .env("TMPDIR", &ctx.raiz)
        .env("PATH", "/usr/bin:/bin")
        .env("PYTHONUTF8", "1")
        .env("NANOATTENTION_PARIDAD_DEBUG", debug)
        .env("HF_HUB_OFFLINE", "1")
        .env("HF_HUB_DISABLE_TELEMETRY", "1")
        .env("TRANSFORMERS_OFFLINE", "1")
        .env("PYTHONDONTWRITEBYTECODE", "1")
        .args(["-I", "-B"])
        .arg(paridad_script)
        .arg("--root")
        .arg(&ctx.raiz)
        .args(["--checkpoint", checkpoint])
        .status();
    match estado {
        Ok(s) => codigo_de(s),
        Err(_) => ExitCode::FAILURE,
    }
}

#[cfg(test)]
mod pruebas {
    use super::{
        Accion, BANCO, COMMIT, Contexto, ModoInstalacion, VERSION, analizar_argumentos,
        enlace_atomico, preparar_fuente_qwen35, recuperar_vuelta, ruta_version_valida, validada,
    };
    use crate::nanoattention_toolchain::sha256_archivo;
    use std::fs;
    use std::os::unix::fs::{PermissionsExt as _, symlink};
    use std::path::PathBuf;
    use std::time::{SystemTime, UNIX_EPOCH};

    fn dir_temporal(etiqueta: &str) -> PathBuf {
        let nanos = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map_or(0, |d| d.as_nanos());
        let ruta = std::env::temp_dir().join(format!(
            "brida-nano-act-{etiqueta}-{}-{nanos}",
            std::process::id()
        ));
        assert!(fs::create_dir_all(&ruta).is_ok(), "crear temporal");
        ruta
    }

    fn contexto_en(raiz: PathBuf) -> Contexto {
        let runtimes = raiz.parent().map_or_else(|| raiz.clone(), PathBuf::from);
        Contexto {
            zig: runtimes.join("zig/0.17.0/zig"),
            elan_home: runtimes.join("lean/elan"),
            lean_bin: runtimes.join("lean/elan/toolchains/leanprover--lean4---v4.35.0/bin"),
            zig_cache: runtimes.join("zig/cache-global"),
            raiz,
            runtimes,
            python_elegido: Some("python3.12".to_owned()),
            transformers_lock: None,
            paridad_script: None,
        }
    }

    #[test]
    fn analiza_argumentos_exactos_y_rechaza_invalidos() {
        let s = |v: &[&str]| v.iter().map(|x| (*x).to_owned()).collect::<Vec<_>>();
        assert_eq!(
            analizar_argumentos(&s(&["--estado"])),
            Some(Accion::Estado),
            "estado"
        );
        assert_eq!(
            analizar_argumentos(&s(&["--volver"])),
            Some(Accion::Volver),
            "volver"
        );
        assert_eq!(
            analizar_argumentos(&s(&["--instalar"])),
            Some(Accion::Instalar(ModoInstalacion::Normal)),
            "instalar"
        );
        assert_eq!(
            analizar_argumentos(&s(&["--instalar", "--forzar"])),
            Some(Accion::Instalar(ModoInstalacion::Forzar)),
            "instalar forzar"
        );
        assert_eq!(
            analizar_argumentos(&s(&["--validar", "--checkpoint", "/ckpt"])),
            Some(Accion::Validar {
                checkpoint: "/ckpt".to_owned()
            }),
            "validar"
        );
        assert_eq!(
            analizar_argumentos(&s(&["--validar", "--checkpoint", ""])),
            None,
            "checkpoint vacío rechazado"
        );
        assert_eq!(analizar_argumentos(&s(&["--help"])), None, "help rechazado");
        assert_eq!(
            analizar_argumentos(&s(&["--instalar", "--otro"])),
            None,
            "flag extra rechazado"
        );
    }

    #[test]
    fn parche_qwen35_incorpora_kernels_una_sola_vez() {
        let dir = dir_temporal("parche");
        let gpu = dir.join("gpu.zig");
        let original = "pub const lfm_source = @embedFile(\"kernels.metal\") ++ \"\\n\" ++ @embedFile(\"exact2.metal\");\n";
        assert!(fs::write(&gpu, original).is_ok(), "escribir gpu.zig");
        assert!(
            preparar_fuente_qwen35(&gpu).is_ok(),
            "primera aplicación del parche debe pasar"
        );
        let parcheado = fs::read_to_string(&gpu).unwrap_or_default();
        assert!(
            parcheado.contains("@embedFile(\"qwen4.metal\")")
                && parcheado.contains("@embedFile(\"m1_opt.metal\")"),
            "debe incluir ambos kernels"
        );
        assert!(
            preparar_fuente_qwen35(&gpu).is_err(),
            "segunda aplicación debe rechazarse"
        );
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn recupera_vuelta_pendiente_y_comprueba_marca_validada() {
        let dir = dir_temporal("vuelta-val");
        let ctx = contexto_en(dir.join("runtimes/nanoattention"));
        let vieja = ctx.raiz.join("versiones/v0.3.4-b5f30899");
        let nueva = ctx.raiz.join("versiones").join(VERSION);
        for (carpeta, commit) in [
            (&vieja, "b5f30899256a62a8095a61c06825faefade18c99"),
            (&nueva, COMMIT),
        ] {
            let bin = carpeta.join("zig-out/bin/nano");
            assert!(
                fs::create_dir_all(carpeta.join("zig-out/bin")).is_ok(),
                "crear bin"
            );
            assert!(fs::write(&bin, "#!/bin/sh\necho nano\n").is_ok(), "nano");
            assert!(
                fs::set_permissions(&bin, fs::Permissions::from_mode(0o755)).is_ok(),
                "chmod nano"
            );
            assert!(
                fs::write(carpeta.join("ORIGEN.txt"), format!("commit: {commit}\n")).is_ok(),
                "ORIGEN"
            );
        }
        assert!(
            symlink("versiones/v0.3.4-b5f30899", ctx.raiz.join("actual")).is_ok(),
            "enlace actual"
        );
        assert!(
            fs::write(
                ctx.raiz.join(".volver"),
                format!("estado=pendiente\nactual=versiones/v0.3.4-b5f30899\nanterior=versiones/{VERSION}\n"),
            )
            .is_ok(),
            "escribir .volver pendiente"
        );
        assert!(
            recuperar_vuelta(&ctx).is_ok(),
            "recuperar vuelta pendiente debe pasar"
        );
        assert_eq!(
            fs::read_link(ctx.raiz.join("anterior")).ok(),
            Some(PathBuf::from(format!("versiones/{VERSION}"))),
            "anterior recuperado"
        );
        assert!(
            fs::read_to_string(ctx.raiz.join(".volver"))
                .unwrap_or_default()
                .contains("estado=completada"),
            ".volver marcado completada"
        );

        // Cambia actual a la fijada y verifica validada().
        assert!(
            enlace_atomico(&ctx.raiz.join("actual"), &format!("versiones/{VERSION}")).is_ok(),
            "enlazar fijada"
        );
        assert!(!validada(&ctx), "sin .validado.json no está validada");
        let sha = match sha256_archivo(&nueva.join("zig-out/bin/nano")) {
            Ok(h) => h,
            Err(e) => panic!("sha256: {e}"),
        };
        let marca = serde_json::json!({
            "banco": BANCO,
            "commit": COMMIT,
            "binario_sha256": sha,
            "cantidad_prompts": 3,
            "temperatura": 0,
            "logits_max_abs": 0.0005,
            "ocultos_max_abs": 0.0004,
            "feed_1_4_logits_max_abs": 0.0002,
            "feed_1_4_ocultos_max_abs": 0.0001,
            "tokens_identicos": true,
        });
        assert!(
            fs::write(ctx.raiz.join(".validado.json"), marca.to_string()).is_ok(),
            "escribir validado"
        );
        assert!(validada(&ctx), "marca íntegra debe validar");
        assert!(
            !ruta_version_valida(&ctx, "versiones/../fuera"),
            "ruta con .. rechazada"
        );
        assert!(
            fs::write(nueva.join("zig-out/bin/nano"), b"cambiado").is_ok(),
            "alterar binario"
        );
        assert!(
            !validada(&ctx),
            "binario alterado debe invalidar .validado.json"
        );
        let _ = fs::remove_dir_all(&dir);
    }
}
