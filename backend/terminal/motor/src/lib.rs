//! El panel de Tern dentro de una vista de Brida.
//!
//! Brida pone un `NSView` con su `CAMetalLayer` y le pasa a este motor los eventos; el motor dibuja y devuelve cuándo quiere el
//! siguiente fotograma. No crea ventanas, menús ni bucles de sucesos, no toca el portapapeles y no abre enlaces: lo pide.
//!
//! La interfaz está en `App/Sources/CBridaTerminal/include/brida_terminal.h`.

mod aspecto;
mod buscar;
mod enlace;
mod panel;
mod rotulos;
mod teclas;

use std::{
    cell::RefCell,
    ffi::{CStr, c_char, c_void},
    panic::{AssertUnwindSafe, catch_unwind},
    path::PathBuf,
    ptr::NonNull,
    rc::Rc,
    time::Instant,
};

use accesskit_macos::SubclassingAdapter;
use aspecto::Aspecto;
use brida_terminal_protocolo::Medida;
use enlace::Sesion;
use panel::{Panel, Suceso, configuracion};
use stencil_math::Size;
use stencil_term::{Inbox, Screen};
use stencil_thread::Wake;
use stencil_ui::{
    Cursor, Document, HostRequest, InputEvent, Modifiers, Physical, Pointer, PointerButton, ScrollPhase,
    a11y::{
        self,
        accesskit::{ActionHandler, ActionRequest, ActivationHandler, NodeId, TreeId, TreeUpdate},
    },
    gfx::{Gpu, PresentationMode, Presented, Renderer, Surface},
};
use stencil_window::{Doc, FrameState, clear_color};

const QUIETO: f64 = -1.0;
const ROTO: f64 = -2.0;
/// Con la ventana tapada, cada cuánto se sigue leyendo si queda salida. Más despacio, se acumularía sin límite en la memoria de Brida.
const LEYENDO_MS: f64 = 8.0;
/// Cada cuánto se cuenta a VoiceOver lo que cambia, como Tern. Una respuesta que se escribe cambia en cada fotograma.
const VOZ_MS: f64 = 100.0;
/// Cuánto se considera que la persona sigue actuando tras una entrada: las animaciones que le responden van a toda velocidad.
const ACTUANDO_MS: f64 = 1000.0;
/// Cuánto tiene que estar quieto el panel para soltar las texturas de paso. El dibujante las caduca contando fotogramas, y quieto no hay.
const DESCANSO_MS: f64 = 1000.0;

/// Cuándo toca soltar lo que ningún fotograma usa: una vez en cada parada.
struct Descanso {
    ultimo: f64,
    hecho: bool,
}

impl Descanso {
    const fn moverse(&mut self, ahora: f64) {
        self.ultimo = ahora;
        self.hecho = false;
    }

    /// Lo que falta para soltar (ms): cero si toca ya, nada si ya se hizo en esta parada.
    fn falta(&self, ahora: f64) -> Option<f64> {
        (!self.hecho).then(|| (self.ultimo + DESCANSO_MS - ahora).max(0.0))
    }
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct BridaTerminalApp {
    contexto: *mut c_void,
    despertar: unsafe extern "C" fn(*mut c_void),
    suceso: unsafe extern "C" fn(*mut c_void, i32, *const u8, usize),
}

// SAFETY: el contrato de la cabecera pide que `despertar` se pueda llamar desde cualquier hilo; `suceso` solo se usa en el
// principal.
unsafe impl Send for BridaTerminalApp {}
// SAFETY: como arriba; la estructura no cambia después de abrir.
unsafe impl Sync for BridaTerminalApp {}

impl BridaTerminalApp {
    fn avisar(&self) {
        // SAFETY: `despertar` admite cualquier hilo y el contexto vive más que el panel.
        unsafe { (self.despertar)(self.contexto) };
    }

