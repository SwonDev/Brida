//! `nanoattention-toolchain --estado | --instalar`: prepara Zig 0.17.0 y Lean 4.35.0 en la raíz
//! de runtimes dedicados de Brida (`RUNTIMES_DEDICADOS`, nunca en una ruta de red) verificando sus
//! SHA-256 publicados y publicando cada herramienta por enlace simbólico atómico.

use std::fs::{self, File};
use std::io::{self, Read as _, Write as _};
use std::os::unix::fs::{DirBuilderExt as _, symlink};
use std::path::{Path, PathBuf};
use std::process::{Command, ExitCode};
use std::time::{Duration, Instant};

use brida_nucleo::montajes::{self, EstadoRuta, UltimoTramo};
use brida_nucleo::util::es_ejecutable;
use brida_nucleo::{Cerrojo, Entorno, Error, RutasBrida};
use sha2::{Digest as _, Sha256};

use crate::Fila;
use crate::harness::corre;

/// Filas de la tabla de órdenes de este grupo.
pub(crate) const FILAS: &[Fila] = &[("nanoattention-toolchain", None, ejecutar)];

pub(crate) const ZIG_VERSION: &str = "0.17.0";
pub(crate) const ZIG_URL: &str =
    "https://ziglang.org/download/0.17.0/zig-aarch64-macos-0.17.0.tar.xz";
pub(crate) const ZIG_SHA256: &str =
    "b607e9b9234790a008116ae5bdb71c6243b84b9fb42a53a9e70fde41c06c536a";
pub(crate) const LEAN_VERSION: &str = "4.35.0";
pub(crate) const LEAN_URL: &str = "https://github.com/leanprover/lean4/releases/download/v4.35.0/lean-4.35.0-darwin_aarch64.tar.zst";
pub(crate) const LEAN_SHA256: &str =
    "c0c6f34f35ba1dcc5c4a5fd106fefab9eb5e8469712624dd2c868d51b63177c2";
pub(crate) const LEAN_TOOLCHAIN: &str = "leanprover--lean4---v4.35.0";
const BLOQUEO: &str = "NANOATTENTION_BLOQUEADO";
const REGISTRO_SHA256: &str = "BRIDA-SHA256";
const PLAZO_CANDADO: Duration = Duration::from_mins(15);
const PLAZO_VERSION: Duration = Duration::from_secs(20);
const PLAZO_DESCARGA: Duration = Duration::from_mins(10);

/// Error tipado con el código estable del original (`red_temporal`, `hash`, `destino`, `colgado`…).
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct Fallo {
    pub(crate) codigo: &'static str,
    pub(crate) mensaje: String,
}

impl Fallo {
    fn nuevo(codigo: &'static str, mensaje: impl Into<String>) -> Self {
        Self {
            codigo,
            mensaje: mensaje.into(),
        }
    }

    fn codigo_salida(&self) -> u8 {
        if matches!(self.codigo, "red_temporal" | "colgado") {
            75
        } else {
            1
        }
    }
}

/// Resultado de intentar tomar `.nanoattention.lock` con plazo.
#[derive(Debug)]
pub(crate) enum FalloCerrojo {
    /// Otro proceso retuvo el cerrojo más allá del plazo (equivale a `lockf -t`, rc 75).
    Ocupado(PathBuf),
    /// Fallo al crear la carpeta o abrir el cerrojo.
    Sistema(String),
}

/// Especificación de los dos artefactos del toolchain; en producción son siempre los oficiales.
#[derive(Debug, Clone, Copy)]
struct Artefactos<'a> {
    zig_url: &'a str,
    zig_sha256: &'a str,
    lean_url: &'a str,
    lean_sha256: &'a str,
}

const OFICIALES: Artefactos<'static> = Artefactos {
    zig_url: ZIG_URL,
    zig_sha256: ZIG_SHA256,
    lean_url: LEAN_URL,
    lean_sha256: LEAN_SHA256,
};

#[derive(Debug, Clone)]
struct Pistas {
    zig: PathBuf,
    lean: PathBuf,
    lake: PathBuf,
}

#[derive(Debug, Clone)]
struct EstadoToolchain {
    raiz: String,
    colgado: bool,
    zig: bool,
    lean: bool,
    rutas: Pistas,
}

