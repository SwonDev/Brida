//! Quién hay al otro lado de un socket: Brida, este mismo ayudante u otro programa cualquiera de la cuenta.
//!
//! macOS puede haber dado permisos a la sesión (Documentos, discos). Sin mirar quién la maneja, cualquier programa de la cuenta
//! los usaría escribiendo en ella. Se exige el mismo requisito que la app usa para sí misma (`identidad_requisito_sellado`, en
//! `App/scripts/identidad-firma.sh`). Una Brida firmada ad hoc no tiene con qué distinguirse: entonces basta con ser la misma cuenta.

use std::{
    io,
    os::{fd::AsRawFd, unix::net::UnixStream},
    ptr,
};

use brida_terminal_protocolo::{self as protocolo, Reto};
use core_foundation::{
    array::CFArray,
    base::{CFType, TCFType},
    data::CFData,
    dictionary::{CFDictionary, CFDictionaryRef},
    string::{CFString, CFStringRef},
};
use security_framework::{
    certificate::SecCertificate,
    os::macos::code_signing::{Flags, GuestAttributes, SecCode, SecRequirement},
};
use security_framework_sys::code_signing::{SecCSFlags, SecCodeRef};

/// Lo que `App/scripts/firma-bundle.sh` añade al identificador de la app para firmar este ayudante.
const SUFIJO: &str = ".brida-terminal-sesion";
/// `kSecCSSigningInformation`: que cuente también los certificados.
const CON_CERTIFICADOS: SecCSFlags = 1 << 1;

unsafe extern "C" {
    static kSecCodeInfoIdentifier: CFStringRef;
    static kSecCodeInfoTeamIdentifier: CFStringRef;
    static kSecCodeInfoCertificates: CFStringRef;
    fn SecCodeCopySigningInformation(
        codigo: SecCodeRef,
        opciones: SecCSFlags,
        datos: *mut CFDictionaryRef,
    ) -> i32;
    fn CC_SHA1(datos: *const u8, largo: u32, huella: *mut u8) -> *mut u8;
}

/// Lo que puede pedir quien se conecta.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum Rol {
    /// Brida: todo.
    App,
    /// Este ayudante, al listar o terminar sesiones: preguntar y terminar, nunca escribir en el programa.
    Ayudante,
}

/// Con qué se comprueba. Se calcula una vez, al nacer: tras actualizar Brida, en su ruta hay ya otro archivo.
pub(crate) struct Guardia(Option<Requisitos>);

/// En texto, porque los de Security no se pueden compartir entre hilos. Se ha comprobado que se entienden.
struct Requisitos {
    app: String,
    ayudante: String,
}

impl Guardia {
    /// La de este ejecutable. Con firma de verdad y sin poder construir el requisito, falla: no se sigue sin comprobar.
    pub(crate) fn propia() -> io::Result<Self> {
        let yo = SecCode::for_self(Flags::NONE).map_err(io::Error::other)?;
        let mut datos = ptr::null();
        // SAFETY: `yo` es válido y `datos` recibe un diccionario que hay que soltar, de lo que se ocupa la envoltura.
        let datos: CFDictionary<CFString, CFType> = unsafe {
            let codigo = SecCodeCopySigningInformation(
                yo.as_concrete_TypeRef(),
                CON_CERTIFICADOS,
                &raw mut datos,
            );
            if codigo != 0 || datos.is_null() {
                return Err(io::Error::other(format!(
                    "no se puede leer la firma propia ({codigo})"
                )));
            }
            CFDictionary::wrap_under_create_rule(datos)
        };
        // SAFETY: las tres claves son constantes de Security.
        let (identificador, equipo, certificados) = unsafe {
            (
                texto(&datos, kSecCodeInfoIdentifier),
                texto(&datos, kSecCodeInfoTeamIdentifier),
                valor(&datos, kSecCodeInfoCertificates),
            )
        };
        let Some(hoja) = certificados.and_then(|c| huella_de_la_hoja(&c)) else {
            return Ok(Self(None));
        };
        let app = identificador
            .as_deref()
            .and_then(|i| i.strip_suffix(SUFIJO))
            .ok_or_else(|| io::Error::other("la firma no es la de una sesión de Brida"))?;
        let requisitos = Requisitos {
            app: requisito(app, equipo.as_deref(), &hoja),
            ayudante: requisito(&format!("{app}{SUFIJO}"), equipo.as_deref(), &hoja),
        };
        for texto in [&requisitos.app, &requisitos.ayudante] {
            texto.parse::<SecRequirement>().map_err(io::Error::other)?;
        }
        Ok(Self(Some(requisitos)))
    }

