//! La tabla de procesos leída con `libproc`, sin lanzar nada: `proc_pidinfo` (con
//! `PROC_PIDT_SHORTBSDINFO`, el padre), `proc_pidpath` (la ruta del ejecutable) y `sysctl
//! KERN_PROC_PID` para los zombis, las mismas fuentes de las que `/bin/ps` saca `ppid` y `comm`.
//!
//! Lanzar `/bin/ps` por cada PID podía dejar al que pedía la lectura parado para siempre dentro
//! del kernel (`__posix_spawn`): `spawn` no devuelve y ningún plazo puesto después de él
//! protege. Estas funciones son llamadas de sistema por PID, sin hijo, sin tuberías y sin plazo
//! que pueda vencer.
//!
//! El resultado reproduce el contrato de ps -o ppid= -o comm= para los casos propios,
//! ajenos, zombi, inexistente y rutas especiales. Las pruebas de esta copia usan PIDs y filas
//! sintéticas con un doble de ps; no consultan procesos reales. Sólo puede diferir el texto del
//! nombre (<defunct> en el zombi) y queda anotado; el padre coincide. Las divergencias restantes
//! la decisión final sobre la ruta queda anotada en el ADR.

use std::collections::{BTreeMap, BTreeSet, HashMap};
use std::ffi::CStr;

use libc::c_void;

use crate::sistema;

/// Tamaño máximo de la ruta del ejecutable que devuelve `proc_pidpath`: la constante
/// `PROC_PIDPATHINFO_MAXSIZE` de libproc.
const PROC_PIDPATHINFO_MAXSIZE: usize = 4 * 1024;

/// `ps -o ppid= -o comm=` de `pid`, sin lanzar nada: el PID del padre y la ruta completa del
/// ejecutable, con los bytes que no son UTF-8 sustituidos como [`crate::tabla_procesos::visible`]
/// hace con la salida de `ps`.
///
/// Usa `PROC_PIDT_SHORTBSDINFO` (funciona también para el proceso de otro usuario, donde
/// `PROC_PIDTBSDINFO` daría EPERM) y, para el zombi, `sysctl KERN_PROC_PID`: el padre coincide
/// con el `ps` en ambos casos. Devuelve `None` si el proceso no existe, si su ejecutable fue
/// borrado (no hay ruta que reportar) o si el PID no es positivo: quien pregunta trata «no se
/// sabe» y «no es» igual, como el `ps` que falla o el que no imprime nada.
#[must_use]
pub fn padre_y_ruta(pid: u32) -> Option<(i64, String)> {
    padre_y_ruta_con(pid, corto_nativo, padre_de_zombi)
}

enum ResultadoCorto {
    NoDisponible,
    RutaNoDisponible,
    Encontrado { padre: i64, ruta: String },
}

fn padre_y_ruta_con(
    pid: u32,
    corto: impl FnOnce(libc::pid_t) -> ResultadoCorto,
    zombi: impl FnOnce(libc::pid_t) -> Option<i64>,
) -> Option<(i64, String)> {
    let pid = libc::pid_t::try_from(pid).ok()?;
    if pid <= 0 {
        return None;
    }
    match corto(pid) {
        ResultadoCorto::Encontrado { padre, ruta } => Some((padre, ruta)),
        ResultadoCorto::RutaNoDisponible => None,
        ResultadoCorto::NoDisponible => zombi(pid).map(|padre| (padre, ZOMBIE_NOMBRE.to_owned())),
    }
}

/// `PROC_PIDT_SHORTBSDINFO` de `pid`. Funciona para el proceso propio y para el de otro usuario, donde
/// `PROC_PIDTBSDINFO` puede dar EPERM; del zombi no dice nada.
fn corto_bsd(pid: libc::pid_t) -> Option<libc::proc_bsdshortinfo> {
    // SAFETY: proc_bsdshortinfo es un POD (enteros y arrays de tamaño fijo, sin punteros ni
    // relleno con valores inválidos); sus cero bytes son su representación inicial válida.
    let mut corto = unsafe { std::mem::zeroed::<libc::proc_bsdshortinfo>() };
    let tam_corto = libc::c_int::try_from(std::mem::size_of::<libc::proc_bsdshortinfo>()).ok()?;
    // SAFETY: corto es un proc_bsdshortinfo inicializado a cero, del tamaño que libproc espera,
    // y buffersize es ese mismo tamaño; proc_pidinfo escribe a lo sumo esos bytes.
    let leidos = unsafe {
        libc::proc_pidinfo(
            pid,
            libc::PROC_PIDT_SHORTBSDINFO,
            0,
            std::ptr::addr_of_mut!(corto).cast::<c_void>(),
            tam_corto,
        )
    };
    (leidos > 0).then_some(corto)
}

fn corto_nativo(pid: libc::pid_t) -> ResultadoCorto {
    let Some(corto) = corto_bsd(pid) else {
        return ResultadoCorto::NoDisponible;
    };
    let padre = i64::from(corto.pbsi_ppid);
    let mut ruta = [0u8; PROC_PIDPATHINFO_MAXSIZE];
    let Ok(tam_ruta) = libc::c_uint::try_from(PROC_PIDPATHINFO_MAXSIZE) else {
        return ResultadoCorto::RutaNoDisponible;
    };
    // SAFETY: ruta es un búfer de PROC_PIDPATHINFO_MAXSIZE bytes cero, el máximo que admite
    // proc_pidpath; la función escribe una ruta terminada en cero y nunca pasa del búfer.
    let largo = unsafe { libc::proc_pidpath(pid, ruta.as_mut_ptr().cast::<c_void>(), tam_ruta) };
    if largo <= 0 {
        return ResultadoCorto::RutaNoDisponible;
    }
    // proc_pidpath dejó la ruta terminada en cero dentro del búfer (el resto queda a cero).
    let Ok(ruta) = CStr::from_bytes_until_nul(&ruta) else {
        return ResultadoCorto::RutaNoDisponible;
    };
    ResultadoCorto::Encontrado {
        padre,
        ruta: String::from_utf8_lossy(ruta.to_bytes()).into_owned(),
    }
}

/// Desplazamientos en `socket_fdinfo` (`<sys/proc_info.h>`, 792 bytes), que la libc no expone, sacados con `offsetof`:
/// `psi.soi_kind`; de un socket TCP, los puertos remoto y local (en orden de red), `insi_vflag`, la dirección local
/// (16 bytes; una IPv4 va en los cuatro últimos) y su estado; y de uno de archivo, su `sockaddr_un`.
const SOCKET_FDINFO: usize = 792;
const OFF_TIPO: usize = 256;
const OFF_REMOTO: usize = 264;
const OFF_LOCAL: usize = 268;
const OFF_VERSION: usize = 288;
const OFF_DIRECCION_LOCAL: usize = 312;
const OFF_ESTADO: usize = 344;
const OFF_ARCHIVO: usize = 280;
/// `PROC_PIDFDSOCKETINFO`, `PROX_FDTYPE_SOCKET`, `SOCKINFO_TCP`, `SOCKINFO_UN`, `TSI_S_LISTEN`, `TSI_S_CLOSE_WAIT` e `INI_IPV4`.
const PIDFDSOCKETINFO: libc::c_int = 3;
const FDTYPE_SOCKET: u32 = 2;
const SOCKINFO_TCP: u32 = 2;
const SOCKINFO_UN: u32 = 3;
const ESTADO_ESCUCHA: u32 = 1;
const ESTADO_CERRADA: u32 = 5;
const RECIBE_IPV4: u8 = 1;