/// Toma `.nanoattention.lock` bajo `base_runtimes` (el mismo archivo que `/usr/bin/lockf` y
/// `fcntl.flock`), salvo si `NANOATTENTION_BLOQUEADO=1` ya indica que el proceso padre lo sostiene.
pub(crate) fn tomar_cerrojo_nanoattention(
    base_runtimes: &Path,
    plazo: Duration,
) -> Result<Option<Cerrojo>, FalloCerrojo> {
    if std::env::var(BLOQUEO).ok().as_deref() == Some("1") {
        return Ok(None);
    }
    if let Err(error) = fs::create_dir_all(base_runtimes) {
        return Err(FalloCerrojo::Sistema(format!(
            "no se pudo escribir el toolchain en {}: {error}",
            base_runtimes.display()
        )));
    }
    let ruta = base_runtimes.join(".nanoattention.lock");
    let limite = Instant::now() + plazo;
    loop {
        match Cerrojo::intentar(&ruta) {
            Ok(cerrojo) => return Ok(Some(cerrojo)),
            Err(Error::CerrojoOcupado { ruta }) => {
                if Instant::now() >= limite {
                    return Err(FalloCerrojo::Ocupado(ruta));
                }
                std::thread::sleep(Duration::from_millis(25));
            }
            Err(error) => return Err(FalloCerrojo::Sistema(error.to_string())),
        }
    }
}

/// Calcula el SHA-256 hexadecimal en minúsculas de un archivo en bloques de 1 MiB.
pub(crate) fn sha256_archivo(ruta: &Path) -> io::Result<String> {
    let mut archivo = File::open(ruta)?;
    let mut resumen = Sha256::new();
    let mut bloque = vec![0_u8; 1 << 20];
    loop {
        let leidos = archivo.read(&mut bloque)?;
        if leidos == 0 {
            break;
        }
        resumen.update(&bloque[..leidos]);
    }
    let digesto = resumen.finalize();
    let mut hex = String::with_capacity(64);
    for byte in digesto {
        use std::fmt::Write as _;
        let _ = write!(hex, "{byte:02x}");
    }
    Ok(hex)
}

fn ejecutar(argumentos: &[String]) -> ExitCode {
    let modo = match argumentos {
        [solo] if solo == "--estado" => Modo::Estado,
        [solo] if solo == "--instalar" => Modo::Instalar,
        _ => {
            let _ = writeln!(
                io::stderr().lock(),
                "uso: nanoattention-toolchain --estado | --instalar"
            );
            return ExitCode::from(2);
        }
    };
    let Ok(entorno) = Entorno::del_proceso() else {
        let _ = writeln!(
            io::stderr().lock(),
            "origen: no encuentro la biblioteca del gestor para resolver la raíz"
        );
        return ExitCode::FAILURE;
    };
    let base = match base_runtimes(&entorno) {
        Ok(b) => b,
        Err(fallo) => return reportar_fallo(&fallo),
    };
    match modo {
        Modo::Estado => {
            let datos = estado(&base, &entorno);
            let _ = writeln!(io::stdout().lock(), "{}", texto_estado(&datos));
            ExitCode::SUCCESS
        }
        Modo::Instalar => {
            let home = entorno.home_para_expandir();
            let cwd = entorno.cwd();
            let _cerrojo = if !es_inaccesible(&base, home, cwd) && !en_red(&base, home, cwd) {
                match tomar_cerrojo_nanoattention(Path::new(&base), PLAZO_CANDADO) {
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
                        return reportar_fallo(&Fallo::nuevo("destino", msg));
                    }
                }
            } else {
                None
            };
            match instalar_con(&base, &entorno, OFICIALES, descargar_real) {
                Ok(datos) => {
                    let _ = writeln!(io::stdout().lock(), "{}", texto_estado(&datos));
                    ExitCode::SUCCESS
                }
                Err(fallo) => reportar_fallo(&fallo),
            }
        }
    }
}

/// Instala Zig y Lean desde `nanoattention-actualizar --instalar`, que ya sostiene `.nanoattention.lock`.
pub(crate) fn instalar_desde_actualizador(base: &str) -> Result<(), u8> {
    let Ok(entorno) = Entorno::del_proceso() else {
        let _ = writeln!(
            io::stderr().lock(),
            "origen: no encuentro la biblioteca del gestor para resolver la raíz"
        );
        return Err(1);
    };
    match instalar_con(base, &entorno, OFICIALES, descargar_real) {
        Ok(datos) => {
            let _ = writeln!(io::stdout().lock(), "{}", texto_estado(&datos));
            Ok(())
        }
        Err(fallo) => {
            let _ = writeln!(io::stderr().lock(), "{}: {}", fallo.codigo, fallo.mensaje);
            Err(fallo.codigo_salida())
        }
    }
}

#[derive(Clone, Copy)]
enum Modo {
    Estado,
    Instalar,
}

fn reportar_fallo(fallo: &Fallo) -> ExitCode {
    let _ = writeln!(io::stderr().lock(), "{}: {}", fallo.codigo, fallo.mensaje);
    ExitCode::from(fallo.codigo_salida())
}

