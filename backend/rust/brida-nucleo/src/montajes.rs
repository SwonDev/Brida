//! Tabla de montajes y accesibilidad de rutas sin tocar un volumen que no responde, como
//! `almacenamiento_config` de Python: la tabla sale de `getfsstat(MNT_NOWAIT)`, la localidad de
//! `statfs` y, en un montaje de red, se sondea el anfitrión por TCP con plazo antes de tocar nada
//! suyo.

use std::io;
use std::net::{TcpStream, ToSocketAddrs as _};
use std::path::Path;
use std::sync::{Mutex, OnceLock, mpsc};
use std::time::{Duration, Instant};

use unicode_normalization::UnicodeNormalization as _;

use crate::posix;
use crate::sistema;

/// Sistemas de archivos de red.
const SISTEMAS_RED: [&str; 4] = ["smbfs", "nfs", "afpfs", "webdav"];
/// Plazo de la sonda TCP de un montaje de red.
const PLAZO_SONDEO: Duration = Duration::from_secs(1);
/// Validez de la tabla de montajes en caché.
const VIDA_TABLA: Duration = Duration::from_secs(1);
/// Validez de una sonda TCP en caché.
const VIDA_SONDEO: Duration = Duration::from_secs(10);
/// `MNT_LOCAL` de `sys/mount.h`: un volumen de red no lo lleva.
const MNT_LOCAL: u32 = 0x0000_1000;

/// Un montaje de la tabla del núcleo.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Montaje {
    /// Punto de montaje.
    pub punto: String,
    /// Tipo de sistema de archivos (`apfs`, `smbfs`…).
    pub tipo: String,
    /// Origen del montaje (dispositivo o recurso de red).
    pub origen: String,
}

impl Montaje {
    /// Si es un montaje de red.
    pub fn de_red(&self) -> bool {
        SISTEMAS_RED.contains(&self.tipo.to_lowercase().as_str())
    }
}

type CacheTabla = Mutex<Option<(Instant, Vec<Montaje>)>>;

fn cache_tabla() -> &'static CacheTabla {
    static CACHE: OnceLock<CacheTabla> = OnceLock::new();
    CACHE.get_or_init(|| Mutex::new(None))
}

/// Montajes del sistema sin tocar ninguno; vacía si no se puede leer. Caché de un segundo.
pub fn montajes() -> Vec<Montaje> {
    let mut cache = cache_tabla()
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner);
    if let Some((instante, tabla)) = cache.as_ref()
        && instante.elapsed() < VIDA_TABLA
    {
        return tabla.clone();
    }
    let Some(tabla) = sistema::tabla_montajes() else {
        return Vec::new();
    };
    let tabla: Vec<Montaje> = tabla
        .into_iter()
        .map(|d| Montaje {
            punto: d.punto,
            tipo: d.tipo,
            origen: d.origen,
        })
        .collect();
    *cache = Some((Instant::now(), tabla.clone()));
    tabla
}

/// Forma de comparar rutas como macOS: sin distinguir mayúsculas ni forma Unicode (NFD).
pub(crate) fn comparable(texto: &str) -> String {
    texto.nfd().collect::<String>().to_lowercase()
}

/// ¿`ruta` es `raiz` o cuelga de ella? Comparación de texto con la forma de macOS, sin tocar el disco.
pub fn contiene(raiz: &str, ruta: &str) -> bool {
    if !raiz.starts_with('/') || !ruta.starts_with('/') {
        return false;
    }
    let base = comparable(&posix::normalizar(raiz));
    let texto = comparable(&posix::normalizar(ruta));
    texto == base || texto.starts_with(&format!("{}/", base.trim_end_matches('/')))
}

/// El montaje que contiene `ruta` por prefijo de texto (el punto más largo). No toca la ruta.
pub fn montaje_de(ruta: &str) -> Option<Montaje> {
    montaje_en(ruta, &montajes())
}

fn montaje_en(ruta: &str, tabla: &[Montaje]) -> Option<Montaje> {
    let texto = posix::normalizar(ruta);
    if !texto.starts_with('/') {
        return None;
    }
    let texto = comparable(&texto);
    let mut elegido: Option<&Montaje> = None;
    let mut largo = 0;
    for montaje in tabla {
        let punto = comparable(&montaje.punto);
        let casa = texto == punto
            || punto == "/"
            || texto.starts_with(&format!("{}/", punto.trim_end_matches('/')));
        if casa && (elegido.is_none() || punto.len() > largo) {
            elegido = Some(montaje);
            largo = punto.len();
        }
    }
    elegido.cloned()
}