/// El núcleo no dejó leer algo que hacía falta para contestar: no se sabe, que no es un «no».
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Ilegible;

/// Dónde escucha un socket TCP, de lo que interesa a quien llama a `127.0.0.1`.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Escucha {
    /// En `127.0.0.1`: lo que se manda ahí es suyo.
    Loopback,
    /// En todas las direcciones: solo lo recibe si nadie escucha en `127.0.0.1`.
    Todas,
}

/// Un socket de otro proceso.
enum Socket {
    Tcp {
        local: u16,
        remoto: u16,
        escucha: Option<Escucha>,
        /// Ya la cerró el otro lado (`CLOSE_WAIT`).
        cerrada: bool,
    },
    /// Uno de archivo, con su ruta.
    Archivo(Vec<u8>),
}

/// `procesos.oyentes(puerto)`: los procesos de esta cuenta que reciben lo que se manda a `127.0.0.1:puerto`, de menor a
/// mayor PID. Son los que escuchan en esa dirección o, si no hay ninguno, en todas. Vacío, si no es ninguno: puede
/// escuchar un programa de otra cuenta, cuyos sockets el núcleo no enseña. Sin lanzar nada: tarda milisegundos también
/// con el Mac cargado.
///
/// # Errors
///
/// [`Ilegible`] si no hay tabla de procesos, o si no se encuentra a nadie y uno de esta cuenta no se dejó leer.
pub fn oyentes(puerto: u16) -> Result<Vec<i64>, Ilegible> {
    let propio = libc::pid_t::try_from(std::process::id()).map_err(|_| Ilegible)?;
    let mut pids = todos();
    if pids.is_empty() {
        return Err(Ilegible);
    }
    pids.sort_unstable();
    let (mut en_loopback, mut en_todas, mut ilegible) = (Vec::new(), Vec::new(), false);
    for pid in pids.into_iter().filter(|pid| *pid > 0) {
        match escucha_en(pid, puerto) {
            Ok(None) => {}
            Ok(Some(_)) if es_copia(propio, pid) => {}
            Ok(Some(Escucha::Loopback)) => en_loopback.push(i64::from(pid)),
            Ok(Some(Escucha::Todas)) => en_todas.push(i64::from(pid)),
            Err(Ilegible) => ilegible = ilegible || de_esta_cuenta(pid),
        }
    }
    let hallados = if en_loopback.is_empty() {
        en_todas
    } else {
        en_loopback
    };
    if hallados.is_empty() && ilegible {
        return Err(Ilegible);
    }
    Ok(hallados)
}

/// `procesos.escucha_el_proceso(puerto, pid)`: si quien recibe lo que se manda a `127.0.0.1:puerto` es `pid` o un
/// descendiente suyo. Solo se leen el parentesco y los sockets: nunca el entorno ni la línea de órdenes de otro proceso.
///
/// # Errors
///
/// [`Ilegible`] si no se pudo leer la tabla de procesos o los sockets de alguno de ellos.
pub fn escucha_el_proceso(puerto: u16, pid: i64) -> Result<bool, Ilegible> {
    let Some(pid) = libc::pid_t::try_from(pid).ok().filter(|pid| *pid > 1) else {
        return Ok(false);
    };
    let tabla = tabla();
    if tabla.is_empty() {
        return Err(Ilegible);
    }
    let familia = descendientes(pid, &tabla);
    let (mut en_todas, mut ilegible) = (false, false);
    for pid in &familia {
        match escucha_en(*pid, puerto) {
            Ok(Some(Escucha::Loopback)) => return Ok(true),
            Ok(Some(Escucha::Todas)) => en_todas = true,
            Ok(None) => {}
            // El que acaba de terminar no escucha.
            Err(Ilegible) => ilegible = ilegible || corto_bsd(*pid).is_some(),
        }
    }
    if en_todas {
        // Otro programa puede escuchar en `127.0.0.1`, y entonces lo recibe él.
        let suyo = |pid: &i64| libc::pid_t::try_from(*pid).is_ok_and(|pid| familia.contains(&pid));
        return Ok(oyentes(puerto)?.iter().any(suyo));
    }
    if ilegible { Err(Ilegible) } else { Ok(false) }
}

/// `procesos.dueno_del_socket(ruta)`: el proceso de esta cuenta que tiene abierto ese socket de archivo, si lo hay. No se
/// conecta: un servicio que se apaga por reposo contaría la conexión como uso.
///
/// # Errors
///
/// [`Ilegible`], como [`oyentes`].
pub fn dueno_del_socket(ruta: &str) -> Result<Option<i64>, Ilegible> {
    let mut pids = todos();
    if pids.is_empty() {
        return Err(Ilegible);
    }
    pids.sort_unstable();
    // El socket lleva la ruta con la que se abrió, que puede ser la de un enlace o la de verdad. Los que no tienen
    // nombre la llevan vacía: si el archivo no existe, no es ninguno de ellos.
    let real = std::fs::canonicalize(ruta).ok();
    let real = real
        .as_ref()
        .map(|real| real.as_os_str().as_encoded_bytes());
    let es_la_ruta =
        |suya: &[u8]| !suya.is_empty() && (suya == ruta.as_bytes() || Some(suya) == real);
    let mut ilegible = false;
    for pid in pids.into_iter().filter(|pid| *pid > 0) {
        let Ok(sockets) = sockets(pid) else {
            ilegible = ilegible || de_esta_cuenta(pid);
            continue;
        };
        let suyo = |s: &Socket| matches!(s, Socket::Archivo(suya) if es_la_ruta(suya));
        if sockets.iter().any(suyo) {
            return Ok(Some(i64::from(pid)));
        }
    }
    if ilegible { Err(Ilegible) } else { Ok(None) }
}

/// El padre y el grupo de cada proceso.
pub(crate) type Tabla = HashMap<i32, (i32, i32)>;

/// `procesos.descendientes(pid)`: `pid`, si vive, y todos los procesos que cuelgan de él.
pub(crate) fn descendientes(pid: i32, tabla: &Tabla) -> BTreeSet<i32> {
    let mut familia = BTreeSet::new();
    let mut pendientes: Vec<_> = tabla
        .contains_key(&pid)
        .then_some(pid)
        .into_iter()
        .collect();
    while let Some(pid) = pendientes.pop() {
        if familia.insert(pid) {
            let hijos = tabla.iter().filter(|(_, (padre, _))| *padre == pid);
            pendientes.extend(hijos.map(|(hijo, _)| *hijo));
        }
    }
    familia
}