fn base_runtimes(entorno: &Entorno) -> Result<String, Fallo> {
    if let Some(raiz) = entorno.var_no_vacia("NANOATTENTION_TOOLCHAIN_RAIZ") {
        return Ok(entorno.absoluta(&entorno.expandir(raiz)));
    }
    if let Some(raiz_nano) = entorno.var_no_vacia("NANOATTENTION_RAIZ") {
        let abs = entorno.absoluta(&entorno.expandir(raiz_nano));
        return Ok(dirname_posix(&abs));
    }
    let lib = crate::paquete::lib_brida(entorno);
    let rutas = RutasBrida::resolver(&entorno.clone().con_backend(lib)).map_err(|e| {
        Fallo::nuevo(
            "origen",
            format!("no encuentro la biblioteca del gestor para resolver la raíz: {e}"),
        )
    })?;
    Ok(entorno.absoluta(rutas.runtimes_dedicados()))
}

pub(crate) fn dirname_posix(ruta: &str) -> String {
    let sin_barra = ruta.trim_end_matches('/');
    if sin_barra.is_empty() {
        return "/".to_owned();
    }
    match sin_barra.rfind('/') {
        Some(0) => "/".to_owned(),
        Some(pos) => sin_barra[..pos].to_owned(),
        None => ".".to_owned(),
    }
}

fn pistas(base: &str) -> Pistas {
    let base_p = Path::new(base);
    let lean_bin = base_p
        .join("lean/elan/toolchains")
        .join(LEAN_TOOLCHAIN)
        .join("bin");
    Pistas {
        zig: base_p.join("zig").join(ZIG_VERSION).join("zig"),
        lean: lean_bin.join("lean"),
        lake: lean_bin.join("lake"),
    }
}

/// Comprueba `(?<![\d.])<esperada>(?![\d.])` sobre el texto de salida.
fn contiene_version(salida: &str, esperada: &str) -> bool {
    let mut inicio = 0;
    while let Some(pos) = salida[inicio..].find(esperada) {
        let abs = inicio + pos;
        let antes_ok = salida[..abs]
            .chars()
            .next_back()
            .is_none_or(|c| !c.is_numeric() && c != '.');
        let despues = abs + esperada.len();
        let despues_ok = salida[despues..]
            .chars()
            .next()
            .is_none_or(|c| !c.is_numeric() && c != '.');
        if antes_ok && despues_ok {
            return true;
        }
        inicio = abs + esperada.len();
    }
    false
}

fn version_ok(binario: &Path, esperada: &str, orden: &str) -> bool {
    if !es_ejecutable(binario) {
        return false;
    }
    let mut cmd = Command::new(binario);
    cmd.arg(orden);
    corre(cmd, PLAZO_VERSION).is_ok_and(|res| contiene_version(&res.stdout, esperada))
}

fn zig_ok(p: &Pistas) -> bool {
    version_ok(&p.zig, ZIG_VERSION, "version")
}

fn lean_ok(p: &Pistas) -> bool {
    version_ok(&p.lean, LEAN_VERSION, "--version") && es_ejecutable(&p.lake)
}

fn es_inaccesible(base: &str, home: &str, cwd: &str) -> bool {
    montajes::estado_ruta(base, UltimoTramo::Seguir, home, cwd) == EstadoRuta::Inaccesible
}

fn en_red(base: &str, home: &str, cwd: &str) -> bool {
    let (_, real) = montajes::real_de_la_ruta(base, home, cwd);
    montajes::en_volumen_de_red(real.as_deref().unwrap_or(base))
}

fn estado(base: &str, entorno: &Entorno) -> EstadoToolchain {
    let p = pistas(base);
    if es_inaccesible(base, entorno.home_para_expandir(), entorno.cwd()) {
        return EstadoToolchain {
            raiz: base.to_owned(),
            colgado: true,
            zig: false,
            lean: false,
            rutas: p,
        };
    }
    let z = zig_ok(&p);
    let l = lean_ok(&p);
    EstadoToolchain {
        raiz: base.to_owned(),
        colgado: false,
        zig: z,
        lean: l,
        rutas: p,
    }
}

fn texto_estado(datos: &EstadoToolchain) -> String {
    if datos.colgado {
        return format!("raíz: {}\nzig: colgado\nlean: colgado", datos.raiz);
    }
    let zig = if datos.zig {
        format!("zig: {ZIG_VERSION}")
    } else {
        "zig: falta".to_owned()
    };
    let lean = if datos.lean {
        format!("lean: {LEAN_VERSION}")
    } else {
        "lean: falta".to_owned()
    };
    format!(
        "raíz: {}\n{zig} ({})\n{lean} ({})",
        datos.raiz,
        datos.rutas.zig.display(),
        datos.rutas.lean.display()
    )
}

fn nombre_url(url: &str) -> &str {
    url.rsplit('/').next().unwrap_or(url)
}

