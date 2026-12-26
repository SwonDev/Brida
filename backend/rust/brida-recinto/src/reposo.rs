//! Sabe cuándo una copia lleva un rato sin cambiar, que es cuando conviene guardarla.
//!
//! Los cambios los cuenta macOS (`FSEvents`): recorrer la carpeta cada poco costaría disco con `node_modules` dentro.

use std::ffi::{CString, c_char, c_void};
use std::io;
use std::os::unix::ffi::OsStrExt as _;
use std::path::Path;
use std::ptr;
use std::sync::{Arc, Mutex, PoisonError};
use std::thread;
use std::time::{Duration, Instant};

/// Lo que macOS junta los avisos antes de darlos, en segundos.
const LATENCIA: f64 = 1.0;
/// `kFSEventStreamEventIdSinceNow`: solo lo que pase desde ahora.
const DESDE_AHORA: u64 = u64::MAX;
/// `kCFStringEncodingUTF8`.
pub(crate) const UTF8: u32 = 0x0800_0100;

pub(crate) type Ref = *mut c_void;
type AlCambiar =
    extern "C" fn(*const c_void, *mut c_void, usize, *mut c_void, *const u32, *const u64);

/// `FSEventStreamContext` de `<FSEvents.h>`.
#[repr(C)]
struct Contexto {
    version: isize,
    info: *mut c_void,
    retener: *const c_void,
    soltar: *const c_void,
    describir: *const c_void,
}

#[link(name = "CoreServices", kind = "framework")]
unsafe extern "C" {
    static kCFTypeArrayCallBacks: c_void;
    pub(crate) fn CFStringCreateWithCString(
        asignador: Ref,
        texto: *const c_char,
        codificacion: u32,
    ) -> Ref;
    fn CFArrayCreate(asignador: Ref, valores: *const Ref, n: isize, llamadas: *const c_void)
    -> Ref;
    pub(crate) fn CFRelease(objeto: Ref);
    fn FSEventStreamCreate(
        asignador: Ref,
        llamada: AlCambiar,
        contexto: *const Contexto,
        rutas: Ref,
        desde: u64,
        latencia: f64,
        opciones: u32,
    ) -> Ref;
    fn FSEventStreamSetDispatchQueue(flujo: Ref, cola: Ref);
    fn FSEventStreamStart(flujo: Ref) -> u8;
    fn FSEventStreamStop(flujo: Ref);
    fn FSEventStreamInvalidate(flujo: Ref);
    fn FSEventStreamRelease(flujo: Ref);
    fn dispatch_queue_create(nombre: *const c_char, atributos: Ref) -> Ref;
    fn dispatch_release(objeto: Ref);
}

/// Cuándo cambió algo por última vez, si aún no se ha guardado.
type Ultimo = Mutex<Option<Instant>>;

/// La vigilancia de una carpeta. Al soltarla se guarda por última vez.
pub(crate) struct Vigilancia {
    flujo: Ref,
    cola: Ref,
    /// Lo usa macOS mientras el flujo exista.
    _ultimo: Arc<Ultimo>,
    al_reposar: Arc<dyn Fn() + Send + Sync>,
}