/// Si el proceso, que no se dejó leer, sigue vivo y es de esta cuenta. Los de otra nunca se dejan.
fn de_esta_cuenta(pid: libc::pid_t) -> bool {
    // SAFETY: `getuid` no tiene precondiciones.
    let yo = unsafe { libc::getuid() };
    corto_bsd(pid).is_some_and(|corto| corto.pbsi_uid == yo && corto.pbsi_status != libc::SZOMB)
}

/// Cómo escucha `pid` en `puerto`, si escucha.
fn escucha_en(pid: libc::pid_t, puerto: u16) -> Result<Option<Escucha>, Ilegible> {
    let mut hallada = None;
    for socket in sockets(pid)? {
        match socket {
            Socket::Tcp {
                local,
                escucha: Some(escucha),
                ..
            } if local == puerto => {
                if escucha == Escucha::Loopback {
                    return Ok(Some(escucha));
                }
                hallada = Some(escucha);
            }
            Socket::Tcp { .. } | Socket::Archivo(_) => {}
        }
    }
    Ok(hallada)
}

/// `procesos.cliente_de(puerto, servidor)`: el proceso, que no sea este, conectado desde `puerto` al puerto `servidor`
/// de este Mac. Se lee del núcleo, sin lanzar nada: tarda milisegundos también con el Mac cargado.
#[must_use]
pub fn cliente_de(puerto: u16, servidor: u16) -> Option<i64> {
    let propio = libc::pid_t::try_from(std::process::id()).ok()?;
    let par = (puerto, servidor);
    todos()
        .into_iter()
        .filter(|pid| *pid > 0 && *pid != propio && !es_copia(propio, *pid))
        .find(|pid| puertos_tcp(*pid).contains(&par))
        .filter(|_| !es_propia(propio, par))
        .map(i64::from)
}

/// `procesos.con_clientes(servidor)`: si algún programa de la persona, que no sea este, tiene una conexión abierta con el
/// puerto `servidor`: quien está esperando la respuesta de un modelo la tiene. Una que el servidor ya ha cerrado no espera
/// nada: es la copia que se queda un programa lanzado desde aquí justo al abrirla.
#[must_use]
pub fn con_clientes(servidor: u16) -> bool {
    let Ok(propio) = libc::pid_t::try_from(std::process::id()) else {
        return false;
    };
    todos()
        .into_iter()
        .filter(|pid| *pid > 0 && *pid != propio && !es_copia(propio, *pid))
        .any(|pid| {
            let suyos = sockets(pid).unwrap_or_default();
            suyos.into_iter().any(|socket| {
                matches!(socket, Socket::Tcp { local, remoto, cerrada: false, .. }
                    if remoto == servidor && !es_propia(propio, (local, remoto)))
            })
        })
}

/// `_es_copia(pid)`: lo ha lanzado este proceso y aún no ha llegado a su `exec`: hasta entonces tiene una copia de sus
/// conexiones, también de las que aquí ya se han cerrado, y no es cliente de nadie. Se mira antes que sus conexiones.
fn es_copia(propio: libc::pid_t, pid: libc::pid_t) -> bool {
    /// `PROC_FLAG_EXEC` (`<sys/proc_info.h>`).
    const YA_EXEC: u32 = 0x4000;
    corto_bsd(pid).is_some_and(|corto| {
        libc::pid_t::try_from(corto.pbsi_ppid) == Ok(propio) && corto.pbsi_flags & YA_EXEC == 0
    })
}

/// `_es_propia(par)`: la conexión es de este proceso, aunque también la tenga otro que se lanzó desde aquí.
fn es_propia(propio: libc::pid_t, par: (u16, u16)) -> bool {
    puertos_tcp(propio).contains(&par)
}

/// Los PID de todos los procesos.
fn todos() -> Vec<libc::pid_t> {
    // SAFETY: con un búfer nulo y tamaño 0 solo devuelve cuántos hay.
    let cuantos = unsafe { libc::proc_listallpids(std::ptr::null_mut(), 0) };
    // Con margen para los que nazcan entre las dos llamadas.
    let mut pids: Vec<libc::pid_t> = vec![0; usize::try_from(cuantos).unwrap_or(0) + 64];
    let Ok(largo) = libc::c_int::try_from(std::mem::size_of_val(pids.as_slice())) else {
        return Vec::new();
    };
    // SAFETY: `pids` es un búfer propio de `largo` bytes; escribe a lo sumo esos.
    let leidos = unsafe { libc::proc_listallpids(pids.as_mut_ptr().cast::<c_void>(), largo) };
    pids.truncate(usize::try_from(leidos).unwrap_or(0));
    pids
}

/// `_puertos_tcp(pid)`: (puerto local, puerto remoto) de cada socket TCP del proceso; nada si es de otra persona o ya
/// no está.
pub(crate) fn puertos_tcp(pid: libc::pid_t) -> Vec<(u16, u16)> {
    let sockets = sockets(pid).unwrap_or_default().into_iter();
    sockets
        .filter_map(|socket| match socket {
            Socket::Tcp { local, remoto, .. } => Some((local, remoto)),
            Socket::Archivo(_) => None,
        })
        .collect()
}

/// `_sockets(pid)`: los sockets TCP y de archivo del proceso, o [`Ilegible`] si es de otra cuenta o ya no está.
fn sockets(pid: libc::pid_t) -> Result<Vec<Socket>, Ilegible> {
    // SAFETY: con un búfer nulo y tamaño 0 solo devuelve los bytes que ocuparía la lista.
    let largo =
        unsafe { libc::proc_pidinfo(pid, libc::PROC_PIDLISTFDS, 0, std::ptr::null_mut(), 0) };
    let entrada = std::mem::size_of::<libc::proc_fdinfo>();
    let mut lista = vec![
        libc::proc_fdinfo {
            proc_fd: 0,
            proc_fdtype: 0,
        };
        usize::try_from(largo).unwrap_or(0) / entrada
    ];
    let largo = libc::c_int::try_from(std::mem::size_of_val(lista.as_slice()));
    // Uno legible siempre dice algún byte, aunque no tenga nada abierto.
    let largo = largo.ok().filter(|l| *l > 0).ok_or(Ilegible)?;
    // SAFETY: `lista` es un búfer propio de `largo` bytes; escribe a lo sumo esos.
    let leidos = unsafe {
        libc::proc_pidinfo(
            pid,
            libc::PROC_PIDLISTFDS,
            0,
            lista.as_mut_ptr().cast::<c_void>(),
            largo,
        )
    };
    lista.truncate(usize::try_from(leidos).unwrap_or(0) / entrada);
    Ok(lista
        .iter()
        .filter(|fd| fd.proc_fdtype == FDTYPE_SOCKET)
        .filter_map(|fd| socket_de(pid, fd.proc_fd))
        .collect())
}