fn descargar_real(url: &str, destino: &Path, entorno: &Entorno) -> Result<(), Fallo> {
    if !url.starts_with("https://") {
        return Err(Fallo::nuevo(
            "origen",
            format!("la descarga solo admite https://: {url}"),
        ));
    }
    let nombre = nombre_url(url);
    if let Some(origen) = entorno.var_no_vacia("NANOATTENTION_TOOLCHAIN_ORIGEN") {
        let fuente = Path::new(origen).join(nombre);
        fs::copy(&fuente, destino).map_err(|error| {
            Fallo::nuevo(
                "origen",
                format!("falta el artefacto {nombre} en {origen}: {error}"),
            )
        })?;
        return Ok(());
    }
    let tls = ureq::tls::TlsConfig::builder()
        .provider(ureq::tls::TlsProvider::NativeTls)
        .root_certs(ureq::tls::RootCerts::PlatformVerifier)
        .build();
    let agente: ureq::Agent = ureq::Agent::config_builder()
        .timeout_connect(Some(PLAZO_DESCARGA))
        .timeout_send_request(Some(PLAZO_DESCARGA))
        .timeout_recv_response(Some(PLAZO_DESCARGA))
        .timeout_recv_body(Some(PLAZO_DESCARGA))
        .tls_config(tls)
        .build()
        .into();
    let mut respuesta = agente
        .get(url)
        .header("User-Agent", "Mozilla/5.0")
        .call()
        .map_err(|error| match error {
            ureq::Error::StatusCode(codigo) => Fallo::nuevo(
                "red_temporal",
                format!("no se pudo descargar {nombre}: respondió {codigo}"),
            ),
            _ => Fallo::nuevo(
                "red_temporal",
                format!("no se pudo descargar {nombre}: sin conexión"),
            ),
        })?;
    let mut archivo = File::create(destino).map_err(|_| {
        Fallo::nuevo(
            "red_temporal",
            format!("no se pudo descargar {nombre}: sin conexión"),
        )
    })?;
    let mut lector = respuesta.body_mut().with_config().limit(u64::MAX).reader();
    io::copy(&mut lector, &mut archivo).map_err(|_| {
        Fallo::nuevo(
            "red_temporal",
            format!("no se pudo descargar {nombre}: sin conexión"),
        )
    })?;
    archivo.flush().map_err(|_| {
        Fallo::nuevo(
            "red_temporal",
            format!("no se pudo descargar {nombre}: sin conexión"),
        )
    })
}

fn retirar(ruta: &Path) {
    let Ok(meta) = fs::symlink_metadata(ruta) else {
        return;
    };
    if meta.file_type().is_dir() {
        let _ = fs::remove_dir_all(ruta);
    } else {
        let _ = fs::remove_file(ruta);
    }
}

fn crear_dir_temporal(padre: &Path, prefijo: &str) -> io::Result<PathBuf> {
    let mut bytes = [0_u8; 8];
    for _ in 0..32 {
        if let Ok(mut fuente) = File::open("/dev/urandom") {
            let _ = fuente.read_exact(&mut bytes);
        }
        let sufijo: String = bytes
            .iter()
            .map(|b| char::from(b"abcdefghijklmnopqrstuvwxyz0123456789_"[usize::from(*b) % 37]))
            .collect();
        let candidata = padre.join(format!("{prefijo}{sufijo}"));
        match fs::DirBuilder::new().mode(0o700).create(&candidata) {
            Ok(()) => return Ok(candidata),
            Err(error) if error.kind() == io::ErrorKind::AlreadyExists => {}
            Err(error) => return Err(error),
        }
    }
    Err(io::Error::new(
        io::ErrorKind::AlreadyExists,
        "no se pudo crear carpeta temporal única",
    ))
}

