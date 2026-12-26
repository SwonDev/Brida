//! La biblioteca del motor, usada como la usa Brida: por su frontera C y sobre una capa que nadie ve.

use std::{
    ffi::{CStr, CString, c_char, c_int, c_void},
    mem::transmute,
    path::Path,
    sync::Mutex,
    time::{Duration, Instant},
};

use objc2::{class, msg_send, runtime::AnyObject};
use serde_json::json;

#[link(name = "QuartzCore", kind = "framework")]
unsafe extern "C" {}
#[link(name = "AppKit", kind = "framework")]
unsafe extern "C" {}
#[link(name = "CoreFoundation", kind = "framework")]
unsafe extern "C" {
    static kCFRunLoopDefaultMode: *const c_void;
    fn CFRunLoopRunInMode(modo: *const c_void, segundos: f64, una: u8) -> i32;
}

#[repr(C)]
struct App {
    contexto: *mut c_void,
    despertar: extern "C" fn(*mut c_void),
    suceso: extern "C" fn(*mut c_void, i32, *const u8, usize),
}

#[repr(C)]
struct Medida {
    ancho: f64,
    alto: f64,
    escala: f64,
    letra: f64,
    historial: usize,
}

#[repr(C)]
#[derive(Default)]
struct Hallados {
    actual: u32,
    total: u32,
}

type Terminal = *mut c_void;
type Texto = *const c_char;

/// Los sucesos de `brida_terminal.h` que aquí importan.
pub(crate) const TITULO: i32 = 1;
pub(crate) const COPIAR: i32 = 3;
pub(crate) const PROGRAMA_COPIA: i32 = 4;
pub(crate) const ABRIR: i32 = 5;
pub(crate) const FIN: i32 = 8;
pub(crate) const CORTADA: i32 = 9;
const LISTA: i32 = 11;
const ROTO: f64 = -2.0;

static SUCESOS: Mutex<Vec<(i32, String)>> = Mutex::new(Vec::new());

extern "C" fn despertar(_: *mut c_void) {}

extern "C" fn suceso(_: *mut c_void, tipo: i32, texto: *const u8, largo: usize) {
    // SAFETY: la frontera da un texto vivo de `largo` bytes durante la llamada.
    let texto = unsafe { std::slice::from_raw_parts(texto, largo) };
    if let Ok(mut sucesos) = SUCESOS.lock() {
        sucesos.push((tipo, String::from_utf8_lossy(texto).into_owned()));
    }
}

macro_rules! frontera {
    ($($nombre:ident: fn($($tipo:ty),*) $(-> $vuelta:ty)?;)*) => {
        /// Las funciones de la frontera, buscadas por su nombre.
        struct Frontera { $($nombre: unsafe extern "C" fn($($tipo),*) $(-> $vuelta)?,)* }

        impl Frontera {
            fn cargar(biblioteca: &Path) -> Result<Self, String> {
                let ruta = CString::new(biblioteca.as_os_str().as_encoded_bytes()).map_err(|e| e.to_string())?;
                // SAFETY: es la biblioteca recién compilada; abrirla ejecuta sus iniciadores, como en Brida.
                let asa = unsafe { libc::dlopen(ruta.as_ptr(), libc::RTLD_NOW | libc::RTLD_LOCAL) };
                if asa.is_null() {
                    return Err(format!("la biblioteca no carga: {}", biblioteca.display()));
                }
                Ok(Self { $($nombre: {
                    let nombre = concat!("brida_terminal_", stringify!($nombre), "\0");
                    // SAFETY: el nombre acaba en cero y el asa está abierta.
                    let simbolo = unsafe { libc::dlsym(asa, nombre.as_ptr().cast()) };
                    if simbolo.is_null() {
                        return Err(format!("falta brida_terminal_{}", stringify!($nombre)));
                    }
                    // SAFETY: la firma es la de `brida_terminal.h`.
                    unsafe { transmute::<*mut c_void, unsafe extern "C" fn($($tipo),*) $(-> $vuelta)?>(simbolo) }
                },)* })
            }
        }
    };
}

frontera! {
    abrir: fn(*mut c_void, Texto, Medida, Texto, App) -> Terminal;
    idioma: fn(Texto);
    cerrar: fn(Terminal);
    terminar: fn(Terminal);
    fotograma: fn(Terminal) -> f64;
    medir: fn(Terminal, f64, f64, f64, f64, bool);
    foco: fn(Terminal, bool);
    visible: fn(Terminal, bool);
    tecla: fn(Terminal, u16, Texto, Texto, u32, bool, bool) -> bool;
    texto: fn(Terminal, Texto);
    marcado: fn(Terminal, Texto, usize, usize);
    buscar: fn(Terminal, Texto, i32) -> Hallados;
    accesibilidad: fn(Terminal, *mut c_void);
}