    fn contar(&self, tipo: i32, texto: &str) {
        // SAFETY: el puntero y el largo son los de `texto`, vivo durante la llamada, y el contexto es el que dio la app.
        unsafe { (self.suceso)(self.contexto, tipo, texto.as_ptr(), texto.len()) };
    }
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct BridaTerminalMedida {
    ancho: f64,
    alto: f64,
    escala: f64,
    letra: f64,
    historial: usize,
}

#[repr(C)]
#[derive(Clone, Copy, Default)]
pub struct BridaTerminalMedidas {
    fotogramas: u64,
    con_salida: u64,
    ms_ultimo: f64,
    ms_peor: f64,
    superficies: u32,
    columnas: u16,
    filas: u16,
}

/// Lo que VoiceOver pide desde sus propias llamadas, para atenderlo en el siguiente fotograma.
#[derive(Default)]
struct Lectura {
    acciones: Vec<ActionRequest>,
    /// Algo (VoiceOver) lee el panel. Sin nadie, no se prepara nada.
    alguien: bool,
    /// Acaba de empezar a leer: necesita el árbol entero.
    entero: bool,
}

/// Lo que ha cambiado para quien lee. Si no hay nada que contar, un cambio vacío con el foco de antes, y no
/// `accessibility_tree`: ese árbol es otro, sin los elementos de las listas largas, y el siguiente cambio parcial los daría por
/// presentes.
fn cambios(documento: &mut Document, entero: bool, foco: &mut NodeId) -> TreeUpdate {
    let cambios = documento
        .accessibility_update(None, entero)
        .unwrap_or_else(|| TreeUpdate {
            nodes: Vec::new(),
            tree: None,
            tree_id: TreeId::ROOT,
            focus: *foco,
        });
    *foco = cambios.focus;
    cambios
}

struct Atiende(Rc<RefCell<Lectura>>, BridaTerminalApp);

impl ActionHandler for Atiende {
    fn do_action(&mut self, accion: ActionRequest) {
        self.0.borrow_mut().acciones.push(accion);
        self.1.avisar();
    }
}

impl ActivationHandler for Atiende {
    fn request_initial_tree(&mut self) -> Option<TreeUpdate> {
        // Aquí dentro el panel puede estar a medio dibujar: el árbol va en el siguiente fotograma.
        let mut lectura = self.0.borrow_mut();
        (lectura.alguien, lectura.entero) = (true, true);
        drop(lectura);
        self.1.avisar();
        None
    }
}

pub struct BridaTerminal {
    app: BridaTerminalApp,
    panel: Panel,
    cuadro: FrameState,
    gpu: Rc<Gpu>,
    /// Antes que el dispositivo al soltarse.
    superficie: Surface,
    dibujante: Renderer,
    sesion: Sesion,
    historial: usize,
    aspecto: Aspecto,
    inicio: Instant,
    entrada: f64,
    repintar: bool,
    secreto: bool,
    cortada: bool,
    acabada: bool,
    roto: bool,
    lectura: Rc<RefCell<Lectura>>,
    adaptador: Option<SubclassingAdapter>,
    foco_leido: NodeId,
    /// Cuándo se le contó algo a VoiceOver por última vez.
    contado: f64,
    /// Cuánto agranda la persona la letra: 1 es su tamaño normal.
    letra: f64,
    descanso: Descanso,
    medidas: BridaTerminalMedidas,
}

thread_local! {
    /// Un dispositivo para todos los paneles: abrirlo compila los sombreadores.
    static GPU: RefCell<Option<Rc<Gpu>>> = const { RefCell::new(None) };
}

fn gpu() -> Option<Rc<Gpu>> {
    GPU.with_borrow_mut(|hueco| {
        if hueco.is_none() {
            *hueco = Gpu::new().ok().map(Rc::new);
        }
        hueco.clone()
    })
}

/// # Safety
/// `texto` es una cadena C viva o nulo.
unsafe fn leer(texto: *const c_char) -> String {
    if texto.is_null() {
        return String::new();
    }
    // SAFETY: lo garantiza quien llama.
    unsafe { CStr::from_ptr(texto) }
        .to_string_lossy()
        .into_owned()
}

const fn modificadores(mods: u32) -> Modifiers {
    Modifiers {
        shift: mods & 1 != 0,
        secondary: mods & 2 != 0,
        alt: mods & 4 != 0,
        primary: mods & 8 != 0,
        alt_right: mods & 16 != 0,
    }
}

const fn fase(valor: i32) -> ScrollPhase {
    match valor {
        1 => ScrollPhase::Began,
        2 => ScrollPhase::Changed,
        3 => ScrollPhase::Ended,
        4 => ScrollPhase::Canceled,
        _ => ScrollPhase::None,
    }
}

/// Lo que la app pida, dentro de lo que se puede leer y cabe.
fn tamano_de_letra(factor: f64) -> f64 {
    if factor.is_finite() {
        factor.clamp(0.5, 4.0)
    } else {
        1.0
    }
}

/// El tamaño que tendrá la rejilla, antes de que mida su letra: así, al volver a una sesión, el programa no redibuja dos veces.
fn estimar(medida: &BridaTerminalMedida) -> Medida {
    let letra = tamano_de_letra(medida.letra);
    let (ancho, alto) = (panel::CELDA.0 * letra, panel::CELDA.1 * letra);
    let caben = |total: f64, celda: f64| {
        ((total - 2.0 * f64::from(panel::MARGEN) * letra) / celda)
            .floor()
            .clamp(2.0, 1000.0) as u16
    };
    Medida {
        columnas: caben(medida.ancho, ancho),
        filas: caben(medida.alto, alto),
        celda_ancho: (ancho * medida.escala).round() as u16,
        celda_alto: (alto * medida.escala).round() as u16,
    }
}

impl BridaTerminal {
    fn abrir(
        capa: NonNull<c_void>,
        socket: PathBuf,
        medida: BridaTerminalMedida,
        aspecto: Aspecto,
        app: BridaTerminalApp,
    ) -> Option<Self> {
        // Las imágenes que un programa nombra por su ruta las lee la sesión: Brida puede tener más permisos que él.
        stencil_term::refuse_media();
        let gpu = gpu()?;
        // SAFETY: la cabecera pide un `CAMetalLayer` que viva más que el terminal.
        let mut superficie = unsafe { Surface::from_metal_layer(&gpu, capa) }.ok()?;
        let px = |v: f64| (v * medida.escala).round().max(1.0) as u32;
        superficie
            .try_configure(&gpu, px(medida.ancho), px(medida.alto))
            .ok()?;
        let dibujante = Renderer::new(&gpu);
        let despertar = move || {
            let app = app;
            app.avisar();
        };
        dibujante.on_pipeline_ready(despertar);
        let inicial = estimar(&medida);
        let sesion = Sesion::abrir(
            &socket,
            inicial,
            aspecto.oscuro,
            aspecto.colores(),
            Wake::new(despertar),
        )
        .ok()?;
        let pantalla = Screen::with_config(
            inicial.columnas,
            inicial.filas,
            configuracion(medida.historial, false, &aspecto.colores()),
        );
        let letra = tamano_de_letra(medida.letra);
        let tam = Size::new((medida.ancho / letra) as f32, (medida.alto / letra) as f32);
        let mut panel = Panel::nuevo(
            pantalla,
            sesion.enlace(),
            // La de verdad llega con la primera pantalla.
            &Inbox::new(),
            &aspecto,
            tam,
            (medida.escala * letra) as f32,
        );
        panel.documento().set_work_wake(Wake::new(despertar));
        Some(Self {
            app,
            panel,
            cuadro: FrameState::default(),
            gpu,
            superficie,
            dibujante,
            sesion,
            historial: medida.historial,
            aspecto,
            inicio: Instant::now(),
            entrada: f64::NEG_INFINITY,
            repintar: true,
            secreto: false,
            cortada: false,
            acabada: false,
            roto: false,
            lectura: Rc::default(),
            adaptador: None,
            foco_leido: a11y::WINDOW,
            contado: f64::NEG_INFINITY,
            letra,
            descanso: Descanso {
                ultimo: 0.0,
                hecho: false,
            },
            medidas: BridaTerminalMedidas::default(),
        })
    }