/// El descriptor `fd`, si es un socket TCP o de archivo.
fn socket_de(pid: libc::pid_t, fd: i32) -> Option<Socket> {
    let mut datos = [0_u8; SOCKET_FDINFO];
    let largo = libc::c_int::try_from(SOCKET_FDINFO).ok()?;
    // SAFETY: `datos` es un búfer propio de `largo` bytes, los de `socket_fdinfo`; escribe a lo sumo esos.
    let leidos = unsafe {
        libc::proc_pidfdinfo(
            pid,
            fd,
            PIDFDSOCKETINFO,
            datos.as_mut_ptr().cast::<c_void>(),
            largo,
        )
    };
    if leidos != largo {
        return None;
    }
    let u32_en = |desde: usize| {
        let bytes = datos.get(desde..desde + 4)?.try_into().ok()?;
        Some(u32::from_ne_bytes(bytes))
    };
    match u32_en(OFF_TIPO)? {
        SOCKINFO_TCP => {
            let puerto = |desde: usize| {
                let bytes = datos.get(desde..desde + 2)?.try_into().ok()?;
                Some(u16::from_be_bytes(bytes))
            };
            let direccion: [u8; 16] = datos
                .get(OFF_DIRECCION_LOCAL..OFF_DIRECCION_LOCAL + 16)?
                .try_into()
                .ok()?;
            let recibe = datos[OFF_VERSION] & RECIBE_IPV4 != 0;
            let estado = u32_en(OFF_ESTADO)?;
            let escucha = (estado == ESTADO_ESCUCHA && recibe)
                .then_some(direccion)
                .and_then(|direccion| match direccion {
                    [.., 127, 0, 0, 1] => Some(Escucha::Loopback),
                    ceros if ceros == [0; 16] => Some(Escucha::Todas),
                    _ => None,
                });
            Some(Socket::Tcp {
                local: puerto(OFF_LOCAL)?,
                remoto: puerto(OFF_REMOTO)?,
                escucha,
                cerrada: estado == ESTADO_CERRADA,
            })
        }
        SOCKINFO_UN => {
            // `sockaddr_un`: su largo, su familia y la ruta, que puede ocuparlo entero y no acabar en cero.
            let suyo = datos.get(OFF_ARCHIVO..)?;
            let ruta = suyo.get(2..usize::from(*suyo.first()?).max(2))?;
            let fin = ruta.iter().position(|b| *b == 0).unwrap_or(ruta.len());
            Some(Socket::Archivo(ruta[..fin].to_vec()))
        }
        _ => None,
    }
}

/// `procesos_bsd()`: el padre y el grupo de cada proceso, sin los zombis.
pub(crate) fn tabla() -> Tabla {
    todos()
        .into_iter()
        .filter(|pid| *pid > 0)
        .filter_map(|pid| {
            let corto = corto_bsd(pid).filter(|corto| corto.pbsi_status != libc::SZOMB)?;
            let padre = i32::try_from(corto.pbsi_ppid).ok()?;
            Some((pid, (padre, i32::try_from(corto.pbsi_pgid).ok()?)))
        })
        .collect()
}

/// `procesos.ruta_ejecutable(pid)`: el archivo que ejecuta el proceso, según el núcleo.
pub(crate) fn ruta_ejecutable(pid: i32) -> Option<String> {
    match corto_nativo(pid) {
        ResultadoCorto::Encontrado { ruta, .. } => Some(ruta),
        ResultadoCorto::NoDisponible | ResultadoCorto::RutaNoDisponible => None,
    }
}

/// `proc_regionwithpathinfo` (`<sys/proc_info.h>`, 1272 bytes), que la libc no expone: una región de memoria y el archivo
/// que la respalda. La variante 22 salta de archivo en archivo sin recorrer el resto; no está en la cabecera y, si falta, se
/// recorre todo.
const REGION: usize = 1272;
const OFF_RESIDENTES: usize = 36;
const OFF_DIRECCION: usize = 80;
const OFF_TAMANO: usize = 88;
const OFF_RUTA: usize = 248;
const PIDREGIONPATHINFO: libc::c_int = 8;
const PIDREGIONPATHINFO2: libc::c_int = 22;

struct Region {
    direccion: u64,
    fin: u64,
    residentes: u64,
    ruta: String,
}

/// `procesos._region(pid, desde, tipo)`: la primera región desde esa dirección.
fn region(pid: i32, desde: u64, tipo: libc::c_int) -> Option<Region> {
    let mut datos = [0_u8; REGION];
    let largo = libc::c_int::try_from(REGION).ok()?;
    // SAFETY: `datos` es un búfer propio de `largo` bytes, los de `proc_regionwithpathinfo`; escribe a lo sumo esos.
    let leidos =
        unsafe { libc::proc_pidinfo(pid, tipo, desde, datos.as_mut_ptr().cast::<c_void>(), largo) };
    if leidos != largo {
        return None;
    }
    let u64_en = |desde: usize| {
        let bytes = datos.get(desde..desde + 8)?.try_into().ok()?;
        Some(u64::from_ne_bytes(bytes))
    };
    let residentes = datos.get(OFF_RESIDENTES..OFF_RESIDENTES + 4)?;
    let direccion = u64_en(OFF_DIRECCION)?;
    let ruta = CStr::from_bytes_until_nul(datos.get(OFF_RUTA..)?).ok()?;
    Some(Region {
        direccion,
        fin: direccion.checked_add(u64_en(OFF_TAMANO)?)?,
        residentes: u64::from(u32::from_ne_bytes(residentes.try_into().ok()?)),
        ruta: ruta.to_string_lossy().into_owned(),
    })
}

/// Los bytes en memoria de cada archivo que mapea el proceso y que `interesa`; vacío si no se deja leer.
pub(crate) fn archivos_mapeados(
    pid: i32,
    mut interesa: impl FnMut(&str) -> bool,
) -> BTreeMap<String, u64> {
    let pagina = sistema::sysctl_u64(c"hw.pagesize").unwrap_or(16_384);
    let tipo = if region(pid, 0, PIDREGIONPATHINFO2).is_some() {
        PIDREGIONPATHINFO2
    } else {
        PIDREGIONPATHINFO
    };
    let mut archivos = BTreeMap::new();
    let mut desde = 0;
    while let Some(actual) = region(pid, desde, tipo).filter(|r| r.fin > desde) {
        desde = actual.fin;
        if !interesa(&actual.ruta) {
            continue;
        }
        // La variante que salta entre archivos no dice cuántas páginas hay en memoria.
        if let Some(medida) = region(pid, actual.direccion, PIDREGIONPATHINFO)
            .filter(|r| r.direccion == actual.direccion)
        {
            *archivos.entry(actual.ruta).or_insert(0) += medida.residentes * pagina;
        }
    }
    archivos
}