fn c(texto: &str) -> CString {
    CString::new(texto).unwrap_or_default()
}

/// Un panel abierto. Todo pasa en el hilo principal.
pub(crate) struct Panel {
    motor: Frontera,
    terminal: Terminal,
    /// La vista por la que entraría VoiceOver.
    vista: *mut AnyObject,
}

impl Panel {
    pub(crate) fn abrir(biblioteca: &Path, socket: &Path) -> Result<Self, String> {
        let motor = Frontera::cargar(biblioteca)?;
        if let Ok(mut sucesos) = SUCESOS.lock() {
            sucesos.clear();
        }
        // SAFETY: `+layer` devuelve una capa sin dueño; se retiene y no se suelta, así que vive más que el terminal.
        let capa: *mut AnyObject = unsafe {
            let capa: *mut AnyObject = msg_send![class!(CAMetalLayer), layer];
            msg_send![capa, retain]
        };
        let nombres = [
            "fondo", "superficie", "relleno", "rellenoHover", "linea", "lineaFuerte", "bordeControl", "texto", "textoCuerpo",
            "textoSecundario", "acento", "sobreAcento", "estadoActivo", "estadoTrabajando", "estadoError", "seleccion",
        ];
        let colores: serde_json::Map<_, _> = nombres.iter().map(|n| ((*n).to_owned(), "#808080".into())).collect();
        let letra = "/System/Library/Fonts/Menlo.ttc";
        let aspecto = json!({
            "oscuro": true, "colores": colores, "ansi": vec!["#808080"; 16], "radioControl": 0, "radioPanel": 0,
            "mono": letra, "lectura": letra, "rotulo": letra,
        });
        let medida = Medida { ancho: 900.0, alto: 600.0, escala: 2.0, letra: 1.0, historial: 10_000 };
        let app = App { contexto: std::ptr::null_mut(), despertar, suceso };
        let socket = CString::new(socket.as_os_str().as_encoded_bytes()).map_err(|e| e.to_string())?;
        // SAFETY: la capa y los textos viven durante la llamada, y se llama desde el hilo principal.
        let terminal = unsafe {
            (motor.idioma)(c"es".as_ptr());
            (motor.abrir)(capa.cast(), socket.as_ptr(), medida, c(&aspecto.to_string()).as_ptr(), app)
        };
        if terminal.is_null() {
            return Err("no se abre: sin sesión, sin GPU o con un aspecto que no entiende".into());
        }
        // SAFETY: como la capa: retenida y sin soltar.
        let vista: *mut AnyObject = unsafe { msg_send![class!(NSView), new] };
        let panel = Self { motor, terminal, vista };
        // SAFETY: el terminal está abierto y nadie ha enseñado la vista.
        unsafe { (panel.motor.accesibilidad)(terminal, vista.cast()) };
        panel.foco(true);
        Ok(panel)
    }

    pub(crate) fn foco(&self, aqui: bool) {
        // SAFETY: el terminal está abierto.
        unsafe { (self.motor.foco)(self.terminal, aqui) };
    }

    /// Lo que VoiceOver encuentra en el panel, de arriba abajo.
    pub(crate) fn leido(&self) -> String {
        let mut todo = String::new();
        leer(self.vista, 0, &mut todo);
        todo
    }

    /// Si VoiceOver sabe que se está escribiendo en este panel.
    pub(crate) fn sigue_el_foco(&self) -> bool {
        // SAFETY: la vista vive; sin foco la respuesta es nula.
        let donde: *mut AnyObject = unsafe { msg_send![self.vista, accessibilityFocusedUIElement] };
        !donde.is_null()
    }