    fn ahora(&self) -> f64 {
        self.inicio.elapsed().as_secs_f64() * 1000.0
    }

    fn entrar(&mut self, evento: InputEvent) -> bool {
        self.entrada = self.ahora();
        self.cuadro.invalidate();
        let tomado = self.panel.documento().handle_input(evento);
        self.repartir();
        tomado
    }

    /// Pone al día la sesión: pantalla nueva, contraseña, final.
    fn mirar_sesion(&mut self) {
        if let Some(foto) = self.sesion.foto() {
            // Una instantánea que no se entiende (otra versión de Brida) deja el panel vacío, pero lo que venga se ve.
            let nativo = foto.nativo;
            let configuracion = || configuracion(self.historial, nativo, &self.aspecto.colores());
            let pantalla = Screen::restore(&foto.pantalla, configuracion())
                .unwrap_or_else(|_| {
                    let (columnas, filas) = self.panel.medida();
                    Screen::with_config(columnas, filas, configuracion())
                });
            self.panel
                .sustituir(pantalla, self.sesion.enlace(), &foto.buzon, nativo);
            self.app.contar(11, "");
        }
        let secreto = self.sesion.secreto();
        if secreto != self.secreto {
            self.secreto = secreto;
            self.panel.secreto(secreto);
            self.app.contar(10, if secreto { "1" } else { "0" });
        }
        if let Some(codigo) = self.sesion.fin().filter(|_| !self.acabada) {
            self.acabada = true;
            self.panel.acabar();
            self.repartir();
            self.app.contar(8, &codigo.to_string());
        }
        if let Some(motivo) = self.sesion.cortada().filter(|_| !self.cortada) {
            self.cortada = true;
            self.app.contar(9, motivo);
        }
    }

    fn repartir(&mut self) {
        let mut pedidos = Vec::new();
        self.panel.documento().drain_host_requests(&mut pedidos);
        for pedido in pedidos {
            if let HostRequest::Clipboard { text, .. } = pedido {
                self.app.contar(3, &text);
            }
        }
        for suceso in self.panel.sucesos() {
            match suceso {
                Suceso::Titulo(texto) => self.app.contar(1, &texto),
                Suceso::Estado(texto) => self.app.contar(12, &texto),
                Suceso::Campana => self.app.contar(2, ""),
                Suceso::Copiar(texto) => self.app.contar(3, &texto),
                Suceso::ProgramaCopia(texto) => self.app.contar(4, &texto),
                Suceso::Abrir(destino) => self.app.contar(5, &destino),
                Suceso::Menu { x, y, seleccion } => {
                    let en_puntos = |v: i32| f64::from(v) * self.letra;
                    let (x, y) = (en_puntos(x), en_puntos(y));
                    self.app
                        .contar(6, &format!("{x} {y} {}", u8::from(seleccion)));
                }
                Suceso::PedirPegar => self.app.contar(7, ""),
            }
        }
    }