/// Deja `destino` apuntando a `origen` con un único `rename` sobre un enlace a una carpeta
/// hermana `.<nombre>-XXXXXXXX`. Si falla, restaura una carpeta real heredada y limpia temporales.
fn publicar(origen: &Path, destino: &Path) -> io::Result<()> {
    let padre = destino
        .parent()
        .filter(|p| !p.as_os_str().is_empty())
        .ok_or_else(|| io::Error::other("destino sin padre"))?;
    let nombre = destino
        .file_name()
        .and_then(|n| n.to_str())
        .ok_or_else(|| io::Error::other("nombre de destino no válido"))?;
    fs::create_dir_all(padre)?;
    let prefijo = format!(".{nombre}-");
    let carpeta = crear_dir_temporal(padre, &prefijo)?;
    let carpeta_nombre = carpeta
        .file_name()
        .and_then(|n| n.to_str())
        .ok_or_else(|| io::Error::other("nombre temporal no válido"))?
        .to_owned();
    let enlace = padre.join(format!("{carpeta_nombre}.enlace"));
    let heredada = padre.join(format!("{carpeta_nombre}.heredada"));

    let intento = (|| -> io::Result<()> {
        fs::rename(origen, &carpeta)?;
        symlink(&carpeta_nombre, &enlace)?;
        if let Ok(meta) = fs::symlink_metadata(destino)
            && meta.file_type().is_dir()
        {
            fs::rename(destino, &heredada)?;
        }
        fs::rename(&enlace, destino)?;
        Ok(())
    })();
    if let Err(error) = intento {
        if fs::symlink_metadata(&heredada).is_ok() && fs::symlink_metadata(destino).is_err() {
            let _ = fs::rename(&heredada, destino);
        }
        retirar(&enlace);
        retirar(&carpeta);
        return Err(error);
    }
    if let Ok(entradas) = fs::read_dir(padre) {
        for entrada in entradas.flatten() {
            let n = entrada.file_name();
            let texto = n.to_string_lossy();
            if texto.starts_with(&prefijo) && texto.as_ref() != carpeta_nombre {
                retirar(&entrada.path());
            }
        }
    }
    Ok(())
}

fn carpeta_del_artefacto(extraido: &Path, marcador: &str) -> Result<PathBuf, Fallo> {
    if extraido.join(marcador).exists() {
        return Ok(extraido.to_path_buf());
    }
    let mut hijas: Vec<PathBuf> = fs::read_dir(extraido)
        .map_err(|e| Fallo::nuevo("archivo", format!("no pude leer lo extraído: {e}")))?
        .flatten()
        .map(|e| e.path())
        .collect();
    hijas.sort();
    for carpeta in hijas {
        if carpeta.join(marcador).exists() {
            return Ok(carpeta);
        }
    }
    Err(Fallo::nuevo(
        "archivo",
        format!("el artefacto no contiene {marcador}"),
    ))
}

struct LimpiezaTrabajo {
    trabajo: PathBuf,
    base: PathBuf,
    creada: bool,
}

impl Drop for LimpiezaTrabajo {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.trabajo);
        if self.creada {
            let _ = fs::remove_dir(&self.base);
        }
    }
}

/// El tar de un `.tar.zst`, que el `tar` de macOS no sabe leer; cualquier otro archivo se deja como está.
fn sin_zstd(archivo: PathBuf) -> std::io::Result<PathBuf> {
    if archivo.extension().is_none_or(|e| e != "zst") {
        return Ok(archivo);
    }
    let tar = archivo.with_extension("");
    let mut origen =
        ruzstd::decoding::StreamingDecoder::new(std::io::BufReader::new(fs::File::open(&archivo)?))
            .map_err(std::io::Error::other)?;
    std::io::copy(&mut origen, &mut fs::File::create(&tar)?)?;
    fs::remove_file(&archivo)?;
    Ok(tar)
}

fn traer<F>(
    base: &str,
    url: &str,
    sha256: &str,
    destino: &Path,
    marcador: &str,
    entorno: &Entorno,
    descargar: &mut F,
) -> Result<(), Fallo>
where
    F: FnMut(&str, &Path, &Entorno) -> Result<(), Fallo>,
{
    let nombre = nombre_url(url);
    if sha256.is_empty() {
        return Err(Fallo::nuevo(
            "hash",
            format!("no hay sha256 publicado para {nombre}: no instalo nada"),
        ));
    }
    let base_path = Path::new(base);
    let creada = !base_path.exists();
    fs::create_dir_all(base_path).map_err(|e| {
        Fallo::nuevo(
            "destino",
            format!("no se pudo escribir el toolchain en {base}: {e}"),
        )
    })?;
    let trabajo = crear_dir_temporal(base_path, ".incoming-").map_err(|e| {
        if creada {
            let _ = fs::remove_dir(base_path);
        }
        Fallo::nuevo(
            "destino",
            format!("no se pudo escribir el toolchain en {base}: {e}"),
        )
    })?;
    let _limpieza = LimpiezaTrabajo {
        trabajo: trabajo.clone(),
        base: base_path.to_path_buf(),
        creada,
    };

    let archivo = trabajo.join(nombre);
    descargar(url, &archivo, entorno)?;
    let real = sha256_archivo(&archivo).map_err(|e| {
        Fallo::nuevo(
            "destino",
            format!("no se pudo escribir el toolchain en {base}: {e}"),
        )
    })?;
    if real != sha256 {
        return Err(Fallo::nuevo(
            "hash",
            format!(
                "el sha256 de {nombre} ({real}) no es el publicado ({sha256}): no instalo nada"
            ),
        ));
    }
    let archivo = sin_zstd(archivo)
        .map_err(|e| Fallo::nuevo("archivo", format!("no se pudo descomprimir {nombre}: {e}")))?;
    let extraido = trabajo.join("x");
    fs::create_dir(&extraido).map_err(|e| {
        Fallo::nuevo(
            "destino",
            format!("no se pudo escribir el toolchain en {base}: {e}"),
        )
    })?;
    let tar = Command::new("tar")
        .args(["-xf"])
        .arg(&archivo)
        .args(["-C"])
        .arg(&extraido)
        .env(
            "PATH",
            entorno.var_no_vacia("PATH").unwrap_or("/usr/bin:/bin"),
        )
        .output()
        .map_err(|e| Fallo::nuevo("archivo", format!("no se pudo descomprimir {nombre}: {e}")))?;
    if !tar.status.success() {
        let stderr = String::from_utf8_lossy(&tar.stderr);
        let cola = ultimos_caracteres(&stderr, 300);
        return Err(Fallo::nuevo(
            "archivo",
            format!("no se pudo descomprimir {nombre}: {cola}"),
        ));
    }
    let carpeta = carpeta_del_artefacto(&extraido, marcador)?;
    fs::write(carpeta.join(REGISTRO_SHA256), format!("{sha256}\n")).map_err(|e| {
        Fallo::nuevo(
            "destino",
            format!("no se pudo escribir el toolchain en {base}: {e}"),
        )
    })?;
    publicar(&carpeta, destino).map_err(|e| {
        Fallo::nuevo(
            "destino",
            format!("no se pudo escribir el toolchain en {base}: {e}"),
        )
    })
}