/// Si `ruta` cae en un montaje de red según la tabla (sin tocarla).
pub fn en_volumen_de_red(ruta: &str) -> bool {
    montaje_de(ruta).is_some_and(|m| m.de_red())
}

/// Si el punto de montaje es el disco del Mac (su volumen de sistema o el de datos).
pub(crate) fn es_el_disco_del_mac(punto: &str) -> bool {
    let comparable = comparable(punto);
    comparable == "/" || comparable.starts_with("/system/volumes/")
}

/// Localidad de una ruta según `statfs` del ancestro existente más cercano.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[non_exhaustive]
pub enum Localidad {
    /// Disco local.
    Local,
    /// Volumen de red.
    Red,
    /// No se pudo comprobar.
    Indeterminada,
}

/// `localidad` de Python.
pub fn localidad(ruta: &str) -> Localidad {
    let mut actual = posix::normalizar(ruta);
    loop {
        if let Some(datos) = sistema::statfs(Path::new(&actual)) {
            return if datos.banderas & MNT_LOCAL != 0 {
                Localidad::Local
            } else {
                Localidad::Red
            };
        }
        if actual == "/" {
            return Localidad::Indeterminada;
        }
        let padre = posix::directorio(&actual);
        let padre = if padre.is_empty() {
            ".".to_owned()
        } else {
            padre
        };
        if padre == actual {
            return Localidad::Indeterminada;
        }
        actual = padre;
    }
}

/// Errores de transporte (red, cable, USB): no dicen que el archivo falte.
pub(crate) fn es_transporte(error: &io::Error) -> bool {
    error.raw_os_error().is_some_and(|codigo| {
        [
            libc::EIO,
            libc::ETIMEDOUT,
            libc::EHOSTDOWN,
            libc::EHOSTUNREACH,
            libc::ENETDOWN,
            libc::ENETUNREACH,
            libc::ENETRESET,
            libc::ENOTCONN,
            libc::ECONNRESET,
            libc::ECONNABORTED,
            libc::ESTALE,
            libc::ENXIO,
        ]
        .contains(&codigo)
    })
}

/// Host (con `:puerto` si lo trae) sin credenciales; `None` si quedan restos de credenciales.
fn host_valido(autoridad: &str) -> Option<String> {
    let host = autoridad.rsplit('@').next().unwrap_or_default();
    if host.is_empty() || host.contains(';') || host.contains('@') {
        return None;
    }
    if let Some((nombre, puerto)) = host.split_once(':') {
        let valido = !nombre.is_empty()
            && !puerto.is_empty()
            && puerto.bytes().all(|b| b.is_ascii_digit())
            && puerto
                .parse::<u32>()
                .is_ok_and(|p| (1..=65_535).contains(&p));
        if !valido {
            return None;
        }
    }
    Some(host.to_lowercase())
}

/// `(tipo, host, recurso)` de un origen de montaje de red, sin credenciales (`_partes_de_red`).
pub(crate) fn partes_de_red(tipo: &str, origen: &str) -> Option<(String, String, String)> {
    let tipo = tipo.to_lowercase();
    if !SISTEMAS_RED.contains(&tipo.as_str()) {
        return None;
    }
    let minusculas = origen.to_lowercase();
    let fuente = if let Some(resto) = origen.strip_prefix("//") {
        resto.to_owned()
    } else if tipo == "webdav"
        && (minusculas.starts_with("http://") || minusculas.starts_with("https://"))
    {
        origen
            .split_once("://")
            .map_or_default(|(_, r)| r.to_owned())
    } else if tipo == "nfs"
        && let Some((autoridad, ruta)) = origen.split_once(":/")
        && !autoridad.contains('/')
    {
        format!("{autoridad}/{ruta}")
    } else {
        origen.to_owned()
    };
    let (autoridad, resto) = fuente.split_once('/')?;
    let recurso = format!("/{resto}");
    if autoridad.is_empty() || recurso.len() <= 1 {
        return None;
    }
    let host = host_valido(autoridad)?;
    if recurso.contains('@') || recurso.contains(':') {
        return None;
    }
    Some((tipo, host, recurso))
}