/// Llama a `al_reposar`, desde otro hilo, cada vez que `carpeta` cambia y luego pasa `espera` sin cambiar.
///
/// # Errors
///
/// Si macOS no deja vigilar la carpeta.
pub(crate) fn vigilar(
    carpeta: &Path,
    espera: Duration,
    al_reposar: Arc<dyn Fn() + Send + Sync>,
) -> io::Result<Vigilancia> {
    let ultimo: Arc<Ultimo> = Arc::default();
    let ruta = CString::new(carpeta.as_os_str().as_bytes())?;
    // SAFETY: la ruta es una cadena viva; el asignador nulo es el de siempre.
    let texto = unsafe { CFStringCreateWithCString(ptr::null_mut(), ruta.as_ptr(), UTF8) };
    if texto.is_null() {
        return Err(io::Error::from(io::ErrorKind::InvalidInput));
    }
    // SAFETY: `texto` es un objeto vivo y la lista lo retiene.
    let rutas = unsafe {
        CFArrayCreate(
            ptr::null_mut(),
            &raw const texto,
            1,
            &raw const kCFTypeArrayCallBacks,
        )
    };
    // SAFETY: lo creó esta función, y la lista tiene su propia referencia.
    unsafe { CFRelease(texto) };
    let contexto = Contexto {
        version: 0,
        // `Vigilancia` conserva su `Arc` hasta después de parar el flujo: el puntero vale mientras haya llamadas.
        info: Arc::as_ptr(&ultimo).cast_mut().cast(),
        retener: ptr::null(),
        soltar: ptr::null(),
        describir: ptr::null(),
    };
    // SAFETY: la lista y el contexto están vivos durante la llamada, que copia los dos.
    let flujo = unsafe {
        FSEventStreamCreate(
            ptr::null_mut(),
            ha_cambiado,
            &raw const contexto,
            rutas,
            DESDE_AHORA,
            LATENCIA,
            0,
        )
    };
    // SAFETY: la creó esta función y el flujo tiene su propia referencia.
    unsafe { CFRelease(rutas) };
    if flujo.is_null() {
        return Err(io::Error::other("FSEventStreamCreate"));
    }
    // SAFETY: el nombre es una cadena de C estática.
    let cola = unsafe { dispatch_queue_create(c"brida.reposo".as_ptr(), ptr::null_mut()) };
    // SAFETY: el flujo y la cola acaban de crearse.
    unsafe { FSEventStreamSetDispatchQueue(flujo, cola) };
    let vigilancia = Vigilancia {
        flujo,
        cola,
        _ultimo: Arc::clone(&ultimo),
        al_reposar: Arc::clone(&al_reposar),
    };
    // SAFETY: el flujo tiene su cola y aún no se ha empezado.
    if unsafe { FSEventStreamStart(flujo) } == 0 {
        return Err(io::Error::other("FSEventStreamStart"));
    }
    let ultimo = Arc::downgrade(&ultimo);
    thread::spawn(move || {
        // Acaba cuando se suelta la vigilancia.
        while let Some(ultimo) = ultimo.upgrade() {
            let quieta = ultimo
                .lock()
                .unwrap_or_else(PoisonError::into_inner)
                .take_if(|cambio| cambio.elapsed() >= espera)
                .is_some();
            if quieta {
                al_reposar();
            }
            drop(ultimo);
            thread::sleep(espera / 10);
        }
    });
    Ok(vigilancia)
}

extern "C" fn ha_cambiado(
    _flujo: *const c_void,
    info: *mut c_void,
    _cuantos: usize,
    _rutas: *mut c_void,
    _opciones: *const u32,
    _numeros: *const u64,
) {
    // SAFETY: es el `Ultimo` de la vigilancia, que vive hasta después de invalidar el flujo.
    if let Some(ultimo) = unsafe { info.cast::<Ultimo>().as_ref() } {
        *ultimo.lock().unwrap_or_else(PoisonError::into_inner) = Some(Instant::now());
    }
}

impl Drop for Vigilancia {
    fn drop(&mut self) {
        // SAFETY: el flujo está vivo.
        unsafe { FSEventStreamStop(self.flujo) };
        // SAFETY: está parado; después de esto no hay más llamadas.
        unsafe { FSEventStreamInvalidate(self.flujo) };
        // SAFETY: es la referencia que dio `FSEventStreamCreate`, y no se usa más.
        unsafe { FSEventStreamRelease(self.flujo) };
        // SAFETY: es la referencia que dio `dispatch_queue_create`, y no se usa más.
        unsafe { dispatch_release(self.cola) };
        // Los últimos avisos pueden no haber llegado, y esperarlos con el Mac cargado cuesta medio minuto: se guarda siempre, y
        // quien guarda ya sabe si hay algo nuevo.
        (self.al_reposar)();
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::{AtomicUsize, Ordering};

    #[test]
    fn avisa_una_vez_tras_el_reposo_y_otra_al_acabar() {
        let carpeta = Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../target")
            .canonicalize()
            .expect("carpeta de compilación")
            .join(format!("brida-reposo-{}", std::process::id()));
        std::fs::create_dir_all(&carpeta).expect("carpeta");
        let veces = Arc::new(AtomicUsize::new(0));
        let cuenta = Arc::clone(&veces);
        let vigilancia = vigilar(
            &carpeta,
            Duration::from_secs(1),
            Arc::new(move || {
                cuenta.fetch_add(1, Ordering::SeqCst);
            }),
        )
        .expect("vigilar");
        // Se cambia cada pocos segundos hasta que lo ve: el primer cambio puede llegar antes de que macOS empiece a mirar.
        let limite = Instant::now() + Duration::from_secs(60);
        while veces.load(Ordering::SeqCst) == 0 && Instant::now() < limite {
            std::fs::write(carpeta.join("a"), "1").expect("cambio");
            thread::sleep(Duration::from_secs(4));
        }
        let en_vida = veces.load(Ordering::SeqCst);
        assert!(en_vida > 0, "no avisa tras el reposo");
        drop(vigilancia);
        assert!(
            veces.load(Ordering::SeqCst) > en_vida,
            "no guarda al acabar"
        );
        let _ = std::fs::remove_dir_all(&carpeta);
    }
}