/// La línea de órdenes de `pid`, con sus argumentos separados por espacios como en `ps`; vacía si no se deja leer.
pub(crate) fn orden(pid: u32) -> String {
    i32::try_from(pid).map_or_else(|_| String::new(), |pid| argumentos(pid).join(" "))
}

/// `ps -axo pid=,command=` de los procesos que se dejan leer.
pub(crate) fn ordenes() -> String {
    let mut tabla = String::new();
    for pid in todos().into_iter().filter(|pid| *pid > 0) {
        let orden = argumentos(pid).join(" ").replace('\n', " ");
        if !orden.is_empty() {
            tabla.push_str(&pid.to_string());
            tabla.push(' ');
            tabla.push_str(&orden);
            tabla.push('\n');
        }
    }
    tabla
}

/// Los PID de los procesos cuyo ejecutable se llama `nombre`.
pub(crate) fn con_nombre(nombre: &str) -> Vec<String> {
    let se_llama = |pid: &i32| {
        ruta_ejecutable(*pid).is_some_and(|ruta| ruta.rsplit('/').next() == Some(nombre))
    };
    let suyos = todos().into_iter().filter(|pid| *pid > 0).filter(se_llama);
    suyos.map(|pid| pid.to_string()).collect()
}

/// Los hijos directos de `pid` (`pgrep -P`).
#[must_use]
pub fn hijos(pid: i64) -> Vec<i64> {
    let tabla = tabla().into_iter();
    tabla
        .filter(|(_, (padre, _))| i64::from(*padre) == pid)
        .map(|(hijo, _)| i64::from(hijo))
        .collect()
}

/// Los argumentos con los que se lanzó el proceso (`KERN_PROCARGS2`), sin el entorno; vacío si no se dejan leer.
pub(crate) fn argumentos(pid: i32) -> Vec<String> {
    let mut consulta = [libc::CTL_KERN, libc::KERN_PROCARGS2, pid];
    let mut leer = |destino: *mut c_void, largo: &mut usize| {
        // SAFETY: `consulta` son los tres enteros que pide `KERN_PROCARGS2` y `destino`, nulo o un búfer de `largo` bytes; no
        // se escribe ningún valor nuevo.
        let codigo = unsafe {
            libc::sysctl(
                consulta.as_mut_ptr(),
                3,
                destino,
                std::ptr::from_mut(largo),
                std::ptr::null_mut(),
                0,
            )
        };
        codigo == 0
    };
    let mut largo = 0;
    if !leer(std::ptr::null_mut(), &mut largo) {
        return Vec::new();
    }
    let mut datos = vec![0_u8; largo];
    if !leer(datos.as_mut_ptr().cast::<c_void>(), &mut largo) {
        return Vec::new();
    }
    datos.truncate(largo);
    partir_argumentos(&datos).unwrap_or_default()
}

/// Tras el número de argumentos van la ruta del ejecutable, ceros de relleno y los argumentos, cada uno con su cero.
fn partir_argumentos(datos: &[u8]) -> Option<Vec<String>> {
    let (cuantos, resto) = datos.split_first_chunk::<4>()?;
    let cuantos = usize::try_from(i32::from_ne_bytes(*cuantos)).ok()?;
    let resto = resto.get(resto.iter().position(|b| *b == 0)?..)?;
    let resto = resto.get(resto.iter().position(|b| *b != 0)?..)?;
    Some(
        resto
            .split(|b| *b == 0)
            .take(cuantos)
            .map(|a| String::from_utf8_lossy(a).into_owned())
            .collect(),
    )
}

/// Nombre que se reporta para el zombi: el `comm` que `ps` muestra para un proceso muerto sin
/// recoger. Sólo puede diferir el texto del nombre (el padre sí coincide con `ps`); queda
/// anotado en el ADR.
const ZOMBIE_NOMBRE: &str = "<defunct>";

/// Tamaño del búfer para la entrada `kinfo_proc` que devuelve `sysctl KERN_PROC_PID` en macOS.
/// La entrada real mide 648 bytes (verificado en esta máquina); el búfer es mayor para que la
/// llamada no falle si la entrada crece en otro sistema.
const KINFO_PROC_BUF: usize = 1024;

/// Desplazamiento, en bytes, del `e_ppid` (PID del padre) dentro de la entrada `kinfo_proc`:
/// corresponde a `kp_eproc.e_ppid`. La libc no expone `kinfo_proc` ni `e_ppid`, así que se lee
/// el desplazamiento crudo; verificado en esta máquina (desplazamiento 560 de una entrada de 648
/// bytes, con el padre del zombi en ese sitio).
const E_PPID_OFSET: usize = 560;

/// Desplazamientos, en bytes, de `p_stat` (estado del proceso) y `p_pid` (PID) dentro de la
/// entrada `kinfo_proc`, verificados en esta máquina: `p_stat` en 36 y `p_pid` en 40. Se leen
/// antes de fiarse de `e_ppid`, así una entrada que no es la pedida o que no es un zombi devuelve
/// `None` en vez de un padre basura.
const P_STAT_OFSET: usize = 36;
const P_PID_OFSET: usize = 40;

/// Valor de `p_stat` de un zombi (`SZOMB`): sólo una entrada en este estado tiene un `e_ppid`
/// con sentido.
const SZOMB: u8 = 5;

/// PID del padre del zombi vía `sysctl KERN_PROC_PID`. El zombi ya no lo devuelve
/// `proc_pidinfo` (SHORTBSDINFO devuelve 0), pero sigue en la tabla de procesos hasta que se
/// recoge, y `sysctl` todavía lee su entrada.
fn padre_de_zombi(pid: libc::pid_t) -> Option<i64> {
    let mut mib = [libc::CTL_KERN, libc::KERN_PROC, libc::KERN_PROC_PID, pid];
    let mut buf = [0u8; KINFO_PROC_BUF];
    let mut tam = libc::size_t::try_from(KINFO_PROC_BUF).ok()?;
    // SAFETY: `mib` es un array válido de cuatro `c_int` (CTL_KERN, KERN_PROC, KERN_PROC_PID,
    // pid) y `namelen` es su longitud (4); `buf` es un búfer de `KINFO_PROC_BUF` bytes cero y
    // `tam` su longitud, así que `sysctl` escribe a lo sumo esos bytes y actualiza `tam` con el
    // tamaño real de la entrada. `newp` es nulo y `newlen` 0 (llamada de sólo lectura).
    let r = unsafe {
        libc::sysctl(
            mib.as_mut_ptr(),
            4,
            buf.as_mut_ptr().cast::<c_void>(),
            std::ptr::addr_of_mut!(tam),
            std::ptr::null_mut(),
            0,
        )
    };
    if r != 0 {
        return None;
    }
    padre_de_entrada(&buf[..tam.min(KINFO_PROC_BUF)], pid)
}