    fn fotograma(&mut self) -> f64 {
        let empieza = Instant::now();
        self.mirar_sesion();
        let antes = self.panel.pendiente();
        let queda = self.panel.leer();
        let con_salida = !antes && self.panel.pendiente();
        let acciones = std::mem::take(&mut self.lectura.borrow_mut().acciones);
        for accion in acciones {
            self.panel.documento().accessibility_action(&accion);
            self.cuadro.invalidate();
        }
        if self.panel.pendiente() {
            self.cuadro.invalidate();
        }
        let ahora = self.ahora();
        if antes || self.panel.pendiente() || self.entrada > self.descanso.ultimo {
            self.descanso.moverse(ahora);
        }
        let politica = self.panel.documento().frame_policy();
        let interacting = ahora - self.entrada < ACTUANDO_MS;
        self.panel
            .documento()
            .set_frame_policy(stencil_ui::anim::FramePolicy {
                interacting,
                pace: stencil_ui::anim::Pace::of(false, false),
                ..politica
            });
        let paso = self.cuadro.begin(&mut self.panel, ahora, ahora);
        let trabajo = self.cuadro.finish(&mut self.panel, paso);
        self.repartir();

        let fallos = self.gpu.failures();
        let fondo = clear_color(self.panel.background(), false);
        let documento = self.panel.documento();
        let mut otra = trabajo.more || queda;
        if !documento.occluded() && (self.repintar || documento.needs_paint()) {
            documento.prepare_scene(&self.gpu, &mut self.dibujante);
            let escala = documento.scale;
            let (escena, letras) = documento.last_frame();
            let puesto = self.dibujante.render_surface(
                &self.gpu,
                &mut self.superficie,
                escena,
                letras,
                escala,
                fondo,
            );
            self.repintar = puesto == Presented::Late
                || self.dibujante.missing_glyphs()
                || self.dibujante.settling()
                || self.dibujante.pipelines_landed()
                || self.gpu.failures() != fallos;
            otra |= self.repintar;
            let ms = empieza.elapsed().as_secs_f64() * 1000.0;
            self.medidas.fotogramas += 1;
            self.medidas.con_salida += u64::from(con_salida);
            self.medidas.ms_ultimo = ms;
            self.medidas.ms_peor = self.medidas.ms_peor.max(ms);
        }
        let voz = self.leer_en_voz();
        let documento = self.panel.documento();
        otra |= documento.schedule_motion() || documento.refresh_pending();
        if queda && documento.occluded() {
            return LEYENDO_MS;
        }
        if otra {
            return 0.0;
        }
        let suelta = self.descanso.falta(ahora).filter(|falta| *falta > 0.0);
        if suelta.is_none() && !self.descanso.hecho {
            self.dibujante.release_unseen(&self.gpu);
            self.superficie.release_free();
            self.descanso.hecho = true;
        }
        documento
            .next_timer_due()
            .map(|t| (t - self.ahora()).max(0.0))
            .into_iter()
            .chain(voz)
            .chain(suelta)
            .reduce(f64::min)
            .unwrap_or(QUIETO)
    }

    /// Deja el árbol de accesibilidad al día, solo si algo lo está leyendo. Devuelve cuándo tiene que volver a mirarlo (ms).
    fn leer_en_voz(&mut self) -> Option<f64> {
        if !self.lectura.borrow().alguien {
            return None;
        }
        let ahora = self.ahora();
        let adaptador = self.adaptador.as_mut()?;
        let documento = self.panel.documento();
        let entero = self.lectura.borrow().entero;
        if !entero && !documento.accessibility_dirty(None) {
            return None;
        }
        // Junta los cambios. Los que contestan a la persona, enseguida: lo demás espera.
        let espera = self.contado + VOZ_MS - ahora;
        if !entero && espera > 0.0 && ahora - self.entrada > VOZ_MS {
            return Some(espera);
        }
        self.contado = ahora;
        self.lectura.borrow_mut().entero = false;
        let foco = &mut self.foco_leido;
        let mut alguien = false;
        let cambios = adaptador.update_if_active(|| {
            alguien = true;
            cambios(documento, entero, foco)
        });
        self.lectura.borrow_mut().alguien = alguien;
        if let Some(cambios) = cambios {
            cambios.raise();
        }
        None
    }
}

/// Ejecuta `hacer` sin dejar que un fallo de Rust cruce a Swift: el panel queda inerte y Brida sigue.
fn guardar<R>(t: *mut BridaTerminal, falla: R, hacer: impl FnOnce(&mut BridaTerminal) -> R) -> R {
    // SAFETY: la cabecera pide un terminal abierto y sin cerrar, y todas las llamadas desde el hilo principal.
    let Some(t) = (unsafe { t.as_mut() }) else {
        return falla;
    };
    if t.roto {
        return falla;
    }
    match catch_unwind(AssertUnwindSafe(|| hacer(t))) {
        Ok(r) => r,
        Err(_) => {
            t.roto = true;
            falla
        }
    }
}

/// # Safety
/// `capa` es un `CAMetalLayer` que vive más que el terminal, y `socket` y `aspecto`, cadenas C; se llama desde el hilo principal.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn brida_terminal_abrir(
    capa: *mut c_void,
    socket: *const c_char,
    medida: BridaTerminalMedida,
    aspecto: *const c_char,
    app: BridaTerminalApp,
) -> *mut BridaTerminal {
    // SAFETY: lo garantiza quien llama.
    let (socket, aspecto) = unsafe { (PathBuf::from(leer(socket)), leer(aspecto)) };
    let abierto = catch_unwind(AssertUnwindSafe(|| {
        let aspecto = Aspecto::leer(&aspecto)?;
        BridaTerminal::abrir(NonNull::new(capa)?, socket, medida, aspecto, app)
    }));
    abierto
        .ok()
        .flatten()
        .map_or(std::ptr::null_mut(), |t| Box::into_raw(Box::new(t)))
}

/// # Safety
/// `idioma` es una cadena C viva.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn brida_terminal_idioma(idioma: *const c_char) {
    // SAFETY: lo garantiza quien llama.
    let idioma = unsafe { leer(idioma) };
    rotulos::idioma(&idioma);
    // Se fija sin preguntar qué idiomas hay: los catálogos se registran al usarse y todavía no consta ninguno.
    if let stencil_i18n::LanguagePref::Fixed(idioma) = stencil_i18n::LanguagePref::parse(&idioma) {
        drop(catch_unwind(|| stencil_i18n::set_locale(idioma)));
    }
}