    /// Quién es y qué contesta a un reto, o nada si no es de Brida o no contesta. `retar` lo manda y devuelve la respuesta.
    ///
    /// Se mira antes y después de contestar: tiene que ser el mismo proceso, y sin haberse convertido en otro programa entre medias.
    pub(crate) fn recibir(
        &self,
        conexion: &UnixStream,
        retar: impl FnOnce(Reto) -> io::Result<Reto>,
    ) -> Option<Rol> {
        let antes = testigo(conexion)?;
        let rol = self.quien(conexion)?;
        let reto = protocolo::reto().ok()?;
        (retar(reto).ok()? == reto && testigo(conexion)? == antes).then_some(rol)
    }

    /// Quien habla por aquí es quien ha lanzado a este ayudante, y no otro al que le hayan prestado el extremo.
    ///
    /// No basta con su número de proceso: quien lanza al ayudante y luego se convierte en Brida con `exec` lo conserva. macOS cambia
    /// entonces la versión del proceso, y cada hijo recuerda la que tenía su padre al crearlo.
    ///
    /// La orden la lee el hijo que ya no responde por Brida ([`crate::lanzar`]): quien lanza es el padre de su padre.
    pub(crate) fn es_quien_lanza(conexion: &UnixStream) -> bool {
        // SAFETY: `getppid` no falla ni toca memoria.
        let lanzo = version_de_quien_creo(unsafe { libc::getppid() });
        // La versión es el último de los ocho valores del testigo.
        let habla = testigo(conexion).and_then(|t| t[28..].try_into().ok().map(i32::from_ne_bytes));
        lanzo.is_some() && lanzo == habla
    }

    /// Quién es ahora. Que sea la misma cuenta ya lo ha mirado `misma_cuenta`.
    fn quien(&self, conexion: &UnixStream) -> Option<Rol> {
        let Some(requisitos) = &self.0 else {
            return Some(Rol::App);
        };
        let testigo = CFData::from_buffer(&testigo(conexion)?);
        let mut busca = GuestAttributes::new();
        busca.set_audit_token(testigo.as_concrete_TypeRef());
        let codigo = SecCode::copy_guest_with_attribues(None, &busca, Flags::NONE).ok()?;
        let cumple = |requisito: &str| {
            requisito
                .parse()
                .is_ok_and(|r| codigo.check_validity(Flags::NONE, &r).is_ok())
        };
        if cumple(&requisitos.app) {
            Some(Rol::App)
        } else if cumple(&requisitos.ayudante) {
            Some(Rol::Ayudante)
        } else {
            None
        }
    }
}

/// Una app con equipo de Apple cambia de certificado al renovarlo; con uno propio, el certificado es lo único que la distingue.
fn requisito(identificador: &str, equipo: Option<&str>, hoja: &str) -> String {
    match equipo {
        Some(equipo) => format!(
            "identifier \"{identificador}\" and anchor apple generic and certificate leaf[subject.OU] = \"{equipo}\""
        ),
        None => format!("identifier \"{identificador}\" and certificate leaf = H\"{hoja}\""),
    }
}

/// El testigo de auditoría de quien está al otro lado: a diferencia de su número de proceso, no se puede heredar ni repetir.
fn testigo(conexion: &UnixStream) -> Option<[u8; 32]> {
    let mut testigo = [0_u8; 32];
    let mut largo = libc::socklen_t::try_from(testigo.len()).ok()?;
    // SAFETY: el descriptor está abierto y `testigo` tiene el tamaño que se dice.
    let codigo = unsafe {
        libc::getsockopt(
            conexion.as_raw_fd(),
            libc::SOL_LOCAL,
            libc::LOCAL_PEERTOKEN,
            testigo.as_mut_ptr().cast(),
            &raw mut largo,
        )
    };
    (codigo == 0 && largo as usize == testigo.len()).then_some(testigo)
}

/// `struct proc_uniqidentifierinfo` de XNU (`bsd/sys/proc_info_private.h`).
#[repr(C)]
#[derive(Default)]
struct Identidad {
    ejecutable: [u8; 16],
    unico: u64,
    unico_del_padre: u64,
    version: i32,
    version_del_padre: i32,
    reservado: [u64; 2],
}

/// La versión que tenía el padre de `proceso` cuando lo creó. Son únicas mientras el Mac no se reinicie.
fn version_de_quien_creo(proceso: libc::pid_t) -> Option<i32> {
    const PROC_PIDUNIQIDENTIFIERINFO: libc::c_int = 17;
    let mut datos = Identidad::default();
    let largo = libc::c_int::try_from(size_of::<Identidad>()).ok()?;
    // SAFETY: `datos` mide lo que se dice y es lo que escribe esta consulta.
    let escrito = unsafe {
        libc::proc_pidinfo(
            proceso,
            PROC_PIDUNIQIDENTIFIERINFO,
            0,
            (&raw mut datos).cast(),
            largo,
        )
    };
    (escrito == largo && datos.version_del_padre != 0).then_some(datos.version_del_padre)
}