/// Extrae el padre del zombi de una entrada cruda de `kinfo_proc`, validando que `p_pid@40`
/// coincide con `pid` y que `p_stat@36` es `SZOMB` (5) antes de leer `e_ppid@560`. Devuelve
/// `None` si la entrada es demasiado corta, no es el proceso pedido o no es un zombi (entonces
/// `e_ppid` no tiene sentido).
fn padre_de_entrada(buf: &[u8], pid: libc::pid_t) -> Option<i64> {
    if buf.len() < E_PPID_OFSET + 4 {
        return None;
    }
    let mut bytes = [0u8; 4];
    bytes.copy_from_slice(&buf[P_PID_OFSET..P_PID_OFSET + 4]);
    if i64::from(i32::from_ne_bytes(bytes)) != i64::from(pid) {
        return None; // la entrada no es el proceso pedido
    }
    if buf[P_STAT_OFSET] != SZOMB {
        return None; // no es un zombi: e_ppid no tiene sentido
    }
    bytes.copy_from_slice(&buf[E_PPID_OFSET..E_PPID_OFSET + 4]);
    Some(i64::from(i32::from_ne_bytes(bytes)))
}

#[cfg(test)]
mod pruebas {
    use super::*;
    use std::path::PathBuf;
    use std::sync::atomic::{AtomicUsize, Ordering};

    /// Un socket sin nombre lleva la ruta vacía: no es el de un archivo que no existe.
    #[test]
    fn el_dueno_de_un_socket_de_archivo() {
        // Con nombre corto: la ruta de un socket no admite más de 104 bytes.
        let ruta = std::env::temp_dir().join(format!("brida-{}.sock", std::process::id()));
        let texto = ruta.to_string_lossy().into_owned();
        let _sin_nombre = std::os::unix::net::UnixStream::pair().expect("pareja");
        assert_eq!(dueno_del_socket(&texto), Ok(None));
        assert_eq!(dueno_del_socket(""), Ok(None));
        let escucha = std::os::unix::net::UnixListener::bind(&ruta).expect("socket");
        let dueno = dueno_del_socket(&texto);
        drop(escucha);
        std::fs::remove_file(&ruta).expect("borrar el socket");
        assert_eq!(dueno, Ok(Some(i64::from(std::process::id()))));
    }

    /// El cliente de una conexión de verdad, en otro proceso, y ninguno si la conexión es de este.
    #[test]
    fn el_proceso_al_otro_lado_de_una_conexion() {
        let escucha = std::net::TcpListener::bind("127.0.0.1:0").expect("puerto efímero");
        let puerto = escucha.local_addr().expect("dirección").port();
        let mut cliente = std::process::Command::new("/usr/bin/nc")
            .args(["127.0.0.1", &puerto.to_string()])
            .stdin(std::process::Stdio::piped())
            .stdout(std::process::Stdio::null())
            .spawn()
            .expect("nc");
        let (_conexion, suyo) = escucha.accept().expect("conexión");
        let hallado = cliente_de(suyo.port(), puerto);
        let otro_puerto = cliente_de(suyo.port(), puerto.wrapping_add(1));
        let atendiendo = con_clientes(puerto);
        cliente.kill().expect("cerrar nc");
        cliente.wait().expect("recoger nc");
        assert_eq!(hallado, Some(i64::from(cliente.id())));
        assert_eq!(otro_puerto, None);
        assert!(atendiendo);
        assert!(!con_clientes(puerto), "su cliente ya se fue");
        let propia = std::net::TcpStream::connect(("127.0.0.1", puerto)).expect("conexión propia");
        let desde = propia.local_addr().expect("dirección").port();
        assert_eq!(
            cliente_de(desde, puerto),
            None,
            "el gestor no es su cliente"
        );
    }

    /// Un proceso recién lanzado tiene, hasta su `exec`, copia de las conexiones de quien lo lanza: no es su cliente.
    #[test]
    fn quien_hereda_una_conexion_no_es_el_cliente() {
        let escucha = std::net::TcpListener::bind("127.0.0.1:0").expect("puerto efímero");
        let puerto = escucha.local_addr().expect("dirección").port();
        let propia = std::net::TcpStream::connect(("127.0.0.1", puerto)).expect("conexión propia");
        let desde = propia.local_addr().expect("dirección").port();
        let copia = std::os::fd::OwnedFd::from(propia.try_clone().expect("copia"));
        let mut heredero = std::process::Command::new("/bin/sleep")
            .arg("30")
            .stdin(std::process::Stdio::from(copia))
            .spawn()
            .expect("sleep");
        let hallado = cliente_de(desde, puerto);
        let atendiendo = con_clientes(puerto);
        heredero.kill().expect("cerrar sleep");
        heredero.wait().expect("recoger sleep");
        assert_eq!(hallado, None);
        assert!(!atendiendo, "la conexión es del gestor");
    }

    /// Quien nace justo al abrirse una conexión se queda con su copia, y aquí y en el servidor ya se ha cerrado.
    #[test]
    fn una_conexion_que_el_servidor_ya_ha_cerrado_no_es_de_un_cliente() {
        let escucha = std::net::TcpListener::bind("127.0.0.1:0").expect("puerto efímero");
        let puerto = escucha.local_addr().expect("dirección").port();
        let propia = std::net::TcpStream::connect(("127.0.0.1", puerto)).expect("conexión propia");
        let (conexion, _) = escucha.accept().expect("conexión");
        let mut heredero = std::process::Command::new("/bin/sleep")
            .arg("30")
            .stdin(std::process::Stdio::from(std::os::fd::OwnedFd::from(
                propia,
            )))
            .spawn()
            .expect("sleep");
        let esperando = con_clientes(puerto);
        drop(conexion);
        let limite = std::time::Instant::now() + std::time::Duration::from_secs(5);
        while con_clientes(puerto) && std::time::Instant::now() < limite {
            std::thread::sleep(std::time::Duration::from_millis(50));
        }
        let cerrada = con_clientes(puerto);
        heredero.kill().expect("cerrar sleep");
        heredero.wait().expect("recoger sleep");
        assert!(
            esperando,
            "mientras el servidor no cierra, puede estar esperando la respuesta"
        );
        assert!(!cerrada);
    }

    /// Lo mismo con una conexión que aquí ya se ha cerrado: mientras no llega a su `exec`, su copia sigue abierta.
    #[test]
    fn quien_no_ha_llegado_a_su_exec_no_es_cliente() {
        use std::os::unix::process::CommandExt as _;
        let escucha = std::net::TcpListener::bind("127.0.0.1:0").expect("puerto efímero");
        let puerto = escucha.local_addr().expect("dirección").port();
        let propia = std::net::TcpStream::connect(("127.0.0.1", puerto)).expect("conexión propia");
        let mut orden = std::process::Command::new("/usr/bin/true");
        let tarda = || {
            // SAFETY: `usleep` no toca memoria.
            unsafe { libc::usleep(1_500_000) };
            Ok(())
        };
        // SAFETY: `tarda` solo llama a `usleep`, que se puede usar entre el `fork` y el `exec`.
        unsafe { orden.pre_exec(tarda) };
        let lanzado = std::thread::spawn(move || orden.status());
        std::thread::sleep(std::time::Duration::from_millis(500));
        drop(propia);
        assert!(!con_clientes(puerto));
        assert!(lanzado.join().expect("hilo").expect("true").success());
    }