/// # Safety
/// `t` viene de `brida_terminal_abrir` y no se vuelve a usar.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn brida_terminal_cerrar(t: *mut BridaTerminal) {
    if !t.is_null() {
        // SAFETY: lo garantiza quien llama.
        let t = unsafe { Box::from_raw(t) };
        drop(catch_unwind(AssertUnwindSafe(|| drop(t))));
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn brida_terminal_terminar(t: *mut BridaTerminal) {
    guardar(t, (), |t| t.sesion.terminar());
}

#[unsafe(no_mangle)]
pub extern "C" fn brida_terminal_fotograma(t: *mut BridaTerminal) -> f64 {
    guardar(t, ROTO, BridaTerminal::fotograma)
}

#[unsafe(no_mangle)]
pub extern "C" fn brida_terminal_medir(
    t: *mut BridaTerminal,
    ancho: f64,
    alto: f64,
    escala: f64,
    letra: f64,
    arrastrando: bool,
) {
    guardar(t, (), |t| {
        t.letra = tamano_de_letra(letra);
        let px = |v: f64| (v * escala).round() as u32;
        if ancho <= 0.0 || alto <= 0.0 {
            return;
        }
        // Una letra más grande es el mismo documento con menos puntos y más píxeles por punto: crece todo y se ve igual de nítido.
        t.panel.documento().set_viewport(
            (ancho / t.letra) as f32,
            (alto / t.letra) as f32,
            (escala * t.letra) as f32,
        );
        // Mientras se arrastra el borde, el fotograma sale en la misma transacción que la ventana y no se queda atrás.
        t.superficie
            .set_presentation_mode(PresentationMode::for_resize(arrastrando));
        t.superficie.configure(&t.gpu, px(ancho), px(alto));
        t.repintar = true;
        let ahora = t.ahora();
        t.descanso.moverse(ahora);
        t.cuadro.invalidate();
    });
}

#[unsafe(no_mangle)]
pub extern "C" fn brida_terminal_apariencia(
    t: *mut BridaTerminal,
    reducir: bool,
    contraste: bool,
) {
    guardar(t, (), |t| {
        let documento = t.panel.documento();
        let preferencias = documento.preferences();
        documento.set_preferences(stencil_ui::Preferences {
            reduce_motion: reducir,
            increase_contrast: contraste,
            ..preferencias
        });
        t.repintar = true;
        t.cuadro.invalidate();
    });
}

/// # Safety
/// `aspecto` es una cadena C viva.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn brida_terminal_aspecto(
    t: *mut BridaTerminal,
    aspecto: *const c_char,
) -> bool {
    // SAFETY: lo garantiza quien llama.
    let aspecto = Aspecto::leer(&unsafe { leer(aspecto) });
    guardar(t, false, |t| {
        let Some(aspecto) = aspecto else {
            return false;
        };
        if aspecto != t.aspecto {
            t.panel.aspecto(&aspecto);
            t.sesion.colores(aspecto.colores());
            t.aspecto = aspecto;
            t.repintar = true;
            t.cuadro.invalidate();
        }
        true
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn brida_terminal_foco(t: *mut BridaTerminal, foco: bool) {
    guardar(t, (), |t| {
        t.entrar(InputEvent::WindowFocus(foco));
        t.panel.foco(foco);
        // Sin esto VoiceOver no sabe que se está escribiendo aquí, y ni entra solo ni sigue al cursor.
        let sucesos = t.adaptador.as_mut().and_then(|a| a.update_view_focus_state(foco));
        if let Some(sucesos) = sucesos {
            sucesos.raise();
        }
    });
}

#[unsafe(no_mangle)]
pub extern "C" fn brida_terminal_visible(t: *mut BridaTerminal, visible: bool) {
    guardar(t, (), |t| {
        t.panel.documento().set_occluded(!visible);
        t.panel.visible(visible);
        t.repintar |= visible;
        if !visible {
            // Lo que no se ve no se guarda: al volver se dibuja entero, en un fotograma.
            for capa in t.dibujante.memory(usize::MAX).largest {
                t.dibujante.remove_fragment(capa.id);
            }
            t.panel.soltar_imagenes();
            t.dibujante.release_unseen(&t.gpu);
            t.superficie.release_free();
        }
        t.cuadro.invalidate();
    });
}

/// # Safety
/// Los textos son cadenas C vivas.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn brida_terminal_tecla(
    t: *mut BridaTerminal,
    codigo: u16,
    escribe: *const c_char,
    sin_modificar: *const c_char,
    mods: u32,
    baja: bool,
    repite: bool,
) -> bool {
    // SAFETY: lo garantiza quien llama.
    let (escribe, sola) = unsafe { (leer(escribe), leer(sin_modificar)) };
    guardar(t, false, |t| {
        let code = teclas::codigo(codigo);
        let key = teclas::tecla(code, &escribe);
        let physical = Physical {
            code,
            unshifted: teclas::imprimible(&sola),
        };
        let mods = modificadores(mods);
        t.entrar(if baja {
            InputEvent::KeyDown {
                key,
                mods,
                repeat: repite,
                physical,
            }
        } else {
            InputEvent::KeyUp {
                key,
                mods,
                physical,
            }
        })
    })
}

/// # Safety
/// `texto` es una cadena C viva.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn brida_terminal_texto(t: *mut BridaTerminal, texto: *const c_char) {
    // SAFETY: lo garantiza quien llama.
    let texto = unsafe { leer(texto) };
    guardar(t, (), |t| {
        t.entrar(InputEvent::Text(texto));
    });
}

/// # Safety
/// `texto` es una cadena C viva.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn brida_terminal_marcado(
    t: *mut BridaTerminal,
    texto: *const c_char,
    desde: usize,
    hasta: usize,
) {
    // SAFETY: lo garantiza quien llama.
    let text = unsafe { leer(texto) };
    guardar(t, (), |t| {
        let dentro = |i: usize| i <= text.len() && text.is_char_boundary(i);
        let cursor = (!text.is_empty() && desde <= hasta && dentro(desde) && dentro(hasta))
            .then_some((desde, hasta));
        t.entrar(InputEvent::Preedit { text, cursor });
    });
}

