//! Llamadas al sistema de macOS que el backend de Python hace con `pwd` y `ctypes`: la cuenta en
//! `getpwuid`/`getpwnam`, la tabla de montajes (`getfsstat`), `statfs` y el UUID del volumen
//! (`getattrlist`). Es el único módulo con `unsafe`; cada bloque explica por qué es correcto.

use std::ffi::{CStr, CString};
use std::fmt::Write as _;
use std::os::unix::ffi::OsStrExt as _;
use std::path::Path;

/// Búfer inicial para `getpwuid_r`/`getpwnam_r`; con `ERANGE` se dobla, como hace `pwd` de Python.
const BUFER_CUENTA: usize = 16 * 1024;
/// Tope del búfer: una entrada de cuenta mayor no es razonable.
const BUFER_CUENTA_MAX: usize = 1024 * 1024;

/// Carpeta personal de la cuenta con ese `uid` según la base de cuentas (`pwd.getpwuid`), o
/// `None` si no hay entrada.
pub(crate) fn home_de_uid(uid: libc::uid_t) -> Option<String> {
    carpeta_de_cuenta(|entrada, bufer, resultado| {
        // SAFETY: los punteros apuntan a `entrada`, al búfer y a `resultado`, vivos durante la
        // llamada; la longitud pasada es la del búfer.
        unsafe {
            libc::getpwuid_r(
                uid,
                entrada,
                bufer.as_mut_ptr().cast(),
                bufer.len(),
                resultado,
            )
        }
    })
}

/// Carpeta personal de la cuenta `nombre` (`pwd.getpwnam`), o `None` si no existe.
pub(crate) fn home_de_usuario(nombre: &str) -> Option<String> {
    let nombre = CString::new(nombre).ok()?;
    carpeta_de_cuenta(|entrada, bufer, resultado| {
        // SAFETY: `nombre` es una cadena C terminada en nulo y viva; los demás punteros apuntan a
        // memoria propia viva durante la llamada, con la longitud real del búfer.
        unsafe {
            libc::getpwnam_r(
                nombre.as_ptr(),
                entrada,
                bufer.as_mut_ptr().cast(),
                bufer.len(),
                resultado,
            )
        }
    })
}

/// Llama a `consulta` (`getpwuid_r` o `getpwnam_r`) con un búfer que crece mientras la respuesta
/// sea `ERANGE`, y devuelve `pw_dir` de la entrada encontrada.
fn carpeta_de_cuenta(
    consulta: impl Fn(*mut libc::passwd, &mut [u8], *mut *mut libc::passwd) -> i32,
) -> Option<String> {
    let mut tamano = BUFER_CUENTA;
    loop {
        let mut bufer = vec![0_u8; tamano];
        // SAFETY: `passwd` es un struct de C plano; todo ceros es un valor válido que la consulta
        // rellena antes de que se lea.
        let mut entrada: libc::passwd = unsafe { std::mem::zeroed() };
        let mut resultado: *mut libc::passwd = std::ptr::null_mut();
        let codigo = consulta(&raw mut entrada, &mut bufer, &raw mut resultado);
        if codigo == libc::ERANGE && tamano < BUFER_CUENTA_MAX {
            tamano *= 2;
            continue;
        }
        if codigo != 0 || resultado.is_null() || entrada.pw_dir.is_null() {
            return None;
        }
        // SAFETY: con código 0 y resultado no nulo, `pw_dir` apunta a una cadena C terminada en
        // nulo dentro de `bufer`, que sigue vivo aquí.
        let carpeta = unsafe { CStr::from_ptr(entrada.pw_dir) };
        return Some(String::from_utf8_lossy(carpeta.to_bytes()).into_owned());
    }
}

/// El `uid` del proceso.
pub(crate) fn uid() -> libc::uid_t {
    // SAFETY: `getuid` no tiene precondiciones y nunca falla.
    unsafe { libc::getuid() }
}

/// Lo que se usa de `struct statfs`: tipo, puntos de montaje y banderas.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct DatosStatfs {
    pub(crate) tipo: String,
    pub(crate) punto: String,
    pub(crate) origen: String,
    pub(crate) banderas: u32,
}

fn texto_c(campo: &[libc::c_char]) -> String {
    let bytes: Vec<u8> = campo
        .iter()
        .take_while(|c| **c != 0)
        .map(|c| c.to_ne_bytes()[0])
        .collect();
    String::from_utf8_lossy(&bytes).into_owned()
}

fn datos_de(crudo: &libc::statfs) -> DatosStatfs {
    DatosStatfs {
        tipo: texto_c(&crudo.f_fstypename),
        punto: texto_c(&crudo.f_mntonname),
        origen: texto_c(&crudo.f_mntfromname),
        banderas: crudo.f_flags,
    }
}