    const PID_PROPIO_SINTETICO: u32 = 71_001;
    const PID_AJENO_SINTETICO: u32 = 71_003;
    const PID_ZOMBI_SINTETICO: u32 = 71_004;
    const PID_ESPACIOS_SINTETICO: u32 = 71_005;
    const PID_LARGO_SINTETICO: u32 = 71_006;
    const PID_BORRADO_SINTETICO: u32 = 71_007;
    const PID_AUSENTE_SINTETICO: u32 = 71_999;

    /// TSV compartido por el lector nativo falso y el ejecutable ps falso.
    struct EscenarioFalso {
        carpeta: PathBuf,
        tsv: PathBuf,
        ps: PathBuf,
    }

    impl EscenarioFalso {
        fn nuevo() -> Self {
            let carpeta = temporal("procesos-sinteticos");
            let tsv = carpeta.join("procesos.tsv");
            let ps = carpeta.join("ps");
            let ruta_larga = ruta_larga();
            let filas = format!(
                "pid\tppid\ttipo\truta\tcomm\testado\n\
                 71001\t69001\tcorto\t/fixture/brida-nucleo\t/fixture/brida-nucleo\tS\n\
                 71003\t69003\tcorto\t/fixture/ajeno-sintetico\t/fixture/ajeno-sintetico\tS\n\
                 71004\t69004\tzombi\t-\t<defunct>\tZ\n\
                 71005\t69005\tcorto\t/fixture/un directorio/ñandú con espacios\t/fixture/un directorio/ñandú con espacios\tS\n\
                 71006\t69006\tcorto\t{ruta_larga}\t{ruta_larga}\tS\n\
                 71007\t69007\truta_no_disponible\t-\t/fixture/borrado-exe\tS\n"
            );
            std::fs::write(&tsv, filas).expect("escribir TSV sintético");
            std::fs::write(
                &ps,
                r#"#!/bin/sh
set -eu
[ -n "$BRIDA_PS_TSV" ] && [ -f "$BRIDA_PS_TSV" ] || exit 64
formato=
pid=
while [ "$#" -gt 0 ]; do
    case "$1" in
        -o)
            shift
            [ "$#" -gt 0 ] || exit 64
            case "$1" in
                ppid=) formato=ppid ;;
                comm=) formato="$formato+comm" ;;
                state=) formato=state ;;
                *) exit 64 ;;
            esac
            ;;
        -p)
            shift
            [ "$#" -gt 0 ] || exit 64
            pid=$1
            ;;
        *) exit 64 ;;
    esac
    shift
done
case "$formato" in
    ppid+comm|state) ;;
    *) exit 64 ;;
esac
[ "$pid" -gt 0 ] 2>/dev/null || exit 64
tab=$(printf '\t')
while IFS="$tab" read -r fila_pid fila_ppid tipo fila_ruta fila_comm fila_estado; do
    [ "$fila_pid" = "$pid" ] || continue
    case "$formato" in
        ppid+comm)
            case "$tipo" in
                corto|zombi|ruta_no_disponible)
                    printf '%s %s\n' "$fila_ppid" "$fila_comm"
                    exit 0
                    ;;
                *) exit 1 ;;
            esac
            ;;
        state)
            printf '%s\n' "$fila_estado"
            exit 0
            ;;
    esac