fn ultimos_caracteres(texto: &str, max: usize) -> &str {
    let total = texto.chars().count();
    if total <= max {
        return texto;
    }
    let inicio = texto
        .char_indices()
        .nth(total - max)
        .map_or(0, |(idx, _)| idx);
    &texto[inicio..]
}

fn instalar_con<F>(
    base: &str,
    entorno: &Entorno,
    artefactos: Artefactos<'_>,
    mut descargar: F,
) -> Result<EstadoToolchain, Fallo>
where
    F: FnMut(&str, &Path, &Entorno) -> Result<(), Fallo>,
{
    let home = entorno.home_para_expandir();
    let cwd = entorno.cwd();
    if es_inaccesible(base, home, cwd) {
        return Err(Fallo::nuevo(
            "colgado",
            format!("la raíz de runtimes ({base}) no responde: no instalo nada"),
        ));
    }
    if en_red(base, home, cwd) {
        return Err(Fallo::nuevo(
            "red",
            format!(
                "la raíz de runtimes ({base}) está en una ruta de red: el toolchain se instala en \
                 la raíz de runtimes dedicados de Brida"
            ),
        ));
    }
    let p = pistas(base);
    if !zig_ok(&p) {
        let destino_zig = p
            .zig
            .parent()
            .ok_or_else(|| Fallo::nuevo("destino", "ruta de zig sin carpeta padre"))?;
        traer(
            base,
            artefactos.zig_url,
            artefactos.zig_sha256,
            destino_zig,
            "zig",
            entorno,
            &mut descargar,
        )?;
    }
    if !lean_ok(&p) {
        let destino_lean = p
            .lean
            .parent()
            .and_then(Path::parent)
            .ok_or_else(|| Fallo::nuevo("destino", "ruta de lean sin carpeta padre"))?;
        traer(
            base,
            artefactos.lean_url,
            artefactos.lean_sha256,
            destino_lean,
            "bin/lean",
            entorno,
            &mut descargar,
        )?;
    }
    let datos = estado(base, entorno);
    if !(datos.zig && datos.lean) {
        return Err(Fallo::nuevo(
            "archivo",
            format!("el toolchain publicado en {base} no responde con la versión esperada"),
        ));
    }
    Ok(datos)
}

#[cfg(test)]
mod pruebas {
    use super::{
        Artefactos, Fallo, FalloCerrojo, LEAN_TOOLCHAIN, LEAN_URL, REGISTRO_SHA256, ZIG_URL,
        contiene_version, descargar_real, dirname_posix, estado, instalar_con, pistas, publicar,
        sha256_archivo, texto_estado, tomar_cerrojo_nanoattention,
    };
    use brida_nucleo::Entorno;
    use std::collections::BTreeMap;
    use std::fs;
    use std::os::unix::fs::PermissionsExt as _;
    use std::path::{Path, PathBuf};
    use std::process::Command;
    use std::time::{Duration, SystemTime, UNIX_EPOCH};

    fn dir_temporal(nombre: &str) -> PathBuf {
        let nanos = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map_or(0, |d| d.as_nanos());
        let ruta = std::env::temp_dir().join(format!(
            "brida-nano-tc-{nombre}-{}-{nanos}",
            std::process::id()
        ));
        assert!(fs::create_dir_all(&ruta).is_ok(), "crear temporal");
        ruta
    }