/// # Safety
/// `texto` es una cadena C viva.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn brida_terminal_pegar(t: *mut BridaTerminal, texto: *const c_char) {
    // SAFETY: lo garantiza quien llama.
    let texto = unsafe { leer(texto) };
    guardar(t, (), |t| {
        t.entrada = t.ahora();
        t.panel.pegar(&texto, Vec::new());
        t.cuadro.invalidate();
    });
}

/// # Safety
/// `tipo` es una cadena C viva y `datos` apunta a `largo` bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn brida_terminal_pegar_como(
    t: *mut BridaTerminal,
    tipo: *const c_char,
    datos: *const u8,
    largo: usize,
) -> bool {
    if datos.is_null() {
        return false;
    }
    // SAFETY: lo garantiza quien llama.
    let (tipo, datos) = unsafe { (leer(tipo), std::slice::from_raw_parts(datos, largo)) };
    guardar(t, false, |t| {
        if !t.panel.admite_formatos() {
            return false;
        }
        t.entrada = t.ahora();
        t.panel.pegar("", vec![(tipo, datos.to_vec())]);
        t.cuadro.invalidate();
        true
    })
}

/// Lo que encuentra `brida_terminal_buscar`.
#[repr(C)]
#[derive(Clone, Copy, Default)]
pub struct BridaTerminalHallados {
    actual: u32,
    total: u32,
}