done < "$BRIDA_PS_TSV"
exit 1
"#,
            )
            .expect("escribir el doble de ps");
            let mut permisos = std::fs::metadata(&ps)
                .expect("leer permisos del doble de ps")
                .permissions();
            #[cfg(unix)]
            {
                use std::os::unix::fs::PermissionsExt;
                permisos.set_mode(0o700);
            }
            std::fs::set_permissions(&ps, permisos).expect("habilitar el doble de ps");
            Self { carpeta, tsv, ps }
        }

        fn fila(&self, pid: libc::pid_t) -> Option<Vec<String>> {
            let contenido = std::fs::read_to_string(&self.tsv).expect("leer TSV sintético");
            contenido.lines().skip(1).find_map(|linea| {
                let columnas: Vec<_> = linea.split('\t').collect();
                if columnas.len() != 6 || columnas[0].parse::<libc::pid_t>().ok()? != pid {
                    return None;
                }
                Some(
                    columnas
                        .iter()
                        .map(|columna| (*columna).to_owned())
                        .collect(),
                )
            })
        }

        fn corto(&self, pid: libc::pid_t) -> ResultadoCorto {
            let Some(fila) = self.fila(pid) else {
                return ResultadoCorto::NoDisponible;
            };
            let padre = fila[1].parse().expect("ppid sintético");
            match fila[2].as_str() {
                "corto" => ResultadoCorto::Encontrado {
                    padre,
                    ruta: fila[3].clone(),
                },
                "ruta_no_disponible" => ResultadoCorto::RutaNoDisponible,
                _ => ResultadoCorto::NoDisponible,
            }
        }

        fn padre_zombi(&self, pid: libc::pid_t) -> Option<i64> {
            let fila = self.fila(pid)?;
            if fila[2] == "zombi" && fila[5] == "Z" {
                Some(fila[1].parse().expect("ppid sintético"))
            } else {
                None
            }
        }

        fn resolver(&self, pid: u32) -> Option<(i64, String)> {
            padre_y_ruta_con(pid, |pid| self.corto(pid), |pid| self.padre_zombi(pid))
        }

        fn ps_ppid_y_comm(&self, pid: u32) -> Option<(i64, String)> {
            let salida = std::process::Command::new(&self.ps)
                .env_clear()
                .env("BRIDA_PS_TSV", &self.tsv)
                .args(["-o", "ppid=", "-o", "comm=", "-p", &pid.to_string()])
                .output()
                .ok()?;
            if !salida.status.success() {
                return None;
            }
            let limpia = String::from_utf8_lossy(&salida.stdout).trim().to_owned();
            let corte = limpia.find(char::is_whitespace)?;
            let (padre, resto) = limpia.split_at(corte);
            Some((padre.parse().ok()?, resto.trim_start().to_owned()))
        }

        fn ps_estado(&self, pid: u32) -> Option<String> {
            let salida = std::process::Command::new(&self.ps)
                .env_clear()
                .env("BRIDA_PS_TSV", &self.tsv)
                .args(["-o", "state=", "-p", &pid.to_string()])
                .output()
                .ok()?;
            salida
                .status
                .success()
                .then(|| String::from_utf8_lossy(&salida.stdout).trim().to_owned())
        }
    }

    impl Drop for EscenarioFalso {
        fn drop(&mut self) {
            if let Err(error) = std::fs::remove_dir_all(&self.carpeta) {
                eprintln!(
                    "no se pudo limpiar el escenario sintético {}: {error}",
                    self.carpeta.display()
                );
            }
        }
    }

    fn temporal(nombre: &str) -> PathBuf {
        static SECUENCIA: AtomicUsize = AtomicUsize::new(0);
        let nanos = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .expect("reloj")
            .as_nanos();
        let secuencia = SECUENCIA.fetch_add(1, Ordering::Relaxed);
        let ruta = std::env::temp_dir().join(format!("brida-libproc-{nombre}-{nanos}-{secuencia}"));
        std::fs::create_dir(&ruta).expect("crear temporal del test");
        ruta
    }

    fn ruta_larga() -> String {
        format!("/fixture/{}", "largo".repeat(40))
    }

    #[test]
    fn el_propio_proceso_coincide_con_ps() {
        let escenario = EscenarioFalso::nuevo();
        let nativo = escenario
            .resolver(PID_PROPIO_SINTETICO)
            .expect("fila sintética del escenario propio");
        assert_eq!(Some(nativo), escenario.ps_ppid_y_comm(PID_PROPIO_SINTETICO));
    }

    #[test]
    fn el_pid_inexistente_no_da_nada() {
        let escenario = EscenarioFalso::nuevo();
        assert_eq!(escenario.resolver(PID_AUSENTE_SINTETICO), None);
        assert_eq!(escenario.ps_ppid_y_comm(PID_AUSENTE_SINTETICO), None);
    }

    #[test]
    fn el_pid_cero_o_negativo_no_se_consulta() {
        assert_eq!(
            padre_y_ruta_con(
                0,
                |_| panic!("PID inválido: no debe consultarse el adaptador"),
                |_| panic!("PID inválido: no debe consultarse el adaptador")
            ),
            None
        );
        assert_eq!(
            padre_y_ruta_con(
                u32::MAX,
                |_| panic!("PID inválido: no debe consultarse el adaptador"),
                |_| panic!("PID inválido: no debe consultarse el adaptador")
            ),
            None,
            "la conversión fallida tampoco consulta los adaptadores"
        );
    }

    #[test]
    fn el_proceso_de_otro_usuario_da_el_mismo_padre_que_ps() {
        // PID y proceso ajeno simulados en TSV: no se consulta el PID 1 ni otro proceso real.
        let escenario = EscenarioFalso::nuevo();
        let nativo = escenario
            .resolver(PID_AJENO_SINTETICO)
            .expect("fila sintética del proceso ajeno");
        let del_ps = escenario
            .ps_ppid_y_comm(PID_AJENO_SINTETICO)
            .expect("el doble de ps acepta solo el PID sintético registrado");
        assert_eq!(
            nativo.0, del_ps.0,
            "el padre sintético ajeno coincide: adaptador {}, ps falso {}",
            nativo.0, del_ps.0
        );
    }

    #[test]
    fn el_zombi_da_el_mismo_padre_que_ps() {
        let escenario = EscenarioFalso::nuevo();
        let estado = escenario
            .ps_estado(PID_ZOMBI_SINTETICO)
            .expect("estado del doble de ps");
        assert!(
            estado.starts_with('Z'),
            "la fila sintética debería estar en zombi: {estado}"
        );
        let nativo = escenario
            .resolver(PID_ZOMBI_SINTETICO)
            .expect("fila sintética del zombi");
        assert_eq!(
            Some(nativo),
            escenario.ps_ppid_y_comm(PID_ZOMBI_SINTETICO),
            "el padre y el comm sintéticos coinciden con el doble de ps"
        );
    }

    #[test]
    fn la_ruta_con_espacios_y_cone_coincide_con_ps() {
        let escenario = EscenarioFalso::nuevo();
        let nativo = escenario
            .resolver(PID_ESPACIOS_SINTETICO)
            .expect("fila sintética con ruta especial");
        assert!(
            nativo.1.contains('ñ'),
            "la ruta sintética conserva la eñe: {}",
            nativo.1
        );
        assert!(
            nativo.1.contains("un directorio"),
            "la ruta sintética conserva el espacio: {}",
            nativo.1
        );
        assert_eq!(
            Some(nativo),
            escenario.ps_ppid_y_comm(PID_ESPACIOS_SINTETICO)
        );
    }

    #[test]
    fn la_ruta_larga_da_la_ruta_entera() {
        let escenario = EscenarioFalso::nuevo();
        let nombre = "largo".repeat(40);
        let nativo = escenario
            .resolver(PID_LARGO_SINTETICO)
            .expect("fila sintética con ruta larga");
        assert!(
            nativo.1.ends_with(&nombre),
            "el adaptador sintético da la ruta entera: {}",
            nativo.1
        );
        let del_ps = escenario.ps_ppid_y_comm(PID_LARGO_SINTETICO);
        assert_eq!(Some(nativo.0), del_ps.as_ref().map(|p| p.0));
    }

    #[test]
    fn el_ejecutable_borrado_devuelve_nada() {
        // El TSV declara que la ruta no está disponible; no se borra ni abre un ejecutable.
        let escenario = EscenarioFalso::nuevo();
        assert_eq!(
            escenario.resolver(PID_BORRADO_SINTETICO),
            None,
            "una ruta sintética no disponible se mantiene como desconocida"
        );
    }

    /// La entrada sintética acepta el padre solo si el PID coincide y el estado es zombi. En
    /// cualquier otro caso devuelve ausencia.
    #[test]
    fn la_entrada_del_zombi_se_valida_antes_de_leer_su_padre() {
        let mut buf = [0u8; KINFO_PROC_BUF];
        // p_pid@40 = 4242 (PID sintético pedido), p_stat@36 = SZOMB (5), e_ppid@560 = 9001.
        buf[P_PID_OFSET..P_PID_OFSET + 4].copy_from_slice(&4242_i32.to_ne_bytes());
        buf[P_STAT_OFSET] = SZOMB;
        buf[E_PPID_OFSET..E_PPID_OFSET + 4].copy_from_slice(&9001_i32.to_ne_bytes());
        let pid = libc::pid_t::try_from(4242).expect("el PID sintético cabe en pid_t");
        assert_eq!(padre_de_entrada(&buf, pid), Some(9001));
        buf[P_STAT_OFSET] = 2;
        assert_eq!(padre_de_entrada(&buf, pid), None);
        buf[P_STAT_OFSET] = SZOMB;
        buf[P_PID_OFSET..P_PID_OFSET + 4].copy_from_slice(&9999_i32.to_ne_bytes());
        assert_eq!(padre_de_entrada(&buf, pid), None);
        assert_eq!(padre_de_entrada(&buf[..E_PPID_OFSET], pid), None);
    }
}