    fn crear_tar_gz(destino: &Path, entradas: &[(&str, &str, u32)]) -> String {
        let raiz = destino.with_extension("src");
        assert!(fs::create_dir_all(&raiz).is_ok(), "crear arbol tar");
        for (rel, contenido, modo) in entradas {
            let p = raiz.join(rel);
            if let Some(padre) = p.parent() {
                assert!(fs::create_dir_all(padre).is_ok(), "crear padre tar");
            }
            assert!(fs::write(&p, contenido).is_ok(), "escribir entrada tar");
            assert!(
                fs::set_permissions(&p, fs::Permissions::from_mode(*modo)).is_ok(),
                "modo entrada tar"
            );
        }
        let nombres: Vec<String> = fs::read_dir(&raiz)
            .into_iter()
            .flatten()
            .flatten()
            .map(|e| e.file_name().to_string_lossy().into_owned())
            .collect();
        let estado = Command::new("tar")
            .args(["-czf"])
            .arg(destino)
            .args(["-C"])
            .arg(&raiz)
            .args(&nombres)
            .status();
        assert!(
            estado.is_ok_and(|s| s.success()),
            "tar debe crear el archivo de prueba"
        );
        let _ = fs::remove_dir_all(&raiz);
        match sha256_archivo(destino) {
            Ok(h) => h,
            Err(e) => panic!("no pude calcular sha256: {e}"),
        }
    }

    fn crear_tar_zst(destino: &Path, entradas: &[(&str, &str, u32)]) -> String {
        crear_tar_gz(destino, entradas);
        let comprimido = fs::File::open(destino).expect("tar.gz");
        let datos = ruzstd::encoding::compress_to_vec(
            flate2::read::GzDecoder::new(comprimido),
            ruzstd::encoding::CompressionLevel::Fastest,
        );
        fs::write(destino, datos).expect("tar.zst");
        sha256_archivo(destino).expect("suma")
    }

    fn entorno_basico(base: &Path) -> Entorno {
        let mut vars = BTreeMap::new();
        vars.insert("HOME".to_owned(), base.to_string_lossy().into_owned());
        vars.insert("PATH".to_owned(), "/usr/bin:/bin".to_owned());
        Entorno::nuevo(vars, base.to_string_lossy().into_owned())
    }

    #[test]
    fn contiene_version_respeta_limites_numericos() {
        assert!(contiene_version("0.17.0\n", "0.17.0"), "exacta");
        assert!(
            contiene_version("Lean (version 4.35.0, arm64)", "4.35.0"),
            "rodeada de texto"
        );
        assert!(
            !contiene_version("0.17.0.1", "0.17.0"),
            "no debe casar prefijo de otra versión"
        );
        assert!(
            !contiene_version("10.17.0", "0.17.0"),
            "no debe casar sufijo de otra versión"
        );
        assert_eq!(dirname_posix("/a/b/c"), "/a/b", "dirname normal");
        assert_eq!(dirname_posix("/a/"), "/", "dirname de hijo de raíz");
        assert_eq!(dirname_posix("/"), "/", "dirname de raíz");
    }