/// # Safety
/// `texto` es una cadena C viva.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn brida_terminal_buscar(
    t: *mut BridaTerminal,
    texto: *const c_char,
    paso: i32,
) -> BridaTerminalHallados {
    // SAFETY: lo garantiza quien llama.
    let texto = unsafe { leer(texto) };
    guardar(t, BridaTerminalHallados::default(), |t| {
        let (actual, total) = t.panel.buscar(&texto, paso);
        t.entrada = t.ahora();
        t.cuadro.invalidate();
        BridaTerminalHallados { actual, total }
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn brida_terminal_copiar(t: *mut BridaTerminal) -> bool {
    guardar(t, false, |t| {
        let copiado = t.panel.copiar();
        t.repartir();
        t.cuadro.invalidate();
        copiado
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn brida_terminal_seleccionar_todo(t: *mut BridaTerminal) {
    guardar(t, (), |t| {
        t.panel.seleccionar_todo();
        t.cuadro.invalidate();
    });
}

#[unsafe(no_mangle)]
pub extern "C" fn brida_terminal_limpiar(t: *mut BridaTerminal) {
    guardar(t, (), |t| {
        t.panel.limpiar_pantalla();
        t.cuadro.invalidate();
    });
}

#[unsafe(no_mangle)]
pub extern "C" fn brida_terminal_raton(
    t: *mut BridaTerminal,
    que: i32,
    x: f64,
    y: f64,
    boton: i32,
    pulsaciones: u32,
    mods: u32,
) {
    guardar(t, (), |t| {
        let (x, y) = ((x / t.letra) as f32, (y / t.letra) as f32);
        let (mods, pointer) = (modificadores(mods), Pointer::default());
        let button = match boton {
            1 => PointerButton::Secondary,
            2 => PointerButton::Auxiliary,
            _ => PointerButton::Primary,
        };
        t.entrar(match que {
            1 => InputEvent::PointerDown {
                x,
                y,
                button,
                clicks: pulsaciones,
                pointer,
                mods,
            },
            2 => InputEvent::PointerUp {
                x,
                y,
                button,
                pointer,
                mods,
            },
            3 => InputEvent::PointerLeave,
            _ => InputEvent::PointerMove {
                x,
                y,
                pointer,
                mods,
            },
        });
    });
}

#[unsafe(no_mangle)]
pub extern "C" fn brida_terminal_rueda(
    t: *mut BridaTerminal,
    x: f64,
    y: f64,
    dx: f64,
    dy: f64,
    precisa: bool,
    fase_dedos: i32,
    inercia: i32,
    mods: u32,
) {
    guardar(t, (), |t| {
        // Las líneas de una rueda con muescas ya van en la letra que haya; los puntos de un trackpad, no.
        let avance = if precisa { t.letra } else { 1.0 };
        t.entrar(InputEvent::Wheel {
            x: (x / t.letra) as f32,
            y: (y / t.letra) as f32,
            dx: (dx / avance) as f32,
            dy: (dy / avance) as f32,
            precise: precisa,
            phase: fase(fase_dedos),
            momentum: fase(inercia),
            mods: modificadores(mods),
        });
    });
}

/// # Safety
/// `caja` tiene sitio para cuatro `double`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn brida_terminal_cursor(t: *mut BridaTerminal, caja: *mut [f64; 4]) -> bool {
    guardar(t, false, |t| {
        let Some(cursor) = panel::cursor(t.panel.documento()) else {
            return false;
        };
        // SAFETY: lo garantiza quien llama.
        unsafe { caja.write(cursor.map(|v| f64::from(v) * t.letra)) };
        true
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn brida_terminal_puntero(t: *mut BridaTerminal) -> i32 {
    guardar(t, 0, |t| match t.panel.documento().input().cursor() {
        Cursor::Text => 1,
        Cursor::Pointer => 2,
        _ => 0,
    })
}

/// # Safety
/// `vista` es el `NSView` del panel, vivo, y aún no se ha enseñado.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn brida_terminal_accesibilidad(t: *mut BridaTerminal, vista: *mut c_void) {
    guardar(t, (), |t| {
        let (inicio, accion) = (
            Atiende(Rc::clone(&t.lectura), t.app),
            Atiende(Rc::clone(&t.lectura), t.app),
        );
        // SAFETY: lo garantiza quien llama.
        t.adaptador = Some(unsafe { SubclassingAdapter::new(vista, inicio, accion) });
    });
}

#[unsafe(no_mangle)]
pub extern "C" fn brida_terminal_medidas(
    t: *mut BridaTerminal,
    a_cero: bool,
) -> BridaTerminalMedidas {
    guardar(t, BridaTerminalMedidas::default(), |t| {
        let (columnas, filas) = t.panel.medida();
        let medidas = BridaTerminalMedidas {
            superficies: t.panel.nativas() as u32,
            columnas,
            filas,
            ..t.medidas
        };
        if a_cero {
            t.medidas = BridaTerminalMedidas::default();
        }
        medidas
    })
}

#[cfg(test)]
mod pruebas {
    use accesskit_consumer::{NodeRef, Tree, TreeChangeHandler};
    use stencil_ui::{ItemSelection, Tag};

    use super::*;

    struct Callado;

    impl TreeChangeHandler for Callado {
        fn node_added(&mut self, _: &NodeRef<'_>) {}
        fn node_updated(&mut self, _: &NodeRef<'_>, _: &NodeRef<'_>) {}
        fn focus_moved(&mut self, _: Option<&NodeRef<'_>>, _: Option<&NodeRef<'_>>) {}
        fn node_removed(&mut self, _: &NodeRef<'_>) {}
    }

    /// El lector de pantalla se detiene con un pánico si un cambio nombra un elemento que no tiene.
    #[test]
    fn leer_en_voz_aguanta_un_cambio_que_no_se_ve() {
        let mut ui = Document::new();
        let (marco, lista) = (ui.create(Tag::Main), ui.create(Tag::Div));
        let cuerpo = ui.body();
        ui.append(cuerpo, marco);
        ui.append(marco, lista);
        ui.set_style(marco, "display:block;height:400px;overflow:auto");
        ui.set_uniform_items(lista, ItemSelection::Mount, 1000, 20.0);
        ui.update(0.0);
        let ventana = ui.wanted_items(lista);
        let filas: Vec<_> = ventana
            .clone()
            .map(|i| {
                let (fila, dentro) = (ui.create(Tag::Div), ui.create(Tag::P));
                ui.append_text(dentro, &format!("línea {i}"));
                ui.append(fila, dentro);
                ui.append(lista, fila);
                fila
            })
            .collect();
        ui.set_mounted_items(lista, ventana.start, &filas);
        ui.update(0.0);
        let mut foco = a11y::WINDOW;
        let mut lector = Tree::new(cambios(&mut ui, true, &mut foco), true);

        lector.update_and_process_changes(cambios(&mut ui, false, &mut foco), &mut Callado);

        let otra = ui.create(Tag::P);
        ui.append_text(otra, "nueva");
        ui.append(filas[3], otra);
        ui.update(0.0);
        lector.update_and_process_changes(cambios(&mut ui, false, &mut foco), &mut Callado);
    }

    /// Brida puede leer Documentos; el programa, quizá no. Consultas y fotogramas incluidos, que la sesión no releva.
    #[test]
    fn no_abre_los_archivos_que_nombra_un_programa() {
        let secreto = std::env::temp_dir().join(format!("tty-graphics-protocol-{}", std::process::id()));
        std::fs::write(&secreto, [9, 9, 9, 255]).expect("se escribe");
        // «/» y las letras de una ruta temporal, en base64.
        let ruta = codificar(secreto.to_str().expect("es texto").as_bytes());
        stencil_term::refuse_media();
        let mut pantalla = Screen::with_config(20, 5, stencil_term::Config::default());
        for forma in ["a=T,t=f", "a=q,t=f", "a=T,t=t", "a=t,t=f"] {
            pantalla.feed(format!("\x1b_G{forma},i=7,f=32,s=1,v=1;{ruta}\x1b\\").as_bytes());
            let dicho = String::from_utf8_lossy(&pantalla.take_replies()).into_owned();
            assert!(dicho.contains("not read here"), "{forma}: {dicho:?}");
        }
        assert!(secreto.exists(), "lo ha leído y borrado");
        std::fs::remove_file(secreto).expect("se borra");
    }

    fn codificar(datos: &[u8]) -> String {
        const LETRAS: &[u8] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
        let bits: Vec<u8> = datos.iter().flat_map(|b| (0..8).rev().map(move |i| b >> i & 1)).collect();
        bits.chunks(6)
            .map(|seis| (0..6).fold(0, |n, i| n << 1 | seis.get(i).copied().unwrap_or(0)))
            .map(|n| char::from(LETRAS[usize::from(n)]))
            .collect()
    }

    #[test]
    fn suelta_una_vez_en_cada_parada() {
        let mut descanso = Descanso {
            ultimo: 0.0,
            hecho: false,
        };
        descanso.moverse(500.0);
        assert_eq!(descanso.falta(900.0), Some(600.0), "aún se está moviendo");
        assert_eq!(descanso.falta(1600.0), Some(0.0), "ya toca");
        descanso.hecho = true;
        assert_eq!(descanso.falta(9000.0), None, "no se repite sin moverse");
        descanso.moverse(9100.0);
        assert_eq!(descanso.falta(9100.0), Some(DESCANSO_MS));
    }

    struct SinLetras;
    impl stencil_ui::gfx::GlyphSource for SinLetras {
        fn rasterize(
            &mut self,
            _: stencil_ui::gfx::GlyphKey,
        ) -> Option<stencil_ui::gfx::GlyphImage> {
            None
        }
    }

    #[test]
    fn soltar_no_deja_texturas_libres_en_lo_que_se_ve() {
        use stencil_ui::color::{Rgba, Rgba8};
        use stencil_ui::gfx::{Filter, Layer, Paint, Radii, Rect, Scene};
        let gpu = Gpu::new().expect("un Mac tiene GPU");
        let mut dibujante = Renderer::new(&gpu);
        let blanco = Rgba::WHITE;
        let mut escena = Scene::new(Rgba8::TRANSPARENT);
        let caja = Rect::new(8.0, 8.0, 200.0, 200.0);
        let mut capa = Layer::new(caja);
        capa.filters.push(Filter::Blur(6.0));
        escena.push_layer(capa);
        escena.fill(
            caja,
            Radii::default(),
            &Paint::Solid(Rgba::BLACK),
        );
        escena.pop_layer();
        dibujante.render_offscreen(&gpu, &escena, &mut SinLetras, 256, 256, 1.0, blanco);
        let antes = dibujante.memory(0).root;
        assert!(antes.pool > 0, "el desenfoque usa texturas de paso");
        dibujante.release_unseen(&gpu);
        let despues = dibujante.memory(0).root;
        assert_eq!(despues.pool, 0);
        assert!(despues.frames > 0, "lo que se ve se queda");
    }
}