/// `red:<tipo>://<host>/<recurso>`, sin credenciales.
pub(crate) fn identificador_de_red(tipo: &str, origen: &str) -> Option<String> {
    let (tipo, host, recurso) = partes_de_red(tipo, origen)?;
    Some(format!("red:{tipo}://{host}{recurso}"))
}

/// Forma canónica de un identificador de red para comparar (`_clave_de_red`).
pub(crate) fn clave_de_red(identificador: &str) -> Option<String> {
    let resto = identificador.strip_prefix("red:")?;
    let (tipo, cola) = resto.split_once("://")?;
    let (tipo, host, recurso) = partes_de_red(tipo, &format!("//{cola}"))?;
    let recurso = if tipo == "smbfs" || tipo == "afpfs" {
        let decodificado = decodificar_por_ciento(&recurso)?;
        if decodificado.contains('@') || decodificado.contains(':') {
            return None;
        }
        decodificado.to_lowercase()
    } else {
        recurso
    };
    Some(format!("red:{tipo}://{host}{recurso}"))
}

/// `urllib.parse.unquote(…, errors="strict")` exigiendo `%XX` bien formados.
fn decodificar_por_ciento(texto: &str) -> Option<String> {
    let bytes = texto.as_bytes();
    let mut salida = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while let Some(&b) = bytes.get(i) {
        if b == b'%' {
            let alto = bytes.get(i + 1).and_then(|c| char::from(*c).to_digit(16))?;
            let bajo = bytes.get(i + 2).and_then(|c| char::from(*c).to_digit(16))?;
            salida.push(u8::try_from(alto * 16 + bajo).ok()?);
            i += 3;
        } else {
            salida.push(b);
            i += 1;
        }
    }
    String::from_utf8(salida).ok()
}

fn destino_sondeo(montaje: &Montaje) -> Option<(String, u16)> {
    let tipo = montaje.tipo.to_lowercase();
    let (_, host, _) = partes_de_red(&tipo, &montaje.origen)?;
    if let Some((nombre, puerto)) = host.split_once(':') {
        return Some((nombre.to_owned(), puerto.parse().ok()?));
    }
    let puerto = match tipo.as_str() {
        "webdav" if montaje.origen.to_lowercase().starts_with("http://") => 80,
        "webdav" => 443,
        "smbfs" => 445,
        "afpfs" => 548,
        _ => 2049,
    };
    Some((host, puerto))
}

/// Conexión TCP con un plazo absoluto compartido entre DNS y conexión (`_responde`).
fn responde_tcp(host: &str, puerto: u16) -> bool {
    let limite = Instant::now() + PLAZO_SONDEO;
    let (envio, recibo) = mpsc::channel();
    let destino = (host.to_owned(), puerto);
    std::thread::spawn(move || {
        let vivo = destino.to_socket_addrs().is_ok_and(|mut dirs| {
            dirs.any(|dir| {
                let restante = limite.saturating_duration_since(Instant::now());
                !restante.is_zero() && TcpStream::connect_timeout(&dir, restante).is_ok()
            })
        });
        let _ = envio.send(vivo);
    });
    recibo
        .recv_timeout(limite.saturating_duration_since(Instant::now()))
        .unwrap_or(false)
}

type CacheSondeo = Mutex<Vec<((String, u16), Instant, bool)>>;

fn cache_sondeo() -> &'static CacheSondeo {
    static CACHE: OnceLock<CacheSondeo> = OnceLock::new();
    CACHE.get_or_init(|| Mutex::new(Vec::new()))
}

fn sondear(destino: &(String, u16), uso: Cache) -> bool {
    let mut cache = cache_sondeo()
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner);
    if uso == Cache::Usar
        && let Some((_, instante, vivo)) = cache.iter().find(|(d, _, _)| d == destino)
        && instante.elapsed() < VIDA_SONDEO
    {
        return *vivo;
    }
    drop(cache);
    let vivo = responde_tcp(&destino.0, destino.1);
    cache = cache_sondeo()
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner);
    cache.retain(|(d, _, _)| d != destino);
    cache.push((destino.clone(), Instant::now(), vivo));
    vivo
}