/// `statfs(ruta)`, o `None` si la llamada falla.
pub(crate) fn statfs(ruta: &Path) -> Option<DatosStatfs> {
    let ruta = CString::new(ruta.as_os_str().as_bytes()).ok()?;
    // SAFETY: `statfs` es un struct de C plano; todo ceros es válido y la llamada lo rellena.
    let mut crudo: libc::statfs = unsafe { std::mem::zeroed() };
    // SAFETY: `ruta` es una cadena C viva y `crudo` un destino propio del tamaño correcto.
    let codigo = unsafe { libc::statfs(ruta.as_ptr(), &raw mut crudo) };
    (codigo == 0).then(|| datos_de(&crudo))
}

/// La tabla de montajes con `getfsstat(MNT_NOWAIT)`: no pregunta a ningún sistema de archivos.
/// `None` si no se puede leer, como `_leer_tabla_montajes` de Python.
pub(crate) fn tabla_montajes() -> Option<Vec<DatosStatfs>> {
    for _ in 0..3 {
        // SAFETY: con puntero nulo y tamaño 0, `getfsstat` solo devuelve cuántos montajes hay.
        let cantidad = unsafe { libc::getfsstat(std::ptr::null_mut(), 0, libc::MNT_NOWAIT) };
        let cantidad = usize::try_from(cantidad).ok()?;
        let capacidad = cantidad + 8;
        // SAFETY: struct de C plano; todo ceros es un valor válido.
        let vacio: libc::statfs = unsafe { std::mem::zeroed() };
        let mut tabla = vec![vacio; capacidad];
        let bytes = i32::try_from(capacidad * std::mem::size_of::<libc::statfs>()).ok()?;
        // SAFETY: `tabla` tiene `capacidad` elementos y `bytes` es exactamente su tamaño en bytes.
        let leidos = unsafe { libc::getfsstat(tabla.as_mut_ptr(), bytes, libc::MNT_NOWAIT) };
        let leidos = usize::try_from(leidos).ok()?;
        if leidos < capacidad {
            tabla.truncate(leidos);
            return Some(tabla.iter().map(datos_de).collect());
        }
    }
    None
}

/// El UUID del volumen que contiene `ruta` (`getattrlist` con `ATTR_VOL_UUID`), en mayúsculas y
/// con guiones; `None` si no se puede leer o es todo ceros. Igual que `_uuid_nativo_del_volumen`.
pub(crate) fn uuid_del_volumen(ruta: &Path) -> Option<String> {
    let ruta = CString::new(ruta.as_os_str().as_bytes()).ok()?;
    let mut atributos = libc::attrlist {
        bitmapcount: libc::ATTR_BIT_MAP_COUNT,
        reserved: 0,
        commonattr: 0,
        volattr: libc::ATTR_VOL_INFO | libc::ATTR_VOL_UUID,
        dirattr: 0,
        fileattr: 0,
        forkattr: 0,
    };
    let mut bufer = [0_u8; 64];
    // SAFETY: `ruta` es una cadena C viva, `atributos` un `attrlist` válido y el búfer mide lo
    // que se declara; la llamada solo escribe dentro de él.
    let codigo = unsafe {
        libc::getattrlist(
            ruta.as_ptr(),
            (&raw mut atributos).cast(),
            bufer.as_mut_ptr().cast(),
            bufer.len(),
            0,
        )
    };
    if codigo != 0 {
        return None;
    }
    // Como el original, no se mira el campo de longitud: el búfer empieza a ceros y un UUID que no
    // llegó se queda en ceros, que se descarta abajo.
    let crudo = bufer.get(4..20)?;
    if crudo.iter().all(|b| *b == 0) {
        return None;
    }
    let hex = crudo.iter().fold(String::new(), |mut hex, b| {
        let _ = write!(hex, "{b:02X}");
        hex
    });
    Some(format!(
        "{}-{}-{}-{}-{}",
        hex.get(0..8)?,
        hex.get(8..12)?,
        hex.get(12..16)?,
        hex.get(16..20)?,
        hex.get(20..32)?
    ))
}

/// `sysctl_u64(nombre)` de `procesos.py`: un entero de hasta 64 bits de `sysctlbyname`, leído en
/// un búfer de 8 bytes a cero (un valor de 32 bits ocupa la mitad baja), o `None` si falla.
pub(crate) fn sysctl_u64(nombre: &CStr) -> Option<u64> {
    let mut valor: u64 = 0;
    let mut largo = std::mem::size_of::<u64>();
    // SAFETY: `nombre` es una cadena C viva; `valor` y `largo` son un destino propio de 8 bytes y
    // su tamaño, y no se escribe ningún valor nuevo (puntero nulo y longitud 0).
    let codigo = unsafe {
        libc::sysctlbyname(
            nombre.as_ptr(),
            std::ptr::from_mut(&mut valor).cast(),
            &raw mut largo,
            std::ptr::null_mut(),
            0,
        )
    };
    (codigo == 0).then_some(valor)
}

