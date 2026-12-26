//! Que el Mac no se duerma por falta de uso mientras una tarea trabaja. La pantalla sí se apaga, y cerrar la tapa o dormirlo a mano
//! mandan igual.

use std::ffi::CStr;

use crate::reposo::{CFRelease, CFStringCreateWithCString, Ref, UTF8};

/// `kIOPMAssertionLevelOn`.
const ACTIVA: u32 = 255;

#[link(name = "IOKit", kind = "framework")]
unsafe extern "C" {
    fn IOPMAssertionCreateWithName(tipo: Ref, nivel: u32, nombre: Ref, id: *mut u32) -> i32;
    fn IOPMAssertionRelease(id: u32) -> i32;
}

/// Mientras exista, el Mac no se duerme solo. macOS la retira también si muere el proceso.
#[derive(Debug)]
pub(crate) struct Despierto(u32);

impl Despierto {
    /// Nada si macOS no la da: la tarea sigue igual, y si el Mac se duerme continuará al despertar.
    pub(crate) fn pedir() -> Option<Self> {
        let (tipo, nombre) = (
            Cadena::nueva(c"PreventUserIdleSystemSleep")?,
            Cadena::nueva(c"Brida: hay una tarea en marcha")?,
        );
        let mut id = 0;
        // SAFETY: las dos cadenas viven hasta después de la llamada e `id` es un entero propio.
        let codigo = unsafe { IOPMAssertionCreateWithName(tipo.0, ACTIVA, nombre.0, &raw mut id) };
        (codigo == 0).then_some(Self(id))
    }
}

impl Drop for Despierto {
    fn drop(&mut self) {
        // SAFETY: el identificador lo dio macOS y se suelta una sola vez.
        unsafe { IOPMAssertionRelease(self.0) };
    }
}

/// Una cadena de `CoreFoundation`, que se libera sola.
struct Cadena(Ref);

impl Cadena {
    fn nueva(texto: &CStr) -> Option<Self> {
        // SAFETY: `texto` acaba en nulo, y con la memoria nula se usa la de siempre.
        let cadena =
            unsafe { CFStringCreateWithCString(std::ptr::null_mut(), texto.as_ptr(), UTF8) };
        (!cadena.is_null()).then_some(Self(cadena))
    }
}

impl Drop for Cadena {
    fn drop(&mut self) {
        // SAFETY: la creó `CFStringCreateWithCString` y se libera una sola vez.
        unsafe { CFRelease(self.0) };
    }
}