/// En macOS `getfsstat` siempre existe (en Python, `_GETFSSTAT is not None`): sin montaje que
/// contenga la ruta, no es accesible.
fn accesible(ruta: &str, uso: Cache) -> bool {
    let Some(montaje) = montaje_de(ruta) else {
        return false;
    };
    if !montaje.de_red() {
        return true;
    }
    destino_sondeo(&montaje).is_some_and(|destino| sondear(&destino, uso))
}

/// ¿Se puede tocar `ruta` sin riesgo de colgarse? Local: sí; de red: si su anfitrión responde.
pub fn ruta_accesible(ruta: &str) -> bool {
    accesible(ruta, Cache::Usar)
}

/// Como [`ruta_accesible`], pero sondeando ya, sin caché.
pub(crate) fn responde_ahora(ruta: &str) -> bool {
    accesible(ruta, Cache::Saltar)
}

/// Si el último tramo de una ruta se sigue cuando es un enlace.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[non_exhaustive]
pub enum UltimoTramo {
    /// Se sigue, como `os.path.exists`.
    Seguir,
    /// No se sigue, como `os.path.lexists`.
    NoSeguir,
}

/// Si una sonda TCP reutiliza la caché.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Cache {
    Usar,
    Saltar,
}

/// Si el recorrido de tramos conserva el sufijo pendiente cuando un tramo falla.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Sufijo {
    Descartar,
    Conservar,
}

/// Estado de una ruta resuelta tramo a tramo sin entrar en un montaje inaccesible.
#[derive(Debug, Clone, PartialEq, Eq)]
#[non_exhaustive]
pub enum EstadoRuta {
    /// Existe; con su ruta real.
    Existe(String),
    /// Falta algún tramo.
    Falta,
    /// Algún tramo está en un montaje que no responde.
    Inaccesible,
    /// Más de 40 saltos de enlaces.
    Bucle,
}

/// Recorrido común de [`estado_ruta`] y [`real_de_la_ruta`]: resuelve enlaces sin entrar en un
/// montaje caído.
fn recorrer_tramos(
    ruta: &str,
    ultimo: UltimoTramo,
    sufijo: Sufijo,
    home: &str,
    cwd: &str,
) -> (EstadoRuta, Option<String>) {
    let expandida = posix::expandir_usuario(ruta, home);
    let mut pendientes: Vec<String> = posix::absoluta(&expandida, cwd)
        .split('/')
        .filter(|p| !p.is_empty())
        .map(str::to_owned)
        .collect();
    pendientes.reverse();
    let mut actual = "/".to_owned();
    let mut saltos = 0;
    let resto = |candidata: &str, pendientes: &[String]| -> Option<String> {
        if sufijo == Sufijo::Descartar {
            return None;
        }
        let partes: Vec<&str> = pendientes.iter().rev().map(String::as_str).collect();
        Some(posix::unir(candidata, &partes))
    };
    while let Some(parte) = pendientes.pop() {
        if parte == "." {
            continue;
        }
        if parte == ".." {
            actual = posix::directorio(&actual);
            continue;
        }
        let candidata = posix::unir(&actual, &[&parte]);
        if !ruta_accesible(&candidata) {
            return (EstadoRuta::Inaccesible, resto(&candidata, &pendientes));
        }
        let datos = match std::fs::symlink_metadata(&candidata) {
            Ok(datos) => datos,
            Err(error) if es_transporte(&error) => {
                return (EstadoRuta::Inaccesible, resto(&candidata, &pendientes));
            }
            Err(_) => return (EstadoRuta::Falta, resto(&candidata, &pendientes)),
        };
        if datos.file_type().is_symlink()
            && (!pendientes.is_empty() || ultimo == UltimoTramo::Seguir)
        {
            saltos += 1;
            if saltos > 40 {
                return (EstadoRuta::Bucle, resto(&candidata, &pendientes));
            }
            let destino = match std::fs::read_link(&candidata) {
                Ok(destino) => destino.to_string_lossy().into_owned(),
                Err(error) if es_transporte(&error) => {
                    return (EstadoRuta::Inaccesible, resto(&candidata, &pendientes));
                }
                Err(_) => return (EstadoRuta::Falta, resto(&candidata, &pendientes)),
            };
            if destino.starts_with('/') {
                "/".clone_into(&mut actual);
            }
            pendientes.extend(
                destino
                    .split('/')
                    .filter(|p| !p.is_empty())
                    .rev()
                    .map(str::to_owned),
            );
            continue;
        }
        actual = candidata;
    }
    (EstadoRuta::Existe(actual.clone()), Some(actual))
}