/// # Safety
/// `clave` es una cadena de Core Foundation válida.
unsafe fn valor(datos: &CFDictionary<CFString, CFType>, clave: CFStringRef) -> Option<CFType> {
    // SAFETY: lo asegura quien llama.
    let clave = unsafe { CFString::wrap_under_get_rule(clave) };
    datos.find(&clave).map(|v| v.clone())
}

/// # Safety
/// `clave` es una cadena de Core Foundation válida.
unsafe fn texto(datos: &CFDictionary<CFString, CFType>, clave: CFStringRef) -> Option<String> {
    // SAFETY: lo asegura quien llama.
    let valor = unsafe { valor(datos, clave) }?;
    valor.downcast::<CFString>().map(|t| t.to_string())
}

/// SHA-1 del primer certificado de la cadena, como lo escribe un requisito. Nada si la firma no lleva certificados.
fn huella_de_la_hoja(certificados: &CFType) -> Option<String> {
    let lista = certificados.downcast::<CFArray>()?;
    let primero = *lista.get(0)?;
    // SAFETY: Security documenta la lista como certificados.
    let hoja = unsafe { SecCertificate::wrap_under_get_rule(primero.cast_mut().cast()) }.to_der();
    let mut huella = [0_u8; 20];
    // SAFETY: `huella` mide lo que escribe SHA-1 y `hoja` está entera en memoria.
    unsafe {
        CC_SHA1(
            hoja.as_ptr(),
            u32::try_from(hoja.len()).ok()?,
            huella.as_mut_ptr(),
        )
    };
    Some(huella.iter().map(|b| format!("{b:02x}")).collect())
}

#[cfg(test)]
mod pruebas {
    use super::*;

    #[test]
    fn el_requisito_es_el_de_la_app() {
        // La pone `compilar.sh`.
        let raiz = std::env::var("BRIDA_REPO_ROOT").expect("se prueba con compilar.sh");
        let guion = format!("{raiz}/App/scripts/identidad-firma.sh");
        let de_la_app = |tipo: &str, valor: &str| {
            let orden =
                format!(". '{guion}'; identidad_requisito_sellado app.ejemplo {tipo} {valor}");
            let salida = std::process::Command::new("/bin/sh")
                .args(["-c", &orden])
                .output()
                .expect("se ejecuta");
            String::from_utf8(salida.stdout)
                .expect("es texto")
                .trim()
                .to_owned()
        };
        let hoja = "00112233445566778899aabbccddeeff00112233";
        assert_eq!(
            requisito("app.ejemplo", Some("ABCDE12345"), hoja),
            de_la_app("equipo", "ABCDE12345")
        );
        assert_eq!(
            requisito("app.ejemplo", None, hoja),
            de_la_app("proyecto", hoja)
        );
        for equipo in [Some("ABCDE12345"), None] {
            assert!(
                requisito("app.ejemplo", equipo, hoja)
                    .parse::<SecRequirement>()
                    .is_ok()
            );
        }
    }

    #[test]
    fn con_firma_solo_entra_brida() {
        let (aqui, _alli) = UnixStream::pair().expect("se crea");
        let hoja = "00112233445566778899aabbccddeeff00112233";
        let exige = |app: &str, ayudante: &str| {
            Guardia(Some(Requisitos {
                app: app.to_owned(),
                ayudante: ayudante.to_owned(),
            }))
        };
        let nadie = requisito("app.ejemplo", None, hoja);
        // El único código que hay para probar es el de esta prueba, con su firma ad hoc: se distingue por su propia huella.
        let yo = SecCode::for_self(Flags::NONE).expect("tiene código");
        let mia = "!anchor apple generic";
        assert!(
            yo.check_validity(Flags::NONE, &mia.parse().expect("se entiende"))
                .is_ok()
        );
        assert_eq!(exige(&nadie, &nadie).quien(&aqui), None);
        assert_eq!(exige(mia, &nadie).quien(&aqui), Some(Rol::App));
        assert_eq!(exige(&nadie, mia).quien(&aqui), Some(Rol::Ayudante));
        assert_eq!(
            Guardia(None).quien(&aqui),
            Some(Rol::App),
            "ad hoc no se puede distinguir"
        );
        assert_eq!(Guardia(None).recibir(&aqui, Ok), Some(Rol::App));
        assert_eq!(
            Guardia(None).recibir(&aqui, |_| Ok([0; 16])),
            None,
            "lo que ya estaba escrito no puede acertar el reto"
        );
    }
}