    #[test]
    fn instala_con_hash_publicado_es_idempotente_y_rechaza_hash_distinto() {
        let dir = dir_temporal("instala");
        let base = dir.join("runtimes");
        let base_str = base.to_string_lossy().into_owned();
        let zig_tar = dir.join("zig.tar.gz");
        let lean_tar = dir.join("lean.tar.zst");
        let sha_zig = crear_tar_gz(
            &zig_tar,
            &[(
                "zig-aarch64-macos-0.17.0/zig",
                "#!/bin/sh\n[ \"$1\" = version ] || exit 1\necho 0.17.0\n",
                0o755,
            )],
        );
        let sha_lean = crear_tar_zst(
            &lean_tar,
            &[
                (
                    "lean-4.35.0-darwin_aarch64/bin/lean",
                    "#!/bin/sh\necho \"Lean (version 4.35.0, arm64-apple-darwin, commit 0)\"\n",
                    0o755,
                ),
                (
                    "lean-4.35.0-darwin_aarch64/bin/lake",
                    "#!/bin/sh\necho lake\n",
                    0o755,
                ),
            ],
        );
        let ent = entorno_basico(&dir);

        // Hash distinto: falla y no crea la raíz.
        let mal = instalar_con(
            &base_str,
            &ent,
            Artefactos {
                zig_url: ZIG_URL,
                zig_sha256: &"0".repeat(64),
                lean_url: LEAN_URL,
                lean_sha256: &sha_lean,
            },
            |url, dst, _| {
                let src = if url == ZIG_URL { &zig_tar } else { &lean_tar };
                fs::copy(src, dst)
                    .map(|_| ())
                    .map_err(|e| Fallo::nuevo("origen", e.to_string()))
            },
        );
        assert_eq!(
            mal.as_ref().err().map(|f| f.codigo),
            Some("hash"),
            "hash distinto debe dar codigo hash"
        );
        assert!(
            !base.exists(),
            "un fallo de hash no debe dejar creada la carpeta base"
        );

        // Instalación correcta.
        let mut descargas = 0_usize;
        let buenos = Artefactos {
            zig_url: ZIG_URL,
            zig_sha256: &sha_zig,
            lean_url: LEAN_URL,
            lean_sha256: &sha_lean,
        };
        let ok = instalar_con(&base_str, &ent, buenos, |url, dst, _| {
            descargas += 1;
            let src = if url == ZIG_URL { &zig_tar } else { &lean_tar };
            fs::copy(src, dst)
                .map(|_| ())
                .map_err(|e| Fallo::nuevo("origen", e.to_string()))
        });
        assert!(ok.is_ok(), "instalación con hash válido debe pasar: {ok:?}");
        assert_eq!(descargas, 2, "debe descargar zig y lean una vez");
        if let Ok(datos) = ok {
            assert!(datos.zig && datos.lean, "ambos deben figurar instalados");
            let texto = texto_estado(&datos);
            assert!(texto.contains("zig: 0.17.0"), "texto con zig");
            assert!(texto.contains("lean: 4.35.0"), "texto con lean");
        }
        let reg_zig = fs::read_to_string(base.join("zig/0.17.0").join(REGISTRO_SHA256));
        assert_eq!(
            reg_zig.ok().as_deref().map(str::trim),
            Some(sha_zig.as_str()),
            "BRIDA-SHA256 de zig"
        );
        let reg_lean = fs::read_to_string(
            base.join("lean/elan/toolchains")
                .join(LEAN_TOOLCHAIN)
                .join(REGISTRO_SHA256),
        );
        assert_eq!(
            reg_lean.ok().as_deref().map(str::trim),
            Some(sha_lean.as_str()),
            "BRIDA-SHA256 de lean"
        );

        // Segunda pasada: idempotente, cero descargas.
        let segunda = instalar_con(&base_str, &ent, buenos, |url, _, _| {
            panic!("una segunda pasada no debe descargar: {url}");
        });
        assert!(segunda.is_ok(), "segunda pasada idempotente");

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn descargar_rechaza_http_y_publicar_sustituye_heredada() {
        let dir = dir_temporal("http-pub");
        let ent = entorno_basico(&dir);
        let res = descargar_real("http://ejemplo/a.tar.zst", &dir.join("x"), &ent);
        assert_eq!(
            res.err().map(|f| f.codigo),
            Some("origen"),
            "http sin tls debe rechazarse"
        );

        let destino = dir.join("pub/0.17.0");
        assert!(fs::create_dir_all(&destino).is_ok(), "crear heredada");
        assert!(
            fs::write(destino.join("marca"), "vieja").is_ok(),
            "marca vieja"
        );
        let nueva = dir.join("nueva");
        assert!(fs::create_dir_all(&nueva).is_ok(), "crear nueva");
        assert!(
            fs::write(nueva.join("marca"), "nueva").is_ok(),
            "marca nueva"
        );
        assert!(
            publicar(&nueva, &destino).is_ok(),
            "publicar sobre carpeta heredada"
        );
        assert_eq!(
            fs::read_to_string(destino.join("marca")).ok().as_deref(),
            Some("nueva"),
            "destino apunta a la nueva"
        );
        assert!(
            fs::symlink_metadata(&destino).is_ok_and(|m| m.file_type().is_symlink()),
            "destino publicado debe ser un enlace simbólico"
        );
        let p = pistas(&dir.to_string_lossy());
        assert!(
            !estado(&dir.to_string_lossy(), &ent).zig && !p.zig.exists(),
            "estado sin zig"
        );
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn cerrojo_con_plazo_expira_si_otro_lo_sostiene() {
        let dir = dir_temporal("cerrojo-plazo");
        let primero = tomar_cerrojo_nanoattention(&dir, Duration::from_secs(2));
        assert!(
            matches!(primero, Ok(Some(_))),
            "primer cerrojo debe tomarse"
        );
        let segundo = tomar_cerrojo_nanoattention(&dir, Duration::from_millis(80));
        assert!(
            matches!(segundo, Err(FalloCerrojo::Ocupado(_))),
            "segundo intento debe vencer por plazo"
        );
        drop(primero);
        let tercero = tomar_cerrojo_nanoattention(&dir, Duration::from_secs(1));
        assert!(
            matches!(tercero, Ok(Some(_))),
            "tras soltar el primero debe poder tomarse"
        );
        drop(tercero);
        let _ = fs::remove_dir_all(&dir);
    }
}