/// `estado_ruta` de Python.
pub fn estado_ruta(ruta: &str, ultimo: UltimoTramo, home: &str, cwd: &str) -> EstadoRuta {
    recorrer_tramos(ruta, ultimo, Sufijo::Descartar, home, cwd).0
}

/// `real_de_la_ruta` de Python: como [`estado_ruta`], conservando el prefijo real y el sufijo
/// pendiente cuando algún tramo falta, no responde o entra en bucle.
pub fn real_de_la_ruta(ruta: &str, home: &str, cwd: &str) -> (EstadoRuta, Option<String>) {
    recorrer_tramos(ruta, UltimoTramo::Seguir, Sufijo::Conservar, home, cwd)
}

/// `realpath` que no entra en un montaje inaccesible: `None` si algún tramo falta o no responde.
pub fn realpath_seguro(ruta: &str, home: &str, cwd: &str) -> Option<String> {
    match estado_ruta(ruta, UltimoTramo::Seguir, home, cwd) {
        EstadoRuta::Existe(real) => Some(real),
        _ => None,
    }
}

/// ¿Comprobar `ruta` obligaría a tocar un montaje que no responde?
pub fn inaccesible(ruta: &str, home: &str, cwd: &str) -> bool {
    estado_ruta(ruta, UltimoTramo::Seguir, home, cwd) == EstadoRuta::Inaccesible
}

/// Como [`inaccesible`], sin seguir el último tramo si es un enlace simbólico.
pub fn inaccesible_sin_seguir(ruta: &str, home: &str, cwd: &str) -> bool {
    estado_ruta(ruta, UltimoTramo::NoSeguir, home, cwd) == EstadoRuta::Inaccesible
}

#[cfg(test)]
mod pruebas {
    use super::*;

    fn montaje(punto: &str, tipo: &str) -> Montaje {
        Montaje {
            punto: punto.to_owned(),
            tipo: tipo.to_owned(),
            origen: String::new(),
        }
    }

    #[test]
    fn elige_el_montaje_mas_largo_sin_distinguir_caja() {
        let tabla = [montaje("/", "apfs"), montaje("/Volumes/Datos", "smbfs")];
        assert_eq!(
            montaje_en("/volumes/datos/x", &tabla).map(|m| m.punto),
            Some("/Volumes/Datos".to_owned()),
            "alias en minúsculas"
        );
        assert_eq!(
            montaje_en("/Volumes/Datos2", &tabla).map(|m| m.punto),
            Some("/".to_owned()),
            "un prefijo de texto no es un montaje"
        );
        assert_eq!(montaje_en("relativa", &tabla), None, "relativa: ninguno");
    }

    #[test]
    fn analiza_los_origenes_de_red_sin_credenciales() {
        assert_eq!(
            identificador_de_red("smbfs", "//usuario;dominio:clave@Servidor/Recurso"),
            Some("red:smbfs://servidor/Recurso".to_owned()),
            "smb"
        );
        assert_eq!(
            identificador_de_red("nfs", "nas:/export/datos"),
            Some("red:nfs://nas/export/datos".to_owned()),
            "nfs"
        );
        assert_eq!(identificador_de_red("apfs", "/dev/disk3"), None, "local");
        assert_eq!(
            clave_de_red("red:smbfs://nas/Mis%20Datos"),
            Some("red:smbfs://nas/mis datos".to_owned()),
            "smb sin caja y decodificado"
        );
        assert_eq!(clave_de_red("red:smbfs://nas/mal%2"), None, "escape roto");
        assert!(
            es_el_disco_del_mac("/System/Volumes/Data"),
            "volumen de datos"
        );
        assert!(!es_el_disco_del_mac("/Volumes/X"), "externo");
    }

    #[test]
    fn resuelve_rutas_existentes_y_ausentes() {
        assert_eq!(
            estado_ruta("/", UltimoTramo::Seguir, "/", "/"),
            EstadoRuta::Existe("/".to_owned()),
            "la raíz existe"
        );
        assert_eq!(
            estado_ruta("/no-existe-en-brida/x", UltimoTramo::Seguir, "/", "/"),
            EstadoRuta::Falta,
            "una ruta ausente falta"
        );
        assert_eq!(
            localidad("/no-existe-en-brida"),
            Localidad::Local,
            "la raíz es local"
        );
    }
}