/// `host_statistics64(HOST_VM_INFO64)`: las páginas de memoria del Mac por su uso.
pub(crate) fn estadisticas_vm() -> Option<libc::vm_statistics64> {
    // SAFETY: `vm_statistics64` es un struct de C plano; todo ceros es válido y la llamada lo rellena.
    let mut datos: libc::vm_statistics64 = unsafe { std::mem::zeroed() };
    let mut cuantos = libc::HOST_VM_INFO64_COUNT;
    #[expect(
        deprecated,
        reason = "la libc remite a otra dependencia para una llamada"
    )]
    // SAFETY: `mach_host_self` no recibe argumentos.
    let mac = unsafe { libc::mach_host_self() };
    // SAFETY: el destino es un `vm_statistics64` propio y `cuantos`, su tamaño en enteros, como pide `HOST_VM_INFO64`.
    let codigo = unsafe {
        libc::host_statistics64(
            mac,
            libc::HOST_VM_INFO64,
            std::ptr::from_mut(&mut datos).cast(),
            &raw mut cuantos,
        )
    };
    (codigo == libc::KERN_SUCCESS).then_some(datos)
}

/// `proc_pid_rusage(pid, RUSAGE_INFO_V4)`, o `None` si el proceso no existe o no se puede
/// consultar.
fn uso_del_proceso(pid: i32) -> Option<libc::rusage_info_v4> {
    // SAFETY: `rusage_info_v4` es un struct de C plano; todo ceros es válido y la llamada lo
    // rellena.
    let mut uso: libc::rusage_info_v4 = unsafe { std::mem::zeroed() };
    // SAFETY: el destino es un `rusage_info_v4` propio y vivo, el tamaño que pide la versión 4.
    let codigo = unsafe {
        libc::proc_pid_rusage(
            pid,
            libc::RUSAGE_INFO_V4,
            std::ptr::from_mut(&mut uso).cast(),
        )
    };
    (codigo == 0).then_some(uso)
}

/// `os.getpgid(pid)`: el grupo del proceso, o `None` si no existe o no se puede consultar.
pub(crate) fn grupo(pid: i32) -> Option<i32> {
    // SAFETY: `getpgid` solo recibe un entero y no toca memoria del proceso.
    let grupo = unsafe { libc::getpgid(pid) };
    (grupo >= 0).then_some(grupo)
}

/// `ri_phys_footprint`: la memoria física del proceso, con los búferes de Metal.
pub(crate) fn huella_bytes(pid: i32) -> Option<u64> {
    uso_del_proceso(pid).map(|uso| uso.ri_phys_footprint)
}

/// La huella y la memoria residente del proceso, en bytes: la residente cuenta también los archivos que mapea.
pub(crate) fn huella_y_residente(pid: i32) -> Option<(u64, u64)> {
    uso_del_proceso(pid).map(|uso| (uso.ri_phys_footprint, uso.ri_resident_size))
}

/// `ri_proc_start_abstime`: la marca de inicio del proceso, que distingue un PID reutilizado de
/// su dueño anterior.
pub(crate) fn inicio_abstime(pid: i32) -> Option<u64> {
    uso_del_proceso(pid).map(|uso| uso.ri_proc_start_abstime)
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn la_cuenta_del_proceso_tiene_carpeta() {
        let carpeta = home_de_uid(uid());
        assert!(
            carpeta.is_some_and(|c| c.starts_with('/')),
            "la cuenta del proceso debe tener una carpeta absoluta"
        );
        assert_eq!(
            home_de_usuario("usuario-que-no-existe-en-brida"),
            None,
            "una cuenta inexistente no tiene carpeta"
        );
    }

    #[test]
    fn la_tabla_de_montajes_incluye_la_raiz() {
        let tabla = tabla_montajes().unwrap_or_default();
        assert!(
            tabla.iter().any(|m| m.punto == "/"),
            "la tabla de montajes debe incluir «/»"
        );
        let raiz = statfs(Path::new("/"));
        assert!(raiz.is_some(), "statfs de «/» debe responder");
    }

    #[test]
    fn la_memoria_y_la_huella_se_leen_del_sistema() {
        assert!(
            sysctl_u64(c"hw.memsize").is_some_and(|ram| ram > 0),
            "la RAM se lee"
        );
        assert_eq!(
            sysctl_u64(c"no.existe.en.brida"),
            None,
            "un nombre que no existe"
        );
        let propio = i32::try_from(std::process::id()).unwrap_or_default();
        assert!(
            huella_bytes(propio).is_some_and(|b| b > 0),
            "la huella propia se lee"
        );
        assert_eq!(huella_bytes(-1), None, "un PID imposible no tiene huella");
        assert!(
            inicio_abstime(propio).is_some_and(|marca| marca > 0),
            "el proceso propio tiene marca de inicio"
        );
        assert_eq!(inicio_abstime(-1), None, "un PID imposible no tiene marca");
    }
}