    /// Dibuja hasta que se cumple `listo`. Falla si se agota el tiempo o el motor se rompe.
    pub(crate) fn hasta(&self, que: &str, segundos: u64, mut listo: impl FnMut(&Self) -> bool) -> Result<(), String> {
        let desde = Instant::now();
        while !listo(self) {
            // SAFETY: el terminal está abierto, y los fotogramas se publican en el bucle del hilo principal.
            let sigue = unsafe {
                let sigue = (self.motor.fotograma)(self.terminal);
                CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.004, 0);
                sigue
            };
            if sigue == ROTO {
                return Err(format!("el motor se ha roto esperando {que}"));
            }
            if desde.elapsed() > Duration::from_secs(segundos) {
                return Err(format!("no llega en {segundos} s: {que}"));
            }
        }
        Ok(())
    }

    pub(crate) fn lista(&self) -> Result<(), String> {
        self.hasta("la primera pantalla", 20, |_| !sucesos(LISTA).is_empty() || !sucesos(CORTADA).is_empty())
    }

    pub(crate) fn se_ve(&self, texto: &str) -> bool {
        // SAFETY: el terminal está abierto y el texto vive durante la llamada.
        unsafe { (self.motor.buscar)(self.terminal, c(texto).as_ptr(), 0) }.total > 0
    }

    pub(crate) fn escribir(&self, texto: &str) {
        // SAFETY: como arriba.
        unsafe { (self.motor.texto)(self.terminal, c(texto).as_ptr()) };
    }

    /// Texto a medio componer, como lo manda el teclado chino, y luego el definitivo.
    pub(crate) fn componer(&self, medio: &str, entero: &str) {
        // SAFETY: como arriba; la selección va al final.
        unsafe {
            (self.motor.marcado)(self.terminal, c(medio).as_ptr(), medio.len(), medio.len());
            (self.motor.marcado)(self.terminal, c"".as_ptr(), 0, 0);
        }
        self.escribir(entero);
    }

    pub(crate) fn intro(&self) {
        const RETORNO: u16 = 36;
        for baja in [true, false] {
            // SAFETY: como arriba.
            unsafe { (self.motor.tecla)(self.terminal, RETORNO, c"\r".as_ptr(), c"\r".as_ptr(), 0, baja, false) };
        }
    }

    /// Lo que hace una ventana: cambiar de tamaño y de letra, taparse y volver.
    pub(crate) fn zarandear(&self) -> Result<(), String> {
        for (ancho, alto, letra) in [(300.0, 200.0, 1.0), (1400.0, 900.0, 1.5), (900.0, 600.0, 1.0)] {
            // SAFETY: como arriba.
            unsafe { (self.motor.medir)(self.terminal, ancho, alto, 2.0, letra, false) };
            let hasta = Instant::now() + Duration::from_millis(80);
            self.hasta("el cambio de tamaño", 10, |_| Instant::now() > hasta)?;
        }
        for visible in [false, true] {
            // SAFETY: como arriba.
            unsafe { (self.motor.visible)(self.terminal, visible) };
        }
        Ok(())
    }

    pub(crate) fn terminar(&self) {
        // SAFETY: como arriba.
        unsafe { (self.motor.terminar)(self.terminal) };
    }
}

impl Drop for Panel {
    fn drop(&mut self) {
        // SAFETY: se cierra una vez, y nadie lo usa después.
        unsafe { (self.motor.cerrar)(self.terminal) };
    }
}

fn leer(elemento: *mut AnyObject, nivel: usize, todo: &mut String) {
    // SAFETY: los elementos viven mientras vive la vista, y contestan a estas preguntas; un nulo contesta nulo o cero.
    unsafe {
        let valor: *mut AnyObject = msg_send![elemento, accessibilityValue];
        let es_texto: bool = msg_send![valor, isKindOfClass: class!(NSString)];
        let valor = if es_texto { valor } else { std::ptr::null_mut() };
        // Los botones se nombran por su título.
        let nombre: *mut AnyObject = msg_send![elemento, accessibilityLabel];
        let titulo: *mut AnyObject = msg_send![elemento, accessibilityTitle];
        for texto in [nombre, titulo, valor] {
            let texto: *const c_char = msg_send![texto, UTF8String];
            if !texto.is_null() {
                todo.push_str(&CStr::from_ptr(texto).to_string_lossy());
                todo.push('\n');
            }
        }
        let hijos: *mut AnyObject = msg_send![elemento, accessibilityChildren];
        let cuantos: usize = msg_send![hijos, count];
        for i in 0..if nivel < 20 { cuantos } else { 0 } {
            leer(msg_send![hijos, objectAtIndex: i], nivel + 1, todo);
        }
    }
}

/// Lo que ha contado el motor de ese tipo.
pub(crate) fn sucesos(tipo: i32) -> Vec<String> {
    let sucesos = SUCESOS.lock().map(|s| s.clone()).unwrap_or_default();
    sucesos.into_iter().filter(|(t, _)| *t == tipo).map(|(_, texto)| texto).collect()
}

/// La memoria máxima que ha llegado a usar este proceso, en megas.
pub(crate) fn memoria() -> i64 {
    // SAFETY: es una estructura de C sin punteros que rellena la llamada.
    let mut uso: libc::rusage = unsafe { std::mem::zeroed() };
    // SAFETY: `uso` es válido.
    let codigo: c_int = unsafe { libc::getrusage(libc::RUSAGE_SELF, &raw mut uso) };
    if codigo == 0 { uso.ru_maxrss >> 20 } else { 0 }
}
